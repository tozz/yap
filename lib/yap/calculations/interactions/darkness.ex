defmodule Yap.Calculations.Interactions.Darkness do
  @moduledoc """
  Eclipse in tenths of a second, starting empty. Credit only Darkness
  actually stored, and also run an optimistic bound that credits overflow.
  A scheduled ambush outside Eclipse spends the remaining pool. While
  Eclipse is active attacks count as spending the maximum without taking
  more out of the pool. The drain increases by its base each second.
  """
  alias Yap.Calculations.Mechanics.{Checks, Parameters, Values}
  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Interactions.{Resources, Timing}
  @ticks 300

  def dagger_bonus(gear, implicits) do
    for id <- implicits,
        %{"id" => "maximum_darkness", "min" => low, "max" => high} <- gear["mods"][id]["stats"] || [],
        is_integer(low) and is_integer(high) and low > 0 and high >= low,
        do: {low, high}
  end

  def dagger_roll(ctx) do
    ranges =
      for {_, %{type: "Dagger", unique: false, id: "base:" <> key} = item} <- ctx.items,
          Yap.Calculations.Mechanics.Release.dagger?(ctx.input.gear, key),
          range <- dagger_bonus(ctx.input.gear, item.implicits),
          do: range

    if ranges != [] do
      min = Enum.sum_by(ranges, &elem(&1, 0))
      max = Enum.sum_by(ranges, &elem(&1, 1))
      field(:dagger_darkness, "Maximum Darkness added by equipped dagger bases", min, min..max)
    end
  end

  def conceal(ctx) do
    case ctx.skills["ShroudPlayer"] do
      %{reason: nil} = row -> support(row, "support_enter_shadow_gain_darkness_on_entering_stealth")
      _ -> 0
    end
  end

  def rates(ctx, values) do
    grim = skill(ctx, "GrimBargainPlayer")
    cost = get_in(grim, ["static", "reservations", "spirit"])
    usable = cost == 60 and reserved?(ctx, "GrimBargainPlayer")
    regen = "skill_buff_grants_base_darkness_regeneration_per_minute_if_have_crit_recently"
    more = if usable, do: Values.ranked(grim, :darkness_consumed_percent, ctx.skills["GrimBargainPlayer"].rank)
    implicit = Map.get(values, :dagger_darkness) || get_in(dagger_roll(ctx), [:default]) || 0

    %{
      max: 30 + stat(ctx, :darkness_capacity) + implicit,
      implicit: implicit,
      conceal: conceal(ctx),
      shroud: if(conceal(ctx) > 0, do: Timing.recharge(ctx, ctx.skills["ShroudPlayer"])),
      pickups: get_in(ctx.darkness_pickups, [:facts, :schedule]) || %{},
      effect: 100 + stat(ctx, :darkness_consumed) + (more || 0),
      steady: stat(ctx, :darkness_per_minute) / 60,
      recent: if(usable and constant?(grim, regen, 180) and not has?(ctx, :no_critical_hits), do: 3, else: 0),
      critical: Map.get(values, :critical, 0) * 10,
      external: Map.get(values, :darkness, 0),
      interval: Map.get(values, :ambush, 0) * 10,
      per_kill: kill_glory(ctx, ctx.skills["EclipsePlayer"]) * Map.get(values, :kills, 0),
      passive:
        stat(ctx, :glory_per_two_seconds) +
          if(ctx.scenario == :boss,
            do: stat(ctx, :glory_per_nearby_rare_two_seconds),
            else: 0
          ),
      factor: 1 + glory_bonus(ctx) / 100
    }
  end

  def eclipse(ctx, rates, values) do
    effect = skill(ctx, "EclipsePlayer")
    rank = ctx.skills["EclipsePlayer"].rank

    with true <- Checks.eclipse?(effect),
         drain when is_integer(drain) and drain > 0 <- Values.ranked(effect, :darkness_drain_per_minute, rank),
         {%{} = cost, _} <- Resources.payment(ctx, ctx.skills["EclipsePlayer"], values),
         :ok <- Resources.payable(ctx, cost) do
      rates = Map.merge(rates, %{drain: drain / 60, eclipse: Parameters.read(effect)})
      ticks = if ctx.scenario == :opening, do: 0, else: @ticks
      normal = run(rates, ticks, false)
      bound = run(rates, ticks, true)
      # A separate full-pool cast answers how long the effect itself lasts,
      # even when the first use falls just before the end of the window.
      full = simulate(%{stored: rates.max, active: 0, uptime: 0}, %{rates | pickups: %{}}, @ticks, :once)

      Map.merge(normal, %{
        optimistic: bound.first,
        mana: cost.mana,
        life: cost.life,
        drain: rates.drain,
        from_full: full.uptime
      })
    else
      {:error, _} = error -> error
      _ -> nil
    end
  end

  defp run(rates, ticks, overflow) do
    simulate(Map.put(initial(), :charges, []), rates, ticks, overflow) |> Map.delete(:charges)
  end

  def initial do
    %{stored: 0.0, glory: 0.0, first: nil, uses: 0, active: nil, uptime: 0, last: 0, spent: 0}
  end

  # In a paid rotation the caller supplies actual completed ambushes,
  # recent critical hits and whether the cast finished on this tick.
  def advance(state, rates, tick, recent, impact) do
    gain = gain(rates, tick, recent)

    if state.active do
      step(state, rates, tick, gain, false)
    else
      stored = if impact == :stealth, do: gain + rates.conceal, else: gain
      charge(state, rates, tick, stored, false, impact == :ambush, impact == :cast)
    end
  end

  defp gain(rates, tick, recent) do
    incoming = rates.steady + rates.external + if(recent, do: rates.recent, else: 0)
    incoming / 10 + Map.get(rates.pickups, tick, 0)
  end

  defp simulate(initial, rates, ticks, mode) do
    Enum.reduce_while(1..ticks//1, initial, fn tick, state ->
      recent = rates.critical > 0 and rem(tick - 1, rates.critical) < 40
      gain = gain(rates, tick, recent)
      next = step(state, rates, tick, gain, mode)

      if mode == :once and is_nil(next.active) do
        {:halt, next}
      else
        {:cont, next}
      end
    end)
  end

  defp step(%{active: start} = state, rates, tick, gain, _) when is_integer(start) do
    rule = rates.eclipse
    elapsed = (tick - start - 1) * 100
    interval = rule.drain_interval_ms
    periods = max(0, Integer.floor_div(elapsed - rule.drain_delay_ms, interval) + 1)
    drain = periods * rule.increased_drain_percent / 100 * rates.drain / 10
    retained = gain * (100 + rule.darkness_gain_percent) / 100
    left = min(rates.max, state.stored + retained - drain)
    active = if left > 0.000001, do: start
    %{state | stored: if(active, do: left, else: 0.0), active: active, uptime: state.uptime + 1}
  end

  defp step(state, rates, tick, gain, overflow) do
    ambush = rates.interval > 0 and rem(tick, rates.interval) == 0
    charges = if ambush && rates.shroud, do: Timing.consume(rates.shroud, state.charges, tick / 10)
    gain = if charges, do: gain + rates.conceal, else: gain
    state = if charges, do: %{state | charges: charges}, else: state
    charge(state, rates, tick, gain, overflow, ambush, true)
  end

  defp charge(state, rates, tick, gain, overflow, ambush, ready) do
    stored = min(rates.max, state.stored + gain)
    credit = if overflow, do: gain, else: stored - state.stored
    passive = if rem(tick, 20) == 0, do: rates.passive, else: 0
    converted = credit * rates.eclipse.darkness_as_glory_percent / 100
    gained = (converted + passive + rates.per_kill / 10) * rates.factor
    last = if gained > 0, do: tick, else: state.last
    decay = if tick - state.last > 150, do: 0.2, else: 0
    limit = rates.eclipse.glory_required
    glory = min(limit * 1.0, max(0.0, state.glory - decay) + gained)

    cond do
      ready and glory >= limit - 1.0e-6 and stored > 0 ->
        %{
          state
          | stored: stored,
            glory: 0.0,
            first: state.first || tick,
            active: tick,
            last: tick,
            uses: state.uses + 1
        }

      ambush ->
        %{state | stored: 0.0, glory: glory, spent: state.spent + stored, last: last}

      true ->
        %{state | stored: stored, glory: glory, last: last}
    end
  end
end
