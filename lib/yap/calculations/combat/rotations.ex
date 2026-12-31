defmodule Yap.Calculations.Combat.Rotations do
  @moduledoc """
  Search actions the player controls, holding gear, observed contacts, hit
  damage, target defences and action speeds fixed. A timing with only a
  known subtotal can illustrate a threshold but cannot win a damage search.
  """
  alias Yap.Calculations.Combat
  alias Yap.Calculations.Combat.{Allies, Attack, Findings, Settings, Timeline}
  import Yap.Calculations.Interactions.Context, only: [number: 1]

  def find(attack, values) do
    for scenario <- ~w(boss packs) do
      values = %{values | scenario: scenario}
      result = search(attack, values)
      describe(result, attack, values)
    end
  end

  # Used for both the current setup and shortlisted proposals.
  def search(attack, values) do
    baseline = baseline(attack, values)
    others = alternatives(attack, values, baseline.side)
    candidates = [baseline | others]
    possible = Enum.filter(others, &feasible?(&1, values))
    eligible = Enum.filter([baseline | possible], &measured?(&1.side, values.goal))
    winner = choose(eligible, values.goal)
    preview = alternative(possible, values.goal)
    %{baseline: baseline, winner: winner, preview: preview, tried: length(candidates)}
  end

  defp baseline(%{row: nil} = attack, %{goal: "combined"} = values) do
    simulate(attack, values, :allies, "Keep allies attacking", :full, %{})
  end

  defp baseline(%{mechanic: :thunder} = attack, values) do
    simulate(attack, values, :direct, "Repeat uncharged slams", :plain, %{})
  end

  defp baseline(%{mechanic: type} = attack, values) when type in [:decay, :vortex] do
    title = if type == :vortex, do: "Fire directly", else: "Attack without Wrath"
    simulate(attack, values, :direct, title, :plain, %{})
  end

  defp baseline(%{mechanic: :viper} = attack, values) do
    simulate(attack, values, :direct, "Continuous stabs", :full, %{pause_ms: 0, rhythm: "manual"})
  end

  defp baseline(attack, values) do
    simulate(attack, values, :direct, "Repeat the attack", :full, %{})
  end

  defp alternatives(%{mechanic: :thunder} = attack, values, _) do
    [simulate(attack, values, :thunder, "Build and spend Power Charges", :full, %{})]
  end

  defp alternatives(%{mechanic: :decay} = attack, values, side) do
    deadline = limit(values)
    last = max(0, min(50, div(deadline - 600 - values.start * 1000, values.attack_ms)))
    max_blades = min(side.contacts, values[:extract] || 0)

    runs =
      for blades <- 0..max_blades, into: %{} do
        inputs = if attack.blades, do: %{values | extract: blades}, else: values
        {blades, Combat.wrath_cycles(attack, inputs, side)}
      end

    for count <- 1..last//1,
        side.contacts > 0,
        blades <- 0..max_blades,
        values.start * 1000 + count * values.attack_ms + 600 + blades * (values[:blade_ms] || 0) <= deadline do
      tweaks = %{cycle: count}
      tweaks = if attack.blades, do: Map.put(tweaks, :extract, blades), else: tweaks
      kind = if blades > 0, do: :blades, else: :wrath
      trial = runs[blades].(count, sequence(count, blades))
      candidate(trial, values, kind, tweaks)
    end
  end

  defp alternatives(%{mechanic: :vortex} = attack, values, _) do
    [
      simulate(attack, values, :single, "Place one vortex", :full, %{placement_mode: "once"}),
      simulate(attack, values, :vortex, "Replace the vortex", :full, %{placement_mode: "repeat"})
    ]
  end

  defp alternatives(%{mechanic: :viper} = attack, values, %{output: %{poison: %{} = poison}}) do
    refresh =
      if Map.has_key?(values, :rhythm) and poison.limit == 1 and poison.eligible > 0 and poison.duration > 0 do
        [simulate(attack, values, :refresh, "Refresh on expiry", :refresh, %{pause_ms: 0, rhythm: "expiry"})]
      else
        []
      end

    duration = ceil(poison.duration * 1000)
    expiry = div(duration, max(1, poison.limit))
    pool = recovery_interval(attack, values)
    intervals = [values.pause_ms + values.attack_ms, expiry, div(expiry, 2), div(expiry, 3), 2 * values.attack_ms, pool]

    paced =
      for interval <- Enum.uniq(intervals),
          ms = interval - values.attack_ms,
          ms in 1..30_000 do
        simulate(attack, values, :paced, "Pause #{ms} ms after each stab", :full, %{pause_ms: ms, rhythm: "manual"})
      end

    refresh ++ paced
  end

  defp alternatives(_, _, _), do: []

  defp sequence(1, 0), do: "Dreamer’s Wrath after 1 attack"
  defp sequence(count, 0), do: "Dreamer’s Wrath after #{count} attacks"

  defp sequence(count, blades) do
    channel = if blades == 1, do: "Blade Vortex once", else: "Blade Vortex for #{blades} extractions"

    case count do
      1 -> "1 throw → #{channel} → Wrath"
      2 -> "1 throw → #{channel} → 1 throw → Wrath"
      n -> "1 throw → #{channel} → #{n - 1} throws → Wrath"
    end
  end

  defp recovery_interval(attack, %{resources: "limited"} = v) do
    case Attack.configure(attack, v, :full).cost do
      %{mana: mana} when v.regen > 0 -> ceil(1000 * mana / v.regen)
      _ -> 0
    end
  end

  defp recovery_interval(_, _), do: 0

  defp simulate(attack, values, kind, title, mode, changes) do
    side = Combat.simulate(attack, mode, title, Map.merge(values, changes))
    candidate(side, values, kind, changes)
  end

  defp candidate(side, values, kind, changes) do
    params = Map.new(changes, fn {key, value} -> {Atom.to_string(key), to_string(value)} end)
    %{kind: kind, params: Map.put(params, "scenario", values.scenario), changes: changes, side: side}
  end

  defp limit(values) do
    if values.scenario == "packs" or values.goal == "opening" do
      min(Timeline.bucket(), values.deadline * 1000)
    else
      values.deadline * 1000
    end
  end

  defp feasible?(%{kind: kind, side: side}, values) when kind in [:wrath, :blades] do
    burst = side.output.first_burst
    is_integer(burst) and burst <= limit(values) and (kind != :blades or side.output.extractions > 0)
  end

  defp feasible?(%{kind: kind, side: side}, _) when kind in [:vortex, :single], do: side.output.interceptions > 0
  defp feasible?(%{kind: :thunder, side: side}, _), do: side.output.charged > 0
  defp feasible?(_, _), do: true

  defp measured?(side, "combined"), do: not is_nil(Allies.combined(side))
  defp measured?(%{output: %{attacks: 0}}, _), do: false
  defp measured?(side, "survival"), do: is_nil(side.defence.provisional) and is_nil(side.timeline.stopped)
  defp measured?(side, "opening"), do: side.accountable and side.output.opening > 0
  defp measured?(side, _), do: side.accountable and side.output.contacts > 0

  defp choose([], _), do: nil

  defp choose(rows, "simple") do
    highest = Enum.max_by(rows, & &1.side.output.total).side.output.total

    rows
    |> Enum.filter(&(&1.side.output.total >= highest * 0.95))
    |> Enum.min_by(&{&1.side.output.actions, -&1.side.output.total})
  end

  defp choose(rows, goal) do
    Enum.max_by(rows, fn %{side: side} ->
      case goal do
        "survival" -> {side.defence.survived, side.defence.warning || 30_001, side.defence.low, -side.output.actions}
        "opening" -> {side.output.opening, side.output.total, -side.output.actions}
        "combined" -> {Allies.combined(side).total, -side.output.actions, side.output.opening}
        "sustain" -> {side.output.total, -side.output.actions, side.output.opening}
      end
    end)
  end

  defp alternative(rows, goal) do
    rows
    |> Enum.reject(&(&1.side.timeline.stopped || &1.side.output.blade_limit))
    |> Enum.max_by(
      fn %{side: side} ->
        case goal do
          "opening" -> side.output.opening || side.output.interceptions
          _ -> side.output.total || side.output.interceptions
        end
      end,
      fn -> nil end
    )
  end

  defp describe(r, attack, values) do
    base = r.baseline.side
    selected = if r.winner && r.winner != r.baseline, do: r.winner, else: r.preview

    %{
      scenario: values.scenario,
      baseline: summary(r.baseline),
      best: summary(r.winner),
      preview: summary(selected),
      threshold: if(values.goal != "combined", do: threshold(attack.mechanic, base, selected, values)),
      speed: sensitivity(attack, selected, values),
      tried: r.tried,
      allies: base.output.allies,
      note: note(r, attack, values)
    }
  end

  # Vary just the attack interval. Re-optimising the sequence at this
  # point would hide whether a particular timing still pays for itself.
  defp sensitivity(attack, %{side: %{accountable: true} = side} = candidate, %{goal: goal} = v)
       when goal in ["sustain", "opening", "simple"] do
    for percent <- [80, 120],
        ms = round(v.attack_ms * percent / 100),
        ms in Settings.replay_interval() do
      values = %{v | attack_ms: ms}
      direct = baseline(attack, values)
      other = simulate(attack, values, candidate.kind, side.title, side.mode, candidate.changes)
      key = if goal == "opening", do: :opening, else: :sustain

      cond do
        not direct.side.accountable or not other.side.accountable -> %{ms: ms, issue: :unavailable}
        not feasible?(other, values) -> %{ms: ms, issue: :late}
        true -> %{ms: ms, delta: other.side.output[key] - direct.side.output[key]}
      end
    end
  end

  defp sensitivity(_, _, _), do: []

  defp summary(nil), do: nil

  defp summary(%{kind: kind, params: params, side: side}) do
    x = side.output

    %{
      kind: kind,
      params: params,
      title: side.title,
      total: x.total,
      opening: x.opening,
      sustain: x.sustain,
      peak: x.peak_decay,
      burst: x.first_burst,
      actions: x.actions,
      wait: side.timeline.cost_wait,
      blades: x.blade_contacts,
      bursts: x.bursts,
      measured: side.accountable,
      combined: get_in(Allies.combined(side), [:sustain]),
      stopped: side.timeline.stopped,
      incoming: side.defence.survived,
      interruption: side.defence.warning || side.defence.lethal
    }
  end

  defp threshold(:decay, base, %{side: %{output: %{poison: nil}} = side}, _) do
    x = side.output
    missed = base.output.contacts - x.contacts

    if missed > 0 and x.detonated > 0 and (x.blade_contacts == 0 or is_number(x.blade_damage)) do
      hit = (x.detonated + (x.blade_damage || 0)) / missed
      "Over 30 s, attacks alone catch up at #{number(hit)} damage per hit."
    end
  end

  defp threshold(:vortex, _, _, %{distance: d}) when d > 6, do: nil
  defp threshold(:vortex, base, %{side: side}, _), do: Findings.threshold(base, side)

  defp threshold(:viper, %{output: %{poison: %{} = p}}, _, _) do
    "#{p.blocked} blocked applications with continuous stabs. Ordinary poison lasts #{number(p.duration)} s."
  end

  defp threshold(_, _, _, _), do: nil

  defp note(%{winner: nil, baseline: %{side: %{timeline: %{stopped: why}}}}, _, _) when is_binary(why), do: why

  defp note(%{winner: nil}, _, %{goal: "combined", ally: rate}) when rate > 0,
    do: "Clear observed party damage to rank rotations from individual hits."

  defp note(%{winner: nil}, _, %{goal: "combined"}) do
    "Provide each member’s base hit and verify all sockets, attack ranges and reservations before ranking combined damage."
  end

  defp note(%{winner: %{kind: :allies}}, _, _), do: "There is no player attack to retime."

  defp note(
         %{baseline: %{side: %{output: %{breakdown: %{formation: %{budget: %{blocked: true, issue: issue}}}}}}},
         %{row: nil},
         _
       ),
       do: issue

  defp note(
         %{baseline: %{side: %{output: %{breakdown: %{total: %{} = total, formation: %{}, override: false}}}}},
         %{row: nil},
         _
       ) do
    "Ally subtotal · #{number(total.sustain)}/s over 30 s. There is no player attack to retime."
  end

  defp note(_, %{row: nil, allies: [_ | _]}, values) do
    if values.ally > 0 do
      "Keep companions active. Each extra second of uptime is worth #{number(values.ally)} observed damage, up to 30 s."
    else
      "Enter observed companion damage and uptime. Permission alone cannot establish damage."
    end
  end

  defp note(_, %{row: nil} = attack, _), do: attack.missing || attack.unavailable

  defp note(%{winner: nil, baseline: %{side: %{contacts: 0}}}, _, _),
    do: "No hits connect. Check the contacts per attack."

  defp note(%{winner: nil, baseline: %{side: %{accountable: true}}}, _, %{goal: "opening"}),
    do: "No player damage lands in the first 3 s. Check the delay and attack time."

  defp note(%{winner: nil, baseline: %{side: side}}, _, %{goal: "survival"}), do: side.defence.provisional

  defp note(%{winner: nil, baseline: %{side: side}}, _, _),
    do: List.first(side.issues) || "Enter a measured hit before choosing by damage."

  defp note(_, %{blades: %{}}, %{extract: n, blade_hit: 0, blade_source: "observed"}) when n > 0,
    do: "Enter Blade Vortex hit damage to rank the channel as well."

  defp note(_, %{mechanic: :vortex}, %{distance: d}) when d > 6,
    do: "At this distance no vortex copies reach the target."

  defp note(_, _, %{goal: "simple"}), do: "Fewest actions within 5% of the highest modelled damage."
  defp note(_, _, %{goal: "survival"}), do: "The maximum hit is unchanged. Check repeated hits and missed payments."
  defp note(_, _, _), do: nil
end
