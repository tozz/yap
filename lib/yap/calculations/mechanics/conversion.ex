defmodule Yap.Calculations.Mechanics.Conversion do
  @moduledoc """
  Keep skill conversions on the primary hit separate from equipment
  and passive conversions of the hit. Gain-as-extra is a separate step.
  A secondary strike, ammunition or explosion can use another amount.
  """
  alias Yap.Calculations.Mechanics.{Checks, Facts, Quarterstaff, Values}

  @global %{
    lightning_to_cold: {[:lightning], :cold},
    cold_to_lightning: {[:cold], :lightning},
    elemental_to_chaos: {[:fire, :cold, :lightning], :chaos},
    voltaxic: {[:lightning], :chaos}
  }

  # These effects redirect all of the relevant base in isolation.
  # Evaluate competing destinations in one step, never in series.
  @destinations (for {flag, {types, target}} <- @global do
                   {flag, Enum.map(types, &Atom.to_string/1), Atom.to_string(target)}
                 end)
  def destinations, do: @destinations

  # Resolve the equipment step once for both hands. Opposite
  # conversions swap their original inputs. Competing destinations
  # need a split we cannot price from presence evidence alone.
  def equipment(items) do
    flags = for {_, item} <- items, flag <- item[:flags] || [], into: MapSet.new(), do: flag

    for {flag, sources, to} <- @destinations, flag in flags, from <- sources, reduce: %{} do
      acc -> Map.update(acc, from, to, fn previous -> if previous == to, do: to, else: :conflict end)
    end
  end

  def global(flag) when is_map_key(@global, flag) do
    {from, to} = @global[flag]
    %{from: from, to: to, percent: 100, scope: :global_hit}
  end

  def global(:only_fire),
    do: %{from: [:physical, :cold, :lightning, :chaos], to: :fire, percent: 75, scope: :global_hit}

  def global(_), do: nil

  @prefix "active_skill_base_physical_damage_%_to_convert_to_"
  @types for type <- ~w(cold lightning fire chaos)a, into: %{}, do: {@prefix <> to_string(type), type}
  @arrows %{"IceShotPlayer" => :cold, "LightningArrowPlayer" => :lightning}

  defp fields(main) do
    for %{"id" => @prefix <> _ = key} <- Values.primary(main)["static"]["stats"] || [], do: key
  end

  def inputs(%Facts{category: :conversion, damage: %{conversion: %{scope: :primary_hit, to: type}}}) do
    [@prefix <> Atom.to_string(type)]
  end

  def inputs(_), do: []

  def primary(%{"active_skill" => %{"types" => types}} = main) when is_list(types) do
    with true <- "Attack" in types and "Hit" in types and "Triggered" not in types,
         [key] <- fields(main),
         destination when is_atom(destination) and not is_nil(destination) <- @types[key],
         percent when is_integer(percent) and percent in 1..100 <- Values.value(main, key) do
      %{from: :physical, to: destination, percent: percent, scope: :primary_hit}
    else
      _ -> nil
    end
  end

  def primary(_), do: nil

  # Only these two calculations price the verified conversion. Do not
  # implicitly activate a damage model for a newly recognized attack.
  def weapon(%{"id" => id} = main) when is_map_key(@arrows, id) do
    expected = @arrows[id]

    case primary(main) do
      %{to: ^expected, percent: 80} -> {Atom.to_string(expected), 80}
      _ -> :changed
    end
  end

  # The dagger models use the unconverted hit. An unfamiliar or
  # ambiguous conversion is not evidence that the amount is zero.
  def weapon(main) do
    if fields(main) != [], do: :changed
  end

  def socket(key, %{"id" => id, "kind" => "skill", "name" => name} = gem, [main | _] = effects) do
    with true <- id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key],
         %{"id" => effect, "active_skill" => %{"display_name" => ^name}} when is_binary(effect) <- main,
         true <- Checks.socket?(gem, effects),
         %{} = conversion <- primary(main) do
      priced = is_tuple(weapon(main)) or Quarterstaff.reviewed?(main)

      %Facts{
        source: {:skill, key},
        name: name,
        effect: effect,
        origin: id,
        category: :conversion,
        subject: :physical_damage,
        operation: :convert,
        conditions: [:primary_hit],
        damage: %{conversion: conversion},
        capabilities: if(priced, do: [:recognize, :calculate, :combat], else: [:recognize])
      }
    else
      _ -> nil
    end
  end

  def socket(_, _, _), do: nil
end
