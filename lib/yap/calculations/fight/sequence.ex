defmodule Yap.Calculations.Fight.Sequence do
  @moduledoc """
  A timed producer and consumer, on one set or two. Use only a verified
  window. A feasible switch is conditional on the effect surviving it.
  """
  alias Yap.Calculations.Combat.Timeline
  alias Yap.Calculations.Fight.Clock
  alias Yap.Calculations.Interactions.{Context, Pairings}

  def timed?(%{event: event}) do
    event in [:gas_cloud, :grenade, :fire_infusion, :cold_infusion, :lightning_infusion, :toxic_bloom, :lingering_arrow]
  end

  def prepare(contexts, focus, values) do
    first = hd(contexts)
    last = List.last(contexts)
    pair = focus.pair

    with true <- timed?(pair),
         %{} = props <- properties(focus, first),
         nil <- props[:stages],
         {window, name} when is_integer(window) and window > 0 <- Pairings.window(pair.event, props),
         %{} = source <- action(first, pair.source, values),
         %{} = payoff <- action(last, pair.payoff, values, props[:extra_cost] || 0),
         setup_delay when is_integer(setup_delay) <- delay(first, pair, :gas_cloud, pair.source),
         shot_delay when is_integer(shot_delay) <- delay(last, pair, :toxic_bloom, pair.payoff),
         true <- window > shot_delay,
         projectile = if(pair[:projectile], do: action(last, pair.projectile, values)),
         true <- is_nil(pair[:projectile]) or (not is_nil(projectile) and is_integer(props[:wall_ms])),
         primer = if(pair.event == :fire_infusion, do: action(first, pair.payoff, values)),
         true <- pair.event != :fire_infusion or is_map(primer) do
      swap = Map.get(values, :swap_ms, 0)
      duration = Context.number((window - shot_delay) / 1000)
      transfer = if length(contexts) == 2, do: " The effect must survive both sets.", else: ""
      pickup = Map.get(values, :pickup_ms, 0)

      through =
        if projectile do
          " Fire #{projectile.name} through the wall within #{Context.number(props.wall_ms / 1000)} s."
        else
          ""
        end

      %{
        label: Enum.map_join(Enum.reject([source, payoff, projectile], &is_nil/1), " → ", & &1.name),
        metric: :follow_up,
        stress: "An extra second to aim before each follow-up.",
        condition:
          "Finish #{payoff.name} within #{duration} s of the #{name}." <>
            through <>
            " Include reloads and travel in your action time." <> transfer <> condition(pair.event),
        action: source,
        payoff: payoff,
        primer: primer,
        projectile: projectile,
        wall: props[:wall_ms],
        within: props[:duration_ms],
        delay: (props[:expiry_ms] || 0) + pickup + setup_delay,
        fuse: if(pair.event == :gas_cloud, do: props[:fuse_ms] || 0, else: shot_delay),
        window: window - shot_delay,
        swap: swap
      }
    else
      _ -> nil
    end
  end

  defp delay(ctx, %{event: event}, event, key) do
    row = Enum.find(Context.ordered_skills(ctx), &(&1.key == key))
    Pairings.impact_delay(ctx, row)
  end

  defp delay(_, _, _, _), do: 0

  defp condition(:fire_infusion), do: " The first uninfused hit has to meet the threshold."
  defp condition(:lightning_infusion), do: " Wait for expiry before collecting the Infusion."
  defp condition(:cold_infusion), do: " Wait for detonation before collecting the Infusion."
  defp condition(:toxic_bloom), do: " Stand inside the Bloom. Only the trigger is counted."
  defp condition(_), do: " Each projectile still has to connect."

  defp properties(%{proof: proof}, _), do: proof.requirements

  defp properties(%{pair: pair}, ctx) do
    # Keep the verified timing even if an observation makes an action
    # unaffordable. The common clock will report the failed payment.
    Enum.find_value(ctx.pairs, fn
      {^pair, {:ok, props}} -> props
      _ -> nil
    end)
  end

  defp action(ctx, key, values, modifier \\ 0) do
    row = Enum.find(Context.ordered_skills(ctx), &(&1.key == key))
    if row, do: Clock.manual(ctx, row, values, modifier)
  end

  def run(spec, clock, mode) do
    extra = if mode == :stress, do: 1000, else: 0
    cycle(clock, spec, extra, %{count: 0})
  end

  defp cycle(clock, spec, extra, result) do
    with {:ok, setup} <- Clock.perform(clock, spec.action),
         {:ok, ready} <- prime(setup, spec),
         available = Clock.delay(ready, spec.delay),
         switched = Clock.delay(available, spec.swap + extra),
         {:ok, triggered} <- Clock.perform(switched, spec.payoff),
         :ok <- inside(triggered, available.now, spec.window, "The follow-up misses the activation window."),
         {:ok, paid} <- through_wall(triggered, spec) do
      at = paid.now + spec.fuse

      cond do
        at > Timeline.window() ->
          {paid, result}

        true ->
          next = Clock.advance(paid, at + spec.swap)
          result = Map.put_new(result, :first_ms, at)
          cycle(next, spec, extra, %{result | count: result.count + 1})
      end
    else
      {:stop, last} -> {last, result}
    end
  end

  defp through_wall(clock, %{projectile: %{} = shot, wall: window}) do
    with {:ok, fired} <- Clock.perform(clock, shot),
         :ok <- inside(fired, clock.now, window, "The wall expires before the projectile passes through.") do
      {:ok, fired}
    end
  end

  defp through_wall(clock, _), do: {:ok, clock}

  defp inside(clock, start, duration, reason) do
    if clock.now - start < duration do
      :ok
    else
      {:stop, %{clock | stopped: reason}}
    end
  end

  defp prime(clock, %{primer: nil}), do: {:ok, clock}

  defp prime(clock, spec) do
    with {:ok, primed} <- Clock.perform(clock, spec.primer) do
      if primed.now - clock.now < spec.within do
        {:ok, primed}
      else
        {:stop, %{primed | stopped: "The hit misses the seed’s activation window."}}
      end
    end
  end
end
