defmodule Yap.Calculations.Fight do
  @moduledoc """
  Replay the proposed interaction in the selected encounter. A matched
  provider proves only that the effect exists. Time, resource payments
  and a second run with a harder condition establish what it can deliver.
  Do not combine different payoffs into a damage score.
  """
  alias Yap.Calculations.Combat.{Allies, Reservations, Roster, Sources, Speed, Thunder, Timeline, VirulentBurst}

  alias Yap.Calculations.Fight.{
    Attack,
    Clock,
    Curse,
    Delivery,
    Eclipse,
    Glory,
    Ground,
    Projection,
    Projectiles,
    Rotation,
    Sequence,
    Sustain
  }

  alias Yap.Calculations.Interactions.{Context, Resources}
  alias Yap.Calculations.Mechanics.Pairings
  alias Yap.Calculations.Report
  import Context, only: [field: 4]

  # A saved build is evaluated from its currently equipped set. A guide
  # target cannot supply a missing item. Keep the author's row order and
  # give a verified curse-removal socket its own trigger controls.
  def focus(ctx, :equipped) do
    rows = Context.ordered_skills(ctx)
    roster = Roster.active(ctx)
    curse = Enum.find(rows, &Context.linked(&1, "SupportImpendingDoomTwoPlayer"))
    attack = List.first(Yap.Calculations.Combat.Attack.options(ctx, nil))

    lead =
      cond do
        curse -> curse.key
        attack && (roster != [] or elem(attack, 1) == "SkillGemViperStrike") -> elem(attack, 1)
        roster != [] -> Enum.find_value(roster, &(&1.row && &1.row.key))
        true -> nil
      end

    defaults = %{skills: List.wrap(lead), extra: [], spirit: Roster.allowance(ctx.level)}

    cond do
      lead ->
        focus(ctx, Map.put(defaults, :effect, :lead))

      Enum.any?(roster, &(&1.id == :squire)) && Context.source(ctx, "HolyflameLinkPlayer") ->
        Map.put(defaults, :effect, :linked_fire)

      roster != [] ->
        Map.put(defaults, :effect, :companions)

      true ->
        nil
    end
  end

  def focus(_, %{sets: _} = focus), do: focus

  def focus(ctx, %{pair: pair} = focus) do
    with {^pair, {:ok, _}} <- List.keyfind(ctx.pairs, pair, 0) do
      if Sequence.timed?(pair) do
        focus
      else
        order = Pairings.steps(pair)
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
      if focus[:order] in [nil, []] and "Minion" in (ctx.gems[primary]["tags"] || []) do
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

        focus[:order] in [nil, []] and Enum.any?(Roster.active(ctx), &(&1.source == first)) ->
          :companions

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

  # Saving preserves the sockets, not the order of the casts. A field
  # can price one pair while the same shot has another valid setup.
  def follow_ups(ctx, primary) do
    for {focus, values} <- default_follow_ups(ctx, primary),
        spec = Sequence.prepare([ctx], focus, values),
        do: {follow_up_label(focus.effect, spec.label), focus}
  end

  def completes_follow_up?(ctx) do
    Enum.any?(default_follow_ups(ctx, nil), fn {focus, values} ->
      match?(
        %{normal: %{count: n}} when is_integer(n) and n > 0,
        evaluate([ctx], focus, values, [], ctx.input.weapon_set)
      )
    end)
  end

  defp default_follow_ups(%{scenario: :opening}, _), do: []

  defp default_follow_ups(ctx, primary) do
    defaults = %{extra: [], spirit: Roster.allowance(ctx.level)}

    for {pair, {:ok, _}} <- ctx.pairs,
        pair != primary[:pair],
        Sequence.timed?(pair) do
      focus = Map.merge(defaults, %{effect: pair.event, pair: pair, skills: Pairings.steps(pair)})
      {focus, Map.new(fields([ctx], focus), &{&1.key, &1.default})}
    end
  end

  defp follow_up_label(:gas_cloud, name), do: "Gas cloud · " <> name
  defp follow_up_label(:grenade, name), do: "Live grenade · " <> name
  defp follow_up_label(_, name), do: name

  def fields(_, %{effect: :unavailable}), do: []

  def fields(contexts, focus) do
    ctx = hd(contexts)
    attack = focus.effect == :attack

    staff =
      attack and hd(focus.skills) == "SkillGemFallingThunder" and
        Yap.Calculations.Combat.Attack.select(ctx, "SkillGemFallingThunder").mechanic in [:thunder, :slam]

    timed =
      attack and not staff and
        (hd(focus.skills) == "SkillGemArmourBreaker" or
           Map.has_key?(Yap.Calculations.Mechanics.Checks.encounter_skills(), hd(focus.skills)))

    duration =
      cond do
        focus.effect == :companions ->
          if opening(ctx, focus), do: field(:action_ms, "Opening curse cast time (ms)", 500, 100..5000)

        timed and not Speed.known?(ctx) ->
          field(:action_ms, "Measured ms per attack after speed modifiers", nil, 100..5000)

        timed ->
          field(
            :action_ms,
            "Milliseconds per attack after speed modifiers",
            Projection.interval(ctx, hd(focus.skills)),
            100..5000
          )

        not staff ->
          field(:action_ms, "Milliseconds per action, excluding channels", 500, 100..5000)

        opening(ctx, focus) ->
          field(:action_ms, "Opening curse cast time (ms)", 500, 100..5000)

        true ->
          nil
      end

    spirit = Enum.any?(contexts, &Context.reserves_spirit?/1)
    mana = Enum.any?(contexts, &(not Context.has?(&1, :no_mana)))
    reserved = Enum.any?(contexts, &(&1.cost.life != []))

    regen =
      Enum.all?(contexts, fn side ->
        not Enum.any?([:no_life_regen, :leech_only, :fixed_life], &Context.has?(side, &1))
      end)

    [
      life_field(contexts),
      if(mana, do: field(:mana, "Player maximum Mana", 1000, 1..999_999)),
      if(spirit, do: spirit_field(contexts, focus)),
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
      ),
      if(focus.effect == :self_cast_curse and not Context.has?(ctx, :only_fire),
        do: field(:blast_hit, "Observed damage per Doom Blast on this target (0 if unknown)", 0, 0..99_999_999)
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> Kernel.++(ally_fields(contexts, focus))
    |> Kernel.++(burst_fields(ctx, focus))
    |> Kernel.++(Projectiles.fields(focus))
    |> Kernel.++(Sequence.fields(contexts, focus))
    |> Kernel.++(Glory.fields(ctx, focus))
    |> Enum.uniq_by(& &1.key)
  end

  defp burst_fields(ctx, %{effect: :attack, skills: ["SkillGemViperStrike" = key | _]}) do
    VirulentBurst.fields(Yap.Calculations.Combat.Attack.select(ctx, key))
  end

  defp burst_fields(_, _), do: []

  defp ally_fields([ctx], focus) do
    roster = Roster.active(ctx)

    if roster != [] or focus.effect == :attack do
      [
        field(:target_armour, "Enemy armour", 0, 0..1_000_000),
        field(:target_elemental, "Enemy elemental resistance (%)", 0, -200..90),
        field(:target_chaos, "Enemy chaos resistance (%)", 0, -200..90)
      ] ++ Roster.fields(ctx, roster, focus.spirit)
    else
      []
    end
  end

  # A summon on a swap needs evidence for persistence and time on each
  # set. A single-set observation must never be copied over the handoff.
  defp ally_fields(_, _), do: []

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

  def evaluate(contexts, focus, values, results, active_set) do
    placements =
      for %{key: :ballistas, facts: %{name: name, reserved: amount}} when amount > 0 <- results,
          into: %{},
          do: {name, amount}

    contexts =
      for ctx <- contexts do
        if ctx.input.weapon_set == active_set and map_size(placements) > 0 do
          Map.put(ctx, :placed_totems, placements)
        else
          ctx
        end
      end

    ctx = hd(contexts)
    # A sequence using the weapon's interval has no generic action input
    # unless an explicit opening cast precedes it.
    values =
      case values do
        %{action_ms: nil} ->
          Map.merge(values, %{action_ms: Projection.interval(ctx, List.first(focus.skills)), assumed_speed: true})

        _ ->
          Map.put_new(values, :action_ms, values[:weapon_ms])
      end

    facts = for r <- results, r.facts[:status] != :unavailable, into: %{}, do: {r.key, r.facts}

    with %{} = spec <- prepare(contexts, focus, values, facts),
         {:ok, setup} <- setup(ctx, focus, values, facts) do
      allies =
        if length(contexts) == 1 do
          actor_ctx = Map.put(ctx, :project_weapon, focus[:project_weapon] == true)
          Allies.prepare(actor_ctx, Roster.active(ctx), values)
        end

      {funded, budget, uncertain} = reservations(contexts, allies, values, active_set)
      start = Clock.new(funded, values)

      allies =
        if allies && start.stopped && !allies.budget.blocked do
          %{allies | budget: %{allies.budget | issue: start.stopped, blocked: true}}
        else
          allies
        end

      budget = if allies, do: allies.budget, else: budget
      start = if setup && !start.stopped, do: elem(Clock.perform(start, setup), 1), else: start

      %{
        key: {focus.effect, focus.skills, spec.metric, spec[:mechanic], ctx.scenario, length(contexts)},
        metric: spec.metric,
        mechanic: spec[:mechanic],
        defences: Map.take(ctx.report.ratings, [:life, :armour, :evasion, :shield]),
        label: spec.label,
        scenario: ctx.scenario,
        stress: spec.stress,
        condition: spec.condition,
        conditions: Delivery.conditions(values),
        projection: Map.get(ctx, :projection),
        unpriced_attack: focus[:unpriced_attack],
        linked_attack: if(spec.metric == :linked and not is_nil(spec.action), do: spec.action.key),
        setup: setup && setup.name,
        setup_key: setup && setup.key,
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
            :vortex_rank,
            :field_count,
            :relays,
            :placement_ms,
            :copy_contacts,
            :distance_m,
            :charge_ms,
            :perfect,
            :detonation_ms,
            :rods,
            :chains,
            :pack_contacts,
            :boss_contact,
            :parried,
            :attack_kills,
            :shock_every,
            :stun_every,
            :shock_ms
          ])
          |> Map.merge(Map.take(spec[:options] || %{}, [:placement])),
        pools: Map.take(start.pool, [:max_life, :max_mana, :life_rate, :mana_rate]),
        spirit: Enum.max_by(funded, & &1.cost.base).cost.base,
        reservation: budget,
        uncertain: uncertain or not is_nil(budget && budget.issue),
        normal: replay(spec, start, :normal, allies),
        conservative: replay(spec, start, :stress, allies)
      }
    else
      _ -> nil
    end
  end

  # Price each set independently. The clock needs the higher cost,
  # while socket prices in the preview belong to the selected set.
  # A swap has no observed headcount, so use the minimum per summon.
  defp reservations(contexts, allies, values, active_set) do
    {funded, {selected, uncertain}} =
      Enum.map_reduce(contexts, {nil, false}, fn ctx, {selected, uncertain} ->
        budget =
          cond do
            allies -> allies.budget
            Context.reserves_spirit?(ctx) -> Reservations.assess(ctx, values, [])
            true -> nil
          end

        selected = if ctx.input.weapon_set == active_set, do: budget, else: selected
        issue = if budget, do: not is_nil(budget.issue), else: ctx.cost.life != []
        funded = if budget, do: put_in(ctx.cost.base, budget.spent), else: ctx
        {funded, {selected, uncertain or issue}}
      end)

    {funded, selected, uncertain}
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

  defp prepare([ctx], %{effect: :companions}, _, _) do
    if Roster.active(ctx) != [] do
      %{
        metric: :companions,
        label: "Ally attacks",
        stress: "Half as much time in contact.",
        condition:
          "Each member starts attacking at the beginning of the fight. Include only time in range. Assume the Rhoa is dismounted."
      }
    end
  end

  defp prepare([ctx], %{effect: :attack, skills: [lead | _]} = focus, values, _) do
    Attack.prepare(ctx, lead, values, focus)
  end

  defp prepare([ctx], %{effect: :rotation, order: order}, values, _) do
    Rotation.prepare(ctx, order, values)
  end

  defp prepare(contexts, %{effect: :projectiles} = focus, values, _) do
    Projectiles.prepare(contexts, focus, values)
  end

  defp prepare([ctx], %{effect: :glory} = focus, values, _) do
    Glory.prepare(ctx, focus, values)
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

  defp replay(spec, initial, mode, allies) do
    {clock, outcome} =
      case spec.metric do
        # These replays also report which conditional effects could
        # not start when an earlier payment blocked the opener.
        :projectiles -> Projectiles.run(spec, initial, mode)
        :glory -> Glory.run(spec, initial, mode)
        metric when not is_nil(initial.stopped) -> {initial, blocked(metric)}
        :companions -> {initial, %{}}
        :eruption -> Ground.run(spec, initial, mode)
        :eclipse -> Eclipse.run(spec, initial, mode)
        :removal -> Curse.run(spec, initial, mode)
        :attack -> Attack.run(spec, initial, mode)
        :rotation -> Rotation.run(spec, initial, mode)
        :follow_up -> Sequence.run(spec, initial, mode)
        :linked when is_map(allies) and allies.budget.blocked -> Sustain.run(spec, initial, :stress)
        metric when metric in [:linked, :self_hits] -> Sustain.run(spec, initial, mode)
      end

    {breaks, outcome} = Map.pop(outcome, :breaks, [])

    formation =
      case {spec.metric, mode} do
        {:companions, :stress} ->
          actors = Enum.map(allies.actors, &%{&1 | seconds: &1.seconds / 2})
          Allies.run(%{allies | actors: actors}, nil)

        {:linked, :normal} when outcome.uptime_ms > 0 ->
          {min, max} = spec.base

          link = %{
            start: outcome.first_ms,
            finish: outcome.first_ms + outcome.uptime_ms,
            fire: (min + max) / 2 + outcome.per_hit
          }

          Allies.run(allies, link)

        _ ->
          Allies.run(allies, nil, breaks)
      end

    {sources, outcome} = Map.pop(outcome, :sources, [])

    outcome =
      if spec.metric == :companions do
        Map.put(outcome, :count, Enum.sum_by(formation.actors, & &1.hits))
      else
        outcome
      end

    clock
    |> Map.take([:opening, :actions, :spent, :waits, :cooldown_wait, :stopped, :minimum_life])
    |> Map.merge(%{first_ms: nil, count: 0, uptime_ms: 0, casts: 0})
    |> Map.merge(Map.take(spec, [:unit]))
    |> Map.merge(outcome)
    |> Map.put(:breakdown, Sources.breakdown(sources, formation))
  end

  defp blocked(:linked), do: %{per_hit: 0, attacks: 0}
  defp blocked(:removal), do: %{toads: 0}
  defp blocked(:eclipse), do: %{ambushes: 0}
  defp blocked(:self_hits), do: %{physical: {0, 0}}
  defp blocked(:attack), do: %{attacks: 0}
  defp blocked(_), do: %{}

  # Only compare the same effect with the same actors under the same
  # assumptions. A missing measurement must not sort as a zero.
  def quality(%{fight: %{uncertain: false, other: %{uncertain: false}} = fight}) do
    if Delivery.comparable?(fight) do
      scores = Enum.map(Delivery.runs(fight), &performance(&1, fight.metric))
      # A version that still works in the harder case wins before
      # comparing counts. The requested encounter stays primary.
      {Delivery.basis(fight), Enum.map(scores, &elem(&1, 0)), scores}
    end
  end

  def quality(_), do: nil

  # Even without a timed replay, a passive change can lower measured
  # defences. Apply the same floor to both sides of a weapon swap.
  def preserves?(before, candidate) do
    keeps_defences?(before, candidate) and keeps_payments?(before[:fight], candidate[:fight]) and
      keeps_performance?(before, candidate)
  end

  defp keeps_defences?(%{fight: %{defences: a}}, %{fight: %{defences: b}}) do
    Enum.all?(a, fn {key, amount} -> is_number(b[key]) and b[key] >= amount end)
  end

  defp keeps_defences?(%{fight: %{defences: _}}, _), do: false
  defp keeps_defences?(_, _), do: true

  # Even an unpriced rotation can have a verified Life cost. Protect
  # the lowest balance and completed payments in each available replay.
  defp keeps_payments?(nil, _), do: true

  defp keeps_payments?(%{metric: kind, mechanic: mechanic}, %{mechanic: other})
       when kind in [:projectiles, :glory] and mechanic != other, do: false

  defp keeps_payments?(%{metric: metric} = before, %{} = candidate) do
    keeps_delivery?(metric, before.normal, candidate.normal) and
      keeps_delivery?(metric, before.conservative, candidate.conservative) and
      keeps_payments?(before[:other], candidate[:other])
  end

  defp keeps_payments?(_, _), do: false

  defp keeps_delivery?(metric, before, candidate) do
    life = before[:minimum_life]

    (is_nil(life) or (is_number(candidate[:minimum_life]) and candidate.minimum_life >= life)) and
      (is_nil(candidate[:stopped]) or not is_nil(before[:stopped])) and
      preserves_contributions?(metric, before, candidate)
  end

  defp keeps_performance?(before, candidate) do
    case {quality(before), quality(candidate)} do
      {nil, _} ->
        true

      {{key, _, prior}, {key, _, next}} ->
        Enum.all?(Enum.zip(prior, next), fn {a, b} -> b >= a end)

      _ ->
        false
    end
  end

  # Tuple ordering is useful for ranking alternatives, but a refinement
  # cannot trade away player attacks for more link time, or Witchtoad
  # spawns for an extra Doom Blast.
  defp preserves_contributions?(:linked, a, b) do
    Enum.all?([:per_hit, :attacks], fn key -> Map.get(b, key, 0) >= Map.get(a, key, 0) end)
  end

  defp preserves_contributions?(:removal, a, b), do: Map.get(b, :toads, 0) >= Map.get(a, :toads, 0)
  defp preserves_contributions?(:follow_up, a, b), do: b.count >= a.count

  defp preserves_contributions?(metric, a, b) when metric in [:projectiles, :glory] do
    a.unit == b[:unit] and
      Enum.all?(
        [:count, :via_copies, :bolts, :uptime_ms, :charge_extension_ms],
        &(Map.get(b, &1, 0) >= Map.get(a, &1, 0))
      ) and
      (b[:frenzy][:strikes] || 0) >= (a[:frenzy][:strikes] || 0)
  end

  defp preserves_contributions?(:attack, %{unit: :charged} = a, b), do: b.count >= a.count
  defp preserves_contributions?(_, _, _), do: true

  defp performance(run, metric) do
    # A hit during setup does not prove that the burst or copy fired.
    # Likewise, never reward a link for having no recovery waits if
    # the proposed player attack became unaffordable.
    delivered = run.count > 0 and (is_nil(run[:damage]) or run.damage > 0)

    # A link in the separated scenario can verify zero activations, even
    # when the Squire's own base damage has not been supplied.
    amount =
      if metric in [:attack, :companions, :linked] do
        get_in(run, [:breakdown, :total, :total]) || run[:damage] || 0
      else
        run.count
      end

    {delivered, amount, run.count, run.uptime_ms, run[:per_hit] || 0, run[:toads] || 0, run[:attacks] || 0,
     -(run.first_ms || Timeline.window()), -run.waits}
  end
end
