defmodule Yap.Calculations.Fight.Projectiles do
  @moduledoc """
  Replay a paid placement, player shots, and optional follow-ups. A
  single shot can meet one field. An emitted copy is not a contact.
  The same clock pays for charging, placing, swapping and detonating.
  """
  alias Yap.Calculations.Chains
  alias Yap.Calculations.Combat.{Effect, Timeline}
  alias Yap.Calculations.Fight.Clock
  alias Yap.Calculations.Interactions.{Context, Resources}
  alias Yap.Calculations.Mechanics.Projectiles, as: Evidence

  import Context, only: [field: 4, number: 1]

  def fields(%{effect: :projectiles, shot: shot, field: field, receiver: receiver}) do
    charged = Evidence.channel(shot.main)

    setup =
      case field do
        nil ->
          []

        %{row: nil} ->
          [
            field(:vortex_rank, "Blazing Vortex level on the bow", 1, 1..20),
            field(:field_count, "Vortices in the firing line per placement", 1, 1..field.proof.maximum),
            field(:relays, "Other vortices reached in succession by a copy", 0, 0..(field.proof.maximum - 1))
          ]

        _ ->
          []
      end

    follow =
      case receiver do
        %{unit: :rod_burst} ->
          [
            field(:rods, "Rods to keep active", 1, 1..receiver.maximum),
            field(:chains, "Rods reached per impact (0 if none)", 1, 0..2)
          ]

        %{unit: :cloud_blast} ->
          [detonation_field(receiver.stages)]

        _ ->
          []
      end

    inputs = [
      if(field, do: field(:placement_ms, "Time to place #{field.name} (ms)", 600, 100..5000)),
      if(field, do: field(:distance_m, "Distance from copy source to target (m)", 2, 0..100)),
      if(field, do: field(:copy_contacts, "Copies reaching targets per interception", 1, 0..20)),
      if(charged, do: charge_field(shot)),
      if(charged && charged[:timing], do: field(:perfect, "Perfect Timing on release", 0, 0..1))
    ]

    setup ++ Enum.reject(inputs, &is_nil/1) ++ follow
  end

  def fields(_), do: []

  def charge_field(shot), do: field(:charge_ms, "Time channelling #{shot.name} (ms)", 500, 100..5000)

  def detonation_field(stages), do: field(:detonation_ms, "Channel to #{stages} stages (ms)", 1000, 100..5000)

  def label(%{shot: shot, field: field, receiver: receiver}, contexts \\ []) do
    rod = if receiver[:unit] == :rod_burst, do: receiver.row.name
    detonator = if receiver[:unit] == :cloud_blast, do: receiver.row.name

    steps =
      case contexts do
        [first, second] ->
          [Context.set_name(first), field.name, Context.set_name(second), rod, shot.name, detonator]

        _ ->
          [rod, field && field.name, shot.name, detonator]
      end

    Enum.join(Enum.reject(steps, &is_nil/1), " → ")
  end

  def prepare(contexts, focus, values) do
    target = List.last(contexts)
    swap = length(contexts) > 1

    with {:ok, field} <- setup(hd(contexts), focus.field, values),
         %{} = shot <- action(target, focus.shot, values, values[:charge_ms]),
         {:ok, receiver} <- follow_up(target, focus.receiver, values) do
      field = contacts(field, focus.shot, values, target.scenario)
      unit = receiver[:unit] || :copied_hit

      %{
        metric: :projectiles,
        mechanic: unit,
        unit: unit,
        label: label(focus, contexts),
        stress: stress(failure(unit, swap)),
        condition: conditions(field, focus.shot, receiver, swap, values),
        field: field,
        shot: shot,
        shards: Evidence.shards(focus.shot.main),
        receiver: receiver,
        swap: if(swap, do: values.swap_ms),
        options: values
      }
    else
      _ -> nil
    end
  end

  defp setup(_, nil, _), do: {:ok, nil}

  defp setup(ctx, %{row: nil} = field, values) do
    rank = values.vortex_rank

    with %{} = proof <- Chains.evidence(:vortex, ctx.input.scaling, rank),
         {cost, %{life: l, mana: m}} when l == 0 and m == 0 <-
           Resources.granted_payment(ctx, proof.effect, rank, values) do
      action = %{
        key: proof.effect["id"],
        name: field.name,
        timer: field.timer,
        duration: values.placement_ms,
        cost: cost
      }

      {:ok, placed(field, action, proof, values)}
    else
      _ -> nil
    end
  end

  defp setup(ctx, field, values) do
    if action = Clock.manual(ctx, field.row, %{values | action_ms: values.placement_ms}) do
      {:ok, placed(field, action, field.proof, values)}
    end
  end

  defp placed(field, action, proof, values) do
    %{
      action: action,
      duration: field.duration,
      count: values[:field_count] || 1,
      relays: values[:relays] || 0,
      limit: proof.limit,
      copies: proof.copies,
      interval: proof.interval_ms,
      range: proof.range_m
    }
  end

  defp contacts(nil, _, _, _), do: nil

  defp contacts(field, shot, values, scenario) do
    limits = Evidence.contact_limits(shot, %{range_m: field.range, copies: field.copies}, values.distance_m, scenario)
    count = if limits.reachable, do: min(limits.cap, values.copy_contacts), else: 0
    Map.merge(field, %{contacts: count, limits: limits})
  end

  defp follow_up(_, nil, _), do: {:ok, nil}

  defp follow_up(ctx, receiver, values) do
    if action = action(ctx, receiver.row, values, values[:detonation_ms]) do
      {:ok, Map.put(receiver, :action, action)}
    end
  end

  defp action(ctx, row, values, nil), do: Clock.manual(ctx, row, values)

  defp action(ctx, row, values, ms) do
    if limits = Evidence.channel(row.main) do
      Clock.channel(ctx, row, values, ms, limits[:minimum] || 0)
    end
  end

  # Vary exactly one condition. Losing the field leaves direct
  # shots, charges and independent receivers on the other set intact.
  defp failure(_, true), do: :lost_field
  defp failure(:rod_burst, _), do: :missed_rod
  defp failure(:cloud_blast, _), do: :late_detonator
  defp failure(_, _), do: :missed_copies

  defp stress(:lost_field), do: "The vortex disappears on swap."
  defp stress(:missed_rod), do: "The beams miss the rods."
  defp stress(:late_detonator), do: "The Detonator takes another second to reach the cloud."
  defp stress(:missed_copies), do: "The copies miss."

  defp conditions(field, shot, receiver, swap, values) do
    contact =
      if field do
        relay =
          if field.relays > 0 do
            " One copy per ring can reach a different vortex instead of the target."
          else
            ""
          end

        "Each #{field.action.name} lasts up to #{number(field.duration / 1000)} s or #{field.limit} interceptions. " <>
          "Aim one outgoing arrow per shot into it. Each interception sends out #{field.copies} copies. " <>
          "Up to #{field.contacts} can reach targets within #{field.range} m." <> relay
      end

    payoff =
      case receiver do
        %{unit: :rod_burst} ->
          "Plant one rod per use. Each lasts up to #{number(receiver.duration / 1000)} s or #{receiver.limit} triggers. " <>
            "Count a burst #{receiver.delay} ms after a beam connects. Excludes the initial placement burst."

        %{unit: :cloud_blast} ->
          "Aim a fully charged Detonator at one cloud within #{number(receiver.duration / 1000)} s. No automatic detonation is assumed."

        _ ->
          nil
      end

    release =
      cond do
        shot.main["id"] == "SnipePlayer" ->
          "Perfect Timing needs an observed release. The base window is 300 ms. Freeze consumption is excluded."

        Evidence.shards(shot.main) ->
          "Each impact can spray seven shards behind the target. Further hits from the cone are unconfirmed."

        shot.main["id"] == "GasArrowPlayer" and is_nil(receiver) ->
          "A copied Gas Arrow still needs a Detonator to explode."

        true ->
          nil
      end

    [
      contact,
      if(field && field.limits.minimum > 0,
        do:
          "Copies must travel at least #{number(field.limits.minimum)} m from the field to collide with an enemy. Wall hits are excluded."
      ),
      hit_limit(field),
      payoff,
      release,
      if(values[:charge_ms] || values[:detonation_ms],
        do: "Channel costs include known attack and skill speed modifiers. Action time includes release and travel."
      ),
      if(swap, do: "The vortex must survive the weapon swap. Allow time to switch back before placing another."),
      "Keep targets in the same area. These are possible contacts and triggers."
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp hit_limit(nil), do: nil
  defp hit_limit(%{limits: %{ground: true}}), do: nil
  defp hit_limit(%{limits: %{once: true}}), do: "Each enemy can be hit once per volley, even across several fields."
  defp hit_limit(_), do: "Only one copy per ring can hit the same enemy."

  def run(spec, clock, mode) do
    result = %{
      count: 0,
      first_ms: nil,
      attacks: 0,
      placements: 0,
      interceptions: 0,
      relays: 0,
      emitted: 0,
      contacts: 0,
      via_copies: 0,
      perfect: if(Map.has_key?(spec.options, :perfect), do: 0),
      shards: if(spec.shards, do: 0),
      rod_uses: 0,
      detonators: 0,
      switches: 0
    }

    failure = if mode == :stress, do: failure(spec.unit, is_integer(spec.swap))
    state = %{rods: [], fields: [], result: result, failure: failure}

    if clock.stopped do
      {clock, result}
    else
      cycle(clock, state, spec)
    end
  end

  defp cycle(clock, state, spec) do
    with {:ok, aimed, state} <- prepare_shot(clock, state, spec),
         {:ok, fired} <- shoot(aimed, state, spec.shot),
         {shot, contacts} <- impact(fired.now, state, spec),
         {:ok, last, next} <- activate(fired, shot, spec, contacts) do
      from_copies =
        if shot.result.interceptions > state.result.interceptions, do: next.result.count - state.result.count, else: 0

      cycle(last, add(next, :via_copies, from_copies), spec)
    else
      {:stop, last, state} -> {last, state.result}
    end
  end

  # In a split loadout all socketed attacks belong to the receiving
  # bow. Pay for the swap before planting even the first rod.
  defp prepare_shot(clock, state, %{swap: nil} = spec) do
    with {:ok, ready, next} <- plant(clock, state, spec), do: place(ready, next, spec)
  end

  defp prepare_shot(clock, state, spec) do
    with {:ok, ready, next} <- place(clock, state, spec), do: plant(ready, next, spec)
  end

  defp shoot(clock, state, shot) do
    case Clock.perform(clock, shot) do
      {:stop, last} -> {:stop, last, state}
      success -> success
    end
  end

  defp plant(clock, state, %{receiver: %{unit: :rod_burst} = rod} = spec) do
    rods = Enum.filter(state.rods, &Effect.active?(&1, clock.now))
    missing = spec.options.rods - length(rods)

    if missing > 0 do
      case Clock.perform(clock, rod.action) do
        {:ok, paid} ->
          object = Effect.place(paid.now, rod.duration, rod.limit)
          next = %{state | rods: rods ++ [object]} |> add(:rod_uses, 1)
          plant(paid, next, spec)

        {:stop, last} ->
          {:stop, last, state}
      end
    else
      {:ok, clock, %{state | rods: rods}}
    end
  end

  defp plant(clock, state, _), do: {:ok, clock, state}

  defp place(clock, state, %{field: nil}), do: {:ok, clock, state}

  defp place(clock, state, %{field: field} = spec) do
    active = Enum.filter(state.fields, &Effect.active?(&1, clock.now))
    back = if state.result.placements > 0, do: spec.swap, else: nil

    if active == [] and Clock.ready_at(clock, field.action) <= clock.now + (back || 0) do
      with {:ok, ready, state} <- switch(clock, state, back) do
        case Clock.perform(ready, field.action) do
          {:ok, paid} ->
            fields = List.duplicate(Effect.place(paid.now, field.duration, field.limit), field.count)
            next = add(%{state | fields: fields}, :placements, 1)
            switch(paid, next, spec.swap)

          {:stop, last} ->
            {:stop, last, state}
        end
      end
    else
      {:ok, clock, %{state | fields: active}}
    end
  end

  defp switch(clock, state, nil), do: {:ok, clock, state}

  defp switch(clock, state, ms) do
    if clock.now + ms <= Timeline.window() do
      next = if state.failure == :lost_field, do: %{state | fields: []}, else: state
      {:ok, Clock.delay(clock, ms), add(next, :switches, 1)}
    else
      {:stop, Clock.advance(clock, Timeline.window()), state}
    end
  end

  defp impact(at, state, spec) do
    state = add(state, :attacks, 1)

    with %{} = field <- spec.field,
         {used, objects} when used > 0 <- Effect.contact(state.fields, at, 1 + field.relays, field.interval) do
      relays = used - 1
      emitted = used * field.copies
      contacts = min(emitted - relays, used * field.contacts)

      n =
        cond do
          state.failure == :missed_copies -> 0
          field[:limits][:single] -> min(1, contacts)
          true -> contacts
        end

      next =
        %{state | fields: objects}
        |> add(:interceptions, used)
        |> add(:relays, relays)
        |> add(:emitted, emitted)
        |> add(:contacts, n)

      {next, n}
    else
      _ ->
        # A shot between placements can still chain or form a cloud.
        # It never counts as a hit from a copied projectile.
        {state, if(spec.receiver, do: 1, else: 0)}
    end
  end

  defp activate(clock, state, %{unit: :rod_burst} = spec, contacts) do
    n = if state.failure == :missed_rod, do: 0, else: contacts * spec.options.chains
    delay = spec.receiver.delay
    {bursts, rods} = Effect.contact(state.rods, clock.now, n, 0, delay)
    {:ok, clock, deliver(%{state | rods: rods}, clock.now + delay, bursts)}
  end

  defp activate(clock, state, %{unit: :cloud_blast, receiver: receiver}, contacts) do
    cloud = Effect.place(clock.now, receiver.duration, 1)

    case Clock.perform(clock, receiver.action) do
      {:ok, paid} ->
        state = add(state, :detonators, 1)
        delay = if state.failure == :late_detonator, do: 1000, else: 0

        case Effect.trigger(cloud, paid.now, 0, delay) do
          {:ok, at, _} when contacts > 0 -> {:ok, Clock.advance(paid, at), deliver(state, at, 1)}
          _ -> {:ok, Clock.delay(paid, delay), state}
        end

      {:stop, last} ->
        {:stop, last, state}
    end
  end

  defp activate(clock, state, spec, contacts) do
    state =
      cond do
        spec.shards -> add(state, :shards, contacts * spec.shards)
        spec.options[:perfect] == 1 and contacts > 0 -> add(state, :perfect, contacts)
        true -> state
      end

    {:ok, clock, deliver(state, clock.now, contacts)}
  end

  defp deliver(state, at, n) do
    if at <= Timeline.window() and n > 0 do
      state |> add(:count, n) |> update_in([:result, :first_ms], &(&1 || at))
    else
      state
    end
  end

  defp add(state, key, n), do: update_in(state, [:result, key], &(&1 + n))
end
