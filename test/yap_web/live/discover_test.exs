defmodule YapWeb.DiscoverTest do
  use YapWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Explore, Trees}
  alias Yap.Calculations.Objective

  setup %{conn: conn} do
    scope = user_scope_fixture()
    %{scope: scope, conn: log_in_user(conn, scope.user)}
  end

  test "the Equipment breakdown reflects Pure Brutality on Viper Strike", %{scope: scope, conn: conn} do
    plan =
      put_in(shadow([]), ["skills", Access.at(0), "supports"], ~w(SupportGemBrutalityThree SupportGemDeadlyPoisonTwo))

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "off1", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore")
    assert has_element?(view, "#requirement-0", "Pure Brutality prevents chaos damage")
    assert has_element?(view, "#requirement-0", "less hit damage")
    refute has_element?(view, "#requirement-0", "more poison magnitude")
    refute has_element?(view, "#interactions", "adds poison capacity")
  end

  test "a snapshot and set have their own permissions, skills and spare instances", %{scope: scope, conn: conn} do
    plan =
      Map.put(spirit_walker(), "milestones", [%{"title" => "Starting out", "ascendancy" => nil, "allocated" => %{}}])

    ws = workspace(scope, plan)

    ws =
      for {label, amount} <- [{"A", 125}, {"B", 159}], reduce: ws do
        ws ->
          item = Map.put(item("unique:443", %{"spirit" => amount}), "label", label)
          {:ok, next} = Explore.change(scope, ws, {:spare, nil, item, "main1", :current, "1"})
          next
      end

    {:ok, view, _} = live(conn, ~p"/builds/#{plan["id"]}/explore")
    view |> element("#show-discover") |> render_click()
    assert has_element?(view, "#show-discover[aria-pressed=true]")
    assert has_element?(view, "#current-mechanic", "Allowed in this set")
    assert has_element?(view, "#current-mechanic", "Trusted Kinship")
    assert has_element?(view, "#companion-reservation", "Tame Beast · Reservation unknown")
    assert has_element?(view, "#source-fostering", "Hypothetical")
    assert has_element?(view, "#source-effigy", "Owned")
    assert has_element?(view, "#source-effigy", "125")
    view |> element("#discover-three") |> render_click()
    refute has_element?(view, "#source-fostering")
    assert has_element?(view, "#current-mechanic", "No active source")
    view |> form("#choose-effigy", %{"choice" => %{"effigy" => "2-off1"}}) |> render_change()
    assert has_element?(view, "#source-effigy", "159")
    assert has_element?(view, "#pick-effigy option[value='2-off1'][selected]", "Off hand")
    view |> element("#explore-set-2") |> render_click()
    assert has_element?(view, "#discover-three[aria-pressed=true]")
    refute has_element?(view, "#companion-reservation", "Tame Beast · Reservation unknown")
    view |> form("#explore-snapshot", %{"at" => "0"}) |> render_change()
    view |> form("#choose-mechanic", %{"goal" => "two"}) |> render_change()
    assert has_element?(view, "#current-mechanic", "No active source")
    refute has_element?(view, "#current-mechanic", "Trusted Kinship")
    assert {:ok, ^ws} = Explore.open(scope, plan["id"])
  end

  test "Discover can pin a source without losing targets, weights or exclusions", %{scope: scope, conn: conn} do
    plan = spirit_walker()
    ws = workspace(scope, plan)
    {:ok, tree} = Trees.fetch(plan["revision"])

    goal = %{
      Objective.new(tree, "Huntress", plan)
      | kind: :tree,
        weights: %{life_percent: 5},
        pins: %{"39887" => true},
        excluded: MapSet.new(["15986"])
    }

    {:ok, _} = Explore.save_goal(scope, ws, :current, goal)
    {:ok, view, _} = live(conn, ~p"/builds/#{plan["id"]}/explore?view=discover&outcome=stack")
    refute has_element?(view, "#pin-building")
    assert has_element?(view, "#source-building", "Excluded in Routes")
    view |> element("#discover-two") |> render_click()
    view |> element("#pin-kinship") |> render_click()
    assert has_element?(view, "#show-routes[aria-pressed=true]")
    {:ok, updated} = Explore.open(scope, plan["id"])
    assert updated.goals.data["pins"] == %{"39887" => true, "41861" => true}
    assert updated.goals.data["weights"] == %{"life_percent" => 5}
    assert updated.goals.data["excluded"] == ["15986"]
    assert ws.plan == updated.plan
  end

  test "a stale pin cannot overwrite newer goals", %{scope: scope, conn: conn} do
    ws = workspace(scope)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover")
    assert has_element?(view, "#source-lethal")
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    {:ok, saved} = Explore.save_goal(scope, ws, :current, poison_goal(tree, ws.plan, :stacking))
    view |> element("#pin-lethal") |> render_click()
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#discover-view")
    assert {:ok, ^saved} = Explore.open(scope, ws.plan["id"])
  end

  test "the Assassin sees the downside of swapping a dagger and cannot stack with Lethal Venom", %{
    scope: scope,
    conn: conn
  } do
    ws = workspace(scope)
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover")
    assert has_element?(view, "#current-mechanic", "Conditional")
    assert has_element?(view, "#source-splinter", "Needs Dagger")
    assert has_element?(view, "#source-bite")
    assert has_element?(view, "#source-volley")
    view |> element("#discover-stack") |> render_click()
    assert has_element?(view, "#current-mechanic", "Blocked in this set")
    assert has_element?(view, "#source-snakebite", "Lethal Venom")
    assert has_element?(view, "#source-escalating")
    assert has_element?(view, "#source-viper", "Needs two daggers")
    view |> element("#discover-all_hits") |> render_click()
    assert has_element?(view, "#source-plaguefinger", "elemental ailments")
  end
end
