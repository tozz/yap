defmodule Yap.Calculations.Ascendancy.Effects do
  @moduledoc """
  Reasons to use a branch, evaluated on the proposed weapon set. The
  preference numbers order choices within one Ascendancy. They never
  enter damage, equipment checks or the player's passive weights.
  """
  alias Yap.Calculations.{Grants, Passives, Report, Requirements, Rules, SkillRole}
  alias Yap.Calculations.Ascendancy.Notables
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.{Facts, Knowledge}
  alias Yap.Gear.Equipment
  alias Yap.Calculations.Synergies.{Checks, Hit}
  alias Yap.Gems.Scaling

  def reviewed(tree, request, input, scenario, entries, required) do
    asc = request.goal.ascendancy
    character = tree.classes[request.class]
    {fixed, _} = Passives.resolve(tree, input.gear, character, asc, required)
    {totals, _, _} = Rules.passives(%{input | passives: fixed})
    grants = Scaling.for_build(input.gear, input.scaling_revision, Passives.granted_skills(entries))
    input = put_in(input.equipment.level, request.goal.level || input.equipment.level)
    input = %{input | ascendancy: asc}
    # Empty hands leave the intended weapon open. A selected item that
    # fails level or hand constraints must not create that exception.
    open_hands = not Enum.any?(["main", "off"], &Map.has_key?(input.equipment.items, &1 <> input.weapon_set))
    input = put_in(input.equipment.items, Requirements.potential(input, totals))
    use = uses(input, scenario, totals, fixed, open_hands, grants)

    for {key, rank, stat, reason} <- Notables.reasons(asc, use),
        is_integer(rank) and rank > 0,
        source = entries[key] && entries[key].source,
        evidenced?(key, entries[key], stat, entries, grants, input.gear),
        usable?(source, grants, input, totals),
        into: %{} do
      {key, %{key: key, rank: rank, name: entries[key].name, reason: reason}}
    end
  end

  def allocated(tree, input, scenario) do
    {totals, _, _} = Rules.passives(input)
    %{active: items, provisional: uncertain} = Requirements.assess(input, totals)
    input = put_in(input.equipment.items, Map.drop(items, uncertain))
    use = uses(input, scenario, totals, input.passives, false, input.scaling)
    reasons = Notables.reasons(input.ascendancy, use)

    for {key, entry} <- Enum.sort(input.passives),
        tree.nodes[key]["ascendancyId"] != nil,
        tree.nodes[key]["isNotable"] == true,
        entry.source != nil do
      grant = entry.source["granted_skill"]

      name =
        input.scaling
        |> get_in([grant, "effects", Access.at(0), "active_skill", "display_name"])
        |> Grants.display_name(entry.name)

      reason =
        if Yap.Calculations.Character.supported?(input) and prerequisites?(key, input.passives) do
          detail(key, reasons, entry, input.scaling, input.gear)
        end

      guidance = reason || if(grant && name, do: "Grants #{name}. Check its conditions before use.")
      %{key: key, name: entry.name, grant: name, reason: guidance, verified: is_binary(reason)}
    end
  end

  @doc "Check the data behind a recommendation without assuming a play style."
  def evidenced?(key, entry, proof, entries, scaling, gear) do
    prerequisites?(key, entries) and verified?(entry, proof, scaling, gear)
  end

  # Both the planner and release validation must check the same providers.
  def prerequisites("28745"), do: ["62523"]
  def prerequisites(_), do: []

  defp prerequisites?(key, entries) do
    Enum.all?(prerequisites(key), &mechanic?(&1, entries[&1], %{}, nil))
  end

  defp detail(key, _, entry, scaling, gear) when key in ["22050", "8415", "52006", "30233", "38813"] do
    if mechanic?(key, entry, scaling, gear) do
      case key do
        "22050" ->
          "An ordinary poison must expire before another can apply. It can return as Necrotic Poison."

        "8415" ->
          "Sanguimancy adds a Life cost based on base Mana cost. Collect Life Remnants after hits or kills to recover Life."

        "52006" ->
          "The Squire fights with its own weapon and socketed skills."

        "30233" ->
          "Ritual Sacrifice uses a rare corpse or costs 20% of Life for a random modifier. No modifier is assumed."

        "38813" ->
          "Requires the endgame Ritual unlock. Sprinting through enemies can hit both them and you."
      end
    end
  end

  defp detail(key, reasons, entry, scaling, gear) do
    case List.keyfind(reasons, key, 0) do
      {_, rank, stat, reason} when is_integer(rank) and rank > 0 ->
        if verified?(entry, stat, scaling, gear), do: reason

      _ ->
        nil
    end
  end

  defp mechanic?(key, entry, scaling, gear) do
    not is_nil(Facts.passive(key, entry, :ascendancy, scaling, gear))
  end

  defp verified?(entry, {:mechanic, key}, grants, gear), do: mechanic?(key, entry, grants, gear)

  defp verified?(entry, {:grant, effect}, grants, _) do
    origin = entry.source["granted_skill"]

    case Knowledge.grant(origin, grants[origin]) do
      %{effect: ^effect, main: main} ->
        effect != "ArchonOfChayulaPlayer" or
          (Context.constant?(main, "active_skill_requires_X_glory", 100) and
             Context.constant?(main, "active_skill_generates_mp_%_glory_per_chaos_hit", 100))

      _ ->
        false
    end
  end

  defp verified?(entry, stats, _, _) when is_map(stats),
    do: Enum.all?(stats, fn {stat, value} -> entry.source["stats"][stat] == value end)

  defp verified?(entry, {stat, value}, _, _), do: entry.source["stats"][stat] == value

  defp usable?(%{"granted_skill" => id}, grants, input, totals) when is_binary(id) do
    effect = get_in(grants, [id, "effects", Access.at(0)])
    {status, _} = Requirements.weapon(effect["active_skill"], input.equipment.items, input.weapon_set, totals)

    status in [:matched, :unrestricted] and
      (Grants.spirit(effect) == 0 or Map.get(totals, :no_spirit, 0) <= 0)
  end

  defp usable?(_, _, _, _), do: true

  defp uses(input, scenario, totals, fixed, open_hands, grants) do
    totals =
      Enum.reduce(input.equipment.items, totals, fn {_, item}, acc ->
        Rules.add(acc, Rules.item(item, totals))
      end)

    # Keep requirements on the same skill part. A projectile spell plus
    # a melee attack must never be treated as a projectile attack.
    %{skills: skills, parts: parts, persistent: persistent} = SkillRole.planned(input, totals, open_hands)
    input = %{input | skills: skills}

    player = Enum.reject(parts, &("Minion" in &1 or "SummonsTotem" in &1))
    hits = SkillRole.player_hits(input, totals)
    attacks = Enum.filter(hits, &("Attack" in &1 or "CrossbowAmmoSkill" in &1))
    ids = Enum.map(input.skills, &Path.basename(&1.id))
    main = input.equipment.items["main" <> input.weapon_set]
    off = input.equipment.items["off" <> input.weapon_set]
    attack = attacks != []
    viper = "SkillGemViperStrike" in ids
    blades = "SkillGemWhirlingBlades" in ids
    stealth = has?(player, "GrantsStealth") or "SkillGemEclipse" in ids

    poison =
      Enum.any?(input.skills, fn row ->
        Path.basename(row.id) in ~w(SkillGemViperStrike SkillGemPoisonBurstArrow) and
          not Report.prevents_chaos?(Enum.flat_map(row.supports, &(input.scaling[&1]["effects"] || [])))
      end)

    %{
      active: parts != [] or persistent != [],
      fate_spell: input.ascendancy == "Druid1" and fate_spell?(input, totals),
      apocalypse_hit: input.ascendancy == "Druid2" and apocalypse_hit?(input, totals),
      hit: hits != [],
      attack: attack,
      strike: has?(attacks, "Strike"),
      projectile: has?(attacks, "Projectile") or has?(attacks, "CrossbowAmmoSkill"),
      melee: has?(attacks, "Melee"),
      slam: has?(attacks, "Slam"),
      non_fissure_slam: Enum.any?(attacks, &("Slam" in &1 and "CreatesFissure" not in &1)),
      spell: has?(player, "Spell"),
      spell_hit:
        has?(hits, "Spell") or (input.ascendancy == "Witch2" and SkillRole.curse_hit?(input, totals, scenario)),
      critical_spell_hit:
        input.ascendancy == "Witch2" and
          (SkillRole.critical_spell?(input, totals, :any) or SkillRole.curse_hit?(input, totals, scenario, :critical)),
      pin: input.ascendancy == "Shadow1" and SkillRole.pin?(input, totals),
      elemental_spell_hit: input.ascendancy == "Sorceress1" and SkillRole.critical_spell?(input, totals, :elemental),
      curse: has?(player, "AppliesCurse"),
      persistent: persistent != [],
      persistent_buff: has?(persistent, "Buff"),
      totem: has?(parts, "SummonsTotem"),
      cooldown: has?(player, "Cooldown"),
      shroud: "SkillGemShroud" in ids,
      repeatable: has?(player, "Multicastable") or has?(player, "Cascadable"),
      supports: Enum.any?(input.skills, &(&1.supports != [])),
      weapon: damaging_weapon?(main),
      shield: off != nil and Equipment.family(off.type) == "Shield" and Map.get(totals, :no_block, 0) <= 0,
      critical: Map.get(totals, :no_critical_hits, 0) <= 0,
      elemental: Map.get(totals, :no_elemental_damage, 0) <= 0,
      physical: Map.get(totals, :only_fire, 0) <= 0,
      spirit: Map.get(totals, :no_spirit, 0) <= 0,
      life: Map.get(totals, :fixed_life, 0) <= 0,
      evasion: Map.get(totals, :evasion_to_armour, 0) <= 0,
      es: Map.get(totals, :no_shield, 0) <= 0 and Map.get(totals, :shield_to_mana, 0) <= 0,
      resistances: Map.get(totals, :no_elemental_resistances, 0) <= 0,
      immobilise: Map.get(totals, :no_immobilise, 0) <= 0,
      heavy_stun: input.ascendancy == "Warrior1" and SkillRole.player_hits(input, totals, :heavy_stun) != [],
      kills: scenario == :packs,
      boss: scenario == :boss,
      ambush:
        viper or blades or (stealth and attack) or
          (input.ascendancy == "Shadow1" and SkillRole.ambush_attack?(input, totals)),
      darkness: viper or blades or "SkillGemEclipse" in ids,
      poison: poison and Map.get(totals, :no_damage_over_time, 0) <= 0 and Map.get(totals, :only_fire, 0) <= 0,
      companion: Enum.any?(ids, &(&1 in ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount))),
      tame: "SkillGemTameBeast" in ids,
      procession: mechanic?("38813", fixed["38813"], grants, input.gear),
      dreamer: Map.has_key?(fixed, "34817") and attack and Map.get(totals, :only_fire, 0) <= 0,
      dodge: not has?(player, "DodgeReplacement"),
      sanguimancy: mechanic?("8415", fixed["8415"], grants, input.gear),
      glory: has?(player, "CanGainGlory") or Map.has_key?(fixed, "7040")
    }
  end

  # Consider one independently usable skill at a time. A second spell
  # cannot supply missing damage, bypass a cooldown or negate a support.
  defp fate_spell?(input, totals) do
    Enum.any?(input.skills, fn row ->
      linked = Checks.linked_skill(input, row)
      SkillRole.damaging_spell?(input, row, linked, totals)
    end)
  end

  defp apocalypse_hit?(input, totals) do
    # Turning of the Seasons is the prerequisite and adds elemental
    # damage to hits. A prohibition on that same hit still wins.
    Map.get(totals, :elemental_to_chaos, 0) <= 0 and
      Enum.any?(input.skills, fn row ->
        stats = Checks.linked_skill(input, row).stats

        Map.get(stats, "deal_no_elemental_damage", 0) <= 0 and
          SkillRole.player_hits(%{input | skills: [row]}, totals) != []
      end)
  end

  defp damaging_weapon?(%{weapon: true} = item) do
    ranges = Hit.ranges(item)
    ranges == %{} or Enum.any?(~w(physical fire cold lightning chaos), &Hit.positive?(ranges, &1))
  end

  defp damaging_weapon?(_), do: false

  defp has?(parts, type), do: Enum.any?(parts, &(type in &1))
end
