defmodule Yap.Calculations.Ascendancy.Effects do
  @moduledoc """
  Reasons to use a branch, evaluated on the proposed weapon set. The
  preference numbers order choices within one Ascendancy. They never
  enter damage, equipment checks or the player's passive weights.
  """
  alias Yap.Calculations.{Chains, Grants, Interactions, Passives, Progression, Requirements, Rules, SkillRole}
  alias Yap.Calculations.Ascendancy.{Notables, Variants}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.{Encounters, Facts, Knowledge, SkillHit}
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
    selected = Enum.any?(["main", "off"], &Map.has_key?(input.equipment.items, &1 <> input.weapon_set))
    hands = if selected, do: :planned, else: :open
    input = put_in(input.equipment.items, Requirements.potential(input, totals))
    totals = with_items(input, totals)
    use = uses(input, scenario, totals, fixed, hands, grants)

    variants =
      Variants.propose(tree, request, input.gear, use, entries)
      |> Map.filter(fn {key, _} ->
        prerequisites?(key, entries, grants, input.gear) and
          Enum.all?(prerequisites(key), &usable?(entries[&1].source, grants, input, totals))
      end)

    {use, variants} = gateway(request, use, entries, grants, input.gear, variants)

    reserves = Notables.reserves(asc, use)

    choices =
      for {key, rank, stat, reason} <- reserves ++ Notables.reasons(asc, use),
          is_integer(rank),
          not is_map_key(variants, key),
          entries[key] && entries[key].source,
          evidenced?(key, entries[key], stat, entries, grants, input.gear),
          usable_path?(key, entries, grants, input, totals),
          into: variants do
        {key, %{key: key, rank: rank, name: entries[key].name, reason: adjust_recovery(reason, key, use)}}
      end

    {choices, Rules.blockers(totals)}
  end

  # Character searches explicitly try the Life cost and recheck every
  # payment. Both Routes and the equipment replans use the free entrance.
  # Keep the ordinary path available when a one-Life keystone blocks it.
  defp gateway(%{purpose: purpose, goal: %{ascendancy: "Witch2"}}, %{life: true} = use, entries, grants, gear, choices)
       when purpose in [:routes, :equipment] do
    if mechanic?("8415", entries["8415"], grants, gear) do
      entry = entries["8415"]
      reason = adjust_recovery(detail("8415", [], entry, grants, gear), "8415", use)
      choice = %{key: "8415", rank: 0, name: entry.name, reason: reason}
      {%{use | sanguimancy: true}, Map.put(choices, "8415", choice)}
    else
      {use, choices}
    end
  end

  defp gateway(_, use, _, _, _, choices), do: {use, choices}

  def allocated(tree, input, scenario) do
    {totals, _, _} = Rules.passives(input)
    %{active: items, provisional: uncertain} = Requirements.assess(input, totals)
    input = put_in(input.equipment.items, Map.drop(items, uncertain))
    totals = with_items(input, totals)
    use = uses(input, scenario, totals, input.passives, :equipped, input.scaling)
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

      supported =
        Yap.Calculations.Character.supported?(input) and
          prerequisites?(key, input.passives, input.scaling, input.gear) and
          usable_path?(key, input.passives, input.scaling, input, totals)

      variant = if supported, do: Variants.guidance(key, entry, use)

      reason =
        if supported and (key != "22050" or use.poison) and (is_nil(variant) or Variants.active?(key, entry, use)) do
          reason = variant || detail(key, reasons, entry, input.scaling, input.gear)
          adjust_recovery(reason, key, use)
        end

      guidance =
        reason || variant || (supported && conditional(key, entry, input, use)) ||
          if(grant && name, do: "Grants #{name}. Check its conditions before use.")

      branch = %{key: key, name: entry.name, grant: name, reason: guidance, verified: is_binary(reason)}

      if key == "34567" and branch.verified and not use.chaos_hit do
        Map.put(branch, :requires, :decay)
      else
        branch
      end
    end
  end

  defp conditional(key, entry, input, use) do
    if Yap.Calculations.Character.supported?(input) do
      case List.keyfind(Notables.reserves(input.ascendancy, use), key, 0) do
        {_, _, stat, reason} ->
          if verified?(entry, stat, input.scaling, input.gear), do: reason

        nil ->
          nil
      end
    end
  end

  defp adjust_recovery(nil, _, _), do: nil

  defp adjust_recovery(_, "8415", %{leech_only: true}),
    do: "Sanguimancy adds a Life cost based on base Mana cost. Vaal Pact prevents Life recovery from Remnants."

  defp adjust_recovery(_, "52703", %{leech_only: true}),
    do:
      "Store leech recovery in Blood Reservoir, then expel it near enemies. Vaal Pact blocks Life recovery from Remnants."

  defp adjust_recovery(reason, _, _), do: reason

  @doc "Check the data behind a recommendation without assuming a play style."
  def evidenced?(key, entry, proof, entries, scaling, gear) do
    prerequisites?(key, entries, scaling, gear) and verified?(entry, proof, scaling, gear)
  end

  # Both the planner and release validation must check the same providers.
  def prerequisites("10694"), do: ["17754"]
  def prerequisites("52395"), do: ["50098"]
  def prerequisites("28745"), do: ["62523"]
  def prerequisites("30115"), do: ["60634"]
  def prerequisites("52703"), do: ["23416"]
  def prerequisites("765"), do: ["62743"]
  def prerequisites(_), do: []

  @providers for {_, id, {:grant, _} = proof} <- Notables.evidence(), into: %{}, do: {id, proof}

  defp prerequisites?(key, entries, scaling, gear) do
    Enum.all?(prerequisites(key), fn required ->
      proof = Map.get(@providers, required, {:mechanic, required})
      entry = entries[required]
      entry && entry.source && verified?(entry, proof, scaling, gear)
    end)
  end

  defp usable_path?(key, entries, grants, input, totals) do
    Enum.all?([key | prerequisites(key)], &usable?(entries[&1].source, grants, input, totals))
  end

  defp detail(key, _, entry, scaling, gear) when key in ["22050", "8415", "52006", "38813"] do
    if mechanic?(key, entry, scaling, gear) do
      case key do
        "22050" ->
          "An ordinary poison must expire before another can apply. It can return as Necrotic Poison."

        "8415" ->
          "Sanguimancy adds a Life cost based on base Mana cost. Collect Life Remnants after hits or kills to recover Life."

        "52006" ->
          "The Squire fights with its own weapon and socketed skills."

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

  defp verified?(entry, {:encounter, key}, grants, _) do
    origin = entry.source["granted_skill"]
    not is_nil(Encounters.grant({:ascendancy, key}, entry, grants[origin]["effects"]))
  end

  defp verified?(
         %{
           source: %{
             "id" => "AscendancyMonk3Notable5",
             "granted_skill" => "Metadata/Items/Gem/SkillGemAscendancyIntoTheBreach" = origin
           }
         },
         {:grant, "IntoTheBreachPlayer"},
         grants,
         _
       ) do
    case Knowledge.grant(origin, grants[origin]) do
      %{effect: "IntoTheBreachPlayer", main: main} ->
        "GeneratesRemnants" in main["active_skill"]["types"] and
          Context.constant?(main, "breach_flame_chaos_addition_%", 7) and
          Context.constant?(main, "breach_flame_life_leech_%", 20) and
          Context.constant?(main, "breach_flame_mana_leech_%", 20)

      _ ->
        false
    end
  end

  defp verified?(_, {:grant, "IntoTheBreachPlayer"}, _, _), do: false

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
      (Map.get(totals, :no_spirit, 0) <= 0 or not Grants.reserves_spirit?(effect))
  end

  defp usable?(_, _, _, _), do: true

  defp with_items(input, totals) do
    {scaled, other} = Enum.split_with(Map.values(input.equipment.items), &Rules.scalable?/1)
    Rules.add_scaled(scaled, Rules.add_scaled(other, totals))
  end

  defp uses(character, scenario, totals, fixed, hands, grants) do
    # Keep requirements on the same skill part. A projectile spell plus
    # a melee attack must never be treated as a projectile attack.
    %{skills: skills, parts: parts, persistent: persistent} = SkillRole.planned(character, totals, hands == :open)
    input = %{character | skills: skills}

    player = Enum.reject(parts, &("Minion" in &1 or "SummonsTotem" in &1))
    hits = SkillRole.player_hits(input, totals)
    attacks = Enum.filter(hits, &("Attack" in &1))
    ids = Enum.map(input.skills, &Path.basename(&1.id))
    main = input.equipment.items["main" <> input.weapon_set]
    off = input.equipment.items["off" <> input.weapon_set]
    attack = attacks != []
    viper = "SkillGemViperStrike" in ids
    blades = "SkillGemWhirlingBlades" in ids
    stealth = has?(player, "GrantsStealth") or "SkillGemEclipse" in ids

    %{
      active: parts != [] or persistent != [] or active_grant?(fixed, grants, input, totals),
      leech_only: Map.get(totals, :leech_only, 0) > 0,
      fate_spell: input.ascendancy == "Druid1" and fate_spell?(input, totals),
      apocalypse_hit: input.ascendancy == "Druid2" and apocalypse_hit?(input, totals),
      manual_use: input.ascendancy == "Ranger1" and SkillRole.manual_use?(input),
      hit: hits != [],
      attack: attack,
      strike: has?(attacks, "Strike"),
      combo: has?(attacks, "Strike") and Enum.any?(player, &("ComboStacking" in &1 and "HasUsageCondition" in &1)),
      chaos_hit: input.ascendancy == "Monk3" and chaos_hit?(input, totals),
      projectile_hit: has?(hits, "Projectile"),
      additional_projectile:
        input.ascendancy == "Ranger1" and SkillRole.player_hits(input, totals, :additional_projectile) != [],
      close_projectile: Enum.any?(attacks, &("Melee" in &1 and "Projectile" in &1)),
      melee: has?(attacks, "Melee"),
      sandblast:
        "SkillGemSandblast" in ids and
          not is_nil(
            Yap.Calculations.Mechanics.Glory.sandblast(
              input.scaling["Metadata/Items/Gems/SkillGemSandblast"]["effects"]
            )
          ),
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
      elemental_critical_hit:
        input.ascendancy == "Monk2" and
          (SkillRole.critical_spell?(input, totals, :elemental) or
             (attack and SkillRole.player_hits(input, totals, :elemental_critical_attack) != [])),
      curse: has?(player, "AppliesCurse"),
      direct_curse: input.ascendancy in ["Witch3", "Witch3b"] and SkillRole.direct_curse?(input),
      persistent: persistent != [],
      persistent_buff: has?(persistent, "Buff"),
      totem: has?(parts, "SummonsTotem"),
      cooldown: has?(player, "Cooldown"),
      detonation:
        input.ascendancy == "Shadow2" and (has?(player, "CreatesGasCloud") or has?(player, "Grenade")) and
          case hands do
            :equipped -> Interactions.completes_detonation?(character, scenario)
            _ -> Interactions.Pairings.planned_detonation?(%{input | passives: fixed}, totals)
          end,
      warcry: has?(player, "Warcry"),
      shroud: "SkillGemShroud" in ids,
      repeatable: has?(player, "Multicastable") or has?(player, "Cascadable"),
      supports: Enum.any?(input.skills, &(&1.supports != [])),
      weapon: damaging_weapon?(main),
      shield: off != nil and Equipment.family(off.type) == "Shield" and Map.get(totals, :no_block, 0) <= 0,
      critical: Map.get(totals, :no_critical_hits, 0) <= 0,
      elemental: Map.get(totals, :no_elemental_damage, 0) <= 0,
      non_fire: Map.get(totals, :only_fire, 0) <= 0,
      spirit: Map.get(totals, :no_spirit, 0) <= 0,
      mana: Map.get(totals, :no_mana, 0) <= 0,
      life: Map.get(totals, :fixed_life, 0) <= 0,
      damage_over_time: Map.get(totals, :no_damage_over_time, 0) <= 0,
      body_es: (get_in(input.equipment.items, ["body", :values, :shield]) || 0) > 0,
      evasion: Map.get(totals, :evasion_to_armour, 0) <= 0,
      es: Map.get(totals, :no_shield, 0) <= 0 and Map.get(totals, :shield_to_mana, 0) <= 0,
      resistances: Map.get(totals, :no_elemental_resistances, 0) <= 0,
      immobilise: Map.get(totals, :no_immobilise, 0) <= 0,
      hulking: input.ascendancy == "Warrior1" and mechanic?("30115", fixed["30115"], grants, input.gear),
      physical_hit: input.ascendancy == "Duelist1" and SkillRole.physical_hit?(input, totals),
      heavy_stun:
        input.ascendancy in ["Warrior1", "Duelist1"] and SkillRole.player_hits(input, totals, :heavy_stun) != [],
      kills: scenario == :packs,
      boss: scenario == :boss,
      ambush:
        viper or blades or (stealth and attack) or
          (input.ascendancy == "Shadow1" and Enum.any?(attacks, &("DoesNotBreakStealth" not in &1))) or
          (input.ascendancy == "Shadow1" and SkillRole.ambush_attack?(input, totals)),
      darkness: viper or blades or "SkillGemEclipse" in ids,
      poison: input.ascendancy == "Shadow1" and poison?(input, totals, stealth, fixed, grants),
      companion: Enum.any?(ids, &(&1 in ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount))),
      tame: "SkillGemTameBeast" in ids,
      procession: mechanic?("38813", fixed["38813"], grants, input.gear),
      dreamer:
        attack and Map.get(totals, :only_fire, 0) <= 0 and
          chain?(:decay, "34817", fixed, grants, input, totals),
      mirage:
        attack and Map.get(totals, :no_projectile_attacks, 0) <= 0 and
          chain?(:mirage, "5817", fixed, grants, input, totals),
      dodge: not has?(player, "DodgeReplacement"),
      sanguimancy: mechanic?("8415", fixed["8415"], grants, input.gear),
      glory: has?(player, "CanGainGlory") or Map.has_key?(fixed, "7040")
    }
  end

  defp poison?(input, totals, stealth, fixed, grants) do
    ambush_poison =
      Enum.any?(input.equipment.items, fn {_, item} -> item[:planning][:role] == :ambush_poison end) and
        (stealth or
           Enum.any?([{"19530", "BloodstalkerPlayer"}, {"11312", "IntoTheShadowsPlayer"}], fn {key, effect} ->
             entry = fixed[key]

             entry != nil and verified?(entry, {:grant, effect}, grants, input.gear) and
               usable?(entry.source, grants, input, totals)
           end))

    Enum.any?(input.skills, fn row ->
      stats = Checks.linked_skill(input, row).stats
      hits = SkillRole.player_hits(%{input | skills: [row]}, totals)

      # A reviewed positive chance on Plaguefinger can make any of
      # these direct hits eligible. Do not rely on a damage type tag.
      innate =
        Path.basename(row.id) in ~w(SkillGemViperStrike SkillGemPoisonBurstArrow) and
          Enum.any?(SkillHit.fitted(input, row, stats, totals), &(&1 in ["physical", "chaos"]))

      eligible =
        innate or
          (totals[:all_hit_damage] == 1 and hits != []) or
          (ambush_poison and Enum.any?(hits, &("Attack" in &1 and "DoesNotBreakStealth" not in &1)) and
             Hit.physical_attack?(input, row, stats, totals))

      eligible and SkillRole.permits_poison?(hd(input.scaling[row.id]["effects"]), stats, totals)
    end)
  end

  defp chaos_hit?(input, totals) do
    Enum.any?(input.skills, fn row ->
      SkillRole.player_hits(%{input | skills: [row]}, totals) != [] and
        "chaos" in SkillHit.fitted(input, row, Checks.linked_skill(input, row).stats, totals)
    end)
  end

  # A grant alone is not a trigger. The provider and the individual
  # attack must be usable together on this set, including the final links.
  defp chain?(kind, key, fixed, grants, input, totals) do
    with %{source: %{} = source} = entry <- fixed[key],
         true <- verified?(entry, {:encounter, key}, grants, input.gear),
         true <- usable?(source, grants, input, totals) do
      proof = if kind == :decay, do: Chains.evidence(:decay, grants, Progression.rank(input.equipment.level))

      Enum.any?(input.skills, fn row ->
        with [main | _] = effects <- input.scaling[row.id]["effects"],
             true <- SkillRole.links_present?(input, row),
             stats = Checks.linked_skill(input, row).stats,
             true <- kind != :decay or (proof != nil and stats["cannot_inflict_decay"] != 1),
             %{} <- Chains.attack(kind, main, proof, effects) do
          Enum.any?(SkillRole.player_hits(%{input | skills: [row]}, totals), &("Attack" in &1))
        else
          _ -> false
        end
      end)
    else
      _ -> false
    end
  end

  # A player can start with a granted action alone. Its provider has
  # to be allocated, usable and present on this release. It establishes
  # activity only, never an inferred hit or critical strike.
  defp active_grant?(fixed, grants, input, totals) do
    Enum.any?(fixed, fn
      {_, %{source: %{"granted_skill" => id} = source}} when is_binary(id) ->
        match?(%{main: %{"active_skill" => %{"is_manually_casted" => true}}}, Knowledge.grant(id, grants[id])) and
          usable?(source, grants, input, totals)

      _ ->
        false
    end)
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
