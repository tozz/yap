defmodule Yap.Calculations.CompanionDamageTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear}
  alias Yap.Calculations.{Character, CompanionDamage, Equipment, Requirements}
  import Yap.ExploreFixtures

  defp input(attrs, updates, set \\ "1") do
    items =
      %{"gloves" => item("unique:77"), ("main" <> set) => item("unique:335"), ("off" <> set) => item("unique:443")}
      |> Map.merge(updates)
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    assert {:ok, gear} = Gear.fetch(Gear.latest()["1.0.1"])
    assert {:ok, equipment} = Equipment.resolve(gear, "1.0.1", set, %{level: 90, items: items})
    attributes = Map.merge(%{"str" => 16, "int" => 12, "dex" => 0}, attrs)
    %{equipment: equipment, weapon_set: set, attributes: attributes}
  end

  test "active Treefingers grants the permission once and only waives main-hand Strength" do
    for set <- ~w(1 2 3), passive <- [%{}, %{giants_blood: 1}] do
      check = input(%{}, %{}, set)
      main = check.equipment.items["main" <> set]
      off = check.equipment.items["off" <> set]
      assert %{issues: %{} = issues, totals: totals, provisional: []} = Requirements.assess(check, passive)
      assert issues == %{}
      assert totals.giants_blood == 1
      assert totals.ignore_main_strength == 1
      assert totals.attack_speed == -5
      assert totals.mana_regen == 50
      assert %{fire: 10, cold: 10, lightning: 10} = totals
      assert Requirements.needed(main, :str, totals) == 0
      assert Requirements.needed(off, :int, totals) == 12
      assert Character.ratings(90, check.attributes, totals).life_sources.strength == 16

      other = %{main | slot: off.slot}
      assert Requirements.needed(other, :str, totals) == 324
      assert Requirements.needed(put_in(main.requirements.dex, 20), :dex, totals) == 60
      assert Requirements.needed(put_in(main.requirements.int, 30), :int, totals) == 90
      assert Requirements.needed(main, :str, %{giants_blood: 1}) == 324
    end
  end

  test "the penalty is applied before activating either hand, including other weapon sets" do
    base = input(%{"str" => 40}, %{"off2" => item("unique:194")}, "2")
    result = Requirements.assess(base, %{})
    assert Map.has_key?(result.active, "main2")
    refute Map.has_key?(result.active, "off2")
    assert result.issues["off2"] == ["93 STR required (40 available)."]
    assert Requirements.shortfalls(base, result.totals, result.issues) == [%{str: 53}]
    assert Requirements.assess(put_in(base.attributes["str"], 93), %{}).issues == %{}
  end

  test "the gloves cannot unlock themselves and disabled or over-level gloves cannot enable the pair" do
    check = input(%{"str" => 15}, %{"gloves" => item("unique:77", %{"str" => 20})})

    for {check, passives} <- [
          {check, %{}},
          {put_in(check.equipment.items["gloves"].requirements.level, 91), %{str: 100}},
          {check, %{hand_wraps: 1, str: 100}}
        ] do
      result = Requirements.assess(check, passives)
      refute result.totals[:giants_blood]
      refute result.totals[:ignore_main_strength]
      refute result.totals[:attack_speed]
      assert result.issues["off1"] == ["Two-handed weapons need Giant’s Blood for this pairing."]
    end

    # A weapon's own Strength cannot fund its prerequisite.
    circular = input(%{"str" => 10}, %{"main1" => item("unique:197", %{"str" => 15})})
    assert circular.equipment.items["main1"].requirements.str == 11
    refute Requirements.assess(circular, %{}).totals[:ignore_main_strength]
    valid = input(%{"str" => 15}, %{"ring1" => item(ring(), %{"str" => 1})})
    assert Requirements.assess(valid, %{}).issues == %{}
  end

  test "a main hand can fund the gloves if it fits both before and after the waiver" do
    smithing = "base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace2"

    for donor <- [item(smithing, %{"str" => 1}), item("unique:197", %{"str" => 15})] do
      check = input(%{"str" => 15}, %{"main1" => donor})
      assert check.equipment.items["main1"].requirements.str == 11
      assert Requirements.assess(check, %{}).issues == %{}
      assert Requirements.assess(check, %{}).verified_totals.ignore_main_strength == 1
      refute Requirements.assess(check, %{giants_blood: 1}).totals[:ignore_main_strength]
      restricted = put_in(check.equipment.items["main1"].requirements.int, 6)
      refute Requirements.assess(restricted, %{}).totals[:ignore_main_strength]
    end
  end

  test "an off hand can fund Treefingers only when the gloves sustain its tripled requirement" do
    smithing = "base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace2"

    check =
      input(%{"str" => 15}, %{
        "main1" => item(smithing),
        "off1" => item(smithing, %{"str" => 1}),
        "gloves" => item("unique:77", %{"str" => 18})
      })

    # Both hands fit at 11. The off hand brings the gloves to 16. The
    # gloves in turn bring the off hand to 33 without its own Strength.
    result = Requirements.assess(check, %{})
    assert result.issues == %{}
    assert result.verified_totals.giants_blood == 1
    assert result.verified_totals.str == 19
    assert Requirements.shortfalls(check, result) == []

    short = put_in(check.equipment.items["gloves"].values.str, 17)
    blocked = Requirements.assess(short, %{})
    refute blocked.totals[:giants_blood]
    assert blocked.issues["gloves"] == ["16 STR required (15 available)."]
    assert Requirements.shortfalls(short, blocked) == [%{str: 1}]
  end

  test "an independently wearable sceptre can fund the gloves before either hand needs their permission" do
    for main <- [nil, item(dagger())] do
      check = input(%{"str" => 15, "dex" => 100}, %{"main1" => main, "off1" => item("unique:443", %{"all" => 6})})
      result = Requirements.assess(check, %{})
      assert result.issues == %{}
      assert result.verified_totals.ignore_main_strength == 1
      assert result.verified_totals.giants_blood == 1
      assert result.verified_totals.all == 6
    end
  end

  test "an independent shield can activate the gloves before the Hammer is equipped" do
    shield = item("base:Metadata/Items/Armours/Shields/FourShieldStr1", %{"str" => 1})

    for set <- ~w(1 2 3) do
      check = input(%{"str" => 15}, %{("off" <> set) => shield}, set)
      result = Requirements.assess(check, %{})
      assert result.issues == %{}
      assert result.verified_totals.ignore_main_strength == 1
      assert Requirements.shortfalls(check, result) == []

      # A sceptre depends on the equipped main weapon and cannot
      # break a circular dependency in the same way.
      paired = input(%{"str" => 15}, %{("off" <> set) => item("unique:443", %{"all" => 6})}, set)
      refute Requirements.assess(paired, %{}).totals[:giants_blood]
    end
  end

  test "a glove shortfall reports only bonuses which can stay active" do
    effigy = item("unique:443", %{"all" => 6})
    check = input(%{"str" => 9}, %{"main1" => effigy, "off1" => nil})
    assess = Requirements.assess(check, %{})
    assert assess.issues["gloves"] == ["16 STR required (15 available)."]
    assert Requirements.shortfalls(check, assess) == [%{str: 1}]

    # This donor would lose its Intelligence requirement as soon as the
    # gloves activate. Its bonus still applies when the gloves are off.
    main = item("unique:197", %{"str" => 15})
    helmet = item("base:Metadata/Items/Armours/Helmets/FourHelmetStr1")
    check = input(%{"str" => 15}, %{"main1" => main, "helmet" => helmet})
    check = put_in(check.equipment.items["main1"].requirements.int, 6)
    assess = Requirements.assess(check, %{})
    assert assess.totals.str == 15
    assert assess.issues["gloves"] == ["16 STR required (15 available)."]
    gaps = Requirements.shortfalls(check, assess)
    assert gaps == [%{str: 1}]
    assert {["gloves"], [{"helmet", "Strength"}], [_]} = Requirements.possible_unlocks(check, %{}, assess.active, gaps)
  end

  test "a provisional prerequisite never verifies the pair or contributes a measured transfer" do
    check = input(%{"str" => 15}, %{"ring1" => item(ring(), %{"str" => 1})})
    check = put_in(check.equipment.items["ring1"].requirements.level, nil)
    result = Requirements.assess(check, %{companion_weapon_damage: 60})
    assert result.issues == %{}
    assert Enum.sort(result.provisional) == ~w(gloves main1 off1 ring1)
    refute result.verified_totals[:giants_blood]
    refute result.verified_totals[:distinct_companions]
    assert Map.has_key?(result.dependencies, "gloves")
  end

  test "an unknown roll that could activate Treefingers and disable a bow cannot prove its transfer" do
    arm = Map.new(~w(37769 62743 21519 765), &{&1, true})
    plan = update_in(spirit_walker()["allocated"], &Map.merge(&1, arm))
    {:ok, check} = Calculations.prepare(plan, Gear.latest()["1.0.1"])
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow4")
    main = Map.put(bow, "damage", %{"physical" => %{"min" => 40, "max" => 80}})

    wearing = fn rolls ->
      base = input(%{"str" => 15}, %{"main1" => main, "off1" => nil, "ring1" => item(ring(), rolls)})
      Calculations.evaluate(%{check | equipment: base.equipment, attributes: base.attributes})
    end

    known = wearing.(%{"str" => 0})
    assert known.companion_damage.average == 36
    assert known.blocked["gloves"]
    enabled = wearing.(%{"str" => 1})
    assert enabled.blocked["main1"]
    refute enabled.companion_damage
    pending = wearing.(%{})
    assert "gloves" in pending.coverage.conditional
    refute pending.companion_damage
  end

  test "a weapon transfer uses each displayed main-hand type exactly once" do
    ranges = %{"physical" => %{"min" => 420, "max" => 640}, "cold" => %{"min" => 10, "max" => 50}}
    raw = Map.put(item("unique:335"), "damage", ranges)
    arm = Map.new(~w(37769 62743 21519 765), &{&1, true})
    plan = update_in(spirit_walker()["allocated"], &Map.merge(&1, arm))
    assert {:ok, check} = Calculations.prepare(plan, Gear.latest()["1.0.1"])
    base = input(%{}, %{"main1" => raw})
    complete = %{check | equipment: base.equipment, attributes: base.attributes}
    report = Calculations.evaluate(complete)

    assert %{source: :displayed, added: %{"physical" => {252.0, 384.0}, "cold" => {6.0, 30.0}}, average: 336.0} =
             report.companion_damage

    assert report.hand_conflict == nil
    assert report.companion_damage.providers == ["The Mórrigan's Balance"]
    assert CompanionDamage.statement(report.companion_damage) =~ "companion attacks gain 60% of main-hand damage"

    without = update_in(complete.passives, &Map.delete(&1, "765"))
    refute Calculations.evaluate(without).companion_damage
    unmeasured = put_in(complete.equipment.items["main1"].damage, %{})
    assert Calculations.evaluate(unmeasured).companion_damage.source == :missing
    missing = update_in(complete.equipment.items, &Map.delete(&1, "gloves"))
    refute Calculations.evaluate(missing).companion_damage
  end

  test "a contradictory weapon measurement cannot transfer damage or invent a missing element" do
    for {id, element} <- [{"unique:339", "lightning"}, {"unique:204", "fire"}] do
      weapon = input(%{}, %{"main1" => item(id)}).equipment.items["main1"]
      stats = %{companion_weapon_damage: 60}
      physical = %{"physical" => %{"min" => 400, "max" => 500}}
      actual = %{element => %{"min" => 5, "max" => 100}}

      for invalid <- [physical, Map.merge(physical, actual), %{"chaos" => %{"min" => 5, "max" => 25}}] do
        assert CompanionDamage.measured(%{weapon | damage: invalid}, stats).source == :missing
      end

      assert CompanionDamage.measured(%{weapon | damage: actual}, stats).added == %{element => {3.0, 60.0}}
    end
  end

  test "changed local damage, item effects and requirements fail closed on a target" do
    {:ok, gear} = Gear.fetch(Gear.latest()["1.0.1"])
    key = gear["uniques"]["335"]["base"]
    assert CompanionDamage.project(gear, "unique:335", 60).average == 312.0
    assert CompanionDamage.project(gear, "unique:194", 60).added == %{"physical" => {16.8, 28.2}}

    for changed <- [
          put_in(gear["bases"][key]["properties"]["physical_damage_max"], 157),
          put_in(gear["bases"][key]["requirements"]["strength"], 109),
          put_in(gear["bases"][key]["implicits"], ["UnreviewedImplicit"]),
          put_in(gear["uniques"]["335"]["effects"], []),
          Map.put(gear, "revision", "unreviewed")
        ] do
      refute CompanionDamage.project(changed, "unique:335", 60)
    end
  end
end
