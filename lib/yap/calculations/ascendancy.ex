defmodule Yap.Calculations.Ascendancy do
  @moduledoc """
  Spend spare points on verified minor bonuses after Selection chooses
  the connected branches for a complete tree. Surface other affordable
  decisions for the player to inspect and pin.
  """

  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Objective, Priorities, Routes, Rules}

  def verified(tree, request, entries, input) do
    for key <- request.asc,
        bonuses = minor_bonuses(tree, key, entries[key], input),
        map_size(bonuses) > 0,
        into: %{},
        do: {key, bonuses}
  end

  @doc "Only verified, optional minor bonuses qualify as independent Ascendancy purchases."
  def minor_bonuses(tree, key, entry, input) do
    node = tree.nodes[key]

    if node["isKeystone"] != true and node["isNotable"] != true and node["isFree"] != true and
         (node["grantedPassivePoints"] || 0) == 0 and not is_map_key(tree.choices["conversions"], key) do
      Rules.verified_bonuses(entry, input)
    else
      %{}
    end
  end

  def allocate(tree, request, profile, nodes) do
    room = request.limits["ascendancy"] - Yap.Builds.Allocation.budget(tree, nodes).ascendancy
    active = Priorities.active(profile, nodes)

    # Keep several connected combinations while there is room. At equal
    # value the shorter branch wins, leaving points for manual choices.
    search(tree, request, active, [nodes], nodes, room)
  end

  # A small attribute bonus can enable equipment without directly
  # improving the selected stat. Try it before spending ordinary points
  # on travel, keeping the original routes in the same comparison.
  def fitting(tree, request, profile, routes, verify) do
    for %{equipment_needs: {[_ | _], _}} = route <- routes,
        route.budget.ascendancy < route.budget.ascendancy_limit,
        nodes = route.tree["allocated"],
        key <- adjacent(tree, request, profile, nodes),
        is_map_key(profile.attributes, key) or is_map_key(profile.modifiers, key),
        {:ok, plan} <- [Routes.finish(tree, request, route.mode, Map.put(nodes, key, true))],
        {:ok, fitted} <- [verify.(plan)],
        fitted.equipment_needs != route.equipment_needs do
      fitted
    end
    |> Enum.take(2)
  end

  defp search(_, _, _, [], best, _), do: best
  defp search(_, _, _, _, best, 0), do: best

  defp search(tree, request, profile, plans, best, room) do
    next =
      for nodes <- plans,
          key <- adjacent(tree, request, profile, nodes),
          Map.get(profile.scores, key, 0) > 0,
          is_map_key(profile.effects, key) or Map.get(profile.prices, key, 0) > 0,
          uniq: true,
          do: Map.put(nodes, key, true)

    ranked = next |> Enum.sort_by(&Priorities.rank(profile, &1)) |> Enum.take(12)
    best = Enum.min_by([best | ranked], &Priorities.rank(profile, &1))
    search(tree, request, profile, ranked, best, room - 1)
  end

  def suggestions(tree, request, profile, route) do
    nodes = route.tree["allocated"]
    refunds = if route.budget.ascendancy < route.budget.ascendancy_limit, do: 0, else: 1
    optional = if refunds == 0, do: [], else: replaceable(tree, request, profile, nodes)

    # Attributes and other calculated inputs can improve the primary
    # result, but only weighted stats have labels in the suggestions.
    goals = for {stat, _, _} <- Objective.priorities(), stat != :refunds, do: stat

    for key <- adjacent(tree, request, profile, nodes),
        refunds == 0 or optional != [],
        effect = Map.take(profile.ascendancies[key], goals),
        bonuses = Enum.sort(Map.drop(effect, Map.keys(profile.blocked))),
        bonuses != [],
        request.goal.kind == :tree or Enum.any?(bonuses, fn {stat, _} -> stat in profile.keys end),
        affordable?(tree, request, Map.put(nodes, key, true), key, optional, refunds) do
      %{key: key, cost: 1, benefits: bonuses, refunds: refunds}
    end
  end

  # A full preview can still offer an alternative. Only optional
  # purchases added by this plan without a goal score may be exchanged.
  defp replaceable(tree, %{purpose: :routes, goal: %{kind: :tree}} = request, profile, nodes) do
    for key <- request.asc ++ request.asc_choices,
        is_map_key(nodes, key),
        not is_map_key(request.required, key),
        not is_map_key(request.original, key),
        tree.nodes[key]["isFree"] != true,
        Map.get(profile.scores, key, 0) <= 0,
        do: key
  end

  defp replaceable(_, _, _, _), do: []

  # A goal can sit on or behind a notable that changes how the character
  # plays. Surface the decision for inspection, never as an automatic buy.
  # Show one affordable example per notable. After the player pins it,
  # the next preview can expose the next decision along that branch.
  def decisions(tree, %{goal: %{kind: :tree}} = request, profile, route)
      when route.budget.ascendancy < route.budget.ascendancy_limit or request.purpose == :routes do
    nodes = route.tree["allocated"]
    remaining = route.budget.ascendancy_limit - route.budget.ascendancy

    optional = replaceable(tree, request, profile, nodes)

    choices =
      for key <- request.asc,
          not is_map_key(nodes, key),
          benefits = profile.effects[key],
          Enum.any?(benefits, fn {_, value} -> value > 0 end),
          {:ok, path} <- [Routes.review_path(tree, request, nodes, key)],
          [notable] <- [Enum.filter(path, &tree.nodes[&1]["isNotable"])],
          key == notable or is_map_key(profile.ascendancies, key),
          next = Routes.purchases(tree, request, nodes, path),
          additions = Map.drop(next, Map.keys(nodes)),
          cost = Allocation.set_cost(tree, additions),
          refunds = max(0, cost - remaining),
          affordable?(tree, request, next, notable, optional, refunds) do
        %{
          key: notable,
          target: key,
          cost: cost,
          refunds: refunds,
          benefits: Enum.sort(benefits)
        }
      end

    choices
    |> Enum.sort_by(&{&1.cost, -profile.scores[&1.target], &1.target})
    |> Enum.uniq_by(& &1.key)
  end

  def decisions(_, _, _, _), do: []

  # A full tree may still be replanned. Quote a replacement only if
  # removing the same optional points leaves a legal tree for every
  # variant. At most eight paid points can enter this search.
  defp affordable?(tree, request, nodes, key, _, 0) do
    options = tree.choices["options"][key] || [%{"key" => nodes[key]}]

    Routes.ascendancy_pin?(tree, request, nodes, key) and
      Enum.all?(options, fn option ->
        match?({:ok, _}, Routes.finish(tree, request, :extended, Map.put(nodes, key, option["key"])))
      end)
  end

  defp affordable?(_, _, _, _, optional, n) when length(optional) < n, do: false

  defp affordable?(tree, request, nodes, key, [step | rest], n) do
    affordable?(tree, request, Map.delete(nodes, step), key, rest, n - 1) or
      affordable?(tree, request, nodes, key, rest, n)
  end

  defp adjacent(tree, request, profile, nodes) do
    for key <- Enum.sort(Map.keys(profile.ascendancies)),
        not is_map_key(nodes, key),
        Routes.unlocked?(tree, nodes, key),
        Enum.any?(tree.links[key] || [], &(&1 == request.branch or is_map_key(nodes, &1))),
        do: key
  end
end
