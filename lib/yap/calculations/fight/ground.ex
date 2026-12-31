defmodule Yap.Calculations.Fight.Ground do
  @moduledoc """
  Reuse one live totem for successive staged slams. Wait for the observed
  hit before releasing another patch. Never credit another Aftershock,
  an overlapping patch or an extra target as a second eruption.
  """
  alias Yap.Calculations.Combat.Timeline
  alias Yap.Calculations.Fight.Clock
  alias Yap.Calculations.Interactions.Context

  def prepare(ctx, values, %{payment: payment} = facts) do
    %{attack: slam, totem: totem, release: release} = ctx.ground
    delay = values.ground_hit_ms
    late = max(delay, 4500)
    roll = if facts.chance, do: " Each attempt also requires the gloves to create a patch.", else: ""

    action = Clock.action(ctx, slam, values.channel_ms, payment.channel)
    recharge = if action.timer, do: " Cooldown recovery starts when the channel ends.", else: ""

    %{
      label: "Jagged Ground",
      metric: :eruption,
      stress: "Totem hits #{Context.number(late / 1000)} s after the patch forms.",
      condition:
        "One stored stage per release. The totem must hit a fresh patch with an enemy inside." <> recharge <> roll,
      action: Map.put(action, :channel, true),
      placement: Clock.action(ctx, totem, values.action_ms, payment.placement),
      minimum: release.timing.minimum_channel_ms,
      age: values.totem_age_ms,
      delay: values.patch_delay_ms,
      hit: delay,
      late: late,
      patch: facts.patch_ms,
      lifetime: facts.totem_ms
    }
  end

  def prepare(_, _, _), do: nil

  def run(spec, clock, mode) do
    delay = if mode == :stress, do: spec.late, else: spec.hit

    if spec.action.duration < spec.minimum do
      {%{clock | stopped: "The release needs a longer channel."}, %{}}
    else
      cycle(clock, spec, delay, 0, %{count: 0})
    end
  end

  defp cycle(clock, spec, hit, expires, result) do
    with {:ok, paid, expiry} <- release(clock, spec, hit, expires) do
      at = paid.now + spec.delay + hit

      cond do
        hit >= spec.patch ->
          {%{paid | stopped: "The patch expires before the totem hits."}, result}

        at >= expiry ->
          {%{paid | stopped: "The totem expires before the hit."}, result}

        at > Timeline.window() ->
          {paid, result}

        true ->
          next = Clock.advance(paid, at)
          result = Map.put_new(result, :first_ms, at)
          cycle(next, spec, hit, expiry, %{result | count: result.count + 1})
      end
    else
      {:stop, clock} -> {clock, result}
    end
  end

  # A release can be delayed by recovery as well as by charges. Try the
  # full payment on the current totem before committing either action.
  defp release(clock, spec, hit, expires) when expires > clock.now do
    case Clock.perform(clock, spec.action) do
      {:ok, paid} when paid.now + spec.delay + hit < expires -> {:ok, paid, expires}
      {:ok, _} -> renew(clock, spec)
      {:stop, _} = stop -> stop
    end
  end

  defp release(clock, spec, _, _), do: renew(clock, spec)

  defp renew(clock, spec) do
    with {:ok, placed} <- Clock.perform(clock, spec.placement),
         {:ok, paid} <- Clock.perform(Clock.delay(placed, spec.age), spec.action) do
      {:ok, paid, placed.now + spec.lifetime}
    end
  end
end
