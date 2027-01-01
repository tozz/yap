defmodule Yap.Builds.Skills do
  @moduledoc """
  Validate skill sockets against the pinned catalogue, independently of
  the browser picker. Each milestone is a separate loadout.
  """

  alias Yap.Gems

  def catalogue(tree, %{"gem_revision" => revision} = plan) do
    with true <- uses_gems?(plan),
         {:ok, %{"patch" => patch, "gems" => gems}} <- Gems.fetch(revision),
         true <- Gems.patch(tree.version) == patch do
      {:ok, gems}
    else
      _ -> :error
    end
  end

  def catalogue(_, _), do: {:ok, %{}}

  defp uses_gems?(plan) do
    steps = plan["milestones"]
    Map.has_key?(plan, "skills") or (is_list(steps) and Enum.any?(steps, &match?(%{"skills" => _}, &1)))
  end

  def valid?(tree, catalogue, %{"skills" => rows, "allocated" => nodes}) when is_list(rows) and length(rows) in 1..9 do
    sets = if Map.has_key?(nodes, tree.choices["manifold"]), do: ~w(all 1 2 3 12 13 23), else: ~w(all 1 2)

    Enum.all?(rows, &valid_row?(&1, sets, catalogue)) and
      unique?(Enum.map(rows, & &1["id"])) and
      unique?(for row <- rows, key <- row["supports"], exclusive?(catalogue[key]), do: key)
  end

  def valid?(_, _, %{"skills" => _}), do: false
  def valid?(_, _, _), do: true

  defp valid_row?(%{"id" => key, "set" => set, "supports" => ids} = row, sets, gems)
       when map_size(row) == 3 and is_binary(key) and is_list(ids) and length(ids) <= 5 do
    with true <- set in sets and unique?(ids),
         %{"parts" => parts} <- gems[key],
         true <- set == "all" or not Enum.any?(parts, &("ReserveInAllSets" in &1["types"])),
         supports = Enum.map(ids, &Map.get(gems, &1)),
         true <- Enum.all?(supports, &match?(%{"kind" => "support"}, &1)),
         true <- unique?(Enum.flat_map(supports, & &1["families"])) do
      # Each support must affect at least one of the skill's granted effects.
      linked = Enum.flat_map(parts, &linked(&1, supports))
      Enum.all?(supports, &(&1 in linked))
    else
      _ -> false
    end
  end

  defp valid_row?(_, _, _), do: false

  defp unique?(values), do: length(values) == MapSet.size(MapSet.new(values))
  defp exclusive?(support), do: support["lineage"] or support["spirit"] != nil

  @doc "Supports that affect one granted effect, after accounting for added types."
  def linked(part, supports), do: linked(part, supports, [])

  # Resolve added types in waves. A support cannot supply its own
  # prerequisite, and another support can invalidate it by adding a type.
  defp linked(part, remaining, accepted) do
    {types, minions} = add_types(part, accepted)

    case Enum.split_with(remaining, &matches?(&1, types, minions)) do
      {[], _} ->
        Enum.filter(accepted, fn support ->
          {types, minions} = add_types(part, List.delete(accepted, support))
          matches?(support, types, minions)
        end)

      {new, rest} ->
        linked(part, rest, new ++ accepted)
    end
  end

  defp add_types(part, supports) do
    types = part["types"] ++ Enum.flat_map(supports, & &1["adds"])
    minions = part["minions"] ++ Enum.flat_map(supports, & &1["minions"])
    {types, minions}
  end

  defp matches?(support, types, minions) do
    # A player-only strike cannot borrow Strike from a summoned zombie.
    # The player's own hit can still qualify independently.
    allowed_types =
      if minions == [] or support["ignore_minions"] or evaluate(support["excluded"], ["UsedByProxy" | types]) do
        types
      else
        types ++ minions
      end

    not evaluate(support["excluded"], types) and
      (support["allowed"] == [] or evaluate(support["allowed"], allowed_types))
  end

  defp evaluate(tokens, types) do
    tokens
    |> Enum.reduce([], fn
      "OR", [a, b | rest] -> [a or b | rest]
      "AND", [a, b | rest] -> [a and b | rest]
      "NOT", [a | rest] -> [not a | rest]
      type, stack -> [type in types | stack]
    end)
    |> Enum.any?()
  end
end
