defmodule Yap.Calculations.Fight.Sequence do
  @moduledoc """
  A timed producer and consumer, on one set or two. Use only a verified
  window. A feasible switch is conditional on the effect surviving it.
  """
  alias Yap.Calculations.Combat.Timeline
  alias Yap.Calculations.Fight.{Clock, Projectiles}
  alias Yap.Calculations.Interactions.{Context, Pairings}
  alias Yap.Calculations.Mechanics.Projectiles, as: Evidence

  def timed?(%{event: event}) do
    event in [:gas_cloud, :grenade, :fire_infusion, :cold_infusion, :lightning_infusion, :toxic_bloom, :lingering_arrow]
  end

  def fields([ctx | _], %{effect: :gas_cloud, pair: _} = focus) do
    case properties(focus, ctx) do
      %{stages: n} when is_integer(n) -> [Projectiles.detonation_field(n)]
      _ -> []
    end
  end

  # A projectile field can carry the same pair as a receiver. It
  # already prices the detonator separately from the opening shot.
  def fields(contexts, %{effect: event, pair: %{event: event} = pair}) do
    # A projectile can trigger the effect itself or follow a wall cast.
    # In both cases its cost and timing come from the receiving set.
    with true <- timed?(pair),
         %{} = shot <- socket(List.last(contexts), pair[:projectile] || pair.payoff),
         %{} <- Evidence.channel(shot.main) do
      [Projectiles.charge_field(shot)]
    else
      _ -> []
    end
  end

  def fields(_, _), do: []

  def prepare(contexts, focus, values) do
    first = hd(contexts)
    last = List.last(contexts)
    pair = focus.pair

    with true <- timed?(pair),
         %{} = props <- properties(focus, first),
         {window, name} when is_integer(window) and window > 0 <- Pairings.window(pair.event, props),
         %{} = source <- action(first, pair.source, values),
         %{} = payoff <- payoff(last, pair, props, values),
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

      charge =
        if props[:stages] do
          " Allow for all #{props.stages} stages before release. Channel costs include attack speed."
        else
          ""
        end

      through =
        if projectile do
          " Fire #{projectile.name} through the wall within #{Context.number(props.wall_ms / 1000)} s."
        else
          ""
        end

      %{
        label: label(contexts, source, payoff, projectile),
        metric: :follow_up,
        mechanic: if(props[:stages], do: :cloud_blast),
        stress: "An extra second to aim before each follow-up.",
        condition:
          "Finish #{payoff.name} within #{duration} s of the #{name}." <>
            charge <>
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

  defp label(contexts, source, payoff, projectile) do
    names =
      case contexts do
        [first, last] -> [Context.set_name(first), source.name, Context.set_name(last), payoff.name]
        [_] -> [source.name, payoff.name]
      end

    Enum.join(names ++ List.wrap(projectile && projectile.name), " → ")
  end

  defp delay(ctx, %{event: event}, event, key) do
    Pairings.impact_delay(ctx, socket(ctx, key))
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

  defp socket(ctx, key), do: Enum.find(Context.ordered_skills(ctx), &(&1.key == key))

  defp action(ctx, key, values, modifier \\ 0) do
    if row = socket(ctx, key) do
      case Evidence.channel(row.main) do
        nil ->
          Clock.manual(ctx, row, values, modifier)

        channel ->
          if ms = values[:charge_ms] do
            Clock.channel(ctx, row, values, ms, channel[:minimum] || 0, modifier)
          end
      end
    end
  end

  defp payoff(ctx, %{event: :gas_cloud, payoff: key}, %{stages: n}, values) when is_integer(n) do
    with %{detonation_ms: ms} <- values,
         %{} = row <- socket(ctx, key),
         %{stages: ^n} <- Evidence.channel(row.main) do
      Clock.channel(ctx, row, values, ms, 0)
    else
      _ -> nil
    end
  end

  defp payoff(ctx, pair, props, values), do: action(ctx, pair.payoff, values, props[:extra_cost] || 0)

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
         {:ok, paid} <- through_wall(triggered, spec, extra) do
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

  defp through_wall(clock, %{projectile: %{} = shot, wall: window}, extra) do
    with {:ok, fired} <- Clock.perform(Clock.delay(clock, extra), shot),
         :ok <- inside(fired, clock.now, window, "The wall expires before the projectile passes through.") do
      {:ok, fired}
    end
  end

  defp through_wall(clock, _, _), do: {:ok, clock}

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
