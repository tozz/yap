defmodule Yap.Artwork do
  @moduledoc "Bounded, independent downloads of pinned game art and exact-path fallbacks."

  def get(url) do
    case Req.get!(url,
           decode_body: false,
           receive_timeout: 45_000,
           retry: false,
           redirect: false,
           headers: [{"user-agent", "YAP-artwork"}]
         ) do
      %{status: 200, body: body} -> {:ok, body}
      %{status: code} when code in [404, 410] -> :missing
      %{status: code} when code in [401, 403, 429] -> {:stop, "Artwork requests blocked (HTTP #{code})"}
      %{status: code} -> raise "Artwork request failed (HTTP #{code})"
    end
  end

  def fetch({expected, urls}, source, type) do
    Enum.reduce_while(urls, :missing, fn url, previous ->
      case source.get(url) do
        :missing ->
          {:cont, previous}

        {:stop, _} = error ->
          {:halt, error}

        {:ok, image} ->
          try do
            {:halt, verify!(image, expected, url, type)}
          rescue
            error in ArgumentError -> {:cont, {:invalid, Exception.message(error)}}
          end
      end
    end)
  rescue
    error -> {:error, Exception.message(error)}
  end

  # Use Git's object ID for each file, so an unchanged picture can be
  # shared across item bases, gem ranks and releases without another download.
  def verify!(image, expected, url, type) do
    if byte_size(image) > 512_000, do: raise(ArgumentError, "Unexpected image size")
    {width, height} = Yap.WebP.size!(image, static: true)

    if !valid_dimensions?(type, width, height) do
      raise ArgumentError, "Unexpected image dimensions"
    end

    sha = Yap.GameData.blob_id(image)
    if expected && sha != expected, do: raise(ArgumentError, "Image does not match the pinned export")
    %{sha: sha, image: image, url: url}
  end

  defp valid_dimensions?(:gem, width, height), do: width == height and width in 16..512
  defp valid_dimensions?(:gear, width, height), do: width in 16..1024 and height in 16..1024

  def download(files, source, type) do
    # Stop on a provider outage without blocking images from the other host.
    {pinned, fallback} = Enum.split_with(files, fn {sha, _} -> is_binary(sha) end)
    {images, error} = download_batch(pinned, source, type)
    {others, fallback_error} = download_batch(fallback, source, type)
    {Map.merge(images, others), error || fallback_error}
  end

  defp download_batch(files, source, type) do
    tasks =
      Task.async_stream(files, fn file -> {file, fetch(file, source, type)} end,
        max_concurrency: 3,
        timeout: 150_000,
        on_timeout: :kill_task,
        ordered: false
      )

    # An individual 5xx needn't prevent the rest of the patch from loading.
    # Stop on rate limits or three consecutive failures from this host.
    {images, reason, _} =
      Enum.reduce_while(tasks, {%{}, nil, 0}, fn
        {:ok, {_, :missing}}, {saved, error, _} ->
          {:cont, {saved, error, 0}}

        {:ok, {_, {:invalid, reason}}}, {saved, _, _} ->
          {:cont, {saved, reason, 0}}

        {:ok, {_, {:stop, reason}}}, {saved, _, _} ->
          {:halt, {saved, reason, 0}}

        {:ok, {_, {:error, reason}}}, {saved, _, count} ->
          action = if count >= 2, do: :halt, else: :cont
          {action, {saved, reason, count + 1}}

        {:exit, _}, {saved, _, _} ->
          {:halt, {saved, "Image download interrupted", 0}}

        {:ok, {file, icon}}, {saved, error, _} ->
          {:cont, {Map.put(saved, file, icon), error, 0}}
      end)

    {images, reason}
  end
end
