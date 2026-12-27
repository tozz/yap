defmodule Yap.Explore.CharacterPlan.Directions do
  @moduledoc """
  Starting preferences, not scores. A mechanic is a hard condition and is
  independently proven on the resulting tree. Ordinary skill directions
  use gem tags and editable weights without claiming a damage estimate.
  """
  alias Yap.Builds.Skills
  alias Yap.Calculations.{Equipment, Mechanics, Objective}
  alias Yap.Calculations.Synergies.{Combinations, Evidence, Recipes}
  alias Yap.Explore.CharacterPlan.{Draft, Sequences}
  alias Yap.Gems.Scaling

  @companions ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount)
  # The editor links supports only. A payload spell, attack or curse
  # cannot be represented by placing it in a second independent row.
  @payload_required ~w(SkillGemSpellTotem SkillGemAncestralWarriorTotem SkillGemReapersInvocation
    SkillGemCastOnElementalAilment SkillGemCastOnMinionDeath SkillGemCastOnDodge
    SkillGemMirageArcher SkillGemElementalInvocation SkillGemCastOnCritical SkillGemFeralInvocation
    SkillGemWeaverTrap SkillGemMortarCannon SkillGemBarrierInvocation SkillGemBlasphemy)

  # Use stable gem and Ascendancy identities. Availability and compatibility
  # are checked in the selected export before anything can become a guide.
  @starts %{
    "Shadow" => [{:stack, "Shadow1"}, {:all_hits, "Shadow1"}, {"EtherealKnives", "Shadow2"}],
    "Huntress" => [{{:skill, :twister, :close}, "Huntress1"}, {:two, "Huntress2"}, {:three, "Huntress2"}],
    "Ranger" => [{"LightningArrow", "Ranger1"}, {"PoisonBurstArrow", "Ranger3"}],
    "Duelist" => [{"BloodiedBlade", "Duelist1"}, {"ChargedSlash", "Duelist2"}],
    "Mercenary" => [{"ExplosiveGrenade", "Mercenary2"}, {"PermafrostBolts", "Mercenary1"}],
    "Sorceress" => [{"Spark", "Sorceress1"}, {"Fireball", "Sorceress2"}],
    "Witch" => [{"EssenceDrain", "Witch3"}, {"SkeletalSniper", "Witch1"}],
    "Warrior" => [{"RollingSlam", "Warrior1"}, {"Earthquake", "Warrior2"}],
    "Monk" => [{"IceStrike", "Monk2"}, {"FallingThunder", "Monk1"}],
    "Druid" => [{"LunarAssault", "Druid2"}, {"Volcano", "Druid1"}]
  }

  def candidates(%{draft: %{synergy: topic} = d} = ctx) when not is_nil(topic) do
    asc = d.ascendancy || Sequences.suggested(topic, d.class)

    Sequences.options(d, topic)
    |> Enum.map(&direction(ctx, {:skill, topic, &1.id}, asc))
    |> then(&prioritize(ctx, &1))
  end

  def candidates(%{draft: d} = ctx) do
    base = starts(ctx)
    keys = for {style, branch} <- base, do: {style, d.ascendancy || branch}
    companions = Enum.count(d.skills, &(&1 in @companions))
    companion_branch = d.ascendancy || suggested(:two, d.class)

    seeds =
      cond do
        d.mechanic != nil -> [{d.mechanic, d.ascendancy || suggested(d.mechanic, d.class)}]
        companions == 3 -> [{:three, companion_branch}]
        companions == 2 -> [{:two, companion_branch}, {:three, companion_branch}]
        d.ascendancy == "Shadow1" -> [{:stack, "Shadow1"}, {:all_hits, "Shadow1"}, {:necrotic, "Shadow1"}]
        true -> Enum.sort_by(keys, fn {style, _} -> not preferred?(style, base, d.ascendancy) end)
      end

    seeds = Enum.map(seeds, fn {style, asc} -> direction(ctx, style, asc) end)
    seeds = prioritize(ctx, seeds)

    cond do
      d.skills == [] or d.mechanic != nil ->
        Enum.map(seeds, &Sequences.enrich(d, &1))

      request = recognized(ctx) ->
        {:skill, topic, _} = request
        [direction(ctx, request, d.ascendancy || Sequences.suggested(topic, d.class))]

      companions >= 2 ->
        Enum.map(seeds, &Sequences.enrich(d, &1))

      true ->
        anchor = main_skill(ctx) || Enum.find(d.skills, &(&1 not in @companions)) || hd(d.skills)

        case Enum.filter(seeds, &matches_anchor?(&1, anchor)) do
          [] -> [from_gem(ctx, anchor, d.ascendancy)]
          matches -> Enum.map(matches, &Sequences.enrich(d, &1))
        end
    end
  end

  defp matches_anchor?(%{sequence: {topic, _}}, anchor), do: anchor == Recipes.main(topic)
  defp matches_anchor?(dir, anchor), do: anchor in dir.skills

  defp starts(%{draft: d} = ctx) do
    base = Map.get(@starts, d.class, [])

    with [] <- d.skills,
         nil <- d.mechanic,
         {topic, branch} <- Combinations.suggested(d.class),
         false <- blocks_elemental?(ctx),
         [first | _] <- Sequences.options(d, topic) do
      "SkillGem" <> main = Recipes.main(topic)
      [{{:skill, topic, first.id}, branch} | List.keydelete(base, main, 0)]
    else
      _ -> base
    end
  end

  # A manually requested mixed skill can still be used for a hit
  # even if a pinned passive prevents the proposed interaction.
  defp recognized(%{draft: d} = ctx) do
    case Sequences.requested(d) do
      {:skill, topic, _} = requested when topic in [:ice_nova, :volcano] and length(d.skills) == 1 ->
        if not blocks_elemental?(ctx) or converted?(ctx, Recipes.main(topic), d.ascendancy) do
          requested
        end

      {:skill, :essence_drain, _} = requested ->
        flags = Draft.pin_effects(ctx, Draft.objective(d))
        if flags[:no_damage_over_time] != 1, do: requested

      other ->
        other
    end
  end

  # A companion or utility gem entered first must not force a conflicting
  # attack into a later bow, dagger or spell request.
  defp main_skill(ctx) do
    Enum.find(ctx.draft.skills, fn key ->
      tags = ctx.gems[key]["tags"]
      ctx.gems[key]["kind"] == "skill" and ("Attack" in tags or "Spell" in tags)
    end)
  end

  defp optional_branch?(ctx) do
    pins = ctx.draft.pins

    ctx.draft.ascendancy_points >= 2 and map_size(pins) < Objective.limits().pins and
      not Enum.any?(pins, fn {id, _} -> ctx.tree.nodes[id]["ascendancyId"] != nil end)
  end

  defp preferred?(_, _, nil), do: true
  defp preferred?(style, base, branch), do: {style, branch} in base

  defp suggested(key, "Shadow") when key in [:stack, :all_hits, :necrotic], do: "Shadow1"
  defp suggested(key, "Huntress") when key in [:two, :three], do: "Huntress2"
  defp suggested(_, _), do: nil

  defp prioritize(%{draft: draft, sources: sources}, seeds) do
    # Requesting the key unique is itself a useful hint about intent.
    Enum.sort_by(seeds, fn direction ->
      source = sources.items[direction.item]
      overlap = Enum.sum_by(draft.weights, fn {stat, n} -> n * Map.get(direction.weights, stat, 0) end)
      {is_nil(source) or source.key not in draft.availability.required, -overlap}
    end)
  end

  defp direction(ctx, key, asc) when is_binary(key), do: from_gem(ctx, "SkillGem" <> key, asc)

  defp direction(ctx, {:skill, topic, id}, asc) do
    base =
      case Sequences.mechanic(topic, id) do
        nil ->
          from_gem(ctx, Recipes.main(topic), asc, false)

        key when key in [:two, :three] ->
          required = Enum.map(Recipes.get(topic, ctx.draft.scenario, id).steps, & &1.skill)
          companion(ctx, key, asc, required)

        key ->
          direction(ctx, key, asc)
      end

    dir = Sequences.attach(ctx.draft, base, topic, id)

    if topic == :volcano and converted?(ctx, Recipes.main(topic), asc) do
      weights = Map.put(dir.weights, :chaos_damage, 10)
      weights = if id == :channel, do: Map.delete(weights, :fire_damage), else: weights
      %{dir | weights: weights}
    else
      dir
    end
  end

  defp direction(_ctx, :stack, asc) do
    %{
      title: "Stacking poison",
      branch: asc,
      mechanic: :stack,
      item: nil,
      skills: ~w(SkillGemViperStrike),
      links: [],
      weights: %{poison: 10, duration: 6, physical_damage: 5, evasion_percent: 3},
      play:
        "Repeat Viper Strike with physical or chaos damage. Escalating Poison adds a stack and shortens its duration.",
      switch:
        "Start with a dagger. Add the supports as sockets open. Leave Lethal Venom out to keep reapplying ordinary poison."
    }
  end

  defp direction(_ctx, :all_hits, asc) do
    %{
      title: "Elemental poison",
      branch: asc,
      mechanic: :all_hits,
      item: :plaguefinger,
      skills: ~w(SkillGemViperStrike),
      links: [],
      weights: %{poison: 10, elemental_attack: 7, elemental_damage: 6, evasion_percent: 3},
      play:
        "Use a dagger with added fire, cold or lightning damage. Plaguefinger lets that hit damage contribute to poison and prevents elemental ailments.",
      switch:
        "Until the gloves drop, use physical or chaos hits. Switch once you have the gloves and elemental damage on the hit."
    }
  end

  defp direction(ctx, :necrotic, asc) do
    lethal = ctx.sources.passives[:lethal]
    required = lethal && is_map_key(ctx.draft.pins, lethal.key)

    {skills, switch} =
      if asc == "Shadow1" && (required || (optional_branch?(ctx) && "SkillGemVipersBite" not in ctx.draft.skills)) do
        {~w(SkillGemViperStrike),
         "Lethal Venom can reapply an expired poison as Necrotic Poison. It prevents another ordinary poison until expiry."}
      else
        {~w(SkillGemViperStrike SkillGemVipersBite),
         "Use Viper’s Bite on an already poisoned enemy to convert its regular poison."}
      end

    %{
      title: "Necrotic poison",
      branch: asc,
      mechanic: :necrotic,
      item: nil,
      skills: skills,
      links: [],
      weights: %{poison: 10, opening: 9, faster: 6, physical_damage: 5},
      play: "Open with a strong Viper Strike. Conversion is conditional, so plan around the initial poison.",
      switch: switch
    }
  end

  defp direction(ctx, key, asc) when key in [:two, :three] do
    required = Enum.filter(ctx.draft.skills, &(&1 in @companions))
    companion(ctx, key, asc, required)
  end

  defp companion(ctx, key, asc, required) do
    {title, count, item, switch} =
      case key do
        :two ->
          source = required_companion_source(ctx)
          name = if source, do: source.name, else: "Trusted Kinship"

          {"Two companions", 2, nil,
           "#{name} permits two different types. Start with one companion until you can reserve both."}

        :three ->
          {"Three companions", 3, :effigy,
           "Start with one type. Trusted Kinship can unlock a second. Add the third once you have Sylvan’s Effigy and enough Spirit."}
      end

    companions = Enum.take(Enum.uniq(required ++ @companions), count)
    requested = if ctx.draft.mechanic != nil or length(required) >= 2, do: main_skill(ctx)
    active = requested || "SkillGemLightningSpear"
    links = if active == "SkillGemLightningSpear", do: ~w(SupportGemLightningInfusion), else: []
    names = Enum.map_join(companions, ", ", &ctx.gems[&1]["name"])

    %{
      title: title,
      branch: asc,
      mechanic: key,
      item: item,
      skills: [active | companions],
      links: links,
      weights: %{companion_damage: 10, companion_life: 7, companion_efficiency: 8, reservation: 4, evasion_percent: 2},
      play: "Use #{ctx.gems[active]["name"]} alongside #{names}. Check the actual Spirit costs before switching.",
      switch: switch
    }
  end

  defp required_companion_source(ctx) do
    Enum.find(Mechanics.sources(ctx.sources, :two), fn source ->
      source.kind == :item and source.key in ctx.draft.availability.required
    end)
  end

  # Lightning Spear is a suggestion. The requested weapon, utilities and
  # companion types must still be usable when the suggested attack cannot fit.
  def variants(ctx, %{mechanic: key, skills: ["SkillGemLightningSpear" | companions]} = dir)
      when key in [:two, :three] do
    case {"SkillGemLightningSpear" in ctx.draft.skills, blocks?(ctx, [:no_elemental_damage, :no_projectile_attacks])} do
      {true, true} ->
        [%{dir | links: []}]

      {true, false} ->
        [dir]

      {false, blocked} ->
        names = Enum.map_join(companions, ", ", &ctx.gems[&1]["name"])
        play = "Use #{names} together. Check the actual Spirit costs before switching."
        alone = %{dir | skills: companions, links: [], play: play}
        if blocked, do: [alone], else: [dir, alone]
    end
  end

  # Auto suggestions can step down to the reviewed single skill if
  # the selected equipment or a passive prevents the interaction.
  def variants(
        %{draft: %{synergy: nil, mechanic: nil, skills: []} = d} = ctx,
        %{sequence: {topic, id}, mechanic: nil} = dir
      ) do
    case Recipes.get(topic, d.scenario, id).fallback do
      nil -> [dir]
      simpler -> [dir, direction(ctx, {:skill, topic, simpler}, dir.branch)]
    end
  end

  def variants(_, dir), do: [dir]

  defp blocks_elemental?(ctx), do: blocks?(ctx, [:no_elemental_damage])

  defp blocks?(ctx, flags) do
    Enum.any?(ctx.draft.availability.required, fn id ->
      {:ok, item} = Equipment.describe(ctx.gear, id)
      Enum.any?(flags, &(&1 in item.flags))
    end)
  end

  # Only change the reviewed starting suggestions. A requested spell can
  # still provide utility or use added damage from another source.
  @physical_alternatives %{
    "SkillGemSpark" => "SkillGemBonestorm",
    "SkillGemFireball" => "SkillGemBoneCage",
    "SkillGemVolcano" => "SkillGemBonestorm"
  }

  defp from_gem(ctx, id, asc, substitute \\ true) do
    blocked = blocks_elemental?(ctx)
    converted = blocked and converted?(ctx, id, asc)

    id =
      if substitute and blocked and not converted and ctx.draft.skills == [] do
        Map.get(@physical_alternatives, id, id)
      else
        id
      end

    gem = ctx.gems[id]
    weights = skill_weights(id, gem["tags"] || [])

    weights =
      if blocked do
        available = Map.drop(weights, [:fire_damage, :lightning_damage, :cold_damage])
        if converted, do: Map.put(available, :chaos_damage, 6), else: available
      else
        weights
      end

    %{
      title: gem["name"] || id,
      branch: asc,
      mechanic: nil,
      item: nil,
      skills: [id],
      links: [],
      weights: weights,
      play: gem["description"],
      switch: "Improve your equipment and add compatible supports as sockets open."
    }
  end

  defp converted?(ctx, id, asc) do
    with %{fire_spell_chaos: 1} = pins <- Draft.pin_effects(ctx, %{ascendancy: asc, pins: ctx.draft.pins}),
         %{"id" => key} <- ctx.gems[id] do
      scaling = Scaling.fetch(ctx.draft.gem_revision, [key])
      elemental_spell(scaling, key, pins) == :converted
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
          set <- effect["stat_sets"],
          %{"id" => key} <- set["static"]["stats"] || [],
          key in @elemental_ranges,
          do: {key, "Fire" in types}

    cond do
      ranges == [] -> nil
      totals[:fire_spell_chaos] == 1 and {"spell_minimum_base_fire_damage", true} in ranges -> :converted
      true -> :elemental
    end
  end

  defp skill_weights("SkillGemPoisonBurstArrow", _),
    do: %{poison: 10, physical_damage: 6, duration: 5, evasion_percent: 4}

  defp skill_weights(_, tags) do
    main =
      cond do
        "Companion" in tags -> %{companion_damage: 10, companion_life: 7, companion_efficiency: 5}
        "Minion" in tags -> %{minion_damage: 10, minion_life: 7, reservation: 5}
        "Attack" in tags -> %{attack_damage: 8, attack_speed: 5}
        "Spell" in tags -> %{spell_damage: 8, cast_speed: 5}
        true -> %{life_percent: 6}
      end

    extra =
      for {tag, stat} <- [
            {"Fire", :fire_damage},
            {"Cold", :cold_damage},
            {"Lightning", :lightning_damage},
            {"Physical", :physical_damage},
            {"Chaos", :chaos_damage},
            {"AoE", :area_of_effect},
            {"Projectile", :projectile_damage}
          ],
          tag in tags,
          "Minion" not in tags,
          into: %{},
          do: {stat, 6}

    main |> Map.merge(extra) |> Map.put_new(:life_percent, 3)
  end

  def setup(ctx, direction) do
    %{draft: d, tree: tree, sources: sources, gems: gems} = ctx
    skills = Enum.uniq(direction.skills ++ d.skills)
    branch = direction.branch
    base = Draft.objective(d)
    travel = Objective.new(tree, d.class, %{}).travel
    effects = Draft.effects(ctx, %{base | ascendancy: branch})
    weights = Sequences.priorities(direction, effects)
    goal = %{base | ascendancy: branch, weights: Map.merge(weights, d.weights), travel: travel}
    additional = additional_permission(direction.mechanic, skills)
    roles = List.wrap(direction.item) ++ if(additional == :three, do: [:effigy], else: [])

    with true <- Enum.all?(skills, &Draft.skill?(gems, &1)) or {:error, :skills},
         true <- Enum.all?(roles, &Map.has_key?(sources.items, &1)) or {:error, :source},
         :ok <- payload(gems, skills),
         {:ok, goal} <- constrain(goal, direction, additional, ctx),
         :ok <- Objective.validate(tree, d.class, %{"allocated" => %{}}, goal),
         :ok <- compatible(direction.mechanic, skills, gems, sources),
         {:ok, rows} <- linked(Map.put(ctx, :effects, effects), skills, direction) do
      items = MapSet.new(roles, &sources.items[&1].key)

      {:ok,
       %{direction: direction, goal: goal, skills: rows, key_items: items, additional: additional, effects: effects}}
    end
  end

  defp additional_permission(main, _) when main in [:two, :three], do: nil

  defp additional_permission(_, skills) do
    case Enum.count(skills, &(&1 in @companions)) do
      2 -> :two
      3 -> :three
      _ -> nil
    end
  end

  defp payload(gems, skills) do
    case Enum.find(skills, &(&1 in @payload_required)) do
      nil -> :ok
      id -> {:error, {:payload, gems[id]["name"]}}
    end
  end

  defp constrain(goal, direction, additional, ctx) do
    mechanic = direction.mechanic
    passives = ctx.sources.passives

    keys =
      case mechanic do
        :necrotic -> if "SkillGemVipersBite" in direction.skills, do: [], else: [:lethal]
        _ -> []
      end

    keys =
      if :two in [mechanic, additional] and is_nil(required_companion_source(ctx)) do
        [:kinship | keys]
      else
        keys
      end

    keys =
      if mechanic in [:two, :three] and goal.ascendancy == "Huntress2" and
           "SkillGemTameBeast" in direction.skills and optional_branch?(ctx) and
           map_size(goal.pins) + length(keys) < Objective.limits().pins do
        [:tame | keys]
      else
        keys
      end

    lethal = passives[:lethal]

    cond do
      Enum.any?(keys, &is_nil(passives[&1])) ->
        {:error, :source}

      mechanic == :stack && lethal && is_map_key(goal.pins, lethal.key) ->
        {:error, :poison_conflict}

      true ->
        pins = Enum.reduce(keys, goal.pins, fn role, pins -> Map.put_new(pins, passives[role].key, true) end)

        avoid =
          if mechanic == :stack && lethal && lethal.branch == goal.ascendancy do
            MapSet.put(goal.excluded, lethal.key)
          else
            goal.excluded
          end

        {:ok, %{goal | pins: pins, excluded: avoid}}
    end
  end

  # Never infer a new mechanic from a gem's label or broad tags.
  defp compatible(key, _, _, sources) when key in [:stack, :all_hits, :necrotic] do
    if sources.skills[:viper], do: :ok, else: {:error, :source}
  end

  defp compatible(:two, skills, gems, _) do
    if Enum.count(skills, &("Companion" in gems[&1]["tags"])) > 2 do
      {:error, :third_companion}
    else
      :ok
    end
  end

  defp compatible(_, _, _, _), do: :ok

  defp linked(%{tree: tree, gems: gems} = ctx, [first | _] = ids, direction) do
    rows = for id <- ids, do: %{"id" => id, "set" => "1", "supports" => []}

    rows =
      Enum.map(rows, fn row ->
        if Enum.any?(gems[row["id"]]["parts"], &("ReserveInAllSets" in &1["types"])) do
          %{row | "set" => "all"}
        else
          row
        end
      end)

    linked =
      cond do
        direction.links != [] ->
          # Only the companion starter seeds an attack outside the
          # sequence. Recipe supports must go through Links.preview.
          verified = Evidence.verified(gems, ctx.draft.gem_revision, [first | direction.links])

          links =
            for key <- direction.links,
                first in verified,
                key in verified,
                not unsuitable?(gems[key], ctx.effects),
                do: key

          put_in(rows, [Access.at(0), "supports"], links)

        direction.mechanic || Map.has_key?(direction, :sequence) ->
          rows

        true ->
          # The catalogue's order is a recommendation, not a damage ranking.
          # Validate the resulting combination, including family exclusions.
          minions = Enum.any?(ids, &summons_minion?(gems[&1]))

          Enum.reduce_while(gems[first]["recommended"] || [], rows, fn id, current ->
            gem = gems[id]
            proposed = update_in(current, [Access.at(0), "supports"], &(&1 ++ [id]))

            cond do
              length(hd(current)["supports"]) == 2 -> {:halt, current}
              is_nil(gem) or gem["lineage"] or not is_nil(gem["spirit"]) -> {:cont, current}
              not minions and "Minion Pact" in gem["families"] -> {:cont, current}
              unsuitable?(gem, ctx.effects) -> {:cont, current}
              legal?(tree, gems, proposed) -> {:cont, proposed}
              true -> {:cont, current}
            end
          end)
      end

    if legal?(tree, gems, linked) do
      Sequences.link(ctx, direction, linked)
    else
      {:error, :skills}
    end
  end

  defp summons_minion?(gem) do
    Enum.any?(gem["parts"], fn %{"types" => types} ->
      "Companion" in types or ("CreatesMinion" in types and "Offering" not in types)
    end)
  end

  # Catalogue ordering doesn't account for item and passive restrictions.
  # Leave charge and Combo packages to sequences with an explicit producer.
  defp unsuitable?(gem, effects) do
    elemental =
      effects[:no_elemental_damage] == 1 and Enum.any?(gem["tags"], &(&1 in ~w(Cold Fire Lightning Elemental)))

    elemental or
      Enum.any?(gem["families"], fn
        "Elemental Armament" ->
          effects[:no_elemental_damage] == 1

        "Arcane Surge" ->
          effects[:no_mana] == 1

        key when key in ["Brutality", "Lightning Attunement", "Cold Attunement"] ->
          effects[:only_fire] == 1

        key when key in ["Freeze", "Ice Bite", "Cold Exposure", "Electrocute"] ->
          effects[:no_elemental_ailments] == 1 or effects[:no_immobilise] == 1 or effects[:only_fire] == 1

        key when key in ["Shock", "Ignite", "Innervate", "Fire Exposure", "Lightning Exposure"] ->
          effects[:no_elemental_ailments] == 1

        "Pin" ->
          effects[:no_immobilise] == 1 or effects[:only_fire] == 1

        key when key in ["Combo Finisher", "Perpetual Charge", "Verglas"] ->
          true

        _ ->
          false
      end)
  end

  defp legal?(tree, gems, rows), do: Skills.valid?(tree, gems, %{"allocated" => %{}, "skills" => rows})
end
