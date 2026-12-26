defmodule Yap.Calculations.Mechanics.Plans do
  @moduledoc """
  Bounded, temporary routing constraints for a mechanic. Never overwrite a
  player choice, change an Ascendancy, or put a set purchase in shared points.
  """
  alias Yap.Calculations.{Objective, Rules}

  def blockers(input) do
    {_, _, effects} = Rules.passives(input)

    for %{stat: stat, value: value, source: source} <- effects,
        stat in [:only_fire, :no_damage_over_time, :hand_wraps, :lethal],
        value > 0,
        do: {stat, source.key}
  end

  def constraints(ctx, scenario) do
    ctx
    |> variants(scenario)
    |> Enum.uniq()
    |> Enum.filter(fn goal ->
      not Objective.set_conflict?(ctx.state, goal) and
        Objective.validate(ctx.tree, ctx.class, ctx.state, goal, ctx.purpose) == :ok
    end)
  end

  # Even when equipment covers the companion limit, keeping the keystone
  # changes reservation efficiency and can support a different weapon set.
  defp variants(%{outcome: outcome} = ctx, _) when outcome in [:two, :three] do
    case ctx.catalogue.passives[:kinship] do
      nil ->
        [ctx.goal]

      source ->
        cond do
          Objective.set_node?(ctx.state, source.key) -> [ctx.goal]
          outcome == :three and not is_map_key(ctx.state["allocated"], source.key) -> [ctx.goal]
          true -> [pin(ctx.goal, source), exclude(ctx.goal, source)]
        end
    end
  end

  # Try refunding only verified contradictions on the shared tree. The
  # unchanged goal remains available if another pin depends on a blocker.
  defp variants(ctx, scenario) do
    exclusions =
      for {stat, key} <- ctx.blockers,
          incompatible?(stat, ctx.outcome, scenario),
          not Map.has_key?(ctx.goal.pins, key),
          not Objective.set_node?(ctx.state, key),
          into: ctx.goal.excluded,
          do: key

    goal = %{ctx.goal | excluded: exclusions}
    [goal, ctx.goal | alternatives(ctx, scenario, goal)]
  end

  defp incompatible?(:lethal, outcome, _), do: outcome == :stack
  defp incompatible?(:hand_wraps, outcome, scenario), do: scenario == :with_item and outcome in [:stack, :all_hits]
  defp incompatible?(_, _, _), do: true

  defp alternatives(%{outcome: :stack} = ctx, :without_item, goal) do
    passives = ctx.catalogue.passives
    required = passives[:lethal] && Map.has_key?(goal.pins, passives.lethal.key)

    for role <- [:building, :stacking, :toxicity],
        !required,
        source = passives[role],
        source.branch in [nil, goal.ascendancy],
        do: pin(goal, source)
  end

  defp alternatives(%{outcome: :necrotic} = ctx, :without_item, goal) do
    [pin(goal, ctx.catalogue.passives[:lethal])]
  end

  defp alternatives(_, _, _), do: []

  defp pin(goal, nil), do: goal
  defp pin(goal, source), do: %{goal | pins: Map.put_new(goal.pins, source.key, true)}

  defp exclude(goal, source), do: %{goal | excluded: MapSet.put(goal.excluded, source.key)}
end
