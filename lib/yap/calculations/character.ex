defmodule Yap.Calculations.Character do
  @moduledoc """
  Character ratings for the reviewed 1.0 rules. Equipment contributes its
  displayed local ratings, not a second application of its local modifiers.
  Conversions use the original base and the destination's modifiers.
  """

  alias Yap.Calculations.Rules

  def supported?(%{gear: %{"patch" => patch}}), do: patch in ["1.0.0", "1.0.1"]

  @keys [:life, :armour, :evasion, :shield]

  def estimates(input, stats, reliable, gaps) do
    if supported?(input) do
      calc = fn totals -> ratings(input.equipment.level, input.attributes, totals) end
      values = calc.(stats)
      confirmed = if reliable == stats, do: values, else: calc.(reliable)
      missing = gaps |> Map.values() |> Enum.flat_map(& &1.unknown) |> MapSet.new()
      incomplete_life = not values.life_sources.fixed and Enum.any?([:life, :all, :str], &MapSet.member?(missing, &1))

      incomplete = %{
        life: incomplete_life,
        armour:
          MapSet.member?(missing, :armour) or
            ((stats[:evasion_to_armour] == 1 or is_map_key(stats, :evasion_as_armour)) and
               MapSet.member?(missing, :evasion)),
        evasion: stats[:evasion_to_armour] != 1 and MapSet.member?(missing, :evasion),
        shield:
          not is_map_key(stats, :no_shield) and
            ((not is_map_key(stats, :shield_to_mana) and MapSet.member?(missing, :shield)) or
               (incomplete_life and is_map_key(stats, :life_to_shield)))
      }

      status =
        for key <- @keys, into: %{} do
          state =
            cond do
              confirmed[key] != values[key] -> :provisional
              incomplete[key] -> :partial
              true -> :known
            end

          {key, state}
        end

      Map.put(values, :status, status)
    end
  end

  def ratings(level, base_attributes, stats) do
    strength = Rules.attributes(base_attributes, stats).str
    inherent = if stats[:giants_blood] == 1, do: strength, else: 2 * strength
    from_strength = if stats[:double_attribute_bonus] == 1, do: 2 * inherent, else: inherent

    base = 16 + 12 * level
    flat = Map.get(stats, :life, 0)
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
      evasion: rating(evasion - converted, stats, :evasion_percent),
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

  defp rating(base, stats, key, scale \\ 1), do: max(0, round(base * (100 + Map.get(stats, key, 0)) / (100 * scale)))
end
