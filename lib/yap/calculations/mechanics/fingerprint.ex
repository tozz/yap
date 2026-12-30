defmodule Yap.Calculations.Mechanics.Fingerprint do
  @moduledoc """
  Permission to reuse a formula is narrower than a change in numbers.
  Remove only fields that a reader actually takes from the new export.
  Unrecognized numbers, the rank set, links, provider, units, recipients,
  conditions, exclusions and all other dependencies still have to match.
  """
  alias Yap.Calculations.Mechanics.{CombatStats, Modifiers, Recurring, Values}

  def digest(data), do: :crypto.hash(:sha256, :erlang.term_to_binary(data, [:deterministic]))

  def signature({kind, _}, {id, [line], %{"stats" => raw} = source, attrs, choices, pool, nil, flags}, _)
      when kind in [:ascendancy, :passive, :override] and map_size(raw) == 1 and is_binary(line) do
    [{stat, amount}] = Map.to_list(raw)
    # Count the displayed amount only once. Never normalize a condition
    # such as "with 10 supports", a glossary target or a stat ID.
    case number(stat, amount, line) do
      nil ->
        nil

      normalized ->
        digest({id, normalized, Map.put(source, "stats", stat), attrs, choices, pool, flags})
    end
  end

  def signature({kind, _}, {gem, %{"effects" => [main | rest]} = data}, effects)
      when kind in [:skill, :support] and effects != [] do
    if Values.valid?(data) and Enum.any?(effects, &(&1.effect == main["id"] and :calculate in &1.capabilities)) do
      levels = Map.new(main["per_level"], fn {key, level} -> {key, prices(level)} end)
      updated = %{main | "per_level" => levels}
      digest({gem, %{data | "effects" => [updated | rest]}})
    end
  end

  def signature(_, _, _), do: nil

  defp number(stat, amount, text) when is_integer(amount) and amount != 0 do
    cond do
      not (Recurring.known?(stat) or CombatStats.known?(stat) or is_list(Modifiers.keys(stat))) ->
        nil

      String.ends_with?(stat, "_+%") and String.starts_with?(text, "#{abs(amount)}% #{direction(amount)} ") ->
        String.replace_prefix(text, "#{abs(amount)}%", "#%")

      amount > 0 and String.starts_with?(text, "+#{amount} to ") ->
        String.replace_prefix(text, "+#{amount} ", "+# ")

      true ->
        nil
    end
  end

  defp number(_, _, _), do: nil

  defp direction(n) when n < 0, do: "reduced"
  defp direction(_), do: "increased"

  defp prices(%{"costs" => costs} = level) when is_map(costs) do
    costs =
      Map.new(costs, fn
        {pool, n} when pool in ~w(Mana ManaPerMinute Life) and is_integer(n) and n > 0 -> {pool, :positive}
        pair -> pair
      end)

    %{level | "costs" => costs}
  end

  defp prices(level), do: level

  def delta(nil, _), do: :added
  def delta(_, nil), do: :removed
  def delta(%{digest: d, name: n}, %{digest: d, name: n}), do: :unchanged
  def delta(%{signature: s, name: n}, %{signature: s, name: n}) when is_binary(s), do: :recalculate
  def delta(_, _), do: :review
end
