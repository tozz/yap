defmodule Yap.Calculations.EffectTest do
  use ExUnit.Case, async: true

  alias Yap.Calculations.Combat.Effect
  alias Yap.Calculations.Fight.{Clock, Projectiles}

  test "delivery needs a live object at both ends and cannot bypass a pending activation or a cooldown" do
    field = Effect.place(500, 1000, 3)
    refute Effect.active?(field, 499)
    assert :miss = Effect.trigger(field, 499, 0)
    assert {:ok, 600, field} = Effect.trigger(field, 500, 500, 100)
    assert :miss = Effect.trigger(field, 999, 0)
    assert {:ok, 1100, field} = Effect.trigger(field, 1000, 0, 100)
    assert :miss = Effect.trigger(field, 1099, 0)
    assert :miss = Effect.trigger(field, 1400, 0, 100)
    assert {:ok, 1499, spent} = Effect.trigger(field, 1399, 0, 100)
    refute Effect.active?(spent, 1499)
    refute Effect.active?(field, 1500)
    assert :miss = Effect.trigger(spent, 1499, 0)
  end

  test "one beam cannot use the same rod twice and another can still reach a fresh rod" do
    a = Effect.place(0, 500, 2)
    b = Effect.place(100, 1000, 1)
    assert {1, [^b, used]} = Effect.contact([a, b], 100, 1, 0, 100)
    assert {1, [^used, empty]} = Effect.contact([b, used], 101, 2, 0, 100)
    assert empty.remaining == 0
    assert {1, [_, _]} = Effect.contact([used, empty], 200, 2, 0, 100)
    assert {0, _} = Effect.contact([used, empty], 400, 2, 0, 100)
  end

  defp action(name, ms, mana) do
    %{key: name, name: name, duration: ms, cost: %{mana: mana, life: 0}, timer: nil}
  end

  defp context,
    do: %{report: %{ratings: %{life: 100}}, totals: %{}, stats: %{}, cost: %{base: 0, life: [], unknown: []}}

  defp clock(mana), do: Clock.new([context()], %{mana: mana})

  test "a zero Mana set cannot supply a channel with recovery alone after a swap" do
    charge = Map.put(action("Snipe", 500, 35), :channel, true)
    setup = %{context() | totals: %{no_mana: 1}}
    values = %{mana: 10, recovery: 100}
    shared = Clock.new([setup, context()], values)
    assert {:stop, rejected} = Clock.perform(shared, charge)
    assert rejected.spent.mana == 0 and rejected.stopped =~ "Mana"
    assert {:ok, paid} = Clock.perform(Clock.new([context()], values), charge)
    assert paid.spent.mana == 35
  end

  defp spec do
    field = %{
      action: %{action("Vortex", 500, 10) | timer: %{seconds: 8, stored: 1}},
      count: 1,
      relays: 0,
      contacts: 1,
      copies: 3,
      limit: 3,
      interval: 500,
      duration: 15_000
    }

    %{
      unit: :copied_hit,
      shot: action("Arrow", 500, 5),
      receiver: nil,
      options: %{},
      swap: nil,
      field: field,
      shards: nil
    }
  end

  test "a chain of copies consumes separate interceptions and cannot double-count a relayed copy" do
    field = %{spec().field | count: 3, relays: 7, contacts: 3}
    {last, run} = Projectiles.run(%{spec() | field: field, shards: 7}, clock(15), :normal)
    assert last.spent.mana == 15
    assert last.actions == 2 and run.attacks == 1
    assert run.first_ms == 1000 and run.placements == 1
    assert run.interceptions == 3 and run.emitted == 9
    assert run.relays == 2 and run.count == 7 and run.contacts == 7
    assert run.shards == 49
    {_, missed} = Projectiles.run(%{spec() | field: field}, clock(15), :stress)
    assert missed.interceptions == 3 and missed.contacts == 0 and is_nil(missed.first_ms)
  end

  test "a swap costs time, restocking costs mana, an expired or lost vortex supplies nothing" do
    swap = %{spec() | swap: 500}
    {last, run} = Projectiles.run(swap, clock(1000), :normal)
    assert run.first_ms == 1500
    assert run.placements == 4 and run.switches == 7
    assert run.count == 12 and run.attacks > run.count
    assert last.spent.mana == 40 + run.attacks * 5
    {_, lost} = Projectiles.run(swap, clock(1000), :stress)
    assert lost.count == 0 and lost.attacks > 0
    {_, expired} = Projectiles.run(put_in(swap.field.duration, 1000), clock(15), :normal)
    assert expired.count == 0 and expired.switches == 1
  end

  test "a direct beam can still trigger a rod between placements but cannot count as a copy" do
    rod = %{action: action("Rod", 500, 1), duration: 20_000, limit: 8, delay: 100, unit: :rod_burst}
    beams = %{spec() | receiver: rod, unit: :rod_burst, options: %{rods: 2, chains: 2}}
    {_, run} = Projectiles.run(beams, clock(32), :normal)
    assert run.count == 8 and run.via_copies == 6 and run.first_ms == 2100
    assert run.attacks == 4 and run.rod_uses == 2
    {_, missed} = Projectiles.run(beams, clock(32), :stress)
    assert missed.count == 0 and missed.contacts == 3 and missed.rod_uses == 2
    {_, one} = Projectiles.run(put_in(beams.options.rods, 1), clock(16), :normal)
    assert one.count == 1

    # On a split setup the field must survive the swap and both
    # planting actions before the arrow can arrive.
    swap = %{beams | swap: 500}
    {_, too_short} = Projectiles.run(put_in(swap.field.duration, 2000), clock(17), :normal)
    assert too_short.via_copies == 0 and too_short.count == 2
    {_, connected} = Projectiles.run(put_in(swap.field.duration, 2001), clock(17), :normal)
    assert connected.first_ms == 2600 and connected.via_copies == 2
    {_, end_of_fight} = Projectiles.run(swap, Clock.advance(clock(17), 29_250), :normal)
    assert end_of_fight.placements == 1 and end_of_fight.switches == 0
    assert end_of_fight.rod_uses == 0
  end

  test "the cloud must survive charging, travel and recovery, and a missed arrow cannot explode" do
    action = Map.merge(action("Detonator", 1000, 20), %{channel: true, release: 500, minimum: 0})
    cloud = %{action: action, duration: 2000, unit: :cloud_blast}
    blast = %{spec() | receiver: cloud, unit: :cloud_blast}
    {_, run} = Projectiles.run(blast, clock(35), :normal)
    assert run.first_ms == 2500 and run.count == 1 and run.via_copies == 1
    {_, late} = Projectiles.run(blast, clock(35), :stress)
    assert late.count == 0 and late.detonators == 1
    {_, missed} = Projectiles.run(put_in(blast.field.contacts, 0), clock(35), :normal)
    assert missed.count == 0 and missed.detonators == 1
    {_, empty} = Projectiles.run(blast, clock(34), :normal)
    assert empty.count == 0 and empty.detonators == 0 and empty.contacts == 1
  end
end
