defmodule Yap.Explore.Collection do
  @moduledoc """
  Private account inventory at one exact item revision. A single optimistic
  version protects edits involving both a unique item instance and its slots.
  Only the owner can load a collection. It never enters a guide or a share.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Yap.{GameData, Gear, Repo}
  alias Yap.Calculations.Equipment
  alias Yap.Gear.Snapshot
  alias Yap.Users.Scope

  @primary_key false
  @derive {Inspect, only: [:version]}
  schema "equipment_collections" do
    field :user_id, :binary_id, primary_key: true
    field :gear_revision, :string, primary_key: true
    field :version, :integer, default: 0
    field :items, :map, default: %{}
    field :loadouts, :map, default: %{}
    timestamps(type: :utc_datetime_usec)
  end

  def load(scope, plan, opts \\ []) do
    owner = scope.user.id
    revision = plan["gear_revision"] || previous(scope, plan) || Gear.latest()[GameData.patch(plan["version"])]

    if revision do
      query = from c in __MODULE__, where: c.user_id == ^owner and c.gear_revision == ^revision

      query =
        if Keyword.get(opts, :lock, false) do
          lock(query, "FOR UPDATE")
        else
          query
        end

      case Repo.one(query, log: false) do
        nil -> %__MODULE__{user_id: owner, gear_revision: revision}
        collection -> measurements(collection)
      end
    end
  end

  defp measurements(collection) do
    with {:ok, gear} <- Gear.fetch(collection.gear_revision) do
      items = Map.new(collection.items, fn {id, item} -> {id, Equipment.measured(gear, item)} end)
      %{collection | items: items}
    else
      _ -> collection
    end
  end

  # Present the same copy number in the private picker and in both sides
  # of a trial, even after the equipped instance changes. Ignore guide items.
  def copy_numbers(items) do
    owned = for {id, item} <- items, is_binary(id), do: {id, item}

    for {_, copies} <- Enum.group_by(owned, fn {_, item} -> item["item"] end),
        length(copies) > 1,
        {{id, _}, index} <- Enum.with_index(Enum.sort(copies), 1),
        into: %{},
        do: {id, index}
  end

  def labels(items) do
    numbers = copy_numbers(items)
    for {id, item} <- items, label = copy_label(item["label"], numbers[id]), into: %{}, do: {id, label}
  end

  defp copy_label(label, nil) when label in [nil, ""], do: nil
  defp copy_label(label, nil), do: label
  defp copy_label(label, number) when label in [nil, ""], do: "Copy #{number}"
  defp copy_label(label, number), do: "#{number} · #{label}"

  # Only an explicit edit replaces the source measurements. Updating a
  # different item, a loadout or the level must leave these values intact.
  defp stored_items(items) do
    Map.new(items, fn
      {id, %{measured: original} = entry} ->
        {id, entry |> Map.drop([:measured, :excluded]) |> Map.put("rolls", original)}

      entry ->
        entry
    end)
  end

  # A build without guide targets keeps using its own previous pin across
  # catalogue refreshes. Reading a new build never creates a database row.
  defp previous(scope, plan) do
    patch = GameData.patch(plan["version"])

    Repo.one(
      from c in __MODULE__,
        join: s in Snapshot,
        on: s.revision == c.gear_revision,
        where:
          c.user_id == ^scope.user.id and s.patch == ^patch and
            fragment("jsonb_exists(?, ?)", c.loadouts, type(^plan["id"], :string)),
        # A collection is shared. Saving a different build cannot change
        # which gear pin this one most recently used.
        order_by: [
          desc: fragment("(? -> ? ->> 'sequence')::bigint", c.loadouts, type(^plan["id"], :string)),
          asc: c.gear_revision
        ],
        limit: 1,
        select: c.gear_revision
    )
  end

  def store(%Scope{user: %{id: owner}} = scope, %__MODULE__{user_id: owner} = collection) when is_binary(owner) do
    persist(scope, collection)
  end

  def store(_, _), do: {:error, :unavailable}

  defp persist(scope, %__MODULE__{version: 0} = collection) do
    now = DateTime.utc_now(:microsecond)

    row = %{
      user_id: scope.user.id,
      gear_revision: collection.gear_revision,
      version: 1,
      items: stored_items(collection.items),
      loadouts: collection.loadouts,
      inserted_at: now,
      updated_at: now
    }

    case Repo.insert_all(__MODULE__, [row], on_conflict: :nothing, log: false) do
      {1, _} -> {:ok, %{collection | version: 1}}
      _ -> {:error, :stale}
    end
  end

  defp persist(scope, collection) do
    query =
      from c in __MODULE__,
        where:
          c.user_id == ^scope.user.id and
            c.gear_revision == ^collection.gear_revision and c.version == ^collection.version

    update = [
      set: [
        items: stored_items(collection.items),
        loadouts: collection.loadouts,
        updated_at: DateTime.utc_now(:microsecond)
      ],
      inc: [version: 1]
    ]

    case Repo.update_all(query, update, log: false) do
      {1, _} -> {:ok, %{collection | version: collection.version + 1}}
      _ -> {:error, :stale}
    end
  end
end
