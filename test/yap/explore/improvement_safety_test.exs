defmodule Yap.Explore.ImprovementSafetyTest do
  use Yap.DataCase, async: false

  alias Yap.{Calculations, Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Character, Difference, Objective, Routes, Target}
  alias Yap.Explore.Improvement
  import Yap.ExploreFixtures

  @boots "base:Metadata/Items/Armours/Boots/FourBootsInt1"
  @sceptre "base:Metadata/Items/Weapons/OneHandWeapons/Sceptres/FourSceptre"
  @bow "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
  @zero %{"life" => 0, "str" => 0, "dex" => 0, "int" => 0}

  defp loadout(plan, level, equipped, spare) do
    %Explore{
      plan: plan,
      revision: Gear.latest()[Yap.GameData.patch(plan["version"])],
      level: level,
      viper_level: 15,
      items: Map.put(equipped, "spare", spare),
      slots: Map.new(Map.keys(equipped), &{&1, &1})
    }
  end

  defp report(ws, set \\ "1") do
    assert {:ok, input} = Calculations.prepare_saved(ws, :current, set)
    Calculations.evaluate(input)
  end

  defp improve(ws, key, refunds \\ 0, minimum \\ nil) do
    Improvement.run(ws, :current, "1", %{primary: key, refunds: refunds, minimum_life: minimum})
  end

  defp plan(class, ascendancy \\ nil) do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    Map.put(Plan.new(tree, class, false), "ascendancy", ascendancy)
  end

  defp path(plan, pins, target, travel \\ "dex") do
    {:ok, tree} = Trees.fetch(plan["revision"])

    goal = %Objective{
      ascendancy: plan["ascendancy"],
      kind: :tree,
      level: 100,
      campaign: 24,
      primary: target,
      pins: Map.new(pins, &{&1, true}),
      travel: travel
    }

    assert {:ok, request} = Routes.prepare(tree, plan["class"], plan, goal)
    assert {:ok, result} = Routes.generate(tree, request, :fresh)
    Map.merge(plan, result.tree)
  end

  test "an unknown roll that could unlock the Effigy is different from zero on each patch" do
    for tree <- Trees.versions(), tree.version in ["1.0.0c", "1.0.1"] do
      boots = item(@boots, %{"life" => 10, "str" => 0})
      effigy = item("unique:443", %{"all" => 12, "spirit" => 153})
      spare = item(@boots, %{@zero | "int" => 5})
      ws = loadout(spirit_walker(tree.revision), 62, %{"boots" => boots, "main1" => effigy}, spare)
      before = report(ws)
      assert before.attributes.int == 7
      assert before.blocked["main1"]
      assert Character.missing_inputs(before, :life) == [{"boots", "Intelligence"}]
      assert Character.missing_inputs(report(ws, "2"), :life) == []
      assert {:error, {:target, :life, :partial}} = improve(ws, :life)

      assert {:ok, %{baseline: %{value: 784}, options: [swap]}} =
               improve(put_in(ws.items["boots"]["rolls"]["int"], 0), :life)

      assert Target.score(swap.route) == 798

      assert {:ok, %{baseline: %{value: 808}, options: []}} =
               improve(put_in(ws.items["boots"]["rolls"]["int"], 5), :life)

      assert {:ok, %{baseline: %{value: 772}, options: []}} = improve(%{ws | level: 61}, :life)
    end
  end

  test "a spare dagger cannot claim a gain if its Dexterity could activate a weaker off hand" do
    main = Map.put(measured_dagger(physical: {30, 60}), "rolls", @zero)

    off =
      Map.merge(measured_dagger(physical: {2, 4}), %{
        "item" => String.replace_suffix(dagger(), "1", "3"),
        "rolls" => @zero
      })

    spare = Map.put(measured_dagger(physical: {31, 61}), "rolls", Map.delete(@zero, "dex"))
    ws = loadout(shadow([]), 20, %{"main1" => main, "off1" => off}, spare)
    after_swap = report(put_in(ws.slots["main1"], "spare"))
    calculated = Difference.snapshot(after_swap).calculated
    assert {_, :partial} = calculated[{:main, :stab, :opening}]
    assert {1, :partial} = calculated.limit

    for key <- [:viper_opening, :viper_limit] do
      assert Character.missing_inputs(after_swap, key) == [{"main1", "Dexterity"}]
      assert %{status: :partial} = Target.measure(after_swap, key)
      assert {:ok, %{options: [_]}} = improve(put_in(ws.items["spare"]["rolls"]["dex"], 0), key)
    end

    assert {:ok, %{options: []}} = improve(ws, :viper_opening)
    # Replacing the off hand instead is a genuine gain at the poison
    # limit. Its damage is measurable with both weapons active.
    assert {:ok, %{options: [%{route: dual}]}} = improve(ws, :viper_limit)
    assert Target.result(dual).after.dual
    assert [%{slot: "off1", instance: "spare"}] = dual.trial.swaps
    assert {:ok, %{options: []}} = improve(put_in(ws.items["spare"]["rolls"]["dex"], 5), :viper_opening)
  end

  test "an intermediate roll can enable energy shield before Eldritch Battery removes it" do
    gloves = item("base:Metadata/Items/Armours/Gloves/FourGlovesStr1", Map.delete(@zero, "int"))
    body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt3", Map.put(@zero, "shield", 45))
    helmet = item("unique:57", Map.put(@zero, "shield", 28))
    spare = item("base:Metadata/Items/Armours/Gloves/FourGlovesInt1", Map.put(@zero, "shield", 9))
    ws = loadout(plan("Huntress"), 20, %{"helmet" => helmet, "body" => body, "gloves" => gloves}, spare)

    assert Character.missing_inputs(report(ws), :shield) == [{"gloves", "Intelligence"}]
    assert {:error, {:target, :shield, _}} = improve(ws, :shield)
    assert {:ok, %{options: [_]}} = improve(put_in(ws.items["gloves"]["rolls"]["int"], 0), :shield)

    for intelligence <- [14, 17] do
      equipped = put_in(ws.items["gloves"]["rolls"]["int"], intelligence)
      assert {:ok, %{options: [], baseline: %{value: 45}}} = improve(equipped, :shield)
    end

    assert report(put_in(ws.items["gloves"]["rolls"]["int"], 18)).ratings.shield == 0
  end

  test "Snakebite can activate before the off hand changes the poison estimate again" do
    plan = put_in(shadow([]), ["skills", Access.at(0), "supports"], ["SupportGemComorbidity"])
    main = Map.put(measured_dagger(physical: {20, 50}), "rolls", Map.delete(@zero, "dex"))

    off =
      Map.merge(measured_dagger(physical: {10, 20}), %{
        "item" => String.replace_suffix(dagger(), "1", "8"),
        "rolls" => @zero
      })

    boots = item(@boots, %{@zero | "int" => 22})
    spare = Map.put(measured_dagger(physical: {21, 51}), "rolls", @zero)
    ws = loadout(plan, 40, %{"main1" => main, "off1" => off, "boots" => boots, "gloves" => item("unique:83")}, spare)

    assert {:error, {:target, :viper_limit, :partial}} = improve(ws, :viper_limit)
    assert Character.missing_inputs(report(ws), :viper_limit) == [{"main1", "Dexterity"}]

    for {dex, expected} <- [{0, 48.972}, {31, 73.458}, {35, 48.972}] do
      checked = report(put_in(ws.items["main1"]["rolls"]["dex"], dex))
      assert_in_delta Target.measure(checked, :viper_limit).value, expected, 0.00001
    end
  end

  test "a shared swap cannot turn a possible Effigy on Set II into a definite equipment failure" do
    boots = item(@boots, Map.delete(@zero, "int"))
    spare = item(@boots, %{@zero | "life" => 150})
    effigy = item("unique:443", %{"all" => 12, "spirit" => 153})
    ws = loadout(spirit_walker(), 62, %{"boots" => boots, "main2" => effigy}, spare)
    assert {:ok, %{options: [], blocked: %{{:equipment, "2"} => _}}} = improve(ws, :life)
    assert {:ok, %{options: [%{kind: :equipment}]}} = improve(put_in(ws.items["boots"]["rolls"]["int"], 0), :life)
  end

  test "a travel change can resolve an unknown prerequisite with or without a life floor" do
    boots = item(@boots, Map.delete(%{@zero | "life" => 100}, "int"))
    effigy = item("unique:443", %{"all" => 12, "spirit" => 153})
    ws = loadout(spirit_walker(), 62, %{"main1" => effigy}, boots)

    for floor <- [nil, 1, 800] do
      assert {:ok, %{options: [%{kind: :combined, route: route} | _]}} = improve(ws, :life, 1, floor)
      assert Target.score(route) == 898
      assert route.travel_changes == %{int: 1}
    end
  end

  test "a cheaper passive gain rules out unnecessary swaps even when hidden from the shortlist" do
    spare = item("base:Metadata/Items/Armours/Boots/FourBootsInt3", Map.put(%{@zero | "life" => 20}, "shield", 0))
    ws = loadout(spirit_walker(), 62, %{}, spare)
    assert {:ok, %{options: [best | _]}} = improve(ws, :life, 2)
    assert Target.score(best.route) == 794
    assert {:ok, %{options: choices}} = improve(ws, :life, 5)
    assert Enum.map(choices, &{&1.kind, &1.cost}) == [{:passives, 5}, {:passives, 1}]
  end

  test "changing sceptre bases preserves the actual skill grant" do
    main = item(@sceptre <> "1", Map.put(@zero, "spirit", 100))
    spare = item(@sceptre <> "2", Map.put(@zero, "str", 12))
    ws = loadout(plan("Witch"), 20, %{"main1" => main}, spare)
    assert "Rattling Sceptre grants Skeletal Warrior Minion." in report(ws).interactions
    assert "Stoic Sceptre grants Discipline." in report(put_in(ws.slots["main1"], "spare")).interactions
    assert {:ok, %{options: [], blocked: %{{:grant, "1"} => 1}}} = improve(ws, :life)
    same = put_in(ws.items["spare"]["item"], @sceptre <> "1")
    assert {:ok, %{options: [%{route: route}]}} = improve(same, :life)
    assert Target.score(route) == 294
  end

  test "a blocked off hand does not license a new conflict with a two-handed weapon" do
    off = item(String.replace_suffix(dagger(), "1", "4"), @zero)
    bow = item(@bow, %{@zero | "str" => 10})
    ws = loadout(plan("Witch"), 20, %{"main1" => item(dagger(), @zero), "off1" => off}, bow)
    assert %{blocked: %{"off1" => _}, hand_conflict: nil} = report(ws)
    assert {:ok, %{options: [], blocked: %{{:equipment, "1"} => _}}} = improve(ws, :life)
  end

  test "a provisional weapon match cannot become a confirmed missing weapon" do
    main = item(String.replace_suffix(dagger(), "1", "3"), @zero)
    ring = item(ring(), %{@zero | "dex" => 5})
    ws = loadout(shadow([]), 20, %{"main1" => main, "ring1" => ring}, item(@bow, %{@zero | "str" => 10}))
    assert [%{weapon: :unknown}] = report(ws).skills
    assert {:ok, %{options: [], blocked: %{{:weapon, "1"} => 1}}} = improve(ws, :life)
  end

  test "Smith's Masterwork prevents a unique body armour swap" do
    smith = path(plan("Warrior", "Warrior3"), ~w(9988 51446), :evasion)
    ws = loadout(smith, 100, %{}, item("unique:283", %{"life" => 120, "spirit" => 25}))
    assert report(ws).attributes.dex >= 86
    assert {:ok, %{options: [], blocked: %{{:equipment, "1"} => 1}}} = improve(ws, :life)
    base = item("base:Metadata/Items/Armours/BodyArmours/FourBodyStr1", %{"life" => 120, "str" => 0})
    assert {:ok, %{options: []}} = improve(put_in(ws.items["spare"], base), :life)
  end

  test "Leather Bound Gauntlets and Crimson Power use the equipped item's actual local defence" do
    gloves = item("base:Metadata/Items/Armours/Gloves/FourGlovesStr1", %{"armour" => 15})
    bracers = item("base:Metadata/Items/Armours/Gloves/FourGlovesDex1", %{"evasion" => 10})
    ws = loadout(path(shadow([]), ~w(51446), :evasion), 100, %{"gloves" => gloves}, bracers)
    assert {:ok, %{baseline: %{value: 37}, options: []}} = improve(ws, :evasion)
    assert {:error, {:target, :evasion, :partial}} = improve(put_in(ws.items["gloves"]["rolls"], %{}), :evasion)

    mage = path(plan("Witch", "Witch2"), ~w(31223), :evasion)
    robe = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", Map.put(@zero, "shield", 28))
    cuirass = item("base:Metadata/Items/Armours/BodyArmours/FourBodyStr1", %{@zero | "life" => 10})
    ws = loadout(mage, 100, %{"body" => robe}, cuirass)
    assert {:ok, %{baseline: %{value: 1333}, options: []}} = improve(ws, :life)

    assert Character.missing_inputs(report(put_in(ws.items["body"]["rolls"], @zero)), :life) == [
             {"body", "Energy shield"}
           ]
  end

  test "Giant's Blood is part of pricing even without a saved pin" do
    plan = path(shadow([]), ~w(32349), :viper_opening, "str")
    main = Map.put(measured_dagger(physical: {30, 60}), "rolls", @zero)
    spare = Map.put(measured_dagger(physical: {70, 100}), "rolls", @zero)
    off = item(String.replace_suffix(dagger(), "1", "2"), @zero)
    ws = loadout(plan, 100, %{"main1" => main, "off1" => off}, spare)
    assert report(ws).blocked["off1"]

    for cap <- 0..2 do
      assert {:ok, result} = improve(ws, :viper_opening, cap)
      assert %{route: route} = Enum.find(result.options, &(&1.cost == 0))
      assert_in_delta Target.score(route), 83.2524, 0.00001
    end
  end

  test "a zero-value travel path can enable the entire gain at the same spend" do
    for {goal, attr, base, amount} <- [{:armour, "str", "Str2", 57}, {:shield, "int", "Int2", 22}] do
      nodes = %{"13828" => true, "49691" => true, "1140" => attr}
      boots = item("base:Metadata/Items/Armours/Boots/FourBoots" <> base, Map.put(@zero, to_string(goal), amount))
      ws = loadout(put_in(plan("Huntress")["allocated"], nodes), 11, %{}, boots)
      assert {:ok, %{options: []}} = improve(ws, goal)
      assert {:ok, %{options: [%{kind: :combined, route: route, cost: 1}]}} = improve(ws, goal, 1)
      assert Target.score(route) == amount
      assert route.tree["allocated"]["15507"] == attr
      assert route.delta.totals == %{changed: 0, added: 1, refunded: 1}
    end
  end

  test "an equivalent Dexterity reassignment preserves Strength and the life minimum on both sets" do
    plan = put_in(spirit_walker(), ["allocated", "1140"], "str")
    helmet = item("base:Metadata/Items/Armours/Helmets/FourHelmetDexInt2", Map.put(@zero, "shield", 52))
    ws = loadout(plan, 62, %{}, helmet)

    for floor <- [nil, 784] do
      assert {:ok, %{options: [%{route: route, cost: 1, sets: sets}]}} = improve(ws, :shield, 1, floor)
      assert Target.score(route) == 52
      assert route.tree["allocated"]["1140"] == "str"
      assert Enum.all?(sets, &(&1.stats.life.value == 784))
    end
  end

  test "raising the refund ceiling keeps cheaper exchanges in contention with and without weights" do
    gloves = item("unique:97")
    dagger = measured_dagger(physical: {20, 40}, fire: {30, 60})
    ws = loadout(poison_assassin(), 90, %{"main1" => dagger}, gloves)
    equipped = %{ws | slots: %{"main1" => "main1", "gloves" => "spare"}}
    plain = %{ws | items: %{"main1" => measured_dagger(physical: {30, 60})}}
    weights = %{"attack_damage" => 10, "poison" => 10, "shock" => 10, "refunds" => 10}
    weighted = put_in(plain.goals.data, %{"weights" => weights})

    for {build, goal, budgets, minimum} <- [
          {equipped, :viper_limit, 3..5, 3210.85},
          {weighted, :viper_opening, 7..8, 1260.92}
        ] do
      for limit <- budgets, reduce: minimum do
        previous ->
          assert {:ok, %{options: [best | _]}} = improve(build, goal, limit)
          assert Target.score(best.route) >= previous
          Target.score(best.route)
      end
    end
  end
end
