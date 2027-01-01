defmodule Yap.Calculations.Character do
  @moduledoc """
  Character ratings for the reviewed 1.0 rules. Equipment contributes its
  displayed local ratings, not a second application of its local modifiers.
  Conversions use the original base and the destination's modifiers.
  """

  alias Yap.Calculations.{Passives, Requirements, Rules}
  alias Yap.Gear.Equipment

  def supported?(%{gear: gear}), do: Yap.Calculations.Mechanics.Release.checked?(gear)

  @keys [:life, :armour, :evasion, :shield]

  # The source is the displayed rating of a single equipped item, before
  # character modifiers. The same relation drives both the calculation
  # and the prompt for missing values.
  @transfers [
    {:evasion_per_glove_armour, "gloves", :armour, :evasion},
    {:evasion_per_helmet_shield, "helmet", :shield, :evasion},
    {:armour_per_boot_shield, "boots", :shield, :armour},
    {:shield_per_eight_helmet_armour, "helmet", :armour, :shield},
    {:body_evasion_per_shield, "body", :evasion, :shield},
    {:body_shield_as_life, "body", :shield, :life}
  ]

  # A modifier may affect a calculated goal without having its own
  # selectable weight. Its actual marginal value still depends on gear.
  @bonuses @keys ++
             Enum.map(@transfers, &elem(&1, 0)) ++
             ~w(life_percent final_life life_per_four_dex life_to_shield shield_per_life
       armour_percent evasion_percent shield_percent armour_evasion_final
       evasion_per_ten_int evasion_as_armour armour_from_strength_requirements
       body_armour_percent body_armour_final body_evasion_percent body_shield_percent
       helmet_shield_percent shield_defences_percent focus_shield_percent quarterstaff_defences_percent)a
  def rating_bonus?(stat), do: stat in @bonuses

  def estimates(input, assessment, gaps) do
    if supported?(input) do
      %{totals: stats, active: active, verified_totals: reliable, provisional: provisional} = assessment
      values = ratings(input.equipment.level, input.attributes, stats, active)

      confirmed =
        if reliable == stats and provisional == [] do
          values
        else
          verified =
            Map.reject(active, fn {slot, item} -> slot in provisional or (item.unique and not item.reviewed) end)

          ratings(input.equipment.level, input.attributes, reliable, verified)
        end

      missing =
        for {slot, gap} <- gaps, key <- gap.unknown, reduce: MapSet.new() do
          fields -> fields |> MapSet.put(key) |> MapSet.put({slot, key})
        end

      inputs = inputs(stats, values.life_sources.fixed)
      held_passive = Passives.withheld?(Map.get(input, :passives, %{}))

      status =
        for key <- @keys, into: %{} do
          state =
            cond do
              confirmed[key] != values[key] -> :provisional
              held_passive or Enum.any?(inputs[key], &MapSet.member?(missing, &1)) -> :partial
              true -> :known
            end

          {key, state}
        end

      Map.put(values, :status, status)
    end
  end

  def missing_inputs(report, key) do
    fields = inputs(report.totals, report.ratings.life_sources.fixed)[key] || []

    direct =
      for {slot, gap} <- Enum.sort(report.coverage.items),
          {field, label} <-
            Map.get_lazy(gap, :measurements, fn -> Enum.zip(gap.unknown, gap.missing ++ gap.ratings) end),
          field in fields or {slot, field} in fields,
          do: {slot, label}

    Enum.uniq(direct ++ (get_in(report.coverage, [:dependencies, key]) || []))
  end

  # Keep the prompt for missing equipment rolls in sync with conversions.
  defp inputs(stats, fixed) do
    life = if fixed, do: [], else: [:life, :all, :str]
    life = if not fixed and is_map_key(stats, :life_per_four_dex), do: [:dex | life], else: life
    evasion = stats[:evasion_to_armour] == 1
    shield = if is_map_key(stats, :shield_to_mana), do: [], else: [:shield]

    shield =
      if is_map_key(stats, :life_to_shield) or
           (is_map_key(stats, :shield_per_life) and not is_map_key(stats, :shield_to_mana)) do
        shield ++ life
      else
        shield
      end

    evade = if is_map_key(stats, :evasion_per_ten_int), do: [:evasion, :int, :all], else: [:evasion]

    direct = %{
      life: life,
      armour: if(evasion or is_map_key(stats, :evasion_as_armour), do: [:armour, :evasion], else: [:armour]),
      evasion: if(evasion, do: [], else: evade),
      shield: if(is_map_key(stats, :no_shield), do: [], else: shield)
    }

    for {rule, slot, source, dest} <- @transfers, is_map_key(stats, rule), reduce: direct do
      inputs ->
        for {key, fields} <- direct, dest in fields, reduce: inputs do
          acc -> Map.update!(acc, key, &[{slot, source} | &1])
        end
    end
  end

  def ratings(level, base_attributes, stats, items \\ %{}) do
    attributes = Rules.attributes(base_attributes, stats)
    stats = from_equipment(stats, items)
    strength = attributes.str
    inherent = if stats[:giants_blood] == 1, do: strength, else: 2 * strength
    from_strength = if stats[:double_attribute_bonus] == 1, do: 2 * inherent, else: inherent

    base = 16 + 12 * level
    flat = Map.get(stats, :life, 0) + div(attributes.dex, 4) * Map.get(stats, :life_per_four_dex, 0)
    fixed = stats[:fixed_life] == 1
    life = if fixed, do: 1, else: base + from_strength + flat
    conversion = min(100, Map.get(stats, :life_to_shield, 0))
    transferred = life * conversion / 100
    increased = Map.get(stats, :life_percent, 0)
    final = Map.get(stats, :final_life, 0)

    maximum =
      if fixed do
        1
      else
        # Keep fractional conversions in the numerator until the final
        # rounding step. A binary approximation can lose a half point.
        max(1, round(life * (100 - conversion) * (100 + increased) * (100 + final) / 1_000_000))
      end

    {armour, evasion, shield} = defences(stats, items, attributes.int, maximum, round(transferred))

    %{
      life: maximum,
      armour: armour,
      evasion: evasion,
      shield: shield,
      life_sources: %{
        level: level,
        base: base,
        strength: from_strength,
        flat: flat,
        transferred: transferred,
        increased: increased,
        final: final,
        fixed: fixed
      }
    }
  end

  defp from_equipment(stats, items) do
    for {rule, slot, source, dest} <- @transfers,
        factor = stats[rule],
        factor > 0,
        item = items[slot],
        Rules.applies?(item, source, stats),
        value = item.values[source],
        reduce: stats do
      totals ->
        amount = transfer(rule, value, factor)
        Map.update(totals, dest, amount, &(&1 + amount))
    end
  end

  defp transfer(:body_shield_as_life, value, factor), do: div(value * factor, 100)
  defp transfer(:body_evasion_per_shield, value, step), do: div(value, step)
  defp transfer(:shield_per_eight_helmet_armour, value, factor), do: div(value, 8) * factor
  defp transfer(_, value, factor), do: value * factor

  defp defences(stats, items, int, life, transferred) do
    staff =
      if stats[:quarterstaff_defences_percent] && equipped(items, "Warstaff"),
        do: stats.quarterstaff_defences_percent,
        else: 0

    shield = if stats[:shield_defences_percent], do: equipped(items, "Shield")
    focus = if stats[:focus_shield_percent], do: equipped(items, "Focii")
    body = items["body"]
    shield_bonus = stats[:shield_defences_percent] || 0
    final = stats[:armour_evasion_final] || 0
    converted = stats[:evasion_to_armour] == 1
    evasion = 7 + Map.get(stats, :evasion, 0)
    gained = (stats[:evasion_as_armour] || 0) + if(converted, do: 100, else: 0)

    # Keep Armour in hundredths until all conversions and modifiers have
    # been applied. Converted Evasion uses its destination's modifiers.
    raw = (Map.get(stats, :armour, 0) + requirement_bonus(stats, items)) * 100 + evasion * gained

    armour =
      rating(
        raw,
        staff + Map.get(stats, :armour_percent, 0),
        final,
        [
          {armour_base(body, gained), stats[:body_armour_percent] || 0, stats[:body_armour_final] || 0},
          {armour_base(shield, gained), shield_bonus, 0}
        ],
        100
      )

    evasion =
      if converted do
        0
      else
        bonus = div(int, 10) * Map.get(stats, :evasion_per_ten_int, 0)

        doubled =
          if stats[:double_outer_evasion] == 1 do
            for slot <- ~w(helmet gloves boots), item = items[slot], Rules.applies?(item, :evasion, stats), reduce: 0 do
              sum -> sum + local(item, :evasion)
            end
          else
            0
          end

        half = if stats[:halve_body_evasion] == 1, do: -50, else: 0

        rating(evasion + doubled, staff + bonus + Map.get(stats, :evasion_percent, 0), final, [
          {local(body, :evasion), stats[:body_evasion_percent] || 0, half},
          {local(shield, :evasion), shield_bonus, 0}
        ])
      end

    # Eldritch Battery converts native Shield before incoming Life.
    energy =
      cond do
        is_map_key(stats, :no_shield) ->
          0

        is_map_key(stats, :shield_to_mana) ->
          rating(transferred, staff + Map.get(stats, :shield_percent, 0), 0, [])

        true ->
          from_life = if stats[:shield_per_life], do: div(life, stats.shield_per_life), else: 0
          base = Map.get(stats, :shield, 0) + transferred + from_life

          rating(base, staff + Map.get(stats, :shield_percent, 0), 0, [
            {local(body, :shield), stats[:body_shield_percent] || 0, 0},
            {local(items["helmet"], :shield), stats[:helmet_shield_percent] || 0, 0},
            {focus_shield(focus, stats), stats[:focus_shield_percent] || 0, 0},
            {local(shield, :shield), shield_bonus, 0}
          ])
      end

    {armour, evasion, energy}
  end

  defp requirement_bonus(%{armour_from_strength_requirements: percent} = stats, items) do
    total =
      for slot <- ~w(helmet gloves boots), item = items[slot], reduce: 0 do
        sum -> sum + Requirements.needed(item, :str, stats)
      end

    div(total * percent, 100)
  end

  defp requirement_bonus(_, _), do: 0

  defp focus_shield(nil, _), do: 0
  defp focus_shield(focus, stats), do: Map.get(Rules.item(focus, stats), :shield, 0)

  defp equipped(items, family) do
    Enum.find_value(items, fn {_, item} ->
      if Equipment.family(item[:type]) == family, do: item
    end)
  end

  defp local(nil, _), do: 0
  defp local(item, key), do: Map.get(item.values, key, 0)
  defp armour_base(item, gained), do: local(item, :armour) * 100 + local(item, :evasion) * gained

  # Apply increases additively per source, multiply "more" or "less"
  # separately, then round the combined rating just once.
  defp rating(base, increase, final, slots, scale \\ 1) do
    global = 100 + increase
    remaining = base - Enum.sum_by(slots, &elem(&1, 0))
    specific = Enum.sum_by(slots, fn {amount, extra, more} -> amount * (global + extra) * (100 + more) end)
    total = (remaining * global * 100 + specific) * (100 + final)
    max(0, round(total / (1_000_000 * scale)))
  end
end
