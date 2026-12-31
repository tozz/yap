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
    goal = poison_goal(tree, plan, :lethal)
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

  test "insert a preview at any position and undo it without moving the restored Gear baseline", ctx do
    %{scope: scope, plan: plan, goal: goal} = ctx
    plan = Map.merge(plan, %{"id" => Ecto.UUID.generate(), "gear_baseline" => 1})
    ws = workspace(scope, plan)
    before = Builds.load(scope, plan["id"])
    {:ok, %{routes: [proposal | _]}} = Explore.routes(scope, ws, :current, goal)

    for index <- [-1, nil, 3, 0.5] do
      assert {:error, :position} = Explore.apply_route(scope, ws, proposal, {:milestone, "Early", index})
    end

    for title <- [" ", nil, String.duplicate("x", 61)] do
      assert {:error, :invalid} = Explore.apply_route(scope, ws, proposal, {:milestone, title, 0})
    end

    assert Builds.load(scope, plan["id"]) == before
    assert {:ok, {saved, undo}} = Explore.apply_route(scope, ws, proposal, {:milestone, "Act 2", 0})
    full = Builds.load(scope, plan["id"])

    assert Map.drop(full, ~w(sequence milestones gear_baseline)) ==
             Map.drop(before, ~w(sequence milestones gear_baseline))

    assert full["gear_baseline"] == 2
    [early | milestones] = full["milestones"]
    assert milestones == plan["milestones"]
    assert Routing.current_tree(early) == proposal.tree
    assert Map.take(early, ~w(gear skills)) == Map.take(plan, ~w(gear skills))
    refute Map.has_key?(early, "notes")
    assert {:error, :unavailable} = Explore.undo_route(user_scope_fixture(), saved, undo)
    assert {:ok, restored} = Explore.undo_route(scope, saved, undo)
    assert Builds.load(scope, plan["id"]) == %{before | "sequence" => 3}
    assert {:error, :stale} = Explore.undo_route(scope, restored, undo)

    {:ok, %{routes: [other]}} = Explore.routes(scope, restored, 1, goal)
    assert {:ok, {next, _}} = Explore.apply_route(scope, restored, other, {:milestone, "From later", 1})
    assert next.plan["gear_baseline"] == 1
    assert Enum.at(next.plan["milestones"], 1) == Map.put(other.tree, "title", "From later")
  end

  test "first milestone undo restores an absent list, and a full guide rejects additional snapshots", ctx do
    %{scope: scope, plan: plan, goal: goal} = ctx
    draft = plan |> Map.delete("milestones") |> Map.put("id", Ecto.UUID.generate())
    ws = workspace(scope, draft)
    {:ok, %{routes: [proposal | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:ok, {saved, undo}} = Explore.apply_route(scope, ws, proposal, {:milestone, "Start", 0})
    assert {:ok, restored} = Explore.undo_route(scope, saved, undo)
    refute Map.has_key?(restored.plan, "milestones")

    full = Map.put(draft, "milestones", List.duplicate(hd(plan["milestones"]), Builds.Plan.max_milestones()))
    ws = workspace(scope, %{full | "id" => Ecto.UUID.generate()})
    {:ok, %{routes: [proposal | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:error, :milestone_limit} = Explore.apply_route(scope, ws, proposal, {:milestone, "Start", 0})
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
    assert {:ok, restored} = Explore.undo_route(scope, updated, undo)
    assert restored.plan["sequence"] == 3
    assert Builds.load(scope, plan["id"]) == %{original | "sequence" => 3}
    assert {:error, :stale} = Explore.undo_route(scope, restored, undo)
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

  test "a weighted detour can meet all three targets below the price of extending the shortest path", ctx do
    %{scope: scope, ws: ws, goal: goal} = ctx
    goal = %{goal | pins: Map.new(~w(33755 42959 22050), &{&1, true}), weights: %{skill_speed: 9}}
    assert {:ok, %{routes: routes}} = Explore.routes(scope, ws, :current, goal)
    modes = Map.new(routes, &{&1.mode, &1})
    assert modes.fresh.budget.passive == 26
    assert modes.reuse.budget.passive == 28
    assert %{cost: 4, benefits: [skill_speed: 8]} = Enum.find(modes.fresh.insights.nearby, &(&1.key == "49220"))
    assert %{cost: 1} = Enum.find(modes.reuse.insights.nearby, &(&1.key == "49220"))
    assert modes.fresh.insights.benefits == []
    refute modes.fresh.tree["allocated"]["49220"]

    limited = %{goal | level: 29, campaign: 0}
    assert {:ok, %{routes: [best | _] = found}} = Explore.routes(scope, ws, :current, limited)
    assert best.mode == :weighted
    assert best.budget.passive == 28
    assert best.tree["allocated"]["49220"]
    assert best.insights.benefits == [skill_speed: 8]
    assert Enum.all?(found, &(&1.budget.passive <= 28 and &1.budget.ascendancy == 2))
    assert {:ok, %{routes: other}} = Explore.routes(scope, ws, :current, %{goal | excluded: MapSet.new(["49220"])})
    refute Enum.any?(other, & &1.tree["allocated"]["49220"])
    refute Enum.any?(Enum.flat_map(other, & &1.insights.nearby), &(&1.key == "49220"))
  end

  test "same-cost comparisons avoid duplicating a strictly better low-refund path", ctx do
    %{scope: scope, goal: goal} = ctx
    ws = workspace(scope, shadow([]))
    start = %Objective{kind: :tree, level: 75, campaign: 0, weights: %{attack_damage: 8, skill_speed: 4}}
    assert {:ok, %{routes: [full | _]}} = Explore.routes(scope, ws, :current, start)
    assert {:ok, {next, _}} = Explore.apply_route(scope, ws, full, :replace)
    trial = %{goal | level: 35, campaign: 0, weights: %{poison: 8}}
    assert {:ok, %{routes: routes}} = Explore.routes(scope, next, :current, trial)
    best = hd(routes)
    cheaper = Enum.find(routes, &(&1.mode == :economical))
    assert cheaper.delta.totals.refunded < best.delta.totals.refunded
    low = Keyword.fetch!(cheaper.insights.benefits, :poison)
    high = Keyword.fetch!(best.insights.benefits, :poison)
    assert is_number(low) and is_number(high) and low < high
    refute Enum.any?(routes, &(&1.mode == :trade))
  end

  test "different numeric priorities compete at the same spend and show only purchased modifiers", ctx do
    %{scope: scope, ws: ws, goal: goal} = ctx
    pins = Map.new(~w(33755 42959 22050), &{&1, true})
    offense = %{goal | pins: pins, weights: %{poison: 8, life_percent: 2}}
    life = %{offense | weights: %{poison: 2, life_percent: 8}}
    assert {:ok, %{routes: [a | others]}} = Explore.routes(scope, ws, :current, offense)

    assert Enum.any?(others, fn route ->
             route.budget.passive == a.budget.passive and
               route.insights.benefits[:poison] < a.insights.benefits[:poison] and
               length(route.delta.refunded) < length(a.delta.refunded)
           end)

    assert {:ok, %{routes: [b | _]}} = Explore.routes(scope, ws, :current, life)
    assert a.budget.passive == b.budget.passive
    assert a.budget.passive <= 34
    assert b.insights.benefits[:life_percent] == 3
    refute a.insights.benefits[:life_percent]
    assert Keyword.fetch!(a.insights.benefits, :poison) > Keyword.fetch!(b.insights.benefits, :poison)
    assert b.tree["allocated"]["35031"]
    assert Enum.any?(a.insights.nearby, &(&1.key == "35031"))

    for r <- [a, b] do
      assert Map.take(r.tree["allocated"], Map.keys(pins)) == pins
      copy = %{ws | plan: Routing.project(ws.plan, r, :copy)}
      assert {:ok, report} = Explore.report(scope, copy, :current, "1")
      assert report.poison.repeat_bonus == r.insights.benefits[:poison]
      assert report.poison.opening_bonus == report.poison.repeat_bonus + 60
      assert report.totals[:life_percent] == r.insights.benefits[:life_percent]
      assert Enum.all?(r.insights.sources, &Map.has_key?(r.tree["allocated"], &1.key))
    end

    reuse = %{offense | weights: %{refunds: 10, poison: 1}}
    assert {:ok, %{routes: [thrifty | _]}} = Explore.routes(scope, ws, :current, reuse)
    assert thrifty.delta.refunded == []
  end

  test "a fitted travel choice survives saving, recalculation and Undo without changing the guide", ctx do
    %{scope: scope, ws: ws, plan: plan, goal: goal} = ctx
    knife = item("base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger4")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, knife, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:level, 40})
    goal = %{goal | kind: :tree, level: 18, campaign: 0, pins: %{"33755" => true}, weights: %{poison: 8}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert route.travel_changes == %{int: 1}
    assert [key] = route.delta.changed
    assert route.tree["allocated"][key] == "int" and plan["allocated"][key] == "dex"
    assert route.changes["1"].unblocked == ["main1"]
    assert route.saved_changes["1"].unblocked == ["main1"]
    assert {:ok, {saved, undo}} = Explore.apply_route(scope, ws, route, :replace)

    assert {:ok, reopened} = Explore.open(scope, plan["id"])
    assert reopened.plan["allocated"] == route.tree["allocated"]
    assert Builds.load(scope, plan["id"])["milestones"] == plan["milestones"]
    assert reopened.goals.data["travel"] == "dex"
    assert reopened.level == 40
    assert {:ok, report} = Explore.report(scope, reopened, :current, "1")
    assert report.attributes.int == 16
    assert report.blocked == %{}
    assert [%{name: "Viper Strike", weapon: :matched}] = report.skills
    assert {:ok, %{routes: [again | _]}} = Explore.routes(scope, reopened, :current, goal)
    assert again.travel_changes == %{} and again.tree == route.tree

    assert {:ok, restored} = Explore.undo_route(scope, saved, undo)
    assert restored.plan["allocated"] == plan["allocated"]
    assert {:ok, report} = Explore.report(scope, restored, :current, "1")
    assert report.blocked["main1"]
  end

  test "an Intelligence detour can enable a dagger and Viper Strike once the item level is reached", %{scope: scope} do
    plan = shadow([])
    {:ok, tree} = Trees.fetch(plan["revision"])
    ws = workspace(scope, plan)
    weapon = item("base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger4") |> Map.put("required_level", "45")
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})

    for style <- [:lethal, :stacking] do
      goal = %{poison_goal(tree, plan, style) | campaign: 0, level: 44, weights: %{poison: 10}}
      assert {:ok, %{routes: locked}} = Explore.routes(scope, ws, :current, goal)
      assert Enum.all?(locked, &(&1.changes["1"].shortfalls == [] and &1.changes["1"].blocked["main1"] != nil))
      assert {:ok, %{routes: [best | _]}} = Explore.routes(scope, ws, :current, %{goal | level: 45})
      assert best.changes["1"].unblocked == ["main1"]
      assert [%{name: "Viper Strike", weapon: :matched}] = best.changes["1"].skills
      assert best.changes["2"].missing_weapons == ["Viper Strike"]
      assert best.budget.passive <= 44
    end
  end

  test "complete trees can take a long Intelligence path for Viper Strike on both weapon sets", ctx do
    %{scope: scope, goal: goal} = ctx
    ws = workspace(scope, shadow([]))
    weapon = "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger"
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(weapon <> "5Endgame"), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(weapon <> "3"), "main2", :current, "2"})

    for pins <- [goal.pins, %{}] do
      trial = %{
        goal
        | kind: :tree,
          pins: pins,
          level: 85,
          campaign: 24,
          weights: %{poison: 8, life_percent: 4, evasion_percent: 2}
      }

      assert {:ok, %{routes: [best | _]}} = Explore.routes(scope, ws, :current, trial)
      assert best.budget.passive <= 108
      assert Keyword.fetch!(best.insights.benefits, :poison) > 100

      for set <- ~w(1 2) do
        assert best.changes[set].blocked == %{}
        assert best.changes[set].missing_weapons == []
        assert [%{name: "Viper Strike", weapon: :matched}] = best.changes[set].skills
      end
    end
  end

  test "a complete tree can reach a distant equipment requirement and refit after choosing clusters", %{scope: scope} do
    ws = workspace(scope, shadow([]))
    helmet = item("base:Metadata/Items/Armours/Helmets/FourHelmetStrInt2")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, helmet, "helmet", :current, "1"})
    goal = %Objective{kind: :tree, ascendancy: "Shadow1", level: 16, campaign: 0, weights: %{poison: 8}}
    assert {:ok, %{routes: [early | _]}} = Explore.routes(scope, ws, :current, goal)
    assert early.budget.passive <= 15
    assert early.changes["1"].unblocked == ["helmet"]

    goal = %{goal | level: 85, campaign: 24}
    assert {:ok, %{routes: [late | _]}} = Explore.routes(scope, ws, :current, goal)
    assert late.changes["1"].unblocked == ["helmet"]
    assert Keyword.fetch!(late.insights.benefits, :poison) >= 379
  end

  test "a complete Duelist tree can keep Viper Strike on a more demanding third set", %{scope: scope, plan: plan} do
    {:ok, tree} = Trees.fetch(plan["revision"])

    source =
      Yap.Builds.Plan.new(tree, "Duelist", false)
      |> Map.merge(Map.take(plan, ~w(gem_revision skills)))
      |> Map.merge(%{"ascendancy" => "Duelist1", "allocated" => %{"34463" => true, "50042" => true}})

    ws =
      Enum.reduce([{"1", "3"}, {"2", "5"}, {"3", "8"}], workspace(scope, source), fn {set, base}, ws ->
        weapon = item("base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger" <> base)
        {:ok, updated} = Explore.change(scope, ws, {:save, nil, weapon, "main" <> set, :current, set})
        updated
      end)

    goal = %Objective{kind: :tree, ascendancy: "Duelist1", level: 85, campaign: 24, weights: %{faster: 8}}
    assert {:ok, %{routes: [best | _]}} = Explore.routes(scope, ws, :current, goal)
    assert best.tree["allocated"]["50042"]
    assert best.budget.passive <= best.budget.limit
    assert best.insights.benefits[:faster] == 62

    for set <- ~w(1 2 3) do
      assert best.changes[set].blocked == %{}
      assert best.changes[set].missing_weapons == []
    end
  end

  test "a second set can need more of the same attribute and an incompatible weapon cannot consume the detour", ctx do
    %{scope: scope, goal: goal} = ctx
    ws = workspace(scope, shadow([]))
    weapon = "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger"
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(weapon <> "5"), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(weapon <> "4"), "main2", :current, "2"})
    trial = %{goal | campaign: 0, weights: %{poison: 10}}
    assert {:ok, %{routes: [best | _]}} = Explore.routes(scope, ws, :current, trial)
    assert best.changes["1"].unblocked == ["main1"]
    assert best.changes["2"].unblocked == ["main2"]

    empty = workspace(scope, shadow([]))
    helmet = item("base:Metadata/Items/Armours/Helmets/FourHelmetDex2")
    {:ok, empty} = Explore.change(scope, empty, {:save, nil, helmet, "helmet", :current, "1"})
    {:ok, empty} = Explore.change(scope, empty, {:save, nil, item(weapon <> "3"), "off1", :current, "1"})
    test = %{trial | pins: %{"10364" => true}, level: 11}
    assert {:ok, %{routes: [wearable | _]}} = Explore.routes(scope, empty, :current, test)
    assert wearable.changes["1"].unblocked == ["helmet"]
    assert wearable.changes["1"].blocked == %{"off1" => ["Equip a compatible main weapon first."]}
    assert wearable.budget.passive == 3
  end

  test "the target level applies to both sides of every equipment comparison, never to the saved guide", ctx do
    %{scope: scope, ws: ws, goal: goal} = ctx
    weapon = Map.put(item(dagger()), "required_level", "45")
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    assert {:ok, %{blocked: blocked}} = Explore.report(scope, ws, :current, "1")
    refute blocked["main1"]
    trial = %{goal | level: 40, campaign: 0, weights: %{poison: 10}}
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, 0, trial)
    assert route.changes["1"].blocked["main1"]
    assert "main1" in route.changes["1"].already_blocked
    assert {:ok, replace} = Explore.replacement(scope, ws, route)
    assert replace.changes["1"].blocked["main1"]
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "At 40"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.level == 100
    assert copy.plan["allocated"] == route.tree["allocated"]
    assert Map.take(copy.plan, ~w(weights level campaign insights)) == %{}
    assert copy.plan["milestones"] == ws.plan["milestones"]
  end
end
