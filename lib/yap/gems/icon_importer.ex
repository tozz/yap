defmodule Yap.Gems.IconImporter do
  @moduledoc """
  Resolve socket art against the same RePoE commit as the gem data.
  Some textures exist only in PoE2DB's public image collection. Fetch
  those by the exact game path and keep the downloaded bytes locally.
  """

  @repo "repoe-fork/poe2"
  @raw "https://raw.githubusercontent.com/#{@repo}"
  @cdn "https://cdn.poe2db.tw/image/"
  @sha ~r/\A[0-9a-f]{40}\z/

  def sources!(revision, gems) do
    true = Regex.match?(@sha, revision)
    tree = json!("https://api.github.com/repos/#{@repo}/git/trees/#{revision}?recursive=1")
    %{"sha" => ^revision, "truncated" => false, "tree" => files} = tree
    skills = json!("#{@raw}/#{revision}/data/skill_gems.json")
    items = json!("#{@raw}/#{revision}/data/base_items.json")
    sources(revision, gems, skills, items, files)
  end

  def sources(revision, gems, skills, items, files) do
    # Prefer the pinned blob even if another provider also serves the path.
    blobs =
      for %{"type" => "blob", "path" => "data/Art/" <> _ = file, "sha" => sha} <- files,
          String.ends_with?(file, ".webp"),
          Regex.match?(@sha, sha),
          into: %{},
          do: {String.replace(file, " ", "%20"), sha}

    for {key, %{"id" => id} = gem} <- gems, into: %{} do
      socket = texture(skills[id]["icon_dds_file"])
      item = texture(items[id]["visual_identity"]["dds_file"])

      # A Lineage gem's socket often points to a blank coloured disc.
      # Its inventory illustration is specific to the named support.
      paths =
        if gem["lineage"] && item do
          [item]
        else
          [socket, standard_size(socket), item]
        end

      paths = paths |> Enum.reject(&is_nil/1) |> Enum.uniq()
      {key, source(revision, paths, blobs)}
    end
  end

  defp texture(path) when is_binary(path) do
    # Only game art paths can be appended to either fixed download host.
    case Regex.run(~r/\A(Art\/(?:2DArt|2DItems)\/(?:[\w -]+\/)*[\w -]+)\.dds\z/i, path) do
      [_, path] ->
        unless Regex.match?(~r/\ABlank(?:Blue|Green|Red|White)?Support\z/i, Path.basename(path)) do
          String.replace(path, " ", "%20") <> ".webp"
        end

      _ ->
        nil
    end
  end

  defp texture(_), do: nil

  defp standard_size(nil), do: nil
  defp standard_size(path), do: String.replace(path, "/4k/", "/")

  defp source(_, [], _), do: nil

  defp source(revision, paths, blobs) do
    case Enum.find(paths, &Map.has_key?(blobs, "data/" <> &1)) do
      nil -> {nil, Enum.map(paths, &(@cdn <> &1))}
      path -> {blobs["data/" <> path], ["#{@raw}/#{revision}/data/#{path}"]}
    end
  end

  defp json!(url) do
    case get(url) do
      {:ok, data} -> JSON.decode!(data)
      :missing -> raise "Gem artwork index unavailable"
      {:stop, reason} -> raise reason
    end
  end

  def get(url) do
    case Req.get!(url,
           decode_body: false,
           receive_timeout: 45_000,
           retry: false,
           headers: [{"user-agent", "YAP-gem-importer"}]
         ) do
      %{status: 200, body: body} -> {:ok, body}
      %{status: code} when code in [404, 410] -> :missing
      %{status: code} when code in [401, 403, 429] -> {:stop, "Gem artwork requests blocked (HTTP #{code})"}
      %{status: code} -> raise "Gem artwork request failed (HTTP #{code})"
    end
  end

  def fetch({expected, urls}, source \\ __MODULE__) do
    Enum.reduce_while(urls, :missing, fn url, previous ->
      case source.get(url) do
        :missing ->
          {:cont, previous}

        {:stop, _} = error ->
          {:halt, error}

        {:ok, image} ->
          try do
            {:halt, verify!(image, expected, url)}
          rescue
            error in ArgumentError -> {:cont, {:invalid, Exception.message(error)}}
          end
      end
    end)
  rescue
    error -> {:error, Exception.message(error)}
  end

  # Use Git's object ID for each file, so an unchanged picture can be
  # shared across all gem ranks and releases without another download.
  def verify!(image, expected, url) do
    if byte_size(image) > 512_000, do: raise(ArgumentError, "Unexpected gem image size")
    {width, height} = Yap.WebP.size!(image, static: true)

    if width != height or width not in 16..512 do
      raise ArgumentError, "Unexpected gem image dimensions"
    end

    sha = :crypto.hash(:sha, ["blob ", to_string(byte_size(image)), 0, image]) |> Base.encode16(case: :lower)
    if expected && sha != expected, do: raise(ArgumentError, "Gem image does not match the pinned export")
    %{sha: sha, image: image, url: url}
  end
end
