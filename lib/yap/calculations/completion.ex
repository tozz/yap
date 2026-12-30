defmodule Yap.Calculations.Completion do
  @moduledoc """
  Spend a level allowance on connected groups of reviewed bonuses.
  Start from several legal ways to meet the hard requirements. Compare
  short branches with clusters sharing travel, then test exchanges of
  earlier purchases. Every result is an independently validated proposal.
  """

  alias Yap.Builds.Allocation
  alias Yap.Calculations
  alias Yap.Calculations.{Ascendancy, Branches, ClusterBudget, Detours, Priorities, Routes, Target}
  alias Yap.Calculations.Ascendancy.Selection

  # Widening a greedy search can change its very first purchase. Keep
  # every ordinary trial and compete with it from the cheapest seed.
  @standard %{depth: 8, shortlist: 4, exchanges: 4, swaps: 4}
  @deep %{depth: 12, shortlist: 8, exchanges: 8, swaps: 8}
  @exchange_size 12
  @local_passes 54
  @wide %{depth: 18, shortlist: 14, exchanges: 12, swaps: 12}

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
    # An extra ordinary purchase can beat a direct Ascendancy bonus.
    # Compare both after fitting equipment, for weights and measured goals.
    funded =
      for route <- routes ++ combined,
          nodes <- Selection.grants(tree, request, route.tree["allocated"]),
          {:ok, candidate} <- [Routes.finish(tree, request, route.mode, nodes)],
          do: candidate

    # A measured objective may have no useful first step. Include the
    # connected paths behind free entrances and variants before pruning.
    connected =
      for route <- routes ++ combined ++ funded,
          not is_nil(profile.target),
          is_map_key(request, :selection),
          do: connected_seed(tree, request, profile, route)

    seeds = initial ++ Enum.map(combined ++ funded, &seed(tree, request, profile, &1)) ++ connected

    start = Enum.min_by(seeds, fn {nodes, _} -> {map_size(nodes), Priorities.rank(profile, nodes)} end)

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
      for seed <- seeds ++ Enum.take(fitted, 4), uniq: true do
        {:clusters, seed, @standard}
      end

    first = if profile.factors[:refunds] && MapSet.size(profile.original) > 0, do: :first_goal, else: :short
    strategies = [{first, start, @standard}, {:spread, start, @standard}, {:reserve, start, @standard} | trials]
    deeper = for style <- [:clusters, :spread, first], do: {style, start, @deep}

    results =
      Calculations.compare(strategies ++ deeper, fn {style, {nodes, limit}, bounds} ->
        complete(tree, request, profile, nodes, limit, style, bounds)
      end)

    {ordinary, extra} = Enum.split(results, length(strategies))
    failures = for {:error, reason} <- results, uniq: true, do: {:complete, reason}
    standard = plans(ordinary) |> revisit(tree, request, profile)
    seen = MapSet.new(standard, & &1.tree)
    additional = plans(extra) |> revisit(tree, request, profile) |> Enum.reject(&MapSet.member?(seen, &1.tree))
    {standard, additional, skipped ++ failures}
  end

  defp plans(results) do
    proposals = for {:ok, plans} <- results, plan <- plans, do: plan
    Enum.uniq_by(proposals, & &1.tree)
  end

  def strategy(round) when round < @local_passes, do: :refining
  def strategy(_), do: :clusters

  # Exhausting the local list says nothing about cuts across entire clusters.
  def next_round(round, 0) when round < @local_passes, do: @local_passes
  def next_round(_, 0), do: nil
  def next_round(round, _), do: round + 1

  @doc """
  Challenge one verified complete tree from three starting positions.
  Keep the original Ascendancy, all mandatory purchases and every manual
  choice. The caller refits equipment and scores with the original weights.
  """
  def challenge(tree, request, profile, route, round) do
    nodes = route.tree["allocated"]
    limit = Detours.capacity(route)
    room = limit - route.budget.passive
    fixed = protected(profile, request, nodes)
    active = Priorities.active(profile, nodes)
    front = Branches.options(tree, request, active, nodes, min(limit, 32))

    moves =
      case strategy(round) do
        _ when room <= 0 and map_size(fixed) == map_size(nodes) ->
          []

        :refining ->
          # Compare efficient branches with more distant prizes.
          spread = Priorities.spread(active, nodes)
          balanced = Branches.options(tree, request, spread, nodes, min(limit, 32))
          distant = Enum.sort_by(balanced, &{-&1.score, &1.cost, &1.key})

          [
            {:extend, Enum.at(front, round), active},
            {:extend, Enum.at(distant, round), spread},
            {:rebuild, remove_branch(tree, request, active, fixed, nodes, round), active}
          ]
          |> Enum.reject(&is_nil(elem(&1, 1)))

        :clusters ->
          reroutes(active, nodes, fixed, front, round - @local_passes)
      end

    results =
      Calculations.compare(
        moves,
        fn
          {:extend, step, priced} ->
            expanded = Routes.purchases(tree, request, nodes, step.path)
            keep = Map.put(fixed, step.key, true)

            case trim(tree, request, priced, keep, expanded, step.cost - room) do
              nil -> []
              seed -> improve(tree, request, priced, keep, seed, limit)
            end

          {:regrow, keys, priced} ->
            case cut(tree, request, priced, fixed, nodes, keys, limit) do
              {_, _, _, lost} ->
                seed = Map.drop(nodes, lost)
                grown = ClusterBudget.extend(tree, request, priced, seed, room + length(lost))
                improve(tree, request, priced, fixed, grown, limit)

              _ ->
                []
            end

          {method, anchors, priced} when method in [:reroute, :reconnect] ->
            required = Routes.purchases(tree, request, fixed, anchors)

            case Routes.efficient(tree, %{request | required: required}, priced.scores) do
              {:ok, seed} ->
                base = seed.tree["allocated"]

                nodes =
                  case method do
                    :reroute -> ClusterBudget.extend(tree, request, priced, base, limit - seed.budget.passive)
                    :reconnect -> base
                  end

                improve(tree, request, priced, fixed, nodes, limit)

              _ ->
                []
            end

          {:rebuild, {base, avoid}, priced} ->
            remaining = limit - Allocation.budget(tree, base).passive
            alternative = %{priced | available: MapSet.delete(priced.available, avoid)}
            {seed, _} = grow(tree, request, alternative, base, remaining, :clusters, @wide)
            improve(tree, request, priced, fixed, seed, limit)
        end,
        3
      )

    proposals = plans(results) |> Enum.reject(&(&1.tree["allocated"] == nodes))
    failures = Enum.count(results, &match?({:error, _}, &1))
    {proposals, length(moves), failures}
  end

  # Vary how much of the leading tree is retained. A cut dropping an
  # entire cluster can also make room for several better ones. Reconnect
  # small groups of endpoints from scratch or test larger alternatives together.
  defp reroutes(active, nodes, fixed, front, round) do
    movable = Map.keys(nodes) -- Map.keys(fixed)
    useful = Enum.filter(movable, &(Map.get(active.scores, &1, 0) > 0))

    moves =
      if rem(round, 6) == 5 and length(useful) >= 10 do
        # A few valuable clusters separated by long stretches of travel
        # can survive any one branch cut. Preserve a sample of the good
        # nodes, add two new destinations, then reconnect from scratch.
        # Pairwise pathfinding gets costly, so batch these trials together
        # and keep the number of extra terminals bounded.
        exits = Enum.take(front, 40) |> Enum.map(& &1.key)
        size = min(24, div(length(useful) * 3, 10))

        for offset <- 0..2 do
          seed = 3 * div(round, 6) + offset
          anchors = sample(exits, seed, 2) ++ sample(useful, seed, size)
          {:reconnect, anchors, active}
        end
      else
        step = if length(useful) >= 10, do: round - div(round, 6), else: round
        exits = Enum.take(front, 24) |> Enum.map(& &1.key)

        [
          {:regrow, sample(useful, step, 2 + rem(step, 5)), active},
          {:regrow, sample(movable, step, 3 + rem(step, 10)), active},
          {:reroute, sample(useful ++ exits, step, if(movable == [], do: 1, else: rem(step, 5))), active}
        ]
      end

    moves
    |> Enum.reject(&(elem(&1, 1) == []))
    |> Enum.uniq()
  end

  defp sample(keys, round, size) do
    keys |> Enum.sort_by(&{:erlang.phash2({round, &1}), &1}) |> Enum.take(size)
  end

  # Vary branch sizes before testing another cut of the same size. This
  # escapes local optima that require returning more than twelve points.
  defp remove_branch(tree, request, profile, fixed, nodes, round) do
    cuts =
      for key <- Map.keys(nodes) -- Map.keys(fixed),
          trial = cut(tree, request, profile, fixed, nodes, [key], map_size(nodes)),
          do: trial

    ranked = Enum.sort(cuts)
    distinct = Enum.uniq_by(ranked, &elem(&1, 1))

    case Enum.at(Enum.uniq(distinct ++ ranked), round) do
      {_, _, [key], lost} -> {Map.drop(nodes, lost), key}
      nil -> nil
    end
  end

  defp improve(tree, request, profile, fixed, seed, limit) do
    remaining = limit - Allocation.budget(tree, seed).passive
    {grown, room} = grow(tree, request, profile, seed, remaining, :clusters, @wide)
    revised = exchange(tree, request, profile, fixed, grown, room, @wide)
    final = swap(tree, request, profile, fixed, revised, @wide.swaps)

    for candidate <- Enum.uniq([grown, revised, final]),
        {:ok, result} <- [Routes.finish(tree, request, :complete, candidate)],
        do: result
  end

  defp protected(profile, request, nodes) do
    Map.reject(nodes, fn {key, _} ->
      MapSet.member?(profile.available, key) and not is_map_key(request.required, key)
    end)
  end

  # A full tree may need to give up several small branches to reach one
  # better cluster. Try buying first, then make room. Reprice the finished
  # tree so a new source of damage can compete with established bonuses.
  defp exchange_paths(tree, request, profile, route, width) do
    nodes = route.tree["allocated"]
    priced = profile |> Priorities.active(nodes) |> Priorities.spread(nodes)
    room = Detours.capacity(route) - route.budget.passive

    options =
      Branches.options(tree, request, priced, nodes, @exchange_size)
      |> Enum.filter(&(Map.get(priced.prices, &1.key, 0) > 0))

    sources = Enum.filter(options, &Target.damage_source?(priced.target, &1.key))
    branches = Enum.uniq(Enum.take(options, width) ++ Enum.take(sources, width))

    # Keep pins, all Ascendancy purchases and anything the automatic
    # branch search cannot buy, including manually selected keystones.
    fixed = protected(priced, request, nodes)

    for step <- branches, do: {step, nodes, room, fixed, priced}
  end

  def refine(tree, request, profile, seeds) do
    width = if length(seeds) == 1, do: 2, else: 1
    paths = Enum.flat_map(seeds, &exchange_paths(tree, request, profile, &1, width))

    results =
      Calculations.compare(paths, fn {step, nodes, room, fixed, priced} ->
        expanded = Routes.purchases(tree, request, nodes, step.path)
        protected = Map.put(fixed, step.key, true)

        case trim(tree, request, priced, protected, expanded, step.cost - room) do
          nil ->
            []

          base ->
            updated = Priorities.spread(priced, base)
            revised = exchange(tree, request, updated, fixed, base, max(0, room - step.cost), @deep)
            final = swap(tree, request, updated, fixed, revised, @deep.swaps)

            for candidate <- Enum.uniq([base, revised, final]),
                candidate != nodes,
                {:ok, result} <- [Routes.finish(tree, request, :complete, candidate)],
                do: result
        end
      end)

    failures = for {:error, reason} <- results, uniq: true, do: {:complete, reason}
    {results |> plans() |> revisit(tree, request, profile), failures}
  end

  defp trim(_, _, _, _, nodes, need) when need <= 0, do: nodes

  defp trim(tree, request, profile, fixed, nodes, need) do
    cuts =
      for key <- Map.keys(nodes) -- Map.keys(fixed),
          trial = cut(tree, request, profile, fixed, nodes, [key], need),
          do: trial

    case Enum.min(cuts, fn -> nil end) do
      nil -> nil
      {_, _, _, lost} -> trim(tree, request, profile, fixed, Map.drop(nodes, lost), need - length(lost))
    end
  end

  # A branch can create a new damage source, making a previously useless
  # Ascendancy passive worthwhile. Keep the original candidate for the
  # independent equipment checks, too.
  defp revisit(plans, _, _, %{target: nil}), do: plans

  defp revisit(plans, tree, request, profile) do
    upgraded =
      for route <- plans,
          route.budget.ascendancy < route.budget.ascendancy_limit,
          nodes = route.tree["allocated"],
          updated = Ascendancy.allocate(tree, request, Priorities.spread(profile, nodes), nodes),
          updated != nodes,
          {:ok, result} <- [Routes.finish(tree, request, :complete, updated)],
          do: result

    Enum.uniq_by(plans ++ upgraded, & &1.tree)
  end

  # Resolve the full connected Ascendancy before pricing the ordinary
  # tree, including any extra passive points it grants.
  defp connected_seed(tree, request, profile, route) do
    nodes = Selection.spend(tree, request, profile, route.tree["allocated"])
    budget = Allocation.budget(%{tree | limits: request.limits}, nodes)

    # Reserve the actual set allowance after the Ascendancy is known.
    # Conversions such as Weapon Master can specialise ordinary points.
    # The paired pass can spend this room on shared or separate branches.
    if route.sets == %{} and Routes.split_character?(request) do
      {nodes, budget.limit - budget.set_limit}
    else
      {nodes, Detours.capacity(%{route | budget: budget})}
    end
  end

  defp seed(tree, request, %{target: nil} = profile, route), do: connected_seed(tree, request, profile, route)

  # For measured objectives protect gear requirements and new damage
  # sources first. The fitted result gets a final connected selection.
  defp seed(tree, request, profile, route) do
    nodes = Ascendancy.allocate(tree, request, profile, route.tree["allocated"])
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
  defp complete(tree, request, profile, seed, limit, :reserve, bounds) do
    if limit > Allocation.budget(tree, seed).passive do
      complete(tree, request, profile, seed, limit, :clusters, bounds, 1)
    else
      []
    end
  end

  defp complete(tree, request, profile, seed, limit, style, bounds) do
    complete(tree, request, profile, seed, limit, style, bounds, 0)
  end

  defp complete(tree, request, profile, seed, limit, style, bounds, reserve) do
    active = Priorities.active(profile, seed)
    active = if style == :first_goal, do: avoid_penalties(active), else: active
    remaining = limit - Allocation.budget(tree, seed).passive - reserve
    {nodes, room} = grow(tree, request, active, seed, remaining, style, bounds)
    revised = exchange(tree, request, active, seed, nodes, room, bounds)
    final = swap(tree, request, active, seed, revised, bounds.swaps)
    {finished, _} = grow(tree, request, active, final, reserve, :short, bounds)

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

  defp grow(_, _, _, nodes, 0, _, _), do: {nodes, 0}

  defp grow(tree, request, profile, nodes, room, style, bounds) do
    # A refund credit can outweigh every affordable goal. Secure a
    # matching bonus in one trial, then restore the user's refund weight.
    preference =
      case style do
        :first_goal -> Priorities.without_refunds(profile)
        :spread -> Priorities.spread(profile, nodes)
        _ -> profile
      end

    depth = if style == :clusters, do: 2 * bounds.depth, else: bounds.depth

    case Branches.options(tree, request, preference, nodes, room, depth) do
      [] ->
        {nodes, room}

      [first | _] = options ->
        {path, next} =
          case style do
            :first_goal -> {Enum.min_by(options, & &1.cost).path, :short}
            :short -> {first.path, :short}
            _ -> {cluster(preference, options, room, bounds.shortlist), style}
          end

        bought = Routes.purchases(tree, request, nodes, path)
        grow(tree, request, profile, bought, room - length(path), next, bounds)
    end
  end

  # Two endpoints reached through the same corridor can outperform both
  # individual branches. Count each purchase once in price and value.
  defp cluster(profile, options, room, width) do
    shortlist = Enum.uniq(Enum.take(options, 2 * width) ++ Enum.take(Enum.sort_by(options, &(-&1.score)), width))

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
  defp exchange(_, _, _, _, nodes, room, _) when room > @exchange_size, do: nodes

  defp exchange(tree, request, profile, seed, nodes, room, bounds) do
    cut = &cut(tree, request, profile, seed, nodes, &1, @exchange_size)
    cuts = for key <- Map.keys(nodes) -- Map.keys(seed), trial = cut.([key]), do: trial
    ranked = Enum.sort(cuts)
    # Give different point budgets a chance before repeating a cut size.
    sizes = Enum.uniq_by(ranked, &elem(&1, 1))
    singles = Enum.take(Enum.uniq(sizes ++ ranked), bounds.exchanges)
    trials = singles ++ List.wrap(paired_cut(ranked, cut))

    Enum.reduce(trials, nodes, fn {_, _, keys, lost}, best ->
      other = %{profile | available: Enum.reduce(keys, profile.available, &MapSet.delete(&2, &1))}
      {updated, spare} = grow(tree, request, other, Map.drop(nodes, lost), room + length(lost), :short, bounds)
      {candidate, _} = grow(tree, request, profile, updated, spare, :short, bounds)
      Enum.min_by([best, candidate], &Priorities.rank(profile, &1))
    end)
  end

  defp cut(tree, request, profile, fixed, nodes, keys, limit) do
    starts = request.roots ++ List.wrap(request.branch)
    kept = Allocation.reachable(tree, starts, Map.drop(nodes, keys), request.goal.ascendancy)
    lost = Enum.reject(Map.keys(nodes), &MapSet.member?(kept, &1))

    if length(lost) <= limit and not Enum.any?(lost, &is_map_key(fixed, &1)) do
      {Priorities.benefit(profile, lost) / length(lost), -length(lost), keys, lost}
    end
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
