defmodule Yap.Calculations.Fight.Frenzy do
  @moduledoc """
  A timed debuff belongs to the target. A charge belongs to the player.
  Hitting a new monster cannot consume the old debuff. Spending a charge
  must happen before expiry, even if recovery delayed the action.
  """
  alias Yap.Calculations.Combat.{Effect, Glory, Timeline}
  alias Yap.Calculations.Fight.Clock

  @parried 2000
  def parried_ms(charge) do
    round((@parried + charge.parried_bonus) * max(0, 100 + charge.parried_duration) / 100)
  end

  def prepare(_, nil, _), do: {:ok, nil}

  def prepare(ctx, charge, values) do
    if action = Clock.manual(ctx, charge.row, values) do
      # The observed interval is the starting action duration. Each
      # additional strike occupies the player without paying again.
      ms =
        case charge.event do
          :frenzy_strikes -> ceil(action.duration * 100 / (100 + charge.effects.more_speed))
          :frenzy_disks -> action.duration
        end

      {:ok,
       %{
         action: %{action | duration: ms},
         event: charge.event,
         effects: charge.effects,
         same: values.parried == 1,
         duration: charge.duration,
         parried_ms: parried_ms(charge),
         capacity: charge.capacity,
         amount: charge.amount,
         debuff: nil,
         charges: nil,
         earned: 0,
         spent: 0,
         strikes: 0,
         disks: 0
       }}
    end
  end

  def hit(nil, _, _, _), do: {nil, 0}
  def hit(%{same: false} = state, _, _, _), do: {state, 0}

  def hit(state, now, scenario, survivors) do
    if Effect.active?(state.debuff, now) do
      held = if Effect.active?(state.charges, now), do: state.charges.remaining, else: 0
      total = min(state.capacity, held + state.amount)
      charges = Effect.place(now, state.duration, total)
      # A pack has one returning target on the consuming attack.
      # Boss hits already share a single lockout in the Glory pool.
      repeat = scenario == :packs and now - state.debuff.start < Glory.lockout()
      {%{state | charges: charges, earned: state.earned + total - held, debuff: nil}, if(repeat, do: 1, else: 0)}
    else
      debuff = if survivors > 0, do: Effect.place(now, state.parried_ms, 1)
      {%{state | debuff: debuff}, 0}
    end
  end

  def use(nil, _, _), do: :skip

  def use(state, disk, clock) do
    action = state.action

    with true <- Effect.active?(state.charges, clock.now),
         true <- ready?(state, disk, clock.now),
         {:ok, paid} <- Clock.perform(clock, action),
         true <- Effect.active?(state.charges, paid.now - action.duration),
         true <- ready?(state, disk, paid.now) do
      spend(state, paid)
    else
      {:stop, %{stopped: reason}} when is_binary(reason) and state.spent == 0 ->
        {:blocked, Map.put(state, :blocked, reason)}

      _ ->
        :skip
    end
  end

  defp ready?(%{event: :frenzy_strikes}, _, _), do: true

  defp ready?(%{event: :frenzy_disks}, disk, time) do
    Effect.active?(disk.active, time) and disk.active.expires < Timeline.window() and
      div(disk.radius, 10) * disk.proof.extension < disk.proof.maximum
  end

  defp spend(%{event: :frenzy_strikes} = state, paid) do
    count = state.charges.remaining
    ms = state.action.duration
    attempts = min(count * state.effects.strikes, 1 + div(Timeline.window() - paid.now, ms))
    next = %{state | charges: nil, spent: state.spent + count, strikes: state.strikes + attempts}
    times = for i <- 0..(attempts - 1), do: paid.now + i * ms
    {:strikes, next, Clock.advance(paid, List.last(times)), times}
  end

  defp spend(%{event: :frenzy_disks} = state, paid) do
    charges = %{state.charges | remaining: state.charges.remaining - 1}
    count = state.effects.disks
    next = %{state | charges: charges, spent: state.spent + 1, disks: state.disks + count}
    {:disks, next, paid, count * state.effects.radius}
  end

  def summary(nil), do: nil

  def summary(state) do
    totals = Map.take(state, [:spent, :earned, :strikes, :disks])
    if state.spent == 0, do: Map.put(totals, :blocked, state[:blocked]), else: totals
  end
end
