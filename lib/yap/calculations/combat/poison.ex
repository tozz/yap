defmodule Yap.Calculations.Combat.Poison do
  @moduledoc """
  Integrate ordinary poisons between applications and expiries. Hits
  that exceed the active limit compete by magnitude. Do not assign a
  damage rate to a possible Necrotic reapplication.
  """
  alias Yap.Calculations.Combat.{Damage, Timeline}

  def run(nil, _, _), do: nil

  def run(model, actions, values) do
    hands = for %{stab: %{eligible: damage} = hit} <- model.hands, damage > 0, do: hit
    chance = min(100, max(0, model.reapply || 0)) / 100
    span = if values.scenario == "packs", do: Timeline.bucket(), else: Timeline.window()

    setup = %{
      hands: hands,
      trigger: model[:trigger],
      burst_limit: model[:burst_limit] || model.limit,
      limit: model.limit,
      lethal: model.lethal,
      chance: chance,
      duration: model.duration * 1000,
      factor: Map.get(model, :hit_multiplier, 1) * Damage.chaos(values)
    }

    initial = %{
      peak: 0,
      blocked: 0,
      expired: 0,
      periods: [],
      capped: nil,
      applications: 0,
      stabs: 0,
      first: nil,
      bursts: [],
      burst_periods: []
    }

    result =
      actions
      |> Enum.chunk_by(& &1.target)
      |> Enum.reduce(initial, fn [first | _] = hits, total ->
        until = (first.target + 1) * span
        start = %{time: first.at, active: [], expired: [], total: total, new_target: true}
        finish = Enum.reduce(hits, start, fn hit, state -> apply_hits(state, hit.at, setup) end)
        advance(finish, until, setup).total
      end)

    Map.merge(result, %{
      expected: result.expired * chance,
      uptime_ms: Enum.sum_by(result.periods, fn {from, to, _} -> to - from end),
      lethal: model.lethal,
      eligible: length(hands),
      limit: model.limit,
      duration: model.duration
    })
  end

  defp apply_hits(state, time, setup) do
    state = advance(state, time, setup)

    trigger = setup.trigger
    index = state.total.stabs
    empowered = trigger && index > 0 && index <= trigger.remaining && time < state.total.first + trigger.duration
    burst = trigger && ((trigger.dash and state.new_target) || empowered)
    state = %{state | total: %{state.total | stabs: index + 1, first: state.total.first || time}}
    state = %{state | new_target: false}
    state = Enum.reduce(setup.hands, state, &apply_poison(&2, time, setup, &1, :stab))

    if burst do
      state = update_in(state.total.bursts, &[{time, trigger.amount} | &1])

      if trigger.hit.eligible > 0 do
        apply_poison(state, time, setup, trigger.hit, :burst)
      else
        state
      end
    else
      state
    end
  end

  defp apply_poison(state, time, setup, hit, source) do
    count = length(state.active)
    total = state.total

    cond do
      setup.limit < 1 or setup.duration <= 0 ->
        state

      setup.lethal and count > 0 ->
        %{state | total: %{total | blocked: total.blocked + 1}}

      true ->
        # A successful reapplication still makes the target poisoned
        # during its 16 s life. Ordinary stacks can be added over it.
        fresh = if count == 0, do: :math.pow(1 - setup.chance, length(state.expired)), else: 0
        rate = (hit.repeat + (hit.opening - hit.repeat) * fresh) * setup.factor
        active = state.active ++ [{time + setup.duration, rate, source}]

        peak =
          if setup.burst_limit < setup.limit and setup.trigger != nil do
            length(strongest(active, setup))
          else
            min(setup.limit, count + 1)
          end

        capped = total.capped || if(peak == setup.limit, do: time)
        totals = %{total | applications: total.applications + 1, capped: capped, peak: max(peak, total.peak)}
        %{state | total: totals, active: active}
    end
  end

  # The extra poison allowed by dual wielding belongs to the stab.
  # A stronger Burst may displace a stab in a shared slot, but two
  # Bursts cannot consume a stab-only slot.
  defp strongest(active, setup) do
    {bursts, stabs} = Enum.split_with(active, &(elem(&1, 2) == :burst))
    by_rate = &elem(&1, 1)
    eligible = bursts |> Enum.sort_by(by_rate, :desc) |> Enum.take(setup.burst_limit)
    (stabs ++ eligible) |> Enum.sort_by(by_rate, :desc) |> Enum.take(setup.limit)
  end

  defp advance(%{time: time} = state, until, setup) do
    case state.active do
      [] ->
        %{state | time: until, expired: Enum.filter(state.expired, &(&1 > until))}

      [{ends, _, _} | _] ->
        finish = min(ends, until)
        total = state.total

        total =
          if finish > time do
            active = strongest(state.active, setup)
            burst = Enum.sum(for {_, rate, :burst} <- active, do: rate)
            rate = Enum.sum_by(active, &elem(&1, 1))
            periods = [{time, finish, rate} | total.periods]
            bursts = if burst > 0, do: [{time, finish, burst} | total.burst_periods], else: total.burst_periods
            %{total | periods: periods, burst_periods: bursts}
          else
            total
          end

        {done, rest} = Enum.split_while(state.active, fn {at, _, _} -> at <= finish end)
        expired = Enum.filter(state.expired, &(&1 > finish))
        more = for {at, _, _} <- done, setup.lethal, do: at + 16_000

        next = %{
          state
          | time: finish,
            active: rest,
            expired: more ++ expired,
            total: %{total | expired: total.expired + length(done)}
        }

        if finish < until, do: advance(next, until, setup), else: next
    end
  end
end
