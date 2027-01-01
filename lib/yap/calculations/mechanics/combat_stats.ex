defmodule Yap.Calculations.Mechanics.CombatStats do
  @moduledoc """
  Passive inputs read in a particular encounter. These are separate from
  weighted character totals. For example, a Mana payment and a Mana pool
  are different quantities, and only the former can be split with Life.
  """
  alias Yap.Calculations.Mechanics.Facts

  @fields %{
    es_recharge_start: {"energy_shield_delay_-%", :increase, :shield_recharge},
    es_recharge_rate: {"energy_shield_recharge_rate_+%", :increase, :shield_recharge},
    es_recharge_sooner_ms: {"energy_shield_recharge_starts_X_ms_sooner", :add, :shield_recharge},
    armour_for_elemental: {"armour_%_applies_to_fire_cold_lightning_damage", :share, :elemental_hit},
    armour_for_chaos: {"base_armour_%_applies_to_chaos_damage", :share, :chaos_hit},
    body_chaos_armour: {"body_armour_grants_base_armour_applies_to_chaos_damage", :permission, :body},
    body_elemental_armour: {"body_armour_grants_armour_%_applies_to_fire_cold_lightning_damage", :share, :body},
    body_physical_as_fire: {"body_armour_grants_x_physical_damage_taken_%_as_fire", :convert, :body},
    all_maximum_resistances: {"additional_maximum_all_elemental_resistances_%", :add, :elemental_damage},
    fire_resistance: {"base_fire_damage_resistance_%", :add, :fire_damage},
    double_chaos_resistance: {"chaos_damage_resistance_is_doubled", :double, :chaos_damage},
    physical_reduction_from_shield:
      {"current_energy_shield_%_as_physical_damage_reduction", :share, :current_energy_shield},
    physical_reduction_from_evasion: {"evasion_rating_also_reduces_physical_damage", :permission, :physical_hit},
    elemental_reduction_from_evasion: {"elemental_damage_reduction_%_from_evasion_rating", :share, :elemental_hit},
    shield_bypass: {"base_all_damage_bypass_energy_shield_%", :share, :damage_taken},
    evasion_multiplier: {"master_of_elements_evasion_rating_+%_final", :multiply, :always},
    evade_cap: {"maximum_chance_to_evade_is_50%", :set, :always},
    physical_reduction_cap: {"maximum_physical_damage_reduction_is_50%", :set, :always},
    armour_effect: {"double_armour_effect", :double, :hit_taken},
    elemental_mana_before_life: {"elemental_damage_removed_from_mana_before_life_%", :share, :elemental_damage},
    mana_before_life: {"base_damage_removed_from_mana_before_life_%", :share, :damage_taken},
    mana_shield: {"keystone_mana_shield", :permission, :damage_taken},
    harmony: {"hit_damage_remove_from_mana_before_life_while_mana_higher_than_life", :permission, :mana_above_life},
    attack_penetration: {"base_attack_damage_penetrates_elemental_resist_%", :add, :attacks},
    assassin_damage:
      {"ascendancy_assassin_damage_vs_rare_and_unique_enemies_+%_final", :multiply, :rare_or_unique_enemy},
    extra_cooldown_uses: {"added_cooldown_count_if_not_instant", :add, :non_instant},
    cooldown_recovery: {"base_cooldown_speed_+%", :increase, :always},
    base_life_per_mana: {"skill_cost_base_life_equal_to_base_mana", :add, :base_mana_cost},
    cost_as_life: {"base_skill_cost_life_instead_of_mana_%", :convert, :mana_cost},
    spell_cost_as_life: {"spells_cost_life_instead_of_mana_%", :convert, :spell_mana_cost},
    cost_efficiency: {"base_skill_cost_efficiency_+%", :increase, :skill_cost},
    attack_cost_efficiency: {"base_attack_skill_cost_efficiency_+%", :increase, :attacks},
    mana_cost_efficiency: {"base_mana_cost_efficiency_+%", :increase, :mana_cost},
    channel_mana_efficiency: {"base_mana_cost_efficiency_+%_of_channelling_skills", :increase, :channelling_skill},
    mana_cost_reduction: {"base_mana_cost_-%", :reduce, :mana_cost},
    quarterstaff_speed: {"quarterstaff_attack_speed_+%", :increase, :quarterstaff},
    bow_speed: {"bow_attack_speed_+%", :increase, :bow},
    channel_speed: {"skill_speed_+%_with_channelling_skills", :increase, :channelling_skill},
    elemental_speed: {"attack_and_cast_speed_+%_with_elemental_skills", :increase, :elemental_skill},
    lightning_speed: {"attack_and_cast_speed_+%_with_lightning_skills", :increase, :lightning_skill},
    dex_speed: {"attack_speed_+%_per_20_dex_up_to_12%", :increase, :per_20_dexterity},
    all_damage_can_shock: {"all_damage_can_shock", :permission, :shock},
    lightning_cannot_shock: {"lightning_damage_cannot_shock", :prevent, :shock},
    electrocution_shocks: {"enemies_are_shocked_when_electrocuted", :permission, :electrocution},
    two_handed_damage: {"damage_+%_with_two_handed_weapons", :increase, :two_handed_weapons},
    two_handed_melee_damage: {"damage_+%_with_two_handed_melee_weapons", :increase, :two_handed_melee_weapons},
    charge_duration: {"charge_duration_+%", :increase, :charges},
    power_duration: {"power_charge_duration_+%", :increase, :power_charge},
    frenzy_duration: {"base_frenzy_charge_duration_+%", :increase, :frenzy_charge},
    frenzy_capacity: {"max_frenzy_charges", :add, :frenzy_charge},
    parried_duration_ms: {"parry_duration_ms_+", :add, :parried},
    parried_duration: {"parry_skill_effect_duration_+%", :increase, :parried},
    power_mana: {"recover_x%_of_maximum_mana_when_you_consume_a_power_charge", :share, :power_charge_consumed},
    quarterstaff_charges:
      {"quarterstaff_skills_that_consume_power_charges_count_as_consuming_x_additional_power_charges", :add,
       :quarterstaff_power_charge_consumed},
    life_cost: {"base_life_cost_+%", :increase, :life_cost},
    skill_duration: {"skill_effect_duration_+%", :increase, :always},
    infusion_duration: {"infusion_duration_+%", :increase, :elemental_infusion},
    grenade_fuse: {"grenade_fuse_duration_+%", :increase, :grenade},
    jagged_ground_duration: {"jagged_ground_duration_+%", :increase, :jagged_ground},
    totem_duration: {"totem_duration_+%", :increase, :totem},
    directed_totem: {"totem_only_uses_skill_when_owner_attacks", :require, :attack_projectile},
    ancestral_bond: {"keystone_ancestral_bond", :require, :totem_reservation},
    curse_duration: {"base_curse_duration_+%", :increase, :curse},
    curse_delay: {"curse_delay_+%", :increase, :curse},
    hex_master: {"keystone_hex_master", :double, :curse_delay},
    darkness_capacity: {"maximum_darkness", :add, :always},
    darkness_per_minute: {"base_darkness_regeneration_per_minute", :add, :always},
    darkness_consumed: {"skills_count_as_consuming_darkness_amount_+%", :increase, :ambush},
    glory_generation: {"glory_generation_+%", :increase, :glory_gain},
    armour_glory_generation: {"body_armour_grants_glory_generation_+%", :increase, :body},
    banner_glory_generation: {"glory_generation_+%_for_banners", :increase, :banner},
    glory_per_kill: {"gain_X_glory_when_an_enemy_is_killed", :add, :kill},
    glory_per_two_seconds: {"skill_glory_gain_per_2_seconds", :add, :always},
    glory_per_nearby_rare_two_seconds:
      {"gain_X_glory_every_2_seconds_per_rare_unique_monster_in_presence", :add, :rare_or_unique_in_presence},
    glory_capacity: {"skills_maximum_glory_is_double_required_glory", :double, :glory_required},
    banner_glory_per_second: {"banners_gain_X_glory_per_second", :add, :banner},
    banner_duration: {"banner_duration_+%", :increase, :banner},
    banner_glory_refund: {"on_banner_expiry_recover_%_of_required_glory", :share, :banner_expires},
    valour_per_two_seconds:
      {"gain_X_valour_every_2_seconds_while_rare_unique_monster_in_presence", :add, :rare_or_unique_in_presence},
    valour_per_ten_glory: {"gain_X_valour_per_10_glory_consumed", :add, :consume_glory},
    remnant_effect: {"remnant_effect_+%", :increase, :remnant_pickup},
    additional_remnant: {"chance_%_to_create_additional_remnant", :chance, :create_remnant},
    duplicate_pickup: {"created_remnants_have_%_chance_to_duplicate_pick_up_results", :chance, :remnant_pickup},
    darkguard_stacks: {"darkness_remnants_you_create_grant_X_darkguard_stacks", :add, :darkness_remnant},
    companion_strength: {"companions_gain_your_strength", :transfer, :player_strength},
    skeleton_buffs: {"ascendancy_lich_skeletons_are_buffs_instead_of_minions", :permission, :skeletons},
    buff_reservation: {"tactician_spirit_reservation_+%_final_for_permanent_buffs", :more, :persistent_buff},
    armour_break_duration: {"armour_break_and_sundered_armour_duration_+%", :increase, :armour_break},
    damage_fully_broken: {"damage_+%_against_enemies_with_fully_broken_armour", :increase, :fully_broken_armour},
    share_companion_damage:
      {"companion_damage_increases_and_reductions_also_affects_you", :permission, :companion_damage},
    minion_physical: {"minion_physical_damage_+%", :increase, :minion_physical},
    minion_physical_as_chaos: {"minions_deal_%_of_physical_damage_as_additional_chaos_damage", :gain, :minion_attack},
    minion_elemental_as_chaos: {"minion_non_skill_base_elemental_damage_%_to_gain_as_chaos", :gain, :minion_attack},
    companion_extra_cold: {"companion_%_damage_as_cold", :gain, :companion_attack},
    companion_extra_chaos: {"companion_%_damage_as_chaos", :gain, :companion_attack},
    armour_break_amount: {"armour_break_amount_+%", :increase, :armour_break},
    companion_speed: {"companion_attack_speed_+%", :increase, :companion_attack},
    minion_speed: {"minion_attack_and_cast_speed_+%", :increase, :minion_attack},
    minion_attack_speed: {"minion_attack_speed_+%", :increase, :minion_attack},
    minion_efficiency: {"reservation_efficiency_+%_of_minion_skills", :increase, :minion_skill},
    non_minion_efficiency: {"reservation_efficiency_+%_of_non_minion_skills", :increase, :non_minion_skill},
    meta_efficiency: {"reservation_efficiency_+%_of_meta_skills", :increase, :meta_skill},
    red_support_life: {"maximum_life_+%_if_10_red_supports_socketed", :increase, :ten_red_supports},
    blue_support_mana: {"maximum_mana_+%_if_10_blue_supports_socketed", :increase, :ten_blue_supports},
    green_support_speed: {"movement_speed_+%_if_10_green_supports_socketed", :increase, :ten_green_supports}
  }
  @by_id for {stat, {id, operation, condition}} <- @fields, into: %{}, do: {id, {stat, operation, condition}}

  def key(stat), do: elem(Map.fetch!(@fields, stat), 0)
  def known?(id), do: is_map_key(@by_id, id)

  # Describe the existing passive interpretation for cross-source
  # review without creating a fact or assigning a value to an item.
  def mapping(id) do
    case @by_id[id] do
      {field, operation, condition} ->
        %{field: field, operation: operation, condition: condition, owner: owner(field)}

      nil ->
        nil
    end
  end

  # Optional branches can be nominated for these effects. Cost paid
  # as Life is tracked separately to avoid mistaking it for efficiency.
  @priced ~w(quarterstaff_speed two_handed_damage two_handed_melee_damage charge_duration
    power_duration quarterstaff_charges power_mana mana_cost_efficiency attack_cost_efficiency
    cost_efficiency mana_cost_reduction companion_speed minion_speed minion_attack_speed)a
  @replay for field <- [:cost_as_life | @priced], into: %{}, do: {elem(Map.fetch!(@fields, field), 0), field}

  def replay_field(id), do: @replay[id]

  @groups %{
    storm_lord: [lightning_cannot_shock: 1, electrocution_shocks: 1],
    enthusiast: [red_support_life: 5, blue_support_mana: 5, green_support_speed: 5],
    valour: [valour_per_two_seconds: 4, valour_per_ten_glory: 4]
  }
  @flags for {field, {_, operation, _}} <- @fields,
             operation in [:permission, :prevent, :double, :transfer, :set, :require] or field == :base_life_per_mana,
             do: field

  @caps [:physical_reduction_cap, :evade_cap]
  def scalable?(id) do
    case @by_id[id] do
      {field, _, _} -> field not in @flags
      nil -> false
    end
  end

  def amount(stat, 1) when stat in @caps, do: 50
  def amount(stat, _) when stat in @caps, do: 0
  def amount(_, raw), do: raw

  def matches?(stats, group) do
    Enum.all?(Map.fetch!(@groups, group), fn {stat, expected} -> stats[key(stat)] == expected end)
  end

  def drift?(stats) do
    Enum.any?(@groups, fn {name, fields} ->
      Enum.any?(fields, fn {stat, _} -> Map.has_key?(stats, key(stat)) end) and not matches?(stats, name)
    end) or Enum.any?(@flags, fn stat -> stats[key(stat)] not in [nil, 1] end)
  end

  def effect(source, node, id, n, optional) do
    {stat, operation, condition} = Map.fetch!(@by_id, id)

    %Facts{
      source: source,
      name: node.name,
      effect: node.id,
      category: :combat_stat,
      owner: owner(stat),
      subject: stat,
      operation: operation,
      modifies: %{stat => amount(stat, n)},
      conditions: if(condition == :always, do: [], else: [condition]),
      capabilities: Yap.Calculations.Mechanics.Uses.capabilities(true, optional and stat in @priced and n > 0, true)
    }
  end

  defp owner(stat) when stat in [:companion_strength, :companion_speed, :companion_extra_cold, :companion_extra_chaos],
    do: :companion

  defp owner(stat)
       when stat in [
              :minion_speed,
              :minion_attack_speed,
              :minion_physical,
              :minion_physical_as_chaos,
              :minion_elemental_as_chaos
            ],
       do: :minion

  defp owner(_), do: :player
end
