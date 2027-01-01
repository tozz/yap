defmodule Yap.Explore.CharacterPlan.Swaps do
  @moduledoc """
  Construct an optional two-set solution. Each phase has its own equipped
  loadout, passive priorities, resource check and restrictions. A change
  in what the player can do does not establish a damage gain or prove
  that an effect survives switching weapons.
  """
  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Fight, Interactions}
  alias Yap.Calculations.Interactions.{Context, Pairings}
  alias Yap.Explore.CharacterPlan.{Composition, Draft, EquipmentPlans, Granted, Loadout, Utility}
  alias Yap.Explore.WeaponSets.Specialize

  def extend(ctx, %{direction: %{swap: _}} = setup, equipment, plan) do
    ws = Loadout.workspace(ctx, plan, equipment)
    Specialize.pair(ws, ctx.tree, ctx.gear, setup.goal, setup.jobs)
  end

  def extend(_, _, _, plan), do: {:ok, plan}

  def preserves?(%{swap: nil}, %{swap: nil}), do: true

  def preserves?(%{swap: %{} = before}, %{swap: %{} = updated}) do
    Enum.all?(~w(1 2), fn id -> updated.measures[id].score >= before.measures[id].score end) and
      Fight.preserves?(before.encounter, updated.encounter)
  end

  def preserves?(_, _), do: false

  def verify(ctx, %{direction: %{swap: _} = dir} = setup, first, ws, second) do
    plan = ws.plan

    with {:ok, final} <- second.(),
         sides = sides([first, final], setup.skills, ctx.gems, ctx.draft.scenario, setup.squire && setup.squire.attack),
         [left, right] = sides,
         {:ok, proof} <- Pairings.handoff(left, right, dir.pair),
         {:ok, measures} <- Specialize.assess_pair(ws, ctx.tree, ctx.gear, setup.goal, setup.jobs) do
      {targets, other} = Map.split(plan["gear"], ~w(main2 off2))
      gear = Loadout.adjust(other, first.input, first.report, ctx.picker)
      targets = Loadout.adjust(targets, final.input, final.report, ctx.picker)

      split = %{
        proof: proof,
        allocations: plan["sets"],
        spent: Map.new(plan["sets"], fn {id, nodes} -> {id, Allocation.set_cost(ctx.tree, nodes)} end),
        measures: measures,
        encounter: project(sides, right, dir, proof, Draft.resources(ctx.draft)),
        branches: final.branches,
        reservation: final.reservation,
        payments: final.payments,
        warnings: final.warnings
      }

      encounter = project(sides, left, dir, proof, Draft.resources(ctx.draft))
      {:ok, instructions(proof, dir, encounter), Map.merge(gear, targets), split, encounter}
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

  def encounter(ws, dir, params, set) when is_map(params) do
    scenario = Interactions.scenario(params["scenario"])

    with {:ok, %{"gems" => gems}} <- Yap.Gems.fetch(ws.plan["gem_revision"]),
         {:ok, first} <- Yap.Calculations.prepare_saved(ws, :current, "1"),
         {:ok, second} <- Yap.Calculations.prepare_saved(ws, :current, "2"),
         loaded = for(input <- [first, second], do: %{input: input, report: Yap.Calculations.evaluate(input)}),
         [left, right] = sides = sides(loaded, ws.plan["skills"], gems, scenario, ws.squire_skill),
         active = if(set == "1", do: left, else: right) do
      case Pairings.handoff(left, right, dir.pair) do
        {:ok, proof} ->
          {:ok, project(sides, active, dir, proof, params)}

        {:error, reason} ->
          result = Interactions.run(active, params, %{sets: sides, effect: :unavailable})
          {:ok, explain(result, scenario, reason)}
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  def encounter(_, _, _, _), do: {:error, :unavailable}

  # Opening is deliberately a one-action check. There can be no handoff.
  defp explain(result, :opening, _), do: result
  defp explain(result, _, reason), do: %{result | limits: [reason | result.limits]}

  defp sides(loaded, rows, gems, scenario, squire) do
    for side <- loaded do
      Context.build(side.input, side.report, rows, gems, scenario: scenario, squire: squire)
    end
  end

  defp project(sides, active, dir, proof, params) do
    focus = %{
      sets: sides,
      proof: proof,
      copy: dir[:copy],
      effect: dir.pair.event,
      skills: dir.skills,
      pair: dir.pair,
      extra: Composition.extra(dir),
      spirit: Utility.allowance(active.level)
    }

    Interactions.run(active, params, focus)
  end

  defp instructions(proof, direction, encounter) do
    timing = Context.number(proof.window_ms / 1000)

    feasible =
      "Check that the #{proof.trigger} survives the swap. Switching, aiming, reloading and travel must take less than #{timing} s with this setup. No burst damage is assumed."

    status =
      case encounter do
        %{fight: %{normal: %{count: 0, stopped: reason}}} ->
          [
            "With the default timing and resources, the sequence fails. " <>
              (reason || "Check the action and swap times.")
          ]

        _ ->
          []
      end

    Enum.join(status ++ proof.conditions ++ [feasible] ++ EquipmentPlans.notes(direction), " ")
  end
end
