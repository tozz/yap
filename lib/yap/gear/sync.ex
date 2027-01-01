defmodule Yap.Gear.Sync do
  @moduledoc false

  alias Yap.{GameData, Gear, Repo, Trees}
  alias Yap.Gear.Snapshot

  def run!(source) do
    patches = Trees.versions() |> Enum.map(&GameData.patch(&1.version)) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    previous = Map.new(Gear.latest_snapshots(), &{&1.patch, &1})

    # Both providers can change or fail independently. A correction can
    # still apply to the last installed export if discovery is unavailable.
    {releases, errors} = discover(fn -> Enum.group_by(source.releases!(), & &1.patch) end, [])
    {supplements, errors} = discover(&source.supplements!/0, errors)

    {installed, errors} =
      Enum.reduce(patches, {[], errors}, fn patch, acc ->
        current = previous[patch]
        options = supplements(current, supplements[patch])

        Map.get(releases, patch, [])
        |> candidates(current)
        |> Stream.flat_map(fn release -> Enum.map(options, &Snapshot.new(release, &1)) end)
        |> Enum.reduce_while(acc, fn snapshot, {saved, errors} = state ->
          # A new storage format applies on the next source change.
          # Don't republish the same items or split the player's stash.
          if current && current.repoe_revision == snapshot.repoe_revision &&
               current.pob_revision == snapshot.pob_revision do
            {:halt, state}
          else
            case install(source, snapshot) do
              :installed -> {:halt, {[Snapshot.metadata(snapshot) | saved], errors}}
              :known -> {:halt, state}
              {:error, reason} -> {:cont, {saved, ["#{snapshot.version} — #{reason}" | errors]}}
            end
          end
        end)
      end)

    case errors do
      [] -> Enum.reverse(installed)
      _ -> raise "Imported #{length(installed)} gear revisions. Rejected #{Enum.join(Enum.reverse(errors), ", ")}"
    end
  end

  defp discover(read, errors) do
    {read.(), errors}
  rescue
    error -> {%{}, [reason(error) | errors]}
  end

  # Try the last verified supplement before rejecting an otherwise valid
  # release. Only a patch without one may publish a core-only catalogue.
  defp supplements(%{pob_revision: sha, pob_published_at: date}, latest) when is_binary(sha) do
    known = %{revision: sha, published_at: date}

    if latest && Snapshot.order_key(latest) > Snapshot.order_key(known) do
      [latest, known]
    else
      [known]
    end
  end

  defp supplements(_, nil), do: [nil]
  defp supplements(_, latest), do: [latest, nil]

  defp candidates(releases, nil), do: Enum.sort_by(releases, &Snapshot.order_key/1, :desc)

  defp candidates(releases, current) do
    saved = %{current | revision: current.repoe_revision}

    releases
    |> Enum.filter(&(Snapshot.order_key(&1) > Snapshot.order_key(saved)))
    |> candidates(nil)
    |> Enum.concat([saved])
  end

  defp install(source, snapshot) do
    imported = source.download!(snapshot)
    fields = Map.take(imported, Snapshot.__schema__(:fields))

    case Repo.insert_all(Snapshot, [fields], on_conflict: :nothing, conflict_target: :revision, log: false) do
      {1, _} ->
        Trees.publish_catalog()
        :installed

      {0, _} ->
        :known
    end
  rescue
    error -> {:error, reason(error)}
  end

  defp reason(error), do: String.slice(Exception.message(error), 0, 240)
end
