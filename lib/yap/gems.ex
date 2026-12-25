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
    Repo.all(
      from s in Snapshot,
        distinct: s.patch,
        order_by: [asc: s.patch, desc: s.published_at, desc: s.revision],
        select: {s.patch, s.revision}
    )
    |> Map.new()
  end

  def asset(revision) do
    Repo.one(from s in Snapshot, where: s.revision == ^revision, select: s.catalogue)
  end

  def fetch(revision) when is_binary(revision) and byte_size(revision) == 40 do
    key = {__MODULE__, revision}

    case :persistent_term.get(key, nil) do
      nil ->
        case asset(revision) do
          nil ->
            :error

          binary ->
            catalogue = binary |> :zlib.gunzip() |> JSON.decode!()
            :persistent_term.put(key, catalogue)
            {:ok, catalogue}
        end

      catalogue ->
        {:ok, catalogue}
    end
  end

  def fetch(_), do: :error

  def sync!(source \\ Importer) do
    patches = Trees.versions() |> Enum.map(&patch(&1.version)) |> Enum.reject(&is_nil/1) |> MapSet.new()
    dates = Repo.all(from s in Snapshot, group_by: s.patch, select: {s.patch, max(s.published_at)}) |> Map.new()

    # Newest first. A corrupt head can fall back to an earlier complete
    # export, and a delayed PoB release must not starve other patches.
    {_, installed, failures} =
      Enum.reduce_while(source.releases!(), {patches, [], []}, fn release, {pending, saved, errors} = acc ->
        patch = release.patch
        rest = MapSet.delete(pending, patch)

        result =
          cond do
            not MapSet.member?(pending, patch) ->
              acc

            dates[patch] != nil and DateTime.compare(release.published_at, dates[patch]) != :gt ->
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
