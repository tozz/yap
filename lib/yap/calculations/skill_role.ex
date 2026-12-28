defmodule Yap.Calculations.SkillRole do
  @moduledoc """
  Identify what an active skill delivers before choosing damage priorities.
  A gem can cast a spell that deals no damage, supply an attack to a minion,
  or set up a separate triggered hit. Only the player's damaging part can
  justify personal damage weights on its own.
  """

  alias Yap.Calculations.Requirements
  alias Yap.Calculations.Synergies.{Checks, Evidence}
  alias Yap.Gems.Scaling

  def classify(gems, revision, keys) do
    ids = for key <- keys, id = gems[key]["id"], do: id
    rows = Scaling.fetch(revision, ids)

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
    manual = Enum.filter(effects, &(&1["active_skill"]["is_manually_casted"] == true))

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

  # A support can gate the use of a skill while the player still
  # reserves Spirit for it. Keep those two decisions separate.
  def planned(input, totals, open_hands) do
    eligible =
      for row <- input.skills,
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

  # Choosing a main damage skill and testing an event are different.
  # A travelling Strike can spend Valour. A triggered Herald cannot
  # establish an independent source of attack hits.
  def player_hits(input, totals) do
    items = input.equipment.items
    main = items["main" <> input.weapon_set]

    for skill <- input.skills,
        [primary | _] = effects <- [input.scaling[skill.id]["effects"]],
        types = primary["active_skill"]["types"] || [],
        independent_attack?(effects, main, totals) or
          ("Spell" in types and "Hit" in types and primary["active_skill"]["is_manually_casted"] == true and
             not setup?(effects) and damaging?(primary)),
        do: types
  end

  def manual_strike?(input, totals) do
    main = input.equipment.items["main" <> input.weapon_set]

    Enum.any?(input.skills, fn skill ->
      effects = input.scaling[skill.id]["effects"] || []
      manual_attack?(effects, main, totals) and "Strike" in hd(effects)["active_skill"]["types"]
    end)
  end

  def independent_attack?([primary | _] = effects, main, totals) do
    manual_attack?(effects, main, totals) and "HasUsageCondition" not in primary["active_skill"]["types"]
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
        not is_nil(main) and Evidence.allows_ammo?(main.implicits)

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
