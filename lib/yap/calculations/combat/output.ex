defmodule Yap.Calculations.Combat.Output do
  @moduledoc """
  Account for the player's direct hits, effects and separate actors.
  Preserve missing damage as unknown. Report a subtotal when only an
  explosion, a hit or an observed ally is available.
  """
  alias Yap.Calculations.Combat.{Blades, Poison, Timeline}
  alias Yap.Calculations.Interactions.Timing

  @window Timeline.window()
  @bucket Timeline.bucket()

  def evaluate(attack, damage, timeline, values) do
    actions = timeline.actions
    strikes = Enum.filter(actions, &(&1.kind in [:attack, :copy]))
    poison = Poison.run(damage.viper, strikes, values)
    {blades, extractions, limited} = Blades.contacts(actions, damage[:blades], values)
    {bursts, peak} = wrath(actions, damage, blades)

    blade_hits =
      case damage[:blades] do
        %{hit: cost} when is_number(cost) -> Enum.map(blades, fn {at, _} -> {at, cost} end)
        _ -> []
      end

    intercepted = Enum.count(strikes, &(&1.kind == :copy))
    copies = if damage.vortex, do: intercepted * damage.vortex.copies, else: 0

    measured = is_number(damage.hit)
    {hits, copied} = direct(strikes, damage)

    detonations = for {at, amount} <- bursts, amount > 0, do: {at, amount}

    dots = if poison, do: poison.periods, else: []
    player = hits ++ copied ++ detonations ++ blade_hits
    priced = measured or (attack.use? and not is_nil(damage.decay))
    buckets = if priced, do: buckets(player, dots)
    total = if priced, do: Enum.sum(buckets)
    allies = allies(attack, values, strikes)
    attacks = length(strikes)
    charged = for %{charged: true} = action <- strikes, do: action.at

    contacts =
      if damage[:thunder] do
        Enum.sum_by(strikes, & &1.contacts)
      else
        (attacks - intercepted) * damage.contacts + copies
      end

    %{
      direct: if(measured, do: sum(hits)),
      ordinary: if(poison, do: integral(dots, 0, @window)),
      poison: poison && Map.delete(poison, :periods),
      bursts: length(detonations),
      detonated: sum(detonations),
      peak_decay: peak,
      extractions: extractions,
      blade_contacts: length(blades),
      blade_limit: limited,
      blade_damage: if(blade_hits != [], do: sum(blade_hits)),
      first_burst: first(detonations),
      interceptions: intercepted,
      copies: copies,
      copied: if(measured, do: sum(copied)),
      setup: Enum.count(actions, &(&1.kind == :vortex)),
      first_copy: if(copies > 0, do: Enum.find(strikes, &(&1.kind == :copy)).at),
      first_attack: if(strikes != [], do: hd(strikes).at),
      actions: length(actions),
      attacks: attacks,
      contacts: contacts,
      charged: length(charged),
      first_charged: List.first(charged),
      charges: Enum.count(strikes, & &1[:gained]),
      slams: Enum.count(strikes, &(&1[:phase] == 5)),
      buckets: buckets,
      total: total,
      opening: if(priced, do: hd(buckets)),
      sustain: if(priced, do: total * 1000 / @window),
      measured: measured,
      allies: allies
    }
  end

  defp direct(_, %{hit: nil}), do: {[], []}

  defp direct(strikes, %{thunder: %{}}), do: {Enum.map(strikes, &{&1.at, &1.amount}), []}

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

  defp wrath(_, %{decay: nil}, _), do: {[], nil}

  defp wrath(actions, damage, blades) do
    decay = damage.decay
    contacts = for {at, target} <- blades, do: {at, target, 1}

    primary =
      for a <- actions,
          a.kind in [:attack, :wrath],
          do: {a.at, a.target, if(a.kind == :attack, do: damage.contacts, else: :burst)}

    # For simultaneous contacts, an explosion consumes the hits that
    # just landed. Decay never transfers to the next enemy.
    events = if contacts == [], do: primary, else: Enum.sort(primary ++ contacts)

    {bursts, _, _, peak} =
      Enum.reduce(events, {[], 0, 0, 0}, fn {at, enemy, count}, {bursts, held, target, peak} ->
        carried = if target == enemy, do: held, else: 0

        case count do
          :burst ->
            {[{at, carried * decay.multiplier} | bursts], 0, enemy, peak}

          n ->
            total = carried + n * decay.per_hit
            stored = if decay[:cap] in [nil, 0], do: total, else: min(total, decay.cap)
            {bursts, stored, enemy, max(peak, stored)}
        end
      end)

    {Enum.reverse(bursts), peak}
  end

  defp buckets(hits, periods) do
    # A hit at the exact boundary belongs to the interval just completed.
    # Accumulate once, preserving the original order of floating point adds.
    damage =
      for {at, n} <- hits, at > 0 and at <= @window, reduce: :erlang.make_tuple(div(@window, @bucket), 0) do
        totals ->
          index = div(at - 1, @bucket)
          put_elem(totals, index, elem(totals, index) + n)
      end

    for {amount, index} <- Enum.with_index(Tuple.to_list(damage)) do
      start = index * @bucket
      amount + integral(periods, start, start + @bucket)
    end
  end

  defp integral(periods, start, finish) do
    Enum.sum(
      for {from, to, rate} <- periods,
          do: rate * max(0, min(finish, to) - max(start, from)) / 1000
    )
  end

  defp allies(%{mode: mode}, _, _) when mode not in [:full, :refresh], do: []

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
