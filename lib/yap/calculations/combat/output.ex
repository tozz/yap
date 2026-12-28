defmodule Yap.Calculations.Combat.Output do
  @moduledoc """
  Account for the player's direct hits, effects and separate actors.
  Preserve missing damage as unknown. Report a subtotal when only an
  explosion, a hit or an observed ally is available.
  """
  alias Yap.Calculations.Combat.{Poison, Timeline}
  alias Yap.Calculations.Interactions.Timing

  @window Timeline.window()
  @bucket Timeline.bucket()

  def evaluate(attack, damage, timeline, values) do
    actions = timeline.actions
    strikes = Enum.filter(actions, &(&1.kind in [:attack, :copy]))
    poison = Poison.run(damage.viper, strikes, values)
    bursts = wrath(actions, damage)
    intercepted = Enum.count(strikes, &(&1.kind == :copy))
    copies = if damage.vortex, do: intercepted * damage.vortex.copies, else: 0

    measured = is_number(damage.hit)
    {hits, copied} = direct(strikes, damage)

    detonations = for {at, amount} <- bursts, amount > 0, do: {at, amount}

    dots = if poison, do: poison.periods, else: []
    player = hits ++ copied ++ detonations
    priced = measured or (attack.use? and not is_nil(damage.decay))
    buckets = if priced, do: buckets(player, dots)
    allies = allies(attack, values, strikes)
    attacks = length(strikes)

    %{
      direct: if(measured, do: sum(hits)),
      ordinary: if(poison, do: integral(dots, 0, @window)),
      poison: poison && Map.delete(poison, :periods),
      bursts: length(detonations),
      detonated: sum(detonations),
      first_burst: first(detonations),
      interceptions: intercepted,
      copies: copies,
      copied: if(measured, do: sum(copied)),
      setup: Enum.count(actions, &(&1.kind == :vortex)),
      first_copy: if(copies > 0, do: Enum.find(strikes, &(&1.kind == :copy)).at),
      first_attack: if(strikes != [], do: hd(strikes).at),
      actions: length(actions),
      attacks: attacks,
      contacts: (attacks - intercepted) * damage.contacts + copies,
      buckets: buckets,
      total: if(priced, do: Enum.sum(buckets)),
      opening: if(priced, do: hd(buckets)),
      sustain: if(priced, do: Enum.sum(buckets) * 1000 / @window),
      measured: measured,
      allies: allies
    }
  end

  defp direct(_, %{hit: nil}), do: {[], []}

  defp direct(strikes, damage) do
    hits = for a <- strikes, a.kind == :attack, do: {a.at, damage.hit * damage.contacts}
    {hits, copies(strikes, damage.hit, damage.vortex)}
  end

  defp copies(_, _, nil), do: []

  defp copies(strikes, hit, vortex) do
    for %{kind: :copy, at: time} <- strikes, do: {time, hit * vortex.copies * vortex.multiplier}
  end

  defp first([]), do: nil
  defp first([{at, _} | _]), do: at
  defp sum(hits), do: Enum.sum_by(hits, &elem(&1, 1))

  defp wrath(_, %{decay: nil}), do: []

  defp wrath(actions, damage) do
    {bursts, _, _} =
      Enum.reduce(actions, {[], 0, 0}, fn action, {bursts, held, target} ->
        carried = if target == action.target, do: held, else: 0

        case action.kind do
          :attack -> {bursts, carried + damage.contacts * damage.decay.per_hit, action.target}
          :wrath -> {[{action.at, carried * damage.decay.multiplier} | bursts], 0, action.target}
        end
      end)

    Enum.reverse(bursts)
  end

  defp buckets(hits, periods) do
    for finish <- @bucket..@window//@bucket do
      start = finish - @bucket
      instant = Enum.sum(for {at, n} <- hits, at > start and at <= finish, do: n)
      instant + integral(periods, start, finish)
    end
  end

  defp integral(periods, start, finish) do
    Enum.sum(
      for {from, to, rate} <- periods,
          do: rate * max(0, min(finish, to) - max(start, from)) / 1000
    )
  end

  defp allies(%{mode: mode}, _, _) when mode != :full, do: []

  defp allies(attack, values, strikes) do
    companions =
      if attack.allies != [] do
        [actor(Enum.join(attack.allies, ", "), values.uptime, values.ally, nil)]
      else
        []
      end

    case attack.mirage do
      nil ->
        companions

      clone ->
        timer = Timing.granted(attack.ctx, clone.cooldown_ms, clone.duration_ms)

        # A new trigger can refresh the active interval. Never count the
        # same second twice when pricing a single observed ally rate.
        {ms, _, _, count} =
          Enum.reduce(strikes, {0, 0, 0, 0}, fn
            %{at: at}, {total, ready, until, n} when at >= ready and at < @window ->
              expires = min(@window, at + timer.duration_ms)
              {total + expires - max(at, until), at + timer.cooldown_ms, expires, n + 1}

            _, acc ->
              acc
          end)

        companions ++ [actor("Mirage · #{clone.attack}", ms / 1000, values.clone, count)]
    end
  end

  defp actor(label, seconds, rate, count) do
    %{label: label, seconds: seconds, triggers: count, total: if(rate > 0, do: seconds * rate)}
  end
end
