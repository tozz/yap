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

  # A redirection changes the destination of every gain, including
  # gains from a different source. Original weapon damage stays put.
  @cold Map.new(@types, &{&1, []}) |> Map.put("cold", Enum.flat_map(@gains, &elem(&1, 1)))
  @gain_stats for {_, sources} <- @gains, {_, key} <- sources, uniq: true, do: key
  def gain_stats, do: @gain_stats
  def gains, do: @gains
  def gains(%{gain_as_cold: 1}), do: @cold
  def gains(_), do: @gains

  @doc "Fill unlisted weapon types with zeroes after ranges have been validated."
  def base(ranges) do
    for type <- @types, into: %{} do
      case ranges[type] do
        nil -> {type, {0, 0}}
        %{"min" => low, "max" => high} -> {type, {low, high}}
      end
    end
  end

  def gain_inputs(base) do
    %{
      all: combine(base, @types),
      elements: combine(base, ~w(fire cold lightning)),
      physical: base["physical"],
      lightning: base["lightning"],
      cold: base["cold"]
    }
  end

  @doc "Average displayed damage after extra gains, before destination modifiers."
  def attack_base(ranges, stats, conversion, links \\ %{}) do
    amounts = base(ranges)
    {a, b} = amounts["physical"]

    # Inherent conversion happens before the second step of conversion
    # and gain-as-extra. Neither second-step effect feeds the other.
    inherent =
      case conversion do
        {destination, percent} ->
          amounts
          |> Map.put("physical", {a * (100 - percent) / 100, b * (100 - percent) / 100})
          |> Map.update!(destination, fn {low, high} -> {low + a * percent / 100, high + b * percent / 100} end)

        nil ->
          amounts
      end

    damage = gained(inherent, stats, links, %{})

    if Map.get(stats, :only_fire, 0) > 0 do
      {low, high} = damage["fire"]
      rest = Enum.sum(for {type, {x, y}} <- inherent, type != "fire", do: x + y)
      amount = Yap.Calculations.Mechanics.Conversion.global(:only_fire).percent
      %{"fire" => (low + high + rest * amount) / 200}
    else
      for {type, {low, high}} <- damage, into: %{} do
        maximum = if type == "physical", do: 100 + Map.get(links, :max_phys, 0), else: 100
        {type, (low * 100 + high * maximum) / 20_000}
      end
    end
  end

  @doc "Apply each separate gain to the same input. Results are in hundredths."
  def gained(base, stats, links, redirects) do
    extra_physical = Map.get(links, :extra_physical, 0)

    stats =
      if extra_physical > 0, do: Map.update(stats, :extra_physical, extra_physical, &(&1 + extra_physical)), else: stats

    sources = gain_inputs(base)
    converted = redirect(base, redirects)

    for {type, gains} <- gains(links), into: %{} do
      {low, high} = converted[type]

      amount =
        for {source, key} <- gains, percentage = stats[key], reduce: {low * 100, high * 100} do
          {low, high} ->
            {a, b} = sources[source]
            {low + a * percentage, high + b * percentage}
        end

      {type, amount}
    end
  end

  # Move only the original ranges. Extra gains are calculated from
  # those same inputs, so they cannot feed another conversion.
  defp redirect(base, redirects) do
    for {from, to} <- redirects, {a, b} = base[from], a + b > 0, reduce: base do
      acc ->
        acc
        |> Map.update!(from, fn {x, y} -> {x - a, y - b} end)
        |> Map.update!(to, fn {x, y} -> {x + a, y + b} end)
    end
  end

  defp combine(base, types) do
    Enum.reduce(types, {0, 0}, fn type, {low, high} ->
      {a, b} = base[type]
      {low + a, high + b}
    end)
  end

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
            # Some copies repeat the damage type as a colour annotation.
            # Strip only a matching tag. Conflicting types need manual review.
            range = value |> String.trim() |> String.replace_suffix(" (#{type})", "")

            with false <- Map.has_key?(acc, type),
                 [_, low, high] <- Regex.run(@range, range) do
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
