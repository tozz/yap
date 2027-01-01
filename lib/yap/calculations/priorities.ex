defmodule Yap.Calculations.Priorities do
  @moduledoc """
  Rank tree proposals by the selected calculated result, then by
  weighted passive bonuses. The search estimates the cost and benefit
  of new paths before the final equipment and skill checks.
  """

  alias Yap.Calculations.{Ascendancy, Character, Objective, Passives, Routes, Rules, Target, Travel, Viper}
  alias Yap.Calculations.Mechanics.{CombatStats, SmallPassives}

  @attributes [:str, :dex, :int]

  @doc "Can a weighted goal, measured objective or equipment fit give this bonus a positive price?"
  def selectable?(stat, value) when is_number(value) do
    equipment_modifier?(%{stat => value}) or
      (value > 0 and
         (stat in @attributes or List.keymember?(Objective.priorities(), stat, 0) or
            Character.rating_bonus?(stat) or Viper.rate_bonus?(stat)))
  end

  def selectable?(_, _), do: false

  def prepare(tree, gear, request, weapon_set \\ nil, target \\ nil) do
    goal = request.goal
    keys = List.delete(Objective.priorities(goal), :refunds)
    build(tree, gear, request, weapon_set, target, keys, factors(goal), false)
  end

  # Common integer scale keeps comparisons deterministic across workers.
  defp factors(goal) do
    for {key, _, scale} <- Objective.priorities(), weight = goal.weights[key], into: %{} do
      {key, div(60 * weight, scale)}
    end
  end

  @doc "Break ties on the same goal after applying the fitted character’s restrictions."
  def fitted(goal, report) do
    for {stat, factor} <- factors(goal),
        stat != :refunds and not is_map_key(report.blockers, stat),
        value = report.totals[stat],
        reduce: 0 do
      sum -> sum + factor * value
    end
  end

  @doc "Nomination prices for a replay. These are never player weights."
  def combat(tree, gear, request, weapon_set, factors) do
    build(tree, gear, request, weapon_set, nil, Map.keys(factors), factors, true)
  end

  defp build(tree, gear, request, weapon_set, target, keys, factors, replay?) do
    %{class: class, goal: goal} = request
    candidate = Routes.purchases(tree, request, %{}, request.ordinary ++ request.asc)
    candidate = Ascendancy.Selection.variants(request, candidate)
    {entries, _} = Passives.resolve(tree, gear, tree.classes[class], goal.ascendancy, candidate)
    # Ascendancies retained from a previous tree are already required.
    # An amplifier in the wider candidate pool must not affect prices.
    fixed = Map.take(entries, Map.keys(request.required))
    input = %{gear: gear, class: class, passives: fixed, ascendancy: goal.ascendancy}
    amplified = replay? and SmallPassives.active?(input)

    {all, restrictions, attributes, modifiers} =
      for {key, entry} <- entries, reduce: {%{}, %{}, %{}, %{}} do
        {effects, restrictions, attributes, modifiers} ->
          values = Rules.contributions(entry, input)
          values = if replay?, do: combat_stats(values, entry, amplified), else: values
          blockers = Rules.blockers(values)

          gains =
            if not Map.get(entry, :withheld, false) and Travel.flexible?(request, key, candidate[key]) do
              %{travel: 1}
            else
              Map.take(values, @attributes)
            end

          modifiers = if equipment_modifier?(values), do: Map.put(modifiers, key, 1), else: modifiers
          {put(effects, key, values), put(restrictions, key, blockers), put(attributes, key, gains), modifiers}
      end

    effects =
      for {key, values} <- all, reduce: %{} do
        acc -> put(acc, key, Map.take(values, keys))
      end

    target = Target.index(target, all)

    original = MapSet.new(Map.keys(request.original))

    %{
      keys: keys,
      effects: effects,
      target: target,
      prices: Target.prices(target, request.required),
      original: original,
      attributes: attributes,
      modifiers: modifiers,
      ascendancies: Ascendancy.verified(tree, request, entries, input),
      factors: factors,
      weapon_set: weapon_set,
      restrictions: restrictions,
      blocked: %{}
    }
    |> reprice(factors)
  end

  # Read the same raw amounts as Interactions.Context without folding them
  # into general character totals. The equipped attack sets their prices.
  defp combat_stats(values, entry, amplified) do
    for %{source: %{"stats" => raw}} = passive when is_map(raw) <- [entry, entry.choice],
        not Map.get(passive, :withheld, false),
        {key, amount} when is_integer(amount) <- raw,
        field = CombatStats.replay_field(key),
        value = SmallPassives.combat_stat(passive, amplified, key, amount),
        reduce: values do
      acc -> Map.update(acc, field, value, &(&1 + value))
    end
  end

  # A percentage bonus cannot be valued like a flat attribute. Nominate
  # the socket and let the equipped items determine its actual benefit.
  defp equipment_modifier?(values) do
    Enum.any?([:str_percent, :dex_percent, :int_percent, :quiver_effect], &(Map.get(values, &1, 0) > 0)) or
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

    blocked = Map.merge(profile.blocked, blocked, fn _, left, right -> Enum.uniq(left ++ right) end)
    reprice(%{profile | effects: effects, blocked: blocked}, profile.factors)
  end

  # A local respec starts with a measured set. Its keystones are fixed.
  # The final comparison still checks the candidate's actual item effects.
  def for_set(profile, blocked), do: restrict(%{profile | restrictions: %{}}, blocked)

  # For additive path estimates even all the secondary preferences
  # together cannot outweigh one unit of the primary. Keep the two
  # scores separate for exact ranking and for explanations.
  defp reprice(profile, factors) do
    secondary = scores(profile.effects, factors, profile.original)

    scores =
      if profile.target do
        scale = 1 + Enum.sum_by(secondary, fn {_, score} -> abs(score) end)

        for {key, price} <- profile.prices, into: secondary do
          {key, price * scale + Map.get(secondary, key, 0)}
        end
      else
        secondary
      end

    Map.merge(profile, %{scores: scores, secondary: secondary})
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
    reprice(%{profile | factors: factors}, factors)
  end

  def tie_breakers?(%{target: %Target{}, factors: weights}) when map_size(weights) > 0, do: true
  def tie_breakers?(_), do: false

  def primary(profile) do
    if tie_breakers?(profile) do
      reprice(%{profile | factors: %{}, effects: %{}, keys: []}, %{})
    else
      profile
    end
  end

  # Explore a second mix by giving less priority to bonuses already
  # abundant on this path. Final comparisons always use the user's weights.
  def spread(profile, nodes) do
    amounts = total(profile, Map.keys(nodes))

    factors =
      for {key, _, unit} <- Objective.priorities(), weight = profile.factors[key], into: profile.factors do
        covered = max(0, Map.get(amounts, key, 0))
        {key, max(1, div(weight * 4 * unit, 4 * unit + covered))}
      end

    reprice(%{profile | prices: Target.prices(profile.target, nodes)}, factors)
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
  def weighted(profile, keys), do: Enum.sum_by(keys, &Map.get(profile.secondary, &1, 0))

  def weighted(profile, keys, blocked) when map_size(blocked) == 0, do: weighted(profile, keys)

  def weighted(profile, keys, blocked) do
    ignored = Map.keys(blocked)

    Enum.sum_by(keys, fn key ->
      bonus = Map.get(profile.effects, key, %{}) |> Map.drop(ignored)
      credit = if MapSet.member?(profile.original, key), do: Map.get(profile.factors, :refunds, 0), else: 0
      score(bonus, profile.factors) + credit
    end)
  end

  # Avoiding a refund can earn credit during the search, but by itself
  # it is not a stat boost to advertise on a nearby notable.
  def improves_stats?(profile, keys), do: score(total(profile, keys), profile.factors) > 0

  def refunds(profile, nodes), do: Enum.count(profile.original, &(not is_map_key(nodes, &1)))

  def rank(profile, %{tree: tree} = route) do
    fitted = for_routes(profile, [route])
    rank(fitted, tree["allocated"], Target.score(route))
  end

  def rank(profile, nodes) do
    amount = if profile.target, do: Target.estimate(profile.target, nodes), else: 0
    rank(profile, nodes, amount)
  end

  defp rank(profile, nodes, amount) do
    refunds = refunds(profile, nodes)
    score = weighted(active(profile, nodes), Map.keys(nodes))
    tie = {-score, refunds, map_size(nodes)}
    if profile.target, do: {-amount, tie}, else: tie
  end
end
