defmodule Yap.Gear.Artwork do
  @moduledoc """
  Inventory art is separate from the catalogue. Many bases share a path
  and many patches share a blob. Only the exact versioned mapping or a
  same-patch CDN fallback may satisfy an outstanding request.
  """
  import Ecto.Query
  alias Yap.{Artwork, GameData, Repo}
  alias Yap.Gear.Snapshot

  def asset(revision, path) do
    Repo.one(
      from l in "gear_artwork_links",
        join: a in "gear_artwork",
        on: a.sha == l.sha,
        where: l.revision == ^revision and l.path == ^path,
        select: a.image
    )
  end

  def file(revision, path, sha) do
    unless GameData.valid_sha?(revision) and (is_nil(sha) or GameData.valid_sha?(sha)) and
             Regex.match?(~r/\AArt\/2DItems\/(?:[\w -]+\/)*[\w -]+\.webp\z/, path) do
      raise ArgumentError, "Invalid inventory artwork source"
    end

    file = String.replace(path, " ", "%20")

    case sha do
      nil -> {nil, ["https://cdn.poe2db.tw/image/" <> file]}
      sha -> {sha, ["https://raw.githubusercontent.com/repoe-fork/poe2/#{revision}/data/#{file}"]}
    end
  end

  def sync!(source \\ Artwork) do
    pending =
      Repo.all(
        from s in Snapshot,
          where: not s.artwork_ready,
          order_by: [desc: s.published_at],
          select: map(s, [:revision, :version, :patch, :repoe_revision])
      )

    {changed, errors} =
      Enum.reduce(pending, {[], []}, fn snapshot, {saved, errors} = acc ->
        case sync(snapshot, source) do
          {:ok, 0} -> acc
          {:ok, _} -> {[snapshot | saved], errors}
          {:error, reason} -> {saved, ["#{snapshot.version} — #{reason}" | errors]}
        end
      end)

    case errors do
      [] -> Enum.reverse(changed)
      _ -> raise "Incomplete gear artwork. #{Enum.join(errors, ", ")}"
    end
  end

  defp sync(%{revision: revision} = snapshot, source) do
    data = Repo.one!(from s in Snapshot, where: s.revision == ^revision, select: s.image_sources)
    paths = data |> :zlib.gunzip() |> JSON.decode!()
    installed = Repo.all(from l in "gear_artwork_links", where: l.revision == ^revision, select: l.path)
    pending = Map.drop(paths, installed)
    known = cached(pending, snapshot.patch)

    requests =
      for {path, sha} <- pending,
          key = sha || path,
          not Map.has_key?(known, key),
          into: %{} do
        {key, file(snapshot.repoe_revision, path, sha)}
      end

    {downloads, error} = Artwork.download(Map.values(requests), source, :gear)
    resolved = for {key, file} <- requests, asset = downloads[file], into: known, do: {key, asset.sha}

    links =
      for {path, expected} <- pending, sha = resolved[expected || path] do
        %{revision: revision, path: path, sha: sha, fallback: is_nil(expected)}
      end

    icons = downloads |> Map.values() |> Enum.uniq_by(& &1.sha) |> Enum.sort_by(& &1.sha)
    count = store(revision, icons, links, map_size(paths))
    if count > 0, do: Yap.Trees.publish_catalog({:gear_icons, revision})

    # Some inventory paths have no public texture yet. A CDN 404 is
    # retryable on the next cycle, even with no new release. A missing
    # Git blob, failed validation or provider outage is a sync error.
    cond do
      error -> {:error, error}
      Enum.any?(pending, fn {_, sha} -> sha && !resolved[sha] end) -> {:error, "Missing pinned image"}
      true -> {:ok, count}
    end
  rescue
    error -> {:error, String.slice(Exception.message(error), 0, 240)}
  end

  defp cached(pending, patch) do
    shas = for {_, sha} <- pending, is_binary(sha), do: sha
    paths = for {path, nil} <- pending, do: path
    known = Repo.all(from a in "gear_artwork", where: a.sha in ^shas, select: {a.sha, a.sha})

    previous =
      Repo.all(
        from l in "gear_artwork_links",
          join: s in Snapshot,
          on: l.revision == s.revision,
          where: s.patch == ^patch and l.fallback and l.path in ^paths,
          order_by: [asc: s.published_at, asc: s.revision],
          select: {l.path, l.sha}
      )

    Map.new(known ++ previous)
  end

  # No database connection is held across HTTP. Publish successes even
  # on a partial batch, and never replace an existing link during a race.
  defp store(revision, icons, links, total) do
    {:ok, count} =
      Repo.transact(fn ->
        Repo.insert_all("gear_artwork", icons, on_conflict: :nothing, log: false)

        {count, _} =
          Repo.insert_all("gear_artwork_links", Enum.sort_by(links, & &1.path), on_conflict: :nothing, log: false)

        linked = Repo.aggregate(from(l in "gear_artwork_links", where: l.revision == ^revision), :count)

        if linked == total do
          Repo.update_all(from(s in Snapshot, where: s.revision == ^revision), set: [artwork_ready: true])
        end

        {:ok, count}
      end)

    count
  end
end
