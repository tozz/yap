defmodule Yap.Explore.Leveling.Path do
  @moduledoc """
  Grow an ordered subset of a destination tree. Re-use every earlier purchase
  and choice. A faraway pin lends priority to the travel nodes leading to it.
  The allocation validator has final say over connections, unlocks and costs.
  """
  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Chains, Objective, Passives, Paths, Rules}

  # A second companion can be worth a short detour while waiting for
  # the final loadout. Penalise every point which would need refunding.
  # Never take an unrelated keystone or guess a multiple-choice option.
  def kinship(%{companions: count} = ctx, key) when count > 1 and is_binary(key) do
    tree = ctx.tree
    shared = ctx.target["allocated"]
    specific = for {_, nodes} <- ctx.target["sets"] || %{}, id <- Map.keys(nodes), into: MapSet.new(), do: id

    weights =
      for {id, node} <- tree.nodes,
          id not in ctx.goal.excluded,
          id not in specific,
          Allocation.eligible?(tree, id, nil, :shared),
          is_map_key(shared, id) or
            (is_nil(node["unlockConstraint"]) and
               is_nil(tree.choices["options"][id]) and (id == key or node["isKeystone"] != true)),
          into: %{},
          do: {id, if(is_map_key(shared, id), do: 1, else: 5)}

    with false <- Map.has_key?(shared, key),
         {:ok, path} <- Paths.connect(tree.links, weights, [ctx.character["start"]], [key]),
         extra = MapSet.difference(path, MapSet.new(Map.keys(shared))),
         true <- MapSet.size(extra) <= 8 do
      Map.new(extra, fn id ->
        value = if tree.nodes[id]["isGenericAttribute"], do: ctx.goal.travel, else: true
        {id, value}
      end)
    else
      _ -> %{}
    end
  end

  def kinship(_, _), do: %{}

  def scores(ctx) do
    target = ctx.target
    all = Enum.reduce(target["sets"] || %{}, target["allocated"], fn {_, nodes}, acc -> Map.merge(nodes, acc) end)
    {entries, _} = Passives.resolve(ctx.tree, ctx.gear, ctx.character, target["ascendancy"], all)

    weights =
      for {stat, _, scale} <- Objective.priorities(), weight = ctx.goal.weights[stat], do: {stat, weight / scale}

    input = %{gear: ctx.gear, class: ctx.class, ascendancy: target["ascendancy"], passives: entries}

    for {id, entry} <- entries, into: %{} do
      values = Rules.contributions(entry, input)
      bonus = Enum.sum_by(weights, fn {stat, weight} -> weight * Map.get(values, stat, 0) end)
      node = ctx.tree.nodes[id]

      value =
        cond do
          is_map_key(ctx.goal.pins, id) -> 200
          ctx.dreamer and entry.source["granted_skill"] == Chains.provider(:decay) -> 160
          values[:two_companions] && ctx.companions > 1 -> 150
          entry.source["granted_skill"] -> 80
          node["isKeystone"] || node["isNotable"] -> 16
          node["isGenericAttribute"] -> 1
          true -> 4
        end

      {id, value + max(0, min(bonus, 24))}
    end
  end

  def limited(tree, stage) do
    %{tree | limits: %{"level" => stage.level, "quests" => stage.campaign, "ascendancy" => stage.asc}}
  end

  def grow(ctx, previous, stage) do
    tree = limited(ctx.tree, stage)
    branch = if stage.asc > 0, do: ctx.target["ascendancy"]
    base = previous |> Map.take(~w(allocated sets)) |> Map.put("ascendancy", branch)
    shared = ctx.target["allocated"]
    {asc, ordinary} = Map.split_with(shared, fn {key, _} -> tree.nodes[key]["ascendancyId"] != nil end)
    asc_start = Objective.branch(ctx.character, branch)["start"]
    base = if asc_start, do: buy(ctx, tree, base, nil, asc, [asc_start]), else: base

    # Leave a proportionate share of the ordinary pool for specialised
    # branches. A set's costs compete with shared purchases, not other sets.
    sets = ctx.target["sets"] || %{}
    peak = Enum.max(for({_, nodes} <- sets, do: Allocation.set_cost(tree, nodes)), fn -> 0 end)
    budget = Allocation.budget(tree, base["allocated"])
    total = max(Allocation.set_cost(tree, ordinary) + peak, 1)
    reserve = min(budget.set_limit, div(peak * min(total, budget.limit), total))
    quota = max(budget.limit - reserve, 0)
    roots = [ctx.character["start"]]
    base = buy(ctx, tree, base, nil, ordinary, roots, quota)

    base =
      Enum.reduce(Enum.sort(sets), base, fn {set, nodes}, state ->
        buy(ctx, tree, state, set, nodes, roots)
      end)

    # A set might not have an accessible branch yet.
    buy(ctx, tree, base, nil, ordinary, roots)
  end

  defp buy(ctx, tree, state, set, wanted, roots, quota \\ nil) do
    held = if set, do: state["sets"][set] || %{}, else: state["allocated"]
    remaining = Map.drop(wanted, Map.keys(held))

    budget = Allocation.budget(tree, state["allocated"])

    exhausted =
      cond do
        set -> Allocation.set_cost(tree, held) >= budget.set_limit
        quota -> budget.passive >= quota
        hd(roots) == ctx.character["start"] -> budget.passive >= budget.limit
        true -> budget.ascendancy >= budget.ascendancy_limit
      end

    if map_size(remaining) == 0 or (exhausted and not Enum.any?(remaining, fn {id, _} -> tree.nodes[id]["isFree"] end)) do
      state
    else
      starts = roots ++ Map.keys(state["allocated"]) ++ Map.keys(held)
      candidates = order(tree, remaining, starts, ctx.scores)

      next =
        Enum.find_value(candidates, fn key ->
          candidate = purchase(state, set, key, remaining[key])

          if (not exhausted or tree.nodes[key]["isFree"] == true) and
               Allocation.valid?(tree, ctx.character, candidate) do
            candidate
          end
        end)

      if next, do: buy(ctx, tree, next, set, wanted, roots, quota), else: state
    end
  end

  defp purchase(state, nil, key, value), do: put_in(state, ["allocated", key], value)

  defp purchase(state, set, key, value) do
    branch = Map.put(state["sets"][set] || %{}, key, value)
    Map.put(state, "sets", Map.put(state["sets"] || %{}, set, branch))
  end

  defp order(tree, remaining, starts, scores) do
    keys = Map.keys(remaining)

    adjacent =
      starts |> Enum.flat_map(&(tree.links[&1] || [])) |> Enum.filter(&is_map_key(remaining, &1)) |> Enum.uniq()

    ranked =
      adjacent
      |> Enum.sort()
      |> Enum.map(&{&1, &1, 1})
      |> spread(tree.links, remaining, scores, %{})
      |> Enum.sort_by(fn {id, score} -> {-score, id} end)
      |> Enum.map(&elem(&1, 0))

    # Additional class starts and Entwined Realities can open disconnected
    # sockets. The same validator will identify which ones are reachable.
    ranked ++ Enum.sort_by(keys -- ranked, &{-scores[&1], &1})
  end

  defp spread([], _, _, _, ranked), do: ranked

  defp spread(frontier, links, remaining, scores, ranked) do
    {next, remaining, ranked} =
      Enum.reduce(frontier, {[], remaining, ranked}, fn {id, first, distance}, {queue, pending, result} = acc ->
        if is_map_key(pending, id) do
          value = scores[id] / distance
          result = Map.update(result, first, value, &max(&1, value))
          neighbours = for key <- links[id] || [], is_map_key(pending, key), do: {key, first, distance + 1}
          {neighbours ++ queue, Map.delete(pending, id), result}
        else
          acc
        end
      end)

    spread(next, links, remaining, scores, ranked)
  end
end
