defmodule Yap.Calculations.CombatOffenceTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Combat, Passives}
  alias Yap.Calculations.Interactions.Context
  import Yap.ExploreFixtures

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])

    %{
      tree: tree,
      dagger: measured_dagger(physical: {25, 100}),
      monk: plan(tree, "Monk", "Monk3", ~w(24475 32771 34817 59759)),
      ranger: plan(tree, "Ranger", "Ranger1", ~w(39723 5817))
    }
  end

  defp plan(tree, class, asc, nodes) do
    Map.merge(Plan.new(tree, class, false), %{
      "ascendancy" => asc,
      "allocated" => Map.new(nodes, &{&1, true}),
      "gem_revision" => shadow()["gem_revision"]
    })
  end

  defp load(plan, gem, items, opts \\ []) do
    rows =
      for key <- List.wrap(gem), do: %{"id" => key, "supports" => Keyword.get(opts, :links, []), "set" => "all"}

    {:ok, input} =
      Calculations.prepare(Map.put(plan, "skills", rows), Gear.latest()["1.0.1"],
        equipment: %{level: 100, items: items},
        viper_level: Keyword.get(opts, :rank, 20)
      )

    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    Context.build(input, Calculations.evaluate(input), rows, gems, [])
  end

  defp add(ctx, tree, nodes) do
    {passives, []} = Passives.resolve(tree, ctx.input.gear, tree.classes["Huntress"], nil, Map.new(nodes, &{&1, true}))
    input = %{ctx.input | passives: Map.merge(ctx.input.passives, passives)}
    Context.build(input, Calculations.evaluate(input), ctx.rows, ctx.gems, [])
  end

  defp compare(ctx, params \\ %{}) do
    assert {:ok, result} = Combat.compare(ctx, ctx, :rotation, params)
    result
  end

  test "Hollow Palm keeps its own attack timing and observed hit without a staff", %{tree: tree} do
    ctx = load(shadow([]), "SkillGemFallingThunder", %{}) |> add(tree, ~w(64601))
    report = compare(ctx, %{"hit_left" => "1300", "attack_ms" => "500"})
    assert report.right.skill == "Falling Thunder"
    refute report.right.weapon_interval
    assert report.right.output.sustain == 2600
  end

  test "each confirmed Viper Strike hand inflicts Decay even without measured stab damage", ctx do
    items = %{"main1" => ctx.dagger, "off1" => ctx.dagger}

    for level <- [20, nil] do
      input = load(ctx.monk, "SkillGemViperStrike", items, rank: level)
      report = compare(input, %{"cycle" => "1"})
      out = report.right.output
      assert out.contacts == out.attacks * 2
      assert_in_delta out.detonated, out.bursts * 2 * 108 * 1.11, 0.0001

      if level do
        assert_in_delta out.direct, out.attacks * Enum.sum_by(input.report.viper.hands, & &1.stab.total), 0.0001
        focus = %{effect: :lead, skills: ["SkillGemViperStrike"], extra: [], spirit: 60}
        preview = Yap.Calculations.Interactions.run(input, %{}, focus)
        assert preview.fight.condition =~ "2 contacts per attack"
      else
        refute out.direct
      end
    end
  end

  test "a link preventing chaos affects the linked attack but leaves the independent Herald alone", ctx do
    items = %{"main1" => measured_dagger(chaos: {100, 100})}
    input = load(ctx.monk, "SkillGemWhirlingBlades", items, links: ["SupportGemBrutalityThree"])
    result = compare(input)
    assert result.right.output.direct == 0
    assert result.right.output.detonated > 0
  end

  test "conditional, proxy and delayed attacks cannot stand in for immediate player hits", ctx do
    talisman = item("base:Metadata/Items/Weapons/TwoHandWeapons/Talismans/Talisman1")
    crossbow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")

    for {skill, items} <- [
          {"SkillGemDuplicity", %{"main1" => ctx.dagger, "off1" => ctx.dagger}},
          {"SkillGemWyvernDevour", %{"main1" => talisman}},
          {"SkillGemExplosiveGrenade", %{"main1" => crossbow}}
        ] do
      input = load(ctx.monk, skill, items)
      result = compare(input, %{"hit_left" => "200"})
      refute result.right.skill
      refute result.right.output.total
    end
  end

  test "increased damage against unique enemies affects Viper Strike before poison and mitigation", ctx do
    base = load(shadow([]), "SkillGemViperStrike", %{"main1" => ctx.dagger})
    input = add(base, ctx.tree, ~w(43404 53150))
    boss = compare(input).right.output
    plain = compare(base).right.output
    pack = compare(input, %{"scenario" => "packs"}).right.output
    assert_in_delta boss.direct, plain.direct * 1.70, 0.001
    assert_in_delta boss.ordinary, plain.ordinary * 1.70, 0.001
    assert pack.direct == plain.direct
  end

  test "a full elemental dagger without Plaguefinger has nothing to refresh" do
    input = load(shadow([]), "SkillGemViperStrike", %{"main1" => measured_dagger(fire: {100, 100})})
    report = compare(input)
    assert report.right.output.poison.eligible == 0
    refute report.left.title == "Refresh poison"
    refute Enum.any?(report.notes, &String.contains?(&1, "Refreshing saves"))
  end

  test "provisional gear may change the ability to deal chaos or inflict poison", ctx do
    dagger = measured_dagger(fire: {100, 100})

    for {class, gem, items} <- [
          {ctx.monk, "SkillGemWhirlingBlades", %{"main1" => ctx.dagger, "amulet" => item("unique:255")}},
          {shadow([]), "SkillGemViperStrike", %{"main1" => dagger, "ring1" => item("unique:171")}}
        ] do
      report = compare(load(class, gem, items))
      assert report.summary =~ "Partial"
    end
  end

  test "the single-target vortex comparison honours Phasing and per-target hit limits", ctx do
    weapon = Map.put(measured_dagger(physical: {100, 100}), "item", "unique:470")
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
    gear = %{"main1" => weapon, "boots" => boots}
    shot = load(ctx.ranger, "SkillGemIceShot", gear, links: ["SupportGemAccelerationTwo"])
    result = compare(shot, %{"distance" => "5", "recommend" => "true"})
    near = result.right.output
    assert near.interceptions > 0 and near.copies == 0
    assert [boss, packs] = result.recommendations
    assert is_nil(boss.threshold) and is_nil(packs.threshold)
    assert compare(shot, %{"distance" => "6"}).right.output.copies > 0
    far = compare(shot, %{"distance" => "6", "copies" => "3"}).right.output
    assert far.copies > 0 and far.copies == far.interceptions

    volley = load(ctx.ranger, "SkillGemSpiralVolley", gear)
    once = compare(volley, %{"copies" => "3"}).right.output
    assert once.copies > 0 and once.copies == once.interceptions
  end

  test "Mirage uptime and Blazing Vortex stock use passive recovery and duration", ctx do
    bow = Map.put(measured_dagger(physical: {100, 100}, fire: {200, 200}), "item", "unique:470")
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
    input = load(ctx.ranger, "SkillGemIceShot", %{"main1" => bow, "boots" => boots})
    speed = compare(add(input, ctx.tree, ["8810"])).right.output
    assert [%{seconds: seconds, triggers: 4}] = speed.allies
    assert seconds > 3 * 5.75
    expert = compare(add(input, ctx.tree, ["58418"])).right.output
    assert expert.setup == 6

    focus = %{effect: :lead, skills: ["SkillGemIceShot"], extra: [], spirit: 60}
    preview = Yap.Calculations.Interactions.run(%{input | scenario: :boss}, %{"action_ms" => "1000"}, focus)
    assert preview.fight.normal.unit == :copy
    # Slower attacks delay the shot, independently of placing the vortex.
    assert preview.fight.assumptions.placement == 600
    assert preview.fight.normal.first_ms == 600 + 1000
    assert preview.fight.conservative.first_ms == 600 + 1250
    assert preview.fight.normal.first_ms == compare(input, %{"attack_ms" => "1000"}).right.output.first_copy
    assert preview.fight.condition =~ "rank 1"
    assert preview.fight.condition =~ "2 m"
    assert preview.fight.condition =~ "one contact per attack"
  end

  test "an unaffordable reservation keeps the attack's payoff unit without estimating damage", ctx do
    bow = Map.put(measured_dagger(physical: {100, 100}), "item", "unique:470")
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})

    for {plan, key, gear, unit} <- [
          {ctx.ranger, "SkillGemIceShot", %{"main1" => bow, "boots" => boots}, :copy},
          {ctx.monk, "SkillGemWhirlingBlades", %{"main1" => ctx.dagger}, :burst}
        ] do
      input = load(plan, [key, "SkillGemBlink"], gear)
      focus = %{effect: :lead, skills: [key], extra: [], spirit: 60}
      blocked = Yap.Calculations.Interactions.run(input, %{"spirit" => "0"}, focus)
      assert blocked.fight.normal.stopped =~ "Spirit"
      assert %{unit: ^unit, count: 0, actions: 0} = blocked.fight.normal
      refute Yap.Calculations.Fight.quality(blocked)
    end
  end

  test "Multishot raises the ceiling without promising every projectile connects", ctx do
    items = %{"main1" => ctx.dagger}

    for {skill, cap} <- [{"SkillGemWhirlingBlades", 22}, {"SkillGemEtherealKnives", 14}] do
      input = load(ctx.monk, skill, items, links: ["SupportGemScattershot"])
      assert compare(input).right.contacts == 1
      report = compare(input, %{"contacts" => "30", "hit_left" => "200"})
      assert report.right.contacts == cap
      assert report.right.output.contacts == cap * report.right.output.attacks
    end
  end

  test "an offhand gated by missing attributes can alter both the poison limit and attack count", ctx do
    off =
      Map.put(
        measured_dagger(physical: {999, 999}),
        "item",
        "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger4"
      )

    items = %{"main1" => ctx.dagger, "off1" => off}
    unknown = load(shadow([]), "SkillGemViperStrike", items)
    assert :hands in unknown.report.viper.missing_inputs

    for context <- [unknown, add(unknown, ctx.tree, ["43404"])] do
      partial = compare(context)
      assert partial.summary =~ "Partial"
      refute partial.left.title == "Refresh poison"
      refute Enum.any?(partial.notes, &String.contains?(&1, "Refreshing saves"))
    end

    measured = put_in(items["main1"]["rolls"], %{"dex" => 40, "int" => 40})
    ready = compare(load(shadow([]), "SkillGemViperStrike", measured))
    assert ready.right.output.poison.limit == 2
    assert ready.right.output.contacts == 2 * ready.right.output.attacks
    refute ready.summary =~ "Partial"
  end

  test "an expired vortex is renewed during Hourglass downtime when the next shot can still land", ctx do
    bow = Map.put(measured_dagger(physical: {100, 100}), "item", "unique:470")
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
    input = load(ctx.ranger, "SkillGemIceShot", %{"main1" => bow, "boots" => boots}, links: ["SupportGemHourglass"])
    report = compare(input, %{"hit_left" => "300"})
    assert report.right.output.attacks == 3
    assert report.right.output.setup == 2
    assert report.right.output.interceptions == 3
    assert report.right.output.direct == 0
  end

  test "an uncertain second dagger prevents a definitive comparison of knife attacks", ctx do
    off =
      Map.put(
        measured_dagger(physical: {999, 999}),
        "item",
        "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger4"
      )

    items = %{"main1" => ctx.dagger, "off1" => off}
    params = %{"contacts" => "4"}

    for skill <- ~w(SkillGemWhirlingBlades SkillGemEtherealKnives) do
      unknown = load(ctx.monk, skill, items)
      assert unknown.report.coverage.conditional == ["off1"]
      partial = compare(unknown, params)
      assert partial.summary =~ "Partial"
      refute partial.right.accountable
      confirmed = put_in(items["main1"]["rolls"], %{"dex" => 40, "int" => 40})
      dual = compare(load(ctx.monk, skill, confirmed), params)
      assert dual.right.accountable
      assert dual.right.ceiling > partial.right.ceiling
      assert dual.left.output.total > dual.right.output.total
    end
  end

  test "an attribute roll can enable resistance on an inactive item without changing Life", ctx do
    gloves = item("unique:83", %{"poison_chance" => 24, "evasion" => 115, "chaos" => 17})
    rolls = %{"str" => 0, "int" => 0, "life" => 0, "chaos" => 0}

    [unknown, inactive, active] =
      for values <- [rolls, Map.put(rolls, "dex", 0), Map.put(rolls, "dex", 100)] do
        items = %{"gloves" => gloves, "main1" => Map.put(ctx.dagger, "rolls", values)}
        load(ctx.monk, "SkillGemWhirlingBlades", items)
      end

    assert unknown.report.coverage.conditional == ["gloves"]

    for type <- ~w(chaos physical) do
      fields = %{"goal" => "survival", "type" => type}
      assert {:ok, uncertain} = Combat.compare(unknown, active, :change, fields)
      assert uncertain.summary =~ "Provisional"
      assert uncertain.left.defence.provisional =~ "chaos resistance"
      assert {:ok, measured} = Combat.compare(inactive, active, :change, fields)
      refute measured.left.defence.provisional
      assert measured.left.defence.max_hit < measured.right.defence.max_hit
    end
  end

  test "only primary attacks that hit with both equipped weapons count twice", ctx do
    mace = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1")

    for {skill, hand, dual_hits} <- [
          {"SkillGemVipersBite", ctx.dagger, 2},
          {"SkillGemEarthshatter", mace, 2},
          {"SkillGemBladeOfNight", ctx.dagger, 1}
        ],
        second <- [false, true] do
      items = if second, do: %{"main1" => hand, "off1" => hand}, else: %{"main1" => hand}
      report = compare(load(ctx.monk, skill, items), %{"cycle" => "1", "hit_left" => "200"})
      expected = if second, do: dual_hits, else: 1
      output = report.right.output
      assert output.attacks > 0
      assert output.contacts == expected * output.attacks
      assert output.direct == 200 * output.contacts
      assert_in_delta output.detonated, output.bursts * expected * 108 * 1.11, 0.0001
    end
  end

  test "six stabs and two slashes bound the observed direct hits, excluding detonations", ctx do
    sword = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSwords/FourOneHandSword1")
    spear = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")

    for {skill, hands, limit} <- [
          {"SkillGemRapidAssault", %{"main1" => spear}, 6},
          {"SkillGemBloodiedBlade", %{"main1" => sword}, 2},
          {"SkillGemBloodiedBlade", %{"main1" => sword, "off1" => sword}, 3}
        ],
        plan <- [ctx.monk, Plan.new(ctx.tree, "Duelist", false) |> Map.put("gem_revision", shadow()["gem_revision"])] do
      attack = load(plan, skill, hands)
      assert compare(attack).right.contacts == 1
      result = compare(attack, %{"contacts" => "10", "hit_left" => "200"})
      assert Enum.any?(result.fields, &(&1.key == :contacts))
      assert result.right.ceiling == limit
      assert result.right.contacts == limit
      assert result.right.output.contacts == limit * result.right.output.attacks
    end
  end

  test "Forces of Nature penetrates positive elemental resistance on arrows and stabs only", ctx do
    bow = Map.put(measured_dagger(physical: {100, 100}, fire: {200, 200}), "item", "unique:470")
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})

    for input <- [
          load(ctx.ranger, "SkillGemIceShot", %{"main1" => bow, "boots" => boots}),
          load(shadow([]), "SkillGemViperStrike", %{"main1" => measured_dagger(fire: {100, 100})})
        ] do
      improved = add(input, ctx.tree, ["3985"])

      for {resist, multiplier} <- [{"75", 40 / 25}, {"10", 100 / 90}, {"-20", 1}] do
        assert {:ok, result} = Combat.compare(input, improved, :change, %{"target_elemental" => resist})
        assert result.left.output.direct > 0
        assert_in_delta result.right.output.direct, result.left.output.direct * multiplier, 0.0001
        assert result.left.output.poison == result.right.output.poison
      end
    end
  end

  test "only verified physical links scale direct knives and their costs, never the independent Herald", ctx do
    items = %{"main1" => ctx.dagger}
    base = load(ctx.monk, "SkillGemWhirlingBlades", items) |> compare()

    for {links, ratio} <- [
          {["SupportGemHeft"], 77.5 / 62.5},
          {["SupportGemBrutalityTwo"], 1.3},
          {["SupportGemHeft", "SupportGemBrutalityTwo"], 77.5 * 1.3 / 62.5}
        ] do
      result = load(ctx.monk, "SkillGemWhirlingBlades", items, links: links) |> compare()
      assert result.right.accountable
      assert_in_delta result.right.output.direct, base.right.output.direct * ratio, 0.001
      assert result.right.output.detonated == base.right.output.detonated
      assert result.right.cost != base.right.cost
    end

    unverified = load(ctx.monk, "SkillGemWhirlingBlades", items, links: ["SupportGemScattershot"]) |> compare()
    refute unverified.right.accountable
  end

  test "a full group keeps priced hits, uses the supported rank and pays costs once", ctx do
    items = %{"main1" => ctx.dagger}
    fixed = ~w(SupportGemHeft SupportGemBrutalityTwo)
    full = fixed ++ ~w(SupportGemMartialTempoTwo SupportGemPhysicalMastery SupportGemInspirationTwo)
    base = load(ctx.monk, "SkillGemWhirlingBlades", items, links: fixed) |> compare()
    result = load(ctx.monk, "SkillGemWhirlingBlades", items, links: full) |> compare()
    assert result.right.accountable
    assert result.right.level == base.right.level + 1
    assert result.right.output.direct > base.right.output.direct
    assert result.right.output.detonated == base.right.output.detonated
    assert {supported, " Mana"} = Integer.parse(result.right.cost)
    assert {ordinary, " Mana"} = Integer.parse(base.right.cost)
    assert supported < ordinary

    partial = List.replace_at(full, -1, "SupportGemLongshotTwo")
    mixed = load(ctx.monk, "SkillGemWhirlingBlades", items, links: partial) |> compare()
    refute mixed.right.accountable
    assert mixed.summary =~ "Partial"
    assert mixed.right.output.direct == result.right.output.direct

    venom = ~w(SupportGemDeadlyPoisonTwo SupportGemSwiftAfflictionTwo)
    extra = ~w(SupportGemMartialTempoTwo SupportGemMagnifiedEffectTwo SupportGemChaosMastery)
    manual = load(shadow([]), "SkillGemViperStrike", items, links: venom, rank: 20)
    linked = load(shadow([]), "SkillGemViperStrike", items, links: venom ++ extra, rank: 19)
    assert linked.viper_rank == 20
    assert linked.report.viper.unverified == 0
    assert linked.report.viper.hands == manual.report.viper.hands
    assert compare(linked).right.output.ordinary == compare(manual).right.output.ordinary
    blank = load(shadow([]), "SkillGemViperStrike", items, links: venom ++ extra, rank: nil)
    assert blank.viper_rank == nil
    refute blank.report.viper.status == :calculated
  end

  test "Reaper's Touch multiplies boss hits before armour and poison exactly once", ctx do
    items = %{"main1" => ctx.dagger}
    base = load(shadow(~w(49159 43404)), "SkillGemViperStrike", items)
    reaper = load(shadow(~w(49159 43404 12799)), "SkillGemViperStrike", items)
    plain = compare(base).right.output
    boss = compare(reaper).right.output
    assert_in_delta boss.direct, plain.direct * 1.15, 0.001
    assert_in_delta boss.ordinary, plain.ordinary * 1.15, 0.001

    armoured = compare(reaper, %{"target_armour" => "300"}).right.output
    hit = plain.direct * 1.15 / plain.contacts
    assert_in_delta armoured.direct, hit * (1 - 300 / (300 + 10 * hit)) * plain.contacts, 0.001
    assert armoured.ordinary == boss.ordinary

    packs = %{"scenario" => "packs"}
    assert compare(reaper, packs).right.output == compare(base, packs).right.output
  end

  test "Reaper's Touch affects modelled knives and never multiplies an observed hit again", ctx do
    items = %{"main1" => ctx.dagger}
    base = load(shadow(~w(49159)), "SkillGemWhirlingBlades", items)
    reaper = load(shadow(~w(49159 12799)), "SkillGemWhirlingBlades", items)
    plain = compare(base).right.output
    assert plain.direct > 0
    assert_in_delta compare(reaper).right.output.direct, plain.direct * 1.15, 0.001

    observed = compare(reaper, %{"hit_left" => "300"}).right.output
    assert observed.direct == 300 * observed.contacts
  end

  test "a changed dagger conversion withdraws the weapon estimate while keeping measured hits", ctx do
    alias Yap.Calculations.Mechanics.Encounters

    for key <- ~w(SkillGemWhirlingBlades SkillGemEtherealKnives SkillGemBladeVortex SkillGemViperStrike) do
      # Extracting a blade needs an Impale from a separate attack.
      skills = if key == "SkillGemBladeVortex", do: ["SkillGemWhirlingBlades", key], else: key
      input = load(ctx.monk, skills, %{"main1" => ctx.dagger})
      gem = input.gems[key]
      origin = gem["id"]
      assert Encounters.socket({:skill, key}, gem, input.input.scaling[origin]["effects"])

      stat = %{"id" => "active_skill_base_physical_damage_%_to_convert_to_cold", "type" => "constant", "value" => 100}

      changed =
        update_in(
          input.input,
          [Access.key!(:scaling), origin, "effects", Access.at(0), "stat_sets", Access.at(0), "static", "stats"],
          &[stat | &1]
        )

      refute Encounters.socket({:skill, key}, gem, changed.scaling[origin]["effects"])
      actual = Context.build(changed, Calculations.evaluate(changed), input.rows, input.gems, [])

      case key do
        "SkillGemViperStrike" ->
          assert input.report.viper.status == :calculated
          refute actual.report.viper.status == :calculated

        "SkillGemBladeVortex" ->
          params = %{"blade_source" => "weapon"}
          original = compare(input, params).right.output
          assert is_number(original.blade_damage) and original.blade_damage > 0
          changed = compare(actual, params).right
          refute changed.accountable
          assert changed.output.direct == original.direct
          assert is_nil(changed.output.blade_damage)
          observed = compare(actual, %{"blade_hit" => "100"}).right
          assert observed.accountable
          assert observed.output.blade_contacts > 0
          assert observed.output.blade_damage == 100 * observed.output.blade_contacts

        _ ->
          refute compare(actual).right.accountable
          observed = compare(actual, %{"hit_left" => "100"}).right
          assert observed.accountable
          assert observed.output.contacts > 0
          assert observed.output.direct == 100 * observed.output.contacts
      end
    end
  end

  test "combat prices Viper's converted stab only once the ring is verified" do
    items = %{"main1" => measured_dagger(lightning: {100, 100}), "ring1" => item("unique:171")}
    ctx = load(shadow([]), "SkillGemViperStrike", items, rank: 1)
    assert ctx.report.viper.provisional
    refute compare(ctx).right.output.poison

    # Simulate a revision that supplies complete requirement data.
    input = ctx.input
    input = put_in(input.equipment.items["ring1"].requirements, %{level: 1, str: 0, dex: 0, int: 0})
    checked = Context.build(input, Calculations.evaluate(input), ctx.rows, ctx.gems, [])
    refute checked.report.viper.provisional
    result = compare(checked).right.output
    assert result.poison.eligible == 1
    assert result.ordinary > 0
  end

  test "a bow and its quiver pay for their own damage ranges before skill conversion", %{tree: tree} do
    ordinary = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"

    quiver =
      measured_dagger(physical: {10, 20}, lightning: {3, 5})
      |> Map.put("item", "base:Metadata/Items/Quivers/FourQuiver1")
      |> Map.put("required_level", 1)

    widow = measured_dagger(physical: {6, 9}) |> Map.merge(item("unique:214", %{"quiver_effect" => 200}))
    other = measured_dagger(physical: {26, 49}, lightning: {6, 10}) |> Map.put("item", ordinary)

    attack = fn bow, off ->
      items = if off, do: %{"main1" => bow, "off1" => off}, else: %{"main1" => bow}
      load(shadow([]), "SkillGemLightningArrow", items)
    end

    # 6–9 + 3 × (10–20) vs 26–49 + (10–20), identical lightning too.
    {left, right} = {attack.(other, quiver), attack.(widow, quiver)}
    assert {:ok, result} = Combat.compare(left, right, :change, %{"attack_ms" => "500"})
    assert result.left.output.direct > 0
    assert_in_delta result.left.output.direct, result.right.output.direct, 0.0001
    assert compare(attack.(widow, nil)).right.output.direct < result.right.output.direct
    richer = add(right, tree, ["30132"])
    assert compare(richer).right.output.direct > compare(right).right.output.direct
    assert richer.items["main1"].damage == widow["damage"]

    assert compare(richer, %{"hit_left" => "100"}).right.output.direct ==
             compare(left, %{"hit_left" => "100"}).right.output.direct

    for uncertain <- [
          attack.(Map.put(widow, "rolls", %{}), quiver),
          attack.(widow, Map.delete(quiver, "required_level"))
        ] do
      refute compare(uncertain, %{"attack_ms" => "500"}).right.accountable
    end
  end

  test "a stronger quiver can reverse the result of the same two-bow comparison" do
    # Compare the displayed base ranges with the same attack time,
    # enough Dexterity for both bows and no other sources of damage.
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
    rider = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow5Cruel"
    ordinary = Map.put(measured_dagger(physical: {36, 61}), "item", rider)
    widow = Map.merge(measured_dagger(physical: {6, 9}), item("unique:214", %{"quiver_effect" => 200}))
    params = %{"attack_ms" => "833", "target_armour" => "0"}

    for {range, left, right} <- [{{1, 3}, 4545, 1215}, {{15, 26}, 6210, 6210}, {{20, 35}, 6840, 8100}] do
      quiver =
        measured_dagger(physical: range)
        |> Map.merge(%{"item" => "base:Metadata/Items/Quivers/FourQuiver1", "required_level" => 75})

      attack = fn bow ->
        load(shadow([]), "SkillGemLightningArrow", %{"main1" => bow, "off1" => quiver, "boots" => boots})
      end

      assert {:ok, result} = Combat.compare(attack.(ordinary), attack.(widow), :change, params)
      assert result.left.accountable and result.right.accountable
      assert result.left.output.contacts == 36 and result.right.output.contacts == 36
      assert_in_delta result.left.output.direct, left, 0.0001
      assert_in_delta result.right.output.direct, right, 0.0001
    end
  end

  test "Ming’s Heart changes actual poison and Life together while an absent gain remains uncertain", %{dagger: knife} do
    attack = fn ring ->
      items = if ring, do: %{"main1" => knife, "ring1" => ring}, else: %{"main1" => knife}
      load(shadow([]), "SkillGemViperStrike", items)
    end

    base = attack.(nil)
    improved = attack.(item("unique:169", %{"extra_chaos" => 35, "chaos" => 10}))
    assert {:ok, result} = Combat.compare(base, improved, :change, %{"attack_ms" => "500", "target_chaos" => "0"})
    assert result.right.output.direct > result.left.output.direct

    assert improved.report.viper.hands |> hd() |> Map.fetch!(:stab) |> Map.fetch!(:opening) >
             hd(base.report.viper.hands).stab.opening

    assert improved.report.ratings.life < base.report.ratings.life
    refute compare(attack.(item("unique:169")), %{"attack_ms" => "500"}).right.accountable
  end

  test "a measured quiver can supply an element for the same skill and its synergies" do
    bow = measured_dagger(chaos: {6, 9}) |> Map.merge(item("unique:214", %{"quiver_effect" => 200}))

    quiver =
      measured_dagger(physical: {1, 3}, fire: {2, 4})
      |> Map.put("item", "base:Metadata/Items/Quivers/FourQuiver1")
      |> Map.put("required_level", 1)

    ctx = load(shadow([]), "SkillGemLightningArrow", %{"main1" => bow, "off1" => quiver})
    assert [{_, types}] = Context.fitted_hits(ctx, ctx.skills["LightningArrowPlayer"])
    assert Enum.sort(types) == ~w(chaos fire lightning physical)
    off = load(shadow([]), "SkillGemLightningArrow", %{"main1" => bow, "off1" => Map.delete(quiver, "required_level")})
    assert [{_, ["chaos"]}] = Context.fitted_hits(off, off.skills["LightningArrowPlayer"])
  end

  test "an observed single hit already includes the quiver and ring rolls" do
    quiver = item("base:Metadata/Items/Quivers/FourQuiver1") |> Map.put("required_level", 1)
    items = %{"main1" => item("unique:214"), "off1" => quiver}

    for equipment <- [items, Map.put(items, "ring1", item("unique:169"))] do
      ctx = load(shadow([]), "SkillGemLightningArrow", equipment)
      attack = compare(ctx, %{"hit_left" => "100", "attack_ms" => "500"}).right
      assert attack.model == :observed
      assert attack.accountable
      refute Enum.any?(attack.issues, &String.contains?(&1, "missing rolls"))
      refute compare(ctx, %{"attack_ms" => "500"}).right.accountable
    end
  end

  test "a quiver supplies confirmed fire on an unmeasured bow without inventing a weapon range" do
    quiver =
      measured_dagger(fire: {3, 5})
      |> Map.merge(item("base:Metadata/Items/Quivers/FourQuiver2"))
      |> Map.put("required_level", 8)

    ctx = load(shadow([]), "SkillGemLightningArrow", %{"main1" => item("unique:214"), "off1" => quiver})
    assert [{_, types}] = Context.fitted_hits(ctx, ctx.skills["LightningArrowPlayer"])
    assert Enum.sort(types) == ~w(fire lightning physical)
    assert Yap.Calculations.Synergies.Links.effects(ctx.input).other_elements
    assert ctx.items["main1"].damage == %{}
    refute compare(ctx).right.accountable
    before_level = put_in(ctx.input.equipment.level, 5)
    refute Yap.Calculations.Synergies.Links.effects(before_level.input).other_elements
  end

  test "Embitter redirects Ming’s Heart and other gains once without moving existing chaos" do
    item = item("unique:169", %{"extra_chaos" => 40, "chaos" => 8})

    for ranges <- [[fire: {100, 100}], [chaos: {25, 25}, fire: {75, 75}]] do
      equipped = %{"main1" => measured_dagger(ranges), "ring1" => item}
      ctx = load(shadow([]), "SkillGemViperStrike", equipped, links: ["SupportGemEmbitter"])
      assert [{_, types}] = Context.fitted_hits(ctx, ctx.skills["ViperStrikePlayer"])
      assert "cold" in types
      assert %{status: :calculated, unverified: 0, hands: [%{stab: stab}]} = ctx.report.viper
      assert stab.by_type["cold"] > 0
      assert_in_delta stab.by_type["cold"], stab.total * 40 / 140, 0.0001
      assert stab.opening > 0 == Keyword.has_key?(ranges, :chaos)
      assert Map.get(stab.by_type, "chaos", 0) > 0 == Keyword.has_key?(ranges, :chaos)

      dir = %{
        equipment_plan: %{
          set: "1",
          host: "SkillGemViperStrike",
          targets: [%{id: "unique:169", role: :extra_chaos, slots: ["ring1"]}]
        }
      }

      setup = %{direction: dir, skills: ctx.rows}

      assert {:error, :equipment} ==
               Yap.Explore.CharacterPlan.EquipmentPlans.verify(setup, ctx.input, ctx.report, ctx.gems, %{
                 scenario: :boss
               })
    end
  end

  test "cold gains need no Ming’s Heart roll for ordinary poison unless elemental hits can contribute" do
    for {ranges, gloves, status} <- [
          {[fire: {100, 100}], %{}, :damage},
          {[physical: {100, 100}], %{}, :known},
          {[fire: {100, 100}], %{"gloves" => item("unique:97")}, :partial}
        ] do
      items = Map.merge(gloves, %{"main1" => measured_dagger(ranges), "ring1" => item("unique:169")})
      ctx = load(shadow([]), "SkillGemViperStrike", items, links: ["SupportGemEmbitter"])
      assert Yap.Calculations.Target.measure(ctx.report, :viper_opening).status == status
      refute compare(ctx, %{"attack_ms" => "500"}).right.accountable
    end
  end

  test "a measured Primed Quiver changes attack timing and a missing speed or scale keeps it uncertain", %{tree: tree} do
    alias Yap.Calculations.Combat.Speed

    load_bow = fn bow_roll, speed ->
      bow = measured_dagger(physical: {6, 9}) |> Map.merge(item("unique:214", bow_roll))
      quiver = item("base:Metadata/Items/Quivers/FourQuiver8", speed) |> Map.put("required_level", 51)
      load(shadow([]), "SkillGemLightningArrow", %{"main1" => bow, "off1" => quiver})
    end

    scale = %{"quiver_effect" => 200}
    refute Speed.known?(load_bow.(scale, %{}))
    refute Speed.known?(load_bow.(%{}, %{"attack_speed" => 8}))
    ready = load_bow.(scale, %{"attack_speed" => 8})
    assert Speed.known?(ready)
    assert Speed.bonus(ready) == 24
    assert Speed.bonus(add(ready, tree, ["30132"])) == 25
    assert Speed.default_interval(ready, hd(Context.ordered_skills(ready))) == 403

    prices =
      Combat.Passives.equipped(Combat.Attack.select(ready, "SkillGemLightningArrow"), %{
        kind: :direct,
        wait: 0,
        inputs: %{}
      })

    assert Map.get(prices, :quiver_effect, 0) > 0
  end

  test "combat search values a quiver effect increase at the rounded damage actually gained" do
    bow = measured_dagger(physical: {6, 9}) |> Map.merge(item("unique:214", %{"quiver_effect" => 200}))

    quiver =
      measured_dagger(physical: {10, 20})
      |> Map.merge(item("base:Metadata/Items/Quivers/FourQuiver1"))
      |> Map.put("required_level", 1)

    for {items, positive} <- [{%{"main1" => bow, "off1" => quiver}, true}, {%{"main1" => bow}, false}] do
      ctx = load(shadow([]), "SkillGemLightningArrow", items)
      attack = Combat.Attack.select(ctx, "SkillGemLightningArrow")
      prices = Combat.Passives.equipped(attack, %{kind: :direct, wait: 0, inputs: %{}})
      assert prices.attack_damage > 0
      assert Map.get(prices, :quiver_effect, 0) > 0 == positive
    end
  end

  test "a changed unknown quiver multiplier cannot supply a precise Spirit difference" do
    alias Yap.Calculations.Combat.Reservations

    supply = fn id, n ->
      quiver = item("base:Metadata/Items/Quivers/FourQuiver3", %{"spirit" => n}) |> Map.put("required_level", 16)
      load(shadow([]), "SkillGemLightningArrow", %{"main1" => item(id), "off1" => quiver}) |> Reservations.supply()
    end

    before = supply.("unique:214", 10)
    assert Reservations.allowance(100, before, before) == 100
    assert Reservations.allowance(100, before, supply.("unique:214", 20)) == :unknown

    assert Reservations.allowance(100, before, supply.("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1", 10)) ==
             :unknown
  end

  test "a blank gain matters only on the particular strikes still priced from the weapon", %{monk: monk, dagger: dagger} do
    equipped = %{"main1" => dagger, "ring1" => item("unique:169")}
    skills = ~w(SkillGemWhirlingBlades SkillGemBladeVortex)
    observed = %{"hit_left" => "100", "blade_hit" => "100", "blade_source" => "observed", "attack_ms" => "500"}
    ctx = load(monk, skills, equipped)
    result = compare(ctx, observed).right
    assert result.output.blade_contacts > 0
    assert result.accountable

    [main, blade] = ctx.rows
    linked = [%{main | "supports" => ["SupportGemBrutalityThree"]}, blade]

    {:ok, input} =
      Calculations.prepare(Map.put(monk, "skills", linked), Gear.latest()["1.0.1"],
        equipment: %{level: 100, items: equipped}
      )

    mixed = Context.build(input, Calculations.evaluate(input), linked, ctx.gems, [])
    result = compare(mixed, %{observed | "blade_source" => "weapon"}).right
    assert result.output.blade_contacts > 0
    refute result.accountable
    assert Enum.any?(result.issues, &String.contains?(&1, "missing rolls"))

    no_blades = Map.merge(observed, %{"scenario" => "packs", "blade_ms" => "5000", "blade_source" => "weapon"})
    short = compare(mixed, no_blades).right
    assert short.output.blade_contacts == 0
    refute Enum.any?(short.issues, &String.contains?(&1, "missing rolls"))
    assert short.accountable
  end

  test "a bow skill damage affix affects the arrow once, including the value of more quiver effect", %{tree: tree} do
    bow = measured_dagger(physical: {40, 60}) |> Map.merge(item("unique:214", %{"quiver_effect" => 200}))

    arrow = fn key, rolls ->
      quiver = item("base:Metadata/Items/Quivers/FourQuiver3", rolls) |> Map.put("required_level", 36)
      load(shadow([]), key, %{"main1" => bow, "off1" => quiver})
    end

    for gem <- ~w(SkillGemLightningArrow SkillGemIceShot) do
      bare = arrow.(gem, %{})
      scaled = arrow.(gem, %{"bow_skill_damage" => 25})
      inputs = %{"attack_ms" => "500", "target_armour" => "0", "target_elemental" => "0"}
      before = compare(bare, inputs).right.output.direct
      assert before > 0
      assert_in_delta compare(scaled, inputs).right.output.direct, before * 1.75, 0.0001
      assert_in_delta compare(add(scaled, tree, ["30132"]), inputs).right.output.direct, before * 1.8, 0.0001

      prices = Combat.Passives.equipped(Combat.Attack.select(scaled, gem), %{kind: :direct, wait: 0, inputs: %{}})
      assert prices.quiver_effect > 0
    end
  end

  test "an unknown extra gain marks affected hand comparisons partial without changing poison duration", %{
    dagger: knife
  } do
    alias Yap.Calculations.Difference

    report = fn rolls, links, more ->
      items = Map.merge(more, %{"main1" => knife, "ring1" => item("unique:169", rolls)})
      load(shadow([]), "SkillGemViperStrike", items, links: links).report
    end

    for {links, more} <- [{[], %{}}, {["SupportGemEmbitter"], %{"gloves" => item("unique:97")}}] do
      known = report.(%{"extra_chaos" => 30, "chaos" => 8}, links, more)
      blank = report.(%{"chaos" => 8}, links, more)
      changes = Difference.between(Difference.snapshot(known), blank).calculated

      for part <- [:stab, :burst] do
        assert {old, {value, :partial}} = changes[{:main, part, :opening}]
        assert is_number(old) and old > value
      end

      assert Difference.snapshot(blank).calculated.duration == known.viper.duration
    end

    redirected = report.(%{}, ["SupportGemEmbitter"], %{})
    assert is_number(Difference.snapshot(redirected).calculated[{:main, :stab, :opening}])
  end

  test "a surviving gained hit can power a spell even when its base element is blocked" do
    alias Yap.Calculations.SkillRole
    alias Yap.Explore.CharacterPlan.EquipmentPlans

    items = %{"main1" => item("unique:336"), "ring1" => item("unique:169", %{"extra_chaos" => 35, "chaos" => 8})}
    plan = %{set: "1", host: "SkillGemSpark", targets: [%{id: "unique:169", role: :extra_chaos, slots: ["ring1"]}]}

    for {links, hits} <- [{[], ["chaos"]}, {["SupportGemEmbitter"], []}, {["SupportGemBrutalityThree"], []}] do
      ctx = load(shadow([]), plan.host, items, links: links)
      assert ctx.report.blocked == %{}
      row = hd(Context.ordered_skills(ctx))
      assert [{_, ^hits}] = Context.fitted_hits(ctx, row)
      setup = %{direction: %{equipment_plan: plan}, skills: ctx.rows}
      result = EquipmentPlans.verify(setup, ctx.input, ctx.report, ctx.gems, %{scenario: :boss})
      blocked = SkillRole.blocked_spell(ctx.input, hd(ctx.input.skills), ctx.totals)

      if hits == [] do
        assert {:error, :equipment} = result
        assert blocked == :elemental
      else
        assert {:ok, nil} = result
        refute blocked
        refute SkillRole.spell_hit?(plan.host, row.effects, %{"supported_skill_is_triggered" => 1}, ctx.totals)
      end
    end
  end

  test "Falcon Technique prices Dexterity from a scaled quiver at its actual speed breakpoint", %{tree: tree} do
    alias Yap.Calculations.Combat.Speed

    arrow = fn rolls, dex ->
      bow = measured_dagger(physical: {6, 9}) |> Map.merge(item("unique:214", rolls))
      quiver = item("base:Metadata/Items/Quivers/FourQuiver3", %{"dex" => dex}) |> Map.put("required_level", 16)
      load(shadow([]), "SkillGemLightningArrow", %{"main1" => bow, "off1" => quiver})
    end

    for {amount, expected} <- [{15, 0}, {16, 1}] do
      base = add(arrow.(%{"quiver_effect" => 200}, amount), tree, ["31172"])
      trial = add(base, tree, ["30132"])
      attack = Combat.Attack.select(base, "SkillGemLightningArrow")
      assert Speed.known?(base)
      assert Speed.bonus(trial, attack.row) - Speed.bonus(base, attack.row) == expected
      prices = Combat.Passives.equipped(attack, %{kind: :direct, wait: 0, inputs: %{}})
      assert Map.get(prices, :quiver_effect, 0) == round(prices.attack_speed * expected / 20)
    end
  end

  test "an uncertain quiver multiplier only obscures Dexterity speed when it can matter", %{tree: tree} do
    alias Yap.Calculations.Combat.Speed
    bow = measured_dagger(physical: {6, 9}) |> Map.merge(item("unique:214"))

    equipped = fn dex ->
      quiver = item("base:Metadata/Items/Quivers/FourQuiver3", %{"dex" => dex}) |> Map.put("required_level", 16)
      load(shadow([]), "SkillGemLightningArrow", %{"main1" => bow, "off1" => quiver})
    end

    ctx = equipped.(35)
    assert Speed.known?(ctx)
    refute Speed.known?(add(ctx, tree, ["31172"]))
    assert Speed.known?(add(equipped.(250), tree, ["31172"]))
  end

  test "a converted Fireball keeps gains without converting them a second time", %{tree: tree} do
    alias Yap.Calculations.SkillRole

    ring = %{"ring1" => item("unique:169", %{"extra_chaos" => 35, "chaos" => 8})}

    for {items, links, expected} <- [
          {%{}, ["SupportGemEmbitter"], ["chaos"]},
          {ring, ["SupportGemEmbitter"], ["chaos", "cold"]},
          {ring, ["SupportGemBrutality"], ["chaos", "physical"]},
          {ring, ["SupportGemBrutalityThree"], []}
        ] do
      ctx = load(shadow([]), "SkillGemFireball", items, links: links) |> add(tree, ["42680"])
      row = hd(Context.ordered_skills(ctx))
      assert [{_, hits}] = Context.fitted_hits(ctx, row)
      assert Enum.sort(hits) == expected
      assert SkillRole.critical_spell?(ctx.input, ctx.totals, :elemental) == "cold" in expected
      assert SkillRole.physical_hit?(ctx.input, ctx.totals) == "physical" in expected

      only_fire = Map.put(ctx.totals, :only_fire, 1)
      refute SkillRole.spell_hit?(row.key, row.effects, row.checked.stats, only_fire)
    end
  end

  test "a physical gain can supply a spell hit without a physical base" do
    alias Yap.Calculations.SkillRole

    spark = load(shadow([]), "SkillGemSpark", %{})
    refute SkillRole.physical_hit?(spark.input, spark.totals)
    linked = load(shadow([]), "SkillGemSpark", %{}, links: ["SupportGemBrutality"])
    assert [{_, hits}] = Context.fitted_hits(linked, hd(Context.ordered_skills(linked)))
    assert "physical" in hits
    assert SkillRole.physical_hit?(linked.input, linked.totals)
    refute SkillRole.physical_hit?(linked.input, Map.put(linked.totals, :only_fire, 1))
  end

  test "an unmeasured chaos gain makes an elemental stab conditional unless redirected" do
    alias Yap.Calculations.Interactions.Poison
    alias Yap.Calculations.Synergies.Hit

    for {ring, links, expected} <- [
          {item("unique:169"), [], :unknown},
          {item("unique:169", %{"extra_chaos" => 35}), [], :eligible},
          {item("unique:169"), ["SupportGemEmbitter"], :ineligible}
        ] do
      items = %{"main1" => measured_dagger(fire: {20, 35}), "ring1" => ring}
      ctx = load(shadow([]), "SkillGemViperStrike", items, links: links)
      assert [^expected] = Hit.poison_hands(ctx.input, ctx.report, ctx.skills["ViperStrikePlayer"].checked, ctx.totals)
      projection = Poison.evaluate(ctx, %{stabs: 2})
      assert projection.summary =~ "if eligible" == (expected == :unknown)
      assert projection.facts[:status] == :unavailable == (expected == :ineligible)
    end
  end

  test "Plaguefinger can use a redirected gain even after the base lightning converts to chaos" do
    alias Yap.Explore.CharacterPlan.EquipmentPlans

    bow = Map.put(measured_dagger(physical: {20, 35}, lightning: {1, 400}), "item", "unique:345")

    gear = %{
      "main1" => bow,
      "ring1" => item("unique:169", %{"extra_chaos" => 35}),
      "gloves" => item("unique:97"),
      "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 200, "str" => 100})
    }

    plan = %{
      set: "1",
      host: "SkillGemLightningArrow",
      targets: [%{id: "unique:97", role: :elemental_poison, slots: ["gloves"]}]
    }

    for {items, links, allowed} <- [
          {gear, [], false},
          {gear, ["SupportGemEmbitter"], true},
          {Map.delete(gear, "ring1"), ["SupportGemEmbitter"], false}
        ] do
      ctx = load(shadow([]), plan.host, items, links: links)
      assert ctx.report.blocked == %{}
      row = hd(Context.ordered_skills(ctx))
      assert [{_, hits}] = Context.fitted_hits(ctx, row)
      assert "cold" in hits == allowed

      setup = %{direction: %{equipment_plan: plan}, skills: ctx.rows}
      result = EquipmentPlans.verify(setup, ctx.input, ctx.report, ctx.gems, %{scenario: :boss})
      assert result == if(allowed, do: {:ok, nil}, else: {:error, :equipment})
    end
  end
end
