defmodule Yap.Calculations.Fight.Rotation do
  @moduledoc """
  A payment check for an ordered sequence without a proven effect
  window. A paid sequence is never scored as a successful trigger.
  """
  alias Yap.Calculations.Fight.Clock
  alias Yap.Calculations.Interactions.Context

  def prepare(ctx, order, values) do
    rows = Map.new(Context.ordered_skills(ctx), &{&1.key, &1})
    actions = Enum.map(order, &action(ctx, rows[&1], values)) |> Enum.reject(&(&1 == :reserved))

    if actions != [] and Enum.all?(actions, &is_map/1) do
      %{
        label: Enum.map_join(actions, " → ", & &1.name),
        metric: :rotation,
        actions: actions,
        stress: "An extra 250 ms per action.",
        condition:
          "Repeat the listed player actions in order. Reservations stay active. This checks time and cost only. " <>
            "Hits, triggers and damage need separate checks. Paid sequences cannot rank versions."
      }
    end
  end

  defp action(ctx, %{reason: nil} = row, values) do
    types = row.main["active_skill"]["types"] || []

    cond do
      "Persistent" in types and row.main["active_skill"]["is_manually_casted"] != true and
          Context.reserved?(ctx, row.main["id"]) ->
        :reserved

      # A placement reserves per totem and occupies a finite slot.
      # Use the placement check instead of a repeating player rotation.
      "Channel" in types or Yap.Calculations.Mechanics.Totems.ballista?(row.effects) ->
        nil

      true ->
        Clock.manual(ctx, row, values)
    end
  end

  defp action(_, _, _), do: nil

  def run(spec, clock, mode) do
    extra = if mode == :stress, do: 250, else: 0
    steps = Enum.map(spec.actions, &%{&1 | duration: &1.duration + extra})
    repeat(clock, steps, %{count: 0})
  end

  defp repeat(clock, actions, result) do
    case play(clock, actions) do
      {:ok, paid} ->
        result = Map.put_new(result, :first_ms, paid.now)
        repeat(paid, actions, %{result | count: result.count + 1})

      {:stop, last} ->
        {last, result}
    end
  end

  defp play(clock, []), do: {:ok, clock}

  defp play(clock, [action | rest]) do
    with {:ok, next} <- Clock.perform(clock, action) do
      play(next, rest)
    end
  end
end
