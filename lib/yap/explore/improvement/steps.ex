defmodule Yap.Explore.Improvement.Steps do
  @moduledoc """
  Find a usable order for a coordinated upgrade. Up to two pieces, two
  support sockets and one passive exchange produce a small set of states.
  Check each legal subset once. Each step must preserve the previous
  result, meet the Life floor and keep the build working on every set.
  Moves that cannot be separated safely stay together.
  """
  alias Yap.Explore.CombatLinks

  def order(ctx, candidate, measure) do
    link = candidate[:support]
    tree = candidate.cost > 0
    swaps = candidate.swaps
    changes = moves(link, tree, swaps)

    if length(changes) > 1 do
      links = if link, do: [nil, link | CombatLinks.singles(ctx, link)], else: [nil]

      states =
        for change <- links,
            allocated <- Enum.uniq([false, tree]),
            items <- subsets(swaps),
            keys = moves(change, allocated, items),
            keys != [] and keys != changes,
            result = measure.(change, allocated, items),
            result.value >= ctx.baseline.value and result.value <= candidate.value,
            do: {keys, result}

      rank(states, changes)
    else
      []
    end
  end

  defp subsets([]), do: [[]]
  defp subsets([one]), do: [[], [one]]
  defp subsets([a, b]), do: [[], [a], [b], [a, b]]

  defp moves(link, tree, swaps) do
    items = Enum.map(swaps, & &1.slot)
    passives = if tree, do: [:tree], else: []

    gems =
      if link do
        additions = for entry <- link.additions, do: {:add, entry.id, entry.name}
        removed = for entry <- link.removed, do: {:remove, entry.id, entry.name}
        removed ++ additions
      else
        []
      end

    items ++ passives ++ gems
  end

  @doc false
  def rank(states, changes) do
    paths =
      states
      |> Enum.sort_by(fn {keys, _} -> length(keys) end)
      |> Enum.reduce([], fn {keys, result}, paths ->
        {previous, route} = prefix(paths, keys, result.value)
        [{keys, route ++ [%{moves: keys -- previous, result: result}]} | paths]
      end)

    {previous, route} = prefix(paths, changes, :final)
    route ++ [%{moves: changes -- previous, result: :final}]
  end

  defp prefix(paths, next, ceiling) do
    paths
    |> Stream.filter(fn {keys, route} ->
      keys != next and keys -- next == [] and (ceiling == :final or List.last(route).result.value <= ceiling)
    end)
    |> Enum.max_by(fn {_, route} -> {length(route), Enum.map(route, & &1.result.value)} end, fn -> {[], []} end)
  end
end
