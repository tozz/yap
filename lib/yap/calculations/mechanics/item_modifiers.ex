defmodule Yap.Calculations.Mechanics.ItemModifiers do
  @moduledoc """
  Bind complete equipment sources to the same stat operations as the tree.
  The source contract identifies a variant and its modifier groups. No
  planner weights, calculated values or socket choices live on that list.

  A roll is input from a particular copy. A fixed number is also a modifier
  and scales with item effect. Permissions apply once, and a local weapon
  modifier already included in the displayed damage stays out of totals.
  """
  alias Yap.Calculations.Mechanics.{Modifiers, Release}
  alias Yap.Gear.ModifierGroups

  @sources %{
    "Widowhail" =>
      {"FourUniqueBow1", "Weapons/TwoHandWeapons/Bows/FourBow1", "Bow", {1, 0, 0, 0}, [],
       ~w(UniqueQuiverModifierEffect1)},
    "Ming's Heart" =>
      {"FourUniqueRing16", "Rings/FourRing6", "Ring", {20, 0, 0, 0}, ~w(RingImplicitChaosResistance1),
       ~w(UniqueDamageAddedAsChaos1 UniqueMaximumLifeIncrease3 UniqueAllDefences1)},
    "Ancestral Arbalest" =>
      {"FourUniqueCrossbow10_", "Weapons/TwoHandWeapons/Crossbows/FourCrossbow10", "Crossbow", {50, 49, 49, 0},
       ~w(CrossbowImplicitAdditionalPierce1),
       ~w(UniqueLocalIncreasedPhysicalDamagePercent30 UniqueIncreasedSpirit11 UniqueTotemLife1
         UniqueLocalAddedPhysicalPerSpirit1 UniqueTotemReservationEfficiency1 UniquePlaceAllTotems1 UniqueAncestralBond1)}
  }

  @implicit %{
    "RingImplicitChaosResistance1" =>
      {"+(7-13)% to [Resistances|Chaos Resistance]", "base_chaos_damage_resistance_%", 7, 13},
    "CrossbowImplicitAdditionalPierce1" =>
      {"Bolts [Pierce] 1 additional target", "crossbow_bolt_additional_number_of_targets_to_pierce", 1, 1}
  }
  @explicit for {line, [%{"ids" => [first | _]}] = groups} <- ModifierGroups.reviewed(),
                into: %{},
                do: {first, {line, groups}}

  @measurements %{
    quiver_effect: "Equipped quiver bonuses (%)",
    chaos: "Chaos resistance (%)",
    extra_chaos: "Damage gained as extra chaos (%)",
    spirit: "Spirit",
    totem_life: "Totem life (%)",
    physical_min_per_spirit: "Minimum physical damage per 10 Spirit",
    physical_max_per_spirit: "Maximum physical damage per 10 Spirit"
  }

  # These item-local inputs have no independent passive equivalent.
  @equipment %{
    "base_spirit_from_equipment" => [:spirit],
    "local_physical_damage_+%" => [:local_physical_damage],
    "crossbow_bolt_additional_number_of_targets_to_pierce" => [:bolt_pierce],
    "local_hits_minimum_added_physical_damage_per_10_spirit" => [:physical_min_per_spirit],
    "local_hits_maximum_added_physical_damage_per_10_spirit" => [:physical_max_per_spirit],
    "totem_art_variation_from_ancestral_commander_unique" => [:totem_art],
    "totem_reservation_efficiency_+%" => [:totem_efficiency],
    "when_placing_a_ballista_totem_place_totems_equal_to_your_max_totem_count" => [:place_ballistas]
  }

  def labels, do: Map.to_list(@measurements)
  def reviewed?(game_id), do: is_map_key(@sources, game_id)

  # Include the input evidence even if it no longer binds. A release
  # with a changed stat group must appear in the data delta.
  def evidence(%{"game_id" => id}, gear) when is_map_key(@sources, id) do
    {_, _, _, _, implicit, explicit} = @sources[id]
    lines = Enum.map(explicit, fn key -> elem(@explicit[key], 0) end)
    {Map.take(gear["mods"] || %{}, implicit), Map.take(gear["unique_modifiers"] || %{}, lines)}
  end

  def evidence(_, _), do: nil

  def pending(gear) do
    present = for {_, item} <- gear["uniques"], bind(item, gear), do: item["game_id"]
    Map.keys(@sources) -- present
  end

  def bind(
        %{
          "game_id" => id,
          "visual_id" => visual,
          "base" => "Metadata/Items/" <> path,
          "status" => "matched",
          "item_class" => type,
          "required_level" => nil,
          "effects" => lines
        } = item,
        gear
      )
      when is_map_key(@sources, id) and is_list(lines) do
    with true <- Release.checked?(gear) and Release.item?(gear, item) and not Release.held_base?(gear, item["base"]),
         {^visual, ^path, ^type, {level, str, dex, int}, implicit, explicit} <- @sources[id],
         %{
           "item_class" => ^type,
           "implicits" => ^implicit,
           "drop_level" => ^level,
           "requirements" => requirements,
           "skills_granted" => nil,
           "grants_buff" => nil
         } <- gear["bases"][item["base"]],
         true <- requirements?(type, requirements, level, str, dex, int),
         true <-
           (item["implicit_count"] || 0) == length(implicit) and length(lines) == length(implicit) + length(explicit),
         groups = Enum.zip_with(implicit ++ explicit, lines, &group(&1, &2, gear)),
         false <- nil in groups,
         effects = Enum.flat_map(List.flatten(groups), &operations/1),
         false <- nil in effects,
         true <- Enum.uniq_by(effects, & &1.stat) == effects do
      %{
        effects: effects,
        requirements: %{level: level, str: str, dex: dex, int: int},
        fields:
          for(
            %{kind: :roll, stat: stat, value: {lo, hi}} <- effects,
            do: {stat, Map.fetch!(@measurements, stat), lo..hi}
          ),
        fixed: for(%{kind: :fixed, stat: stat, value: n} <- effects, into: %{}, do: {stat, n}),
        flags: for(%{kind: :permission, stat: stat} <- effects, do: stat)
      }
    else
      _ -> nil
    end
  end

  def bind(_, _), do: nil

  # The reviewed Amethyst Ring has a level requirement and no
  # attribute requirements. Other bases with missing data remain unknown.
  defp requirements?("Ring", nil, 20, 0, 0, 0), do: true

  defp requirements?(_, requirements, level, str, dex, int),
    do: requirements == %{"level" => level, "strength" => str, "dexterity" => dex, "intelligence" => int}

  defp group(id, line, gear) when is_map_key(@implicit, id) do
    {text, raw, low, high} = @implicit[id]
    expected = [%{"id" => raw, "min" => low, "max" => high}]

    with %{"stats" => ^expected, "domain" => "item", "generation_type" => "unique", "text" => ^text} = mod <-
           gear["mods"][id],
         true <- ModifierGroups.plain_modifier?(mod) and Yap.GameData.plain(text) == line do
      expected
    else
      _ -> nil
    end
  end

  defp group(id, line, gear) when is_binary(line) do
    {text, [%{"stats" => stats}] = expected} = Map.fetch!(@explicit, id)
    if String.downcase(line) == text and gear["unique_modifiers"][text] == expected, do: stats
  end

  defp group(_, _, _), do: nil

  defp operations(%{"id" => id, "min" => low, "max" => high}) do
    for stat <- Modifiers.keys(id) || @equipment[id] || [nil] do
      kind = projection(stat, low, high)
      if kind, do: %{stat: stat, input: id, kind: kind, value: if(low == high, do: low, else: {low, high})}
    end
  end

  defp projection(nil, _, _), do: nil
  defp projection(:totem_art, 10, 10), do: :display
  defp projection(:local_physical_damage, _, _), do: :included
  defp projection(stat, 1, 1) when stat in [:ancestral_bond, :place_ballistas], do: :permission
  defp projection(_, n, n), do: :fixed
  defp projection(stat, _, _) when is_map_key(@measurements, stat), do: :roll
  defp projection(_, _, _), do: nil

  def facts(nil), do: []

  def facts(gear) do
    for {key, item} <- gear["uniques"] || %{},
        binding = bind(item, gear),
        op <- binding.effects do
      node = %{id: item["game_id"], name: item["name"]}
      fact = Modifiers.fact({:unique, "unique:" <> key}, node, op.stat, op.value, false)

      conditions =
        case op.kind do
          :roll -> [:measured_roll, :equipped]
          :included -> [:included_in_displayed_damage, :equipped]
          _ -> [:equipped]
        end

      caps =
        cond do
          op.kind in [:display, :included] -> [:recognize]
          op.stat in [:bolt_pierce] -> [:recognize, :calculate]
          true -> [:recognize, :calculate, :combat]
        end

      %{fact | input_keys: [op.input], conditions: conditions ++ fact.conditions, capabilities: caps}
    end
  end
end
