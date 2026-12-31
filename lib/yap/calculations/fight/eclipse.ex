defmodule Yap.Calculations.Fight.Eclipse do
  @moduledoc """
  Share the existing Darkness clock. Schedule paid attacks to refresh
  Grim Bargain and paid Shroud ambushes while charging. Save the rest of
  the pool for Eclipse and count only attacks delivered while it lasts.
  """
  alias Yap.Calculations.Combat.Timeline
  alias Yap.Calculations.Fight.Clock
  alias Yap.Calculations.Interactions.{Assassin, Context, Darkness, Timing}
  alias Yap.Calculations.Mechanics.{Parameters, Values}

  def prepare(ctx, values, %{eclipse: %{drain: drain} = price, blades: %{base: base, full: full}} = facts)
      when full > base do
    eclipse = ctx.skills["EclipsePlayer"]
    rates = Darkness.rates(ctx, values)
    stealth = stealth(Assassin.stealth(ctx), ctx, values, facts)

    with true <- rates.interval == 0 or not is_nil(stealth),
         %{} = blades <- Clock.manual(ctx, ctx.skills["WhirlingBladesPlayer"], values) do
      %{
        label: "Eclipse",
        metric: :eclipse,
        stress: "No ambushes while charging.",
        condition:
          source(stealth) <> "Eclipse begins after the cast. Volley hits depend on contact. Timing rounds up to 0.1 s.",
        action: blades,
        stealth: stealth,
        cast: Clock.action(ctx, eclipse, values.action_ms, Map.take(price, [:life, :mana])),
        rates: Map.merge(rates, %{drain: drain, eclipse: Parameters.read(eclipse.main)})
      }
    else
      _ -> nil
    end
  end

  def prepare(_, _, _), do: nil

  defp stealth("Shroud", ctx, values, _), do: Clock.manual(ctx, ctx.skills["ShroudPlayer"], values)

  defp stealth("Bloodstalker", ctx, values, %{bloodstalker: %{cost: cost}}) do
    effect = Context.source(ctx, "BloodstalkerPlayer")
    %{cooldown_ms: base, stored_uses: stock} = Values.cooldown(effect, ctx.rank)
    delay = Timing.granted(ctx, base, 0).cooldown_ms
    timer = %{stored: stock + Context.stat(ctx, :extra_cooldown_uses), seconds: delay / 1000}
    %{key: :bloodstalker, name: "Bloodstalker", timer: timer, cost: cost, duration: values.action_ms}
  end

  defp stealth(_, _, _, _), do: nil

  defp source(nil), do: ""
  defp source(action), do: "Pay for #{action.name} and Whirling Blades before each ambush. "

  def run(spec, clock, mode) do
    interval = if mode == :stress, do: 0, else: spec.rates.interval * 100
    step = Integer.ceil_div(spec.action.duration, 100) * 100

    initial = %{
      clock: clock,
      darkness: Darkness.initial(),
      next_ambush: max(0, interval - 2 * step),
      pending: nil,
      critical: nil,
      volleys: 0,
      ambushes: 0,
      blocked: nil
    }

    spec = Map.merge(spec, %{interval: interval, step: step})
    start = act(initial, spec, 0)
    final = Enum.reduce(1..div(Timeline.window(), 100), start, &tick(&1, &2, spec))
    d = final.darkness

    reason =
      cond do
        final.blocked -> final.blocked
        d.uses == 0 -> "Eclipse never becomes ready with these gains and ambushes."
        final.volleys == 0 -> "No volley lands during Eclipse."
        true -> nil
      end

    {%{final.clock | stopped: reason},
     %{
       first_ms: d.first && d.first * 100,
       uptime_ms: d.uptime * 100,
       count: final.volleys,
       casts: d.uses,
       ambushes: final.ambushes
     }}
  end

  defp tick(tick, state, spec) do
    now = tick * 100
    rates = spec.rates
    done = state.clock.now <= now
    impact = if done, do: state.pending
    ambush = impact == :ambush

    critical =
      if impact in [:attack, :ambush, :volley] and rates.critical > 0 and
           (is_nil(state.critical) or tick - state.critical >= rates.critical) do
        tick
      else
        state.critical
      end

    # A critical at this boundary can fund the next interval only.
    recent = is_integer(state.critical) and tick - state.critical <= 40
    clock = Clock.advance(state.clock, now)
    d = Darkness.advance(state.darkness, rates, tick, recent, impact)
    volley = impact == :volley and is_integer(d.active)

    next = %{
      state
      | clock: clock,
        darkness: d,
        critical: critical,
        ambushes: state.ambushes + if(ambush, do: 1, else: 0),
        volleys: state.volleys + if(volley, do: 1, else: 0)
    }

    cond do
      not done -> next
      impact == :stealth -> play(%{next | pending: nil}, spec.action, :ambush)
      true -> act(%{next | pending: nil}, spec, now)
    end
  end

  defp act(state, spec, now) do
    rates = spec.rates
    due = state.next_ambush

    cond do
      now < state.clock.now or now + spec.step > Timeline.window() ->
        state

      state.darkness.active ->
        play(state, spec.action, :volley)

      state.darkness.glory >= rates.eclipse.glory_required - 1.0e-6 and state.darkness.stored > 0 ->
        play(state, spec.cast, :cast)

      spec.interval > 0 and now >= due and now + 2 * spec.step <= Timeline.window() ->
        ambush(state, spec, now)

      rates.recent > 0 and rates.critical > 0 and
        (is_nil(state.critical) or now + spec.step >= (state.critical + max(rates.critical, 40)) * 100) and
          (spec.interval == 0 or now + spec.step < due) ->
        play(state, spec.action, :attack)

      true ->
        state
    end
  end

  # The observed ambush is a pair of adjacent actions. Do not spend a
  # charge on Stealth while the following attack still needs recovery.
  defp ambush(state, spec, now) do
    case play(state, spec.stealth, :stealth) do
      %{pending: :stealth} = paid ->
        next = Clock.advance(paid.clock, now + spec.step)

        case Clock.perform(next, spec.action, next.now + spec.action.duration) do
          {:ok, _} ->
            %{paid | next_ambush: now + spec.interval}

          {:stop, _} ->
            wait = if Clock.ready_at(next, spec.action) > next.now, do: :cooldown_wait, else: :waits
            reason = "Waiting to use #{spec.stealth.name} and #{spec.action.name} together."
            %{state | clock: Map.update!(state.clock, wait, &(&1 + 100)), blocked: reason}
        end

      waiting ->
        waiting
    end
  end

  defp play(state, action, kind) do
    clock = state.clock

    cond do
      Clock.ready_at(clock, action) > clock.now ->
        %{state | clock: %{clock | cooldown_wait: clock.cooldown_wait + 100}, blocked: "#{action.name} is on cooldown."}

      true ->
        case Clock.perform(clock, action, clock.now + action.duration) do
          {:ok, paid} ->
            %{state | clock: paid, pending: kind, blocked: nil}

          {:stop, _} ->
            %{state | clock: %{clock | waits: clock.waits + 100}, blocked: "Waiting to pay for #{action.name}."}
        end
    end
  end
end
