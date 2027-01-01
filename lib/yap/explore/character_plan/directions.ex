defmodule Yap.Explore.CharacterPlan.Directions do
  @moduledoc """
  Starting preferences, not scores. A mechanic is a hard condition and is
  independently proven on the resulting tree. Ordinary skill directions
  use gem tags and editable weights without claiming a damage estimate.
  """
  alias Yap.Calculations.{Equipment, Grants, Mechanics, Objective, Progression, SkillRole}
  alias Yap.Calculations.Interactions.Resources
  alias Yap.Calculations.Mechanics.{Release, SkillPool, Starters, SupportSets}
  alias Yap.Calculations.Synergies.{Evidence, Links, Recipes}

  alias Yap.Explore.CharacterPlan.{
    Candidates,
    Chains,
    CompanionArms,
    Composition,
    Discovery,
    Draft,
    Enablers,
    EquipmentPlans,
    Granted,
    Loadout,
    Partnerships,
    Projectiles,
    Sequences,
    Spenders,
    Style
  }

  alias Yap.Gems.Scaling

  @companions ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount)
  @dependent_grants Granted.dependent()

  def automatic?(d) do
    (not is_nil(d.style) or d.skills == []) and (d.grant in @dependent_grants or Draft.target(d) == "")
  end

  def candidates(%{draft: draft} = ctx) do
    hypotheses = Enablers.expand(ctx, selections(ctx))

    if draft.style != nil or automatic?(draft) do
      CompanionArms.expand(ctx, hypotheses)
    else
      hypotheses
    end
  end

  # A direct catalogue query can ask to audit just the supplied sockets,
  # without asking the planner to find a play style for them.
  defp selections(%{draft: %{style: nil} = d} = ctx)
       when d.skills != [] or d.synergy != nil or d.mechanic != nil or d.grant != nil,
       do: prioritize(ctx, Discovery.suggestions(ctx) ++ initial(ctx))

  # These granted skills depend on another usable skill. Search real
  # combinations and require the provider, then validate the dependency
  # against each final set with its passives and supports applied.
  defp selections(%{draft: %{grant: key} = draft} = ctx) when key in @dependent_grants do
    requested = %{draft | pins: Map.put_new(draft.pins, key, true), grant: nil}
    selections(%{ctx | draft: requested})
  end

  defp selections(%{draft: d} = ctx) do
    # A required utility stays in the finished rows but must not be the
    # only entry point to the skill graph.
    search = Partnerships.anchors(ctx)
    initial = Discovery.suggestions(search) ++ companion_options(search, initial(search))
    fitted = for dir <- initial, [first | _] <- [variants(ctx, dir)], do: first

    if d.mechanic || d.synergy || d.grant do
      # Supply missing partners inside the chosen focus. An explicit
      # mechanic must never silently fall back to a different one.
      if fitted == [] do
        Enum.take(initial, 1)
      else
        ctx
        |> Partnerships.possible(Projectiles.expand(ctx, fitted, &from_gem/3, &skill_weights/2))
        |> Enum.map(&Partnerships.place(ctx, &1))
        |> then(&EquipmentPlans.expand(ctx, &1))
      end
    else
      pairs = Partnerships.suggestions(search, &skill_weights/2)
      # An unplayable sequence must not exclude the extra action that
      # would satisfy both the requested skills and the chosen weapon.
      existing = if fitted == [], do: [], else: initial
      pairs = Partnerships.requested(ctx, existing, pairs)
      anchors = Enum.uniq(fitted ++ pairs)
      openers = suggestions(ctx, fitted) -- anchors

      ctx
      |> Partnerships.possible(anchors, openers)
      |> then(fn proposals -> Projectiles.expand(ctx, proposals, &from_gem/3, &skill_weights/2) end)
      |> then(fn proposals -> Spenders.expand(search, proposals, &from_gem/3) end)
      |> Enum.map(&Partnerships.place(ctx, &1))
      |> then(&EquipmentPlans.expand(ctx, &1))
      |> then(&prioritize(ctx, &1))
    end
  end

  # Consider every usable first action in the installed export, even
  # when another candidate uses it as part of a larger interaction.
  defp suggestions(%{draft: d} = ctx, fitted) do
    index = Style.index(ctx)
    required = Enum.any?(d.skills, fn key -> index[key] && index[key].style end)

    # A required player attack can fit only through a speculative group
    # of companions. Keep independent summons open while the group still
    # needs a passive, a unique or a higher level.
    groups_only = open_companions?(d) and Enum.all?(fitted, &(&1.mechanic in [:two, :three]))

    if required and fitted != [] and not groups_only do
      []
    else
      for {key, %{reason: :lead} = skill} <- Enum.sort(index),
          is_nil(d.style) or (d.style == "hybrid" and required) or Style.accepts?(d.style, skill),
          skill.minimum <= d.level,
          Style.fits_weapon?(skill, d),
          dir = from_gem(ctx, key, d.ascendancy),
          Style.matches?(ctx, dir) and Style.possible?(ctx, dir),
          do: prepare_branch(ctx, dir)
    end
  end

  defp usable_level?(ctx, recipe) do
    index = Style.index(ctx)
    Enum.all?(recipe.steps, fn step -> index[step.skill] && index[step.skill].minimum <= ctx.draft.level end)
  end

  defp sequences(%{draft: d} = ctx) do
    recipes =
      for {topic, _, _} <- Recipes.topics(),
          recipe <- Sequences.options(d, topic),
          usable_level?(ctx, recipe),
          dir = direction(ctx, {:skill, topic, recipe.id}, d.ascendancy),
          do: prepare_branch(ctx, dir)

    # Lethal Venom can replace the second skill. Compare this provider
    # separately from converting an active poison with Viper's Bite.
    lethal = ctx.sources.passives[:lethal]

    if lethal && lethal.branch == d.ascendancy && optional_branch?(ctx) do
      [Sequences.enrich(d, direction(ctx, :necrotic, d.ascendancy)) | recipes]
    else
      recipes
    end
  end

  defp initial(%{draft: %{synergy: topic} = d} = ctx) when not is_nil(topic) do
    asc = d.ascendancy || Sequences.suggested(topic, d.class)

    Sequences.options(d, topic)
    |> Enum.map(&direction(ctx, {:skill, topic, &1.id}, asc))
    |> then(&prioritize(ctx, &1))
  end

  defp initial(ctx) do
    grant = Granted.focus(ctx)
    chains = Chains.candidates(ctx, grant)

    cond do
      grant && grant.key in ["34817", "5817"] && ctx.draft.style != nil -> chains
      grant && chains == [] -> [Granted.direction(ctx, grant)]
      grant != nil -> chains
      chains == [] -> ordinary(ctx)
      ctx.draft.ascendancy == "Monk3" and is_map_key(ctx.draft.pins, "34817") -> chains
      true -> chains ++ ordinary(ctx)
    end
  end

  defp ordinary(%{draft: %{skills: [], mechanic: nil}} = ctx) do
    Granted.suggest(ctx, sequences(ctx))
  end

  defp ordinary(%{draft: d} = ctx) do
    companions = Enum.count(d.skills, &(&1 in @companions))
    companion_branch = d.ascendancy || suggested(:two, d.class)

    seeds =
      cond do
        d.mechanic != nil ->
          [{d.mechanic, d.ascendancy || suggested(d.mechanic, d.class)}]

        companions == 3 ->
          [{:three, companion_branch}]

        companions > 0 ->
          [{:two, companion_branch}, {:three, companion_branch}]

        "SkillGemViperStrike" in d.skills ->
          for key <- [:stack, :all_hits, :necrotic], do: {key, d.ascendancy}

        true ->
          []
      end

    seeds = Enum.map(seeds, fn {style, asc} -> direction(ctx, style, asc) end)
    seeds = prioritize(ctx, Granted.suggest(ctx, seeds))

    cond do
      d.skills == [] or d.mechanic != nil ->
        Enum.map(seeds, fn seed -> prepare_branch(ctx, Sequences.enrich(d, seed)) end)

      request = recognized(ctx) ->
        {:skill, topic, _} = request
        primary = direction(ctx, request, d.ascendancy || Sequences.suggested(topic, d.class))
        # A reviewed sequence owns its producers, not an unrelated
        # second attack. Keep all required skills in both alternatives.
        owned = if Style.matches?(ctx, primary), do: primary.skills, else: []
        other = Enum.reject(requested_outputs(ctx), &(&1 in owned))
        prioritize(ctx, [primary | alternatives(ctx, seeds, other)])

      companions >= 2 and d.style in [nil, "summons", "hybrid"] ->
        Enum.map(seeds, &Sequences.enrich(d, &1))

      companions == 1 and (length(d.skills) == 1 or d.style in ["summons", "hybrid"]) ->
        others = alternatives(ctx, seeds, requested_outputs(ctx))

        if d.style do
          single = from_gem(ctx, Enum.find(d.skills, &(&1 in @companions)), d.ascendancy)
          Enum.uniq([%{single | skills: Enum.uniq(single.skills ++ d.skills)} | others])
        else
          others
        end

      true ->
        goals = if companions == 1 and d.style not in ["summons", "hybrid"], do: [], else: seeds

        prioritize(ctx, alternatives(ctx, goals, requested_outputs(ctx)))
    end
  end

  # A separate player attack or spell need not be the main damage source.
  defp requested_outputs(%{draft: %{style: style} = d} = ctx) when style in ["summons", "totems"] do
    index = Style.index(ctx)

    case Enum.filter(d.skills, &match?(%{style: ^style}, index[&1])) do
      [] -> SkillRole.outputs(ctx, d.skills)
      keys -> Enum.sort(keys)
    end
  end

  defp requested_outputs(ctx), do: SkillRole.outputs(ctx, ctx.draft.skills)

  defp alternatives(%{draft: d} = ctx, seeds, outputs) do
    outputs
    |> possible_outputs(ctx)
    |> Enum.flat_map(fn anchor ->
      case Enum.filter(seeds, &matches_anchor?(ctx, &1, anchor)) do
        [] -> [from_gem(ctx, anchor, d.ascendancy)]
        matches -> Enum.map(matches, &Sequences.enrich(d, &1))
      end
    end)
  end

  # Only supplement automatic class starters. Never add an extra
  # required weapon or change a player's explicit skill sequence.
  defp prepare_branch(%{draft: %{skills: [], mechanic: nil, ascendancy_points: n} = d} = ctx, dir)
       when n >= 2 do
    cond do
      dir.branch == "Shadow2" and "SkillGemShroud" not in dir.skills and
          Enum.any?(dir.skills, &(&1 in ~w(SkillGemViperStrike SkillGemEtherealKnives))) ->
        add_utility(ctx, dir, "SkillGemShroud", "Dash with Shroud to Blind nearby enemies and enter Stealth.")

      dir.branch in ["Witch3", "Witch3b", "Witch2"] and "SkillGemEssenceDrain" in dir.skills and d.level >= 31 ->
        add_utility(
          ctx,
          dir,
          "SkillGemDespair",
          "Cast Despair before spreading Essence Drain. Allow time for the curse to activate."
        )

      true ->
        dir
    end
  end

  defp prepare_branch(_, dir), do: dir

  defp add_utility(ctx, dir, id, note) do
    if id in Evidence.verified(ctx.gems, ctx.draft.gem_revision, [id]) do
      %{dir | skills: dir.skills ++ [id], switch: dir.switch <> " " <> note}
    else
      dir
    end
  end

  defp possible_outputs([_, _ | _] = keys, ctx) do
    if Map.get(Draft.pin_effects(ctx, Draft.objective(ctx.draft)), :no_damage_over_time, 0) > 0 do
      hits = Enum.filter(keys, fn key -> Enum.any?(ctx.gems[key]["parts"], &("Hit" in &1["types"])) end)
      if hits == [], do: keys, else: hits
    else
      keys
    end
  end

  defp possible_outputs(keys, _), do: keys

  defp matches_anchor?(ctx, %{mechanic: key} = dir, anchor) when key in [:two, :three] do
    anchor in @companions and anchor in dir.skills and
      Enum.all?(dir.skills, &((Progression.required(ctx.gems[&1]) || 1) <= ctx.draft.level))
  end

  defp matches_anchor?(_, %{sequence: {topic, _}}, anchor), do: anchor == Recipes.main(topic)
  defp matches_anchor?(_, dir, anchor), do: anchor in dir.skills

  # A manually requested mixed skill can still be used for a hit
  # even if a pinned passive prevents the proposed interaction.
  defp recognized(%{draft: d} = ctx) do
    case Sequences.requested(d) do
      {:skill, topic, _} = requested when topic in [:ice_nova, :volcano] and length(d.skills) == 1 ->
        if not blocks_elemental?(ctx) or converted?(ctx, Recipes.main(topic), d.ascendancy) do
          requested
        end

      {:skill, :blades, :eclipse} = request ->
        if "SkillGemEclipse" in d.skills or
             d.level >= Yap.Calculations.Progression.required(ctx.gems["SkillGemEclipse"]) do
          request
        else
          {:skill, :blades, :ambush}
        end

      {:skill, :essence_drain, _} = requested ->
        flags = Draft.pin_effects(ctx, Draft.objective(d))
        if Map.get(flags, :no_damage_over_time, 0) <= 0 and Map.get(flags, :only_fire, 0) <= 0, do: requested

      other ->
        other
    end
  end

  defp optional_branch?(ctx) do
    pins = ctx.draft.pins

    ctx.draft.ascendancy_points >= 2 and
      not Enum.any?(pins, fn {id, _} -> ctx.tree.nodes[id]["ascendancyId"] != nil end)
  end

  defp suggested(key, "Shadow") when key in [:stack, :all_hits, :necrotic], do: "Shadow1"
  defp suggested(key, "Huntress") when key in [:two, :three], do: "Huntress2"
  defp suggested(_, _), do: nil

  defp prioritize(%{draft: draft, sources: sources, gems: gems}, seeds) do
    # Requesting the key unique is itself a useful hint about intent.
    Enum.sort_by(seeds, fn direction ->
      source = sources.items[direction.item]
      overlap = Enum.sum_by(draft.weights, fn {stat, n} -> n * Map.get(direction.weights, stat, 0) end)
      items = EquipmentPlans.ids(direction) ++ Discovery.items(direction) ++ if(source, do: [source.key], else: [])
      matches = Enum.count(direction.skills, &(&1 in draft.skills))

      {-Enum.count(items, &(&1 in draft.availability.required)), is_map_key(direction, :equipment_plan),
       not Style.prefers?(draft, gems, direction), -overlap, -matches}
    end)
  end

  defp direction(ctx, {:skill, topic, id}, asc) do
    base =
      case Sequences.mechanic(topic, id) do
        nil ->
          from_gem(ctx, Recipes.main(topic), asc)

        key when key in [:two, :three] ->
          required = Enum.map(Recipes.get(topic, ctx.draft.scenario, id).steps, & &1.skill)
          companion(ctx, key, asc, required)

        key ->
          direction(ctx, key, asc)
      end

    dir = Sequences.attach(ctx.draft, base, topic, id)

    cond do
      topic == :blades ->
        Sequences.adapt(dir, Draft.effects(ctx, %{Draft.objective(ctx.draft) | ascendancy: asc}), ctx.draft)

      topic == :volcano and converted?(ctx, Recipes.main(topic), asc) ->
        weights = Map.put(dir.weights, :chaos_damage, 10)
        weights = if id == :magma, do: weights, else: Map.delete(weights, :fire_damage)
        %{dir | weights: weights}

      true ->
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
    required = Enum.filter(@companions, &(&1 in ctx.draft.skills))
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

    grants = Granted.companions(ctx)
    slots = max(length(required), count - length(grants))
    index = Style.index(ctx)

    available =
      for id <- @companions,
          Draft.skill?(ctx.gems, id) and is_map_key(index, id),
          "Companion" in (ctx.gems[id]["tags"] || []),
          do: id

    companions = Enum.take(Enum.uniq(required ++ available), slots)

    requested =
      if ctx.draft.mechanic != nil or required != [] do
        ctx |> SkillRole.outputs(companion_actions(ctx)) |> List.first()
      end

    {attack, supports} = Recipes.companion_attack()
    active = requested || attack
    links = if active == attack, do: supports, else: []

    %{
      title: title,
      branch: asc,
      mechanic: key,
      item: item,
      skills: [active | companions],
      links: links,
      weights: %{companion_damage: 10, companion_life: 7, companion_efficiency: 8, reservation: 4, evasion_percent: 2},
      play: companion_play(ctx, active, companions, grants),
      switch: switch
    }
  end

  defp companion_play(ctx, active, companions, grants) do
    names = Enum.join(grants ++ Enum.map(companions, &ctx.gems[&1]["name"]), ", ")
    "Use #{ctx.gems[active]["name"]} alongside #{names}. Check the actual Spirit costs before switching."
  end

  defp companion_actions(%{draft: d} = ctx) do
    player = %{d | skills: d.skills -- @companions}
    Partnerships.anchors(%{ctx | draft: player}).draft.skills
  end

  defp open_companions?(%{style: "summons", skills: skills}), do: not Enum.any?(skills, &(&1 in @companions))
  defp open_companions?(_), do: false

  # Compare an optional player attack before fitting the weapon, supports
  # and Ascendancy. Preserve a requested action and keep the original
  # options in case the alternative fails its actual hit or cost checks.
  defp companion_options(%{draft: %{style: style} = d} = ctx, seeds) when style in [nil, "summons", "hybrid"] do
    cond do
      not automatic?(d) ->
        seeds

      companion_actions(ctx) == [] ->
        seeds ++ Enum.flat_map(seeds, &attacks(ctx, &1))

      open_companions?(d) ->
        # A player can name the attack alone and leave the companions
        # open. The attack itself cannot lead a summons direction.
        options =
          for action <- Candidates.companion_actions(ctx), action in d.skills, key <- [:two, :three] do
            dir = direction(ctx, key, d.ascendancy)
            companion_attack(ctx, dir, action)
          end

        seeds ++ options

      true ->
        seeds
    end
  end

  defp companion_options(_, seeds), do: seeds

  defp attacks(ctx, %{mechanic: key, skills: [current | _]} = dir) when key in [:two, :three] do
    for attack <- Candidates.companion_attacks(ctx, current), do: companion_attack(ctx, dir, attack)
  end

  defp attacks(ctx, %{grant: %{effect: "SquireCompanionPlayer"}, skills: skills} = dir) do
    for attack <- Candidates.companion_attacks(ctx, List.first(skills)) do
      change = "Use #{ctx.gems[attack]["name"]} alongside your Squire."
      with_attack(%{dir | skills: [], switch: change}, attack, ctx)
    end
  end

  defp attacks(_, _), do: []

  defp companion_attack(ctx, %{skills: [_ | companions]} = dir, attack) do
    play = companion_play(ctx, attack, companions, Granted.companions(ctx))
    with_attack(%{dir | skills: companions, play: play}, attack, ctx)
  end

  defp with_attack(dir, attack, ctx) do
    %{dir | title: dir.title <> " · " <> ctx.gems[attack]["name"], skills: [attack | dir.skills], links: []}
    |> Map.put(:companion_attack, attack)
  end

  defp required_companion_source(ctx) do
    Enum.find(Mechanics.sources(ctx.sources, :two), fn source ->
      source.kind == :item and source.key in ctx.draft.availability.required
    end)
  end

  # A grant stays available if its optional attack or Banner does
  # not fit the player's weapon, level or Spirit budget.
  def variants(ctx, dir) do
    ctx
    |> alternatives(dir)
    |> Enum.flat_map(&Discovery.variants/1)
    |> Enum.flat_map(&Enablers.alternatives/1)
    |> Enum.filter(&(Style.matches?(ctx, &1) and Style.possible?(ctx, &1)))
  end

  defp alternatives(_, %{companion_attack: _} = dir), do: [dir]

  defp alternatives(
         %{draft: %{ritual_unlocked: true, skills: []} = d} = ctx,
         %{grant: %{effect: "QueensProcessionReservationPlayer"}, skills: []} = dir
       ) do
    with true <- d.style in ["area", "hybrid"] or (is_nil(d.style) and is_nil(d.grant)),
         attack when is_binary(attack) <- Candidates.area_opener(ctx) do
      note = "Use #{ctx.gems[attack]["name"]} before the Ritual unlock and between sprints."
      [%{dir | skills: [attack], switch: note <> " " <> dir.switch}, dir]
    else
      _ -> [dir]
    end
  end

  defp alternatives(%{draft: %{skills: []}}, %{grant: grant, skills: [_ | _]} = dir)
       when grant.effect in ["SquireCompanionPlayer", "BloodstalkerPlayer", "IntoTheShadowsPlayer"] do
    fallback = %{dir | skills: [], switch: "Choose your own attack for the equipped weapon."}

    case dir.skills do
      ["SkillGemChargedSlash", "SkillGemWarBanner"] ->
        # A banner costs Spirit. The Knight can still use the sword and
        # earn Glory when only the reservation is unavailable.
        sword = %{dir | skills: ["SkillGemChargedSlash"], switch: "Use Charged Slash alongside your Squire."}
        [dir, sword, fallback]

      _ ->
        [dir, fallback]
    end
  end

  # Lightning Spear is a suggestion. The requested weapon, utilities and
  # companion types must still be usable when the suggested attack cannot fit.
  defp alternatives(ctx, %{mechanic: key, skills: ["SkillGemLightningSpear" | companions]} = dir)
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
  defp alternatives(
         %{draft: %{synergy: nil, mechanic: nil, skills: []} = d} = ctx,
         %{sequence: {topic, id}, mechanic: nil} = dir
       ) do
    case Recipes.get(topic, d.scenario, id).fallback do
      nil -> [dir]
      simpler -> [dir, direction(ctx, {:skill, topic, simpler}, dir.branch)]
    end
  end

  defp alternatives(_, dir), do: [dir]

  defp blocks_elemental?(ctx), do: blocks?(ctx, [:no_elemental_damage])

  defp blocks?(ctx, flags) do
    Enum.any?(ctx.draft.availability.required, fn id ->
      {:ok, item} = Equipment.describe(ctx.gear, id)
      Enum.any?(flags, &(&1 in item.flags))
    end)
  end

  defp from_gem(ctx, id, asc) do
    blocked = blocks_elemental?(ctx)
    converted = blocked and converted?(ctx, id, asc)
    gem = ctx.gems[id]

    weights =
      case SkillRole.classify(ctx.gems, ctx.draft.gem_revision, [id])[id] do
        role when role in [:setup, :utility] and is_map(gem) -> SkillRole.utility_weights(gem)
        _ -> skill_weights(id, primary_tags(gem))
      end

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
    with %{fire_spell_chaos: n} = pins when n > 0 <- Draft.pin_effects(ctx, %{ascendancy: asc, pins: ctx.draft.pins}),
         %{"id" => key} <- ctx.gems[id] do
      scaling = Scaling.reviewed(ctx.draft.gem_revision, [key])
      SkillRole.elemental_spell(scaling, key, pins) == :converted
    else
      _ -> false
    end
  end

  defp primary_tags(%{"tags" => tags, "parts" => [%{"types" => types} | _]}) do
    if Evidence.conditional_projectiles?(types), do: List.delete(tags, "Projectile"), else: tags
  end

  defp primary_tags(gem), do: gem["tags"] || []

  defp skill_weights(id, _) when id in ~w(SkillGemViperStrike SkillGemPoisonBurstArrow),
    do: %{poison: 10, physical_damage: 6, duration: 5, evasion_percent: 4}

  defp skill_weights("SkillGemPoisonTrap", _), do: %{poison: 10, duration: 5, evasion_percent: 4}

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

  # Equipment can change the support pool. Resolve a proposed group only
  # after selecting the actual copies on both weapon sets.
  def setup(ctx, %{refit: links} = direction) when is_map(links) and map_size(links) > 0 do
    with {:ok, setup} <- setup(ctx, Map.delete(direction, :refit)) do
      {:ok, %{setup | direction: direction}}
    end
  end

  def setup(_, %{refit: _}), do: {:error, :skills}

  def setup(ctx, direction) do
    prepare(ctx, direction, Composition.effects(ctx, direction))
  end

  defp prepare(ctx, direction, effects) do
    %{draft: d, tree: tree, sources: sources, gems: gems} = ctx
    core = Composition.core(ctx, direction)
    skills = core ++ Composition.extra(direction)
    branch = direction.branch
    base = d |> Draft.objective() |> Enablers.pin(direction) |> CompanionArms.pin(direction)
    travel = Objective.new(tree, d.class, %{}).travel
    inferred = Style.inferred_weights(ctx, direction, effects, direction.weights)
    preferred = %{direction | weights: Style.weights(d, inferred, effects)}
    weights = preferred |> Sequences.priorities(effects) |> converted_priorities(ctx, preferred, effects)
    weights = Map.take(weights, Enum.map(Objective.available_priorities(branch), &elem(&1, 0)))
    goal = %{base | ascendancy: branch, weights: Map.merge(weights, d.weights), travel: travel}

    goal = goal |> Discovery.pin(direction) |> Spenders.pin(direction) |> Composition.pin(direction)

    with {:ok, goal, grants, squire} <- Granted.setup(ctx, goal, direction),
         :ok <- Discovery.check_grants(ctx, direction, core, grants, squire),
         {:ok, additional} <- additional_permission(direction.mechanic, skills, grants),
         roles = List.wrap(direction.item) ++ if(additional == :three, do: [:effigy], else: []),
         true <- Enum.all?(skills, &Draft.skill?(gems, &1)) or {:error, :skills},
         :ok <- Chains.required(ctx, direction, skills, effects),
         :ok <- preflight(ctx, direction, core, skills),
         :ok <- Partnerships.permitted(direction, effects),
         :ok <- EquipmentPlans.permitted(direction, effects),
         true <- Enum.all?(roles, &Map.has_key?(sources.items, &1)) or {:error, :source},
         :ok <- payload(gems, skills),
         {:ok, goal} <- constrain(goal, direction, additional, ctx),
         {:ok, goal} <- Discovery.transfer(goal, direction),
         :ok <- Objective.validate(tree, d.class, %{"allocated" => %{}}, goal, :character),
         :ok <- compatible(direction.mechanic, skills, gems, sources),
         effects = poison_flags(ctx, effects, goal.pins),
         {:ok, rows} <- linked(Map.put(ctx, :effects, effects), skills, direction),
         {:ok, _} <- Loadout.damage_over_time(gems, rows, effects),
         :ok <- pinned_spells(ctx, direction, rows, effects),
         true <- checked_rows?(rows, gems, d.gem_revision) or {:error, :skill_data},
         :ok <- reservation(effects, rows, ctx),
         :ok <- Resources.pinned_costs(effects, rows, ctx) do
      items = MapSet.new(roles, &sources.items[&1].key)
      items = Enum.into(EquipmentPlans.ids(direction) ++ Discovery.items(direction), items)

      {:ok,
       %{
         direction: direction,
         goal: goal,
         skills: rows,
         notes: Composition.notes(direction, gems) ++ EquipmentPlans.required_notes(ctx, direction),
         jobs: set_priorities(ctx, direction, effects),
         key_items: items,
         additional: additional,
         effects: effects,
         grants: grants,
         squire: squire
       }}
    end
  end

  defp preflight(ctx, %{curses: choices}, _, skills) do
    if Enum.any?(skills, &(&1 in choices)) do
      Partnerships.preflight(ctx, skills)
    else
      {:error, :source}
    end
  end

  defp preflight(ctx, _, core, _), do: Partnerships.preflight(ctx, core)

  # A fully converted Fire spell cannot regain damage from a passive
  # detour when both opposing keystones are required. Inspect the same
  # ranges and links as the final check before trying every weapon.
  defp pinned_spells(ctx, direction, [first | _] = rows, %{fire_spell_chaos: n, only_fire: m} = effects)
       when n > 0 and m > 0 do
    participants =
      case direction[:pair] do
        %{event: kind} = pair when kind in [:cold_infusion, :lightning_infusion, :fire_infusion] ->
          [pair.source, pair.payoff]

        _ ->
          []
      end

    ids = for row <- rows, key <- [row["id"] | row["supports"]], do: ctx.gems[key]["id"]
    input = %{passives: %{}, scaling: Scaling.reviewed(ctx.draft.gem_revision, Enum.uniq(ids))}

    Enum.find_value(rows, :ok, fn row ->
      gem = ctx.gems[row["id"]]
      skill = %{id: gem["id"], supports: Enum.map(row["supports"], &ctx.gems[&1]["id"])}

      if (row == first or row["id"] in participants) and SkillRole.blocked_spell(input, skill, effects) == :converted do
        conversion_conflict(gem["name"])
      end
    end)
  end

  defp pinned_spells(_, _, _, _), do: :ok

  def conversion_conflict(name) do
    {:error,
     {:blocked, "Blackflame Covenant converts #{name}’s fire damage to chaos. Avatar of Fire prevents that damage."}}
  end

  defp set_priorities(ctx, %{swap: swap, pair: pair} = direction, effects) do
    Map.new(swap, fn {set, weights} ->
      key = if set == "1", do: pair.source, else: pair.payoff
      weights = if set == "2", do: Style.inferred_weights(ctx, direction, effects, weights), else: weights
      active = %{direction | skills: [key], weights: weights}
      inferred = active |> Sequences.priorities(effects) |> converted_priorities(ctx, active, effects)
      {set, Map.merge(inferred, ctx.draft.weights)}
    end)
  end

  defp set_priorities(_, _, _), do: nil

  # Avoid routing an entire minion catalogue against a known prohibition.
  # Use the actual linked reservation so a Life conversion is respected.
  defp reservation(%{no_spirit: n}, rows, ctx) when n > 0 do
    ids = for row <- rows, key <- [row["id"] | row["supports"]], do: ctx.gems[key]["id"]
    input = %{passives: %{}, scaling: Scaling.reviewed(ctx.draft.gem_revision, ids)}

    if Enum.any?(rows, &Links.reserves_spirit?(&1, ctx.gems, input)) do
      {:error, :no_spirit}
    else
      :ok
    end
  end

  defp reservation(_, _, _), do: :ok

  # Apply the inferred damage preference after conversion. Explicit
  # weights are merged later and the magma sequence retains a fire attack.
  defp converted_priorities(weights, ctx, %{skills: [key | _]} = dir, %{fire_spell_chaos: n}) when n > 0 do
    if Map.has_key?(weights, :fire_damage) and converted?(ctx, key, dir.branch) do
      weights = Map.update(weights, :chaos_damage, weights.fire_damage, &max(&1, weights.fire_damage))
      if dir[:sequence] == {:volcano, :magma}, do: weights, else: Map.delete(weights, :fire_damage)
    else
      weights
    end
  end

  defp converted_priorities(weights, _, _, _), do: weights

  defp additional_permission(main, skills, grants) do
    count = Enum.count(skills, &(&1 in @companions)) + Enum.count(grants, &Grants.companion?/1)

    cond do
      main == :two and count < 2 -> {:error, :skill_data}
      main == :three and count < 3 -> {:error, :skill_data}
      main == :two and count > 2 -> {:error, :third_companion}
      main in [:two, :three] -> {:ok, nil}
      count >= 3 -> {:ok, :three}
      count == 2 -> {:ok, :two}
      true -> {:ok, nil}
    end
  end

  defp payload(gems, skills) do
    case Enum.find(skills, &SkillPool.needs_payload?/1) do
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

    lethal = passives[:lethal]

    cond do
      Enum.any?(keys, &is_nil(passives[&1])) ->
        {:error, :source}

      mechanic == :stack && lethal && is_map_key(goal.pins, lethal.key) ->
        {:error, :poison_conflict}

      true ->
        pins = Enum.reduce(keys, goal.pins, fn role, pins -> Map.put_new(pins, passives[role].key, true) end)
        pins = if direction[:fortune], do: Map.put_new(pins, "63282", true), else: pins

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

  defp checked_rows?(rows, gems, revision) do
    Enum.all?(rows, fn row ->
      Enum.all?([row["id"] | row["supports"]], &Release.socket?(revision, gems[&1]))
    end)
  end

  # When two copies of the same base have different displayed damage,
  # the compatible support group belongs to the actual hand on each set.
  # Use this same step again for refinements and when reopening a preview.
  def equip(ctx, setup, equipment) do
    by_set = equipped_effects(ctx, setup, equipment)

    if is_nil(setup.direction[:refit]) and Enum.all?(by_set, fn {_, flags} -> flags == setup.effects end) do
      {:ok, setup}
    else
      direction = Composition.equip(ctx, setup.direction, by_set["1"])
      prepare(Map.put(ctx, :by_set, by_set), direction, by_set["1"])
    end
  end

  # A mechanic can add a mandatory notable after we read manual pins.
  # Use it when choosing supports, including for the initial socket fit.
  defp poison_flags(ctx, effects, nodes) do
    case ctx.sources.passives[:lethal] do
      %{key: key} when is_map_key(nodes, key) -> Map.put(effects, :lethal, 1)
      _ -> effects
    end
  end

  defp equipped_effects(ctx, setup, equipment) do
    sets = if setup.direction[:swap], do: ~w(1 2), else: ["1"]

    for key <- sets, into: %{} do
      {key, Loadout.damage_effects(ctx, equipment, key, setup.effects)}
    end
  end

  def support_groups(ctx, %{direction: direction, equipment: equipment, plan: plan}) do
    with [_ | _] = rows <- plan["skills"],
         false <- Composition.minimal?(direction),
         {:ok, setup} <- setup(ctx, Composition.proposal(direction)),
         by_set = equipped_effects(ctx, setup, equipment),
         by_set = Map.new(by_set, fn {set, flags} -> {set, poison_flags(ctx, flags, plan["allocated"])} end),
         fitted = Map.merge(ctx, %{effects: by_set["1"], by_set: by_set, alternatives: true}),
         {:ok, options} <- linked(fitted, Enum.map(rows, & &1["id"]), direction) do
      options
    else
      _ -> %{}
    end
  end

  defp linked(_, [], %{refit: _}), do: {:error, :skills}
  defp linked(_, [], %{grant: _}), do: {:ok, []}

  defp linked(%{tree: tree, gems: gems} = ctx, [first | _] = ids, direction) do
    pool = if direction[:swap], do: Style.index(ctx)

    rows =
      for id <- ids do
        set = Partnerships.socket_set(direction, id, pool)
        %{"id" => id, "set" => set, "supports" => []}
      end

    rows =
      Enum.map(rows, fn row ->
        shared = direction[:swap] != nil and row["id"] in Composition.extra(direction)

        if shared or Enum.any?(gems[row["id"]]["parts"], &("ReserveInAllSets" in &1["types"])) do
          %{row | "set" => "all"}
        else
          row
        end
      end)

    linked =
      cond do
        is_map(direction[:sockets]) ->
          Enum.map(rows, fn row -> %{row | "supports" => Map.get(direction.sockets, row["id"], [])} end)

        direction.links != [] ->
          # Only the companion starter seeds an attack outside the
          # sequence. Recipe supports must go through Links.preview.
          verified = Evidence.verified(gems, ctx.draft.gem_revision, [first | direction.links])

          links =
            for key <- direction.links,
                first in verified,
                key in verified,
                not Starters.unsuitable?(gems[key], ctx.effects),
                do: key

          put_in(rows, [Access.at(0), "supports"], links)

        true ->
          rows
      end

    with true <- Starters.legal?(tree, gems, linked) or {:error, :skills},
         {:ok, seeded} <- Sequences.link(ctx, direction, linked) do
      options = link_options(ctx, direction, seeded)

      options =
        Map.merge(options, %{
          minimal: Composition.minimal?(direction),
          alternatives: ctx[:alternatives],
          selected: direction[:refit]
        })

      SupportSets.fit(ctx, seeded, options)
    end
  end

  defp link_options(ctx, dir, seeded) do
    d = ctx.draft
    opts = Partnerships.links(ctx, dir)

    preferred = Map.put(opts[:additional], opts[:host] || hd(seeded)["id"], opts[:prefer])

    excluded =
      if :instant_curse in (dir[:discovery][:outputs] || []) do
        ["Focused Curse" | opts[:exclude]]
      else
        opts[:exclude]
      end

    excluded =
      if dir[:companion_attack] do
        ["Charge Profusion", "Lunar Bombardment", "Minion Pact" | excluded]
      else
        excluded
      end

    %{
      required: Sequences.required(ctx, dir),
      prefer: preferred,
      limit: d.support_limit,
      limits: dir[:composition][:limits],
      tier: 5,
      effects: ctx.effects,
      by_set: ctx[:by_set],
      trade: d.availability.mode == :trade,
      critical: critical?(d, dir),
      rapid:
        dir[:chain] == :decay or dir[:composition][:grant][:kind] == :decay or
          Map.get(d.weights, :attack_speed, 0) > 0,
      boss: d.scenario == :boss,
      exclude: excluded,
      elemental: dir.mechanic == :all_hits or ctx.effects[:all_hit_damage] == 1,
      all_hits: dir.mechanic == :all_hits or ctx.effects[:all_hit_damage] == 1,
      stacks: dir.mechanic == :stack and ctx.effects[:lethal] != 1
    }
  end

  defp critical?(d, direction) do
    d.ascendancy in ["Sorceress1", "Witch2"] or
      Enum.any?([:critical_damage, :critical_unique], fn key ->
        Map.get(d.weights, key, 0) > 0 or
          (is_map_key(direction, :equipment_plan) and Map.get(direction.weights, key, 0) > 0)
      end)
  end
end
