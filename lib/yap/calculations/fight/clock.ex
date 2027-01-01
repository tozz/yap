defmodule Yap.Calculations.Fight.Clock do
  @moduledoc """
  One player, one action at a time. Pay at the start, deliver at the end.
  A swap consumes time without refilling either pool or restoring charges.
  Only the counters survive the search, never a list of simulated hits.
  """
  alias Yap.Calculations.Combat.{Pool, Timeline}
  alias Yap.Calculations.Interactions.{Context, Resources, Timing}

  @window Timeline.window()

  def new(contexts, values) do
    pools =
      for ctx <- contexts do
        maximum = Resources.life(ctx, values)
        ctx = put_in(ctx.report.ratings.life, maximum)

        settings = %{
          resources: "limited",
          mana: Map.get(values, :mana, 0),
          regen: Map.get(values, :recovery, 0),
          recovery: Map.get(values, :life_recovery, 0),
          reserved: Map.get(values, :reserved, 0)
        }

        pool = Pool.new(ctx, settings)
        life = max(0, maximum - Pool.reserved(ctx, settings))
        %{pool | life: life, max_life: life}
      end

    # Without evidence for restoring lost capacity on a swap use only
    # the smaller guaranteed pools and recovery common to both sets.
    pool = Enum.reduce(pools, &Map.merge(&1, &2, fn _, a, b -> min(a, b) end))
    spirit = Enum.max_by(contexts, & &1.cost.base).cost.base

    problem =
      cond do
        pool.max_life < 1 -> "No Life remains after reservations."
        Enum.any?(contexts, &(&1.cost.base > 0 and Context.has?(&1, :no_spirit))) -> "This setup removes Spirit."
        spirit > Map.get(values, :spirit, 0) -> "The known reservations need #{spirit} Spirit."
        true -> nil
      end

    %{
      pool: pool,
      minimum_life: pool.life,
      now: 0,
      cooldowns: %{},
      waits: 0,
      cooldown_wait: 0,
      spent: %{life: 0, mana: 0},
      actions: 0,
      opening: nil,
      stopped: problem
    }
  end

  def action(ctx, row, duration, cost) do
    %{key: row.key, name: row.name, timer: Timing.recharge(ctx, row), duration: duration, cost: cost}
  end

  def manual(ctx, row, values, modifier \\ 0) do
    case Resources.payment(ctx, row, values, modifier) do
      {upfront, %{life: life, mana: mana}} when life == 0 and mana == 0 ->
        action(ctx, row, values.action_ms, upfront)

      _ ->
        nil
    end
  end

  # The drain runs while channelling. Release and travel use the same
  # clock but do not prolong the drain or start a second payment.
  def channel(ctx, row, values, ms, minimum, mana_modifier \\ 0) do
    with {%{life: l, mana: m}, rate} when l == 0 and m == 0 <- Resources.payment(ctx, row, values, mana_modifier) do
      cost = Map.new(rate, fn {pool, amount} -> {pool, amount * ms / 60_000} end)
      charge = action(ctx, row, ms, cost)
      Map.merge(charge, %{channel: true, release: values.action_ms, minimum: minimum})
    else
      _ -> nil
    end
  end

  def advance(clock, time) do
    at = min(@window, max(clock.now, time))
    %{clock | now: at, pool: Pool.advance(clock.pool, at)}
  end

  def delay(clock, ms), do: advance(clock, clock.now + ms)

  def ready_at(clock, action) do
    Timeline.ready_at(action.timer, Map.get(clock.cooldowns, action.key, []), clock.now)
  end

  def perform(clock, action, deadline \\ @window)
  def perform(%{stopped: reason} = clock, _, _) when not is_nil(reason), do: {:stop, clock}

  def perform(clock, %{channel: true, release: release} = action, deadline) do
    if action.duration < action.minimum do
      {:stop, %{clock | stopped: "#{action.name} needs a channel of at least #{action.minimum} ms."}}
    else
      with {:ok, paid} <- perform(clock, Map.delete(action, :release), deadline) do
        if paid.now + release <= min(@window, deadline) do
          {:ok, delay(paid, release)}
        else
          {:stop, advance(paid, deadline)}
        end
      end
    end
  end

  def perform(clock, action, deadline) do
    limit = min(@window, deadline)
    start = ready_at(clock, action)

    if start + action.duration > limit do
      # Short deadlines also serve as probes. Only the end of the
      # actual replay records an otherwise usable slot lost to recharge.
      if limit == @window and clock.now + action.duration <= limit do
        last = advance(clock, start)
        {:stop, %{last | cooldown_wait: clock.cooldown_wait + last.now - clock.now}}
      else
        {:stop, clock}
      end
    else
      ready = advance(clock, start)
      ready = %{ready | cooldown_wait: ready.cooldown_wait + start - clock.now}

      case Pool.ready(ready.pool, required(ready.pool, action)) do
        {:error, reason} ->
          {:stop, %{ready | stopped: "#{action.name} · #{reason}"}}

        {:ok, pool} when pool.time + action.duration <= limit ->
          spent = record(%{ready | pool: pool, waits: ready.waits + pool.time - start}, action, pool.time)
          {:ok, deliver(spent, action)}

        {:ok, pool} ->
          last = advance(ready, min(pool.time, limit))
          {:stop, recovery_limit(%{last | waits: ready.waits + last.now - start}, action)}
      end
    end
  end

  defp recovery_limit(clock, action) do
    %{clock | stopped: "Recovery takes too long for #{action.name}."}
  end

  # A channel can be sustained from a smaller pool than its total
  # cost. Reserve only the shortfall, then integrate the rates once.
  defp required(pool, %{channel: true, cost: cost, duration: ms}) do
    %{life: max(0, cost.life - pool.life_rate * ms / 1000), mana: max(0, cost.mana - pool.mana_rate * ms / 1000)}
  end

  defp required(_, action), do: action.cost

  defp deliver(clock, %{channel: true, cost: cost, duration: ms}) do
    pool = clock.pool

    left = %{
      pool
      | time: pool.time + ms,
        life: min(pool.max_life, max(1, pool.life + pool.life_rate * ms / 1000 - cost.life)),
        mana: min(pool.max_mana, max(0, pool.mana + pool.mana_rate * ms / 1000 - cost.mana))
    }

    put_pool(clock, left)
  end

  defp deliver(clock, action) do
    {:ok, paid} = Pool.pay(clock.pool, action.cost)
    advance(put_pool(clock, paid), paid.time + action.duration)
  end

  # Snapshot the cost before any recovery during the action, including
  # attacks made while a link is draining the same pool.
  defp put_pool(clock, pool) do
    %{clock | pool: pool, now: pool.time, minimum_life: min(clock.minimum_life, pool.life)}
  end

  defp record(clock, action, start) do
    queues =
      if action.timer do
        pending = Map.get(clock.cooldowns, action.key, [])
        # Match Combat.Timeline. Channels begin recharging at release.
        recharge = if action[:channel], do: start + action.duration, else: start
        Map.put(clock.cooldowns, action.key, Timing.consume(action.timer, pending, recharge / 1000))
      else
        clock.cooldowns
      end

    %{
      clock
      | cooldowns: queues,
        actions: clock.actions + 1,
        opening: clock.opening || action.name,
        spent: add(clock.spent, action.cost)
    }
  end

  defp add(a, b), do: %{life: a.life + b.life, mana: a.mana + b.mana}

  # A continuous effect competes with the player's actions. Integrate
  # its drain between events, including any time waiting for a charge.
  # Return {player clock, milliseconds of upkeep}. A player's current
  # attack or wait can end after the effect has expired or run out.
  def maintain(clock, per_second, duration, attack \\ nil) do
    deadline = min(@window, clock.now + duration)
    {last, until} = sustain(clock, per_second, deadline, attack)

    if until < deadline do
      {%{last | stopped: "Recovery cannot keep up with the drain."}, until - clock.now}
    else
      {last, until - clock.now}
    end
  end

  defp sustain(%{now: time} = clock, _, deadline, _) when time >= deadline, do: {clock, deadline}

  defp sustain(clock, rate, deadline, attack) do
    pool = clock.pool
    mana = pool.mana_rate - rate.mana
    life = pool.life_rate - rate.life
    available = min(last_ms(pool.mana, mana), last_ms(pool.life - 1, life))
    stop = min(deadline, clock.now + available)
    attack_limit = if stop == deadline, do: @window, else: stop

    case next_action(clock, attack, mana, life, stop, attack_limit) do
      {:pay, paid} ->
        charged = record(put_pool(clock, paid), attack, clock.now)
        finish = clock.now + attack.duration
        active = drain(charged, rate, mana, life, min(finish, stop))

        if finish > deadline do
          {advance(active, finish), deadline}
        else
          sustain(active, rate, deadline, attack)
        end

      {:wait, at, key} ->
        active = drain(clock, rate, mana, life, min(at, stop))

        ready =
          if at > stop do
            finish_wait(active, attack, key, at)
          else
            active
          end

        waiting = Map.update!(ready, key, &(&1 + ready.now - clock.now))

        cond do
          stop < deadline and at >= stop ->
            {waiting, stop}

          key == :waits and ready.now + attack.duration > @window ->
            sustain(recovery_limit(waiting, attack), rate, deadline, nil)

          true ->
            sustain(waiting, rate, deadline, attack)
        end

      {:hold, reason} ->
        last = drain(clock, rate, mana, life, stop)

        if not is_nil(reason) and stop + attack.duration > @window do
          {%{last | stopped: "#{attack.name} · #{reason}"}, stop}
        else
          {last, stop}
        end
    end
  end

  # A pending charge has a fixed due time. For a resource wait, price
  # the remainder with full recovery as soon as the ally's upkeep ends.
  defp finish_wait(clock, _, :cooldown_wait, at), do: advance(clock, at)

  defp finish_wait(clock, attack, :waits, _) do
    case Pool.ready(clock.pool, attack.cost) do
      {:ok, ready} -> advance(clock, ready.time)
      {:error, _} -> clock
    end
  end

  defp next_action(_, nil, _, _, _, _), do: {:hold, nil}

  defp next_action(clock, attack, mana, life, stop, attack_limit) do
    ready = ready_at(clock, attack)
    ms = min(attack.duration, stop - clock.now)
    reserve = %{mana: max(0, -mana * ms / 1000), life: max(0, -life * ms / 1000)}
    effective = %{clock.pool | mana_rate: max(0, mana), life_rate: max(0, life)}

    cond do
      clock.now + attack.duration > @window ->
        {:hold, nil}

      ready > clock.now ->
        {:wait, ready, :cooldown_wait}

      clock.now + attack.duration > attack_limit ->
        {:hold, nil}

      true ->
        case Pool.ready(effective, add(attack.cost, reserve)) do
          {:ok, %{time: time}} when time == clock.now ->
            {:ok, paid} = Pool.pay(clock.pool, attack.cost)
            {:pay, paid}

          {:ok, %{time: time}} ->
            {:wait, time, :waits}

          {:error, reason} ->
            {:hold, reason}
        end
    end
  end

  defp last_ms(_, rate) when rate >= 0, do: @window
  defp last_ms(available, rate), do: max(0, floor(available * 1000 / -rate + 1.0e-8))

  defp drain(clock, rate, mana, life, stop) do
    pool = clock.pool
    seconds = (stop - clock.now) / 1000

    left = %{
      pool
      | time: stop,
        life: min(pool.max_life, max(1, pool.life + life * seconds)),
        mana: min(pool.max_mana, max(0, pool.mana + mana * seconds))
    }

    cost = %{mana: rate.mana * seconds, life: rate.life * seconds}
    %{put_pool(clock, left) | spent: add(clock.spent, cost)}
  end
end
