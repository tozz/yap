defmodule Yap.Calculations.Combat.Timeline do
  @moduledoc """
  An action spends at the start and lands at completion. Use integer
  milliseconds. A cast ending exactly on the boundary counts. A fresh
  target arrives after that impact. Every step consumes at least 100 ms.
  """
  alias Yap.Calculations.Combat.Pool
  alias Yap.Calculations.Interactions.{Context, Timing}

  @window 30_000
  @bucket 3_000

  def window, do: @window
  def bucket, do: @bucket
  def target(%{scenario: "packs"}, time), do: div(max(0, time - 1), @bucket)
  def target(_, _), do: 0

  def run(attack, damage, values) do
    ctx = attack.ctx

    initial = %{
      pool: Pool.new(ctx, values),
      time: Map.get(values, :start, 0) * 1000,
      vortices: [],
      expires: 0,
      copy_at: 0,
      remaining: 0,
      count: 0,
      target: 0,
      queue: [],
      cooldown_wait: 0,
      cost_wait: 0,
      pause: 0,
      actions: [],
      stopped: nil
    }

    setup =
      cond do
        not attack.use? -> nil
        damage.decay && damage.contacts > 0 -> :wrath
        damage.vortex -> :vortex
        true -> nil
      end

    timer =
      if setup == :vortex do
        proof = attack.proof
        timing = Timing.granted(ctx, proof.cooldown * 1000, proof.duration * 1000)
        stock = 1 + Context.stat(ctx, "added_cooldown_count_if_not_instant")
        %{stored: stock, seconds: timing.cooldown_ms / 1000, lifetime: timing.duration_ms}
      end

    spec = %{attack: attack, vortex: timer, setup: setup, damage: damage, values: values}
    final = if attack.row, do: step(initial, spec), else: initial
    actions = Enum.reverse(final.actions)

    %{
      actions: actions,
      stopped: final.stopped,
      cost_wait: final.cost_wait,
      cooldown_wait: final.cooldown_wait,
      pause: final.pause,
      cost: for(key <- [:life, :mana], into: %{}, do: {key, spent(actions, key)})
    }
  end

  defp spent(actions, key) do
    if Enum.all?(actions, & &1.cost), do: Enum.sum_by(actions, & &1.cost[key])
  end

  defp step(%{time: time} = state, _) when time >= @window, do: state
  defp step(%{actions: [_ | _]} = state, %{attack: %{mode: :once}}), do: state

  defp step(state, spec) do
    {kind, cost, ms, next} = action(state, spec)
    delayed = min(next, @window)
    ready = max(delayed, min(@window, refresh(state, spec)))
    pool = Pool.advance(state.pool, ready)
    state = %{state | cooldown_wait: state.cooldown_wait + delayed - state.time, pause: state.pause + ready - delayed}

    if ready + ms <= @window do
      case Pool.ready(pool, cost) do
        {:ok, paid} ->
          first = paid.time
          last = first + ms
          state = %{state | cost_wait: state.cost_wait + min(first, @window) - ready}

          if last <= @window do
            {:ok, pool} = Pool.pay(paid, cost)
            hit = %{at: last, start: first, kind: kind, cost: cost, target: target(spec.values, last)}
            clock = %{state | time: last, pool: pool}
            {after_hit, hit} = resolve(clock, spec, hit)
            step(%{after_hit | actions: [hit | state.actions]}, spec)
          else
            state
          end

        {:error, reason} ->
          %{state | stopped: reason}
      end
    else
      state
    end
  end

  defp action(state, %{setup: :vortex, attack: a, vortex: timer, values: v}) do
    ready = ready_at(a.cooldown, state.queue, state.time)
    free = if state.remaining == 0, do: state.time, else: max(state.time, state.expires)
    place = ready_at(timer, state.vortices, free)
    # A supported shot may be on cooldown past the current vortex's
    # lifetime. Use that idle time, but don't place after the last shot.
    lands = max(ready, place + v.placement) + a.ms

    if (place == state.time or place + v.placement <= ready) and lands <= @window do
      {:vortex, a.setup, v.placement, place}
    else
      {:attack, a.cost, a.ms, ready}
    end
  end

  defp action(state, %{setup: setup, attack: a, values: v}) do
    if setup == :wrath and state.count >= v.cycle and state.target == target(v, state.time + 1) do
      {:wrath, a.setup, a.proof.cast_ms, state.time}
    else
      {:attack, a.cost, a.ms, ready_at(a.cooldown, state.queue, state.time)}
    end
  end

  defp refresh(%{actions: [hit | _]}, %{attack: %{mode: :refresh, ms: ms}, damage: %{viper: %{} = poison}, values: v}) do
    expiry = hit.at + ceil(poison.duration * 1000)

    if v.scenario == "packs" and target(v, expiry) != hit.target do
      (hit.target + 1) * @bucket
    else
      expiry - ms
    end
  end

  defp refresh(state, _), do: state.time

  defp ready_at(nil, _, time), do: time
  defp ready_at(%{stored: n}, _, _) when n < 1, do: @window

  defp ready_at(%{stored: n}, q, time) when length(q) >= n do
    max(time, ceil(hd(q) * 1000 - 1.0e-8))
  end

  defp ready_at(_, _, time), do: time

  defp resolve(state, spec, %{kind: :vortex} = action) do
    proof = spec.attack.proof
    remaining = Timing.consume(spec.vortex, state.vortices, action.start / 1000)

    {%{
       state
       | vortices: remaining,
         remaining: proof.limit,
         copy_at: action.at,
         expires: action.at + spec.vortex.lifetime
     }, action}
  end

  defp resolve(state, _, %{kind: :wrath} = action), do: {%{state | count: 0}, action}

  defp resolve(state, spec, action) do
    queue =
      case spec.attack.cooldown do
        nil -> []
        timer -> Timing.consume(timer, state.queue, action.start / 1000)
      end

    count = if action.target == state.target, do: state.count + 1, else: 1
    state = %{state | queue: queue, count: count, target: action.target}

    if is_map(spec.damage[:vortex]) and state.remaining > 0 and action.at < state.expires and action.at >= state.copy_at do
      next = %{state | remaining: state.remaining - 1, copy_at: action.at + spec.damage.vortex.interval}
      {next, %{action | kind: :copy}}
    else
      {state, action}
    end
  end
end
