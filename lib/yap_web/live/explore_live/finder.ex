defmodule YapWeb.ExploreLive.Finder do
  use YapWeb, :live_component

  alias Yap.{Explore, Trees}
  alias Yap.Calculations.Objective
  alias Yap.Explore.Routing
  alias YapWeb.ExploreLive.{Passives, Results}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    if Map.has_key?(socket.assigns, :goal) do
      {:ok, project(socket)}
    else
      plan = assigns.workspace.plan
      class = plan["class"]
      {:ok, tree} = Trees.fetch(plan["revision"])
      state = Explore.snapshot(assigns.workspace, assigns.at)
      branches = tree.classes[class]["ascendancies"]

      examples =
        for style <- [:lethal, :stacking],
            goal = Objective.example(tree, class, state, style),
            into: %{},
            do: {style, goal}

      default =
        if state["ascendancy"] in [nil, "Shadow1"] and
             (state["allocated"] == %{} or
                Enum.any?(state["allocated"], fn {key, _} -> tree.nodes[key]["id"] == "AscendancyShadow1Notable3" end)) do
          examples[:lethal]
        end

      goal = assigns.saved_goal || default || Objective.new(tree, class, state)

      {:ok,
       socket
       |> assign(
         class: class,
         revision: plan["revision"],
         state: state,
         examples: examples,
         branches: [{"No Ascendancy", ""} | Enum.map(branches, &{&1["name"], &1["id"]})],
         locked: Objective.locked?(tree, state),
         goal: goal,
         job: nil,
         confirm: nil
       )
       |> reset(goal)}
    end
  end

  @impl true
  def handle_event("dismiss", _, socket), do: {:noreply, assign(socket, confirm: nil, error: nil)}

  def handle_event("save", %{"nonce" => nonce} = params, %{assigns: %{confirm: %{nonce: nonce} = confirm}} = socket) do
    action =
      case confirm.action do
        :copy -> {:copy, params["name"]}
        :replace -> :replace
      end

    case Explore.apply_route(socket.assigns.current_scope, socket.assigns.workspace, confirm.route, action) do
      {:ok, {ws, undo}} ->
        send(self(), {:route_replaced, ws, undo})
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

  def handle_event("cancel", _, %{assigns: %{job: job}} = socket) when not is_nil(job) do
    {:noreply, socket |> cancel_async(job) |> assign(job: nil)}
  end

  def handle_event(_, _, %{assigns: %{job: job}} = socket) when not is_nil(job), do: {:noreply, socket}

  def handle_event("example", %{"style" => style}, socket) when style in ~w(lethal stacking) do
    case socket.assigns.examples[if(style == "lethal", do: :lethal, else: :stacking)] do
      nil -> {:noreply, socket}
      example -> update_goal(socket, %{example | travel: socket.assigns.goal.travel})
    end
  end

  def handle_event("clear", _, socket) do
    goal = socket.assigns.goal
    update_goal(socket, %{goal | pins: %{}, excluded: MapSet.new()})
  end

  def handle_event("branch", %{"branch" => id}, socket) when is_binary(id) and byte_size(id) <= 64 do
    goal = socket.assigns.goal
    id = if id == "", do: nil, else: id
    update_goal(socket, %{goal | ascendancy: id})
  end

  def handle_event("travel", %{"attribute" => attribute}, socket) when attribute in ~w(str dex int) do
    update_goal(socket, %{socket.assigns.goal | travel: attribute})
  end

  def handle_event("find", %{"query" => query}, socket) when is_binary(query) and byte_size(query) <= 240 do
    {:noreply, search(socket, query, 6)}
  end

  def handle_event("more", _, socket) do
    {:noreply, search(socket, socket.assigns.query, socket.assigns.limit + 8)}
  end

  def handle_event("inspect", %{"key" => key} = params, socket) when is_binary(key) and byte_size(key) <= 20 do
    ctx = context(socket.assigns)
    node = ctx.tree.nodes[key]
    key = if node["isMultipleChoiceOption"], do: to_string(node["multipleChoiceParent"]), else: key

    case Passives.inspect_node(ctx, key) do
      nil ->
        reason = if Objective.set_node?(ctx.state, key), do: :set_node, else: :socket
        {:noreply, error(socket, reason)}

      entry ->
        focus = if params["focus"] == "true", do: key
        {:noreply, socket |> assign(inspected: entry, error: nil) |> project(focus)}
    end
  end

  def handle_event("uninspect", _, socket), do: {:noreply, socket |> assign(inspected: nil) |> project()}

  def handle_event("pin", %{"key" => key} = params, %{assigns: %{inspected: %{key: key} = entry}} = socket) do
    goal = socket.assigns.goal
    choice = if entry.options == [], do: true, else: params["choice"]
    update_goal(socket, %{goal | pins: Map.put(goal.pins, key, choice), excluded: MapSet.delete(goal.excluded, key)})
  end

  def handle_event("exclude", %{"key" => key}, %{assigns: %{inspected: %{key: key}}} = socket) do
    goal = socket.assigns.goal
    update_goal(socket, %{goal | excluded: MapSet.put(goal.excluded, key), pins: Map.delete(goal.pins, key)})
  end

  def handle_event("remove", %{"key" => key}, socket) do
    goal = socket.assigns.goal
    update_goal(socket, %{goal | excluded: MapSet.delete(goal.excluded, key), pins: Map.delete(goal.pins, key)})
  end

  def handle_event("generate", _, socket) do
    %{workspace: ws, current_scope: scope, at: at, goal: goal} = socket.assigns
    job = {:routes, make_ref()}

    {:noreply,
     socket
     |> assign(job: job, error: nil, inspected: nil)
     |> project()
     |> start_async(job, fn -> Explore.routes(scope, ws, at, goal) end)}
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

  def handle_event("copy", _, %{assigns: %{selected: %Routing{} = route}} = socket) do
    confirm(socket, route, :copy)
  end

  def handle_event("replace", _, %{assigns: %{selected: %Routing{} = route}} = socket) do
    case Explore.replacement(socket.assigns.current_scope, socket.assigns.workspace, route) do
      {:ok, current} -> confirm(socket, current, :replace)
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

  defp search(socket, query, limit) do
    {items, more} = Passives.find(context(socket.assigns), query, limit)
    assign(socket, query: query, found: items, more: more, limit: limit)
  end

  defp update_goal(%{assigns: %{goal: goal}} = socket, goal), do: {:noreply, socket}

  defp update_goal(socket, goal) do
    s = socket.assigns
    {:ok, tree} = Trees.fetch(s.revision)

    case Objective.validate(tree, s.class, s.state, goal) do
      :ok ->
        send(self(), {:route_goal, s.at, goal})
        {:noreply, reset(socket, goal)}

      {:error, reason} ->
        {:noreply, error(socket, reason)}
    end
  end

  defp reset(socket, goal) do
    ctx = context(%{socket.assigns | goal: goal})
    pinned = for {key, choice} <- Enum.sort(goal.pins), do: Passives.describe(ctx, key, choice)
    excluded = for key <- Enum.sort(goal.excluded), do: Passives.describe(ctx, key)

    constrained =
      Enum.any?(pinned ++ excluded, fn entry ->
        node = ctx.tree.nodes[entry.key]
        node["ascendancyId"] || node["unlockConstraint"]["ascendancy"]
      end)

    socket
    |> assign(
      goal: goal,
      pinned: pinned,
      excluded: excluded,
      constrained: constrained,
      inspected: nil,
      routes: [],
      selected: nil,
      skipped: [],
      error: nil,
      changes: [],
      query: "",
      found: [],
      more: false,
      limit: 6
    )
    |> project()
  end

  defp select(socket, route) do
    changes = changes(socket.assigns, route, socket.assigns.state)

    socket
    |> assign(selected: route, changes: changes, inspected: nil, error: nil)
    |> project()
  end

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
    %{new | choice: "#{from} → #{to}"}
  end

  defp changed_entry(old, new), do: %{new | name: "#{old.name} → #{new.name}"}

  defp names(change) do
    Enum.map_join(change.entries, ", ", fn entry ->
      if entry.choice, do: "#{entry.name} (#{entry.choice})", else: entry.name
    end)
  end

  # Send public socket keys and visual states only. Reports, objectives and
  # all save actions are resolved against the LiveComponent's private state.
  defp project(socket, focus \\ nil) do
    s = socket.assigns
    route = s.selected
    plan = if route, do: route.tree, else: Routing.current_tree(s.state)

    {added, removed, previous} =
      if route do
        {:ok, tree} = Trees.fetch(s.revision)
        original = Passives.context(tree, s.class, s.state, %{ascendancy: s.state["ascendancy"]})
        changed = route.delta.changed
        added = route.delta.added ++ changed
        removed = route.delta.refunded
        set_changes = route.delta.sets[s.set][:changed] || []

        {added ++ set_changes ++ child_sockets(tree, plan, added),
         removed ++ child_sockets(tree, s.state, removed ++ changed), Passives.connections(original, s.set)}
      else
        {[], [], []}
      end

    preview = %{
      plan: %{plan | "ascendancy" => s.goal.ascendancy},
      set: s.set,
      added: added,
      removed: removed,
      previous: previous,
      required: Map.keys(s.goal.pins),
      excluded: MapSet.to_list(s.goal.excluded),
      selected: s.inspected && s.inspected.key,
      focus: focus,
      route: route && route.mode
    }

    assign(socket, preview: JSON.encode!(preview))
  end

  defp child_sockets(tree, plan, keys) do
    for key <- keys, id = plan["allocated"][key], tree.nodes[id]["isMultipleChoiceOption"], do: id
  end

  defp status(node, route, goal) do
    key = node.key

    allocation =
      cond do
        route && key in route.delta.refunded -> "Refunded in preview"
        route && key in route.delta.changed -> "Changed in preview"
        route && key in route.delta.added -> "Added in preview"
        node.selected -> "Allocated"
        true -> nil
      end

    pin =
      cond do
        Map.has_key?(goal.pins, key) -> "Required"
        MapSet.member?(goal.excluded, key) -> "Excluded"
        true -> nil
      end

    Enum.join(Enum.reject([node.type, allocation, pin], &is_nil/1), " · ")
  end

  defp confirm(socket, route, action) do
    s = socket.assigns
    # The current build can differ from both the milestone and its preview.
    changes =
      if action == :replace and s.at != :current do
        changes(s, route, s.workspace.plan)
      else
        Enum.filter(s.changes, & &1.set)
      end

    confirm = %{action: action, route: route, changes: changes, nonce: Ecto.UUID.generate()}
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
    do: "This route uses #{cost.ascendancy} of #{cost.ascendancy_limit} Ascendancy points. Remove an Ascendancy pin."

  defp message({:passive_limit, cost}, _),
    do: "This route needs #{cost.passive} points. Only #{cost.limit} are available."

  defp message(:set_limit, _), do: "This route leaves too few points for your weapon sets."
  defp message(:empty, _), do: "Require at least one passive."
  defp message(:ascendancy, _), do: "Your current Ascendancy has allocated passives. Change it in the planner first."
  defp message(:conflict, _), do: "A required passive or weapon set depends on an excluded node. Check your choices."

  defp message(:socket, _),
    do: "Choose a shared passive on this tree. Remove incompatible pins before switching Ascendancy."

  defp message(:set_node, _), do: "That passive belongs to a weapon set. Routes preserve those allocations."
  defp message(:choice, _), do: "Choose an effect for this socket and check its prerequisites."
  defp message(:weapon_set, _), do: "Could not reconnect a weapon set. Keep a passive next to that branch."

  defp message(:limit, _),
    do: "Use up to #{Objective.limits().pins} required and #{Objective.limits().excluded} excluded passives."

  defp message(:busy, _), do: "Another route search is running. Please try again in a moment."
  defp message(:timeout, _), do: "The search reached its time limit. Try fewer pins."
  defp message(:incompatible, _), do: "This tree is incompatible with the current skills or Gear. Check weapon set III."
  defp message(:invalid, _), do: "Choose a build name between 1 and 60 characters."
  defp message(:database, _), do: "Could not reach your account. Please try again."
  defp message(:unchanged, _), do: "This is already the current tree."
  defp message(:calculation_failed, _), do: "The search was interrupted. Try again."
  defp message(_, _), do: "No valid route found within this search. Try fewer pins or relax an exclusion."

  defp label(:keep), do: "Extend"
  defp label(:reuse), do: "Prefer reuse"
  defp label(:fresh), do: "From class start"

  defp point_label(route) do
    total = route.budget.passive + Enum.max(Map.values(route.sets), fn -> 0 end)
    if total == 1, do: "1 pt", else: "#{total} pts"
  end

  defp copy_name(name) do
    String.codepoints(name) |> Enum.take(52) |> Enum.join() |> String.trim_trailing() |> Kernel.<>(" · Route")
  end

  defp branch_name(branches, id) do
    Enum.find_value(branches, fn {name, key} -> if key == (id || ""), do: name end)
  end

  # Put new failures before pre-existing ones. The full report below
  # still explains which requirements and effects changed on each set.
  defp requirements(assigns) do
    notices =
      assigns.changes
      |> Enum.sort()
      |> Enum.flat_map(&notices/1)
      |> Enum.sort_by(&elem(&1, 0), :desc)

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

  defp notices({set, :removed}), do: [{true, "Set #{Results.numeral(set)} will no longer be available."}]

  defp notices({set, change}) do
    slots = Enum.sort(Map.keys(change.blocked))
    {existing, blocked} = Enum.split_with(slots, &(&1 in change.already_blocked))
    missing = Enum.uniq(change.missing_weapons)
    new = for %{weapon: :missing, name: name} <- change.skills, do: name

    for {changed, label, names} <- [
          {true, "can no longer equip", Enum.map(blocked, &Results.slot_name/1)},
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
        <Results.changes change={diff} />
        <p :for={text <- diff.interactions} class="hint">{text}</p>
    <% end %>
    """
  end

  embed_templates "finder/*"
end
