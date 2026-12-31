defmodule Yap.Calculations.FightTest do
  use ExUnit.Case, async: true

  alias Yap.Calculations.Fight
  alias Yap.Calculations.Fight.{Clock, Curse, Sequence, Sustain}
  alias Yap.Explore.CharacterPlan.Candidates

  defp side(life \\ 100) do
    %{
      stats: %{},
      totals: %{},
      cost: %{base: 0, life: [], unknown: []},
      report: %{ratings: %{life: life}}
    }
  end

  defp clock(mana, recovery \\ 0) do
    Clock.new([side()], %{mana: mana, recovery: recovery})
  end

  defp action(mana, duration \\ 500) do
    %{key: "Hit", name: "Hit", duration: duration, cost: %{life: 0, mana: mana}, timer: nil}
  end

  defp link(attack, opts \\ []) do
    cast = action(0, Keyword.get(opts, :cast_ms, 500))

    %{
      metric: :linked,
      used: 1,
      duration: Keyword.get(opts, :duration, 30_000),
      cost: %{mana: Keyword.get(opts, :upkeep, 1), life: 0},
      cast: %{cast | key: "HolyflameLinkPlayer", name: "Holyflame Link"},
      action: attack,
      per_hit: 40
    }
  end

  test "casting consumes a slot before delivery and cooldowns recharge serially across the other action" do
    pair = %{action(10) | timer: %{seconds: 3, stored: 2}}
    other = %{action(5) | key: "Place", name: "Place", timer: %{seconds: 12, stored: 1}}

    assert {:ok, first} = Clock.perform(clock(100), pair)
    assert {:ok, second} = Clock.perform(first, pair)
    assert {:ok, third} = Clock.perform(second, other)
    assert third.now == 1500
    assert {:ok, fourth} = Clock.perform(third, pair)
    assert fourth.now == 3500
    assert {:ok, fifth} = Clock.perform(fourth, pair)
    assert fifth.now == 6500
    assert fifth.cooldown_wait == 4000
    assert fifth.waits == 0
    assert fifth.spent == %{life: 0, mana: 45}
    assert Clock.ready_at(fifth, other) == 13_000
    assert {:stop, ^fifth} = Clock.perform(fifth, pair, 9499)
    assert {:ok, %{now: 9500}} = Clock.perform(fifth, pair, 9500)
  end

  test "the Spirit default uses the lower measured supply across a swap without adding the fallback twice" do
    focus = %{effect: :linked, spirit: 60}
    reserved = put_in(side().cost.base, 50)
    a = %{reserved | totals: %{spirit: 170}}
    b = %{reserved | totals: %{spirit: 100, spirit_percent: 20}}
    default = fn sides -> Enum.find(Fight.fields(sides, focus), &(&1.key == :spirit)).default end

    assert default.([a, b]) == 120
    assert default.([b, a]) == 120
    assert default.([reserved, a]) == 60
    assert default.([a, %{b | totals: %{no_spirit: 1}}]) == 0
    assert default.([a, %{b | totals: %{spirit: 160, lord_of_wilds: 1}}]) == 80
  end

  test "a charge that never returns still accounts for the time lost waiting" do
    long = %{action(1) | timer: %{seconds: 40, stored: 1}}
    assert {:ok, first} = Clock.perform(clock(10), long)
    assert {:stop, last} = Clock.perform(first, long)
    assert last.cooldown_wait == 29_500
    assert last.actions == 1 and last.spent.mana == 1
    {during, 30_000} = Clock.maintain(clock(10), %{life: 0, mana: 0}, 30_000, long)
    assert during.cooldown_wait == last.cooldown_wait
    assert during.actions == 1
  end

  test "upfront and continuous costs share recovery, preserving one Life" do
    start = clock(30, 20)
    assert {:ok, opened} = Clock.perform(start, action(30))
    assert opened.pool.mana == 10
    assert {:ok, next} = Clock.perform(opened, action(20))
    assert next.now == 1500
    assert next.waits == 500
    assert next.pool.mana == 10
    # More than maximum Mana in total, payable throughout the channel.
    channel = Map.put(action(40, 2000), :channel, true)
    assert {:ok, done} = Clock.perform(next, channel)
    assert done.pool.mana == 10
    assert done.spent.mana == 90
    assert done.now == 3500
    assert {:stop, failed} = Clock.perform(done, action(40))
    assert failed.stopped =~ "Mana"

    {last, 11_000} = Clock.maintain(clock(10), %{mana: 0, life: 9}, 20_000)
    assert last.now == 11_000 and last.pool.life == 1
    assert last.stopped =~ "drain"
    assert last.spent.life == 99
    assert last.minimum_life == 1
  end

  test "a linked attack records its lowest Life before recovery during the swing" do
    attack = %{action(0, 1000) | cost: %{mana: 0, life: 15}}
    start = Clock.new([side()], %{life_recovery: 10})
    {last, 2000} = Clock.maintain(start, %{mana: 0, life: 0}, 2000, attack)
    assert last.actions == 2 and last.pool.life == 90
    assert last.minimum_life == 80
  end

  test "a shared cooldown with fewer stored uses after swapping must clear the excess charges" do
    two = %{action(1) | timer: %{seconds: 3, stored: 2}}
    one = put_in(two.timer.stored, 1)
    {:ok, first} = Clock.perform(clock(10), two)
    {:ok, second} = Clock.perform(first, two)
    assert Clock.ready_at(second, one) == 6000
    assert {:ok, third} = Clock.perform(second, one)
    assert third.now == 6500
    assert Clock.ready_at(third, one) == 9000
  end

  test "a fractional channel cost must leave a whole Life even with recovery at maximum" do
    start = Clock.new([side()], %{life_recovery: 1})
    channel = Map.put(%{action(0, 1000) | cost: %{mana: 0, life: 100.5}}, :channel, true)
    assert {:stop, rejected} = Clock.perform(start, channel)
    assert rejected.stopped =~ "lethal"
    assert rejected.now == 0
    assert {:ok, paid} = Clock.perform(start, put_in(channel.cost.life, 100))
    assert paid.now == 1000 and paid.pool.life == 1
  end

  test "Holyflame Link occupies a cast before its drain and the player's next attack" do
    spec = link(action(1))

    {final, run} = Sustain.run(spec, clock(100), :normal)
    assert run.first_ms == 500
    assert run.uptime_ms == 29_500
    assert final.opening == "Holyflame Link"
    assert final.actions == 60 and final.spent.mana == 88.5
    {separated, missing} = Sustain.run(spec, clock(100), :stress)
    assert missing.uptime_ms == 0 and is_nil(missing.first_ms)
    assert separated.opening == "Hit" and separated.spent.mana == 60
  end

  test "an unaffordable player attack explains the limit without reporting a broken link" do
    spec = link(action(11))

    {final, run} = Sustain.run(spec, clock(10, 1), :normal)
    assert run.uptime_ms == 29_500 and run.attacks == 0
    assert final.actions == 1 and final.spent.mana == 29.5
    assert final.stopped =~ "Hit" and final.stopped =~ "Mana"
    refute final.stopped =~ "Holyflame Link ended"

    {apart, _} = Sustain.run(spec, clock(10, 1), :stress)
    assert apart.actions == 0 and apart.stopped == final.stopped

    # This link lasts until 29.5 s. A new 1 s swing cannot start
    # afterwards, so the earlier failed payment is still the limit.
    late = %{spec | duration: 29_000, action: action(11, 1000)}
    {ending, _} = Sustain.run(late, clock(10, 1), :normal)
    assert ending.stopped == final.stopped
  end

  test "an ally's link expiring mid-attack only charges upkeep until expiry" do
    spec = link(action(1, 600), duration: 1000, cast_ms: 600)

    {final, run} = Sustain.run(spec, clock(100), :normal)
    assert run.first_ms == 600 and run.uptime_ms == 1000
    # The second attack spans 1.2–1.8 s. The ally loses Fire at 1.6 s.
    assert run.attacks == 49
    assert final.actions == 50 and final.now == 30_000
    assert final.spent.mana == 50 and final.pool.mana == 50
    refute final.stopped

    # Enough for both attacks and exactly 1 s of upkeep. Reserving
    # upkeep for the full second swing would delay it until expiry.
    assert {:ok, start} = Clock.perform(clock(3), spec.cast)
    {limited, 1000} = Clock.maintain(start, spec.cost, spec.duration, spec.action)
    assert limited.now == 1800 and limited.actions == 3
    assert limited.spent.mana == 3 and limited.pool.mana == 0
  end

  test "a wait already in progress continues across link expiry, even if the next attack no longer fits" do
    spec = link(action(20, 1500), duration: 1000, upkeep: 2)

    start = clock(100, 10) |> Clock.advance(27_500) |> put_in([:pool, :mana], 0)
    {final, run} = Sustain.run(spec, start, :normal)
    assert run.uptime_ms == 1000 and run.attacks == 0
    # 5 Mana after casting. Recover 8 under the link and the remaining
    # 7 at full speed. The attack becomes affordable at 29.7 seconds.
    assert final.waits == 1700 and final.spent.mana == 2
    assert final.stopped =~ "Recovery takes too long for Hit"
    refute final.stopped =~ "Holyflame Link ended"

    recharging = put_in(start.cooldowns["Hit"], [29.75])
    timed = put_in(spec.action.timer, %{seconds: 3, stored: 1})
    {final, run} = Sustain.run(timed, recharging, :normal)
    assert run.attacks == 0 and final.cooldown_wait == 1750
    assert final.waits == 0 and final.spent.mana == 2
  end

  test "link depletion during a cooldown preserves the full wait and the exact upkeep" do
    spec = link(%{action(1, 1000) | timer: %{seconds: 8, stored: 1}}, upkeep: 4, cast_ms: 1000)

    {final, run} = Sustain.run(spec, clock(117), :normal)
    # Attacks at 1, 9, 17 and 25 s. Mana runs out at 29.25 s
    # while the player is still waiting for the next charge.
    assert run.attacks == 4 and run.uptime_ms == 28_250
    assert final.spent.mana == 117 and final.stopped =~ "Holyflame Link ended"
    assert final.cooldown_wait == 25_000
  end

  test "the player keeps attacking on the same clock when Holyflame Link runs out of Mana" do
    spec = link(action(5), upkeep: 10)

    {final, run} = Sustain.run(spec, clock(10, 5), :normal)
    assert run.first_ms == 500 and run.uptime_ms == 1000
    # One attack while linked. Empty at 1.5 s, the player can start
    # another attack each second from 2.5 through 29.5 s.
    assert run.attacks == 29
    assert final.actions == 30 and final.now == 30_000
    assert final.spent.mana == 155 and final.pool.mana == 2.5
    assert final.waits == 14_500
    assert final.stopped =~ "Holyflame Link"
  end

  test "running out of Mana ends Siren’s Scales while the sprint and self-hits continue" do
    values = %{sprint: 6, nearby: 6}
    swarm = %{interval_ms: 300, speed: 100, base: {79, 118}, range: {18, 57}, scales: %{drain: 60}}
    spec = Sustain.swarm(values, %{swarm: swarm, illusion: %{conditional: 20}})

    {final, run} = Sustain.run(spec, clock(10), :normal)
    assert run.count == 20 and run.uptime_ms == 6000
    assert run.physical == {3 * 18 + 17 * 79, 3 * 57 + 17 * 118}
    assert final.now == 6000 and final.spent.mana == 10
    assert final.stopped =~ "Siren’s Scales"

    {_, brief} = Sustain.run(spec, clock(10), :stress)
    assert brief.count == 6 and brief.physical == {3 * 18 + 3 * 79, 3 * 57 + 3 * 118}
    {paid, full} = Sustain.run(spec, clock(60), :normal)
    assert full.count == 20 and full.physical == {20 * 18, 20 * 57}
    refute paid.stopped
  end

  test "swapping never restores a lost pool or combines two simultaneous reservations" do
    a = put_in(side().cost.base, 30)
    b = %{side(75) | cost: %{base: 50, life: ["Aura"], unknown: []}}
    opts = %{mana: 20, recovery: 0, spirit: 50, reserved: 35}
    start = Clock.new([a, b], opts)
    assert start == Clock.new([b, a], opts)
    refute start.stopped
    assert start.pool.life == 40
    assert Clock.new([a, b], %{opts | spirit: 49}).stopped =~ "Spirit"
    assert Clock.new([a, b], %{opts | reserved: 75}).stopped =~ "Life"

    use = %{action(15) | cost: %{mana: 15, life: 20}}
    assert {:ok, first} = Clock.perform(start, use)
    assert {:stop, blocked} = first |> Clock.delay(2000) |> Clock.perform(action(6))
    assert blocked.stopped =~ "Mana"
    assert {:stop, lethal} = Clock.perform(first, %{use | cost: %{mana: 5, life: 20}})
    assert lethal.stopped =~ "lethal"
  end

  test "concurrent attacks leave enough for the link through each animation" do
    rate = %{mana: 10, life: 0}
    {last, 2400} = Clock.maintain(clock(30), rate, 3000, action(6, 1000))
    assert last.actions == 1
    assert last.spent.mana == 30
    assert last.now == 2400
    assert last.stopped
    {recovered, 3500} = Clock.maintain(clock(10, 15), rate, 3500, action(10, 500))
    assert recovered.actions == 2
    # Recharge from 0.5 to 2 s and from 2.5 s until the drain ends
    # at 3.5 s. The last 2.5 Mana take 167 ms at full recovery.
    assert recovered.now == 3667
    assert recovered.pool.mana == 10 and recovered.spent.mana == 55
    assert recovered.waits == 1500 + 1000 + 167
    assert recovered.waits + recovered.actions * 500 == recovered.now
    refute recovered.stopped
  end

  test "a follow-up arriving exactly on expiry misses, including time spent waiting for Mana" do
    spec = %{
      action: action(10),
      payoff: action(10),
      swap: 500,
      window: 2000,
      delay: 0,
      fuse: 0,
      primer: nil
    }

    assert {_, %{count: 1, first_ms: 1500}} = Sequence.run(spec, clock(20), :normal)
    assert {late, %{count: 0}} = Sequence.run(spec, clock(20), :stress)
    assert late.stopped =~ "activation window"
    assert {slow, %{count: 0}} = Sequence.run(spec, clock(10, 5), :normal)
    assert slow.waits == 1000
    assert slow.stopped =~ "activation window"
    assert {_, %{count: 15}} = Sequence.run(spec, clock(300), :normal)
  end

  test "active zones expire separately and the last curse cannot remove outside the 30 second window" do
    spec = %{
      action: action(5, 1000),
      delay: 0,
      duration: 5000,
      casts: 2,
      removals: 1,
      offset: 1000,
      blast: 400,
      boss: true,
      zone: true,
      ground: %{toads_per_zone: 4, spawn_ms: 1000}
    }

    # Bursts start at 0, 7, 14, 21 and 28 seconds. Only the first four
    # leave room for the removal and its full trigger delay.
    {paid, run} = Curse.run(spec, clock(100), :normal)
    assert paid.actions == 9
    assert run.first_ms == 2400
    assert run.count == 4 and run.toads == 33
    assert {^paid, %{count: 0, toads: 33}} = Curse.run(spec, clock(100), :stress)
  end

  defp run(count), do: %{count: count, first_ms: if(count > 0, do: 1000), uptime_ms: 0, waits: 0}

  defp prediction(key, count, harder) do
    %{key: key, metric: :eruption, uncertain: false, normal: run(count), conservative: run(harder)}
  end

  defp entry(id, n, hard, boss, opts \\ []) do
    fight = prediction(opts[:key] || :same, n, hard) |> Map.put(:other, prediction(:boss, boss, 0))
    encounter = %{fight: %{fight | uncertain: opts[:uncertain] || false}}
    optional = opts[:optional] || false

    %{
      direction: %{id: id, mechanic: nil},
      family: :test,
      choice: %{encounter: encounter, optional: optional, goal: %{weights: opts[:weights] || %{}}},
      rank: {optional, 0, -4, 0, false, id},
      riding: false,
      items: [],
      interest: 0,
      potential: true
    }
  end

  defp order(entries), do: Enum.map(Candidates.retain(entries), & &1.direction.id)

  test "only comparable and fully measured versions compete for a position" do
    base = entry(1, 6, 0, 1)
    reliable = entry(4, 5, 2, 1)
    assert order([base, entry(2, 1, 1, 1, key: :other), entry(3, 10, 8, 8, uncertain: true), reliable]) == [4, 2, 3, 1]
    assert order([base, entry(2, 8, 0, 1)]) == [2, 1]
    assert order([base, entry(2, 9, 3, 3, optional: true)]) == [1, 2]
    refute Fight.preserves?(base.choice.encounter, entry(2, 7, 1, 0).choice.encounter)
    assert Fight.preserves?(base.choice.encounter, entry(2, 7, 1, 1).choice.encounter)

    incomplete = put_in(base.choice.encounter.fight.metric, :attack)
    refute Fight.quality(incomplete.choice.encounter)
    refute Fight.preserves?(base.choice.encounter, incomplete.choice.encounter)
    refute Fight.quality(nil)
  end

  test "the same interest score cannot trade away different goal weights" do
    a = entry(1, 3, 0, 1, weights: %{life_percent: 5})
    b = entry(2, 5, 1, 1, weights: %{armour_percent: 5})
    assert order([a, b]) == [1, 2]
  end

  test "a focused comparison retains all preview IDs when a later refinement moves ahead" do
    options =
      for id <- 1..6 do
        e = entry(id, 7 - id, 0, 1)

        Map.merge(e.choice, %{
          direction: e.direction,
          plan: %{"id" => id},
          draft: %{ascendancy_points: 8},
          budget: %{ascendancy: 8},
          branches: [%{verified: true}, %{verified: true}],
          swap: nil
        })
      end

    lookup = fn dir -> Map.put(entry(dir.id, 0, 0, 0), :interaction, :same) end
    assert Candidates.replay_order(options, lookup) == options
    improved = put_in(options, [Access.at(1), :encounter, :fight, :normal, :count], 8)
    reordered = Candidates.replay_order(improved, lookup)
    assert Enum.map(reordered, & &1.plan["id"]) == [2, 1, 3, 4, 5, 6]
    assert hd(reordered).encounter.fight.normal.count == 8
    assert Candidates.replay_order(reordered, lookup) == reordered
  end

  test "a version winning on time cannot move its family behind a different skill" do
    a = entry(1, 3, 0, 1)
    b = entry(2, 8, 1, 1, key: :other)
    c = entry(3, 5, 1, 1)
    options = fn members -> Enum.map(members, &Map.put(&1, :interaction, :same)) |> Candidates.retain() end
    assert [best, _, _] = Candidates.best(%{one: options.([a, c]), two: options.([b])}, 2)
    assert best == c.choice

    # Keep adding versions after the original representative left the
    # shortlist. A weaker fifth version cannot change the first family.
    full = options.(for id <- [1, 3, 4, 5, 6], do: entry(id, id, 0, 1))
    assert length(full) == 4
    refute Enum.any?(full, &(&1.direction.id == 1))
    more = options.(full ++ [entry(7, 1, 0, 1)])
    assert [still_first | _] = Candidates.best(%{one: more, two: options.([b])}, 2)
    assert still_first == hd(full).choice
  end

  test "unpriced rotations and ally hits still protect the character's measured defences" do
    for metric <- [:rotation, :companions] do
      base = %{life: 519, armour: 10, evasion: 7, shield: 5}
      fight = Map.merge(entry(1, 0, 0, 0).choice.encounter.fight, %{metric: metric, defences: base})
      current = %{fight: fight}
      refute Fight.quality(current)
      refute Fight.preserves?(current, nil)
      assert Fight.preserves?(current, put_in(current.fight.defences.life, 549))

      for {stat, value} <- base do
        lower = put_in(current.fight.defences[stat], value - 1)
        refute Fight.preserves?(current, lower)
      end
    end
  end

  test "an unpriced rotation cannot trade the lowest Life balance for another cast" do
    fight = entry(1, 5, 5, 5).choice.encounter.fight
    fight = Map.merge(fight, %{metric: :rotation, defences: %{life: 488}})
    current = put_in(%{fight: fight}, [:fight, :normal, :minimum_life], 31)
    refute Fight.quality(current)

    stronger = put_in(current.fight.defences.life, 519)
    extra = put_in(stronger.fight.normal.count, 6)
    assert Fight.preserves?(current, extra)
    refute Fight.preserves?(current, put_in(extra.fight.normal.minimum_life, 9))
    refute Fight.preserves?(current, put_in(extra, [:fight, :other, :conservative, :stopped], "Cannot pay"))
  end

  test "an additional payoff cannot erase a newly blocked action or lost Life" do
    start = entry(1, 4, 0, 1).choice.encounter |> put_in([:fight, :normal, :minimum_life], 300)
    gained = put_in(start.fight.normal.count, 5)
    assert Fight.preserves?(start, gained)
    refute Fight.preserves?(start, put_in(gained, [:fight, :normal, :minimum_life], 299))
    refute Fight.preserves?(start, put_in(gained, [:fight, :normal, :stopped], "Cannot pay"))
  end

  test "a measured hit alone cannot satisfy a missing burst or copy" do
    p = %{entry(1, 0, 0, 0).choice.encounter.fight | metric: :attack}

    measured = fn f ->
      %{f | metric: :attack, normal: Map.put(f.normal, :damage, 10), conservative: Map.put(f.conservative, :damage, 5)}
    end

    check = %{fight: %{measured.(p) | other: measured.(p.other)}}
    assert {_, [false, false, false, false], _} = Fight.quality(check)
  end

  test "protect the Squire's added Fire, affordable player attacks and Witchtoad spawns when refining" do
    initial = entry(1, 5, 0, 1).choice.encounter

    for {type, key} <- [linked: :per_hit, linked: :attacks, removal: :toads] do
      best = initial |> put_in([:fight, :metric], type) |> put_in([:fight, :normal, key], 10)
      lower = put_in(best, [:fight, :normal, key], 5)
      refute Fight.preserves?(best, lower)
      assert Fight.preserves?(lower, best)

      # A longer link or an extra removal cannot buy a loss in a
      # separate contribution made by the original version.
      metric = if type == :linked, do: :uptime_ms, else: :count
      increased = update_in(lower, [:fight, :normal, metric], &(&1 + 1))
      refute Fight.preserves?(best, increased)
    end
  end
end
