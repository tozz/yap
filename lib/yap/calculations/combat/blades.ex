defmodule Yap.Calculations.Combat.Blades do
  @moduledoc """
  One short channel after the first connected throw in each Wrath cycle.
  Use only that throw's Impales. The extraction hits the target once.
  Each non-weapon blade can subsequently hit once per completed orbit.
  We make no prediction about overlap, contacts with a new pack, weapon
  blades during the channel or damage from the extracted Impale.
  """
  alias Yap.Calculations.Combat.{Pool, Timeline}

  def configure(%{blades: %{} = proof, use?: true}, %{extract: n} = values, contacts)
      when n > 0 and contacts > 0 do
    %{
      count: min(n, contacts),
      ms: values.blade_ms,
      cost: price(values),
      hit: if(values.blade_hit > 0, do: values.blade_hit),
      hits: min(values.blade_hits, proof.max_hits),
      proof: proof
    }
  end

  def configure(_, _, _), do: nil

  defp price(%{blade_mana: 0, blade_life: 0}), do: nil
  defp price(values), do: %{mana: values.blade_mana, life: values.blade_life}

  # Do not begin a channel when the impaled target will be gone before
  # the first extraction. Debit the whole measured channel on entry.
  def channel(%{count: 1, channelled: false} = state, %{damage: %{blades: %{} = b}, values: v}) do
    end_at = if v.scenario == "packs", do: (state.target + 1) * Timeline.bucket(), else: Timeline.window()
    n = min(b.count, div(end_at - state.time, b.ms))

    if n > 0 and Timeline.ready_at(b.proof.cooldown, state.channels, state.time) == state.time do
      # Pricing happens at entry. Waiting for the full cost may outlive
      # the pack even when a shorter channel can still land.
      pool = Pool.advance(state.pool, state.time)

      Enum.find_value(n..1//-1, fn count ->
        cost = if b.cost, do: %{mana: b.cost.mana * count, life: b.cost.life * count}
        action = {:channel, cost, count * b.ms, state.time}

        case Pool.ready(pool, cost) do
          {:ok, paid} when paid.time + count * b.ms <= end_at -> action
          {:error, _} when count == 1 -> action
          _ -> nil
        end
      end)
    end
  end

  def channel(_, _), do: nil

  def contacts(_, nil, _), do: {[], 0, false}

  def contacts(actions, b, values) do
    extractions =
      for %{kind: :channel, at: finish, start: start, target: target} <- actions,
          at <- (start + b.ms)..finish//b.ms,
          Timeline.target(values, at) == target,
          do: {at, target}

    # Only retire a blade we can prove has exhausted its contacts. Against
    # packs durability is different, so stop crediting new orbits at 50.
    {hits, _, capped} =
      Enum.reduce(extractions, {[], [], false}, fn {at, target} = contact, {hits, blades, capped} ->
        active = Enum.reject(blades, &(&1 <= at))

        if length(active) >= b.proof.max_blades and b.hits > 0 do
          {[contact | hits], active, true}
        else
          orbits =
            for n <- 1..b.hits//1,
                time = at + period(b, n),
                time <= Timeline.window() and Timeline.target(values, time) == target,
                do: {time, target}

          until =
            if values.scenario == "boss" and b.hits == b.proof.max_hits do
              at + period(b, b.hits)
            else
              Timeline.window() + 1
            end

          {[contact | orbits] ++ hits, [until | active], capped}
        end
      end)

    {hits, length(extractions), capped}
  end

  defp period(b, n), do: ceil(360_000 * n / b.proof.degrees)
end
