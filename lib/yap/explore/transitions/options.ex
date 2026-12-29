defmodule Yap.Explore.Transitions.Options do
  @moduledoc """
  Identify the destination's defining effect from its pinned data. Try its
  provider together with a small spread of owned weapons and enablers.
  Missing unique previews never acquire rolled stats or a real instance.
  """
  alias Yap.Calculations.{Chains, Equipment, Requirements}
  alias Yap.Calculations.Chains.Orbit
  alias Yap.Calculations.Mechanics.Sources
  alias Yap.Calculations.Synergies.{Evidence, Links}
  alias Yap.Explore.{Availability, SkillConditions, Upgrades}
  alias Yap.Explore.WeaponSets.Supply

  @providers 6
  @helpers 12

  def essential(state) do
    for {slot, %{"item" => item, "importance" => "essential"}} <- Enum.sort(state["gear"] || %{}), do: {slot, item}
  end

  def intent(ctx, set, same) do
    combat = ctx.combat[set]
    sources = Sources.load(ctx.tree, combat.input)
    gloves = sources.items[:plaguefinger][:key]
    effigy = sources.items[:effigy][:key]
    fostering = sources.items[:fostering][:key]
    bow = Supply.bow(ctx)
    slots = Equipment.slots(set)
    requirements = Enum.sort(ctx.ws.availability.required)

    targets = for slot <- slots, key = ctx.state["gear"][slot]["item"], do: {slot, key}

    essential = essential(ctx.state)

    present = for slot <- slots, item = combat.input.equipment.items[slot], do: item.id
    pinned = requirements ++ for({slot, id} <- essential, slot in slots, do: id)
    needed = Enum.find(pinned, &(&1 not in present))
    skills = Enum.map(Enum.find(ctx.sets, &(&1.id == set)).skills, & &1.key)
    companions = length(combat.cost.companions)
    two = companions == 2 and is_nil(Yap.Calculations.Mechanics.companion_limit(combat.report))
    suggest = same and is_nil(needed)
    third = suggest and companions == 2 and not two and effigy not in ctx.ws.availability.excluded

    {focus, provider} =
      cond do
        bow && bow in pinned ->
          {:vortex, bow}

        effigy && (effigy in pinned or companions >= 3 or third) ->
          {:companions, effigy}

        two and not is_nil(fostering) ->
          {:two, fostering}

        Chains.identify(combat.input) ->
          {:decay, nil}

        "SkillGemViperStrike" in skills ->
          {:viper, gloves}

        bow && bow not in ctx.ws.availability.excluded && "Bow" in weapon_types(combat, nil) &&
            (bow in present or
               (suggest and combat.input.ascendancy == "Ranger1" and
                  MapSet.member?(Availability.owned(ctx.ws.items), bow))) ->
          {:vortex, bow}

        true ->
          {:plan, nil}
      end

    provider = if provider in pinned, do: provider, else: needed || provider
    exact = Enum.find_value(targets, fn {slot, key} -> if key == provider, do: slot end)
    desired = not is_nil(provider) and provider in pinned
    excluded = provider in ctx.ws.availability.excluded
    provider = if excluded and not desired, do: nil, else: provider

    optional =
      not desired and provider not in present and
        ((focus == :companions and third) or focus == :vortex)

    %{
      focus: focus,
      provider: provider,
      exact: exact,
      desired: desired,
      optional: optional,
      excluded: excluded,
      set: set,
      targets: targets,
      essential: essential,
      bow: bow,
      orbit: Orbit.consumer() in skills,
      weapons: weapon_types(combat, ctx.picker.items[ctx.state["gear"]["main" <> set]["item"]][:class])
    }
  end

  defp weapon_types(combat, planned) do
    available = for {_, row} <- combat.skills, type <- row.main["active_skill"]["weapon_restrictions"] || [], do: type
    grants = Enum.flat_map(SkillConditions.weapon_grants(combat.input), & &1.weapons)
    Enum.uniq(List.wrap(planned) ++ available ++ grants)
  end

  def list(ctx, intent) do
    {providers, cut} = providers(ctx, intent)

    placed = %{
      ws: ctx.ws,
      set: intent.set,
      tree: ctx.tree,
      equipment: :owned,
      inputs: %{intent.set => ctx.combat[intent.set].input}
    }

    with {:ok, placements, _} <- Upgrades.placements(placed) do
      aids = reverse_moves(ctx, providers) ++ helpers(placements, ctx, intent, providers)
      helpers = Enum.take(aids, @helpers)

      groups =
        for primary <- [nil | providers],
            helper <- [nil | helpers],
            primary || helper,
            is_nil(primary) or is_nil(helper) or primary.slot != helper.slot,
            swaps = Enum.reject([primary, helper], &is_nil/1),
            Upgrades.distinct?(vacate(ctx, swaps), swaps),
            do: swaps

      # Two stat items can unlock a weapon that's already equipped.
      # Check each unordered pair once, within the same helper limit.
      pairs =
        for {left, index} <- Enum.with_index(helpers, 1),
            right <- Enum.drop(helpers, index),
            left.slot != right.slot and left.instance != right.instance,
            Upgrades.distinct?(vacate(ctx, [left, right]), [left, right]),
            do: [left, right]

      {:ok, groups ++ pairs, cut or length(aids) > length(helpers)}
    end
  end

  defp providers(_, %{provider: nil}), do: {[], false}
  defp providers(_, %{excluded: true}), do: {[], false}

  defp providers(ctx, %{provider: id, set: set, exact: exact} = intent) do
    ws = ctx.ws
    slots = Equipment.slots(set)
    worn = Map.take(ws.slots, slots)

    with %{slots: options} <- Equipment.catalogue_item(ctx.picker, id),
         {:ok, item} <- Equipment.describe(ctx.gear, id),
         true <- not item.unique or item.reviewed do
      own = copies(ws, id)
      copies = if own == [] and item.unique, do: [nil], else: own

      candidates =
        for key <- copies,
            slot <- slots,
            slot in options and exact in [nil, slot],
            allowed?(ctx, intent, slot, item.type, id),
            is_nil(key) or worn[slot] != key,
            from <- [Enum.find_value(worn, fn {place, instance} -> if instance == key, do: place end)],
            is_nil(from) or not is_nil(exact),
            do: %{item: id, instance: key, slot: slot, from: from}

      {Enum.take(candidates, @providers), length(candidates) > @providers}
    else
      _ -> {[], false}
    end
  end

  # Reserve room for the best roll of each kind. Six high Strength
  # copies must not crowd out the only one with enough Dexterity.
  defp copies(ws, id) do
    {available, later} =
      for({key, raw} <- ws.items, raw["item"] == id, do: key)
      |> Enum.sort()
      |> Enum.split_with(&((ws.items[&1]["required_level"] || 0) <= ws.level))

    leaders =
      for stat <- ~w(damage dex int str spirit life),
          available != [],
          key = Enum.max_by(available, &roll(ws.items[&1], stat)),
          roll(ws.items[key], stat) > 0,
          do: key

    Enum.uniq(leaders ++ available) ++ later
  end

  defp roll(raw, "damage"), do: total_power(raw["damage"] || %{})

  defp roll(%{"rolls" => rolls}, stat) do
    all = if stat in ~w(str dex int), do: Map.get(rolls, "all", 0), else: 0
    Map.get(rolls, stat, 0) + all
  end

  # Opening poison cannot price giving up a shield or another working
  # off hand. Only a deliberate destination requirement can do that.
  defp allowed?(ctx, %{focus: :viper} = intent, "off" <> set = slot, "Dagger", id) do
    case ctx.combat[set].input.equipment.items[slot] do
      nil -> true
      %{type: "Dagger"} -> true
      current -> current.id in ctx.ws.availability.excluded or {slot, id} in intent.essential
    end
  end

  defp allowed?(_, _, _, _, _), do: true

  # A single moved copy must leave its original hand even in the
  # isolated comparison, before its partner fills the vacated slot.
  def vacate(ctx, swaps) do
    drop = for %{from: slot} <- swaps, not is_nil(slot), do: slot
    update_in(ctx.ws.slots, &Map.drop(&1, drop))
  end

  # When a target moves between occupied slots, check the displaced
  # copy in the vacated slot as well as trying the target by itself.
  defp reverse_moves(ctx, providers) do
    for %{from: slot, slot: from, item: target} <- providers,
        is_binary(slot),
        instance = ctx.ws.slots[from],
        id = ctx.ws.items[instance]["item"],
        id != target and id not in ctx.ws.availability.excluded,
        item = Equipment.catalogue_item(ctx.picker, id),
        slot in item.slots,
        do: %{item: id, instance: instance, slot: slot, from: from}
  end

  defp helpers(placements, ctx, intent, providers) do
    # Nominate across attributes and damage types before truncating.
    # A weaker physical hit can be the best elemental dagger.
    weapons =
      case intent.focus do
        :viper -> ["Dagger"]
        :decay -> ["Dagger" | intent.weapons]
        _ -> intent.weapons
      end

    pool =
      for swap <- placements,
          swap.item != intent.provider,
          allowed?(ctx, intent, swap.slot, swap.resolved.type, swap.item),
          Upgrades.distinct?(ctx, [swap]),
          do: swap

    main = "main" <> intent.set
    hands = if intent.focus == :viper, do: [main, "off" <> intent.set], else: [main]
    attacks = for swap <- pool, swap.slot in hands and swap.resolved.type in weapons, do: swap
    partners = partners(ctx.combat[intent.set], providers, attacks, pool)
    blocked = ctx.combat[intent.set].report.blocked
    repairs = Enum.filter(pool, &Map.has_key?(blocked, &1.slot))

    target =
      for swap <- pool, {swap.slot, swap.item} in intent.targets or swap.item in ctx.ws.availability.required, do: swap

    leaders =
      for stat <- [:int, :dex, :str, :spirit],
          slot <- [:shared, :hand],
          choices = Enum.filter(pool, &(kind(&1.slot) == slot and bonus(&1.resolved, stat) > 0)),
          choices != [],
          do: Enum.max_by(choices, &bonus(&1.resolved, stat))

    damage =
      for type <- ~w(physical fire cold lightning chaos),
          slot <- hands,
          choices = Enum.filter(attacks, &(&1.slot == slot and &1.resolved.damage[type] != nil)),
          choices != [],
          do: Enum.max_by(choices, &power(&1.resolved.damage[type]))

    ordered = Enum.sort_by(attacks, &total_power(&1.resolved.damage), :desc)

    alternatives =
      for swap <- pool,
          Enum.any?([:int, :dex, :str, :spirit], &(bonus(swap.resolved, &1) > 0)) or
            Enum.any?(swap.resolved.flags, &(&1 in [:two_companions, :distinct_companions])),
          do: swap

    (Enum.take(target, 1) ++
       partners ++
       Enum.uniq_by(repairs, & &1.slot) ++
       damage ++
       Enum.take(ordered, 1) ++
       leaders ++
       ordered ++ target ++ alternatives ++ repairs)
    |> Enum.uniq_by(&{&1.slot, &1.instance})
    |> Enum.map(&Map.drop(&1, [:resolved]))
  end

  # A shield with no recorded bonuses may be the only way to replace
  # a quiver when the main weapon changes. Check one of each legal kind.
  defp partners(combat, providers, attacks, pool) do
    set = combat.input.weapon_set
    main = "main" <> set
    off = "off" <> set
    items = combat.input.equipment.items

    required =
      for swap <- providers,
          swap.slot == main,
          {:ok, item} <- [Equipment.describe(combat.input.gear, swap.item)],
          do: item

    attacks = for swap <- attacks, swap.slot == main, do: swap.resolved
    mains = Enum.uniq_by(List.wrap(items[main]) ++ required ++ attacks, & &1.type)

    conflicts =
      for item <- mains,
          Requirements.hand_conflict(Map.put(items, main, item), set, combat.totals),
          do: item

    parry = SkillConditions.parry?(Links.active(combat.rows, set)) and not Evidence.grants_parry?(combat.items[off])

    alternatives =
      for alternative <- pool,
          alternative.slot == off,
          (parry and Evidence.grants_parry?(alternative.resolved)) or
            Enum.any?(conflicts, fn weapon ->
              is_nil(Requirements.hand_conflict(%{main => weapon, off => alternative.resolved}, set, combat.totals))
            end),
          do: alternative

    Enum.uniq_by(alternatives, &{&1.resolved.type, Evidence.grants_parry?(&1.resolved)})
  end

  defp kind("main" <> _), do: :hand
  defp kind("off" <> _), do: :hand
  defp kind(_), do: :shared

  defp bonus(item, :spirit), do: Map.get(item.values, :spirit, 0)
  defp bonus(item, stat), do: Map.get(item.values, stat, 0) + Map.get(item.values, :all, 0)
  defp total_power(damage), do: Enum.sum_by(Map.values(damage), &power/1)
  defp power(range), do: range["min"] + range["max"]
end
