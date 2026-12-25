defmodule Yap.Explore do
  @moduledoc """
  Account-only equipment and calculations for an acknowledged build revision.
  The planner's Gear targets, share snapshots and native export are independent.
  """
  import Ecto.Query
  alias Yap.{Builds, Calculations, Gear, Repo, Trees}
  alias Yap.Builds.{Build, Plan}
  alias Yap.Calculations.Equipment
  alias Yap.Explore.{Collection, Routing}
  alias Yap.Gear.Picker
  alias Yap.Users.Scope

  @derive {Inspect, only: [:version, :revision]}
  defstruct [:owner, :plan, :version, :revision, :items, :slots, :level, :viper_level, :uses]

  def open(%Scope{user: %{id: owner}} = scope, id) when is_binary(owner) do
    with %{} = plan <- Builds.load(scope, id),
         {:ok, tree} <- Trees.fetch(plan["revision"]),
         {:ok, _} <- Plan.validate(tree, plan),
         %Collection{} = collection <- Collection.load(scope, plan),
         {:ok, _} <- Picker.fetch(plan["version"], collection.gear_revision) do
      {:ok, workspace(plan, collection)}
    else
      nil -> {:error, :unavailable}
      _ -> {:error, :invalid}
    end
  end

  def open(_, _), do: {:error, :unavailable}

  defp workspace(plan, collection) do
    loadout = collection.loadouts[plan["id"]] || %{}
    uses = for {_, profile} <- collection.loadouts, id <- Enum.uniq(Map.values(profile["slots"])), do: id

    %__MODULE__{
      owner: collection.user_id,
      revision: collection.gear_revision,
      version: collection.version,
      plan: Plan.without_notes(plan),
      items: collection.items,
      uses: Enum.frequencies(uses),
      slots: loadout["slots"] || %{},
      level: loadout["level"] || 100,
      viper_level: loadout["viper_level"]
    }
  end

  def snapshot(workspace, :current), do: workspace.plan

  def snapshot(workspace, index) when is_integer(index) and index >= 0,
    do: Enum.at(workspace.plan["milestones"] || [], index)

  def snapshot(_, _), do: nil

  def sets(workspace, at) do
    with %{} = state <- snapshot(workspace, at),
         {:ok, tree} <- Trees.fetch(workspace.plan["revision"]) do
      if Map.has_key?(state["allocated"], tree.choices["manifold"]), do: ~w(1 2 3), else: ~w(1 2)
    else
      _ -> []
    end
  end

  def equipment(workspace, set) do
    items = for slot <- Equipment.slots(set), id = workspace.slots[slot], into: %{}, do: {slot, workspace.items[id]}
    %{level: workspace.level, items: items}
  end

  def report(%Scope{user: %{id: owner}}, %__MODULE__{owner: owner} = workspace, at, set) when is_binary(owner) do
    with {:ok, input} <- Calculations.prepare_saved(workspace, at, set) do
      {:ok, Calculations.evaluate(input)}
    end
  end

  def report(_, _, _, _), do: {:error, :unavailable}

  @doc "Preview one swap, rechecking even the other sets that depend on the same item. No writes."
  def preview(
        %Scope{user: %{id: owner}},
        %__MODULE__{owner: owner} = workspace,
        {:save, _, _, slot, at, set} = action
      )
      when is_binary(owner) and is_binary(slot) do
    with {:ok, updated} <- change_equipment(workspace, action) do
      branches = sets(workspace, at)

      Enum.reduce_while([set | List.delete(branches, set)], {:ok, []}, fn branch, {:ok, acc} ->
        if branch == set or equipment(updated, branch) != equipment(workspace, branch) do
          with {:ok, previous} <- Calculations.prepare_saved(workspace, at, branch),
               {:ok, next} <- Calculations.with_equipment(previous, equipment(updated, branch)) do
            diff = Yap.Calculations.Difference.between(Calculations.evaluate(previous), Calculations.evaluate(next))
            {:cont, {:ok, acc ++ [diff]}}
          else
            _ -> {:halt, {:error, :invalid}}
          end
        else
          {:cont, {:ok, acc}}
        end
      end)
    end
  end

  def preview(_, _, _), do: {:error, :unavailable}

  @doc "Check the owner and both revisions on either side of the search, without holding database locks during it."
  def routes(scope, expected, at, goal) do
    with {:ok, ws} <- transact(scope, expected, fn plan, collection -> {:ok, workspace(plan, collection)} end),
         {:ok, results} <- Routing.run(ws, at, goal) do
      transact(scope, ws, fn _, _ -> {:ok, results} end)
    end
  end

  def replacement(scope, expected, %Routing{} = proposal) do
    with {:ok, ws} <- transact(scope, expected, fn plan, collection -> {:ok, workspace(plan, collection)} end) do
      Routing.replacement(ws, proposal)
    end
  end

  @doc "Save only a server-held proposal. Private equipment is referenced separately from the copy."
  def apply_route(scope, expected, %Routing{} = proposal, action) do
    transact(scope, expected, fn plan, collection ->
      ws = workspace(plan, collection)

      if proposal.source == Routing.source(ws) do
        save_route(scope, plan, collection, proposal, action)
      else
        {:error, :stale}
      end
    end)
  end

  defp save_route(scope, plan, collection, proposal, {:copy, name}) when is_binary(name) do
    copy =
      plan
      |> Routing.project(proposal, :copy)
      |> Map.merge(%{"name" => name, "id" => Ecto.UUID.generate(), "sequence" => 0})

    profile = Map.get(collection.loadouts, plan["id"], %{"slots" => %{}}) |> Map.put("sequence", 1)
    cloned = Map.put(collection.loadouts, copy["id"], profile)

    with {:ok, 1} <- Builds.save(scope, copy),
         {:ok, _} <- Collection.store(scope, %{collection | loadouts: cloned}) do
      {:ok, copy["id"]}
    end
  end

  defp save_route(scope, plan, collection, proposal, :replace) do
    next = Routing.project(plan, proposal, :replace)

    if next == plan do
      {:error, :unchanged}
    else
      with {:ok, sequence} <- Builds.save(scope, next) do
        ws = workspace(%{next | "sequence" => sequence}, collection)
        undo = %Routing{source: Routing.source(ws), tree: Routing.current_tree(plan), at: :current}
        {:ok, {ws, undo}}
      end
    end
  end

  defp save_route(_, _, _, _, _), do: {:error, :invalid}

  # A build can lose its third weapon set or move to another Gear revision.
  # The player can explicitly release a stranded item without editing a guide.
  def change(scope, workspace, {:release, id}) when is_binary(id) do
    transact(scope, workspace, fn plan, collection ->
      profiles =
        Map.new(collection.loadouts, fn {build, profile} ->
          slots = Map.reject(profile["slots"], fn {_, key} -> key == id end)
          {build, %{profile | "slots" => slots}}
        end)

      with true <- profiles != collection.loadouts,
           {:ok, saved} <- Collection.store(scope, %{collection | loadouts: profiles}) do
        {:ok, workspace(plan, saved)}
      else
        false -> {:error, :invalid}
        error -> error
      end
    end)
  end

  def change(scope, workspace, action) do
    transact(scope, workspace, fn plan, collection ->
      current = workspace(plan, collection)

      with :ok <- removable(collection, action),
           :ok <- capacity(collection, action),
           {:ok, updated} <- change_equipment(current, action),
           profile = %{
             "slots" => updated.slots,
             "level" => updated.level,
             "viper_level" => updated.viper_level,
             "sequence" => plan["sequence"]
           },
           profiles = Map.put(collection.loadouts, plan["id"], profile),
           {:ok, saved} <- Collection.store(scope, %{collection | items: updated.items, loadouts: profiles}) do
        {:ok, workspace(plan, saved)}
      end
    end)
  end

  # Re-read both records under a lock. A stale browser cannot overwrite a
  # newer selection or accidentally update a guide it no longer previews.
  defp transact(%Scope{user: %{id: owner}} = scope, %__MODULE__{owner: owner} = expected, fun) when is_binary(owner) do
    Repo.transact(fn ->
      lock =
        from b in Build,
          where: b.id == ^expected.plan["id"] and b.user_id == ^owner,
          lock: "FOR UPDATE",
          select: b.sequence

      expected_seq = expected.plan["sequence"]

      with ^expected_seq <- Repo.one(lock),
           %{} = plan <- Builds.load(scope, expected.plan["id"]),
           %Collection{} = collection <- Collection.load(scope, plan, lock: true),
           true <- collection.gear_revision == expected.revision and collection.version == expected.version do
        fun.(plan, collection)
      else
        _ -> {:error, :stale}
      end
    end)
  end

  defp transact(_, _, _), do: {:error, :unavailable}

  defp removable(collection, {:delete, id}) do
    if Enum.any?(collection.loadouts, fn {_, profile} -> id in Map.values(profile["slots"]) end) do
      {:error, :equipped}
    else
      :ok
    end
  end

  defp removable(_, _), do: :ok

  defp capacity(collection, {op, nil, _, _, _, _}) when op in [:save, :spare] and map_size(collection.items) >= 300,
    do: {:error, :full}

  defp capacity(_, _), do: :ok

  defp change_equipment(workspace, {:level, level}) when level in 1..100, do: {:ok, %{workspace | level: level}}

  defp change_equipment(workspace, {:viper_level, level}) when is_nil(level) or level in 1..20,
    do: {:ok, %{workspace | viper_level: level}}

  defp change_equipment(workspace, {op, instance, raw, slot, at, set}) when op in [:save, :spare] do
    key = instance || Ecto.UUID.generate()

    with true <- is_nil(instance) or Map.has_key?(workspace.items, key),
         {:ok, gear} <- Gear.fetch(workspace.revision),
         {:ok, item} <- Equipment.validate(gear, raw),
         true <- is_nil(instance) or item["item"] == workspace.items[key]["item"] do
      updated = %{workspace | items: Map.put(workspace.items, key, item)}

      case op do
        :save ->
          change_equipment(updated, {:equip, key, slot, at, set})

        :spare ->
          with {:ok, picker} <- Picker.fetch(workspace.plan["version"], workspace.revision),
               %{slots: permitted} <- Equipment.catalogue_item(picker, item["item"]),
               true <- slot in Equipment.slots(set) and slot in permitted and set in sets(workspace, at) do
            {:ok, updated}
          else
            _ -> {:error, :invalid}
          end
      end
    else
      _ -> {:error, :invalid}
    end
  end

  defp change_equipment(workspace, {:equip, key, slot, at, set}) do
    with true <- set in sets(workspace, at) and slot in Equipment.slots(set),
         %{"item" => item} <- workspace.items[key],
         {:ok, picker} <- Picker.fetch(workspace.plan["version"], workspace.revision),
         %{slots: permitted} <- Equipment.catalogue_item(picker, item),
         true <- slot in permitted do
      slots = Map.put(workspace.slots, slot, key)

      if Enum.all?(~w(1 2 3), fn branch ->
           ids = slots |> Map.take(Equipment.slots(branch)) |> Map.values()
           Enum.uniq(ids) == ids
         end) do
        {:ok, %{workspace | slots: slots}}
      else
        {:error, :duplicate}
      end
    else
      _ -> {:error, :invalid}
    end
  end

  defp change_equipment(workspace, {:unequip, slot}) do
    if Map.has_key?(workspace.slots, slot) do
      {:ok, %{workspace | slots: Map.delete(workspace.slots, slot)}}
    else
      {:error, :invalid}
    end
  end

  defp change_equipment(workspace, {:delete, key}) do
    if Map.has_key?(workspace.items, key) do
      {:ok, %{workspace | items: Map.delete(workspace.items, key)}}
    else
      {:error, :invalid}
    end
  end

  defp change_equipment(_, _), do: {:error, :invalid}
end
