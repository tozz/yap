defmodule Yap.Calculations.Mechanics.SupportPool do
  @moduledoc """
  Identify support candidates on a reviewed export. A catalogue suggestion
  is evidence of a pairing, not permission to ignore its trigger, a blocked
  damage type or a special cost. General links require a recognised effect
  in addition to the socket's own compatibility test.
  """

  alias Yap.Calculations.Mechanics.{SkillHit, Starters, SupportStats, Values}

  # Shared effects can also benefit skills whose exported suggestion list
  # omits the family entirely. Resolve tiers from the installed records.
  @common ~w(MartialTempo MartialTempoTwo ArcaneTempo ArcaneTempoTwo Inspiration InspirationTwo
             Persistence PersistenceTwo Ingenuity IngenuityTwo MagnifiedEffect MagnifiedEffectTwo
             ChaosMastery PhysicalMastery LightningMastery MinionMastery FireMastery ColdMastery
             AncestralUrgency AncestralUrgencyTwo Bidding BiddingTwo FeedingFrenzy FeedingFrenzyTwo
             CloseCombat CloseCombatTwo Heft PrimalArmament PrimalArmamentTwo ElementalPenetration
             Overpower OverpowerTwo Rage RageTwo RageThree CullingStrike CullingStrikeTwo
             Acceleration Blind Maim SwiftAffliction SwiftAfflictionTwo FocusedCurse Profusion ProfusionTwo
             HardyTotems HardyTotemsTwo NimbleReload ElementalArmy LastGasp)
  @ordinary Enum.map(@common, &("SupportGem" <> &1))
  @exact %{
    1 => {"SupportGemUhtredsExodus", :solo_rank, 3},
    2 => {"SupportGemUhtredsOmen", :pair_rank, 2},
    3 => {"SupportGemUhtredsAugury", :trio_rank, 2}
  }

  @blocked ~w(base_deal_no_damage supported_skill_is_triggered minions_deal_no_damage
              base_skill_cost_life_instead_of_mana_% grenade_only_detonate_from_detonators
              ground_effects_cannot_trigger active_skill_cannot_manually_reload
              support_double_number_of_cooldown_uses cannot_inflict_decay skill_unusable_until_moved_X_distance
              supported_skill_is_disabled base_skill_is_sealed_skill)
  @kill [
    "Glorious Carnage",
    "Behead",
    "Bounty",
    "Tear",
    "Innervate",
    "Fiery Death",
    "Thrill of the Kill",
    "Bursting Plague",
    "Ice Bite",
    "Herald of Blood",
    "Death Eater"
  ]
  @poison ["Deadly Poison", "Bursting Plague", "Corrosion"]
  @immobilise ["Stun", "Freeze", "Electrocute", "Pin"]
  @attunements %{
    "Fire Attunement" => {"Fire", "non_skill_base_all_damage_%_to_gain_as_fire"},
    "Cold Attunement" => {"Cold", "non_skill_base_all_damage_%_to_gain_as_cold"},
    "Lightning Attunement" => {"Lightning", "non_skill_base_all_damage_%_to_gain_as_lightning"},
    "Chaos Attunement" => {"Chaos", "non_skill_base_all_damage_%_to_gain_as_chaos"}
  }
  @ranks for field <- ~w(physical_rank lightning_rank fire_rank cold_rank chaos_rank minion_rank)a,
             do: SupportStats.key(field)

  def keys(gem, preferences, limit) do
    special = for {count, {key, _, _}} <- @exact, count == limit, do: key
    Enum.uniq(preferences ++ (gem["recommended"] || []) ++ @ordinary ++ special)
  end

  def read(key, %{"kind" => "support", "spirit" => nil} = gem, [main | _] = parts) do
    if SupportStats.provider?(key, gem, parts) and not SupportStats.pool_loss?(main) and
         is_nil(SupportStats.timer(main)) do
      stats = Values.constants(main)
      cost = SupportStats.cost_multiplier(main)

      if is_integer(cost) and cost > 0 and not Enum.any?(@blocked, &positive?(stats, &1)) do
        %{id: key, families: gem["families"], stats: stats, cost: cost, tier: gem["level"], lineage: gem["lineage"]}
      end
    end
  end

  def read(_, _, _), do: nil

  def host(gem, primary, effects, flags) do
    types = Enum.uniq(gem["tags"] ++ Enum.flat_map(gem["parts"], & &1["types"]))
    attack = "Attack" in types
    # A buff can launch an attack on a separate trigger. Faster attacks
    # on the buff cannot speed up the trigger or its cooldown.
    primary_types = hd(gem["parts"])["types"]
    triggered = "Spell" in primary_types and "Buff" in primary_types and "Attack" not in primary_types
    hit = "Hit" in types
    persistent = "Persistent" in types
    companion_hit = "Companion" in types and Enum.any?(gem["parts"], &("Hit" in &1["minions"]))

    damage = SkillHit.damage(primary, effects)

    # Plaguefinger can make elemental weapon rolls a gear target. An
    # actual weapon has to supply that damage after conversion.
    elemental_target =
      is_nil(effects[:weapon_damage]) and (flags.elemental or effects[:other_elements] == true) and
        not positive?(effects, :no_elemental_damage) and not positive?(effects, :elemental_to_chaos)

    Map.merge(flags, %{
      types: types,
      attack: attack,
      attack_speed: attack and not triggered,
      hit: hit,
      companion_hit: companion_hit,
      damage: damage,
      physical: "physical" in damage,
      elemental: SkillHit.elemental?(damage) or elemental_target,
      shock: SkillHit.shock?(primary, damage, effects),
      freeze: SkillHit.freeze?(damage, effects),
      ignite: SkillHit.ignite?(damage, effects),
      persistent: persistent,
      effects: effects,
      recommended: gem["recommended"] || []
    })
  end

  defp positive?(stats, id), do: Map.get(stats, id, 0) > 0

  def grade(host, %{id: key} = link, gem, preferred) do
    cond do
      Enum.any?(link.families, &(&1 in host.exclude)) ->
        nil

      link.lineage ->
        exact(host, link)

      link.tier > host.tier ->
        nil

      preferred and "Perpetual Charge" in link.families and "ConsumesCharges" in host.types and
        positive?(link.stats, "charge_skip_consume_chance_%") and host.charges ->
        35

      Starters.unsuitable?(gem, host.effects) ->
        nil

      not allowed?(host, link) ->
        nil

      true ->
        suggested = key in host.recommended

        case merit(link, host, suggested, preferred) do
          n when is_integer(n) and n > 0 ->
            n + if(suggested, do: 3, else: 0) + if(preferred, do: 1, else: 0)

          _ ->
            nil
        end
    end
  end

  # These three Lineage gems give no ranks at other link counts. Only
  # consider one on the main damage skill, and never assume a rare find
  # while levelling or playing solo self-found.
  defp exact(%{trade: true, lead: true, hit: true, limit: limit}, %{id: id, stats: stats, cost: 100}) do
    with {^id, field, n} <- @exact[limit],
         true <- stats == %{SupportStats.key(field) => n} do
      86
    else
      _ -> nil
    end
  end

  defp exact(_, _), do: nil

  defp allowed?(host, link) do
    stats = link.stats
    families = link.families

    cond do
      host.boss and Enum.any?(families, &(&1 in @kill)) ->
        false

      "GainsStages" in host.types and host.persistent and
          not Enum.any?(families, &(&1 in ["Maim", "Blind", "Increased Area of Effect", "Cooldown Recovery"])) ->
        false

      host.critical and positive?(stats, "global_cannot_crit") ->
        false

      positive?(stats, "cannot_inflict_elemental_ailments") ->
        false

      positive?(stats, "deal_no_elemental_damage") or positive?(stats, "base_deal_no_chaos_damage") ->
        false

      "Minion Pact" in families ->
        host.summon and "Minion" not in host.types

      "Feeding Frenzy" in families ->
        not host.protect_minions

      "Escalating Poison" in families ->
        host.stacks and not positive?(host.effects, :lethal)

      Enum.any?(families, &(&1 in @poison)) ->
        host.poison

      "Brutality" in families ->
        not host.elemental and not host.all_hits

      "Elemental Armament" in families ->
        host.elemental

      "Glorious Carnage" in families ->
        not host.boss and "CanGainGlory" in host.types

      Enum.any?(families, &(&1 in @immobilise)) ->
        not positive?(host.effects, :no_immobilise)

      true ->
        true
    end
  end

  # Utility values order otherwise legal choices. They are never exposed
  # as damage, nor do they go into the passive or equipment calculators.
  defp merit(%{stats: s, families: families} = link, h, suggested, preferred) do
    cond do
      positive?(s, "attack_speed_+%") and h.attack_speed ->
        42 + s["attack_speed_+%"]

      positive?(s, "base_cast_speed_+%") and not h.persistent ->
        40 + s["base_cast_speed_+%"]

      s["support_inspiration_cost_+%_final"] in [-30, -40] and not h.persistent ->
        -div(s["support_inspiration_cost_+%_final"], 2)

      positive?(s, "support_cooldown_reduction_cooldown_recovery_+%") ->
        36 + div(s["support_cooldown_reduction_cooldown_recovery_+%"], 2)

      positive?(s, "chance_to_gain_1_more_charge_%") and "GeneratesCharges" in h.types and h.charges ->
        49 + link.tier

      positive?(s, "support_more_duration_skill_effect_duration_+%_final") ->
        33 + div(s["support_more_duration_skill_effect_duration_+%_final"], 2)

      "AppliesCurse" in h.types and s["support_focus_curse_curse_delay_+%_final"] == -50 ->
        56

      positive?(s, "base_skill_area_of_effect_+%") ->
        if(h.boss, do: 15, else: 37) + div(s["base_skill_area_of_effect_+%"], 3)

      "Mastery" in families and Enum.any?(@ranks, &positive?(s, &1)) ->
        53

      positive?(s, "support_attack_skills_elemental_damage_+%_final") and h.elemental ->
        34 + s["support_attack_skills_elemental_damage_+%_final"]

      positive?(s, "base_penetrate_elemental_resistances_%") and h.elemental and h.hit and not h.poison ->
        45

      positive?(s, "support_heft_maximum_physical_damage_+%_final") and h.physical ->
        44

      positive?(s, "support_close_combat_attack_damage_+%_final_from_distance") and "Melee" in h.types and not h.poison ->
        26 + s["support_close_combat_attack_damage_+%_final_from_distance"]

      positive?(s, "gain_x_rage_on_melee_hit") and h.hit and h.attack ->
        32 + link.tier

      positive?(s, "support_overpower_hit_damage_stun_multiplier_+%_final") and (h.hit or h.companion_hit) and not h.pin ->
        22 + link.tier

      positive?(s, "support_swift_affliction_damaging_ailment_effect_+%_final") and
          (h.poison or "DamageOverTime" in h.types) ->
        47 + link.tier

      positive?(s, "summon_totem_cast_speed_+%") ->
        36 + link.tier

      positive?(s, "support_totem_life_+%_final") and "SummonsTotem" in h.types ->
        41 + link.tier

      positive?(s, "minion_elemental_resistance_%") and "CreatesMinion" in h.types ->
        if h.boss, do: 43, else: 28

      positive?(s, "support_last_gasp_duration_ms") and "CreatesMinion" in h.types and h.persistent ->
        34

      positive?(s, "reload_speed_+%") and crossbow?(h) ->
        56

      positive?(s, "support_command_skill_damage_+%_final") ->
        42 + link.tier

      positive?(s, "feeding_frenzy_minion_damage_+%_final") and (suggested or preferred) ->
        39 + link.tier

      positive?(s, "base_projectile_speed_+%") and map_size(s) == 1 ->
        35

      positive?(s, "culling_strike_vs_rare_or_unique_enemy") and (h.hit or h.companion_hit) ->
        if(h.boss, do: 22, else: 13) + link.tier

      positive?(s, "maim_on_hit_%") and (h.hit or h.companion_hit) ->
        13

      positive?(s, "blind_on_hit_vs_enemies_on_full_life") and (h.hit or h.companion_hit) and not h.boss ->
        14

      not suggested and not preferred ->
        nil

      preferred and positive?(s, "support_catalysing_elements_triggers_elemental_discharge") ->
        74

      preferred and not h.boss and positive?(s, "number_of_additional_projectiles") ->
        59

      preferred and s["support_minion_defensive_stance_minion_damage_taken_+%_final"] == -35 ->
        51

      "Deadly Poison" in families and h.poison and positive?(s, "support_deadly_poison_poison_effect_+%_final") ->
        59 + link.tier

      "Escalating Poison" in families and h.stacks and positive?(s, "number_of_additional_poison_stacks") ->
        52

      "Arcane Surge" in families and positive?(s, "support_arcane_surge_base_duration_ms") and
          positive?(s, "support_arcane_surge_gain_buff_on_%_of_maximum_mana_use_threshold") ->
        47

      "Minion Pact" in families and positive?(s, "support_minion_pact_damage_+%_final") and
          positive?(s, "support_minion_pact_user_life_%_removed_from_nearby_minion") ->
        62

      "Controlled Destruction" in families and positive?(s, "support_controlled_destruction_spell_damage_+%_final") ->
        55

      positive?(s, "non_skill_base_all_damage_%_to_gain_as_physical") and h.physical and not h.elemental ->
        42

      positive?(s, "support_melee_physical_damage_+%_final") and h.physical and not h.rapid ->
        35

      positive?(s, "support_slow_cast_spell_damage_+%_final") and not h.rapid ->
        34

      positive?(s, "support_no_fear_damage_+%_final_per_second_up_to_30%") and not h.rapid ->
        27 + link.tier

      h.ignite and
          (positive?(s, "support_ignition_chance_to_ignite_+%_final") or
             positive?(s, "ignite_duration_+%")) ->
        57 + link.tier

      (h.shock and positive?(s, "support_conduction_chance_to_shock_+%_final")) or
          (h.freeze and
             (positive?(s, "support_hypothermia_hit_damage_freeze_multiplier_+%_final") or
                positive?(s, "freeze_duration_+%"))) ->
        51 + link.tier

      positive?(s, "gain_X_glory_when_an_enemy_is_killed") and preferred and not h.boss ->
        45

      positive?(s, "chance_%_to_create_additional_remnant") ->
        28 + link.tier

      positive?(s, "support_ancestral_call_strike_is_ancestral_boosted") and not h.boss ->
        30 + link.tier

      positive?(s, "always_pierce") and not h.boss ->
        28

      attuned?(families, h, s) ->
        35

      true ->
        specific(s, h)
    end
  end

  # Consider these effects only when the export or a checked sequence
  # recommends the particular pairing. Keep the condition on the action
  # that can trigger the effect, even on skills with several parts.
  defp specific(s, h) do
    cond do
      "Slam" in h.types and h.hit and positive?(s, "slam_aftershock_chance_%") ->
        62

      "Channel" in h.types and positive?(s, "support_chanelling_damage_+%_final_per_second_channelling") and
          positive?(s, "support_channelling_damage_cap") ->
        44 + s["support_chanelling_damage_+%_final_per_second_channelling"]

      "Channel" in h.types and positive?(s, "support_steadfast_stun_threshold_+%_final_while_channelling") ->
        45

      "Grenade" in h.types and s["grenade_skill_does_not_bounce_off_ground"] == 1 ->
        if positive?(s, "grenade_hit_damage_+%_final_per_500_ms_stopped_cap"), do: 53, else: 33

      crossbow?(h) and positive?(s, "crossbow_attack_%_chance_to_not_consume_ammo") and
          not Map.has_key?(s, "support_ammo_conservation_crossbow_reload_speed_+%_final") ->
        46

      crossbow?(h) and positive?(s, "support_damage_+%_final_per_crossbow_bolt_reloaded_in_past_4_seconds") ->
        51

      crossbow?(h) and positive?(s, "support_damage_+%_final_per_crossbow_bolt_reloaded_in_past_8_seconds") ->
        48

      h.charges and "ConsumesCharges" in h.types and positive?(s, "chance_%_to_double_effect_of_removing_charges") ->
        52

      h.poison and h.physical and positive?(s, "armour_break_for_%_of_poison_damage_over_poison_duration") ->
        42

      h.critical and not positive?(h.effects, :no_critical_hits) and h.hit and
          positive?(s, "apply_X_stacks_of_critical_weakness_on_hit_vs_enemies_on_full_life") ->
        53

      h.hit and h.boss and positive?(s, "support_executioner_damage_vs_enemies_on_low_life_+%_final") ->
        42

      h.hit and h.boss and positive?(s, "support_area_concentrate_area_damage_+%_final") ->
        54

      h.attack and not h.poison and "RangedAttack" in h.types and
          positive?(s, "support_far_combat_attack_damage_+%_final_from_distance") ->
        29 + s["support_far_combat_attack_damage_+%_final_from_distance"]

      not h.boss and "CreatesGroundEffect" in h.types and
          positive?(s, "support_ground_effect_radius_+%_final_per_second") ->
        47

      not h.boss and not h.rapid and positive?(s, "base_number_of_additional_fissures") ->
        52

      "TargetsDestructibleCorpses" in h.types and positive?(s, "base_chance_to_not_consume_corpse_%") ->
        47

      positive?(s, "support_increased_armour_break_armour_break_amount_+%_final") ->
        52

      true ->
        nil
    end
  end

  defp crossbow?(h), do: "CrossbowAmmoSkill" in h.types or "CrossbowSkill" in h.types

  defp attuned?([family], host, stats) when is_map_key(@attunements, family) do
    {type, stat} = @attunements[family]

    # Elemental Attunements halve the other two elements. A matching
    # tag alone says nothing about the rolls on the equipped weapon.
    case type do
      "Chaos" ->
        type in host.types and positive?(stats, stat) and not positive?(host.effects, :only_fire)

      element ->
        wanted = String.downcase(element)

        element in host.types and positive?(stats, stat) and wanted in host.damage and
          not SkillHit.elemental?(List.delete(host.damage, wanted))
    end
  end

  defp attuned?(_, _, _), do: false
end
