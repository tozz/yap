defmodule Yap.Explore.Upgrades do
  @moduledoc """
  Shortlist equipment for Improve. Enumerate individual placements first,
  including ones which are worse in isolation. Leave the final comparison
  to the same character evaluation as a passive exchange.
  """
  alias Yap.Calculations
  alias Yap.Calculations.{Equipment, Requirements}
  alias Yap.Gear.Picker

  @all_pairs 48
  @owned_replans 4
  @new_replans 2

  def placements(%{equipment: :passives}), do: {:ok, [], %{}}

  def placements(ctx) do
    ws = ctx.ws
    slots = Equipment.slots(ctx.set)
    worn = Map.take(ws.slots, slots) |> Map.values()

    owned =
      for {id, item} <- Enum.sort(ws.items),
          id not in worn,
          item["item"] not in ws.availability.excluded,
          do: {id, item}

    with {:ok, picker} <- Picker.fetch(ws.plan["version"], ws.revision) do
      entries =
        for {instance, raw} <- owned ++ hypothetical(ctx),
            item = Equipment.catalogue_item(picker, raw["item"]),
            slot <- slots,
            slot in item.slots,
            do: placement(ctx, slot, instance, raw)

      choices = for {:ok, option} <- entries, do: option
      skipped = Enum.frequencies(for {:skip, reason} <- entries, do: reason)
      {:ok, choices, skipped}
    else
      _ -> {:error, :invalid}
    end
  end

  # Only reviewed sources from this exact patch may enter the one-new-item
  # comparison. Never give a hypothetical item rolled or local values.
  defp hypothetical(%{equipment: :upgrades} = ctx) do
    owned = MapSet.new(ctx.ws.items, fn {_, raw} -> raw["item"] end)

    for {_, source} <- Enum.sort(ctx.catalogue.items),
        not MapSet.member?(owned, source.key),
        source.key not in ctx.ws.availability.excluded,
        do: {nil, %{"item" => source.key, "rolls" => %{}}}
  end

  defp hypothetical(_), do: []

  defp placement(ctx, slot, instance, raw) do
    input = ctx.inputs[ctx.set]
    current = input.equipment.items[slot]
    loadout = %{level: ctx.ws.level, items: %{slot => raw}}

    with {:ok, equipped} <- Equipment.resolve(input.gear, ctx.tree.version, ctx.set, loadout) do
      item = equipped.items[slot]

      cond do
        current == item ->
          {:skip, :identical}

        match?(%{mechanic: :vortex}, ctx[:combat]) and slot == "main" <> ctx.set and item.id == current.id ->
          # The granted skill rank is rolled separately on each bow.
          {:skip, :vortex_rank}

        unreviewed?(item) or unreviewed?(current) or not Requirements.verifiable?(item) ->
          {:skip, :unverified}

        item.requirements.level > ctx.ws.level ->
          {:skip, :level}

        true ->
          {:ok, %{instance: instance, item: item.id, slot: slot, resolved: item}}
      end
    else
      _ -> {:skip, :unverified}
    end
  end

  defp unreviewed?(%{unique: true, reviewed: false}), do: true
  defp unreviewed?(_), do: false

  def descriptions(_, []), do: []

  def descriptions(ctx, swaps) do
    ws = ctx.ws
    {:ok, picker} = Picker.fetch(ws.plan["version"], ws.revision)

    for swap <- swaps do
      old = ws.items[ws.slots[swap.slot]]
      item = picker.items[swap.item].summary
      replaced = if old, do: %{item: picker.items[old["item"]].summary, entry: old}
      entry = ws.items[swap.instance]

      swap
      |> Map.drop([:resolved])
      |> Map.merge(%{summary: item, entry: entry, replaced: replaced})
    end
  end

  def equip(inputs, swaps) do
    Map.new(inputs, fn {set, input} ->
      slots = Equipment.slots(set)

      equipped =
        for swap <- swaps, swap.slot in slots, reduce: input.equipment do
          acc ->
            instances = Map.put(acc[:instances] || %{}, swap.slot, swap[:instance] || :hypothetical)
            acc |> put_in([:items, swap.slot], swap.resolved) |> Map.put(:instances, instances)
        end

      {set, Calculations.with_grants(%{input | equipment: equipped})}
    end)
  end

  def new_item?(candidate), do: Enum.any?(candidate.swaps, &is_nil(&1.instance))

  def distinct?(ctx, swaps) do
    slots = for swap <- swaps, into: ctx.ws.slots, do: {swap.slot, swap.instance || :hypothetical}
    Equipment.distinct?(slots)
  end

  # A worn item can move to the other hand only when a replacement
  # vacates its old slot. Never evaluate that move as a single swap.
  defp hand_moves(ctx) do
    main = "main" <> ctx.set
    off = "off" <> ctx.set

    for {from, to} <- [{main, off}, {off, main}],
        instance = ctx.ws.slots[from],
        ctx.ws.items[instance]["item"] not in ctx.ws.availability.excluded,
        {:ok, move} <- [placement(ctx, to, instance, ctx.ws.items[instance])],
        do: move
  end

  def pairs(%{equipment: :passives}, _), do: {[], false}

  def pairs(ctx, singles) do
    # Opting into a new unique must never narrow the owned search. The
    # reviewed catalogue is small and a pair can use at most one new item.
    {new, owned} = Enum.split_with(singles, &new_item?/1)

    choices =
      if length(owned) <= @all_pairs do
        owned
      else
        owned
        |> Enum.group_by(fn %{swaps: [swap]} -> swap.slot end)
        |> Enum.sort()
        |> Enum.flat_map(fn {_, group} -> representatives(ctx, group) end)
      end

    # Even with no spares the two equipped items can sometimes work
    # together by reversing hands.
    swaps = Enum.map(choices ++ new, &hd(&1.swaps)) ++ hand_moves(ctx)

    pairs =
      for {left, i} <- Enum.with_index(swaps, 1),
          right <- Enum.drop(swaps, i),
          left.slot != right.slot and left.instance != right.instance,
          distinct?(ctx, [left, right]),
          do: [left, right]

    {pairs, length(choices) < length(owned)}
  end

  # Keep a bounded spread per slot. A fire dagger can lose on its own
  # and win with Plaguefinger. A life roll can keep a damage swap legal.
  defp representatives(ctx, group) do
    by_value = Enum.sort_by(group, &rank/1)
    leaders = Enum.take(by_value, 2)
    power = Enum.take(Enum.sort_by(by_value, &potential(ctx.key, &1), :desc), 2)
    life = if ctx.minimum, do: [Enum.max_by(by_value, &potential(:life, &1))], else: []
    helpers = for attr <- [:str, :dex, :int], do: Enum.max_by(by_value, &attribute(&1, attr))
    providers = by_value |> Enum.filter(&mechanic?/1) |> Enum.uniq_by(&hd(&1.swaps).item)

    required =
      by_value
      |> Enum.filter(&(hd(&1.swaps).item in ctx.ws.availability.required))
      |> Enum.uniq_by(&hd(&1.swaps).item)

    Enum.uniq(leaders ++ power ++ damage_leaders(ctx.key, by_value) ++ life ++ helpers ++ providers ++ required)
  end

  # Keep a wearable dagger per damage type in addition to raw power.
  # An elemental hit can have zero poison until paired with Plaguefinger.
  defp damage_leaders(key, group) when key in [:viper_opening, :viper_limit, :combat] do
    for %{swaps: [%{resolved: %{type: weapon, damage: ranges}}]} = candidate <- group,
        weapon == "Dagger" or (key == :combat and weapon == "Bow"),
        not match?({:blocked, {:equipment, _}}, candidate.status),
        {type, %{"min" => low, "max" => high}} <- ranges,
        low + high > 0 do
      {type, low + high, candidate}
    end
    |> Enum.sort_by(&elem(&1, 1), :desc)
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 2))
  end

  defp damage_leaders(_, _), do: []

  defp mechanic?(candidate), do: Enum.any?(candidate.swaps, &(&1.resolved.flags != []))

  defp attribute(candidate, attr) do
    Enum.sum_by(candidate.swaps, fn swap ->
      values = swap.resolved.values
      Map.get(values, attr, 0) + Map.get(values, :all, 0)
    end)
  end

  # A nomination only. Actual conversions, prerequisites and gains are
  # always measured on the full loadout before an option can be offered.
  defp potential(key, candidate) when key in [:viper_opening, :viper_limit, :combat] do
    for %{resolved: %{type: weapon, damage: damage}} <- candidate.swaps,
        weapon == "Dagger" or (key == :combat and weapon == "Bow"),
        {_, range} <- damage,
        reduce: 0 do
      sum -> sum + range["min"] + range["max"]
    end
  end

  defp potential(key, candidate) do
    flat = Enum.sum_by(candidate.swaps, &Map.get(&1.resolved.values, key, 0))
    if key == :life, do: flat + 2 * attribute(candidate, :str), else: flat
  end

  defp rank(candidate) do
    {candidate.status != :gain, -(candidate.value || 0), length(candidate.swaps), candidate.tradeoffs,
     identity(candidate)}
  end

  def identity(candidate), do: Enum.map(candidate.swaps, &{&1.slot, &1.item, &1.instance})

  def replans(_, %{limit: 0}), do: []

  def replans(candidates, ctx) do
    {new, owned} = Enum.split_with(candidates, &new_item?/1)
    nominate(owned, ctx.key, @owned_replans) ++ nominate(new, ctx.key, @new_replans)
  end

  defp nominate([], _, _), do: []

  defp nominate(entries, key, limit) do
    candidates = entries |> Enum.filter(& &1.replannable?) |> Enum.sort_by(&rank/1)
    blocked = Enum.filter(candidates, &match?({:blocked, _}, &1.status))
    strongest = Enum.max_by(blocked, &potential(key, &1), fn -> nil end)
    synergy = Enum.find(candidates, &(length(&1.swaps) == 2 and mechanic?(&1)))
    single = Enum.find(candidates, &(length(&1.swaps) == 1))

    [List.first(candidates), strongest, synergy, single | candidates]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(&identity/1)
    |> Enum.take(limit)
    |> Enum.map(& &1.swaps)
  end

  # Pass the pinned context once per batch of inexpensive swaps. A full
  # replan gets its own worker timeout, still with at most two running.
  def batches(entries, fun, mode \\ :swaps)
  def batches([], _, _), do: {:ok, []}

  def batches(entries, fun, mode) do
    size = if mode == :replan, do: 1, else: Integer.ceil_div(length(entries), 2)
    chunks = Enum.chunk_every(entries, size)
    results = Calculations.compare(chunks, fn batch -> Enum.map(batch, fun) end)

    if Enum.all?(results, &match?({:ok, _}, &1)) do
      {:ok, Enum.flat_map(results, &elem(&1, 1))}
    else
      {:error, :interrupted}
    end
  end
end
