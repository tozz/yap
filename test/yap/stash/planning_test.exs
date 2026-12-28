defmodule Yap.Stash.PlanningTest do
  use Yap.DataCase, async: false
  alias Yap.{Builds, Explore, Stash, Trees}
  alias Yap.Stash.{Rollover, Season}
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  defp start(scope, mode) do
    {:ok, review} = Rollover.preview(scope, Season.active(scope), {:start, "New", mode})
    {:ok, next} = Rollover.confirm(scope, review)
    next
  end

  test "a generated copy keeps the original build's stash and actual equipment in an archive" do
    scope = user_scope_fixture()
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    active = start(scope, :archive)
    {:ok, ws} = Explore.open(scope, ws.plan["id"])
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    goal = poison_goal(tree, ws.plan, :stacking)
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Archived guide"})
    {:ok, copy} = Explore.open(scope, id)
    assert copy.stash.id == ws.stash.id and copy.stash.id != active.id
    assert copy.slots == ws.slots and copy.items == ws.items
    assert {:ok, %{rows: []}} = Stash.open(scope)
    assert {:ok, %{rows: [row]}} = Stash.open(scope, ws.stash.id)
    assert length(row.used) == 2
  end

  test "new character previews cannot cross even two empty seasons with identical versions" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Shadow")
    d = %{d | level: 1, campaign: 0, ascendancy_points: 0, mechanic: :stack, ascendancy: "Shadow1"}

    previews =
      for draft <- [d, %{d | use_owned: true}] do
        {:ok, %{choices: [preview]}} = CharacterPlan.generate(scope, draft)
        preview
      end

    fresh = start(scope, :archive)

    for preview <- previews do
      assert {:error, :stale} = CharacterPlan.encounter(scope, preview, %{})
      assert {:error, :stale} = CharacterPlan.combat(scope, preview, %{})
      assert {:error, :stale} = CharacterPlan.save(scope, preview.draft, preview, "Outdated")
      assert {:error, :stale} = CharacterPlan.generate(scope, preview.draft, preview.inventory_version)
    end

    assert Builds.list(scope) == []
    {:ok, %{choices: [valid]}} = CharacterPlan.generate(scope, d)
    assert {:ok, new} = CharacterPlan.save(scope, d, valid, "Current")
    assert Season.for_build(scope, new).id == fresh.id
  end
end
