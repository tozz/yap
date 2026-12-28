defmodule Yap.Calculations.Interactions.Assassin do
  @moduledoc false

  alias Yap.Calculations.Interactions.{Darkness, Poison, Resources}
  import Yap.Calculations.Interactions.Context

  @eclipse "EclipsePlayer"
  @blades "WhirlingBladesPlayer"
  @blood "BloodstalkerPlayer"
  @grim "GrimBargainPlayer"
  @shadows "IntoTheShadowsPlayer"

  def applies?(ctx) do
    Enum.any?([@eclipse, @blades, "ViperStrikePlayer"], &skill(ctx, &1)) or
      not is_nil(source(ctx, @blood)) or not is_nil(source(ctx, @shadows))
  end

  def kills?(ctx), do: source(ctx, @blood) || (skill(ctx, @eclipse) && kill_glory(ctx, ctx.skills[@eclipse]) > 0)

  def fields(ctx) do
    eclipse =
      if match?(%{reason: nil}, ctx.skills[@eclipse]) and ctx.scenario != :opening do
        cooldown = if stealth(ctx), do: 9, else: 0

        [
          field(:ambush, "Seconds between ambushes while charging (0 for none)", cooldown, 0..30),
          field(:darkness, "Other Darkness gained per second", 0, 0..100)
        ]
      else
        []
      end

    prey =
      if source(ctx, @blood) && ctx.scenario == :packs do
        [Resources.life_field(ctx), field(:prey, "Prey killed within the mark window", 1, 0..30)]
      else
        []
      end

    roll = if skill(ctx, @blades) || skill(ctx, @eclipse), do: Darkness.dagger_roll(ctx)
    (Poison.fields(ctx) ++ eclipse ++ prey ++ [roll]) |> Enum.reject(&is_nil/1)
  end

  def evaluate(ctx, values) do
    rates = Darkness.rates(ctx, values)

    [eclipse(ctx, rates), blades(ctx, rates), Poison.evaluate(ctx, values), blood(ctx, values), shadows(ctx)]
    |> Enum.reject(&is_nil/1)
  end

  defp stealth(ctx) do
    shroud = ctx.skills["ShroudPlayer"]

    cond do
      shroud && is_nil(shroud.reason) && shroud.main["static"]["cooldown"] == 9000 -> "Shroud"
      source(ctx, @blood)["static"]["cooldown"] == 9000 -> "Bloodstalker"
      true -> nil
    end
  end

  defp shadows(ctx) do
    if effect = source(ctx, @shadows) do
      if constant?(effect, "skill_into_the_shadows_triggered_when_hit", 1) and
           constant?(effect, "skill_stealth_grace_period_override_ms", 2000) and effect["static"]["cooldown"] == 8000 do
        result(
          :shadows,
          "Into the Shadows",
          "Enter Stealth when hit · 8 s base cooldown",
          ["A hit can grant a 2 s grace period. No incoming hit or ambush from this trigger is assumed."],
          %{cooldown: 8, grace: 2}
        )
      else
        unavailable(:shadows, "Into the Shadows", "Check the hit trigger on this export.")
      end
    end
  end

  defp eclipse(ctx, rates) do
    if row = ctx.skills[@eclipse] do
      cond do
        row.reason ->
          unavailable(:eclipse, "Eclipse", row.reason)

        ctx.scenario == :opening ->
          result(
            :eclipse,
            "Eclipse",
            "0 of 100 Glory · start with an ordinary attack",
            ["No stored Darkness or recent critical hit. Build Glory before trying to activate Eclipse."],
            %{uses: 0, glory: 0, uptime: 0}
          )

        true ->
          case Darkness.eclipse(ctx, rates) do
            %{} = projection -> charge(ctx, projection, rates)
            {:error, reason} -> unavailable(:eclipse, "Eclipse", reason)
            nil -> unavailable(:eclipse, "Eclipse", "The pinned skill data cannot establish the drain or cost.")
          end
      end
    end
  end

  defp charge(ctx, p, rates) do
    summary =
      cond do
        p.first -> "Ready at #{number(p.first / 10)} s · active for #{number(p.uptime / 10)} of 30 s"
        p.glory >= 100 -> "Glory is full but there is no Darkness to sustain Eclipse."
        true -> "#{number(p.glory)} of 100 Glory after 30 s · no Eclipse"
      end

    result(
      :eclipse,
      "Eclipse",
      summary,
      [
        "Start empty. Store up to #{rates.max} Darkness. #{number(rates.steady)} per second from passives. " <>
          bargain(ctx, rates),
        if(rates.implicit > 0,
          do: "Includes +#{rates.implicit} maximum Darkness from dagger implicits. Adjust the roll in assumptions."
        ),
        if(rates.per_kill > 0, do: "Kills add #{number(rates.per_kill)} Glory per second before modifiers."),
        if(rates.interval > 0 && rates.shroud,
          do:
            "Conceal adds #{rates.conceal} Darkness only when Shroud is ready. It starts with #{rates.shroud.stored} uses and recovers one every #{number(rates.shroud.seconds)} s. Kill resets are excluded."
        ),
        if(rates.interval > 0, do: "Each scheduled ambush spends the pool outside Eclipse. #{ambush_note(ctx, rates)}"),
        if(p.optimistic && p.optimistic != p.first,
          do:
            "Only stored gains count here. If overflow also charges Glory, the first cast could be ready at #{number(p.optimistic / 10)} s."
        ),
        if(is_nil(p.first) and is_nil(p.optimistic),
          do: "Increase Darkness generation or spend the pool more often to make room for new gains."
        ),
        "At 100 Glory, allow #{Resources.describe(p)} per cast before conditional costs. A full pool would last about #{number(p.from_full / 10)} s. After 3 s, drain starts at #{number(p.drain)}/s and rises by that amount each second. Gains fall by 80% and Glory stops charging until Eclipse ends.",
        "Timing assumes payment and excludes cast time and interruptions."
      ],
      Map.merge(p, %{maximum: rates.max, steady: rates.steady, conditional: rates.recent})
    )
  end

  defp bargain(ctx, rates) do
    cond do
      is_nil(skill(ctx, @grim)) and (has?(ctx, :no_spirit) or has?(ctx, :no_critical_hits)) -> ""
      is_nil(skill(ctx, @grim)) -> "Grim Bargain could add a second source after a critical hit."
      not reserved?(ctx, @grim) -> "Check Grim Bargain’s level and reservation."
      has?(ctx, :no_critical_hits) -> "Critical hits are disabled, so Grim Bargain cannot regenerate Darkness."
      rates.recent == 0 -> "Check Grim Bargain’s level and reservation."
      rates.critical == 0 -> "No critical hits to sustain Grim Bargain."
      true -> "Grim Bargain adds 3/s for 4 s from each critical hit, starting on the first hit."
    end
  end

  defp ambush_note(ctx, rates) do
    cond do
      rates.interval >= 90 && stealth(ctx) -> "#{stealth(ctx)} has a 9 s base cooldown."
      rates.interval >= 80 && source(ctx, @shadows) -> "Into the Shadows requires a hit before each ambush."
      true -> "This requires a separate source of Stealth or a cooldown reset."
    end
  end

  defp blades(ctx, rates) do
    if row = ctx.skills[@blades] do
      cond do
        row.reason ->
          unavailable(:blades, "Whirling Blades", row.reason)

        has?(ctx, :no_projectile_attacks) ->
          unavailable(:blades, "Whirling Blades", "Projectile attacks are disabled.")

        not constant?(row.main, "base_number_of_projectiles", 20) or
          not constant?(row.main, "num_additional_projectiles_per_darkness_consumed", 1) or
            not constant?(row.main, "active_skill_projectile_count_+%_final_while_dual_wielding", 35) ->
          unavailable(:blades, "Whirling Blades", "Check projectile scaling for this version.")

        true ->
          knives(ctx, rates)
      end
    end
  end

  defp knives(ctx, rates) do
    multiplier = if ctx.report.poison.dual_daggers, do: 135, else: 100
    base = div(20 * multiplier, 100)
    consumed = div(rates.max * rates.effect, 100)
    full = div((20 + consumed) * multiplier, 100)
    method = stealth(ctx)

    result(
      :blades,
      "Whirling Blades",
      "#{base} knives from empty · up to #{full} on a full ambush",
      [
        if(method, do: "Use #{method} to enter Stealth."),
        if(rates.conceal > 0,
          do: "Entering Stealth through Shroud adds #{rates.conceal} Darkness from Conceal before the attack."
        ),
        if(is_nil(method) and is_nil(skill(ctx, @eclipse)) and is_nil(source(ctx, @shadows)),
          do: "Find a way to enter Stealth, such as Shroud."
        ),
        if(rates.implicit > 0, do: "Includes +#{rates.implicit} maximum Darkness from dagger implicits."),
        "Spending #{rates.max} Darkness counts as #{consumed} and grants #{consumed * 2}% more ambush damage. Eclipse counts as spending the maximum while active.",
        "Base volley and dual wielding only. The number of knives that connect with one enemy is unknown."
      ],
      %{base: base, full: full, darkness: consumed, maximum: rates.max, dual: multiplier == 135}
    )
  end

  defp blood(ctx, values) do
    if effect = source(ctx, @blood) do
      if constant?(effect, "bloodstalker_%_maximum_life_recovered_on_marked_kill", 15) and
           effect["static"]["cooldown"] == 9000 and
           constant?(effect, "base_skill_effect_duration", 8000) and
           constant?(effect, "skill_reset_a_cooldown_charge_only_from_empty_on_kill_with_any_skill", 1) and
           is_integer(mana(effect, ctx.rank)) do
        count = min(Map.get(values, :kills, 0) * 30, Map.get(values, :prey, 0))
        recovery = div(Resources.life(ctx, values) * 15, 100)
        cost = Resources.cost(ctx, %{links: []}, mana(effect, ctx.rank))

        summary =
          case count do
            0 -> "No Prey kills · no Life recovered"
            1 -> "One Prey kill · up to #{recovery} Life recovered"
            n -> "#{n} Prey kills · up to #{recovery * count} Life recovered"
          end

        result(
          :bloodstalker,
          "Bloodstalker",
          summary,
          [
            "Each marked kill can restore 15% of maximum Life before overhealing. Ordinary kills alone do not count.",
            "Allow #{Resources.describe(cost)} per mark at rank #{ctx.rank}. The base mark lasts 8 s.",
            "A kill outside Stealth can reset an empty cooldown. More than four marks in 30 s needs resets or faster recovery."
          ],
          %{prey: count, recovery: recovery * count}
        )
      end
    end
  end
end
