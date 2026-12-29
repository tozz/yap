defmodule Yap.Explore.Transitions.Checks do
  @moduledoc """
  Evaluate one complete snapshot at the player's actual equipment level.
  Keep a working mechanic separate from the ability to reserve or afford it.
  """
  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Equipment, Progression, Safeguards, Target}
  alias Yap.Calculations.Chains.{Orbit, Validation}
  alias Yap.Calculations.Synergies.Links
  alias Yap.Explore.{Availability, SkillConditions, WeaponSets}
  alias Yap.Explore.CharacterPlan.Loadout

  def inspect_stage(ctx, intent, swaps, first) do
    set = intent.set
    combat = ctx.combat[set]
    sets = Map.new(ctx.sets, &{&1.id, &1})
    limits = WeaponSets.budget(ctx, ctx.state)
    effects = Map.new(ctx.sets, &{&1.id, set_checks(ctx, &1, intent, first)})
    issues = for {id, part} <- Enum.sort(effects), text <- part.issues, do: prefix(id, text)
    warnings = for {id, part} <- Enum.sort(effects), text <- part.warnings, do: prefix(id, text)
    unverified = for {_, part} <- Enum.sort(effects), name <- part.unverified, uniq: true, do: name
    item_warnings = for name <- unverified, do: "Check #{name} in game. Its requirements or effects are unverified."

    manual =
      for {slot, id} <- intent.essential,
          hand(slot, set) == set,
          slot not in Equipment.slots(set),
          id not in ctx.ws.availability.excluded,
          do: "Check #{ctx.picker.items[id].summary.name} in game. This slot is only tracked in the guide."

    focus = focus(intent, combat, sets[set])
    rule = Availability.check(ctx.ws, ctx.ws.slots, set, combat.report)
    missing = needed(ctx, intent)
    poison = Map.new(ctx.combat, fn {id, c} -> {id, measure(c.report, :viper_opening)} end)
    budget = limits(ctx, limits)
    ritual = if is_nil(SkillConditions.ritual(first.state)), do: SkillConditions.ritual(ctx.state)

    grants =
      for grant <- SkillConditions.weapon_grants(combat.input),
          intent.focus != :decay or grant.effect != "HeraldOfChayulaPlayer",
          not Enum.any?(ctx.combat, fn {_, c} -> is_map_key(c.sources, grant.effect) end),
          do: "Equip a compatible weapon for #{grant.name} on at least one set."

    blockers =
      Enum.uniq(issues ++ budget ++ rule_issue(rule) ++ List.wrap(focus) ++ missing ++ grants)

    %{
      sets: sets,
      swaps: swaps,
      poison: poison,
      value: if(intent.focus == :viper, do: poison[set]),
      life: Map.new(ctx.combat, fn {id, c} -> {id, measure(c.report, :life)} end),
      estimated_life: Map.new(ctx.combat, fn {id, c} -> {id, c.report.ratings[:life]} end),
      unverified: unverified,
      blockers: blockers,
      warnings: Enum.uniq(warnings ++ item_warnings ++ manual ++ rank_check(ctx) ++ List.wrap(ritual)),
      vacant: Enum.count(swaps, &(&1.from && not Map.has_key?(ctx.ws.slots, &1.from))),
      active: focus == [] and effects[set].blades != :blocked,
      impale: effects[set].source,
      budget: limits,
      applicable: issues == [] and rule == :ok and missing == [] and grants == [],
      compatible: rule == :ok and missing == [] and is_nil(combat.report.hand_conflict),
      provider: equipped?(ctx, intent)
    }
  end

  defp measure(report, key) do
    metric = Target.measure(report, key)
    if Safeguards.measured?(metric), do: metric.value
  end

  defp rank_check(%{ws: %{viper_level: nil}}), do: []

  defp rank_check(ctx) do
    rank = ctx.ws.viper_level
    level = ctx.ws.level

    if rank > Progression.rank(level) and Enum.any?(ctx.sets, & &1.capabilities["skill:SkillGemViperStrike"]) do
      ["Verify Viper Strike rank #{rank} at level #{level}. This exceeds the usual base gem rank for this level."]
    else
      []
    end
  end

  defp set_checks(ctx, set, intent, first) do
    combat = ctx.combat[set.id]
    report = combat.report
    rows = Links.active(ctx.state["skills"] || [], set.id)

    {blocks, caution} =
      case Loadout.skill_constraints(ctx.gems, rows, report, set.cost) do
        {:ok, notes} -> {[], notes}
        {:error, {:blocked, text}} -> {[text], []}
        {:error, :no_spirit} -> {["Spirit reservation is disabled."], []}
      end

    hits =
      for {_, skill} <- Enum.sort(combat.skills),
          issue = Validation.hit_blocker(combat, skill),
          do: "#{skill.name} · #{issue}"

    unknown =
      for {slot, item} <- Enum.sort(report.coverage.items),
          item.unknown_requirements or item.transformed or (item.unique and not item.reviewed),
          do: combat.input.equipment.items[slot].name

    # All selected links must continue to work after a set change.
    missing = if report.coverage.missing == [], do: [], else: ["Some skill effects are missing from this export."]
    life = if set.cost.life == [], do: [], else: ["Verify the Life reservation for #{Enum.join(set.cost.life, ", ")}."]

    # A shared skill can appear on an unused set with no weapon in
    # either snapshot. Keep the existing issue visible there without
    # treating it as a new failure on the set being changed.
    old = Enum.find(first.sets, &(&1.id == set.id))

    unchanged =
      if set.id != intent.set and not is_nil(old) and old.hands == [] and set.hands == [] do
        for skill <- set.skills,
            skill.reason,
            Enum.any?(old.skills, &(&1.key == skill.key and &1.reason == skill.reason)),
            Enum.any?(ctx.sets, &is_map_key(&1.capabilities, "skill:" <> skill.key)),
            do: skill
      else
        []
      end

    equipment = Yap.Calculations.Loadout.equipment_blockers(combat)
    skills = skill_issues(combat, set.skills -- unchanged)
    active = Enum.reject(rows, fn row -> Enum.any?(unchanged, &(&1.key == row["id"])) end)
    gates = SkillConditions.check(combat, active)
    extra = other_conditions(set, combat, active, intent)
    blades = if is_map_key(set.capabilities, "skill:" <> Orbit.consumer()), do: Orbit.supply(combat)
    blade_errors = for {:error, text} <- [blades], do: text
    blade_reviews = for {:review, text} <- [blades], do: text

    poison =
      if (set.id != intent.set or intent.focus != :viper) and
           is_map_key(set.capabilities, "skill:SkillGemViperStrike") and is_nil(measure(report, :viper_opening)) do
        ["Check the Viper Strike rank, supports and displayed dagger damage. Opening poison is unmeasured."]
      else
        []
      end

    %{
      issues: Enum.uniq(equipment ++ skills ++ hits ++ blocks ++ extra ++ gates.blocks ++ blade_errors),
      warnings: caution ++ life ++ missing ++ gates.warnings ++ poison ++ blade_reviews,
      blades: if(blade_errors == [], do: :ok, else: :blocked),
      source: if(match?({:ok, _}, blades), do: elem(blades, 1)),
      unverified: unknown
    }
  end

  # Group skills with the same missing weapon, keeping level and link
  # failures attached to the individual skill that needs attention.
  defp skill_issues(combat, skills) do
    checked = Map.new(combat.skills, fn {_, row} -> {row.key, row.checked} end)

    skills
    |> Enum.filter(& &1.reason)
    |> Enum.group_by(fn skill ->
      level = Progression.required(combat.gems[skill.key])

      case checked[skill.key] do
        _ when is_integer(level) and level > combat.input.equipment.level -> "Requires level #{level}."
        %{weapon: :missing, requires: [_ | _] = types} -> weapon(types)
        _ -> skill.reason
      end
    end)
    |> Enum.sort()
    |> Enum.map(fn {message, group} -> Enum.map_join(group, ", ", & &1.name) <> " · " <> message end)
  end

  defp weapon([type]) when type in ~w(Bow Claw Crossbow Dagger Flail Sceptre Spear Staff Talisman Wand Warstaff),
    do: "Equip a #{String.downcase(type)}."

  defp weapon(types), do: "Check the weapon requirement (#{Enum.join(types, " or ")})."

  defp other_conditions(set, combat, rows, intent) do
    ids = Enum.map(rows, & &1["id"])
    elsewhere = set.id != intent.set
    bow = {"main" <> set.id, intent.bow} in intent.essential

    poison =
      if (elsewhere or intent.focus != :viper) and "SkillGemViperStrike" in ids and
           measure(combat.report, :viper_opening) == 0 do
        ["This hit contributes no damage to poison."]
      else
        []
      end

    projectile =
      if elsewhere and bow and combat.items["main" <> set.id][:id] == intent.bow do
        focus(%{focus: :vortex}, combat, set)
      else
        []
      end

    poison ++ projectile
  end

  defp limits(ctx, b) do
    if Allocation.valid?(ctx.limited, ctx.tree.classes[ctx.ws.plan["class"]], ctx.state) do
      []
    else
      messages =
        for {false, message} <- [
              {b.spent <= b.limit, "Earn #{b.spent - b.limit} more passive points or check campaign rewards."},
              {b.ascendancy <= b.ascendancy_limit,
               "Unlock #{b.ascendancy - b.ascendancy_limit} more Ascendancy points."},
              {b.largest <= b.set_limit, "Unlock #{b.largest - b.set_limit} more weapon set points."}
            ],
            do: message

      if messages == [], do: ["Check the passive allowances for this level and Ascendancy."], else: messages
    end
  end

  defp rule_issue(:ok), do: []
  defp rule_issue({:error, :excluded_item}), do: ["Replace the excluded equipment before switching."]
  defp rule_issue({:error, _}), do: ["The required items must be usable on the selected set."]

  defp focus(%{focus: :decay}, combat, set) do
    with {:ok, _} <- Validation.source(:decay, combat),
         :ok <- attack(set, :decay, "Add a compatible attack such as Whirling Blades to build Decay.") do
      []
    else
      {:error, text} -> [text]
    end
  end

  defp focus(%{focus: :vortex}, combat, set) do
    with {:ok, _} <- Validation.source(:vortex, combat),
         :ok <- attack(set, :vortex, "Add a compatible projectile attack for Blazing Vortex to copy.") do
      []
    else
      {:error, text} -> [text]
    end
  end

  defp focus(%{focus: :companions}, _, %{limits: :distinct}), do: []
  defp focus(%{focus: :companions}, _, _), do: ["The selected set cannot sustain three different companion types."]

  defp focus(%{focus: :two}, _, %{limits: limit}) when limit in [:two, :distinct], do: []
  defp focus(%{focus: :two}, _, _), do: ["The selected set needs permission for a second companion type."]

  defp focus(%{focus: :viper}, combat, set) do
    cond do
      not Map.has_key?(set.capabilities, "skill:SkillGemViperStrike") ->
        # The skill check already explains why this set cannot use it.
        nil

      not is_nil(combat.report.blockers[:poison]) ->
        combat.report.blockers.poison

      measure(combat.report, :viper_opening) == 0 ->
        ["This hit contributes no damage to poison. Use a physical or chaos hit, or enable other damage types."]

      true ->
        []
    end
  end

  defp focus(_, _, _), do: []

  defp attack(set, kind, message) do
    if Enum.any?(set.chains, &(&1.kind == kind)), do: :ok, else: {:error, message}
  end

  defp equipped?(_, %{provider: nil}), do: false

  defp equipped?(ctx, intent) do
    Enum.any?(ctx.combat[intent.set].items, fn {slot, item} ->
      item.id == intent.provider and intent.exact in [nil, slot]
    end)
  end

  defp needed(ctx, intent) do
    for {slot, id} <- intent.essential,
        set = hand(slot, intent.set),
        slot in Equipment.slots(set) or id in ctx.ws.availability.excluded,
        id in ctx.ws.availability.excluded or ctx.ws.items[ctx.ws.slots[slot]]["item"] != id,
        name = ctx.picker.items[id].summary.name do
      issue =
        if id in ctx.ws.availability.excluded do
          "#{name} is excluded by your item rules."
        else
          "Equip #{name} for this destination."
        end

      prefix(set, issue)
    end
  end

  defp hand("main" <> id, _), do: id
  defp hand("off" <> id, _), do: id
  defp hand(_, selected), do: selected

  defp prefix(set, message), do: "Set #{String.duplicate("I", String.to_integer(set))} · #{message}"
end
