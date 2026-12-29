defmodule Yap.Calculations.Ascendancy.Effects do
  @moduledoc """
  Reasons to use a branch, evaluated on the proposed weapon set. The
  preference numbers order choices within one Ascendancy. They never
  enter damage, equipment checks or the player's passive weights.
  """
  alias Yap.Calculations.{Grants, Passives, Report, Requirements, Rules, SkillRole}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Gear.Equipment
  alias Yap.Calculations.Synergies.{Checks, Hit}
  alias Yap.Gems.Scaling

  def reviewed(tree, request, input, scenario, entries, required) do
    asc = request.goal.ascendancy
    character = tree.classes[request.class]
    {fixed, _} = Passives.resolve(tree, input.gear, character, asc, required)
    {totals, _, _} = Rules.passives(%{input | passives: fixed})
    grants = Scaling.fetch(input.scaling_revision, Passives.granted_skills(entries))
    input = put_in(input.equipment.level, request.goal.level || input.equipment.level)
    input = %{input | ascendancy: asc}
    # Empty hands leave the intended weapon open. A selected item that
    # fails level or hand constraints must not create that exception.
    open_hands = not Enum.any?(["main", "off"], &Map.has_key?(input.equipment.items, &1 <> input.weapon_set))
    input = put_in(input.equipment.items, Requirements.potential(input, totals))
    use = uses(input, scenario, totals, fixed, open_hands)

    for {key, rank, stat, reason} <- reasons(asc, use),
        is_integer(rank) and rank > 0,
        source = entries[key] && entries[key].source,
        verified?(source, stat, grants),
        prerequisites?(key, entries),
        usable?(source, grants, input, totals),
        into: %{} do
      {key, %{key: key, rank: rank, name: entries[key].name, reason: reason}}
    end
  end

  def allocated(tree, input, scenario) do
    {totals, _, _} = Rules.passives(input)
    %{active: items, provisional: uncertain} = Requirements.assess(input, totals)
    input = put_in(input.equipment.items, Map.drop(items, uncertain))
    use = uses(input, scenario, totals, input.passives, false)
    reasons = reasons(input.ascendancy, use)

    for {key, entry} <- Enum.sort(input.passives),
        tree.nodes[key]["ascendancyId"] != nil,
        tree.nodes[key]["isNotable"] == true,
        entry.source != nil do
      grant = entry.source["granted_skill"]

      name =
        input.scaling
        |> get_in([grant, "effects", Access.at(0), "active_skill", "display_name"])
        |> Grants.display_name(entry.name)

      reason = if prerequisites?(key, input.passives), do: detail(key, reasons, entry.source, input.scaling, name)
      guidance = reason || if(grant && name, do: "Grants #{name}. Check its conditions before use.")
      %{key: key, name: entry.name, grant: name, reason: guidance, verified: is_binary(reason)}
    end
  end

  defp prerequisites?("28745", entries) do
    match?(%{source: %{"stats" => %{"non_skill_base_all_damage_%_to_gain_as_random_element" => 10}}}, entries["62523"])
  end

  defp prerequisites?(_, _), do: true

  defp detail("22050", _, %{"stats" => %{"cannot_poison_enemies_poisoned_by_non_necrotic_poison" => 1}}, _, _),
    do: "An ordinary poison must expire before another can apply. It can return as Necrotic Poison."

  defp detail("52006", _, _, _, "Summon Squire"),
    do: "The Squire fights with its own weapon and socketed skills."

  defp detail("38813", _, _, _, "Queen's Procession"),
    do: "Requires the endgame Ritual unlock. Sprinting through enemies can hit both them and you."

  defp detail(key, reasons, source, scaling, _) do
    case List.keyfind(reasons, key, 0) do
      {_, rank, stat, reason} when is_integer(rank) and rank > 0 ->
        if verified?(source, stat, scaling), do: reason, else: nil

      _ ->
        nil
    end
  end

  defp verified?(source, {:grant, id}, grants) when id in ["ApocalypsePlayer", "ArchonOfChayulaPlayer"] do
    with [%{"id" => ^id, "active_skill" => active} = effect | _] when is_map(active) <-
           grants[source["granted_skill"]]["effects"] do
      damage = if id == "ApocalypsePlayer", do: "elemental", else: "chaos"

      Context.constant?(effect, "active_skill_requires_X_glory", 100) and
        Context.constant?(effect, "active_skill_generates_mp_%_glory_per_#{damage}_hit", 100)
    else
      _ -> false
    end
  end

  defp verified?(source, {:grant, "AlignFatePlayer"}, grants) do
    with [%{"id" => "AlignFatePlayer", "active_skill" => %{"description" => text}} = effect | _]
         when is_binary(text) <- grants[source["granted_skill"]]["effects"] do
      String.contains?(text, "non-[Channelling], non-[Buff] [Spell|Spells] you could cast that have no cooldown") and
        Context.constant?(effect, "spellflux_spell_damage_+%_final_if_matching_flux_cast", 30)
    else
      _ -> false
    end
  end

  defp verified?(source, {:grant, effect}, grants) do
    match?(
      %{"effects" => [%{"id" => ^effect, "active_skill" => active} | _]} when is_map(active),
      grants[source["granted_skill"]]
    )
  end

  defp verified?(source, {stat, value}, _), do: source["stats"][stat] == value

  defp usable?(%{"granted_skill" => id}, grants, input, totals) when is_binary(id) do
    effect = get_in(grants, [id, "effects", Access.at(0)])
    {status, _} = Requirements.weapon(effect["active_skill"], input.equipment.items, input.weapon_set, totals)

    status in [:matched, :unrestricted] and
      (Grants.spirit(effect) == 0 or Map.get(totals, :no_spirit, 0) <= 0)
  end

  defp usable?(_, _, _, _), do: true

  defp uses(input, scenario, totals, fixed, open_hands) do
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
      spell: has?(player, "Spell"),
      spell_hit: has?(hits, "Spell"),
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
      kills: scenario == :packs,
      boss: scenario == :boss,
      ambush:
        viper or blades or (stealth and attack) or
          (input.ascendancy == "Shadow1" and SkillRole.ambush_attack?(input, totals)),
      darkness: viper or blades or "SkillGemEclipse" in ids,
      poison: poison and Map.get(totals, :no_damage_over_time, 0) <= 0 and Map.get(totals, :only_fire, 0) <= 0,
      companion: Enum.any?(ids, &(&1 in ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount))),
      tame: "SkillGemTameBeast" in ids,
      procession: Map.has_key?(fixed, "38813"),
      dreamer: Map.has_key?(fixed, "34817") and attack and Map.get(totals, :only_fire, 0) <= 0,
      dodge: not has?(player, "DodgeReplacement"),
      sanguimancy: Map.has_key?(fixed, "8415"),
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

  defp reasons("Shadow1", u) do
    [
      {"42596", u.poison && 48, {"base_poison_effect_+%", 12},
       "Increases poison magnitude without changing how ordinary poison stacks."},
      {"19530", u.ambush && if(u.boss, do: 33, else: 40), {:grant, "BloodstalkerPlayer"},
       if(u.kills,
         do: "Bloodstalker enters Stealth. Kill your Prey to heal and trigger the chained dagger.",
         else: "Bloodstalker can start an ambush. No Prey kill reward is assumed."
       )},
      {"11312", u.ambush && 26, {:grant, "IntoTheShadowsPlayer"},
       "Being hit can return you to Stealth. This is a second way to ambush, with no guaranteed uptime."},
      {"63282", u.darkness && 46, {"base_darkness_regeneration_per_minute", 180},
       "Regenerate 3 Darkness per second, even without kills or critical hits."},
      {"12799", u.hit && if(u.boss, do: 55, else: 38),
       {"ascendancy_assassin_damage_vs_rare_and_unique_enemies_+%_final", 15},
       "Deal 15% more damage against rare and unique enemies. Kill rewards are separate."},
      {"29307", u.kills && u.hit && 14, {"gain_X_killstreak_per_monster_power_on_kill", 1},
       "Killing enemies builds a Killstreak based on their Power."},
      {"43404", u.hit && 6, {"hit_damage_+%_vs_unique_enemies", 20}, "Improves hits against unique targets."},
      {"30998", u.ambush && 8, {"ambushing_skill_damage_+%", 20}, "Increases damage while ambushing."}
    ]
  end

  defp reasons("Duelist2", u) do
    [
      {"39210", u.strike && 48, {:grant, "HonourboundBladeEmpowermentPlayer"},
       "Gain Valour near rare or unique enemies or by spending Glory. Your strikes can release Waves of Justice."},
      {"14460", u.strike && 22, {"honourbound_blade_gain_shrine_buff_for_x_seconds_when_honourbound", 20},
       "Becoming Honourbound grants a random Shrine buff for 20 seconds. Its effect varies."},
      {"7040", u.attack && 32, {:grant, "MountedChargePlayer"},
       "Build Glory with attacks. Liberator’s Chariot spends it and plants a Banner after the charge."},
      {"52121", (u.glory or u.attack) && 38, {"skill_glory_gain_per_2_seconds", 3},
       "Glory skills such as Liberator’s Chariot also recharge between attacks."},
      {"60095", u.shield && 27, {"gain_guard_equal_to_%_of_damage_blocked_on_block", 25},
       "Blocking grants Guard based on the damage blocked."}
    ]
  end

  defp reasons("Huntress2", u) do
    [
      {"39887", u.tame && 48, {"tame_beast_can_target_unique_beasts", 1},
       "Tame Beast can capture a unique Beast. Its possessed Spirit changes every 20 seconds."},
      {"62743", u.companion && u.spirit && 40, {:grant, "WildProtectorPlayer"},
       "The Bear Spirit fights alongside other companions without using a companion slot. Check reservation separately."},
      {"765", u.companion && u.weapon && u.spirit && 44, {"weapon_damage_%_granted_to_companions", 60},
       "Your companions’ attacks gain 60% of your main hand weapon’s damage as added damage."},
      {"41401", u.attack && u.elemental && 34, {:grant, "VividStampedePlayer"},
       "Move to build Wisps, then attack to release Vivid Stampede."},
      {"27773", u.attack && u.elemental && 24, {"vivid_stag_damage_%_final_per_cascade", 20},
       "Later Vivid Stampede cascades deal more damage."},
      {"46070", u.projectile && 23, {:grant, "PrimalBountyPlayer"},
       "Dodge with an Owl Feather to empower the next projectile skill."}
    ]
  end

  defp reasons("Huntress1", u) do
    [
      {"55796", u.hit && 40, {"damage_+%_final_against_bloodlusting_enemies", 25},
       "Reveal a rare or unique enemy’s weakness. Damage increases while it is open."},
      {"35187", u.hit && 24, {"skill_speed_+%_against_bloodlusting_enemies", 40},
       "Gain skill and movement speed near an open weakness."},
      {"9294", u.attack && u.critical && 32, {"gain_additional_crit_chance_from_%_chance_to_hit_over_100", 25},
       "Excess chance to hit adds critical hit chance. Check accuracy against the target."},
      {"41008", u.attack && u.critical && u.weapon && u.physical && 29,
       {"real_weapon_attack_added_physical_damage_%_of_weapon_item_accuracy", 25},
       "Weapon accuracy adds physical damage. Check the actual weapon roll."}
    ]
  end

  defp reasons("Ranger1", u) do
    [
      {"12033", u.projectile && 40, {"number_of_additional_projectiles", 1},
       "Fire an additional projectile. Actual hits depend on the target and positioning."},
      {"30", u.hit && 38, {"gain_tailwind_stack_on_skill_use", 1},
       "Using a skill builds Tailwind. Continuous uptime depends on the encounter."}
    ]
  end

  defp reasons("Huntress3", u) do
    [
      {"37046", (u.hit or u.procession) && 35, {:grant, "BloodBoilPlayer"},
       "Nearby enemies accumulate Blood Boils. The death effect needs a kill."},
      {"62804", u.procession && 22, {"immune_to_corrupted_blood", 1},
       "Recover life faster as life falls and gain immunity to Corrupted Blood."}
    ]
  end

  defp reasons(asc, u), do: Yap.Calculations.Ascendancy.Notables.reasons(asc, u)
end
