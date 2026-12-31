defmodule Yap.Calculations.Combat.Defence do
  @moduledoc """
  Replay the action costs against regular incoming hits. A missed payment
  marks when the uninterrupted rotation stops being sustainable. A hit
  at the same instant as a new cast lands first. Evasion is informational.
  """
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Combat.{Mitigation, Pool, Timeline}
  alias Yap.Calculations.Interactions.Context

  @window Timeline.window()
  @ghost "GhostDancePlayer"
  @regeneration "skill_base_ghost_dance_grants_%_evasion_as_es_regeneration_per_minute_if_have_lost_ghost_dance_shroud_recently"

  def evaluate(ctx, timeline, values, spirit_paid? \\ true) do
    ratings = Mitigation.ratings(ctx)
    pool = Pool.new(ctx, values)
    profile = Mitigation.profile(ctx, values, ratings)
    restriction = restriction(ctx)
    ghost = ghost(ctx, ratings, restriction, spirit_paid?)
    start = min(Map.get(values, :shrouds, 0), ghost.max)

    first = %{
      pool: pool,
      es: ratings.shield,
      hurt: 0,
      recent: 0,
      stock: start,
      next: ghost.interval,
      spent: 0,
      life_regen: 0,
      recharge: 0,
      dance: 0,
      diverted: 0,
      warning: nil,
      cycle_paid: true,
      lethal: nil,
      hits: 0,
      survived: 0,
      minimum: pool.life
    }

    period = values.interval * 1000
    hits = for at <- period..@window//period, do: {at, :hit}
    costs = for action <- timeline.actions, pool.limited?, do: {action.start, {:pay, action}}
    maximum = Mitigation.maximum(profile, first)
    {_, taken} = Mitigation.receive_hit(profile, first, values.hit)
    rate = if restriction, do: 0, else: 0.125 * max(0, 100 + Context.stat(ctx, :es_recharge_rate)) / 100
    base = max(0, 4000 - Context.stat(ctx, :es_recharge_sooner_ms))
    delay = base * 100 / max(1, 100 + Context.stat(ctx, :es_recharge_start))

    rules = %{profile: profile, ghost: ghost, hit: values.hit, max: ratings.shield, rate: rate, delay: delay}

    final =
      (hits ++ costs ++ [{@window, :finish}])
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.reduce_while(first, fn {at, event}, state ->
        state = advance(state, at, rules)

        case event do
          :hit -> hit(state, rules)
          {:pay, action} -> {:cont, spend(state, action)}
          :finish -> {:halt, state}
        end
      end)

    %{
      max_hit: maximum,
      life: pool.life,
      reserved: ratings.life - pool.life,
      shield: ratings.shield,
      armour: ratings.armour,
      effective: Mitigation.effective(profile, ratings.shield),
      evasion: ratings.evasion,
      taken: taken,
      avoided: profile.avoidance,
      resistances: profile.resistances,
      split: profile.parts,
      survived: final.survived,
      lethal: final.lethal,
      warning: final.warning,
      low: final.minimum,
      life_left: final.pool.life,
      shield_left: final.es,
      diverted: final.diverted,
      healed: final.life_regen,
      recharge: final.recharge,
      ghost: final.dance,
      shrouds: final.spent,
      ghost_active: ghost.max > 0,
      recharge_delay: delay,
      recovery_limit: recovery_limit(restriction),
      provisional: provisional(ctx, profile, values),
      status: ratings.status,
      mana_defence: profile.shield or profile.redirect > 0 or profile.harmony or profile.elemental > 0
    }
  end

  defp restriction(ctx) do
    cond do
      Context.stat(ctx, "keystone_alternate_es_recovery") > 0 -> :scarred
      Context.stat(ctx, "keystone_eternal_youth") > 0 -> :youth
      Context.stat(ctx, "keystone_zealots_oath") > 0 -> :oath
      true -> nil
    end
  end

  defp recovery_limit(:scarred),
    do: "Scarred Faith prevents Shield recharge and regeneration. Recoup from prevented damage is excluded."

  defp recovery_limit(:youth), do: "Eternal Youth prevents Shield recharge. Life recharge is excluded."
  defp recovery_limit(:oath), do: "Zealot’s Oath prevents Shield recharge. Excess Life regeneration is excluded."
  defp recovery_limit(nil), do: nil

  defp provisional(ctx, profile, values) do
    status = ctx.report.ratings.status
    missing = fn key -> Map.get(status, key, :known) != :known end
    armour = profile.uses_armour and missing.(:armour)
    evasion = profile.uses_evasion and missing.(:evasion)
    elemental = Enum.any?(profile.parts, fn {type, _} -> type in ~w(cold lightning fire) end)
    shield = (profile.bypass < 100 or profile.from_shield > 0) and missing.(:shield)
    ward = Context.stat(ctx, "witchhunter_armour_evasion_+%_final") < 0

    smith =
      Context.has?(ctx, :normal_body_only) and
        (get_in(ctx.report, [:coverage, :items, "body", :unknown_requirements]) == true or
           "body" in (get_in(ctx.report, [:coverage, :conditional]) || []))

    cond do
      smith ->
        "Smith’s Masterwork requires normal body armour. The equipped base alone cannot confirm rarity."

      ward and (elemental or Context.stat(ctx, "sorcery_ward_applies_to_physical_chaos") > 0) ->
        "Sorcery Ward’s barrier is excluded. Its Armour and Evasion penalties are included."

      Context.stat(ctx, "keystone_darkness") > 0 ->
        "Nightguard absorption is excluded."

      Context.stat(ctx, "chronomancer_damage_taken_+%_final") != 0 ->
        "Phased Form and its deferred damage are excluded."

      elemental and Context.stat(ctx, "ascendancy_shaman_reactive_growth_elemental_damage_taken_+%_final") != 0 ->
        "Reactive Growth and elemental Adaptations are excluded."

      Context.stat(ctx, "your_life_cannot_change_while_you_have_energy_shield") > 0 and ctx.report.ratings.shield > 0 ->
        "Eternal Life is excluded while Energy Shield remains."

      ctx.cost.life != [] and Map.get(values, :reserved, 0) == 0 ->
        "Enter reserved Life before comparing maximum hits."

      profile.missing_resist ->
        "Check the #{profile.missing_resist} resistance rolls and item requirements in Equipment."

      missing.(:life) or armour or shield or evasion ->
        "Check missing defence rolls and equipment requirements."

      true ->
        nil
    end
  end

  defp spend(state, action) do
    # The planned sequence assumes an undisturbed pool. If a hit
    # prevents one payment, that cycle cannot refund a Power Charge.
    state = if action[:phase] == 0, do: %{state | cycle_paid: true}, else: state

    case Pool.pay(state.pool, action.cost) do
      {:ok, paid} ->
        pool = if state.cycle_paid, do: Pool.after_spend(paid, action), else: paid
        %{state | pool: pool, minimum: min(state.minimum, paid.life)}

      :missed ->
        %{state | warning: state.warning || state.pool.time, cycle_paid: false}
    end
  end

  defp hit(state, rules) do
    {next, damage} = Mitigation.receive_hit(rules.profile, state, rules.hit)
    now = state.pool.time

    next = %{
      next
      | hurt: if(damage > 0, do: now, else: state.hurt),
        diverted: state.diverted + max(0, state.pool.mana - next.pool.mana),
        hits: state.hits + 1,
        minimum: min(state.minimum, next.pool.life)
    }

    if next.pool.life > 1.0e-8 do
      next =
        if next.stock > 0 do
          %{next | stock: next.stock - 1, spent: next.spent + 1, recent: now + 4000}
        else
          next
        end

      {:cont, %{next | survived: state.survived + 1}}
    else
      {:halt, %{next | lethal: now}}
    end
  end

  defp advance(state, time, rules) do
    from = state.pool.time
    pool = Pool.advance(state.pool, time)
    seconds = max(0, time - max(from, state.hurt + rules.delay)) / 1000
    recent = max(0, min(time, state.recent) - from) / 1000
    dance = min(max(0, rules.max - state.es), rules.ghost.per_second * recent)
    charge = min(max(0, rules.max - state.es - dance), rules.max * rules.rate * seconds)
    interval = rules.ghost.interval
    gained = if state.next <= time, do: div(time - state.next, interval) + 1, else: 0

    %{
      state
      | pool: pool,
        es: state.es + dance + charge,
        recharge: state.recharge + charge,
        life_regen: state.life_regen + pool.life - state.pool.life,
        dance: state.dance + dance,
        stock: min(rules.ghost.max, state.stock + gained),
        next: state.next + interval * gained
    }
  end

  defp ghost(ctx, ratings, restriction, spirit_paid?) do
    with true <- restriction != :scarred,
         %{main: main, rank: rank} = row <- ctx.skills[@ghost],
         true <- Context.reserved?(ctx, @ghost),
         true <- spirit_paid? or row.name in ctx.cost.life,
         :ok <- Validation.skill(ctx, row),
         3 <- Context.value(main, "ghost_dance_max_stacks"),
         120 <- Context.value(main, @regeneration),
         1 <- Context.value(main, "cooldown_recovery_modifiers_also_apply_to_repeat_interval"),
         ms when is_integer(ms) and ms > 0 <- Context.value(main, "base_cooldown_modifiable_repeat_interval_ms", rank) do
      speed =
        100 + Map.get(ctx.totals, :cooldown, 0) +
          Context.support(row, "support_cooldown_reduction_cooldown_recovery_+%")

      %{max: 3, per_second: ratings.evasion * 0.02, interval: ceil(ms * 100 / max(1, speed))}
    else
      _ -> %{max: 0, per_second: 0, interval: @window + 1}
    end
  end
end
