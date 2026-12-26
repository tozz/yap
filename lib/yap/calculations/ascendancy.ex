defmodule Yap.Calculations.Ascendancy do
  @moduledoc """
  Optional Ascendancy steps for a complete tree. Only buy a socket if
  its entire effect is a set of reviewed positive modifiers. Permissions,
  conversions, choices and playstyle changes still need an explicit pin.
  """

  alias Yap.Calculations.{Objective, Priorities, Routes, Rules}

  def verified(tree, request, entries, input) do
    goals = for {stat, _, _} <- Objective.priorities(), stat != :refunds, do: stat

    for key <- request.asc,
        node = tree.nodes[key],
        node["isKeystone"] != true and node["isNotable"] != true and node["isFree"] != true,
        (node["grantedPassivePoints"] || 0) == 0,
        not is_map_key(tree.choices["conversions"], key),
        bonuses = Map.take(Rules.verified_bonuses(entries[key], input), goals),
        map_size(bonuses) > 0,
        into: %{},
        do: {key, bonuses}
  end

  def allocate(tree, request, profile, route) do
    nodes = route.tree["allocated"]
    room = route.budget.ascendancy_limit - route.budget.ascendancy
    active = Priorities.active(profile, nodes)

    # Keep several connected combinations while there is room. At equal
    # value the shorter branch wins, leaving points for manual choices.
    search(tree, request, active, [nodes], nodes, room)
  end

  defp search(_, _, _, [], best, _), do: best
  defp search(_, _, _, _, best, 0), do: best

  defp search(tree, request, profile, plans, best, room) do
    next =
      for nodes <- plans,
          key <- adjacent(tree, request, profile, nodes),
          is_map_key(profile.effects, key),
          Map.get(profile.scores, key, 0) > 0,
          uniq: true,
          do: Map.put(nodes, key, true)

    ranked = next |> Enum.sort_by(&Priorities.rank(profile, &1)) |> Enum.take(12)
    best = Enum.min_by([best | ranked], &Priorities.rank(profile, &1))
    search(tree, request, profile, ranked, best, room - 1)
  end

  def suggestions(tree, request, profile, route) do
    nodes = route.tree["allocated"]

    for key <- adjacent(tree, request, profile, nodes),
        route.budget.ascendancy < route.budget.ascendancy_limit,
        effect = profile.ascendancies[key],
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
