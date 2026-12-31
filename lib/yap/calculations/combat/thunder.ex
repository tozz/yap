defmodule Yap.Calculations.Combat.Thunder do
  @moduledoc """
  Falling Thunder on one active set. Follow the player's six inputs, including
  all four uses of Tempest Flurry. Shock belongs to the target, a Power Charge
  to the player. A charge can cross a pack boundary, a Shock cannot.

  The charged estimate follows one projectile instead of adding it to the cone
  or assuming every projectile overlaps. A successful Shock is an editable
  condition. There is no expected value for random charge or Rage effects.
  """
  alias Yap.Calculations.{Character, Requirements, WeaponDamage}
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Combat.{Damage, Speed}
  alias Yap.Calculations.Interactions.{Context, Resources, Timing}
  alias Yap.Calculations.Mechanics.{Quarterstaff, Release, SkillHit, SupportStats, Values}
  alias Yap.Calculations.Synergies.{Evidence, Hit, Triggers}

  @order ~w(SkillGemTempestFlurry SkillGemSiphoningStrike SkillGemFallingThunder)
  @melee [:melee_damage, :area_damage, :attack_area_damage]
  @elements ~w(fire cold lightning)
  @armament "support_attack_skills_elemental_damage_+%_final"
  @lightning "non_skill_base_all_damage_%_to_gain_as_lightning"
  @others "support_cold_and_fire_damage_+%_final"
  @blocked ~w(base_deal_no_damage supported_skill_is_triggered)
  @no_shock ~w(never_shock cannot_inflict_elemental_ailments active_skill_never_freeze_shock_ignite)

  def sequence?(order), do: order == @order

  def check(ctx, %{key: "SkillGemFallingThunder"} = row) do
    with true <- Character.supported?(ctx.input),
         %{type: "Warstaff"} <- weapon(ctx),
         true <- usable?(ctx, row),
         %{slam: level} <- Quarterstaff.hit(row.main, row.rank) do
      base = %{kind: :slam, slam: level}
      charged(ctx, row, base) || base
    else
      _ -> nil
    end
  end

  def check(_, _), do: nil

  defp charged(ctx, row, base) do
    with %{skills: %{"TempestFlurryPlayer" => flurry, "SiphoningStrikePlayer" => siphon}} <- ctx,
         true <- usable?(ctx, flurry) and usable?(ctx, siphon),
         true <- Enum.all?([row, flurry, siphon], &is_nil(Timing.recharge(ctx, &1))),
         [] <- Triggers.charge(ctx, :power),
         false <- Context.has?(ctx, :no_projectile_attacks),
         false <- row.checked.stats["cannot_consume_power_frenzy_endurance_charges"] == 1,
         nil <- ctx.report.blockers[:shock],
         false <- Enum.any?(@no_shock, &(flurry.checked.stats[&1] == 1)),
         true <- Quarterstaff.projectile?(row.main),
         %{normal: normal, final: final} <- Quarterstaff.hit(flurry.main, flurry.rank),
         %{strike: strike, pulse: pulse} <- Quarterstaff.hit(siphon.main, siphon.rank),
         %{} = flurry_cost <- cost(ctx, flurry),
         %{} = siphon_cost <- cost(ctx, siphon) do
      Map.merge(base, %{
        kind: :thunder,
        flurry: flurry,
        siphon: siphon,
        normal: normal,
        final: final,
        strike: strike,
        pulse: pulse,
        flurry_cost: flurry_cost,
        siphon_cost: siphon_cost
      })
    else
      _ -> nil
    end
  end

  defp usable?(ctx, row) do
    is_nil(row.reason) and Validation.skill(ctx, row) == :ok and is_nil(Validation.hit_blocker(ctx, row)) and
      Evidence.matches?(row.key, ctx.gems[row.key], ctx.input.scaling) and
      not Enum.any?(@blocked, &(row.checked.stats[&1] == 1))
  end

  defp cost(ctx, row) do
    with n when is_integer(n) <- Context.mana(row.main, row.rank) do
      Resources.attack_cost(ctx, row, n)
    end
  end

  defp weapon(ctx) do
    case ctx.items["main" <> ctx.input.weapon_set] do
      %{id: id, type: "Warstaff"} = item -> if Release.weapon?(ctx.input.gear, id), do: item
      _ -> nil
    end
  end

  defp staff(ctx) do
    case weapon(ctx) do
      %{id: "base:" <> id, type: "Warstaff"} -> ctx.input.gear["bases"][id]
      %{id: "unique:" <> id, type: "Warstaff"} -> ctx.input.gear["bases"][ctx.input.gear["uniques"][id]["base"]]
      _ -> nil
    end
  end

  def interval(ctx), do: staff(ctx)["properties"]["attack_time"] || 750

  def speed(ctx) do
    Speed.bonus(ctx) + Context.stat(ctx, :quarterstaff_speed)
  end

  def duration(ctx, row, ms, final \\ 0) do
    speed = speed(ctx) + Map.get(row.checked.stats, "attack_speed_+%", 0)

    base = 100 + Map.get(row.main["static"], "attack_speed_multiplier", 0)
    max(50, round(ms * 1_000_000 / (base * max(1, 100 + speed) * (100 + final))))
  end

  # Only catalogue targets from the character planner may project a white
  # weapon. A blank range on an owned copy always stays unknown.
  defp ranges(ctx, projected) do
    case weapon(ctx) do
      %{damage: ranges} = hand when map_size(ranges) > 0 ->
        cond do
          not Requirements.verifiable?(hand) -> nil
          not Hit.consistent?(hand, ranges) -> {:invalid, nil}
          true -> {:weapon, ranges}
        end

      %{unique: false} when projected ->
        with %{"properties" => properties} = base <- staff(ctx),
             %{"physical_damage_min" => lo, "physical_damage_max" => hi}
             when is_integer(lo) and lo > 0 and is_integer(hi) and hi >= lo <- properties,
             %{} = extra <- implicit_ranges(ctx.input.gear, base["implicits"] || []) do
          {:base, Map.put(extra, "physical", %{"min" => lo, "max" => hi})}
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  # The export stores the elemental portion of a white quarterstaff in
  # the implicit mod, outside its physical properties. A displayed range
  # on a real item already contains it.
  @minimum "local_weapon_implicit_hidden_added_minimum_lightning_damage"
  @maximum "local_weapon_implicit_hidden_added_maximum_lightning_damage"
  @neutral ~w(additional_block_% broken_stance_magnitude_+% number_of_additional_curses_allowed
    local_weapon_daze_chance_% freeze_consumptions_+ spirit_+% base_maximum_ward
    gain_tailwind_per_x_combo_lost_using_skills_with_global_persistent_remainder
    local_+%_weapon_range surpassing_chance_%_for_fissures_to_branch)
  defp implicit_ranges(gear, ids) do
    Enum.reduce_while(ids, %{}, fn id, ranges ->
      case gear["mods"][id]["stats"] do
        [%{"id" => @minimum, "min" => lo, "max" => lo}, %{"id" => @maximum, "min" => hi, "max" => hi}]
        when is_integer(lo) and lo >= 0 and is_integer(hi) and hi >= lo and not is_map_key(ranges, "lightning") ->
          {:cont, Map.put(ranges, "lightning", %{"min" => lo, "max" => hi})}

        [%{"id" => stat}] when stat in @neutral ->
          {:cont, ranges}

        _ ->
          {:halt, nil}
      end
    end)
  end

  def damage(%{ctx: ctx, row: row, thunder: proof, use?: combo} = attack, values) do
    {model, ranges} = ranges(ctx, values[:project_weapon] == true or ctx[:project_weapon] == true) || {:unknown, nil}
    rows = if combo, do: [row, proof.flurry, proof.siphon], else: [row]
    supported = Enum.all?(rows, &links?/1)
    timed = Speed.known?(ctx)

    uncertain_shock =
      combo and values.shock_ms > 0 and
        Enum.any?([:three_dragons, :elemental_shock, :no_elemental_ailments], &Damage.uncertain?(ctx, &1))

    converted =
      Damage.extra_conversion?(ctx) or Damage.uncertain?(ctx) or
        Enum.any?(rows, &(&1.checked.stats["all_damage_gained_as_cold_instead"] == 1))

    hit = contact(ctx, values, if(timed and supported and not converted and not uncertain_shock, do: ranges))
    slam = hit.(row, proof.slam, 60, @melee)

    reason =
      cond do
        not supported -> "Check the linked supports before counting charged hits or comparing damage."
        not timed -> "Check speed rolls and equipment requirements before comparing attack timing."
        uncertain_shock -> "Check equipment requirements before relying on Shock for a Power Charge."
        converted -> "Check the additional conversion before comparing Falling Thunder."
        model == :invalid -> "Check the displayed damage against the quarterstaff’s damage restrictions."
        is_nil(ranges) -> "Enter displayed quarterstaff damage in Equipment to price these attacks."
        true -> nil
      end

    %{
      hit: slam,
      model: model,
      contacts: 1,
      ceiling: 1,
      reason: reason,
      unsupported_links: not supported,
      decay: nil,
      blades: nil,
      vortex: nil,
      viper: nil,
      thunder: if(combo, do: rotation(attack, values, hit, ranges, timed and supported and not uncertain_shock))
    }
  end

  # Exclude conditional bonuses from both candidates. A new, unreviewed
  # modifier may affect a hit and makes the damage ineligible for ranking.
  @reviewed [@lightning, @others, @armament] ++ ~w(attack_speed_+%
    supported_lightning_skill_gem_level_+ supported_active_skill_gem_level_+
    chance_%_to_double_effect_of_removing_charges charge_skip_consume_chance_%
    support_close_combat_attack_damage_+%_final_from_distance support_conduction_chance_to_shock_+%_final
    chance_to_gain_1_more_charge_% chance_to_gain_1_more_random_charge_% gain_x_rage_on_melee_hit
    support_rage_attack_damage_+%_final)
  defp links?(row) do
    map_size(row.supports) == length(row.checked.links) and
      Enum.all?(row.supports, fn
        {id, [%{"id" => id, "stat_sets" => [%{"id" => id} = set]} = main]} ->
          stats = Values.constants(main)

          SupportStats.separate_from_hit?([main]) or
            (map_size(stats) > 0 and length(set["static"]["stats"]) == map_size(stats) and
               Map.keys(stats) -- @reviewed == [] and
               main["support_gem"]["added_types"] in [nil, []] and
               main["support_gem"]["added_minion_types"] in [nil, []] and
               Enum.all?(main["per_level"], fn {_, rank} -> Map.delete(rank, "cost_multiplier") == %{} end) and
               Enum.all?(set["per_level"], fn {_, rank} -> rank == %{} end))

        _ ->
          false
      end)
  end

  defp base(ctx, row, ranges, change) do
    bonus = Map.get(row.checked.stats, @lightning, 0)
    totals = Map.update(ctx.totals, :extra_lightning, bonus, &(&1 + bonus))
    WeaponDamage.attack_base(ranges, totals, change)
  end

  defp contact(ctx, v, ranges) do
    two_handed = Context.stat(ctx, :two_handed_damage) + Context.stat(ctx, :two_handed_melee_damage)
    ctx = update_in(ctx.totals, &Map.update(&1, :attack_damage, two_handed, fn n -> n + two_handed end))

    fn row, level, conversion, scopes ->
      if ranges do
        multiplier = max(0, 100 + Map.get(row.checked.stats, @armament, 0)) / 100
        other = max(0, 100 + Map.get(row.checked.stats, @others, 0)) / 100
        change = if conversion > 0, do: {"lightning", conversion}

        base(ctx, row, ranges, change)
        |> Map.new(fn
          {type, n} when type in ["fire", "cold"] -> {type, n * multiplier * other}
          {type, n} when type in @elements -> {type, n * multiplier}
          pair -> pair
        end)
        |> Damage.scale_attack(ctx, row, v, level, scopes)
        |> Damage.mitigate(ctx, v)
      end
    end
  end

  defp shock?(ctx, flurry, ranges) do
    # A provisional converter cannot supply a missing hit type. It can
    # still remove Lightning, so check both equipment states.
    possible_shock?(ctx, flurry, ranges, ctx.totals) and
      (ctx.totals == ctx.report.totals or possible_shock?(ctx, flurry, ranges, ctx.report.totals))
  end

  defp possible_shock?(ctx, flurry, ranges, totals) do
    passives = ctx.input.passives

    effects =
      Map.merge(totals, %{
        storm_lord: Hit.storm_lord?(passives),
        all_damage_can_shock: Hit.all_damage_can_shock?(passives)
      })

    effects = if ranges, do: Map.put(effects, :weapon_damage, Hit.present(ranges)), else: effects
    strike = {:attack, %{to: :lightning, percent: 100}, flurry.checked.stats}
    types = SkillHit.damage(strike, effects)
    SkillHit.shock?(strike, types, effects)
  end

  defp rotation(%{ctx: ctx, row: row, proof: p}, v, hit, ranges, supported) do
    shock = supported and shock?(ctx, p.flurry, ranges)
    normal = hit.(p.flurry, p.normal, 60, @melee)
    flurry = duration(ctx, p.flurry, v.attack_ms)
    duration = 100 + Context.stat(ctx, :charge_duration) + Context.stat(ctx, :power_duration)
    extra = Context.stat(ctx, :quarterstaff_charges)

    %{
      shock: if(shock, do: v.shock_ms, else: 0),
      charge_ms: max(0, 150 * duration),
      extra: extra,
      recover_mana: Context.stat(ctx, :power_mana),
      actions: {
        {p.flurry_cost, flurry, normal},
        {p.flurry_cost, flurry, normal},
        {p.flurry_cost, duration(ctx, p.flurry, v.attack_ms, -35), normal && normal * 3},
        {p.flurry_cost, duration(ctx, p.flurry, v.attack_ms, -45), hit.(p.flurry, p.final, 100, @melee)},
        {p.siphon_cost, duration(ctx, p.siphon, v.attack_ms), hit.(p.siphon, p.strike, 0, @melee)}
      },
      pulse: hit.(p.siphon, p.pulse, 100, [:area_damage, :attack_area_damage]),
      projectile: hit.(row, p.slam * (3 + extra), 100, [:projectile_damage])
    }
  end

  # Reserve enough for four uninterrupted uses, allowing recovery during
  # each animation. Pay only the individual actions that actually land.
  # Otherwise a hungry character can waste every new point of Mana
  # restarting the first strike and never reach the final one.
  def reserve(%{limited?: true} = pool, combo, cost) do
    for {key, rate} <- [mana: pool.mana_rate, life: pool.life_rate], into: %{} do
      amount = cost[key]

      need =
        Enum.reduce(2..0//-1, amount, fn i, next ->
          {_, ms, _} = elem(combo.actions, i)
          amount + max(0, next - rate * ms / 1000)
        end)

      {key, need}
    end
  end

  def reserve(_, _, cost), do: cost

  def action(state, spec) do
    index =
      case state.actions do
        [%{phase: phase} | _] when phase < 5 -> phase + 1
        _ -> 0
      end

    combo = spec.damage.thunder

    if index == 5 do
      {index, spec.attack.cost, spec.attack.ms, state.time}
    else
      {cost, duration, _} = elem(combo.actions, index)
      {index, cost, duration, state.time}
    end
  end

  def resolve(state, spec, %{kind: phase} = action) do
    combo = spec.damage.thunder
    previous = List.first(state.actions)

    {damage, contacts, gained, spent} =
      case phase do
        4 ->
          live = previous.target == action.target and action.at - previous.at < combo.shock
          {_, _, strike} = elem(combo.actions, phase)
          amount = if live and is_number(strike), do: strike + combo.pulse, else: strike
          {amount, if(live, do: 2, else: 1), live, false}

        5 ->
          charged = previous.gained and action.start - previous.at < combo.charge_ms
          {if(charged, do: combo.projectile, else: spec.damage.hit), 1, false, charged}

        _ ->
          {_, _, amount} = elem(combo.actions, phase)
          {amount, if(phase == 2, do: 3, else: 1), false, false}
      end

    refund = if spent, do: combo.recover_mana, else: 0

    Map.merge(action, %{
      kind: :attack,
      phase: phase,
      amount: damage,
      contacts: contacts,
      gained: gained,
      charged: spent,
      recover_mana: refund
    })
  end
end
