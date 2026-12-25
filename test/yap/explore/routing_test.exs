defmodule Yap.Explore.RoutingTest do
  use Yap.DataCase, async: false

  alias Yap.{Builds, Explore, Gear, Trees}
  alias Yap.Calculations.Objective
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup do
    scope = user_scope_fixture()
    state = shadow()
    first = %{"allocated" => %{}, "title" => "Act 2", "ascendancy" => nil, "notes" => "My early advice"}
    gear = %{"main1" => %{"item" => dagger(), "stats" => []}}

    plan =
      Map.merge(state, %{
        "milestones" => [first, %{first | "title" => "Act 4"}],
        "notes" => "My guide",
        "gear_revision" => Gear.latest()["1.0.1"],
        "gear" => gear
      })

    {:ok, tree} = Trees.fetch(plan["revision"])
    ws = workspace(scope, plan)
    goal = Objective.example(tree, "Shadow", plan, :lethal)
    %{scope: scope, ws: ws, goal: goal, plan: plan}
  end

  test "compare all sets, then clone gear ownership independently from snapshot targets", ctx do
    %{ws: ws, scope: scope, plan: plan, goal: goal} = ctx
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    assert {:ok, %{routes: [extend, reuse, redraw], skipped: []}} = Explore.routes(scope, ws, :current, goal)
    assert extend.mode == :keep and reuse.mode == :reuse and redraw.mode == :fresh
    assert length(redraw.delta.refunded) == 12
    assert redraw.changes["1"].missing_weapons == []
    assert redraw.changes["2"].missing_weapons == ["Viper Strike"]
    assert {:ok, %{routes: [milestone]}} = Explore.routes(scope, ws, 0, goal)
    assert length(milestone.delta.added) == 29
    assert {:ok, replacement} = Explore.replacement(scope, ws, milestone)
    assert length(replacement.delta.refunded) == 12
    assert {:error, :invalid} = Explore.apply_route(scope, ws, milestone, {:copy, " "})
    assert {:ok, id} = Explore.apply_route(scope, ws, milestone, {:copy, "Act 2 route"})
    refute id == plan["id"]
    source = Builds.load(scope, plan["id"])
    assert source["sequence"] == 1
    assert source["allocated"] == plan["allocated"]
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.slots == ws.slots
    assert copy.items == ws.items
    assert copy.revision == ws.revision
    assert copy.plan["gear_baseline"] == 1
    refute copy.plan["gear"]
    refute copy.plan["skills"]
    refute copy.plan["gem_revision"]
    assert copy.plan["allocated"] == milestone.tree["allocated"]
    assert Builds.load(scope, id)["notes"] == plan["notes"]
    assert Builds.load(scope, id)["milestones"] == plan["milestones"]
    assert {:ok, _} = Explore.change(scope, copy, {:unequip, "main1"})
    assert {:ok, original} = Explore.open(scope, plan["id"])
    assert original.slots == ws.slots
    assert {:ok, token} = Builds.share(scope, id, 1)
    shared = Builds.shared(nil, token)
    refute shared["notes"]
    refute shared["equipment"]
    refute shared["items"]
    refute hd(shared["milestones"])["notes"]
  end

  test "replace changes only the current passive tree, Undo appends a guarded revision", ctx do
    %{ws: ws, scope: scope, plan: plan, goal: goal} = ctx
    assert {:ok, %{routes: [route]}} = Explore.routes(scope, ws, 0, goal)
    original = Builds.load(scope, plan["id"])
    assert {:ok, {updated, undo}} = Explore.apply_route(scope, ws, route, :replace)
    assert updated.plan["sequence"] == 2
    assert updated.plan["allocated"] == route.tree["allocated"]

    assert Map.drop(Builds.load(scope, plan["id"]), ~w(allocated sequence)) ==
             Map.drop(original, ~w(allocated sequence))

    assert {:error, :stale} = Explore.apply_route(scope, ws, route, :replace)
    assert {:ok, {restored, _}} = Explore.apply_route(scope, updated, undo, :replace)
    assert restored.plan["sequence"] == 3
    assert Builds.load(scope, plan["id"]) == %{original | "sequence" => 3}
    assert {:error, :stale} = Explore.apply_route(scope, restored, undo, :replace)
  end

  test "route actions always require the original owner, source revision and private collection", ctx do
    %{ws: ws, scope: scope, goal: goal} = ctx
    stranger = user_scope_fixture()
    assert {:error, :unavailable} = Explore.routes(stranger, ws, :current, goal)
    assert {:error, :unavailable} = Explore.routes(nil, ws, :current, goal)
    assert {:error, :invalid} = Explore.routes(scope, ws, -1, goal)
    assert {:ok, %{routes: [result | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:error, :unavailable} = Explore.replacement(stranger, ws, result)
    assert {:error, :unavailable} = Explore.apply_route(stranger, ws, result, {:copy, "Test"})
    assert {:error, :stale} = Explore.apply_route(scope, workspace(scope), result, :replace)
    assert {:ok, _} = Explore.change(scope, ws, {:level, 60})
    assert {:error, :stale} = Explore.routes(scope, ws, :current, goal)
    assert {:error, :stale} = Explore.replacement(scope, ws, result)
    assert {:error, :stale} = Explore.apply_route(scope, ws, result, :replace)
  end

  test "a second concurrent search is declined, and the next one can run", ctx do
    %{ws: ws, scope: scope, goal: goal} = ctx
    parent = self()

    job =
      Task.async(fn ->
        :global.trans(
          {Routing, self()},
          fn ->
            send(parent, :locked)

            receive do
              :release -> :ok
            end
          end,
          [node()],
          0
        )
      end)

    assert_receive :locked
    assert {:error, :busy} = Explore.routes(scope, ws, :current, goal)
    send(job.pid, :release)
    Task.await(job)
    assert {:ok, _} = Explore.routes(scope, ws, :current, goal)
  end

  test "an intentional conflict is kept and identified, even on an empty guide", ctx do
    %{ws: ws, scope: scope, goal: goal} = ctx
    conflicting = %{goal | pins: Map.put(goal.pins, "63759", true)}
    assert {:ok, %{routes: [result]}} = Explore.routes(scope, ws, 0, conflicting)
    assert result.tree["allocated"]["22050"] and result.tree["allocated"]["63759"]
    assert Enum.any?(result.changes["1"].gained, &String.contains?(&1, "Extra ordinary poison capacity is blocked"))
  end

  test "adding a third weapon set checks all-set skill requirements on that set", %{scope: scope, plan: plan} do
    {:ok, tree} = Trees.fetch(plan["revision"])
    source = Yap.Builds.Plan.new(tree, "Duelist", false) |> Map.merge(Map.take(plan, ~w(gem_revision skills)))
    ws = workspace(scope, source)
    goal = %Objective{ascendancy: "Duelist1", pins: %{"50042" => true}}
    assert {:ok, %{routes: [route]}} = Explore.routes(scope, ws, :current, goal)
    assert route.changes["3"].introduced
    assert route.changes["3"].missing_weapons == ["Viper Strike"]
    assert [%{name: "Viper Strike", weapon: :missing, requires: ["Dagger"]}] = route.changes["3"].skills
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Three weapons"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert {:ok, %{skills: [%{weapon: :missing}]}} = Explore.report(scope, copy, :current, "3")
  end

  test "a refunded passive missing from numeric data keeps the comparison provisional", %{scope: scope} do
    ws = workspace(scope, put_in(shadow(), ["allocated", "52980"], true))
    goal = %Objective{ascendancy: "Shadow1", pins: %{"33755" => true}, excluded: MapSet.new(["52980"])}
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert route.delta.refunded == ["52980"]
    assert route.changes["1"].incomplete
    assert route.changes["2"].incomplete
  end

  test "cancelling the caller terminates its calculation workers" do
    parent = self()

    job =
      spawn(fn ->
        Yap.Calculations.compare([1, 2], fn _ ->
          send(parent, {:worker, self()})

          receive do
            :finish -> :ok
          end
        end)
      end)

    refs =
      for _ <- 1..min(2, System.schedulers_online()) do
        assert_receive {:worker, worker}, 1_000
        Process.monitor(worker)
      end

    Process.exit(job, {:shutdown, :cancel})
    for ref <- refs, do: assert_receive({:DOWN, ^ref, :process, _, _}, 1_000)
  end

  test "a route with more refunds can be the only one that lets you equip an item", %{scope: scope, ws: ws} do
    helm = item("base:Metadata/Items/Armours/Helmets/FourHelmetStr6")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, helm, "helmet", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", pins: %{"20677" => true}, travel: "str"}
    assert {:ok, %{routes: routes}} = Explore.routes(scope, ws, :current, goal)
    assert [extend, reuse, fresh] = Enum.map(routes, & &1.mode)
    assert {extend, reuse, fresh} == {:keep, :reuse, :fresh}
    [original, retained, replacement] = routes
    assert original.changes["1"].blocked["helmet"]
    assert retained.changes["1"].blocked["helmet"]
    assert replacement.budget.passive == retained.budget.passive
    assert replacement.changes["1"].unblocked == ["helmet"]
  end
end
