defmodule Yap.Explore.Collection do
  @moduledoc """
  Private stash inventory at one exact item revision. A single optimistic
  version protects edits involving both a unique item instance and its slots.
  Only the owner can load a collection. It never enters a guide or a share.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Yap.{GameData, Gear, Repo, Trees}
  alias Yap.Calculations.Equipment
  alias Yap.Calculations.Mechanics.Release
  alias Yap.Gear.Snapshot
  alias Yap.Users.Scope
  alias Yap.Stash.Season

  @primary_key false
  @derive {Inspect, only: [:version]}
  schema "equipment_collections" do
    field :user_id, :binary_id, primary_key: true
    field :stash_id, :binary_id, primary_key: true
    field :stash, :any, virtual: true
    field :gear_revision, :string, primary_key: true
    field :version, :integer, default: 0
    field :items, :map, default: %{}
    field :loadouts, :map, default: %{}
    timestamps(type: :utc_datetime_usec)
  end

  @limit 300
  def limit, do: @limit

  def release(collection, id) do
    profiles =
      Map.new(collection.loadouts, fn {build, profile} ->
        slots = Map.reject(profile["slots"], fn {_, key} -> key == id end)
        {build, %{profile | "slots" => slots}}
      end)

    if profiles != collection.loadouts do
      {:ok, %{collection | loadouts: profiles}}
    else
      {:error, :invalid}
    end
  end

  def removable(collection, id) do
    if Enum.any?(collection.loadouts, fn {_, profile} -> id in Map.values(profile["slots"]) end) do
      {:error, :equipped}
    else
      :ok
    end
  end

  def capacity(%{items: items}, nil) when map_size(items) >= @limit, do: {:error, :full}
  def capacity(_, _), do: :ok

  def put_item(items, revision, instance, raw) do
    with true <- is_nil(instance) or Map.has_key?(items, instance),
         {:ok, gear} <- Gear.fetch(revision),
         {:ok, item} <- Equipment.validate(gear, raw),
         true <- is_nil(instance) or item["item"] == items[instance]["item"] do
      id = instance || Ecto.UUID.generate()
      {:ok, id, Map.put(items, id, item)}
    else
      _ -> {:error, :invalid}
    end
  end

  def list(%Scope{user: %{id: owner}}, %Season{user_id: owner} = stash) when is_binary(owner) do
    Repo.all(from(c in __MODULE__, where: c.user_id == ^owner and c.stash_id == ^stash.id), log: false)
    |> Enum.map(&measurements/1)
  end

  def load(scope, plan, opts \\ []) do
    stash =
      cond do
        plan["id"] -> Season.for_build(scope, plan["id"])
        Keyword.has_key?(opts, :stash_id) -> Season.find(scope, opts[:stash_id])
        true -> Season.active(scope)
      end

    if stash do
      revision = revision_for(scope, stash.id, plan)

      if revision, do: fetch(scope, stash, revision, opts)
    end
  end

  # Compare a running search's inventory snapshot without loading the
  # account's items or parsing their rolls again. A new stash defaults
  # to collection version zero until its first write.
  def current?(%Scope{user: %{id: owner}}, revision, {stash_id, version}) do
    active = from s in Season, where: s.user_id == ^owner and s.id == ^stash_id and s.active

    if is_nil(version) do
      Repo.exists?(active)
    else
      Repo.exists?(
        from s in active,
          left_join: c in __MODULE__,
          on: c.user_id == s.user_id and c.stash_id == s.id and c.gear_revision == ^revision,
          where: coalesce(c.version, 0) == ^version
      )
    end
  end

  def revision_for(scope, stash_id, plan) do
    plan["gear_revision"] || previous(scope, stash_id, plan) || compatible_revision(plan)
  end

  # A build may have sockets before it has any equipment. Prefer their
  # corresponding catalogue on first use, including after a same-patch refresh.
  defp compatible_revision(plan) do
    patch = GameData.patch(plan["version"])
    revision = plan["revision"] || Enum.find(Trees.versions(), &(&1.version == plan["version"]))[:revision]

    with {:ok, tree} <- Trees.fetch(revision),
         {revision, _} <- Release.available_pair(tree, plan["gem_revision"]) do
      revision
    else
      _ -> Gear.latest()[patch]
    end
  end

  defp fetch(scope, stash, revision, opts) do
    query =
      from c in __MODULE__,
        where: c.user_id == ^scope.user.id and c.stash_id == ^stash.id and c.gear_revision == ^revision

    query = if Keyword.get(opts, :lock, false), do: lock(query, "FOR UPDATE"), else: query

    case Repo.one(query, log: false) do
      nil -> %__MODULE__{user_id: scope.user.id, stash_id: stash.id, stash: stash, gear_revision: revision}
      collection -> measurements(%{collection | stash: stash})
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

  # A changed granted skill or keystone can invalidate grouped rolls
  # for one tree even with the same gem and item catalogue.
  def items_for_plan(collection, %{"revision" => tree_id} = plan) when map_size(collection.items) > 0 do
    gems = plan["gem_revision"]

    with {:ok, gear} <- Gear.fetch(collection.gear_revision),
         {:ok, tree} <- Trees.fetch(tree_id),
         {:ok, checked} <- Release.bind(tree, gear, gems),
         true <-
           (is_binary(gems) and gems != gear["repoe_revision"]) or
             checked[:review][:items] != checked[:review][:catalogue_items] do
      Map.new(collection.items, fn {id, item} -> {id, Equipment.measured(checked, item)} end)
    else
      _ -> collection.items
    end
  end

  def items_for_plan(collection, _), do: collection.items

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
  defp stored_items(items), do: Map.new(items, fn {id, entry} -> {id, Equipment.stored(entry)} end)

  # An edit affects the whole stash, so only reject values that the
  # stash catalogue itself cannot validate. A build may use fewer.
  def editable(gear, entry), do: Equipment.measured(gear, entry)

  # A build without guide targets keeps using its own previous pin across
  # catalogue refreshes. Reading a new build never creates a database row.
  defp previous(scope, stash_id, plan) do
    patch = GameData.patch(plan["version"])

    Repo.one(
      from c in __MODULE__,
        join: s in Snapshot,
        on: s.revision == c.gear_revision,
        where:
          c.user_id == ^scope.user.id and c.stash_id == ^stash_id and s.patch == ^patch and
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
    # A transfer reads and removes whole collections. Even a direct save
    # must serialize with that operation, including the first item on a pin.
    Season.transact(scope, fn ->
      case Season.find(scope, collection.stash_id) do
        nil -> {:error, :unavailable}
        _ -> persist(scope, collection)
      end
    end)
  end

  def store(_, _), do: {:error, :unavailable}

  defp persist(scope, %__MODULE__{version: 0} = collection) do
    now = DateTime.utc_now(:microsecond)

    row = %{
      user_id: scope.user.id,
      stash_id: collection.stash_id,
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
          c.user_id == ^scope.user.id and c.stash_id == ^collection.stash_id and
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
