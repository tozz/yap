defmodule Yap.Explore.CharacterPlan.Discovery do
  @moduledoc """
  Find optional directions that use an interaction with this Ascendancy.
  The effect index supplies the participants. Only interactions we can
  check again on a fitted character have a presentation here.

  The search, refinement and save paths all recheck the same equipment,
  allocated providers, sockets and encounter. Nothing is auto-equipped.
  """
  alias Yap.Calculations.Mechanics.{Index, Uses}
  alias Yap.Calculations.{Objective, Profiles, Progression, SkillRole}
  alias Yap.Gems.Scaling
  alias Yap.Explore.CharacterPlan.{Granted, Partnerships}

  def query(%{draft: d} = ctx) do
    index = Map.get_lazy(ctx, :index, fn -> Index.load(ctx) end)
    excluded = Enum.map(d.availability.excluded, &{:unique, &1})
    required = Enum.map(d.availability.required, &{:unique, &1})
    pins = for {key, _} <- d.pins, kind <- [:passive, :ascendancy], do: {kind, key}
    {index, [scenario: d.scenario, excluded: excluded, blocked: Index.prevented(index, required ++ pins)]}
  end

  def suggestions(
        %{draft: %{ascendancy: asc, ascendancy_points: n, synergy: nil, mechanic: nil, grant: nil} = d} =
          ctx
      )
      when is_binary(asc) and n >= 2 do
    focus = Granted.focus(ctx)

    # In a play-style search, a selected Squire attack or pinned grant
    # still allows interactions using that same grant. A grant-only
    # lookup returns the requested provider on its own.
    if focus && is_nil(d.style) do
      []
    else
      {index, opts} = query(ctx)

      index
      |> Index.chains(opts)
      |> Enum.concat(conditional_paths(index, opts))
      |> Enum.flat_map(&with_branch(index, &1, opts))
      |> Enum.flat_map(&direction(ctx, index, &1, opts))
      |> Enum.filter(&(d.skills == [] or Enum.any?(&1.skills, fn key -> key in d.skills end)))
      |> Enum.filter(&(is_nil(focus) or focus.key in &1.discovery.pins))
      |> Enum.sort_by(&rank(ctx, &1))
      |> Enum.uniq_by(&{&1.discovery.effect, &1.discovery.sources, &1.skills, &1.links})
    end
  end

  def suggestions(_), do: []

  # A chance to leave a patch is an independent proposal. Make the
  # assumption only for this receiver, never in the reliable event graph.
  defp conditional_paths(index, opts) do
    for path <- Index.paths(index, :conditional_jagged_ground, opts),
        [receiver] <- Index.paths(index, :ground_eruption, Keyword.put(opts, :available, [:jagged_ground])),
        :jagged_ground in receiver.consumes,
        do: path ++ [receiver]
  end

  # A branch can improve an already functional chain. Keep such a bonus
  # distinct from the events required to start it. A chance to trigger
  # cannot substitute for a reliable provider on the equipped skill.
  defp with_branch(index, path, opts) do
    cond do
      Enum.any?(path, &match?(%{source: {:ascendancy, _}}, &1)) ->
        [path]

      is_nil(Uses.direction(path)) ->
        []

      true ->
        for %{source: {:ascendancy, _}, requires: [_ | _]} = bonus <- Index.extensions(index, path, opts),
            :recommend in bonus.capabilities,
            do: List.insert_at(path, -2, bonus)
    end
  end

  # A point of overlap between effects is a reason to compare them,
  # never a DPS estimate. Prefer an actual condition-independent provider
  # and compatible damage tags when several sockets fit the same role.
  defp rank(ctx, dir) do
    d = ctx.draft
    required = Enum.count(dir.discovery.items, &(&1 in d.availability.required))
    tags = Enum.flat_map(dir.skills, &ctx.gems[&1]["tags"])

    shared = for key <- dir.links, tag <- ctx.gems[key]["tags"], tag in tags, do: tag

    optional =
      if dir.discovery.effect in [:ground_eruption, :conditional_eruption], do: length(dir.discovery.items), else: 0

    {-required, optional, -length(shared), -length(dir.discovery.sources), dir.discovery.sources}
  end

  defp direction(ctx, index, path, opts) do
    case Uses.direction(path) do
      :ground_eruption -> ground(ctx, index, path, opts)
      :self_cast_curse -> curse(ctx, index, path, opts)
      :extra_knives -> attack(ctx, index, path, opts)
      role when role in [:linked_fire, :illusion] -> granted(ctx, index, path, List.last(path), opts)
      nil -> []
    end
  end

  defp produces?(steps, event), do: Enum.any?(steps, &(event in &1.produces))

  defp ground(ctx, index, path, opts) do
    # Compare an optional weapon separately. A second Aftershock is
    # not a reason to discard the original weapon, or count two hits.
    # A hit makes Heavy Stun worth testing. Recheck the attack on the
    # finished character before showing a trigger as available.
    more = extensions(ctx, index, path, Keyword.put(opts, :available, [:heavy_stun]))

    extras =
      for %{source: {:unique, _}} = item <- more,
          Enum.any?(item.produces, &(&1 in [:additional_slam_aftershock, :anchor_drop])),
          do: item

    wave =
      more
      |> Enum.filter(&(:additional_aftershock_chance in &1.produces))
      |> Enum.max_by(& &1.modifies.chance, fn -> nil end)

    required = Enum.filter(extras, &(elem(&1.source, 1) in ctx.draft.availability.required))
    options = if required == [], do: [nil | extras], else: required

    for %{source: {:skill, _}, owner: :player} = host <- path,
        :aftershock in host.produces,
        link <- path,
        :aftershock in link.requires,
        chance <- [:conditional_jagged_ground in link.produces],
        chance or :jagged_ground in link.produces,
        not chance or ctx.draft.availability.mode == :trade or is_map_key(ctx.owned, elem(link.source, 1)) or
          elem(link.source, 1) in ctx.draft.availability.required,
        %{source: {:ascendancy, _}} = bonus <- path,
        :aftershock_chance in bonus.produces,
        %{source: {:skill, _}, owner: :totem} = receiver <- [List.last(path)],
        item <- options do
      # The gloves replace a terrain link. A weapon can still improve
      # the player's slam independently of how the patch is created.
      {support, gloves} = if chance, do: {wave, link}, else: {link, nil}
      parts = Enum.reject([host, support, receiver, gloves, item], &is_nil/1)
      title = Enum.map_join(parts, " · ", & &1.name)
      anchor = item != nil and :anchor_drop in item.produces

      notes = [
        "Place #{receiver.name} near the target. Channel #{host.name} for at least one stage and release in the totem’s reach.",
        if chance do
          extra = if wave, do: " Use #{wave.name} for another chance at an Aftershock.", else: ""

          "#{link.name} gives each Slam Aftershock a 10–20% chance to create Jagged Ground. The totem needs a successful roll before it can erupt." <>
            extra
        else
          "Link #{link.name} to #{host.name}. Its Aftershocks leave Jagged Ground. The totem must slam the patch before it expires."
        end,
        "#{bonus.name} can add an Aftershock to your own slam.",
        cond do
          anchor ->
            "#{item.name} can trigger Anchor Drop on a Heavy Stun against a rare or unique. Check the delayed hit separately."

          item == nil ->
            nil

          true ->
            "#{item.name} adds one Aftershock to your own slam. Compare this low-level mace with your weapon before switching. More hits and higher damage are not guaranteed."
        end
      ]

      weights = %{melee_damage: 8, area_of_effect: 6, totem_damage: 6, life_percent: 6, armour_percent: 4}
      event = if chance, do: :conditional_eruption, else: :ground_eruption
      extras = if chance, do: [wave, item], else: [item]
      socketed(ctx, event, host, path ++ Enum.reject(extras, &is_nil/1), title, weights, notes)
    end
  end

  defp extensions(ctx, index, path, opts) do
    index
    |> Index.extensions(path, opts)
    |> Enum.filter(&(:recommend in &1.capabilities))
    |> Enum.filter(fn
      %{source: {:unique, key}} ->
        entry = ctx.picker.items[key]

        entry != nil and
          (ctx.draft.availability.mode == :trade or is_map_key(ctx.owned, key) or key in ctx.draft.availability.required)

      %{source: {type, key}} when type in [:skill, :support] ->
        (Progression.required(ctx.gems[key]) || 1) <= ctx.draft.level

      _ ->
        false
    end)
  end

  # Derive trigger sockets from an actual self-cast row. A kill trigger
  # cannot supply the first kill, even in a pack.
  defp curse(ctx, index, path, opts) do
    extra = extensions(ctx, index, path, opts)
    instant = Enum.find(extra, &(:instant_curse in &1.produces))

    # A discretionary item may fail level, placement or attribute checks.
    # Preserve the same trigger with a support before giving up the cast.
    case instant do
      %{source: {:unique, key}} ->
        primary = curses(ctx, path, extra, instant)

        if key in ctx.draft.availability.required do
          primary
        else
          Enum.zip_with(primary, curses(ctx, path, extra, nil), &Map.put(&1, :fallback, &2))
        end

      nil ->
        curses(ctx, path, extra, nil)
    end
  end

  defp curses(ctx, path, extra, instant) do
    supports =
      for %{source: {:support, _}} = f <- extra,
          :kill not in f.conditions,
          :self_cast_curse in f.requires,
          is_nil(instant) or :faster_curse not in f.produces,
          do: f

    for %{source: {:skill, _}} = host <- path,
        :self_cast_curse in host.produces,
        (Progression.required(ctx.gems[elem(host.source, 1)]) || 1) <= ctx.draft.level,
        produces?(supports, :witchtoad) or produces?(supports, :doom_blast) do
      facts = path ++ supports ++ List.wrap(instant)
      triggers = Enum.reject(supports, &(:faster_curse in &1.produces))
      title = Enum.map_join([host | triggers], " · ", & &1.name)

      notes = [
        "Cast #{host.name} yourself. Sanguimancy also charges Life. Check the cost before repeating.",
        if(instant, do: "#{instant.name} removes the activation delay."),
        if(produces?(supports, :witchtoad),
          do: "Find the lineage support before switching. A Witchtoad has to land its leap."
        ),
        if(produces?(supports, :doom_blast),
          do: "Doom Blast needs the curse to end. Casting again does not guarantee a removal."
        )
      ]

      weights = %{chaos_damage: 10, spell_damage: 8, area_of_effect: 4, life_percent: 6}
      socketed(ctx, :self_cast_curse, host, facts, title, weights, notes)
    end
  end

  # Look for other providers of the same inputs. A second way to enter
  # Stealth lets the attack spend Darkness while Eclipse is still charging.
  defp attack(ctx, index, path, opts) do
    %{source: {:skill, key}} = main = List.last(path)
    physical = Enum.any?(ctx.gems[key]["parts"], &(~w(Attack Physical Hit) -- &1["types"] == []))
    available = if physical, do: [:physical_hit, :critical_hit], else: []
    more = extensions(ctx, index, path, Keyword.put(opts, :available, available))
    providers = Enum.filter(more, &match?(%{source: {:skill, _}}, &1))
    # Match each support to the row that can activate it. A buff that
    # counts attacks as ambushes does not itself grant Stealth.
    bindings =
      for %{source: {:skill, id}} = host <- path ++ providers, into: %{} do
        inputs = if id == key, do: available, else: []

        sockets =
          for %{source: {:support, _}} = f <- extensions(ctx, index, [host], Keyword.put(opts, :available, inputs)),
              do: f

        {id, sockets}
      end

    primary = ambush(ctx, main, path, providers, bindings)

    # Pin needs physical damage. Eclipse and the additional knives do
    # not. Try both hands and any gains on the fitted tree first, then
    # keep the ambush if the player's required equipment cannot Pin.
    sockets = Map.fetch!(bindings, key)

    case Enum.reject(sockets, &(:pin_buildup in &1.produces)) do
      ^sockets ->
        [primary]

      remaining ->
        alternate = ambush(ctx, main, path, providers, Map.put(bindings, key, remaining))
        # A required weapon may only deal elemental damage. Keep the
        # attack priorities and let the player's explicit weights win.
        alternate = update_in(alternate.weights, &Map.delete(&1, :physical_damage))
        [Map.put(primary, :fallback, alternate)]
    end
  end

  defp ambush(ctx, %{source: {:skill, key}} = main, path, providers, bindings) do
    supports = bindings |> Enum.sort() |> Enum.flat_map(&elem(&1, 1))
    facts = path ++ providers ++ supports
    title = Enum.map_join(Enum.filter(Enum.reverse(path), &match?(%{source: {:skill, _}}, &1)), " · ", & &1.name)
    weights = %{physical_damage: 10, attack_damage: 8, critical_damage: 7, evasion_percent: 5, life_percent: 4}

    notes = [
      "Start with ordinary attacks. Spend Darkness on ambushes while building Glory. Check the time to Eclipse before relying on it.",
      if(Enum.any?(providers, &(:critical_hit in &1.requires)),
        do: "Reserve Spirit and keep landing critical hits for the extra Darkness."
      ),
      if(produces?(supports, :pin_buildup),
        do: "Physical hits build Pin instead of Stun. Extra knives are not guaranteed hits."
      )
    ]

    dir = socketed(ctx, :extra_knives, main, facts, title, weights, notes)
    links = Map.new(bindings, fn {id, sockets} -> {id, Enum.map(sockets, &elem(&1.source, 1))} end)
    %{dir | links: links[key], sockets: links}
  end

  defp socketed(ctx, event, main, facts, title, weights, [play | notes]) do
    skills = for %{source: {:skill, key}} <- [main | facts], uniq: true, do: key
    links = for %{source: {:support, key}} <- facts, do: key

    %{
      title: title,
      branch: ctx.draft.ascendancy,
      skills: skills,
      links: links,
      sockets: %{elem(main.source, 1) => links},
      play: play,
      switch: notes |> Enum.reject(&is_nil/1) |> Enum.join(" "),
      weights: weights,
      item: nil,
      mechanic: nil,
      discovery: proof(event, facts)
    }
  end

  defp granted(ctx, index, path, finish, opts) do
    # A passive transfer is useful only if we can reach it and the
    # encounter credits the intended recipient. Keep a fallback without it.
    extras =
      for %{source: {:passive, _}} = f <- Index.extensions(index, path, opts), :companion_strength in f.produces, do: f

    for %{source: {:ascendancy, key}} <- path,
        grant <- ctx.grants,
        grant.key == key and grant.branch == ctx.draft.ascendancy do
      base = Granted.direction(ctx, grant)

      {event, note} =
        if :linked_fire in finish.produces do
          {:linked_fire,
           "Keep Holyflame Link on the Squire. The link adds base Fire damage to its attacks, plus #{finish.modifies.player_life_percent}% of your maximum Life rounded down."}
        else
          {:illusion,
           "A hit while sprinting can trigger Shadow Illusion. Verify whether mitigated self-hits count before relying on explosions."}
        end

      base
      |> Map.merge(%{title: "#{base.title} · #{finish.name}", play: "#{base.play} #{note}"})
      |> Map.put(:discovery, proof(event, path))
      |> Map.put(:transfers, extras)
    end
  end

  def variants(%{discovery: _, fallback: other} = dir), do: [dir, other]
  def variants(%{transfers: [_ | _]} = dir), do: [dir, %{dir | transfers: []}]
  def variants(dir), do: [dir]

  defp proof(event, facts) do
    %{
      effect: event,
      sources: Enum.map(facts, & &1.source),
      items: for(%{source: {:unique, key}} <- facts, do: key),
      pins: for(%{source: {:ascendancy, key}} <- facts, do: key),
      conditions: Enum.flat_map(facts, & &1.requires),
      outputs: Enum.flat_map(facts, & &1.produces)
    }
  end

  def pin(goal, %{discovery: discovery}) do
    %{goal | pins: Enum.reduce(discovery.pins, goal.pins, &Map.put_new(&2, &1, true))}
  end

  def pin(goal, _), do: goal

  # Required grants and permissions come first. If an optional transfer
  # would crowd them out of the saved goals, try the variant without it.
  def transfer(goal, %{transfers: [_ | _] = extras}) do
    pins =
      Enum.reduce(extras, goal.pins, fn %{source: {:passive, key}}, pins ->
        Map.put_new(pins, key, true)
      end)

    if pins == goal.pins or map_size(pins) <= Objective.limits().pins do
      {:ok, %{goal | pins: pins}}
    else
      {:error, :limit}
    end
  end

  def transfer(goal, _), do: {:ok, goal}

  # Without player sockets a saved build resolves its granted skills
  # against the equipment export. A staggered sync is safe only when the
  # exact rows the discovery needs still agree on that revision.
  def check_grants(ctx, %{discovery: spec}, [], grants, squire) do
    sockets = ctx.draft.gem_revision
    equipment = ctx.gear["repoe_revision"]

    if sockets == equipment do
      :ok
    else
      skills = for "unique:" <> key <- spec.items, id <- Profiles.grants(ctx.gear["uniques"][key]), do: id
      attack = if squire, do: [ctx.gems[squire.attack]["id"]], else: []
      needed = Enum.uniq(attack ++ skills ++ Enum.map(grants, & &1.id))

      if map_size(Scaling.matching(equipment, sockets, needed)) == length(needed) do
        :ok
      else
        {:error, :skill_data}
      end
    end
  end

  def check_grants(_, _, _, _, _), do: :ok

  def items(%{discovery: discovery}), do: discovery.items
  def items(_), do: []

  def verify(%{direction: %{discovery: spec} = dir}, report, encounter, input) do
    results = (encounter && encounter.results) || []

    events =
      for %{key: key, facts: facts} <- results,
          is_map(facts) and facts[:status] != :unavailable,
          into: %{},
          do: {key, facts}

    flags = for {id, n} <- report.totals, is_number(n) and n > 0, do: id

    case check(spec, dir, events, flags, report, input) do
      {:error, :source} ->
        # Show a concrete problem with the fitted skill when we have one.
        keys =
          case spec.effect do
            :extra_knives -> [:eclipse, :blades]
            :self_cast_curse -> dir.skills
            :linked_fire -> [:squire, :holyflame]
            :illusion -> [:illusion, :swarm]
            :ground_eruption -> [:ground_eruption, :anchor_drop]
            :conditional_eruption -> [:conditional_eruption, :anchor_drop]
          end

        case Enum.find(results, &(&1.key in keys and &1.facts[:status] == :unavailable)) do
          %{summary: reason} -> {:error, {:blocked, reason}}
          nil -> {:error, :source}
        end

      result ->
        result
    end
  end

  def verify(_, _, _, _), do: :ok

  defp check(spec, dir, events, flags, report, input) do
    case spec.effect do
      ground when ground in [:ground_eruption, :conditional_eruption] ->
        with %{opportunity: true, host: host, totem: totem} = event <- events[ground],
             true <- Partnerships.core_skills(dir) == [host, totem],
             true <- Enum.all?(dir.links, &(&1 in event.links)),
             true <- event.provider in spec.sources,
             true <- :additional_slam_aftershock not in spec.outputs or event.additional_aftershocks == 1,
             true <- :anchor_drop not in spec.outputs or events[:anchor_drop][:weapon] in spec.items,
             true <- ground_items?(spec.items, event.provider, input),
             true <- Enum.all?(spec.pins, &is_map(input.passives[&1][:source])) do
          :ok
        else
          _ -> {:error, :source}
        end

      :self_cast_curse ->
        row = events[List.first(dir.skills)]

        cond do
          :only_fire in flags -> {:error, {:blocked, "Avatar of Fire prevents the triggered chaos damage."}}
          match?(%{burst: %{paid: 0}}, row) -> unpaid_curse(row.burst)
          not match?(%{burst: %{paid: n}} when is_integer(n) and n > 0, row) -> {:error, :source}
          :witchtoad in spec.outputs and row.toads == 0 -> {:error, :source}
          :doom_blast in spec.outputs and (row.trigger != :removal or row.events <= 0) -> {:error, :source}
          :instant_curse in spec.outputs and row.delay != 0 -> {:error, :source}
          true -> :ok
        end

      :extra_knives ->
        cond do
          :only_fire in flags and :pin_buildup in spec.outputs ->
            {:error, {:blocked, "Pin needs physical damage. Avatar of Fire prevents it."}}

          :no_immobilise in flags and :pin_buildup in spec.outputs ->
            {:error, {:blocked, "This character cannot Pin enemies."}}

          :no_critical_hits in flags and :critical_hit in spec.conditions ->
            {:error, {:blocked, "This source of Darkness requires critical hits."}}

          :pin_buildup in spec.outputs and not SkillRole.pin?(input, report.totals) ->
            {:error, {:blocked, "This attack needs physical damage to build Pin. Check the equipped daggers."}}

          match?(%{uses: 0}, events[:eclipse]) ->
            {:error, {:blocked, "Eclipse cannot reach 100 Glory within 30 seconds with this setup."}}

          match?(%{base: base, full: full} when full > base and base > 0, events[:blades]) and
              match?(%{first: tick, uses: n, uptime: t} when tick in 1..300 and n > 0 and t > 0, events[:eclipse]) ->
            :ok

          true ->
            {:error, :source}
        end

      :linked_fire ->
        with %{used: used, shared: shared} when used > 0 <- events[:squire],
             true <- dir.transfers == [] or shared > 0,
             %{recipient: "Squire", seconds: seconds, base: {low, _}} when seconds > 0 and low > 0 <-
               events[:holyflame] do
          :ok
        else
          _ ->
            {:error, :source}
        end

      :illusion ->
        with %{hits: n} when n > 0 <- events[:swarm],
             %{conditional: ^n} <- events[:illusion] do
          :ok
        else
          _ -> {:error, :source}
        end
    end
  end

  defp ground_items?(items, terrain, input) do
    Enum.all?(items, fn id ->
      slot = if terrain == {:unique, id}, do: "gloves", else: "main" <> input.weapon_set
      id == input.equipment.items[slot][:id]
    end)
  end

  defp unpaid_curse(%{cost: %{mana: m, life: l} = cost, after_burst: %{mana: mana, life: life}})
       when is_number(m) and is_number(l) and is_number(mana) and is_number(life) do
    needed = Yap.Calculations.Interactions.Resources.describe(cost)
    {:error, {:blocked, "The first curse costs #{needed}. The example starts with #{mana} Mana and #{life} Life."}}
  end

  defp unpaid_curse(_), do: {:error, :source}
end
