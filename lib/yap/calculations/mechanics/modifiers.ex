defmodule Yap.Calculations.Mechanics.Modifiers do
  @moduledoc """
  Canonical contributions for passive stats and equipment. The solver
  reads the compact keys. The catalogue and calculation evidence use the
  same operations, conditions and units when explaining each contribution.
  """
  alias Yap.Calculations.{Rules, WeaponDamage}
  alias Yap.Calculations.Mechanics.{Conversion, Facts, Totems, Uses}

  @stats %{
    "base_strength" => [:str],
    "base_dexterity" => [:dex],
    "base_intelligence" => [:int],
    "base_strength_and_dexterity" => [:str, :dex],
    "base_strength_and_intelligence" => [:str, :int],
    "base_dexterity_and_intelligence" => [:dex, :int],
    "additional_all_attributes" => [:str, :dex, :int],
    "base_all_attributes" => [:str, :dex, :int],
    "strength_+%" => [:str_percent],
    "dexterity_+%" => [:dex_percent],
    "intelligence_+%" => [:int_percent],
    "all_attributes_+%" => [:str_percent, :dex_percent, :int_percent],
    "gemling_all_attributes_+%_final" => [:final_attributes],
    "gemling_double_basic_attribute_bonuses" => [:double_attribute_bonus],
    "keystone_hollow_palm_technique" => [:hollow_palm],
    "keystone_arcane_archery" => [:arcane_archery],
    "keystone_lord_of_the_wilds" => [:lord_of_wilds],
    "can_equip_staff_with_focus" => [:staff_focus],
    "focus_mod_effect_+%" => [:focus_effect],
    "quiver_mod_effect_+%" => [:quiver_effect],
    "equipped_jewellery_effect_of_bonuses_+%" => [:jewellery_effect],
    "ascendancy_hand_wraps" => [:hand_wraps],
    "cannot_use_non_normal_body_armour" => [:normal_body_only],
    "minions_get_amulet_stats_instead_of_you" => [:minion_amulet],
    "keystone_fire_spells_become_chaos_spells" => [:fire_spell_chaos],
    "base_maximum_life" => [:life],
    "X_life_per_4_dexterity" => [:life_per_four_dex],
    "evasion_+%_per_10_intelligence" => [:evasion_per_ten_int],
    "evasion_rating_+_per_1_armour_on_gloves" => [:evasion_per_glove_armour],
    "evasion_rating_+_per_1_helmet_energy_shield" => [:evasion_per_helmet_shield],
    "armour_+_per_1_boots_energy_shield" => [:armour_per_boot_shield],
    "energy_shield_+_per_8_helmet_armour" => [:shield_per_eight_helmet_armour],
    "maximum_energy_shield_+1_per_x_body_armour_evasion_rating" => [:body_evasion_per_shield],
    "gain_%_life_from_body_es" => [:body_shield_as_life],
    "maximum_life_+%" => [:life_percent],
    "titan_maximum_life_+%_final" => [:final_life],
    "oracle_maximum_life_+%_final" => [:final_life],
    "maximum_life_%_to_convert_to_maximum_energy_shield" => [:life_to_shield],
    "life_regeneration_rate_+%" => [:life_regen],
    "maximum_mana_+%" => [:mana_percent],
    "mana_regeneration_rate_+%" => [:mana_regen],
    "block_chance_+%" => [:block_chance],
    "stun_threshold_+%" => [:stun_threshold],
    "ailment_threshold_+%" => [:ailment_threshold],
    "physical_damage_reduction_rating_+%" => [:armour_percent],
    "base_physical_damage_reduction_rating" => [:armour],
    "base_physical_damage_reduction_rating_no_display" => [:armour],
    "armour_+_from_%_strength_requirements_from_boots_gloves_helmets" => [:armour_from_strength_requirements],
    "body_armour_grants_x_base_fire_damage_resistance_%" => [:body_fire],
    "body_armour_grants_x_maximum_life_+%" => [:body_life_percent],
    "body_armour_grants_x_strength_+%" => [:body_strength_percent],
    "body_armour_+%" => [:body_armour_percent],
    "ascendancy_titan_damage_reduction_rating_from_body_armour_+%_final" => [:body_armour_final],
    "body_armour_evasion_rating_+%" => [:body_evasion_percent],
    "maximum_energy_shield_from_body_armour_+%" => [:body_shield_percent],
    "energy_shield_from_helmet_+%" => [:helmet_shield_percent],
    "energy_shield_from_focus_+%" => [:focus_shield_percent],
    "shield_armour_evasion_energy_shield_+%" => [:shield_defences_percent],
    "armour_evasion_energy_shield_+%_while_wielding_quarterstaff" => [:quarterstaff_defences_percent],
    "witchhunter_armour_evasion_+%_final" => [:armour_evasion_final],
    "double_evasion_rating_from_gloves_helmets_boots" => [:double_outer_evasion],
    "halve_evasion_rating_from_body" => [:halve_body_evasion],
    "ascendancy_beidats_hand_energy_shield_+_per_X_maximum_life" => [:shield_per_life],
    "evasion_rating_%_to_gain_as_armour" => [:evasion_as_armour],
    "base_evasion_rating" => [:evasion],
    "base_maximum_energy_shield" => [:shield],
    "maximum_energy_shield_+%" => [:shield_percent],
    "evasion_rating_+%" => [:evasion_percent],
    "evasion_and_physical_damage_reduction_rating_+%" => [:armour_percent, :evasion_percent],
    "global_armour_evasion_energy_shield_+%" => [:armour_percent, :evasion_percent, :shield_percent],
    "maximum_life_mana_and_energy_shield_+%" => [:life_percent, :mana_percent, :shield_percent],
    "base_spirit" => [:spirit],
    "spirit_+%" => [:spirit_percent],
    "base_spirit_reservation_efficiency_+%" => [:reservation],
    "reservation_efficiency_+%_of_herald_skills" => [:herald_efficiency],
    "base_fire_damage_resistance_%" => [:fire],
    "base_cold_damage_resistance_%" => [:cold],
    "base_lightning_damage_resistance_%" => [:lightning],
    "base_resist_all_elements_%" => [:fire, :cold, :lightning],
    "base_chaos_damage_resistance_%" => [:chaos],
    "damage_+%" => [:generic_damage],
    "attack_damage_+%" => [:attack_damage],
    "attack_area_damage_+%" => [:attack_area_damage],
    "area_damage_+%" => [:area_damage],
    "dagger_damage_+%" => [:dagger_damage],
    "damage_+%_with_one_handed_weapons" => [:one_handed_damage],
    "damage_+%_with_one_handed_melee_weapons" => [:one_handed_melee_damage],
    "damage_while_dual_wielding_+%" => [:dual_attack_damage],
    "non_skill_base_all_damage_%_to_gain_as_chaos_with_attacks" => [:attack_as_chaos],
    "non_skill_base_all_damage_%_to_gain_as_chaos" => [:extra_chaos],
    "non_skill_base_all_damage_%_to_gain_as_physical" => [:extra_physical],
    "non_skill_base_all_damage_%_to_gain_as_fire" => [:extra_fire],
    "non_skill_base_all_damage_%_to_gain_as_cold" => [:extra_cold],
    "non_skill_base_all_damage_%_to_gain_as_lightning" => [:extra_lightning],
    "non_skill_base_physical_damage_%_to_gain_as_chaos" => [:physical_as_chaos],
    "non_skill_base_physical_damage_%_to_gain_as_fire" => [:physical_as_fire],
    "non_skill_base_physical_damage_%_to_gain_as_lightning" => [:physical_as_lightning],
    "non_skill_base_elemental_damage_%_to_gain_as_fire" => [:elemental_as_fire],
    "non_skill_base_elemental_damage_%_to_gain_as_cold" => [:elemental_as_cold],
    "non_skill_base_elemental_damage_%_to_gain_as_lightning" => [:elemental_as_lightning],
    "non_skill_base_cold_damage_%_to_gain_as_lightning" => [:cold_as_lightning],
    "non_skill_base_lightning_damage_%_to_gain_as_cold" => [:lightning_as_cold],
    "attack_speed_+%" => [:attack_speed],
    "physical_damage_+%" => [:physical_damage],
    "elemental_damage_+%" => [:elemental_damage],
    "elemental_damage_with_attack_skills_+%" => [:elemental_attack],
    "fire_damage_+%" => [:fire_damage],
    "cold_damage_+%" => [:cold_damage],
    "lightning_damage_+%" => [:lightning_damage],
    "chaos_damage_+%" => [:chaos_damage],
    "base_penetrate_elemental_resistances_%" => [:elemental_penetration],
    "reduce_enemy_elemental_resistance_%" => [:elemental_penetration],
    "base_reduce_enemy_fire_resistance_%" => [:fire_penetration],
    "base_reduce_enemy_cold_resistance_%" => [:cold_penetration],
    "base_reduce_enemy_lightning_resistance_%" => [:lightning_penetration],
    "spell_damage_+%" => [:spell_damage],
    "projectile_damage_+%" => [:projectile_damage],
    "melee_damage_+%" => [:melee_damage],
    "minion_damage_+%" => [:minion_damage],
    "minion_maximum_life_+%" => [:minion_life],
    "companion_damage_+%" => [:companion_damage],
    "companion_maximum_life_+%" => [:companion_life],
    "totem_damage_+%" => [:totem_damage],
    "keystone_ancestral_bond" => [:ancestral_bond],
    "totem_life_+%" => [:totem_life],
    "number_of_additional_totems_allowed" => [:additional_totems],
    "additional_ballista_totems_allowed" => [:additional_ballistas],
    "base_cast_speed_+%" => [:cast_speed],
    "base_movement_velocity_+%" => [:movement_speed],
    "damage_+%_with_bow_skills" => [:bow_skill_damage],
    "base_projectile_speed_+%" => [:projectile_speed],
    "base_skill_area_of_effect_+%" => [:area_of_effect],
    "base_cooldown_speed_+%" => [:cooldown],
    "skill_effect_duration_+%" => [:skill_duration],
    "accuracy_rating_+%" => [:accuracy_percent],
    "skill_speed_+%" => [:skill_speed],
    "base_critical_strike_multiplier_+" => [:critical_damage],
    "critical_strike_multiplier_+_vs_unique_enemies" => [:critical_unique],
    "hit_damage_+%_vs_unique_enemies" => [:hit_unique],
    "damage_+%_to_rare_and_unique_enemies" => [:hit_rare_unique],
    # Apply shared ailment bonuses exactly once to each affected total.
    # Conditional and weapon-specific lines have their own IDs.
    "ailment_effect_+%" => [:poison, :bleed, :ignite, :shock, :chill],
    "base_damaging_ailment_effect_+%" => [:poison, :bleed, :ignite],
    "non_damaging_ailment_effect_+%" => [:shock, :chill],
    "damaging_ailment_duration_+%" => [:duration, :bleed_duration, :ignite_duration],
    "base_bleeding_effect_+%" => [:bleed],
    "base_bleed_duration_+%" => [:bleed_duration],
    "base_ignite_effect_+%" => [:ignite],
    "ignite_duration_+%" => [:ignite_duration],
    "ignite_shock_chill_duration_+%" => [:ignite_duration],
    "base_elemental_status_ailment_duration_+%" => [:ignite_duration],
    "shock_effect_+%" => [:shock],
    "chill_effect_+%" => [:chill],
    "damaging_ailments_deal_damage_+%_faster" => [:faster],
    "base_poison_effect_+%" => [:poison],
    "decay_inflicted_+%" => [:decay],
    "base_poison_duration_+%" => [:duration],
    "poison_duration_+%_against_slowed_enemies" => [:slowed_duration],
    "base_chance_to_poison_on_hit_%_vs_non_poisoned_enemies" => [:opening_chance],
    "faster_poison_%" => [:faster],
    "number_of_additional_poison_stacks" => [:extra_poison],
    "poison_effect_+%_vs_non_poisoned_enemies" => [:opening],
    "maim_on_hit_%_vs_poisoned_enemies" => [:maim],
    "withered_%_chance_to_inflict_per_necrotic_poison_on_targets" => [:wither],
    "cannot_poison_enemies_poisoned_by_non_necrotic_poison" => [:lethal],
    "non_necrotic_poison_%_chance_to_reapply_on_expiry" => [:reapply],
    "keystone_2_companions" => [:two_companions],
    "weapon_damage_%_granted_to_companions" => [:companion_weapon_damage],
    "reservation_efficiency_+%_of_companion_skills" => [:companion_efficiency],
    "tame_beast_can_target_unique_beasts" => [:unique_beast],
    "double_number_of_poison_you_can_inflict" => [:double_poison],
    "pathfinder_poison_duration_+%_final" => [:final_poison_duration],
    "keystone_giants_blood" => [:giants_blood],
    "global_item_attribute_requirements_+%" => [:requirements],
    "global_weapon_attribute_requirements_+%" => [:weapon_requirements],
    "ignore_attribute_requirements_for_gloves" => [:ignore_gloves],
    "can_fulfill_dexterity_requirements_with_intelligence" => [:int_for_dex],
    "cannot_gain_spirit_from_equipment" => [:no_item_spirit],
    "keystone_darkness" => [:no_spirit],
    "keystone_chaos_inoculation" => [:fixed_life],
    "keystone_vaal_pact" => [:leech_only],
    "resolute_technique" => [:no_critical_hits],
    "keystone_withering_disintegration" => [:no_damage_over_time],
    "keystone_blood_magic" => [:no_mana],
    "keystone_iron_reflexes" => [:evasion_to_armour],
    "keystone_eldritch_battery" => [:shield_to_mana],
    "keystone_avatar_of_fire" => [:only_fire],
    "display_passive_attribute_text" => []
  }

  def item_flag(:ghostwrithe), do: {:life_to_shield, 35}
  def item_flag(:reduced_attack_speed), do: {:attack_speed, -5}
  def item_flag(:hammer_resistances), do: {:elemental_resistances, 10}
  def item_flag(:hammer_regeneration), do: {:mana_regen, 50}
  def item_flag(:slam_chance), do: {:slam_chance, 10}
  def item_flag(:extra_parried_second), do: {:parried_duration_ms, 1000}
  def item_flag(flag), do: {flag, 1}

  def prevents(:no_projectile_attacks), do: [:projectile_attacks]
  def prevents(:no_immobilise), do: [:immobilise]
  def prevents(:no_elemental_ailments), do: [:elemental_ailment]
  def prevents(:no_elemental_damage), do: [:elemental_damage]
  def prevents(:only_fire), do: [:non_fire_damage]
  def prevents(:no_critical_hits), do: [:critical_hit]
  def prevents(:no_mana), do: [:mana]
  def prevents(:no_spirit), do: [:spirit]
  def prevents(:no_damage_over_time), do: [:damage_over_time]
  def prevents(:lethal), do: [:ordinary_poison_stacks]
  def prevents(stat) when stat in [:sentry, :skysliver], do: [:physical_hit]

  def prevents(stat) do
    case scope(stat) do
      {_, :prevent, _} -> Map.keys(Rules.blockers(%{stat => 1})) |> Enum.sort()
      _ -> []
    end
  end

  def mapping, do: @stats
  def keys(id), do: @stats[id]

  @types ~w(physical fire cold lightning chaos)a
  @gains for type <- @types, {from, stat} <- WeaponDamage.gains()[to_string(type)], into: %{}, do: {stat, {from, type}}

  def owner(stat) when stat in [:minion_damage, :minion_life, :minion_amulet], do: :minion

  def owner(stat) when stat in [:companion_damage, :companion_life, :companion_weapon_damage, :marked_companion_damage],
    do: :companion

  def owner(stat) when stat in [:totem_damage, :totem_life, :totem_art], do: :totem
  def owner(_), do: :player

  def damage(stat, n) when is_map_key(@gains, stat) do
    {from, to} = Map.fetch!(@gains, stat)
    %{gain: %{from: from, to: to, percent: n}}
  end

  def damage(:sentry, _), do: %{types: [:fire], scope: :this_weapon}
  def damage(:skysliver, _), do: %{types: [:lightning], scope: :this_weapon}

  def damage(:three_dragons, _) do
    %{contributes: %{fire: [:shock], cold: [:flammability, :ignite], lightning: [:freeze_buildup]}, scope: :hit}
  end

  def damage(:elemental_shock, _), do: %{types: [:fire, :cold, :lightning], scope: :hit}
  def damage(:fire_spell_chaos, _), do: %{conversion: %{from: :fire, to: :chaos, scope: :fire_spells}}
  def damage(:fire_bleed, _), do: %{conversion: %{from: :physical, to: :fire, scope: :bleeding}}
  def damage(:chaos_ignite, _), do: %{conversion: %{from: :fire, to: :chaos, scope: :ignite}}
  def damage(:elemental_damage, _), do: %{types: [:fire, :cold, :lightning]}
  def damage(:elemental_attack, _), do: %{types: [:fire, :cold, :lightning]}

  for type <- @types do
    def damage(unquote(:"#{type}_damage"), _), do: %{types: [unquote(type)]}
  end

  def damage(stat, _) do
    case Conversion.global(stat) do
      nil -> %{}
      conversion -> %{conversion: conversion}
    end
  end

  def fact(id, node, stat, value, eligible) do
    {subject, operation, condition} = scope(stat)

    fact = %Facts{
      source: id,
      name: node.name,
      effect: node.id,
      category: :modifier,
      input_keys: for({key, _} <- node[:source]["stats"] || %{}, stat in (keys(key) || []), do: key),
      owner: owner(stat),
      subject: subject,
      operation: operation,
      modifies: %{stat => value},
      prevents: prevents(stat),
      damage: damage(stat, value),
      conditions: if(condition == :always, do: [], else: [condition]),
      capabilities: Uses.modifier(stat, value, eligible)
    }

    if stat == :ancestral_bond, do: Totems.describe(fact), else: fact
  end

  def evidence(effects, source, values) do
    for {stat, value} <- values, reduce: effects do
      acc ->
        {subject, operation, condition} = scope(stat)

        [
          %{source: source, subject: subject, operation: operation, stat: stat, value: value, condition: condition}
          | acc
        ]
    end
  end

  # Conditions stay attached to their own contributions. Never fold an
  # opening hit, a triggered hit or a weapon-local stat into a global sum.
  def scope(:no_projectile_attacks), do: {:projectile_attacks, :prevent, :always}
  def scope(:no_immobilise), do: {:immobilise, :prevent, :always}
  def scope(:all_hits_pin), do: {:pin_buildup, :allow_all, :this_weapon}
  def scope(:three_dragons), do: {:elemental_ailment_sources, :replace, :hit}
  def scope(:elemental_shock), do: {:elemental_ailment_sources, :allow_all, :elemental_hit}
  def scope(stat) when stat in [:sentry, :skysliver], do: {:weapon_damage, :replace, :this_weapon}
  def scope(:opening), do: {:poison_magnitude, :increase, :unpoisoned}
  def scope(:bow_skill_damage), do: {:damage, :increase, :bow_skills}
  def scope(:dagger_damage), do: {:damage, :increase, :daggers}
  def scope(:one_handed_damage), do: {:damage, :increase, :one_handed_weapons}
  def scope(:one_handed_melee_damage), do: {:damage, :increase, :one_handed_melee_weapons}
  def scope(:dual_attack_damage), do: {:attack_damage, :increase, :dual_wielding}
  def scope(:body_fire), do: {:fire, :add, :body}
  def scope(:armour_from_strength_requirements), do: {:armour, :gain, :strength_requirements}
  def scope(:body_life_percent), do: {:life, :increase, :body}
  def scope(:body_strength_percent), do: {:str, :increase, :body}
  def scope(:body_armour_percent), do: {:armour, :increase, :body}
  def scope(:body_armour_final), do: {:armour, :multiply, :body}
  def scope(:body_evasion_percent), do: {:evasion, :increase, :body}
  def scope(:body_shield_percent), do: {:shield, :increase, :body}
  def scope(:helmet_shield_percent), do: {:shield, :increase, :helmet}
  def scope(:focus_shield_percent), do: {:shield, :increase, :focus}
  def scope(:shield_defences_percent), do: {:defences, :increase, :shield}
  def scope(:quarterstaff_defences_percent), do: {:defences, :increase, :quarterstaff}
  def scope(:armour_evasion_final), do: {:armour_evasion, :multiply, :always}
  def scope(:double_outer_evasion), do: {:evasion, :double, :helmet_gloves_boots}
  def scope(:halve_body_evasion), do: {:evasion, :halve, :body}
  def scope(:shield_per_life), do: {:shield, :add, :per_maximum_life}
  def scope(:attack_area_damage), do: {:area_damage, :increase, :attacks}
  def scope(:life_to_shield), do: {:life, :convert, :always}
  def scope(:final_life), do: {:life, :multiply, :always}
  def scope(:double_attribute_bonus), do: {:attribute_bonus, :double, :always}
  def scope(:attack_as_chaos), do: {:attack_as_chaos, :gain, :attacks}

  def scope(stat) when is_map_key(@gains, stat) or stat == :evasion_as_armour,
    do: {stat, :gain, :always}

  def scope(:critical_unique), do: {:critical_damage_bonus, :increase, :unique_enemy}
  def scope(:hit_unique), do: {:hit_damage, :increase, :unique_enemy}
  def scope(:hit_rare_unique), do: {:hit_damage, :increase, :rare_or_unique_enemy}
  def scope(:opening_chance), do: {:poison_chance, :add, :unpoisoned}
  def scope(:slowed_duration), do: {:poison_duration, :increase, :slowed}
  def scope(:maim), do: {:maim_chance, :add, :attack_hit_on_poisoned}
  def scope(:wither), do: {:wither_chance, :add, :per_necrotic_poison}
  def scope(:reapply), do: {:necrotic_poison_chance, :add, :ordinary_poison_expiry}
  def scope(:lethal), do: {:ordinary_poison, :prevent, :ordinary_poison_present}
  def scope(:extra_poison), do: {:poison_limit, :add, :always}
  def scope(:additional_slam_aftershock), do: {:aftershock, :add, :self_slam}
  def scope(:slam_chance), do: {:aftershock, :surpassing_chance, :self_slam}
  def scope(:ground_chance), do: {:jagged_ground, :chance, :slam_aftershock}
  def scope(:melee_ranks), do: {:gem_level, :add, :melee}
  def scope(:anchor_on_stun), do: {:anchor_drop, :trigger, :heavy_stun_rare_unique}
  def scope(:double_poison), do: {:poison_limit, :double, :always}
  def scope(:final_poison_duration), do: {:poison_duration, :multiply, :always}
  def scope(:unique_beast), do: {:unique_beast, :permission, :tame_beast}
  def scope(:companion_efficiency), do: {:reservation_efficiency, :increase, :companion_skills}
  def scope(:marked_companion_damage), do: {:companion_damage, :increase, :your_marked_target}
  def scope(:companion_weapon_damage), do: {:weapon_damage, :gain, :companion_attack}
  def scope(:poison), do: {:poison_magnitude, :increase, :always}
  def scope(:decay), do: {:decay_inflicted, :increase, :always}
  def scope(:bleed), do: {:bleeding_magnitude, :increase, :always}
  def scope(:ignite), do: {:ignite_magnitude, :increase, :always}
  def scope(:shock), do: {:shock_magnitude, :increase, :always}
  def scope(:chill), do: {:chill_magnitude, :increase, :always}
  def scope(:critical_damage), do: {:critical_damage_bonus, :increase, :always}
  def scope(:elemental_attack), do: {:elemental_damage, :increase, :attacks}
  def scope(:herald_efficiency), do: {:reservation_efficiency, :increase, :herald_skills}
  def scope(:reservation), do: {:reservation_efficiency, :increase, :always}
  def scope(:area_of_effect), do: {:area_of_effect, :increase, :always}
  def scope(:duration), do: {:poison_duration, :increase, :always}
  def scope(:faster), do: {:poison_rate, :faster, :always}
  def scope(:necrotic_weapon), do: {:poison_type, :convert, :this_weapon}
  def scope(:poison_weapon), do: {:poison, :guarantee, :this_weapon}
  def scope(:offhand_engage), do: {:offhand_engage, :permission, :off_hand}
  def scope(:all_hit_damage), do: {:poison_damage_sources, :allow_all, :hit}
  def scope(:evasion_to_armour), do: {:evasion, :convert, :always}
  def scope(:shield_to_mana), do: {:shield, :convert, :always}
  def scope(:minion_amulet), do: {:amulet_bonuses, :transfer, :minions}
  def scope(:fire_spell_chaos), do: {:ignite_damage, :convert, :fire_spells}
  def scope(:chaos_ignite), do: {:ignite_damage, :convert, :always}
  def scope(:fire_bleed), do: {:bleeding_damage, :convert, :always}
  def scope(:fixed_critical_bonus), do: {:critical_damage_bonus_modifiers, :prevent, :always}
  def scope(:fixed_life), do: {:life, :set, :always}

  def scope(stat) when stat in [:two_companions, :distinct_companions],
    do: {:companions, :permission, :different_types}

  def scope(:no_item_spirit), do: {:no_item_spirit, :prevent, :always}

  def scope(stat)
      when stat in [
             :str_percent,
             :int_percent,
             :dex_percent,
             :attack_speed,
             :attack_damage,
             :generic_damage,
             :area_damage,
             :physical_damage,
             :elemental_damage,
             :fire_damage,
             :cold_damage,
             :lightning_damage,
             :chaos_damage,
             :spell_damage,
             :projectile_damage,
             :melee_damage,
             :minion_damage,
             :minion_life,
             :companion_damage,
             :companion_life,
             :totem_damage,
             :accuracy_percent,
             :cast_speed,
             :movement_speed,
             :projectile_speed,
             :cooldown,
             :skill_duration,
             :cost_efficiency,
             :bleed_duration,
             :ignite_duration,
             :life_regen,
             :mana_regen,
             :block_chance,
             :stun_threshold,
             :ailment_threshold,
             :skill_speed,
             :life_percent,
             :mana_percent,
             :armour_percent,
             :shield_percent,
             :evasion_percent,
             :requirements,
             :weapon_requirements
           ],
      do: {stat, :increase, :always}

  def scope(:final_attributes), do: {:attributes, :multiply, :always}
  def scope(:focus_effect), do: {:focus_bonuses, :increase, :always}
  def scope(:quiver_effect), do: {:quiver_bonuses, :increase, :equipped_quiver}
  def scope(:totem_life), do: {:life, :increase, :totem}
  def scope(:additional_totems), do: {:totem_limit, :add, :totem}
  def scope(:additional_ballistas), do: {:totem_limit, :add, :ballista}
  def scope(:totem_efficiency), do: {:reservation_efficiency, :increase, :totem_skills}
  def scope(:place_ballistas), do: {:ballista_placement, :set, :ballista}
  def scope(:ancestral_bond), do: {:ancestral_bond, :require, :totem_reservation}
  def scope(:bolt_pierce), do: {:pierce, :add, :crossbow_bolt}
  def scope(:totem_art), do: {:appearance, :set, :totem}
  def scope(:local_physical_damage), do: {:physical_damage, :increase, :this_weapon}

  def scope(stat) when stat in [:physical_min_per_spirit, :physical_max_per_spirit],
    do: {stat, :add, :weapon_hit_per_10_spirit}

  def scope(:jewellery_effect), do: {:jewellery_bonuses, :increase, :always}
  def scope(:spirit_percent), do: {:spirit, :increase, :always}

  def scope(stat)
      when stat in [
             :int_for_dex,
             :giants_blood,
             :ignore_main_strength,
             :ignore_gloves,
             :hollow_palm,
             :arcane_archery,
             :lord_of_wilds,
             :staff_focus,
             :hand_wraps
           ],
      do: {stat, :permission, :always}

  def scope(stat) do
    cond do
      Rules.restriction?(stat) -> {stat, :prevent, :always}
      Conversion.global(stat) -> {:hit_damage, :convert, :always}
      true -> {stat, :add, :always}
    end
  end
end
