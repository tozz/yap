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
end
