defmodule Yap.Calculations.Rules do
  @moduledoc """
  Reviewed passive contributions. Only source IDs whose meaning is understood
  enter a total. A new, conditional or differently scoped stat never falls
  through to a similarly spelled additive stat.
  """

  @version 2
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
    "base_spirit" => [:spirit],
    "spirit_+%" => [:spirit_percent],
    "base_fire_damage_resistance_%" => [:fire],
    "base_cold_damage_resistance_%" => [:cold],
    "base_lightning_damage_resistance_%" => [:lightning],
    "base_resist_all_elements_%" => [:fire, :cold, :lightning],
    "base_chaos_damage_resistance_%" => [:chaos],
    "attack_damage_+%" => [:attack_damage],
    "attack_speed_+%" => [:attack_speed],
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
    "keystone_giants_blood" => [:giants_blood],
    "global_item_attribute_requirements_+%" => [:requirements],
    "global_weapon_attribute_requirements_+%" => [:weapon_requirements],
    "ignore_attribute_requirements_for_gloves" => [:ignore_gloves],
    "can_fulfill_dexterity_requirements_with_intelligence" => [:int_for_dex],
    "cannot_gain_spirit_from_equipment" => [:no_item_spirit],
    "keystone_darkness" => [:no_spirit],
    "display_passive_attribute_text" => []
  }

  # These class replacements have no numeric source in the export. Verify
  # all three fields against the effective node, including its tooltip. A
  # future replacement must be reviewed before it can match.
  @shadow_damage %{
    {"shadow_class_start1", 19902} => 10,
    {"shadow_class_start2_", 32558} => 10,
    {"shadow_class_start3", 35114} => 8,
    {"shadow_class_start4", 50624} => 8,
    {"shadow_class_start15__", 39740} => 10,
    {"shadow_class_start17", 1907} => 10
  }

  def version, do: @version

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
  defp scope(:opening_chance), do: {:poison_chance, :add, :unpoisoned}
  defp scope(:slowed_duration), do: {:poison_duration, :increase, :slowed}
  defp scope(:maim), do: {:maim_chance, :add, :attack_hit_on_poisoned}
  defp scope(:wither), do: {:wither_chance, :add, :per_necrotic_poison}
  defp scope(:reapply), do: {:necrotic_poison_chance, :add, :ordinary_poison_expiry}
  defp scope(:lethal), do: {:ordinary_poison, :prevent, :ordinary_poison_present}
  defp scope(:extra_poison), do: {:poison_limit, :add, :always}
  defp scope(:poison), do: {:poison_magnitude, :increase, :always}
  defp scope(:duration), do: {:poison_duration, :increase, :always}
  defp scope(:faster), do: {:poison_rate, :faster, :always}
  defp scope(:necrotic_weapon), do: {:poison_type, :convert, :this_weapon}
  defp scope(:poison_weapon), do: {:poison, :guarantee, :this_weapon}
  defp scope(:all_hit_damage), do: {:poison_damage_sources, :allow_all, :hit}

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

  defp read(%{source: %{"stats" => raw} = source}, %{gear: %{"patch" => patch}}) when patch in ["1.0.0", "1.0.1"] do
    # Embrace the Night also grants Nightguard. Only the Spirit restriction
    # is covered by this calculation.
    incomplete = source["granted_skill"] != nil or is_map_key(raw, "keystone_darkness")

    for {id, value} <- raw, reduce: {%{}, incomplete} do
      {sums, partial?} ->
        case @stats[id] do
          keys when is_list(keys) and is_integer(value) ->
            {add(sums, Map.new(keys, &{&1, value})), partial?}

          _ ->
            {sums, true}
        end
    end
  end

  defp read(%{source: nil, id: id, hash: hash, text: text, attributes: attributes}, %{
         class: class,
         gear: %{"patch" => patch}
       })
       when patch in ["1.0.0", "1.0.1"] do
    value = if class == "Shadow", do: @shadow_damage[{id, hash}]

    if is_integer(value) and text == ["#{value}% increased [Attack] Damage"] do
      {%{attack_damage: value}, false}
    else
      {attributes, true}
    end
  end

  defp read(_, _), do: {%{}, true}

  def add(left, right) do
    Map.merge(left, right, fn _key, a, b -> a + b end)
  end

  # Apply the same exclusions to entered rolls, missing rolls and built-in
  # effects. An ignored blank must not make another source uncertain.
  def applies?(%{slot: "gloves"}, _, %{hand_wraps: 1}), do: false
  def applies?(_, :spirit, %{no_item_spirit: 1}), do: false
  def applies?(_, :spirit, %{no_spirit: 1}), do: false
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

  def attributes(base, totals) do
    for {key, flat, factor} <- [{"str", :str, :str_percent}, {"dex", :dex, :dex_percent}, {"int", :int, :int_percent}],
        into: %{} do
      raw = base[key] + Map.get(totals, flat, 0) + Map.get(totals, :all, 0)
      final = 100 + Map.get(totals, :final_attributes, 0)
      {flat, div(raw * (100 + Map.get(totals, factor, 0)) * final, 10_000)}
    end
  end
end
