defmodule Yap.Calculations.Interactions.Poison do
  @moduledoc false

  alias Yap.Calculations.Viper
  alias Yap.Calculations.Interactions.Timing
  alias Yap.Calculations.Synergies.Hit
  import Yap.Calculations.Interactions.Context

  @skill "ViperStrikePlayer"

  def fields(ctx) do
    if match?(%{reason: nil}, ctx.skills[@skill]) and ctx.scenario != :opening do
      [field(:stabs, "Stabs attempted on one target per second", 2, 0..20)]
    else
      []
    end
  end

  def evaluate(ctx, values) do
    row = ctx.skills[@skill]

    cond do
      is_nil(row) ->
        nil

      row.reason ->
        unavailable(:poison, "Viper Strike", row.reason)

      row.checked.no_chaos or ctx.report.poison.status != :available ->
        unavailable(:poison, "Viper Strike", "Check restrictions on poison and chaos damage.")

      not constant?(row.main, "global_poison_on_hit", 1) or ctx.report.poison.uncertain_dual ->
        unavailable(:poison, "Viper Strike", "Check the stab and both equipped daggers.")

      has?(ctx, :necrotic_weapon) ->
        unavailable(:poison, "Viper Strike", "Check the weapon’s Necrotic Poison conversion separately.")

      ctx.report.poison.dual_daggers and
          not constant?(row.main, "display_skill_hits_with_both_weapons_when_dual_wielding", 1) ->
        unavailable(:poison, "Viper Strike", "Check how the two daggers hit on this export.")

      true ->
        hands = Hit.poison_hands(ctx.input, ctx.report, row.checked, ctx.totals)

        if Enum.any?(hands, &(&1 != :ineligible)) do
          timing(ctx, row, hands, values)
        else
          unavailable(
            :poison,
            "Viper Strike",
            "The measured hit has no eligible poison damage. Check for additional physical or chaos damage."
          )
        end
    end
  end

  defp timing(ctx, row, hands, values) do
    dual =
      if ctx.report.poison.dual_daggers,
        do: value(row.main, "number_of_additional_poison_stacks_while_dual_wielding"),
        else: 0

    if is_integer(dual) do
      stats = ctx.totals
      extra = Enum.sum_by(row.checked.supports, &Map.get(&1, :extra, 0))
      duration = Viper.duration(row.checked.supports, stats)
      %{limit: limit} = Viper.capacity(stats, extra, dual)
      lethal = has?(ctx, :lethal)
      usable = Enum.count(hands, &(&1 != :ineligible))
      cooldown = Timing.recharge(ctx, row)
      attempts = if ctx.scenario == :opening, do: [0], else: Timing.attempts(values.stabs, [cooldown])

      if duration > 0 and limit > 0 do
        stats = applications(attempts, usable, duration, limit, lethal, ctx.scenario)
        chance = if lethal, do: Map.get(ctx.totals, :reapply, 0), else: 0
        expected = stats.expiries * chance / 100
        time = if ctx.scenario == :opening, do: "on the first stab", else: "at once"
        rank = ctx.viper_rank || row.rank

        empowered =
          value(
            row.main,
            "viper_strike_on_first_hit_from_stealth_empower_the_next_X_melee_attacks_to_trigger_poison_nova",
            rank
          )

        result(
          :poison,
          "Viper Strike",
          "#{stacks(stats.peak, limit)} #{time} · #{number(duration)} s#{if :unknown in hands, do: " if eligible"}",
          [
            if(length(hands) == 2,
              do: "The daggers hit separately. The example counts #{usable} eligible hits per stab."
            ),
            cooldown_line(cooldown, length(attempts)),
            if(lethal,
              do:
                "#{stats.blocked} hits cannot add another ordinary poison before expiry. #{stats.expiries} expiries at #{chance}% give #{number(expected)} expected Necrotic applications. Each lasts 16 s outside the ordinary limit."
            ),
            if(not lethal and stats.peak < limit and ctx.scenario != :opening,
              do: "Stabs are too far apart to fill the limit before the oldest poison expires."
            ),
            if(is_integer(empowered),
              do:
                "A first hit from Stealth empowers the next #{empowered} melee attacks at rank #{rank}. Burst hits and other poison sources are excluded."
            ),
            eligibility(ctx, hands),
            if(row.checked.other_supports > 0, do: "Other support effects may change which hits deal damage."),
            "Assumes one enemy survives the window and every counted stab has eligible damage. No poison consumption."
          ],
          Map.merge(stats, %{duration: duration, limit: limit, expected: expected, lethal: lethal, empowered: empowered})
        )
      else
        unavailable(:poison, "Viper Strike", "The poison has no remaining duration or capacity.")
      end
    else
      unavailable(:poison, "Viper Strike", "Dual-wield scaling needs checking.")
    end
  end

  # Expire old poisons before each hit.
  defp applications(times, hands, duration, limit, lethal, scenario) do
    initial = %{peak: 0, blocked: 0, expiries: 0}

    {stats, _} =
      Enum.reduce(times, {initial, []}, fn t, {stats, active} ->
        active = Enum.drop_while(active, &(&1 <= t + 1.0e-8))

        if lethal and active != [] do
          {%{stats | blocked: stats.blocked + hands}, active}
        else
          applied = min(limit, hands)
          expires = t + duration
          active = Enum.take(active ++ List.duplicate(expires, applied), -limit)
          expiry = if lethal and scenario != :opening and expires <= 30 + 1.0e-8, do: 1, else: 0

          stats = %{
            stats
            | peak: max(stats.peak, length(active)),
              expiries: stats.expiries + expiry,
              blocked: stats.blocked + if(lethal, do: hands - applied, else: 0)
          }

          {stats, active}
        end
      end)

    Map.merge(stats, %{stabs: length(times), hands: hands})
  end

  defp stacks(1, 1), do: "1 ordinary poison"
  defp stacks(0, 1), do: "0 of 1 ordinary poison"
  defp stacks(peak, limit), do: "#{peak} of #{limit} ordinary poisons"

  defp cooldown_line(nil, _), do: nil

  defp cooldown_line(cd, count) do
    "#{cd.support} limits the schedule to #{count} stabs. Start with #{cd.stored} available and recover one every #{number(cd.seconds)} s."
  end

  defp eligibility(ctx, hands) do
    cond do
      :unknown in hands ->
        "Conditional on the missing weapon ranges or item requirements. Check each dagger for eligible damage."

      has?(ctx, :all_hit_damage) ->
        "Plaguefinger permits all hit damage, including any measured elemental damage."

      true ->
        "Only physical and chaos damage after gains and conversion contribute. The numerical estimate can omit linked gains."
    end
  end
end
