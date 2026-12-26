defmodule Yap.Calculations.Requirements do
  @moduledoc """
  Evaluate equipment in waves. An item's own bonuses cannot make it eligible.
  Two items that depend on each other remain unresolved until the character
  meets at least one of the requirements independently.
  """
  alias Yap.Calculations.Rules
  alias Yap.Gear.Equipment

  # Enough to reassess an immutable snapshot at another level without
  # retaining the full game catalogue or loading skill data again.
  @derive {Inspect, only: [:weapon_set]}
  defstruct [:weapon_set, :attributes, :equipment, :passives]

  def snapshot(input, passives) do
    %__MODULE__{
      weapon_set: input.weapon_set,
      attributes: input.attributes,
      equipment: input.equipment,
      passives: passives
    }
  end

  @oversized ["Two Hand Mace", "Two Hand Sword", "Two Hand Axe"]
  @martial @oversized ++ ["One Hand Mace", "One Hand Sword", "One Hand Axe", "Dagger", "Claw", "Flail", "Spear"]
  @paired @martial ++ ~w(Quiver Wand Sceptre)

  def equip(input, passives) do
    result = assess(input, passives)
    {result.totals, result.active, result.issues, result.provisional}
  end

  @doc "Retain the independent prerequisite check for evidence and attribute fitting."
  def assess(input, passives) do
    main = "main" <> input.weapon_set
    off = "off" <> input.weapon_set
    {totals, active, issues} = activate(input, passives)

    # Repeat with verified prerequisites only. A provisional ring can
    # unlock gloves for exploration, but cannot prove they are wearable.
    certain =
      for {slot, item} <- active,
          verifiable?(item),
          not Rules.transformed?(slot, passives),
          into: %{} do
        # A reviewed restriction can apply even when a unique's entered
        # rolls are unverified. Those rolls cannot prove another item fits.
        if item.unique and not item.reviewed do
          {slot, %{item | values: %{}}}
        else
          {slot, item}
        end
      end

    # Shields and foci can stand alone. Check their actual attribute
    # dependencies below even if the main weapon is provisional.
    certain =
      if is_map_key(active, main) and not is_map_key(certain, main) and
           paired?(certain[off]) do
        Map.delete(certain, off)
      else
        certain
      end

    {verified_totals, missing} = apply_items(certain, input.attributes, passives, input.equipment.level, main)
    verified = Map.drop(certain, Map.keys(missing))
    provisional = Map.keys(active) -- Map.keys(verified)

    %{
      totals: totals,
      active: active,
      issues: issues,
      provisional: provisional,
      verified_totals: verified_totals,
      dependencies: missing
    }
  end

  def activate(input, passives) do
    %{level: level, items: items} = input.equipment
    main = "main" <> input.weapon_set
    off = "off" <> input.weapon_set
    rejected = hand_conflict(items, input.weapon_set, passives)
    candidates = if rejected, do: Map.delete(items, off), else: items

    {totals, unmet} = apply_items(candidates, input.attributes, passives, level, main)
    issues = if rejected, do: Map.put(unmet, off, [rejected]), else: unmet
    {totals, Map.drop(items, Map.keys(issues)), issues}
  end

  # For branch estimates only, give the search an opportunity to reach
  # attribute requirements. Every candidate must still go through assess/2.
  def potential(input, passives) do
    %{items: items, level: level} = input.equipment
    eligible = Map.reject(items, fn {_, item} -> above_level?(item, level) end)

    if hand_conflict(eligible, input.weapon_set, passives) do
      Map.delete(eligible, "off" <> input.weapon_set)
    else
      eligible
    end
  end

  @doc "Check both hands together independently of attribute and level requirements."
  def hand_conflict(items, set, passives), do: pairing(items["main" <> set], items["off" <> set], passives)

  # A dependent off-hand item cannot become verified through a replan
  # if its main weapon has no reviewed requirements or effects.
  def verifiable_pair?(items, set, totals, level) do
    main = items["main" <> set]

    possible_pair?(items, set, totals, level) and
      (is_nil(main) or not paired?(items["off" <> set]) or verifiable?(main))
  end

  @doc "Whether the item itself can be verified independently of level and attribute investment."
  def verifiable?(item) do
    is_map_key(item.requirements, :str) and not is_nil(item.requirements.level) and
      not (item.unique and item.flags == [])
  end

  defp paired?(%{type: type}), do: type in @paired
  defp paired?(_), do: false

  defp possible_pair?(items, set, totals, level) do
    is_nil(hand_conflict(items, set, totals)) and
      not (paired?(items["off" <> set]) and above_level?(items["main" <> set], level))
  end

  defp pairing(_, nil, _), do: nil
  defp pairing(nil, %{type: "Quiver"}, _), do: "A quiver requires a bow."
  defp pairing(%{type: "Bow"}, %{type: "Quiver"}, _), do: nil
  defp pairing(_, %{type: "Quiver"}, _), do: "A quiver requires a bow."
  defp pairing(%{type: "Bow"}, %{type: "Wand"}, %{arcane_archery: 1}), do: nil
  defp pairing(_, %{type: "Wand"}, _), do: "An off-hand wand requires a bow and Arcane Archery."
  defp pairing(%{type: "Staff"}, %{type: "Focus"}, %{staff_focus: 1}), do: nil
  defp pairing(%{type: "Talisman"}, %{type: "Sceptre", unique: false}, %{lord_of_wilds: 1}), do: nil

  defp pairing(%{type: type}, _, _) when type in ~w(Bow Crossbow Staff Warstaff Talisman TrapTool),
    do: "The main weapon uses both hands."

  defp pairing(%{type: "Sceptre"}, %{type: "Sceptre"}, _), do: "Only one sceptre can be equipped."
  defp pairing(%{type: "Claw"}, %{type: "Claw"}, _), do: nil
  defp pairing(%{type: "Claw"}, _, _), do: "Only another claw can accompany a claw."
  defp pairing(_, %{type: "Claw"}, _), do: "A claw in the off hand requires a second claw."

  defp pairing(%{type: type}, %{type: other}, _) when type in ~w(Spear Flail Wand Sceptre) and other in @martial,
    do: "This main weapon cannot dual wield with a martial weapon."

  defp pairing(nil, %{type: type}, _) when type in @martial, do: "Equip a compatible main weapon first."

  defp pairing(main, off, totals) do
    cond do
      off.type in @martial and main.type in @martial and Equipment.family(main.type) != Equipment.family(off.type) ->
        "Dual wielding requires two weapons of the same type."

      match?(%{type: type} when type in @oversized, main) or off.type in @oversized ->
        if totals[:giants_blood] != 1, do: "Two-handed weapons need Giant’s Blood for this pairing."

      main && "twohand" in main.tags ->
        "The main weapon uses both hands."

      true ->
        nil
    end
  end

  defp apply_items(pending, base, totals, level, main) do
    attrs = Rules.attributes(base, totals)

    problems =
      for {slot, item} <- pending,
          reasons = missing(item, attrs, level, totals, main, pending),
          reasons != [],
          into: %{},
          do: {slot, reasons}

    case Map.drop(pending, Map.keys(problems)) do
      ready when map_size(ready) == 0 ->
        {totals, problems}

      ready ->
        updated = Enum.reduce(ready, totals, fn {_, item}, sums -> Rules.add(sums, Rules.item(item, totals)) end)
        apply_items(Map.take(pending, Map.keys(problems)), base, updated, level, main)
    end
  end

  # A branch can only help an item whose level is already reachable.
  # Keep numeric requirements alongside the ordinary player-facing
  # messages so the search never has to interpret their wording.
  def shortfalls(input, totals, blocked) do
    attrs = Rules.attributes(input.attributes, totals)
    %{items: items, level: level} = input.equipment
    off = "off" <> input.weapon_set
    possible = possible_pair?(items, input.weapon_set, totals, level)

    for slot <- Map.keys(blocked),
        slot != off or possible,
        item = items[slot],
        is_integer(item.requirements.level) and item.requirements.level <= level,
        gaps = deficiencies(item, attrs, totals),
        gaps != [],
        choice <- alternatives(gaps, totals),
        uniq: true do
      for {key, amount, _available} <- choice, reduce: %{} do
        needs ->
          flat = Rules.flat_shortfall(input.attributes, totals, key, amount)
          Map.update(needs, key, flat, &max(&1, flat))
      end
    end
  end

  # A main hand with incomplete requirements is provisional. Only a
  # known level gate can rule out its paired off hand at this level.
  defp above_level?(%{requirements: %{level: required}}, level) when is_integer(required), do: required > level
  defp above_level?(_, _), do: false

  defp alternatives(gaps, %{int_for_dex: 1}) do
    case List.keytake(gaps, :dex, 0) do
      nil -> [gaps]
      {{:dex, amount, _}, rest} -> [gaps, [{:int, amount, nil} | rest]]
    end
  end

  defp alternatives(gaps, _), do: [gaps]

  defp deficiencies(item, attrs, totals) do
    martial = "weapon" in item.tags
    reduction = Map.get(totals, :requirements, 0) + if(martial, do: Map.get(totals, :weapon_requirements, 0), else: 0)
    factor = if martial and totals[:giants_blood] == 1, do: 3, else: 1

    for key <- [:str, :dex, :int],
        item.slot != "gloves" or totals[:ignore_gloves] != 1,
        value = item.requirements[key],
        needed = div(value * max(0, 100 + reduction) * factor, 100),
        available = available(key, attrs, totals),
        needed > available,
        do: {key, needed, available}
  end

  defp missing(item, attrs, level, totals, main, pending) do
    attributes =
      for {key, needed, available} <- deficiencies(item, attrs, totals) do
        "#{needed} #{String.upcase(to_string(key))} required (#{available} available)."
      end

    levels =
      for required <- [item.requirements.level],
          is_integer(required) and level < required,
          do: "Level #{required} required."

    if item.type in @paired and item.slot != main and is_map_key(pending, main) do
      required = if item.type in ~w(Quiver Wand), do: "bow", else: "main weapon"
      ["The #{required} must meet its requirements first." | levels ++ attributes]
    else
      levels ++ attributes
    end
  end

  defp available(:dex, attrs, %{int_for_dex: 1}), do: max(attrs.dex, attrs.int)
  defp available(key, attrs, _), do: Map.fetch!(attrs, key)

  def weapon(%{"weapon_restrictions" => restrictions, "types" => types}, active, set, totals)
      when is_list(restrictions) and is_list(types) do
    main = active["main" <> set]
    off = active["off" <> set]
    primary = main && main.type
    secondary = off && off.type
    dual = primary in @martial and secondary in @martial
    both = primary in restrictions and secondary in restrictions

    cond do
      "DualWieldOnly" in types ->
        {if(dual and both, do: :matched, else: :missing),
         ["two compatible weapons (#{Enum.join(restrictions, " or ")})"]}

      "NoDualWield" in types and dual ->
        {:missing, ["#{Enum.join(restrictions, " or ")} without dual wielding"]}

      "RequiresOffHandNotWeapon" in types and (dual or secondary in ~w(Wand Sceptre)) ->
        {:missing, ["an off hand without a weapon"]}

      "RequiresBothHands" in types ->
        both_hands(primary, secondary, restrictions, both)

      restrictions == [] ->
        {:unrestricted, []}

      is_nil(main) and is_nil(off) and totals[:hollow_palm] == 1 and "Warstaff" in restrictions ->
        {:matched, restrictions}

      is_nil(main) and "Unarmed" in restrictions and secondary != "Sceptre" ->
        {:matched, restrictions}

      dual and primary in restrictions != secondary in restrictions ->
        {:unknown, restrictions}

      primary in restrictions or secondary in restrictions ->
        {:matched, restrictions}

      Enum.any?(restrictions, &String.starts_with?(&1, "Thrown ")) ->
        {:unknown, restrictions}

      true ->
        {:missing, restrictions}
    end
  end

  def weapon(_, _, _, _), do: {:unknown, []}

  defp both_hands(main, off, restrictions, both) do
    cond do
      "Dagger" in restrictions and "Buckler" in restrictions ->
        status = if main == "Dagger" and both, do: :matched, else: :missing
        {status, ["dual daggers", "a dagger and a parrying shield"]}

      "Two Hand Sword" in restrictions ->
        status = if both or (main == "Two Hand Sword" and is_nil(off)), do: :matched, else: :missing
        {status, ["dual swords", "a two-handed sword"]}

      true ->
        {:unknown, restrictions}
    end
  end
end
