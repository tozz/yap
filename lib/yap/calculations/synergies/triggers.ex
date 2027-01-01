defmodule Yap.Calculations.Synergies.Triggers do
  @moduledoc """
  Check the producer, consumer and timing of a reviewed interaction.
  Position, thresholds and combat state are instructions for a player,
  never a guaranteed proc or an assumed permanent buff.
  """
  alias Yap.Calculations.Mechanics.{CombatStats, SupportStats}
  alias Yap.Calculations.{Report, Requirements, SkillRole}
  alias Yap.Calculations.Synergies.{Evidence, Hit}

  def check(:lightning, ctx) do
    conversion =
      if ctx.report.totals[:voltaxic] == 1 and not Hit.fire_only?(ctx.report) do
        [
          {:note,
           "Voltaxic Rift converts lightning damage to chaos. Scale the converted hit with chaos and attack damage."}
        ]
      else
        []
      end

    hits =
      for step <- ctx.recipe.steps,
          step.skill in ~w(SkillGemLightningArrow SkillGemLightningRod SkillGemFallingThunder SkillGemChargedSlash) do
        hit(ctx, step.skill, :lightning_damage) ++ payoff(ctx.recipe.id, ctx.skills[step.skill])
      end

    conversion ++ List.flatten(hits)
  end

  def check(:cold, ctx), do: spell_hit(ctx, "SkillGemIceNova", :cold_damage)

  def check(:weapon_hit, ctx) do
    # Check the attack that delivers the effect. A setup skill can
    # create a Whirlwind or Jagged Ground without dealing damage.
    step = Enum.find(ctx.recipe.steps, &(ctx.recipe.outcome in &1.gives))
    skill = ctx.skills[step.skill]

    cond do
      Hit.fire_only?(ctx.report) ->
        hit(ctx, step.skill, :physical_damage)

      ctx.report.totals[:only_fire] && skill.stats["deal_no_elemental_damage"] == 1 ->
        [{:conditional, "If Avatar of Fire is active, Pure Brutality leaves #{skill.name} with no damage."}]

      true ->
        []
    end
  end

  def check(:reach, _) do
    [{:conditional, "Keep the rod within chaining range of the impact. A distant rod gives no extra burst."}]
  end

  def check(:herald_shock, ctx) do
    ailment(ctx, "SkillGemLightningArrow", :shock) ++
      hit(ctx, "SkillGemHeraldOfThunder", :lightning_damage)
  end

  def check(:freeze, ctx) do
    ailment(ctx, "SkillGemPermafrostBolts", :freeze) ++
      hit(ctx, "SkillGemFragmentationRounds", :cold_damage)
  end

  def check(:chaos_dot, ctx) do
    cond do
      ctx.report.totals[:no_damage_over_time] == 1 ->
        [{:blocked, "Withering Disintegration prevents the chaos damage over time required here."}]

      Hit.fire_only?(ctx.report) ->
        [{:blocked, "Avatar of Fire prevents Essence Drain from dealing chaos damage over time."}]

      ctx.report.blockers[:chaos_damage] ->
        [{:blocked, hd(ctx.report.blockers.chaos_damage)}]

      Enum.any?(ctx.recipe.steps, &ctx.skills[&1.skill].no_chaos) ->
        [{:blocked, "A linked support prevents chaos damage on a required spell."}]

      ctx.report.goal_warnings[:chaos_damage] ->
        [{:conditional, "If Avatar of Fire is active, it prevents the chaos damage over time required here."}]

      true ->
        []
    end
  end

  def check(:aim, ctx) do
    origin = if projected?(ctx), do: "the target location", else: "your position"
    [{:conditional, "Cast while the projectile is still in flight. If you miss, the nova starts at #{origin}."}]
  end

  def check(:self_nova, ctx) do
    if projected?(ctx) do
      [{:blocked, "Astral Projection casts Ice Nova at the target location instead of centring it on you."}]
    else
      []
    end
  end

  def check(:totem, ctx) do
    if Enum.any?(ctx.input.passives, fn {_, node} ->
         node.source["stats"]["totem_only_uses_skill_when_owner_attacks"] == 1
       end) do
      case ctx[:totem_director] || projectile_attack(ctx) do
        nil ->
          [
            {:blocked,
             "Cannons, Ready! requires an attack projectile before the totem can act. Add a usable projectile attack to this set."}
          ]

        name ->
          [
            {:conditional,
             "Cannons, Ready! requires you to fire an attack projectile. Use #{name} after placing the totem."}
            | totem_cost(ctx)
          ]
      end
    else
      totem_cost(ctx)
    end
  end

  def check(:aftershock, ctx) do
    if ctx.skills["SkillGemEarthquake"].stats["ground_effects_cannot_trigger"] == 1 do
      [{:blocked, "Persistent Ground prevents the totem from triggering Earthquake’s ground effect."}]
    else
      [{:conditional, "The slam must overlap fresh Jagged Ground before Earthquake’s own aftershock."}]
    end
  end

  def check(:volcanic, ctx) do
    cond do
      Map.get(ctx.report.totals, :fire_spell_chaos, 0) <= 0 ->
        spell_hit(ctx, "SkillGemVolcano", :fire_damage)

      Hit.fire_only?(ctx.report) ->
        [{:blocked, "Blackflame Covenant converts Volcano to chaos. Avatar of Fire prevents that damage."}]

      ctx.report.blockers[:chaos_damage] ->
        [{:blocked, hd(ctx.report.blockers.chaos_damage)}]

      ctx.skills["SkillGemVolcano"].no_chaos ->
        [{:blocked, "Pure Brutality prevents Volcano’s converted chaos damage."}]

      ctx.report.goal_warnings[:chaos_damage] ->
        [
          {:conditional,
           "Blackflame Covenant converts Volcano to chaos. If Avatar of Fire is active, it prevents that damage."}
        ]

      true ->
        [{:note, "Blackflame Covenant changes the spell’s fire damage to chaos. Check the attack separately."}]
    end
  end

  def check(:impact, ctx) do
    element(ctx, "SkillGemRollingMagma", :fire_damage) ++
      [{:conditional, "Only a bounce that lands on the volcano while it is active triggers the extra spray."}]
  end

  def check(:slam_overlap, ctx) do
    [_, slam] = ctx.recipe.steps
    id = ctx.skills[slam.skill].id
    [effect | _] = ctx.input.scaling[id]["effects"]

    if "Slam" in (effect["active_skill"]["types"] || []) do
      [{:conditional, "The slam must overlap the active volcano. Its projectiles and aftershocks are not counted."}]
    else
      [{:blocked, "This attack has no verified slam to trigger Volcano."}]
    end
  end

  def check(:marked, _) do
    [
      {:conditional,
       "Both gouges need to hit the same enemy while the Mark is active. Check which enemy Pounce marked."}
    ]
  end

  def check(:wall, ctx) do
    [_, shot] = ctx.recipe.steps
    skill = ctx.skills[shot.skill]

    if Evidence.projectile_attack?(ctx.input.scaling[skill.id]["effects"], :player) do
      element(ctx, shot.skill, :fire_damage) ++
        [{:conditional, "Only projectiles crossing an active wall gain its bonus. Check their path to the target."}]
    else
      [{:blocked, "The chosen attack has no verified projectile to fire through Flame Wall."}]
    end
  end

  def check(:flurry_shock, ctx) do
    case cooldown(ctx.skills["SkillGemTempestFlurry"]) do
      nil -> ailment(ctx, "SkillGemTempestFlurry", :shock)
      {support, _} -> [{:blocked, "#{support} adds a cooldown. Tempest Flurry cannot reach its rapid fourth use."}]
    end
  end

  def check(:power, ctx) do
    if ctx.skills["SkillGemFallingThunder"].stats["cannot_consume_power_frenzy_endurance_charges"] == 1 do
      [{:blocked, "Charge Inhibitor stops Falling Thunder spending the Power Charge."}]
    else
      charge(ctx, :power) ++
        [{:note, "Siphoning Strike consumes Shock and cannot inflict it. Start each cycle with a fresh Shock."}]
    end
  end

  def check(:ready_stance, _) do
    [
      {:conditional,
       "Wait for the stance before using Charged Slash. Blood Stance and Sand Stance both count as Ready Stance."}
    ]
  end

  # Only the support itself can put its parent skill on cooldown. A
  # secondary effect may have a separate timer (for example Doom Blast).
  @timers %{
    "SupportHourglassPlayer" => "Hourglass",
    "SupportExpansePlayer" => "Expanse",
    "SupportNovaProjectilesTwoPlayer" => "Burst Nova",
    "SupportBreachlordsAmalgam" => "Breachlord’s Amalgam",
    "SupportZarokhsRevoltPlayer" => "Zarokh’s Revolt",
    "SupportZarokhPlayer" => "Zarokh’s Refrain",
    "SupportHayoxisBindingPlayer" => "Hayoxi’s Fulmination"
  }

  def timer(supports, passives) do
    Enum.find_value(supports, fn effect ->
      with %{cooldown_ms: ms, stored_uses: stock} <- SupportStats.timer(effect) do
        extra =
          Enum.sum_by(passives, fn {_, node} ->
            node.source["stats"][CombatStats.key(:extra_cooldown_uses)] || 0
          end)

        %{name: Map.get(@timers, effect["id"], "Linked support"), seconds: ms / 1_000, uses: stock + extra}
      else
        _ -> nil
      end
    end)
  end

  defp cooldown(%{timer: nil}), do: nil
  defp cooldown(%{timer: timer}), do: {timer.name, timer.seconds}

  def recharge(skill, totals) do
    if timer = skill.timer do
      recovery =
        max(
          1,
          100 + Map.get(totals, :cooldown, 0) +
            Map.get(skill.stats, SupportStats.key(:recovery), 0) +
            Map.get(skill.stats, SupportStats.key(:cooldown_speed), 0)
        )

      speed = max(1, 100 + Map.get(skill.stats, SupportStats.key(:recovery_final), 0))
      stock = timer.uses + Map.get(skill.stats, SupportStats.key(:extra_uses), 0)
      stored = if skill.stats[SupportStats.key(:double_uses)] == 1, do: stock * 2, else: stock

      %{support: timer.name, seconds: timer.seconds * 100 / recovery * 100 / speed, stored: stored}
    end
  end

  # A manually fired projectile on the active set can come from an
  # existing skill. Projectiles fired by the totem itself do not count.
  defp projectile_attack(ctx) do
    main = ctx.input.equipment.items["main" <> ctx.input.weapon_set]
    ammo? = is_nil(main) or Evidence.allows_ammo?(main.implicits)

    if ctx.report.totals[:no_projectile_attacks] != 1 do
      Enum.find_value(ctx.input.skills, fn row ->
        skill = ctx.skills[Path.basename(row.id)]
        effects = ctx.input.scaling[skill.id]["effects"]

        if skill.weapon in [:matched, :unrestricted] and Evidence.projectile_attack?(effects, :player, ammo?) and
             is_nil(Yap.Calculations.SkillRole.prerequisite(skill.stats)) and
             Yap.Calculations.SkillRole.links_present?(ctx.input, row) do
          skill.name
        end
      end)
    end
  end

  defp totem_cost(ctx) do
    if ctx.report.totals[:ancestral_bond] == 1 do
      price = Yap.Calculations.Mechanics.Totems.price()

      [
        {:conditional,
         "Ancestral Bond reserves #{price} Spirit per totem before reservation efficiency. Check your limit and remaining Spirit before placing another."}
      ]
    else
      []
    end
  end

  def charge_redirect(passives) do
    ids = Enum.map(passives, fn {_, node} -> node.id end)

    cond do
      "passive_keystone_conduit" in ids -> :conduit
      "passive_keystone_resonance" in ids -> :resonance
      true -> nil
    end
  end

  def charge(%{input: input}, type), do: charge(charge_redirect(input.passives), type)
  def charge(nil, _), do: []

  def charge(:conduit, _) do
    [{:blocked, "Conduit gives the Charge to nearby allies. You cannot spend it yourself."}]
  end

  def charge(:resonance, :power) do
    [{:blocked, "Resonance turns the Power Charge from Siphoning Strike into an Endurance Charge."}]
  end

  def charge(:resonance, :frenzy) do
    [{:blocked, "Resonance turns the Frenzy Charge into a Power Charge."}]
  end

  defp projected?(ctx), do: ctx.skills["SkillGemIceNova"].stats["nova_skills_cast_at_target_location"] == 1

  def melee?(stats), do: stats["support_retreating_assault_melee_damage_+%_final"] != -100
  def projectile?(stats), do: stats["support_advancing_assault_projectile_damage_+%_final"] != -100

  defp payoff(variant, skill) do
    cond do
      variant in [:power, :ready] and not projectile?(skill.stats) ->
        [{:blocked, "Pursuit removes the projectile damage this use of #{skill.name} needs."}]

      variant in [:slam, :slash] and not melee?(skill.stats) ->
        [{:blocked, "Retreat removes the melee damage this use of #{skill.name} needs."}]

      true ->
        []
    end
  end

  # A burst, strike or nova can still hit after conversion. The source
  # of an ailment must separately supply the type that inflicts it.
  defp hit(ctx, key, damage) do
    if Hit.fire_only?(ctx.report) do
      element(ctx, key, :fire_damage) ++
        [{:note, "Avatar of Fire converts part of the hit to fire. Only fire damage can be dealt."}]
    else
      element(ctx, key, damage)
    end
  end

  defp spell_hit(ctx, key, damage) do
    issues = hit(ctx, key, damage)

    if Keyword.has_key?(issues, :blocked) and remaining_hit?(ctx, key) do
      [{:note, "#{ctx.skills[key].name} can still hit with non-elemental damage. Its base element is blocked."}]
    else
      issues
    end
  end

  defp remaining_hit?(ctx, key) do
    skill = ctx.skills[key]
    verified = Requirements.assess(ctx.input, ctx.report.requirements.passives).verified_totals

    with [main | _] <- ctx.input.scaling[skill.id]["effects"] do
      SkillRole.spell_damage?(SkillRole.spell_sources(main, :hit), skill.stats, verified)
    else
      _ -> false
    end
  end

  defp element(ctx, key, damage) do
    skill = ctx.skills[key]

    cond do
      ctx.report.blockers[damage] ->
        [{:blocked, hd(ctx.report.blockers[damage])}]

      skill.stats["deal_no_elemental_damage"] == 1 ->
        [{:blocked, "Pure Brutality prevents #{skill.name} from dealing elemental damage."}]

      ctx.report.goal_warnings[damage] ->
        [{:conditional, hd(ctx.report.goal_warnings[damage])}]

      true ->
        []
    end
  end

  # Check the skill that must inflict the ailment. A prohibition on
  # its consumer (including the Herald's own bolts) is harmless.
  defp ailment(ctx, key, ailment) do
    {name, restriction, never} =
      case ailment do
        :shock -> {"Shock", :shock, "never_shock"}
        :freeze -> {"Freeze", :chill, "never_freeze"}
      end

    skill = ctx.skills[key]
    prohibited = [never, "cannot_inflict_elemental_ailments", "active_skill_never_freeze_shock_ignite"]

    conditions =
      cond do
        ctx.report.blockers[restriction] ->
          [{:blocked, hd(ctx.report.blockers[restriction])}]

        Enum.any?(prohibited, &(skill.stats[&1] == 1)) ->
          [{:blocked, "A support prevents #{skill.name} from inflicting #{name}."}]

        ailment == :freeze and ctx.report.totals[:no_immobilise] == 1 ->
          immobilisation(ctx.report, "Freeze")

        ctx.report.goal_warnings[restriction] ->
          [{:conditional, hd(ctx.report.goal_warnings[restriction])}]

        ailment == :freeze ->
          [{:conditional, "Reach the enemy’s Freeze threshold first. A boss may need several volleys."}]

        true ->
          [{:conditional, "Confirm that #{skill.name} actually inflicts Shock before relying on the next step."}]
      end

    with false <- Keyword.has_key?(conditions, :blocked),
         nil <- Hit.alternative(ctx, key, ailment) do
      source(ctx, key, name) ++ conditions
    else
      true -> conditions
      issue -> [issue | conditions]
    end
  end

  def immobilisation(report, name) do
    if Report.provisional?(report, :no_immobilise) do
      [{:conditional, "Check The Prisoner’s Manacles. If active, they prevent #{name}."}]
    else
      [{:blocked, "The Prisoner’s Manacles prevent #{name}."}]
    end
  end

  defp source(ctx, key, name) do
    dragons = ctx.report.totals[:three_dragons] == 1
    requirements = source(ctx, key, name, dragons)

    if dragons and Report.provisional?(ctx.report, :three_dragons) and Keyword.has_key?(requirements, :blocked) do
      [{:conditional, "This source of #{name} needs The Three Dragons to be inactive."} | source(ctx, key, name, false)]
    else
      requirements
    end
  end

  defp source(ctx, key, name, dragons) do
    [type | _] = Hit.sources(ctx.recipe.id, dragons)
    limits = element(ctx, key, Hit.damage_goal(type))
    skill = ctx.skills[key]

    cond do
      Hit.fire_only?(ctx.report) and type != "fire" ->
        [{:blocked, "Avatar of Fire prevents the #{type} damage #{skill.name} needs for #{name}."}]

      Keyword.has_key?(limits, :blocked) ->
        limits

      message = Hit.conversion(ctx, key, type, name) ->
        [{:conditional, message} | limits]

      Hit.missing?(ctx, key, type) ->
        source = if dragons, do: "With The Three Dragons, ", else: ""

        [
          {:blocked,
           "#{source}#{skill.name} needs a source of #{type} damage for #{name}. This weapon cannot supply it."}
        ]

      dragons ->
        [
          {:conditional, "With The Three Dragons, check that #{skill.name} deals #{type} damage for #{name}."}
          | limits
        ]

      true ->
        limits
    end
  end
end
