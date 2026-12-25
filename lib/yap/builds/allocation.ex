defmodule Yap.Builds.Allocation do
  @moduledoc """
  Validates one tree allocation. Shared passives must stand on their own.
  Each weapon set can then extend that tree independently.
  """

  alias Yap.Trees.Graph

  @blocked ~w(classStartIndex isAscendancyStart isMastery isBlighted isMultipleChoiceOption)
  @attributes ~w(str dex int)

  def valid?(tree, character, %{"allocated" => nodes, "ascendancy" => asc} = plan)
      when is_map(nodes) and map_size(nodes) <= 200 do
    sets = Map.get(plan, "sets", %{})

    with true <- is_map(sets) and map_size(sets) <= 3,
         {:ok, roots, pool} <- starts(character, asc),
         true <- legal?(tree, nodes, pool, :shared),
         true <- connected?(tree, roots, nodes, asc) do
      {passive, ascendancy, converted} = costs(tree, nodes)
      campaign = tree.limits["quests"]
      left = tree.limits["level"] - 1 + campaign - passive
      capacity = min(left, campaign + converted)
      manifold = Map.has_key?(nodes, tree.choices["manifold"])
      available = if manifold, do: ~w(1 2 3), else: ~w(1 2)

      left >= 0 and ascendancy <= tree.limits["ascendancy"] and
        Enum.all?(sets, fn {set, branch} ->
          set in available and is_map(branch) and map_size(branch) <= 200 and
            not Enum.any?(Map.keys(branch), &Map.has_key?(nodes, &1)) and legal?(tree, branch, pool, :set) and
            within_set?(tree, branch, capacity, manifold) and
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

  defp legal?(tree, nodes, pool, mode) do
    Enum.all?(nodes, fn {key, value} ->
      node = tree.nodes[key]

      is_map(node) and (is_nil(node["ascendancyId"]) or node["ascendancyId"] == pool) and
        not Enum.any?(@blocked, &node[&1]) and key not in tree.choices["placeholders"] and
        not String.starts_with?(node["id"], ["QuestFlagRewardPassive", "DeliriumAnoint_"]) and
        allowed_in?(mode, tree.choices, key, node) and value?(tree.choices, key, node, value)
    end)
  end

  defp allowed_in?(:shared, rules, key, _node), do: key not in rules["masteries"]

  defp allowed_in?(:set, rules, key, node) do
    key in rules["masteries"] or
      (is_nil(node["ascendancyId"]) and node["isJewelSocket"] != true and node["isKeystone"] != true)
  end

  defp value?(_, _, %{"isGenericAttribute" => true}, value), do: value in @attributes

  defp value?(rules, key, _node, value) do
    case rules["options"][key] do
      nil -> value == true
      options -> Enum.any?(options, &(&1["key"] == value))
    end
  end

  defp option(tree, key, value) do
    Enum.find(tree.choices["options"][key] || [], &(&1["key"] == value))
  end

  defp costs(tree, nodes) do
    Enum.reduce(nodes, {0, 0, 0}, fn {key, value}, {passive, asc, converted} ->
      node = tree.nodes[key]
      cost = if node["isFree"], do: 0, else: 1

      if node["ascendancyId"] do
        child = option(tree, key, value)
        bonus = if child["child"], do: tree.nodes[value]["grantedPassivePoints"] || 0, else: 0
        granted = (node["grantedPassivePoints"] || 0) + bonus
        {passive - granted, asc + cost, converted + Map.get(tree.choices["conversions"], key, 0)}
      else
        {passive + cost, asc, converted}
      end
    end)
  end

  defp within_set?(tree, branch, capacity, manifold) do
    masteries = Enum.count(tree.choices["masteries"], &Map.has_key?(branch, &1))
    spent = Enum.count(branch, fn {key, _} -> tree.nodes[key]["isFree"] != true end)
    spent <= capacity and (masteries == 0 or (manifold and masteries == 1))
  end

  # Reach ordinary connections first, then open gates whose prerequisites are
  # themselves reachable. This rules out a branch unlocking its own only path.
  defp connected?(tree, roots, nodes, asc) do
    {gated, open} = Map.split_with(nodes, fn {key, _} -> tree.nodes[key]["unlockConstraint"] != nil end)
    starts = for {key, value} <- nodes, start = option(tree, key, value)["start"], do: start
    visit(tree, Enum.uniq(starts ++ roots), open, gated, asc)
  end

  defp visit(tree, roots, open, gated, asc) do
    reached = Graph.reachable(tree.links, roots, open)

    if map_size(gated) == 0 do
      MapSet.size(reached) == map_size(open) + length(roots)
    else
      {ready, locked} =
        Map.split_with(gated, fn {key, _} ->
          constraint = tree.nodes[key]["unlockConstraint"]

          constraint["ascendancy"] in [nil, asc] and
            Enum.all?(constraint["nodes"], fn id ->
              id = to_string(id)

              case tree.choices["owners"][id] do
                nil -> MapSet.member?(reached, id)
                owner -> MapSet.member?(reached, owner) and open[owner] == id
              end
            end)
        end)

      map_size(ready) > 0 and visit(tree, roots, Map.merge(open, ready), locked, asc)
    end
  end
end
