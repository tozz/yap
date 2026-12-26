defmodule Yap.Calculations.Detours do
  @moduledoc """
  Look for a useful way through the required sockets. Rejoin the pins via
  promising neighbours, then let every starting path spend up to the same
  ceiling. Preserve the original point-only routes for comparison.
  """

  alias Yap.Calculations
  alias Yap.Calculations.{Ascendancy, Branches, Priorities, Routes, Rules}

  @distance 8
  @junctions 5
  @width 4

  def extra_points, do: @distance

  def ceiling(routes) do
    # A shortcut found only by a tie-breaker must not shrink the
    # primary's allowance. Use it as the baseline if it stands alone.
    cheapest = Enum.min_by(routes, &{&1.mode == :preferred, &1.budget.passive})
    min(cheapest.budget.passive + @distance, capacity(cheapest))
  end

  def search(tree, request, profile, routes, recheck) do
    ceiling = ceiling(routes)
    seeds = Enum.filter(routes, &(&1.budget.passive <= ceiling))
    nodes = Enum.map(seeds, & &1.tree["allocated"])
    {via, failures} = reroute(tree, request, profile, nodes, ceiling)

    fitted =
      for route <- seeds,
          path <- Branches.fitting(tree, request, profile, route, ceiling - route.budget.passive, recheck),
          do: path

    results =
      Calculations.compare(Enum.uniq(nodes ++ via ++ fitted), fn seed ->
        cost = Yap.Builds.Allocation.budget(tree, seed).passive
        grown = improve(tree, request, profile, seed, ceiling - cost)
        Routes.finish(tree, request, :weighted, grown)
      end)

    found = for {:ok, {:ok, route}} <- results, do: route
    {Enum.uniq_by(found, & &1.tree), Enum.uniq(failures ++ failures(results))}
  end

  defp failures(results), do: for({:error, reason} <- results, do: {:weighted, reason})

  def capacity(route), do: route.budget.limit - Enum.max(Map.values(route.sets), fn -> 0 end)

  # With no user pins there is no alternate path to find. A fresh route
  # through a useful junction would silently discard the existing tree.
  defp reroute(_, %{fit_only: true}, _, _, _), do: {[], []}

  # Look beyond the remaining points before pruning. Planning via a
  # notable from the start can cost less than appending it to any seed.
  defp reroute(tree, request, profile, seeds, ceiling) do
    options =
      seeds
      |> Enum.flat_map(&Branches.options(tree, request, Priorities.active(profile, &1), &1, @distance))
      |> Enum.sort_by(&{-&1.score / &1.cost, -&1.score, &1.key})
      |> Enum.uniq_by(& &1.key)

    junctions = options |> prefer_notables(tree) |> Enum.take(@junctions)

    results = Calculations.compare(junctions, &Routes.via(tree, request, &1.key))
    found = for {:ok, {:ok, route}} <- results, route.budget.passive <= ceiling, do: route.tree["allocated"]
    {found, failures(results)}
  end

  defp prefer_notables(options, tree) do
    {named, small} = Enum.split_with(options, &tree.nodes[&1.key]["isNotable"])
    named ++ small
  end

  # A few combinations of short branches often beat spending everything
  # on a single notable. Stop once there is no verified gain to buy.
  def improve(tree, request, profile, nodes, room) do
    profile = Priorities.active(profile, nodes)
    grow(tree, request, profile, [%{nodes: nodes, remaining: room}], nodes)
  end

  defp grow(_, _, _, [], best), do: best

  defp grow(tree, request, profile, frontier, best) do
    choices =
      for state <- frontier,
          branch <- Branches.options(tree, request, profile, state.nodes, state.remaining) |> Enum.take(@width) do
        nodes = Routes.purchases(tree, request, state.nodes, branch.path)
        %{nodes: nodes, remaining: state.remaining - branch.cost}
      end

    next =
      choices
      |> Enum.uniq_by(& &1.nodes)
      |> Enum.sort_by(&Priorities.rank(profile, &1.nodes))
      |> Enum.take(@width)

    case next do
      [] ->
        best

      [first | _] ->
        best = Enum.min_by([best, first.nodes], &Priorities.rank(profile, &1))
        grow(tree, request, profile, next, best)
    end
  end

  def insights(tree, request, profile, route, verify) do
    nodes = route.tree["allocated"]
    profile = profile |> Priorities.for_routes([route]) |> Priorities.active(nodes)
    room = capacity(route) - route.budget.passive
    keys = Map.keys(nodes)

    nearby =
      Branches.options(tree, request, profile, nodes, min(room, @distance))
      |> Stream.filter(&tree.nodes[&1.key]["isNotable"])
      |> Stream.filter(&Map.has_key?(profile.effects, &1.key))
      |> Stream.flat_map(fn branch ->
        extended = Routes.purchases(tree, request, nodes, branch.path)
        for {:ok, plan} <- [Routes.finish(tree, request, :extended, extended)], do: {branch, plan}
      end)
      |> Enum.take(3)
      |> Enum.flat_map(fn {branch, plan} ->
        # A travel purchase on the way to a notable can enable an item
        # that cancels its bonus. Check at most three legal extensions.
        for {:ok, checked} <- [verify.(plan)],
            fitted = Priorities.for_routes(profile, [checked]),
            Priorities.improves_stats?(fitted, [branch.key]),
            Priorities.improves_stats?(fitted, branch.path) do
          %{key: branch.key, cost: branch.cost, benefits: benefits(fitted, branch.path)}
        end
      end)

    sources =
      for key <- Enum.sort(keys), is_map_key(profile.effects, key) do
        %{key: key, benefits: benefits(profile, [key])}
      end

    warnings = Rules.warnings(Map.take(profile.blocked, profile.keys))
    asc = Ascendancy.suggestions(tree, request, profile, route)

    %{
      score: Priorities.weighted(profile, keys),
      benefits: benefits(profile, keys),
      sources: sources,
      nearby: nearby,
      ascendancy: asc,
      decisions: Ascendancy.decisions(tree, request, profile, route),
      warnings: warnings
    }
  end

  defp benefits(profile, keys) do
    values = Priorities.total(profile, keys)
    for key <- profile.keys, is_map_key(values, key), do: {key, values[key]}
  end
end
