defmodule Yap.Calculations.Profiles do
  @moduledoc """
  The reviewed item rules. Bind a rule to the entire item description.
  A changed or extra effect could invalidate the interactions we know.
  Lines marked :outside are retained as evidence, never evaluated.
  """

  @profiles %{
    "Snakebite" =>
      {"FourUniqueGlovesDex5_", "Armours/Gloves/FourGlovesDex5",
       [
         {"(40-60)% increased Evasion Rating", :outside},
         {"+(7-17)% to Chaos Resistance", {:chaos, "Chaos resistance (%)", 7..17}},
         {"(6-10) Life Regeneration per second", :outside},
         {"(20-30)% chance to Poison on Hit", {:poison_chance, "Poison chance (%)", 20..30}},
         {"Targets can be affected by +1 of your Poisons at the same time", :extra_poison}
       ]},
    "Plaguefinger" =>
      {"FourUniqueGlovesDexInt1", "Armours/Gloves/FourGlovesDexInt1",
       [
         {"(30-50)% increased Evasion and Energy Shield", :outside},
         {"(4-6)% increased Attack Speed", {:attack_speed, "Attack speed (%)", 4..6}},
         {"Cannot inflict Elemental Ailments", :no_elemental_ailments},
         {"All Damage from Hits Contributes to Poison Magnitude", :all_hit_damage},
         {"(20-30)% chance to Poison on Hit", {:poison_chance, "Poison chance (%)", 20..30}}
       ]},
    "Splinter of Loratta" =>
      {"FourUniqueSpear1", "Weapons/OneHandWeapons/OneHandSpears/FourSpear1",
       [
         {"Grants Skill: Spear Throw", :outside},
         {"Adds (2-3) to (6-8) Physical Damage", :outside},
         {"Deal no Elemental Damage", :no_elemental_damage},
         {"20% increased Melee Strike Range with this weapon", :outside},
         {"Poison inflicted with this weapon is Necrotic", :necrotic_weapon},
         {"Always Poison on Hit with this weapon", :poison_weapon}
       ]},
    "Yriel's Fostering" =>
      {"FourUniqueBodyDex11", "Armours/BodyArmours/FourBodyDex11",
       [
         {"(15-20)% increased Effect of your Mark Skills", :outside},
         {"(100-150)% increased Evasion Rating", :outside},
         {"+(80-120) to maximum Life", {:life, "Maximum life", 80..120}},
         {"+(10-30) to Spirit", {:spirit, "Spirit", 10..30}},
         {"(40-60)% reduced Duration of Bleeding on You", :outside},
         {"(40-60)% reduced Poison Duration on you", :outside},
         {"You can have two Companions of different types", :two_companions}
       ]},
    "Sylvan's Effigy" =>
      {"FourUniqueSceptre14", "Weapons/OneHandWeapons/Sceptres/FourSceptre2",
       [
         {"Grants Skill: Level (1-20) Discipline", :outside},
         {"Grants Skill: Level (1-20) Azmerian Wolf", :outside},
         # This is local to the sceptre. Use its displayed total so the
         # modifier and quality never multiply the rest of the equipment.
         {"(50-75)% increased Spirit", {:spirit, "Spirit shown on the sceptre", 0..999}},
         {"Allies in your Presence Regenerate (50-100) Life per second", :outside},
         {"+(6-12) to all Attributes", {:all, "All attributes", 6..12}},
         {"Companions deal (50-100)% increased damage to your Marked targets", :outside},
         {"You can have any number of Companions of different types", :distinct_companions}
       ]}
  }

  @requirements %{
    "Snakebite" => {nil, 33, 0, 42, 0},
    "Plaguefinger" => {nil, 4, 0, 6, 6},
    "Splinter of Loratta" => {nil, 1, 0, 0, 0},
    "Yriel's Fostering" => {nil, 54, 0, 86, 0},
    "Sylvan's Effigy" => {62, 6, 0, 0, 12}
  }

  def fetch(
        %{
          "status" => "matched",
          "game_id" => id,
          "visual_id" => visual,
          "base" => "Metadata/Items/" <> base,
          "effects" => effects
        } = item,
        %{"patch" => patch, "bases" => bases}
      )
      when patch in ["1.0.0", "1.0.1"] and is_list(effects) do
    with {^visual, ^base, rules} <- @profiles[id],
         %{"level" => lvl, "strength" => str, "dexterity" => dex, "intelligence" => int} <-
           bases[item["base"]]["requirements"],
         true <- @requirements[id] == {item["required_level"], lvl, str, dex, int},
         true <- Enum.map(rules, &elem(&1, 0)) == effects do
      outside = for {line, :outside} <- rules, do: line
      {fields, flags} = for({_, op} <- rules, op != :outside, do: op) |> Enum.split_with(&is_tuple/1)
      {:ok, fields, flags, outside}
    else
      _ -> :unreviewed
    end
  end

  def fetch(_, _), do: :unreviewed

  # A reviewed restriction can invalidate an otherwise useful combination.
  # Keep the ordinary item form and unreviewed rolls for these partial
  # profiles. In particular, a line granting extra poison capacity on a
  # weapon with Avatar of Fire is not a reason to recommend that weapon.
  @restrictions %{
    "Kaom's Heart" => {"FourUniqueBodyStr14", "Armours/BodyArmours/FourBodyStr14", "You have no Spirit", :no_spirit},
    "Xoph's Blood" => {"FourUniqueBreach4a", "Amulets/FourAmulet3", "Avatar of Fire", :only_fire},
    "The Flame of Hope" => {"FourUniqueBow15", "Weapons/TwoHandWeapons/Bows/FourBow10", "Avatar of Fire", :only_fire}
  }

  def restriction(
        %{
          "status" => "matched",
          "game_id" => id,
          "visual_id" => visual,
          "base" => "Metadata/Items/" <> base,
          "effects" => effects
        },
        %{"patch" => patch}
      )
      when patch in ["1.0.0", "1.0.1"] and is_list(effects) do
    with {^visual, ^base, line, flag} <- @restrictions[id],
         true <- line in effects do
      {flag, List.delete(effects, line)}
    else
      _ -> nil
    end
  end

  def restriction(_, _), do: nil

  @doc "Compute the review queue from any immutable snapshot, including removed identities."
  def pending(%{"uniques" => uniques} = gear) do
    reviewed =
      for {_, item} <- uniques,
          match?({:ok, _, _, _}, fetch(item, gear)) or not is_nil(restriction(item, gear)),
          do: item["game_id"]

    Enum.sort((Map.keys(@profiles) ++ Map.keys(@restrictions)) -- reviewed)
  end
end
