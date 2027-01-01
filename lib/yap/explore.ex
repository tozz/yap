defmodule Yap.Explore do
  @moduledoc """
  Account-only equipment and calculations for an acknowledged build revision.
  The planner's Gear targets, share snapshots and native export are independent.
  """
  import Ecto.Query
  alias Yap.{Builds, Calculations, Gems, Repo, Trees}
  alias Yap.Builds.{Build, Plan}
  alias Yap.Calculations.{Equipment, Interactions}
  alias Yap.Calculations.Mechanics.Release
  alias Yap.Calculations.Synergies.Links

  alias Yap.Explore.{
    Availability,
    Collection,
    CombatProfile,
    Comparison,
    Discovery,
    Goals,
    Improvement,
    Leveling,
    Routing,
    Synergies,
    Transitions,
    Trial,
    WeaponSets
  }

  alias Yap.Gear.Picker
  alias Yap.Users.Scope
  alias Yap.Stash.Season

  @derive {Inspect, only: [:version, :revision]}
  defstruct [
    :owner,
    :stash,
    :plan,
    :version,
    :revision,
    :items,
    :slots,
    :level,
    :viper_level,
    :squire_skill,
    :uses,
    goals: %Goals{},
    availability: %Availability{}
  ]

  def open(%Scope{user: %{id: owner}} = scope, id) when is_binary(owner) do
    with {plan, data, version} <- Builds.load_for_explore(scope, id),
         {:ok, tree} <- Trees.fetch(plan["revision"]),
         {:ok, _} <- Plan.validate(tree, plan),
         %Collection{} = collection <- Collection.load(scope, plan),
         {:ok, _} <- Picker.fetch(plan["version"], collection.gear_revision) do
      {:ok, workspace(plan, collection, %Goals{data: data, version: version})}
    else
      nil -> {:error, :unavailable}
      _ -> {:error, :invalid}
    end
  end

  def open(_, _), do: {:error, :unavailable}

  defp workspace(plan, collection, goals) do
    loadout = collection.loadouts[plan["id"]] || %{}
    uses = for {_, profile} <- collection.loadouts, id <- Enum.uniq(Map.values(profile["slots"])), do: id
    {:ok, picker} = Picker.fetch(plan["version"], collection.gear_revision)

    %__MODULE__{
      owner: collection.user_id,
      stash: collection.stash,
      revision: collection.gear_revision,
      version: collection.version,
      plan: Plan.without_notes(plan),
      goals: goals,
      availability: Availability.restore(picker, goals.data["availability"]),
      items: Collection.items_for_plan(collection, plan),
      uses: Enum.frequencies(uses),
      slots: loadout["slots"] || %{},
      level: loadout["level"] || 100,
      viper_level: loadout["viper_level"],
      squire_skill: loadout["squire_skill"]
    }
  end

  def snapshot(workspace, :current), do: workspace.plan

  def snapshot(workspace, index) when is_integer(index) and index >= 0,
    do: Enum.at(workspace.plan["milestones"] || [], index)

  def snapshot(_, _), do: nil

  def sets(workspace, at) do
    with %{} = state <- snapshot(workspace, at),
         {:ok, tree} <- Trees.fetch(workspace.plan["revision"]) do
      with key <- tree.choices["manifold"],
           true <- Map.has_key?(state["allocated"], key),
           {:ok, gear} <- Release.fetch(tree, workspace.revision, workspace.plan["gem_revision"]),
           true <- Release.passive?(gear, key, tree.nodes[key]["skill"]) do
        ~w(1 2 3)
      else
        _ -> ~w(1 2)
      end
    else
      _ -> []
    end
  end

  def equipment(workspace, set) do
    instances = Map.take(workspace.slots, Equipment.slots(set))
    items = Map.new(instances, fn {slot, id} -> {slot, workspace.items[id]} end)
    %{level: workspace.level, items: items, instances: instances}
  end

  def report(%Scope{user: %{id: owner}}, %__MODULE__{owner: owner} = workspace, at, set) when is_binary(owner) do
    with {:ok, input} <- Calculations.prepare_saved(workspace, at, set) do
      {:ok, Calculations.evaluate(input)}
    end
  end

  def report(_, _, _, _), do: {:error, :unavailable}

  def character(%Scope{user: %{id: owner}} = scope, %__MODULE__{owner: owner} = ws, at, set) when is_binary(owner) do
    with :ok <- inventory_version(scope, ws),
         {:ok, input} <- Calculations.prepare_saved(ws, at, set) do
      report = Calculations.evaluate(input)
      {:ok, report, project_encounter(ws, at, input, report, %{})}
    end
  end

  def character(_, _, _, _), do: {:error, :unavailable}

  def encounter(scope, workspace, at, set, params, focus \\ nil)

  def encounter(%Scope{user: %{id: owner}} = scope, %__MODULE__{owner: owner} = ws, at, set, params, focus)
      when is_binary(owner) and is_map(params) do
    with :ok <- inventory_version(scope, ws),
         true <- set in sets(ws, at),
         {:ok, input} <- Calculations.prepare_saved(ws, at, set) do
      {:ok, project_encounter(ws, at, input, Calculations.evaluate(input), params, focus)}
    else
      {:error, :stale} = stale -> stale
      _ -> {:error, :unavailable}
    end
  end

  def encounter(_, _, _, _, _, _), do: {:error, :unavailable}

  # Generated previews have no saved revision. CharacterPlan verifies
  # their inventory separately before projecting the proposed loadout.
  defp inventory_version(_, %{plan: %{"sequence" => 0}}), do: :ok

  defp inventory_version(scope, ws) do
    query =
      from b in Build,
        left_join: c in Collection,
        on: c.user_id == b.user_id and c.stash_id == b.stash_id and c.gear_revision == ^ws.revision,
        where:
          b.id == ^ws.plan["id"] and b.user_id == ^scope.user.id and b.stash_id == ^ws.stash.id and
            b.sequence == ^ws.plan["sequence"] and
            coalesce(c.version, 0) == ^ws.version

    # A previously empty build can acquire its first loadout on a newer
    # export without changing either the guide or the old collection.
    if Repo.exists?(query) and Collection.revision_for(scope, ws.stash.id, ws.plan) == ws.revision do
      :ok
    else
      {:error, :stale}
    end
  end

  defp project_encounter(ws, at, input, report, params, focus \\ nil) do
    case Gems.fetch(input.scaling_revision) do
      {:ok, %{"gems" => gems}} ->
        rows = snapshot(ws, at)["skills"] || []

        opts = [
          scenario: Interactions.scenario(params["scenario"]),
          params: params,
          squire: ws.squire_skill,
          fight: if(is_nil(focus) and ws.plan["sequence"] != 0, do: :equipped, else: focus),
          other_sets: fn -> other_sets(ws, at, input.weapon_set, rows) end
        ]

        Interactions.project(input, report, rows, gems, opts)

      _ ->
        nil
    end
  end

  # Loaded on demand for a dedicated setup weapon. Never take the
  # receiving weapon from Gear targets or from another milestone.
  defp other_sets(ws, at, current, rows) do
    inactive = rows -- Links.active(rows, current)

    sets(ws, at)
    |> Stream.reject(&(&1 == current))
    |> Stream.flat_map(fn set ->
      with true <- Map.has_key?(ws.slots, "main" <> set),
           [_ | _] = assigned <- Links.active(inactive, set),
           {:ok, input} <- Calculations.prepare_saved(ws, at, set) do
        [{input, Calculations.evaluate(input), Enum.map(assigned, & &1["id"])}]
      else
        _ -> []
      end
    end)
  end

  def discover(scope, workspace, at, set, outcome \\ nil, selections \\ %{})

  def discover(%Scope{user: %{id: owner}} = scope, %__MODULE__{owner: owner} = ws, at, set, outcome, selections)
      when is_binary(owner) and is_map(selections) do
    with :ok <- inventory_version(scope, ws), do: Discovery.find(ws, at, set, outcome, selections)
  end

  def discover(_, _, _, _, _, _), do: {:error, :unavailable}

  @doc "Preview one swap, rechecking even the other sets that depend on the same item. No writes."
  def preview(
        %Scope{user: %{id: owner}} = scope,
        %__MODULE__{owner: owner} = workspace,
        {:save, _, _, slot, at, set} = action
      )
      when is_binary(owner) and is_binary(slot) do
    with :ok <- inventory_version(scope, workspace),
         {:ok, updated} <- change_equipment(workspace, action) do
      branches = sets(workspace, at)

      Enum.reduce_while([set | List.delete(branches, set)], {:ok, []}, fn branch, {:ok, acc} ->
        if branch == set or equipment(updated, branch) != equipment(workspace, branch) do
          with {:ok, previous} <- Calculations.prepare_saved(workspace, at, branch),
               checked = update_in(updated.items[updated.slots[slot]], &Equipment.measured(previous.gear, &1)),
               {:ok, next} <- Calculations.with_equipment(previous, equipment(checked, branch)) do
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

  def save_goal(scope, workspace, at, goal, edit \\ :targets),
    do: change_goals(scope, workspace, at, {:edit, goal, edit})

  @doc "Open progression previews depend on this build's goals, allowances and item rules."
  def subscribe_planning(%Scope{user: %{id: owner}}, %__MODULE__{owner: owner} = ws) when is_binary(owner) do
    Phoenix.PubSub.subscribe(Yap.PubSub, planning_topic(ws))
  end

  defp planning_topic(ws), do: "explore:#{ws.owner}:#{ws.plan["id"]}"

  defp notify_planning({:ok, ws} = result, expected) do
    if ws.goals != expected.goals do
      Phoenix.PubSub.broadcast_from(Yap.PubSub, self(), planning_topic(ws), :planning_changed)
    end

    result
  end

  defp notify_planning(error, _), do: error

  def change_goals(scope, expected, at, action) do
    transact(scope, expected, fn plan, _, ws ->
      with %{} = state <- snapshot(ws, at),
           {:ok, tree} <- Trees.fetch(plan["revision"]),
           {:ok, data} <- Goals.change(ws, tree, state, action),
           {:ok, goals} <- Goals.store(scope, plan, ws.goals, data) do
        {:ok, %{ws | goals: goals}}
      else
        nil -> {:error, :invalid}
        error -> error
      end
    end)
    |> notify_planning(expected)
  end

  def availability(scope, expected, action) do
    transact(scope, expected, fn plan, _, ws ->
      with {:ok, picker} <- Picker.fetch(plan["version"], ws.revision),
           {:ok, rules} <- Availability.change(scope, picker, ws.availability, action),
           data = Availability.store(ws.goals.data, ws.revision, rules),
           {:ok, goals} <- store_goals(scope, plan, ws.goals, data) do
        {:ok, %{ws | goals: goals, availability: rules}}
      end
    end)
    |> notify_planning(expected)
  end

  @doc "Check the owner and all revisions around the search, without holding database locks during it."
  def routes(scope, expected, at, goal, set \\ "1") do
    checked_search(scope, expected, &Routing.run(&1, at, goal, set))
  end

  def progression(scope, expected, at) do
    checked_search(scope, expected, fn ws -> Routing.exclusive(fn -> Leveling.generate(ws, at) end) end)
  end

  def transition(scope, expected, from, to, set) do
    checked_search(scope, expected, fn ws ->
      Routing.exclusive(fn -> Transitions.run(ws, from, to, set) end)
    end)
  end

  def check_spirit(scope, expected, result, readings) do
    transact(scope, expected, fn _, _, _ -> {:ok, Transitions.verify(result, readings)} end)
  end

  def insert_progression(scope, expected, %Leveling{} = proposal, choices, index) do
    transact(scope, expected, fn plan, collection, ws ->
      with :ok <- Availability.ready(ws.availability),
           :ok <- Leveling.confirm(ws, proposal),
           {:ok, next, undo} <- Leveling.insert(plan, proposal, choices, index),
           {:ok, updated} <- save_plan(scope, next, collection, ws.goals) do
        # Progression does not replace a Routes goal. Deferring a branch here
        # would also hide targets on an existing milestone with the same tree.
        applied(updated, ws.goals, undo)
      end
    end)
    |> Season.notify(scope)
  end

  @doc "Find measured improvements on the selected snapshot without changing the saved build."
  def improve(scope, expected, at, set, options) do
    checked_search(scope, expected, &Improvement.run(&1, at, set, options))
  end

  @doc "Check what each weapon set can use and which effects change on a swap."
  def weapon_sets(scope, expected, at, params) do
    checked_search(scope, expected, fn ws ->
      Yap.Gems.Scaling.with_cache(fn -> WeaponSets.run(ws, at, params) end)
    end)
  end

  def preview_sets(scope, expected, at, params, action) do
    checked_search(scope, expected, fn ws ->
      Routing.exclusive(fn -> WeaponSets.preview(ws, at, params, action) end)
    end)
  end

  @doc "Compare two combat sequences without saving changes to inventory, targets or passives."
  def combat(scope, expected, at, set, source, params) do
    checked_search(scope, expected, fn ws ->
      Gems.Scaling.with_cache(fn -> Yap.Explore.Combat.run(ws, at, set, source, params) end)
    end)
  end

  def save_combat(scope, expected, at, set, params) do
    transact(scope, expected, fn plan, _, ws ->
      with :ok <- Availability.ready(ws.availability),
           {:ok, data} <- CombatProfile.change(ws, at, set, params),
           {:ok, goals} <- store_goals(scope, plan, ws.goals, data) do
        {:ok, %{ws | goals: goals}}
      end
    end)
  end

  def copy_sets(scope, expected, %WeaponSets{} = proposal, name) when is_binary(name) do
    transact(scope, expected, fn plan, collection, ws ->
      with true <- Plan.valid_name?(name) or {:error, :invalid},
           {:ok, copy} <- Routing.exclusive(fn -> WeaponSets.confirm(ws, proposal, plan) end) do
        trial = %Trial{scenario: :improve, swaps: proposal.swaps}
        persist_copy(scope, collection, ws, copy, name, trial, Goals.for_snapshot(ws.goals, copy, proposal.at))
      end
    end)
    |> Season.notify(scope)
  end

  def copy_sets(_, _, _, _), do: {:error, :invalid}

  @doc "Check each way of playing a skill against the selected equipment and sockets."
  def synergies(scope, expected, at, set, topic, scenario) do
    checked_search(scope, expected, &Synergies.run(&1, at, set, topic, scenario))
  end

  # Try the active skills in order under one pair of revision checks.
  def skill_suggestion(scope, expected, at, set, scenario) do
    case checked_search(scope, expected, &Synergies.suggestion(&1, at, set, scenario)) do
      {:ok, suggestion} -> suggestion
      {:error, :stale} -> :stale
      _ -> nil
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> nil
  end

  @doc "Recheck the proposed skill loadout under lock and save it only on a private copy."
  def copy_skills(scope, expected, %Synergies{} = proposal, name) when is_binary(name) do
    transact(scope, expected, fn plan, collection, ws ->
      with true <- Plan.valid_name?(name) or {:error, :invalid},
           {:ok, copy} <- Synergies.confirm(ws, proposal, plan) do
        persist_copy(scope, collection, ws, copy, name, nil, Goals.for_snapshot(ws.goals, copy, proposal.at))
      end
    end)
    |> Season.notify(scope)
  end

  def copy_skills(_, _, _, _), do: {:error, :invalid}

  @doc "Compare a reviewed source on both sides of a replan. No inventory or build writes."
  def compare_item(scope, expected, at, set, outcome, role, choice, selections \\ %{}) do
    checked_search(scope, expected, &Comparison.run(&1, at, set, outcome, role, Map.put(selections, role, choice)))
  end

  defp checked_search(scope, expected, search) do
    with {:ok, ws} <- transact(scope, expected, fn _, _, ws -> {:ok, ws} end),
         :ok <- Availability.ready(ws.availability),
         {:ok, results} <- search.(ws) do
      transact(scope, ws, fn _, _, _ -> {:ok, results} end)
    end
  end

  def replacement(scope, expected, %Routing{} = proposal) do
    confirm_route(scope, expected, proposal, :replace)
  end

  def confirm_route(scope, expected, %Routing{} = proposal, action) when action in [:copy, :replace, :milestone] do
    with {:ok, ws} <- transact(scope, expected, fn _, _, ws -> {:ok, ws} end),
         true <- proposal.source == Routing.source(ws) or {:error, :stale},
         :ok <- Availability.validate(ws, proposal, action) do
      cond do
        action == :milestone and not is_nil(proposal.trial) -> {:error, :invalid}
        match?(%Trial{scenario: :improve}, proposal.trial) -> confirm_improvement(proposal, action)
        proposal.trial -> Comparison.confirm(ws, proposal, action)
        action == :replace -> Routing.replacement(ws, proposal)
        true -> {:ok, proposal}
      end
    end
  end

  defp confirm_improvement(%{trial: %{copy?: true}} = proposal, :copy), do: {:ok, proposal}
  defp confirm_improvement(%{trial: %{replace?: true}} = proposal, :replace), do: {:ok, proposal}
  defp confirm_improvement(_, _), do: {:error, :invalid}

  @doc "Save only a server-held proposal. Private equipment is referenced separately from the copy."
  def apply_route(scope, expected, %Routing{} = proposal, action) do
    transact(scope, expected, fn plan, collection, ws ->
      with true <- proposal.source == Routing.source(ws) or {:error, :stale},
           true <- Trial.allowed?(proposal.trial, action) or {:error, :invalid},
           :ok <- Availability.validate(ws, proposal, action) do
        save_route(scope, plan, collection, ws, proposal, action)
      end
    end)
    |> Season.notify(scope)
  end

  defp save_route(scope, plan, collection, ws, proposal, {:copy, name}) when is_binary(name) do
    copy =
      %{ws | plan: plan}
      |> Routing.project(proposal, :copy)
      |> Trial.copy_gear(proposal.trial, collection.gear_revision)

    persist_copy(scope, collection, ws, copy, name, proposal.trial, route_goals(ws.goals, copy, proposal))
  end

  defp save_route(scope, plan, collection, %{goals: goals}, proposal, action)
       when action in [:replace, :clear_weights] do
    next = Routing.project(plan, proposal, :replace)

    if next == plan do
      {:error, :unchanged}
    else
      weights = if action == :clear_weights, do: goals.data["weights"]
      data = route_goals(goals, next, proposal)
      data = if weights, do: Map.put(data, "weights", %{}), else: data

      with {:ok, saved} <- store_goals(scope, plan, goals, data),
           {:ok, ws} <- save_plan(scope, next, collection, saved) do
        applied(ws, goals, %{tree: Routing.current_tree(plan), weights: weights})
      end
    end
  end

  defp save_route(scope, plan, collection, %{goals: goals} = ws, proposal, {:milestone, title, index}) do
    with {:ok, next} <- Routing.insert(plan, proposal, title, index, ws.availability.excluded),
         {:ok, saved} <- store_goals(scope, plan, goals, Goals.for_tree(goals, next, index)),
         {:ok, ws} <- save_plan(scope, next, collection, saved) do
      applied(ws, goals, %{inserted: index, empty: not Map.has_key?(plan, "milestones")})
    end
  end

  defp save_route(_, _, _, _, _, _), do: {:error, :invalid}

  defp persist_copy(scope, collection, ws, draft, name, trial, goals) do
    copy = Map.merge(draft, %{"name" => name, "id" => Ecto.UUID.generate(), "sequence" => 0})
    goals = Map.delete(goals, "combat")

    profile =
      collection.loadouts
      |> Map.get(ws.plan["id"], %{"slots" => %{}})
      |> Trial.copy_equipment(trial)
      |> Map.put("sequence", 1)

    cloned = Map.put(collection.loadouts, copy["id"], profile)

    with {:ok, 1} <- Builds.save_copy(scope, copy, collection.stash_id),
         {:ok, _} <- store_goals(scope, %{copy | "sequence" => 1}, %Goals{}, goals),
         {:ok, _} <- Collection.store(scope, %{collection | loadouts: cloned}) do
      {:ok, copy["id"]}
    end
  end

  # Improve keeps the player's Ascendancy and validates existing pins.
  # A separate, still selectable Routes Ascendancy must stay selectable.
  defp route_goals(goals, _, %{trial: %Trial{scenario: :improve}}), do: goals.data
  defp route_goals(goals, plan, _), do: Goals.for_tree(goals, plan)

  defp applied(ws, previous, undo) do
    deferred = {previous.data["deferred_on"], ws.goals.data["deferred_on"]}
    {:ok, {ws, Map.merge(undo, %{source: Routing.source(ws), deferred: deferred})}}
  end

  defp store_goals(_, _, %{data: data} = goals, data), do: {:ok, goals}
  defp store_goals(scope, plan, goals, data), do: Goals.store(scope, plan, goals, data)

  defp save_plan(scope, plan, collection, goals) do
    with {:ok, sequence} <- Builds.save(scope, plan) do
      {:ok, workspace(%{plan | "sequence" => sequence}, collection, goals)}
    end
  end

  @doc "Undo the most recent tree replacement or milestone insertion on this acknowledged revision."
  def undo_route(scope, expected, undo) do
    transact(scope, expected, fn plan, collection, ws ->
      if undo.source == Routing.source(ws) do
        previous = Routing.restore(plan, undo)
        data = Goals.undo_tree(ws.goals, undo)

        with %Collection{} = restored <- restored_collection(scope, plan, previous, collection),
             {:ok, goals} <- store_goals(scope, plan, ws.goals, data) do
          save_plan(scope, previous, restored, goals)
        else
          nil -> {:error, :unavailable}
          error -> error
        end
      else
        {:error, :stale}
      end
    end)
    |> Season.notify(scope)
  end

  # A build can lose its third weapon set or move to another Gear revision.
  # The player can explicitly release a stranded item without editing a guide.
  def change(scope, workspace, {:release, id}) when is_binary(id) do
    transact(scope, workspace, fn plan, collection, ws ->
      with {:ok, released} <- Collection.release(collection, id),
           {:ok, saved} <- Collection.store(scope, released) do
        {:ok, workspace(plan, saved, ws.goals)}
      end
    end)
    |> Season.notify(scope)
  end

  def change(scope, workspace, action) do
    transact(scope, workspace, fn plan, collection, current ->
      with :ok <- check_change(collection, action),
           {:ok, updated} <- change_equipment(current, action),
           profile = %{
             "slots" => updated.slots,
             "level" => updated.level,
             "viper_level" => updated.viper_level,
             "squire_skill" => updated.squire_skill,
             "sequence" => plan["sequence"]
           },
           profiles = Map.put(collection.loadouts, plan["id"], profile),
           {:ok, saved} <- Collection.store(scope, %{collection | items: updated.items, loadouts: profiles}) do
        {:ok, workspace(plan, saved, current.goals)}
      end
    end)
    |> Season.notify(scope)
  end

  # Re-read both records under a lock. A stale browser cannot overwrite a
  # newer selection or accidentally update a guide it no longer previews.
  defp transact(%Scope{user: %{id: owner}} = scope, %__MODULE__{owner: owner} = expected, fun) when is_binary(owner) do
    Season.transact(scope, fn ->
      lock =
        from b in Build,
          where: b.id == ^expected.plan["id"] and b.user_id == ^owner and b.stash_id == ^expected.stash.id,
          lock: "FOR UPDATE",
          select: {b.sequence, b.goals_version}

      versions = {expected.plan["sequence"], expected.goals.version}

      with ^versions <- Repo.one(lock),
           {plan, data, version} <- Builds.load_for_explore(scope, expected.plan["id"]),
           %Collection{} = collection <- Collection.load(scope, plan, lock: true),
           true <- collection.gear_revision == expected.revision and collection.version == expected.version do
        fun.(plan, collection, workspace(plan, collection, %Goals{data: data, version: version}))
      else
        _ -> {:error, :stale}
      end
    end)
  end

  defp transact(_, _, _), do: {:error, :unavailable}

  # Undo can unpin the first gear targets. Resolve the saved loadout or
  # the latest catalogue just as a fresh open would, under the same lock.
  defp restored_collection(scope, plan, previous, collection) do
    if plan["gear_revision"] == previous["gear_revision"] do
      collection
    else
      Collection.load(scope, previous, lock: true)
    end
  end

  defp check_change(collection, {:delete, id}), do: Collection.removable(collection, id)

  defp check_change(collection, {op, id, _, _, _, _}) when op in [:save, :spare],
    do: Collection.capacity(collection, id)

  defp check_change(_, _), do: :ok

  defp change_equipment(workspace, {:level, level}) when level in 1..100, do: {:ok, %{workspace | level: level}}

  defp change_equipment(workspace, {:viper_level, level}) when is_nil(level) or level in 1..20,
    do: {:ok, %{workspace | viper_level: level}}

  defp change_equipment(workspace, {op, instance, raw, slot, at, set}) when op in [:save, :spare] do
    with {:ok, key, items} <- Collection.put_item(workspace.items, workspace.revision, instance, raw) do
      updated = %{workspace | items: items}

      case op do
        :save ->
          change_equipment(updated, {:equip, key, slot, at, set})

        :spare ->
          with {:ok, picker} <- Picker.fetch(workspace.plan["version"], workspace.revision),
               %{slots: permitted} <- Equipment.catalogue_item(picker, items[key]["item"]),
               true <- slot in Equipment.slots(set) and slot in permitted and set in sets(workspace, at) do
            {:ok, updated}
          else
            _ -> {:error, :invalid}
          end
      end
    end
  end

  defp change_equipment(workspace, {:equip, key, slot, at, set}) do
    with true <- set in sets(workspace, at) and slot in Equipment.slots(set),
         %{"item" => item} <- workspace.items[key],
         {:ok, picker} <- Picker.fetch(workspace.plan["version"], workspace.revision),
         %{slots: permitted} <- Equipment.catalogue_item(picker, item),
         true <- slot in permitted do
      slots = Map.put(workspace.slots, slot, key)

      if Equipment.distinct?(slots) do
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
