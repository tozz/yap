defmodule Yap.Explore.Routing do
  @moduledoc """
  Turn route constraints into distinct, checked proposals. A proposal only
  belongs to the build revision and equipment version that produced it.
  """
  alias Yap.{Calculations, Explore, Trees}
  alias Yap.Calculations.Mechanics.Release
  alias Yap.Builds.Plan
  alias Yap.Explore.{Availability, CombatGoal, CombatLinks, CombatSearch, Trial}
  alias Yap.Calculations.Ascendancy.Selection

  alias Yap.Calculations.{
    Ascendancy,
    Branches,
    Completion,
    Detours,
    Difference,
    Passives,
    Priorities,
    Routes,
    Rules,
    Target,
    Travel
  }

  @tree ~w(allocated ascendancy sets)
  @snapshot @tree ++ ~w(skills gear)
  @derive {Inspect, only: [:mode, :at, :budget]}
  defstruct [
    :source,
    :at,
    :mode,
    :tree,
    :budget,
    :sets,
    :delta,
    :changes,
    :target,
    :focus_set,
    :level,
    :insights,
    :saved_changes,
    :travel_changes,
    :equipment_needs,
    :trial
  ]

  def source(ws),
    do:
      {ws.owner, ws.plan["id"], ws.plan["sequence"], ws.stash && ws.stash.id, ws.revision, ws.version, ws.goals.version}

  # Use one search on this server with at most two supervised workers.
  # A second tab gets a retryable result instead of an unbounded queue.
  def run(ws, at, goal, set \\ "1") do
    exclusive(fn ->
      with :ok <- Availability.fixed(ws, set),
           {:ok, results} <- search(ws, at, goal, :routes, set) do
        routes =
          for route <- results.routes,
              proposal = %{route | focus_set: set},
              Availability.preview(ws, proposal) == :ok,
              do: proposal

        if routes == [] do
          {:error, :required_item}
        else
          {:ok, %{results | routes: routes}}
        end
      end
    end)
  end

  @doc false
  def exclusive(fun) do
    run = fn -> Calculations.with_search_cache(fun) end

    case :global.trans({__MODULE__, self()}, run, [node()], 0) do
      :aborted -> {:error, :busy}
      result -> result
    end
  end

  @doc false
  def search(ws, at, goal, purpose, set \\ nil, scenario \\ :general)

  def search(ws, at, %{primary: :combat} = goal, purpose, set, scenario) do
    reference =
      case scenario do
        {:reference, original} -> original
        _ -> ws
      end

    CombatSearch.routes(ws, at, goal, purpose, set || "1", reference)
  end

  def search(ws, at, goal, purpose, set, scenario) do
    {scenario, providers} =
      case scenario do
        {:combat, "boss", grants} -> {:boss, grants}
        {:combat, "packs", grants} -> {:packs, grants}
        other -> {other, %{}}
      end

    goal =
      case goal do
        %{level: nil} -> %{goal | level: ws.level}
        _ -> goal
      end

    with %{} = state <- Explore.snapshot(ws, at),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
         {:ok, request} <- Routes.prepare(tree, ws.plan["class"], state, goal, purpose, providers),
         request = choose_branches(ws, at, tree, request, set || "1", scenario),
         request = Map.put(request, :target, Target.selection(goal.primary, set || "1")),
         {:ok, profile} <- profile(ws, at, tree, request, purpose, set) do
      # A path with better transit nodes can reach a weapon set in fewer
      # purchases. Include it before deciding feasibility or the detour cap.
      modes = modes(request, purpose, profile)

      results =
        Calculations.compare(modes, fn
          :efficient ->
            primary = profile |> Priorities.primary() |> Priorities.active(request.required)
            Routes.efficient(tree, request, primary.scores)

          :preferred ->
            preferred = Priorities.active(profile, request.required)
            Routes.efficient(tree, request, preferred.scores, :preferred)

          mode ->
            Routes.generate(tree, request, mode)
        end)

      # A more expensive path can be the only one with the attributes
      # to keep an item or a skill active.
      # Collapse identical trees, never infer dominance from cost alone.
      distinct =
        Enum.zip(modes, results)
        |> Enum.uniq_by(fn
          {_, {:ok, {:ok, route}}} -> route.tree
          {mode, _} -> mode
        end)
        |> Enum.map(fn
          {mode, {:ok, {:ok, route}}} -> {mode, check(ws, at, tree, route, request)}
          {mode, {:ok, error}} -> {mode, error}
          {mode, error} -> {mode, error}
        end)

      case for({_, {:ok, proposal}} <- distinct, do: proposal) do
        [] ->
          {_, error} = List.last(distinct, {:keep, {:error, :no_route}})
          error

        routes ->
          skipped = for {mode, {:error, reason}} <- distinct, do: {mode, reason}

          case prioritize(ws, at, tree, request, profile, routes) do
            {[], [{_, reason} | _]} -> {:error, reason}
            {[], []} -> {:error, :no_bonuses}
            {ranked, failures} -> {:ok, %{routes: ranked, skipped: skipped ++ failures}}
          end
      end
    else
      nil -> {:error, :invalid}
      error -> error
    end
  end

  @doc """
  Prepare another search around a complete, verified character. Keep the
  original passive weights and equipped items fixed across all attempts.
  """
  def refinement(ws, tree, %{kind: :tree, primary: :weighted} = goal, allocated) do
    # Keep automatic Ascendancy choices traversable during a rebuild.
    # Ordinary passives must remain movable even when a choice is fixed.
    branches = Map.filter(allocated, fn {key, _} -> not is_nil(tree.nodes[key]["ascendancyId"]) end)
    state = Map.update!(Explore.snapshot(ws, :current), "allocated", &Map.merge(&1, branches))

    with {:ok, request} <- Routes.prepare(tree, ws.plan["class"], state, goal, :character),
         request = Map.put(request, :target, nil),
         {:ok, %{} = profile} <- profile(ws, :current, tree, request, :character, "1"),
         {:ok, route} <- Routes.finish(tree, request, :complete, allocated),
         {:ok, fitted} <- check(ws, :current, tree, route, request),
         true <- fitted.tree["allocated"] == allocated do
      baseline = Priorities.totals(profile, fitted)
      {:ok, %{ws: ws, tree: tree, request: request, profile: profile, best: fitted, baseline: baseline}}
    else
      _ -> :unavailable
    end
  end

  def refinement(_, _, _, _), do: :unavailable

  def priority_changes(%{profile: profile, baseline: baseline}, route) do
    totals = Priorities.totals(profile, route)

    for key <- profile.keys,
        delta = Map.get(totals, key, 0) - Map.get(baseline, key, 0),
        delta != 0,
        do: {key, delta}
  end

  @doc "Return weighted improvements or a shortlist for a measured combat replay."
  def challenge(%{ws: ws, tree: tree, request: request, profile: profile, best: best} = search, round) do
    replay = search[:combat]
    # Each round tries a different destination or branch cut. Both
    # profiles need every pass, including the periodic reconnections.
    profiles = if replay, do: [replay.profile, profile], else: [profile]
    [active | _] = prices = Enum.map(profiles, &Priorities.for_routes(&1, [best]))

    {proposals, attempts, failures} =
      Enum.reduce(prices, {[], 0, 0}, fn pricing, {plans, count, errors} ->
        {routes, attempts, failures} = Completion.challenge(tree, request, pricing, best, round)
        {plans ++ routes, count + attempts, errors + failures}
      end)

    branches =
      if replay do
        for nodes <- Enum.take(replay.seeds, 4),
            {:ok, route} <- [Routes.finish(tree, request, :complete, nodes)],
            do: route
      else
        []
      end

    fitted =
      fit_candidates(
        tree,
        request,
        active,
        Enum.uniq_by(proposals ++ branches, & &1.tree),
        &recheck(ws, request, &1, &2),
        &check(ws, :current, tree, &1, request)
      )
      |> Enum.uniq_by(& &1.tree)
      |> Enum.reject(&(&1.tree == best.tree))

    eligible? =
      if replay do
        fn route ->
          route.budget.passive == best.budget.passive and not MapSet.member?(replay.seen, route.tree["allocated"])
        end
      else
        {score, _, _} = Priorities.rank(profile, best)
        fn route -> elem(Priorities.rank(profile, route), 0) < score end
      end

    {blocked, uncertain} = issues(best)

    improved =
      for route <- fitted,
          {b, u} = issues(route),
          b <= blocked and u <= uncertain,
          eligible?.(route),
          do: route

    %{
      routes: rank(improved, profile),
      attempts: attempts + length(branches),
      checked: length(fitted),
      failures: failures
    }
  end

  @doc "Full-depth alternatives with the same ordinary tree and required Ascendancy purchases."
  def ascendancies(ws, tree, goal, scenario, limit) do
    nodes = ws.plan["allocated"]
    state = Explore.snapshot(ws, :current) |> Map.put("allocated", %{}) |> Map.delete("sets")
    base = %{ws | plan: ws.plan |> Map.put("allocated", %{}) |> Map.delete("sets")}

    with {:ok, request} <- Routes.prepare(tree, ws.plan["class"], state, goal, :character),
         true <- Selection.supported?(request),
         request = choose_branches(base, :current, tree, request, "1", scenario),
         request = Map.put(request, :target, nil),
         {:ok, %{} = profile} <- profile(ws, :current, tree, request, :character, "1") do
      Selection.alternatives(tree, request, profile, nodes, limit)
    else
      _ -> []
    end
  end

  defp choose_branches(ws, at, tree, request, set, scenario) do
    with true <- Selection.supported?(request),
         {:ok, gear} <- Release.fetch(tree, ws.revision, ws.plan["gem_revision"]),
         entries = Selection.entries(tree, request, gear),
         ids = Passives.granted_skills(entries),
         {:ok, input} <- Calculations.prepare_saved(ws, at, set, ids) do
      inputs = branch_inputs(ws, at, request, input, ids)
      Selection.plan(tree, request, inputs, scenario, entries)
    else
      _ -> request
    end
  end

  # A split character has a second set of skills and weapons before
  # either passive branch exists. An unused set cannot earn a benefit.
  defp branch_inputs(ws, at, request, %{weapon_set: "1"} = input, ids) do
    with true <- Routes.split_character?(request),
         {:ok, other} <- Calculations.prepare_saved(ws, at, "2", ids) do
      [input, other]
    else
      _ -> [input]
    end
  end

  defp branch_inputs(_, _, _, input, _), do: [input]

  # With no route goals, an item experiment can adjust attributes, add
  # a branch or remove a conflicting passive. Don't erase the rest of the
  # player's tree merely because the search has no explicit destinations.
  defp modes(%{retained: kept}, :fit, _) when is_map(kept), do: [:keep]
  defp modes(_, :fit, _), do: []
  defp modes(request, _, nil), do: Routes.modes(request)

  defp modes(request, _, profile) do
    paths = if Priorities.tie_breakers?(profile), do: [:efficient, :preferred], else: [:efficient]
    Routes.modes(request) ++ paths
  end

  defp profile(_, _, _, %{target: nil}, :fit, _), do: {:ok, nil}
  defp profile(_, _, _, %{target: nil, goal: %{weights: weights}}, _, _) when map_size(weights) == 0, do: {:ok, nil}

  defp profile(ws, at, tree, request, purpose, set) do
    with {:ok, gear} <- Release.fetch(tree, ws.revision, ws.plan["gem_revision"]),
         {:ok, target} <- target(ws, at, tree, request) do
      # Ordinary shared routes can use either set. A new character is a
      # Set I build. An empty Set II cannot unblock its weapon's penalties.
      selected = if purpose != :routes or target != nil, do: set || "1"
      profile = Priorities.prepare(tree, gear, request, selected, target)
      {:ok, Branches.prepare(tree, request, profile)}
    else
      :error -> {:error, :incompatible}
      error -> error
    end
  end

  defp target(_, _, _, %{target: nil}), do: {:ok, nil}

  defp target(ws, at, tree, %{target: {key, set}} = request) do
    scenario = %{ws | level: request.goal.level || ws.level}

    with true <- set in Explore.sets(ws, at),
         {:ok, input} <- Calculations.prepare_saved(scenario, at, set),
         {:ok, target} <- Target.prepare(input, tree, request) do
      {:ok, target}
    else
      false -> {:error, {:target, key, :set}}
      {:error, reason} -> {:error, {:target, key, reason}}
    end
  end

  defp prioritize(_, _, _, %{comparison: false}, nil, routes), do: {routes, []}

  # Even without a weighted objective, try nearby attribute purchases.
  # Recheck the item using the same dependency rules as a complete tree.
  defp prioritize(ws, at, tree, request, nil, routes) do
    needs = Enum.filter(routes, fn route -> elem(route.equipment_needs, 0) != [] end)

    if needs == [] do
      {routes, []}
    else
      {:ok, gear} = Release.fetch(tree, ws.revision, ws.plan["gem_revision"])
      profile = Branches.prepare(tree, request, Priorities.prepare(tree, gear, request))
      recheck = &recheck(ws, request, &1, &2)

      additional =
        for route <- needs,
            room = Detours.capacity(route) - route.budget.passive,
            nodes <- Branches.fitting(tree, request, profile, route, room, recheck),
            {:ok, next} <- [Routes.finish(tree, request, route.mode, nodes)],
            {:ok, checked} <- [check(ws, at, tree, next, request)],
            do: checked

      {Enum.uniq_by(routes ++ additional, & &1.tree), []}
    end
  end

  defp prioritize(ws, at, tree, request, profile, routes) do
    # Re-evaluate only promising equipment branches, in the search
    # process. The path workers never need the player's private items.
    recheck = &recheck(ws, request, &1, &2)
    expand = &expand(ws, at, tree, request, &1, &2, recheck)
    initial = Priorities.for_routes(profile, routes)
    {ordinary, deeper, failures} = explore_goals(profile, initial, routes, expand)

    eligible = fn candidates ->
      if profile.target, do: Enum.reject(candidates, &Target.issue/1), else: candidates
    end

    cap = if request.goal.kind == :route, do: Detours.ceiling(routes)

    choices =
      case request.goal.kind do
        :route -> recommend(profile, eligible.(routes), eligible.(ordinary), cap)
        :tree -> proposals(profile, request, eligible.(ordinary), eligible.(deeper))
      end

    if choices == [] and failures == [] do
      unavailable(profile, initial, ordinary ++ deeper, routes)
    else
      ranked =
        for route <- choices do
          result = complete_ascendancy(ws, at, tree, request, profile, route)
          describe(ws, at, tree, request, profile, result, cap)
        end

      {ranked, failures}
    end
  end

  # A calculated objective can need a minor attribute node to keep a
  # weapon active. Fill spare points only after protecting that result.
  defp complete_ascendancy(ws, at, tree, %{selection: _} = request, profile, route)
       when route.budget.ascendancy < route.budget.ascendancy_limit do
    before = route.tree["allocated"]

    fitted = Priorities.for_routes(profile, [route])

    with nodes when nodes != before <- Selection.spend(tree, request, fitted, before),
         {:ok, proposal} <- Routes.finish(tree, request, route.mode, nodes),
         {:ok, next} <- check(ws, at, tree, proposal, request),
         true <- is_nil(profile.target) or is_nil(Target.issue(next)),
         true <- issues(next) <= issues(route),
         true <- Target.score(next) >= Target.score(route),
         true <- Priorities.weighted(profile, Map.keys(nodes)) >= Priorities.weighted(profile, Map.keys(before)) do
      next
    else
      _ -> route
    end
  end

  defp complete_ascendancy(_, _, _, _, _, route), do: route

  # A winning tree in the other half of a comparison is just another
  # candidate. Refit travel, validate the original pins and rebuild the
  # contribution breakdown with this side's actual items.
  @doc false
  def refit_comparison(ws, at, tree, %{kind: :tree} = goal, set, nodes) do
    # Preserve the real goal for validation. A combat score can only be
    # computed later when the trial supplies the original saved encounter.
    target = Target.selection(goal.primary, set)
    fitting = if goal.primary == :combat, do: nil, else: target

    with %{} = state <- Explore.snapshot(ws, at),
         {:ok, request} <- Routes.prepare(tree, ws.plan["class"], state, goal, :equipment),
         request = Map.put(request, :target, fitting),
         {:ok, route} <- Routes.finish(tree, request, :complete, nodes),
         {:ok, checked} <- check(ws, at, tree, route, request),
         true <- is_nil(request.target) or is_nil(Target.issue(checked)),
         {:ok, profile} <- profile(ws, at, tree, request, :equipment, set) do
      # CombatSearch charges actual refunds when ordering both finalists.
      # A refit must not also earn search credit for retaining nodes.
      profile =
        if goal.primary == :combat and is_map(profile) do
          Priorities.without_refunds(profile)
        else
          profile
        end

      result = if profile, do: describe(ws, at, tree, request, profile, checked, nil), else: checked
      {:ok, %{result | target: target}}
    else
      _ -> :unavailable
    end
  end

  defp describe(ws, at, tree, request, profile, route, cap) do
    verify = &check(ws, at, tree, &1, request)
    insights = Detours.insights(tree, request, profile, route, verify)
    insights = Map.put(insights, :branches, Selection.explain(request, route.tree["allocated"]))
    insights = Map.put(insights, :over_detour?, is_integer(cap) and route.budget.passive > cap)
    %{route | insights: explain(ws, route, insights)}
  end

  defp explain(_, %{target: nil}, insights), do: insights

  defp explain(ws, %{target: {key, set}} = route, insights) do
    plan = project(ws, route, :copy)
    current = %{ws | plan: plan, level: route.level || ws.level}
    {:ok, input} = Calculations.prepare_saved(current, :current, set)
    contributions = Target.contributions(input, Calculations.evaluate(input), key, route.tree["allocated"])
    weighted = Map.new(insights.sources, &{&1.key, &1.benefits})

    sources =
      for id <- Enum.uniq(Map.keys(contributions) ++ Map.keys(weighted)) do
        %{key: id, benefits: weighted[id] || [], gain: contributions[id]}
      end

    %{insights | sources: sources}
  end

  # A tie in the first few purchases can lead to different clusters.
  # Preserve the entire primary-only search and compete against it with
  # the tie-breakers enabled, including their own shortest path. The
  # latter can even be the only legal way to anchor a weapon set.
  defp explore_goals(profile, initial, routes, expand) do
    {ordinary, deeper, failures} = fitted_search(profile, initial, &expand.(&1, routes))
    seeds = Enum.reject(routes, &(&1.mode == :preferred))

    if Priorities.tie_breakers?(profile) and seeds != [] do
      primary = Priorities.primary(profile)
      {base, extra, skipped} = fitted_search(primary, Priorities.for_routes(primary, seeds), &expand.(&1, seeds))
      {ordinary ++ base, deeper ++ extra, Enum.uniq(failures ++ skipped)}
    else
      {ordinary, deeper, failures}
    end
  end

  defp unavailable(%{target: nil} = profile, initial, checked, _) do
    fitted = fitted_priorities(profile, initial, checked)

    case Rules.warnings(Map.take(fitted.blocked, profile.keys)) do
      [] -> {[], []}
      warnings -> {[], [{:complete, {:blocked_goals, warnings}}]}
    end
  end

  defp unavailable(profile, _, checked, routes) do
    case Enum.find_value(checked ++ routes, &Target.issue/1) do
      nil -> {[], []}
      reason -> {[], [{:complete, {:target, profile.target.key, reason}}]}
    end
  end

  # Travel can meet a requirement that none of the starting paths met.
  # Retry once if the best fit changes the usable goals. Keep the original
  # shortlist intact when only a deeper trial made that retry necessary.
  defp fitted_search(profile, initial, expand) do
    {ordinary, deeper, failures} = expand.(initial)
    original = fitted_priorities(profile, initial, ordinary)
    retry_original = changed_goals?(initial, original)

    fitted =
      if retry_original or deeper == [] do
        original
      else
        fitted_priorities(profile, initial, ordinary ++ deeper)
      end

    if changed_goals?(initial, fitted) do
      {extra, more, skipped} = expand.(fitted)
      failures = Enum.uniq(failures ++ skipped)

      if retry_original do
        {Enum.uniq_by(ordinary ++ extra, & &1.tree), deeper ++ more, failures}
      else
        {ordinary, deeper ++ extra ++ more, failures}
      end
    else
      {ordinary, deeper, failures}
    end
  end

  defp fitted_priorities(_, initial, []), do: initial

  defp fitted_priorities(profile, _, checked) do
    [best | _] = rank(checked, profile)
    Priorities.for_routes(profile, [best])
  end

  defp changed_goals?(initial, fitted) do
    Enum.any?(initial.keys, &(is_map_key(initial.blocked, &1) != is_map_key(fitted.blocked, &1)))
  end

  defp expand(ws, at, tree, request, search, routes, recheck) do
    verify = &check(ws, at, tree, &1, request)

    case request.goal.kind do
      :route ->
        {detours, skipped} = Detours.search(tree, request, search, routes, recheck)

        checked =
          for route <- detours,
              not Enum.any?(routes, &(&1.tree == route.tree)),
              {:ok, result} <- [verify.(route)],
              do: result

        {checked, [], skipped}

      :tree ->
        fitted = Ascendancy.fitting(tree, request, search, routes, verify)
        {ordinary, deeper, failures} = Completion.search(tree, request, search, routes ++ fitted, recheck)
        fit = &fit_candidates(tree, request, search, &1, recheck, verify)
        ordinary = fit.(ordinary)
        deeper = fit.(deeper)
        {extra, skipped} = refine(tree, request, search, ordinary ++ deeper, fit)
        {ordinary, deeper ++ extra, failures ++ skipped}
    end
  end

  defp refine(_, _, %{target: nil}, _, _), do: {[], []}

  # Two bounded passes. Only a fully validated improvement earns another
  # round, and the original proposals remain in the final comparison.
  defp refine(tree, request, profile, checked, fit) do
    seeds = checked |> Enum.reject(&Target.issue/1) |> rank(profile) |> refinement_seeds(request)

    Enum.reduce_while(1..2, {seeds, [], []}, fn
      _, {[], _, _} = acc ->
        {:halt, acc}

      _, {[previous | _] = starts, found, errors} ->
        {proposals, failed} = Completion.refine(tree, request, profile, starts)
        candidates = proposals |> fit.() |> Enum.reject(&Target.issue/1)
        [next | _] = rank([previous | candidates], profile)
        status = if next.tree == previous.tree, do: :halt, else: :cont
        {status, {[next], candidates ++ found, failed ++ errors}}
    end)
    |> then(fn {_, found, errors} -> {found, Enum.uniq(errors)} end)
  end

  # Applying a finished tree can make it the best starting candidate on
  # the next run. Share the first round with a different layout so a new
  # item still gets a chance to open a branch from the class-start search.
  defp refinement_seeds([], _), do: []

  defp refinement_seeds([best | rest], request) do
    if best.tree["allocated"] == request.state["allocated"] do
      keys = MapSet.new(Map.keys(best.tree["allocated"]))
      fit = issues(best)
      other = Enum.find(rest, &(issues(&1) == fit and MapSet.new(Map.keys(&1.tree["allocated"])) != keys))
      [best | List.wrap(other)]
    else
      [best]
    end
  end

  defp fit_candidates(tree, request, search, candidates, recheck, verify) do
    checked = for route <- candidates, {:ok, result} <- [verify.(route)], do: result

    extra =
      for route <- Completion.refit(tree, request, search, checked, recheck),
          not Enum.any?(checked, &(&1.tree == route.tree)),
          {:ok, result} <- [verify.(route)],
          do: result

    checked ++ extra
  end

  defp proposals(profile, request, ordinary, deeper) do
    combined = Enum.uniq_by(ordinary ++ deeper, & &1.tree)
    best = complete_trees(profile, request, combined)

    # Discover checks the requested mechanic after ranking passive goals.
    # Keep each search's shortlist for that check. A stronger mix of
    # stats can still fail to enable the item or the mechanic.
    if request.comparison and deeper != [] do
      others = Enum.flat_map([ordinary, deeper], &complete_trees(profile, request, &1))
      Enum.uniq_by(best ++ others, & &1.tree)
    else
      best
    end
  end

  # In Discover the mechanic is a goal on both sides. A passive source
  # may need a temporary pin while an item can work on the empty tree.
  defp complete_trees(profile, request, routes) do
    # A passive bonus can appear only because the tree lost the attributes
    # for a worn item. Keep the best equipment fits before checking gains.
    fewest = routes |> Enum.map(&issues/1) |> Enum.min(fn -> nil end)

    ranked =
      routes
      |> Enum.filter(&(issues(&1) == fewest))
      |> Enum.filter(fn route ->
        # A character can buy a useful branch without a numeric bonus,
        # including before earning the first ordinary passive point.
        request.comparison or profile.target != nil or map_size(request.goal.pins) > 0 or
          (request.purpose == :character and route.budget.ascendancy > 0) or
          Enum.any?(Priorities.totals(profile, route), fn {_, value} -> value > 0 end)
      end)
      |> rank(profile)
      |> Selection.prefer_branches(request)

    case ranked do
      [] ->
        []

      [best | contenders] ->
        cheaper =
          contenders
          |> Enum.filter(&(&1.delta.totals.refunded < best.delta.totals.refunded))
          |> Enum.min_by(& &1.delta.totals.refunded, fn -> nil end)

        # Prefer an alternative that reaches goals the leader missed.
        # Two purchases with the same total score can play very differently.
        trade =
          contenders
          |> Enum.reject(&redundant?(profile, cheaper, &1))
          |> Enum.filter(&better_goal?(profile, best, &1))
          |> Enum.max_by(&coverage(profile, &1), fn -> nil end)

        extra = for {mode, r} <- [different: trade, economical: cheaper], r, do: %{r | mode: mode}
        [best | extra]
    end
  end

  defp rank(routes, profile) do
    Enum.sort_by(routes, fn route ->
      {issues(route), Priorities.rank(profile, route)}
    end)
  end

  defp coverage(profile, route) do
    profile |> Priorities.totals(route) |> Enum.count(fn {_, value} -> value > 0 end)
  end

  # Rank after checking the actual equipment and skills on every set.
  # Keep a lower-refund alternative where it offers a real trade-off.
  defp recommend(profile, routes, additional, cap) do
    # Fitting travel to equipment can turn a detour into the exact same
    # allocation as a direct path. Keep the original label in that case.
    ranked =
      (routes ++ additional)
      |> Enum.filter(&(&1.budget.passive <= cap))
      |> Enum.uniq_by(& &1.tree)
      |> rank(profile)

    case ranked do
      [] ->
        # A short path can lose the weapon required by the primary
        # goal. The detour cap must never discard a legal Extend route.
        rank(routes, profile)

      [first | _] ->
        weighted = Enum.filter(ranked, &(&1.mode == :weighted))
        Enum.uniq([first] ++ alternatives(profile, weighted) ++ routes)
    end
  end

  defp alternatives(_, []), do: []

  defp alternatives(profile, [preferred | rest]) do
    alternatives = Enum.filter(rest, &(issues(&1) <= issues(preferred)))

    economical =
      alternatives
      |> Enum.filter(&(&1.delta.totals.refunded < preferred.delta.totals.refunded))
      |> Enum.min_by(& &1.delta.totals.refunded, fn -> nil end)

    trade =
      Enum.find(alternatives, fn other ->
        not redundant?(profile, economical, other) and other.budget.passive == preferred.budget.passive and
          improves?(profile, preferred, other)
      end)

    extra = for {mode, r} <- [trade: trade, economical: economical], r, do: %{r | mode: mode}
    [preferred | extra]
  end

  # A second alternative should offer something the cheaper one does
  # not. Equal spend and refunds with strictly weaker bonuses is noise.
  defp redundant?(_, nil, _), do: false

  defp redundant?(profile, cheaper, other) do
    cheaper.budget.passive <= other.budget.passive and
      cheaper.budget.ascendancy <= other.budget.ascendancy and
      issues(cheaper) <= issues(other) and not improves?(profile, cheaper, other)
  end

  defp improves?(profile, best, other) do
    other.delta.totals.refunded < best.delta.totals.refunded or better_goal?(profile, best, other)
  end

  defp better_goal?(profile, best, other) do
    left = Priorities.totals(profile, best)
    right = Priorities.totals(profile, other)

    Target.score(other) > Target.score(best) or
      Enum.any?(profile.keys, &(Map.get(right, &1, 0) > Map.get(left, &1, 0)))
  end

  # Rank confirmed fits ahead of those that depend on provisional rolls,
  # even when both fit on paper. Count the resulting state, not the delta.
  @doc false
  def issues(route) do
    Enum.reduce(route.changes, {0, 0}, fn
      {_, :removed}, {blocked, uncertain} ->
        {blocked + 1, uncertain}

      {_, change}, {blocked, uncertain} ->
        {blocked + map_size(change.blocked) + length(change.missing_weapons), uncertain + change.unverified_count}
    end)
  end

  defp check(ws, at, tree, route, request) do
    proposal =
      struct!(
        __MODULE__,
        Map.merge(route, %{source: source(ws), at: at, level: request.goal.level, target: request.target})
      )

    projected = project(ws, proposal, :copy)

    with {:ok, {nodes, travel, needs}} <- fit(ws, projected, request) do
      fitted = %{
        proposal
        | tree: Map.put(proposal.tree, "allocated", nodes),
          travel_changes: travel,
          equipment_needs: needs
      }

      compare(ws, at, tree, fitted, %{projected | "allocated" => nodes})
    end
  end

  defp fit(ws, plan, request) do
    with {:ok, inputs} <- loadouts(%{ws | plan: plan, level: request.goal.level || ws.level}) do
      {:ok, Travel.fit(request, plan["allocated"], inputs)}
    end
  end

  defp recheck(ws, request, route, nodes) do
    plan = project(ws, route, :copy)

    case fit(ws, %{plan | "allocated" => nodes}, request) do
      {:ok, {_, _, needs}} -> needs
      _ -> :incompatible
    end
  end

  defp loadouts(%{slots: slots}) when map_size(slots) == 0, do: {:ok, []}

  defp loadouts(ws) do
    Enum.reduce_while(Explore.sets(ws, :current), {:ok, []}, fn set, {:ok, acc} ->
      case Calculations.prepare_saved(ws, :current, set) do
        {:ok, %{equipment: %{items: items}}} when map_size(items) == 0 -> {:cont, {:ok, acc}}
        {:ok, input} -> {:cont, {:ok, [input | acc]}}
        _ -> {:halt, {:error, :incompatible}}
      end
    end)
  end

  # A copy starts with the selected snapshot's skills and Gear. Replacement
  # keeps the live guide, which can have different third-set dependencies.
  def replacement(ws, %__MODULE__{} = proposal) do
    with true <- proposal.source == source(ws),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]) do
      compare(ws, :current, tree, proposal, project(ws.plan, proposal, :replace))
    else
      _ -> {:error, :stale}
    end
  end

  @doc "Rebase a trial's deltas on the actual snapshot, including the swap itself."
  def trial(ws, equipped, tree, %__MODULE__{} = proposal) do
    compare(ws, proposal.at, tree, proposal, project(ws, proposal, :copy), equipped)
  end

  defp compare(ws, at, tree, proposal, plan, equipped \\ nil) do
    scenario = %{ws | level: proposal.level || ws.level}
    next = Map.put(equipped || ws, :plan, plan)

    with {:ok, _} <- Plan.validate(tree, plan),
         {:ok, changes} <- differences(scenario, at, %{next | level: scenario.level}, proposal, ws),
         {:ok, saved} <- saved_changes(ws, at, next, scenario.level, proposal) do
      delta = delta(tree, Explore.snapshot(ws, at), plan)
      {:ok, %{proposal | delta: delta, changes: changes, saved_changes: saved}}
    else
      {:error, reason}
      when reason in [
             :combat_changed,
             :combat_missing,
             :combat_attack,
             :combat_viper_level,
             :combat_interval,
             :combat_speed,
             :combat_resources,
             :combat_defence,
             :combat_allies,
             :combat_damage
           ] ->
        {:error, reason}

      _ ->
        {:error, :incompatible}
    end
  end

  defp saved_changes(%{level: level}, _, _, level, _), do: {:ok, nil}
  defp saved_changes(ws, at, next, _, proposal), do: differences(ws, at, %{next | level: ws.level}, proposal, ws)

  defp differences(before, at, next, %{target: {:combat, set}, at: stage}, original) do
    with {:ok, spec} <- CombatGoal.prepare(original, stage, set, before.level),
         {:ok, changes} <- differences(before, at, next, nil) do
      # Replace changes the live build. Recheck that build's own skills
      # and passives under the fight selected on the source milestone.
      spec = if at == stage, do: spec, else: CombatGoal.rebase(spec, before)
      CombatGoal.compare(changes, spec, next)
    end
  end

  defp differences(before, at, next, %{target: target}, _), do: differences(before, at, next, target)

  defp differences(before, at, next, target) do
    old_sets = Explore.sets(before, at)
    new_sets = Explore.sets(next, :current)

    Enum.reduce_while(Enum.uniq(old_sets ++ new_sets), {:ok, %{}}, fn set, {:ok, changes} ->
      if set in new_sets do
        with {:ok, old} <- report(before, at, set, old_sets),
             {:ok, new} <- report(next, :current, set, new_sets) do
          diff = Difference.between(old, new)
          unchanged = new.interactions -- diff.gained
          warnings = for %{weapon: :missing} = skill <- new.skills, do: skill.name

          summary =
            Map.merge(diff, %{
              introduced: is_nil(old),
              target: Target.compare(target, set, old, new),
              blockers: new.blockers,
              goal_warnings: new.goal_warnings,
              interactions: unchanged,
              missing_weapons: warnings,
              shortfalls: new.shortfalls,
              already_blocked: if(old, do: Map.keys(old.blocked), else: [])
            })

          {:cont, {:ok, Map.put(changes, set, summary)}}
        else
          _ -> {:halt, :error}
        end
      else
        {:cont, {:ok, Map.put(changes, set, :removed)}}
      end
    end)
  end

  defp report(workspace, at, set, sets) do
    if set in sets do
      with {:ok, input} <- Calculations.prepare_saved(workspace, at, set) do
        {:ok, Calculations.evaluate(input)}
      end
    else
      {:ok, nil}
    end
  end

  @doc false
  def delta(tree, previous, next) do
    character = tree.classes[next["class"]]
    replaced = Passives.changed_overrides(tree, character, previous["ascendancy"], next["ascendancy"])
    shared = changes(previous["allocated"], next["allocated"], replaced)

    sets =
      for set <- ~w(1 2 3),
          old = previous["sets"][set] || %{},
          new = next["sets"][set] || %{},
          delta = changes(old, new, replaced),
          old != new or delta.changed != [],
          into: %{} do
        {set, delta}
      end

    totals =
      for type <- [:added, :refunded, :changed], into: %{} do
        {type, length(shared[type]) + Enum.sum_by(sets, fn {_, delta} -> length(delta[type]) end)}
      end

    Map.merge(shared, %{sets: sets, totals: totals, ascendancy: previous["ascendancy"] != next["ascendancy"]})
  end

  defp changes(old, new, replaced) do
    changed =
      for {key, value} <- old,
          is_map_key(new, key),
          value != new[key] or MapSet.member?(replaced, key) or MapSet.member?(replaced, value),
          do: key

    %{
      added: Enum.sort(Map.keys(new) -- Map.keys(old)),
      refunded: Enum.sort(Map.keys(old) -- Map.keys(new)),
      changed: Enum.sort(changed)
    }
  end

  def current_tree(plan), do: Map.take(plan, @tree)

  # Positions are zero-based. The Gear comparison points to a specific
  # milestone (one-based), with zero reserved for no previous snapshot.
  def insert(plan, proposal, title, index, excluded) do
    entries = plan["milestones"] || []
    count = length(entries)

    cond do
      count >= Plan.max_milestones() ->
        {:error, :milestone_limit}

      not is_integer(index) or index < 0 or index > count ->
        {:error, :position}

      true ->
        source = if proposal.at == :current, do: plan, else: Enum.fetch!(entries, proposal.at)

        entry =
          source
          |> Map.take(~w(skills gear))
          |> Trial.remove_excluded(excluded)
          |> Map.merge(current_tree(proposal.tree))

        {:ok, insert_entries(plan, [Map.put(entry, "title", title)], index)}
    end
  end

  @doc false
  def insert_entries(plan, added, index) do
    {left, right} = Enum.split(plan["milestones"] || [], index)
    plan |> Map.put("milestones", left ++ added ++ right) |> shift_baseline(index, length(added))
  end

  def restore(plan, %{tree: tree}), do: project(plan, %{tree: tree}, :replace)

  def restore(plan, %{inserted: index, empty: empty} = undo) do
    count = Map.get(undo, :count, 1)
    plan = Map.drop(plan, Map.get(undo, :added_pins, []))

    if empty do
      Map.delete(plan, "milestones")
    else
      {left, right} = Enum.split(plan["milestones"], index)
      plan |> Map.put("milestones", left ++ Enum.drop(right, count)) |> shift_baseline(index, -count)
    end
  end

  defp shift_baseline(%{"gear_baseline" => n} = plan, index, offset) when n > index,
    do: %{plan | "gear_baseline" => n + offset}

  defp shift_baseline(plan, _, _), do: plan

  # Validate the same guide we will save. Removing an excluded target
  # can promote its interim or remove the last use of a third set.
  def project(%{plan: plan, availability: rules}, proposal, :copy) do
    copy = plan |> project(proposal, :copy) |> Trial.remove_excluded(rules.excluded)

    case proposal do
      %{trial: %Trial{scenario: :improve, support: %{} = support}} ->
        Map.update!(copy, "skills", &CombatLinks.add(&1, support))

      _ ->
        copy
    end
  end

  def project(%{plan: plan}, proposal, :replace), do: project(plan, proposal, :replace)

  def project(plan, %{at: at} = proposal, :copy) when is_integer(at) do
    source = Enum.fetch!(plan["milestones"], at)
    restored = plan |> Map.drop(@snapshot ++ ~w(gear_baseline)) |> Map.merge(Map.take(source, @snapshot))
    restored = Map.put(restored, "gear_baseline", at + 1)

    restored
    |> clear_unused("skills", "gem_revision")
    |> clear_unused("gear", "gear_revision")
    |> project(proposal, :replace)
  end

  def project(plan, proposal, mode) when mode in [:replace, :copy] do
    plan |> Map.drop(@tree) |> Map.merge(current_tree(proposal.tree))
  end

  defp clear_unused(plan, key, revision) do
    if Enum.any?(plan["milestones"], &Map.has_key?(&1, key)) do
      plan
    else
      Map.delete(plan, revision)
    end
  end
end
