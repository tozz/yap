defmodule Yap.Calculations.Interactions.Glory do
  @moduledoc """
  Each skill has its own Glory. Run one placement strategy per skill,
  with the same incoming attacks, then feed spend events into Honourbound.
  Time is measured in seconds. The last event is strictly before 30 s.
  """

  alias Yap.Calculations.Interactions.Timing
  alias Yap.Calculations.SkillRole
  import Yap.Calculations.Interactions.Context

  @banners [
    {"WarBannerReservationPlayer", "WarBannerPlayer", "base_skill_buff_attack_damage_+%_final_to_apply", 25,
     "25% more Attack damage and 25% increased Attack speed"},
    {"DefianceBannerReservationPlayer", "DefianceBannerPlayer", "base_skill_buff_armour_evasion_+%_final_to_apply", 30,
     "30% more Armour and Evasion"},
    {"DreadBannerReservationPlayer", "DreadBannerPlayer",
     "base_skill_buff_additional_maximum_all_elemental_resistances_%_to_apply", 4,
     "+4% to maximum elemental resistances"}
  ]
  @chariot "MountedChargePlayer"
  @honour "HonourboundBladeEmpowermentPlayer"

  def applies?(ctx) do
    source(ctx, @chariot) || source(ctx, @honour) || Enum.any?(@banners, &skill(ctx, elem(&1, 0)))
  end

  def kills?(ctx) do
    stat(ctx, "gain_X_glory_when_an_enemy_is_killed") > 0 or
      Enum.any?(@banners, fn {id, _, _, _, _} -> kill_glory(ctx, ctx.skills[id]) > 0 end)
  end

  def fields(ctx) do
    if applies?(ctx) && ctx.scenario != :opening do
      attacks = attacks(ctx)

      [
        if(attacks != [], do: field(:hits, "Player attack hits per second", 2, 0..10)),
        if(source(ctx, @honour) && Enum.any?(attacks, & &1.strike),
          do: field(:strikes, "Player strikes per second", 2, 0..10)
        )
      ]
      |> Enum.reject(&is_nil/1)
    else
      []
    end
  end

  # A passive Herald, a skill needing Glory to start, and a Squire
  # attack cannot establish a player's first attack. For ammunition the
  # player loads the first effect and hits with the second.
  defp attacks(ctx) do
    main = ctx.items["main" <> ctx.input.weapon_set]

    for {_, %{reason: nil, main: effect, effects: effects} = row} <- Enum.sort(ctx.skills),
        SkillRole.independent_attack?(effects, main, ctx.totals),
        do: %{strike: "Strike" in effect["active_skill"]["types"], timer: Timing.recharge(ctx, row)}
  end

  def evaluate(ctx, values) do
    attacks = attacks(ctx)
    timers = Enum.map(attacks, & &1.timer)
    strikes = for %{strike: true, timer: timer} <- attacks, do: timer
    hits = Timing.attempts(Map.get(values, :hits, 1), timers)

    modifiers = %{
      hits: hits,
      limited: timers != [] and nil not in timers,
      strikes: strikes,
      boss: ctx.scenario == :boss,
      opening: ctx.scenario == :opening,
      every_two:
        stat(ctx, "skill_glory_gain_per_2_seconds") +
          if(ctx.scenario == :boss,
            do: stat(ctx, "gain_X_glory_every_2_seconds_per_rare_unique_monster_in_presence"),
            else: 0
          ),
      kills: Map.get(values, :kills, 0),
      per_second: stat(ctx, "banners_gain_X_glory_per_second"),
      generation: (100 + glory_bonus(ctx) + stat(ctx, "glory_generation_+%_for_banners")) / 100,
      capacity: if(stat(ctx, "skills_maximum_glory_is_double_required_glory") == 1, do: 2, else: 1),
      refund: stat(ctx, "on_banner_expiry_recover_%_of_required_glory")
    }

    options =
      for {id, part, key, amount, description} <- @banners,
          row = ctx.skills[id] do
        effect = Enum.find(row.effects, &(&1["id"] == part))

        cond do
          row.reason ->
            unavailable(id, row.name, row.reason)

          not reserved?(ctx, id) ->
            unavailable(id, row.name, "Requires Spirit for the reservation.")

          valid?(effect) and constant?(effect, key, amount) and
            constant?(effect, "base_skill_effect_duration", 10000) and
            constant?(effect, "active_skill_can_generate_glory_even_if_an_instance_of_this_skill_is_active", 1) and
            row.main["static"]["reservations"]["spirit"] == 30 and speed?(effect) ->
            duration = 10 * duration(ctx, row, "banner_duration_+%")

            if duration > 0 do
              banner(ctx, id, row.name, description, charge(ctx, row, modifiers, duration), modifiers)
            else
              unavailable(id, row.name, "No Banner duration remains.")
            end

          true ->
            unavailable(id, row.name, "The pinned Banner data has changed.")
        end
      end

    chariot =
      if valid?(source(ctx, @chariot)) do
        p = charge(ctx, nil, modifiers, nil)

        result(
          :chariot,
          "Liberator’s Chariot",
          ready(p),
          [
            "Separate Glory pool. Shows the first charge only. Channel time and Banner overlap are excluded.",
            actions(modifiers)
          ],
          p
        )
      end

    options = Enum.reject(options ++ [chariot], &is_nil/1)
    primary = Enum.find(options, &Map.has_key?(&1.facts, :spent))
    Enum.reject(options ++ [valour(ctx, modifiers, primary, values)], &is_nil/1)
  end

  defp valid?(effect) do
    constant?(effect, "active_skill_requires_X_glory", 100) and
      constant?(effect, "active_skill_generates_mp_%_glory_per_attack_hit", 100) and
      constant?(effect, "glory_generated_from_unique_monsters_+%_final", -50)
  end

  defp speed?(%{"id" => "WarBannerPlayer"} = effect),
    do: constant?(effect, "base_skill_buff_banner_attack_speed_+%_to_apply", 25)

  defp speed?(_), do: true

  defp banner(ctx, id, name, description, p, m) do
    where = if ctx.scenario == :opening, do: "", else: " · covers #{number(p.coverage)} of 30 s"

    recovery =
      for {key, pool} <- [{"life", "Life"}, {"mana", "Mana"}],
          n = stat(ctx, "recover_%_maximum_#{key}_when_you_place_a_banner"),
          n > 0,
          do: "#{n}% of maximum #{pool}"

    result(
      id,
      name,
      ready(p) <> where,
      [
        actions(m),
        "Place at #{p.required} Glory for #{number(p.duration)} s. Only the player and allies inside gain the base aura of #{description}.",
        if(p.cooldown,
          do:
            "#{p.cooldown.support} allows #{p.cooldown.stored} stored uses. One recovers every #{number(p.cooldown.seconds)} s."
        ),
        if(recovery != [], do: "#{length(p.spent)} placements can each restore #{Enum.join(recovery, " and ")}."),
        "Each Banner is tested separately. Aura modifiers, movement out of range and overlapping placements are excluded."
      ],
      p
    )
  end

  defp actions(%{hits: []}), do: "No usable player attack hits. Companion hits cannot supply your Glory."

  defp actions(%{limited: true} = m) do
    actions(%{m | limited: false}) <> " Counts one hit per available attack use, without cooldown resets."
  end

  defp actions(%{boss: true}), do: "The boss grants 10 Glory per eligible hit before bonuses, at most once every 0.5 s."
  defp actions(_), do: "Each hit on a different normal enemy grants 1 Glory before bonuses."

  defp ready(%{spent: [], glory: n, required: cost}), do: "#{number(n)} of #{cost} Glory"
  defp ready(%{spent: [first | _]}), do: "Ready at #{number(first)} s"

  # Limit Glory per monster by elapsed time, including irregular
  # hit times when an attack has to wait for its next charge.
  defp gains(m, kill) do
    hits =
      if m.boss do
        m.hits
        |> Enum.reduce([], fn
          t, [{last, _} | _] = acc when t + 1.0e-8 < last + 0.5 -> acc
          t, acc -> [{t, 10} | acc]
        end)
        |> Enum.reverse()
      else
        Enum.map(m.hits, &{&1, 1})
      end

    if m.opening do
      Enum.take(hits, 1)
    else
      passive =
        for t <- 1..29 do
          bonus = if rem(t, 2) == 0, do: m.every_two, else: 0
          {t / 1, m.per_second + bonus}
        end

      kills = if kill > 0, do: Enum.map(Timing.times(m.kills), &{&1, kill}), else: []

      (hits ++ passive ++ kills)
      |> Enum.reject(fn {_, gain} -> gain == 0 end)
      |> Enum.reduce(%{}, fn {t, gain}, acc -> Map.update(acc, t, gain, &(&1 + gain)) end)
      |> Enum.sort()
    end
  end

  defp charge(ctx, row, m, duration) do
    cost = glory_cost(row)
    cap = cost * m.capacity
    refund = cost * m.refund / 100
    events = gains(m, kill_glory(ctx, row))

    initial = %{
      glory: 0,
      expires: nil,
      spent: [],
      coverage: 0,
      required: cost,
      duration: duration,
      cooldown: row && Timing.recharge(ctx, row),
      charges: [],
      waiting: nil,
      decay: 15
    }

    p =
      Enum.reduce_while(events, initial, fn {time, gain}, state ->
        state =
          state
          |> advance(time, refund, cap)
          |> credit(time, gain * m.generation, cap)
          |> place(time)

        if is_nil(duration) and state.spent != [], do: {:halt, state}, else: {:cont, state}
      end)

    p = if m.opening, do: p, else: advance(p, 30, refund, cap)
    %{p | spent: Enum.reverse(p.spent)} |> Map.drop([:charges, :waiting, :decay])
  end

  # Expiry and recharge can fall between hits. Resolve those events at
  # their own times, even when the last hit has already filled the pool.
  defp advance(%{expires: t} = state, now, refund, cap) when is_number(t) and t <= now and t < 30 do
    %{state | expires: nil}
    |> decay(t)
    |> credit(t, refund, cap)
    |> place(t)
    |> advance(now, refund, cap)
  end

  defp advance(%{waiting: t} = state, now, refund, cap) when is_number(t) and t <= now and t < 30 do
    %{state | waiting: nil}
    |> decay(t)
    |> place(t)
    |> advance(now, refund, cap)
  end

  defp advance(state, now, _, _), do: decay(state, now)

  defp decay(%{decay: from} = state, t) when from < t do
    %{state | glory: max(0, state.glory - 2 * (t - from)), decay: t}
  end

  defp decay(state, _), do: state

  defp credit(state, t, gain, cap) when gain > 0,
    do: %{state | glory: min(cap, state.glory + gain), decay: t + 15}

  defp credit(state, _, _, _), do: state

  defp place(%{expires: nil, glory: n, required: need} = state, t) when n + 1.0e-8 >= need do
    charges = if state.cooldown, do: Timing.consume(state.cooldown, state.charges, t), else: []

    if charges do
      expires = if state.duration, do: t + state.duration
      coverage = if expires, do: min(30, expires) - t, else: 0

      %{
        state
        | glory: max(0, n - need),
          spent: [t | state.spent],
          expires: expires,
          coverage: state.coverage + coverage,
          charges: charges,
          waiting: nil
      }
    else
      %{state | waiting: hd(state.charges)}
    end
  end

  defp place(state, _), do: state

  defp valour(ctx, m, primary, values) do
    if skill = source(ctx, @honour) do
      wave = source(ctx, "HonourboundBladeShockwavePlayer")

      if constant?(skill, "honourbound_blade_consumes_X_valour_per_attack", 5) and
           constant?(skill, "triggered_on_reaching_max_valour", 1) and
           constant?(skill, "skill_cannot_gain_valour_while_honourbound", 1) and
           wave["static"]["cooldown"] == 250 and wave["static"]["stored_uses"] == 1 and
           stat(ctx, "gain_X_valour_every_2_seconds_while_rare_unique_monster_in_presence") == 4 and
           stat(ctx, "gain_X_valour_per_10_glory_consumed") == 4 do
        cooldown = 25 / max(1, 100 + stat(ctx, "base_cooldown_speed_+%"))
        strikes = Timing.attempts(Map.get(values, :strikes, 0), m.strikes)
        p = honourbound(primary, m.boss, strikes, cooldown)

        summary =
          if p.first do
            waves = if p.waves == 1, do: "1 wave", else: "#{p.waves} waves"
            "Ready at #{number(p.first)} s · #{waves}"
          else
            "#{p.valour} of 40 Valour · no waves"
          end

        result(
          :valour,
          "Honourbound",
          summary,
          [
            if(primary, do: "Counts 4 Valour per 10 Glory spent on #{primary.title} alone."),
            if(m.boss, do: "The nearby boss supplies 4 Valour every 2 s.", else: "No rare or unique enemies nearby."),
            "At 40 Valour, the next player strikes can each spend 5 to launch a wave, at most once every #{number(cooldown)} s.",
            "Valour cannot refill while Honourbound and counts as full for Armour and Evasion. Assumes no competing Rage or Darkness.",
            if(m.strikes == [],
              do: "No independent player Strike is available. Strikes that need setup and Squire attacks are excluded."
            )
          ],
          p
        )
      else
        unavailable(:valour, "Honourbound", "Check the Valour trigger and cost on this export.")
      end
    end
  end

  defp honourbound(primary, boss, strikes, cooldown) do
    nearby = if boss, do: for(t <- 2..28//2, do: {t / 1, 4}), else: []

    spends =
      case primary do
        nil -> []
        %{facts: p} -> for t <- p.spent, do: {t, 4 * div(p.required, 10)}
      end

    # Resolve coincident events together. An attack that only just
    # filled Valour cannot also spend it on a wave.
    gains = Enum.reduce(nearby ++ spends, %{}, fn {t, n}, acc -> Map.update(acc, t, n, &(&1 + n)) end)
    attacks = MapSet.new(strikes)
    events = MapSet.union(attacks, MapSet.new(Map.keys(gains))) |> Enum.sort()
    state = %{valour: 0, active: false, last: 0, first: nil, waves: 0, ready: 0}

    Enum.reduce(events, state, fn t, state ->
      state = expire_valour(state, t)

      cond do
        state.active and t + 1.0e-8 >= state.ready and MapSet.member?(attacks, t) ->
          n = state.valour - 5
          %{state | active: n > 0, valour: n, last: t, waves: state.waves + 1, ready: t + cooldown}

        not state.active and is_map_key(gains, t) ->
          n = min(40, state.valour + gains[t])
          first = state.first || if(n == 40, do: t)
          %{state | active: n == 40, valour: n, last: t, first: first}

        true ->
          state
      end
    end)
    |> expire_valour(30)
  end

  defp expire_valour(state, t) when t - state.last >= 20, do: %{state | active: false, valour: 0}
  defp expire_valour(state, _), do: state
end
