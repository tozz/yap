defmodule Yap.Calculations.Rules do
  @moduledoc """
  Reviewed passive contributions. Only source IDs whose meaning is understood
  enter a total. A new, conditional or differently scoped stat never falls
  through to a similarly spelled additive stat.
  """

  alias Yap.Calculations.Mechanics.Passive
  alias Yap.Calculations.PassiveText

  @version 9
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
    "base_cast_speed_+%" => [:cast_speed],
    "base_movement_velocity_+%" => [:movement_speed],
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

  # A converted stat cannot be counted towards its original goal. We
  # retain its source in the report without pricing the conversion.
  @poison_damage ~w(poison opening duration slowed_duration faster extra_poison double_poison poison_chance opening_chance final_poison_duration reapply)a
  @bleeding [:bleed, :bleed_duration]
  @ignite [:ignite, :ignite_duration]
  @personal_damage ~w(generic_damage attack_damage spell_damage melee_damage projectile_damage area_damage
                      attack_area_damage dagger_damage one_handed_damage one_handed_melee_damage dual_attack_damage
                      hit_unique hit_rare_unique critical_damage critical_unique)a
  # A gain is restricted by the damage it adds, regardless of its source.
  @cold_lightning_gains ~w(extra_cold elemental_as_cold lightning_as_cold extra_lightning elemental_as_lightning
                           physical_as_lightning cold_as_lightning)a
  @non_fire_gains @cold_lightning_gains ++ ~w(extra_physical extra_chaos physical_as_chaos attack_as_chaos)a
  @elemental_gains @cold_lightning_gains ++ ~w(extra_fire elemental_as_fire physical_as_fire)a
  @restrictions [
    {:fixed_life, [:life, :life_percent, :life_regen, :chaos],
     "Chaos Inoculation fixes maximum Life at 1 and grants immunity to chaos damage."},
    {:leech_only, [:life_regen], "Vaal Pact prevents life recovery from regeneration."},
    {:no_life_regen, [:life_regen], "Titanrot Cataphract removes life regeneration."},
    {:no_shield, [:shield, :shield_percent], "Mask of the Stitched Demon prevents having Energy Shield."},
    {:no_block, [:block_chance], "Saffell’s Frame prevents blocking."},
    {:no_elemental_resistances, [:fire, :cold, :lightning], "Veil of the Night removes elemental resistances."},
    {:no_chaos_resistance, [:chaos], "Glimpse of Chaos sets chaos resistance to zero."},
    {:no_lightning_resistance, [:lightning], "The Leviathan removes lightning resistance."},
    {:no_critical_bonus, [:critical_damage, :critical_unique], "Ungil’s Harmony removes the critical damage bonus."},
    {:fixed_critical_bonus, [:critical_damage, :critical_unique],
     "Maligaro’s Virtuosity fixes Critical Damage Bonus at 250%."},
    {:no_movement_modifiers, [:movement_speed],
     "Queen of the Forest ignores other movement speed modifiers except sprinting."},
    {:no_critical_hits, [:critical_damage, :critical_unique], "Resolute Technique prevents critical hits."},
    {:no_damage_over_time, @poison_damage ++ @bleeding ++ @ignite,
     "Withering Disintegration prevents damage over time, including poison."},
    {:only_fire,
     [:physical_damage, :cold_damage, :lightning_damage, :chaos_damage, :cold_penetration, :lightning_penetration] ++
       @non_fire_gains ++ @poison_damage,
     "Avatar of Fire prevents physical damage and all other non-fire damage, including poison."},
    {:no_elemental_damage,
     [
       :elemental_damage,
       :elemental_attack,
       :fire_damage,
       :lightning_damage,
       :cold_damage,
       :elemental_penetration,
       :fire_penetration,
       :lightning_penetration,
       :cold_penetration
     ] ++ @elemental_gains, "Your weapon prevents elemental damage."},
    {:no_elemental_ailments, [:shock, :chill | @ignite], "With Plaguefinger, you cannot inflict elemental ailments."},
    {:no_spirit, [:reservation, :herald_efficiency, :companion_efficiency],
     "Spirit reservation efficiency cannot help without Spirit."},
    {:no_mana, [:mana, :mana_percent, :mana_regen], "Blood Magic removes Mana."},
    {:evasion_to_armour, [:evasion, :evasion_percent],
     "Iron Reflexes converts base Evasion to Armour before percentage modifiers."},
    {:shield_to_mana, [:shield, :shield_percent],
     "Eldritch Battery converts Energy Shield to Mana. The conversion is not calculated."}
  ]
  @flags Enum.map(@restrictions, &elem(&1, 0))

  def restriction?(key), do: key in @flags or key in [:chaos_ignite, :fire_bleed]

  def blockers(totals) do
    for {flag, keys, reason} <- @restrictions, Map.get(totals, flag, 0) > 0, reduce: %{} do
      acc ->
        {keys, message} = restriction(flag, totals, keys, reason)
        Enum.reduce(keys, acc, &Map.update(&2, &1, [message], fn messages -> [message | messages] end))
    end
  end

  # Ordinary Ignite deals fire damage. A conversion can preserve its use
  # even on a weapon that prevents elemental damage. Plaguefinger's
  # prohibition on inflicting the ailment itself remains independent.
  defp restriction(:no_elemental_damage, totals, keys, _) do
    name = if is_map_key(totals, :necrotic_weapon), do: "Splinter of Lorrata", else: "Screamcatcher"

    keys = if is_map_key(totals, :fire_bleed), do: keys ++ @bleeding, else: keys

    cond do
      is_map_key(totals, :only_fire) ->
        {keys ++ @personal_damage ++ @ignite, "Together, #{name} and Avatar of Fire prevent all your damage."}

      is_map_key(totals, :chaos_ignite) or is_map_key(totals, :fire_spell_chaos) ->
        {keys, "#{name} prevents elemental damage."}

      true ->
        {keys ++ @ignite, "#{name} prevents elemental damage, including ordinary Ignite damage."}
    end
  end

  defp restriction(:only_fire, totals, keys, reason) do
    keys = if is_map_key(totals, :fire_bleed), do: keys, else: keys ++ @bleeding

    if is_map_key(totals, :chaos_ignite) do
      {keys ++ @ignite, reason <> " Blackflame makes Ignite deal chaos damage."}
    else
      {keys, reason}
    end
  end

  # Chaos Inoculation leaves one life. Round the incoming shield before
  # applying percentage bonuses, just as Character.ratings/3 does.
  defp restriction(:shield_to_mana, %{fixed_life: 1, life_to_shield: value}, keys, _) when round(value / 100) == 0 do
    {keys,
     "Eldritch Battery converts native energy shield to mana. With Chaos Inoculation, life conversion rounds to zero."}
  end

  defp restriction(:shield_to_mana, %{life_to_shield: value}, _, _) when value > 0 do
    {[:shield], "Eldritch Battery converts native energy shield to mana before life converts to energy shield."}
  end

  defp restriction(_, _, keys, reason), do: {keys, reason}

  def warnings(blockers) do
    blockers |> Map.values() |> List.flatten() |> Enum.uniq() |> Enum.sort()
  end

  def version, do: @version

  # Optional Ascendancy purchases need complete, positive numeric coverage.
  # Pins and existing purchases may still have partially modelled effects.
  def verified_bonuses(%{choice: nil, attributes: attrs, source: %{"stats" => raw}} = entry, input)
      when map_size(raw) > 0 and map_size(attrs) == 0 do
    with true <- entry.id == entry.source["id"],
         true <- input.gear["passives"][to_string(entry.hash)] == entry.source,
         {values, false} <- read(entry, input),
         true <- Enum.all?(values, fn {_, value} -> value > 0 end),
         true <- PassiveText.ascendancy?(entry, @stats) do
      values
    else
      _ -> %{}
    end
  end

  def verified_bonuses(_, _), do: %{}

  def contributions(entry, input) do
    {values, _} = read(entry, input)

    case entry.choice do
      nil ->
        values

      choice ->
        {extra, _} = read(choice, input)
        add(values, extra)
    end
  end

  def passives(input) do
    for {socket, entry} <- Enum.sort(input.passives),
        effect <- [entry, entry.choice],
        effect != nil,
        reduce: {%{}, [], []} do
      {sums, unknown, effects} ->
        {contributions, partial?} = read(effect, input)
        problems = if partial?, do: [socket | unknown], else: unknown
        source = %{type: :passive, key: socket, name: effect[:name] || entry.name, id: effect.id}
        {add(sums, contributions), problems, evidence(effects, source, contributions)}
    end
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
  defp scope(:opening), do: {:poison_magnitude, :increase, :unpoisoned}
  defp scope(:dagger_damage), do: {:damage, :increase, :daggers}
  defp scope(:one_handed_damage), do: {:damage, :increase, :one_handed_weapons}
  defp scope(:one_handed_melee_damage), do: {:damage, :increase, :one_handed_melee_weapons}
  defp scope(:dual_attack_damage), do: {:attack_damage, :increase, :dual_wielding}
  defp scope(:body_fire), do: {:fire, :add, :body}
  defp scope(:armour_from_strength_requirements), do: {:armour, :gain, :strength_requirements}
  defp scope(:body_life_percent), do: {:life, :increase, :body}
  defp scope(:body_strength_percent), do: {:str, :increase, :body}
  defp scope(:body_armour_percent), do: {:armour, :increase, :body}
  defp scope(:body_armour_final), do: {:armour, :multiply, :body}
  defp scope(:body_evasion_percent), do: {:evasion, :increase, :body}
  defp scope(:body_shield_percent), do: {:shield, :increase, :body}
  defp scope(:helmet_shield_percent), do: {:shield, :increase, :helmet}
  defp scope(:focus_shield_percent), do: {:shield, :increase, :focus}
  defp scope(:shield_defences_percent), do: {:defences, :increase, :shield}
  defp scope(:quarterstaff_defences_percent), do: {:defences, :increase, :quarterstaff}
  defp scope(:armour_evasion_final), do: {:armour_evasion, :multiply, :always}
  defp scope(:double_outer_evasion), do: {:evasion, :double, :helmet_gloves_boots}
  defp scope(:halve_body_evasion), do: {:evasion, :halve, :body}
  defp scope(:shield_per_life), do: {:shield, :add, :per_maximum_life}
  defp scope(:attack_area_damage), do: {:area_damage, :increase, :attacks}
  defp scope(:life_to_shield), do: {:life, :convert, :always}
  defp scope(:final_life), do: {:life, :multiply, :always}
  defp scope(:double_attribute_bonus), do: {:attribute_bonus, :double, :always}
  defp scope(:attack_as_chaos), do: {:attack_as_chaos, :gain, :attacks}

  defp scope(stat) when stat in @non_fire_gains or stat in @elemental_gains or stat == :evasion_as_armour,
    do: {stat, :gain, :always}

  defp scope(:critical_unique), do: {:critical_damage_bonus, :increase, :unique_enemy}
  defp scope(:hit_unique), do: {:hit_damage, :increase, :unique_enemy}
  defp scope(:hit_rare_unique), do: {:hit_damage, :increase, :rare_or_unique_enemy}
  defp scope(:opening_chance), do: {:poison_chance, :add, :unpoisoned}
  defp scope(:slowed_duration), do: {:poison_duration, :increase, :slowed}
  defp scope(:maim), do: {:maim_chance, :add, :attack_hit_on_poisoned}
  defp scope(:wither), do: {:wither_chance, :add, :per_necrotic_poison}
  defp scope(:reapply), do: {:necrotic_poison_chance, :add, :ordinary_poison_expiry}
  defp scope(:lethal), do: {:ordinary_poison, :prevent, :ordinary_poison_present}
  defp scope(:extra_poison), do: {:poison_limit, :add, :always}
  defp scope(:double_poison), do: {:poison_limit, :double, :always}
  defp scope(:final_poison_duration), do: {:poison_duration, :multiply, :always}
  defp scope(:unique_beast), do: {:unique_beast, :permission, :tame_beast}
  defp scope(:companion_efficiency), do: {:reservation_efficiency, :increase, :companion_skills}
  defp scope(:poison), do: {:poison_magnitude, :increase, :always}
  defp scope(:decay), do: {:decay_inflicted, :increase, :always}
  defp scope(:bleed), do: {:bleeding_magnitude, :increase, :always}
  defp scope(:ignite), do: {:ignite_magnitude, :increase, :always}
  defp scope(:shock), do: {:shock_magnitude, :increase, :always}
  defp scope(:chill), do: {:chill_magnitude, :increase, :always}
  defp scope(:critical_damage), do: {:critical_damage_bonus, :increase, :always}
  defp scope(:elemental_attack), do: {:elemental_damage, :increase, :attacks}
  defp scope(:herald_efficiency), do: {:reservation_efficiency, :increase, :herald_skills}
  defp scope(:reservation), do: {:reservation_efficiency, :increase, :always}
  defp scope(:area_of_effect), do: {:area_of_effect, :increase, :always}
  defp scope(:duration), do: {:poison_duration, :increase, :always}
  defp scope(:faster), do: {:poison_rate, :faster, :always}
  defp scope(:necrotic_weapon), do: {:poison_type, :convert, :this_weapon}
  defp scope(:poison_weapon), do: {:poison, :guarantee, :this_weapon}
  defp scope(:all_hit_damage), do: {:poison_damage_sources, :allow_all, :hit}
  defp scope(:evasion_to_armour), do: {:evasion, :convert, :always}
  defp scope(:shield_to_mana), do: {:shield, :convert, :always}
  defp scope(:minion_amulet), do: {:amulet_bonuses, :transfer, :minions}
  defp scope(:fire_spell_chaos), do: {:ignite_damage, :convert, :fire_spells}
  defp scope(:chaos_ignite), do: {:ignite_damage, :convert, :always}
  defp scope(:fire_bleed), do: {:bleeding_damage, :convert, :always}
  defp scope(:fixed_critical_bonus), do: {:critical_damage_bonus_modifiers, :prevent, :always}
  defp scope(:fixed_life), do: {:life, :set, :always}
  defp scope(stat) when stat in @flags, do: {stat, :prevent, :always}

  defp scope(stat) when stat in [:two_companions, :distinct_companions],
    do: {:companions, :permission, :different_types}

  defp scope(:no_item_spirit), do: {:no_item_spirit, :prevent, :always}

  defp scope(stat)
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

  defp scope(:final_attributes), do: {:attributes, :multiply, :always}
  defp scope(:focus_effect), do: {:focus_bonuses, :increase, :always}
  defp scope(:quiver_effect), do: {:quiver_bonuses, :increase, :always}
  defp scope(:jewellery_effect), do: {:jewellery_bonuses, :increase, :always}
  defp scope(:spirit_percent), do: {:spirit, :increase, :always}

  defp scope(stat)
       when stat in [
              :int_for_dex,
              :giants_blood,
              :ignore_gloves,
              :hollow_palm,
              :arcane_archery,
              :lord_of_wilds,
              :staff_focus,
              :hand_wraps
            ],
       do: {stat, :permission, :always}

  defp scope(stat), do: {stat, :add, :always}

  defp read(%{source: %{attribute: key, amount: amount}}, _) do
    {Map.fetch!(%{"str" => %{str: amount}, "dex" => %{dex: amount}, "int" => %{int: amount}}, key), false}
  end

  defp read(%{id: key, source: %{wisdom: effect}}, %{class: "Ranger", gear: %{"patch" => patch}})
       when patch in ["1.0.0", "1.0.1"] do
    case {key, effect} do
      {"damage", "5% increased Damage"} ->
        {%{generic_damage: 5}, false}

      {"defences", "5% increased [Armour], [Evasion] and [EnergyShield|Energy Shield]"} ->
        {%{armour_percent: 5, evasion_percent: 5, shield_percent: 5}, false}

      {"efficiency", "5% increased Cost [Efficiency]"} ->
        {%{cost_efficiency: 5}, false}

      _ ->
        {%{}, true}
    end
  end

  defp read(%{source: %{"stats" => raw} = source} = entry, %{gear: %{"patch" => patch}})
       when patch in ["1.0.0", "1.0.1"] do
    # Embrace the Night also grants Nightguard. Only the Spirit restriction
    # is covered by this calculation.
    incomplete =
      source["granted_skill"] != nil or is_map_key(raw, "keystone_darkness") or
        is_map_key(raw, "keystone_fire_spells_become_chaos_spells") or
        is_map_key(raw, "minions_get_amulet_stats_instead_of_you")

    {values, partial?} =
      for {id, value} <- raw, reduce: {%{}, incomplete} do
        {sums, partial?} ->
          case @stats[id] do
            keys when is_list(keys) and is_integer(value) ->
              {add(sums, Map.new(keys, &{&1, value})), partial?}

            _ ->
              {sums, true}
          end
      end

    # A reviewed restriction does not imply full keystone coverage.
    values = PassiveText.supplement(entry, values)
    reviewed = Passive.checked(entry, values)
    {reviewed, reviewed != values or partial? or Enum.any?(@flags, &is_map_key(values, &1))}
  end

  defp read(%{source: nil, text: text, attributes: attributes} = entry, %{
         class: class,
         gear: %{"patch" => patch}
       })
       when patch in ["1.0.0", "1.0.1"] do
    bonuses = PassiveText.class_bonuses(class, entry)
    # Keep the existing coverage guarantee for the fully reviewed single
    # attack line. Other replacements establish individual bonuses only.
    partial? = not (Map.has_key?(bonuses, :attack_damage) and length(text) == 1)
    {Map.merge(attributes, expand_bonuses(bonuses)), partial?}
  end

  defp read(_, _), do: {%{}, true}

  defp expand_bonuses(%{armour_evasion: n} = bonuses) do
    bonuses |> Map.delete(:armour_evasion) |> add(%{armour_percent: n, evasion_percent: n})
  end

  defp expand_bonuses(%{damaging_duration: n} = bonuses) do
    bonuses |> Map.delete(:damaging_duration) |> add(%{duration: n, bleed_duration: n, ignite_duration: n})
  end

  defp expand_bonuses(bonuses), do: bonuses

  def add(left, right) do
    Map.merge(left, right, fn _key, a, b -> a + b end)
  end

  # Apply the same exclusions to entered rolls, missing rolls and built-in
  # effects. An ignored blank must not make another source uncertain.
  def transformed?("gloves", %{hand_wraps: 1}), do: true
  def transformed?("amulet", %{minion_amulet: 1}), do: true
  def transformed?(_, _), do: false

  def applies?(_, :spirit, %{no_item_spirit: 1}), do: false
  def applies?(_, :spirit, %{no_spirit: n}) when n > 0, do: false
  def applies?(item, _, totals), do: not transformed?(item.slot, totals)

  def item(item, passives) do
    factor =
      cond do
        item.type == "Focus" -> 100 + Map.get(passives, :focus_effect, 0)
        item.type == "Quiver" -> 100 + Map.get(passives, :quiver_effect, 0)
        item.type in ~w(Ring Amulet) -> 100 + Map.get(passives, :jewellery_effect, 0)
        item.type == "Wand" and passives[:arcane_archery] == 1 -> 50
        true -> 100
      end

    values =
      for {key, amount} <- item.values, applies?(item, key, passives), into: %{} do
        {key, div(amount * factor, 100)}
      end

    values =
      case Map.pop(values, :elemental_resistances) do
        {nil, rest} -> rest
        {n, rest} -> add(rest, %{fire: n, cold: n, lightning: n})
      end

    values =
      if item[:slot] == "body" do
        # A Smith's connected notables grant flat Armour on their own.
        # The item bonuses require this body to pass the normal checks.
        for {rule, key} <- [body_fire: :fire, body_life_percent: :life_percent, body_strength_percent: :str_percent],
            amount = passives[rule],
            reduce: values do
          acc -> Map.update(acc, key, amount, &(&1 + amount))
        end
      else
        values
      end

    for key <- item.flags, applies?(item, key, passives), into: values do
      case key do
        :ghostwrithe -> {:life_to_shield, 35}
        _ -> {key, 1}
      end
    end
  end

  @attribute_factors %{str: :str_percent, dex: :dex_percent, int: :int_percent}

  def attributes(base, totals) do
    for key <- Map.keys(@attribute_factors), into: %{} do
      {raw, scale} = attribute(base, totals, key)
      {key, div(raw * scale, 10_000)}
    end
  end

  # Branches buy flat attributes. Invert the effective requirement before
  # subtracting the raw total so the existing fractional gain is preserved.
  def flat_shortfall(base, totals, key, required) do
    {raw, scale} = attribute(base, totals, key)
    Integer.ceil_div(required * 10_000, scale) - raw
  end

  defp attribute(base, totals, key) do
    raw = base[Atom.to_string(key)] + Map.get(totals, key, 0) + Map.get(totals, :all, 0)
    increased = 100 + Map.get(totals, @attribute_factors[key], 0)
    final = 100 + Map.get(totals, :final_attributes, 0)
    {raw, increased * final}
  end
end
