defmodule Yap.Calculations.Combat.Passives do
  @moduledoc """
  Nominate passive exchanges from the equipped attack. Price one additional
  percentage point against the current converted hits, after the existing
  increases and mitigation. Speed and efficiency compete for the same time
  in a resource-limited replay. These local prices are search hints only.
  Fresh replays decide which complete trees are actually better.
  """
  alias Yap.Calculations.{Branches, Priorities, Respec, WeaponDamage}
  alias Yap.Calculations.Combat.{Attack, Damage, Settings, Speed, Thunder, Timeline}
  alias Yap.Calculations.Interactions.Context

  @gains for {_, sources} <- WeaponDamage.gains(), {_, key} <- sources, uniq: true, do: key
  @damage ~w(generic_damage attack_damage area_damage attack_area_damage melee_damage
    projectile_damage physical_damage elemental_damage elemental_attack lightning_damage
    cold_damage fire_damage chaos_damage hit_unique hit_rare_unique elemental_penetration
    fire_penetration cold_penetration lightning_penetration one_handed_damage dagger_damage
    one_handed_melee_damage dual_attack_damage)a ++ @gains

  def generated(ctx, %{fight: %{metric: :attack, key: {_, [lead | _], _, _, _, _}} = fight}) do
    selected = Attack.select(ctx, lead)
    mode = if selected.mechanic == :thunder and fight.mechanic != :thunder, do: :plain, else: :full

    with {:ok, values} <- Settings.parse(Settings.fields(selected, selected, true), %{}) do
      inputs =
        Map.merge(values, %{
          attack_ms: fight.assumptions[:weapon_ms] || fight.assumptions.action_ms,
          shock_ms: fight.assumptions[:shock_ms] || 0,
          mana: fight.pools.max_mana,
          project_weapon: fight.normal[:basis] == :base,
          scenario: to_string(fight.scenario),
          resources: "limited"
        })

      lost = fight.normal.waits + Map.get(fight.normal, :mana_shortfall_ms, 0)
      prices(selected, inputs, mode, lost, fight.normal)
    end
  end

  def generated(_, _), do: nil

  def equipped(attack, inputs, %{kind: kind, wait: waits} = baseline) do
    with {:ok, values} <- Settings.parse(Settings.fields(attack, attack, true, true), inputs) do
      mode = if kind == :direct and attack.mechanic in [:thunder, :vortex], do: :plain, else: :full
      prices(attack, values, mode, waits, baseline)
    end
  end

  defp share(%{slams: n} = run) when is_number(n) and n > 0, do: (run[:charged] || run.count) / n
  defp share(_), do: 0

  defp prices(%{row: nil}, _, _, _, _), do: nil
  defp prices(%{mechanic: type}, _, _, _, _) when type in [:decay, :viper], do: nil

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

      supply = if values.resources == "limited", do: min(1, waits / Timeline.window()), else: 0

      speed =
        if attack.mechanic in [:thunder, :slam] do
          Thunder.speed(attack.ctx)
        else
          Speed.bonus(attack.ctx)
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
    if profile.factors.mana_cost_efficiency > 0 do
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
