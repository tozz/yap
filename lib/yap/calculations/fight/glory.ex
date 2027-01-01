defmodule Yap.Calculations.Fight.Glory do
  @moduledoc """
  A sword attack can build multiple skills' Glory on one clock. Spend
  each pool separately and never credit an active instance. Count disc
  intervals and bolt triggers separately from both hits and damage.
  """
  alias Yap.Calculations.Combat.{Effect, Glory, Timeline}
  alias Yap.Calculations.Fight.{Clock, Frenzy}
  alias Yap.Calculations.Interactions.{Context, Spenders, Timing}
  alias Yap.Calculations.Synergies.Triggers
  import Context, only: [field: 4]

  @window Timeline.window()

  def fields(ctx, %{effect: :glory, cycle: cycle}) do
    targets =
      if ctx.scenario == :boss do
        field(:boss_contact, "Attacks connect with the boss", 1, 0..1)
      else
        field(:pack_contacts, "Different normal enemies hit per attack", 5, 0..20)
      end

    [
      targets,
      if(cycle.charge, do: field(:parried, "Hit the same Parried enemy again", 1, 0..1)),
      if(cycle.storm, do: field(:shock_every, "One Shock every N #{cycle.builder.name} hits (0 for none)", 1, 0..100)),
      if(cycle.dunes, do: field(:stun_every, "Heavy Stun every N #{cycle.builder.name} hits (0 for none)", 5, 0..100)),
      if(ctx.scenario == :packs and kills?(ctx, cycle),
        do: field(:attack_kills, "Normal enemies killed per connecting attack", 0, 0..20)
      )
    ]
    |> Enum.reject(&is_nil/1)
  end

  def fields(_, _), do: []

  defp kills?(ctx, cycle) do
    Enum.any?([cycle.disk, cycle.storm], &(&1 && Context.kill_glory(ctx, &1.row) > 0))
  end

  def prepare(ctx, %{cycle: cycle}, values) do
    with %{} = action <- Clock.manual(ctx, cycle.builder, values),
         {:ok, disk} <- skill(ctx, cycle.disk, values),
         {:ok, storm} <- skill(ctx, cycle.storm, values),
         {:ok, charge} <- Frenzy.prepare(ctx, cycle.charge, values) do
      parts = [
        action.name,
        if(charge[:event] == :frenzy_strikes, do: charge.action.name),
        storm && storm.action.name,
        disk && disk.action.name,
        if(charge[:event] == :frenzy_disks, do: charge.action.name)
      ]

      boss = ctx.scenario == :boss

      %{
        metric: :glory,
        unit: if(disk, do: :disc_pulse, else: :charged_bolt),
        mechanic: {cycle.builder.key, not is_nil(disk), not is_nil(storm), not is_nil(cycle.dunes), charge[:event]},
        label: Enum.join(Enum.reject(parts, &is_nil/1), " → "),
        charge: charge,
        stress: stress(cycle),
        condition: conditions(boss, cycle),
        scenario: ctx.scenario,
        contacts: if(boss, do: values.boss_contact, else: values.pack_contacts),
        kills: if(boss, do: 0, else: Map.get(values, :attack_kills, 0)),
        every_two:
          Context.stat(ctx, :glory_per_two_seconds) +
            if(boss, do: Context.stat(ctx, :glory_per_nearby_rare_two_seconds), else: 0),
        shock: values[:shock_every],
        stun: values[:stun_every],
        action: action,
        disk: disk,
        storm: storm,
        dunes: cycle.dunes,
        timer: timer(ctx, storm)
      }
    else
      _ -> nil
    end
  end

  defp skill(_, nil, _), do: {:ok, nil}

  defp skill(ctx, proof, values) do
    if action = Clock.manual(ctx, proof.row, values) do
      capacity = if Context.stat(ctx, :glory_capacity) == 1, do: 2, else: 1
      pool = Glory.new(proof.cost, capacity, Context.glory_bonus(ctx))

      {:ok,
       %{
         proof: proof,
         action: action,
         pool: pool,
         per_kill: Context.kill_glory(ctx, proof.row),
         active: nil,
         casts: 0,
         first: nil,
         uptime: 0,
         pulses: 0,
         radius: 0,
         extension: 0
       }}
    end
  end

  defp timer(_, nil), do: nil

  defp timer(ctx, storm) do
    # Charged Bolts shares the gem's links but has its own cooldown
    # and initial stock, independent of activating Shock and Awe.
    proof = storm.proof
    stock = proof.stock + Context.stat(ctx, :extra_cooldown_uses)
    timer = %{name: "Charged Bolts", seconds: proof.interval / 1000, uses: stock}
    Triggers.recharge(%{proof.row.checked | timer: timer}, ctx.totals)
  end

  defp stress(%{charge: %{}}), do: "Engage never hits a Parried enemy"
  defp stress(%{storm: nil, dunes: nil}), do: "Every other attack misses"
  defp stress(%{storm: nil}), do: "Without Heavy Stuns"
  defp stress(%{dunes: nil}), do: "Without Shock"
  defp stress(_), do: "Without Shock or Heavy Stuns"

  defp conditions(boss, cycle) do
    contacts =
      cond do
        boss -> "Each skill can gain Glory from the boss once per 0.5 s."
        cycle.charge -> "Count fresh normal enemies except for a repeated hit on a Parried target."
        true -> "Each attack hits fresh normal enemies."
      end

    [
      contacts,
      if(cycle.charge,
        do:
          "With Greentusk in the off hand, land two Engage hits on the same enemy within #{Context.number(Frenzy.parried_ms(cycle.charge) / 1000)} s to gain #{cycle.charge.amount} Frenzy."
      ),
      if(cycle.charge[:event] == :frenzy_strikes,
        do: "Eviscerate spends all charges. Assume one enemy per strike and no extra strikes from kills."
      ),
      if(cycle.charge[:event] == :frenzy_disks,
        do: "Use Sand Scour during Sandblast. One Frenzy Charge creates three discs."
      ),
      if(cycle.storm, do: Spenders.shock_instruction(cycle.builder) <> ". Bolts cannot Shock."),
      if(cycle.storm && cycle.charge,
        do: "While empowered, each follow-up strike or slash can trigger a bolt against one enemy."
      ),
      if(cycle.disk, do: "Stay within the disc. Each 150 ms interval is a chance to hit."),
      if(cycle.dunes,
        do: "Sand of the Dunes can extend an active Sandblast. Counts whole metres of combined base radius."
      ),
      "Each skill stops gaining Glory while active."
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  def run(spec, clock, mode) do
    state = %{
      disk: spec.disk,
      storm: spec.storm,
      charge: spec[:charge],
      charge_extension: 0,
      attacks: 0,
      hits: 0,
      shocks: 0,
      stuns: 0,
      bolts: 0,
      queue: [],
      first_bolt: nil,
      next: 2000,
      missed: false
    }

    {spec, state} =
      case mode do
        :normal -> {spec, state}
        :stress when is_map(state.charge) -> {spec, put_in(state.charge.same, false)}
        :stress when is_nil(spec.storm) and is_nil(spec.dunes) -> {spec, %{state | missed: true}}
        :stress -> {%{spec | shock: 0, stun: 0}, state}
      end

    if clock.stopped do
      {clock, outcome(state)}
    else
      play(spec, state, clock)
    end
  end

  defp play(spec, state, clock) do
    state = passive(spec, state, clock.now)

    key =
      Enum.find([:storm, :disk], fn k ->
        skill = state[k]
        skill && Glory.ready?(skill.pool) && not Effect.active?(skill.active, clock.now)
      end)

    case key do
      nil -> build(spec, state, clock)
      key -> perform(spec, state, clock, key, state[key].action)
    end
  end

  defp build(spec, state, clock) do
    case Frenzy.use(state.charge, state.disk, clock) do
      :skip ->
        perform(spec, state, clock, nil, spec.action)

      {:blocked, charge} ->
        perform(spec, %{state | charge: charge}, clock, nil, spec.action)

      {:strikes, charge, paid, times} ->
        next =
          Enum.reduce(times, state, fn at, acc ->
            acc = passive(spec, acc, at)
            disk = gain(acc.disk, spec, at, Glory.hit(spec.scenario), 0)
            bolts(%{acc | disk: disk}, spec, at, 1)
          end)

        play(spec, %{next | charge: charge}, paid)

      {:disks, charge, paid, radius} ->
        # The slash can connect once. The discs themselves aren't melee hits.
        next = passive(spec, state, paid.now) |> extend(radius, paid.now) |> bolts(spec, paid.now, 1)
        added = next.disk.extension - state.disk.extension
        play(spec, %{next | charge: charge, charge_extension: state.charge_extension + added}, paid)
    end
  end

  defp perform(spec, state, clock, key, action) do
    case Clock.perform(clock, action) do
      {:ok, next} ->
        if key do
          # Resource recovery can delay the start. Check for idle decay
          # before committing the skill or spending any other resource.
          time = next.now - action.duration
          ready = passive(spec, state, time)

          if Glory.ready?(ready[key].pool) do
            spent = Map.update!(ready, key, &activate(&1, next))
            play(spec, spent, next)
          else
            elapsed = Clock.advance(clock, time)
            play(spec, ready, %{elapsed | waits: next.waits, cooldown_wait: next.cooldown_wait})
          end
        else
          state = passive(spec, state, next.now)
          play(spec, attack(spec, state, next.now), next)
        end

      {:stop, last} ->
        {last, outcome(passive(spec, state, @window))}
    end
  end

  defp passive(spec, %{next: time} = state, at) when time <= at do
    state =
      update_pools(state, fn skill ->
        if Effect.active?(skill.active, time) do
          skill
        else
          %{skill | pool: Glory.credit(skill.pool, time, spec.every_two)}
        end
      end)

    passive(spec, %{state | next: time + 2000}, at)
  end

  defp passive(_, state, at) do
    update_pools(state, &%{&1 | pool: Glory.advance(&1.pool, at)})
  end

  defp update_pools(state, fun) do
    Enum.reduce([:disk, :storm], state, fn key, acc ->
      if acc[key], do: Map.update!(acc, key, fun), else: acc
    end)
  end

  defp activate(skill, %{now: now, waits: waits}) do
    active = Effect.place(now, skill.proof.duration, 1)
    pulses = intervals(active, skill.proof.interval)
    skill = Map.put_new(skill, :first_wait, waits)

    %{
      skill
      | active: active,
        casts: skill.casts + 1,
        first: skill.first || now,
        pool: Glory.spend(skill.pool),
        radius: 0,
        uptime: skill.uptime + min(active.expires, @window) - now,
        pulses: skill.pulses + pulses
    }
  end

  defp attack(spec, state, time) do
    state = %{state | attacks: state.attacks + 1}

    if spec.contacts == 0 or (state.missed and rem(state.attacks, 2) == 0) do
      state
    else
      hits = state.hits + 1
      shock = occurs?(spec.shock, hits)
      stun = occurs?(spec.stun, hits)
      kills = min(spec.kills, spec.contacts)
      {charge, repeat} = Frenzy.hit(state.charge, time, spec.scenario, spec.contacts - kills)
      # Only the Parried monster can be a repeat here. Each pool may
      # have been active or missed its own condition on the earlier hit.
      previous = if repeat == 1, do: state.charge.debuff.start
      contacts = eligible(state.disk, previous, spec.contacts)
      credit_shock = shock and eligible(state.storm, previous, spec.contacts) > 0
      disk = gain(state.disk, spec, time, contacts * Glory.hit(spec.scenario), kills)
      storm = gain(state.storm, spec, time, if(credit_shock, do: state.storm.proof.per_shock, else: 0), kills)

      state = %{
        state
        | hits: hits,
          charge: charge,
          disk: disk,
          storm: storm,
          shocks: state.shocks + if(shock, do: 1, else: 0)
      }

      state = if stun, do: extend(%{state | stuns: state.stuns + 1}, spec.dunes.radius, time), else: state
      bolts(state, spec, time, spec.contacts)
    end
  end

  defp occurs?(n, hits), do: is_integer(n) and n > 0 and rem(hits, n) == 0

  defp eligible(%{last_contact: at}, at, contacts) when is_integer(at), do: contacts - 1
  defp eligible(_, _, contacts), do: contacts

  defp gain(nil, _, _, _, _), do: nil

  defp gain(skill, spec, time, amount, kills) do
    if Effect.active?(skill.active, time) do
      skill
    else
      earned = Glory.contact(skill.pool, time, amount, spec.scenario)
      skill = if amount > 0, do: Map.put(skill, :last_contact, time), else: skill
      %{skill | pool: Glory.credit(earned, time, kills * skill.per_kill)}
    end
  end

  defp extend(state, radius, time) do
    %{active: active, proof: proof} = disk = state.disk

    if Effect.active?(active, time) do
      radius = disk.radius + radius
      percent = div(radius, 10) * proof.extension
      duration = div(proof.duration * (100 + min(percent, proof.maximum)), 100)
      next = Effect.extend(active, time, duration - (active.expires - active.start), duration)
      added = min(next.expires, @window) - min(active.expires, @window)
      pulses = intervals(next, proof.interval) - intervals(active, proof.interval)

      disk = %{
        disk
        | active: next,
          radius: radius,
          pulses: disk.pulses + pulses,
          uptime: disk.uptime + added,
          extension: disk.extension + added
      }

      %{state | disk: disk}
    else
      state
    end
  end

  defp bolts(state, spec, time, contacts) do
    if state.storm && Effect.active?(state.storm.active, time) do
      queue =
        Enum.reduce(1..contacts, state.queue, fn _, pending ->
          Timing.consume(spec.timer, pending, time / 1000) || pending
        end)

      ready = Enum.count(state.queue, &(&1 > time / 1000 + 1.0e-8))
      %{state | queue: queue, bolts: state.bolts + length(queue) - ready, first_bolt: state.first_bolt || time}
    else
      state
    end
  end

  # Placement and expiry are exclusive. A tick that lands exactly
  # at the end of the replay still counts, like any other hit.
  defp intervals(active, interval), do: Effect.pulses(active, interval, @window + 1)

  defp outcome(state) do
    %{disk: disk, storm: storm} = state
    first = if disk, do: disk.first && disk.first + disk.proof.interval, else: state.first_bolt

    %{
      count: if(disk, do: disk.pulses, else: state.bolts),
      first_ms: if(first && first <= @window, do: first),
      uptime_ms: (disk || storm).uptime,
      casts: (disk || storm).casts,
      attacks: state.attacks,
      hits: state.hits,
      shocks: state.shocks,
      stuns: state.stuns,
      frenzy: Frenzy.summary(state.charge),
      charge_extension_ms: state.charge_extension,
      extension_ms: disk && disk.extension,
      bolts: state.bolts,
      sandblast: summary(disk),
      empowerment: summary(storm)
    }
  end

  defp summary(nil), do: nil

  defp summary(skill) do
    %{
      casts: skill.casts,
      required: skill.pool.cost,
      left: skill.pool.value,
      first: skill.first,
      first_wait: skill[:first_wait],
      duration: skill.proof.duration
    }
  end
end
