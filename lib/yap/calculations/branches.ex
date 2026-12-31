defmodule Yap.Calculations.Branches do
  @moduledoc """
  Cost an optional branch from an already connected allocation. Walk the
  physical graph one paid socket at a time. At equal distance keep the path
  with the greater reviewed benefit, then break ties by socket key.
  """

  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Passives, Priorities, Routes, Travel}
  alias Yap.Trees
  alias Yap.Trees.{Graph, Native}

  def prepare(tree, request, profile) do
    available =
      for key <- request.ordinary,
          optional?(tree, key),
          into: MapSet.new(),
          do: key

    Map.put(profile, :available, available)
  end

  @doc "An ordinary socket that the planner can add without a manual choice."
  def optional?(tree, key) do
    node = tree.nodes[key]
    node["isFree"] != true and node["isKeystone"] != true and not is_map_key(tree.choices["options"], key)
  end

  # Try the neighbourhood first. A complete tree can still reach a
  # distant bonus or required attribute when nothing closer helps.
  def options(tree, request, profile, nodes, room, depth) do
    case options(tree, request, profile, nodes, min(room, depth)) do
      [] when room > depth -> options(tree, request, profile, nodes, room)
      nearby -> nearby
    end
  end

  def options(_, _, _, _, limit) when limit <= 0, do: []
  def options(_, _, %{scores: scores}, _, _) when map_size(scores) == 0, do: []

  def options(tree, request, profile, nodes, limit) do
    Native.rank(Trees.native_graph(tree, nodes), request.roots, profile, nodes, limit) ||
      walk_options(tree, request, profile, nodes, limit)
  end

  defp walk_options(tree, request, profile, nodes, limit) do
    connected = Graph.reachable(tree.links, request.roots, nodes)
    roots = Map.new(connected, &{&1, {0, []}})

    branches = walk(tree, profile, nodes, roots, connected, limit, %{})

    # Radius-only purchases can be taken directly. They cannot act as
    # roots to reach more sockets outside the radius.
    case tree.choices["entwined"] do
      %{"key" => key, "radius" => radius} when is_map_key(nodes, key) ->
        anchors = for k <- connected, tree.nodes[k]["isKeystone"], do: tree.nodes[k]

        for {id, score} <- profile.scores,
            score > 0,
            available?(tree, profile, nodes, id),
            Allocation.radius_supported?(tree.nodes[id], anchors, radius),
            into: branches,
            do: {id, branch(id, score, [id])}

      _ ->
        branches
    end
    |> Map.values()
    |> Enum.sort_by(&order/1)
  end

  # Try the shortest branch that can meet an outstanding item threshold.
  # Raw attributes only nominate a path. A fresh equipment evaluation
  # decides whether it actually enables the item and its dependent skills.
  def fitting(_, _, _, _, room, _) when room <= 0, do: []
  def fitting(_, _, _, %{equipment_needs: {[], _}}, _, _), do: []

  def fitting(tree, request, profile, route, room, recheck) do
    nodes = route.tree["allocated"]
    profile = Priorities.active(profile, nodes)
    assess = &recheck.(route, &1)
    {goals, _} = route.equipment_needs

    direct = fit(tree, request, profile, nodes, route.equipment_needs, room, assess)

    # A nearby percentage increase or reduction in requirements can
    # make several attributes affordable together. Try it independently
    # so it cannot crowd out a shorter path that buys only flat stats.
    adjusted =
      for step <- options(tree, request, %{profile | scores: profile.modifiers}, nodes, 1) |> Enum.take(2),
          seed = Routes.purchases(tree, request, nodes, step.path),
          {next, _} = needs <- [assess.(seed)],
          needs != route.equipment_needs,
          paths = fit(tree, request, profile, seed, needs, room - step.cost, assess),
          path <- include(paths, seed, length(next) < length(goals)),
          do: path

    Enum.uniq(endpoints(direct) ++ endpoints(adjusted))
  end

  defp endpoints([]), do: []
  defp endpoints([first | rest]), do: [first, List.last(rest, first)] |> Enum.uniq()

  defp include(paths, nodes, true), do: [nodes | paths]
  defp include(paths, _, false), do: paths

  defp fit(_, _, _, _, {[], _}, _, _), do: []
  defp fit(_, _, _, _, _, room, _) when room <= 0, do: []
  defp fit(_, _, _, _, :incompatible, _, _), do: []

  defp fit(tree, request, profile, nodes, {goals, spare}, room, assess) do
    scores =
      for {key, attributes} <- profile.attributes,
          gain = Enum.max(for goal <- goals, do: covered(goal, attributes)),
          gain > 0,
          into: %{},
          do: {key, gain}

    choices =
      for branch <- options(tree, request, %{profile | scores: scores}, nodes, room, 8) do
        gains = Priorities.total(%{profile | effects: profile.attributes}, branch.path)
        {remaining, free} = cover(goals, gains, spare + Map.get(gains, :travel, 0))
        solved = length(goals) - length(remaining)
        benefit = Priorities.benefit(profile, branch.path)
        order = {-solved / branch.cost, -branch.score / branch.cost, branch.cost, -benefit, branch.key}
        {order, branch, {remaining, free}, solved}
      end

    case Enum.min(choices, fn -> nil end) do
      nil ->
        []

      {_, branch, remaining, solved} ->
        expanded = Routes.purchases(tree, request, nodes, branch.path)

        # A newly wearable item can grant attributes toward the next
        # threshold. Recheck it before spending points on the old gaps.
        left = room - branch.cost
        next = if solved > 0 and left > 0, do: assess.(expanded), else: remaining

        fit(tree, request, profile, expanded, next, left, assess)
        |> include(expanded, solved > 0)
    end
  end

  # A travel choice can cover one attribute for several pieces at once.
  # Reserve it before testing a second stat so the same point cannot pay
  # for both Strength and Intelligence.
  defp cover(goals, gains, spare) do
    remaining = Enum.map(goals, &shortfall(&1, gains)) |> Enum.reject(&(&1 == %{}))

    choices =
      for goal <- remaining,
          cost = Travel.cost(goal),
          points = Enum.sum(Map.values(cost)),
          points <= spare,
          do: {points, cost}

    case Enum.min(choices, fn -> nil end) do
      nil ->
        {remaining, spare}

      {points, cost} ->
        cover(remaining, Travel.gains(cost), spare - points)
    end
  end

  defp covered(goal, %{travel: 1}), do: min(Passives.travel_amount(), Enum.max(Map.values(goal)))

  defp covered(goal, attrs) do
    Enum.sum_by(goal, fn {key, need} -> min(need, Map.get(attrs, key, 0)) end)
  end

  defp shortfall(goal, gains) do
    for {key, need} <- goal, left = need - Map.get(gains, key, 0), left > 0, into: %{}, do: {key, left}
  end

  defp walk(_, _, _, frontier, _, limit, found) when map_size(frontier) == 0 or limit == 0, do: found

  defp walk(tree, profile, nodes, frontier, visited, limit, found) do
    next =
      for {from, {negative, path}} <- frontier,
          key <- Map.get(tree.links, from, []),
          not MapSet.member?(visited, key),
          available?(tree, profile, nodes, key),
          reduce: %{} do
        acc ->
          step = {negative - Map.get(profile.scores, key, 0), [key | path]}
          Map.update(acc, key, step, &min(&1, step))
      end

    branches =
      for {key, {negative, path}} <- next,
          negative < 0,
          Map.get(profile.scores, key, 0) > 0,
          into: found,
          do: {key, branch(key, -negative, path)}

    next = bridge(tree, nodes, next, visited, tree.choices["entwined"])
    walk(tree, profile, nodes, next, Enum.into(Map.keys(next), visited), limit - 1, branches)
  end

  # When a paid step reaches an isolated Entwined purchase, the rest of
  # that island now costs nothing to traverse. Its bonuses were counted
  # already. It was never a starting point for the search.
  defp bridge(tree, nodes, frontier, visited, %{"key" => key}) when is_map_key(nodes, key) do
    for {step, path} <- frontier,
        adjacent <- Map.get(tree.links, step, []),
        is_map_key(nodes, adjacent),
        not MapSet.member?(visited, adjacent),
        socket <- Graph.reachable(tree.links, [adjacent], nodes),
        reduce: frontier do
      acc -> Map.update(acc, socket, path, &min(&1, path))
    end
  end

  defp bridge(_, _, frontier, _, _), do: frontier

  defp available?(tree, profile, nodes, key) do
    not is_map_key(nodes, key) and MapSet.member?(profile.available, key) and Routes.unlocked?(tree, nodes, key)
  end

  defp branch(key, score, path), do: %{key: key, score: score, path: path, cost: length(path)}
  defp order(b), do: {-b.score / b.cost, -b.score, b.key}
end
