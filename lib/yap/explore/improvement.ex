defmodule Yap.Explore.Improvement do
  @moduledoc """
  Improve the selected snapshot at the player's actual equipment level.
  The source is always an option. A price can nominate a path but only
  a fresh measured gain with every set checked can replace it.
  """

  alias Yap.{Calculations, Explore, Trees}

  alias Yap.Calculations.{
    Branches,
    Mechanics,
    Objective,
    Passives,
    Priorities,
    Report,
    Respec,
    Routes,
    Rules,
    Safeguards,
    Target,
    Travel
  }

  alias Yap.Calculations.Mechanics.Sources
  alias Yap.Calculations.Combat.Passives, as: CombatPassives
  alias Yap.Explore.{Availability, CombatGoal, CombatLinks, CombatSearch, Goals, Routing, Trial, Upgrades}

  defp estimates(report) do
    for {_, key} <- Objective.primary_options(),
        key not in [:weighted, :combat],
        into: %{},
        do: {key, Target.measure(report, key)}
  end

  def summary(report) do
    %{
      set: report.set,
      stats: estimates(report),
      companions: Mechanics.companion_limit(report),
      spirit: report.metrics[:spirit],
      warnings: Rules.warnings(report.blockers)
    }
  end

  def run(ws, at, set, %{primary: key, refunds: limit, minimum_life: life} = options)
      when is_atom(key) and is_integer(limit) and (is_integer(life) or is_nil(life)) do
    equipment = Map.get(options, :equipment, :owned)
    supports = Map.get(options, :supports, false)

    if key != :weighted and List.keymember?(Objective.primary_options(), key, 1) and
         limit in 0..Respec.max_refunds() and (is_nil(life) or life in 1..999_999) and
         equipment in [:passives, :owned, :upgrades] and
         (supports == false or (supports in [true, :refit] and key == :combat)) do
      Routing.exclusive(fn ->
        with {:ok, ctx} <- prepare(ws, at, set, key) do
          search(Map.merge(ctx, %{limit: limit, minimum: life, equipment: equipment, supports: supports}))
        end
      end)
    else
      {:error, :invalid}
    end
  end

  def run(_, _, _, _), do: {:error, :invalid}

  defp prepare(ws, at, set, key) do
    with :ok <- Availability.ready(ws.availability),
         %{} = state <- Explore.snapshot(ws, at),
         true <- set in Explore.sets(ws, at),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
         {:ok, request} <- request(tree, ws, state, key, set),
         {:ok, inputs} <- inputs(ws, at),
         {:ok, combat} <- benchmark(ws, at, set, key) do
      evaluators = Map.new(inputs, fn {branch, input} -> {branch, Report.equipment_evaluator(input)} end)
      reports = Map.new(inputs, fn {branch, input} -> {branch, evaluators[branch].(input.equipment)} end)
      baseline = if combat, do: combat.baseline, else: Target.measure(reports[set], key)

      if Safeguards.measured?(baseline) do
        catalogue = Sources.load(tree, inputs[set])

        protections =
          Map.new(inputs, fn {branch, input} ->
            {branch, Safeguards.baseline(catalogue, input, reports[branch])}
          end)

        known =
          for {branch, report} <- reports,
              {stat, estimate} <- estimates(report),
              Safeguards.measured?(estimate),
              do: {branch, stat, estimate.value}

        {:ok,
         %{
           ws: ws,
           at: at,
           tree: tree,
           set: set,
           key: key,
           combat: combat,
           stage: :nominate,
           inputs: inputs,
           evaluators: evaluators,
           reports: reports,
           request: request,
           protections: protections,
           reservations: protected_formations(ws, at, inputs, combat),
           known: known,
           baseline: baseline,
           catalogue: catalogue
         }}
      else
        {:error, {:target, key, baseline.status}}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid}
    end
  end

  # The selected goal determines the score. A shared change still has
  # to leave other measured formations usable, even between two steps.
  defp protected_formations(ws, at, inputs, combat) do
    for set <- Map.keys(inputs),
        is_nil(combat) or set != combat.set,
        {:ok, %{"goal" => "combined"}} <- [Explore.CombatProfile.fetch(ws, at, set)],
        {:ok, spec} <- [CombatGoal.prepare(ws, at, set)],
        into: %{},
        do: {set, spec}
  end

  defp benchmark(ws, at, set, :combat), do: CombatGoal.prepare(ws, at, set)
  defp benchmark(_, _, _, _), do: {:ok, nil}

  defp request(tree, ws, state, key, set) do
    class = ws.plan["class"]
    {saved, conflict} = Goals.restore(tree, class, state, ws.goals)

    goal = %{
      saved
      | kind: :tree,
        origin: :current,
        ascendancy: state["ascendancy"],
        primary: key,
        level: ws.level,
        campaign: tree.limits["quests"],
        ascendancy_points: tree.limits["ascendancy"]
    }

    with false <- conflict and (ws.goals.data["pins"] not in [nil, %{}] or ws.goals.data["excluded"] not in [nil, []]),
         {:ok, request} <- Routes.prepare(tree, class, state, goal),
         {:ok, unchanged} <- Routes.finish(tree, request, :improve, state["allocated"]) do
      {:ok, Map.merge(request, %{target: {key, set}, unchanged: unchanged})}
    else
      {:error, {:passive_limit, _}} -> {:error, :over_budget}
      {:error, :set_limit} -> {:error, :over_budget}
      _ -> {:error, :saved_goals}
    end
  end

  defp inputs(ws, at) do
    Enum.reduce_while(Explore.sets(ws, at), {:ok, %{}}, fn set, {:ok, acc} ->
      case Calculations.prepare_saved(ws, at, set) do
        {:ok, input} -> {:cont, {:ok, Map.put(acc, set, input)}}
        _ -> {:halt, {:error, :invalid}}
      end
    end)
  end

  defp search(ctx) do
    with {:ok, placements, skipped} <- Upgrades.placements(ctx),
         plans = prepare_branches(ctx),
         passives = exchanges(plans, []),
         {:ok, singles} <- Upgrades.batches(placements, &direct(ctx, [&1])),
         {pairs, sampled} = Upgrades.pairs(ctx, singles),
         {:ok, paired} <- Upgrades.batches(pairs, &direct(ctx, &1)),
         direct = singles ++ paired,
         replans = Upgrades.replans(direct, ctx),
         {:ok, rerouted} <- Upgrades.batches(replans, &replan(plans, &1), :replan),
         results = passives ++ direct ++ Enum.flat_map(rerouted, &elem(&1, 1)),
         {:ok, finalists, replayed} <- finalists(ctx, results),
         ctx = %{ctx | stage: :replay},
         {:ok, options} <- choose(ctx, finalists),
         {:ok, supported, attempts} <- sockets(ctx, finalists) do
      blocked = Enum.frequencies(for %{status: {:blocked, reason}} <- results, do: reason)

      {:ok,
       %{
         baseline: ctx.baseline,
         replayed: replayed,
         supports: attempts,
         options: order_options(options, supported),
         checked: length(passives) + Enum.sum_by(rerouted, &elem(&1, 0)),
         blocked: blocked,
         singles: length(singles),
         pairs: length(paired),
         sampled: sampled,
         skipped: skipped,
         replans: length(replans),
         hypothetical: Enum.count(singles, &Upgrades.new_item?/1)
       }}
    end
  end

  defp order_options(options, []), do: options

  defp order_options(options, supported) do
    # Keep every change a player can save together. The hypothetical
    # unique is always a separate preview, even if it scores higher.
    Enum.sort_by(options ++ supported, fn option ->
      {option.kind == :upgrade, -Target.score(option.route), option.cost, option.kind == :support}
    end)
  end

  defp direct(ctx, swaps) do
    inputs = Upgrades.equip(ctx.inputs, swaps)

    reports =
      Map.new(inputs, fn {set, input} ->
        if input.equipment == ctx.inputs[set].equipment do
          {set, ctx.reports[set]}
        else
          {set, ctx.evaluators[set].(input.equipment)}
        end
      end)

    candidate(ctx, inputs, reports, swaps, ctx.request.unchanged, 0, %{}, nil)
  end

  defp replan(%{key: :combat} = ctx, swaps) do
    results = exchanges(ctx, swaps)
    {length(results), results}
  end

  defp replan(ctx, swaps) do
    results = exchanges(ctx, swaps)
    # Before suggesting any gear, try the same final tree with fewer
    # changes. This also catches a benefit due entirely to passives.
    {gains, rest} = Enum.split_with(results, &(&1.status == :gain))
    finalists = gains |> Enum.sort_by(&rank/1) |> Enum.uniq_by(& &1.cost)
    reduced = Enum.map(finalists, &simplify(ctx, &1))
    {length(results), reduced ++ rest}
  end

  defp exchanges(%{limit: 0}, _), do: []

  defp exchanges(ctx, swaps) do
    ctx = %{ctx | inputs: Upgrades.equip(ctx.inputs, swaps)}

    with {:ok, profile} <- profile(ctx) do
      report = ctx.evaluators[ctx.set].(ctx.inputs[ctx.set].equipment)
      priced = Priorities.for_set(profile, report.blockers)
      changing = Enum.map(swaps, & &1.slot)
      optional = Map.new(ctx.protections, fn {set, baseline} -> {set, baseline.blocked -- changing} end)
      fitting = equipment_fit(ctx, optional)
      changes = Respec.exchanges(ctx.tree, ctx.request, priced, ctx.limit, fitting)
      branches = combat_branches(ctx, priced)
      candidates = [ctx.request.original | changes] ++ strength(ctx, changes) ++ branches
      evaluate(ctx, profile, candidates, swaps, optional)
    else
      # An unmeasured weapon can prevent pricing passive paths. Direct
      # placements and the other loadouts still get their own evaluation.
      {:error, _} -> []
    end
  end

  defp combat_branches(%{key: :combat, combat: %{prices: %{}}} = ctx, priced) do
    CombatPassives.exchanges(ctx.tree, ctx.request, priced, ctx.request.original, ctx.limit)
  end

  defp combat_branches(_, _), do: []

  # Every placement starts with the same measured attack and tree.
  # Its equipment blockers are still applied separately by exchanges/2.
  defp prepare_branches(%{key: :combat, combat: %{prices: %{} = prices}, limit: limit} = ctx) when limit > 0 do
    original = %{ctx.request | required: ctx.request.original}
    Map.put(ctx, :replay_profile, CombatPassives.profile(ctx.tree, ctx.inputs[ctx.set].gear, original, ctx.set, prices))
  end

  defp prepare_branches(ctx), do: ctx

  defp profile(%{replay_profile: profile}), do: {:ok, profile}

  defp profile(%{key: :combat} = ctx) do
    goal = CombatSearch.improvement(ctx.combat, ctx.request.goal)
    request = %{ctx.request | goal: goal, target: Target.selection(goal.primary, ctx.set)}

    case goal.primary do
      :weighted ->
        priced = Priorities.prepare(ctx.tree, ctx.inputs[ctx.set].gear, request, ctx.set)
        {:ok, Branches.prepare(ctx.tree, request, priced)}

      other ->
        profile(%{ctx | key: other, request: request})
    end
  end

  defp profile(ctx) do
    input = ctx.inputs[ctx.set]

    # Price from the actual allocation, including unpinned keystones
    # such as Giant's Blood. Only saved pins constrain which nodes can move.
    starting = %{ctx.request | required: ctx.request.original}

    with {:ok, target} <- Target.prepare(input, ctx.tree, starting) do
      priced = Priorities.prepare(ctx.tree, input.gear, ctx.request, ctx.set, target)
      {:ok, Branches.prepare(ctx.tree, ctx.request, priced)}
    end
  end

  defp strength(%{combat: %{goal: "survival"}} = ctx, changes), do: strength(%{ctx | combat: nil, key: :life}, changes)
  defp strength(%{key: key, minimum: nil}, _) when key not in [:life, :shield], do: []

  defp strength(ctx, changes) do
    # Keep one representative per cost, in addition to the current tree.
    seeds = Enum.uniq_by(changes, &Respec.cost(ctx.request.original, &1))
    Enum.flat_map([ctx.request.original | seeds], &Respec.strength(ctx.request, &1, ctx.limit))
  end

  # Skip the extra branch search when the existing sockets can already
  # satisfy the requirements. Prefer the changed item to a previously
  # blocked one, which can still be enabled in a passive-only search.
  defp equipment_fit(ctx, optional) do
    required =
      Map.new(ctx.inputs, fn {set, input} ->
        {set, update_in(input.equipment.items, &Map.drop(&1, optional[set]))}
      end)

    Enum.find_value(Enum.uniq([required, ctx.inputs]), fn inputs ->
      {gaps, _} = outstanding(ctx.request, ctx.request.original, inputs)

      if gaps != [] do
        fit = %{ctx | inputs: inputs}
        fn nodes -> outstanding(ctx.request, nodes, with_nodes(fit, nodes)) end
      end
    end)
  end

  defp outstanding(request, nodes, inputs) do
    sets = Enum.reject(Map.values(inputs), &(&1.equipment.items == %{}))
    {_, _, needs} = Travel.fit(request, nodes, sets)
    needs
  end

  defp evaluate(ctx, profile, candidates, swaps, optional) do
    candidates
    |> Enum.flat_map(&fits(ctx, &1, optional))
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.flat_map(fn {nodes, travel} ->
      cost = Respec.cost(ctx.request.original, nodes)

      with true <- cost > 0 and cost <= ctx.limit,
           {:ok, route} <- Routes.finish(ctx.tree, ctx.request, :improve, nodes) do
        inputs = with_nodes(ctx, nodes)
        reports = reports(inputs)
        [candidate(ctx, inputs, reports, swaps, route, cost, travel, profile)]
      else
        _ -> []
      end
    end)
  end

  defp reports(inputs), do: Map.new(inputs, fn {set, input} -> {set, Calculations.evaluate(input)} end)

  defp measure(%{key: :combat} = ctx, inputs, reports) do
    CombatGoal.measure(ctx.combat, inputs[ctx.set], reports[ctx.set], ctx.stage)
  end

  defp measure(ctx, _, reports), do: Target.measure(reports[ctx.set], ctx.key)

  defp candidate(ctx, inputs, reports, swaps, route, cost, travel, profile) do
    selected = reports[ctx.set]
    next = measure(ctx, inputs, reports)
    value = if Safeguards.measured?(next), do: next.value
    status = assess(ctx, inputs, reports, swaps, value)

    status =
      if ctx.key == :combat and status == :gain and not CombatGoal.eligible?(ctx.baseline, next) do
        :unchanged
      else
        status
      end

    tie =
      cond do
        ctx.key == :combat -> CombatGoal.tie(next)
        profile && status == :gain -> Priorities.weighted(profile, Map.keys(route.tree["allocated"]), selected.blockers)
        true -> 0
      end

    replannable =
      case status do
        {:blocked, {reason, set}} when reason in [:equipment, :required_item] ->
          report = reports[set]
          provisional = Report.unverified_slots(report)
          # A provisional attribute can make the displayed requirement
          # appear met. Travel can still verify it without that attribute.
          (is_nil(report.hand_conflict) or report.hand_conflict == ctx.reports[set].hand_conflict) and
            (report.shortfalls != [] or provisional -- ctx.protections[set].unverified != [] or
               Enum.any?(swaps, &(&1.slot in provisional)))

        {:blocked, {:life, _}} ->
          true

        {:blocked, {reason, set}} when reason in [:unknown, :weapon] ->
          # Travel can remove a dependency on an unknown item roll.
          dependencies = reports[set].coverage.dependencies
          is_map_key(dependencies, ctx.key) or is_map_key(dependencies, :viper_opening)

        {:blocked, _} ->
          false

        _ ->
          true
      end

    %{
      status: status,
      value: value,
      benchmark: if(ctx.key == :combat and ctx.stage == :replay, do: next),
      swaps: swaps,
      route: route,
      cost: cost,
      travel: travel,
      tie: tie,
      tradeoffs: tradeoffs(ctx.known, reports),
      replannable?: replannable
    }
  end

  # Never trade primary value or a lower refund cost for a secondary
  # score. Before falling back to item IDs, prefer fewer lost or newly
  # uncertain estimates across all sets, then higher verified life.
  defp tradeoffs(known, reports) do
    losses =
      Enum.count(known, fn {set, key, before} ->
        estimate = Target.measure(reports[set], key)
        not Safeguards.measured?(estimate) or estimate.value < before
      end)

    life =
      Enum.sum_by(reports, fn {_, report} ->
        estimate = Target.measure(report, :life)
        if Safeguards.measured?(estimate), do: estimate.value, else: 0
      end)

    {losses, -life}
  end

  defp assess(ctx, inputs, reports, swaps, value) do
    failure =
      Enum.find_value(Enum.sort(inputs), fn {set, input} ->
        reason = Safeguards.check(ctx.protections[set], ctx.catalogue, input, reports[set], ctx.minimum, swaps)

        if reason do
          {reason, set}
        else
          with %{rows: _} = spec <- ctx.reservations[set],
               false <- Safeguards.measured?(CombatGoal.measure(spec, input, reports[set])) do
            {:combat, set}
          else
            _ -> nil
          end
        end
      end)

    with :ok <- Availability.candidate(ctx.ws, ctx.set, reports[ctx.set], swaps) do
      cond do
        failure -> {:blocked, failure}
        is_nil(value) -> {:blocked, {:unknown, ctx.set}}
        value > ctx.baseline.value -> :gain
        true -> :unchanged
      end
    else
      {:error, reason} -> {:blocked, {reason, ctx.set}}
    end
  end

  defp fits(ctx, nodes, optional) do
    request = ctx.request
    # Keep proposed changes to existing attributes as preferences.
    preferred = Map.take(nodes, Map.keys(request.original))
    request = put_in(request.state["allocated"], preferred)
    sets = with_nodes(ctx, nodes) |> Map.values() |> Enum.reject(&(&1.equipment.items == %{}))
    choices = [{nodes, %{}} | fits_for_sets(request, nodes, sets)]

    # Don't spend refunds fixing gear that was already blocked. Try the
    # necessary items alone, then verify every result with the full loadout.
    if Enum.any?(sets, &(optional[&1.weapon_set] != [])) do
      required =
        for input <- sets,
            items = Map.drop(input.equipment.items, optional[input.weapon_set]),
            items != %{},
            do: put_in(input.equipment.items, items)

      fits_for_sets(request, nodes, required) ++ choices
    else
      choices
    end
  end

  defp fits_for_sets(request, nodes, sets) do
    {fitted, travel, _} = Travel.fit(request, nodes, sets)
    # Two equal-cost assignments can equip the same item but differ in
    # life. Keep both when a surplus Strength socket would be spent.
    if Enum.any?(nodes, fn {key, value} -> value == "str" and fitted[key] != value end) do
      {alternative, changes, _} = Travel.fit(request, nodes, sets, :str)
      [{fitted, travel}, {alternative, changes}]
    else
      [{fitted, travel}]
    end
  end

  # Skills, classes and weapon branches are fixed. Resolve shared changes
  # against the pinned catalogue and evaluate the actual equipped loadout.
  defp with_nodes(ctx, nodes) do
    current = ctx.inputs[ctx.set]
    class = ctx.tree.classes[current.class]
    {shared, _} = Passives.resolve(ctx.tree, current.gear, class, current.ascendancy, nodes)

    Map.new(ctx.inputs, fn {set, input} ->
      branch = ctx.request.state["sets"][set] || %{}
      entries = Map.merge(shared, Map.take(input.passives, Map.keys(branch)))
      {set, Calculations.with_grants(%{input | passives: entries, granted_skills: Passives.granted_skills(entries)})}
    end)
  end

  defp simplify(ctx, candidate) do
    nodes = candidate.route.tree["allocated"]
    inputs = with_nodes(ctx, nodes)

    subsets = [[] | for(swap <- candidate.swaps, length(candidate.swaps) > 1, do: [swap])]

    for swaps <- subsets, Upgrades.distinct?(ctx, swaps), reduce: candidate do
      best ->
        reduced = Upgrades.equip(inputs, swaps)
        next = candidate(ctx, reduced, reports(reduced), swaps, candidate.route, candidate.cost, %{}, nil)

        if next.status == :gain and rank(next) < rank(best) do
          next
        else
          best
        end
    end
  end

  defp rank(result) do
    {-result.value, result.cost, length(result.swaps), -result.tie, result.tradeoffs, Upgrades.identity(result),
     result.route.tree["allocated"]}
  end

  @doc false
  def combat_candidates(results) do
    # Keep direct and combined trials independent, including candidates
    # that merely tied at the baseline cadence. Some only win after
    # changing the cadence, especially at the ordinary poison limit.
    results
    |> Enum.reject(&match?({:blocked, _}, &1.status))
    |> Enum.group_by(&{Upgrades.new_item?(&1), &1.swaps == [], &1.cost == 0})
    |> Enum.sort()
    |> Enum.flat_map(fn {_, items} ->
      # A lower action count can also fall below the damage floor.
      # Reserve slots for verified gains before testing new cadences.
      sorted = Enum.sort_by(items, &{&1.status != :gain, rank(&1)})
      Enum.take(sorted, 4) ++ Enum.take(Enum.uniq_by(sorted, & &1.cost), 4)
    end)
    |> Enum.uniq_by(&{&1.route.tree, Upgrades.identity(&1)})
  end

  defp finalists(%{key: :combat} = ctx, results) do
    candidates = combat_candidates(results)
    ctx = %{ctx | stage: :replay}

    with {:ok, replayed} <- Upgrades.batches(candidates, &replay(ctx, &1), :replan) do
      {:ok, Enum.uniq_by(replayed, &{&1.route.tree, Upgrades.identity(&1)}), length(replayed)}
    end
  end

  defp finalists(_, results), do: {:ok, results, 0}

  defp sockets(ctx, results) do
    case CombatLinks.options(ctx) do
      [] ->
        {:ok, [], 0}

      links ->
        seeds = socket_seeds(ctx, results)

        with {:ok, groups} <- Upgrades.batches(links, &linked(ctx, seeds, &1), :replan) do
          attempts = length(links) * length(seeds)

          groups
          |> List.flatten()
          |> Enum.sort_by(fn item ->
            {rank(item), length(item.support.removed), length(item.support.additions)}
          end)
          |> Enum.find_value({:ok, [], attempts}, fn best ->
            case socket_option(ctx, best, attempts) do
              {:error, :incompatible} -> nil
              result -> result
            end
          end)
        end
    end
  end

  defp socket_seeds(ctx, results) do
    base = %{route: ctx.request.unchanged, cost: 0, swaps: [], travel: %{}, value: ctx.baseline.value}

    alternatives =
      results
      |> Enum.reject(&(Upgrades.new_item?(&1) or match?({:blocked, _}, &1.status)))
      |> Enum.sort_by(&rank/1)
      |> Enum.uniq_by(&{&1.swaps == [], &1.cost == 0})

    [base | alternatives]
  end

  defp linked(ctx, seeds, link) do
    with {:ok, revised} <- with_link(ctx, link) do
      for seed <- seeds,
          inputs = with_nodes(revised, seed.route.tree["allocated"]) |> Upgrades.equip(seed.swaps),
          next = candidate(revised, inputs, reports(inputs), seed.swaps, seed.route, seed.cost, seed.travel, nil),
          next.status == :gain and next.value > seed.value,
          do: Map.put(next, :support, link)
    else
      _ -> []
    end
  end

  defp with_link(ctx, support) do
    trial = %Trial{scenario: :improve, support: support}
    route = %{at: ctx.at, tree: ctx.request.unchanged.tree, trial: trial}
    plan = Routing.project(ctx.ws, route, :copy)

    with {:ok, selected} <- inputs(%{ctx.ws | plan: plan}, :current) do
      reservations = Map.new(ctx.reservations, fn {set, spec} -> {set, %{spec | rows: plan["skills"]}} end)
      {:ok, %{ctx | inputs: selected, combat: %{ctx.combat | rows: plan["skills"]}, reservations: reservations}}
    end
  end

  defp socket_option(ctx, best, attempts) do
    with {:ok, revised} <- with_link(ctx, best.support),
         {:ok, option} <- proposal(revised, best) do
      unlinked = estimate(ctx, with_nodes(ctx, best.route.tree["allocated"]), best.swaps)
      parts = [{:without_support, unlinked}]

      parts =
        if best.cost > 0 or best.swaps != [] do
          [{:support_only, estimate(revised, revised.inputs, [])} | parts]
        else
          parts
        end

      steps = steps(ctx, best)
      {:ok, [%{option | comparison: parts ++ option.comparison, steps: steps}], attempts}
    end
  end

  defp replay(ctx, item) do
    inputs = with_nodes(ctx, item.route.tree["allocated"]) |> Upgrades.equip(item.swaps)
    result = candidate(ctx, inputs, reports(inputs), item.swaps, item.route, item.cost, item.travel, nil)

    if result.status == :gain and result.swaps != [] and result.cost > 0 do
      simplify(ctx, result)
    else
      result
    end
  end

  defp choose(ctx, results) do
    ranked = results |> Enum.filter(&(&1.status == :gain)) |> Enum.sort_by(&rank/1)
    {new, available} = Enum.split_with(ranked, &Upgrades.new_item?/1)
    {passives, owned} = Enum.split_with(available, &(&1.swaps == []))

    # Compare against every measured cost before trimming the display.
    # An intermediate passive result can beat a suggested gear change
    # even when it isn't the best or the cheapest passive alternative.
    hybrids = Enum.filter(owned, &(&1.cost > 0))
    swap = List.wrap(Enum.find(owned, &(&1.cost == 0)))
    alternatives = passives ++ swap
    combined = Enum.find(hybrids, &better?(&1, alternatives))
    upgrade = Enum.find(new, &better?(&1, available))
    selected = Enum.sort_by(shortlist(passives) ++ swap ++ List.wrap(combined), &rank/1)

    # A proposal failing its exact replay disqualifies only that
    # candidate. A previously dominated option may now be the best fit.
    selected
    |> Kernel.++(List.wrap(upgrade))
    |> Enum.reduce_while({:ok, []}, fn candidate, {:ok, options} ->
      case proposal(ctx, candidate) do
        {:ok, option} -> {:cont, {:ok, options ++ [option]}}
        {:error, :incompatible} -> {:halt, {:reject, candidate}}
      end
    end)
    |> case do
      {:reject, invalid} -> choose(ctx, List.delete(ranked, invalid))
      success -> success
    end
  end

  defp better?(candidate, options) do
    Enum.all?(options, &(&1.value < candidate.value or &1.cost > candidate.cost))
  end

  defp shortlist([]), do: []

  defp shortlist([best | rest]) do
    cheapest = Enum.min_by(rest, &{&1.cost, rank(&1)}, fn -> nil end)
    if cheapest && cheapest.cost < best.cost, do: [best, cheapest], else: [best]
  end

  defp proposal(ctx, candidate) do
    real = not Upgrades.new_item?(candidate)
    swaps = Upgrades.descriptions(ctx, candidate.swaps)

    trial = %Trial{
      scenario: :improve,
      copy?: real,
      replace?: ctx.at == :current and swaps == [] and is_nil(candidate[:support]),
      support: candidate[:support],
      set: ctx.set,
      swaps: swaps
    }

    base =
      struct!(
        Routing,
        Map.merge(candidate.route, %{
          source: Routing.source(ctx.ws),
          at: ctx.at,
          level: ctx.ws.level,
          target: ctx.request.target,
          travel_changes: candidate.travel,
          trial: trial
        })
      )

    equipped = Trial.preview(ctx.ws, trial)

    # Replay the exact copy through the saved-build resolver. An optimized
    # search result must agree with the preview before it can be offered.
    with {:ok, route} <- Routing.trial(ctx.ws, equipped, ctx.tree, base),
         %{before: original, after: measured} <- Target.result(route),
         true <- original == ctx.baseline and Safeguards.measured?(measured) and measured.value == candidate.value,
         true <- route.delta.totals.refunded + route.delta.totals.changed == candidate.cost,
         plan = Routing.project(equipped, route, :copy),
         {:ok, resolved} <- inputs(%{equipped | plan: plan}, :current),
         reports = reports(resolved),
         ^measured <- candidate.benchmark || measure(ctx, resolved, reports),
         :gain <- assess(ctx, resolved, reports, swaps, measured.value) do
      {:ok,
       %{
         route: route,
         goal: ctx.request.goal,
         cost: candidate.cost,
         sets: for({_, report} <- Enum.sort(reports), do: summary(report)),
         comparison: breakdown(ctx, with_nodes(ctx, route.tree["allocated"]), candidate),
         steps: if(candidate[:support], do: [], else: steps(ctx, candidate)),
         kind: kind(candidate)
       }}
    else
      _ -> {:error, :incompatible}
    end
  end

  defp steps(ctx, candidate) do
    Yap.Explore.Improvement.Steps.order(ctx, candidate, fn change, tree?, swaps ->
      with true <- Upgrades.distinct?(ctx, swaps),
           {:ok, test} <- if(change, do: with_link(ctx, change), else: {:ok, ctx}),
           inputs = if(tree?, do: with_nodes(test, candidate.route.tree["allocated"]), else: test.inputs),
           %{value: value} = result when is_number(value) <- estimate(test, inputs, swaps),
           true <- ctx.key != :combat or CombatGoal.eligible?(ctx.baseline, result) do
        result
      else
        _ -> nil
      end
    end)
  end

  defp kind(%{support: %{}}), do: :support
  defp kind(%{swaps: []}), do: :passives

  defp kind(candidate) do
    cond do
      Upgrades.new_item?(candidate) -> :upgrade
      candidate.cost == 0 -> :equipment
      true -> :combined
    end
  end

  defp breakdown(_, _, %{swaps: []}), do: []

  defp breakdown(ctx, inputs, candidate) do
    # Hold the proposed tree constant to show when two pieces only
    # work together. Never present an inactive item's value as a gain.
    alone =
      for swap <- candidate.swaps, length(candidate.swaps) == 2 do
        if Upgrades.distinct?(ctx, [swap]) do
          {swap.slot, estimate(ctx, inputs, [swap])}
        else
          {swap.slot, {:blocked, {:occupied, ctx.set}}}
        end
      end

    if candidate.cost == 0 do
      alone
    else
      [
        {:gear, estimate(ctx, ctx.inputs, candidate.swaps)},
        {:passives, estimate(ctx, inputs, [])}
        | alone
      ]
    end
  end

  defp estimate(ctx, inputs, swaps) do
    selected = Upgrades.equip(inputs, swaps)
    reports = reports(selected)
    result = measure(ctx, selected, reports)

    # The floor constrains recommendations. An isolated swap may fall
    # short and still have a measured value worth showing alongside it.
    value = if Safeguards.measured?(result), do: result.value

    case assess(%{ctx | minimum: nil}, selected, reports, swaps, value) do
      {:blocked, reason} ->
        {:blocked, reason}

      _ ->
        gaps =
          for {set, report} <- Enum.sort(reports),
              status = Safeguards.minimum_life(report, ctx.minimum),
              status != :ok,
              do: {set, status}

        if gaps == [], do: result, else: {:constrained, result, gaps}
    end
  end
end
