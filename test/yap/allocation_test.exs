defmodule Yap.AllocationTest do
  use Yap.DataCase

  import Yap.UsersFixtures
  alias Yap.{Builds, Trees}
  alias Yap.Builds.Plan

  setup do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    %{tree: tree}
  end

  defp limits(tree, level, quests) do
    %{tree | limits: %{tree.limits | "level" => level, "quests" => quests}}
  end

  defp plan(tree, class, asc, nodes) do
    draft = Plan.new(tree, class, false)
    %{draft | "ascendancy" => asc, "allocated" => nodes}
  end

  test "a route and the chosen effect are stored together on both pins" do
    scope = user_scope_fixture()

    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      path = %{"61461" => true, "42416" => "59542", "46854" => true, "12033" => true}
      draft = plan(tree, "Ranger", "Ranger1", path)
      assert {:ok, 1} = Builds.save(scope, draft)
      assert Builds.load(scope, draft["id"])["allocated"] == path

      for bad <- [true, "38004", 59542, nil, %{}, "int"] do
        assert {:error, :invalid} = Plan.validate(tree, put_in(draft, ["allocated", "42416"], bad))
      end

      assert {:ok, _} = Plan.validate(tree, put_in(draft, ["allocated", "42416"], "41875"))
      assert {:error, :invalid} = Plan.validate(tree, %{draft | "allocated" => Map.delete(path, "42416")})
    end
  end

  test "Path Seeker validates the chosen secondary root and its extra points", %{tree: tree} do
    draft = plan(tree, "Ranger", "Ranger3", %{"12183" => true, "16433" => "12795", "4739" => true, "22419" => "int"})
    tree = limits(tree, 1, 0)
    assert {:ok, _} = Plan.validate(tree, draft)
    assert {:error, :invalid} = Plan.validate(tree, put_in(draft, ["allocated", "16433"], "57253"))
    assert {:error, :invalid} = Plan.validate(tree, put_in(draft, ["allocated", "57253"], true))
    assert {:error, :invalid} = Plan.validate(tree, put_in(draft, ["allocated", "16433"], "37"))
  end

  test "a Warband requires its matching effect and a locked placeholder is never a skill", %{tree: tree} do
    draft = plan(tree, "Duelist", "Duelist1", %{"42459" => true, "635" => "20051", "5252" => true})
    assert {:ok, _} = Plan.validate(tree, draft)
    assert {:error, :invalid} = Plan.validate(tree, put_in(draft, ["allocated", "635"], "19993"))
    assert {:error, :invalid} = Plan.validate(tree, put_in(draft, ["allocated", "2714"], true))
    assert {:error, :invalid} = Plan.validate(tree, put_in(draft, ["allocated", "2349"], "20051"))
  end

  test "even free passives need every prerequisite", %{tree: tree} do
    nodes = Map.new(~w(26294 41401 37769 62743 62424 46070 28254), &{&1, true})
    draft = plan(tree, "Huntress", "Huntress2", nodes)
    assert {:ok, _} = Plan.validate(tree, draft)

    for key <- ~w(41401 62743 46070) do
      assert {:error, :invalid} = Plan.validate(tree, %{draft | "allocated" => Map.delete(nodes, key)})
    end
  end

  test "the longest set reserves points and overlapping branches never pay for the shared path", %{tree: tree} do
    plan = plan(tree, "Sorceress", nil, %{"4739" => true})
    sets = %{"1" => %{"18845" => true, "1755" => true}, "2" => %{"22419" => "dex"}}
    plan = Map.put(plan, "sets", sets)
    assert {:ok, _} = Plan.validate(limits(tree, 2, 2), plan)
    assert {:error, :invalid} = Plan.validate(limits(tree, 100, 1), plan)
    assert {:error, :invalid} = Plan.validate(limits(tree, 1, 2), plan)
    scope = user_scope_fixture()
    assert {:ok, 1} = Builds.save(scope, plan)
    assert Builds.load(scope, plan["id"])["sets"] == sets
    assert {:error, :conflict} = Builds.save(scope, Map.delete(plan, "sets"))
    assert {:ok, 1} = Builds.save(scope, plan)

    for bad <- [
          %{plan | "allocated" => %{}},
          %{plan | "sets" => nil},
          %{plan | "sets" => %{"1" => false}},
          %{plan | "sets" => %{"3" => %{}}},
          %{plan | "sets" => %{"weapon" => %{}}},
          put_in(plan, ["sets", "2", "4739"], true),
          put_in(plan, ["sets", "2", "22419"], true)
        ] do
      assert {:error, :invalid} = Plan.validate(tree, bad)
    end
  end

  test "weapon conversions respect actual points and free mastery limits", %{tree: tree} do
    master = plan(tree, "Duelist", "Duelist1", %{"34463" => true, "50042" => true})
    sets = %{"1" => %{"8478" => true}, "3" => %{"59915" => true, "32805" => true}}
    tree = limits(tree, 2, 0)
    plan = Map.put(master, "sets", sets)
    assert {:ok, _} = Plan.validate(tree, plan)
    assert {:error, :invalid} = Plan.validate(tree, put_in(plan, ["sets", "1", "32805"], true))
    assert {:error, :invalid} = Plan.validate(tree, put_in(master, ["allocated", "8478"], true))
    assert {:error, :invalid} = Plan.validate(tree, %{plan | "allocated" => %{"34463" => true}})
    weapon = plan(tree, "Mercenary", "Mercenary2", %{"51737" => true, "8272" => true})
    weapon = Map.put(weapon, "sets", %{"2" => %{"59915" => true}})
    assert {:ok, _} = Plan.validate(tree, weapon)
    assert {:error, :invalid} = Plan.validate(limits(tree, 1, 0), weapon)
    assert {:error, :invalid} = Plan.validate(tree, %{weapon | "allocated" => %{}})
  end
end
