defmodule Yap.Gems.Icons do
  @moduledoc """
  Revision-specific gem pictures. Store one WebP per distinct file. The
  (revision, gem) links are append-only, even if a later patch reuses a name.
  """
  import Ecto.Query
  alias Yap.Gems.{IconImporter, Snapshot}
  alias Yap.{Gems, Repo, Trees}

  def asset(revision, gem) do
    Repo.one(
      from l in "gem_icon_links",
        join: i in "gem_icons",
        on: i.sha == l.sha,
        where: l.revision == ^revision and l.gem == ^gem,
        select: i.image
    )
  end

  def sync!(source \\ IconImporter) do
    pending =
      Repo.all(
        from s in Snapshot,
          where: not s.icons_ready,
          order_by: [desc: s.published_at],
          select: map(s, [:revision, :version, :patch])
      )

    failures =
      for snapshot <- pending, {:error, reason} <- [sync(snapshot, source)] do
        "#{snapshot.version} — #{reason}"
      end

    case failures do
      [] -> pending
      errors -> raise "Incomplete gem artwork. #{Enum.join(errors, ", ")}"
    end
  end

  defp sync(%{revision: revision, patch: patch}, source) do
    # Background imports should not pin every historical catalogue in the
    # validation cache. Only a build using a revision needs that cache.
    %{"gems" => gems} = revision |> Gems.asset() |> :zlib.gunzip() |> JSON.decode!()
    installed = Repo.all(from l in "gem_icon_links", where: l.revision == ^revision, select: l.gem)
    pending = Map.drop(gems, installed)
    paths = source.sources!(revision, pending)
    files = paths |> Map.values() |> Enum.reject(&is_nil/1) |> Enum.uniq()
    known = cached(files, patch)
    {downloaded, error} = files |> Enum.reject(&Map.has_key?(known, &1)) |> Yap.Artwork.download(source, :gem)
    resolved = Map.merge(known, downloaded)

    links =
      for {gem, {expected, _} = file} <- paths, Map.has_key?(pending, gem), asset = resolved[file], asset do
        url = if expected, do: nil, else: asset.url
        %{revision: revision, gem: gem, sha: asset.sha, fallback_url: url}
      end

    # Commit successful downloads even if the rest have to wait. Never hold
    # a database connection while fetching external files.
    missing = map_size(pending) - length(links)
    icons = downloaded |> Map.values() |> Enum.uniq_by(& &1.sha) |> Enum.sort_by(& &1.sha)

    {:ok, inserted} =
      Repo.transact(fn ->
        Repo.insert_all("gem_icons", icons, on_conflict: :nothing, log: false)
        {count, _} = Repo.insert_all("gem_icon_links", Enum.sort_by(links, & &1.gem), on_conflict: :nothing, log: false)

        if missing == 0 do
          Repo.update_all(from(s in Snapshot, where: s.revision == ^revision), set: [icons_ready: true])
        end

        {:ok, count}
      end)

    # A user can already have the new catalogue open during a download.
    if inserted > 0, do: Trees.publish_catalog({:gem_icons, revision})

    if missing > 0 do
      {:error, error || "#{missing} missing icons"}
    else
      :ok
    end
  rescue
    error -> {:error, String.slice(Exception.message(error), 0, 240)}
  end

  defp cached(files, patch) do
    # The Git tree identifies unchanged files across all patches. For
    # unversioned CDN fallbacks only reuse exact URLs within this patch.
    shas = for {sha, _} <- files, is_binary(sha), do: sha
    urls = for {nil, candidates} <- files, url <- candidates, do: url
    blobs = Repo.all(from i in "gem_icons", where: i.sha in ^shas, select: i.sha) |> MapSet.new()

    previous =
      Repo.all(
        from l in "gem_icon_links",
          join: s in Snapshot,
          on: l.revision == s.revision,
          where: s.patch == ^patch and l.fallback_url in ^urls,
          order_by: [asc: s.published_at],
          select: {l.fallback_url, %{url: l.fallback_url, sha: l.sha}}
      )
      |> Map.new()

    for file <- files, asset = known_file(file, blobs, previous), asset, into: %{}, do: {file, asset}
  end

  defp known_file({nil, urls}, _blobs, previous), do: Enum.find_value(urls, &previous[&1])
  defp known_file({sha, _}, blobs, _previous), do: MapSet.member?(blobs, sha) && %{sha: sha}
end
