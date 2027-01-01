defmodule Yap.Calculations.Profiles do
  @moduledoc """
  The reviewed item rules. Bind a rule to the entire item description.
  A changed or extra effect could invalidate the interactions we know.
  Lines marked :outside do not feed equipment totals. A verified profile
  can still supply an interaction through a separately checked source.
  """

  alias Yap.Calculations.Mechanics.Release
  import Yap.Calculations.Mechanics.Release, only: [checked: 1]

  @profiles %{
    "Treefingers" =>
      {"FourUniqueGlovesStr2", "Armours/Gloves/FourGlovesStr2",
       [
         {"(30-60)% increased Armour", :outside},
         {"Adds (6-10) to (12-16) Physical Damage to Attacks", :outside},
         {"5% reduced Attack Speed", :reduced_attack_speed},
         {"+(15-20) to Strength", {:str, "Strength", 15..20}},
         {"(20-30)% increased Stun Buildup", :outside},
         {"Ignore Strength Requirements of main hand Weapon", :ignore_main_strength},
         {"Giant's Blood", :giants_blood}
       ]},
    "The Hammer of Faith" =>
      {"FourUniqueTwoHandMace13", "Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace13",
       [
         {"(300-350)% increased Physical Damage", :outside},
         {"10% reduced Attack Speed", :outside},
         {"+10% to all Elemental Resistances", :hammer_resistances},
         {"50% increased Mana Regeneration Rate", :hammer_regeneration},
         {"Every 10 seconds, gain a random non-damaging Shrine buff for 20 seconds", :outside}
       ]},
    "Trenchtimbre" =>
      {"FourUniqueOneHandMace4", "Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace4",
       [
         {"25% increased Melee Strike Range with this weapon", :outside},
         {"Adds (13-15) to (22-25) Physical Damage", :outside},
         {"(20-30)% increased Attack Speed", :outside},
         {"+(1-2) to Level of all Minion Skills", :outside},
         {"Increases and Reductions to Minion Attack Speed also affect you", :outside}
       ]},
    "Caged Mammoth" =>
      {"FourGlovesStr7", "Armours/Gloves/FourGlovesStr7",
       [
         {"(80-110)% increased Armour", :outside},
         {"Adds 10 to 15 Physical Damage to Attacks", :outside},
         {"Aftershocks of Slam skills have (10-20)% chance to create Jagged Ground",
          {:ground_chance, "Jagged Ground chance (%)", 10..20}},
         {"(20-30)% increased Glory generation", :outside},
         {"Melee Skills have (25-75)% reduced Detonation Time", :outside},
         {"10% Surpassing chance for Slam Skills you use yourself to cause an Aftershock", :slam_chance}
       ]},
    "Tidebreaker" =>
      {"FourUniqueTwoHandMace9", "Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace9",
       [
         {"Grants Skill: Level (1-20) Anchor Drop", :outside},
         {"(140-180)% increased Physical Damage", :outside},
         {"+(2-3) to Level of all Melee Skills", {:melee_ranks, "Levels to melee skills", 2..3}},
         {"+(20-30) to Intelligence", {:int, "Intelligence", 20..30}},
         {"Causes (150-200)% increased Stun Buildup", :outside},
         {"All Damage from Hits with this Weapon Contributes to Chill Magnitude", :outside},
         {"Trigger Anchor Drop Skill when you Heavy Stun Rare and Unique Enemies", :anchor_on_stun}
       ]},
    "Hrimnor's Hymn" =>
      {"FourUniqueTwoHandMace2", "Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace2",
       [
         {"Causes (20-40)% increased Stun Buildup", :outside},
         {"(80-120)% increased Physical Damage", :outside},
         {"+(10-15) to Strength", {:str, "Strength", 10..15}},
         {"Gain (10-20) Life per enemy killed", :outside},
         {"Slam Skills you use yourself cause an additional Aftershock", :additional_slam_aftershock}
       ]},
    "Greentusk" =>
      {"FourUniqueOneHandSword1c", "Weapons/OneHandWeapons/OneHandSwords/FourOneHandSword3",
       [
         {"Grants Skill: Parry", :outside},
         {"Parried lasts for an additional +(1-2) second", :extra_parried_second},
         {"Adds (8-12) to (14-20) Physical Damage", :outside},
         {"(10-15)% increased Attack Speed", :outside},
         {"+(10-20) to Dexterity", {:dex, "Dexterity", 10..20}},
         {"Engage applies Parried on Hit while in Off-hand", :offhand_engage},
         {"Hits do not remove the Parried Debuff while in your Main Hand", :outside},
         {"All Hits count as Consuming the Parried Debuff while in your Main Hand", :outside}
       ]},
    "The Flame of Hope" =>
      {"FourUniqueBow15", "Weapons/TwoHandWeapons/Bows/FourBow10",
       [
         {"Grants Skill: Level (1-20) Blazing Vortex", :outside},
         {"Targets can be affected by +1 of your Poisons at the same time", :outside},
         {"Adds (152-195) to (449-517) Fire Damage", :outside},
         {"(13-18)% increased Attack Speed", :outside},
         {"Ignites inflicted with this Weapon Spread to other", :outside},
         {"Enemies that stay within 2 metres for 0.5 seconds", :outside},
         {"Modifiers which make Ignite deal damage faster also affect how quickly it Spreads", :outside},
         {"Ignites you inflict deal Damage (50-100)% faster", :outside},
         {"Avatar of Fire", :only_fire}
       ]},
    "Gloomform" =>
      {"FourUniqueBodyDexInt2", "Armours/BodyArmours/FourBodyDexInt2",
       [
         {"Grants Skill: Level (1-20) Shadow Illusion", :outside},
         {"(100-150)% increased Evasion and Energy Shield", :outside},
         {"+(10-20) to Dexterity", {:dex, "Dexterity", 10..20}},
         {"+(10-20)% to Fire Resistance", {:fire, "Fire resistance (%)", 10..20}},
         {"20% reduced Light Radius", :outside},
         {"Evasion Rating is doubled while Sprinting", :outside},
         {"Enemies in your Presence are Blinded", :outside}
       ]},
    "The Hallowed Monarch" =>
      {"FourUniqueHelmetStrInt10", "Armours/Helmets/FourHelmetStrInt7",
       [
         {"Grants Skill: Level (1-20) Holyflame Link", :outside},
         {"(150-200)% increased Armour and Energy Shield", :outside},
         {"+(10-15) to all Attributes", {:all, "All attributes", 10..15}},
         {"+(10-15)% to all Elemental Resistances", {:elemental_resistances, "All elemental resistances (%)", 10..15}},
         {"50% increased Light Radius", :outside},
         {"On Killing a Rare monster, a random Linked Minion gains its Modifiers for 60 seconds", :outside}
       ]},
    "Windscream" =>
      {"FourUniqueBootsInt5", "Armours/Boots/FourBootsInt5",
       [
         {"(15-20)% increased Movement Speed", :outside},
         {"(50-100)% increased Energy Shield", :outside},
         {"+(10-20) to Intelligence", {:int, "Intelligence", 10..20}},
         {"Curse Skills have (10-20)% increased Cast Speed", :outside},
         {"Curses have no Activation Delay", :outside},
         {"Whispers of Doom", :outside}
       ]},
    "Nightscale" =>
      {"FourUniqueGlovesInt6", "Armours/Gloves/FourGlovesInt6",
       [
         {"Grants Skill: Level (1-20) Siren's Scales", :outside},
         {"(60-100)% increased Energy Shield", :outside},
         {"(30-40)% increased Critical Hit Chance", :outside},
         {"+(10-20) to Intelligence", {:int, "Intelligence", 10..20}},
         {"+(20-30)% to Cold Resistance", {:cold, "Cold resistance (%)", 20..30}},
         {"100% increased Mana Regeneration Rate if you've dealt a Critical Hit Recently", :outside}
       ]},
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
         {"Companions deal (50-100)% increased damage to your Marked targets",
          {:marked_companion_damage, "Companion damage against your Marked targets (%)", 50..100}},
         {"You can have any number of Companions of different types", :distinct_companions}
       ]}
  }

  @requirements %{
    "Treefingers" => {nil, 11, 16, 0, 0},
    "The Hammer of Faith" => {nil, 61, 108, 0, 0},
    "Trenchtimbre" => {nil, 16, 31, 0, 0},
    "Caged Mammoth" => {nil, 54, 67, 0, 0},
    "Tidebreaker" => {nil, 45, 80, 0, 0},
    "Hrimnor's Hymn" => {nil, 4, 11, 0, 0},
    "Greentusk" => {nil, 10, 11, 15, 0},
    "The Flame of Hope" => {nil, 50, 0, 89, 0},
    "Gloomform" => {nil, 11, 0, 13, 13},
    "The Hallowed Monarch" => {nil, 54, 42, 0, 42},
    "Windscream" => {nil, 33, 0, 0, 45},
    "Nightscale" => {nil, 45, 0, 0, 56},
    "Snakebite" => {nil, 33, 0, 42, 0},
    "Plaguefinger" => {nil, 4, 0, 6, 6},
    "Splinter of Loratta" => {nil, 1, 0, 0, 0},
    "Yriel's Fostering" => {nil, 54, 0, 86, 0},
    "Sylvan's Effigy" => {62, 6, 0, 0, 12}
  }

  @doc false
  def reviewed_ids, do: Map.keys(@profiles)

  def fetch(
        %{
          "status" => "matched",
          "game_id" => id,
          "visual_id" => visual,
          "base" => "Metadata/Items/" <> base,
          "effects" => effects
        } = item,
        %{"bases" => bases} = gear
      )
      when checked(gear) and is_list(effects) do
    with true <- Release.item?(gear, item),
         {^visual, ^base, rules} <- @profiles[id],
         true <- verified_implicits?(item, gear),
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

  # The unique's display line shows a range. Only the base modifier
  # establishes the fixed duration used by Engage on these releases.
  defp verified_implicits?(%{"game_id" => "Greentusk"} = item, gear) do
    with 2 <- item["implicit_count"],
         ["SwordImplicitDisplayOffHandParry1", "SwordImplicitBaseParryDuration1" = mod] <-
           gear["bases"][item["base"]]["implicits"],
         %{"type" => "ParryBaseDuration", "stats" => [%{"id" => "parry_duration_ms_+", "min" => 1000, "max" => 1000}]} <-
           gear["mods"][mod] do
      true
    else
      _ -> false
    end
  end

  defp verified_implicits?(_, _), do: true

  @doc false
  def measurement_labels do
    for {_, {_, _, rules}} <- @profiles, {_, {key, label, _}} <- rules, uniq: true, do: {key, label}
  end

  # Only called for exact profile matches. Use the same pinned identifiers
  # as base weapons and passive grants so changing the provider is allowed.
  def grants(%{"game_id" => "The Flame of Hope"}), do: ["Metadata/Items/Gem/SkillGemBlazingVortex"]
  def grants(%{"game_id" => "Tidebreaker"}), do: ["Metadata/Items/Gem/SkillGemAnchorDrop"]

  def grants(%{"game_id" => "Sylvan's Effigy"}),
    do: ~w(Metadata/Items/Gems/SkillGemDiscipline Metadata/Items/Gems/SkillGemAzmerianWolf)

  def grants(%{"game_id" => "Splinter of Loratta"}), do: ["Metadata/Items/Gem/SkillGemPlayerDefaultSpearThrow"]
  def grants(%{"game_id" => "Gloomform"}), do: ["Metadata/Items/Gem/SkillGemShadowIllusion"]
  def grants(%{"game_id" => "The Hallowed Monarch"}), do: ["Metadata/Items/Gem/SkillGemHolyflameLink"]
  def grants(%{"game_id" => "Nightscale"}), do: ["Metadata/Items/Gems/SkillGemSirensScales"]
  def grants(_), do: []

  # A reviewed restriction can invalidate an otherwise useful combination.
  # Keep the ordinary item form and unreviewed rolls for these partial
  # profiles. In particular, a line granting extra poison capacity on a
  # weapon with Avatar of Fire is not a reason to recommend that weapon.
  @restrictions %{
    "Call of the Brotherhood" =>
      {"FourUniqueRing15", "Rings/FourRing5", "100% of Lightning Damage Converted to Cold Damage", :lightning_to_cold},
    "Whisper of the Brotherhood" =>
      {"FourUniqueRing12", "Rings/FourRing4", "100% of Cold Damage Converted to Lightning Damage", :cold_to_lightning},
    "Original Sin" =>
      {"FourUniqueRing18", "Rings/FourRing6", "100% of Elemental Damage Converted to Chaos Damage", :elemental_to_chaos},
    "The Prisoner's Manacles" =>
      {"FourUniqueGlovesStrInt4", "Armours/Gloves/FourGlovesStrInt4",
       ["Cannot Immobilise enemies", "100% increased Attribute Requirements"], :no_immobilise},
    "Tyranny's Grip" =>
      {"FourUniqueSpear2", "Weapons/OneHandWeapons/OneHandSpears/FourSpear2", "Cannot use Projectile Attacks",
       :no_projectile_attacks},
    "Chainsting" =>
      {"FourUniqueSpear3", "Weapons/OneHandWeapons/OneHandSpears/FourSpear3",
       "All Damage from Hits with this Weapon Contributes to Pin Buildup", :all_hits_pin},
    "Skysliver" =>
      {"FourUniqueSpear4_", "Weapons/OneHandWeapons/OneHandSpears/FourSpear4",
       ["No Physical Damage", "Adds 1 to (80-120) Lightning Damage"], :skysliver},
    "The Sentry" =>
      {"FourUniqueQuarterstaff3", "Weapons/TwoHandWeapons/Staves/FourQuarterstaff3",
       ["No Physical Damage", "Adds (25-32) to (40-50) Fire Damage"], :sentry},
    "Periphery" =>
      {"FourUniqueBow14", "Weapons/TwoHandWeapons/Bows/FourBowUnique1",
       "Elemental Damage from Hits Contributes to Flammability, Ignite, and Chill Magnitudes, Freeze Buildup, and Shock Chance",
       :elemental_shock},
    "Voltaxic Rift" =>
      {"FourUniqueBow7", "Weapons/TwoHandWeapons/Bows/FourBow7Endgame",
       [
         "100% of Lightning Damage Converted to Chaos Damage",
         "Chaos Damage from Hits also Contributes to Shock Chance"
       ], :voltaxic},
    "The Three Dragons" =>
      {"FourUniqueHelmetDexInt6", "Armours/Helmets/FourHelmetDexInt6",
       [
         "Fire Damage from Hits Contributes to Shock Chance instead of Flammability and Ignite Magnitudes",
         "Cold Damage from Hits Contributes to Flammability and Ignite Magnitudes instead of Chill Magnitude or Freeze Buildup",
         "Lightning Damage from Hits Contributes to Freeze Buildup instead of Shock Chance"
       ], :three_dragons},
    "Ghostwrithe" =>
      {"FourUniqueBodyInt1_", "Armours/BodyArmours/FourBodyInt1", "35% of Maximum Life Converted to Energy Shield",
       :ghostwrithe},
    "Mask of the Sanguimancer" =>
      {"FourUniqueHelmetDexInt2_", "Armours/Helmets/FourHelmetDexInt2", "Blood Magic", :no_mana},
    "Blood Price" => {"FourUniqueHelmetStr8", "Armours/Helmets/FourHelmetStr8", "Blood Magic", :no_mana},
    "Visage of Ayah" => {"FourUniqueHelmetInt3", "Armours/Helmets/FourHelmetInt3", "Eldritch Battery", :shield_to_mana},
    "Mask of the Stitched Demon" =>
      {"FourUniqueHelmetInt5", "Armours/Helmets/FourHelmetInt5", "Cannot have Energy Shield", :no_shield},
    "Veil of the Night" =>
      {"FourUniqueHelmetStrInt4", "Armours/Helmets/FourHelmetStrInt4", "You have no Elemental Resistances",
       :no_elemental_resistances},
    "Glimpse of Chaos" =>
      {"FourUniqueUltimatum1", "Armours/Helmets/FourHelmetDexInt5", "Chaos Resistance is zero", :no_chaos_resistance},
    "Atziri's Acuity" => {"FourUniqueGlovesStr5", "Armours/Gloves/FourGlovesStr5", "Vaal Pact", :leech_only},
    "Maligaro's Virtuosity" =>
      {"FourUniqueGlovesDex6", "Armours/Gloves/FourGlovesDex6", "Your Critical Damage Bonus is 250%",
       :fixed_critical_bonus},
    "Queen of the Forest" =>
      {"FourUniqueBodyDex10", "Armours/BodyArmours/FourBodyDex10",
       "Other Modifiers to Movement Speed except for Sprinting do not apply", :no_movement_modifiers},
    "Kaom's Heart" => {"FourUniqueBodyStr14", "Armours/BodyArmours/FourBodyStr14", "You have no Spirit", :no_spirit},
    "Titanrot Cataphract" =>
      {"FourUniqueBodyStr5", "Armours/BodyArmours/FourBodyStr5", "You have no Life Regeneration", :no_life_regen},
    "The Leviathan" =>
      {"FourUniqueBodyStr10", "Armours/BodyArmours/FourBodyStr10", "You have no Lightning Resistance",
       :no_lightning_resistance},
    "Saffell's Frame" => {"FourUniqueShieldStrInt3", "Armours/Shields/FourShieldStrInt3", "Cannot Block", :no_block},
    "Screamcatcher" =>
      {"FourUniqueStaff21__", "Weapons/TwoHandWeapons/Staves/FourStaff10", "Deal no Elemental Damage",
       :no_elemental_damage},
    "Ungil's Harmony" =>
      {"FourUniqueAmulet4", "Amulets/FourAmulet2", "You have no Critical Damage Bonus", :no_critical_bonus},
    "Blackflame" =>
      {"FourUniqueRing17", "Rings/FourRing6", "Ignite you inflict deals Chaos Damage instead of Fire Damage",
       :chaos_ignite},
    "Blistering Bond" =>
      {"FourUniqueRing8", "Rings/FourRing3",
       [
         "Fire Damage also Contributes to Bleeding Magnitude",
         "Bleeding you inflict deals Fire Damage instead of Physical Damage"
       ], :fire_bleed},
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
        } = item,
        gear
      )
      when checked(gear) and is_list(effects) do
    with true <- Release.item?(gear, item),
         {^visual, ^base, required, flag} <- @restrictions[id],
         lines = List.wrap(required),
         true <- Enum.all?(lines, &(&1 in effects)) do
      {flag, effects -- lines}
    else
      _ -> nil
    end
  end

  def restriction(_, _), do: nil

  # This is evidence for damage types only. It cannot verify the other
  # modifiers or prove that the weapon is usable in a particular hand.
  @cold_dagger "Winter's Bite"
  @cold_lines ["No Physical Damage", "Adds (8-10) to (15-18) Cold Damage"]
  def cold_lines, do: @cold_lines

  def cold_dagger?(
        %{
          "game_id" => @cold_dagger,
          "visual_id" => "FourUniqueDagger1",
          "status" => "matched",
          "base" => "Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger1",
          "effects" => effects
        } = item,
        gear
      )
      when checked(gear) and is_list(effects) do
    Release.item?(gear, item) and @cold_lines -- effects == []
  end

  def cold_dagger?(_, _), do: false

  @doc "Compute the review queue from any immutable snapshot, including removed identities."
  def pending(%{"uniques" => uniques} = gear) do
    reviewed =
      for {_, item} <- uniques,
          match?({:ok, _, _, _}, fetch(item, gear)) or cold_dagger?(item, gear) or
            (not is_map_key(@profiles, item["game_id"]) and not is_nil(restriction(item, gear))),
          do: item["game_id"]

    later = if gear["patch"] == "1.0.0", do: ["Caged Mammoth"], else: []
    missing = [@cold_dagger | Map.keys(Map.merge(@profiles, @restrictions))] -- (reviewed ++ later)
    Enum.sort(missing ++ Yap.Calculations.Mechanics.ItemModifiers.pending(gear))
  end
end
