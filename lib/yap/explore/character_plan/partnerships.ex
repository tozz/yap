defmodule Yap.Explore.CharacterPlan.Partnerships do
  @moduledoc """
  Connect an action to a skill that uses its effect, then choose the
  priorities of the damaging parts. Roles are read from this revision.
  Gear, supports, passives and the actual encounter can invalidate a pair.
  """
  alias Yap.Calculations.Interactions
  alias Yap.Calculations.Mechanics.{Index, Pairings}
  alias Yap.Explore.CharacterPlan.{EquipmentPlans, Granted, Style}

  @needs %{
    "SkillGemToxicDomain" =>
      {:toxic_bloom, "Toxic Domain needs a separate projectile attack on this set to trigger Toxic Pustule."},
    "SkillGemRagingSpirits" => {:raging_spirits, "Summoning Raging Spirits needs a usable Fire Spell."},
    "SkillGemFortifyingCry" => {:shield_wave, "Fortifying Cry needs a damaging Shield Attack to trigger Shield Wave."},
    "SkillGemMagneticSalvo" => {:lingering_arrow, "Magnetic Salvo needs a source of lingering arrows or bolts."},
    "SkillGemSkeletalCleric" => {:reviving_skeleton, "Skeletal Cleric needs another Skeleton to heal or revive."},
    "SkillGemRaiseZombie" =>
      {:sacrificed_skeleton, "Raise Zombie needs a corpse or Power Charge. Try Sacrifice with a reviving Skeleton."},
    "SkillGemSacrifice" =>
      {:sacrificed_skeleton, "Sacrifice needs a reviving Undead minion and a skill that consumes a corpse."}
  }

  def dependent?(key), do: is_map_key(@needs, key)

  # Extra steps satisfy another requested action. They do not change
  # which sockets describe the original chain or discovery.
  def core_skills(dir), do: dir.skills -- Map.get(dir, :partners, [])

  def anchors(%{draft: %{skills: [_ | _], mechanic: nil, synergy: nil} = d} = ctx) do
    pool = Style.index(ctx)

    if Enum.all?(d.skills, &utility?(pool, &1)), do: %{ctx | draft: %{d | skills: []}}, else: ctx
  end

  def anchors(ctx), do: ctx

  def utility?(pool, key) do
    case pool[key] do
      %{style: nil, reason: reason, actions: actions} when reason in [:setup, :utility] ->
        actions.gives == %{} and actions.uses == %{} and not actions.banner and not is_map_key(@needs, key)

      _ ->
        false
    end
  end

  # A manually requested action can be a secondary skill on a different
  # direction. Reject an absent partner before routing, then require a
  # usable one with the final links and active weapon set.
  def possible(%{draft: %{skills: keys}} = ctx, directions, openers \\ []) do
    pool = Style.index(ctx)

    if Enum.any?(keys, &(dependent?(&1) or pool[&1][:reason] in [:snap, :corpse])) do
      # A complete one-set interaction can still strand a required skill
      # on the other weapon. Resolve dependencies for splits independently.
      if Pairings.same_hands?(pool, keys) do
        complete(ctx, directions, openers)
      else
        {split, single} = Enum.split_with(directions, &Map.has_key?(&1, :swap))
        complete(ctx, single, openers) ++ complete(ctx, split, [])
      end
    else
      directions ++ openers
    end
  end

  defp complete(_, [], []), do: []

  defp complete(ctx, directions, openers) do
    primary = fit_steps(ctx, directions, openers)

    with [_ | _] <- openers,
         %MapSet{} = spells <- Granted.spell_openers(ctx.draft, Style.index(ctx)),
         matches = fn dir -> Enum.any?(dir.skills ++ ctx.draft.skills, &MapSet.member?(spells, &1)) end,
         false <- Enum.any?(primary, matches),
         [_ | _] = leads <- Enum.filter(openers, matches),
         [_ | _] = extra <- fit_steps(ctx, leads, []) do
      # Already linked actions that cannot activate this required grant
      # must not consume the survey before any eligible spell is tried.
      extra
    else
      _ -> primary
    end
  end

  defp fit_steps(%{draft: %{skills: keys}} = ctx, directions, openers) do
    case Enum.filter(directions ++ openers, &(preflight(ctx, &1.skills ++ keys) == :ok)) do
      [] -> supply(ctx, directions, openers)
      fitted -> fitted
    end
  end

  # A single pair may cover only one requested mechanic. Join just the
  # missing steps, keeping the player's other rows in every proposal.
  # Each join must satisfy a previously unresolved requirement.
  defp supply(ctx, directions, openers) do
    pool = Style.index(ctx)

    available =
      for pair <- Pairings.join(pool),
          Enum.all?(Pairings.steps(pair), &((pool[&1].minimum || 101) <= ctx.draft.level)),
          Pairings.same_hands?(pool, pair),
          do: pair

    # When a partner can already lead the chosen style, try that whole
    # interaction before introducing an unrelated attack or spell. Keep
    # every source for each required effect. A separate opener can still
    # be necessary, for example when the player chose melee.
    completed =
      case extend(ctx, pool, available, directions) do
        [] -> extend(ctx, pool, available, openers)
        fits -> fits
      end

    if completed == [] do
      Enum.take(directions ++ openers, 1)
    else
      completed
    end
  end

  defp extend(ctx, pool, available, directions) do
    for dir <- directions,
        keys = Enum.uniq(dir.skills ++ ctx.draft.skills),
        possible = providers(pool, available, dir, keys),
        extra <- partners(pool, possible, keys),
        extended = add_partners(ctx, dir, extra),
        Style.matches?(ctx, extended) and Style.possible?(ctx, extended),
        uniq: true,
        do: extended
  end

  # Prune only conflicting main weapons. A shield or other off-hand
  # skill can share a weapon set, and a swap can change the main weapon.
  defp providers(_, available, %{swap: _}, _), do: available

  defp providers(pool, available, _, keys) do
    Enum.filter(available, fn pair ->
      main = Enum.filter(keys ++ Pairings.steps(pair), &requires_main?(pool[&1]))
      Pairings.same_hands?(pool, main)
    end)
  end

  defp requires_main?(%{types: [_ | _] = types}) do
    Enum.all?(types, fn type ->
      type not in ~w(Sceptre Wand) and Yap.Gear.Equipment.slot(Yap.Gear.Equipment.family(type)) == "weapon"
    end)
  end

  defp requires_main?(_), do: false

  def add_partners(_, dir, []), do: dir

  def add_partners(ctx, dir, extra) do
    names = Enum.map_join(extra, " + ", &ctx.gems[&1]["name"])
    partners = Map.get(dir, :partners, []) ++ extra
    extended = Map.merge(dir, %{skills: dir.skills ++ extra, partners: partners, title: dir.title <> " · " <> names})

    # Dropping an optional provider (such as Pin on an elemental weapon)
    # cannot drop the actions that make the player's other skills work.
    case dir do
      %{fallback: other} -> %{extended | fallback: add_partners(ctx, other, extra)}
      _ -> extended
    end
  end

  defp partners(pool, available, skills) do
    present = Pairings.join(Map.take(pool, skills))

    case unsatisfied(Map.take(@needs, skills), present) do
      nil ->
        [[]]

      {key, {event, _}} ->
        for pair <- available,
            pair.event == event,
            ids = Pairings.steps(pair),
            key in ids,
            extra = ids -- skills,
            extra != [],
            length(skills) + length(extra) <= 9,
            tail <- partners(pool, available, skills ++ extra),
            uniq: true,
            do: extra ++ tail
    end
  end

  def preflight(%{draft: %{style: nil}}, _), do: :ok

  def preflight(ctx, skills) do
    needed = Map.take(@needs, skills)
    pool = Map.take(Style.index(ctx), skills)

    with :ok <- opener(pool, List.first(skills)) do
      case map_size(needed) > 0 && missing(needed, Pairings.join(pool)) do
        message when is_binary(message) -> {:error, {:blocked, message}}
        _ -> :ok
      end
    end
  end

  # A manually added conditional skill can remain as a secondary option,
  # with its prerequisite shown in the guide. It can't open on its own.
  defp opener(%{"SkillGemEviscerate" => %{reason: :charges}}, "SkillGemEviscerate") do
    {:error, {:blocked, "Gain a Frenzy Charge before using Eviscerate."}}
  end

  defp opener(pool, _) do
    reasons = Enum.map(pool, fn {_, skill} -> skill.reason end)

    cond do
      :lead in reasons ->
        :ok

      :glory in reasons and Map.has_key?(pool, "SkillGemSandblast") ->
        {:error, {:blocked, "Sandblast needs another attack to build Glory."}}

      :glory in reasons and Map.has_key?(pool, "SkillGemShockAndAwe") ->
        {:error, {:blocked, "Shock and Awe needs another skill that can Shock."}}

      :charges in reasons and Map.has_key?(pool, "SkillGemEviscerate") ->
        {:error, {:blocked, "Gain a Frenzy Charge before using Eviscerate."}}

      :snap in reasons ->
        {:error, {:blocked, "Snap needs a Frostbolt or an enemy with an elemental ailment."}}

      :corpse in reasons ->
        {:error, {:blocked, "This skill needs a corpse. Try Sacrifice and a reviving Skeleton."}}

      :cursed in reasons and not Enum.any?(pool, fn {_, skill} -> "AppliesCurse" in skill.tags end) ->
        {:error, {:blocked, "Hexblast needs a curse. Add a curse such as Despair."}}

      :warp in reasons ->
        {:error, {:blocked, "Lightning Warp needs Ball Lightning or another skill that makes the enemy Cullable."}}

      :devour in reasons ->
        {:error, {:blocked, "Add a skill that creates a corpse or makes the enemy Cullable."}}

      :fuel in reasons ->
        {:error, {:blocked, "Incinerate needs fuel. Add another skill that spends Mana first."}}

      :detonate in reasons ->
        {:error, {:blocked, "Add a damage skill to detonate the seed."}}

      :ailment in reasons ->
        {:error, {:blocked, "Add a skill that can apply Freeze, Ignite or Shock first."}}

      true ->
        :ok
    end
  end

  def dependencies(combat, keys, direction) do
    needed = Map.take(@needs, keys)

    if map_size(needed) == 0 do
      []
    else
      checks = Interactions.Pairings.opportunities(combat)
      pairs = Enum.map(checks, &elem(&1, 0))

      case missing(needed, pairs) do
        nil ->
          for {p, lines} <- checks,
              p != direction[:pair],
              Enum.any?(Pairings.steps(p), &is_map_key(needed, &1)),
              do: {:note, Enum.join(lines, " ")}

        message ->
          [{:blocked, message}]
      end
    end
  end

  defp missing(needed, pairs) do
    case unsatisfied(needed, pairs) do
      nil -> nil
      {_, {_, message}} -> message
    end
  end

  defp unsatisfied(needed, pairs) do
    Enum.find(Enum.sort(needed), fn {key, {event, _}} ->
      not Enum.any?(pairs, &(&1.event == event and key in Pairings.steps(&1)))
    end)
  end

  def suggestions(%{draft: %{ascendancy: branch, mechanic: nil, synergy: nil, grant: nil} = d} = ctx, weights)
      when is_binary(branch) do
    pool = Style.index(ctx)

    for pair <- Pairings.join(pool),
        pair.event != :war_banner or d.style in [nil, "summons", "hybrid"] or "SkillGemWarBanner" in d.skills,
        ids = Pairings.steps(pair),
        d.skills == [] or Enum.any?(ids, &(&1 in d.skills)),
        Enum.all?(ids, &((pool[&1].minimum || 101) <= d.level)),
        direction <- options(ctx, pool, pair, weights),
        Style.matches?(ctx, direction) and Style.possible?(ctx, direction),
        do: direction
  end

  def suggestions(_, _), do: []

  # Extra sockets can fit both weapons. Place them with the action they
  # depend on before choosing gear or proposing a split tree.
  def place(ctx, %{swap: _, pair: pair} = dir) do
    pool = Style.index(ctx)
    extra = Enum.uniq(dir.skills ++ ctx.draft.skills) -- [pair.source, pair.payoff]

    if Enum.any?(extra, &dependent?/1) do
      fixed = %{pair.source => "1", pair.payoff => socket_set(dir, pair.payoff, pool)}

      assignments =
        Enum.reduce(extra, [fixed], fn key, options ->
          sets = placements(pool, pair, key)
          Stream.flat_map(options, fn option -> Enum.map(sets, &Map.put(option, key, &1)) end)
        end)

      choice =
        Enum.find(assignments, fn option ->
          Enum.all?(~w(1 2), fn set ->
            active = for {id, slot} <- option, slot in ["all", set], do: id
            preflight(ctx, active) == :ok
          end)
        end)

      if choice, do: Map.put(dir, :placements, Map.take(choice, extra)), else: dir
    else
      dir
    end
  end

  def place(_, dir), do: dir

  # A reservation such as Sacrifice can require the same partners on
  # both sets. Prefer a single set when it satisfies all requirements.
  defp placements(pool, pair, key) do
    if "ReserveInAllSets" in (pool[key][:tags] || []) do
      ["all"]
    else
      hands = [{"1", pair.source}, {"2", pair.payoff}]

      compatible = for {set, lead} <- hands, compatible?(pool[lead], pool[key]), do: set

      case compatible do
        ["1", "2"] -> ["1", "2", "all"]
        sets -> sets
      end
    end
  end

  # Apply only unavoidable restrictions at this stage. Optional gear,
  # links and final passives are checked again on each active set.
  def permitted(%{pair: pair}, effects) do
    cond do
      pair[:projectile] != nil and Map.get(effects, :only_fire, 0) > 0 ->
        {:error, :source}

      pair.event == :toxic_bloom and
          (Map.get(effects, :only_fire, 0) > 0 or Map.get(effects, :no_damage_over_time, 0) > 0) ->
        {:error, {:blocked, "Poison damage is blocked on this set."}}

      pair.event in [:gas_cloud, :cold_infusion, :fire_infusion, :lightning_infusion] and
          Map.get(effects, :no_elemental_damage, 0) > 0 ->
        {:error, :source}

      true ->
        :ok
    end
  end

  def permitted(_, _), do: :ok

  # A shared socket is usable on both sets. Give its equipment proposal
  # a concrete host for fitting, specialisation and verification.
  def weapon_set(%{swap: _, pair: %{payoff: id}}, id), do: "2"
  def weapon_set(dir, id), do: if(dir[:placements][id] == "2", do: "2", else: "1")

  # A Fire Infusion from Living Bomb needs an uninfused hit first.
  # Keep the consuming spell available to hit the seed before switching.
  def socket_set(%{swap: _, pair: %{event: :fire_infusion, payoff: id}}, id, _), do: "all"
  def socket_set(%{placements: sets}, id, _) when is_map_key(sets, id), do: sets[id]

  def socket_set(%{swap: _, pair: pair} = dir, id, pool) do
    cond do
      id in [pair.source, pair.payoff] -> weapon_set(dir, id)
      compatible?(pool[pair.source], pool[id]) -> "1"
      true -> "2"
    end
  end

  def socket_set(_, _, _), do: "1"

  defp compatible?(%{types: first}, %{types: extra}) do
    first == [] or extra == [] or Enum.any?(extra, &(&1 in first))
  end

  defp compatible?(_, _), do: false

  defp options(ctx, pool, pair, weights) do
    direction = direction(ctx, pool, pair, weights)
    one = if Pairings.same_hands?(pool, pair), do: [direction], else: []

    if Pairings.swappable?(pair) do
      priorities = fn key -> weights.(key, ctx.gems[key]["tags"]) end
      setup = priorities.(pair.source)
      payoff = priorities.(pair.payoff)
      split = roles(pair.event, setup, payoff)

      trial =
        direction
        |> Map.put(:swap, split)
        |> Map.update!(:title, &(&1 <> " · Weapon swap"))

      one ++ budget(ctx, trial)
    else
      one
    end
  end

  defp budget(%{draft: %{campaign: points}}, trial) when points > 0, do: [trial]

  # With no campaign points the only way to fund a split is an actual
  # conversion on the chosen Ascendancy. Require it on the finished tree.
  defp budget(%{draft: d, tree: tree}, trial) do
    for {key, points} <- Enum.sort(tree.choices["conversions"]),
        points > 0 and d.ascendancy_points > 0 and tree.nodes[key]["ascendancyId"] == d.ascendancy,
        do: Map.put(trial, :enabler, key)
  end

  # Price what each action itself does. In particular, area and Fire
  # for the cloud belong to the setup, never to the detonator's tree.
  defp roles(:gas_cloud, _, payoff) do
    %{
      "1" => %{fire_damage: 10, area_of_effect: 8, skill_duration: 6, attack_damage: 6},
      "2" => Map.merge(payoff, %{attack_speed: 10, projectile_damage: 8, projectile_speed: 6})
    }
  end

  defp roles(:grenade, setup, payoff) do
    %{
      "1" => Map.merge(setup, %{area_of_effect: 10, attack_damage: 7}),
      "2" => Map.merge(payoff, %{attack_speed: 10, projectile_speed: 8})
    }
  end

  defp roles(_, setup, payoff),
    do: %{"1" => Map.merge(setup, %{cast_speed: 9, area_of_effect: 7}), "2" => Map.put(payoff, :spell_damage, 10)}

  # When the player has already named an interaction, preserve its
  # participants. A spare projectile isn't a request to add a second
  # setup to a complete sequence. A missing producer can still be found.
  def requested(%{draft: %{skills: [_, _ | _] = keys}} = ctx, initial, pairs) do
    requested = Enum.filter(initial, &Map.has_key?(&1, :sequence))
    count = fn dir -> Enum.count(dir.skills, &(&1 in keys)) end
    most = Enum.max(Enum.map(requested ++ pairs, count), fn -> 0 end)
    # A perfect match on one weapon can strand a required skill on
    # another. Keep split candidates that can accommodate both weapons.
    split = not Pairings.same_hands?(Style.index(ctx), keys)
    Enum.filter(pairs, &(count.(&1) == most or (split and is_map_key(&1, :swap))))
  end

  def requested(_, _, pairs), do: pairs

  defp direction(ctx, pool, pair, weights) do
    %{source: first, payoff: second, event: event} = pair
    source = ctx.gems[first]
    payoff = ctx.gems[second]
    props = Map.merge(pool[first].actions.gives[event], pool[second].actions.uses[event])
    props = if pair[:projectile], do: Map.put(props, :projectile, ctx.gems[pair.projectile]["name"]), else: props
    {summary, lines} = Interactions.Pairings.describe(event, props, source["name"], payoff["name"])
    priorities = fn key -> weights.(key, ctx.gems[key]["tags"]) end
    modifiers = goals(event, priorities.(first), priorities.(second))

    {order, modifiers} =
      cond do
        pair[:banner] -> {Pairings.steps(pair), modifiers}
        pair[:sacrifice] -> {[second, first, pair.sacrifice], modifiers}
        event == :reviving_skeleton -> {[first, second], modifiers}
        pair[:projectile] -> {[pair.projectile, first, second], blend(priorities.(pair.projectile), modifiers)}
        event == :raging_spirits and ctx.draft.style == "caster" -> {[second, first], modifiers}
        event in [:gas_cloud, :grenade, :raging_spirits] -> {[first, second], modifiers}
        true -> {[second, first], modifiers}
      end

    title = Enum.map_join(Pairings.steps(pair), if(pair[:banner], do: " · ", else: " → "), &ctx.gems[&1]["name"])
    events = Map.take(pool[first].actions.gives, Map.keys(pool[second].actions.uses))

    %{
      title: if(map_size(events) > 1, do: title <> " · " <> summary, else: title),
      branch: ctx.draft.ascendancy,
      pair: pair,
      mechanic: nil,
      item: nil,
      skills: order,
      links: [],
      weights: modifiers,
      play: summary,
      switch: lines |> Enum.reject(&is_nil/1) |> Enum.join(" ")
    }
  end

  defp goals(:gas_cloud, _, _),
    do: %{fire_damage: 10, area_of_effect: 7, attack_damage: 7, attack_speed: 4, life_percent: 4}

  defp goals(:grenade, setup, payoff), do: blend(setup, payoff)

  defp goals(:war_banner, setup, payoff),
    do: Map.merge(blend(payoff, setup), %{reservation: 7, attack_speed: 6})

  defp goals(:toxic_bloom, _, payoff), do: Map.merge(payoff, %{poison: 10, attack_speed: 7, evasion_percent: 4})
  defp goals(:raging_spirits, setup, payoff), do: blend(setup, payoff)

  defp goals(:sacrificed_skeleton, _, %{spell_damage: _} = payoff),
    do: Map.merge(payoff, %{area_of_effect: 8, reservation: 7})

  defp goals(:frostbolt_blast, _, _),
    do: %{cold_damage: 10, spell_damage: 9, area_of_effect: 7, cast_speed: 6, life_percent: 5}

  defp goals(event, _, _) when event in [:sacrificed_skeleton, :reviving_skeleton],
    do: %{minion_damage: 10, reservation: 8, life_percent: 5}

  defp goals(:shield_wave, _, payoff), do: Map.merge(payoff, %{armour_percent: 8, physical_damage: 9})
  defp goals(_, setup, payoff), do: blend(payoff, setup)

  defp blend(primary, secondary) do
    secondary
    |> Map.new(fn {k, n} -> {k, div(n + 1, 2)} end)
    |> Map.merge(primary)
  end

  # The socket preferences must serve the action on that row. A
  # detonator's damage supports never scale the explosion it sets off.
  def links(ctx, direction) do
    pair = direction[:copy][:receiver] || direction[:pair]

    excluded =
      case pair[:event] do
        :gas_cloud ->
          ["Planned Fuse", "Persistent Ground", "Deadly Poison", "Escalating Poison", "Bursting Plague", "Corrosion"]

        :grenade ->
          ["Planned Fuse"]

        event when event in [:raging_spirits, :war_banner, :reviving_skeleton, :sacrificed_skeleton] ->
          ["Minion Pact", "Brutus' Brain"]

        event when event in [:cold_infusion, :fire_infusion, :lightning_infusion] ->
          ["Infusion Inhibitor"]

        _ ->
          []
      end

    poison = get_in(direction, [:equipment_plan, :targets]) || []
    poison? = Enum.any?(poison, &(&1.role == :elemental_poison)) and pair[:event] != :gas_cloud
    preferred = if poison?, do: poison_links(ctx), else: []

    [
      additional: additional_links(ctx, pair),
      prefer: preferred,
      host: get_in(direction, [:equipment_plan, :host]),
      exclude: excluded
    ]
  end

  # In packs, hits alone may fall short of the placement cost. Try a
  # reviewed kill provider on the Banner itself and recheck the timing.
  defp additional_links(%{index: index, draft: %{scenario: :packs}}, %{banner: id}) do
    supports = for %{source: {:support, key}} <- Index.recommendations(index, :glory_on_kill), do: key
    %{id => supports}
  end

  defp additional_links(_, _), do: %{}

  defp poison_links(%{index: index, effects: effects}) do
    events =
      if effects[:lethal] == 1 do
        [:stronger_poison]
      else
        [:stronger_poison, :ordinary_poison_stacks]
      end

    for event <- events, %{source: {:support, key}} <- Index.recommendations(index, event), do: key
  end

  defp poison_links(_), do: []

  def verify(%{pair: pair} = dir, %{results: results}) do
    case Enum.find(results, &match?(%{facts: %{pair: ^pair, opportunity: true}}, &1)) do
      %{lines: lines} ->
        notes = if dir[:copy], do: [dir.switch], else: []
        {:ok, Enum.join(lines ++ notes ++ EquipmentPlans.notes(dir), " ")}

      nil ->
        {:error, :source}
    end
  end

  def verify(%{pair: _}, _), do: {:error, :source}
  def verify(dir, _), do: {:ok, dir.switch}
end
