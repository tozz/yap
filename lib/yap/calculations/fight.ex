defmodule Yap.Calculations.Fight do
  @moduledoc """
  Replay the proposed interaction in the selected encounter. A matched
  provider proves only that the effect exists. Time, resource payments
  and a second run with a harder condition establish what it can deliver.
  Do not combine different payoffs into a damage score.
  """
  alias Yap.Calculations.Combat.{Speed, Thunder, Timeline}
  alias Yap.Calculations.Fight.{Attack, Clock, Curse, Eclipse, Ground, Rotation, Sequence, Sustain}
  alias Yap.Calculations.Interactions.{Context, Resources}
  alias Yap.Calculations.Report
  import Context, only: [field: 4]

  def focus(_, %{sets: _} = focus), do: focus

  def focus(ctx, %{pair: pair} = focus) do
    with {^pair, {:ok, _}} <- List.keyfind(ctx.pairs, pair, 0) do
      if Sequence.timed?(pair) do
        focus
      else
        order = Yap.Calculations.Mechanics.Pairings.steps(pair)
        Map.merge(focus, %{effect: :rotation, order: order, extra: focus.extra -- order})
      end
    else
      _ -> nil
    end
  end

  # A manually picked skill sequence can reach the same verified
  # interaction as a discovery. Never inspect a class or guide name.
  def focus(ctx, %{effect: :lead, skills: [primary | _]} = focus) do
    # A companion can lead a guide without being a repeatable action.
    # Time an explicit player attack when there is no ordered sequence.
    focus =
      if focus[:order] in [nil, []] and "Companion" in (ctx.gems[primary]["tags"] || []) do
        attacks = Yap.Calculations.Combat.Attack.options(ctx, nil)

        case Enum.find(focus.skills, &List.keymember?(attacks, &1, 1)) do
          nil -> focus
          key -> %{focus | skills: [key | List.delete(focus.skills, key)]}
        end
      else
        focus
      end

    [first | _] = focus.skills
    lead = Enum.find(Context.ordered_skills(ctx), &(&1.key == first))

    effect =
      cond do
        is_nil(lead) ->
          nil

        ctx.ground && ctx.ground.attack.key == first ->
          Yap.Calculations.Interactions.Ground.event(ctx.ground)

        lead.main["id"] == "WhirlingBladesPlayer" && ctx.skills["EclipsePlayer"] ->
          :extra_knives

        Context.linked(lead, "SupportImpendingDoomTwoPlayer") ->
          :self_cast_curse

        Context.source(ctx, "SquireCompanionPlayer") && Context.source(ctx, "HolyflameLinkPlayer") ->
          :linked_fire

        Context.source(ctx, "QueensProcessionReservationPlayer") && Context.source(ctx, "ShadowIllusionPlayer") ->
          :illusion

        first == "SkillGemTameBeast" ->
          nil

        Thunder.sequence?(focus[:order]) and
            Yap.Calculations.Combat.Attack.select(ctx, first).mechanic == :thunder ->
          :attack

        match?([_, _ | _], focus[:order]) ->
          :rotation

        "Attack" in (lead.main["active_skill"]["types"] || []) ->
          :attack

        lead.main["active_skill"]["is_manually_casted"] == true ->
          :rotation

        true ->
          nil
      end

    case effect do
      nil ->
        nil

      :rotation ->
        order = if focus[:order] in [nil, []], do: [first], else: focus.order
        Map.merge(focus, %{effect: :rotation, order: order})

      effect ->
        %{focus | effect: effect}
    end
  end

  def focus(_, focus), do: focus

  def fields(_, %{effect: :unavailable}), do: []

  def fields(contexts, focus) do
    ctx = hd(contexts)
    attack = focus.effect == :attack

    staff =
      attack and hd(focus.skills) == "SkillGemFallingThunder" and
        Yap.Calculations.Combat.Attack.select(ctx, "SkillGemFallingThunder").mechanic in [:thunder, :slam]

    timed =
      attack and not staff and Map.has_key?(Yap.Calculations.Mechanics.Checks.encounter_skills(), hd(focus.skills))

    duration =
      cond do
        timed and not Speed.known?(ctx) ->
          field(:action_ms, "Measured ms per attack after speed modifiers", nil, 100..5000)

        timed ->
          field(:action_ms, "Milliseconds per attack after speed modifiers", Speed.default_interval(ctx), 100..5000)

        not staff ->
          field(:action_ms, "Milliseconds per action, excluding channels", 500, 100..5000)

        opening(ctx, focus) ->
          field(:action_ms, "Opening curse cast time (ms)", 500, 100..5000)

        true ->
          nil
      end

    spirit = Enum.max_by(contexts, & &1.cost.base).cost.base
    mana = Enum.any?(contexts, &(not Context.has?(&1, :no_mana)))
    reserved = Enum.any?(contexts, &(&1.cost.life != []))

    regen =
      Enum.all?(contexts, fn side ->
        not Enum.any?([:no_life_regen, :leech_only, :fixed_life], &Context.has?(side, &1))
      end)

    [
      life_field(contexts),
      if(mana, do: field(:mana, "Player maximum Mana", 1000, 1..999_999)),
      if(spirit > 0, do: spirit_field(contexts, focus)),
      if(reserved, do: field(:reserved, "Life reserved by skills", 0, 0..999_999)),
      if(mana, do: field(:recovery, "Mana recovered per second before Mind Over Matter", 20, 0..99_999)),
      if(regen, do: field(:life_recovery, "Life regenerated per second", 0, 0..99_999)),
      duration,
      if(timed && opening(ctx, focus), do: field(:cast_ms, "Opening curse cast time (ms)", 500, 100..5000)),
      if staff do
        field(:weapon_ms, "Base weapon interval before attack speed (ms)", Thunder.interval(ctx), 100..5000)
      end,
      if staff and Thunder.sequence?(focus[:order]) do
        field(:shock_ms, "Shock after the final strike (ms, 0 if it fails)", 8000, 0..30_000)
      end,
      if(length(contexts) > 1, do: field(:swap_ms, "Milliseconds per weapon swap", 500, 0..5000)),
      if(focus.effect in [:fire_infusion, :cold_infusion, :lightning_infusion],
        do: field(:pickup_ms, "Milliseconds to collect an Infusion", 500, 0..5000)
      ),
      if(focus.effect == :self_cast_curse,
        do: field(:removal_ms, "Milliseconds from curse activation to removal", 1000, 0..30_000)
      )
    ]
    |> Enum.reject(&is_nil/1)
  end

  # The planning allowance is a fallback for an incomplete character.
  # A measured sceptre can already supply more than that. Take the
  # smaller contribution on swaps and keep manual input authoritative.
  defp spirit_field(contexts, focus) do
    available =
      for ctx <- contexts do
        if Context.has?(ctx, :no_spirit) do
          0
        else
          max(focus.spirit, Report.known_spirit(ctx.totals))
        end
      end

    field(:spirit, "Available Spirit", min(Enum.min(available), 9999), 0..9999)
  end

  defp life_field([ctx]), do: Resources.life_field(ctx)

  defp life_field(contexts) do
    smallest = Enum.min_by(contexts, &Resources.life(&1, %{}))

    if not Context.has?(smallest, :fixed_life) do
      field(:life, "Lower maximum Life across sets", Resources.life(smallest, %{}), 1..999_999)
    end
  end

  def evaluate(contexts, focus, values, results) do
    ctx = hd(contexts)
    # A sequence using the weapon's interval has no generic action input
    # unless an explicit opening cast precedes it.
    values =
      case values do
        %{action_ms: nil} -> Map.merge(values, %{action_ms: Speed.default_interval(ctx), assumed_speed: true})
        _ -> Map.put_new(values, :action_ms, values[:weapon_ms])
      end

    facts = for r <- results, r.facts[:status] != :unavailable, into: %{}, do: {r.key, r.facts}

    with %{} = spec <- prepare(contexts, focus, values, facts),
         {:ok, setup} <- setup(ctx, focus, values, facts) do
      start = Clock.new(contexts, values)
      start = if setup, do: elem(Clock.perform(start, setup), 1), else: start

      %{
        key: {focus.effect, focus.skills, spec.metric, spec[:mechanic], ctx.scenario, length(contexts)},
        metric: spec.metric,
        mechanic: spec[:mechanic],
        defences: Map.take(ctx.report.ratings, [:life, :armour, :evasion, :shield]),
        label: spec.label,
        scenario: ctx.scenario,
        stress: spec.stress,
        condition: spec.condition,
        setup: setup && setup.name,
        assumptions:
          Map.take(values, [
            :action_ms,
            :assumed_speed,
            :cast_ms,
            :mana,
            :recovery,
            :life_recovery,
            :spirit,
            :swap_ms,
            :reserved,
            :pickup_ms,
            :weapon_ms,
            :shock_ms
          ])
          |> Map.merge(Map.take(spec[:options] || %{}, [:placement])),
        pools: Map.take(start.pool, [:max_life, :max_mana, :life_rate, :mana_rate]),
        spirit: Enum.max_by(contexts, & &1.cost.base).cost.base,
        uncertain: Enum.any?(contexts, &(&1.cost.unknown != [] or &1.cost.life != [])),
        normal: replay(spec, start, :normal),
        conservative: replay(spec, start, :stress)
      }
    else
      _ -> nil
    end
  end

  # Only an explicitly composed opening curse precedes the core actions.
  # An unrelated socket in the guide is not evidence that it is cast here.
  defp opening(ctx, focus) do
    extras = for row <- Context.ordered_skills(ctx), row.key in focus.extra, do: row
    Enum.find(extras, &("AppliesCurse" in (&1.main["active_skill"]["types"] || [])))
  end

  defp setup(ctx, focus, values, facts) do
    case opening(ctx, focus) do
      nil ->
        {:ok, nil}

      row ->
        values = %{values | action_ms: values[:cast_ms] || values.action_ms}

        case facts[row.key] do
          %{burst: %{cost: cost}} ->
            {:ok, Clock.action(ctx, row, values.action_ms, cost)}

          _ ->
            case Clock.manual(ctx, row, values) do
              nil -> :unknown
              action -> {:ok, action}
            end
        end
    end
  end

  defp prepare([ctx], %{effect: :attack, skills: [lead | _]} = focus, values, _) do
    Attack.prepare(ctx, lead, values, focus)
  end

  defp prepare([ctx], %{effect: :rotation, order: order}, values, _) do
    Rotation.prepare(ctx, order, values)
  end

  defp prepare([ctx], %{effect: effect}, values, facts) when effect in [:ground_eruption, :conditional_eruption] do
    Ground.prepare(ctx, values, facts[effect])
  end

  defp prepare([ctx], %{effect: :extra_knives}, values, facts) do
    Eclipse.prepare(ctx, values, facts)
  end

  defp prepare([ctx], %{effect: :self_cast_curse, skills: [key | _]}, values, facts) do
    Curse.prepare(ctx, key, values, facts[key])
  end

  defp prepare([_], %{effect: :illusion}, values, facts), do: Sustain.swarm(values, facts)

  defp prepare([ctx], %{effect: :linked_fire, skills: skills}, values, facts) do
    Sustain.link(ctx, List.first(skills), values, facts)
  end

  defp prepare(contexts, %{pair: _} = focus, values, _), do: Sequence.prepare(contexts, focus, values)
  defp prepare(_, _, _, _), do: nil

  defp replay(spec, initial, mode) do
    {clock, outcome} =
      if initial.stopped do
        {initial, blocked(spec.metric)}
      else
        case spec.metric do
          :eruption -> Ground.run(spec, initial, mode)
          :eclipse -> Eclipse.run(spec, initial, mode)
          :removal -> Curse.run(spec, initial, mode)
          :attack -> Attack.run(spec, initial, mode)
          :rotation -> Rotation.run(spec, initial, mode)
          :follow_up -> Sequence.run(spec, initial, mode)
          metric when metric in [:linked, :self_hits] -> Sustain.run(spec, initial, mode)
        end
      end

    clock
    |> Map.take([:opening, :actions, :spent, :waits, :cooldown_wait, :stopped])
    |> Map.merge(%{first_ms: nil, count: 0, uptime_ms: 0, casts: 0})
    |> Map.merge(Map.take(spec, [:unit]))
    |> Map.merge(outcome)
  end

  defp blocked(:linked), do: %{per_hit: 0, attacks: 0}
  defp blocked(:removal), do: %{toads: 0}
  defp blocked(:eclipse), do: %{ambushes: 0}
  defp blocked(:self_hits), do: %{physical: {0, 0}}
  defp blocked(:attack), do: %{attacks: 0}
  defp blocked(_), do: %{}

  # Only compare the same effect with the same actors under the same
  # assumptions. A missing measurement must not sort as a zero.
  def quality(%{fight: %{metric: :rotation}}), do: nil

  def quality(%{fight: %{uncertain: false, other: %{uncertain: false} = other} = fight}) do
    runs = runs(fight)

    if fight.metric != :attack or Enum.all?(runs, &is_number(&1[:damage])) do
      scores = Enum.map(runs, &performance/1)
      # A version that still works in the harder case wins before
      # comparing counts. The requested encounter stays primary.
      {{fight.key, other.key, basis(fight)}, Enum.map(scores, &elem(&1, 0)), scores}
    end
  end

  def quality(_), do: nil

  defp basis(%{mechanic: type} = fight) when type in [:thunder, :slam] do
    {fight.normal[:basis], Map.take(fight.assumptions, [:mana, :recovery, :weapon_ms, :shock_ms])}
  end

  defp basis(fight), do: fight.normal[:basis]

  defp runs(fight), do: [fight.normal, fight.conservative, fight.other.normal, fight.other.conservative]

  def preserves?(before, candidate) do
    case {quality(before), quality(candidate)} do
      {nil, _} ->
        true

      {{key, _, prior}, {key, _, next}} ->
        Enum.all?(Enum.zip(prior, next), fn {a, b} -> b >= a end) and
          preserves_contributions?(before.fight, candidate.fight)

      _ ->
        false
    end
  end

  # Tuple ordering is useful for ranking alternatives, but a refinement
  # cannot trade away player attacks for more link time, or Witchtoad
  # spawns for an extra Doom Blast.
  defp preserves_contributions?(%{metric: metric} = before, candidate) when metric in [:linked, :removal] do
    keys = if metric == :linked, do: [:per_hit, :attacks], else: [:toads]

    Enum.all?(Enum.zip(runs(before), runs(candidate)), fn {a, b} ->
      Enum.all?(keys, fn key -> Map.get(b, key, 0) >= Map.get(a, key, 0) end)
    end)
  end

  defp preserves_contributions?(%{metric: :attack} = before, candidate) do
    Enum.all?(Enum.zip(runs(before), runs(candidate)), fn {a, b} ->
      life = is_nil(a[:minimum_life]) or (is_number(b[:minimum_life]) and b.minimum_life >= a.minimum_life)
      life and (a[:unit] != :charged or b.count >= a.count)
    end)
  end

  defp preserves_contributions?(_, _), do: true

  defp performance(run) do
    # A hit during setup does not prove that the burst or copy fired.
    # Likewise, never reward a link for having no recovery waits if
    # the proposed player attack became unaffordable.
    delivered = run.count > 0 and (is_nil(run[:damage]) or run.damage > 0)

    {delivered, run[:damage] || run.count, run.count, run.uptime_ms, run[:per_hit] || 0, run[:toads] || 0,
     run[:attacks] || 0, -(run.first_ms || Timeline.window()), -run.waits}
  end
end
