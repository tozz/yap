defmodule Yap.Explore.Routing do
  @moduledoc """
  Turn route constraints into distinct, checked proposals. A proposal only
  belongs to the build revision and equipment version that produced it.
  """
  alias Yap.{Calculations, Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Branches, Completion, Detours, Difference, Passives, Priorities, Routes, Rules, Travel}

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
    :level,
    :insights,
    :saved_changes,
    :travel_changes,
    :equipment_needs,
    :trial
  ]

  def source(ws), do: {ws.owner, ws.plan["id"], ws.plan["sequence"], ws.revision, ws.version, ws.goals.version}

  # Use one search on this server with at most two supervised workers.
  # A second tab gets a retryable result instead of an unbounded queue.
  def run(ws, at, goal) do
    exclusive(fn -> search(ws, at, goal, :routes) end)
  end

  @doc false
  def exclusive(fun) do
    run = fn -> Yap.Gems.Scaling.with_cache(fun) end

    case :global.trans({__MODULE__, self()}, run, [node()], 0) do
      :aborted -> {:error, :busy}
      result -> result
    end
  end

  @doc false
  def search(ws, at, goal, purpose, set \\ nil) do
    with %{} = state <- Explore.snapshot(ws, at),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
         {:ok, request} <- Routes.prepare(tree, ws.plan["class"], state, goal, purpose),
         {:ok, profile} <- profile(ws, tree, request, purpose, set) do
      # A path with better transit nodes can reach a weapon set in fewer
      # purchases. Include it before deciding feasibility or the detour cap.
      modes = modes(request, purpose, profile)

      results =
        Calculations.compare(modes, fn
          :efficient -> Routes.efficient(tree, request, Priorities.active(profile, request.required).scores)
          mode -> Routes.generate(tree, request, mode)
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

  # With no route goals, an item experiment can adjust attributes, add
  # a branch or remove a conflicting passive. Don't erase the rest of the
  # player's tree merely because the search has no explicit destinations.
  defp modes(%{retained: kept}, :fit, _) when is_map(kept), do: [:keep]
  defp modes(_, :fit, _), do: []
  defp modes(request, _, nil), do: Routes.modes(request)
  defp modes(request, _, _), do: Routes.modes(request) ++ [:efficient]

  defp profile(_, _, _, :fit, _), do: {:ok, nil}
  defp profile(_, _, %{goal: %{weights: weights}}, _, _) when map_size(weights) == 0, do: {:ok, nil}

  defp profile(ws, tree, request, _, set) do
    with {:ok, gear} <- Gear.fetch(ws.revision) do
      {:ok, Branches.prepare(tree, request, Priorities.prepare(tree, gear, request, set))}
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
      {:ok, gear} = Gear.fetch(ws.revision)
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
    expand = &expand(ws, at, tree, request, &1, routes, recheck)
    initial = Priorities.for_routes(profile, routes)
    {ordinary, deeper, failures} = fitted_search(profile, initial, expand)

    choices =
      case request.goal.kind do
        :route -> recommend(profile, routes, ordinary)
        :tree -> proposals(profile, request, ordinary, deeper)
      end

    if choices == [] and failures == [] do
      fitted = fitted_priorities(profile, initial, ordinary ++ deeper)

      case Rules.warnings(Map.take(fitted.blocked, profile.keys)) do
        [] -> {[], []}
        warnings -> {[], [{:complete, {:blocked_goals, warnings}}]}
      end
    else
      verify = &check(ws, at, tree, &1, request)

      ranked =
        for route <- choices do
          %{route | insights: Detours.insights(tree, request, profile, route, verify)}
        end

      {ranked, failures}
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
        {ordinary, deeper, failures} = Completion.search(tree, request, search, routes, recheck)
        fit = &fit_candidates(tree, request, search, &1, recheck, verify)
        {fit.(ordinary), fit.(deeper), failures}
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
        request.comparison or map_size(request.goal.pins) > 0 or
          Enum.any?(Priorities.totals(profile, route), fn {_, value} -> value > 0 end)
      end)
      |> rank(profile)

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
  defp recommend(profile, routes, additional) do
    cap = Detours.ceiling(routes)

    # Fitting travel to equipment can turn a detour into the exact same
    # allocation as a direct path. Keep the original label in that case.
    ranked =
      (routes ++ additional)
      |> Enum.filter(&(&1.budget.passive <= cap))
      |> Enum.uniq_by(& &1.tree)
      |> rank(profile)

    weighted = Enum.filter(ranked, &(&1.mode == :weighted))
    Enum.uniq([hd(ranked)] ++ alternatives(profile, weighted) ++ routes)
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
    proposal = struct!(__MODULE__, Map.merge(route, %{source: source(ws), at: at, level: request.goal.level}))
    projected = project(ws.plan, proposal, :copy)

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
    plan = project(ws.plan, route, :copy)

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
    compare(ws, proposal.at, tree, proposal, project(ws.plan, proposal, :copy), equipped)
  end

  defp compare(ws, at, tree, proposal, plan, equipped \\ nil) do
    scenario = %{ws | level: proposal.level || ws.level}
    next = Map.put(equipped || ws, :plan, plan)

    with {:ok, _} <- Plan.validate(tree, plan),
         {:ok, changes} <- differences(scenario, at, %{next | level: scenario.level}),
         {:ok, saved} <- saved_changes(ws, at, next, scenario.level) do
      delta = delta(tree, Explore.snapshot(ws, at), plan)
      {:ok, %{proposal | delta: delta, changes: changes, saved_changes: saved}}
    else
      _ -> {:error, :incompatible}
    end
  end

  defp saved_changes(%{level: level}, _, _, level), do: {:ok, nil}
  defp saved_changes(ws, at, next, _), do: differences(ws, at, %{next | level: ws.level})

  defp differences(before, at, next) do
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

  defp delta(tree, previous, next) do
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
  def insert(plan, proposal, title, index) do
    entries = plan["milestones"] || []
    count = length(entries)

    cond do
      count >= Plan.max_milestones() ->
        {:error, :milestone_limit}

      not is_integer(index) or index < 0 or index > count ->
        {:error, :position}

      true ->
        source = if proposal.at == :current, do: plan, else: Enum.fetch!(entries, proposal.at)
        entry = Map.merge(Map.take(source, ~w(skills gear)), current_tree(proposal.tree))
        entries = List.insert_at(entries, index, Map.put(entry, "title", title))
        {:ok, plan |> Map.put("milestones", entries) |> shift_baseline(index, 1)}
    end
  end

  def restore(plan, %{tree: tree}), do: project(plan, %{tree: tree}, :replace)

  def restore(plan, %{inserted: index, empty: empty}) do
    if empty do
      Map.delete(plan, "milestones")
    else
      plan |> Map.update!("milestones", &List.delete_at(&1, index)) |> shift_baseline(index, -1)
    end
  end

  defp shift_baseline(%{"gear_baseline" => n} = plan, index, offset) when n > index,
    do: %{plan | "gear_baseline" => n + offset}

  defp shift_baseline(plan, _, _), do: plan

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
