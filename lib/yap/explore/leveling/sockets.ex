defmodule Yap.Explore.Leveling.Sockets do
  @moduledoc """
  Suggest sockets the player can work toward. Gem tiers and the selected
  links are checked independently. The number of sockets and available
  support tiers are guide assumptions, never inferred inventory.
  """
  alias Yap.Builds.Skills
  alias Yap.Calculations.{Progression, SkillRole}
  alias Yap.Calculations.Chains.Orbit
  alias Yap.Calculations.Mechanics.{Release, Starters, SupportSets}
  alias Yap.Calculations.Synergies.Links
  alias Yap.Explore.CharacterPlan.{Partnerships, Sequences}
  alias Yap.Explore.SkillConditions
  alias Yap.Gems.Scaling

  @openers %{
    "Dagger" => "SkillGemEtherealKnives",
    "Bow" => "SkillGemLightningArrow",
    "Spear" => "SkillGemTwister",
    "Crossbow" => "SkillGemFragmentationRounds",
    "Warstaff" => "SkillGemFallingThunder",
    "TrapTool" => "SkillGemFreezingTrap",
    "One Hand Mace" => "SkillGemRollingSlam",
    "Two Hand Mace" => "SkillGemRollingSlam",
    "One Hand Sword" => "SkillGemBloodiedBlade",
    "Two Hand Sword" => "SkillGemBloodiedBlade",
    "Talisman" => "SkillGemLunarAssault"
  }

  def candidates(ctx, state, stage) do
    target = stage_rows(Map.get(ctx, :placement, false), ctx.target["skills"] || [])
    sets = if is_map_key(state["allocated"], ctx.tree.choices["manifold"]), do: ~w(1 2 3), else: ~w(1 2)
    rows = for row <- target, set = assignment(row["set"], sets), do: %{row | "set" => set}
    roles = SkillRole.classify(ctx.gems, ctx.draft.gem_revision, Enum.map(rows, & &1["id"]))

    ready =
      for row <- rows,
          Release.socket?(ctx.draft.gem_revision, ctx.gems[row["id"]]),
          rank = Progression.required(ctx.gems[row["id"]]),
          rank <= stage.level do
        links =
          for id <- row["supports"],
              link = support(ctx.gems, id, stage.tier),
              Release.socket?(ctx.draft.gem_revision, ctx.gems[link]),
              do: link

        %{row | "supports" => links}
      end

    # Start with a damage source so a utility skill cannot take its weapon.
    damage = fn row -> roles[row["id"]] in [:damage, :minion, :totem] end

    main = fn %{"id" => key} = row ->
      damage.(row) and not Partnerships.dependent?(key) and is_nil(SkillConditions.condition(ctx.gems[key]))
    end

    {primary, other} = Enum.split_with(ready, main)

    fallback =
      cond do
        target == [] and ctx.dreamer -> [temporary("SkillGemWhirlingBlades", "1")]
        target == [] -> []
        true -> rows
      end

    with_openers =
      Enum.reduce(sets, primary, fn set, skills ->
        active = Links.active(fallback, set)
        usable = Links.active(ready, set)

        wants_blades =
          Enum.any?(active, &(&1["id"] == Orbit.consumer())) and
            not Enum.any?(usable, &Orbit.producer?(&1["id"]))

        combo = Enum.any?(usable, &(SkillConditions.condition(ctx.gems[&1["id"]]) == :combo))
        strike = Enum.any?(usable, &SkillConditions.strike?(ctx.gems[&1["id"]]))

        key =
          cond do
            active == [] ->
              nil

            combo and not strike and Progression.required(ctx.gems["SkillGemKillingPalm"]) <= stage.level ->
              "SkillGemKillingPalm"

            wants_blades and Progression.required(ctx.gems[Orbit.producer()]) <= stage.level ->
              Orbit.producer()

            Enum.any?(usable, main) ->
              nil

            true ->
              opener(ctx, Enum.find(active, hd(active), damage), stage.level)
          end

        if Release.socket?(ctx.draft.gem_revision, ctx.gems[key]) and not Enum.any?(other, &(&1["id"] == key)) do
          Links.assign(skills, key, ctx.gems, set, "3" in sets)
        else
          skills
        end
      end)

    # A conditional consumer must never displace its source in a full
    # skill bar, or be tried before it when paring a blocked loadout.
    (with_openers ++ other)
    |> Enum.sort_by(&(not Orbit.producer?(&1["id"])))
    |> Enum.take(9)
  end

  # The placement on I is granted by a specific bow. While levelling
  # with generic weapons keep the shared reservations on the attack set
  # without inventing a second opener for the empty placement set.
  defp stage_rows(true, target) do
    for row <- Links.active(target, "2"), do: %{row | "set" => "2"}
  end

  defp stage_rows(false, target), do: target

  defp assignment("all", _), do: "all"
  defp assignment(value, [_, _, _]), do: value
  defp assignment("3", _), do: nil
  defp assignment("12", _), do: "all"
  defp assignment(value, _), do: String.replace(value, "3", "")

  defp temporary(key, set), do: %{"id" => key, "set" => set, "supports" => []}

  defp opener(ctx, %{"id" => key}, level) do
    gem = ctx.gems[key]
    id = gem["id"]
    scaling = Scaling.reviewed(ctx.draft.gem_revision, List.wrap(id))

    types =
      for effect <- scaling[id]["effects"] || [],
          type <- effect["active_skill"]["weapon_restrictions"] || [],
          do: type

    candidate =
      cond do
        ctx.dreamer and key == "SkillGemWhirlingBlades" and Progression.required(gem) <= level -> key
        types != [] -> Enum.find_value(types, &@openers[&1])
        ctx.companions > 0 -> "SkillGemTwister"
        true -> "SkillGemSpark"
      end

    if Progression.required(ctx.gems[candidate]) <= level, do: candidate
  end

  defp support(gems, id, tier) do
    gem = gems[id]

    cond do
      gem["lineage"] ->
        nil

      gem["level"] <= tier ->
        id

      true ->
        for(
          {key, %{"kind" => "support"} = other} <- gems,
          not other["lineage"],
          other["families"] == gem["families"] and other["families"] != [],
          other["level"] <= tier,
          do: {-other["level"], key}
        )
        |> Enum.min(fn -> {0, nil} end)
        |> elem(1)
    end
  end

  defp required(%{planning: d} = ctx, state, rows, stage, effects) do
    # Frenzied Riposte can grant a charge at one socket. Lunar Bombardment
    # needs that trigger. Keep the largest legal subset of available gems.
    groups = Sequences.required(%{draft: d, effects: effects}, d.direction)

    candidates =
      for row <- rows, [_ | _] = links <- [groups[row["id"]]] do
        %{row | "supports" => Enum.filter(links, &available?(ctx, &1, stage.tier, effects))}
      end

    for %{"id" => key, "supports" => [_ | _] = links} <- link(ctx, state, candidates, stage.links),
        into: %{},
        do: {key, links}
  end

  # A late unique can replace a required link. It has not been equipped
  # at this checkpoint, so look up the exact support on the current patch.
  defp available?(ctx, key, tier, effects) do
    gem = ctx.gems[key]

    Release.socket?(ctx.draft.gem_revision, gem) and support(ctx.gems, key, tier) == key and
      not Starters.unsuitable?(gem, effects)
  end

  # Standalone guides keep the author's sockets. While generating a
  # character, each stage gets its own search with its own tier and
  # passive restrictions. No endgame unique, rare gem or future roll
  # is assumed to be available.
  def plan(%{planning: nil} = ctx, state, rows, stage, _), do: link(ctx, state, rows, stage.links)

  def plan(%{planning: d} = ctx, state, rows, stage, effects) do
    required = required(ctx, state, rows, stage, effects)

    critical =
      d.ascendancy in ["Sorceress1", "Witch2"] or
        Enum.any?([:critical_damage, :critical_unique], &(Map.get(d.weights, &1, 0) > 0))

    opts = %{
      allocated: state["allocated"],
      required: required,
      prefer: %{},
      tier: stage.tier,
      limit: stage.links,
      effects: effects,
      critical: critical,
      rapid: (ctx.dreamer and is_map_key(state["allocated"], "34817")) or Map.get(d.weights, :attack_speed, 0) > 0,
      boss: d.scenario == :boss,
      exclude: Partnerships.links(ctx, d.direction)[:exclude],
      trade: false,
      elemental: false,
      all_hits: false,
      stacks: d.direction[:mechanic] == :stack and effects[:lethal] != 1
    }

    case SupportSets.fit(ctx, rows, opts) do
      {:ok, planned} -> planned
      _ -> fallback(ctx, state, rows, stage, effects)
    end
  end

  def fallback(%{planning: nil}, _, rows, _, _), do: rows

  def fallback(ctx, state, rows, stage, effects) do
    # Never reintroduce a link that relied on the destination's gear
    # after a cost or trigger check rejected the first combination.
    required = required(ctx, state, rows, stage, effects)
    minimal = for row <- rows, do: %{row | "supports" => Map.get(required, row["id"], [])}
    link(ctx, state, minimal, stage.links)
  end

  # A later link can make an earlier one legal. Check complete groups,
  # largest first, retaining authored order for ties. At most five sockets.
  def link(ctx, state, rows, limit) do
    Enum.reduce(rows, [], fn row, accepted ->
      variants(ctx, state, accepted, row, limit) |> Enum.at(0, accepted)
    end)
  end

  def variants(ctx, state, accepted, row, limit) do
    row["supports"]
    |> groups(limit)
    |> Enum.uniq()
    |> Enum.sort_by(&length/1, :desc)
    |> Stream.map(fn links -> accepted ++ [%{row | "supports" => links}] end)
    |> Stream.filter(&Skills.valid?(ctx.tree, ctx.gems, Map.put(state, "skills", &1)))
  end

  defp groups([], _), do: [[]]
  defp groups(_, 0), do: [[]]

  defp groups([id | rest], slots) do
    Enum.map(groups(rest, slots - 1), &[id | &1]) ++ groups(rest, slots)
  end
end
