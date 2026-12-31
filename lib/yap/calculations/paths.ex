defmodule Yap.Calculations.Paths do
  @moduledoc """
  Join terminals in an undirected, vertex-weighted passive graph. Missing
  weights mean forbidden sockets. The connected start (possibly several
  equivalent roots) is free. Never infer costs from map coordinates.
  """

  @width 6

  def connect(links, weights, roots, targets) do
    {links, start} = starts(links, Enum.sort(roots))
    weights = Map.merge(weights, Map.new(start, &{&1, 0}))
    wanted = Enum.sort(Enum.uniq(targets) -- MapSet.to_list(start))

    with {:ok, joined} <- join(links, weights, start, wanted) do
      {:ok, MapSet.difference(joined, start)}
    end
  end

  defp starts(links, [_] = roots), do: {links, MapSet.new(roots)}

  # Extra class starts and world sockets already connected through a
  # purchased tree are equivalent even if they are in different components.
  defp starts(links, roots) do
    links = Enum.reduce(roots, links, &Map.update(&2, &1, [:origin], fn adjacent -> [:origin | adjacent] end))
    {Map.put(links, :origin, roots), MapSet.new([:origin | roots])}
  end

  defp join(_, _, start, []), do: {:ok, start}

  defp join(links, weights, start, wanted) do
    from_start = distances(links, weights, start, wanted)

    case Enum.find(wanted, &(not Map.has_key?(from_start, &1))) do
      nil -> {:ok, plan(links, weights, start, wanted, from_start)}
      key -> {:error, {:unreachable, key}}
    end
  end

  defp plan(_, _, start, [key], from_start), do: trace(from_start, key, start)

  # Three terminals have a common junction in a minimum tree. Every field
  # pays for that socket, so remove two charges before comparing junctions.
  # For more pins, seed every pair before bounding the number of partial
  # trees. A pin along a shared trail is already satisfied.
  defp plan(links, weights, start, wanted, from_start) do
    fields = Map.new(wanted, &{&1, distances(links, weights, [&1])})

    seeds =
      for a <- wanted, b <- wanted, a < b do
        left = fields[a]
        right = fields[b]

        {_, joint} =
          Enum.reduce(from_start, nil, fn {key, {cost, _}}, best ->
            total = cost + elem(left[key], 0) + elem(right[key], 0) - 2 * weights[key]
            cheaper(best, {total, key})
          end)

        branch = trace(from_start, joint, start)
        trace(left, joint, trace(right, joint, branch))
      end

    grow(seeds, fields, wanted, weights)
  end

  defp grow(seeds, fields, wanted, weights) do
    ranked =
      seeds
      |> Enum.uniq()
      |> Enum.map(fn seed ->
        pending = for key <- wanted, not MapSet.member?(seed, key), do: key
        cost = Enum.sum_by(seed, &weights[&1])
        # Each step can satisfy multiple pins. Use the farthest outstanding
        # connection as a lower bound, then prefer more complete trees.
        next = for key <- pending, do: {key, nearest(fields[key], seed, weights)}
        remaining = Enum.reduce(next, 0, fn {_, {distance, _}}, acc -> max(acc, distance) end)
        {cost + remaining, length(pending), Enum.sort(seed), next, seed}
      end)
      |> Enum.sort()
      |> Enum.take(@width)

    case ranked do
      [{_, _, _, [], joined} | _] ->
        joined

      _ ->
        # Retain completed routes while pursuing cheaper partial routes.
        more =
          Enum.flat_map(ranked, fn
            {_, _, _, [], joined} -> [joined]
            {_, _, _, next, seed} -> for {key, {_, joint}} <- next, do: trace(fields[key], joint, seed)
          end)

        grow(more, fields, wanted, weights)
    end
  end

  # A separate weapon branch must touch the new shared tree. Any adjacent
  # legal socket suffices, without routing through a set-specific purchase.
  def attach(links, weights, connected, groups) do
    Enum.reduce_while(groups, {:ok, connected}, fn anchors, {:ok, current} ->
      if MapSet.disjoint?(anchors, current) do
        field = distances(links, weights, anchors)

        case nearest(field, current, weights) do
          nil -> {:halt, {:error, :weapon_set}}
          {_, joint} -> {:cont, {:ok, trace(field, joint, current)}}
        end
      else
        {:cont, {:ok, current}}
      end
    end)
  end

  defp nearest(field, seed, weights) do
    Enum.reduce(seed, nil, fn key, best ->
      case field[key] do
        nil -> best
        {distance, _} -> cheaper(best, {distance - weights[key], key})
      end
    end)
  end

  defp cheaper(nil, candidate), do: candidate
  defp cheaper(best, candidate), do: min(best, candidate)

  defp trace(_, nil, nodes), do: nodes

  defp trace(field, key, nodes) do
    {_, previous} = Map.fetch!(field, key)
    trace(field, previous, MapSet.put(nodes, key))
  end

  defp distances(links, weights, roots, targets \\ []) do
    field = Map.new(roots, &{&1, {Map.fetch!(weights, &1), nil}})
    queue = :gb_sets.from_list(for {key, {cost, _}} <- field, do: {cost, key})
    visit(links, weights, queue, field, targets)
  end

  # Cost of entering a vertex is independent of its predecessor. Visiting
  # the cheapest predecessor first makes the first discovered cost final.
  # A single destination can stop there. Multiple pins need the complete
  # field to compare junctions, even after reaching every pin.
  defp visit(_, _, _, field, [key]) when is_map_key(field, key), do: field

  defp visit(links, weights, queue, field, targets) do
    if :gb_sets.is_empty(queue) do
      field
    else
      {{cost, key}, queue} = :gb_sets.take_smallest(queue)

      {queue, field} =
        Enum.reduce(Map.get(links, key, []), {queue, field}, fn
          id, {_, seen} = acc when is_map_key(seen, id) or not is_map_key(weights, id) ->
            acc

          id, {pending, seen} ->
            distance = cost + Map.fetch!(weights, id)
            {:gb_sets.insert({distance, id}, pending), Map.put(seen, id, {distance, key})}
        end)

      visit(links, weights, queue, field, targets)
    end
  end
end
