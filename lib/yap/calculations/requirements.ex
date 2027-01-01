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
    %{totals: totals, active: active} = result = fit(input, passives)

    # Repeat with verified prerequisites only. A provisional ring can
    # unlock gloves for exploration, but cannot prove they are wearable.
    certain =
      for {slot, item} <- active,
          verifiable?(item),
          not needs_rarity?(item, passives),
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

    certain = stable_equipment(certain, result, input, passives)

    # Shields and foci can stand alone. Check their actual attribute
    # dependencies below even if the main weapon is provisional.
    certain =
      if is_map_key(active, main) and not is_map_key(certain, main) and
           paired?(certain[off]) do
        Map.delete(certain, off)
      else
        certain
      end

    {verified_totals, missing, verified_checks} =
      if certain == active do
        {totals, %{}, %{}}
      else
        resolve(certain, input, passives)
      end

    verified = Map.drop(certain, Map.keys(missing))
    provisional = Map.keys(active) -- Map.keys(verified)

    Map.merge(result, %{
      provisional: provisional,
      verified_totals: verified_totals,
      verified_checks: verified_checks,
      dependencies: missing
    })
  end

  def activate(input, passives) do
    result = fit(input, passives)
    {result.totals, result.active, result.issues}
  end

  # A missing roll can make a weapon *harder* to equip. If a legal roll
  # could activate Treefingers, only rely on items we could keep after
  # Giant's Blood triples requirements. The unknown roll cannot pay the
  # new requirement or provide any confirmed stats.
  defp stable_equipment(items, %{issues: %{"gloves" => _}}, input, passives) do
    gloves = input.equipment.items["gloves"]

    with true <- grants_pairing?(gloves, passives) and passives[:giants_blood] != 1,
         true <- Enum.any?(items, fn {_, item} -> "weapon" in item.tags end),
         [_ | _] = rolls <- missing_attributes(input, passives, [:all, :str, :quiver_effect]),
         %{active: %{"gloves" => _}} <- fit(upper_bound(input, rolls), passives) do
      future = Rules.add(passives, Rules.item(gloves, passives))
      {_, missing, _} = resolve(items, input, future)
      Map.drop(items, Map.keys(missing))
    else
      _ -> items
    end
  end

  defp stable_equipment(items, _, _, _), do: items

  def fit(input, passives) do
    items = input.equipment.items
    {totals, issues, checks} = resolve(items, input, passives)
    %{totals: totals, active: Map.drop(items, Map.keys(issues)), issues: issues, checks: checks}
  end

  defp resolve(items, input, passives) do
    level = input.equipment.level
    main = "main" <> input.weapon_set
    off = "off" <> input.weapon_set

    # A glove can relax the pairing rule and raise other requirements.
    # Try clothing alone first to avoid charging the main hand for a
    # requirement that will be waived as soon as the gloves are active.
    {initial, pending, blocked, checks} =
      if grants_pairing?(items["gloves"], passives) do
        hands = Map.take(items, [main, off])
        clothing = Map.drop(items, [main, off])
        {initial, missing} = apply_items(clothing, input.attributes, passives, level, main)
        remaining = Map.take(clothing, Map.keys(missing))

        if Map.has_key?(remaining, "gloves") do
          fund_gloves(input, initial, hands, remaining)
        else
          {initial, Map.merge(hands, remaining), %{}, %{}}
        end
      else
        {passives, items, %{}, %{}}
      end

    rejected = hand_conflict(items, input.weapon_set, initial)
    candidates = if rejected, do: Map.delete(pending, off), else: pending
    {totals, unmet} = apply_items(candidates, input.attributes, initial, level, main)
    issues = if rejected, do: Map.put(unmet, off, [rejected]), else: unmet
    {totals, Map.merge(issues, blocked), checks}
  end

  # Independent hand bonuses may pay for the gloves. Before permission,
  # try either hand separately if both cannot be equipped together. A
  # shield can go first, but a paired off hand needs the main weapon.
  defp fund_gloves(input, initial, hands, remaining) do
    set = input.weapon_set
    main = "main" <> set
    off = "off" <> set

    orders =
      cond do
        is_nil(hand_conflict(hands, set, initial)) -> [hands]
        paired?(hands[off]) -> [Map.delete(hands, off)]
        hand_conflict(hands, set, potential_effects(remaining, initial)) -> [Map.delete(hands, off)]
        true -> [Map.take(hands, [main]), Map.take(hands, [off])]
      end

    {donors, totals, gaps} =
      orders
      |> Enum.map(fn donors ->
        trial = Map.merge(remaining, donors)
        {totals, gaps} = apply_items(trial, input.attributes, initial, input.equipment.level, main)
        {donors, totals, gaps}
      end)
      |> Enum.max_by(fn {_, totals, gaps} ->
        {not Map.has_key?(gaps, "gloves"), Rules.attributes(input.attributes, totals).str}
      end)

    if Map.has_key?(gaps, "gloves") do
      # The final loadout can have more Strength than was available to
      # the gloves. Preserve the trial just for that slot's deficit.
      {initial, Map.merge(hands, Map.delete(remaining, "gloves")), Map.take(gaps, ["gloves"]), %{"gloves" => totals}}
    else
      pending = Map.merge(Map.drop(hands, Map.keys(donors)), Map.take(Map.merge(remaining, donors), Map.keys(gaps)))
      {totals, pending, %{}, %{}}
    end
  end

  defp grants_pairing?(%{flags: flags} = gloves, passives),
    do: :giants_blood in flags and Rules.applies?(gloves, :giants_blood, passives)

  defp grants_pairing?(_, _), do: false

  @doc "Anticipate the pairing penalty. The actual permission depends on activating the gloves in resolve/3."
  def potential_effects(items, passives) do
    if grants_pairing?(items["gloves"], passives) do
      Map.put(passives, :giants_blood, 1)
    else
      passives
    end
  end

  # A blank attribute is not a confirmed zero. Test the legal upper
  # bounds only for reachability, using the same activation waves as the
  # real equipment. An item still cannot unlock itself or bypass a level
  # or hand restriction. These values never enter the player's totals.
  def possible_unlocks(_, _, _, []), do: {[], [], []}

  def possible_unlocks(input, passives, active, shortfalls) do
    # A missing bow roll can multiply an attribute already on its quiver.
    # This is an upper bound only. A successful fit still needs the roll.
    attributes = [:quiver_effect, :all | Enum.flat_map(shortfalls, &Map.keys/1)]

    missing = missing_attributes(input, passives, attributes)

    fields = for {slot, _, label, _} <- missing, is_map_key(active, slot), do: {slot, label}

    if fields == [] do
      {[], [], []}
    else
      bounded = upper_bound(input, missing)
      possible = assess(bounded, passives)

      case Map.keys(possible.active) -- Map.keys(active) do
        [] ->
          {[], [], []}

        slots ->
          # Two unlocks can cancel each other. A second dagger changes
          # the hit and a conversion can erase a newly gained defence.
          # Bound those effects independently, leaving the other items
          # and all their prerequisites in place.
          intermediate =
            for slot <- slots,
                length(slots) > 1,
                item = possible.active[slot],
                item.flags != [] or item.type == "Dagger",
                without = update_in(bounded.equipment.items, &Map.delete(&1, slot)),
                check = assess(without, passives),
                map_size(check.active) > map_size(active),
                do: check

          {slots, Enum.sort(fields), [possible | intermediate]}
      end
    end
  end

  defp missing_attributes(input, passives, attributes) do
    for {slot, item} <- input.equipment.items,
        {key, label, range} <- item.bonuses,
        key in attributes and not is_map_key(item.values, key),
        Rules.applies?(item, key, passives),
        do: {slot, key, label, range.last}
  end

  defp upper_bound(input, missing) do
    Enum.reduce(missing, input, fn {slot, key, _, upper}, acc ->
      put_in(acc.equipment.items[slot].values[key], upper)
    end)
  end

  # For branch estimates only, give the search an opportunity to reach
  # attribute requirements. Every candidate must still go through assess/2.
  def potential(input, passives) do
    %{items: items, level: level} = input.equipment
    eligible = Map.reject(items, fn {_, item} -> above_level?(item, level) or forbidden?(item, passives) end)

    if hand_conflict(eligible, input.weapon_set, potential_effects(eligible, passives)) do
      Map.delete(eligible, "off" <> input.weapon_set)
    else
      eligible
    end
  end

  @doc "Check both hands together independently of attribute and level requirements."
  def hand_conflict(items, set, passives), do: pairing(items["main" <> set], items["off" <> set], passives)

  def dual_wielding?(items, set) do
    with %{type: first} when first in @martial <- items["main" <> set],
         %{type: second} when second in @martial <- items["off" <> set] do
      Equipment.family(first) == Equipment.family(second)
    else
      _ -> false
    end
  end

  # A dependent off-hand item cannot become verified through a replan
  # if its main weapon has no reviewed requirements or effects.
  def verifiable_pair?(items, set, totals, level) do
    main = items["main" <> set]

    possible_pair?(items, set, totals, level) and
      (is_nil(main) or not paired?(items["off" <> set]) or verifiable?(main))
  end

  @doc "Whether the item itself can be verified independently of level and attribute investment."
  def verifiable?(item), do: is_integer(item.requirements.level) and attributes_verified?(item)

  def attributes_verified?(%{withheld: true}), do: false
  def attributes_verified?(%{invalid_level: true}), do: false

  def attributes_verified?(item) do
    is_map_key(item.requirements, :str) and
      (not item.unique or item.flags != [] or item.reviewed or not is_nil(item[:planning]))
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
    current = [{Rules.attributes(base, totals), totals}]

    # A weapon funding Treefingers must fit now and stay equipped when
    # Giant's Blood activates. The gloves' measured Strength counts only
    # in the second check, never towards unlocking the gloves themselves.
    weapon_checks =
      if grants_pairing?(pending["gloves"], totals) do
        future = Rules.add(totals, Rules.item(pending["gloves"], totals))
        current ++ [{Rules.attributes(base, future), future}]
      else
        current
      end

    problems =
      for {slot, item} <- pending,
          checks = if("weapon" in item.tags, do: weapon_checks, else: current),
          reasons = missing(item, checks, level, main, pending),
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
  def shortfalls(input, result) do
    shortfalls(input, result.totals, result.issues, result.checks)
  end

  def shortfalls(input, totals, blocked, checks \\ %{}) do
    attrs = Rules.attributes(input.attributes, totals)
    %{items: items, level: level} = input.equipment
    off = "off" <> input.weapon_set
    possible = possible_pair?(items, input.weapon_set, totals, level)

    for slot <- Map.keys(blocked),
        slot != off or possible,
        item = items[slot],
        not forbidden?(item, totals),
        is_integer(item.requirements.level) and not above_level?(item, level),
        available = Map.get(checks, slot, totals),
        current = if(is_map_key(checks, slot), do: Rules.attributes(input.attributes, available), else: attrs),
        gaps = deficiencies(item, current, available),
        gaps != [],
        choice <- alternatives(gaps, available),
        uniq: true do
      for {key, amount, _available} <- choice, reduce: %{} do
        needs ->
          flat = Rules.flat_shortfall(input.attributes, available, key, amount)
          Map.update(needs, key, flat, &max(&1, flat))
      end
    end
  end

  # A main hand with incomplete requirements is provisional. Only a
  # known level gate can rule out its paired off hand at this level.
  defp above_level?(nil, _), do: false
  defp above_level?(%{invalid_level: true}, _), do: true
  defp above_level?(item, level), do: required_level(item) > level

  defp required_level(item), do: item.requirements.level || item[:quiver][:level] || 0

  # A base alone does not distinguish normal, magic and rare copies.
  # Under Smith's Masterwork a unique is impossible, an ordinary base
  # remains provisional until the equipment format records its rarity.
  defp needs_rarity?(%{slot: "body"}, %{normal_body_only: 1}), do: true
  defp needs_rarity?(_, _), do: false

  defp forbidden?(item, totals), do: item.unique and needs_rarity?(item, totals)

  defp alternatives(gaps, %{int_for_dex: 1}) do
    case List.keytake(gaps, :dex, 0) do
      nil -> [gaps]
      {{:dex, amount, _}, rest} -> [gaps, [{:int, amount, nil} | rest]]
    end
  end

  defp alternatives(gaps, _), do: [gaps]

  def needed(%{slot: "gloves"}, _, %{ignore_gloves: 1}), do: 0
  def needed(%{slot: "main" <> _}, :str, %{ignore_main_strength: 1}), do: 0

  def needed(item, key, totals) do
    martial = "weapon" in item.tags
    reduction = Map.get(totals, :requirements, 0) + if(martial, do: Map.get(totals, :weapon_requirements, 0), else: 0)
    factor = if martial and totals[:giants_blood] == 1, do: 3, else: 1
    div((item.requirements[key] || 0) * max(0, 100 + reduction) * factor, 100)
  end

  defp deficiencies(item, attrs, totals) do
    for key <- [:str, :dex, :int],
        needed = needed(item, key, totals),
        available = available(key, attrs, totals),
        needed > available,
        do: {key, needed, available}
  end

  defp missing(item, [{_, totals} | _] = checks, level, main, pending) do
    rarity =
      if forbidden?(item, totals) do
        ["Smith’s Masterwork requires normal body armour."]
      else
        []
      end

    attributes =
      for {attrs, rules} <- checks,
          {key, needed, available} <- deficiencies(item, attrs, rules) do
        "#{needed} #{String.upcase(to_string(key))} required (#{available} available)."
      end

    levels =
      cond do
        item[:invalid_level] -> ["Check the saved level requirement for this item."]
        above_level?(item, level) -> ["Level #{required_level(item)} required."]
        true -> []
      end

    if item.type in @paired and item.slot != main and is_map_key(pending, main) do
      required = if item.type in ~w(Quiver Wand), do: "bow", else: "main weapon"
      ["The #{required} must meet its requirements first." | levels ++ attributes]
    else
      rarity ++ levels ++ attributes
    end
  end

  defp available(:dex, attrs, %{int_for_dex: 1}), do: max(attrs.dex, attrs.int)
  defp available(key, attrs, _), do: Map.fetch!(attrs, key)

  @doc "Check both the equipped set and the subset whose requirements are verified."
  def checked_weapon(skill, active, verified, set, totals) do
    {status, restrictions} = weapon(skill, active, set, totals)
    # A provisional quiver cannot invalidate a verified bow. Only mark a
    # requirement uncertain when it actually depends on a provisional item.
    weapon =
      if map_size(verified) == map_size(active) do
        status
      else
        case weapon(skill, verified, set, totals) do
          {^status, _} -> status
          _ -> :unknown
        end
      end

    {weapon, restrictions}
  end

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
