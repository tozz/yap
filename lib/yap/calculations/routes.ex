defmodule Yap.Calculations.Routes do
  @moduledoc """
  Generate a shared allocation for the same class and immutable tree.
  Keep the source weapon branches and non-excluded Ascendancy purchases
  by default. Starting over frees both pools. All modes pass through the
  same independent allocation validator.
  """

  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Objective, Paths, Travel}
  alias Yap.Trees.Graph

  def prepare(tree, class, original, goal, purpose \\ :routes, providers \\ %{}) do
    with :ok <- Objective.validate(tree, class, original, goal, purpose),
         :ok <- ready(goal, purpose),
         state = starting_state(tree, class, original, goal),
         :ok <- compatible_sets(state, goal),
         {:ok, required} <- dependencies(tree, state, %{goal | pins: Map.merge(providers, goal.pins)}) do
      character = tree.classes[class]
      branch = Objective.branch(character, goal.ascendancy)
      pool = branch["base"] || branch["id"]
      sets = state["sets"] || %{}
      set_keys = MapSet.new(for {_, nodes} <- sets, key <- Map.keys(nodes), do: key)

      eligible =
        for {key, _} <- tree.nodes,
            not MapSet.member?(set_keys, key),
            not MapSet.member?(goal.excluded, key),
            Objective.available?(tree, key, pool, goal.ascendancy),
            do: key

      {asc, ordinary} = Enum.split_with(eligible, &tree.nodes[&1]["ascendancyId"])
      transit = &transit?(tree, &1, tree.nodes[&1], required, state["allocated"])
      {asc, manual} = Enum.split_with(asc, transit)
      choices = Enum.filter(manual, &(tree.nodes[&1]["isNotable"] && is_map_key(tree.choices["options"], &1)))
      roots = [character["start"] | extra_starts(tree, required)]

      request = %{
        class: class,
        purpose: purpose,
        comparison: purpose in [:equipment, :fit],
        fit_only: purpose == :fit,
        state: state,
        original: original["allocated"],
        goal: goal,
        limits: allowance(tree, goal, purpose),
        required: required,
        branch: branch["start"],
        asc: asc,
        asc_choices: choices,
        roots: Enum.uniq(roots),
        ordinary: Enum.filter(ordinary, transit)
      }

      retained = if goal.origin == :current, do: surviving(tree, character, request)
      {:ok, Map.put(request, :retained, retained)}
    end
  end

  # A split can use the same skill and weapon on both sets. Before the
  # first allocation the second equipped hand distinguishes that case.
  def split_character?(%{purpose: :character, state: state}) do
    not is_nil(state["gear"]["main2"]) and Enum.any?(state["skills"] || [], &(&1["set"] in ["2", "all"]))
  end

  def split_character?(_), do: false

  # In an equipment experiment the item itself can be the only goal.
  # The ordinary Routes workflow still requires a pin or weighted goal.
  defp ready(%{kind: :route}, purpose) when purpose in [:equipment, :fit], do: :ok
  defp ready(goal, _), do: Objective.ready(goal)

  defp allowance(tree, goal, purpose) when purpose in [:equipment, :fit],
    do: Objective.allowance(tree, %{goal | kind: :tree})

  defp allowance(tree, goal, _), do: Objective.allowance(tree, goal)

  defp starting_state(_, _, state, %{origin: :class}), do: state |> Map.delete("sets") |> Map.put("allocated", %{})

  defp starting_state(tree, class, state, goal), do: travel_choices(tree, class, state, goal)

  # A saved shared target can belong to a weapon set in another
  # snapshot. This is a feasibility check on the chosen starting point.
  defp compatible_sets(state, goal) do
    if Objective.set_conflict?(state, goal) do
      {:error, :set_node}
    else
      :ok
    end
  end

  # Match an explicit Wisdom refund in the planner. Keep paid sockets
  # in their original pools. The comparison still uses the saved snapshot
  # so every conversion appears as a changed choice before saving.
  defp travel_choices(tree, class, state, goal) do
    wisdom = tree.choices["wisdom"]

    if wisdom && state["allocated"][wisdom["key"]] && MapSet.member?(goal.excluded, wisdom["key"]) do
      fallback = Objective.new(tree, class, state).travel

      convert = fn nodes ->
        Map.new(nodes, fn {key, value} ->
          if tree.nodes[key]["isGenericAttribute"] && Map.has_key?(wisdom["effects"], value) do
            {key, fallback}
          else
            {key, value}
          end
        end)
      end

      state = Map.update!(state, "allocated", convert)

      if state["sets"] do
        Map.update!(state, "sets", &Map.new(&1, fn {set, branch} -> {set, convert.(branch)} end))
      else
        state
      end
    else
      state
    end
  end

  # Dropping an excluded leaf (e.g. Lethal Venom) does not require
  # abandoning a whole ordinary tree. Keep every remaining purchase if
  # it still stands alone, including any explicitly changed variant.
  defp surviving(tree, character, request) do
    %{state: state, goal: goal, required: required} = request
    kept = Map.drop(state["allocated"], MapSet.to_list(goal.excluded))
    kept = Map.merge(kept, Map.take(required, Map.keys(kept)))
    candidate = %{state | "allocated" => kept, "ascendancy" => goal.ascendancy}

    if Allocation.valid?(tree, character, candidate) do
      kept
    else
      reconnect(tree, character, request, candidate)
    end
  end

  # Excluding an interior socket can strand several otherwise legal branches.
  # Reconnect each component, charging only for new purchases. The original
  # islands are free to cross but cannot act as independent class starts.
  defp reconnect(tree, character, request, candidate) do
    kept = candidate["allocated"]
    weights = Map.new(request.ordinary, &{&1, if(Map.has_key?(kept, &1), do: 0, else: 1)})
    asc = Enum.filter(Map.keys(request.required), &tree.nodes[&1]["ascendancyId"])

    # Include the purchases that enable any new class starts first.
    with {:ok, special} <- connect_asc(tree, request, %{}, asc, :keep),
         nodes = purchases(tree, request, kept, special),
         {:ok, restored} <- reconnect_groups(tree, request, nodes, weights),
         true <- Allocation.valid?(tree, character, %{candidate | "allocated" => restored}) do
      restored
    else
      _ -> nil
    end
  end

  # An alternative path through a gate may only open once the preceding
  # component is restored. Never let a disconnected gate unlock itself.
  defp reconnect_groups(tree, request, nodes, weights) do
    starts = request.roots ++ List.wrap(request.branch)
    supported = Allocation.reachable(tree, starts, nodes, request.goal.ascendancy)
    restored = Map.take(nodes, MapSet.to_list(supported))
    available = open_costs(tree, weights, restored)
    reachable = Graph.reachable(tree.links, request.roots, available)
    stranded = Map.take(nodes, MapSet.to_list(MapSet.difference(reachable, supported)))

    if map_size(stranded) == 0 do
      support_sets(tree, request, restored, weights)
    else
      roots = Graph.reachable(tree.links, request.roots, restored)
      groups = components(tree.links, stranded, MapSet.new(), [])

      with {:ok, path} <- attach(tree, groups, roots, available),
           repaired = purchases(tree, request, nodes, path),
           true <- map_size(repaired) > map_size(nodes) do
        reconnect_groups(tree, request, repaired, weights)
      else
        _ -> {:error, :no_route}
      end
    end
  end

  def modes(%{state: %{"allocated" => nodes}}) when map_size(nodes) == 0, do: [:fresh]
  def modes(%{retained: nil}), do: [:reuse, :fresh]
  def modes(_), do: [:keep, :reuse, :fresh]

  def generate(tree, request, mode) when mode in [:keep, :reuse, :fresh] do
    connect_route(tree, request, mode, costs(request.ordinary, request.state["allocated"], mode))
  end

  # Break shortest-path ties in favour of useful transit nodes. One
  # extra purchase always costs more than every possible tie-break.
  def efficient(tree, request, scores, mode \\ :efficient) do
    unit = 1 + Enum.sum_by(scores, fn {_, score} -> abs(score) end)
    costs = Map.new(request.ordinary, &{&1, unit - Map.get(scores, &1, 0)})
    connect_route(tree, request, mode, costs)
  end

  defp connect_route(tree, request, mode, regular_cost) do
    held = if mode == :keep, do: request.retained, else: %{}
    roots = Graph.reachable(tree.links, request.roots, held)

    # Detours and cluster reroutes add destinations after prepare/6.
    # Expand their gates before pathfinding, just like the original pins.
    with {:ok, required} <- unlock(tree, request.goal, request.state, request.required, Map.keys(request.required)),
         request = %{request | required: required},
         keys = Map.keys(required) -- Map.keys(held),
         {asc, ordinary} = Enum.split_with(keys, &tree.nodes[&1]["ascendancyId"]),
         {:ok, special} <- connect_asc(tree, request, held, asc, mode),
         known = purchases(tree, request, held, special),
         {:ok, path} <- connect(tree, request, regular_cost, roots, ordinary, known),
         shared = purchases(tree, request, known, path),
         {:ok, allocated} <- support_sets(tree, request, shared, regular_cost) do
      case finish(tree, request, mode, allocated) do
        {:error, reason} = error when reason == :set_limit or elem(reason, 0) == :passive_limit ->
          Enum.find_value(Yap.Calculations.Ascendancy.Selection.grants(tree, request, allocated), error, fn funded ->
            case finish(tree, request, mode, funded) do
              {:ok, _} = route -> route
              _ -> nil
            end
          end)

        result ->
          result
      end
    end
  end

  # A detour can meet the pins more cheaply when planned together. It
  # never changes the player's mandatory pins or bypasses validation.
  def via(tree, request, key) do
    required = purchases(tree, request, request.required, [key])
    generate(tree, %{request | required: required}, :fresh)
  end

  # Inspect all variants when quoting a path. Automatic proposals are
  # restricted to individually reviewed options in Ascendancy.Variants.
  def review_path(tree, request, nodes, key) do
    review = %{request | asc: request.asc ++ request.asc_choices}
    connect_asc(tree, review, nodes, [key], :fresh)
  end

  # Pinning saves only the inspected node. A different variant selected
  # by this preview cannot be used in transit on the next search.
  def ascendancy_pin?(_, %{asc_choices: []}, _, _), do: true

  def ascendancy_pin?(tree, request, nodes, key) do
    available = Map.take(nodes, [key | request.asc])
    open = open_costs(tree, available, available)
    MapSet.member?(Graph.reachable(tree.links, [request.branch], open), key)
  end

  def finish(tree, request, mode, allocated) do
    %{state: state, goal: goal} = request
    candidate = %{state | "allocated" => allocated, "ascendancy" => goal.ascendancy}
    budget = Allocation.budget(%{tree | limits: request.limits}, allocated)
    set_points = Map.new(state["sets"] || %{}, fn {set, branch} -> {set, Allocation.set_cost(tree, branch)} end)

    cond do
      budget.ascendancy > budget.ascendancy_limit ->
        {:error, {:ascendancy_limit, budget}}

      budget.passive > budget.limit ->
        {:error, {:passive_limit, budget}}

      Enum.any?(set_points, fn {_, points} -> points > budget.set_limit end) ->
        {:error, :set_limit}

      Enum.any?(goal.excluded, &Map.has_key?(allocated, &1)) or
          Enum.any?(request.required, fn {key, value} ->
            allocated[key] != value and not Travel.flexible?(request, key, allocated[key])
          end) ->
        {:error, :conflict}

      not Allocation.valid?(tree, tree.classes[request.class], candidate) ->
        {:error, :no_route}

      true ->
        {:ok, %{mode: mode, tree: Map.take(candidate, ~w(allocated ascendancy sets)), budget: budget, sets: set_points}}
    end
  end

  defp costs(keys, original, :reuse) do
    Map.new(keys, fn key -> {key, if(Map.has_key?(original, key), do: 3, else: 4)} end)
  end

  defp costs(keys, _, _), do: Map.new(keys, &{&1, 1})

  defp connect_asc(_, _, _, [], _), do: {:ok, MapSet.new()}

  defp connect_asc(tree, request, held, targets, mode) do
    roots = Graph.reachable(tree.links, [request.branch], held)
    weights = costs(request.asc, request.state["allocated"], mode)
    connect(tree, request, weights, roots, targets, held)
  end

  # A socket cannot serve as its own shortcut to its prerequisites. Buy
  # each available group first, then open all gates it unlocks.
  defp connect(_, _, _, _, [], _), do: {:ok, MapSet.new()}

  defp connect(tree, request, costs, roots, targets, known) do
    open = open_costs(tree, costs, known)
    {ready, pending} = Enum.split_with(targets, &Map.has_key?(open, &1))

    case {ready, pending} do
      {[], [key | _]} ->
        {:error, {:unreachable, key}}

      _ ->
        {radius, physical} = split_radius(tree, ready, known, tree.choices["entwined"])

        with {:ok, path} <- Paths.connect(tree.links, open, roots, physical),
             bought = Enum.into(radius, path),
             next = purchases(tree, request, known, bought),
             {:ok, more} <- connect(tree, request, costs, MapSet.union(roots, path), pending, next) do
          {:ok, MapSet.union(bought, more)}
        end
    end
  end

  # Held keystones are already connected, and newly required keystones in
  # this wave must receive a path. Their radius can satisfy other targets
  # in the same wave, but only physical paths become roots for later ones.
  defp split_radius(tree, ready, known, %{"key" => key, "radius" => radius}) when is_map_key(known, key) do
    anchors = for id <- Map.keys(known) ++ ready, tree.nodes[id]["isKeystone"], do: tree.nodes[id]
    Enum.split_with(ready, &Allocation.radius_supported?(tree.nodes[&1], anchors, radius))
  end

  defp split_radius(_, ready, _, _), do: {[], ready}

  defp open_costs(tree, costs, known) do
    Map.filter(costs, fn {key, _} -> unlocked?(tree, known, key) end)
  end

  def unlocked?(tree, known, key) do
    Enum.all?(tree.nodes[key]["unlockConstraint"]["nodes"] || [], fn id ->
      target = to_string(id)

      case tree.choices["owners"][target] do
        nil -> Map.has_key?(known, target)
        owner -> known[owner] == target
      end
    end)
  end

  def purchases(tree, request, nodes, keys) do
    for key <- keys, into: nodes do
      choice =
        request.required[key] || request.state["allocated"][key] || value(tree, key, Objective.travel(request.goal))

      {key, choice}
    end
  end

  # Do not silently allocate a new keystone or choose a variant in transit.
  defp transit?(tree, key, node, fixed, original) do
    Map.has_key?(fixed, key) or Map.has_key?(original, key) or
      (node["isKeystone"] != true and not Map.has_key?(tree.choices["options"], key))
  end

  defp extra_starts(tree, required) do
    for {key, choice} <- required,
        option <- tree.choices["options"][key] || [],
        option["key"] == choice,
        start = option["start"],
        do: start
  end

  defp value(tree, key, attribute) do
    if tree.nodes[key]["isGenericAttribute"], do: attribute, else: true
  end

  defp dependencies(tree, state, goal) do
    retained =
      for {key, choice} <- state["allocated"],
          tree.nodes[key]["ascendancyId"],
          not MapSet.member?(goal.excluded, key),
          into: %{},
          do: {key, choice}

    required =
      for {key, choice} <- goal.pins, into: retained do
        if tree.nodes[key]["isGenericAttribute"] do
          {key, state["allocated"][key] || Objective.travel(goal)}
        else
          {key, choice}
        end
      end

    # Weapon sets stay in place, so their gates need to keep any
    # prerequisites purchased on the shared tree as well.
    set_keys = for {_, branch} <- state["sets"] || %{}, key <- Map.keys(branch), do: key
    unlock(tree, goal, state, required, Map.keys(required) ++ Enum.uniq(set_keys))
  end

  defp unlock(_, _, _, required, []), do: {:ok, required}

  defp unlock(tree, goal, state, required, [key | rest]) do
    needs = tree.nodes[key]["unlockConstraint"]["nodes"] || []

    result =
      Enum.reduce_while(needs, {required, rest}, fn id, {fixed, pending} ->
        target = to_string(id)
        owner = tree.choices["owners"][target] || tree.nodes[target]["multipleChoiceParent"]
        socket = if owner, do: to_string(owner), else: target

        selected =
          if owner do
            target
          else
            fixed[socket] || state["allocated"][socket] || value(tree, socket, Objective.travel(goal))
          end

        cond do
          # A valid set can satisfy a local dependency itself. Never move
          # that purchase into shared points or let it unlock shared nodes.
          Objective.set_node?(state, key) and Objective.set_node?(state, socket) ->
            {:cont, {fixed, pending}}

          MapSet.member?(goal.excluded, socket) or Objective.set_node?(state, socket) ->
            {:halt, :conflict}

          fixed[socket] == selected ->
            {:cont, {fixed, pending}}

          Map.has_key?(fixed, socket) or (selected == true and is_map_key(tree.choices["options"], socket)) ->
            {:halt, :choice}

          true ->
            {:cont, {Map.put(fixed, socket, selected), [socket | pending]}}
        end
      end)

    case result do
      {fixed, pending} -> unlock(tree, goal, state, fixed, pending)
      error -> {:error, error}
    end
  end

  # Only attach components that still need a physical connection. Another
  # set, or another island in this set, can already be covered by Entwined
  # Realities without providing a start for unrelated purchases.
  defp anchors(tree, request, nodes) do
    starts = request.roots ++ List.wrap(request.branch)

    for {_, branch} <- Enum.sort(request.state["sets"] || %{}), reduce: [] do
      groups ->
        supported = Allocation.reachable(tree, starts, Map.merge(nodes, branch), request.goal.ascendancy)
        ordinary = Map.reject(branch, fn {key, _} -> not is_nil(tree.nodes[key]["ascendancyId"]) end)
        components(tree.links, ordinary, supported, groups)
    end
  end

  defp components(_, nodes, _, groups) when map_size(nodes) == 0, do: groups

  defp components(links, nodes, supported, groups) do
    component = Graph.reachable(links, [Enum.min(Map.keys(nodes))], nodes)

    groups =
      if MapSet.subset?(component, supported) do
        groups
      else
        anchors = MapSet.new(for key <- component, adjacent <- Map.get(links, key, []), do: adjacent)
        [anchors | groups]
      end

    components(links, Map.drop(nodes, MapSet.to_list(component)), supported, groups)
  end

  defp support_sets(tree, request, nodes, weights) do
    case anchors(tree, request, nodes) do
      [] ->
        {:ok, nodes}

      groups ->
        # The last shared purchase may itself have unlocked a neighbour.
        roots = Graph.reachable(tree.links, request.roots, nodes)
        available = open_costs(tree, weights, nodes)

        with {:ok, path} <- attach(tree, groups, roots, available) do
          {:ok, purchases(tree, request, nodes, path)}
        end
    end
  end

  defp attach(tree, groups, roots, costs) do
    weights = Map.merge(costs, Map.new(roots, &{&1, 0}))
    groups = Enum.map(groups, fn group -> MapSet.filter(group, &Map.has_key?(weights, &1)) end)

    with {:ok, extended} <- Paths.attach(tree.links, weights, roots, groups) do
      {:ok, MapSet.difference(extended, roots)}
    end
  end
end
