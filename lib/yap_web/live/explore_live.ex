defmodule YapWeb.ExploreLive do
  use YapWeb, :live_view

  alias Yap.{Explore, Trees}
  alias Yap.Calculations.{Equipment, Mechanics}
  alias Yap.Gear.Picker

  alias YapWeb.ExploreLive.{
    CombatPanel,
    Discover,
    Encounter,
    Estimates,
    Finder,
    Improve,
    Inventory,
    ItemRules,
    Passives,
    Progression,
    Results,
    SetPlanner
  }

  import YapWeb.ExploreLive.Results, only: [numeral: 1, slot_name: 1]

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket) do
      Yap.Stash.Season.subscribe(socket.assigns.current_scope)
      Trees.subscribe()
    end

    case Explore.open(socket.assigns.current_scope, id) do
      {:ok, workspace} ->
        if connected?(socket), do: Explore.subscribe_planning(socket.assigns.current_scope, workspace)

        {:ok,
         assign(socket,
           workspace: workspace,
           stash_name: workspace.stash.name,
           page_title: "Explore · " <> workspace.plan["name"],
           at: :current,
           stage_edits: %{},
           last_transition: nil,
           rules_error: nil,
           improve_settings: %{},
           synergy_settings: %{},
           set_settings: %{},
           undo: nil,
           slot: nil,
           stale: false
         )}

      {:error, _} ->
        {:ok,
         redirect(put_flash(socket, :error, "This account build or its game data is unavailable."), to: ~p"/builds")}
    end
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    workspace = socket.assigns.workspace
    plan = workspace.plan

    if Ecto.UUID.cast(id) == {:ok, plan["id"]} do
      stale =
        socket.assigns.stale or (Map.has_key?(params, "sequence") and params["sequence"] != to_string(plan["sequence"]))

      at = if stale, do: :current, else: snapshot_index(workspace, params["milestone"])

      view =
        case params["view"] do
          "routes" -> :routes
          "progression" -> :progression
          "transitions" -> :transitions
          "discover" -> :discover
          "improve" -> :improve
          "sets" -> :sets
          "combat" -> :combat
          _ -> :equipment
        end

      outcome = parse_outcome(params["outcome"])

      destination =
        cond do
          view != :transitions -> nil
          Map.has_key?(params, "to") -> snapshot_index(workspace, params["to"])
          is_integer(at) and not is_nil(Explore.snapshot(workspace, at + 1)) -> at + 1
          true -> :current
        end

      settings =
        if view in [:equipment, :improve, :combat] or (view == :discover and outcome == :skills) do
          socket.assigns.improve_settings
        else
          %{}
        end

      {:noreply,
       socket
       |> assign(stale: stale, view: view, destination: destination, outcome: outcome, improve_settings: settings)
       |> refresh(at, params["set"])}
    else
      {:noreply, redirect(socket, to: ~p"/builds/#{id}/explore")}
    end
  end

  @impl true
  def handle_event(_, _, %{assigns: %{stale: true}} = socket), do: {:noreply, socket}

  def handle_event("unequip-excluded", %{"slot" => slot}, socket) do
    if slot in Explore.Availability.worn_exclusions(socket.assigns.workspace) do
      change_rules(socket, {:unequip, slot})
    else
      {:noreply, socket}
    end
  end

  def handle_event("item-rule", params, socket), do: change_rules(socket, ItemRules.action(params))

  def handle_event("sets", %{"set" => set}, socket) do
    {:noreply, select(socket, "sets", socket.assigns.at, set)}
  end

  def handle_event("transitions", _, %{assigns: %{last_transition: {at, to, set}}} = socket) do
    {:noreply, select(socket, :transitions, at, set, to)}
  end

  def handle_event("transition-review", %{"view" => view}, %{assigns: %{view: :transitions} = s} = socket)
      when view in ["sets", "equipment"] do
    {:noreply, select(socket, view, s.destination, s.set)}
  end

  def handle_event(view, _, socket)
      when view in ~w(equipment routes progression transitions discover improve sets combat) do
    {:noreply, select(socket, view, socket.assigns.at, socket.assigns.set)}
  end

  def handle_event("undo-route", _, %{assigns: %{undo: %{} = undo}} = socket) do
    case Explore.undo_route(socket.assigns.current_scope, socket.assigns.workspace, undo) do
      {:ok, ws} ->
        message =
          case undo do
            %{count: count} when count > 1 -> "#{count} milestones removed."
            %{inserted: _} -> "Milestone removed."
            _ -> "Previous tree restored."
          end

        {:noreply,
         socket
         |> revised(ws, nil)
         |> put_flash(:info, message)}

      {:error, :stale} when is_map_key(undo, :count) ->
        refresh_milestones(socket, "The milestones are still saved. Try Undo again.")

      {:error, :stale} ->
        {:noreply, assign(socket, stale: true)}

      _ ->
        {:noreply, put_flash(socket, :error, "Could not undo that change.")}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, put_flash(socket, :error, "Could not undo that change. Please try again.")}
  end

  def handle_event("snapshot", %{"at" => value}, socket) do
    at = snapshot_index(socket.assigns.workspace, value)
    {:noreply, select(assign(socket, last_transition: nil), socket.assigns.view, at, socket.assigns.set)}
  end

  def handle_event(
        "transition-snapshots",
        %{"at" => start, "to" => finish},
        %{assigns: %{view: :transitions} = s} = socket
      ) do
    at = snapshot_index(s.workspace, start)
    to = snapshot_index(s.workspace, finish)
    {:noreply, select(socket, :transitions, at, s.set, to)}
  end

  def handle_event("set", %{"set" => set}, socket) do
    {:noreply, select(socket, socket.assigns.view, socket.assigns.at, set, socket.assigns.destination)}
  end

  def handle_event("improve-skills", _, %{assigns: %{view: :improve, skill_option: %{} = option}} = socket) do
    settings = Map.take(option, [:topic, :selected, :scenario])
    socket = assign(socket, outcome: :skills, synergy_settings: settings)
    {:noreply, select(socket, :discover, socket.assigns.at, socket.assigns.set)}
  end

  def handle_event("mechanic", %{"goal" => goal}, %{assigns: %{view: :discover}} = socket) do
    case parse_outcome(goal) do
      nil -> {:noreply, socket}
      outcome -> {:noreply, select(assign(socket, outcome: outcome), :discover, socket.assigns.at, socket.assigns.set)}
    end
  end

  def handle_event(_, _, %{assigns: %{view: view}} = socket) when view != :equipment, do: {:noreply, socket}

  def handle_event("viper-level", %{"level" => value}, socket) when is_binary(value) and byte_size(value) <= 2 do
    case {value, Integer.parse(value)} do
      {"", _} -> update_level(socket, {:viper_level, nil})
      {_, {level, ""}} when level in 1..20 -> update_level(socket, {:viper_level, level})
      _ -> {:noreply, put_flash(socket, :error, "Choose a gem level from 1 to 20 or leave it blank.")}
    end
  end

  def handle_event("level", %{"level" => value}, socket) when is_binary(value) and byte_size(value) <= 3 do
    case Integer.parse(value) do
      {level, ""} when level in 1..100 ->
        update_level(socket, {:level, level})

      _ ->
        {:noreply, put_flash(socket, :error, "Choose a level between 1 and 100.")}
    end
  end

  def handle_event("open-slot", %{"slot" => slot}, socket) do
    if slot in socket.assigns.slots do
      {:noreply, assign(socket, slot: slot)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("close-equipment", _, socket), do: {:noreply, assign(socket, slot: nil)}
  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:equipped, ws}, socket), do: {:noreply, updated(socket, ws)}
  def handle_info(:stale_equipment, socket), do: {:noreply, assign(socket, slot: nil, stale: true)}

  def handle_info(:milestones_stale, socket),
    do: refresh_milestones(socket, "The milestones weren’t saved. Check the refreshed preview and try again.")

  def handle_info({kind, _}, socket) when kind in [:gear_icons, :gem_icons], do: {:noreply, socket}

  # A build's item rules and allowances can invalidate an open guide
  # without changing the stash or interrupting an unrelated editor.
  def handle_info(:planning_changed, %{assigns: %{view: view}} = socket) when view in [:progression, :transitions],
    do: handle_info(:stash_changed, socket)

  def handle_info(:planning_changed, socket), do: {:noreply, socket}

  def handle_info(event, socket) when event in [:stash_changed, :trees_changed] do
    s = socket.assigns
    previous = s.workspace

    case Explore.open(s.current_scope, previous.plan["id"]) do
      {:ok, ws} ->
        cond do
          # A rename or an archive changes the heading only. Updating the
          # workspace assign would reset open editors and lose pending input.
          Explore.Routing.source(ws) == Explore.Routing.source(previous) ->
            {:noreply, assign(socket, stash_name: ws.stash.name)}

          # A different build's level can advance the shared version while
          # every input to this preview stays identical. Keep the transition
          # component mounted while updating its workspace for the next check.
          (not is_nil(s.slot) or s.view in [:progression, :transitions]) and ws.stash.id == previous.stash.id and
              ws == %{previous | version: ws.version, stash: ws.stash} ->
            {:noreply, socket |> retain_undo(ws) |> assign(stash_name: ws.stash.name)}

          # A transition is a read-only comparison. Rebuild it on the new
          # inventory revision and discard any old reservation readings.
          s.view == :transitions and not s.stale and ws.stash.id == previous.stash.id and
            ws.plan == previous.plan and ws.goals == previous.goals ->
            {:noreply, socket |> assign(workspace: ws, stash_name: ws.stash.name, undo: nil) |> refresh(s.at, s.set)}

          s.view == :equipment and is_nil(s.slot) and not s.stale and
            ws.plan == previous.plan and ws.goals == previous.goals ->
            {:noreply, socket |> assign(workspace: ws, stash_name: ws.stash.name, undo: nil) |> refresh(s.at, s.set)}

          true ->
            # A picker or a proposed tree belongs to the exact previous copy.
            # Don't silently attach it to the replacement collection.
            {:noreply, assign(socket, slot: nil, stale: true)}
        end

      _ ->
        {:noreply, assign(socket, slot: nil, stale: true)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, assign(socket, slot: nil, stale: true)}
  end

  # A trip to Equipment or Combat unmounts Improve. Keep just the form values in
  # this LiveView so the return visit uses fresh reports for the same set.
  def handle_info({:improve_settings, at, set, fields}, socket) do
    {:noreply, update(socket, :improve_settings, &Map.put(&1, {at, set}, fields))}
  end

  def handle_info({:set_settings, at, fields}, socket) do
    {:noreply, update(socket, :set_settings, &Map.put(&1, at, fields))}
  end

  def handle_info({:synergy_settings, settings}, socket) do
    {:noreply, assign(socket, synergy_settings: settings)}
  end

  def handle_info({:discovery_pin, goals}, socket) do
    {:noreply, updated} = handle_info({:goals_saved, goals, :targets}, socket)
    {:noreply, select(updated, :routes, updated.assigns.at, updated.assigns.set)}
  end

  def handle_info({:goals_saved, goals, edit}, socket) do
    ws = socket.assigns.workspace

    if goals.version > ws.goals.version do
      # Loading a set explicitly chooses its weights, even when both
      # the loaded set and the previous reset have every weight off.
      weights_changed = edit in [:load, :reset] or goals.data["weights"] != ws.goals.data["weights"]
      ws = %{ws | goals: goals}

      undo =
        if undo = socket.assigns.undo do
          undo = %{undo | source: Explore.Routing.source(ws)}
          if weights_changed, do: Map.delete(undo, :weights), else: undo
        end

      {:noreply, assign(socket, workspace: ws, undo: undo)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:stage_edits, key, fields}, socket) do
    {:noreply, update(socket, :stage_edits, &Map.put(&1, key, fields))}
  end

  def handle_info({:route_saved, ws, undo}, socket) do
    {:noreply, revised(socket, ws, undo)}
  end

  # A reconnect must open the revision we just acknowledged. A milestone
  # index from the originating editor no longer describes the current tree.
  # A version bump may have reached the database just before Save or
  # Undo. Reuse the notification checks before discarding an open draft.
  defp refresh_milestones(socket, message) do
    {:noreply, refreshed} = handle_info(:stash_changed, socket)

    if refreshed.assigns.stale do
      {:noreply, refreshed}
    else
      {:noreply, put_flash(refreshed, :error, message)}
    end
  end

  defp revised(socket, ws, undo) do
    batch = match?(%{count: _}, undo || socket.assigns.undo)
    socket = reindex_settings(socket, undo)
    s = socket.assigns
    at = if batch, do: s.at, else: :current
    destination = if batch, do: s.destination

    socket
    |> assign(workspace: ws, undo: undo, last_transition: nil, stage_edits: %{})
    |> select(s.view, at, s.set, destination)
  end

  # LiveView keeps weapon jobs while the planner moves between tabs. The
  # same milestone can have a different index after saving an earlier tree.
  defp reindex_settings(socket, %{inserted: index} = undo), do: shift_settings(socket, index, Map.get(undo, :count, 1))

  defp reindex_settings(%{assigns: %{undo: %{inserted: index} = undo}} = socket, nil),
    do: shift_settings(socket, index, -Map.get(undo, :count, 1))

  defp reindex_settings(socket, _), do: socket

  defp shift_settings(socket, index, offset) do
    shift = fn
      nil -> nil
      :current -> :current
      at when offset < 0 and at >= index and at < index - offset -> nil
      at when at >= index -> at + offset
      at -> at
    end

    sets = for {at, fields} <- socket.assigns.set_settings, to = shift.(at), into: %{}, do: {to, fields}

    improve =
      for {{at, set}, fields} <- socket.assigns.improve_settings, to = shift.(at), into: %{}, do: {{to, set}, fields}

    assign(socket,
      set_settings: sets,
      improve_settings: improve,
      at: shift.(socket.assigns.at) || :current,
      destination: shift.(socket.assigns.destination)
    )
  end

  defp parse_outcome("skills"), do: :skills
  defp parse_outcome(value), do: Mechanics.parse(value)

  defp select(socket, view, at, requested, destination \\ nil) do
    ws = socket.assigns.workspace
    set = if requested in Explore.sets(ws, destination || at), do: requested, else: "1"
    params = [sequence: ws.plan["sequence"], set: set, view: view]
    params = if socket.assigns.outcome, do: Keyword.put(params, :outcome, socket.assigns.outcome), else: params
    params = if at == :current, do: params, else: Keyword.put(params, :milestone, at)
    params = if destination, do: Keyword.put(params, :to, destination), else: params
    push_patch(socket, to: ~p"/builds/#{ws.plan["id"]}/explore?#{params}", replace: true)
  end

  defp change_rules(socket, action) do
    s = socket.assigns

    result =
      case action do
        {:unequip, _} -> Explore.change(s.current_scope, s.workspace, action)
        _ -> Explore.availability(s.current_scope, s.workspace, action)
      end

    case result do
      {:ok, ws} -> {:noreply, socket |> assign(rules_error: nil) |> updated(ws)}
      {:error, :stale} -> {:noreply, assign(socket, stale: true)}
      {:error, reason} -> {:noreply, assign(socket, rules_error: reason)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, assign(socket, rules_error: :failed)}
  end

  defp update_level(socket, action) do
    case Explore.change(socket.assigns.current_scope, socket.assigns.workspace, action) do
      {:ok, ws} -> {:noreply, updated(socket, ws)}
      {:error, :stale} -> {:noreply, assign(socket, stale: true)}
      _ -> {:noreply, put_flash(socket, :error, "Could not save your level.")}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:noreply, put_flash(socket, :error, "Could not save your level. Please try again.")}
  end

  defp retain_undo(socket, ws) do
    undo = socket.assigns.undo
    undo = if undo, do: %{undo | source: Explore.Routing.source(ws)}
    assign(socket, workspace: ws, undo: undo)
  end

  defp updated(socket, ws) do
    socket |> retain_undo(ws) |> assign(slot: nil) |> refresh(socket.assigns.at, socket.assigns.set)
  end

  defp refresh(socket, at, requested) do
    workspace = socket.assigns.workspace
    plan = workspace.plan

    # A new set can be opened by the destination's Ascendancy. All
    # destination controls must resolve against that snapshot.
    subject = socket.assigns.destination || at
    sets = Explore.sets(workspace, subject)

    set = if requested in sets, do: requested, else: "1"

    with {:ok, report, encounter} <- Explore.character(socket.assigns.current_scope, workspace, subject, set),
         {:ok, tree} <- Trees.fetch(plan["revision"]),
         {:ok, picker} <- Picker.inventory(plan["version"], workspace.revision, plan["gem_revision"]) do
      slots = Equipment.slots(set)
      labels = Explore.Collection.labels(workspace.items)

      equipped =
        for slot <- slots, key = workspace.slots[slot], into: %{} do
          entry = workspace.items[key]
          item = picker.items[entry["item"]].summary
          {slot, equipped_item(item, labels[key])}
        end

      character = tree.classes[plan["class"]]
      state = Explore.snapshot(workspace, subject)
      branch = Enum.find(character["ascendancies"], &(&1["id"] == state["ascendancy"]))
      context = Passives.context(tree, plan["class"], state, %{ascendancy: state["ascendancy"]})

      unresolved =
        for key <- report.coverage.passives do
          node = Passives.equipped(context, set, key)
          {node.name, node.tip}
        end

      metrics = Results.metrics(report, context, set)
      references = Passives.references(context, set, plan["gem_revision"])

      references =
        for skill <- report.skills,
            %{triggered: true, name: name, description: text} <- skill.parts,
            is_binary(text) and text != "",
            into: references do
          {name, GameTips.lines([name, skill.name, Yap.GameData.plain(text)])}
        end

      skill_option =
        if socket.assigns.view == :improve and not socket.assigns.stale do
          scenario = socket.assigns.synergy_settings[:scenario] || :packs
          Explore.skill_suggestion(socket.assigns.current_scope, workspace, at, set, scenario)
        end

      assign(socket,
        stale: socket.assigns.stale or skill_option == :stale,
        skill_option: if(is_map(skill_option), do: skill_option),
        plan: plan,
        owned: Explore.Availability.owned(workspace.items),
        excluded_worn:
          for(
            slot <- Enum.sort(Explore.Availability.worn_exclusions(workspace)),
            do: %{slot: slot, name: picker.items[workspace.items[workspace.slots[slot]]["item"]].summary.name}
          ),
        at: at,
        transition_version: workspace.version,
        last_transition: if(socket.assigns.destination, do: {at, subject, set}, else: socket.assigns.last_transition),
        sets: sets,
        set: set,
        equipped: equipped,
        report: report,
        references: references,
        encounter: encounter,
        provisional: Yap.Calculations.Report.incomplete?(report),
        viper: not is_nil(report.viper),
        viper_form: to_form(%{"level" => workspace.viper_level}, as: nil),
        metrics: metrics,
        slots: slots,
        class_name: branch["name"] || plan["class"],
        unresolved: Enum.frequencies(unresolved),
        slot: nil,
        version: picker.version
      )
    else
      {:error, :stale} ->
        if Map.has_key?(socket.assigns, :plan) do
          assign(socket, stale: true, slot: nil)
        else
          redirect(socket, to: ~p"/builds/#{plan["id"]}/explore")
        end

      _ ->
        redirect(put_flash(socket, :error, "This snapshot could not be calculated."), to: ~p"/builds/#{plan["id"]}")
    end
  end

  defp equipped_item(item, label) when label in [nil, ""] do
    Map.merge(item, %{label: item.name, detail: item[:variant]})
  end

  defp equipped_item(item, label) do
    detail = Enum.join([item.name | List.wrap(item[:variant])], " · ")
    Map.merge(item, %{label: label, detail: detail})
  end

  defp snapshot_index(ws, text) when is_binary(text) and byte_size(text) <= 3 do
    case Integer.parse(text) do
      {index, ""} -> if Explore.snapshot(ws, index), do: index, else: :current
      _ -> :current
    end
  end

  defp snapshot_index(_, _), do: :current

  defp snapshot_options(plan) do
    [
      {"Current build", "current"}
      | for({step, n} <- Enum.with_index(plan["milestones"] || []), do: {"#{n + 1} · #{step["title"]}", n})
    ]
  end
end
