defmodule Yap.Calculations.Respec do
  @moduledoc """
  Local exchanges around an existing character. A cut includes every
  dependent purchase. Buy from the surviving tree, with exactly the same
  spend, and keep the cheaper changes in contention at every depth.
  """

  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Branches, ClusterBudget, Priorities, Routes, Target, Travel}

  @max_refunds 10
  def max_refunds, do: @max_refunds

  # A travel reassignment is also an edit to a paid socket. Count from
  # the original, after fitting requirements across all weapon sets.
  def cost(original, nodes), do: Enum.count(original, fn {key, value} -> nodes[key] != value end)

  def exchanges(tree, request, profile, limit, fitting) do
    original = request.original
    priced = profile |> Priorities.active(original) |> Priorities.spread(original)
    cuts = cuts(tree, request, priced, limit)

    # A couple of independent leaves can fund a cluster even when every
    # single cut of that size would discard an important connector.
    sized = cuts |> Enum.sort_by(&loss(priced, &1)) |> combinations(tree, request, limit)

    for {size, choices} <- Enum.sort(sized),
        lost <- shortlist(choices, priced),
        nodes = Map.drop(original, lost),
        bought <- buy(tree, request, priced, nodes, lost, size, fitting),
        bought != original,
        uniq: true,
        do: bought
  end

  defp cuts(tree, request, profile, limit) do
    fixed = protected(tree, request, profile)

    for key <- Map.keys(request.original) -- Map.keys(fixed),
        lost = cut(tree, request, key),
        length(lost) in 1..limit//1,
        not Enum.any?(lost, &is_map_key(fixed, &1)),
        valid_cut?(tree, request, lost),
        do: lost
  end

  @doc """
  Challenge entire arms at equal spend. Keep a representative at each
  cost and a second one with the most travel. The replacement can split
  between several clusters sharing a connector. Every point is charged.
  """
  def branches(tree, request, profile, original, limit) do
    request = %{request | original: original}
    profile = Priorities.active(profile, original)
    ranked = cuts(tree, request, profile, limit) |> Enum.sort_by(&loss(profile, &1))
    distant = Enum.sort_by(ranked, fn lost -> -Enum.count(lost, &is_binary(original[&1])) end)
    options = Enum.uniq_by(ranked, &length/1) ++ Enum.uniq_by(distant, &length/1)

    for lost <- Enum.uniq(options),
        seed = Map.drop(original, lost),
        priced = %{profile | available: Enum.reduce(lost, profile.available, &MapSet.delete(&2, &1))},
        grown = ClusterBudget.extend(tree, request, priced, seed, length(lost), :exact),
        map_size(grown) == map_size(original),
        grown != original,
        uniq: true,
        do: grown
  end

  defp protected(tree, request, profile) do
    Map.filter(request.original, fn {key, value} ->
      is_map_key(request.required, key) or not MapSet.member?(profile.available, key) or
        tree.nodes[key]["isJewelSocket"] == true or value not in [true, "dex", "str", "int"]
    end)
  end

  defp cut(tree, request, key) do
    roots = request.roots ++ List.wrap(request.branch)
    kept = Allocation.reachable(tree, roots, Map.delete(request.original, key), request.goal.ascendancy)
    Map.keys(request.original) |> Enum.reject(&MapSet.member?(kept, &1)) |> Enum.sort()
  end

  defp loss(profile, lost), do: {Priorities.benefit(profile, lost) / length(lost), lost}

  defp valid_cut?(tree, request, lost) do
    kept = Map.drop(request.original, lost)
    Allocation.valid?(tree, tree.classes[request.class], %{request.state | "allocated" => kept})
  end

  defp combinations(cuts, tree, request, limit) do
    # Try several starting cuts, then fill up from the cheapest remaining
    # branches. Two individually safe cuts can break both sides of a
    # loop or a weapon set anchor. Reject them before ranking the cuts.
    # Seed each size independently. A higher refund ceiling must not
    # displace the combinations tried with a smaller budget.
    combined =
      for size <- 2..limit//1,
          smaller = Enum.filter(cuts, &(length(&1) < size)),
          start <- Enum.take(smaller, 6),
          lost = combine(smaller, start, size, tree, request),
          length(lost) == size,
          do: Enum.sort(lost)

    Enum.group_by(Enum.uniq(cuts ++ combined), &length/1)
  end

  defp combine(cuts, start, size, tree, request) do
    Enum.reduce_while(cuts, start, fn other, lost ->
      if length(other) + length(lost) <= size and not Enum.any?(other, &(&1 in lost)) and
           valid_cut?(tree, request, other ++ lost) do
        both = other ++ lost
        if length(both) == size, do: {:halt, both}, else: {:cont, both}
      else
        {:cont, lost}
      end
    end)
  end

  defp shortlist(choices, priced) do
    ranked = Enum.sort_by(choices, &loss(priced, &1))
    # Sacrificing attributes can block an item. Keep an alternative
    # without that cost even when it loses more of the desired stat.
    safe = Enum.reject(ranked, fn lost -> Enum.any?(lost, &is_map_key(priced.attributes, &1)) end)
    Enum.uniq(Enum.take(ranked, 4) ++ Enum.take(safe, 2))
  end

  defp buy(tree, request, priced, nodes, lost, room, fitting) do
    profile = %{priced | available: Enum.reduce(lost, priced.available, &MapSet.delete(&2, &1))}
    options = Branches.options(tree, request, profile, nodes, room)
    exact = Enum.filter(options, &(&1.cost == room))
    sources = Enum.filter(options, &Target.damage_source?(profile.target, &1.key))
    picks = Enum.uniq(Enum.take(exact, 4) ++ Enum.take(options, 2) ++ Enum.take(sources, 1))

    purchases = for step <- picks, do: Routes.purchases(tree, request, nodes, step.path)
    paths = equipment_paths(tree, request, profile, nodes, room, fitting)

    for bought <- Enum.uniq(purchases ++ paths),
        remaining = room - (map_size(bought) - map_size(nodes)),
        full = fill(tree, request, profile, bought, remaining),
        do: full
  end

  # A branch that turns on an item can be valuable even if none of its
  # passives directly improves the objective. Always charge for the path.
  defp equipment_paths(_, _, _, _, _, nil), do: []

  defp equipment_paths(tree, request, profile, nodes, room, fitting) do
    route = %{tree: %{"allocated" => nodes}, equipment_needs: fitting.(nodes)}
    Branches.fitting(tree, request, profile, route, room, fn _, expanded -> fitting.(expanded) end)
  end

  defp fill(_, _, _, nodes, 0), do: nodes

  defp fill(tree, request, profile, nodes, remaining) do
    profile =
      case profile.target do
        %{key: key} when key in [:viper_opening, :viper_limit] -> Priorities.spread(profile, nodes)
        _ -> profile
      end

    case Branches.options(tree, request, profile, nodes, remaining) do
      [] ->
        nil

      [step | _] ->
        fill(tree, request, profile, Routes.purchases(tree, request, nodes, step.path), remaining - step.cost)
    end
  end

  # Strength on an already purchased travel socket can be the cheapest
  # life gain. Try both attribute orders. The final equipment check may
  # need to give some of those choices back.
  def strength(request, nodes, limit) do
    room = limit - cost(request.original, nodes)

    if room > 0 do
      options =
        for {key, attr} <- nodes,
            attr in ["int", "dex"],
            request.original[key] == attr,
            Travel.flexible?(request, key, attr),
            do: {attr, key}

      for first <- ["int", "dex"],
          ordered = Enum.sort_by(options, fn {attr, key} -> {attr != first, key} end),
          updated <- Enum.scan(Enum.take(ordered, room), nodes, fn {_, key}, acc -> Map.put(acc, key, "str") end),
          uniq: true,
          do: updated
    else
      []
    end
  end
end
