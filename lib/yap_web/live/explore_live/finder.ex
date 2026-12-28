defmodule YapWeb.ExploreLive.Finder do
  use YapWeb, :live_component

  alias Yap.{Explore, Trees}
  alias Yap.Builds.{Allocation, Plan}
  alias Yap.Calculations.{Objective, Report, Rules, Target}
  alias Yap.Explore.{Goals, Routing}
  alias YapWeb.ExploreLive.{Estimates, Experiment, Passives, Results, RouteMap}

  # When neither tree has an estimate, the comparison already explains
  # what is missing and links to the relevant inputs.
  defp preview_target(route, experiment) do
    case Target.result(route) do
      %{before: %{value: nil}, after: %{value: nil}} when not is_nil(experiment) -> nil
      result -> result
    end
  end

  @impl true
  def update(assigns, socket) do
    # A parent re-render can already be in the mailbox while the next
    # goal edit is being acknowledged.
    local = socket.assigns[:workspace]
    ws = assigns.workspace
    ws = if local && local.goals.version > ws.goals.version, do: local, else: ws
    experiment = assigns[:experiment]
    refresh = is_nil(local) or ws.goals.version != local.goals.version or experiment != socket.assigns[:experiment]
    changed_set = Map.has_key?(assigns, :set) and socket.assigns[:set] != assigns.set
    socket = assign(socket, %{assigns | workspace: ws})

    if not refresh do
      socket = if changed_set, do: switch_set(socket), else: socket
      s = socket.assigns
      inspected = s.inspected && inspect_node(context(s), s, s.inspected.socket)
      {:ok, socket |> assign(inspected: inspected) |> project()}
    else
      socket = if socket.assigns[:job], do: cancel_async(socket, socket.assigns.job), else: socket
      plan = assigns.workspace.plan
      class = plan["class"]
      {:ok, tree} = Trees.fetch(plan["revision"])
      state = Explore.snapshot(assigns.workspace, assigns.at)
      branches = tree.classes[class]["ascendancies"]

      {goal, conflict} = Goals.restore(tree, class, state, ws.goals)

      goal =
        cond do
          experiment -> %{experiment.goal | ascendancy: experiment.route.tree["ascendancy"]}
          local && local.availability != ws.availability -> socket.assigns.goal
          true -> Objective.with_defaults(goal, tree, ws.level)
        end

      socket =
        socket
        |> assign(
          experiment: experiment,
          class: class,
          limits: tree.limits,
          revision: plan["revision"],
          state: state,
          conflict: conflict,
          library: nil,
          notice: nil,
          branches: [{"No Ascendancy", ""} | Enum.map(branches, &{&1["name"], &1["id"]})],
          locked: Objective.locked?(tree, state),
          goal: goal,
          job: nil,
          confirm: nil
        )
        |> reset(goal)

      {:ok, if(experiment, do: select(socket, experiment.route), else: socket)}
    end
  end

  # A completed preview keeps the label of the set it optimized while
  # the player inspects another. In the editor, discard a stale search
  # or its error so it cannot describe the newly selected set.
  defp switch_set(%{assigns: %{selected: nil, library: nil} = s} = socket) do
    socket = if s.job, do: cancel_async(socket, s.job), else: socket
    assign(socket, job: nil, error: nil)
  end

  defp switch_set(socket), do: socket

  @impl true
  def handle_event("dismiss", _, socket), do: {:noreply, assign(socket, confirm: nil, error: nil)}

  def handle_event("save", %{"nonce" => nonce} = params, %{assigns: %{confirm: %{nonce: nonce} = confirm}} = socket) do
    action =
      case confirm.action do
        :copy ->
          {:copy, params["name"]}

        :replace ->
          if params["clear_weights"] == "true", do: :clear_weights, else: :replace

        :milestone ->
          index = Map.get(params, "position", to_string(confirm.position.default))
          {:milestone, params["name"], number(index)}
      end

    case Explore.apply_route(socket.assigns.current_scope, socket.assigns.workspace, confirm.route, action) do
      {:ok, {ws, undo}} ->
        send(self(), {:route_saved, ws, undo})
        {:noreply, assign(socket, confirm: nil)}

      {:ok, id} ->
        {:noreply, redirect(socket, to: ~p"/builds/#{id}")}

      {:error, reason} ->
        {:noreply, error(socket, reason)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, error(socket, :database)}
  end

  def handle_event(_, _, %{assigns: %{confirm: confirm}} = socket) when not is_nil(confirm), do: {:noreply, socket}

  # A comparison uses the same inspector and save dialog, but never edits
  # saved goals or turns a temporary search constraint into a saved pin.
  def handle_event(event, _, %{assigns: %{experiment: %{route: route}}} = socket)
      when event not in ["inspect", "uninspect"] and
             not (event == "copy" and route.trial.copy?) and
             not (event == "replace" and route.trial.replace?) do
    {:noreply, socket}
  end

  def handle_event("cancel", _, %{assigns: %{job: job}} = socket) when not is_nil(job) do
    {:noreply, socket |> cancel_async(job) |> assign(job: nil)}
  end

  def handle_event(_, _, %{assigns: %{job: job}} = socket) when not is_nil(job), do: {:noreply, socket}

  def handle_event("goal-sets", _, %{assigns: %{selected: nil}} = socket) do
    {:noreply, assign(socket, library: :list, notice: nil, error: nil)}
  end

  def handle_event("close-sets", _, socket), do: {:noreply, assign(socket, library: nil, error: nil)}

  def handle_event("save-set", %{"name" => name}, %{assigns: %{library: :list}} = socket) do
    change_set(socket, {:save, name, socket.assigns.goal}, name)
  end

  def handle_event("review-set", %{"id" => id, "action" => action}, %{assigns: %{library: :list}} = socket)
      when action in ~w(load replace delete) do
    s = socket.assigns

    case Goals.named(s.workspace.goals)[id] do
      nil ->
        {:noreply, error(socket, :missing_goal)}

      item ->
        {:ok, tree} = Trees.fetch(s.revision)
        {goal, conflict} = Goals.restore(tree, s.class, s.state, %Goals{data: item["settings"]})

        library = %{
          id: id,
          action: action,
          name: item["name"],
          conflict: conflict,
          review: if(not conflict, do: goal_summary(s, goal)),
          rebuild: goal.kind == :tree and Objective.set_conflict?(s.state, goal),
          nonce: Ecto.UUID.generate()
        }

        {:noreply, assign(socket, library: library, error: nil)}
    end
  end

  def handle_event("confirm-set", %{"nonce" => nonce}, %{assigns: %{library: %{nonce: nonce} = set}} = socket) do
    action =
      case set.action do
        "load" -> {:load, set.id}
        "delete" -> {:delete, set.id}
        "replace" -> {:replace, set.id, socket.assigns.goal}
      end

    change_set(socket, action, set.name)
  end

  def handle_event(_, _, %{assigns: %{library: library}} = socket) when not is_nil(library), do: {:noreply, socket}

  def handle_event("kind", %{"kind" => kind}, socket) when kind in ["route", "tree"] do
    kind = if kind == "tree", do: :tree, else: :route
    goal = socket.assigns.goal

    if kind == goal.kind do
      {:noreply, socket}
    else
      update_goal(socket, %{goal | kind: kind, origin: :current}, :kind)
    end
  end

  # Starting over is a choice about this particular snapshot. Do not
  # silently drop another snapshot's weapon branches on the next visit.
  def handle_event("origin", %{"fresh" => value}, %{assigns: %{goal: %{kind: :tree} = goal}} = socket)
      when value in ~w(true false) do
    origin = if value == "true", do: :class, else: :current
    {:noreply, reset(socket, %{goal | origin: origin})}
  end

  def handle_event("primary", %{"primary" => value}, socket) do
    case Objective.primary(value) do
      nil -> {:noreply, socket}
      key -> update_settings(socket, %{socket.assigns.goal | primary: key})
    end
  end

  def handle_event("settings", %{"route" => params}, socket) when is_map(params) do
    goal = socket.assigns.goal

    # A previous change may still be in flight when the next form is
    # submitted. Only edit rows that still belong to the current choice.
    weights =
      for {key, previous} <- goal.weights,
          weight = number(Map.get(params, to_string(key), to_string(previous))),
          weight != 0,
          into: %{},
          do: {key, weight}

    asc = Map.get(params, "ascendancy_points", to_string(goal.ascendancy_points))

    update_settings(socket, %{
      goal
      | level: number(params["level"]),
        campaign: number(params["campaign"]),
        ascendancy_points: number(asc),
        weights: weights
    })
  end

  def handle_event(event, %{"key" => id}, %{assigns: %{selected: nil}} = socket)
      when event in ["add-goal", "remove-goal"] and is_binary(id) do
    goal = socket.assigns.goal

    case Enum.find(Objective.available_priorities(goal.ascendancy), fn {key, _, _} -> to_string(key) == id end) do
      {key, _, _} ->
        weights =
          case event do
            "add-goal" -> Map.put_new(goal.weights, key, 5)
            "remove-goal" -> Map.delete(goal.weights, key)
          end

        update_settings(socket, %{goal | weights: weights})

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("reset-weights", _, socket) do
    update_goal(socket, %{socket.assigns.goal | weights: %{}}, :reset)
  end

  def handle_event("clear", _, socket) do
    goal = socket.assigns.goal
    update_goal(socket, %{goal | pins: %{}})
  end

  def handle_event("branch", %{"branch" => id}, socket) when is_binary(id) and byte_size(id) <= 64 do
    goal = socket.assigns.goal
    id = if id == "", do: nil, else: id

    weights =
      case socket.assigns.workspace.goals.data["weights"]["hit_unique"] do
        n when id == "Shadow1" and is_integer(n) -> Map.put(goal.weights, :hit_unique, n)
        _ -> Map.delete(goal.weights, :hit_unique)
      end

    update_goal(socket, %{goal | ascendancy: id, weights: weights})
  end

  def handle_event("travel", _, %{assigns: %{goal: %{primary: :life}}} = socket), do: {:noreply, socket}

  def handle_event("travel", %{"attribute" => attribute}, socket) when attribute in ~w(str dex int) do
    update_goal(socket, %{socket.assigns.goal | travel: attribute}, :travel)
  end

  def handle_event("find", %{"query" => query}, socket) when is_binary(query) and byte_size(query) <= 240 do
    {:noreply, search(socket, query, 6)}
  end

  def handle_event("more", _, socket) do
    {:noreply, search(socket, socket.assigns.query, socket.assigns.limit + 8)}
  end

  def handle_event("inspect", %{"key" => key} = params, socket) when is_binary(key) and byte_size(key) <= 20 do
    s = socket.assigns
    ctx = context(s)

    case inspect_node(ctx, s, key) do
      nil ->
        {:noreply, socket |> assign(inspected: nil) |> project() |> error(:socket)}

      entry ->
        focus = if params["focus"] == "true", do: entry.socket
        {:noreply, socket |> assign(inspected: entry, error: nil) |> project(focus)}
    end
  end

  def handle_event("uninspect", _, socket), do: {:noreply, socket |> assign(inspected: nil) |> project()}

  def handle_event(
        "pin",
        %{"key" => key} = params,
        %{assigns: %{inspected: %{key: key, targetable: true} = entry}} = socket
      ) do
    goal = socket.assigns.goal
    choice = if entry.options == [], do: true, else: params["choice"]
    update_goal(socket, %{goal | pins: Map.put(goal.pins, key, choice), excluded: MapSet.delete(goal.excluded, key)})
  end

  def handle_event("exclude", %{"key" => key}, %{assigns: %{inspected: %{key: key, targetable: true}}} = socket) do
    goal = socket.assigns.goal
    update_goal(socket, %{goal | excluded: MapSet.put(goal.excluded, key), pins: Map.delete(goal.pins, key)})
  end

  def handle_event("remove", %{"key" => key}, socket) do
    goal = socket.assigns.goal
    update_goal(socket, %{goal | excluded: MapSet.delete(goal.excluded, key), pins: Map.delete(goal.pins, key)})
  end

  def handle_event("generate", _, socket) do
    %{workspace: ws, current_scope: scope, at: at, set: set, goal: goal} = socket.assigns
    job = {:routes, make_ref()}

    {:noreply,
     socket
     |> assign(job: job, error: nil, inspected: nil)
     |> project()
     |> start_async(job, fn -> Explore.routes(scope, ws, at, goal, set) end)}
  end

  def handle_event("edit", _, socket) do
    {:noreply, reset(socket, socket.assigns.goal)}
  end

  def handle_event("select", %{"mode" => mode}, socket) do
    case Enum.find(socket.assigns.routes, &(to_string(&1.mode) == mode)) do
      nil -> {:noreply, socket}
      selected -> {:noreply, select(socket, selected)}
    end
  end

  def handle_event(event, _, %{assigns: %{selected: %Routing{} = route}} = socket)
      when event in ["copy", "replace", "milestone"] do
    action =
      case event do
        "copy" -> :copy
        "replace" -> :replace
        "milestone" -> :milestone
      end

    case Explore.confirm_route(socket.assigns.current_scope, socket.assigns.workspace, route, action) do
      {:ok, current} -> confirm(socket, current, action)
      {:error, reason} -> {:noreply, error(socket, reason)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, error(socket, :database)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(
        job,
        {:ok, {:ok, %{routes: [first | _] = routes, skipped: skipped}}},
        %{assigns: %{job: job}} = socket
      ) do
    {:noreply, socket |> assign(job: nil, routes: routes, skipped: skipped) |> select(first)}
  end

  def handle_async(job, {:ok, {:error, reason}}, %{assigns: %{job: job}} = socket) do
    {:noreply, socket |> assign(job: nil) |> error(reason)}
  end

  def handle_async(job, {:exit, _}, %{assigns: %{job: job}} = socket) do
    {:noreply, socket |> assign(job: nil) |> error(:calculation_failed)}
  end

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp context(%{revision: revision} = s) do
    {:ok, tree} = Trees.fetch(revision)
    Passives.context(tree, s.class, s.state, s.goal)
  end

  defp displayed_set(route, set) do
    if route && route.changes[set] == :removed, do: "1", else: set
  end

  defp inspect_node(ctx, %{selected: route, set: set}, key) do
    Passives.inspect_node(ctx, key, route && route.tree, displayed_set(route, set))
  end

  defp number(value) when is_binary(value) and byte_size(value) <= 3 do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> :invalid
    end
  end

  defp number(_), do: :invalid

  defp primary_form(goal), do: to_form(%{"primary" => to_string(goal.primary)}, as: nil)

  defp goal_hint(:weighted, _), do: nil
  defp goal_hint(_, nil), do: "goal-scope"
  defp goal_hint(_, _), do: "goal-scope goal-input"

  defp settings(goal) do
    values = %{
      "level" => goal.level,
      "campaign" => goal.campaign,
      "ascendancy_points" => goal.ascendancy_points
    }

    params =
      for {key, weight} <- goal.weights, into: values do
        {to_string(key), weight}
      end

    to_form(params, as: :route)
  end

  defp search(socket, query, limit) do
    {items, more} = Passives.find(context(socket.assigns), query, limit)
    assign(socket, query: query, found: items, more: more, limit: limit)
  end

  # Changing the weight or allowance never affects which sockets can
  # be inspected. Preserve the query and selection during those edits.
  defp update_settings(socket, goal), do: update_goal(socket, goal, :settings)

  defp change_set(socket, action, name) do
    s = socket.assigns

    case Explore.change_goals(s.current_scope, s.workspace, s.at, action) do
      {:ok, ws} ->
        send(self(), {:goals_saved, ws.goals, elem(action, 0)})
        socket = assign(socket, workspace: ws, library: nil, error: nil)

        {socket, verb} =
          case action do
            {:load, _} ->
              {:ok, tree} = Trees.fetch(s.revision)
              {goal, false} = Goals.restore(tree, s.class, s.state, ws.goals)
              goal = if s.library.rebuild, do: %{goal | origin: :class}, else: goal
              {socket |> assign(conflict: false) |> reset(goal), "Loaded"}

            {:save, _, _} ->
              {socket, "Saved"}

            {:replace, _, _} ->
              {socket, "Updated"}

            {:delete, _} ->
              {socket, "Deleted"}
          end

        {:noreply, assign(socket, notice: "#{verb} “#{String.trim(name)}”.")}

      {:error, reason} ->
        {:noreply, error(socket, reason)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, error(socket, :database)}
  end

  defp goal_summary(s, goal) do
    ctx = context(%{s | goal: goal})
    required = for {key, choice} <- Enum.sort(goal.pins), do: Passives.describe(ctx, key, choice)
    excluded = for key <- Enum.sort(goal.excluded), do: Passives.describe(ctx, key)
    mode = if goal.kind == :tree, do: "Complete tree", else: "Connect pins"
    branch = branch_name(s.branches, goal.ascendancy)
    travel = String.upcase(Objective.travel(goal))

    [
      "#{mode} · #{branch} · #{travel} travel",
      if(goal.primary != :weighted, do: "Primary goal · " <> Objective.primary_label(goal.primary)),
      "Level #{goal.level} · #{points(goal.campaign, "campaign point")}",
      if(goal.kind == :tree && goal.ascendancy, do: points(goal.ascendancy_points, "Ascendancy point")),
      if(required != [], do: {"Required", required}),
      if(excluded != [], do: {"Excluded", excluded}),
      if(goal.weights != %{}, do: weights(goal))
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp update_goal(socket, goal, edit \\ :pins)
  defp update_goal(%{assigns: %{goal: goal}} = socket, goal, edit) when edit != :reset, do: {:noreply, socket}

  defp update_goal(socket, goal, edit) do
    s = socket.assigns
    keep = s.conflict and edit in [:settings, :travel, :reset, :kind]

    mode =
      cond do
        edit == :reset -> :reset
        keep -> :keep_targets
        true -> :targets
      end

    case Explore.save_goal(s.current_scope, s.workspace, s.at, goal, mode) do
      {:ok, ws} ->
        send(self(), {:goals_saved, ws.goals, edit})
        socket = assign(socket, workspace: ws, conflict: keep, notice: nil)

        if edit in [:settings, :reset] and is_nil(s.selected) do
          {:noreply, assign(socket, goal: goal, settings: settings(goal), primary_form: primary_form(goal), error: nil)}
        else
          {:noreply, reset(socket, goal)}
        end

      {:error, reason} ->
        {:noreply, error(socket, reason)}
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:noreply, error(socket, :database)}
  end

  defp reset(socket, goal) do
    ctx = context(%{socket.assigns | goal: goal})
    pinned = for {key, choice} <- Enum.sort(goal.pins), do: Passives.describe(ctx, key, choice)
    excluded = for key <- Enum.sort(goal.excluded), do: Passives.describe(ctx, key)

    socket
    |> assign(
      goal: goal,
      settings: settings(goal),
      primary_form: primary_form(goal),
      pinned: pinned,
      excluded: excluded,
      constrained: Objective.constrained?(ctx.tree, goal),
      set_conflict: goal.origin == :current and Objective.set_conflict?(ctx.state, goal),
      inspected: nil,
      routes: [],
      selected: nil,
      skipped: [],
      error: nil,
      changes: [],
      nearby: [],
      suggestions: [],
      decisions: [],
      ascended: [],
      sources: [],
      query: "",
      found: [],
      more: false,
      limit: 6
    )
    |> project()
  end

  defp select(socket, route) do
    changes = changes(socket.assigns, route, socket.assigns.state)
    ctx = context(socket.assigns)
    nearby = insight_nodes(ctx, route, :nearby)
    suggestions = insight_nodes(ctx, route, :ascendancy)
    decisions = insight_nodes(ctx, route, :decisions)
    sources = insight_nodes(ctx, route, :sources)

    ascended =
      for {key, value} <- route.tree["allocated"], ctx.tree.nodes[key]["ascendancyId"] do
        Passives.describe(ctx, key, value)
      end

    socket
    |> assign(
      selected: route,
      changes: changes,
      nearby: nearby,
      suggestions: suggestions,
      decisions: decisions,
      ascended: Enum.sort_by(ascended, &{&1.name, &1.key}),
      sources: sources,
      inspected: nil,
      error: nil
    )
    |> project()
  end

  defp insight_nodes(ctx, route, field) do
    for entry <- route.insights[field] || [] do
      node = Passives.describe(ctx, entry.key, route.tree["allocated"][entry.key])
      Map.merge(entry, %{name: node.name, tip: node.tip})
    end
    |> Enum.sort_by(&{&1[:cost], -(&1[:gain] || 0), &1.name, &1.key})
  end

  defp benefits(entries) do
    Enum.map_join(entries, " · ", fn {key, value} ->
      sign = if value > 0, do: "+", else: ""
      "#{sign}#{value}% #{String.downcase(Objective.priority_label(key))}"
    end)
  end

  defp weights(goal) do
    labels =
      goal
      |> Objective.priorities()
      |> Enum.sort_by(&goal.weights[&1], :desc)
      |> Enum.map_join(" · ", &"#{Objective.priority_label(&1)} #{goal.weights[&1]}")

    if goal.primary == :weighted, do: labels, else: "Tie-breakers · " <> labels
  end

  defp travel_changes(counts) do
    for key <- [:str, :dex, :int], n = counts[key] do
      points(n, "#{String.upcase(to_string(key))} travel node")
    end
    |> Enum.join(", ")
  end

  # Warnings apply to the snapshot at the proposed level. The suggestions
  # in the picker still describe the character as currently equipped.
  defp goal_warnings(_, _, %{weights: weights}) when map_size(weights) == 0, do: []

  defp goal_warnings(check, current, goal) do
    warnings =
      if check.equipment.level == goal.level or map_size(check.equipment.items) == 0 do
        current
      else
        Report.warnings_at_level(check, goal.level)
      end

    Rules.warnings(Map.take(warnings, Map.keys(goal.weights)))
  end

  defp set_warnings(%{goal_warnings: warnings}, weights) do
    Rules.warnings(Map.take(warnings, Map.keys(weights)))
  end

  defp set_warnings(_, _), do: []

  defp confirmation_warnings(route, weights) do
    for {set, diff} <- Enum.sort(route.saved_changes || route.changes),
        warning <- set_warnings(diff, weights),
        do: {set, warning}
  end

  defp picker_groups(goal, metrics) do
    groups =
      for {name, entries} <- Objective.priority_groups(goal.ascendancy) do
        options = for {key, label, _} <- entries, not is_map_key(goal.weights, key), do: {key, label}
        {name, options}
      end

    # Existing verified contributions on the selected set are useful
    # starting points. Suggesting one must never set its weight.
    present =
      for {_, entries} <- groups,
          {key, _} = entry <- entries,
          %{status: :verified, value: n} <- [metrics[key]],
          is_integer(n) and n > 0,
          do: entry

    first = Enum.take(present, 5)
    others = for {name, entries} <- groups, do: {name, entries -- first}
    Enum.reject([{"On this build", first} | others], fn {_, entries} -> entries == [] end)
  end

  defp balance(route, goal) do
    reserved = Enum.max(Map.values(route.sets), fn -> 0 end)
    left = route.budget.limit - reserved - route.budget.passive
    ascendancy = route.budget.ascendancy_limit - route.budget.ascendancy

    missing =
      for key <- Objective.priorities(goal),
          key != :refunds,
          (route.insights.benefits[key] || 0) <= 0,
          do: String.downcase(Objective.priority_label(key))

    for {show, text} <- [
          {reserved > 0, "#{points(reserved)} reserved for weapon sets."},
          {left > 0, "#{points(left)} left. Explore found no other matching path within this allowance."},
          {is_nil(goal.ascendancy),
           "Choose an Ascendancy in #{if route.trial, do: "Routes", else: "Edit goals"} to include its passives."},
          {ascendancy > 0, "#{points(ascendancy)} left in Ascendancy. #{unspent(route)}"},
          {missing != [], missing_bonuses(goal.primary, missing)}
        ],
        show,
        do: text
  end

  defp missing_bonuses(:weighted, keys), do: "No known gain for #{Enum.join(keys, ", ")}."
  defp missing_bonuses(_, keys), do: "No matching tie-breaker modifiers for #{Enum.join(keys, ", ")}."

  defp unspent(%{trial: %{}, insights: %{decisions: [_ | _]}}), do: "Review the available notables in Routes."
  defp unspent(%{insights: %{decisions: [_ | _]}}), do: "Review the notables below to unlock more bonuses."
  defp unspent(_), do: "No further verified step matched your goals."

  defp points(n, label \\ "point")
  defp points(1, label), do: "1 #{label}"
  defp points(n, label), do: "#{n} #{label}s"

  defp availability(1), do: "Only 1 is available."
  defp availability(n), do: "Only #{n} are available."

  # Compare against the selected snapshot in the preview and the actual
  # current tree on replacement. Each side can have different overrides.
  defp changes(assigns, route, original) do
    ctx = context(assigns)
    before = Passives.context(ctx.tree, assigns.class, original, %{ascendancy: original["ascendancy"]})

    for {set, delta} <- [{nil, route.delta} | Enum.sort(route.delta.sets)],
        {type, label} <- [added: "Added", refunded: "Refunded", changed: "Changed"],
        keys = delta[type],
        keys != [] do
      old = if set, do: original["sets"][set], else: original["allocated"]
      new = if set, do: route.tree["sets"][set], else: route.tree["allocated"]

      items =
        for key <- keys do
          case type do
            :refunded ->
              Passives.describe(before, key, old[key])

            :added ->
              Passives.describe(ctx, key, new[key])

            :changed ->
              previous = Passives.describe(before, key, old[key])
              entry = Passives.describe(ctx, key, new[key])
              changed_entry(previous, entry)
          end
        end

      title = if set, do: "Set #{Results.numeral(set)} · #{label}", else: label
      %{set: set, label: title, entries: Enum.sort_by(items, &{&1.type == "Passive", &1.name, &1.key})}
    end
  end

  defp changed_entry(%{name: name} = old, %{name: name} = new) do
    from = old.choice || Enum.join(old.stats, " · ")
    to = new.choice || Enum.join(new.stats, " · ")
    %{new | choice: "#{from} → #{to}", tip: changed_tip(old, new)}
  end

  defp changed_entry(old, new), do: %{new | name: "#{old.name} → #{new.name}", tip: changed_tip(old, new)}

  defp changed_tip(old, new), do: "Before · #{old.tip}\nAfter · #{new.tip}"

  defp summary_line({title, entries}) do
    assigns = %{title: title, entries: entries}
    ~H|{@title} · {names(%{entries: @entries})}|
  end

  defp summary_line(line), do: line

  defp names(change) do
    entries =
      for entry <- change.entries do
        label = if entry.choice, do: "#{entry.name} (#{entry.choice})", else: entry.name
        {label, entry.tip}
      end

    GameTips.labels(entries)
  end

  # Send public socket keys and visual states only. Reports, objectives and
  # all save actions are resolved against the LiveComponent's private state.
  defp project(socket, focus \\ nil) do
    s = socket.assigns
    route = s.selected
    plan = if route, do: route.tree, else: Routing.current_tree(s.state)

    set = displayed_set(route, s.set)

    {added, removed, previous} =
      if route do
        {:ok, tree} = Trees.fetch(s.revision)
        original = Passives.context(tree, s.class, s.state, %{ascendancy: s.state["ascendancy"]})
        changed = route.delta.changed
        added = route.delta.added ++ changed
        removed = route.delta.refunded
        delta = route.delta.sets[set] || %{added: [], refunded: [], changed: []}

        {added ++ delta.changed ++ delta.added ++ child_sockets(tree, plan, added),
         removed ++ delta.refunded ++ child_sockets(tree, s.state, removed ++ changed),
         Passives.connections(original, set)}
      else
        {[], [], []}
      end

    removed = removed -- added

    preview = %{
      plan: %{plan | "ascendancy" => s.goal.ascendancy},
      set: set,
      added: added,
      removed: removed,
      removed_choices: Passives.removed_choices(s.state, set, removed),
      previous: previous,
      required: Map.keys(s.goal.pins),
      excluded: MapSet.to_list(s.goal.excluded),
      selected: s.inspected && s.inspected.socket,
      focus: focus,
      route: route && route.mode
    }

    assign(socket, preview: JSON.encode!(preview))
  end

  defp child_sockets(tree, plan, keys) do
    for key <- keys, id = plan["allocated"][key], tree.nodes[id]["isMultipleChoiceOption"], do: id
  end

  defp status(node, route, goal, set) do
    key = node.key
    allocation = change_status(node, route, set) || if(node.selected, do: "Allocated")

    pin =
      cond do
        Map.has_key?(goal.pins, key) and (key == node.socket or goal.pins[key] == node.socket) -> "Required"
        MapSet.member?(goal.excluded, key) -> "Excluded"
        true -> nil
      end

    Enum.join(Enum.reject([node.type, allocation, pin], &is_nil/1), " · ")
  end

  defp change_status(_, nil, _), do: nil

  defp change_status(%{key: key, socket: child, original: original}, route, _) when key != child do
    case {original == child, route.tree["allocated"][key] == child} do
      {true, false} -> "Refunded in preview"
      {false, true} -> "Added in preview"
      _ -> nil
    end
  end

  # A new shared purchase can replace a refunded weapon-set socket.
  # Match the map, which shows the new allocation in that case.
  defp change_status(%{key: key}, route, set) do
    delta_status(route.delta, key) || delta_status(route.delta.sets[displayed_set(route, set)], key)
  end

  defp delta_status(nil, _), do: nil

  defp delta_status(delta, key) do
    cond do
      key in delta.refunded -> "Refunded in preview"
      key in delta.changed -> "Changed in preview"
      key in delta.added -> "Added in preview"
      true -> nil
    end
  end

  defp source_name(:current, _), do: "the current build"
  defp source_name(index, state), do: "“#{index + 1} · #{state["title"]}”"

  defp milestone_position(s, route) do
    {:ok, tree} = Trees.fetch(s.revision)
    entries = s.workspace.plan["milestones"] || []
    count = length(entries)
    index = Enum.find_index(entries, &(Allocation.budget(tree, &1["allocated"]).passive > route.budget.passive))

    before =
      for {entry, i} <- Enum.with_index(entries) do
        {"Before #{i + 1} · #{entry["title"]}", i}
      end

    %{default: index || count, options: before ++ [{"After last milestone", count}]}
  end

  defp confirm(socket, route, action) do
    s = socket.assigns
    # The current build can differ from both the milestone and its preview.
    changes =
      cond do
        action == :replace and s.at != :current -> changes(s, route, s.workspace.plan)
        route.trial -> s.changes
        true -> Enum.filter(s.changes, & &1.set)
      end

    position = if action == :milestone, do: milestone_position(s, route)
    confirm = %{action: action, route: route, changes: changes, nonce: Ecto.UUID.generate(), position: position}
    {:noreply, assign(socket, confirm: confirm, error: nil)}
  end

  defp error(socket, :stale) do
    send(self(), :stale_equipment)
    assign(socket, confirm: nil)
  end

  defp error(socket, reason), do: assign(socket, error: message(reason, socket.assigns))

  defp message({:unreachable, key}, s) do
    name = Passives.describe(context(s), key).name
    "No path found to #{name}. Check exclusions, locked choices and the two starting passives."
  end

  defp message({:ascendancy_limit, cost}, _),
    do: "The required path needs #{points(cost.ascendancy, "Ascendancy point")}. #{availability(cost.ascendancy_limit)}"

  defp message({:passive_limit, cost}, _),
    do: "This route needs #{points(cost.passive)}. #{availability(cost.limit)}"

  defp message(:set_limit, _), do: "This route leaves too few points for your weapon sets."

  defp message(reason, _) when reason in [:required_item, :excluded_item, :unmatched, :drop_only],
    do: YapWeb.ExploreLive.ItemRules.message(reason)

  defp message(:priority, _), do: "Choose a weight from 0 to 10 for each goal."
  defp message(:allowance, _), do: "Check the target level, campaign and Ascendancy points for this tree."
  defp message(:empty, _), do: "Require at least one passive."
  defp message(:no_goals, _), do: "Choose a calculated goal or give a bonus a weight above zero."
  defp message({:target, key, reason}, _), do: Estimates.target_error(key, reason)

  defp message(:no_bonuses, _),
    do:
      "Explore found no matching bonus within your point budget and equipment constraints. Try another goal or more points."

  defp message({:blocked_goals, reasons}, _),
    do: "No matching bonus could be used. " <> Enum.join(reasons, " ")

  defp message(:ascendancy, _), do: "Your current Ascendancy has allocated passives. Change it in the planner first."
  defp message(:conflict, _), do: "A required passive or weapon set depends on an excluded node. Check your choices."

  defp message(:socket, _),
    do: "Choose a shared passive on this tree. Remove incompatible pins before switching Ascendancy."

  defp message(:set_node, _),
    do: "A target belongs to a weapon set. Remove it or rebuild from the class start."

  defp message(:choice, _), do: "Choose an effect for this socket and check its prerequisites."
  defp message(:weapon_set, _), do: "Could not reconnect a weapon set. Keep a passive next to that branch."

  defp message(:limit, _),
    do: "Use up to #{Objective.limits().pins} required and #{Objective.limits().excluded} excluded passives."

  defp message(:busy, _), do: "Another route search is running. Please try again in a moment."

  defp message(:timeout, %{goal: %{pins: pins}}) when map_size(pins) == 0,
    do: "The search reached its time limit. Try again."

  defp message(:timeout, _), do: "The search reached its time limit. Try fewer pins."
  defp message(:incompatible, _), do: "This tree is incompatible with the current skills or Gear. Check weapon set III."
  defp message(:milestone_limit, _), do: "Remove a milestone in the planner before adding another."
  defp message(:position, _), do: "Choose a position in the guide."
  defp message(:invalid, %{confirm: %{action: :milestone}}), do: "Choose a title between 1 and 60 characters."
  defp message(:invalid, _), do: "Choose a build name between 1 and 60 characters."
  defp message(:database, _), do: "Could not reach your account. Please try again."
  defp message(:goal_name, _), do: "Enter a goal set name between 1 and 60 characters."
  defp message(:duplicate_goal, _), do: "That name is taken. Choose another or replace the saved set."

  defp message(:goal_limit, _),
    do: "You can save up to #{Goals.limit()} goal sets per build. Delete a set to add another."

  defp message(:missing_goal, _), do: "This goal set is no longer available."
  defp message(:incompatible_goal, _), do: "This goal set needs a different Ascendancy. Choose a compatible snapshot."
  defp message(:unchanged, _), do: "This is already the current tree."
  defp message(:calculation_failed, _), do: "The search was interrupted. Try again."

  defp message(reason, _) do
    if Estimates.combat_error?(reason) do
      Estimates.target_error(:combat, reason)
    else
      "No valid route found within this search. Try fewer pins or relax an exclusion."
    end
  end

  # Several workers can contribute to one result. A failed trial doesn't
  # mean that the entire option was skipped.
  defp skipped_messages(failures, assigns) do
    for {mode, reason} <- failures, uniq: true do
      case reason do
        :timeout -> {"Some searches timed out.", "Showing the results that finished."}
        :calculation_failed -> {"Some searches were interrupted.", "Showing the results that finished."}
        _ -> {"#{label(mode)} skipped.", message(reason, assigns)}
      end
    end
  end

  defp label(:keep), do: "Extend"
  defp label(:reuse), do: "Prefer reuse"
  defp label(:fresh), do: "From class start"
  defp label(:efficient), do: "Useful path"
  defp label(:preferred), do: "Path with tie-breakers"
  defp label(:weighted), do: "Weighted goals"
  defp label(:economical), do: "Fewer refunds"
  defp label(:trade), do: "Same points"
  defp label(:complete), do: "Best match"
  defp label(:different), do: "Alternative"

  defp point_label(route) do
    total = route.budget.passive + Enum.max(Map.values(route.sets), fn -> 0 end)
    if total == 1, do: "1 pt", else: "#{total} pts"
  end

  defp copy_name(name, trial) do
    suffix = if match?(%{scenario: :improve}, trial), do: " · Improved", else: " · Route"
    prefix = name |> String.codepoints() |> Enum.take(60 - String.length(suffix)) |> Enum.join()
    String.trim_trailing(prefix) <> suffix
  end

  defp branch_name(branches, id) do
    Enum.find_value(branches, fn {name, key} -> if key == (id || ""), do: name end)
  end

  # Put new failures before pre-existing ones. The full report below
  # still explains which requirements and effects changed on each set.
  attr :id, :string, required: true
  attr :changes, :map, required: true
  attr :except, :map, default: %{}

  defp requirements(assigns) do
    notices = warnings(assigns.changes) -- warnings(assigns.except)
    assigns = assign(assigns, :notices, notices)

    ~H"""
    <div :if={@notices != []} id={@id} class="checks" role="status">
      <% [{new, text} | others] = @notices %>
      <p data-new={to_string(new)}>{text}</p>
      <details :if={others != []}>
        <summary>{length(others)} more {if length(others) == 1, do: "issue", else: "issues"}</summary>
        <p :for={{new, text} <- others} data-new={to_string(new)}>{text}</p>
      </details>
    </div>
    """
  end

  defp warnings(changes) do
    changes
    |> Enum.sort()
    |> Enum.flat_map(&notices/1)
    |> Enum.sort_by(&elem(&1, 0), :desc)
  end

  defp notices({set, :removed}), do: [{true, "Set #{Results.numeral(set)} will no longer be available."}]

  defp notices({set, change}) do
    slots = Enum.sort(Map.keys(change.blocked))
    {existing, blocked} = Enum.split_with(slots, &(&1 in change.already_blocked))
    missing = Enum.uniq(change.missing_weapons)
    new = for %{weapon: :missing, name: name} <- change.skills, do: name

    for {changed, label, names} <- [
          {true, "can no longer equip", Enum.map(blocked, &Results.slot_name/1)},
          {true, "has unverified requirements for", Enum.map(change.unverified, &Results.slot_name/1)},
          {true, "now needs a compatible weapon for", Enum.uniq(new)},
          {false, "still cannot equip", Enum.map(existing, &Results.slot_name/1)},
          {false, "still needs a compatible weapon for", missing -- new}
        ],
        names != [] do
      {changed, "Set #{Results.numeral(set)} #{label} #{Enum.join(names, ", ")}."}
    end
  end

  defp comparison(assigns) do
    ~H"""
    <%= case @diff do %>
      <% :removed -> %>
        <p class="warning">Set {Results.numeral(@set)} will no longer be available.</p>
      <% diff -> %>
        <p :if={diff.introduced}>Set {Results.numeral(@set)} becomes available.</p>
        <Results.changes revision={@revision} change={diff} weights={@weights} />
        <p :for={text <- diff.interactions} class="hint">{text}</p>
    <% end %>
    """
  end

  embed_templates "finder/*"
end
