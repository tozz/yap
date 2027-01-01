defmodule Yap.Calculations.Combat.Damage do
  @moduledoc """
  One connected, non-critical attack on one enemy. Keep the two weapon
  hands separate until after mitigation. Missing ranges are unknown, even
  when a confirmed effect can still be priced independently of the hit.
  """
  alias Yap.Calculations.{Chains, Report, Requirements, Viper, WeaponDamage}
  alias Yap.Calculations.Combat.{ArmourBreak, Blades, VirulentBurst}
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.{Conversion, Projectiles, Quivers, SupportStats}

  @elements ~w(fire cold lightning)
  @types %{
    "fire" => :fire_damage,
    "cold" => :cold_damage,
    "lightning" => :lightning_damage,
    "chaos" => :chaos_damage,
    "physical" => :physical_damage
  }
  @penetration %{"fire" => :fire_penetration, "cold" => :cold_penetration, "lightning" => :lightning_penetration}
  @blades ~w(WhirlingBladesPlayer EtherealKnivesPlayer)
  @arrows ~w(IceShotPlayer LightningArrowPlayer)
  @unpriced ~w(lightning_to_cold cold_to_lightning elemental_to_chaos voltaxic)a
  @restrictions ~w(only_fire no_elemental_damage no_projectile_attacks all_hit_damage necrotic_weapon)a

  def uncertain?(ctx), do: Enum.any?(@unpriced ++ @restrictions, &uncertain?(ctx, &1))

  def uncertain?(ctx, key) do
    possible = Map.get(ctx.report.totals, key, 0) > 0
    Context.has?(ctx, key) != possible or (not possible and Context.conditional_stat?(ctx, key))
  end

  def extra_conversion?(ctx), do: Enum.any?(@unpriced, &Context.has?(ctx, &1))

  # An observed hit already includes local and global gains. An
  # independently priced blade or an uncertain off hand can still
  # change the replay.
  def missing_rolls?(attack, damage, output) do
    lead = if damage.model == :observed, do: missing_hands?(attack), else: missing_rolls?(attack)

    lead or
      (output.blade_contacts > 0 and damage.blades[:from_weapon] == true and
         missing_rolls?(%{attack | row: attack.ctx.skills["BladeVortexPlayer"]}))
  end

  def missing_rolls?(%{row: %{} = row, ctx: ctx} = attack) do
    (ctx.report.metrics[:extra_chaos][:status] in [:unknown, :partial] and
       not Context.has?(ctx, :only_fire) and row.checked.stats["base_deal_no_chaos_damage"] != 1) or
      (row.main["id"] in @arrows and Quivers.uncertain?(ctx)) or missing_hands?(attack)
  end

  def missing_rolls?(_), do: false

  defp missing_hands?(%{row: %{main: %{"id" => "ViperStrikePlayer"}}, ctx: ctx}) do
    fields = ctx.report.viper[:missing_inputs] || []
    Enum.any?(fields, &(&1 in [:hands, :duration, :limit]))
  end

  defp missing_hands?(%{row: %{main: main}, ctx: ctx}) do
    set = ctx.input.weapon_set
    off = "off" <> set

    (main["id"] in @blades or main["id"] in ~w(ShadowAssaultPlayer ShadowExtractionPlayer ChannelledBloodiedBladePlayer) or
       separate?(main)) and
      (ctx.report.poison.uncertain_dual or off in ctx.report.coverage.conditional or
         ctx.report.coverage.items[off][:unknown_requirements] == true) and
      Requirements.dual_wielding?(ctx.input.equipment.items, set)
  end

  defp separate?(effect), do: Context.constant?(effect, "display_skill_hits_with_both_weapons_when_dual_wielding", 1)

  defp weapon_links(%{supports: supports, checked: checked}) do
    effects =
      for {id, [effect] = parts} <- supports,
          stats = weapon_effect(id, effect, parts),
          do: stats

    # One unknown modifier makes the estimate partial. It should not
    # erase independently verified modifiers from the other sockets.
    %{stats: Enum.reduce(effects, %{}, &Map.merge/2), complete: length(effects) == length(checked.links)}
  end

  defp weapon_effect(id, effect, _)
       when id in ~w(SupportBrutalityPlayer SupportBrutalityPlayerTwo SupportHeftPlayer SupportEmbitterPlayer) do
    if stats = Report.verified_support(effect),
      do: Map.take(stats, [:extra_physical, :elemental, :max_phys, :gain_as_cold])
  end

  defp weapon_effect(_, _, parts) do
    if SupportStats.separate_from_hit?(parts), do: %{}
  end

  def prepare(%{mechanic: type} = attack, values) when type in [:thunder, :slam] do
    Yap.Calculations.Combat.Thunder.damage(attack, values)
  end

  def prepare(attack, values) do
    ceiling = ceiling(attack)
    contacts = if attack.repeat?, do: min(values.contacts, ceiling), else: ceiling
    poison = viper(attack, values)
    breaking = ArmourBreak.prepare(attack, values)

    {hit, reason, model} =
      if breaking && breaking.parts do
        {ArmourBreak.hit(breaking, values.target_armour), nil, breaking.source}
      else
        hit(attack, values, poison)
      end

    %{
      hit: hit,
      reason: reason,
      model: model,
      breaker: breaking,
      unsupported_links: is_nil(breaking) and model == :weapon and not weapon_links(attack.row).complete,
      contacts: contacts,
      ceiling: ceiling,
      viper:
        if model == :viper do
          poison
          |> Map.put(:hit_multiplier, hit_multiplier(attack.ctx, values))
          |> VirulentBurst.attach(attack, values)
        end,
      blades: blades(attack, values, contacts),
      decay: decay(attack, values),
      vortex: vortex(attack, values)
    }
  end

  defp blades(attack, values, contacts) do
    case Blades.configure(attack, values, contacts) do
      %{} = blades when values.blade_source == "weapon" ->
        row = attack.ctx.skills["BladeVortexPlayer"]
        # Both ordinary extraction and orbit hits use the gem's attack
        # multiplier. Never price an enhanced or modified blade by analogy.
        amount =
          if weapon_links(row).complete do
            {hit, _, _} = hit(%{attack | row: row, rank: row.rank}, Map.put(values, :hit_left, 0), nil)
            hit
          end

        Map.merge(blades, %{hit: amount, from_weapon: true})

      other ->
        other
    end
  end

  defp ceiling(%{row: nil}), do: 0

  defp ceiling(%{row: row, ctx: ctx, rank: rank}) do
    dual = Requirements.dual_wielding?(ctx.items, ctx.input.weapon_set)
    extra = Map.get(row.checked.stats, SupportStats.key(:added_projectiles), 0)

    case row.main["id"] do
      id when id in @blades ->
        count = Context.value(row.main, "base_number_of_projectiles", rank) || 1

        bonus =
          if dual,
            do: Context.value(row.main, "active_skill_projectile_count_+%_final_while_dual_wielding") || 0,
            else: 0

        max(0, div((count + extra) * (100 + bonus), 100))

      "ShadowExtractionPlayer" ->
        if dual, do: 3, else: 2

      "ShadowAssaultPlayer" ->
        if dual, do: 5, else: 3

      "OilBarragePlayer" ->
        max(0, (Context.value(row.main, "base_number_of_projectiles", rank) || 1) + extra)

      _ ->
        if dual and separate?(row.main), do: 2, else: Chains.strikes(row.main, dual, rank)
    end
  end

  # Apply enemy-specific bonuses in the same increased-damage sum used
  # by the neutral model, before poison eligibility and mitigation.
  defp viper(%{row: %{main: %{"id" => "ViperStrikePlayer"}}, ctx: ctx}, values) do
    bonus = Enum.sum_by(bonuses(ctx, values), &Map.get(ctx.totals, &1, 0))
    poison = ctx.report.viper

    if bonus != 0 and match?(%{status: :calculated, provisional: false}, poison) do
      totals = Map.update(ctx.totals, :generic_damage, bonus, &(&1 + bonus))
      Viper.calculate(ctx.report.skills, ctx.items, ctx.input.weapon_set, totals, ctx.report.poison.status)
    else
      poison
    end
  end

  defp viper(_, _), do: nil

  defp hit(%{row: nil, unavailable: reason}, _, _), do: unknown(reason)

  defp hit(%{row: %{main: %{"id" => "ViperStrikePlayer"}} = row, ctx: ctx}, values, poison) do
    cond do
      ctx.report.poison.status != :available or row.checked.no_chaos or Context.has?(ctx, :necrotic_weapon) ->
        unknown("Check the restrictions on ordinary poison, chaos damage and the equipped weapons.")

      match?(%{provisional: true}, poison) or match?(%{status: :unverified}, poison) ->
        unknown("Confirm equipment requirements, rolls and damage conversions before comparing Viper Strike.")

      not match?(%{status: :calculated}, poison) ->
        unknown(
          "Enter the Viper Strike rank and displayed dagger ranges in Equipment. Both hands need ranges when dual wielding."
        )

      true ->
        direct = Enum.sum_by(poison.hands, &mitigate(&1.stab.by_type, ctx, values))
        {direct / length(poison.hands), nil, :viper}
    end
  end

  defp hit(attack, values, _) do
    ctx = attack.ctx
    row = attack.row
    observed = values[:hit_left]
    main = ctx.items["main" <> ctx.input.weapon_set]
    off = ctx.items["off" <> ctx.input.weapon_set]
    dual = match?(%{type: "Dagger"}, main) and match?(%{type: "Dagger"}, off)
    hands = if dual, do: [main, off], else: [main]
    skill = row.main["id"]
    level = Viper.damage_multiplier(row.main, attack.rank)
    converted = Conversion.weapon(row.main)
    stats = row.checked.stats

    cond do
      reason = Validation.hit_blocker(ctx, row) ->
        unknown(reason)

      ctx.report.poison.uncertain_dual and skill in @blades ->
        unknown("Check whether both daggers can be used before counting the knives.")

      is_integer(observed) and observed > 0 ->
        {observed, nil, :observed}

      skill == "ArmourBreakerPlayer" and ArmourBreak.missing_rank?(main) ->
        unknown("Enter the melee skill level roll on Tidebreaker. Only the cost uses the higher rank.")

      skill not in @arrows and skill not in @blades and skill != "BladeVortexPlayer" ->
        unknown("Use an observed hit for #{row.name}. Its separate attack parts are not priced here.")

      is_nil(level) or converted == :changed ->
        unknown("Check the skill rank and damage conversion on this export, or use an observed hit.")

      Enum.any?(hands, &(is_nil(&1) or not Requirements.verifiable?(&1) or &1.damage == %{})) ->
        unknown("Enter displayed weapon ranges in Equipment or try an observed hit here.")

      extra_conversion?(ctx) or
          (stats["all_damage_gained_as_cold_instead"] == 1 and weapon_links(row).stats[:gain_as_cold] != 1) ->
        unknown("Use an observed hit for this additional damage conversion.")

      true ->
        links = weapon_links(row).stats

        direct =
          Enum.sum_by(hands, fn hand ->
            hand
            |> Quivers.attack(off, ctx.totals)
            |> WeaponDamage.attack_base(ctx.totals, converted, links)
            |> reduce_elements(links)
            |> scale(ctx, row, values, dual, level)
            |> mitigate(ctx, values)
          end)

        {direct / length(hands), nil, :weapon}
    end
  end

  defp unknown(message), do: {nil, message, :unknown}

  defp reduce_elements(amounts, %{elemental: percent}) do
    Map.new(amounts, fn
      {type, amount} when type in @elements -> {type, amount * (100 + percent) / 100}
      other -> other
    end)
  end

  defp reduce_elements(amounts, _), do: amounts

  defp scale(amounts, ctx, row, values, dual, level) do
    orbit = row.main["id"] == "BladeVortexPlayer"
    knife = orbit or row.main["id"] in @blades

    weapon =
      cond do
        knife -> [:dagger_damage, :one_handed_damage, :one_handed_melee_damage]
        row.main["id"] in @arrows -> [:bow_skill_damage]
        true -> []
      end

    dual = if dual, do: [:dual_attack_damage], else: []
    type = if orbit, do: [:area_damage, :attack_area_damage], else: [:projectile_damage]
    scale_attack(amounts, ctx, row, values, level, type ++ weapon ++ dual)
  end

  def scale_attack(amounts, ctx, row, values, level, scopes) do
    common = [:generic_damage, :attack_damage] ++ scopes ++ bonuses(ctx, values)

    for {type, value} <- amounts, into: %{} do
      keys = if type in @elements, do: [:elemental_damage, :elemental_attack | common], else: common
      disabled = Context.has?(ctx, :no_elemental_damage) or row.checked.stats["deal_no_elemental_damage"] == 1

      damage =
        if (disabled and type in @elements) or (type == "chaos" and row.checked.no_chaos) do
          0
        else
          value * level / 100 * factor(ctx, [Map.fetch!(@types, type) | keys])
        end

      {type, damage}
    end
  end

  # Apply shared increases in the player's existing damage sum. The
  # companion's own hit and externally observed damage are independent.
  defp bonuses(ctx, values) do
    enemy = if values.scenario == "boss", do: [:hit_unique, :hit_rare_unique], else: []
    if Context.stat(ctx, :share_companion_damage) == 1, do: [:companion_damage | enemy], else: enemy
  end

  # Reaper's Touch is a separate multiplier on the hit that supplies
  # poison. The bonus needs no kill. An observed hit already includes it.
  defp hit_multiplier(ctx, %{scenario: "boss"}) do
    case Context.stat(ctx, :assassin_damage) do
      15 -> 1.15
      _ -> 1
    end
  end

  defp hit_multiplier(_, _), do: 1

  defp factor(ctx, keys), do: max(0, 100 + Enum.sum_by(keys, &Map.get(ctx.totals, &1, 0))) / 100

  def mitigate(amounts, ctx, values) do
    multiplier = hit_multiplier(ctx, values)

    Enum.sum_by(amounts, fn
      {"physical", n} ->
        after_armour(n * multiplier, values.target_armour, 0.75)

      {"chaos", n} ->
        n * multiplier * chaos(values)

      {element, n} ->
        pierce =
          Map.get(ctx.totals, :elemental_penetration, 0) + Map.get(ctx.totals, @penetration[element], 0) +
            Context.stat(ctx, :attack_penetration)

        resist = min(values.target_elemental, max(0, values.target_elemental - pierce))
        n * multiplier * (100 - resist) / 100
    end)
  end

  def after_armour(0, _, _), do: 0
  def after_armour(n, _, _) when n <= 0, do: 0
  def after_armour(n, armour, limit), do: n * (1 - min(limit, armour / (armour + 10 * n)))
  def chaos(values), do: (100 - values.target_chaos) / 100

  defp decay(%{mechanic: :decay, proof: %{per_hit: amount}, ctx: ctx}, values) do
    per_hit = floor(amount * factor(ctx, [:decay]) + 1.0e-8)
    keys = [:generic_damage, :attack_damage, :area_damage, :attack_area_damage, :chaos_damage | bonuses(ctx, values)]
    %{per_hit: per_hit, multiplier: factor(ctx, keys) * chaos(values), cap: values[:decay_cap] || 0}
  end

  defp decay(_, _), do: nil

  defp vortex(%{mechanic: :vortex, proof: %{} = proof, row: row}, values) do
    # This comparison always measures damage against one enemy.
    limits = Projectiles.contact_limits(row, proof, values.distance, :boss)
    copies = if limits.reachable, do: min(values.copies, limits.cap), else: 0

    %{
      copies: copies,
      cap: limits.cap,
      minimum: limits.minimum,
      reachable: limits.reachable,
      multiplier: (100 + proof.modifier) / 100,
      interval: proof.interval_ms
    }
  end

  defp vortex(_, _), do: nil
end
