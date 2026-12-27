defmodule Yap.Explore.GoalsTest do
  use Yap.DataCase, async: false

  alias Yap.{Builds, Explore, Trees}
  alias Yap.Calculations.Objective
  alias Yap.Explore.Goals
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup do
    scope = user_scope_fixture()
    ws = workspace(scope)
    {:ok, tree} = Trees.fetch(ws.plan["revision"])

    goal = %{
      poison_goal(tree, ws.plan, :stacking)
      | kind: :tree,
        weights: %{poison: 8, life_percent: 5, hit_unique: 3},
        travel: "int",
        level: 50,
        campaign: 8,
        ascendancy_points: 4
    }

    %{scope: scope, ws: ws, tree: tree, goal: goal}
  end

  test "only the owner can remember valid goals, separately from guide revisions and shares", ctx do
    %{scope: scope, ws: ws, tree: tree, goal: goal} = ctx
    id = ws.plan["id"]
    stranger = user_scope_fixture()
    before = Builds.list(scope)
    assert {:ok, token} = Builds.share(scope, id, 1)
    assert {:error, :unavailable} = Explore.save_goal(stranger, ws, :current, goal)
    assert {:error, :invalid} = Explore.save_goal(scope, ws, 0, goal)
    assert {:error, :priority} = Explore.save_goal(scope, ws, :current, %{goal | weights: %{poison: 11}})
    assert {:ok, saved} = Explore.save_goal(scope, ws, :current, goal)
    assert {:ok, ^saved} = Explore.open(scope, id)
    assert {^goal, false} = Goals.restore(tree, "Shadow", ws.plan, saved.goals)
    assert Builds.list(scope) == before
    assert Builds.load(scope, id) == ws.plan
    assert {:ok, ^token} = Builds.share(scope, id, 1)
    assert Map.delete(Builds.shared(nil, token), "id") == Map.delete(ws.plan, "id")
    assert workspace(scope).goals == %Goals{}

    assert {:ok, 2} = Builds.save(scope, %{ws.plan | "name" => "Venom"})
    assert {:error, :stale} = Explore.save_goal(scope, saved, :current, %{goal | pins: %{}})
    assert {:ok, reopened} = Explore.open(scope, id)
    assert reopened.goals == saved.goals
  end

  test "another tab's edits invalidate both a draft and its checked proposal", ctx do
    %{scope: scope, ws: ws, goal: goal} = ctx
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:ok, latest} = Explore.save_goal(scope, ws, :current, goal)
    assert {:error, :stale} = Explore.save_goal(scope, ws, :current, %{goal | weights: %{}})
    assert {:error, :stale} = Explore.routes(scope, ws, :current, goal)
    assert {:error, :stale} = Explore.apply_route(scope, latest, route, :replace)
    assert {:error, :stale} = Explore.apply_route(scope, ws, route, {:milestone, "Early", 0})
    assert {:error, :stale} = Explore.apply_route(scope, ws, route, {:copy, "Early"})
  end

  test "private copies receive independent targets and an optional reset can be undone", ctx do
    %{scope: scope, ws: ws, goal: goal, tree: tree} = ctx
    assert {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {:ok, ws} = Explore.change_goals(scope, ws, :current, {:save, "Endgame", goal})
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "New Assassin"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert {^goal, false} = Goals.restore(tree, "Shadow", copy.plan, copy.goals)
    assert Goals.list(copy.goals) == Goals.list(ws.goals)
    [{key, _}] = Goals.list(copy.goals)
    assert {:ok, copy} = Explore.save_goal(scope, copy, :current, %{goal | pins: %{}, weights: %{}})
    assert {:ok, _} = Explore.change_goals(scope, copy, :current, {:delete, key})

    assert {:ok, original} = Explore.open(scope, ws.plan["id"])
    assert original.goals == ws.goals
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, original, :current, goal)
    invalid = %{route | tree: Map.put(route.tree, "allocated", %{"bad" => true})}
    assert {:error, :invalid} = Explore.apply_route(scope, original, invalid, :clear_weights)
    assert {:ok, ^original} = Explore.open(scope, ws.plan["id"])

    assert {:ok, {changed, undo}} = Explore.apply_route(scope, original, route, :clear_weights)
    assert {%{weights: %{} = weights} = cleared, false} = Goals.restore(tree, "Shadow", changed.plan, changed.goals)
    assert weights == %{}
    assert Goals.list(changed.goals) == Goals.list(ws.goals)
    assert cleared == %{goal | weights: %{}}
    assert {:ok, restored} = Explore.undo_route(scope, changed, undo)
    assert restored.goals.data == original.goals.data
    assert restored.plan["allocated"] == original.plan["allocated"]
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.goals.data["weights"] == %{}
    assert Goals.list(copy.goals) == []
  end

  test "named sets are scoped to one owner and build, including deletion and stale edits", ctx do
    %{scope: scope, ws: ws, goal: goal, tree: tree} = ctx
    other = workspace(scope)
    stranger = user_scope_fixture()
    assert {:error, :unavailable} = Explore.change_goals(stranger, ws, :current, {:save, "One", goal})

    for bad <- [nil, 2, ["test"], " ", "bad\0name", "\u200B", " \u200D\uFEFF", String.duplicate("x", 61)] do
      assert {:error, :goal_name} = Explore.change_goals(scope, ws, :current, {:save, bad, goal})
    end

    assert {:ok, saved} = Explore.change_goals(scope, ws, :current, {:save, "  One ", goal})
    assert [{key, %{"name" => "One"}}] = Goals.list(saved.goals)
    assert {:error, :duplicate_goal} = Explore.change_goals(scope, saved, :current, {:save, "oNE ", goal})

    for action <- [{:delete, key}, {:load, key}, {:replace, key, goal}] do
      assert {:error, :missing_goal} = Explore.change_goals(scope, other, :current, action)
      assert {:error, :unavailable} = Explore.change_goals(stranger, saved, :current, action)
    end

    assert {:ok, loaded} = Explore.change_goals(scope, saved, :current, {:load, key})
    assert {^goal, false} = Goals.restore(tree, "Shadow", loaded.plan, loaded.goals)
    assert {:error, :stale} = Explore.change_goals(scope, saved, :current, {:delete, key})
    assert {:error, :stale} = Explore.change_goals(scope, saved, :current, {:replace, key, goal})
    assert {:ok, latest} = Explore.change_goals(scope, loaded, :current, {:delete, key})
    assert {^goal, false} = Goals.restore(tree, "Shadow", latest.plan, latest.goals)
    assert Goals.list(latest.goals) == []
    assert Builds.load(scope, ws.plan["id"]) == ws.plan
    assert {:ok, token} = Builds.share(scope, ws.plan["id"], 1, true)
    assert Map.delete(Builds.shared(nil, token), "id") == Map.delete(ws.plan, "id")
  end

  test "goal set names compare canonical spellings", %{scope: scope, ws: ws, goal: goal} do
    assert {:ok, saved} = Explore.change_goals(scope, ws, :current, {:save, "  E\u0301clair ", goal})
    assert [{_, %{"name" => "Éclair"}}] = Goals.list(saved.goals)
    assert {:error, :duplicate_goal} = Explore.change_goals(scope, saved, :current, {:save, "éclair", goal})
  end

  test "a generic goal set follows a newly chosen Ascendancy without overwriting its saved settings", ctx do
    %{scope: scope, ws: ws, tree: tree} = ctx
    early = workspace(scope, Builds.Plan.new(tree, "Shadow", false))
    goal = %Objective{kind: :tree, weights: %{poison: 8}}
    assert {:ok, saved} = Explore.change_goals(scope, early, :current, {:save, "Any Shadow", goal})
    [{key, item}] = Goals.list(saved.goals)
    assert item["settings"]["level"] == early.level
    assert item["settings"]["campaign"] == tree.limits["quests"]
    assert item["settings"]["ascendancy_points"] == tree.limits["ascendancy"]
    assert {:ok, 2} = Builds.save(scope, %{early.plan | "ascendancy" => "Shadow1", "allocated" => %{"42596" => true}})
    assert {:ok, current} = Explore.open(scope, early.plan["id"])
    assert {:ok, loaded} = Explore.change_goals(scope, current, :current, {:load, key})
    assert {restored, false} = Goals.restore(tree, "Shadow", loaded.plan, loaded.goals)
    assert restored.ascendancy == "Shadow1"
    assert restored.weights == goal.weights
    assert Goals.list(loaded.goals) == [{key, item}]
    assert {:ok, changed} = Explore.change_goals(scope, loaded, :current, {:replace, key, restored})
    assert Goals.named(changed.goals)[key]["settings"]["ascendancy"] == ws.plan["ascendancy"]
  end

  test "the library has a bound and full libraries can still replace a set", ctx do
    %{scope: scope, ws: ws, goal: goal} = ctx

    full =
      Enum.reduce(1..Goals.limit(), ws, fn index, workspace ->
        {:ok, updated} = Explore.change_goals(scope, workspace, :current, {:save, "Set #{index}", goal})
        updated
      end)

    assert {:error, :goal_limit} = Explore.change_goals(scope, full, :current, {:save, "Overflow", goal})
    [{key, _} | _] = Goals.list(full.goals)
    assert {:ok, last} = Explore.change_goals(scope, full, :current, {:replace, key, %{goal | weights: %{poison: 2}}})
    assert length(Goals.list(last.goals)) == Goals.limit()
    assert Goals.named(last.goals)[key]["settings"]["weights"] == %{"poison" => 2}
  end

  test "promoting a milestone transfers its deferred pins without changing other snapshots", %{tree: tree} do
    plan = shadow([])
    state = Map.take(plan, ~w(allocated ascendancy))
    milestone = Map.put(state, "title", "Start")
    copy = Map.put(plan, "milestones", [milestone])
    active = %Goals{data: %{"ascendancy" => "Shadow2", "pins" => %{"10364" => true}}}

    for {at, expected} <- [{0, true}, {:current, false}] do
      goals = %Goals{data: Goals.for_tree(active, copy, at)}
      assert {_, ^expected} = Goals.restore(tree, "Shadow", milestone, goals)
      assert Goals.for_snapshot(goals, copy, :current) == goals.data

      promoted = %Goals{data: Goals.for_snapshot(goals, copy, 0)}
      assert {_, ^expected} = Goals.restore(tree, "Shadow", copy, promoted)
      assert {_, ^expected} = Goals.restore(tree, "Shadow", milestone, promoted)
      assert Map.drop(promoted.data, ["deferred_on"]) == active.data
    end
  end
end
