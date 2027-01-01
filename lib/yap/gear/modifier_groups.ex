defmodule Yap.Gear.ModifierGroups do
  @moduledoc """
  Capture the stat groups behind unique modifier text during the same
  import as the item. These are candidates. A consumer still has to
  verify the item, every group and each use of the stats separately.
  """
  alias Yap.GameData

  # Existing immutable 1.0 archives kept implicit modifiers but omitted
  # explicit ones. These rows were checked against mods.json at each of
  # the following RePoE commits. A new revision needs its own evidence.
  @archives ~w(0b5ccbb3023a3a0ca19f1a23bf42a339c0c6ca00 a81cb43314612d1f577f0ad08f413cc8a6f92f64 b2956487d3a34dfc09f4a6c02b5e8dbb93b1e60d)
  @groups [
    {"(150-250)% increased bonuses gained from Equipped [Quiver]", ~w(UniqueQuiverModifierEffect1),
     [{"quiver_mod_effect_+%", 150, 250}]},
    {"[Gain] (30-40)% of Damage as Extra [Chaos] Damage", ~w(UniqueDamageAddedAsChaos1),
     [{"non_skill_base_all_damage_%_to_gain_as_chaos", 30, 40}]},
    {"20% reduced maximum Life", ~w(UniqueMaximumLifeIncrease3 UniqueMaximumLifeIncrease5),
     [{"maximum_life_+%", -20, -20}]},
    {"30% reduced Global [Armour], [Evasion] and [EnergyShield|Energy Shield]", ~w(UniqueAllDefences1),
     [{"global_armour_evasion_energy_shield_+%", -30, -30}]},
    {"(75-110)% increased [Physical] Damage", ~w(UniqueLocalIncreasedPhysicalDamagePercent30),
     [{"local_physical_damage_+%", 75, 110}]},
    {"+(30-50) to [Spirit|Spirit]", ~w(UniqueIncreasedSpirit11 UniqueIncreasedSpirit17),
     [{"base_spirit_from_equipment", 30, 50}]},
    {"(25-50)% increased [Totem] Life", ~w(UniqueTotemLife1), [{"totem_life_+%", 25, 50}]},
    {"Hits with this weapon have (1-2) to (3-4) Added [Physical] Damage per 10 [Spirit]",
     ~w(UniqueLocalAddedPhysicalPerSpirit1),
     [
       {"local_hits_minimum_added_physical_damage_per_10_spirit", 1, 2},
       {"local_hits_maximum_added_physical_damage_per_10_spirit", 3, 4},
       {"totem_art_variation_from_ancestral_commander_unique", 10, 10}
     ]},
    {"100% increased [Reservation] [Efficiency] of [Totem] Skills", ~w(UniqueTotemReservationEfficiency1),
     [{"totem_reservation_efficiency_+%", 100, 100}]},
    {"Place up to your [Totem] [Limit] when placing a [Ballista] [Totem]", ~w(UniquePlaceAllTotems1),
     [{"when_placing_a_ballista_totem_place_totems_equal_to_your_max_totem_count", 1, 1}]},
    {"[AncestralBond|Ancestral Bond]", ~w(UniqueAncestralBond1), [{"keystone_ancestral_bond", 1, 1}]}
  ]

  @reviewed Map.new(@groups, fn {line, ids, ranges} ->
              stats = for {id, low, high} <- ranges, do: %{"id" => id, "min" => low, "max" => high}
              key = line |> GameData.plain() |> String.downcase()
              {key, [%{"ids" => ids, "stats" => stats, "text" => line}]}
            end)

  def reviewed, do: @reviewed

  def attach(%{"format" => 1, "repoe_revision" => revision} = gear) when revision in @archives,
    do: Map.put_new(gear, "unique_modifiers", @reviewed)

  def attach(gear), do: gear

  def for_items(bases, uniques, mods) do
    lines = for {_, item} <- uniques, line <- item["effects"] || [], do: plain(line)
    Map.take(compile(bases, mods), lines)
  end

  # Preserve disagreement. Group only exact stat arrays, including signed
  # bounds and invisible secondary stats. Multi-line groups and grants
  # cannot be interpreted as independent single-line bonuses.
  def compile(bases, mods) do
    candidates =
      for {_, matches} <- index(bases, mods, true),
          %{scope: "item"} = mod <- matches,
          line <- mod.lines,
          line != "",
          do: {line, mod}

    for {line, group} <- Enum.group_by(candidates, &elem(&1, 0), &elem(&1, 1)),
        Enum.all?(group, &(length(&1.lines) == 1 and match?([_ | _], &1.stats) and plain_modifier?(mods[&1.id]))),
        into: %{} do
      entries =
        for {{stats, text}, ids} <- Enum.group_by(group, &{&1.stats, mods[&1.id]["text"]}, & &1.id) do
          %{"ids" => Enum.sort(ids), "stats" => stats, "text" => text}
        end

      {line, Enum.sort_by(entries, & &1["ids"])}
    end
  end

  def plain_modifier?(record) do
    Enum.all?(~w(adds_tags grants_effects grants_skill_gems), &(record[&1] in [nil, []]))
  end

  def index(bases, mods), do: index(bases, mods, false)

  defp index(bases, mods, all) do
    implicit = MapSet.new(for {_, base} <- bases, id <- base["implicits"] || [], do: id)

    for {id, %{"generation_type" => "unique", "domain" => domain, "text" => text} = data} <- mods,
        stats = data["stats"] || [],
        all or match?([_ | _], stats),
        is_binary(text) and text != "",
        domain in ["item", "flask"] or id in implicit,
        lines = Enum.map(String.split(text, ~r/\R/), &plain/1),
        all or "" not in lines do
      scope = if id in implicit, do: :implicit, else: domain
      %{id: id, scope: scope, lines: lines, stats: stats}
    end
    |> Enum.group_by(&hd(&1.lines))
  end

  def plain(line), do: line |> GameData.plain() |> String.split() |> Enum.join(" ") |> String.downcase()
end
