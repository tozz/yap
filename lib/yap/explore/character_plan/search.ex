defmodule Yap.Explore.CharacterPlan.Search do
  @moduledoc """
  First find playable directions. Then challenge each verified tree in
  turn. A direction competes only with its previous best, never with
  another skill or weapon using different weights.
  """
  alias Yap.Calculations.Completion
  alias Yap.Explore.CharacterPlan.{Candidates, Directions, PassiveReview, Style, Swaps}
  alias Yap.Explore.Routing

  # A whole-cluster replacement can pay off many passes after the first
  # local maximum. Retire each direction independently once it stalls.
  @without_gain 240

  # The worker's remaining time is available to challenge the best
  # connected trees, even when many combinations are feasible.
  @survey_ms :timer.minutes(3)

  defstruct stage: :preparing,
            candidates: 0,
            compared: 0,
            fitted: 0,
            attempts: 0,
            checked: 0,
            improved: 0,
            failures: 0,
            changes: %{},
            exchanges: %{}

  def run(ctx, rounds, publish, steps) do
    {progress, results, lookup} = compare(ctx, steps[:generate], publish, rounds)

    fallback =
      case alternative(ctx.draft, results.choices) do
        nil ->
          nil

        key ->
          # Show the drop-only tree immediately. Complete the alternative
          # check before offering to end the search with this direction.
          publish.(%{progress | stage: :alternative}, results)
          steps[:fallback].(key)
      end

    results = %{results | fallback: fallback}
    publish.(progress, results)

    if rounds != 0 and results.choices != [] do
      improve(results, progress, rounds, steps[:refine], publish, lookup)
    else
      results
    end
  end

  defp alternative(%{mechanic: key}, choices) when key in [:three, :all_hits] do
    if Enum.all?(choices, & &1.optional) do
      if key == :three, do: :two, else: :stack
    end
  end

  defp alternative(_, _), do: nil

  defp compare(%{draft: draft} = ctx, generate, publish, rounds) do
    directions = Directions.candidates(ctx)
    progress = %__MODULE__{stage: :comparing, candidates: length(directions)}
    initial = %{choices: [], issues: [], fallback: nil}
    publish.(progress, initial)

    automatic = Directions.automatic?(draft)

    # A drop-only result for an explicit goal must reach the
    # non-finishable alternative stage before it can be accepted.
    checkpoint = fn progress, result ->
      if result.choices == [] or is_nil(alternative(draft, result.choices)) do
        publish.(progress, result)
      end
    end

    cond do
      directions == [] and draft.style != nil ->
        issue = %{title: Style.summary(draft), reason: :style_conflict}
        {progress, %{initial | issues: [issue]}, nil}

      automatic or Enum.any?(directions, &(&1[:partners] || &1[:armament])) ->
        # A focused plan can have thousands of combinations of inferred
        # actions. Survey them within the same budget as an open search.
        family = if automatic, do: &Candidates.family/1, else: &Candidates.focused_family/1
        {pool, lookup} = Candidates.pool(ctx, directions, family)
        limit = if automatic, do: Candidates.families(), else: length(pool)
        state = %{progress: progress, result: initial, fits: %{}, tried: MapSet.new(), lookup: lookup, limit: limit}
        survey(pool, state, generate, checkpoint, rounds, draft.skills)

      true ->
        lookup = if match?([_, _ | _], directions), do: elem(Candidates.pool(ctx, directions, &Candidates.family/1), 1)

        Enum.reduce(directions, {progress, initial, lookup}, fn dir, {progress, result, lookup} ->
          result = record(result, dir, generate.(dir), false)
          result = %{result | choices: Candidates.replay_order(result.choices, lookup)}
          progress = %{progress | compared: progress.compared + 1, fitted: length(result.choices)}

          checkpoint.(progress, result)

          {progress, result, lookup}
        end)
    end
  end

  # Walk across distinct leads, then check alternative providers on
  # viable leads. The background job continues across the entire pool
  # in rounds so one attack with many items cannot consume the search.
  defp survey(pool, state, generate, publish, rounds, skills) do
    deadline = System.monotonic_time(:millisecond) + @survey_ms

    waves =
      pool
      |> Enum.flat_map(fn family -> family |> Enum.sort_by(& &1.drop) |> Enum.with_index() end)
      |> Enum.sort_by(fn {entry, i} -> {entry.interest, i} end)
      |> Enum.map(&elem(&1, 0))

    visit = fn entry, state ->
      if MapSet.member?(state.tried, entry.direction) do
        state
      else
        state = check(entry, generate.(entry.direction), state)
        publish.(state.progress, state.result)
        state
      end
    end

    # Fit a playable first page before speculative drops. When looking
    # for alternatives afterwards, compare their actual goal fit.
    first =
      Enum.reduce_while(Enum.sort_by(waves, & &1.drop), state, fn entry, state ->
        cond do
          map_size(state.fits) >= state.limit -> {:halt, state}
          expired?(deadline) -> {:halt, state}
          is_map_key(state.fits, entry.family) -> {:cont, state}
          true -> {:cont, visit.(entry, state)}
        end
      end)

    # In a short foreground comparison keep an alternative for a
    # successful family, even when it means fitting a fifth or sixth tree.
    options =
      waves
      |> Enum.filter(&is_map_key(first.fits, &1.family))
      |> Enum.sort_by(fn entry ->
        [chosen | _] = first.fits[entry.family]
        split = Map.has_key?(entry.direction, :swap) != Map.has_key?(chosen.direction, :swap)
        compare_sets = split and length(skills) >= 2 and entry.direction.skills -- skills == []
        # A drop-only variant of an already playable interaction is
        # especially useful in SSF. Keep its non-drop version in front.
        compare_provider = Map.has_key?(entry.direction, :discovery) or not is_nil(entry.direction.mechanic)
        # If the first choice adds a spell or attack, also try the
        # requested skills on their own before another item on the same
        # combo. The extra skill can be the only source of an effect.
        direct =
          skills != [] and chosen.direction.skills -- skills != [] and entry.direction.skills -- skills == [] and
            entry.items -- chosen.items == []

        {not compare_sets, not compare_provider, not direct, entry.interest}
      end)

    wanted = first.progress.fitted + 2

    compared =
      Enum.reduce_while(options, first, fn entry, state ->
        if state.progress.fitted >= wanted or expired?(deadline) do
          {:halt, state}
        else
          {:cont, visit.(entry, state)}
        end
      end)

    final =
      if rounds == :infinity do
        background(waves, compared, generate, publish, deadline)
      else
        compared
      end

    {final.progress, final.result, final.lookup}
  end

  defp expired?(deadline), do: System.monotonic_time(:millisecond) >= deadline

  # The first results above are serial, with a checkpoint after each fit.
  # Then price independent loadouts in parallel. Keep a scheduler free
  # on a four-core server. Linked tasks follow the search on cancellation.
  # Consume in input order so completion timing cannot change the ranking.
  defp background(waves, state, generate, publish, deadline) do
    pending =
      waves
      |> Enum.reject(&MapSet.member?(state.tried, &1.direction))
      |> Stream.take_while(fn _ -> not expired?(deadline) end)

    pending
    |> Yap.Calculations.survey(fn entry -> {entry, generate.(entry.direction)} end)
    |> Enum.reduce(state, fn outcome, state ->
      state =
        case outcome do
          {:ok, {entry, result}} ->
            check(entry, result, state)

          {:error, _} ->
            p = state.progress
            %{state | progress: %{p | compared: p.compared + 1, failures: p.failures + 1}}
        end

      publish.(state.progress, state.result)
      state
    end)
  end

  defp check(entry, outcome, state) do
    progress = %{state.progress | compared: state.progress.compared + 1}
    state = %{state | tried: MapSet.put(state.tried, entry.direction), progress: progress}

    case outcome do
      {:ok, choice} ->
        verified = Candidates.assess(state.lookup.(choice.direction), choice)

        fits = Map.update(state.fits, verified.family, [verified], &Candidates.retain(&1 ++ [verified]))
        choices = Candidates.best(fits, state.limit)
        issues = Enum.reject(state.result.issues, &speculative?(&1.reason))
        result = %{state.result | choices: choices, issues: issues}
        %{state | fits: fits, result: result, progress: %{progress | fitted: progress.fitted + 1}}

      error ->
        %{state | result: record(state.result, entry.direction, error, true)}
    end
  end

  defp record(result, _, {:ok, choice}, false) do
    choices = Enum.uniq_by(result.choices ++ [choice], & &1.direction)
    %{result | choices: choices}
  end

  defp record(result, dir, {:error, reason}, automatic) do
    if automatic and result.choices != [] and speculative?(reason) do
      result
    else
      issues = result.issues ++ [%{title: dir.title, reason: reason}]

      issues =
        if automatic and Enum.any?(issues, &(not speculative?(&1.reason))) do
          Enum.reject(issues, &(&1.reason in [:equipment, :source, :specialization]))
        else
          issues
        end

      issues = if automatic, do: issues |> Enum.uniq_by(& &1.reason) |> Enum.take(4), else: issues
      %{result | issues: issues}
    end
  end

  # Keep actionable unlocks and explanations of a blocked mechanic.
  # A failed layout variation is useful only if we found no fit.
  defp speculative?(:ritual), do: false
  defp speculative?({:blocked, _}), do: false
  defp speculative?(_), do: true

  defp improve(results, progress, rounds, prepare, publish, lookup) do
    searches =
      for {choice, index} <- Enum.with_index(results.choices),
          {:ok, search, verify} <- [prepare.(choice)],
          do: %{order: index, id: choice.plan["id"], search: search, verify: verify, quiet: 0, round: 0}

    iterate(searches, results, progress, rounds, publish, lookup)
  end

  defp iterate([], results, _, _, _, _), do: results

  defp iterate([%{round: round} | _] = searches, results, progress, limit, publish, lookup) do
    {ready, later} = Enum.split_while(searches, &(&1.round == round))
    stage = Completion.strategy(round)
    if stage != progress.stage, do: publish.(%{progress | stage: stage}, results)

    {next, results, progress} =
      Enum.reduce(ready, {later, results, %{progress | stage: stage}}, fn entry, {next, results, progress} ->
        %{search: search, verify: verify, quiet: quiet} = entry
        index = Enum.find_index(results.choices, &(&1.plan["id"] == entry.id))
        best = Enum.fetch!(results.choices, index)
        trial = Routing.challenge(search, round)
        {updated, results, progress} = accept(trial, best, index, search, verify, results, progress)
        improved = search.best != updated.best

        results =
          if improved do
            %{results | choices: Candidates.replay_order(results.choices, lookup)}
          else
            results
          end

        publish.(progress, results)
        quiet = if improved, do: 0, else: quiet + 1

        at = Completion.next_round(round, trial.attempts)

        next =
          if is_integer(at) and (limit == :infinity or at < limit) and quiet < @without_gain do
            [%{entry | round: at, search: updated, quiet: quiet} | next]
          else
            next
          end

        {next, results, progress}
      end)

    iterate(Enum.sort_by(next, &{&1.round, &1.order}), results, progress, limit, publish, lookup)
  end

  # Payment notes contain the new Life total and price. They are
  # recalculated and checked for affordability on both sets. A changed
  # amount is expected, but a new obligation still needs review.
  defp preserves_warnings?(best, choice) do
    length(choice.payments) <= length(best.payments) and
      Enum.all?(choice.warnings -- choice.payments, &(&1 in best.warnings))
  end

  defp accept(trial, best, index, search, verify, results, progress) do
    progress = %{
      progress
      | attempts: progress.attempts + trial.attempts,
        checked: progress.checked + trial.checked,
        failures: progress.failures + trial.failures
    }

    # The route score is only a shortlist. Re-prove skills, grants,
    # equipment, stat requirements and mechanics before publishing.
    pairs =
      trial.routes
      |> Stream.map(&{&1, verify.(&1)})
      |> Stream.flat_map(fn
        {route, {:ok, choice}} ->
          if Candidates.compatible?(best, choice) and Swaps.preserves?(best, choice) and
               preserves_warnings?(best, choice) do
            [{route, choice}]
          else
            []
          end

        _ ->
          []
      end)

    {improved, search, progress} =
      if search[:combat] do
        {winner, alternative} = PassiveReview.select(search, best, pairs)
        choice = if winner, do: elem(winner, 1), else: best
        id = choice.plan["id"]
        report = PassiveReview.describe(search, choice, alternative, progress.exchanges[id])
        exchanges = if report, do: Map.put(progress.exchanges, id, report), else: progress.exchanges
        {winner, PassiveReview.remember(search, trial), %{progress | exchanges: exchanges}}
      else
        winner =
          Enum.find(pairs, fn {_, choice} -> Yap.Calculations.Fight.preserves?(best.encounter, choice.encounter) end)

        {winner, search, progress}
      end

    case improved do
      {route, choice} ->
        choices = List.replace_at(results.choices, index, choice)
        changes = Map.put(progress.changes, choice.plan["id"], Routing.priority_changes(search, route))

        updated = %{search | best: route}
        updated = if search[:combat], do: PassiveReview.prepare(updated, choice), else: updated

        {updated, %{results | choices: choices}, %{progress | improved: progress.improved + 1, changes: changes}}

      nil ->
        {search, results, progress}
    end
  end
end
