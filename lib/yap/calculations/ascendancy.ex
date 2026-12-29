defmodule Yap.Calculations.Ascendancy do
  @moduledoc """
  Spend spare points on verified minor bonuses after Selection chooses
  the connected branches for a complete tree. Surface other affordable
  decisions for the player to inspect and pin.
  """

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
    # Attributes and other calculated inputs can improve the primary
    # result, but only weighted stats have labels in the suggestions.
    goals = for {stat, _, _} <- Objective.priorities(), stat != :refunds, do: stat

    for key <- adjacent(tree, request, profile, nodes),
        route.budget.ascendancy < route.budget.ascendancy_limit,
        effect = Map.take(profile.ascendancies[key], goals),
        bonuses = Enum.sort(Map.drop(effect, Map.keys(profile.blocked))),
        bonuses != [],
        request.goal.kind == :tree or Enum.any?(bonuses, fn {stat, _} -> stat in profile.keys end),
        {:ok, _} <- [Routes.finish(tree, request, :extended, Map.put(nodes, key, true))] do
      %{key: key, cost: 1, benefits: bonuses}
    end
  end

  # A goal can sit on or behind a notable that changes how the character
  # plays. Surface the decision for inspection, never as an automatic buy.
  # Show one affordable example per notable. After the player pins it,
  # the next preview can expose the next decision along that branch.
  def decisions(tree, %{goal: %{kind: :tree}} = request, profile, route)
      when route.budget.ascendancy < route.budget.ascendancy_limit do
    nodes = route.tree["allocated"]

    choices =
      for key <- request.asc,
          not is_map_key(nodes, key),
          benefits = profile.effects[key],
          Enum.any?(benefits, fn {_, value} -> value > 0 end),
          {:ok, path} <- [Routes.review_path(tree, request, nodes, key)],
          [notable] <- [Enum.filter(path, &tree.nodes[&1]["isNotable"])],
          key == notable or is_map_key(profile.ascendancies, key),
          next = Routes.purchases(tree, request, nodes, path),
          [{:ok, spent}] <- [review_costs(tree, request, next, notable)] do
        %{
          key: notable,
          target: key,
          cost: spent - route.budget.ascendancy,
          benefits: Enum.sort(benefits)
        }
      end

    choices
    |> Enum.sort_by(&{&1.cost, -profile.scores[&1.target], &1.target})
    |> Enum.uniq_by(& &1.key)
  end

  def decisions(_, _, _, _), do: []

  # For a choice like Formative Years, quote a cost only if every
  # option leads to a valid path at that price. No choice is saved.
  defp review_costs(tree, request, nodes, key) do
    options = tree.choices["options"][key] || [%{"key" => nodes[key]}]

    for option <- options, uniq: true do
      case Routes.finish(tree, request, :extended, Map.put(nodes, key, option["key"])) do
        {:ok, plan} -> {:ok, plan.budget.ascendancy}
        _ -> :unavailable
      end
    end
  end

  defp adjacent(tree, request, profile, nodes) do
    for key <- Enum.sort(Map.keys(profile.ascendancies)),
        not is_map_key(nodes, key),
        Routes.unlocked?(tree, nodes, key),
        Enum.any?(tree.links[key] || [], &(&1 == request.branch or is_map_key(nodes, &1))),
        do: key
  end
end
