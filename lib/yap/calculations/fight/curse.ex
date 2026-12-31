defmodule Yap.Calculations.Fight.Curse do
  @moduledoc """
  Price successive curse windows, not a series of full-pool bursts.
  Track possible Witchtoad spawns separately from removal opportunities.
  Neither one implies a damaging hit or an immediate Life pickup.
  """
  alias Yap.Calculations.Combat.{Sources, Timeline}
  alias Yap.Calculations.Fight.Clock
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.Parameters

  def prepare(ctx, key, values, %{trigger: :removal, burst: burst} = facts) do
    row = Enum.find(Context.ordered_skills(ctx), &(&1.key == key))
    ground = Parameters.read(Context.linked(row, "SupportDoedresUndoingPlayer"))
    doom = Parameters.read(Context.linked(row, "SupportImpendingDoomTwoPlayer"))
    duration = if facts.duration == :infinite, do: Timeline.window(), else: round(facts.duration * 1000)

    %{
      label: row.name,
      metric: :removal,
      stress: "No confirmed curse removals.",
      condition:
        "Refresh after each window. Count confirmed removals per burst and allow up to #{doom.delay_ms} ms for Doom Blast. Spawns do not prove hits or Life recovery.",
      action: Clock.action(ctx, row, values.action_ms, burst.cost),
      casts: min(max(1, facts.zone_limit), values.casts),
      zone: facts.zone_limit > 0,
      delay: round(facts.delay),
      duration: duration,
      ground: ground,
      removals: values.removals,
      offset: values.removal_ms,
      blast: doom.delay_ms,
      observed: if(Context.has?(ctx, :only_fire), do: 0, else: Map.get(values, :blast_hit, 0)),
      boss: ctx.scenario == :boss
    }
  end

  def prepare(_, _, _, _), do: nil

  def run(spec, clock, mode) do
    removals = if mode == :stress, do: 0, else: spec.removals
    {finish, result} = window(clock, %{spec | removals: removals}, %{count: 0, toads: 0, casts: 0, blasts: []})
    {hits, outcome} = Map.pop(result, :blasts)

    if Map.get(spec, :observed, 0) > 0 do
      blast = Sources.hits(:blast, "Doom Blast · observed", hits)
      {finish, Map.put(outcome, :sources, [blast])}
    else
      {finish, outcome}
    end
  end

  defp window(clock, spec, result) do
    case Clock.perform(clock, spec.action) do
      {:ok, paid} ->
        start = paid.now + spec.delay
        expiry = min(Timeline.window(), start + spec.duration)
        {last, times} = more(paid, spec, expiry, [start])
        outcome = count(result, spec, times)
        # A later zone occupies its own slot until its own expiry.
        # Start a fresh burst only when the last one has ended.
        # A confirmed removal ends an ordinary curse, even a permanent
        # one. A zone remains able to reapply it throughout its duration.
        delay = if not spec.zone and spec.removals > 0, do: min(spec.offset, spec.duration), else: spec.duration
        next = Clock.advance(last, hd(times) + delay)
        window(next, spec, outcome)

      {:stop, last} ->
        {last, result}
    end
  end

  defp more(clock, spec, expiry, times) when length(times) < spec.casts do
    case Clock.perform(clock, spec.action, expiry - spec.delay - 1) do
      {:ok, paid} -> more(paid, spec, expiry, [paid.now + spec.delay | times])
      {:stop, _} -> {clock, times}
    end
  end

  defp more(clock, _, _, times), do: {clock, times}

  defp count(result, spec, times) do
    active = Enum.filter(times, &(&1 < Timeline.window()))
    possible = Enum.filter(active, &(&1 + spec.offset + spec.blast <= Timeline.window()))

    events =
      cond do
        possible == [] or spec.offset > spec.duration -> 0
        spec.boss and not spec.zone -> min(length(possible), spec.removals)
        true -> spec.removals
      end

    toads =
      if ground = spec.ground do
        Enum.sum_by(active, fn at ->
          remaining = min(spec.duration, Timeline.window() - at)
          min(ground.toads_per_zone, div(remaining, ground.spawn_ms))
        end)
      else
        0
      end

    result =
      if events > 0, do: Map.put_new(result, :first_ms, Enum.min(possible) + spec.offset + spec.blast), else: result

    # Each non-zone boss removal has its own paid cast. For packs or a
    # persistent zone the observation describes the first removal burst.
    blasts =
      if events > 0 and Map.get(spec, :observed, 0) > 0 do
        slots = if spec.boss and not spec.zone, do: Enum.take(Enum.sort(possible), events), else: [Enum.min(possible)]
        hits = for at <- slots, do: {at + spec.offset + spec.blast, spec.observed * div(events, length(slots))}
        hits ++ result.blasts
      else
        result.blasts
      end

    %{
      result
      | count: result.count + events,
        toads: result.toads + toads,
        casts: result.casts + length(times),
        blasts: blasts
    }
  end
end
