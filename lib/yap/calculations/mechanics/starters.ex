defmodule Yap.Calculations.Mechanics.Starters do
  @moduledoc """
  Starter candidates and the automatic support picker shared by character
  planning and the catalogue. A suggested socket is separate from knowing
  how to evaluate its damage or what to equip alongside it.
  """
  alias Yap.Builds.Skills
  alias Yap.Calculations.Mechanics.{SkillPool, SupportSets}

  def skills(gems, scaling) do
    for {key, gem} <- gems,
        gem["kind"] in ["skill", "spirit"],
        row = SkillPool.read(key, gem, scaling[gem["id"]]),
        into: %{},
        do: {key, row}
  end

  @freeze [
    "Freeze",
    "Deep Freeze",
    "Ice Bite",
    "Cold Exposure",
    "Frozen Spite",
    "Frostfire",
    "Frost Nexus",
    "Biting Frost"
  ]
  @immobilise ["Electrocute", "Grounding Rod" | @freeze]
  @shocks ["Shock", "Shock Conduction", "Lasting Shock", "Lightning Exposure", "Stormfire"]
  @ignites ["Ignite", "Eternal Flame", "Searing Flame", "Wildfire", "Frostfire"]
  # For automatic picks, leave secondary effects that require an
  # otherwise blocked damaging ailment to explicitly planned sequences.
  @poisons ["Deadly Poison", "Escalating Poison", "Bursting Plague", "Corrosion"]
  @bleeding ["Open Wound", "Gouge", "Deep Cuts", "Concoct", "Haemocrystals"]
  @exclusions %{
    no_elemental_damage: ["Elemental Armament"],
    no_mana: ["Arcane Surge", "Zenith"],
    no_damage_over_time:
      ["Swift Affliction", "Intense Agony", "Derange", "Fiery Death"] ++ @ignites ++ @poisons ++ @bleeding,
    no_critical_hits: ["Blazing Critical"],
    # Gains happen in the same step as global conversion. Extra Cold
    # and Lightning damage cannot feed Avatar of Fire.
    only_fire:
      [
        "Brutality",
        "Lightning Attunement",
        "Cold Attunement",
        "Embitter",
        "Volt",
        "Pin",
        "Innervate",
        "Living Lightning"
      ] ++ @immobilise ++ @poisons,
    no_immobilise: ["Pin" | @immobilise],
    no_elemental_ailments:
      ["Innervate", "Fire Exposure", "Fiery Death", "Combustion"] ++ @shocks ++ @ignites ++ @immobilise
  }

  def options(tree, gems, scaling, changed) do
    pool = skills(gems, scaling)
    skills = for {key, %{reason: :lead}} <- pool, {:skill, key} not in changed, into: MapSet.new(), do: key
    links = SupportSets.options(tree, gems, scaling, pool, changed)
    {skills, links, pool}
  end

  def summons_minion?(gem) do
    Enum.any?(gem["parts"], fn %{"types" => types} ->
      "MinionsAreUndamagable" not in types and
        ("Companion" in types or ("CreatesMinion" in types and "Offering" not in types))
    end)
  end

  # Catalogue ordering doesn't account for item and passive restrictions.
  # Leave charge and Combo packages to sequences with an explicit producer.
  def unsuitable?(gem, effects) do
    elemental =
      Map.get(effects, :no_elemental_damage, 0) > 0 and
        Enum.any?(gem["tags"], &(&1 in ~w(Cold Fire Lightning Elemental)))

    elemental or
      Enum.any?(gem["families"], fn family ->
        family in ["Combo Finisher", "Perpetual Charge", "Verglas"] or
          (family in @shocks and shock_blocked?(effects)) or
          (family in @bleeding and Map.get(effects, :only_fire, 0) > 0 and effects[:fire_bleed] != 1) or
          Enum.any?(@exclusions, fn {flag, families} ->
            Map.get(effects, flag, 0) > 0 and family in families
          end)
      end)
  end

  defp shock_blocked?(effects) do
    Map.get(effects, :only_fire, 0) > 0 and effects[:three_dragons] != 1 and
      effects[:elemental_shock] != 1 and effects[:all_damage_can_shock] != true
  end

  def legal?(tree, gems, rows), do: Skills.valid?(tree, gems, %{"allocated" => %{}, "skills" => rows})
end
