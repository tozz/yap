defmodule Yap.Calculations.Fight.Sustain do
  @moduledoc """
  A sprint occupies the player. A link can drain the player's pools
  during attacks, but any added Fire belongs solely to the Squire.
  """
  alias Yap.Calculations.Fight.Clock
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Combat.Timeline

  def swarm(values, %{swarm: %{interval_ms: ms} = swarm, illusion: %{conditional: _}}) do
    contact = min(values.sprint, values.nearby)
    short = min(2, contact)
    drain = if swarm.scales, do: swarm.scales.drain / max(1, values.sprint), else: 0

    %{
      label: "Queen’s Procession",
      metric: :self_hits,
      stress: "Only #{short} s in reach during the sprint.",
      condition:
        "One sprint, starting in contact. Each self-hit may trigger Shadow Illusion. Armour, interruptions and explosions still need checking.",
      duration: values.sprint * 1000,
      contact: contact * 1000,
      short: short * 1000,
      interval: ms * 100,
      speed: swarm.speed,
      base: swarm.base,
      range: swarm.range,
      cost: %{mana: drain, life: 0}
    }
  end

  def swarm(_, _), do: nil

  def link(ctx, lead, values, %{holyflame: %{recipient: "Squire"} = link, squire: %{used: used}}) do
    row = Enum.find(Context.ordered_skills(ctx), &(&1.key == lead))

    action =
      if row && "Attack" in (row.main["active_skill"]["types"] || []) do
        Clock.manual(ctx, row, values)
      end

    duration = max(1, link.seconds)
    cost = %{mana: link.mana / duration, life: link.life_cost / duration}

    %{
      label: "Holyflame Link",
      metric: :linked,
      stress: "The Squire stays out of link range.",
      condition:
        "Cast the link, then maintain it while the Squire attacks. Only the ally gains Fire. " <>
          if(action, do: "Use #{action.name} when the player can afford it.", else: "Player attacks are excluded."),
      action: action,
      cast: %{
        key: "HolyflameLinkPlayer",
        name: "Holyflame Link",
        timer: nil,
        duration: values.action_ms,
        cost: link.cast
      },
      cost: cost,
      duration: link.seconds * 1000,
      used: used,
      base: Map.get(link, :base, {0, 0}),
      per_hit: link.per_hit
    }
  end

  def link(_, _, _, _), do: nil

  def run(%{metric: :self_hits} = spec, clock, mode) do
    {covered, upkeep} = Clock.maintain(clock, spec.cost, spec.duration)
    final = Clock.advance(covered, clock.now + spec.duration)
    contact = if mode == :stress, do: spec.short, else: spec.contact
    time = min(contact, final.now - clock.now)
    count = div(time * spec.speed, spec.interval)
    first = if count > 0, do: clock.now + Integer.ceil_div(spec.interval, spec.speed)

    # Only Siren’s Scales costs Mana. A lost reduction leaves the sprint
    # and its cadence intact, including a partial interval at depletion.
    reduced = div(min(time, upkeep) * spec.speed, spec.interval)
    remaining = count - reduced
    {low, high} = spec.range
    {base_low, base_high} = spec.base
    physical = {low * reduced + base_low * remaining, high * reduced + base_high * remaining}

    final =
      if covered.stopped do
        %{final | stopped: "Siren’s Scales ran out of Mana. Later self-hits use the full amount."}
      else
        final
      end

    {final, %{first_ms: first, count: count, uptime_ms: time, physical: physical}}
  end

  def run(%{metric: :linked} = spec, clock, mode) do
    if mode == :stress or spec.duration == 0 do
      maintain(spec, clock, 0)
    else
      case Clock.perform(clock, spec.cast) do
        {:ok, start} -> maintain(spec, start, spec.duration)
        {:stop, last} -> {last, %{count: 0, uptime_ms: 0, first_ms: nil, per_hit: 0, attacks: 0}}
      end
    end
  end

  defp maintain(spec, clock, duration) do
    {active, time} = Clock.maintain(clock, spec.cost, duration, spec.action)
    uptime = if spec.used > 0, do: time, else: 0
    first = if uptime > 0, do: clock.now

    # Losing the link only stops its drain. Keep the player's remaining
    # pools and cooldowns for attacks during the rest of the window.
    final =
      if time < min(duration, Timeline.window() - clock.now) do
        rest = finish_attacks(%{active | stopped: nil}, spec.action)
        reason = "Holyflame Link ended early because recovery could not sustain it."
        %{rest | stopped: if(rest.stopped, do: reason <> " " <> rest.stopped, else: reason)}
      else
        finish_attacks(active, spec.action)
      end

    {final,
     %{
       first_ms: first,
       uptime_ms: uptime,
       count: if(uptime > 0, do: 1, else: 0),
       attacks: final.actions - clock.actions,
       per_hit: if(uptime > 0, do: spec.per_hit, else: 0)
     }}
  end

  defp finish_attacks(clock, nil), do: clock

  defp finish_attacks(clock, action) do
    case Clock.perform(clock, action) do
      {:ok, paid} -> finish_attacks(paid, action)
      {:stop, last} -> last
    end
  end
end
