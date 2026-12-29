defmodule Yap.Explore.CharacterPlan.Search do
  @moduledoc """
  First find playable directions. Then challenge each verified tree in
  turn. A direction competes only with its previous best, never with
  another skill or weapon using different weights.
  """
  alias Yap.Calculations.Completion
  alias Yap.Explore.CharacterPlan.{Directions, Style}
  alias Yap.Explore.Routing

  # A whole-cluster replacement can pay off many passes after the first
  # local maximum. Retire each direction independently once it stalls.
  @without_gain 240

  defstruct stage: :preparing,
            compared: 0,
            attempts: 0,
            checked: 0,
            improved: 0,
            failures: 0,
            changes: %{}

  def run(ctx, rounds, publish, steps) do
    {progress, results} = compare(ctx, steps[:generate], publish)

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
      improve(results, progress, rounds, steps[:refine], publish)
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

  defp compare(%{draft: draft} = ctx, generate, publish) do
    automatic = Directions.automatic?(draft)
    initial = {%__MODULE__{stage: :comparing}, %{choices: [], issues: [], fallback: nil}}

    # Limit suggestions only after fitting the required items. The first
    # several seeds may all use a weapon ruled out by the player.
    {progress, result} =
      Directions.candidates(ctx)
      |> Enum.reduce_while(initial, fn dir, {progress, result} ->
        publish.(progress, result)
        result = record(result, dir, generate.(dir), automatic)
        action = if automatic and length(result.choices) == 4, do: :halt, else: :cont
        {action, {%{progress | compared: progress.compared + 1}, result}}
      end)

    if progress.compared == 0 and draft.style != nil do
      issue = %{title: Style.summary(draft), reason: :style_conflict}
      {progress, %{result | issues: [issue]}}
    else
      {progress, result}
    end
  end

  defp record(result, _, {:ok, choice}, automatic) do
    choices = Enum.uniq_by(result.choices ++ [choice], & &1.direction)
    issues = if automatic, do: Enum.reject(result.issues, &(&1.reason == :hands)), else: result.issues
    %{result | choices: choices, issues: issues}
  end

  defp record(result, _, {:error, :hands}, true) when result.choices != [], do: result

  defp record(result, dir, {:error, reason}, automatic) do
    issues = result.issues ++ [%{title: dir.title, reason: reason}]
    issues = if automatic, do: issues |> Enum.uniq_by(& &1.reason) |> Enum.take(4), else: issues
    %{result | issues: issues}
  end

  defp improve(results, progress, rounds, prepare, publish) do
    searches =
      for {choice, index} <- Enum.with_index(results.choices),
          {:ok, search, verify} <- [prepare.(choice)],
          do: %{index: index, search: search, verify: verify, quiet: 0, round: 0}

    iterate(searches, results, progress, rounds, publish)
  end

  defp iterate([], results, _, _, _), do: results

  defp iterate([%{round: round} | _] = searches, results, progress, limit, publish) do
    {ready, later} = Enum.split_while(searches, &(&1.round == round))
    stage = Completion.strategy(round)
    if stage != progress.stage, do: publish.(%{progress | stage: stage}, results)

    {next, results, progress} =
      Enum.reduce(ready, {later, results, %{progress | stage: stage}}, fn entry, {next, results, progress} ->
        %{index: index, search: search, verify: verify, quiet: quiet} = entry
        best = Enum.fetch!(results.choices, index)
        trial = Routing.challenge(search, round)
        {updated, results, progress} = accept(trial, best, index, search, verify, results, progress)
        publish.(progress, results)
        quiet = if search.best == updated.best, do: quiet + 1, else: 0

        at = Completion.next_round(round, trial.attempts)

        next =
          if is_integer(at) and (limit == :infinity or at < limit) and quiet < @without_gain do
            [%{entry | round: at, search: updated, quiet: quiet} | next]
          else
            next
          end

        {next, results, progress}
      end)

    iterate(Enum.sort_by(next, &{&1.round, &1.index}), results, progress, limit, publish)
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
    improved =
      Enum.find_value(trial.routes, fn route ->
        with {:ok, choice} <- verify.(route),
             true <- Enum.all?(choice.warnings, &(&1 in best.warnings)) do
          {route, choice}
        else
          _ -> nil
        end
      end)

    case improved do
      {route, choice} ->
        choices = List.replace_at(results.choices, index, choice)
        changes = Map.put(progress.changes, choice.plan["id"], Routing.priority_changes(search, route))

        {%{search | best: route}, %{results | choices: choices},
         %{progress | improved: progress.improved + 1, changes: changes}}

      nil ->
        {search, results, progress}
    end
  end
end
