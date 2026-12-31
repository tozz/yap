defmodule Yap.Explore.Comparison do
  @moduledoc """
  Four views of a single snapshot, level and weapon set. Both replans use
  the same route engine, player preferences and point limits. A provider
  must actually work in the chosen slot to receive credit for the outcome.
  """

  alias Yap.{Calculations, Explore, Trees}
  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Difference, Mechanics, Objective, Target, Viper}
  alias Yap.Calculations.Mechanics.{Plans, Sources}
  alias Yap.Explore.{Availability, CombatGoal, CombatSearch, Discovery, Routing, Trial}

  def run(ws, at, set, outcome, role, selections) do
    Routing.exclusive(fn ->
      with {:ok, data, context} <- Discovery.resolve(ws, at, set, outcome, selections),
           false <- data.conflict,
           :ok <- validate_choices(data.items, selections),
           %{} = item <- Enum.find(data.items, &(&1.role == role)) do
        goal = comparison_goal(data.objective, context.tree, ws.level)
        fit = map_size(goal.pins) == 0 and goal.kind == :route

        ctx = %{
          ws: ws,
          class: context.input.class,
          at: at,
          state: Trial.remove_excluded(context.state, ws.availability.excluded),
          tree: context.tree,
          set: set,
          outcome: data.current.outcome,
          blockers: Plans.blockers(context.input),
          goal: goal,
          purpose: if(fit, do: :fit, else: :equipment),
          catalogue: context.catalogue,
          gear: context.input.gear,
          picker: context.picker
        }

        compare(ctx, item, data.items)
      else
        true ->
          {:error, :saved_goals}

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
          {:error, :invalid}
      end
    end)
  end

  # Resolve the allowance before using a simpler search for an unweighted
  # tree. Connect pins preserves a hidden Complete tree cap for later.
  defp comparison_goal(objective, tree, level) do
    goal = Objective.with_defaults(objective, tree, level)
    points = Objective.allowance(tree, goal)["ascendancy"]
    kind = if Objective.ready(goal) == {:error, :no_goals}, do: :route, else: goal.kind
    %{goal | kind: kind, ascendancy_points: points}
  end

  defp validate_choices(items, selections) do
    resolved = Map.new(items, &{&1.role, &1.selected.value})
    if Map.take(resolved, Map.keys(selections)) == selections, do: :ok, else: :error
  end

  @doc "Compare two replans directly. Keep each weapon set independent."
  def between(without, equipped) do
    for {set, previous} <- Enum.sort(without.sets), current = equipped.sets[set] do
      Difference.between(previous.report, current.report)
    end
  end

  @doc "Check what will really be equipped after copying or replacing at the saved level."
  def confirm(ws, proposal, action) do
    trial = proposal.trial
    plan = Routing.project(ws, proposal, action)

    preview =
      case action do
        :replace -> ws
        :copy -> Trial.saved(ws, trial)
      end

    with {:ok, tree} <- Trees.fetch(plan["revision"]),
         {:ok, route} <- recheck(tree, ws, proposal, action, preview),
         {:ok, applied} <- after_save(tree, %{preview | plan: plan}, trial.outcome) do
      {:ok, %{route | trial: %{trial | applied: applied}}}
    end
  end

  # A hypothetical shared item can cover the loss of a source on another
  # set in the preview. Neither a Gear target nor a tree change equips it.
  defp after_save(tree, saved, outcome) do
    Enum.reduce_while(Explore.sets(saved, :current), {:ok, %{}}, fn set, {:ok, results} ->
      case Calculations.prepare_saved(saved, :current, set) do
        {:ok, input} ->
          verdict = Mechanics.evaluate(outcome, Sources.load(tree, input), input, Calculations.evaluate(input))
          result = Map.take(verdict, [:outcome, :status, :names, :blockers])
          {:cont, {:ok, Map.put(results, set, result)}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp recheck(_, ws, proposal, :replace, _), do: Routing.replacement(ws, proposal)
  defp recheck(tree, ws, proposal, :copy, preview), do: Routing.trial(ws, preview, tree, proposal)

  defp compare(ctx, item, items) do
    with_item = Trial.with_item(item)
    without = Trial.without_item(ctx.ws, ctx.state, ctx.set, item)

    # In addition to the controlled comparison, try a spare source the
    # player already owns. Never put a hypothetical alternative in this arm.
    alternatives =
      for other <- items,
          other.key != item.key and not other.selected.equipped,
          other.selected.instance,
          other.trial.requirements.level <= ctx.goal.level,
          do: Trial.alternative(without, other)

    with {:ok, current} <- fixed(ctx, Trial.current()),
         ctx = Map.put(ctx, :baseline, current.sets),
         {:ok, direct} <- fixed(ctx, %{with_item | scenario: :direct}) do
      other_trials = [without | alternatives]
      equipped = replan(ctx, [with_item])
      unequipped = replan(ctx, other_trials)

      rows = %{
        current: %{options: [current], error: nil},
        direct: %{options: [direct], error: nil},
        with_item: reconsider(ctx, equipped, unequipped, [with_item]),
        without_item: reconsider(ctx, unequipped, equipped, other_trials)
      }

      {:ok, %{rows: rows, goal: ctx.goal, purpose: ctx.purpose, item: with_item.equip, outcome: ctx.outcome}}
    end
  end

  defp fixed(ctx, trial) do
    limits = Objective.allowance(ctx.tree, %{ctx.goal | kind: :tree})
    budget = Allocation.budget(%{ctx.tree | limits: limits}, ctx.state["allocated"])
    sets = Map.new(ctx.state["sets"] || %{}, fn {set, branch} -> {set, Allocation.set_cost(ctx.tree, branch)} end)

    route = %Routing{
      source: Routing.source(ctx.ws),
      at: ctx.at,
      mode: trial.scenario,
      tree: Routing.current_tree(ctx.state),
      level: ctx.goal.level,
      target: Target.selection(ctx.goal.primary, ctx.set),
      budget: budget,
      sets: sets,
      travel_changes: %{}
    }

    evaluate(ctx, Trial.preview(ctx.ws, trial), trial, route)
  end

  defp replan(ctx, [first | _] = trials) do
    constraints = Plans.constraints(ctx, first.scenario)

    results =
      for trial <- trials,
          equipped = Trial.preview(ctx.ws, trial),
          goal <- constraints do
        outcome =
          with :ok <- Availability.fixed(equipped, ctx.set) do
            scenario = if goal.primary == :combat, do: {:reference, ctx.ws}, else: :general
            Routing.search(equipped, ctx.at, goal, ctx.purpose, ctx.set, scenario)
          end

        case outcome do
          {:ok, %{routes: routes}} -> {:ok, trial, routes}
          error -> error
        end
      end

    choices =
      for {:ok, trial, routes} <- results,
          route <- routes,
          do: {trial, route}

    options =
      choices
      |> Enum.uniq_by(fn {trial, route} -> {trial, route.tree} end)
      |> Enum.flat_map(fn {trial, route} ->
        case evaluate(ctx, Trial.preview(ctx.ws, trial), trial, route) do
          {:ok, result} -> [result]
          _ -> []
        end
      end)
      |> shortlist()

    error =
      case {options, results} do
        {[], []} -> :set_node
        {[], [{:error, reason} | _]} -> reason
        {[], _} -> :incompatible
        _ -> nil
      end

    %{options: options, error: error}
  end

  # Separate bounded searches can overlook each other's best path. Test
  # each finalist once with the opposite equipment, keeping its receiving
  # side's own trial and only the passive choices from the other tree.
  defp reconsider(%{goal: %{kind: :tree, primary: key}} = ctx, row, %{options: [other | _]}, trials)
       when key != :weighted do
    current = List.first(row.options)
    tree = other.route.tree

    with true <- is_nil(current) or current.route.tree != tree,
         %Trial{} = trial <- selected_trial(current, trials),
         equipped = Trial.preview(ctx.ws, trial),
         :ok <- Availability.fixed(equipped, ctx.set),
         {:ok, route} <- Routing.refit_comparison(equipped, ctx.at, ctx.tree, ctx.goal, ctx.set, tree["allocated"]),
         {:ok, candidate} <- evaluate(ctx, equipped, trial, route),
         [_ | _] = options <- shortlist(row.options ++ [candidate]) do
      %{options: options, error: nil}
    else
      _ -> row
    end
  end

  defp reconsider(_, row, _, _), do: row

  defp selected_trial(nil, [first | _]), do: first
  defp selected_trial(current, trials), do: Enum.find(trials, &(&1.equip == current.route.trial.equip))

  defp shortlist(options) do
    options
    |> Enum.filter(&eligible?/1)
    |> Enum.sort_by(&rank/1)
    |> Enum.reject(&(&1.route.trial.scenario == :without_item and &1.source not in [:none, :active]))
    |> Enum.uniq_by(&{&1.route.trial.equip, &1.verdict.active, &1.kinship})
    |> Enum.take(4)
  end

  # Only replans are shortlisted. Keep direct swaps visible even when
  # they cannot meet the player's constraints.
  defp eligible?(%{route: %{target: {:combat, _}} = route}) do
    case Target.result(route) do
      %{before: original, after: measured} -> CombatGoal.eligible?(original, measured)
      nil -> false
    end
  end

  defp eligible?(_), do: true

  defp rank(%{route: %{target: {:combat, _}} = route} = option) do
    {not option.works?, CombatSearch.order(route, option.goal)}
  end

  defp rank(option) do
    route = option.route
    totals = route.delta.totals

    # Keep an over-budget Extend alternative when only it can enable
    # the mechanic or keep an item usable. Otherwise follow Connect pins.
    {not option.works?, option.issues, route.insights[:over_detour?] == true, -Target.score(route),
     -(route.insights[:score] || 0), route.budget.passive, route.budget.ascendancy, totals.refunded, totals.changed,
     totals.added}
  end

  defp evaluate(ctx, equipped, trial, route) do
    with {:ok, route} <- Routing.trial(ctx.ws, equipped, ctx.tree, route) do
      plan = Routing.project(equipped, route, :copy)
      proposed = %{equipped | plan: plan, level: route.level}

      sets =
        for set <- Explore.sets(proposed, :current), into: %{} do
          {:ok, input} = Calculations.prepare_saved(proposed, :current, set)
          report = Calculations.evaluate(input)

          catalogue =
            if input.ascendancy == ctx.state["ascendancy"] do
              ctx.catalogue
            else
              Sources.load(ctx.tree, input)
            end

          verdict = Mechanics.evaluate(ctx.outcome, catalogue, input, report)
          kinship = catalogue.passives[:kinship]

          {set,
           %{
             verdict: verdict,
             companions: Mechanics.companion_limit(report),
             possible_companions: Mechanics.companion_limit(report, :possible),
             report: report,
             poison: poison(ctx, report, input.equipment.items),
             source: source_status(trial.equip, verdict, report),
             kinship: not is_nil(kinship) and Map.has_key?(input.passives, kinship.key)
           }}
        end

      case sets[ctx.set] do
        nil ->
          {:error, :set_node}

        selected ->
          trial = Trial.check_guide(trial, ctx, selected.report)
          summaries = Map.new(sets, fn {set, data} -> {set, %{data | report: Difference.snapshot(data.report)}} end)
          rules = Availability.check(equipped, equipped.slots, ctx.set, selected.report)
          {:ok, summarize(ctx, route, trial, summaries, selected, rules)}
      end
    end
  end

  defp source_status(nil, _, _), do: :none

  defp source_status(%{slot: slot, role: role}, verdict, report) do
    cond do
      Map.has_key?(report.blocked, slot) -> :blocked
      not Map.has_key?(report.coverage.items, slot) -> :none
      slot == "main" <> report.set and not is_nil(report.hand_conflict) -> :incompatible
      report.coverage.items[slot][:transformed] -> :transformed
      report.coverage.items[slot][:unknown_requirements] -> :provisional
      role in verdict.active -> :active
      true -> :absent
    end
  end

  defp summarize(ctx, route, trial, sets, selected, rules) do
    budget = route.budget

    over =
      budget.passive > budget.limit or budget.ascendancy > budget.ascendancy_limit or
        Enum.any?(route.sets, fn {_, points} -> points > budget.set_limit end)

    works = rules == :ok and Mechanics.permits?(selected.verdict) and selected.source in [:none, :active] and not over
    drop_only = ctx.ws.availability.mode == :ssf and match?(%{instance: nil}, trial.equip)
    save = works and not drop_only and trial.scenario != :current
    replace = save and trial.scenario in [:with_item, :without_item] and route.tree != Routing.current_tree(ctx.ws.plan)

    trial = %{
      trial
      | set: ctx.set,
        outcome: ctx.outcome,
        copy?: save,
        replace?: replace
    }

    route = %{route | trial: trial}
    copy_check = if save, do: Availability.validate(ctx.ws, route, :copy), else: :ok

    trial = %{
      trial
      | copy?: save and copy_check == :ok,
        replace?: replace and Availability.validate(ctx.ws, route, :replace) == :ok
    }

    Map.merge(Map.drop(selected, [:report, :companions, :possible_companions]), %{
      route: %{route | trial: trial},
      goal: ctx.goal,
      sets: sets,
      availability: if(copy_check == :ok, do: rules, else: copy_check),
      drop_only: drop_only,
      losses: losses(ctx[:baseline] || sets, sets),
      over?: over,
      issues: Routing.issues(route),
      works?: works
    })
  end

  # Discover can measure the swap even when the player prefers weighted
  # goals. Keep the saved goal and the search ordering intact.
  defp poison(%{outcome: :all_hits, goal: goal, set: set}, %{set: set} = report, items) do
    key = if goal.primary == :viper_limit, do: :viper_limit, else: :viper_opening

    case Target.measure(report, key) do
      %{all_damage: true, elements: [_ | _]} = result ->
        Map.put(result, :sources, Viper.element_sources(report, items))

      result ->
        result
    end
  end

  defp poison(_, _, _), do: nil

  # A shared passive can disappear from a different set even when that
  # set's weapons and skill assignments did not change.
  defp losses(previous, sets) do
    for {set, before} <- Enum.sort(previous),
        after_set = sets[set],
        loss <- lost_permissions(before, after_set),
        do: {set, loss}
  end

  defp lost_permissions(%{companions: :distinct}, %{companions: cap, possible_companions: :distinct})
       when cap != :distinct,
       do: [:uncertain_third]

  defp lost_permissions(%{companions: cap}, %{companions: nil, possible_companions: possible})
       when not is_nil(cap) and not is_nil(possible),
       do: [:uncertain_second]

  defp lost_permissions(%{companions: :distinct}, %{companions: :two}), do: [:third]
  defp lost_permissions(%{companions: cap}, %{companions: nil}) when not is_nil(cap), do: [:second]

  defp lost_permissions(before, current) do
    cond do
      not Mechanics.permits?(before.verdict) or Mechanics.permits?(current.verdict) -> []
      current.verdict.status == :provisional -> [:uncertain_goal]
      true -> [:goal]
    end
  end
end
