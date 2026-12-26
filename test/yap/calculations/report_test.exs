defmodule Yap.Calculations.ReportTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear}
  alias Yap.Calculations.{Equipment, Profiles, Requirements, Rules}
  import Yap.ExploreFixtures

  defp prepare(plan, items, level \\ 100) do
    Calculations.prepare(plan, Gear.latest()["1.0.1"], equipment: %{level: level, items: items})
  end

  defp evaluate(plan, items, level \\ 100) do
    assert {:ok, input} = prepare(plan, items, level)
    Calculations.evaluate(input)
  end

  test "the pinned skill, conditional passives and linked support keep independent scopes" do
    report = evaluate(shadow(), %{"main1" => item(dagger()), "gloves" => item("unique:83", %{"poison_chance" => 22})})
    assert report.blocked == %{}
    assert report.totals.faster == 30
    assert report.totals.reapply == 50
    assert report.totals.wither == 10
    assert report.totals.attack_damage == 10
    assert report.totals.poison_chance == 22
    assert report.poison.blocked_extra == 1
    assert [%{weapon: :matched, parts: [stab, burst], supports: [deadly]}] = report.skills
    assert %{more: 120, triggered: false, poison: true} = stab
    assert %{more: 200, triggered: true, poison: true} = burst
    assert %{more: 100, hit: -30} = deadly
    assert report.coverage.items["gloves"].missing == ["Chaos resistance (%)"]
    assert Enum.any?(report.interactions, &String.contains?(&1, "Extra ordinary"))
    refute Map.has_key?(report, :dps)
  end

  test "absent numeric replacements stay unknown when the text changes" do
    assert {:ok, input} = prepare(shadow(), %{})
    assert "10364" not in Calculations.evaluate(input).coverage.passives
    changed = put_in(input.passives["10364"].text, ["40% increased Attack Damage"])
    assert "10364" in Calculations.evaluate(changed).coverage.passives
    refute Calculations.evaluate(changed).totals[:attack_damage]
    assert [%{weapon: :missing}] = Calculations.evaluate(input).skills
  end

  test "reviewed Shadow speed and defence lines follow the effective identity and text" do
    plan = shadow(~w(10364 42857 20024 44223 49220 52980))
    {:ok, input} = prepare(plan, %{})
    report = Calculations.evaluate(input)
    assert report.totals.skill_speed == 8
    assert report.totals.shield == 5
    assert report.totals.evasion == 8
    changed = put_in(input.passives["49220"].text, ["8% increased Poison Duration"])
    refute Calculations.evaluate(changed).totals[:skill_speed]
    changed = put_in(input.passives["52980"].hash, 1)
    refute Calculations.evaluate(changed).totals[:evasion]
  end

  test "signed and combined modifiers share a total and replacements use the right class on both releases" do
    for version <- Yap.Trees.versions() do
      {:ok, tree} = Yap.Trees.fetch(version.revision)
      {:ok, gear} = Gear.fetch(Gear.latest()[Yap.GameData.patch(tree.version)])

      for {class, keys, stat, amount} <- [
            {"Shadow", ~w(65437 30634), :evasion_percent, 30},
            {"Shadow", ~w(12174 27262), :poison, 16},
            {"Shadow", ~w(46182 54148), :duration, 30},
            {"Shadow", ~w(55 54148), :faster, 12},
            {"Shadow", ~w(3215 3894), :mana_percent, -7},
            {"Warrior", ~w(21081 32354), :armour_percent, 32},
            {"Witch", ~w(51335), :physical_damage, 20},
            {"Monk", ~w(62984), :evasion_percent, 24},
            {"Mercenary", ~w(38779 44836), :evasion_percent, 32},
            {"Duelist", ~w(34061 38057), :armour_percent, 24},
            {"Druid", ~w(5777 44951), :armour_percent, 28}
          ] do
        allocated = Map.new(keys, &{&1, true})
        {passives, _} = Yap.Calculations.Passives.resolve(tree, gear, tree.classes[class], nil, allocated)
        {known, _, _} = Rules.passives(%{passives: passives, gear: gear, class: class})
        assert {class, keys, known[stat]} == {class, keys, amount}
      end
    end
  end

  test "a spear can be equipped but cannot deliver Viper Strike" do
    r = evaluate(shadow(), %{"main1" => item("unique:336")})
    assert [%{weapon: :missing, requires: ["Dagger"]}] = r.skills
    assert r.totals.necrotic_weapon == 1
    assert r.blocked == %{}
  end

  test "damage restrictions apply to the destination of gains and to conditional personal damage" do
    fire = Rules.blockers(%{only_fire: 1})
    weapon = Rules.blockers(%{no_elemental_damage: 1})
    both = Rules.blockers(%{only_fire: 1, no_elemental_damage: 1})

    for key <- ~w(extra_fire physical_as_fire elemental_as_fire)a do
      refute fire[key]
      assert weapon[key]
    end

    for key <- ~w(extra_physical extra_chaos physical_as_chaos attack_as_chaos)a do
      assert fire[key]
      refute weapon[key]
    end

    for key <- ~w(extra_cold elemental_as_cold lightning_as_cold extra_lightning elemental_as_lightning
                  physical_as_lightning cold_as_lightning)a do
      assert fire[key]
      assert weapon[key]
    end

    for key <- ~w(area_damage attack_area_damage dagger_damage one_handed_damage one_handed_melee_damage
                  dual_attack_damage)a do
      refute fire[key]
      refute weapon[key]
      assert both[key]
    end
  end

  test "Eldritch Battery leaves shield scaling useful only when converted life supplies a base" do
    for {modifiers, expected} <- [
          {%{life_to_shield: 5, fixed_life: 1}, 0},
          {%{life_to_shield: 40, fixed_life: 1}, 0},
          {%{life_to_shield: 50, fixed_life: 1}, 6},
          {%{life_to_shield: 40}, 1659},
          {%{life_to_shield: 40, no_shield: 1}, 0}
        ] do
      stats = Map.merge(%{shield_to_mana: 1, shield: 109, shield_percent: 453}, modifiers)
      ratings = Yap.Calculations.Character.ratings(60, %{"str" => 7, "int" => 11, "dex" => 11}, stats)
      blocked = Rules.blockers(stats)
      assert ratings.shield == expected
      assert blocked[:shield]
      assert Map.has_key?(blocked, :shield_percent) == (expected == 0)
    end
  end

  test "Ghostwrithe's fixed conversion is verified separately from its rolls and requirements" do
    body = item("unique:18", %{"shield" => 109, "chaos" => 32, "str" => 0, "life" => 0})
    assert {:ok, input} = prepare(shadow([]), %{"body" => body}, 60)
    report = Calculations.evaluate(input)
    assert %{value: 35, status: :verified} = report.metrics.life_to_shield
    assert report.ratings.status.life == :known
    assert report.metrics.shield.status == :provisional
    assert report.metrics.chaos.status == :provisional

    uncertain = put_in(input.equipment.items["body"].requirements, %{level: nil})
    report = Calculations.evaluate(uncertain)
    assert report.metrics.life_to_shield.status == :provisional
    assert report.ratings.status.life == :provisional
  end

  test "numeric attributes on class overrides unlock equipment without guessing other effects" do
    plan = shadow(~w(10364 42857 20024 44223 49220))
    result = evaluate(plan, %{"main1" => item("unique:443")})
    assert result.attributes == %{str: 7, dex: 16, int: 16}
    assert result.blocked == %{}
    assert result.totals.distinct_companions == 1
    assert result.metrics.int.sources |> Enum.map(& &1.source.name) == ["Nimble Hands"]
    assert "49220" in result.coverage.passives

    assert evaluate(plan, %{"main1" => item("unique:443", %{"all" => 6})}).attributes ==
             %{str: 13, dex: 22, int: 22}
  end

  test "matches the tree's numeric attribute fields once on both releases" do
    for version <- Yap.Trees.versions() do
      {:ok, tree} = Yap.Trees.fetch(version.revision)
      {:ok, gear} = Gear.fetch(Gear.latest()[Yap.GameData.patch(tree.version)])

      for {name, character} <- tree.classes,
          {key, node} <- Map.merge(tree.nodes, character["overrides"]),
          Enum.any?(~w(str dex int), &((node[&1] || 0) != 0)) do
        {passives, _} = Yap.Calculations.Passives.resolve(tree, gear, character, nil, %{key => true})
        {known, _, _} = Rules.passives(%{passives: passives, gear: gear, class: name})

        for stat <- [:str, :dex, :int] do
          assert {name, key, stat, Map.get(known, stat, 0)} == {name, key, stat, node[to_string(stat)] || 0}
        end
      end
    end
  end

  test "a reviewed unique requires its identity and effects in a reviewed snapshot" do
    {:ok, gear} = Gear.fetch(Gear.latest()["1.0.1"])
    assert {:ok, %{flags: flags}} = Equipment.describe(gear, "unique:97")
    assert :all_hit_damage in flags and :no_elemental_ailments in flags

    for changed <- [
          put_in(gear["uniques"]["97"]["effects"], []),
          put_in(gear["uniques"]["97"]["visual_id"], "Other"),
          Map.put(gear, "patch", "1.1.0")
        ] do
      assert {:ok, %{flags: []}} = Equipment.describe(changed, "unique:97")
    end
  end

  test "gear cannot activate itself or mutually dependent bonuses" do
    dagger = item(dagger() <> "1", %{"int" => 33, "dex" => 51, "life" => 45})
    gloves = item("unique:83")
    first = evaluate(shadow([]), %{"main1" => dagger, "gloves" => gloves})
    assert first.attributes == %{int: 11, str: 7, dex: 11}
    assert map_size(first.blocked) == 2
    refute first.totals[:life]
    ring = item(ring(), %{"dex" => 51, "int" => 33})
    unlocked = evaluate(shadow([]), %{"main1" => dagger, "gloves" => gloves, "ring1" => ring})
    assert unlocked.totals.life == 45
    assert unlocked.blocked == %{}
    assert unlocked.attributes == %{int: 77, str: 7, dex: 113}
    assert unlocked.coverage.items["ring1"].unknown_requirements
    pair = evaluate(shadow([]), %{"main1" => dagger, "off1" => dagger})
    assert map_size(pair.blocked) == 2
  end

  test "level, hand occupancy, item slots and roll ranges are independent checks" do
    r = evaluate(shadow(), %{"gloves" => item("unique:83", %{"chaos" => 8})}, 5)
    assert r.blocked["gloves"] == ["Level 33 required."]
    refute r.totals[:chaos]

    for entry <- [
          item("unique:83", %{"chaos" => 18}),
          item("unique:97", %{"poison" => 500}),
          item("unique:443"),
          item("type:Gloves"),
          item("unique:missing"),
          item(nil)
        ] do
      assert {:error, :invalid} = prepare(shadow(), %{"gloves" => entry})
    end

    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1")
    quiver = item("base:Metadata/Items/Quivers/FourQuiver1")
    assert evaluate(shadow(), %{"main1" => bow, "off1" => quiver}).blocked == %{}
    assert evaluate(shadow(), %{"main1" => bow, "off1" => item(dagger())}).blocked["off1"]
    assert evaluate(shadow(), %{"main1" => item(dagger()), "off1" => quiver}).blocked["off1"]
  end

  test "attribute increases scale flat bonuses and additional attributes once" do
    assert Rules.attributes(%{"str" => 10, "dex" => 10, "int" => 10}, %{all: 5, dex: 5, dex_percent: 10}) ==
             %{str: 15, dex: 22, int: 15}
  end

  test "Intelligence can cover both dagger requirements with its own attribute scaling" do
    knife = item("base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger4")
    assert {:ok, input} = prepare(shadow([]), %{"main1" => knife})
    bonuses = %{int_for_dex: 1, int_percent: 20}
    {totals, _, blocked, _} = Requirements.equip(input, bonuses)
    assert Requirements.shortfalls(input, totals, blocked) == [%{dex: 10, int: 3}, %{int: 7}]
    {_, _, blocked, _} = Requirements.equip(input, Map.put(bonuses, :int, 6))
    assert blocked["main1"]
    {_, _, blocked, _} = Requirements.equip(input, Map.put(bonuses, :int, 7))
    assert blocked == %{}
  end

  test "a mixed martial pair cannot grant off-hand bonuses" do
    sword = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSwords/FourOneHandSword1", %{"life" => 35})

    for {main, off} <- [{item(dagger()), sword}, {sword, item(dagger())}] do
      result = evaluate(shadow([]), %{"main1" => main, "off1" => off})
      assert result.blocked["off1"]
      assert result.totals[:life] == main["rolls"]["life"]
    end
  end

  test "Mystic Attunement scales jewellery before checking dependent items and reduced Spirit" do
    plan =
      Map.merge(shadow([]), %{
        "class" => "Huntress",
        "ascendancy" => "Huntress3",
        "allocated" => Map.new(~w(42017 34785 3223 7068), &{&1, true})
      })

    ring = item(ring(), %{"dex" => 24, "life" => 20})
    body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"life" => 20, "spirit" => 120})
    result = evaluate(plan, %{"ring1" => ring, "body" => body, "gloves" => item("unique:83")})
    assert result.attributes.dex == 46
    assert result.totals.life == 45
    assert result.totals.spirit == 90
    refute result.blocked["gloves"]
    assert result.coverage.items["gloves"].unknown_requirements

    assert %{life: 24} =
             Rules.item(%{slot: "off1", type: "Quiver", values: %{life: 20}, flags: []}, %{quiver_effect: 20})
  end

  test "Sylvan's Effigy counts its displayed Spirit once, keeping a missing total unknown" do
    body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 5, "spirit" => 30})
    blank = evaluate(shadow([]), %{"body" => body, "main1" => item("unique:443")})
    assert %{status: :partial, value: 30, unknown: ["main1"]} = blank.metrics.spirit
    assert blank.totals.distinct_companions == 1
    measured = evaluate(shadow([]), %{"body" => body, "main1" => item("unique:443", %{"spirit" => 162})})
    assert %{status: :verified, value: 192} = measured.metrics.spirit
    assert {{30, :partial}, {192, :verified}} = Yap.Calculations.Difference.between(blank, measured).metrics.spirit
  end

  test "Embrace the Night overrides known Spirit and removes uncertainty from blank rolls" do
    plan = shadow(~w(11604 13411 14793 16387 17088 24647 31765 44343 51741 52980 55276 56045 5702 57821))
    body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"spirit" => 80})
    gear = %{"body" => body, "main1" => item(dagger())}
    before = evaluate(update_in(plan["allocated"], &Map.delete(&1, "14793")), gear)
    after_node = evaluate(plan, gear)
    assert before.metrics.spirit.value == 80

    assert %{value: 0, status: :verified, sources: [%{source: %{name: "Embrace the Night"}}]} =
             after_node.metrics.spirit

    assert :spirit not in after_node.coverage.items["main1"].unknown
    assert Enum.any?(after_node.interactions, &String.contains?(&1, "Nightguard"))
  end

  test "ignored equipment rolls cannot leave a valid bonus partial" do
    monk = Map.put(shadow([]), "class", "Monk")
    grace = Map.merge(monk, %{"ascendancy" => "Monk2", "allocated" => %{"23415" => true, "8143" => true}})
    report = evaluate(grace, %{"main1" => item(dagger())})
    assert :spirit not in report.coverage.items["main1"].unknown
    refute report.metrics[:spirit]

    wraps = Map.merge(monk, %{"ascendancy" => "Monk1", "allocated" => %{"52295" => true, "39595" => true}})
    gear = %{"main1" => item(dagger(), %{"chaos" => 10}), "gloves" => item("unique:83")}
    report = evaluate(wraps, gear)
    assert report.coverage.items["gloves"].transformed
    assert report.coverage.items["gloves"].missing == []
    assert %{status: :verified, value: 10} = report.metrics.chaos
    refute report.metrics[:extra_poison]
  end

  test "an off-hand sceptre cannot use its own bonuses to enable a disabled main weapon" do
    weapon = item("base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger11")

    sceptre =
      item("base:Metadata/Items/Weapons/OneHandWeapons/Sceptres/FourSceptre1", %{
        "spirit" => 120,
        "dex" => 65,
        "int" => 44
      })

    blocked = evaluate(shadow([]), %{"main1" => weapon, "off1" => sceptre})
    assert blocked.blocked["main1"]
    assert blocked.blocked["off1"]
    refute blocked.totals[:spirit]
    assert evaluate(shadow([]), %{"main1" => item(dagger()), "off1" => sceptre}).totals.spirit == 120
  end

  test "provisional gear cannot invalidate an independent weapon match or prove a dual bonus" do
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1")
    quiver = item("base:Metadata/Items/Quivers/FourQuiver1")
    plan = with_skill("PoisonBurstArrow")
    first = evaluate(plan, %{"main1" => bow})
    next = evaluate(plan, %{"main1" => bow, "off1" => quiver})
    assert [%{weapon: :matched}] = first.skills
    assert next.coverage.items["off1"].unknown_requirements
    assert next.skills == first.skills
    assert Yap.Calculations.Difference.between(first, next).skills == []

    hands = %{"main1" => item(dagger()), "off1" => item("unique:471")}
    viper = evaluate(shadow(), hands)
    assert [%{weapon: :matched}] = viper.skills
    refute Enum.any?(viper.interactions, &String.contains?(&1, "Each dagger"))
    assert [%{weapon: :unknown}] = evaluate(with_skill("Duplicity"), hands).skills
  end

  test "a provisional main weapon does not taint an independent shield or the gear it enables" do
    shield = item("base:Metadata/Items/Armours/Shields/FourShieldStr1", %{"dex" => 40})
    gear = %{"off1" => shield, "gloves" => item("unique:83")}
    plan = with_skill("ShieldCharge")
    before = evaluate(plan, gear)
    after_dagger = evaluate(plan, Map.put(gear, "main1", item("unique:471")))

    assert after_dagger.coverage.items["main1"].unknown_requirements
    refute after_dagger.coverage.items["off1"].unknown_requirements
    assert [%{weapon: :matched}] = after_dagger.skills
    assert after_dagger.skills == before.skills
    assert after_dagger.metrics.extra_poison.status == :verified
  end

  test "known capabilities stay independent from rolls and hold their source" do
    r = evaluate(shadow(), %{"gloves" => item("unique:83")})

    assert %{status: :blocked, value: 1, sources: [%{source: %{key: "gloves", name: "Snakebite"}}]} =
             r.metrics.extra_poison

    assert %{status: :unknown, value: nil} = r.metrics.chaos
    assert %{status: :conditional, sources: [%{source: %{name: "Instilled Venom"}}]} = r.metrics.wither
    assert r.metrics.faster.status == :verified
    assert r.metrics.reapply.status == :conditional
    assert length(r.coverage.items["gloves"].outside) == 2

    for patch <- ["1.0.0", "1.0.1"] do
      {:ok, gear} = Gear.fetch(Gear.latest()[patch])
      assert Profiles.pending(gear) == []
      {id, _} = Enum.find(gear["uniques"], fn {_, u} -> u["name"] == "Snakebite" end)
      update = update_in(gear["uniques"][id]["effects"], &["Changes how Poison works" | &1])
      assert Profiles.pending(update) == ["Snakebite"]
    end
  end

  test "known increased magnitude depends on whether the target is already poisoned" do
    {:ok, input} = prepare(shadow(), %{})
    {:ok, tree} = Yap.Trees.fetch(input.tree_revision)

    {nodes, []} =
      Yap.Calculations.Passives.resolve(tree, input.gear, tree.classes["Shadow"], "Shadow1", %{
        "42959" => true,
        "43677" => true,
        "63759" => true
      })

    output = Calculations.evaluate(%{input | passives: nodes})
    assert output.poison.opening_bonus == 65
    assert output.poison.repeat_bonus == 5
    refute output.poison.repeat_blocked
    assert output.metrics.maim.status == :conditional
    assert output.metrics.extra_poison.value == 1
  end

  test "equipment level respects an actual item's requirement and cannot bypass its base" do
    actual = Map.put(item(dagger(), %{"life" => 17}), "required_level", "45")
    blocked = evaluate(shadow(), %{"main1" => actual}, 44)
    assert blocked.blocked["main1"] == ["Level 45 required."]
    refute blocked.totals[:life]
    assert evaluate(shadow(), %{"main1" => actual}, 45).totals.life == 17
    assert {:error, :invalid} = prepare(shadow(), %{"gloves" => Map.put(item("unique:83"), "required_level", 7)})
  end

  test "a second weapon affects both skill eligibility and the scoped Viper Strike penalty" do
    sword = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSwords/FourOneHandSword1")
    one = %{"main1" => sword}
    both = Map.put(one, "off1", sword)

    for name <- ~w(GladiatorsProwess Cyclone) do
      plan = with_skill(name)
      first = evaluate(plan, one)
      second = evaluate(plan, both)
      assert [%{weapon: :missing}] = first.skills
      assert [%{weapon: :matched}] = second.skills
      assert [%{weapon: :matched}] = Yap.Calculations.Difference.between(first, second).skills
    end

    dagger = item(dagger())
    assert [%{weapon: :missing}] = evaluate(with_skill("Duplicity"), %{"main1" => dagger}).skills
    dual = %{"main1" => dagger, "off1" => dagger}
    assert [%{weapon: :matched}] = evaluate(with_skill("Duplicity"), dual).skills
    assert Enum.any?(evaluate(shadow(), dual).interactions, &String.contains?(&1, "30% less damage"))
    assert [%{name: "Grim Feast"}] = evaluate(with_skill("GrimFeast"), %{}).skills
    assert [%{name: "Skeletal Sniper"}] = evaluate(with_skill("SkeletalSniper"), %{}).skills
  end

  test "only proven equipment dependencies grant verified effects" do
    sleeve = item("unique:83", %{"poison_chance" => 22})
    active = evaluate(shadow([]), %{"gloves" => sleeve, "ring1" => item(ring(), %{"dex" => 31})})
    assert active.coverage.items["gloves"].unknown_requirements
    assert active.metrics.poison_chance.status == :provisional
    assert active.metrics.extra_poison.status == :provisional
    mace = item("unique:200", %{"spirit" => 50})
    r = evaluate(with_skill("MoltenBlast"), %{"main1" => mace, "ring1" => item(ring(), %{"str" => 54})})
    assert r.coverage.items["main1"].unknown_requirements
    assert r.metrics.spirit.status == :provisional
    assert [%{weapon: :unknown}] = r.skills
  end

  test "hand exceptions apply paired restrictions and the flat and final attribute modifiers are distinct" do
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1")
    wand = item("base:Metadata/Items/Weapons/OneHandWeapons/Wands/FourWand1", %{"life" => 30})
    assert {:ok, input} = prepare(shadow(), %{"main1" => bow, "off1" => wand})
    assert Calculations.evaluate(input).blocked["off1"]
    {values, _, %{}, _} = Requirements.equip(input, %{arcane_archery: 1})
    assert values.life == 15
    assert Rules.attributes(%{"str" => 11, "int" => 11, "dex" => 11}, %{str_percent: 6, final_attributes: -20}).str == 9
    {:ok, warrior} = prepare(with_skill("FlickerStrike"), %{})
    active = warrior.scaling[hd(warrior.skills).id]["effects"] |> hd() |> Map.fetch!("active_skill")
    assert {:matched, _} = Requirements.weapon(active, %{}, "1", %{hollow_palm: 1})

    {:ok, sleeves} = prepare(shadow(), %{"gloves" => item("unique:83", %{"poison_chance" => 23})})
    {totals, _, _, _} = Requirements.equip(sleeves, %{hand_wraps: 1, ignore_gloves: 1})
    refute totals[:poison_chance]
    refute totals[:extra_poison]
  end

  test "changed item requirements and unreviewed patches cannot inherit verified effects" do
    {:ok, gear} = Gear.fetch(Gear.latest()["1.0.1"])
    base = gear["uniques"]["443"]["base"]

    for changed <- [
          put_in(gear["uniques"]["443"]["required_level"], 1),
          put_in(gear["bases"][base]["requirements"]["intelligence"], 1)
        ] do
      assert Profiles.pending(changed) == ["Sylvan's Effigy"]
      assert {:ok, %{flags: []}} = Equipment.describe(changed, "unique:443")
    end

    {:ok, original} = prepare(shadow(), %{})
    changed = put_in(original.gear["patch"], "2.0.1")
    refute Calculations.evaluate(changed).totals[:reapply]
  end

  defp with_skill(name) do
    Map.put(shadow([]), "skills", [%{"id" => "SkillGem" <> name, "set" => "all", "supports" => []}])
  end
end
