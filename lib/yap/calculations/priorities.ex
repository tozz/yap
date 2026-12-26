defmodule Yap.Calculations.Priorities do
  @moduledoc """
  Relative preferences over reviewed passive contributions. Only purchased
  effects enter the comparison. Unresolved effects, item rolls and implied
  combat outcomes are never assigned a value.
  """

  alias Yap.Calculations.{Ascendancy, Objective, Passives, Routes, Rules, Travel}

  def prepare(tree, gear, request, weapon_set \\ nil) do
    %{class: class, goal: goal} = request
    candidate = Routes.purchases(tree, request, %{}, request.ordinary ++ request.asc)
    {entries, _} = Passives.resolve(tree, gear, tree.classes[class], goal.ascendancy, candidate)
    input = %{gear: gear, class: class}
    keys = List.delete(Objective.priorities(goal), :refunds)

    {effects, restrictions, attributes, modifiers} =
      for {key, entry} <- entries, reduce: {%{}, %{}, %{}, %{}} do
        {effects, restrictions, attributes, modifiers} ->
          values = Rules.contributions(entry, input)
          bonuses = Map.take(values, keys)
          blockers = Rules.blockers(values)

          gains =
            if Travel.flexible?(request, key, candidate[key]) do
              %{travel: 1}
            else
              Map.take(values, [:str, :dex, :int])
            end

          modifiers = if equipment_modifier?(values), do: Map.put(modifiers, key, 1), else: modifiers
          {put(effects, key, bonuses), put(restrictions, key, blockers), put(attributes, key, gains), modifiers}
      end

    # Common integer scale keeps comparisons deterministic across workers.
    factors =
      for {key, _, scale} <- Objective.priorities(), weight = goal.weights[key], into: %{} do
        {key, div(60 * weight, scale)}
      end

    original = MapSet.new(Map.keys(request.original))

    %{
      keys: keys,
      effects: effects,
      scores: scores(effects, factors, original),
      original: original,
      attributes: attributes,
      modifiers: modifiers,
      ascendancies: Ascendancy.verified(tree, request, entries, input),
      factors: factors,
      weapon_set: weapon_set,
      restrictions: restrictions,
      blocked: %{}
    }
  end

  # A percentage bonus cannot be valued like a flat attribute. Nominate
  # the socket and let the equipped items determine its actual benefit.
  defp equipment_modifier?(values) do
    Enum.any?([:str_percent, :dex_percent, :int_percent], &(Map.get(values, &1, 0) > 0)) or
      Enum.any?([:requirements, :weapon_requirements], &(Map.get(values, &1, 0) < 0))
  end

  defp put(map, _, values) when map_size(values) == 0, do: map
  defp put(map, key, values), do: Map.put(map, key, values)

  # Apply restrictions to the actual path. Refunding a keystone can
  # make a goal useful again. Optional branches never buy keystones.
  def active(%{restrictions: restrictions} = profile, _) when map_size(restrictions) == 0, do: profile

  def active(profile, nodes) do
    blocked =
      for {key, rules} <- profile.restrictions, is_map_key(nodes, key), reduce: %{} do
        acc -> Map.merge(acc, rules, fn _, left, right -> left ++ right end)
      end

    if blocked == %{} do
      profile
    else
      restrict(%{profile | restrictions: %{}}, blocked)
    end
  end

  # A shared passive can help on either weapon set. Discover compares
  # a specific set. Only confirmed restrictions common to every relevant
  # loadout apply here. Recheck each final route independently because an
  # attribute change can activate (or disable) an item.
  def for_routes(profile, routes) do
    blocked =
      for route <- routes,
          {set, %{blockers: blockers}} <- route.changes,
          profile.weapon_set in [nil, set],
          reduce: nil do
        nil -> blockers
        common -> Map.intersect(common, blockers, fn _, left, right -> Enum.uniq(left ++ right) end)
      end

    # Each checked loadout already evaluated its passives together with
    # item conversions. Reapplying a shared keystone in isolation would
    # undo those conversions. Keep path-dependent restrictions for search.
    remaining =
      Map.reject(profile.restrictions, fn {key, _} ->
        Enum.all?(routes, &is_map_key(&1.tree["allocated"], key))
      end)

    restrict(%{profile | restrictions: remaining}, blocked || %{})
  end

  defp restrict(profile, blocked) when map_size(blocked) == 0, do: profile

  defp restrict(profile, blocked) do
    keys = Map.keys(blocked)

    effects =
      for {key, bonuses} <- profile.effects, reduce: %{} do
        acc -> put(acc, key, Map.drop(bonuses, keys))
      end

    %{
      profile
      | effects: effects,
        scores: scores(effects, profile.factors, profile.original),
        blocked: Map.merge(profile.blocked, blocked, fn _, left, right -> Enum.uniq(left ++ right) end)
    }
  end

  defp scores(effects, factors, original) do
    values = Map.new(effects, fn {key, benefits} -> {key, score(benefits, factors)} end)

    # Keeping a socket is the same as avoiding one refund. Credit it
    # during path selection too, including sockets with no tracked stats.
    case factors[:refunds] do
      nil -> values
      credit -> Enum.reduce(original, values, &Map.update(&2, &1, credit, fn n -> n + credit end))
    end
  end

  defp score(values, factors), do: Enum.sum_by(values, fn {key, value} -> factors[key] * value end)

  def without_refunds(profile) do
    factors = Map.delete(profile.factors, :refunds)
    %{profile | factors: factors, scores: scores(profile.effects, factors, profile.original)}
  end

  # Explore a second mix by giving less priority to bonuses already
  # abundant on this path. Final comparisons always use the user's weights.
  def spread(profile, nodes) do
    amounts = total(profile, Map.keys(nodes))

    factors =
      for {key, _, unit} <- Objective.priorities(), weight = profile.factors[key], into: %{} do
        covered = max(0, Map.get(amounts, key, 0))
        {key, max(1, div(weight * 4 * unit, 4 * unit + covered))}
      end

    %{profile | scores: scores(profile.effects, factors, profile.original)}
  end

  def totals(profile, %{tree: tree} = route), do: totals(for_routes(profile, [route]), tree["allocated"])
  def totals(profile, nodes), do: total(active(profile, nodes), Map.keys(nodes))

  def total(profile, keys) do
    Enum.reduce(keys, %{}, fn key, acc ->
      case profile.effects[key] do
        nil -> acc
        effects -> Rules.add(acc, effects)
      end
    end)
  end

  def benefit(profile, keys), do: Enum.sum_by(keys, &Map.get(profile.scores, &1, 0))

  # Avoiding a refund can earn credit during the search, but by itself
  # it is not a stat boost to advertise on a nearby notable.
  def improves_stats?(profile, keys), do: score(total(profile, keys), profile.factors) > 0

  def refunds(profile, nodes), do: Enum.count(profile.original, &(not is_map_key(nodes, &1)))

  def rank(profile, %{tree: tree} = route), do: rank(for_routes(profile, [route]), tree["allocated"])

  def rank(profile, nodes) do
    refunds = refunds(profile, nodes)
    score = benefit(active(profile, nodes), Map.keys(nodes))
    {-score, refunds, map_size(nodes)}
  end
end
