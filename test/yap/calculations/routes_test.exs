defmodule Yap.Calculations.RoutesTest do
  use Yap.DataCase, async: true

  import Yap.ExploreFixtures
  alias Yap.Builds.{Allocation, Plan}
  alias Yap.Calculations.{Objective, Paths, Routes}
  alias Yap.Trees

  setup do
    plan = shadow()
    {:ok, tree} = Trees.fetch(plan["revision"])
    %{tree: tree, state: plan, goal: poison_goal(tree, plan, :lethal)}
  end

  test "the Assassin can extend, reuse or redraw the path to two poison notables", ctx do
    %{tree: tree, state: state, goal: goal} = ctx
    assert goal.pins == %{"22050" => true, "33755" => true, "43677" => true}
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, goal)
    assert Routes.modes(request) == [:keep, :reuse, :fresh]

    for {mode, points, add, refund} <- [{:keep, 30, 13, 0}, {:reuse, 29, 15, 3}, {:fresh, 27, 22, 12}] do
      assert {:ok, result} = Routes.generate(tree, request, mode)
      assert result.budget.passive == points
      assert result.budget.ascendancy == 2
      nodes = Map.keys(result.tree["allocated"])
      assert Map.keys(goal.pins) -- nodes == []
      assert length(nodes -- Map.keys(state["allocated"])) == add
      assert length(Map.keys(state["allocated"]) -- nodes) == refund
      assert {:ok, _} = Plan.validate(tree, Map.merge(state, result.tree))
      assert {:ok, ^result} = Routes.generate(tree, request, mode)
    end
  end

  test "an empty Shadow can seed either poison strategy", %{tree: tree} do
    state = Plan.new(tree, "Shadow", false)

    for style <- [:lethal, :stacking] do
      goal = poison_goal(tree, state, style)
      assert {:ok, request} = Routes.prepare(tree, "Shadow", state, goal)
      assert Routes.modes(request) == [:fresh]
      assert {:ok, result} = Routes.generate(tree, request, :fresh)
      assert result.tree["ascendancy"] == "Shadow1"
      assert Map.has_key?(result.tree["allocated"], "22050") == (style == :lethal)
      assert Map.has_key?(result.tree["allocated"], "63759") == (style == :stacking)
      assert Allocation.valid?(tree, tree.classes["Shadow"], result.tree)
    end
  end

  test "a single pin breaks cost ties by key, while two pins can share the other route" do
    links = %{
      "start" => ~w(b b a),
      "a" => ~w(start end),
      "b" => ~w(start c),
      "c" => ~w(b end),
      "end" => ~w(a c)
    }

    costs = %{"a" => 3, "b" => 1, "c" => 2, "end" => 1}
    assert {:ok, direct} = Paths.connect(links, costs, ["start"], ["end"])
    assert direct == MapSet.new(~w(a end))
    assert {:ok, joint} = Paths.connect(links, costs, ["start"], ~w(c end))
    assert joint == MapSet.new(~w(b c end))
    assert {:error, {:unreachable, "end"}} = Paths.connect(links, Map.drop(costs, ~w(a c)), ["start"], ["end"])
  end

  test "separate unlocked starts can each serve a pin" do
    links = %{"a" => ["b"], "b" => ["a"], "c" => ["d"], "d" => ["c"]}
    assert {:ok, paths} = Paths.connect(links, %{"b" => 1, "d" => 1}, ~w(a c), ~w(b d))
    assert paths == MapSet.new(~w(b d))
  end

  test "a tied class uses the same default travel attribute as the planner", %{tree: tree} do
    for {class, stat} <- [
          {"Duelist", "dex"},
          {"Shadow", "dex"},
          {"Monk", "dex"},
          {"Mercenary", "dex"},
          {"Druid", "int"}
        ] do
      assert Objective.new(tree, class, Plan.new(tree, class, false)).travel == stat
    end
  end

  test "excluding Traveller’s Wisdom keeps the route and switches its special travel choices to DEX" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      state = Plan.new(tree, "Ranger", false)

      nodes = %{
        "12183" => true,
        "16433" => "12795",
        "36676" => true,
        "46454" => true,
        "4739" => true,
        "22419" => "damage",
        "18407" => "efficiency",
        "47555" => "int"
      }

      state = %{state | "ascendancy" => "Ranger3", "allocated" => nodes}
      assert {:ok, _} = Plan.validate(tree, state)
      goal = %Objective{ascendancy: "Ranger3", pins: %{"18407" => true}, excluded: MapSet.new(["46454"]), travel: "str"}
      assert {:ok, request} = Routes.prepare(tree, "Ranger", state, goal)
      assert :keep in Routes.modes(request)

      for mode <- Routes.modes(request) do
        assert {:ok, %{tree: result}} = Routes.generate(tree, request, mode)
        refute result["allocated"]["46454"]
        assert result["allocated"]["22419"] == "dex"
        assert result["allocated"]["18407"] == "dex"
        if mode == :keep, do: assert(result["allocated"]["47555"] == "int")
        assert {:ok, _} = Plan.validate(tree, Map.merge(state, result))
      end
    end
  end

  test "an exclusion can reroute the start, and blocking both is not silently relaxed", %{
    tree: tree,
    state: state,
    goal: goal
  } do
    alternate = %{goal | excluded: MapSet.new(["10364"]), travel: "str"}
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, alternate)
    assert Routes.modes(request) == [:keep, :reuse, :fresh]

    for mode <- Routes.modes(request) do
      assert {:ok, %{tree: %{"allocated" => path}}} = Routes.generate(tree, request, mode)
      assert path["52980"]
      refute path["10364"]

      if mode == :keep do
        assert Map.keys(state["allocated"]) -- Map.keys(path) == ["10364"]
      end

      for {key, value} <- path, tree.nodes[key]["isGenericAttribute"] do
        assert value == (state["allocated"][key] || "str")
      end
    end

    blocked = %{goal | excluded: MapSet.new(~w(10364 52980))}
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, blocked)

    for mode <- Routes.modes(request) do
      assert {:error, {:unreachable, _}} = Routes.generate(tree, request, mode)
    end
  end

  test "an over-budget alternative never enters the shortlist", %{tree: tree, state: state, goal: goal} do
    fewer = %{tree | limits: %{tree.limits | "level" => 5}}
    assert {:ok, request} = Routes.prepare(fewer, "Shadow", state, goal)
    assert {:error, {:passive_limit, %{passive: 30, limit: 28}}} = Routes.generate(fewer, request, :keep)
    assert {:ok, %{budget: %{passive: 27}}} = Routes.generate(fewer, request, :fresh)
    too_many = %{goal | pins: Map.new(~w(22050 1053 29307 20159 19530), &{&1, true})}
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, too_many)
    assert {:error, {:ascendancy_limit, _}} = Routes.generate(tree, request, :keep)
  end

  test "custom constraints use a bounded search and validate each field", %{tree: tree, state: state, goal: goal} do
    for {goal, reason} <- [
          {%{goal | level: 0}, :allowance},
          {%{goal | level: 101}, :allowance},
          {%{goal | level: false}, :allowance},
          {%{goal | campaign: -1}, :allowance},
          {%{goal | campaign: 25}, :allowance},
          {%{goal | campaign: 2.5}, :allowance},
          {%{goal | weights: %{life_percent: 11}}, :priority},
          {%{goal | weights: %{poison: -1}}, :priority},
          {%{goal | weights: %{attack_damage: "10"}}, :priority},
          {%{goal | weights: %{unknown: 5}}, :priority},
          {%{goal | weights: []}, :priority},
          {%{goal | excluded: MapSet.new(["22050"])}, :conflict},
          {%{goal | travel: "life"}, :invalid},
          {%{goal | pins: %{}}, :empty},
          {%{goal | pins: Map.new(1..9, &{to_string(&1), true})}, :limit},
          {%{goal | excluded: MapSet.new(1..17, &to_string/1)}, :limit},
          {%{goal | pins: %{"missing" => true}}, :socket},
          {%{goal | pins: %{"11312" => true}}, :choice},
          {%{goal | pins: %{"5162" => true}}, :socket},
          {%{goal | ascendancy: "Shadow2"}, :ascendancy}
        ] do
      assert {:error, ^reason} = Routes.prepare(tree, "Shadow", state, goal)
    end

    pins = Map.new(~w(33755 43677 63759 15986 42959 63431 22050), &{&1, true}) |> Map.put("11312", "176")
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, %{goal | pins: pins})

    for mode <- Routes.modes(request) do
      assert {:ok, result} = Routes.generate(tree, request, mode)
      assert Map.take(result.tree["allocated"], Map.keys(pins)) == pins
      assert {:ok, _} = Plan.validate(tree, Map.merge(state, result.tree))
      assert {:ok, ^result} = Routes.generate(tree, request, mode)
    end
  end

  test "campaign points constrain the largest set independently of the level cap", ctx do
    %{tree: tree, goal: goal, state: state} = ctx
    state = Map.put(state, "sets", %{"1" => %{"52980" => true}, "2" => %{"52980" => true}})
    goal = %{goal | level: 31, campaign: 0}
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, goal)
    assert {:error, :set_limit} = Routes.generate(tree, request, :keep)
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, %{goal | campaign: 1})
    assert {:ok, route} = Routes.generate(tree, request, :keep)
    assert route.budget.limit == 31
    assert route.budget.set_limit == 1
    assert route.tree["sets"] == state["sets"]
    assert Allocation.budget(tree, route.tree["allocated"]).limit == 123
  end

  test "an unpinned weapon branch is reattached even if it is far off the new path", ctx do
    %{state: state, tree: tree, goal: goal} = ctx
    state = Map.put(state, "sets", %{"1" => %{"33755" => true}, "2" => %{"33755" => true}})
    state = update_in(state["allocated"], &Map.delete(&1, "33755"))
    assert {:ok, _} = Plan.validate(tree, state)
    assert {:error, :set_node} = Routes.prepare(tree, "Shadow", state, goal)
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, %{goal | pins: %{"43677" => true}})

    for mode <- Routes.modes(request) do
      assert {:ok, %{tree: result, sets: %{"1" => 1, "2" => 1}}} = Routes.generate(tree, request, mode)
      assert result["sets"] == state["sets"]
      assert result["allocated"]["33387"]
      refute result["allocated"]["33755"]
      assert {:ok, _} = Plan.validate(tree, Map.merge(state, result))
    end
  end

  test "both bundled releases support variant roots, third sets, travel choices and alternate branches" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      ranger = Plan.new(tree, "Ranger", false)
      goal = %Objective{ascendancy: "Ranger3", pins: %{"16433" => "12795", "22419" => true}, travel: "int"}
      assert {:ok, request} = Routes.prepare(tree, "Ranger", ranger, goal)
      assert {:ok, %{tree: candidate, budget: budget}} = Routes.generate(tree, request, :fresh)
      # One point from the small passive and four from Path of the Sorceress.
      assert budget.limit == 123 + 1 + 4
      assert candidate["allocated"]["4739"]
      assert candidate["allocated"]["22419"] == "int"
      wisdom = Map.merge(candidate["allocated"], %{"36676" => true, "46454" => true, "22419" => "damage"})
      sets = %{"1" => %{"18407" => "defences"}, "2" => %{"18407" => "efficiency"}}
      draft = Map.merge(ranger, %{"allocated" => wisdom, "sets" => sets, "ascendancy" => "Ranger3"})
      assert {:ok, request} = Routes.prepare(tree, "Ranger", draft, goal)
      assert {:ok, %{tree: result}} = Routes.generate(tree, request, :fresh)
      assert result["allocated"]["22419"] == "damage"
      assert result["sets"] == sets

      sets = %{"1" => %{"8478" => true}, "3" => %{"59915" => true, "32805" => true}}
      nodes = %{"34463" => true, "50042" => true}

      draft =
        Map.merge(Plan.new(tree, "Duelist", false), %{"allocated" => nodes, "sets" => sets, "ascendancy" => "Duelist1"})

      goal = %Objective{ascendancy: "Duelist1", pins: nodes}
      assert {:ok, request} = Routes.prepare(tree, "Duelist", draft, goal)
      assert {:ok, %{tree: result, budget: %{set_limit: 30}}} = Routes.generate(tree, request, :fresh)
      assert result["sets"] == sets
      assert result["allocated"] == nodes

      goal = %Objective{ascendancy: "Witch3b", pins: %{"2516" => true}}
      assert {:ok, request} = Routes.prepare(tree, "Witch", Plan.new(tree, "Witch", false), goal)
      assert {:ok, %{tree: result}} = Routes.generate(tree, request, :fresh)
      assert result["ascendancy"] == "Witch3b"
      assert result["allocated"] == %{"2995" => true, "2516" => true}
    end
  end

  test "a radius-only passive is retained, without becoming a free starting point", %{tree: tree} do
    state = Map.put(entwined(["13468"]), "sets", %{"1" => %{"16940" => true}})
    goal = %Objective{ascendancy: "Druid1", pins: %{"13468" => true}}
    assert {:ok, request} = Routes.prepare(tree, "Druid", state, goal)
    assert {:ok, %{tree: ^state}} = Routes.generate(tree, request, :keep)
  end

  test "an Entwined Realities pin can use an existing or newly required keystone without its physical path" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      state = entwined()
      goal = %Objective{ascendancy: "Druid1", pins: %{"13468" => true}, excluded: MapSet.new(["57596"])}
      assert {:ok, request} = Routes.prepare(tree, "Druid", state, goal)
      assert {:ok, %{tree: result, budget: %{passive: 10}}} = Routes.generate(tree, request, :keep)
      assert result == entwined(["13468"])
      assert Allocation.valid?(tree, tree.classes["Druid"], result)

      start = Plan.new(tree, "Druid", false)
      goal = %{goal | pins: Map.merge(goal.pins, %{"32905" => true, "49547" => true})}
      assert {:ok, request} = Routes.prepare(tree, "Druid", start, goal)
      assert {:ok, %{tree: result, budget: %{passive: 10}}} = Routes.generate(tree, request, :fresh)
      assert Map.take(result["allocated"], Map.keys(goal.pins)) == goal.pins
      refute result["allocated"]["57596"]
      assert Allocation.valid?(tree, tree.classes["Druid"], result)
    end
  end

  test "repairing one weapon branch leaves independent Entwined Realities purchases alone" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      start = entwined()
      goal = %Objective{ascendancy: "Druid1", pins: %{"10451" => true}}
      assert {:ok, request} = Routes.prepare(tree, "Druid", start, goal)
      assert {:ok, %{tree: initial}} = Routes.generate(tree, request, :keep)
      sets = %{"1" => %{"13468" => true}, "2" => %{"10451" => true}}
      state = initial |> Map.put("sets", sets) |> update_in(["allocated"], &Map.delete(&1, "10451"))
      assert Allocation.valid?(tree, tree.classes["Druid"], state)

      [old] = Enum.filter(~w(12080 40171), &state["allocated"][&1])
      [detour] = ~w(12080 40171) -- [old]
      goal = %{goal | pins: %{"49547" => true}, excluded: MapSet.new([old, "57596"])}
      assert {:ok, request} = Routes.prepare(tree, "Druid", state, goal)
      assert :keep in Routes.modes(request)
      assert {:ok, %{tree: result}} = Routes.generate(tree, request, :keep)
      assert result["allocated"] == state["allocated"] |> Map.delete(old) |> Map.put(detour, true)
      assert result["sets"] == sets
      assert Allocation.valid?(tree, tree.classes["Druid"], result)
    end
  end

  test "a detour through an unlocked gate retains downstream shared and weapon-set purchases" do
    for version <- Trees.versions(), target <- ["10451", "49819"] do
      {:ok, tree} = Trees.fetch(version.revision)
      goal = %Objective{pins: %{target => true}}
      assert {:ok, request} = Routes.prepare(tree, "Shadow", Plan.new(tree, "Shadow", false), goal)
      assert {:ok, %{tree: initial}} = Routes.generate(tree, request, :fresh)
      [old] = Enum.filter(~w(12080 40171), &initial["allocated"][&1])
      [detour] = ~w(12080 40171) -- [old]
      next = %Objective{pins: %{"20677" => true}, excluded: MapSet.new([old])}
      expected = initial["allocated"] |> Map.delete(old) |> Map.put(detour, true)
      assert Allocation.valid?(tree, tree.classes["Shadow"], %{initial | "allocated" => expected})
      assert {:ok, request} = Routes.prepare(tree, "Shadow", initial, next)
      assert :keep in Routes.modes(request)
      assert {:ok, %{tree: result}} = Routes.generate(tree, request, :keep)
      assert result["allocated"] == expected

      set_tree =
        initial
        |> Map.put("sets", %{"1" => %{target => true}})
        |> update_in(["allocated"], &Map.delete(&1, target))

      assert Allocation.valid?(tree, tree.classes["Shadow"], set_tree)
      assert {:ok, request} = Routes.prepare(tree, "Shadow", set_tree, next)
      assert :keep in Routes.modes(request)

      for mode <- Routes.modes(request) do
        assert {:ok, %{tree: result}} = Routes.generate(tree, request, mode)
        assert result["sets"] == set_tree["sets"]
        assert result["allocated"][detour]
        refute result["allocated"][old]
        assert Allocation.valid?(tree, tree.classes["Shadow"], result)
      end
    end
  end

  test "switching the Assassin to stacking can keep every ordinary passive", %{tree: tree, state: state} do
    goal = poison_goal(tree, state, :stacking)
    assert {:ok, request} = Routes.prepare(tree, "Shadow", state, goal)
    assert :keep in Routes.modes(request)
    assert {:ok, route} = Routes.generate(tree, request, :keep)
    assert route.budget.passive == 38
    assert route.budget.ascendancy == 1
    assert Map.keys(state["allocated"]) -- Map.keys(route.tree["allocated"]) == ["22050"]
    assert route.tree["allocated"]["63759"]
  end

  test "gates are connected after their prerequisites, including gates behind other gates", %{tree: tree} do
    state = Plan.new(tree, "Shadow", false)

    for key <- ~w(22247 48549 27512 10451 49819) do
      goal = %Objective{pins: %{key => true}}
      assert {:ok, request} = Routes.prepare(tree, "Shadow", state, goal)
      assert {:ok, %{tree: candidate}} = Routes.generate(tree, request, :fresh)
      assert candidate["allocated"][key]
      assert {:ok, _} = Plan.validate(tree, Map.merge(state, candidate))
    end

    blocked = %Objective{pins: %{"49819" => true}, excluded: MapSet.new(["20677"])}
    assert {:error, :conflict} = Routes.prepare(tree, "Shadow", state, blocked)
  end

  test "a dead end beyond an exclusion only refunds the stranded purchases", %{tree: tree, state: state} do
    custom = %Objective{ascendancy: "Shadow1", pins: %{"43677" => true}}
    stacking = poison_goal(tree, state, :stacking)

    for {goal, refunds} <- [{custom, ~w(33387 33755)}, {stacking, ~w(22050 33387 33755)}] do
      goal = %{goal | excluded: MapSet.put(goal.excluded, "33387")}
      assert {:ok, request} = Routes.prepare(tree, "Shadow", state, goal)
      assert :keep in Routes.modes(request)
      assert {:ok, result} = Routes.generate(tree, request, :keep)
      assert Enum.sort(Map.keys(state["allocated"]) -- Map.keys(result.tree["allocated"])) == refunds
      assert {:ok, _} = Plan.validate(tree, Map.merge(state, result.tree))
    end
  end

  test "an existing gate cannot reconnect its own prerequisites after exclusion", ctx do
    %{tree: tree, state: state} = ctx

    for {pin, avoid} <- [{"27512", "1990"}, {"22247", "16691"}, {"48549", "20952"}] do
      goal = %Objective{ascendancy: "Shadow1", pins: %{pin => true}}
      assert {:ok, base} = Routes.prepare(tree, "Shadow", state, goal)
      assert {:ok, %{tree: before}} = Routes.generate(tree, base, :keep)
      assert {:ok, request} = Routes.prepare(tree, "Shadow", before, %{goal | excluded: MapSet.new([avoid])})
      assert :keep in Routes.modes(request)
      assert {:ok, %{tree: after_route}} = Routes.generate(tree, request, :keep)
      assert Map.keys(before["allocated"]) -- Map.keys(after_route["allocated"]) == [avoid]
      assert Allocation.valid?(tree, tree.classes["Shadow"], after_route)
    end
  end

  test "reconnection can use the second class start activated in this same proposal", %{tree: tree} do
    goal = %Objective{ascendancy: "Ranger3", pins: %{"22419" => true}}
    assert {:ok, base} = Routes.prepare(tree, "Ranger", Plan.new(tree, "Ranger", false), goal)
    assert {:ok, %{tree: initial}} = Routes.generate(tree, base, :fresh)
    goal = %{goal | pins: Map.put(goal.pins, "16433", "12795"), excluded: MapSet.new(["56651"])}
    assert {:ok, request} = Routes.prepare(tree, "Ranger", initial, goal)
    assert :keep in Routes.modes(request)
    assert {:ok, %{tree: result}} = Routes.generate(tree, request, :keep)
    assert Map.keys(initial["allocated"]) -- Map.keys(result["allocated"]) == ["56651"]
    assert result["allocated"]["16433"] == "12795"
    assert Allocation.valid?(tree, tree.classes["Ranger"], result)
  end

  test "every route mode preserves the prerequisites of a gated weapon-set passive", ctx do
    %{tree: tree, state: state} = ctx
    seed = %Objective{ascendancy: "Shadow1", pins: %{"27512" => true}}
    assert {:ok, base} = Routes.prepare(tree, "Shadow", state, seed)
    assert {:ok, %{tree: initial}} = Routes.generate(tree, base, :keep)
    goal = %{seed | pins: %{"43677" => true}, excluded: MapSet.new(["33387"])}
    assert {:ok, shared} = Routes.prepare(tree, "Shadow", initial, goal)
    assert {:ok, %{tree: extended}} = Routes.generate(tree, shared, :keep)
    assert Enum.sort(Map.keys(initial["allocated"]) -- Map.keys(extended["allocated"])) == ~w(33387 33755)

    plan =
      initial
      |> Map.put("sets", %{"1" => %{"27512" => true}})
      |> update_in(["allocated"], &Map.delete(&1, "27512"))

    assert Allocation.valid?(tree, tree.classes["Shadow"], plan)
    assert {:ok, request} = Routes.prepare(tree, "Shadow", plan, goal)
    assert :keep in Routes.modes(request)

    for mode <- Routes.modes(request) do
      assert {:ok, %{tree: result}} = Routes.generate(tree, request, mode)
      assert result["sets"] == plan["sets"]
      assert result["allocated"]["28272"] && result["allocated"]["1594"]
      assert Allocation.valid?(tree, tree.classes["Shadow"], result)
    end

    blocked = %{goal | excluded: MapSet.new(["28272"])}
    assert {:error, :conflict} = Routes.prepare(tree, "Shadow", plan, blocked)
  end

  test "a reroute via Path of the Renegade pays for a missing prerequisite and respects exclusions" do
    revision = Enum.find(Trees.versions(), &(&1.version == "1.0.1")).revision
    {:ok, tree} = Trees.fetch(revision)
    start = Plan.new(tree, "Shadow", false)
    goal = %Objective{ascendancy: "Shadow1", pins: %{"50239" => true, "61309" => true}}
    {:ok, request} = Routes.prepare(tree, "Shadow", start, goal)
    required = Routes.purchases(tree, request, request.required, ["51850"])
    refute Map.has_key?(required, "9535")

    for result <- [Routes.efficient(tree, %{request | required: required}, %{}), Routes.via(tree, request, "51850")] do
      assert {:ok, route} = result
      assert route.tree["allocated"]["51850"]
      assert route.tree["allocated"]["9535"]
      assert Allocation.valid?(tree, tree.classes["Shadow"], route.tree)
    end

    blocked = %{goal | excluded: MapSet.new(["9535"])}
    {:ok, request} = Routes.prepare(tree, "Shadow", start, blocked)
    assert {:error, :conflict} = Routes.via(tree, request, "51850")
  end
end
