defmodule Yap.Calculations.Combat.Timeline do
  @moduledoc """
  An action spends at the start and lands at completion. Use integer
  milliseconds. A cast ending exactly on the boundary counts. A fresh
  target arrives after that impact. Even with speed bonuses every step
  consumes at least 50 ms.
  """
  alias Yap.Calculations.Combat.{Blades, Pool, Thunder}
  alias Yap.Calculations.Interactions.{Context, Timing}

  @window 30_000
  @bucket 3_000

  def window, do: @window
  def bucket, do: @bucket
  def target(%{scenario: "packs"}, time), do: div(max(0, time - 1), @bucket)
  def target(_, _), do: 0

  def run(attack, damage, values, start \\ nil) do
    ctx = attack.ctx

    pool = if start, do: start.pool, else: Pool.new(ctx, values)

    initial = %{
      pool: pool,
      minimum_life: if(start, do: Map.get(start, :minimum_life, pool.life), else: pool.life),
      time: if(start, do: start.now, else: Map.get(values, :start, 0) * 1000),
      vortices: [],
      placed: false,
      expires: 0,
      copy_at: 0,
      remaining: 0,
      count: 0,
      channelled: false,
      channels: [],
      target: 0,
      queue: [],
      cooldown_wait: 0,
      cost_wait: 0,
      mana_shortfall_ms: 0,
      pause: 0,
      actions: [],
      stopped: nil
    }

    setup =
      cond do
        not attack.use? -> nil
        damage[:thunder] -> :thunder
        damage.decay && damage.contacts > 0 -> :wrath
        damage.vortex -> :vortex
        true -> nil
      end

    timer =
      if setup == :vortex do
        proof = attack.proof
        timing = Timing.granted(ctx, proof.cooldown * 1000, proof.duration * 1000)
        stock = 1 + Context.stat(ctx, :extra_cooldown_uses)
        %{stored: stock, seconds: timing.cooldown_ms / 1000, lifetime: timing.duration_ms}
      end

    spec = %{attack: attack, vortex: timer, setup: setup, damage: damage, values: values}
    final = if attack.row, do: step(initial, spec), else: initial
    actions = Enum.reverse(final.actions)

    %{
      actions: actions,
      stopped: final.stopped,
      cost_wait: final.cost_wait,
      mana_shortfall_ms: final.mana_shortfall_ms,
      cooldown_wait: final.cooldown_wait,
      pause: final.pause,
      minimum_life: final.minimum_life,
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
      required = if kind == 0, do: Thunder.reserve(pool, spec.damage.thunder, cost), else: cost

      case Pool.ready(pool, required) do
        {:ok, paid} ->
          first = paid.time
          last = first + ms
          state = %{state | cost_wait: state.cost_wait + min(first, @window) - ready}

          if last <= @window do
            {:ok, pool} = Pool.pay(paid, cost)
            enemy = if kind == :channel, do: state.target, else: target(spec.values, last)
            hit = %{at: last, start: first, kind: kind, cost: cost, target: enemy}
            clock = %{state | time: last, pool: pool, minimum_life: min(state.minimum_life, pool.life)}
            {after_hit, hit} = resolve(clock, spec, hit)
            step(%{after_hit | actions: [hit | state.actions]}, spec)
          else
            state
          end

        {:error, reason} ->
          lost = if Pool.mana_blocked?(pool, required), do: @window - ready, else: 0
          %{state | stopped: reason, mana_shortfall_ms: lost}
      end
    else
      state
    end
  end

  defp action(state, %{setup: :thunder} = spec), do: Thunder.action(state, spec)

  defp action(state, %{setup: :vortex, attack: a, vortex: timer, values: v}) do
    ready = ready_at(a.cooldown, state.queue, state.time)
    free = if state.remaining == 0, do: state.time, else: max(state.time, state.expires)
    place = ready_at(timer, state.vortices, free)
    # A supported shot may be on cooldown past the current vortex's
    # lifetime. Use that idle time, but don't place after the last shot.
    lands = max(ready, place + v.placement) + a.ms

    renew = not state.placed or v[:placement_mode] != "once"

    if renew and (place == state.time or place + v.placement <= ready) and lands <= @window do
      {:vortex, a.setup, v.placement, place}
    else
      {:attack, a.cost, a.ms, ready}
    end
  end

  defp action(state, %{setup: :wrath} = spec) do
    Blades.channel(state, spec) || strike(state, spec)
  end

  defp action(state, spec), do: strike(state, spec)

  defp strike(state, %{setup: setup, attack: a, values: v}) do
    if setup == :wrath and state.count >= v.cycle and state.target == target(v, state.time + a.proof.cast_ms) do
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

  defp refresh(%{actions: [_ | _]} = state, %{attack: %{mode: :full, mechanic: :viper}, values: %{pause_ms: ms} = v})
       when ms > 0 do
    wait = state.time + ms
    if v.scenario == "packs", do: min(wait, (state.target + 1) * @bucket), else: wait
  end

  defp refresh(state, _), do: state.time

  def ready_at(nil, _, time), do: time
  def ready_at(%{stored: n}, _, _) when n < 1, do: @window

  def ready_at(%{stored: n}, q, time) when length(q) >= n do
    # A skill shared across sets can lose a stored use during a swap.
    # Its queue must fall below the new capacity before the next cast.
    max(time, ceil(Enum.at(q, -n) * 1000 - 1.0e-8))
  end

  def ready_at(_, _, time), do: time

  defp resolve(state, %{setup: :thunder} = spec, action) do
    action = Thunder.resolve(state, spec, action)
    {%{state | pool: Pool.after_spend(state.pool, action)}, action}
  end

  defp resolve(state, spec, %{kind: :vortex} = action) do
    proof = spec.attack.proof
    remaining = Timing.consume(spec.vortex, state.vortices, action.start / 1000)

    {%{
       state
       | vortices: remaining,
         placed: true,
         remaining: proof.limit,
         copy_at: action.at,
         expires: action.at + spec.vortex.lifetime
     }, action}
  end

  defp resolve(state, _, %{kind: :wrath} = action), do: {%{state | count: 0}, action}

  defp resolve(state, spec, %{kind: :channel} = action) do
    # Allow recovery after the channel ends. Keep independent charges
    # for the channel and the attack supplying its Impales.
    queue =
      case spec.damage.blades.proof.cooldown do
        nil -> []
        timer -> Timing.consume(timer, state.channels, action.at / 1000)
      end

    {%{state | channelled: true, channels: queue}, action}
  end

  defp resolve(state, spec, action) do
    queue =
      case spec.attack.cooldown do
        nil -> []
        timer -> Timing.consume(timer, state.queue, action.start / 1000)
      end

    count = if action.target == state.target, do: state.count + 1, else: 1
    state = %{state | queue: queue, count: count, target: action.target, channelled: false}

    if is_map(spec.damage[:vortex]) and state.remaining > 0 and action.at < state.expires and action.at >= state.copy_at do
      next = %{state | remaining: state.remaining - 1, copy_at: action.at + spec.damage.vortex.interval}
      {next, %{action | kind: :copy}}
    else
      {state, action}
    end
  end
end
