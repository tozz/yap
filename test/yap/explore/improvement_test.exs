defmodule Yap.Explore.ImprovementTest do
  use Yap.DataCase, async: false
  alias Yap.{Builds, Explore, Trees}
  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Mechanics, Objective, Respec, Routes, Target}
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup do
    %{scope: user_scope_fixture()}
  end

  defp settings(primary, refunds \\ 5, minimum \\ nil),
    do: %{primary: primary, refunds: refunds, minimum_life: minimum}

  defp assassin_with_items(scope) do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:level, 50})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    weapon = measured_dagger(physical: {20, 50}, fire: {200, 300})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    ws
  end

  defp path(keys, travel) do
    plan = shadow([])
    {:ok, tree} = Trees.fetch(plan["revision"])
    pins = Map.new(keys, &{&1, true})

    goal = %Objective{
      ascendancy: "Shadow1",
      kind: :tree,
      level: 100,
      campaign: 24,
      primary: :shield,
      pins: pins,
      travel: travel
    }

    {:ok, request} = Routes.prepare(tree, "Shadow", plan, goal)
    {:ok, result} = Routes.generate(tree, request, :fresh)
    Map.merge(plan, result.tree)
  end

  test "an already blocked item cannot consume the entire refund budget", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt2", %{"life" => 0, "str" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
    assert {:ok, %{options: [best], baseline: life}} = Explore.improve(scope, ws, :current, "1", settings(:life, 1))
    assert best.cost == 1
    assert Target.score(best.route) == life.value + 10
  end

  test "improving an unlocked Ascendancy leaves compatible Routes targets active on copy and replace", %{scope: scope} do
    plan = shadow()
    {:ok, tree} = Trees.fetch(plan["revision"])
    nodes = Map.reject(plan["allocated"], fn {key, _} -> tree.nodes[key]["ascendancyId"] != nil end)
    ws = workspace(scope, %{plan | "allocated" => nodes})
    goal = %Objective{ascendancy: "Shadow2", weights: %{life_percent: 8}, pins: %{"10364" => true}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {_, false} = Explore.Goals.restore(tree, "Shadow", ws.plan, ws.goals)
    {:ok, %{options: [best | _]}} = Explore.improve(scope, ws, :current, "1", settings(:life, 3))
    {:ok, id} = Explore.apply_route(scope, ws, best.route, {:copy, "Alternative"})
    {:ok, copy} = Explore.open(scope, id)
    {:ok, refreshed} = Explore.open(scope, ws.plan["id"])
    {:ok, %{options: [best | _]}} = Explore.improve(scope, refreshed, :current, "1", settings(:life, 3))
    {:ok, {replaced, _}} = Explore.apply_route(scope, refreshed, best.route, :replace)

    for next <- [copy, replaced] do
      assert next.goals.data == ws.goals.data
      assert next.plan["ascendancy"] == "Shadow1"
      assert {_, false} = Explore.Goals.restore(tree, "Shadow", next.plan, next.goals)
      assert {:ok, _} = Explore.improve(scope, next, :current, "1", settings(:life, 1))
    end
  end

  test "individually refundable links in a loop cannot crowd out connected seven-point exchanges", %{scope: scope} do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    assert {:ok, result} = Explore.improve(scope, ws, :current, "1", settings(:viper_opening, 7))
    assert_in_delta result.baseline.value, 1249.52, 0.01
    assert [best | _] = result.options
    assert best.cost <= 7
    assert Target.score(best.route) >= 1260.91
    assert best.route.budget.passive == 113
  end

  test "a life upgrade keeps the only source of poison on a different set", %{scope: scope} do
    # Leave travel points that can be changed to Strength for a real Life gain.
    ws = workspace(scope, path(["55149"], "dex"))
    weapon = Map.put(measured_dagger(fire: {50, 100}), "rolls", %{"str" => 0, "life" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    {:ok, report} = Explore.report(scope, ws, :current, "1")
    poison = Target.measure(report, :viper_opening)
    assert is_number(poison.value) and poison.value > 0
    assert {:ok, result} = Explore.improve(scope, ws, :current, "2", settings(:life, 1))
    assert Map.has_key?(result.blocked, {:weapon, "1"})
    assert [_ | _] = result.options

    for option <- result.options do
      assert option.route.tree["allocated"]["55149"]
      assert Target.score(option.route) > result.baseline.value
    end
  end

  test "Plaguefinger blocks shock as a tiebreaker between identical poison estimates", %{scope: scope} do
    ws = workspace(scope, path(~w(50277 62640), "dex"))
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})

    {:ok, ws} =
      Explore.change(
        scope,
        ws,
        {:save, nil, measured_dagger(physical: {20, 50}, fire: {200, 300}), "main1", :current, "1"}
      )

    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", weights: %{attack_speed: 1, shock: 10}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {:ok, %{options: [best]}} = Explore.improve(scope, ws, :current, "1", settings(:viper_opening, 1))
    assert best.route.changes["1"].blockers[:shock]
    assert best.route.tree["allocated"]["62640"]
    refute best.route.tree["allocated"]["50277"]
  end

  test "shield can benefit from Strength through life conversion", %{scope: scope} do
    ws = workspace(scope, path(["21164"], "dex"))
    {:ok, ws} = Explore.change(scope, ws, {:level, 50})
    assert {:ok, %{options: [best], baseline: shield}} = Explore.improve(scope, ws, :current, "1", settings(:shield, 1))
    assert Target.score(best.route) > shield.value
  end

  test "measures Plaguefinger gains at the equipped level, with distinct lower-cost alternatives", %{scope: scope} do
    ws = assassin_with_items(scope)
    goal = %Objective{ascendancy: "Shadow1", level: 95, weights: %{life_percent: 8}, pins: %{"42596" => true}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    opts = settings(:viper_opening)
    assert {:ok, result} = Explore.improve(scope, ws, :current, "1", opts)
    assert result.baseline.all_damage
    assert "fire" in result.baseline.elements
    assert [best, cheaper] = result.options
    assert best.cost > cheaper.cost
    assert Target.score(best.route) > Target.score(cheaper.route)
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    before = Allocation.budget(tree, ws.plan["allocated"])

    for %{route: route, cost: cost} <- result.options do
      nodes = route.tree["allocated"]
      assert cost == route.delta.totals.refunded + route.delta.totals.changed
      assert cost == Respec.cost(ws.plan["allocated"], nodes)
      assert cost in 1..5
      assert route.budget.passive == before.passive
      assert route.budget.ascendancy == before.ascendancy
      assert route.level == ws.level
      assert Target.result(route).before == result.baseline
      assert Target.result(route).after.status == :known
      assert Target.score(route) > result.baseline.value
      assert nodes["42596"] == ws.plan["allocated"]["42596"]
      assert Map.keys(route.changes) |> Enum.sort() == ["1", "2"]

      for {set, check} <- route.changes do
        assert check.blocked == %{}
        assert check.unverified == []
        assert check.skills == []

        assert {:ok, report} =
                 Explore.report(scope, %{ws | plan: Routing.project(ws.plan, route, :copy)}, :current, set)

        assert report.totals[:all_hit_damage] == 1
        if set == "1", do: assert(Target.measure(report, :viper_opening) == check.target.after)
      end
    end

    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    assert {:error, :invalid} = Explore.apply_route(scope, ws, best.route, :clear_weights)
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", settings(:viper_opening, 0))
    assert {:ok, again} = Explore.improve(scope, ws, :current, "1", opts)
    assert again == result
  end

  test "a minimum life is a hard constraint on each set, including when a roll is unknown", %{scope: scope} do
    ws = assassin_with_items(scope)

    assert {:ok, %{options: [], blocked: reasons}} =
             Explore.improve(scope, ws, :current, "1", settings(:viper_opening, 5, 1))

    assert Map.has_key?(reasons, {:life, "1"})
    assert {:error, {:target, :life, :partial}} = Explore.improve(scope, ws, :current, "1", settings(:life))

    id = ws.slots["main1"]
    weapon = Map.put(ws.items[id], "rolls", %{"str" => 0, "life" => 400})
    {:ok, ws} = Explore.change(scope, ws, {:save, id, weapon, "main1", :current, "1"})

    assert {:ok, %{options: [], blocked: reasons}} =
             Explore.improve(scope, ws, :current, "1", settings(:viper_opening, 5, 900))

    assert Map.has_key?(reasons, {:life, "2"})
    assert {:ok, %{options: [_ | _]}} = Explore.improve(scope, ws, :current, "1", settings(:viper_opening, 5, 600))
  end

  test "Spirit Walker keeps both companion permissions, set anchors and pinned travel", %{scope: scope} do
    plan = Map.put(spirit_walker(), "sets", %{"1" => %{"55118" => true}})
    ws = workspace(scope, plan)
    goal = %Objective{ascendancy: "Huntress2", pins: %{"1140" => true}, excluded: MapSet.new(["64667"])}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {:ok, result} = Explore.improve(scope, ws, :current, "2", settings(:life, 3))
    assert [best | _] = result.options
    assert best.cost == 3
    assert best.route.delta.totals.changed == 3
    assert best.route.tree["allocated"]["1140"] == "dex"
    refute Map.has_key?(best.route.tree["allocated"], "64667")
    assert best.route.tree["sets"] == plan["sets"]
    assert Target.score(best.route) == result.baseline.value + 30
    assert {:ok, {saved, undo}} = Explore.apply_route(scope, ws, best.route, :replace)

    for set <- ~w(1 2) do
      {:ok, report} = Explore.report(scope, saved, :current, set)
      assert Mechanics.companion_limit(report) == :two
      assert report.totals.unique_beast == 1
    end

    assert {:ok, restored} = Explore.undo_route(scope, saved, undo)
    assert restored.plan["allocated"] == plan["allocated"]
    assert restored.slots == ws.slots
    assert restored.goals == ws.goals
  end

  test "unsatisfied saved constraints, missing weapon information and unrelated users produce no suggestions", %{
    scope: scope
  } do
    ws = workspace(scope)
    opts = settings(:viper_opening)
    assert {:error, {:target, :viper_opening, :weapon}} = Explore.improve(scope, ws, :current, "1", opts)
    assert {:error, :unavailable} = Explore.improve(user_scope_fixture(), ws, :current, "1", opts)
    assert {:error, :invalid} = Explore.improve(scope, ws, :current, "3", opts)
    assert {:error, :invalid} = Explore.improve(scope, ws, 1, "1", opts)

    for invalid <- [settings(:weighted), settings(:life, -1), settings(:life, 11), settings(:life, 1, 0), %{}] do
      assert {:error, :invalid} = Explore.improve(scope, ws, :current, "1", invalid)
    end

    goal = %Objective{ascendancy: "Shadow1", excluded: MapSet.new(["42596"])}
    {:ok, revised} = Explore.save_goal(scope, ws, :current, goal)
    assert {:error, :stale} = Explore.improve(scope, ws, :current, "1", opts)
    assert {:error, :saved_goals} = Explore.improve(scope, revised, :current, "1", opts)
  end

  test "a milestone can seed a private copy without replacing the current character", %{scope: scope} do
    source = spirit_walker()
    milestone = Map.take(source, ~w(allocated skills ascendancy)) |> Map.put("title", "Hunt")
    plan = source |> Map.put("allocated", %{}) |> Map.put("milestones", [milestone])
    ws = workspace(scope, plan)
    assert {:ok, %{options: [%{route: route} | _]}} = Explore.improve(scope, ws, 0, "1", settings(:life))
    assert {:error, :invalid} = Explore.confirm_route(scope, ws, route, :replace)
    assert {:error, :invalid} = Explore.apply_route(scope, ws, route, :replace)
    assert {:error, :invalid} = Explore.apply_route(scope, ws, route, {:milestone, "No", 1})
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Improved"})
    assert Builds.load(scope, id)["allocated"] == route.tree["allocated"]
    assert Builds.load(scope, id)["milestones"] == [milestone]
    assert Builds.load(scope, ws.plan["id"])["allocated"] == %{}
    assert {:error, :stale} = Explore.apply_route(scope, ws, route, {:copy, "Again"})
  end
end
