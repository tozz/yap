defmodule Yap.Calculations.ClusterBudget do
  @moduledoc """
  Choose a set of passive clusters within a point allowance. Branches
  supplies one priced path to each useful endpoint. On that forest we
  can solve the tree knapsack problem exactly, paying for common travel
  only once. Other paths through the full graph are explored separately.
  """

  alias Yap.Calculations.{Branches, Routes}

  def extend(tree, request, profile, nodes, room, mode \\ :best) do
    steps = Branches.options(tree, request, profile, nodes, room)
    keys = purchases(steps, profile.scores, room, mode)
    Routes.purchases(tree, request, nodes, keys)
  end

  @doc false
  def purchases(steps, scores, room, mode \\ :best) do
    # A radius purchase is a legal leaf, but the path through it must
    # still pay for travel from the class start. Keep its physical parent
    # for the connected case and its direct option for the detached case.
    {direct, branches} = Enum.split_with(steps, &match?([_], &1.path))

    physical =
      for %{path: path} <- branches, reduce: %{} do
        parents -> attach(path, length(path), parents)
      end

    roots = Map.new(direct, fn %{path: [key]} -> {key, {1, nil}} end)
    parents = Map.merge(roots, physical)
    shortcuts = MapSet.new(for key <- Map.keys(roots), {_, parent} <- [physical[key]], parent, do: key)
    children = Enum.group_by(parents, fn {_, {_, parent}} -> parent end, &elem(&1, 0))

    {table, _} = solve(%{children: children, scores: scores, shortcuts: shortcuts, room: room}, nil)

    table
    |> Enum.max_by(fn {cost, {score, _}} -> {mode == :exact and cost == room, score, -cost} end)
    |> then(fn {_, {_, keys}} -> keys end)
  end

  defp attach([], _, parents), do: parents

  defp attach([key | rest], depth, parents) do
    edge = {depth, List.first(rest)}
    parents = Map.update(parents, key, edge, &min(&1, edge))
    attach(rest, depth - 1, parents)
  end

  @empty %{0 => {0, []}}

  # Each table records the best purchases for an exact cost. Without
  # access to the parent we can still buy any of the radius leaves.
  defp solve(forest, key) do
    purchase = {Map.get(forest.scores, key, 0), [key]}
    connected = if is_nil(key), do: @empty, else: %{1 => purchase}

    detached =
      if MapSet.member?(forest.shortcuts, key) do
        Map.put(@empty, 1, purchase)
      else
        @empty
      end

    {connected, detached} =
      forest.children
      |> Map.get(key, [])
      |> Enum.sort()
      |> Enum.reduce({connected, detached}, fn child, {joined, loose} ->
        {subtree, leaves} = solve(forest, child)
        {combine(joined, subtree, forest.room), combine(loose, leaves, forest.room)}
      end)

    choices = Map.merge(connected, detached, fn _, left, right -> max(left, right) end)
    {choices, detached}
  end

  defp combine(table, options, _) when options == @empty, do: table

  defp combine(table, options, room) do
    for {used, {amount, keys}} <- table,
        {cost, {gain, extra}} <- options,
        cost > 0,
        total = used + cost,
        total <= room,
        reduce: table do
      merged ->
        case merged[total] do
          {score, _} when score >= amount + gain -> merged
          _ -> Map.put(merged, total, {amount + gain, extra ++ keys})
        end
    end
  end
end
