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

  defdelegate get(url), to: Yap.Artwork
  def fetch(file, source \\ __MODULE__), do: Yap.Artwork.fetch(file, source, :gem)
  def verify!(image, expected, url), do: Yap.Artwork.verify!(image, expected, url, :gem)
end
