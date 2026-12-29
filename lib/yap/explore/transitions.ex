defmodule Yap.Explore.Transitions do
  @moduledoc """
  Check an ordered change without spending points or touching a loadout.
  Re-evaluate the destination with the original equipment, each proposed
  move in isolation and the coordinated change. Only compare like metrics.
  """
  alias Yap.Explore
  alias Yap.Calculations.Loadout
  alias Yap.Explore.{Leveling, Trial, WeaponSets}
  alias Yap.Explore.Transitions.{Checks, Options}

  def run(ws, from, to, set) do
    with true <- Explore.sets(ws, from) != [] and set in Explore.sets(ws, to),
         {:ok, first} <- WeaponSets.prepare(ws, from, %{}),
         {:ok, last} <- destination(first, to),
         {:ok, intent, trials, sampled} <- candidates(first, last, set, from == to) do
      base = Checks.inspect_stage(last, intent, [], first)
      before = opening(first, last, intent, base)
      {best, later} = choose(intent, before, base, trials)
      delta = Leveling.changes(last.tree, ws.plan["class"], first.state, last.state)

      singles =
        if length(best.swaps) > 1 do
          for swap <- best.swaps, single = Enum.find(trials, &(&1.swaps == [swap])), do: single
        else
          []
        end

      result = %{
        from: from,
        to: to,
        set: set,
        focus: intent.focus,
        orbit: intent.orbit,
        before: before,
        target: base,
        after: best,
        later: later,
        singles: singles,
        missing: Enum.reject(best.swaps, & &1.owned),
        change: delta,
        percent: percent(before, best),
        sampled: sampled,
        checked: length(trials),
        sets: differences(before, best),
        checks: spirit_sets(best),
        reviews: tradeoffs(before, base, best, intent)
      }

      {:ok, verify(result, %{})}
    else
      false -> {:error, :invalid}
      {:error, _} = error -> error
    end
  end

  defp destination(%{at: to} = first, to), do: {:ok, first}
  defp destination(first, to), do: WeaponSets.prepare(first.ws, to, %{})

  # A spare bow or space for a third companion can suggest a new
  # direction. Neither can displace an explicit equipment requirement.
  defp candidates(first, last, set, suggest) do
    intent = Options.intent(last, set, suggest)

    with {:ok, groups, sampled} <- Options.list(last, intent),
         {:ok, trials} <- try_all(last, intent, groups, first) do
      if intent.optional and not Enum.any?(trials, &candidate?(&1, intent, first.sets)) do
        candidates(first, last, set, false)
      else
        {:ok, intent, trials, sampled}
      end
    end
  end

  defp candidate?(row, %{optional: false} = intent, _) do
    # A stat change can activate the copy already equipped.
    row.provider or Enum.any?(row.swaps, &(&1.item == intent.provider))
  end

  defp candidate?(row, %{focus: :vortex}, _), do: row.provider and row.active and row.applicable

  defp candidate?(row, intent, original) do
    # Preview a future companion unlock even before its attribute or
    # level requirements are met, but never break a working skill for it.
    row.compatible and Enum.any?(row.swaps, &(&1.item == intent.provider)) and
      Enum.all?(original, fn set ->
        Enum.all?(set.skills, fn skill ->
          not is_nil(skill.reason) or is_map_key(row.sets[set.id].capabilities, "skill:" <> skill.key)
        end)
      end)
  end

  defp opening(%{at: at}, %{at: at}, _, base), do: base

  defp opening(first, _, intent, _) do
    intent = %{intent | essential: Options.essential(first.state)}

    if intent.set in first.ids do
      Checks.inspect_stage(first, intent, [], first)
    else
      # Manifold opens a third set. No starting damage on this set
      # exists and set I must never be shown as its baseline.
      first
      |> Checks.inspect_stage(%{intent | set: "1"}, [], first)
      |> Map.merge(%{active: false, value: nil})
    end
  end

  defp try_all(ctx, intent, groups, first) do
    Enum.reduce_while(groups, {:ok, []}, fn group, {:ok, results} ->
      trial = Enum.reduce(group, Options.vacate(ctx, group).ws, &Trial.swap(&2, &1))

      case WeaponSets.prepare(trial, ctx.at, %{}) do
        {:ok, fitted} ->
          moves = Enum.map(group, &describe(ctx, &1))
          {:cont, {:ok, [Checks.inspect_stage(fitted, intent, moves, first) | results]}}

        _ ->
          {:halt, {:error, :invalid}}
      end
    end)
  end

  # Only the name, label and measurements of a selected item leave the
  # comparison. Never retain all the prepared copies or catalogue rows.
  defp describe(ctx, swap) do
    current = ctx.ws.slots[swap.slot]
    old = ctx.ws.items[current]
    item = ctx.picker.items[swap.item].summary

    %{
      slot: swap.slot,
      from: swap[:from],
      name: item.name,
      item: swap.item,
      icon: item.icon,
      owned: not is_nil(swap.instance),
      label: ctx.labels[swap.instance],
      previous: if(old, do: ctx.picker.items[old["item"]].summary.name),
      previous_label: ctx.labels[current],
      rolls: ctx.ws.items[swap.instance]["rolls"] || %{},
      damage: ctx.ws.items[swap.instance]["damage"] || %{}
    }
  end

  defp choose(intent, before, base, trials) do
    sets = Map.values(before.sets)
    with_provider = Enum.filter(trials, &candidate?(&1, intent, sets))

    candidates =
      cond do
        not base.provider and with_provider != [] and (intent.desired or intent.focus == :companions) ->
          with_provider

        base.active and base.applicable ->
          # Removing a warning about the current item is not evidence
          # that a replacement is stronger.
          [base | Enum.filter(trials, &(is_number(&1.value) and &1.value > (base.value || 0)))]

        true ->
          [base | trials]
      end

    best = preferred(candidates, base)

    # A future pair must not hide an immediate, verified improvement.
    # Keep an explicit build requirement binding even in self-found.
    now =
      if best.blockers == [] and is_number(best.value) and not intent.desired and
           Enum.any?(best.swaps, &(not &1.owned)) do
        for row <- trials,
            row.blockers == [] and is_number(row.value) and row.value > (base.value || 0),
            Enum.all?(row.swaps, & &1.owned),
            tradeoffs(before, base, row, intent) == [],
            do: row
      end

    if now in [nil, []], do: {best, nil}, else: {preferred(now, base), best}
  end

  defp preferred(candidates, base) do
    Enum.min_by(candidates, fn row ->
      # Removing an unverified item leaves its displaced effects unknown.
      # Charge for that review once, whether the item stays or goes.
      reviews = length(row.warnings) + length(base.unverified -- row.unverified)

      {not row.applicable, not row.active, length(row.blockers), reviews, -(row.value || -1), row.vacant,
       Enum.count(row.swaps, &(not &1.owned)), length(row.swaps), Enum.map(row.swaps, &{&1.slot, &1.item, &1.label})}
    end)
  end

  defp differences(before, next) do
    for id <- ~w(1 2 3), before.sets[id] || next.sets[id], into: %{} do
      delta =
        case {before.sets[id], next.sets[id]} do
          {nil, _} -> :new
          {_, nil} -> :closed
          {a, b} -> delta(a, b)
        end

      {id, delta}
    end
  end

  defp delta(a, b) do
    change = Loadout.delta(a, b)
    %{change | lost: capabilities(change.lost, a), gained: capabilities(change.gained, b)}
  end

  defp capabilities(entries, set) do
    if set.capabilities["three"] in entries do
      List.delete(entries, set.capabilities["two"])
    else
      entries
    end
  end

  defp tradeoffs(before, base, next, intent) do
    losses =
      for {id, set} <- Enum.sort(before.sets),
          other = next.sets[id],
          lost = delta(set, other).lost,
          lost != [],
          do: "Set #{roman(id)} loses #{Enum.join(lost, ", ")}."

    life =
      for {id, old} <- Enum.sort(before.estimated_life),
          current = next.estimated_life[id],
          is_number(old) and is_number(current) and current < old do
        if is_number(before.life[id]) and is_number(next.life[id]) do
          "Set #{roman(id)} loses #{round(old - current)} Life."
        else
          "Set #{roman(id)} may lose Life. The estimate is lower, but some equipment values are missing."
        end
      end

    displaced =
      for item <- Enum.uniq(before.unverified ++ base.unverified) -- next.unverified,
          do: "Check the effects of #{item} before replacing it. The comparison cannot account for all of them."

    other_poison =
      for {id, old} <- Enum.sort(before.poison),
          id != intent.set or intent.focus != :viper,
          is_number(old) and old > 0,
          get_in(next.sets, [id, :capabilities, "skill:SkillGemViperStrike"]),
          next.poison[id] == nil or next.poison[id] < old do
        if is_nil(next.poison[id]) do
          "Set #{roman(id)} can no longer be measured for opening poison."
        else
          "Set #{roman(id)} loses opening poison damage."
        end
      end

    unmeasured =
      is_nil(before.value) and is_number(next.value) and
        not is_nil(get_in(before.sets, [intent.set, :capabilities, "skill:SkillGemViperStrike"]))

    checks =
      for {true, text} <- [
            {before.sets["3"] != nil and next.sets["3"] == nil, "The third weapon set will close."},
            {unmeasured, "Check the starting dagger damage and skill links. A gain cannot be confirmed yet."},
            {intent.focus == :viper and is_nil(next.value) and
               is_map_key(next.sets[intent.set].capabilities, "skill:SkillGemViperStrike"),
             "Check the Viper Strike rank, supports and displayed weapon damage before relying on a gain."},
            {is_number(before.value) and is_number(next.value) and next.value < before.value,
             "The opening poison is weaker after this switch."},
            {is_number(base.value) and is_number(next.value) and next.value < base.value,
             "Changing the gear lowers opening poison on the destination tree."}
          ],
          do: text

    Enum.uniq(displaced ++ losses ++ life ++ other_poison ++ checks ++ next.warnings)
  end

  defp percent(%{unverified: [_ | _]}, _), do: nil
  defp percent(_, %{unverified: [_ | _]}), do: nil
  defp percent(%{value: a}, %{value: b}) when is_number(a) and a > 0 and is_number(b), do: (b - a) / a * 100
  defp percent(_, _), do: nil

  defp spirit_sets(next) do
    for {id, set} <- Enum.sort(next.sets), set.cost.base > 0 or set.cost.unknown != [], do: id
  end

  @doc "Use only explicit, post-switch Spirit readings. Never infer total Spirit from equipment bonuses."
  def verify(result, readings) do
    checks =
      for id <- result.checks, into: %{} do
        case readings[id] do
          {total, cost} when total in 0..99999 and cost in 1..99999 ->
            {id, total - cost}

          _ ->
            {id, nil}
        end
      end

    blocked = for {id, n} <- Enum.sort(checks), is_integer(n) and n < 0, do: "Set #{roman(id)} needs #{-n} more Spirit."

    status =
      cond do
        result.after.blockers != [] or blocked != [] or result.missing != [] -> :wait
        result.reviews != [] -> :review
        result.after.swaps == [] and result.from == result.to -> :keep
        Enum.any?(checks, fn {_, n} -> is_nil(n) end) -> :review
        true -> :ready
      end

    Map.merge(result, %{status: status, balances: checks, shortfalls: blocked})
  end

  defp roman(id), do: String.duplicate("I", String.to_integer(id))
end
