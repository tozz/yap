defmodule Yap.Gems do
  @moduledoc """
  Immutable gem catalogues. GGG and RePoE have independent release schedules.
  Resolve the most recent catalogue for a patch only when starting a setup
  or previewing an upgrade. Existing plans always use the selected SHA.
  """
  import Ecto.Query
  alias Yap.Gems.{Importer, Scaling, Snapshot}
  alias Yap.{Repo, Trees}

  defdelegate patch(version), to: Yap.GameData

  def latest do
    Map.new(latest_snapshots(), &{&1.patch, &1.revision})
  end

  defp latest_snapshots do
    Repo.all(
      from s in Snapshot,
        distinct: s.patch,
        order_by: [asc: s.patch, desc: s.published_at, desc: s.revision],
        select: map(s, [:patch, :published_at, :revision])
    )
  end

  def asset(revision) do
    Repo.one(from s in Snapshot, where: s.revision == ^revision, select: s.catalogue)
  end

  def fetch(revision) when is_binary(revision) and byte_size(revision) == 40 do
    key = {__MODULE__, revision}

    case :persistent_term.get(key, nil) do
      nil ->
        with {:ok, catalogue} <- snapshot(revision) do
          :persistent_term.put(key, catalogue)
          {:ok, catalogue}
        end

      catalogue ->
        {:ok, catalogue}
    end
  end

  def fetch(_), do: :error

  @doc "Read a catalogue for offline review without populating the planner cache."
  def snapshot(revision) do
    case asset(revision) do
      nil -> :error
      data -> {:ok, data |> :zlib.gunzip() |> JSON.decode!()}
    end
  end

  def sync!(source \\ Importer) do
    patches = Trees.versions() |> Enum.map(&patch(&1.version)) |> Enum.reject(&is_nil/1) |> MapSet.new()
    installed_keys = Map.new(latest_snapshots(), &{&1.patch, order_key(&1)})

    # Git timestamps have one-second precision. Break ties in the same
    # order as the gear importer and latest_snapshots/0 without reading
    # the whole history before installing the newest release.
    releases =
      source.releases!()
      |> Stream.chunk_by(&DateTime.to_unix(&1.published_at))
      |> Stream.flat_map(fn ties -> Enum.sort_by(ties, & &1.revision, :desc) end)

    # Newest first. A corrupt head can fall back to an earlier complete
    # export, and a delayed PoB release must not starve other patches.
    {_, installed, failures} =
      Enum.reduce_while(releases, {patches, [], []}, fn release, {pending, saved, errors} = acc ->
        patch = release.patch
        rest = MapSet.delete(pending, patch)

        result =
          cond do
            not MapSet.member?(pending, patch) ->
              acc

            installed_keys[patch] != nil and order_key(release) <= installed_keys[patch] ->
              {rest, saved, errors}

            true ->
              case download(source, release) do
                {:ok, snapshot} ->
                  new = if install(snapshot), do: [release | saved], else: saved
                  {rest, new, errors}

                {:error, error} ->
                  remaining = if is_struct(error, Yap.Gems.PendingFamiliesError), do: rest, else: pending
                  message = String.slice(Exception.message(error), 0, 240)
                  {remaining, saved, ["#{release.version} — #{message}" | errors]}
              end
          end

        if MapSet.size(elem(result, 0)) == 0, do: {:halt, result}, else: {:cont, result}
      end)

    case failures do
      [] -> Enum.reverse(installed)
      errors -> raise "Imported #{length(installed)} gem revisions. Rejected #{Enum.join(Enum.reverse(errors), ", ")}"
    end
  end

  defp order_key(release), do: {DateTime.to_unix(release.published_at), release.revision}

  defp download(source, release) do
    {:ok, source.download!(release)}
  rescue
    error -> {:error, error}
  end

  defp install(snapshot) do
    fields = Map.take(snapshot, Snapshot.__schema__(:fields))

    {:ok, inserted} =
      Repo.transact(fn ->
        {count, _} = Repo.insert_all(Snapshot, [fields], on_conflict: :nothing, conflict_target: :revision)
        if count == 1, do: Scaling.install!(snapshot.revision, snapshot.scaling)
        {:ok, count == 1}
      end)

    if inserted, do: Trees.publish_catalog()
    inserted
  end
end
