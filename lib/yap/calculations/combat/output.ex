defmodule Yap.Calculations.Combat.Output do
  @moduledoc """
  Account for the player's direct hits, effects and separate actors.
  Preserve missing damage as unknown. Report a subtotal when only an
  explosion, a hit or an observed ally is available.
  """
  alias Yap.Calculations.Combat.{Allies, ArmourBreak, Blades, Poison, Sources, Timeline}
  alias Yap.Calculations.Interactions.Timing

  @window Timeline.window()

  def evaluate(attack, damage, timeline, values, scope \\ :setup) do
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
    breaks = ArmourBreak.timeline(damage[:breaker], strikes)
    {hits, copied} = direct(strikes, damage, breaks)

    detonations = for {at, amount} <- bursts, amount > 0, do: {at, amount}

    ailment = if poison, do: Sources.periods(:poison, "Ordinary poison", poison.periods)

    sources =
      [
        if(measured, do: Sources.hits(:direct, "Direct hits", hits)),
        if(measured && damage.vortex, do: Sources.hits(:copies, "Blazing Vortex copies", copied)),
        if(attack.use? && damage.decay, do: Sources.hits(:wrath, "Dreamer’s Wrath", detonations)),
        if(blade_hits != [], do: Sources.hits(:blades, "Blade Vortex", blade_hits)),
        if(poison && poison.bursts != [], do: Sources.hits(:virulent, "Virulent Burst", poison.bursts)),
        ailment
      ]
      |> Enum.reject(&is_nil/1)

    player = Sources.combine(sources)

    include_allies =
      attack.mode in [:full, :refresh] or
        (values[:goal] == "combined" and attack.mechanic in [:thunder, :decay, :vortex])

    formation =
      if scope == :setup and include_allies and attack[:roster] not in [nil, []] do
        Allies.run(Allies.prepare(attack.ctx, attack.roster, values), nil, breaks)
      end

    allies = if scope == :setup and include_allies, do: allies(attack, values, strikes, formation), else: []

    breakdown =
      if scope == :setup do
        Sources.breakdown(sources, formation, for(a <- allies, a.source, do: a.source))
      end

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
      ordinary: ailment && ailment.total,
      virulent: if(poison && poison.bursts != [], do: sum(poison.bursts)),
      poison:
        poison &&
          poison
          |> Map.drop([:periods, :bursts, :burst_periods])
          |> Map.put(:triggered, length(poison.bursts))
          |> Map.put(:burst_poison, Sources.periods(:burst_poison, "Poison from burst", poison.burst_periods).total),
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
      sources: sources,
      breaks: if(scope == :player, do: breaks, else: []),
      armour_broken: breaks != [],
      breakdown: breakdown,
      buckets: player && player.buckets,
      total: player && player.total,
      opening: player && player.opening,
      sustain: player && player.sustain,
      measured: measured,
      allies: allies
    }
  end

  defp direct(_, %{hit: nil}, _), do: {[], []}

  defp direct(strikes, %{breaker: %{parts: {_, _}} = model}, breaks) do
    hits =
      for %{at: at} <- strikes do
        armour = ArmourBreak.at(breaks, at, model.armour)
        {at, ArmourBreak.hit(model, armour)}
      end

    {hits, []}
  end

  defp direct(strikes, %{thunder: %{}}, _), do: {Enum.map(strikes, &{&1.at, &1.amount}), []}

  defp direct(strikes, damage, _) do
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

  defp allies(attack, values, strikes, formation) do
    # A measured rate can fill in missing damage, but it cannot revive
    # a disabled actor or pay a reservation.
    eligible =
      case formation do
        nil -> attack.allies
        %{budget: %{blocked: true}} -> []
        %{actors: actors} -> attack.allies -- for actor <- actors, not actor.observable, do: actor.name
      end

    companions =
      if eligible != [] do
        [
          actor(:observed, Enum.join(eligible, ", "), values.uptime, values.ally, nil, [
            {0, values.uptime * 1000, values.ally}
          ])
        ]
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
        {periods, _, _, count} =
          Enum.reduce(strikes, {[], 0, 0, 0}, fn
            %{at: at}, {periods, ready, until, n} when at >= ready and at < @window ->
              expires = min(@window, at + timer.duration_ms)
              {[{max(at, until), expires, values.clone} | periods], at + timer.cooldown_ms, expires, n + 1}

            _, acc ->
              acc
          end)

        ms = Enum.sum_by(periods, fn {from, to, _} -> to - from end)
        companions ++ [actor(:mirage, "Mirage · #{clone.attack}", ms / 1000, values.clone, count, periods)]
    end
  end

  defp actor(key, label, seconds, rate, count, periods) do
    source = if rate > 0, do: Sources.periods(key, label <> " · observed", periods)
    %{label: label, seconds: seconds, triggers: count, total: if(rate > 0, do: seconds * rate), source: source}
  end
end
