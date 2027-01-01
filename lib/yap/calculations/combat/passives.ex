defmodule Yap.Calculations.Combat.Passives do
  @moduledoc """
  Nominate passive exchanges from the equipped attack. Price one additional
  percentage point against the current converted hits, after the existing
  increases and mitigation. Speed and efficiency compete for the same time
  in a resource-limited replay. These local prices are search hints only.
  Fresh replays decide which complete trees are actually better.
  """
  alias Yap.Calculations.{Branches, Priorities, Respec, Rules, Viper, WeaponDamage}
  alias Yap.Calculations.Combat.{Attack, Damage, Output, Settings, Speed, Thunder, Timeline}
  alias Yap.Calculations.Interactions.Context

  @gains WeaponDamage.gain_stats()
  @damage ~w(generic_damage attack_damage companion_damage area_damage attack_area_damage melee_damage
    projectile_damage physical_damage elemental_damage elemental_attack lightning_damage
    cold_damage fire_damage chaos_damage hit_unique hit_rare_unique elemental_penetration
    fire_penetration cold_penetration lightning_penetration one_handed_damage dagger_damage
    one_handed_melee_damage dual_attack_damage)a ++ @gains

  def generated(ctx, %{fight: %{metric: metric} = fight} = encounter) when metric in [:attack, :linked, :companions] do
    player = player(ctx, encounter)

    case fight.normal[:breakdown] do
      %{total: %{total: n}, formation: %{total: %{}, actors: members}} when n > 0 ->
        prices = price_allies(player, fight.normal[:damage] || 0, members, n)

        if fight.metric == :linked and fight.normal.per_hit > 0 do
          # More Life increases the amount passed to the linked ally.
          Map.merge(prices, %{life: round(100_000 / max(1, fight.defences.life)), life_percent: 1000})
        else
          prices
        end

      _ ->
        player
    end
  end

  def generated(_, _), do: nil

  # Allocate search effort in proportion to the damage each participant
  # actually delivered. Only a fresh, paid replay can accept the branch.
  defp price_allies(player, amount, members, total) do
    part = if total > 0, do: amount / total, else: 0
    prices = Map.new(player || %{cost_as_life: 0}, fn {key, value} -> {key, round(value * part)} end)

    for actor <- members, actor.source, actor.source.total > 0, reduce: prices do
      acc ->
        weight = 100_000 * actor.source.total / total
        damage = round(weight / max(1, 100 + actor.increased))
        speed = round(weight / max(1, 100 + actor.speed))
        factors = %{minion_damage: damage, minion_speed: speed, minion_attack_speed: speed}

        factors =
          if actor.companion do
            Map.merge(factors, %{companion_damage: damage, companion_speed: speed})
          else
            factors
          end

        Map.merge(acc, factors, fn _, a, b -> a + b end)
    end
  end

  defp player(ctx, %{fight: %{metric: :attack, key: {_, [lead | _], _, _, _, _}} = fight}) do
    selected = Attack.select(ctx, lead)
    mode = if selected.mechanic == :thunder and fight.mechanic != :thunder, do: :plain, else: :full

    with {:ok, values} <- Settings.parse(Settings.fields(selected, selected, true), %{}) do
      inputs =
        values
        |> Map.merge(
          Map.take(fight.conditions, [
            :target_armour,
            :target_elemental,
            :target_chaos,
            :dash_burst,
            :empowered,
            :burst_hand
          ])
        )
        |> Map.merge(%{
          attack_ms: fight.assumptions[:weapon_ms] || fight.assumptions.action_ms,
          shock_ms: fight.assumptions[:shock_ms] || 0,
          mana: fight.pools.max_mana,
          regen: Map.get(fight.assumptions, :recovery, 0),
          recovery: Map.get(fight.assumptions, :life_recovery, 0),
          project_weapon: fight.normal[:basis] == :base,
          scenario: to_string(fight.scenario),
          resources: "limited"
        })

      lost = fight.normal.waits + Map.get(fight.normal, :mana_shortfall_ms, 0)
      prices(selected, inputs, mode, lost, fight.normal)
    end
  end

  defp player(_, _), do: nil

  def equipped(attack, %{kind: kind, wait: waits, inputs: inputs} = baseline) do
    with {:ok, values} <- Settings.parse(Settings.fields(attack, attack, true, true), inputs) do
      mode =
        case kind do
          :direct when attack.mechanic in [:thunder, :vortex] -> :plain
          :refresh -> :refresh
          _ -> :full
        end

      player = prices(attack, values, mode, waits, baseline)

      case baseline do
        %{members: actors, combined: total, player: amount} -> price_allies(player, amount, actors, total)
        _ -> player
      end
    end
  end

  defp share(%{slams: n} = run) when is_number(n) and n > 0, do: (run[:charged] || run.count) / n
  defp share(_), do: 0

  defp prices(%{row: nil}, _, _, _, _), do: nil
  defp prices(%{mechanic: :decay}, _, _, _, _), do: nil

  # Estimate marginal bonuses against the same strike times. Faster
  # poison and an extra stack both depend on how often it can be applied.
  # Recompute the paid timeline when the whole candidate is verified.
  defp prices(%{mechanic: :viper, ctx: ctx} = selected, values, mode, waits, run) do
    attack = Attack.configure(selected, values, mode)

    with %{hit: n, viper: %{unverified: 0}} = damage when is_number(n) <- Damage.prepare(attack, values),
         false <- Damage.missing_rolls?(attack),
         skill when is_map(skill) <- Enum.find(ctx.report.skills, &Viper.skill?/1),
         {:ok, model} <- Viper.prepare(skill, ctx.items, ctx.input.weapon_set, ctx.report.poison.status),
         clock = Timeline.run(attack, damage, values, run[:after_setup]),
         %{total: baseline} when is_number(baseline) and baseline > 0 <-
           Output.evaluate(attack, damage, clock, values, :player) do
      keys = [:poison, :opening, :faster, :duration, :extra_poison, :double_poison | @damage]

      factors =
        for stat <- keys,
            totals = Map.update(ctx.totals, stat, 1, &(&1 + 1)),
            poison = Viper.evaluate(model, totals),
            report = %{ctx.report | viper: Map.put(poison, :provisional, false)},
            trial = %{attack | ctx: %{ctx | totals: totals, report: report}},
            recomputed = Damage.prepare(trial, values),
            amount = Output.evaluate(trial, recomputed, clock, values, :player).total,
            gain = round(100_000 * (amount - baseline) / baseline),
            gain > 0,
            into: %{},
            do: {stat, gain}

      timing(factors, attack, damage, values, run, waits, baseline)
    else
      _ -> nil
    end
  end

  defp prices(selected, values, mode, waits, run) do
    attack = Attack.configure(selected, values, mode)
    damage = Damage.prepare(attack, values)
    share = share(run)

    if is_number(damage.hit) and damage.hit > 0 and not damage.unsupported_links and
         damage.model in [:base, :weapon] do
      baseline = total(damage, share)

      factors =
        for stat <- @damage,
            trial = update_in(attack.ctx.totals, &Map.update(&1, stat, 1, fn n -> n + 1 end)),
            amount = total(Damage.prepare(trial, values), share),
            gain = round(100_000 * (amount - baseline) / baseline),
            gain > 0,
            into: %{},
            do: {stat, gain}

      factors
      |> timing(attack, damage, values, run, waits, baseline)
      |> quiver_price(attack, values, share, baseline)
    end
  end

  # A single percentage point often rounds away on small attack
  # ranges. Price a real 20% passive, including the speed it grants,
  # and express its marginal value per point like the other factors.
  defp quiver_price(factors, %{ctx: ctx} = attack, values, share, baseline) do
    with %{type: "Quiver"} = quiver <- ctx.items["off" <> ctx.input.weapon_set],
         false <- Damage.missing_rolls?(attack),
         true <- Speed.known?(ctx) do
      after_bonus = Map.update(ctx.totals, :quiver_effect, 20, &(&1 + 20))
      before = Rules.item(quiver, ctx.totals)

      gains =
        for {stat, value} <- Rules.item(quiver, after_bonus), into: %{} do
          {stat, value - Map.get(before, stat, 0)}
        end

      totals = Rules.add(after_bonus, gains)
      projected = %{ctx | totals: totals, attributes: Rules.attributes(ctx.input.attributes, totals)}
      speed = Speed.bonus(projected, attack.row) - Speed.bonus(ctx, attack.row)
      trial = %{attack | ctx: projected}
      amount = total(Damage.prepare(trial, values), share)
      price = round((100_000 * (amount - baseline) / baseline + speed * factors.attack_speed) / 20)
      if price > 0, do: Map.put(factors, :quiver_effect, price), else: factors
    else
      _ -> factors
    end
  end

  defp timing(factors, attack, damage, values, run, waits, baseline) do
    supply = if values.resources == "limited", do: min(1, waits / Timeline.window()), else: 0

    speed =
      if attack.mechanic in [:thunder, :slam] do
        Thunder.speed(attack.ctx)
      else
        Speed.bonus(attack.ctx, attack.row)
      end

    time = round(100_000 * (1 - supply) / max(1, 100 + speed))

    efficiency =
      Enum.sum_by([:mana_cost_efficiency, :attack_cost_efficiency, :cost_efficiency], &Context.stat(attack.ctx, &1))

    cost = round(100_000 * supply / max(1, 100 + efficiency))

    Map.merge(factors, %{
      cost_as_life: 0,
      attack_speed: time,
      skill_speed: time,
      mana_cost_efficiency: cost,
      mana_cost_reduction: round(1000 * supply),
      attack_cost_efficiency: cost,
      cost_efficiency: cost
    })
    |> weapon_prices(attack, damage, values, run, supply, baseline)
  end

  defp weapon_prices(factors, %{mechanic: type} = attack, damage, values, run, supply, baseline)
       when type in [:thunder, :slam] do
    bonus = Map.get(factors, :attack_damage, 0)

    common =
      Map.merge(factors, %{
        quarterstaff_speed: factors.attack_speed,
        two_handed_damage: bonus,
        two_handed_melee_damage: bonus
      })

    case damage.thunder do
      nil ->
        common

      combo ->
        share = share(run)
        extra = round(100_000 * share * combo.projectile / (3 + combo.extra) / baseline)
        cost = attack.cost.mana + Enum.sum_by(Tuple.to_list(combo.actions), fn {cost, _, _} -> cost.mana end)
        gained = min(values.mana / 100, max(0, cost - combo.recover_mana * values.mana / 100))
        refund = round(100_000 * supply * share * gained / max(1, cost))
        # Try extending a charge only if the schedule actually lost one.
        spent = run[:charged] || run.count
        missed = min(run[:charges] || 0, run.slams) - spent
        duration = if missed > 0, do: round(1000 * missed / run.slams), else: 0

        Map.merge(common, %{
          quarterstaff_charges: extra,
          power_mana: refund,
          charge_duration: duration,
          power_duration: duration
        })
    end
  end

  defp weapon_prices(factors, _, _, _, _, _, _), do: factors

  defp total(%{thunder: %{} = combo, hit: cone}, share) do
    Enum.sum_by(Tuple.to_list(combo.actions), &elem(&1, 2)) + share * (combo.pulse + combo.projectile) +
      (1 - share) * cone
  end

  defp total(damage, _), do: damage.hit

  def profile(tree, gear, request, set, factors) do
    priced = Priorities.combat(tree, gear, request, set, factors)
    profile = Branches.prepare(tree, request, priced)
    # A branch with a cheap Mana payment can dominate every shortlist
    # while silently spending Life. Keep a second search without it.
    payments =
      for {key, effects} <- priced.effects,
          Map.get(effects, :cost_as_life, 0) > 0,
          not is_map_key(request.original, key),
          do: key

    %{profile | available: MapSet.difference(profile.available, MapSet.new(payments))}
  end

  def exchanges(tree, request, profile, nodes, limit) do
    balanced = Respec.branches(tree, request, profile, nodes, limit)

    # A payment breakpoint can be several points beyond the first
    # useful hit bonus. Also try buying the entire efficiency cluster.
    if Map.get(profile.factors, :mana_cost_efficiency, 0) > 0 do
      costs = [:cost_efficiency, :attack_cost_efficiency, :mana_cost_efficiency, :mana_cost_reduction]

      scores =
        Map.new(profile.effects, fn {key, effects} ->
          bonus = Enum.sum_by(costs, &Map.get(effects, &1, 0))
          {key, Map.get(profile.scores, key, 0) + max(0, bonus) * 100_000}
        end)

      paid = Respec.branches(tree, request, %{profile | scores: scores}, nodes, limit)
      Enum.uniq(Enum.sort_by(balanced ++ paid, &(-Enum.count(&1, fn {k, _} -> not is_map_key(nodes, k) end))))
    else
      balanced
    end
  end
end
