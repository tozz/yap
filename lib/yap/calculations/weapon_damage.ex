defmodule Yap.Calculations.WeaponDamage do
  @moduledoc """
  Displayed weapon damage after local modifiers. A nonempty entry lists
  every type shown on the weapon. An empty map means no measurement.
  """

  @types ~w(physical fire cold lightning chaos)
  @bounds ~w(min max)
  @range ~r/^(\d{1,5})\s*[-–—]\s*(\d{1,5})(?:\s*\(augmented\))?$/u

  # Extra damage is based on the original ranges. Apply the destination
  # type's modifiers once, without recursion through other gains.
  @gains %{
    "physical" => [all: :extra_physical],
    "chaos" => [all: :extra_chaos, all: :attack_as_chaos, physical: :physical_as_chaos],
    "fire" => [all: :extra_fire, elements: :elemental_as_fire, physical: :physical_as_fire],
    "cold" => [all: :extra_cold, elements: :elemental_as_cold, lightning: :lightning_as_cold],
    "lightning" => [
      all: :extra_lightning,
      elements: :elemental_as_lightning,
      physical: :physical_as_lightning,
      cold: :cold_as_lightning
    ]
  }

  def gains, do: @gains
  def types, do: @types
  def bounds, do: @bounds

  def validate(values) when is_map(values) and map_size(values) <= length(@types) do
    Enum.reduce_while(values, {:ok, %{}}, fn
      {key, %{"min" => low, "max" => high} = row}, {:ok, acc} when key in @types and map_size(row) == 2 ->
        case {amount(low), amount(high)} do
          {:blank, :blank} ->
            {:cont, {:ok, acc}}

          {a, b} when is_integer(a) and is_integer(b) and a <= b ->
            {:cont, {:ok, Map.put(acc, key, %{"min" => a, "max" => b})}}

          _ ->
            {:halt, :error}
        end

      _, _ ->
        {:halt, :error}
    end)
  end

  def validate(_), do: :error

  defp amount(""), do: :blank
  defp amount(value) when value in 0..99_999, do: value

  defp amount(text) when is_binary(text) and byte_size(text) in 1..5 do
    case Integer.parse(text) do
      {value, ""} when value >= 0 -> value
      _ -> :error
    end
  end

  defp amount(_), do: :error

  @doc "Read only named property lines. Never infer element order or add affixes to displayed totals."
  def parse(text) when is_binary(text) and byte_size(text) <= 8192 do
    with true <- String.valid?(text),
         {:ok, parsed} <- text |> String.split("\n") |> Enum.reduce_while({:ok, %{}}, &property/2),
         {:ok, damage} when map_size(damage) > 0 <- validate(parsed) do
      {:ok, damage}
    else
      :ambiguous -> :ambiguous
      _ -> :error
    end
  end

  def parse(_), do: :error

  defp property(line, {:ok, acc}) do
    case String.split(String.downcase(String.trim(line)), ":", parts: 2) do
      [label, value] ->
        case String.split(label) do
          ["elemental", "damage"] ->
            {:halt, :ambiguous}

          [type, "damage"] when type in @types ->
            with false <- Map.has_key?(acc, type),
                 [_, low, high] <- Regex.run(@range, String.trim(value)) do
              {:cont, {:ok, Map.put(acc, type, %{"min" => low, "max" => high})}}
            else
              _ -> {:halt, :error}
            end

          _ ->
            {:cont, {:ok, acc}}
        end

      _ ->
        {:cont, {:ok, acc}}
    end
  end
end
