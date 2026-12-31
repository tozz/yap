defmodule Yap.Explore.CombatSearch do
  @moduledoc """
  Nominate a small, diverse set of fitted trees using the ordinary route
  workers. Replay each distinct finalist, including its sockets and active
  equipment, with the original build's saved encounter. Only a replay can
  supply a combat score.
  """
  alias Yap.{Explore, Trees}
  alias Yap.Calculations.{Objective, Target}
  alias Yap.Explore.{CombatGoal, Routing}

  def routes(ws, at, goal, purpose, set, reference) do
    with %{} = state <- Explore.snapshot(ws, at),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
         :ok <- Objective.validate(tree, ws.plan["class"], state, goal, purpose),
         {:ok, spec} <- CombatGoal.prepare(reference, at, set, goal.level),
         required = required_nodes(spec, state, tree),
         false <- Enum.any?(Map.keys(required), &MapSet.member?(goal.excluded, &1)) do
      searches =
        for seed <- seeds(spec, goal, purpose),
            do: Routing.search(ws, at, seed, purpose, set, {:combat, spec.scenario, required})

      nominees = for {:ok, results} <- searches, route <- results.routes, do: route
      skipped = for {:ok, results} <- searches, reason <- results.skipped, do: reason
      saved = if Enum.any?(nominees, & &1.saved_changes), do: CombatGoal.prepare(reference, at, set)

      checked =
        for route <- Enum.uniq_by(nominees, & &1.tree),
            {:ok, result} <- [replay(ws, spec, saved, route, goal)],
            do: result

      case rank(checked, spec, goal, purpose) do
        [] when nominees == [] -> hd(searches)
        [] -> {:error, Enum.find_value(checked, :combat_fit, &Target.issue/1)}
        routes -> {:ok, %{routes: routes, skipped: Enum.uniq(skipped)}}
      end
    else
      nil -> {:error, :invalid}
      true -> {:error, :combat_attack}
      error -> error
    end
  end

  # A fresh tree drops weapon branches but keeps skills and gear targets.
  # Their set assignments must remain legal even on an unfocused set.
  defp required_nodes(spec, state, tree) do
    if spec.set == "3" or Enum.any?(spec.rows, &(&1["set"] in ~w(3 13 23))) or
         Enum.any?(~w(main3 off3), &get_in(state, ["gear", &1])) do
      Map.put(spec.providers, tree.choices["manifold"], true)
    else
      spec.providers
    end
  end

  def improvement(spec, goal) do
    case seeds(spec, goal, :routes) do
      [%{primary: :weighted} = a, b] ->
        weights = Map.merge(a.weights, b.weights, fn _, x, y -> max(x, y) end)
        %{a | weights: weights}

      [seed | _] ->
        seed
    end
  end

  # A route that only fits a proposed item has no spare point search.
  defp seeds(_, goal, :fit), do: [%{goal | primary: :weighted}]

  defp seeds(spec, goal, _) do
    {primary, other} =
      case spec do
        %{goal: "survival"} ->
          {:life, protection(spec.inputs["type"])}

        %{goal: "combined", skill: skill} ->
          allies = %{minion_damage: 10, companion_damage: 10}

          alternate =
            if skill, do: Map.merge(weapon(spec), %{minion_damage: 6}), else: Map.put(allies, :life_percent, 5)

          {allies, alternate}

        %{mechanic: :viper} ->
          key = if spec.goal == "opening", do: :viper_opening, else: :viper_limit
          {key, %{attack_speed: 9, skill_speed: 8, attack_damage: 8, physical_damage: 5, poison: 5, faster: 4}}

        %{mechanic: :decay} ->
          {%{decay: 10, chaos_damage: 8, attack_damage: 7, generic_damage: 7, attack_speed: 5}, weapon(spec)}

        %{mechanic: type} when type in [:thunder, :slam] ->
          {%{attack_damage: 10, elemental_attack: 9, lightning_damage: 9, melee_damage: 6, elemental_damage: 7},
           %{attack_speed: 10, skill_speed: 10, lightning_damage: 6, attack_damage: 6, generic_damage: 6}}

        _ ->
          {weapon(spec),
           %{
             elemental_attack: 10,
             elemental_damage: 9,
             elemental_penetration: 7,
             attack_damage: 6,
             projectile_damage: 7
           }}
      end

    Enum.uniq([seed(goal, primary), seed(goal, other)])
  end

  defp protection("physical"), do: %{life_percent: 8, armour_percent: 9, shield_percent: 7}

  defp protection(type) do
    resistance = %{"fire" => :fire, "cold" => :cold, "lightning" => :lightning, "chaos" => :chaos}
    Map.put(%{life_percent: 8, shield_percent: 8}, Map.fetch!(resistance, type), 10)
  end

  defp weapon(spec) do
    weights = %{
      attack_damage: 8,
      generic_damage: 8,
      physical_damage: 6,
      attack_speed: 9,
      skill_speed: 7,
      projectile_damage: 6
    }

    if spec.scenario == "boss", do: Map.put(weights, :hit_rare_unique, 6), else: weights
  end

  defp seed(goal, key) when is_atom(key), do: %{goal | primary: key}

  defp seed(goal, weights) do
    # Carry every requested tie-breaker in the source audit. A nomination
    # weight must not become a player preference or a measured gain.
    secondary = Map.new(goal.weights, fn {key, _} -> {key, 1} end)
    %{goal | primary: :weighted, weights: Map.merge(secondary, weights)}
  end

  defp replay(ws, spec, saved, route, goal) do
    next = %{ws | plan: Routing.project(ws, route, :copy), level: route.level || ws.level}

    with {:ok, changes} <- CombatGoal.compare(route.changes, spec, next),
         {:ok, at_level} <- saved_changes(route.saved_changes, saved, %{next | level: ws.level}, spec.set) do
      {:ok,
       %{
         route
         | target: {:combat, spec.set},
           changes: changes,
           saved_changes: at_level,
           insights: insights(route.insights, goal)
       }}
    end
  end

  defp saved_changes(nil, _, _, _), do: {:ok, nil}
  defp saved_changes(changes, {:ok, spec}, next, _), do: CombatGoal.compare(changes, spec, next)
  defp saved_changes(changes, _, _, set), do: {:ok, put_in(changes[set].target, nil)}

  defp insights(nil, _), do: nil

  defp insights(insights, goal) do
    filter = fn benefits -> Enum.filter(benefits, fn {key, _} -> Map.has_key?(goal.weights, key) end) end
    benefits = filter.(insights.benefits)
    sources = for row <- insights.sources, list = filter.(row.benefits), list != [], do: %{key: row.key, benefits: list}
    nearby = for row <- insights.nearby, list = filter.(row.benefits), list != [], do: %{row | benefits: list}

    score =
      Enum.sum_by(benefits, fn {key, amount} ->
        {_, _, scale} = List.keyfind(Objective.priorities(), key, 0)
        amount * div(60 * Map.fetch!(goal.weights, key), scale)
      end)

    %{insights | benefits: benefits, sources: sources, nearby: nearby, score: score}
  end

  # Discover also evaluates the opposite finalist. Neither its mechanics
  # check nor the order of those trials should change the combat tie-break.
  def order(route, goal) do
    result = Target.result(route).after
    refunds = route.delta.totals.refunded

    {Routing.issues(route), route.insights[:over_detour?] == true, -result.value, -CombatGoal.tie(result),
     refunds * Map.get(goal.weights, :refunds, 0) * 60 - (route.insights[:score] || 0), route.budget.passive, refunds}
  end

  defp rank(routes, spec, goal, purpose) do
    eligible = Enum.filter(routes, &CombatGoal.eligible?(spec.baseline, Target.result(&1).after))
    ranked = Enum.sort_by(eligible, &order(&1, goal))

    case {purpose, goal.kind, ranked} do
      {:routes, :tree, [best | rest]} ->
        choices = [%{best | mode: :complete}]

        case rest do
          [] -> choices
          [other | _] -> choices ++ [%{other | mode: :different}]
        end

      {:routes, :route, _} ->
        Enum.uniq_by(ranked, & &1.mode)

      _ ->
        ranked
    end
  end
end
