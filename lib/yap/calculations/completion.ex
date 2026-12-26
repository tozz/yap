defmodule Yap.Calculations.Completion do
  @moduledoc """
  Spend a level allowance on connected groups of reviewed bonuses.
  Start from several legal ways to meet the hard requirements. Compare
  short branches with clusters sharing travel, then test exchanges of
  earlier purchases. Every result is an independently validated proposal.
  """

  alias Yap.Builds.Allocation
  alias Yap.Calculations
  alias Yap.Calculations.{Ascendancy, Branches, Detours, Priorities, Routes}

  @exchanges 4
  @exchange_size 12
  @swaps 4

  def search(tree, request, profile, routes, recheck) do
    # Give completed trees access to the same alternate paths as Connect
    # pins. Starting only at the cheapest paths can miss an entire cluster.
    {via, skipped} =
      if map_size(request.goal.pins) > 0 do
        Detours.search(tree, request, profile, routes, recheck)
      else
        {[], []}
      end

    combined =
      via
      |> Enum.sort_by(&Priorities.rank(profile, &1.tree["allocated"]))
      |> Enum.take(3)

    initial = Enum.map(routes, &seed(tree, request, profile, &1))
    seeds = initial ++ Enum.map(combined, &seed(tree, request, profile, &1))

    {start, capacity} =
      Enum.min_by(seeds, fn {nodes, _} -> {map_size(nodes), Priorities.rank(profile, nodes)} end)

    # Keep both the low-cost and the more complete equipment fixes.
    # Filling the rest of the tree may cover the other gaps by itself.
    fitted =
      for {route, {seed, limit}} <- Enum.zip(routes, initial),
          room = limit - route.budget.passive,
          branch <- Enum.reverse(Branches.fitting(tree, request, profile, route, room, recheck)),
          uniq: true do
        {Map.merge(branch, seed), limit}
      end

    trials =
      for {nodes, limit} <- seeds ++ Enum.take(fitted, 4), uniq: true do
        {:clusters, nodes, limit}
      end

    first = if profile.factors[:refunds] && MapSet.size(profile.original) > 0, do: :first_goal, else: :short
    strategies = [{first, start, capacity}, {:spread, start, capacity}, {:reserve, start, capacity} | trials]

    results =
      Calculations.compare(strategies, fn {style, nodes, limit} ->
        complete(tree, request, profile, nodes, limit, style)
      end)

    proposals = for {:ok, plans} <- results, plan <- plans, do: plan
    failures = for {:error, reason} <- results, uniq: true, do: {:complete, reason}
    {Enum.uniq_by(proposals, & &1.tree), skipped ++ failures}
  end

  defp seed(tree, request, profile, route) do
    nodes = Ascendancy.allocate(tree, request, profile, route)
    {nodes, Detours.capacity(route)}
  end

  # A new cluster can bring an attribute within reach or activate an
  # item that provides other attributes. Retry with the remaining gaps
  # measured on the finished tree before comparing the proposals.
  def refit(tree, request, profile, checked, recheck) do
    for route <- checked,
        room = Detours.capacity(route) - route.budget.passive,
        room > 0,
        branch <- Branches.fitting(tree, request, profile, route, room, recheck),
        {:ok, result} <- [Routes.finish(tree, request, :complete, branch)],
        uniq: true,
        do: result
  end

  # One extra point can make a tempting branch affordable just before
  # an exchange would have opened a stronger cluster. Try spending it
  # on an adjacent passive after the exchanges instead.
  defp complete(tree, request, profile, seed, limit, :reserve) do
    if limit > Allocation.budget(tree, seed).passive do
      complete(tree, request, profile, seed, limit, :clusters, 1)
    else
      []
    end
  end

  defp complete(tree, request, profile, seed, limit, style) do
    complete(tree, request, profile, seed, limit, style, 0)
  end

  defp complete(tree, request, profile, seed, limit, style, reserve) do
    active = Priorities.active(profile, seed)
    active = if style == :first_goal, do: avoid_penalties(active), else: active
    remaining = limit - Allocation.budget(tree, seed).passive - reserve
    {nodes, room} = grow(tree, request, active, seed, remaining, style)
    revised = exchange(tree, request, active, seed, nodes, room)
    final = swap(tree, request, active, seed, revised, @swaps)
    {finished, _} = grow(tree, request, active, final, reserve, :short)

    # Keep the original result for the equipment comparison. Exchanging a
    # low-scoring branch might remove an attribute needed by a weapon.
    for candidate <- Enum.uniq([nodes, revised, final, finished]),
        request.comparison or map_size(candidate) > 0,
        {:ok, result} <- [Routes.finish(tree, request, :complete, candidate)],
        do: result
  end

  # In the trial that secures a bonus before saving refunds, do not
  # buy back a penalty that can erase that bonus. The remaining trials
  # still weigh those trade-offs and may retain the original socket.
  defp avoid_penalties(profile) do
    available =
      for {key, effects} <- profile.effects,
          Enum.any?(effects, fn {_, amount} -> amount < 0 end),
          reduce: profile.available do
        keys -> MapSet.delete(keys, key)
      end

    %{profile | available: available}
  end

  defp grow(_, _, _, nodes, 0, _), do: {nodes, 0}

  defp grow(tree, request, profile, nodes, room, style) do
    # A refund credit can outweigh every affordable goal. Secure a
    # matching bonus in one trial, then restore the user's refund weight.
    preference =
      case style do
        :first_goal -> Priorities.without_refunds(profile)
        :spread -> Priorities.spread(profile, nodes)
        _ -> profile
      end

    depth = if style == :clusters, do: 16, else: 8

    case Branches.options(tree, request, preference, nodes, room, depth) do
      [] ->
        {nodes, room}

      [first | _] = options ->
        {path, next} =
          case style do
            :first_goal -> {Enum.min_by(options, & &1.cost).path, :short}
            :short -> {first.path, :short}
            _ -> {cluster(preference, options, room), style}
          end

        bought = Routes.purchases(tree, request, nodes, path)
        grow(tree, request, profile, bought, room - length(path), next)
    end
  end

  # Two endpoints reached through the same corridor can outperform both
  # individual branches. Count each purchase once in price and value.
  defp cluster(profile, options, room) do
    shortlist = Enum.uniq(Enum.take(options, 8) ++ Enum.take(Enum.sort_by(options, &(-&1.score)), 4))

    pairs =
      for left <- shortlist,
          right <- shortlist,
          left.key < right.key,
          List.last(left.path) == List.last(right.path),
          path = Enum.uniq(left.path ++ right.path),
          length(path) <= room,
          do: path

    [hd(options).path | pairs]
    |> Enum.min_by(fn path ->
      gain = Priorities.benefit(profile, path)
      {-gain / length(path), -gain, path}
    end)
  end

  # Reconsider the least efficient branches after their neighbours have
  # been taken. Cutting a connector also detaches every dependent socket.
  # The entire seed is protected, including pins, set anchors and the
  # original purchases of an Extend trial.
  defp exchange(_, _, _, _, nodes, room) when room > @exchange_size, do: nodes

  defp exchange(tree, request, profile, seed, nodes, room) do
    starts = request.roots ++ List.wrap(request.branch)

    cut = fn keys ->
      kept = Allocation.reachable(tree, starts, Map.drop(nodes, keys), request.goal.ascendancy)
      lost = Enum.reject(Map.keys(nodes), &MapSet.member?(kept, &1))

      if length(lost) <= @exchange_size and not Enum.any?(lost, &is_map_key(seed, &1)) do
        {Priorities.benefit(profile, lost) / length(lost), -length(lost), keys, lost}
      end
    end

    cuts = for key <- Map.keys(nodes) -- Map.keys(seed), trial = cut.([key]), do: trial
    ranked = Enum.sort(cuts)
    # Give different point budgets a chance before repeating a cut size.
    sizes = Enum.uniq_by(ranked, &elem(&1, 1))
    singles = Enum.take(Enum.uniq(sizes ++ ranked), @exchanges)
    trials = singles ++ List.wrap(paired_cut(ranked, cut))

    Enum.reduce(trials, nodes, fn {_, _, keys, lost}, best ->
      other = %{profile | available: Enum.reduce(keys, profile.available, &MapSet.delete(&2, &1))}
      {updated, spare} = grow(tree, request, other, Map.drop(nodes, lost), room + length(lost), :short)
      {candidate, _} = grow(tree, request, profile, updated, spare, :short)
      Enum.min_by([best, candidate], &Priorities.rank(profile, &1))
    end)
  end

  # Several cheap cuts can describe the same arm. Try one exchange
  # across two independent arms to reach a larger cluster. Check their
  # combined reachability again in case they jointly support a pin.
  defp paired_cut([], _), do: nil

  defp paired_cut([{_, _, keys, lost} | rest], cut) do
    pair =
      Enum.find(rest, fn {_, _, _, other} ->
        length(lost) + length(other) <= @exchange_size and not Enum.any?(other, &(&1 in lost))
      end)

    case pair do
      {_, _, more, _} -> cut.(keys ++ more)
      nil -> nil
    end
  end

  # A branch exchange may reveal a one-point improvement. Only trade a
  # purchase for a strictly better neighbour if the entire tree stays legal.
  defp swap(_, _, _, _, nodes, 0), do: nodes

  defp swap(tree, request, profile, seed, nodes, remaining) do
    case Branches.options(tree, request, profile, nodes, 1) do
      [] ->
        nodes

      [step | _] ->
        expanded = Routes.purchases(tree, request, nodes, step.path)

        costs =
          for key <- Map.keys(nodes) -- Map.keys(seed),
              cost = Map.get(profile.scores, key, 0),
              cost < step.score,
              do: {cost, key}

        next =
          costs
          |> Enum.sort()
          |> Enum.find_value(fn {_, key} ->
            candidate = Map.delete(expanded, key)
            if match?({:ok, _}, Routes.finish(tree, request, :complete, candidate)), do: candidate
          end)

        if next do
          swap(tree, request, profile, seed, next, remaining - 1)
        else
          nodes
        end
    end
  end
end
