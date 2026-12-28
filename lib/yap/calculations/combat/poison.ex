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
      limit: model.limit,
      lethal: model.lethal,
      chance: chance,
      duration: model.duration * 1000,
      factor: Map.get(model, :hit_multiplier, 1) * Damage.chaos(values)
    }

    initial = %{peak: 0, blocked: 0, expired: 0, periods: [], capped: nil, applications: 0}

    result =
      actions
      |> Enum.chunk_by(& &1.target)
      |> Enum.reduce(initial, fn [first | _] = hits, total ->
        until = (first.target + 1) * span
        start = %{time: first.at, active: [], expired: [], total: total}
        finish = Enum.reduce(hits, start, fn hit, state -> apply_hits(state, hit.at, setup) end)
        advance(finish, until, setup).total
      end)

    Map.merge(result, %{
      expected: result.expired * chance,
      lethal: model.lethal,
      eligible: length(hands),
      limit: model.limit,
      duration: model.duration
    })
  end

  defp apply_hits(state, time, setup) do
    state = advance(state, time, setup)

    Enum.reduce(setup.hands, state, fn hit, state ->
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
          peak = min(setup.limit, count + 1)
          capped = total.capped || if(peak == setup.limit, do: time)
          totals = %{total | applications: total.applications + 1, capped: capped, peak: max(peak, total.peak)}
          %{state | total: totals, active: state.active ++ [{time + setup.duration, rate}]}
      end
    end)
  end

  defp advance(%{time: time} = state, until, setup) do
    case state.active do
      [] ->
        %{state | time: until, expired: Enum.filter(state.expired, &(&1 > until))}

      [{ends, _} | _] ->
        finish = min(ends, until)
        total = state.total

        periods =
          if finish > time do
            rates = for {_, rate} <- state.active, do: rate
            rate = rates |> Enum.sort(:desc) |> Enum.take(setup.limit) |> Enum.sum()
            [{time, finish, rate} | total.periods]
          else
            total.periods
          end

        {done, rest} = Enum.split_while(state.active, fn {at, _} -> at <= finish end)
        expired = Enum.filter(state.expired, &(&1 > finish))
        more = for {at, _} <- done, setup.lethal, do: at + 16_000

        next = %{
          time: finish,
          active: rest,
          expired: more ++ expired,
          total: %{total | periods: periods, expired: total.expired + length(done)}
        }

        if finish < until, do: advance(next, until, setup), else: next
    end
  end
end
