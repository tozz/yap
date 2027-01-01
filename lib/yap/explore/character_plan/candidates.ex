defmodule Yap.Explore.CharacterPlan.Candidates do
  @moduledoc """
  Order hypotheses by the player's constraints and the interaction they
  would enable. Compare different attacks before filling in variations of
  one of them. A fit still has to prove every condition on the actual tree.

  The shortlist compares evidence and trade-offs, never different skills'
  route scores. Only the same loadout and priorities can share a score.
  """
  alias Yap.Calculations.{Fight, Objective, Passives, SkillRole}
  alias Yap.Calculations.Ascendancy.{Effects, Notables}
  alias Yap.Calculations.Mechanics.{Pairings, SkillHit}
  alias Yap.Explore.Availability
  alias Yap.Explore.CharacterPlan.{Discovery, Draft, EquipmentPlans, Partnerships, Style}

  @families 4
  @versions 4

  # Only a tie-breaker. A class can use any compatible group, including
  # ones introduced in a new patch.
  @affinities %{
    "Warrior" => "Mace",
    "Witch" => "Occult",
    "Shadow" => "Dagger & Trap",
    "Huntress" => "Spear",
    "Duelist" => "Sword",
    "Monk" => "Quarterstaff",
    "Mercenary" => "Crossbow",
    "Ranger" => "Bow",
    "Druid" => "Primal",
    "Sorceress" => "Elemental"
  }

  def family(%{grant: %{key: key}}), do: {:grant, key}
  def family(%{glory: %{disk: disk, storm: storm}}), do: disk || storm
  def family(%{mechanic: key}) when key in [:two, :three], do: :companions
  # Changing the host of the same single-socket interaction (for
  # example, casting a different curse) is a version, not a new build.
  def family(%{discovery: %{effect: effect}, skills: [_]}), do: {:interaction, effect}
  def family(%{skills: [lead | _]}), do: lead
  def family(dir), do: dir.title

  # Keep each requested sequence. Different partners for another
  # required action are versions of that same sequence.
  def focused_family(%{armament: _, mechanic: key}), do: {:companions, key}

  def focused_family(dir) do
    {dir[:sequence], dir.mechanic, dir[:grant], dir[:chain], Partnerships.core_skills(dir), dir.item}
  end

  defp interaction(%{discovery: discovery}), do: discovery.effect
  defp interaction(%{copy: copy}), do: copy.payoff
  defp interaction(%{glory: cycle}), do: {:glory, cycle.disk, cycle.storm, cycle[:pin], cycle[:charge][:event]}
  defp interaction(%{pair: pair}), do: pair.event
  defp interaction(%{sequence: {topic, _}}), do: topic
  defp interaction(%{chain: chain}), do: chain
  defp interaction(%{grant: grant}), do: grant.key
  defp interaction(%{equipment_plan: %{targets: [target | _]}}), do: target.role
  defp interaction(dir), do: dir.mechanic

  defp evidence(dir) do
    cond do
      dir[:discovery] || dir[:chain] || dir[:armament] -> 4
      dir[:glory] && (dir.glory[:pin] || dir.glory[:charge] || (dir.glory.disk && dir.glory.storm)) -> 4
      dir[:glory] -> 3
      dir[:copy] && interaction(dir) != :copied_projectile -> 4
      dir[:copy] -> 3
      dir.mechanic || dir[:pair] || (dir[:sequence] && length(dir.skills) > 1) -> 3
      dir[:grant] || dir[:sequence] -> 2
      # Compare the same skill without the ring before crediting a
      # rolled gain that costs Life and defences. Owned items and
      # explicit preferences still affect trial order.
      interaction(dir) == :extra_chaos -> 0
      dir[:equipment_plan] || dir[:enabler] -> 1
      true -> 0
    end
  end

  defp items(ctx, dir) do
    item = ctx.sources.items[dir.item]
    Enum.uniq(Discovery.items(dir) ++ EquipmentPlans.ids(dir) ++ if(item, do: [item.key], else: []))
  end

  # Rank a skill's potential to enable a branch. Tags only schedule a
  # trial. Effects.allocated checks the actual hit, links, restrictions
  # and full prerequisites before the result receives any credit.
  @triggers %{
    "Slam" => :slam,
    "Strike" => :strike,
    "Attack" => :attack,
    "Spell" => :spell,
    "Companion" => :companion,
    "SummonsTotem" => :totem,
    "AppliesCurse" => :curse,
    "CanGainGlory" => :glory,
    "Melee" => :melee,
    "Projectile" => :projectile,
    "Persistent" => :persistent,
    "Cooldown" => :cooldown
  }

  defp affinity(dir, sockets, rules) do
    uses = Enum.reduce(dir.skills, MapSet.new(), &MapSet.union(&2, Map.get(sockets, &1, MapSet.new())))
    uses = if dir.weights[:poison], do: MapSet.put(uses, :poison), else: uses
    coverage(uses, rules)
  end

  defp coverage(uses, rules) do
    Enum.count(rules, fn needs -> Enum.any?(needs, &(&1 in uses)) end)
  end

  # A Detonator alone cannot activate this bonus. Look for an actual
  # producer and consumer, then recheck them after fitting the tree.
  defp rewards_detonation?(%{draft: d, tree: tree, gear: gear}) do
    Enum.any?(Notables.criteria(), fn
      {branch, key, [:detonation], proof} when branch == d.ascendancy and d.ascendancy_points >= 2 ->
        node = tree.nodes[key]

        node["ascendancyId"] == branch and node["isNotable"] == true and
          Objective.available?(tree, key, branch, branch) and
          Effects.evidenced?(key, Passives.effect(key, node, gear), proof, %{}, %{}, gear)

      _ ->
        false
    end)
  end

  defp triggers(ctx) do
    for {key, skill} <- Style.index(ctx), into: %{} do
      uses = for tag <- skill.tags, event = @triggers[tag], into: MapSet.new(), do: event
      {key, uses}
    end
  end

  defp criteria(draft) do
    for {asc, _, needs, _} <- Notables.criteria(), asc == draft.ascendancy and draft.ascendancy_points > 0 do
      Enum.flat_map(needs, fn
        {:either, a, b} -> [a, b]
        need -> [need]
      end)
    end
  end

  def companion_actions(%{draft: d} = ctx) do
    pool = Style.index(ctx)
    rules = criteria(d)
    sockets = triggers(ctx)

    for {key, %{reason: :lead, role: :damage} = skill} <- pool,
        skill.minimum <= d.level and "Attack" in skill.tags and "Hit" in skill.tags,
        Style.fits_weapon?(skill, d) do
      {-coverage(sockets[key], rules), not skill.area, skill.minimum, key}
    end
    |> Enum.sort()
    |> Enum.map(&elem(&1, 3))
  end

  # A companion does not have to dictate the player's attack. Look for
  # independent actions which open more of the selected Ascendancy. This
  # only schedules a trial, just like the other tag-based hints above.
  def companion_attacks(%{draft: d} = ctx, current) do
    rules = criteria(d)
    sockets = triggers(ctx)
    pool = Style.index(ctx)

    weapons =
      case Availability.required_weapons(d.availability, ctx.picker) do
        [] -> for {_, id} <- Style.weapons(d.style || "summons"), type <- Style.types(id), do: type
        fixed -> fixed
      end

    fits = fn skill -> Enum.any?(skill.types, &(&1 in weapons)) and Style.fits_weapon?(skill, d) end

    # A bow attack need not beat a spear attack the player cannot use.
    baseline =
      if pool[current] && fits.(pool[current]) && pool[current].minimum <= d.level do
        coverage(sockets[current], rules)
      else
        0
      end

    for {key, %{reason: :lead, role: :damage} = skill} <- Enum.sort(pool),
        skill.minimum <= d.level and "Attack" in skill.tags and "Hit" in skill.tags,
        fits.(skill) and coverage(sockets[key], rules) > baseline,
        do: key
  end

  # A sprinting swarm comes from the Ritual encounter. Choose a usable
  # area attack for the campaign and for the gaps between sprints.
  def area_opener(%{draft: d} = ctx) do
    fixed = Availability.required_weapons(d.availability, ctx.picker)
    effects = Draft.effects(ctx, Draft.objective(d))

    for {id, %{area: true, reason: :lead, role: :damage, form: nil} = skill} <- Style.index(ctx),
        skill.minimum <= min(12, d.level) and "Attack" in skill.tags,
        Style.fits_weapon?(skill, d) and not Partnerships.dependent?(id),
        fixed == [] or Enum.any?(skill.types, &(&1 in fixed)),
        damage = SkillHit.damage(skill.hit, effects),
        damage != [] do
      natural = @affinities[d.class] in (ctx.gems[id]["groups"] || [])
      {d.damage not in damage, not natural, "Physical" not in skill.tags, skill.minimum, id}
    end
    |> Enum.min(fn -> nil end)
    |> case do
      nil -> nil
      {_, _, _, _, id} -> id
    end
  end

  defp spell_preferences(ctx) do
    effects = Draft.effects(ctx, Draft.objective(ctx.draft))

    physical =
      Enum.any?(ctx.draft.availability.required, fn
        "unique:" <> key ->
          Enum.any?(
            ctx.gear["uniques"][key]["effects"] || [],
            &Regex.match?(~r/^\+[1-9]\d* to Level of all Physical Spell Skills$/, &1)
          )

        _ ->
          false
      end)

    for {key, %{spell: {types, fields} = spell}} <- Style.index(ctx), into: %{} do
      priority =
        cond do
          effects[:fire_spell_chaos] == 1 and "Fire" in types and "spell_minimum_base_fire_damage" in fields and
              SkillRole.spell_damage?(spell, %{}, effects, :chaos) ->
            2

          physical and "Physical" in types and "Minion" not in types and
              SkillRole.spell_damage?(spell, %{}, effects, :physical) ->
            1

          true ->
            0
        end

      {key, priority}
    end
  end

  defp entry(ctx, dir, order, hints) do
    d = ctx.draft
    ids = items(ctx, dir)
    owned = Enum.count(ids, &is_map_key(ctx.owned, &1))
    required = Enum.count(ids, &(&1 in d.availability.required))
    matches = Enum.count(dir.skills, &(&1 in d.skills))
    # A default defensive weight is not a property of a skill. Every
    # direction will receive the player's exact weights when routed.
    target =
      Enum.sum_by(d.weights, fn {stat, n} ->
        if stat in [:life_percent, :shield_percent, :armour_percent, :evasion_percent, :refunds] do
          0
        else
          n * Map.get(dir.weights, stat, 0)
        end
      end)

    natural = Enum.any?(dir.skills, &(@affinities[d.class] in (ctx.gems[&1]["groups"] || [])))
    blocked = Enum.any?(ids, &(&1 in d.availability.excluded))
    missing = Enum.any?(ids, &(String.starts_with?(&1, "unique:") and not Map.has_key?(ctx.owned, &1)))
    drop = d.availability.mode == :ssf and (hints.missing_required or missing)

    # A single requested skill is a starting point for a build. A
    # specified combination is stronger evidence of the intended play.
    # An optional player attack gives requested companions a way to use
    # the Ascendancy. A bare pair should not win solely for omitting it.
    extra = dir.skills -- d.skills

    expanded =
      length(d.skills) > 1 and
        case dir.mechanic do
          key when key in [:two, :three] ->
            # Keep a named companion and player action together without
            # requiring another capture. If only companions were named,
            # leave their mounted and dismounted attacks on equal terms.
            Enum.any?(d.skills, &("Companion" not in (ctx.gems[&1]["tags"] || []))) and
              Enum.any?(extra, &("Companion" in (ctx.gems[&1]["tags"] || [])))

          _ ->
            extra != [] and is_nil(dir[:companion_attack])
        end

    spell = Map.get(hints.spells, List.first(dir.skills), 0)
    uses_weapon = Enum.any?(dir.skills, &MapSet.member?(hints.weapon_skills, &1))

    interest =
      {blocked, -matches, -required, expanded, not Style.prefers?(d, ctx.gems, dir), -target, drop, -owned, -spell,
       not uses_weapon}

    potential = affinity(dir, hints.sockets, hints.rules)
    # A copied shot keeps the attack and its receiver together on the
    # firing set. A direct handoff still needs proof across two sets.
    pair = dir[:copy][:receiver] || if(is_nil(dir[:swap]), do: dir[:pair])
    linked = hints.detonation and Pairings.detonation?(pair)
    mount = if "SkillGemRhoaMount" in dir.skills, do: hints.mount[List.first(dir.skills)]
    # A conditional extra hit is a reason to compare bow options. In an
    # open search it shouldn't displace a more relevant class mechanic
    # just because the same field can intercept several different shots.
    strength =
      if is_nil(d.weapon) and not natural and matches == 0 and required == 0 and
           (is_map_key(dir, :copy) or is_map_key(dir, :glory)) do
        3
      else
        evidence(dir)
      end

    rank =
      {interest, strength < 4, not linked, -(strength + min(4, potential)), transfer(dir, dir[:armament]),
       mount == :unavailable, not natural, -strength, is_map_key(dir, :swap), length(ids), order}

    %{
      direction: dir,
      riding: mount == :mounted,
      rank: rank,
      drop: drop,
      interest: interest,
      family: hints.family.(dir),
      potential: potential >= 2 or strength == 4,
      interaction: interaction(dir),
      items: ids
    }
  end

  def pool(ctx, directions, family) do
    sockets = triggers(ctx)
    rules = criteria(ctx.draft)

    # For a hybrid with a specified weapon, prefer an interaction
    # actually using it over two unrestricted spells that can hold it.
    types = Style.types(ctx.draft.weapon)

    weapon_skills =
      for {id, skill} <- Style.index(ctx),
          ctx.draft.style == "hybrid" and Enum.any?(skill.types, &(&1 in types)),
          into: MapSet.new(),
          do: id

    mount =
      for {id, skill} <- Style.index(ctx), "Attack" in skill.tags, into: %{} do
        use =
          cond do
            Style.mounted?(skill.tags) -> :mounted
            Enum.any?(skill.types, &(&1 in ~w(Spear Bow))) -> :dismount
            true -> :unavailable
          end

        {id, use}
      end

    # A required unique is fitted to every direction. If it is missing,
    # even a skill that does not use its effect still depends on the drop.
    missing_required =
      Enum.any?(ctx.draft.availability.required, fn
        "unique:" <> _ = key -> not is_map_key(ctx.owned, key)
        _ -> false
      end)

    hints = %{
      family: family,
      missing_required: missing_required,
      sockets: sockets,
      rules: rules,
      detonation: rewards_detonation?(ctx),
      spells: spell_preferences(ctx),
      weapon_skills: weapon_skills,
      mount: mount
    }

    entries = Enum.with_index(directions, &entry(ctx, &1, &2, hints))

    groups =
      entries
      |> Enum.sort_by(& &1.rank)
      |> Enum.group_by(& &1.family)
      |> Enum.map(fn {_, options} -> spread(options, &version/1) end)
      |> Enum.sort_by(&hd(&1).rank)
      |> spread(&hd(&1).interaction)
      |> diversify()

    # A fallback can change the skills, goals and required items. Price
    # the actual direction even when it wasn't a separate proposal.
    by_direction = Map.new(entries, &{&1.direction, &1})

    lookup = fn dir ->
      base = Yap.Explore.CharacterPlan.Composition.base(dir)
      Map.get_lazy(by_direction, base, fn -> entry(ctx, base, map_size(by_direction), hints) end)
    end

    {groups, lookup}
  end

  # When two comparable directions use the same event, change the
  # partner or item if possible. Keep every other option for later.
  defp diversify(groups) do
    {groups, _} =
      Enum.map_reduce(groups, MapSet.new(), fn [first | _] = group, used ->
        candidate =
          Enum.find(group, first, fn entry ->
            entry.interest == first.interest and entry.potential == first.potential and
              evidence(entry.direction) >= evidence(first.direction) and partner(entry) not in used
          end)

        {[candidate | List.delete(group, candidate)], MapSet.put(used, partner(candidate))}
      end)

    groups
  end

  defp partner(%{direction: %{pair: pair}, family: family}) do
    if pair.source == family, do: pair.payoff, else: pair.source
  end

  defp partner(%{items: [_ | _] = ids}), do: ids
  defp partner(entry), do: entry.family

  # Prefer a new interaction to another recipient of the same event.
  # Within a family, compare different enabling items before minor
  # adjustments to links or the tree.
  defp spread(entries, identity) do
    entries
    |> Enum.group_by(identity)
    |> Enum.flat_map(fn {key, members} ->
      Enum.with_index(members, fn member, i ->
        entry = if is_list(member), do: hd(member), else: member
        {{entry.interest, not entry.potential, min(i, 1), entry.rank, i, key}, member}
      end)
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  def families, do: @families

  defp version(entry), do: {entry.items, approach(entry)}

  # Keep a useful SSF preview even when it needs a drop, but compare
  # other approaches before a second missing item for the same payoff.
  def distinct_drops(entries) do
    {first, later, _} =
      Enum.reduce(entries, {[], [], MapSet.new()}, fn entry, {first, later, seen} ->
        key = entry.drop && {entry.family, approach(entry)}

        cond do
          not entry.drop -> {[entry | first], later, seen}
          MapSet.member?(seen, key) -> {first, [entry | later], seen}
          true -> {[entry | first], later, MapSet.put(seen, key)}
        end
      end)

    Enum.reverse(first, Enum.reverse(later))
  end

  # A passive, an item and an unrestricted pair each change what the
  # character has to invest. Compare those before variations in riding.
  defp approach(%{direction: %{armament: arm, mechanic: mechanic}} = entry) do
    access =
      case entry do
        %{choice: %{companion_damage: %{access: access}}} -> access
        _ -> arm.permission && elem(arm.permission, 0)
      end

    {:companion_weapon, mechanic, access}
  end

  defp approach(%{direction: dir} = entry) do
    # A sequence can supply a mechanic in more than one way. Keep a
    # different payoff (or a change of equipment in version/1) ahead
    # of a second delivery method for the same effect.
    interaction =
      case dir do
        # A weapon grant changes the allowed damage and frees a socket.
        # Both costs disappear when a field is treated as a cosmetic variant.
        %{copy: copy} -> {interaction(dir), elem(copy.source, 0)}
        %{glory: _} -> interaction(dir)
        %{pair: pair} -> pair.event
        %{discovery: discovery} -> discovery.effect
        _ -> dir.mechanic || dir[:sequence]
      end

    {is_map_key(dir, :swap), interaction, entry.riding}
  end

  defp transfer(%{armament: arm} = dir, %{average: n} = gain) do
    {-n, dir.mechanic != :three, -Map.get(gain, :benefit, 0), match?({:passive, _}, arm.permission)}
  end

  defp transfer(_, _), do: {0, true, 0, true}

  def assess(entry, choice) do
    reasons = Enum.count(choice.branches, & &1.verified)
    full = choice.draft.ascendancy_points == choice.budget.ascendancy
    unsupported = length(choice.branches) - reasons
    coverage = {not full, reasons == 0, unsupported, -reasons}
    # Spending all eight points on a single useful notable and travel
    # points is a weak fit. Respect shorter budgets and explicit goals.
    minimum = min(2, div(choice.draft.ascendancy_points, 2))
    material = full and reasons >= minimum and reasons > unsupported
    interest = {entry.interest, not material}
    benefit = transfer(choice.direction, Map.get(choice, :companion_damage))

    rank =
      {choice.optional, interest, -evidence(choice.direction), coverage, not is_nil(choice.swap), {benefit, entry.rank}}

    %{
      entry
      | direction: choice.direction,
        rank: rank,
        interest: interest,
        potential: material,
        interaction: interaction(choice.direction)
    }
    |> Map.put(:choice, choice)
  end

  # A passive detour that improves the weighted stats must still support
  # the interactions for which the player chose this direction.
  def preserves?(best, choice) do
    compatible?(best, choice) and Fight.preserves?(best.encounter, choice.encounter)
  end

  def compatible?(best, choice) do
    choice.budget.ascendancy >= best.budget.ascendancy and
      Enum.all?(best.branches, fn prior ->
        not prior.verified or Enum.any?(choice.branches, &(&1.key == prior.key and &1.verified))
      end)
  end

  # An unpinned route can pick the same Ascendancy benefit on its own.
  # Keep the higher-ranked explanation only when both the fitted build
  # and the actions it actually performed are identical.
  defp fitted_version(%{direction: %{glory: cycle}, choice: choice}) do
    plan = Map.drop(choice.plan, ~w(id name notes))
    {Map.delete(cycle, :pin), plan, choice.equipment, choice.encounter.fight}
  end

  defp fitted_version(entry), do: entry.direction

  # With comparable player priorities, show different ways to use the
  # same skill before another item or passive variant. A live grenade
  # and an already formed cloud are different even with the same sockets.
  def retain(options) do
    options
    |> Enum.sort_by(& &1.rank)
    |> Enum.uniq_by(&fitted_version/1)
    |> spread(&version/1)
    |> Enum.group_by(&approach/1)
    |> Enum.flat_map(fn {_single, entries} ->
      Enum.with_index(entries, fn entry, i ->
        {{entry.choice.optional, entry.interest, min(i, 1), i, entry.rank}, entry}
      end)
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
    |> compare_fights()
    |> comparisons()
  end

  # An explicit comparison keeps every result, even a fifth version.
  # A later tree improvement may also change the order within a family.
  def replay_order([_, _ | _] = choices, lookup) do
    choices
    |> Enum.map(&assess(lookup.(&1.direction), &1))
    |> compare_fights()
    |> Enum.map(& &1.choice)
  end

  def replay_order(choices, _), do: choices

  # A stronger replay may take another version's slot only when both
  # satisfy the same player preferences, access and Ascendancy checks.
  # Keep the existing order between unrelated or unmeasured mechanics.
  defp compare_fights(entries) do
    indexed =
      for entry <- entries do
        case Fight.quality(entry.choice.encounter) do
          {key, reliability, performance} ->
            {optional, interest, evidence, coverage, swap, _} = entry.rank

            group =
              {entry.family, optional, interest, evidence, coverage, swap, entry.riding, entry.choice.goal.weights, key}

            {group, {reliability, performance}, entry}

          nil ->
            {nil, nil, entry}
        end
      end

    ordered =
      indexed
      |> Enum.group_by(&elem(&1, 0))
      |> Map.new(fn {key, peers} -> {key, Enum.sort_by(peers, &elem(&1, 1), :desc)} end)

    {sorted, _} =
      Enum.map_reduce(indexed, ordered, fn {key, _, slot}, remaining ->
        [{_, _, next} | rest] = remaining[key]
        # Rank belongs to the slot. Keep it even if the displaced
        # candidate is later removed by the four-version limit.
        {%{next | rank: slot.rank}, Map.put(remaining, key, rest)}
      end)

    sorted
  end

  # In SSF one useful drop can still change a playable build. Keep its
  # best alternative beside the available choices without displacing the
  # non-drop baseline or a matching weapon split.
  defp comparisons([%{choice: %{optional: false}} | _] = entries) do
    {leading, rest} = Enum.split(entries, @versions)
    drop = Enum.find(rest, & &1.choice.optional)

    if drop && drop.interest < hd(leading).interest && not Enum.any?(leading, & &1.choice.optional) do
      List.replace_at(leading, -1, drop)
    else
      leading
    end
  end

  defp comparisons(entries), do: Enum.take(entries, @versions)

  def best(fits, limit) do
    groups =
      fits
      |> Map.values()
      |> Enum.sort_by(&hd(&1).rank)
      |> spread(&hd(&1).interaction)
      |> Enum.sort_by(&hd(&1).choice.optional)
      |> Enum.take(limit)

    Enum.map(groups, &hd(&1).choice) ++ Enum.flat_map(groups, &Enum.map(tl(&1), fn member -> member.choice end))
  end
end
