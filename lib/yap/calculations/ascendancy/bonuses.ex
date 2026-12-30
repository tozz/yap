defmodule Yap.Calculations.Ascendancy.Bonuses do
  @moduledoc """
  Secondary Ascendancy purchases. A conditional bonus can be worth
  taking with spare points without being a measured character stat.
  Verify both the internal stat and the complete displayed effect.
  """

  # Additional effects outside the numeric calculator. Match the sign
  # even on exports where the description uses an absolute magnitude.
  @reductions ~w(buff_time_passed_+%_only_buff_category enemies_in_10m_stealth_detection_radius_+% global_item_attribute_requirements_+%)
  @lines %{
    "all_skill_gem_quality_+" => "+#% to [Quality] of all Skills",
    "ambushing_skill_damage_+%" => "#% increased Damage with [Ambushing] Skills",
    "armour_break_amount_+%" => "[ArmourBreak|Break] #% increased [Armour|Armour]",
    "banner_area_of_effect_+%" => "[Banner] Skills have #% increased Area of Effect",
    "banner_duration_+%" => "[Banner] Skills have #% increased Duration",
    "base_debuff_slow_magnitude_+%" =>
      "[Debuff|Debuffs] you inflict have #% increased [SlowMagnitudeModifier|Slow Magnitude]",
    "base_frenzy_charge_duration_+%" => "#% increased [Charges|Frenzy Charge] Duration",
    "base_life_leech_amount_+%" => "#% increased amount of Life [LifeLeech|Leeched]",
    "base_mana_leech_amount_+%" => "#% increased amount of Mana [ManaLeech|Leeched]",
    "base_minion_duration_+%" => "#% increased Minion Duration",
    "base_self_critical_strike_multiplier_-%" =>
      "[Hit|Hits] against you have #% reduced [CriticalDamageBonus|Critical Damage Bonus]",
    "base_spell_critical_strike_multiplier_+" => "#% increased [CriticalDamageBonus|Critical Spell Damage Bonus]",
    "base_spirit" => "+# to [Spirit|Spirit]",
    "blind_effect_+%" => "#% increased [Blind] Effect",
    "buff_time_passed_+%_only_buff_category" => "[Buff|Buffs] on you expire #% slower",
    "chance_to_gain_1_more_power_charge_%" =>
      "#% chance when you gain a [Charges|Power Charge] to gain an additional [Charges|Power Charge]",
    "charm_charges_gained_+%" => "#% increased [Charm] Charges gained",
    "chill_duration_+%" => "#% increased [Chill|Chill] Duration on Enemies",
    "companion_area_of_effect_+%" => "[Companion|Companions] have #% increased Area of Effect",
    "companion_damage_+%" => "[Companion|Companions] deal #% increased Damage",
    "companion_maximum_life_+%" => "[Companion|Companions] have #% increased maximum Life",
    "critical_strike_chance_+%" => "#% increased [Critical|Critical Hit Chance]",
    "curse_area_of_effect_+%" => "#% increased Area of Effect of [Curse|Curses]",
    "curse_effect_+%" => "#% increased [Curse] [BuffMagnitude|Magnitudes]",
    "damage_+%_while_in_presence_of_companion" => "#% increased Damage while your [Companion] is in your [Presence]",
    "damage_vs_enemies_on_low_life_+%" =>
      "#% increased Damage with [Hit|Hits] against Enemies that are on [LowLife|Low Life]",
    "detonator_skill_area_of_effect_+%" => "[Detonator] skills have #% increased Area of Effect",
    "enemies_in_10m_stealth_detection_radius_+%" =>
      "Enemies within 10 metres have #% reduced [Stealth] detection range",
    "energy_shield_+%_if_consumed_power_charge_recently" =>
      "#% increased maximum [EnergyShield|Energy Shield] if you've consumed a [Charges|Power Charge] [Recently|Recently]",
    "energy_shield_recharge_rate_+%" => "#% increased [ESRechargeRate|Energy Shield Recharge Rate]",
    "flask_life_and_mana_to_recover_+%" => "#% increased Life and Mana Recovery from [Flask|Flasks]",
    "global_item_attribute_requirements_+%" =>
      "Equipment and Skill Gems have #% reduced [Attributes|Attribute] Requirements",
    "hazard_damage_+%" => "#% increased [Hazard] Damage",
    "hit_damage_immobilisation_multiplier_+%" => "#% increased [Immobilised|Immobilisation] Buildup",
    "hit_damage_pin_multiplier_+%" => "#% increased [Pinned|Pin] Buildup",
    "hit_damage_stun_multiplier_+%" => "#% increased [Stun] Buildup",
    "impale_magnitude_+%" => "#% increased [Impale] [BuffMagnitude|Magnitude]",
    "life_flask_charges_gained_+%" => "#% increased Life [Flask|Flask] Charges gained",
    "life_recovery_rate_+%" => "#% increased Life Recovery rate",
    "mana_flask_charges_gained_+%" => "#% increased Mana [Flask|Flask] Charges gained",
    "mark_effect_+%" => "#% increased Effect of your [Mark] Skills",
    "maximum_rage" => "+# to Maximum [Rage]",
    "maximum_ward_+%" => "#% increased maximum [Ward|Runic Ward]",
    "minion_resummon_speed_+%" => "[Minion|Minions] [Reviving|Revive] #% faster",
    "movement_speed_+%_while_in_stealth" => "#% increased Movement Speed while in [Stealth]",
    "presence_area_+%" => "#% increased [Presence|Presence] Area of Effect",
    "recover_%_maximum_life_on_kill" => "Recover #% of maximum Life on Kill",
    "recover_%_maximum_mana_on_kill" => "Recover #% of maximum Mana on Kill",
    "remnant_pickup_range_+%" => "[Remnant|Remnants] can be collected from #% further away",
    "reservation_efficiency_+%_of_minion_skills" => "#% increased [Reservation] [Efficiency] of [Minion] Skills",
    "shade_maximum_life_+%" => "[Shade|Shades] have #% increased maximum Life",
    "shock_chance_+%" => "#% increased chance to [Shock]",
    "skill_glory_gain_per_2_seconds" => "Skills which require [Glory] generate # [Glory] every 2 seconds",
    "skills_count_as_consuming_darkness_amount_+%" =>
      "Skills that consume [Darkness] count as consuming #% increased amount of [Darkness]",
    "slam_skill_area_of_effect_+%" => "[Slam] Skills have #% increased Area of Effect",
    "spell_critical_strike_chance_+%" => "#% increased [Critical|Critical Hit Chance] for [Spell|Spells]",
    "spirit_+%" => "#% increased [Spirit]",
    "totem_life_+%" => "#% increased [Totem] Life",
    "totem_skill_attack_speed_+%" => "[Attack|Attacks] used by Totems have #% increased [Attack] Speed",
    "totem_skill_cast_speed_+%" => "[Spell|Spells] Cast by [Totem|Totems] have #% increased Cast Speed",
    "triggered_spell_spell_damage_+%" => "[Trigger|Triggered] [Spell|Spells] deal #% increased [Spell] Damage",
    "warcry_speed_+%" => "#% increased [Warcry|Warcry] Speed"
  }

  @general ~w(all_skill_gem_quality_+ base_self_critical_strike_multiplier_-% base_spirit
    buff_time_passed_+%_only_buff_category charm_charges_gained_+% flask_life_and_mana_to_recover_+%
    global_item_attribute_requirements_+% life_flask_charges_gained_+% life_recovery_rate_+%
    life_regeneration_rate_per_minute_% mana_flask_charges_gained_+% spirit_+%)

  @requires %{
    "base_life_leech_amount_+%" => :life,
    "base_mana_leech_amount_+%" => :mana,
    "base_spell_critical_strike_multiplier_+" => :critical_damage,
    "base_spirit" => :reservation,
    "energy_shield_+%_if_consumed_power_charge_recently" => :shield,
    "energy_shield_recharge_rate_+%" => :shield,
    "life_flask_charges_gained_+%" => :life,
    "life_recovery_rate_+%" => :life,
    "life_regeneration_rate_per_minute_%" => :life_regen,
    "mana_flask_charges_gained_+%" => :mana,
    "movement_speed_+%_while_in_stealth" => :movement_speed,
    "recover_%_maximum_life_on_kill" => :life,
    "recover_%_maximum_mana_on_kill" => :mana,
    "reservation_efficiency_+%_of_minion_skills" => :reservation,
    "shock_chance_+%" => :shock,
    "spirit_+%" => :reservation
  }

  def additional(tree, request, entries) do
    for key <- request.asc,
        effects = evidence(tree, key, entries[key]),
        into: %{},
        do: {key, effects}
  end

  def evidence(tree, key, entry) do
    node = tree.nodes[key]

    if node["isNotable"] != true and node["isKeystone"] != true and node["isFree"] != true and
         not is_map_key(tree.choices["options"], key) and not is_map_key(tree.choices["conversions"], key) do
      rank(entry, node["grantedPassivePoints"] || 0)
    end
  end

  # A disabled modifier is still a legal path to a later benefit.
  def values(bonuses, numeric, restrictions) do
    blocked = Map.keys(restrictions)

    supplemental =
      Map.new(bonuses, fn {key, effects} ->
        value =
          for {gate, rank} <- effects, gate not in blocked, reduce: 0 do
            best -> max(best, rank)
          end

        {key, value}
      end)

    for {key, effects} <- numeric, into: supplemental do
      value = if map_size(Map.drop(effects, blocked)) > 0, do: 2, else: 0
      {key, max(value, Map.get(supplemental, key, 0))}
    end
  end

  defp rank(%{choice: nil, source: source, attributes: attrs, text: text}, points)
       when is_map(source) and map_size(attrs) == 0 do
    metadata = Map.drop(source, ~w(id stats from_hash))

    case {metadata, source["stats"], points, text} do
      {%{"skill_points" => 1, "weapon_set_points" => 0}, stats, 1, ["Grants 1 Passive Skill Point"]}
      when map_size(metadata) == 2 and map_size(stats) == 0 ->
        [{nil, 5}]

      {%{"skill_points" => 0, "weapon_set_points" => 0}, stats, 0, lines}
      when map_size(metadata) == 2 and map_size(stats) > 0 ->
        effects = Enum.map(stats, &line/1)

        if nil not in effects and Enum.sort(effects) == Enum.sort(lines) do
          for stat <- Map.keys(stats), do: {@requires[stat], if(stat in @general, do: 3, else: 1)}
        end

      _ ->
        nil
    end
  end

  defp rank(_, _), do: nil

  defp line({"life_regeneration_rate_per_minute_%", 30}), do: "Regenerate 0.5% of maximum Life per second"

  defp line({stat, value}) when is_integer(value) and value != 0 do
    reduction? = value < 0

    if reduction? == stat in @reductions do
      case @lines[stat] do
        nil -> nil
        template -> String.replace(template, "#", Integer.to_string(abs(value)))
      end
    end
  end

  defp line(_), do: nil
end
