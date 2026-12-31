defmodule Yap.Calculations.DetoursTest do
  use Yap.DataCase, async: false

  alias Yap.{Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Objective, Routes, Target}
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    %{tree: tree}
  end

  defp search(tree, plan, goal, items \\ %{}) do
    profile = %Explore{
      plan: plan,
      revision: Gear.latest()[Yap.GameData.patch(tree.version)],
      level: 100,
      items: items,
      slots: Map.new(Map.keys(items), &{&1, &1})
    }

    assert {:ok, %{routes: results}} = Routing.run(profile, :current, goal)
    for route <- results, do: assert({:ok, _} = Plan.validate(tree, Map.merge(plan, route.tree)))
    results
  end

  @knife "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger4"
  @helmet "base:Metadata/Items/Armours/Helmets/FourHelmetStr3"
  @mace "base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace"

  test "a short detour uses the helmet's Strength to reach the next item's requirement", %{tree: tree} do
    plan = Plan.new(tree, "Shadow", false)

    items = %{
      "helmet" => item(@helmet, %{"str" => 22}),
      "body" => item("base:Metadata/Items/Armours/BodyArmours/FourBodyStr7")
    }

    goal = %Objective{pins: %{"10364" => true}, level: 33, campaign: 0, weights: %{critical_unique: 8}}
    [best | _] = search(tree, plan, goal, items)
    assert best.budget.passive == 6
    assert best.travel_changes == %{str: 5}
    assert best.changes["1"].attributes.str == {7, 54}
    assert best.changes["1"].unblocked == ["body", "helmet"]
  end

  test "an adjacent percentage bonus can meet three requirements within the detour limit" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      plan = Plan.new(tree, "Huntress", false)
      spear = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear12Endgame")
      goal = %Objective{pins: %{"44176" => true}, level: 76, campaign: 0, weights: %{poison: 8}}
      [best | _] = search(tree, plan, goal, %{"main1" => spear})
      assert best.budget.passive <= 29
      assert best.tree["allocated"]["57047"]
      assert best.changes["1"].unblocked == ["main1"]
      assert best.changes["1"].attributes == %{str: {7, 46}, dex: {15, 124}, int: {7, 52}}

      excluded = %{goal | excluded: MapSet.new(["57047"])}
      results = search(tree, plan, excluded, %{"main1" => spear})
      refute Enum.any?(results, & &1.tree["allocated"]["57047"])
    end
  end

  test "when only one weapon fits, prefer the one needed by a selected skill", %{tree: tree} do
    plan = put_in(shadow([]), ["skills", Access.at(0), "set"], "1")
    items = %{"main1" => item(@knife), "main2" => item(@mace <> "4"), "helmet" => item(@helmet)}

    goal = %Objective{
      kind: :tree,
      ascendancy: "Shadow1",
      level: 16,
      campaign: 0,
      pins: %{"19156" => true, "38969" => true},
      weights: %{attack_damage: 8}
    }

    [best | _] = search(tree, plan, goal, items)
    assert best.budget.passive == 15
    assert best.travel_changes == %{str: 4, int: 1}
    assert best.changes["1"].blocked == %{}
    assert [%{name: "Viper Strike", weapon: :matched}] = best.changes["1"].skills
    assert Map.keys(best.changes["2"].blocked) == ["main2"]
  end

  test "an unknown main-hand level leaves known off-hand needs in the search", %{tree: tree} do
    plan = Plan.new(tree, "Shadow", false)
    items = %{"main1" => item(@mace <> "14"), "off1" => item(@mace <> "2")}
    goal = %Objective{pins: %{"53960" => true}, level: 16, campaign: 0}

    for trial <- [goal, %{goal | kind: :tree, weights: %{attack_damage: 8}}] do
      [best | _] = search(tree, plan, trial, items)
      assert best.travel_changes == %{str: 1}
      assert best.changes["1"].blocked == %{}
      assert best.changes["1"].incomplete

      [locked | _] = search(tree, plan, trial, put_in(items, ["main1", "required_level"], 50))
      assert locked.travel_changes == %{}
      assert locked.changes["1"].blocked["off1"]
      assert locked.changes["1"].shortfalls == []
    end
  end

  test "paths that converge after assigning travel for equipment appear only once" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      plan = Plan.new(tree, "Shadow", false)
      goal = %Objective{pins: %{"43677" => true}, level: 17, campaign: 0, weights: %{faster: 8}}
      routes = search(tree, plan, goal, %{"main1" => item(@knife)})

      assert Enum.uniq_by(routes, & &1.tree) == routes
      best = hd(routes)
      assert best.mode == :efficient and best.insights.benefits == [faster: 5]
      assert Enum.any?(routes, &(&1.mode == :fresh and &1.insights.benefits == []))
      assert Enum.all?(routes, &(&1.travel_changes == %{int: 1} and &1.changes["1"].blocked == %{}))
    end
  end

  test "a full path can meet all three attributes on both sets without buying a detour" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      plan = Plan.new(tree, "Shadow", false)
      goal = %{poison_goal(tree, plan, :lethal) | level: 28, campaign: 0}
      second = item("base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger5")
      items = %{"main1" => item(@knife), "main2" => second, "helmet" => item(@helmet)}
      [base] = search(tree, plan, goal)
      assert base.budget.passive == 27

      for trial <- [goal, %{goal | kind: :tree, weights: %{poison: 8}}] do
        [best | _] = search(tree, plan, trial, items)
        assert best.budget.passive == 27
        # Completing the tree spends the remaining Ascendancy points.
        # The ordinary route and both weapon requirements must stay put.
        extra = Map.drop(best.tree["allocated"], Map.keys(base.tree["allocated"]))
        assert Enum.all?(extra, fn {key, _} -> tree.nodes[key]["ascendancyId"] == "Shadow1" end)
        assert Map.keys(base.tree["allocated"]) -- Map.keys(best.tree["allocated"]) == []
        assert best.budget.ascendancy == if(trial.kind == :tree, do: 8, else: 2)
        assert best.travel_changes == %{str: 4, int: 2}

        assert Enum.frequencies(Map.values(best.tree["allocated"])) == %{
                 true => 11 + map_size(extra),
                 "str" => 4,
                 "int" => 2,
                 "dex" => 12
               }

        assert best.changes["1"].attributes == %{str: {7, 27}, dex: {11, 71}, int: {11, 21}}
        assert best.changes["1"].unblocked == ["helmet", "main1"]
        assert best.changes["2"].unblocked == ["helmet", "main2"]
      end
    end
  end

  test "travel fits prerequisites first and leaves spare choices on the primary attribute", %{tree: tree} do
    plan = Plan.new(tree, "Shadow", false)
    goal = %{poison_goal(tree, plan, :lethal) | level: 28, campaign: 0}
    gloves = item("base:Metadata/Items/Armours/Gloves/FourGlovesInt2", %{"str" => 20})
    helmet = item(@helmet, %{"int" => 10})
    items = %{"gloves" => gloves, "helmet" => helmet}
    [fit] = search(tree, plan, goal, items)
    # Neither item can unlock itself. Two INT choices for gloves are
    # cheaper than four STR choices for the helmet.
    assert fit.travel_changes == %{int: 2}
    assert fit.changes["1"].unblocked == ["gloves", "helmet"]
    assert fit.changes["1"].attributes == %{str: {7, 27}, int: {11, 31}, dex: {11, 91}}
    [locked] = search(tree, plan, goal, %{"gloves" => Map.put(gloves, "required_level", 29)})
    assert locked.travel_changes == %{}
    refute Map.has_key?(locked.changes["1"].attributes, :int)
    assert locked.saved_changes["1"].blocked["gloves"]
  end

  test "an existing weapon cannot be sacrificed to cover a second set", %{tree: tree} do
    plan = Plan.new(tree, "Shadow", false)
    goal = %Objective{pins: %{"53941" => true}, level: 30, campaign: 0}
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow5")
    [route] = search(tree, plan, goal, %{"main1" => bow, "main2" => item(@knife)})
    assert route.changes["1"].unblocked == ["main1"]
    assert route.changes["2"].blocked["main2"]
    assert route.travel_changes == %{}
  end

  test "a complete tree reuses existing attributes only as needed and keeps a pinned choice", %{tree: tree} do
    plan = shadow()
    goal = %Objective{ascendancy: "Shadow1", pins: %{"33755" => true, "17248" => true}, level: 18, campaign: 0}
    items = %{"main1" => item(@knife)}
    [keep] = search(tree, plan, goal, items)
    assert keep.tree["allocated"] == plan["allocated"]
    assert keep.changes["1"].blocked["main1"]

    [best | _] = search(tree, plan, %{goal | kind: :tree, weights: %{poison: 8}}, items)
    assert best.tree["allocated"]["17248"] == "dex"
    assert best.delta.refunded == []
    assert best.delta.added != []
    assert Enum.all?(best.delta.added, &(tree.nodes[&1]["ascendancyId"] == "Shadow1"))
    assert [changed] = best.delta.changed
    assert best.tree["allocated"][changed] == "int"
    assert best.changes["1"].unblocked == ["main1"]

    extended = %{
      poison_goal(tree, plan, :lethal)
      | kind: :tree,
        weights: %{poison: 8, refunds: 10},
        level: 32,
        campaign: 0
    }

    [more | _] = search(tree, plan, extended, items)
    assert more.travel_changes == %{int: 1}
    assert more.delta.changed == []
  end

  test "an equipment detour can add flexible travel towards two different requirements", %{tree: tree} do
    plan = Plan.new(tree, "Shadow", false)
    goal = %Objective{pins: %{"10364" => true}, level: 18, campaign: 0, weights: %{poison: 8}}
    helmet = item("base:Metadata/Items/Armours/Helmets/FourHelmetStr2")
    [best | _] = search(tree, plan, goal, %{"main1" => item(@knife), "helmet" => helmet})
    assert best.budget.passive == 7
    assert best.travel_changes == %{str: 3, int: 1}
    assert best.changes["1"].unblocked == ["helmet", "main1"]
    assert best.changes["1"].attributes == %{str: {7, 22}, int: {11, 16}, dex: {11, 21}}
  end

  test "an equipment detour covers the effective requirement after attribute modifiers" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      plan = Plan.new(tree, "Mercenary", false)
      items = %{"helmet" => item("base:Metadata/Items/Armours/Helmets/FourHelmetDex4")}

      goal = %Objective{
        ascendancy: "Mercenary3",
        pins: %{"58591" => true},
        travel: "dex",
        level: 26,
        campaign: 0,
        weights: %{armour_percent: 8}
      }

      for {primary, changes} <- [{"dex", %{}}, {"str", %{dex: 7}}] do
        [best | _] = routes = search(tree, plan, %{goal | travel: primary}, items)
        seed = Enum.find(routes, &(&1.mode == :fresh))
        # Enhanced Effectiveness and two 3% bonuses turn 11 DEX into 9.
        # To reach 38 DEX takes 34 more raw DEX, so six +5 steps fall short.
        assert seed.changes["1"].shortfalls == [%{dex: 34}]
        assert best.budget.passive == 8
        assert best.changes["1"].attributes.dex == {11, 39}
        assert best.changes["1"].unblocked == ["helmet"]
        assert best.changes["2"].blocked == %{}
        assert best.travel_changes == changes
      end
    end
  end

  test "sets, levels and proposals share skill scaling only within one search", %{tree: tree} do
    plan = shadow()
    query = [:yap, :repo, :query]
    ref = :telemetry_test.attach_event_handlers(self(), [query])
    on_exit(fn -> :telemetry.detach(ref) end)

    for kind <- [:route, :tree] do
      goal = %Objective{
        kind: kind,
        ascendancy: "Shadow1",
        pins: %{"33755" => true},
        level: 45,
        campaign: 0,
        weights: %{poison: 8}
      }

      [best | _] = search(tree, plan, goal)
      assert best.saved_changes["2"].missing_weapons == ["Viper Strike"]
      assert_received {^query, ^ref, _, %{source: "gem_scaling"}}
      refute_received {^query, ^ref, _, %{source: "gem_scaling"}}
    end
  end

  test "when the entire budget is needed for a pin, break path ties by useful transit nodes", %{tree: tree} do
    for {class, target, via, stat, level} <- [
          {"Shadow", "53941", "10364", :attack_damage, 10},
          {"Ranger", "9652", "327", :evasion_percent, 23}
        ] do
      plan = Plan.new(tree, class, false)
      goal = %Objective{pins: %{target => true}, level: level, campaign: 0, weights: %{stat => 10}}
      [best | _] = search(tree, plan, goal)
      assert best.tree["allocated"][via]
      assert [{^stat, bonus}] = best.insights.benefits
      assert is_number(bonus) and bonus > 0
      assert best.budget.passive == level - 1
    end
  end

  test "a better path to a set anchor can be the only legal seed and sets the detour cap" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      blank = Plan.new(tree, "Shadow", false)
      goal = %Objective{pins: %{"53941" => true}, level: 10, campaign: 1, weights: %{attack_damage: 10}}
      {:ok, request} = Routes.prepare(tree, "Shadow", blank, goal)
      nodes = Routes.purchases(tree, request, %{}, ~w(52980 44343 55276 13411 5702 24647 56045 61196))
      plan = Map.merge(blank, %{"allocated" => nodes, "sets" => %{"1" => %{"32545" => true}}})
      assert {:ok, _} = Plan.validate(tree, plan)
      [best | _] = search(tree, plan, goal)
      assert best.budget.passive == 9
      assert best.sets == %{"1" => 1}
      assert best.tree["sets"] == plan["sets"]
      [roomy | _] = search(tree, plan, %{goal | level: 100, campaign: 24})
      assert roomy.budget.passive <= 17
    end
  end

  test "a tie-breaker can unlock a set anchor without reducing the primary's detour allowance" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      blank = Map.put(Plan.new(tree, "Shadow", false), "ascendancy", "Shadow1")

      goal = %Objective{
        ascendancy: "Shadow1",
        primary: :life,
        travel: "str",
        pins: %{"53941" => true},
        level: 10,
        campaign: 1,
        weights: %{attack_damage: 10}
      }

      {:ok, request} = Routes.prepare(tree, "Shadow", blank, goal)
      nodes = Routes.purchases(tree, request, %{}, ~w(52980 44343 55276 13411 5702 24647 56045 61196))
      plan = Map.merge(blank, %{"allocated" => nodes, "sets" => %{"1" => %{"32545" => true}}})
      [calculated | _] = search(tree, plan, goal)
      assert calculated.budget.passive == 9
      assert calculated.tree["sets"] == plan["sets"]

      # A shorter path found only by the tie-breaker must not tighten
      # the primary search's allowance and lower its result.
      normal = %{goal | level: 100, campaign: 24}
      [alone | _] = search(tree, plan, %{normal | weights: %{}})
      [preferred | _] = search(tree, plan, normal)
      assert Target.score(preferred) >= Target.score(alone)
    end
  end

  test "an Entwined purchase costs nothing to cross once the path reaches it", %{tree: tree} do
    plan = Map.put(Plan.new(tree, "Druid", false), "ascendancy", "Druid1")
    pins = Map.new(~w(32905 51749 28223), &{&1, true})
    goal = %Objective{ascendancy: "Druid1", pins: pins, level: 17, campaign: 0, weights: %{critical_unique: 10}}
    [best | _] = results = search(tree, plan, goal)
    base = Enum.find(results, &(&1.mode == :fresh))
    assert %{cost: 3, benefits: [critical_unique: 50]} = Enum.find(base.insights.nearby, &(&1.key == "20963"))
    assert best.budget.passive == base.budget.passive + 3
    assert best.tree["allocated"]["20963"]
    assert best.insights.benefits == [critical_unique: 50]
  end

  test "a keystone blocks incompatible goals in scoring, suggestions and reports", %{tree: tree} do
    for {class, asc, targets, stat, reason} <- [
          {"Shadow", "Shadow1", ~w(56349 22050 33755 43677), :life_percent, "Chaos Inoculation"},
          {"Shadow", "Shadow1", ~w(59451 22050 33755 43677), :poison, "Withering Disintegration"},
          {"Warrior", nil, ~w(44017 32660), :critical_unique, "Resolute Technique"}
        ] do
      plan = Plan.new(tree, class, false)
      pins = Map.new(targets, &{&1, true})
      goal = %Objective{ascendancy: asc, pins: pins, weights: %{stat => 10}}

      for result <- search(tree, plan, goal) do
        assert %{benefits: [], nearby: [], sources: [], warnings: [warning]} = result.insights
        assert warning =~ reason
        assert warning in result.changes["1"].gained

        if stat == :poison do
          assert {_, {57, :blocked}} = result.changes["1"].metrics.poison
        end
      end
    end
  end

  test "independent restrictions on the same goal survive comparisons and refunds", %{tree: tree} do
    plan = Plan.new(tree, "Shadow", false)
    goal = %Objective{pins: %{"18684" => true, "59451" => true}, weights: %{poison: 8}}
    [both | _] = search(tree, plan, goal)
    assert [fire, dot] = both.insights.warnings
    assert fire =~ "Avatar of Fire"
    assert dot =~ "Withering Disintegration"
    assert both.changes["1"].gained == [fire, dot]
    keep = %{goal | pins: %{"59451" => true}, excluded: MapSet.new(["18684"])}
    [next | _] = search(tree, Map.merge(plan, both.tree), keep)
    assert next.insights.warnings == [dot]
    assert next.changes["1"].lost == [fire]
    assert next.changes["1"].gained == []
  end

  test "refunds can be a goal even with just one point left", %{tree: tree} do
    plan = shadow()
    goal = poison_goal(tree, plan, :lethal)
    [best | _] = search(tree, plan, %{goal | level: 29, campaign: 0, weights: %{refunds: 10}})
    assert best.budget.passive == 28
    assert length(best.delta.refunded) == 11
  end

  test "an expensive original allocation stays available without winning beyond the detour budget", %{tree: tree} do
    plan = shadow()
    goal = poison_goal(tree, plan, :lethal)
    {:ok, request} = Routes.prepare(tree, "Shadow", plan, goal)
    {:ok, current} = Routes.generate(tree, request, :keep)
    trial = %{goal | pins: %{"52980" => true}, weights: %{poison: 8, evasion_percent: 2}}
    [best | _] = routes = search(tree, Map.merge(plan, current.tree), trial)
    assert best.budget.passive <= 9
    assert Enum.any?(routes, &(&1.mode == :keep and &1.budget.passive == 31))
  end
end
