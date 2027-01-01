defmodule Yap.Calculations.GloryInteractionsTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Explore, Gems, Trees}
  alias Yap.Calculations.{Interactions, Passives}
  alias Yap.Calculations.Fight.{Clock, Frenzy}
  alias Yap.Gems.Scaling
  import Yap.ExploreFixtures, only: [item: 1, item: 2]
  import Yap.InteractionFixtures

  @sword "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSwords/FourOneHandSword1"

  test "Heavy Swing multiplies the full channel cost rate and the minimum affordable release" do
    alias Yap.Calculations.Combat.Speed
    alias Yap.Calculations.Interactions.{Context, Resources}

    slots = %{"off1" => item("base:Metadata/Items/Armours/Shields/FourShieldStr1")}
    rows = [row("SkillGemShieldCharge", ~w(SupportGemMartialTempoTwo SupportGemHeavySwing))]
    input = equipped(rows, slots)
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    ctx = Context.build(input, Calculations.evaluate(input), rows, gems, scenario: :boss)
    [charge] = Context.ordered_skills(ctx)
    assert is_nil(charge.reason)
    assert_in_delta Speed.factor(ctx, charge), 1.2 * 0.9, 0.00001
    assert {%{mana: 0}, %{mana: rate}} = Resources.payment(ctx, charge, %{})
    assert rate > 0
    minimum = ceil(rate * 1300 / 60_000)
    assert :ok = Resources.affordable(ctx, charge, %{mana: minimum})
    assert {:error, _} = Resources.affordable(ctx, charge, %{mana: minimum - 1})
  end

  test "the melee slash has to survive its links, and a different attack can still build Sandblast" do
    sword = %{"main1" => item(@sword)}
    skills = [row("SkillGemShockAndAwe"), row("SkillGemSandblast")]

    for links <- [[], ["SupportGemPursuit"]] do
      input = equipped([row("SkillGemChargedSlash", links) | skills], sword)
      active = run(input, :boss, %{}, fight: :equipped).fight.normal
      assert active.shocks > 0 and active.bolts > 0 and active.count > 0
    end

    for link <- ~w(SupportGemRetreat SupportGemRetreatTwo SupportGemRetreatThree) do
      rows = [row("SkillGemChargedSlash", [link]) | skills]
      disabled = run(equipped(rows, sword), :boss, %{}, fight: :equipped)
      refute match?(%{fight: %{metric: :glory}}, disabled)
      other = run(equipped(rows ++ [row("SkillGemEngage")], sword), :boss, %{}, fight: :equipped)
      assert other.fight.normal.count > 0
      assert other.fight.normal.shocks == 0 and other.fight.normal.bolts == 0
    end
  end

  test "Shock eligibility uses the surviving types, linked permissions and active Ascendancy" do
    hands = %{"main1" => item(@sword)}
    chaos = Map.put(hands, "ring1", item("unique:171"))

    check = fn links, items, nodes ->
      rows = [row("SkillGemChargedSlash", links), row("SkillGemShockAndAwe")]
      input = equipped(rows, items, nodes)
      run(input, :boss, %{}, fight: :equipped)
    end

    refute match?(%{fight: %{metric: :glory}}, check.([], chaos, []))
    assert check.(["SupportGemEshsRadiance"], chaos, []).fight.normal.bolts > 0
    refute match?(%{fight: %{metric: :glory}}, check.(["SupportGemBrutalityThree"], hands, []))
    assert check.(["SupportGemBrutalityThree"], hands, ["39640"]).fight.normal.bolts > 0
  end

  test "Charged Bolts shares the gem's links but has its own cooldown and stock" do
    fast = %{"mana" => "99999", "action_ms" => "100"}

    [base, faster, slower] =
      for links <- [[], ["SupportGemIngenuityTwo"], ["SupportGemSecondWindTwo"]] do
        rows = [row("SkillGemChargedSlash"), row("SkillGemShockAndAwe", links)]
        input = equipped(rows, %{"main1" => item(@sword)})
        run(input, :packs, fast, fight: :equipped).fight.normal
      end

    assert base.empowerment.casts == faster.empowerment.casts and base.empowerment.casts == slower.empowerment.casts
    assert faster.bolts > base.bolts and base.bolts > slower.bolts
    assert slower.bolts > slower.attacks / 2

    for {links, mana, count} <- [{[], "428", 3}, {["SupportGemUhtredsConstellation"], "460", 5}],
        {nodes, extra} <- [{[], 0}, {["58418"], 1}] do
      rows = [row("SkillGemChargedSlash"), row("SkillGemShockAndAwe", links)]
      input = equipped(rows, %{"main1" => item(@sword)}, nodes)
      params = %{"pack_contacts" => "8", "mana" => mana, "recovery" => "0", "action_ms" => "500"}
      assert run(input, :packs, params, fight: :equipped).fight.normal.bolts == count + extra
    end
  end

  test "an equipped melee attack can gain Shock through the actual hands or an Ascendancy" do
    rows = [row("SkillGemEngage"), row("SkillGemShockAndAwe")]
    sword = %{"main1" => item(@sword)}
    refute match?(%{fight: %{metric: :glory}}, run(equipped(rows, sword), :boss, %{}, fight: :equipped))
    added = %{"main1" => measured_weapon(@sword, ~w(physical lightning))}

    for input <- [equipped(rows, added), equipped(rows, sword, ["39640"])] do
      fight = run(input, :boss, %{}, fight: :equipped).fight
      assert fight.normal.bolts > 0
      refute fight.condition =~ "Ready Stance"
    end

    both = [row("SkillGemChargedSlash"), row("SkillGemShockAndAwe")]
    cold = measured_weapon(@sword, ["cold"])
    physical = measured_weapon(@sword, ["physical"])

    for {main, off} <- [{cold, physical}, {physical, cold}] do
      input = equipped(both, %{"main1" => main, "off1" => off})
      assert run(input, :boss, %{}, fight: :equipped).fight.normal.bolts > 0
    end
  end

  test "a conditional prohibition cannot prove a Heavy Stun" do
    rows = [row("SkillGemChargedSlash"), row("SkillGemSandblast")]
    ring = item("base:Metadata/Items/Rings/FourRingLake2", %{"str" => 60, "int" => 60})
    gear = %{"main1" => item(@sword), "ring1" => ring}

    for blocked <- [false, true] do
      slots = if blocked, do: Map.put(gear, "gloves", item("unique:307")), else: gear
      input = prepare(rows, slots)
      {:ok, tree} = Trees.fetch(input.tree_revision)
      {nodes, _} = Passives.resolve(tree, input.gear, tree.classes["Duelist"], "Duelist1", %{"30726" => "52303"})
      ids = Passives.granted_skills(nodes)

      input = %{
        input
        | class: "Duelist",
          ascendancy: "Duelist1",
          attributes: %{"str" => 25, "dex" => 40, "int" => 25},
          passives: nodes,
          granted_skills: ids,
          scaling: Map.merge(input.scaling, Scaling.fetch(input.scaling_revision, ids))
      }

      result = run(input, :boss, %{}, fight: :equipped).fight.normal

      if blocked do
        report = Calculations.evaluate(input)
        assert report.totals.no_immobilise == 1
        refute :no_immobilise in report.confirmed_restrictions
        assert result.stuns == 0 and result.extension_ms == 0
      else
        assert result.stuns > 0 and result.extension_ms > 0
      end
    end
  end

  test "a Glory spender needs a damaging disc or bolt even if the opening attack can hit" do
    builder = row("SkillGemChargedSlash")
    disk = row("SkillGemSandblast")
    storm = row("SkillGemShockAndAwe")
    physical = ["SupportGemBrutalityThree"]
    sword = %{"main1" => item(@sword)}

    check = fn rows, keys ->
      input = equipped([builder | rows], sword, keys)
      run(input, :boss, %{"mana" => "99999"}, fight: :equipped)
    end

    assert check.([disk], ["18684"]).fight.normal.count > 0
    blocked = check.([row("SkillGemSandblast", physical)], ["18684"])
    refute match?(%{fight: %{metric: :glory}}, blocked)
    assert check.([row("SkillGemSandblast", physical)], []).fight.normal.count > 0

    assert check.([storm], []).fight.normal.bolts > 0
    blocked = row("SkillGemShockAndAwe", physical)
    refute match?(%{fight: %{metric: :glory}}, check.([blocked], []))
    partial = check.([disk, blocked], []).fight.normal
    assert partial.sandblast.casts > 0 and is_nil(partial.empowerment) and partial.bolts == 0
  end

  test "Engage can supply Eviscerate before Sandblast unlocks" do
    sword = %{"main1" => item(@sword)}
    both = Map.put(sword, "off1", item("unique:466"))
    rows = [row("SkillGemEngage"), row("SkillGemEviscerate")]

    check = fn gear, nodes ->
      input = equipped(rows, gear, nodes, level: 41)
      {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
      ctx = Interactions.Context.build(input, Calculations.evaluate(input), rows, gems, scenario: :boss)
      Explore.SkillConditions.check(ctx, rows)
    end

    assert "SkillGemEviscerate" in check.(both, []).supplied
    refute "SkillGemEviscerate" in check.(sword, []).supplied
    refute "SkillGemEviscerate" in check.(both, ["25520"]).supplied
    refute "SkillGemEviscerate" in check.(both, ["33979"]).supplied
  end

  test "a cast lost to Glory decay preserves elapsed recovery without paying the cancelled action" do
    input = equipped([row("SkillGemChargedSlash"), row("SkillGemShockAndAwe")], %{"main1" => item(@sword)})
    run = run(input, :boss, %{"mana" => "370", "recovery" => "1", "action_ms" => "500"}, fight: :equipped).fight.normal
    assert run.empowerment.casts == 0
    assert run.attacks == 12 and run.spent.mana == 396
    assert run.waits == 24_000
    assert run.attacks * 500 + run.waits == 30_000
  end

  test "empowered Frenzy attacks trigger bolts on their own melee contacts without inventing more Shocks" do
    slots = %{"main1" => measured_weapon(@sword, ~w(physical lightning)), "off1" => item("unique:466")}
    params = %{"action_ms" => "500", "mana" => "99999"}

    for spender <- ~w(SkillGemEviscerate SkillGemSandScour) do
      rows = Enum.map(["SkillGemEngage", spender, "SkillGemShockAndAwe", "SkillGemSandblast"], &row/1)
      input = equipped(rows, slots)
      fight = run(input, :boss, params, fight: :equipped).fight
      active = fight.normal
      assert active.frenzy.spent > 0
      assert active.shocks == active.hits
      assert active.empowerment.casts > 0
      assert active.bolts <= active.hits + active.frenzy.strikes + div(active.frenzy.disks, 3)

      if spender == "SkillGemEviscerate" do
        # A single enemy and the observed interval limit Engage to 20
        # hits per empowerment. Faster strikes can exceed that limit.
        assert active.bolts > div(active.empowerment.duration, 500) * active.empowerment.casts
      end

      unpowered = run(input, :boss, Map.put(params, "shock_every", "0"), fight: :equipped).fight.normal
      assert unpowered.frenzy.spent > 0
      assert unpowered.bolts == 0
    end
  end

  test "a Frenzy Charge has to survive the full wait after the item and passive modifiers" do
    slots = %{"main1" => item(@sword), "off1" => item("unique:466")}
    rows = Enum.map(~w(SkillGemEngage SkillGemEviscerate SkillGemSandblast), &row/1)
    values = %{parried: 1, action_ms: 500, mana: 100, recovery: 1}

    cycle = fn keys ->
      input = equipped(rows, slots, keys)
      {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
      ctx = Interactions.Context.build(input, Calculations.evaluate(input), rows, gems, scenario: :boss)
      proof = Interactions.Spenders.find(ctx).charge
      {:ok, charge} = Frenzy.prepare(ctx, proof, values)
      clock = Clock.new([ctx], values)
      {charge, put_in(clock.pool.mana, charge.action.cost.mana - 16)}
    end

    {ordinary, _} = cycle.([])
    {lasting, clock} = cycle.(["21156"])
    {stacking, _} = cycle.(~w(21156 55995 21537 46444))
    assert ordinary.duration == 15_000 and ordinary.capacity == 3
    assert lasting.duration == 17_250
    assert stacking.duration == 20_250 and stacking.capacity == 4
    assert stacking.parried_ms == 4000

    gain = fn state, at ->
      {first, _} = Frenzy.hit(state, 0, :boss, 1)
      {second, _} = Frenzy.hit(first, at, :boss, 1)
      second
    end

    assert gain.(ordinary, 3500).earned == 0
    assert gain.(stacking, 3500).earned > 0
    assert :skip = Frenzy.use(gain.(ordinary, 500), nil, Clock.advance(clock, 500))
    assert {:strikes, _, spent, _} = Frenzy.use(gain.(lasting, 500), nil, Clock.advance(clock, 500))
    assert spent.waits == 15_500
  end

  test "a main-hand Greentusk cannot borrow the off-hand cycle and a blocked spender leaves its own reason" do
    rows = Enum.map(~w(SkillGemEngage SkillGemEviscerate SkillGemSandblast), &row/1)
    slots = %{"main1" => item(@sword), "off1" => item("unique:466")}
    cycle = equipped(rows, slots)
    main = equipped(rows, %{"main1" => item("unique:466")})
    assert Calculations.evaluate(cycle).totals.offhand_engage == 1
    refute Calculations.evaluate(main).totals[:offhand_engage]
    assert Calculations.evaluate(main).totals.parried_duration_ms == 1000
    params = %{"mana" => "70", "recovery" => "200"}
    poor = run(cycle, :boss, params, fight: :equipped).fight.normal
    assert poor.count > 0 and poor.frenzy.spent == 0
    assert poor.frenzy.blocked =~ "Eviscerate"
    assert poor.frenzy.blocked =~ "Mana"
    full = run(cycle, :boss, %{params | "mana" => "100"}, fight: :equipped).fight.normal
    assert full.frenzy.spent > 0
    refute full.frenzy[:blocked]
    both = equipped(rows, Map.put(slots, "main1", item("unique:466")))
    double = run(both, :boss, %{}, fight: :equipped).fight.normal
    assert double.count > 0 and double.frenzy == nil
  end

  test "a Parried hit during Sandblast cannot lock the next target out of a Glory gain" do
    rows = Enum.map(~w(SkillGemEngage SkillGemEviscerate SkillGemSandblast), &row/1)
    input = equipped(rows, %{"main1" => item(@sword), "off1" => item("unique:466")})
    params = %{"mana" => "70", "recovery" => "200", "action_ms" => "450", "pack_contacts" => "17"}
    result = run(input, :packs, params, fight: :equipped).fight.normal
    # First disc expires at 13.6 s. The hit at 13.5 s could not earn
    # Glory, so all 17 targets count at 13.95 s, including the repeat.
    assert result.sandblast.first == 3600
    assert result.sandblast.casts == 3
    assert result.count == 134
  end

  test "a repeated Engage hit can Shock without duplicating Glory from the same monster" do
    rows = Enum.map(~w(SkillGemEngage SkillGemSandScour SkillGemShockAndAwe SkillGemSandblast), &row/1)
    slots = %{"main1" => measured_weapon(@sword, ~w(physical lightning)), "off1" => item("unique:466")}
    input = equipped(rows, slots)

    start = fn interval, contacts, shock ->
      params = %{
        "mana" => "99999",
        "action_ms" => to_string(interval),
        "pack_contacts" => to_string(contacts),
        "shock_every" => to_string(shock)
      }

      result = run(input, :packs, params, fight: :equipped).fight.normal
      assert result.shocks == div(result.hits, shock)
      result.empowerment.first
    end

    # Ten distinct credits, then the cast. At 499 ms both hits can
    # Shock but the returning target only supplies Glory on the first.
    assert start.(499, 1, 1) == 20 * 499
    assert start.(500, 1, 1) == 11 * 500
    assert start.(400, 2, 1) == 11 * 400
    assert start.(400, 1, 2) == 21 * 400
  end

  test "Parried duration scales the base and additional time before the exclusive expiry" do
    rows = Enum.map(~w(SkillGemEngage SkillGemEviscerate SkillGemSandblast), &row/1)
    slots = %{"main1" => item(@sword), "off1" => item("unique:466")}

    charges = fn passives, ms ->
      params = %{"mana" => "99999", "action_ms" => to_string(ms)}
      input = equipped(rows, slots, passives)
      run(input, :boss, params, fight: :equipped).fight.normal.frenzy.earned
    end

    assert charges.([], 2999) > 0
    assert charges.([], 3000) == 0
    assert charges.(["42036"], 3899) > 0
    assert charges.(["42036"], 3900) == 0
    assert charges.(~w(42036 20582 64851), 4949) > 0
    assert charges.(~w(42036 20582 64851), 4950) == 0
  end
end
