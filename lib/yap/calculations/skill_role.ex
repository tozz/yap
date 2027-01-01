defmodule Yap.Calculations.SkillRole do
  @moduledoc """
  Identify what an active skill delivers before choosing damage priorities.
  A gem can cast a spell that deals no damage, supply an attack to a minion,
  or set up a separate triggered hit. Only the player's damaging part can
  justify personal damage weights on its own.
  """

  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.Checks, as: Mechanics
  alias Yap.Calculations.Requirements
  alias Yap.Calculations.Synergies.{Checks, Evidence, Hit}
  alias Yap.Gems.Scaling

  def classify(gems, revision, keys) do
    ids = for key <- keys, id = gems[key]["id"], do: id
    rows = Scaling.reviewed(revision, ids)

    Map.new(keys, fn key ->
      gem = gems[key]
      {key, role(gem, rows[gem["id"]]["effects"] || [])}
    end)
  end

  def role(%{"tags" => tags, "kind" => kind}, effects) do
    types = Enum.flat_map(effects, &(&1["active_skill"]["types"] || []))

    cond do
      "Companion" in tags -> :companion
      "Offering" in types -> :setup
      "Minion" in tags and "CreatesMinion" in types -> :minion
      "SummonsTotem" in types -> :totem
      "Minion" in tags or kind == "spirit" -> :utility
      "Travel" in types or "Mark" in types or "AppliesCurse" in types -> :setup
      setup?(effects) -> :setup
      Enum.any?(effects, &damaging?/1) -> :damage
      true -> :utility
    end
  end

  def role(_, _), do: :utility

  # A non-damaging manual buff can have a separate triggered follow-up.
  # Keep the payload for traps and ammunition, where it is the attack.
  defp setup?(effects) do
    # Toxic Pustule, for example, carries the manual flag of its parent
    # buff. It cannot provide the projectile hit that starts the trigger.
    manual =
      for effect <- effects,
          effect["active_skill"]["is_manually_casted"] == true,
          not Yap.Calculations.Mechanics.Values.constant?(
            effect,
            "secondary_skill_triggered_by_primary_skill_of_gem",
            1
          ),
          do: effect

    not Enum.any?(manual, &damaging?/1) and
      Enum.any?(manual, fn effect ->
        types = effect["active_skill"]["types"] || []
        "Buff" in types or "EmpowersOtherSkill" in types
      end)
  end

  # Active skills with extra conditions cannot bootstrap their own
  # projected use rate. The saved row stays intact.
  def prerequisite(%{"active_skill_requires_X_glory" => n}) when n > 0,
    do: "Build #{n} Glory with another source before the first use. Check the linked support."

  def prerequisite(%{"support_combo_finisher_required_number_of_combo_stacks" => n}) when n > 0,
    do: "Build #{n} Combo with another attack before the first use."

  def prerequisite(%{"support_dark_torture_darkness_cost" => n}) when n > 0,
    do: "The linked skill needs #{n} Darkness before use. Its spending schedule is unverified."

  def prerequisite(%{"difficulty_of_meeting_conditional_requirement_+%" => n}) when n > 0,
    do: "Delayed Gratification changes the requirement and grants an extra use. Check timing in game."

  def prerequisite(%{"can_only_damage_low_life_enemies" => 1}),
    do: "Einhar’s Beastrite needs a target on Low Life. Check how you reach that threshold first."

  def prerequisite(%{"skill_unusable_until_moved_X_distance" => n}) when n > 0,
    do: "Hit and Run requires movement between attacks. Check the distance before counting uses."

  @additional_costs [
    {"base_skill_gain_es_cost_%_of_mana_cost", "Energy Shield"},
    {"base_skill_ward_cost_as_%_of_life_and_mana_cost", "Ward"},
    {"base_ward_cost_+", "Ward"},
    {"base_ward_cost_+_%_of_maximum_ward", "Ward"}
  ]

  def prerequisite(stats) do
    Enum.find_value(@additional_costs, fn {key, resource} ->
      if Map.get(stats, key, 0) > 0 do
        "A linked support adds a cost in #{resource}. Check payment before counting activations."
      end
    end)
  end

  def first_use(id, types) do
    # A corpse can be optional for other skills such as Unearth.
    # Snap shares Sundering's ailment tags but also accepts a Frostbolt.
    case Path.basename(id) do
      "SkillGemColdSnap" -> :snap
      "SkillGemIncinerate" -> :fuel
      key when key in ~w(SkillGemWyvernDevour WyvernDevourPlayer) -> :devour
      "SkillGemHexblast" -> :cursed
      "SkillGemLightningWarp" -> :warp
      "SkillGemLivingBombPlayer" -> :detonate
      key when key in ~w(SkillGemDuplicity DuplicityPlayer) -> :incoming_hit
      key when key in ~w(SkillGemDetonateDead SkillGemProfaneRitual) -> :corpse
      _ -> condition_from_types(types)
    end
  end

  defp condition_from_types(types) do
    cond do
      "ComboStacking" in types and "HasUsageCondition" in types -> :combo
      "CanGainGlory" in types and "HasUsageCondition" in types -> :glory
      "ConsumesCharges" in types and "HasUsageCondition" in types -> :charges
      "HasUsageCondition" in types -> :other
      Enum.all?(~w(SkillConsumesFreeze SkillConsumesIgnite SkillConsumesShock), &(&1 in types)) -> :ailment
      true -> nil
    end
  end

  def links_present?(input, row) do
    Enum.all?(row.supports, &match?([%{"is_support" => true} | _], input.scaling[&1]["effects"]))
  end

  # A support can gate the use of a skill while the player still
  # reserves Spirit for it. Keep those two decisions separate.
  def planned(input, totals, open_hands) do
    eligible =
      for row <- input.skills,
          links_present?(input, row),
          [%{"active_skill" => active} | _] <- [input.scaling[row.id]["effects"]],
          types = active["types"] || [],
          types != [],
          eligible?(input, row, active, totals, open_hands) do
        linked = Checks.linked_skill(input, row)
        types = if linked.timer, do: ["Cooldown" | types], else: types
        {row, types, prerequisite(linked.stats)}
      end

    persistent = for {_, types, _} <- eligible, "Persistent" in types, do: types
    usable = for {row, types, nil} <- eligible, do: {row, types}
    {skills, parts} = Enum.unzip(usable)
    %{skills: skills, parts: parts, persistent: persistent}
  end

  defp eligible?(input, row, active, totals, open_hands) do
    {status, _} = Requirements.weapon(active, input.equipment.items, input.weapon_set, totals)

    (is_nil(row.minimum) or row.minimum <= input.equipment.level) and
      (open_hands or status in [:matched, :unrestricted])
  end

  # A manually placed trap or totem and a non-damaging curse count as
  # uses. A proxy's follow-up and a passive reservation do not.
  def manual_use?(input) do
    Enum.any?(input.skills, fn row ->
      with [%{"active_skill" => %{"is_manually_casted" => true, "types" => types}} | _] <-
             input.scaling[row.id]["effects"],
           nil <- first_use(row.id, types) do
        Map.get(Checks.linked_skill(input, row).stats, "supported_skill_is_triggered", 0) <= 0
      else
        _ -> false
      end
    end)
  end

  # Choosing a main damage skill and testing an event are different.
  # A travelling Strike can spend Valour. A triggered Herald cannot
  # establish an independent source of attack hits.
  def player_hits(input, totals, purpose \\ :hit) do
    items = input.equipment.items
    main = items["main" <> input.weapon_set]

    for skill <- input.skills,
        links_present?(input, skill),
        [primary | _] = effects <- [input.scaling[skill.id]["effects"]],
        types = primary["active_skill"]["types"] || [],
        is_nil(first_use(skill.id, types)),
        stats = Checks.linked_skill(input, skill).stats,
        direct?(stats),
        independent_attack?(effects, main, totals, stats) or spell_hit?(skill.id, effects, stats, totals),
        hit = Hit.part(effects),
        usable_hit?(purpose, hit, stats, totals),
        do: hit["active_skill"]["types"]
  end

  @doc "Check the hit and its applied supports. Secondary triggered parts have their own rules."
  def permits_poison?(primary, stats, totals) do
    Map.get(totals, :no_damage_over_time, 0) <= 0 and Map.get(totals, :only_fire, 0) <= 0 and
      Enum.all?(
        ~w(cannot_poison cannot_inflict_ailments cannot_inflict_damaging_ailments base_deal_no_chaos_damage),
        fn key ->
          stats[key] != 1 and not Context.constant?(primary, key, 1)
        end
      )
  end

  defp usable_hit?(:hit, _, _, _), do: true

  defp usable_hit?(:elemental_critical_attack, primary, stats, totals) do
    "Attack" in primary["active_skill"]["types"] and Map.get(stats, "global_cannot_crit", 0) <= 0 and
      elemental?(stats, totals) and Map.get(totals, :elemental_to_chaos, 0) <= 0
  end

  defp usable_hit?(:additional_projectile, primary, stats, _) do
    types = primary["active_skill"]["types"] || []
    field = "number_of_projectiles_cannot_be_modified"

    ("Projectile" in types or "ProjectileNumber" in types) and
      "ProjectilesNumberModifiersNotApplied" not in types and
      not Context.constant?(primary, field, 1) and Map.get(stats, field, 0) <= 0
  end

  # Brink can build up Stun for another skill but cannot finish it.
  # Aftershocks still require only that the player used the slam.
  defp usable_hit?(:heavy_stun, _, stats, totals) do
    stats["cannot_cause_stun_but_allow_stun_buildup"] != 1 and
      stats["support_pin_buildup_pin_instead_of_stun"] != 1 and
      (Map.get(totals, :only_fire, 0) <= 0 or elemental?(stats, totals))
  end

  # Leech and critical strikes need a damage range on a hit that survives
  # the linked supports. A remaining damage-over-time stat cannot supply it.
  def spell_hit?(id, [%{"active_skill" => active} = main | _] = effects, stats, totals) do
    types = active["types"] || []

    active["is_manually_casted"] == true and "Spell" in types and "Hit" in types and
      is_nil(first_use(id, types)) and direct?(stats) and is_nil(prerequisite(stats)) and
      not setup?(effects) and damaging?(main) and
      spell_damage?(spell_sources(main, :hit), stats, totals)
  end

  # A second part such as Bonestorm's explosion may require charges.
  # Only the primary hit can establish an opening damage range.
  def spell_sources(main, mode) do
    fields =
      for set <- main["stat_sets"],
          set["id"] == main["id"],
          %{"id" => key} <- set["static"]["stats"] || [],
          damage_value?(main, key, mode),
          do: key

    {main["active_skill"]["types"], fields}
  end

  defp damage_value?(main, "spell_minimum_base_" <> field, _mode) do
    spell_base_range?(main, String.replace_suffix(field, "_damage", ""))
  end

  defp damage_value?(main, "base_" <> _ = key, :any) do
    String.ends_with?(key, "_damage_to_deal_per_minute") and
      match?(n when is_number(n) and n > 0, Context.value(main, key, 1))
  end

  defp damage_value?(_, _, _), do: false

  defp spell_base_range?(main, type) do
    low = Context.value(main, "spell_minimum_base_#{type}_damage", 1)
    high = Context.value(main, "spell_maximum_base_#{type}_damage", 1)
    is_number(low) and low > 0 and is_number(high) and high >= low
  end

  def physical_spell_hit?(id, [%{"active_skill" => active} = main | _] = effects, stats, totals) do
    spell_hit?(id, effects, stats, totals) and spell_base_range?(main, "physical") and
      spell_range("spell_minimum_base_physical_damage", active["types"], stats, totals) == :physical
  end

  def physical_spell_hit?(_, _, _, _), do: false

  @doc "An independent physical hit on this set, after linked supports and conversion."
  def physical_hit?(input, totals) do
    Map.get(totals, :only_fire, 0) <= 0 and
      Enum.any?(input.skills, fn row ->
        case player_hits(%{input | skills: [row]}, totals) do
          [types] ->
            stats = Checks.linked_skill(input, row).stats

            if "Attack" in types do
              Hit.physical_attack?(input, row, stats, totals)
            else
              physical_spell_hit?(row.id, input.scaling[row.id]["effects"], stats, totals)
            end

          _ ->
            false
        end
      end)
  end

  # The duration of a zone created by a support is a separate quantity
  # from that of a curse directly applied to an enemy.
  def direct_curse?(input) do
    Enum.any?(input.skills, fn row ->
      host = get_in(input.scaling, [row.id, "effects", Access.at(0)])

      Mechanics.curse?(host) and
        Map.get(Checks.linked_skill(input, row).stats, "curse_apply_as_curse_zone", 0) == 0
    end)
  end

  @doc "A possible triggered spell hit. Does not qualify as a manual cast or an opening hit."
  def curse_hit?(input, totals, scenario, mode \\ :any) do
    Map.get(totals, :only_fire, 0) <= 0 and
      (mode != :critical or Map.get(totals, :no_critical_hits, 0) <= 0) and
      Enum.any?(input.skills, fn row ->
        host = get_in(input.scaling, [row.id, "effects", Access.at(0)])

        Mechanics.curse?(host) and
          (mode != :critical or Map.get(Checks.linked_skill(input, row).stats, "global_cannot_crit", 0) <= 0) and
          not Yap.Calculations.Report.prevents_chaos?(
            Enum.flat_map(row.supports, &(input.scaling[&1]["effects"] || []))
          ) and
          Enum.any?(row.supports, fn id ->
            case input.scaling[id]["effects"] do
              [%{"is_support" => true} = support | _] = parts ->
                Mechanics.distinct?(parts) and
                  Mechanics.curse_hit?(support, Map.new(parts, &{&1["id"], &1}), scenario, mode)

              _ ->
                false
            end
          end)
      end)
  end

  @doc "An eligible player hit with an active Pin source, before the enemy's threshold."
  def pin?(input, totals) do
    Map.get(totals, :no_immobilise, 0) <= 0 and Enum.any?(input.skills, &pin?(input, &1, totals))
  end

  defp pin?(input, row, totals) do
    with [primary | _] = effects <- input.scaling[row.id]["effects"],
         stats = Checks.linked_skill(input, row).stats,
         true <- Map.get(stats, "cannot_pin", 0) <= 0,
         nil <- prerequisite(stats) do
      physical_pin =
        get_in(input.equipment.items, ["boots", :planning, :role]) == :physical_pin or
          Enum.any?(row.supports, &Mechanics.pin?(get_in(input.scaling, [&1, "effects", Access.at(0)])))

      cond do
        # Chainsting's permission only applies to hits with the weapon.
        "Attack" in (primary["active_skill"]["types"] || []) ->
          player_hits(%{input | skills: [row]}, totals) != [] and
            (Map.get(totals, :all_hits_pin, 0) > 0 or
               (physical_pin and Map.get(totals, :only_fire, 0) <= 0 and Hit.physical_attack?(input, row, stats, totals)))

        # Bone Cage can Pin even after its hit is converted to fire.
        Context.constant?(primary, "base_all_damage_can_pin", 1) ->
          spell_hit?(row.id, effects, stats, totals)

        physical_pin ->
          physical_spell_hit?(row.id, effects, stats, totals)

        true ->
          false
      end
    else
      _ -> false
    end
  end

  # A curse can carry every elemental tag. Use the actual base ranges
  # for both the suggested weight and the final reminder to the player.
  @elemental_ranges ~w(spell_minimum_base_fire_damage spell_minimum_base_cold_damage spell_minimum_base_lightning_damage)

  def elemental_spell(scaling, id, totals) do
    ranges =
      for effect <- scaling[id]["effects"] || [],
          effect["active_skill"]["is_manually_casted"] == true,
          types = effect["active_skill"]["types"] || [],
          "Spell" in types and "Minion" not in types,
          {_, fields} = spell_sources(effect, :hit),
          key <- fields,
          key in @elemental_ranges,
          do: {key, "Fire" in types}

    cond do
      ranges == [] -> nil
      Map.get(totals, :fire_spell_chaos, 0) > 0 and {"spell_minimum_base_fire_damage", true} in ranges -> :converted
      true -> :elemental
    end
  end

  # A spell can have several base ranges. Converting its fire portion
  # doesn't rule out an independent physical or cold hit.
  def blocked_spell(input, row, totals) do
    with true <-
           Map.get(totals, :no_elemental_damage, 0) > 0 or
             (Map.get(totals, :fire_spell_chaos, 0) > 0 and Map.get(totals, :only_fire, 0) > 0),
         source when not is_nil(source) <- elemental_spell(input.scaling, row.id, totals),
         [primary | _] <- input.scaling[row.id]["effects"],
         false <-
           spell_damage?(spell_sources(primary, :any), Checks.linked_skill(input, row).stats, totals) do
      source
    else
      _ -> nil
    end
  end

  # Align Fate needs a damaging spell. Damage over time qualifies even
  # when the spell never hits. A linked trigger cannot cast it for you.
  def damaging_spell?(input, row, linked, totals) do
    with [primary | _] = effects <- input.scaling[row.id]["effects"],
         %{"is_manually_casted" => true, "types" => types} <- primary["active_skill"],
         true <- "Spell" in types and damaging?(primary) and not setup?(effects),
         nil <- first_use(row.id, types),
         false <- Enum.any?(~w(Channel Buff Cooldown Triggered), &(&1 in types)),
         true <- is_nil(linked.timer) and (primary["static"]["cooldown"] || 0) <= 0,
         true <- direct?(linked.stats) do
      spell_damage?(spell_sources(primary, :any), linked.stats, totals)
    else
      _ -> false
    end
  end

  # A spell needs a real base range on the same part that can crit.
  # A physical crit cannot trigger a storm on behalf of a second,
  # elemental spell linked to Controlled Destruction.
  def critical_spell?(input, totals, damage) do
    Map.get(totals, :no_critical_hits, 0) <= 0 and
      Enum.any?(input.skills, &critical_spell?(input, &1, totals, damage))
  end

  defp critical_spell?(input, row, totals, damage) do
    with [primary | _] = effects <- input.scaling[row.id]["effects"],
         %{"is_manually_casted" => true, "types" => types} <- primary["active_skill"],
         true <- "Spell" in types and "Hit" in types and damaging?(primary) and not setup?(effects),
         nil <- first_use(row.id, types),
         stats = Checks.linked_skill(input, row).stats,
         nil <- prerequisite(stats),
         true <- Map.get(stats, "global_cannot_crit", 0) <= 0 and direct?(stats) do
      Enum.any?(primary["stat_sets"], &(&1["id"] == primary["id"] and (&1["static"]["crit_chance"] || 0) > 0)) and
        spell_damage?(spell_sources(primary, :hit), stats, totals, damage)
    else
      _ -> false
    end
  end

  defp direct?(stats) do
    Map.get(stats, "supported_skill_is_triggered", 0) <= 0 and Map.get(stats, "base_deal_no_damage", 0) <= 0
  end

  # Use these same verified sources in discovery and on the fitted
  # character. Conversion and damage bans apply to the entire cast.
  def spell_damage?({types, fields}, stats, totals, damage \\ :any) do
    Enum.any?(fields, fn
      "base_" <> data ->
        Map.get(totals, :no_damage_over_time, 0) <= 0 and dot_source?(data, types, stats, totals)

      field ->
        case spell_range(field, types, stats, totals) do
          nil -> false
          type -> damage == :any or type == damage
        end
    end)
  end

  defp spell_range("spell_minimum_base_" <> field, types, stats, totals) do
    fire_only = Map.get(totals, :only_fire, 0) > 0
    converted = field == "fire_damage" and "Fire" in types and Map.get(totals, :fire_spell_chaos, 0) > 0

    cond do
      field not in ~w(physical_damage chaos_damage fire_damage cold_damage lightning_damage) -> nil
      converted -> if chaos?(stats, totals), do: :chaos
      fire_only -> if elemental?(stats, totals), do: :elemental
      field == "physical_damage" -> :physical
      field == "chaos_damage" -> if chaos?(stats, totals), do: :chaos
      Map.get(totals, :elemental_to_chaos, 0) > 0 -> if chaos?(stats, totals), do: :chaos
      field == "lightning_damage" and Map.get(totals, :voltaxic, 0) > 0 -> if chaos?(stats, totals), do: :chaos
      elemental?(stats, totals) -> :elemental
      true -> nil
    end
  end

  defp spell_range(_, _, _, _), do: nil

  defp elemental?(stats, totals) do
    Map.get(totals, :no_elemental_damage, 0) <= 0 and Map.get(stats, "deal_no_elemental_damage", 0) <= 0
  end

  defp chaos?(stats, totals) do
    Map.get(totals, :only_fire, 0) <= 0 and Map.get(stats, "base_deal_no_chaos_damage", 0) <= 0
  end

  defp dot_source?("chaos_damage_to_deal_per_minute", _, stats, totals), do: chaos?(stats, totals)
  defp dot_source?("physical_damage_to_deal_per_minute", _, _, totals), do: Map.get(totals, :only_fire, 0) <= 0

  # Blackflame Covenant changes the Ignite from a Fire spell as well
  # as its hit. A general conversion of hits alone cannot do this.
  defp dot_source?("fire_damage_to_deal_per_minute", types, stats, totals) do
    if "Fire" in types and Map.get(totals, :fire_spell_chaos, 0) > 0 do
      chaos?(stats, totals)
    else
      elemental?(stats, totals)
    end
  end

  defp dot_source?(_, _, _, _), do: false

  def ambush_attack?(input, totals) do
    main = input.equipment.items["main" <> input.weapon_set]

    Enum.any?(input.skills, fn row ->
      [primary | _] = effects = input.scaling[row.id]["effects"]

      independent_attack?(effects, main, totals) and
        Enum.any?(primary["stat_sets"], fn set ->
          set["id"] == "BladeOfNightStealthPlayer" or
            Enum.any?(
              set["static"]["stats"] || [],
              &match?(%{"id" => "active_skill_skips_to_final_strike_when_ambushing", "value" => 1}, &1)
            )
        end)
    end)
  end

  def manual_strike?(input, totals) do
    main = input.equipment.items["main" <> input.weapon_set]

    Enum.any?(input.skills, fn skill ->
      effects = input.scaling[skill.id]["effects"] || []
      manual_attack?(effects, main, totals) and "Strike" in hd(effects)["active_skill"]["types"]
    end)
  end

  def independent_attack?(effects, main, totals, stats \\ %{}) do
    available_attack?(effects, main, totals, stats, nil)
  end

  # A producer may supply the missing projectile or detonator for a
  # particular interaction. It never gives unrelated skills a free hit.
  def available_attack?([primary | _] = effects, main, totals, stats, event) do
    manual_attack?(effects, main, totals) and ready_attack?(primary, event) and
      (stats["grenade_only_detonate_from_detonators"] != 1 or event == :grenade)
  end

  # A producer must first pay for the charge. The unassisted attack
  # and unrelated events still cannot open with Eviscerate.
  def ready_attack?(%{"id" => "EvisceratePlayer"} = primary, :frenzy_strikes) do
    not is_nil(Yap.Calculations.Mechanics.Frenzy.spend(primary))
  end

  def ready_attack?(primary, event) do
    is_nil(first_use(primary["id"], primary["active_skill"]["types"])) and
      (primary["id"] != "MagneticSalvoPlayer" or event == :lingering_arrow) and
      primary["id"] != "ElementalSunderingPlayer"
  end

  defp manual_attack?([], _, _), do: false

  defp manual_attack?([primary | _] = effects, main, totals) do
    active = primary["active_skill"]
    types = active["types"] || []

    active["is_manually_casted"] == true and "Attack" in types and "Hit" in types and
      not Enum.any?(~w(Minion Totem Triggered UsedByProxy UsedByDemonShade), &(&1 in types)) and
      not (Map.get(totals, :no_projectile_attacks, 0) > 0 and Evidence.projectile_attack?(effects, :any)) and
      attack_hit?(primary, types, main)
  end

  defp attack_hit?(primary, types, main) do
    cond do
      "CrossbowAmmoSkill" in types ->
        match?(%{type: "Crossbow"}, main) and Evidence.allows_ammo?(main.implicits)

      # Elemental Sundering's pulse requires an existing ailment.
      primary["id"] == "ElementalSunderingPlayer" ->
        false

      true ->
        damaging?(primary)
    end
  end

  defp damaging?(%{"active_skill" => %{"types" => types}, "stat_sets" => sets}) when is_list(types) do
    not Enum.any?(~w(UsedByProxy UsedByDemonShade Minion SummonsTotem), &(&1 in types)) and
      Enum.any?(~w(Hit DamageOverTime DegenOnlySpellDamage CrossbowAmmoSkill), &(&1 in types)) and
      Enum.any?(sets, fn set ->
        not Enum.any?(set["static"]["stats"] || [], &match?(%{"id" => "base_deal_no_damage", "value" => 1}, &1))
      end)
  end

  defp damaging?(_), do: false

  @priority %{damage: 0, totem: 1, minion: 2, companion: 3, setup: 4, utility: 5}

  # A tie between independent damaging skills is a real choice. Offer
  # both directions with identical requirements, in a stable order.
  def outputs(ctx, keys) do
    roles = classify(ctx.gems, ctx.draft.gem_revision, keys)
    sorted = Enum.sort_by(keys, &{@priority[roles[&1]], &1})

    case Enum.filter(sorted, &(roles[&1] == :damage)) do
      [] -> Enum.take(sorted, 1)
      damage -> damage
    end
  end

  def utility_weights(%{"tags" => tags}) do
    %{
      life_percent: 5,
      mana_percent: 3
    }
    |> add("AoE" in tags, :area_of_effect, 6)
    |> add("Duration" in tags, :skill_duration, 6)
    |> add("Persistent" in tags, :reservation, 6)
  end

  defp add(weights, true, key, value), do: Map.put(weights, key, value)
  defp add(weights, false, _, _), do: weights
end
