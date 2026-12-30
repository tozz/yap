defmodule Yap.Calculations.Mechanics.Starters do
  @moduledoc """
  Starter candidates and the automatic support picker shared by character
  planning and the catalogue. A suggested socket is separate from knowing
  how to evaluate its damage or what to equip alongside it.
  """
  alias Yap.Builds.Skills
  alias Yap.Calculations.Mechanics.{Release, SkillPool, SupportStats}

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

  # A blocked first choice can promote a later suggestion. Exercise
  # each restriction independently, without assuming that two item or
  # passive restrictions can be activated together.
  @contexts [%{} | Enum.map(Map.keys(@exclusions), &%{&1 => 1})]

  # Verify ordinary sockets on this revision and run actual picks. A
  # support appearing in a long list of suggestions is insufficient.
  # Include critical priorities and an available summon as separate cases.
  def options(tree, gems, scaling, changed) do
    pool = skills(gems, scaling)
    skills = for {key, %{reason: :lead}} <- pool, {:skill, key} not in changed, into: MapSet.new(), do: key
    summon = skills |> Enum.filter(&summons_minion?(gems[&1])) |> Enum.min(fn -> nil end)

    supports =
      for key <- skills,
          ids <- groups(key, summon),
          critical <- [true, false],
          rows = Enum.map(ids, &%{"id" => &1, "set" => "all", "supports" => []}),
          effects <- @contexts,
          [picked | _] = link(tree, gems, rows, effects, critical),
          support <- picked["supports"],
          {:support, support} not in changed,
          gem = gems[support],
          SupportStats.provider?(support, gem, scaling[gem["id"]]["effects"]),
          into: MapSet.new(),
          do: support

    {skills, supports, pool}
  end

  defp groups(key, summon) when summon in [nil, key], do: [[key]]
  defp groups(key, summon), do: [[key], [key, summon]]

  def link(tree, gems, rows, effects, critical, revision \\ nil, opts \\ []) do
    preferred = opts[:prefer] || []
    host = Enum.find_index(rows, &(&1["id"] == opts[:host])) || 0
    hosts = if opts[:secondary], do: [0, 1], else: [0]
    additional = opts[:additional] || %{}

    hosts =
      Enum.uniq([host | hosts] ++ for({row, i} <- Enum.with_index(rows), is_map_key(additional, row["id"]), do: i))

    Enum.reduce(hosts, rows, fn at, current ->
      prefer = if at == host, do: preferred, else: Map.get(additional, Enum.at(current, at)["id"], [])
      pick(tree, gems, current, effects, critical, revision, at, prefer, opts[:exclude] || [])
    end)
  end

  defp pick(tree, gems, rows, effects, critical, revision, at, prefer, exclude) do
    # The catalogue's order is a recommendation, not a damage ranking.
    # Validate the resulting combination, including family exclusions.
    minions = Enum.any?(rows, &summons_minion?(gems[&1["id"]]))
    host = Enum.at(rows, at)["id"]
    links = Enum.uniq(prefer ++ (gems[host]["recommended"] || []))

    Enum.reduce_while(links, rows, fn id, current ->
      gem = gems[id]
      proposed = update_in(current, [Access.at(at), "supports"], &(&1 ++ [id]))

      cond do
        length(Enum.at(current, at)["supports"]) >= 2 -> {:halt, current}
        is_nil(gem) or gem["lineage"] or not is_nil(gem["spirit"]) -> {:cont, current}
        Enum.any?(gem["families"], &(&1 in exclude)) -> {:cont, current}
        not is_nil(revision) and not Release.socket?(revision, gem) -> {:cont, current}
        not minions and "Minion Pact" in gem["families"] -> {:cont, current}
        critical and "Controlled Destruction" in gem["families"] -> {:cont, current}
        unsuitable?(gem, effects) -> {:cont, current}
        legal?(tree, gems, proposed) -> {:cont, proposed}
        true -> {:cont, current}
      end
    end)
  end

  defp summons_minion?(gem) do
    Enum.any?(gem["parts"], fn %{"types" => types} ->
      "Companion" in types or ("CreatesMinion" in types and "Offering" not in types)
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

  # Fire hits can still shock with an explicit alternative source.
  defp shock_blocked?(effects) do
    Map.get(effects, :only_fire, 0) > 0 and effects[:three_dragons] != 1 and
      effects[:elemental_shock] != 1 and effects[:all_damage_can_shock] != true
  end

  def legal?(tree, gems, rows), do: Skills.valid?(tree, gems, %{"allocated" => %{}, "skills" => rows})
end
