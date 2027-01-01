defmodule Yap.Calculations.GloryTest do
  use ExUnit.Case, async: true

  alias Yap.Calculations.Combat.{Effect, Glory}
  alias Yap.Calculations.Fight.{Clock, Frenzy}
  alias Yap.Calculations.Fight.Glory, as: Cycle

  test "a later disc can extend only a live instance and cannot restart the tick clock" do
    disc = Effect.place(75, 1000, 1)
    assert Effect.extend(disc, 74, 100, 2000) == disc
    assert Effect.extend(disc, 1075, 100, 2000) == disc
    assert Effect.pulses(disc, 150, 225) == 0
    assert Effect.pulses(disc, 150, 226) == 1
    assert Effect.pulses(disc, 150, 2000) == 6
    extended = Effect.extend(disc, 1074, 1500, 2000)
    assert extended.expires == 2075
    assert Effect.pulses(extended, 150, 30_000) == 13
    assert Effect.extend(extended, 1800, 100, 2000) == extended
  end

  test "individual pools respect power, gain modifiers, capacity, decay and the same monster lockout" do
    base = Glory.new(10, 2, 50)
    earned = Glory.contact(base, 0, Glory.hit(:boss), :boss)
    assert earned.value == 15
    paid = Glory.spend(earned)
    refute Glory.ready?(paid)
    assert Glory.contact(paid, 499, 10, :boss).value == 5
    assert Glory.contact(paid, 500, 10, :boss).value == 20
    assert Glory.contact(earned, 1, 3 * Glory.hit(:packs), :packs).value == 19.5
    assert Glory.advance(earned, 15_000).value == 15
    assert Glory.advance(earned, 16_500).value == 12
    assert Glory.advance(earned, 30_000).value == 0
    assert Glory.credit(earned, 16_500, 1).value == 13.5
    assert Glory.advance(Glory.credit(earned, 14_500, 0), 16_500).value == 12
  end

  defp action(name), do: %{key: name, name: name, duration: 500, cost: %{mana: 1, life: 0}, timer: nil}

  defp clock(mana) do
    ctx = %{report: %{ratings: %{life: 100}}, totals: %{}, stats: %{}, cost: %{base: 0, life: [], unknown: []}}
    Clock.new([ctx], %{mana: mana})
  end

  defp charge do
    %{
      event: :frenzy_strikes,
      action: action("Strikes"),
      effects: %{strikes: 3},
      amount: 2,
      capacity: 3,
      duration: 15_000,
      parried_ms: 3_000,
      same: true,
      earned: 0,
      spent: 0,
      strikes: 0,
      debuff: nil,
      charges: nil
    }
  end

  test "an Engage must find a living enemy with a current debuff and only consume it once" do
    base = charge()
    assert {^base, 0} = Frenzy.hit(base, 0, :packs, 0)
    {opened, 0} = Frenzy.hit(base, 0, :packs, 1)
    {expired, 0} = Frenzy.hit(opened, 3_000, :packs, 1)
    assert expired.earned == 0
    assert {%{earned: 2}, 0} = Frenzy.hit(opened, 2_999, :packs, 1)

    {charged, 1} = Frenzy.hit(opened, 499, :packs, 1)
    assert charged.earned == 2 and charged.debuff == nil
    assert {_, 0} = Frenzy.hit(opened, 500, :packs, 1)
    {next, 0} = Frenzy.hit(charged, 14_500, :packs, 1)
    assert next.earned == 2
    {full, 0} = Frenzy.hit(next, 15_000, :packs, 1)
    assert full.earned == 3 and full.charges.remaining == 3
    assert full.charges.expires == 30_000
    {fresh, 0} = Frenzy.hit(next, 15_499, :packs, 1)
    assert fresh.earned == 4 and fresh.charges.remaining == 2
  end

  test "Frenzy must survive recovery until payment, with one payment for the full series of strikes" do
    pool = %{clock(1).pool | mana: 0, mana_rate: 1}
    delayed = %{clock(1) | pool: pool}
    expiring = %{charge() | charges: Effect.place(0, 1000, 2)}
    assert Frenzy.use(expiring, nil, delayed) == :skip
    active = put_in(expiring.charges.expires, 1001)
    assert {:strikes, spent, paid, [1500, 2000, 2500, 3000, 3500, 4000]} = Frenzy.use(active, nil, delayed)
    assert paid.now == 4000 and paid.actions == 1 and paid.spent.mana == 1
    assert spent.strikes == 6 and spent.spent == 2
    assert Frenzy.use(spent, nil, paid) == :skip
    tail = Clock.advance(clock(1), 29_500)

    assert {:strikes, _, _, [30_000]} =
             Frenzy.use(%{active | charges: Effect.place(29_500, 1000, 3)}, nil, tail)
  end

  defp skill(name, cost, proof) do
    %{
      proof: proof,
      action: action(name),
      pool: Glory.new(cost, 1, 0),
      per_kill: 0,
      active: nil,
      casts: 0,
      first: nil,
      uptime: 0,
      pulses: 0,
      radius: 0,
      extension: 0
    }
  end

  # Use deliberately small requirements so the first attack funds both
  # skills. Exactly three payments must precede the first disc interval.
  defp spec do
    %{
      scenario: :boss,
      contacts: 1,
      kills: 0,
      every_two: 0,
      shock: 1,
      stun: 1,
      action: action("Attack"),
      timer: %{seconds: 0.1, stored: 3},
      disk: skill("Sandblast", 10, %{duration: 10_000, interval: 150, extension: 10, maximum: 100}),
      storm: skill("Shock and Awe", 5, %{duration: 10_000, interval: 100, per_shock: 5}),
      dunes: %{radius: 15}
    }
  end

  test "a shared hit builds two skills, the first trigger waits for another paid attack, neither funds itself" do
    {_, short} = Cycle.run(spec(), clock(2), :normal)
    assert short.empowerment.first == 1000
    # The unaffordable cast never starts. The charge decays while idle.
    assert short.sandblast.left == 0 and short.sandblast.casts == 0
    assert short.count == 0 and short.bolts == 0
    {_, placed} = Cycle.run(spec(), clock(3), :normal)
    assert placed.first_ms == 1650 and placed.uptime_ms == 10_000
    assert placed.stuns == 1 and placed.extension_ms == 0
    assert placed.count == 66 and placed.bolts == 0
    {last, active} = Cycle.run(spec(), clock(12), :normal)
    assert last.spent.mana == 12
    assert active.hits == 10 and active.bolts == 9
    assert active.sandblast.left == 0 and active.empowerment.left == 0
    assert active.count == 133 and active.extension_ms == 10_000
    {_, stress} = Cycle.run(spec(), clock(12), :stress)
    assert stress.sandblast.first == 1000 and stress.count == 66
    assert stress.stuns == 0 and stress.empowerment.casts == 0
  end

  test "a paid attack and an interval count on the final millisecond, never after it" do
    {_, starting} = Cycle.run(spec(), Clock.advance(clock(1), 29_500), :normal)
    assert starting.hits == 1 and starting.sandblast.left == 10
    {_, last} = Cycle.run(spec(), Clock.advance(clock(3), 28_350), :normal)
    assert last.first_ms == 30_000 and last.count == 1
    {_, late} = Cycle.run(spec(), Clock.advance(clock(3), 28_351), :normal)
    assert late.first_ms == nil and late.count == 0
  end

  test "a new activation needs a new charge after expiry and does not inherit extension or bolt stock" do
    {_, repeated} = Cycle.run(%{spec() | stun: 0}, clock(100), :normal)
    assert repeated.sandblast.casts == 3 and repeated.empowerment.casts == 3
    # Activations at 1.5, 12.5 and 23 seconds. Only the first two
    # complete their full duration before the encounter ends.
    assert repeated.uptime_ms == 27_000
    assert repeated.count == 2 * 66 + 46
    groups = %{spec() | scenario: :packs, contacts: 10, stun: 0}
    {_, fired} = Cycle.run(groups, clock(5), :normal)
    assert fired.bolts == 6
    {_, single} = Cycle.run(put_in(groups.timer.seconds, 3), clock(5), :normal)
    assert single.bolts == 3
  end
end
