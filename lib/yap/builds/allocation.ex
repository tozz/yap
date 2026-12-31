defmodule Yap.Builds.Allocation do
  @moduledoc """
  Validates one tree allocation. Shared passives must stand on their own.
  Each weapon set can then extend that tree independently.
  """

  alias Yap.Trees
  alias Yap.Trees.{Graph, Native}

  @blocked ~w(classStartIndex isAscendancyStart isMastery isBlighted isMultipleChoiceOption)
  @attributes ~w(str dex int)

  def valid?(tree, character, %{"allocated" => nodes, "ascendancy" => asc} = plan)
      when is_map(nodes) and map_size(nodes) <= 200 do
    sets = Map.get(plan, "sets", %{})
    travel = travel_choices(tree.choices["wisdom"], nodes)

    # Most trial refunds fail by disconnecting a branch. Reject those
    # before checking each socket's point pool and selected option.
    with true <- is_map(sets) and map_size(sets) <= 3,
         {:ok, roots, pool} <- starts(character, asc),
         true <- connected?(tree, roots, nodes, asc),
         true <- legal?(tree, nodes, pool, :shared, travel) do
      budget = budget(tree, nodes)
      manifold = Map.has_key?(nodes, tree.choices["manifold"])
      available = if manifold, do: ~w(1 2 3), else: ~w(1 2)

      budget.passive <= budget.limit and budget.ascendancy <= budget.ascendancy_limit and
        Enum.all?(sets, fn {set, branch} ->
          set in available and is_map(branch) and map_size(branch) <= 200 and
            not Enum.any?(Map.keys(branch), &Map.has_key?(nodes, &1)) and legal?(tree, branch, pool, :set, travel) and
            within_set?(tree, branch, budget.set_limit, manifold) and
            connected?(tree, roots, Map.merge(nodes, branch), asc)
        end)
    else
      _ -> false
    end
  end

  def valid?(_, _, _), do: false

  defp starts(character, nil), do: {:ok, [character["start"]], nil}

  defp starts(character, asc) do
    case Enum.find(character["ascendancies"], &(&1["id"] == asc)) do
      nil -> :error
      match -> {:ok, [character["start"], match["start"]], match["base"] || asc}
    end
  end

  defp travel_choices(%{"key" => key, "effects" => effects}, nodes) when is_map_key(nodes, key),
    do: @attributes ++ Map.keys(effects)

  defp travel_choices(_, _), do: @attributes

  defp legal?(tree, nodes, pool, mode, travel) do
    Enum.all?(nodes, fn {key, value} ->
      node = tree.nodes[key]

      eligible?(tree, key, pool, mode) and value?(tree.choices, key, node, value, travel)
    end)
  end

  @doc "Check the socket and its point pool, before choices, unlocks and connectivity."
  def eligible?(tree, key, pool, mode) do
    node = tree.nodes[key]

    is_map(node) and (is_nil(node["ascendancyId"]) or node["ascendancyId"] == pool) and
      not Enum.any?(@blocked, &node[&1]) and key not in tree.choices["placeholders"] and
      not String.starts_with?(node["id"], ["QuestFlagRewardPassive", "DeliriumAnoint_"]) and
      allowed_in?(mode, tree.choices, key, node)
  end

  defp allowed_in?(:shared, rules, key, _node), do: key not in rules["masteries"]

  defp allowed_in?(:set, rules, key, node) do
    key in rules["masteries"] or
      (is_nil(node["ascendancyId"]) and node["isJewelSocket"] != true and node["isKeystone"] != true)
  end

  defp value?(_, _, %{"isGenericAttribute" => true}, value, travel), do: value in travel

  defp value?(rules, key, _node, value, _travel) do
    case rules["options"][key] do
      nil -> value == true
      options -> Enum.any?(options, &(&1["key"] == value))
    end
  end

  defp option(tree, key, value) do
    Enum.find(tree.choices["options"][key] || [], &(&1["key"] == value))
  end

  @doc "The same point pools for validation and route comparisons, including extra points and conversions."
  def budget(tree, nodes) do
    {passive, ascendancy, granted, converted} =
      Enum.reduce(nodes, {0, 0, 0, 0}, fn {key, value}, {passive, asc, extra, converted} ->
        node = tree.nodes[key]
        cost = if node["isFree"], do: 0, else: 1

        if node["ascendancyId"] do
          child = option(tree, key, value)
          bonus = if child["child"], do: tree.nodes[value]["grantedPassivePoints"] || 0, else: 0
          granted = (node["grantedPassivePoints"] || 0) + bonus
          {passive, asc + cost, extra + granted, converted + Map.get(tree.choices["conversions"], key, 0)}
        else
          {passive + cost, asc, extra, converted}
        end
      end)

    campaign = tree.limits["quests"]
    limit = tree.limits["level"] - 1 + campaign + granted

    %{
      passive: passive,
      limit: limit,
      ascendancy: ascendancy,
      ascendancy_limit: tree.limits["ascendancy"],
      set_limit: min(max(limit - passive, 0), campaign + converted)
    }
  end

  defp within_set?(tree, branch, capacity, manifold) do
    masteries = Enum.count(tree.choices["masteries"], &Map.has_key?(branch, &1))
    set_cost(tree, branch) <= capacity and (masteries == 0 or (manifold and masteries == 1))
  end

  def set_cost(tree, branch), do: Enum.count(branch, fn {key, _} -> tree.nodes[key]["isFree"] != true end)

  defp connected?(tree, roots, nodes, asc) do
    MapSet.size(reachable(tree, roots, nodes, asc)) == map_size(nodes)
  end

  @doc """
  Purchased sockets still connected after an edit, excluding implicit starts.
  Open gates only when their prerequisites are themselves reachable. A
  branch cannot unlock its own only path.
  """
  def reachable(tree, roots, nodes, asc) do
    Native.connected(Trees.native_graph(tree, nodes), roots, nodes) || walk(tree, roots, nodes, asc)
  end

  defp walk(tree, roots, nodes, asc) do
    {gated, open} = Map.split_with(nodes, fn {key, _} -> tree.nodes[key]["unlockConstraint"] != nil end)
    starts = for {key, value} <- nodes, start = option(tree, key, value)["start"], do: start
    roots = Enum.uniq(starts ++ roots)
    reached = visit(tree, roots, open, gated, asc)
    MapSet.difference(reached, MapSet.new(roots))
  end

  defp visit(tree, roots, open, gated, asc) do
    reached = Graph.reachable(tree.links, roots, open)
    supported = include_radius(tree, open, reached, tree.choices["entwined"])

    if map_size(gated) == 0 do
      supported
    else
      {ready, locked} =
        Map.split_with(gated, fn {key, _} ->
          constraint = tree.nodes[key]["unlockConstraint"]

          constraint["ascendancy"] in [nil, asc] and
            Enum.all?(constraint["nodes"], fn id ->
              id = to_string(id)

              case tree.choices["owners"][id] do
                nil -> MapSet.member?(supported, id)
                owner -> MapSet.member?(supported, owner) and open[owner] == id
              end
            end)
        end)

      if map_size(ready) > 0 do
        visit(tree, roots, Map.merge(open, ready), locked, asc)
      else
        supported
      end
    end
  end

  # A radius purchase can satisfy a prerequisite (for example one of the
  # three Chalices), but never adds a starting point for the next walk.
  defp include_radius(tree, nodes, reached, %{"key" => key, "radius" => radius}) do
    if MapSet.member?(reached, key) do
      anchors = for id <- reached, tree.nodes[id]["isKeystone"], do: tree.nodes[id]

      for {id, _} <- nodes,
          not MapSet.member?(reached, id),
          node = tree.nodes[id],
          radius_supported?(node, anchors, radius),
          into: reached,
          do: id
    else
      reached
    end
  end

  defp include_radius(_, _, reached, nil), do: reached

  @doc "An isolated Entwined Realities purchase must not be used as a path or anchor."
  def radius_supported?(node, anchors, radius) do
    is_nil(node["ascendancyId"]) and node["isKeystone"] != true and node["isJewelSocket"] != true and
      Enum.any?(anchors, fn anchor ->
        (anchor["x"] - node["x"]) ** 2 + (anchor["y"] - node["y"]) ** 2 <= radius ** 2
      end)
  end
end
