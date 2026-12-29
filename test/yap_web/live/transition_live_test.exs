defmodule YapWeb.TransitionLiveTest do
  use YapWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Builds, Explore}

  setup %{conn: conn} do
    scope = user_scope_fixture()
    %{scope: scope, conn: log_in_user(conn, scope.user)}
  end

  defp click(view, selector), do: view |> element(selector) |> render_click()

  test "pasting Plaguefinger in My stash rechecks the open comparison without equipping it", %{conn: conn, scope: scope} do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    spare = Map.put(measured_dagger(physical: {20, 40}, fire: {30, 60}), "label", "Ember")
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, spare, "main1", :current, "1"})
    id = ws.plan["id"]
    {:ok, view, _} = live(conn, ~p"/builds/#{id}/explore?view=progression")
    render_async(view)
    click(view, "#show-transitions")
    render_async(view)
    assert has_element?(view, "#transition-advice", "Wait for Plaguefinger")
    assert has_element?(view, "#transition-result [data-game-tip]", "Viper Strike")
    assert has_element?(view, "#transition-options", "Ember alone")
    for value <- ~w(1249.52 925.57 1745.36), do: assert(has_element?(view, "#transition-options", value))
    assert has_element?(view, "#transition-tree", "0 refunds")
    assert has_element?(view, "#swap-gloves", "Missing")
    assert has_element?(view, "#transition-set-2", "Check the equipped weapon")

    {:ok, stash, _} = live(conn, ~p"/stash?build=#{id}")
    click(stash, "#add-item")
    stash |> form("#read-item", equipment: %{text: "Rarity: Unique\nPlaguefinger\n--------"}) |> render_submit()
    assert has_element?(stash, "#owned-item")
    stash |> form("#owned-item") |> render_submit()
    assert has_element?(stash, "#stash-details", "Plaguefinger")
    render_async(view)
    refute has_element?(view, "#explore-stale")
    assert has_element?(view, "#transition-advice", "Equip both items together")
    assert has_element?(view, "#transition-result", "beat your current gear")
    assert has_element?(view, "#swap-gloves", "In your stash")
    assert {:ok, updated} = Explore.open(scope, id)
    assert updated.slots == ws.slots
    assert updated.plan == ws.plan
    assert map_size(updated.items) == map_size(ws.items) + 1

    assert {:ok, _} = Explore.availability(scope, updated, {:exclude, "unique:97"})
    render_async(view)
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#transition-advice")
  end

  test "an upgrade on the destination tree can still lose poison against the starting milestone", %{
    conn: conn,
    scope: scope
  } do
    plan = poison_assassin()

    initial =
      Map.take(plan, ~w(ascendancy allocated))
      |> Map.merge(%{"skills" => shadow()["skills"], "title" => "Deadly Poison"})

    ws = workspace(scope, Map.put(plan, "milestones", [initial]))
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    mixed = measured_dagger(physical: {20, 40}, fire: {14, 28})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, mixed, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:97"), "gloves", :current, "1"})

    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=transitions&milestone=0")
    render_async(view)
    assert has_element?(view, "#transition-options", "Together")
    assert has_element?(view, "#transition-checks", "opening poison is weaker")
    assert has_element?(view, "#transition-result [data-direction=loss]", "-28.04%")
    refute has_element?(view, "#transition-result", "beat your current gear")
  end

  test "a general comparison reports pending and insufficient Spirit on the destination", %{conn: conn, scope: scope} do
    start = %{"allocated" => %{}, "ascendancy" => nil, "title" => "Start"}
    wolf = %{"id" => "SkillGemWolfPack", "set" => "1", "supports" => []}
    ws = workspace(scope, Map.merge(shadow([]), %{"skills" => [wolf], "milestones" => [start]}))
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=transitions&milestone=0")
    render_async(view)
    result = "#transition-options > div:last-child dd"
    assert has_element?(view, result, "Check Spirit")
    view |> form("#transition-spirit", spirit: %{"1" => %{total: 15, cost: 60}}) |> render_change()
    assert has_element?(view, result, "Insufficient Spirit")

    # An unrelated save can reach the database just before our form event.
    pending = form(view, "#transition-spirit", spirit: %{"1" => %{total: 60, cost: 60}})
    change_level_without_notification(scope, workspace(scope, shadow()), 80)
    render_change(pending)
    render_async(view)
    assert has_element?(view, result, "Checks pass")
  end

  test "Spirit balances use both observed readings, stay local and reset on an equipment change", %{
    conn: conn,
    scope: scope
  } do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    staff = item("unique:443", %{"all" => 12, "spirit" => 153})
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"life" => 0, "int" => 5, "str" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, staff, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, boots, "boots", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=transitions")
    render_async(view)
    assert has_element?(view, "#transition-advice", "Check Spirit")
    assert has_element?(view, "#transition-set-1 [data-game-tip]", "Tame Beast")
    values = %{"1" => %{total: 153, cost: 170}, "2" => %{total: 100, cost: 60}}
    view |> form("#transition-spirit", spirit: values) |> render_change()
    assert has_element?(view, "#transition-checks", "needs 17 more Spirit")
    assert has_element?(view, "#transition-set-1 [role=status]", "17 more Spirit needed")
    {:ok, _} = Explore.change(scope, workspace(scope, shadow()), {:level, 80})
    render_async(view)
    assert has_element?(view, "#spirit-total-1[value='153']")
    assert has_element?(view, "#transition-set-1 [role=status]", "17 more Spirit needed")
    {:ok, ws} = Explore.open(scope, ws.plan["id"])
    view |> form("#transition-spirit", spirit: put_in(values, ["1", :cost], 120)) |> render_change()
    assert has_element?(view, "#transition-advice", "Equip both")
    assert has_element?(view, "#transition-set-1", "33 Spirit left")
    assert has_element?(view, "#transition-result", "fits on every checked set")
    refute has_element?(view, "#transition-checks")
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])

    {:ok, _} = Explore.change(scope, ws, {:level, 63})
    send(view.pid, :stash_changed)
    render_async(view)
    assert has_element?(view, "#transition-advice", "Check Spirit")
    refute has_element?(view, "#spirit-total-1[value='153']")
    refute has_element?(view, "#transition-set-1", "33 Spirit left")
  end

  test "compare any two snapshots, change set and inspect skills, supports and passives", %{scope: scope, conn: conn} do
    early = Map.take(shadow([]), ~w(allocated ascendancy skills)) |> Map.put("title", "Start")
    later = Map.take(shadow(), ~w(allocated ascendancy skills)) |> Map.put("title", "Before gloves")
    plan = Map.put(poison_assassin(), "milestones", [early, later])
    ws = workspace(scope, plan)
    {:ok, view, _} = live(conn, ~p"/builds/#{plan["id"]}/explore?view=transitions&milestone=0")
    render_async(view)
    assert has_element?(view, "#transition-to option[value='1'][selected]")
    assert has_element?(view, "#transition-tree", "19 added")
    assert has_element?(view, "#transition-tree [data-game-tip]")
    assert has_element?(view, "#transition-tree [data-game-tip]", "Attribute (DEX) ×")
    view |> form("#transition-snapshots", %{at: "current", to: "0"}) |> render_change()
    render_async(view)
    assert has_element?(view, "#transition-tree", "#{map_size(plan["allocated"])} refunds")
    assert has_element?(view, "#transition-tree [data-game-tip]", "×")
    assert has_element?(view, "#transition-skills [data-game-tip]", "Deadly Poison")
    click(view, "#explore-set-2")
    render_async(view)
    assert has_element?(view, "#transition-to option[value='0'][selected]")
    assert has_element?(view, "#transition-result", "Set II")
    click(view, "#plan-milestones")
    render_async(view)
    assert has_element?(view, "#progression-stage")
    refute has_element?(view, "#transition-result")
    assert Builds.load(scope, plan["id"]) == ws.plan
  end

  test "Spirit input cannot revive a transition after the item is excluded in another tab", %{scope: scope, conn: conn} do
    ws = workspace(scope, put_in(spirit_walker(), ["allocated", "1140"], "int"))
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})

    {:ok, ws} =
      Explore.change(
        scope,
        ws,
        {:spare, nil, item("unique:443", %{"all" => 12, "spirit" => 153}), "main1", :current, "1"}
      )

    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=transitions")
    render_async(view)
    assert has_element?(view, "#transition-advice", "Check Spirit")

    pending =
      form(view, "#transition-spirit", spirit: %{"1" => %{total: 153, cost: 120}, "2" => %{total: 100, cost: 60}})

    # Commit the rule before the PubSub notification reaches the form.
    rules = %{ws.availability | excluded: MapSet.new(["unique:443"])}
    data = Explore.Availability.store(ws.goals.data, ws.revision, rules)
    {:ok, _} = Explore.Goals.store(scope, ws.plan, ws.goals, data)
    render_change(pending)
    render_async(view)
    refute has_element?(view, "#transition-advice", "Ready to equip Sylvan")
    assert has_element?(view, "#explore-stale")
  end

  test "a detour to enter the destination gem rank preserves both chosen snapshots", %{conn: conn, scope: scope} do
    early = Map.take(shadow([]), ~w(allocated ascendancy)) |> Map.put("title", "Start")
    middle = Map.take(shadow(), ~w(allocated ascendancy skills)) |> Map.put("title", "Midpoint")
    ws = workspace(scope, Map.put(poison_assassin(), "milestones", [early, middle]))
    {:ok, _} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=transitions&milestone=0&to=current")
    render_async(view)
    click(view, "#show-transitions")
    render_async(view)
    assert has_element?(view, "#transition-to option[value='current'][selected]")
    click(view, "#transition-equipment")
    assert has_element?(view, "#viper-gem-level")
    click(view, "#show-progression")
    render_async(view)
    click(view, "#show-transitions")
    render_async(view)
    assert has_element?(view, "#transition-from option[value='0'][selected]")
    assert has_element?(view, "#transition-to option[value='current'][selected]")
  end

  test "a newly opened third set is selectable and has no invented baseline", %{scope: scope, conn: conn} do
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])

    plan =
      Map.merge(Builds.Plan.new(tree, "Duelist", false), %{
        "ascendancy" => "Duelist1",
        "allocated" => %{"34463" => true, "50042" => true},
        "gear_revision" => Yap.Gear.latest()["1.0.1"],
        "gear" => %{"off3" => %{"item" => "unique:443", "importance" => "essential"}},
        "milestones" => [%{"ascendancy" => nil, "title" => "Start", "allocated" => %{}}]
      })

    _ = workspace(scope, plan)
    {:ok, view, _} = live(conn, ~p"/builds/#{plan["id"]}/explore?view=transitions&milestone=0&to=current&set=3")
    render_async(view)
    assert has_element?(view, "#explore-set-3[aria-pressed=true]")
    assert has_element?(view, "#transition-options", "Set not open")
    assert has_element?(view, "#transition-set-3", "New weapon set")
  end

  test "only changes to the chosen build invalidate its planning views", %{conn: conn, scope: scope} do
    ws = workspace(scope, shadow())
    other = workspace(scope, shadow([]))
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=transitions")
    render_async(view)
    assert has_element?(view, "#transition-advice")
    assert {:ok, _} = Explore.availability(scope, other, {:exclude, "unique:97"})
    refute has_element?(view, "#explore-stale")

    goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", pins: %{"10364" => true}}
    assert {:ok, _} = Explore.save_goal(scope, ws, :current, goal)
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#transition-advice")
  end
end
