defmodule Yap.Calculations.Rules do
  @moduledoc """
  Reviewed passive contributions. Only source IDs whose meaning is understood
  enter a total. A new, conditional or differently scoped stat never falls
  through to a similarly spelled additive stat.
  """

  alias Yap.Calculations.Mechanics.Passive

  @version 4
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
    "keystone_hollow_palm_technique" => [:hollow_palm],
    "keystone_arcane_archery" => [:arcane_archery],
    "keystone_lord_of_the_wilds" => [:lord_of_wilds],
    "can_equip_staff_with_focus" => [:staff_focus],
    "focus_mod_effect_+%" => [:focus_effect],
    "quiver_mod_effect_+%" => [:quiver_effect],
    "equipped_jewellery_effect_of_bonuses_+%" => [:jewellery_effect],
    "ascendancy_hand_wraps" => [:hand_wraps],
    "base_maximum_life" => [:life],
    "maximum_life_+%" => [:life_percent],
    "maximum_mana_+%" => [:mana_percent],
    "physical_damage_reduction_rating_+%" => [:armour_percent],
    "base_evasion_rating" => [:evasion],
    "base_maximum_energy_shield" => [:shield],
    "maximum_energy_shield_+%" => [:shield_percent],
    "evasion_rating_+%" => [:evasion_percent],
    "evasion_and_physical_damage_reduction_rating_+%" => [:armour_percent, :evasion_percent],
    "global_armour_evasion_energy_shield_+%" => [:armour_percent, :evasion_percent, :shield_percent],
    "maximum_life_mana_and_energy_shield_+%" => [:life_percent, :mana_percent, :shield_percent],
    "base_spirit" => [:spirit],
    "spirit_+%" => [:spirit_percent],
    "base_fire_damage_resistance_%" => [:fire],
    "base_cold_damage_resistance_%" => [:cold],
    "base_lightning_damage_resistance_%" => [:lightning],
    "base_resist_all_elements_%" => [:fire, :cold, :lightning],
    "base_chaos_damage_resistance_%" => [:chaos],
    "attack_damage_+%" => [:attack_damage],
    "attack_speed_+%" => [:attack_speed],
    "physical_damage_+%" => [:physical_damage],
    "skill_speed_+%" => [:skill_speed],
    "critical_strike_multiplier_+_vs_unique_enemies" => [:critical_unique],
    "hit_damage_+%_vs_unique_enemies" => [:hit_unique],
    # Poison is a damaging ailment. Only unconditional modifiers to all
    # ailments or all damaging ailments apply to these poison totals.
    "ailment_effect_+%" => [:poison],
    "base_damaging_ailment_effect_+%" => [:poison],
    "damaging_ailment_duration_+%" => [:duration],
    "damaging_ailments_deal_damage_+%_faster" => [:faster],
    "base_poison_effect_+%" => [:poison],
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
  @restrictions [
    {:fixed_life, [:life, :life_percent], "Chaos Inoculation fixes maximum Life at 1."},
    {:no_critical_hits, [:critical_unique], "Resolute Technique prevents critical hits."},
    {:no_damage_over_time, @poison_damage, "Withering Disintegration prevents damage over time, including poison."},
    {:only_fire, [:physical_damage | @poison_damage], "Avatar of Fire prevents physical damage and poison."},
    {:no_mana, [:mana, :mana_percent], "Blood Magic removes Mana."},
    {:evasion_to_armour, [:evasion, :evasion_percent],
     "Iron Reflexes converts Evasion to Armour. The conversion is not calculated."},
    {:shield_to_mana, [:shield, :shield_percent],
     "Eldritch Battery converts Energy Shield to Mana. The conversion is not calculated."}
  ]
  @flags Enum.map(@restrictions, &elem(&1, 0))

  def blockers(totals) do
    for {flag, keys, message} <- @restrictions, Map.get(totals, flag, 0) > 0, key <- keys, reduce: %{} do
      acc -> Map.update(acc, key, [message], &[message | &1])
    end
  end

  def warnings(blockers) do
    blockers |> Map.values() |> List.flatten() |> Enum.uniq() |> Enum.sort()
  end

  # Both bundled exports lack numeric sources for these class overrides.
  # An identity alone cannot verify the amount. Check the exact tooltip
  # line as well and leave every other line out of the calculation.
  @class_bonuses %{
    {"Druid", "druid_class_start1", 53526} => %{attack_damage: 8},
    {"Druid", "druid_class_start2", 50612} => %{attack_damage: 10},
    {"Druid", "druid_class_start3_", 36764} => %{attack_damage: 8},
    {"Druid", "druid_class_start8", 48248} => %{armour_percent: 12, shield_percent: 12},
    {"Druid", "druid_class_start9", 63913} => %{armour_percent: 12, shield_percent: 12},
    {"Druid", "druid_class_start10", 57601} => %{armour_percent: 12, shield_percent: 12},
    {"Druid", "druid_class_start11", 54594} => %{armour_percent: 16, shield_percent: 16},
    {"Druid", "druid_class_start20", 7130} => %{armour_percent: 15},
    {"Duelist", "duelist_class_start1", 64678} => %{attack_damage: 10},
    {"Duelist", "duelist_class_start2", 59974} => %{attack_damage: 8},
    {"Duelist", "duelist_class_start3", 17021} => %{attack_damage: 8},
    {"Duelist", "duelist_class_start4", 39350} => %{attack_damage: 10},
    {"Duelist", "duelist_class_start5", 63630} => %{attack_damage: 15},
    {"Duelist", "duelist_class_start6", 33232} => %{armour_percent: 15},
    {"Duelist", "duelist_class_start17", 59576} => %{attack_speed: 3},
    {"Duelist", "duelist_class_start18", 15734} => %{attack_speed: 3},
    {"Duelist", "duelist_class_start19", 6751} => %{attack_speed: 3},
    {"Duelist", "duelist_class_start20", 19666} => %{evasion: 8},
    {"Duelist", "duelist_class_start21_", 57676} => %{evasion: 8},
    {"Duelist", "duelist_class_start22", 44281} => %{armour_evasion: 12},
    {"Duelist", "duelist_class_start23_", 57470} => %{armour_evasion: 12},
    {"Huntress", "huntress_class_start1", 39263} => %{attack_damage: 10},
    {"Huntress", "huntress_class_start2", 14623} => %{attack_damage: 10},
    {"Huntress", "huntress_class_start3", 22193} => %{attack_damage: 8},
    {"Huntress", "huntress_class_start4", 55896} => %{attack_damage: 8},
    {"Huntress", "huntress_class_start7", 32062} => %{attack_speed: 8},
    {"Mercenary", "mercenary_class_start1", 26652} => %{evasion: 8},
    {"Mercenary", "mercenary_class_start2", 36777} => %{evasion: 8},
    {"Mercenary", "mercenary_class_start3", 59960} => %{armour_evasion: 12},
    {"Mercenary", "mercenary_class_start4", 42488} => %{armour_evasion: 12},
    {"Mercenary", "mercenary_class_start5", 29629} => %{armour_evasion: 12},
    {"Mercenary", "mercenary_class_start6_", 57336} => %{armour_evasion: 12},
    {"Mercenary", "mercenary_class_start7", 35307} => %{armour_evasion: 20},
    {"Mercenary", "mercenary_class_start11_", 28896} => %{attack_speed: 3},
    {"Mercenary", "mercenary_class_start12", 13874} => %{attack_speed: 3},
    {"Mercenary", "mercenary_class_start13", 60883} => %{attack_speed: 3},
    {"Mercenary", "mercenary_class_start22", 33358} => %{armour_evasion: 20},
    {"Monk", "monk_class_start1", 29760} => %{evasion: 8, shield: 5},
    {"Monk", "monk_class_start2", 33241} => %{evasion_percent: 12, shield_percent: 12},
    {"Monk", "monk_class_start3", 3549} => %{evasion: 8, shield: 5},
    {"Monk", "monk_class_start4", 2524} => %{evasion_percent: 12, shield_percent: 12},
    {"Monk", "monk_class_start5", 42653} => %{evasion_percent: 12, shield_percent: 12},
    {"Monk", "monk_class_start6_", 25083} => %{evasion_percent: 12, shield_percent: 12},
    {"Monk", "monk_class_start7", 65384} => %{evasion_percent: 24, shield_percent: 24},
    {"Monk", "monk_class_start19", 8656} => %{attack_damage: 10},
    {"Monk", "monk_class_start20", 39694} => %{attack_damage: 10},
    {"Monk", "monk_class_start21_", 39242} => %{skill_speed: 5},
    {"Monk", "monk_class_start22", 49718} => %{skill_speed: 3},
    {"Monk", "monk_class_start23", 19595} => %{skill_speed: 3},
    {"Monk", "monk_class_start32", 20509} => %{attack_damage: 8},
    {"Monk", "monk_class_start33", 53055} => %{attack_damage: 8},
    {"Monk", "monk_class_start34_", 39650} => %{skill_speed: 8},
    {"Shadow", "shadow_class_start1", 19902} => %{attack_damage: 10},
    {"Shadow", "shadow_class_start2_", 32558} => %{attack_damage: 10},
    {"Shadow", "shadow_class_start3", 35114} => %{attack_damage: 8},
    {"Shadow", "shadow_class_start4", 50624} => %{attack_damage: 8},
    {"Shadow", "shadow_class_start7", 30276} => %{skill_speed: 8},
    {"Shadow", "shadow_class_start8", 23890} => %{evasion: 8, shield: 5},
    {"Shadow", "shadow_class_start9", 44625} => %{evasion: 8, shield: 5},
    {"Shadow", "shadow_class_start10", 10858} => %{evasion_percent: 12, shield_percent: 12},
    {"Shadow", "shadow_class_start11", 16678} => %{evasion_percent: 12, shield_percent: 12},
    {"Shadow", "shadow_class_start15__", 39740} => %{attack_damage: 10},
    {"Shadow", "shadow_class_start17", 1907} => %{attack_damage: 10},
    {"Shadow", "shadow_class_start21", 38083} => %{skill_speed: 3},
    {"Shadow", "shadow_class_start22", 53816} => %{skill_speed: 3},
    {"Shadow", "shadow_class_start23", 363} => %{skill_speed: 5},
    {"Shadow", "shadow_class_start27", 27741} => %{evasion_percent: 12, shield_percent: 12},
    {"Shadow", "shadow_class_start28", 36513} => %{evasion_percent: 12, shield_percent: 12},
    {"Shadow", "shadow_class_start29", 45285} => %{evasion_percent: 24, shield_percent: 24},
    {"Shadow", "shadow_class_start30", 50744} => %{evasion_percent: 15},
    {"Shadow", "shadow_class_start32_", 2853} => %{evasion_percent: 15},
    {"Warrior", "warrior_class_start1", 62676} => %{armour_percent: 15},
    {"Warrior", "warrior_class_start4", 39769} => %{armour_percent: 15},
    {"Warrior", "warrior_class_start32", 38272} => %{armour_percent: 15},
    {"Witch", "physical_witch1", 18040} => %{physical_damage: 12},
    {"Witch", "physical_witch4_", 64801} => %{physical_damage: 20},
    {"Witch", "witch_start1", 15545} => %{physical_damage: 10}
  }

  def version, do: @version

  # Optional Ascendancy purchases need complete, positive numeric coverage.
  # Pins and existing purchases may still have partially modelled effects.
  def verified_bonuses(%{choice: nil, attributes: attrs, source: %{"stats" => raw}} = entry, input)
      when map_size(raw) > 0 and map_size(attrs) == 0 do
    with {values, false} <- read(entry, input),
         true <- Enum.all?(values, fn {_, value} -> value > 0 end),
         true <- matches_ascendancy?(entry) do
      values
    else
      _ -> %{}
    end
  end

  def verified_bonuses(_, _), do: %{}

  # Fail closed on extra grants, buffs or a mismatch with the tree text.
  defp matches_ascendancy?(%{source: source, text: text}) do
    metadata = Map.drop(source, ~w(id stats from_hash))
    lines = Enum.map(source["stats"], fn {id, n} -> ascendancy_line(id, n) end)
    metadata === %{"skill_points" => 0, "weapon_set_points" => 0} and Enum.sort(lines) == Enum.sort(text)
  end

  defp ascendancy_line("base_skill_area_of_effect_+%", n), do: "#{n}% increased Area of Effect"

  defp ascendancy_line("evasion_and_physical_damage_reduction_rating_+%", n), do: class_line(:armour_evasion, n)

  defp ascendancy_line("global_armour_evasion_energy_shield_+%", n),
    do: "#{n}% increased [Armour], [Evasion] and [EnergyShield|Energy Shield]"

  defp ascendancy_line("base_poison_effect_+%", n),
    do: "#{n}% increased [BuffMagnitude|Magnitude] of [Poison] you inflict"

  defp ascendancy_line("maximum_life_+%", n), do: "#{n}% increased maximum Life"

  defp ascendancy_line("hit_damage_+%_vs_unique_enemies", n),
    do: "#{n}% increased damage with [Hit|Hits] against [Rarity|Unique] enemies"

  defp ascendancy_line("critical_strike_multiplier_+_vs_unique_enemies", n),
    do: "#{n}% increased [CriticalDamageBonus|Critical Damage Bonus] against [MonsterRarity|Unique] Enemies"

  defp ascendancy_line(id, n) do
    case @stats[id] do
      [key]
      when key in [:armour_percent, :evasion_percent, :shield_percent, :attack_damage, :physical_damage, :skill_speed] ->
        class_line(key, n)

      _ ->
        nil
    end
  end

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
  defp scope(:critical_unique), do: {:critical_damage_bonus, :increase, :unique_enemy}
  defp scope(:hit_unique), do: {:hit_damage, :increase, :unique_enemy}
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
  defp scope(:area_of_effect), do: {:area_of_effect, :increase, :always}
  defp scope(:duration), do: {:poison_duration, :increase, :always}
  defp scope(:faster), do: {:poison_rate, :faster, :always}
  defp scope(:necrotic_weapon), do: {:poison_type, :convert, :this_weapon}
  defp scope(:poison_weapon), do: {:poison, :guarantee, :this_weapon}
  defp scope(:all_hit_damage), do: {:poison_damage_sources, :allow_all, :hit}
  defp scope(:evasion_to_armour), do: {:evasion, :convert, :always}
  defp scope(:shield_to_mana), do: {:shield, :convert, :always}
  defp scope(:fixed_life), do: {:life, :set, :always}
  defp scope(stat) when stat in @flags, do: {stat, :prevent, :always}

  defp scope(stat) when stat in [:two_companions, :distinct_companions],
    do: {:companions, :permission, :different_types}

  defp scope(stat) when stat in [:no_elemental_damage, :no_elemental_ailments, :no_item_spirit, :no_spirit],
    do: {stat, :prevent, :always}

  defp scope(stat)
       when stat in [
              :str_percent,
              :int_percent,
              :dex_percent,
              :attack_speed,
              :attack_damage,
              :physical_damage,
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

  # Chronomancer grants both effects on this one small passive. Review
  # the pair together, without treating Area of Effect as a search goal.
  defp read(
         %{id: "AscendancySorceress2Small8", hash: 43128, source: %{"stats" => raw} = source} = entry,
         %{class: "Sorceress", gear: %{"patch" => patch}} = input
       )
       when patch in ["1.0.0", "1.0.1"] do
    pair = %{"skill_speed_+%" => 4, "base_skill_area_of_effect_+%" => 6}

    if source["id"] == entry.id and raw === pair and matches_ascendancy?(entry) do
      {%{skill_speed: 4, area_of_effect: 6}, false}
    else
      {known, _} = read(%{source: source}, input)
      {known, true}
    end
  end

  defp read(%{source: %{"stats" => raw} = source} = entry, %{gear: %{"patch" => patch}})
       when patch in ["1.0.0", "1.0.1"] do
    # Embrace the Night also grants Nightguard. Only the Spirit restriction
    # is covered by this calculation.
    incomplete = source["granted_skill"] != nil or is_map_key(raw, "keystone_darkness")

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
    reviewed = Passive.checked(entry, values)
    {reviewed, reviewed != values or partial? or Enum.any?(@flags, &is_map_key(values, &1))}
  end

  defp read(%{source: nil, id: id, hash: hash, text: text, attributes: attributes}, %{
         class: class,
         gear: %{"patch" => patch}
       })
       when patch in ["1.0.0", "1.0.1"] do
    reviewed = Map.get(@class_bonuses, {class, id, hash}, %{})
    bonuses = Map.filter(reviewed, fn {stat, n} -> class_line(stat, n) in text end)
    # Only the single attack damage replacement has been reviewed as
    # a whole passive. Other matches establish the listed lines only.
    partial? = not (Map.has_key?(bonuses, :attack_damage) and length(text) == 1)
    {Map.merge(attributes, expand_defences(bonuses)), partial?}
  end

  defp read(_, _), do: {%{}, true}

  defp expand_defences(%{armour_evasion: n} = bonuses) do
    bonuses |> Map.delete(:armour_evasion) |> add(%{armour_percent: n, evasion_percent: n})
  end

  defp expand_defences(bonuses), do: bonuses

  defp class_line(:armour_percent, n), do: "#{n}% increased [Armour]"
  defp class_line(:armour_evasion, n), do: "#{n}% increased [Armour] and [Evasion] Rating"

  defp class_line(:attack_damage, n), do: "#{n}% increased [Attack] Damage"
  defp class_line(:attack_speed, n), do: "#{n}% increased [Attack] Speed"
  defp class_line(:physical_damage, n), do: "#{n}% increased [Physical] Damage"
  defp class_line(:skill_speed, n), do: "#{n}% increased [SkillSpeed|Skill Speed]"
  defp class_line(:evasion, n), do: "+#{n} to [Evasion] Rating"
  defp class_line(:shield, n), do: "+#{n} to maximum [EnergyShield|Energy Shield]"
  defp class_line(:evasion_percent, n), do: "#{n}% increased [Evasion|Evasion Rating]"
  defp class_line(:shield_percent, n), do: "#{n}% increased maximum [EnergyShield|Energy Shield]"

  def add(left, right) do
    Map.merge(left, right, fn _key, a, b -> a + b end)
  end

  # Apply the same exclusions to entered rolls, missing rolls and built-in
  # effects. An ignored blank must not make another source uncertain.
  def applies?(%{slot: "gloves"}, _, %{hand_wraps: 1}), do: false
  def applies?(_, :spirit, %{no_item_spirit: 1}), do: false
  def applies?(_, :spirit, %{no_spirit: n}) when n > 0, do: false
  def applies?(_, _, _), do: true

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

    for key <- item.flags, applies?(item, key, passives), into: values, do: {key, 1}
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
