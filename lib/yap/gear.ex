defmodule Yap.Gear do
  @moduledoc """
  Immutable equipment catalogues for server-side discovery and calculations.
  Resolve latest only when choosing a pin. Comparisons and saved targets
  must always look up that exact revision, even after an upstream change.

  The catalogue includes private numeric data. Never put it in a LiveView
  assign, client event, static asset or model prompt.
  """
  import Ecto.Query
  alias Yap.Gear.{Equipment, Importer, Modifiers, Snapshot}
  alias Yap.Repo

  def latest do
    Map.new(latest_snapshots(), &{&1.patch, &1.revision})
  end

  @doc "Newest first. Do not mix the heads of two independently refreshed catalogues."
  def pairs(patch) do
    Repo.all(
      from gear in Snapshot,
        join: gems in Yap.Gems.Snapshot,
        on: gems.revision == gear.repoe_revision and gems.patch == gear.patch,
        where: gear.patch == ^patch and not is_nil(gear.pob_revision),
        order_by: [
          desc: gear.published_at,
          desc: gear.repoe_revision,
          desc_nulls_last: gear.pob_published_at,
          desc: gear.pob_revision,
          desc: gear.format
        ],
        select: {gear.revision, gems.revision}
    )
  end

  @doc false
  def latest_snapshots do
    Repo.all(
      from s in Snapshot,
        distinct: s.patch,
        order_by: [
          asc: s.patch,
          desc: s.published_at,
          desc: s.repoe_revision,
          desc_nulls_last: s.pob_published_at,
          desc_nulls_last: s.pob_revision,
          desc: s.format
        ],
        select: map(s, [:revision, :version, :patch, :published_at, :repoe_revision, :pob_revision, :pob_published_at])
    )
  end

  # Only opened pins enter the shared cache. Workers share the same
  # read-only data, with no Ecto connections held during comparisons.
  def fetch(revision) when is_binary(revision) and byte_size(revision) == 64 do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, revision), do: lookup(revision), else: :error
  end

  def fetch(_), do: :error

  defp lookup(revision) do
    key = {__MODULE__, revision}

    case :persistent_term.get(key, nil) do
      nil ->
        with {:ok, catalogue} <- snapshot(revision) do
          :persistent_term.put(key, catalogue)
          {:ok, :persistent_term.get(key)}
        end

      catalogue ->
        {:ok, Yap.Gear.ModifierGroups.attach(catalogue)}
    end
  end

  @doc "Read a catalogue for offline review without populating the planner cache."
  def snapshot(revision) do
    case Repo.one(from s in Snapshot, where: s.revision == ^revision, select: s.catalogue) do
      nil ->
        :error

      data ->
        %{"revision" => ^revision} = catalogue = data |> :zlib.gunzip() |> JSON.decode!()
        {:ok, Yap.Gear.ModifierGroups.attach(catalogue)}
    end
  end

  def item(catalogue, {:base, id}), do: Map.fetch(catalogue["bases"], id)
  def item(catalogue, {:unique, id}), do: Map.fetch(catalogue["uniques"], id)
  def item(_, _), do: :error

  defdelegate ordinary_modifiers(catalogue, base_id), to: Modifiers, as: :ordinary

  @doc "Find item references by slot and name, preserving same-name variants."
  def search(catalogue, slot, query) when is_binary(slot) and is_binary(query) do
    name = query |> String.trim() |> String.downcase()

    for {kind, items} <- [base: catalogue["bases"], unique: catalogue["uniques"]],
        {id, item} <- items,
        item["item_class"] |> Equipment.family() |> Equipment.slot() == slot,
        String.contains?(String.downcase(item["name"]), name) do
      {kind, id}
    end
    |> Enum.sort_by(fn {kind, id} = ref ->
      {:ok, item} = item(catalogue, ref)
      {item["name"], kind, id}
    end)
  end

  def sync!(source \\ Importer), do: Yap.Gear.Sync.run!(source)
end
