defmodule Yap.Calculations.Character do
  @moduledoc """
  Character ratings for the reviewed 1.0 rules. Equipment contributes its
  displayed local ratings, not a second application of its local modifiers.
  Conversions use the original base and the destination's modifiers.
  """

  alias Yap.Calculations.Rules

  def supported?(%{gear: %{"patch" => patch}}), do: patch in ["1.0.0", "1.0.1"]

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

      status =
        for key <- @keys, into: %{} do
          state =
            cond do
              confirmed[key] != values[key] -> :provisional
              Enum.any?(inputs[key], &MapSet.member?(missing, &1)) -> :partial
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
          {field, label} <- Enum.zip(gap.unknown, gap.missing ++ gap.ratings),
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
    shield = if is_map_key(stats, :life_to_shield), do: shield ++ life, else: shield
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

    evasion = 7 + Map.get(stats, :evasion, 0)
    bonus = div(attributes.int, 10) * Map.get(stats, :evasion_per_ten_int, 0)
    evasion_stats = Map.update(stats, :evasion_percent, bonus, &(&1 + bonus))
    converted = if stats[:evasion_to_armour] == 1, do: evasion, else: 0
    armour = (Map.get(stats, :armour, 0) + converted) * 100 + evasion * Map.get(stats, :evasion_as_armour, 0)

    # Eldritch Battery converts native shield before incoming life.
    # A prohibition on having shield applies after both conversions.
    native = if Map.has_key?(stats, :shield_to_mana), do: 0, else: Map.get(stats, :shield, 0)

    shield =
      if Map.has_key?(stats, :no_shield) do
        0
      else
        rating(native + round(transferred), stats, :shield_percent)
      end

    %{
      life: maximum,
      armour: rating(armour, stats, :armour_percent, 100),
      evasion: rating(evasion - converted, evasion_stats, :evasion_percent),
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

  defp rating(base, stats, key, scale \\ 1), do: max(0, round(base * (100 + Map.get(stats, key, 0)) / (100 * scale)))
end
