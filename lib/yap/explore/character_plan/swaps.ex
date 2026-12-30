defmodule Yap.Explore.CharacterPlan.Swaps do
  @moduledoc """
  Construct an optional two-set solution. Each phase has its own equipped
  loadout, passive priorities, resource check and restrictions. A change
  in what the player can do does not establish a damage gain or prove
  that an effect survives switching weapons.
  """
  alias Yap.Builds.Allocation
  alias Yap.Calculations.Interactions
  alias Yap.Calculations.Interactions.{Context, Pairings}
  alias Yap.Explore.CharacterPlan.{EquipmentPlans, Granted, Loadout}
  alias Yap.Explore.WeaponSets.Specialize

  def extend(ctx, %{direction: %{swap: _}} = setup, equipment, plan) do
    ws = Loadout.workspace(ctx, plan, equipment)
    Specialize.pair(ws, ctx.tree, ctx.gear, setup.goal, setup.jobs)
  end

  def extend(_, _, _, plan), do: {:ok, plan}

  def preserves?(%{swap: nil}, %{swap: nil}), do: true

  def preserves?(%{swap: before}, %{swap: updated}) do
    Enum.all?(~w(1 2), fn id -> updated.measures[id].score >= before.measures[id].score end)
  end

  def verify(ctx, %{direction: %{swap: _} = dir} = setup, first, ws, second) do
    plan = ws.plan

    with {:ok, final} <- second.(),
         {:ok, proof} <- Pairings.handoff(context(ctx, first), context(ctx, final), dir.pair),
         {:ok, measures} <- Specialize.assess_pair(ws, ctx.tree, ctx.gear, setup.goal, setup.jobs) do
      {targets, other} = Map.split(plan["gear"], ~w(main2 off2))
      gear = Loadout.adjust(other, first.input, first.report, ctx.picker)
      targets = Loadout.adjust(targets, final.input, final.report, ctx.picker)

      split = %{
        proof: proof,
        allocations: plan["sets"],
        spent: Map.new(plan["sets"], fn {id, nodes} -> {id, Allocation.set_cost(ctx.tree, nodes)} end),
        measures: measures,
        encounter:
          Interactions.project(final.input, final.report, setup.skills, ctx.gems,
            scenario: ctx.draft.scenario,
            squire: setup.squire && setup.squire.attack
          ),
        branches: final.branches,
        reservation: final.reservation,
        payments: final.payments,
        warnings: final.warnings
      }

      {:ok, instructions(proof, dir), Map.merge(gear, targets), split}
    else
      {:error, reason} when is_binary(reason) -> {:error, {:blocked, reason}}
      {:error, _} = error -> error
    end
  end

  def branches(first, nil, _), do: first

  def branches(first, %{branches: second, spent: spent, encounter: encounter}, ctx) do
    confirmed = Granted.confirm(second, encounter)
    by_key = Map.new(confirmed, &{&1.key, &1})
    extra = Enum.max(Map.values(spent)) - ctx.draft.campaign

    for left <- first do
      right = Map.fetch!(by_key, left.key)

      cond do
        extra > 0 and Map.get(ctx.tree.choices["conversions"], left.key, 0) >= extra ->
          %{
            left
            | reason: "Converts ordinary points to cover #{extra} weapon set points beyond the campaign allowance.",
              verified: true
          }

        right.verified and not left.verified ->
          %{right | reason: "Set II · " <> right.reason}

        left.verified and not right.verified ->
          %{left | reason: "Set I · " <> left.reason}

        left.verified and left.reason != right.reason ->
          %{left | reason: "Set I · #{left.reason} Set II · #{right.reason}"}

        true ->
          left
      end
    end
  end

  defp context(ctx, side) do
    Context.build(side.input, side.report, side.rows, ctx.gems, scenario: ctx.draft.scenario)
  end

  defp instructions(proof, direction) do
    timing = Context.number(proof.window_ms / 1000)

    feasible =
      "Check that the #{proof.trigger} survives the swap. Switching, aiming, reloading and travel must take less than #{timing} s with this setup. No burst damage is assumed."

    Enum.join(proof.conditions ++ [feasible] ++ EquipmentPlans.notes(direction), " ")
  end
end
