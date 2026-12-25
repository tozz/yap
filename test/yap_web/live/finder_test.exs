defmodule YapWeb.FinderTest do
  use YapWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Builds, Explore}

  setup %{conn: conn} do
    scope = user_scope_fixture()
    state = shadow()
    first = %{"allocated" => %{}, "title" => "Act 2", "ascendancy" => nil, "notes" => "My early advice"}
    ws = workspace(scope, Map.merge(state, %{"notes" => "Guide text", "milestones" => [first]}))
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore")
    view |> element("#show-routes") |> render_click()
    %{scope: scope, ws: ws, view: view}
  end

  defp generate(view) do
    view |> element("#generate-routes") |> render_click()
    render_async(view, 5000)
  end

  defp projection(view) do
    view
    |> element("#route-map")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#route-map")
    |> LazyHTML.attribute("data-preview")
    |> hd()
    |> JSON.decode!()
  end

  test "generate, switch, confirm, replace and undo without changing notes or milestones", %{
    scope: scope,
    ws: ws,
    view: view
  } do
    assert has_element?(view, "#route-map[phx-hook=RouteMap]")
    assert has_element?(view, "#required-33755", "Instilled Venom")
    assert has_element?(view, "#required-43677", "Crippling Toxins")
    refute render(view) =~ "Guide text"
    generate(view)
    assert has_element?(view, "#preview-keep[aria-pressed=true]", "30 pts")
    assert has_element?(view, "#preview-reuse", "29 pts")
    assert has_element?(view, "#preview-fresh", "27 pts")
    view |> element("#preview-fresh") |> render_click()
    view |> element("#explore-set-2") |> render_click()
    assert has_element?(view, "#preview-fresh[aria-pressed=true]")
    assert has_element?(view, ".node-list summary", "Refunded · 12")
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 1
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route", "12 refunded")
    view |> element("#confirm-route-form button", "Cancel") |> render_click()
    refute has_element?(view, "#confirm-route")
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 1
    view |> element("#route-replace") |> render_click()
    view |> form("#confirm-route-form") |> render_submit()
    assert has_element?(view, "#undo-route")
    saved = Builds.load(scope, ws.plan["id"])
    assert map_size(saved["allocated"]) == 29
    assert hd(saved["milestones"])["notes"] == "My early advice"
    assert saved["notes"] == "Guide text"
    view |> element("#undo-route") |> render_click()
    refute has_element?(view, "#undo-route")
    assert Builds.load(scope, ws.plan["id"])["allocated"] == ws.plan["allocated"]
  end

  test "a milestone copy carries its own skills and the original guide", %{scope: scope, ws: ws, view: view} do
    view |> form("#explore-snapshot", at: "0") |> render_change()
    generate(view)
    assert has_element?(view, "#preview-fresh")
    refute has_element?(view, "#preview-reuse")
    view |> element("#route-copy") |> render_click()
    assert has_element?(view, "#confirm-route", "Act 2")
    result = view |> form("#confirm-route-form", name: "Poison route") |> render_submit()
    assert {:error, {:redirect, %{to: "/builds/" <> id}}} = result
    assert id != ws.plan["id"]
    saved = Builds.load(scope, id)
    assert saved["name"] == "Poison route"
    assert saved["ascendancy"] == "Shadow1"
    assert saved["allocated"]["22050"]
    refute saved["skills"]
    assert hd(saved["milestones"])["notes"] == "My early advice"
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 1
  end

  test "search, require, exclude and choose a travel attribute without changing the guide", %{view: view} do
    view |> element("#clear-route") |> render_click()
    assert has_element?(view, "#generate-routes[disabled]")
    view |> form("#find-passives", query: "Stacking Toxins") |> render_change()
    view |> element("#passive-results button[phx-value-key='63759']") |> render_click()
    assert has_element?(view, "#socket-name", "Stacking Toxins")
    assert has_element?(view, "#route-socket", "20% reduced Magnitude")
    view |> element("#require-node") |> render_click()
    assert has_element?(view, "#required-63759")
    view |> element("#travel-str") |> render_click()
    view |> element("#show-equipment") |> render_click()
    view |> element("#show-routes") |> render_click()
    assert has_element?(view, "#required-63759")
    assert has_element?(view, "#travel-str[aria-pressed=true]")
    view |> element("#required-63759 .node") |> render_click()
    view |> element("#avoid-node") |> render_click()
    refute has_element?(view, "#required-63759")
    assert has_element?(view, "#excluded-63759")
    view |> element("#example-stacking") |> render_click()
    assert has_element?(view, "#excluded-22050")
    assert has_element?(view, "#travel-str[aria-pressed=true]")
    view |> element("#example-stacking") |> render_click()
    assert has_element?(view, "#travel-str[aria-pressed=true]")
    generate(view)
    assert has_element?(view, "#route-copy")
    view |> element("#edit-route") |> render_click()
    refute has_element?(view, "#route-copy")
    assert has_element?(view, "#excluded-22050")
  end

  test "reject a stale save and ignore fabricated route payloads", %{scope: scope, ws: ws, view: view} do
    render_click(with_target(view, ".route-finder"), "save", %{"nonce" => "unknown"})
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 1
    generate(view)
    view |> element("#route-replace") |> render_click()
    render_click(with_target(view, ".route-finder"), "save", %{"nonce" => "unknown", "tree" => %{}})
    assert has_element?(view, "#confirm-route")
    assert {:ok, _} = Explore.change(scope, ws, {:level, 6})
    view |> form("#confirm-route-form") |> render_submit()
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#route-map")
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 1
  end

  test "a passive already required cannot discard results and refund markers describe the preview", %{view: view} do
    generate(view)
    view |> element("#preview-fresh") |> render_click()
    component = with_target(view, ".route-finder")
    render_click(component, "inspect", %{"key" => "33755"})
    assert has_element?(view, "#route-socket", "Required")
    assert has_element?(view, "#require-node[disabled]")
    assert has_element?(view, "#route-socket button", "Remove pin")
    render_click(component, "pin", %{"key" => "33755"})
    assert has_element?(view, "#preview-fresh[aria-pressed=true]")
    view |> element("#route-socket button[phx-click=uninspect]") |> render_click()
    assert has_element?(view, ".node-list summary", "Refunded · 12")
    render_click(component, "inspect", %{"key" => "10364"})
    assert has_element?(view, "#route-socket", "Refunded in preview")
  end

  test "a milestone replacement counts and identifies removed set nodes before writing", %{scope: scope, conn: conn} do
    state = shadow()
    first = state |> Map.take(~w(ascendancy allocated)) |> Map.put("title", "Unarmed")
    plan = Map.merge(state, %{"milestones" => [first], "sets" => %{"1" => %{"52980" => true}}})
    ws = workspace(scope, plan)
    owner = log_in_user(conn, scope.user)
    {:ok, view, _} = live(owner, ~p"/builds/#{ws.plan["id"]}/explore?milestone=0&sequence=1&set=1")
    view |> element("#show-routes") |> render_click()
    assert assert_patch(view) =~ "view=routes"
    view |> element("#clear-route") |> render_click()
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "33755"})
    view |> element("#require-node") |> render_click()
    generate(view)
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route", "1 refunded")
    assert has_element?(view, "#confirm-route", "Set I · Refunded 1")
    assert has_element?(view, "#confirm-route", "Evasion and Energy Shield")
    assert Builds.load(scope, ws.plan["id"])["sets"] == plan["sets"]
    view |> form("#confirm-route-form") |> render_submit()
    new_path = assert_patch(view)
    assert new_path =~ "sequence=2"
    refute new_path =~ "milestone"
    {:ok, fresh, _} = live(owner, new_path)
    refute has_element?(fresh, "#explore-stale")
    assert has_element?(fresh, "#route-map")
    assert has_element?(view, "#undo-route")
    refute Builds.load(scope, ws.plan["id"])["sets"]
    view |> element("#undo-route") |> render_click()
    assert assert_patch(view) =~ "sequence=3"
    assert Builds.load(scope, ws.plan["id"])["sets"] == plan["sets"]
  end

  test "search includes variant names and readable effects and compares both choices", %{scope: scope, conn: conn} do
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    ranger = Yap.Builds.Plan.new(tree, "Ranger", false)
    ws = workspace(scope, %{ranger | "ascendancy" => "Ranger3", "allocated" => %{"12183" => true, "16433" => "12795"}})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> form("#find-passives", query: "Path of the Sorceress") |> render_change()
    assert has_element?(view, "#passive-results button", "Path Seeker")
    view |> form("#find-passives", query: "Grants 4 Passive Skill Points") |> render_change()
    view |> element("#passive-results button", "Path Seeker") |> render_click()
    assert has_element?(view, "#route-socket", "Grants 4 Passive Skill Points")
    view |> element("#route-socket button", "Path of the Warrior") |> render_click()
    generate(view)
    assert has_element?(view, ".node-list", "Path of the Warrior")
    assert has_element?(view, ".node-list", "Path of the Sorceress")

    preview = projection(view)

    assert "12795" in preview["removed"]
    assert "57253" in preview["added"]
    assert "16433" in preview["previous"]
    assert "12795" in preview["previous"]
    assert "54447" in preview["previous"]
    refute "47175" in preview["previous"]
  end

  test "detached Entwined Realities purchases have no physical line to refund", %{scope: scope, conn: conn} do
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    plan = Map.merge(Builds.Plan.new(tree, "Druid", false), entwined(~w(13468 57596)))
    ws = workspace(scope, plan)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "49547"})
    view |> element("#require-node") |> render_click()
    generate(view)
    previous = projection(view)["previous"]
    assert Enum.sort(Map.keys(plan["allocated"]) -- previous) == ~w(13468 57596)
  end

  test "an Ascendancy selection cannot silently conflict with a required or excluded passive", %{view: view} do
    view |> form("#explore-snapshot", at: "0") |> render_change()
    assert has_element?(view, "#route-ascendancy[disabled]")
    assert has_element?(view, "#route-branch", "Ascendancy goals")
    view |> element("#required-22050 button[phx-click=remove]") |> render_click()
    refute has_element?(view, "#route-ascendancy[disabled]")
    view |> form("#route-branch", branch: "") |> render_change()
    assert has_element?(view, "#route-ascendancy option[value=''][selected]")
    refute has_element?(view, "#route-error")
  end

  test "Wisdom reassignment labels each affected pool and survives replacement and undo", %{conn: conn, scope: scope} do
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])

    nodes = %{
      "12183" => true,
      "16433" => "12795",
      "36676" => true,
      "46454" => true,
      "4739" => true,
      "22419" => "damage"
    }

    sets = %{"1" => %{"18407" => "defences"}, "2" => %{"18407" => "efficiency"}}

    state =
      Map.merge(Yap.Builds.Plan.new(tree, "Ranger", false), %{
        "ascendancy" => "Ranger3",
        "sets" => sets,
        "allocated" => nodes
      })

    ws = workspace(scope, state)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    component = with_target(view, ".route-finder")
    render_click(component, "inspect", %{"key" => "22419"})
    view |> element("#require-node") |> render_click()
    render_click(component, "inspect", %{"key" => "46454"})
    view |> element("#avoid-node") |> render_click()
    generate(view)
    assert has_element?(view, "#route-controls", "Damage → DEX")
    assert has_element?(view, "#route-controls", "Set I · Changed")
    assert has_element?(view, "#route-controls", "Set II · Changed")
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route", "3 changed")
    assert has_element?(view, "#confirm-route", "Efficiency → DEX")
    refute has_element?(view, "#confirm-route", "milestone’s weapon")
    view |> form("#confirm-route-form") |> render_submit()
    current = Builds.load(scope, ws.plan["id"])
    assert current["allocated"]["22419"] == "dex"
    assert current["sets"]["2"]["18407"] == "dex"
    view |> element("#undo-route") |> render_click()
    assert Builds.load(scope, ws.plan["id"])["sets"] == sets
  end

  test "a milestone replacement identifies shared refunds absent from the milestone itself", %{scope: scope, conn: conn} do
    plan = shadow()
    first = plan |> Map.take(~w(ascendancy allocated)) |> Map.put("title", "Act 2")
    state = plan |> put_in(["allocated", "52980"], true) |> Map.put("milestones", [first])
    ws = workspace(scope, state)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?milestone=0&view=routes")
    view |> element("#clear-route") |> render_click()
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "33755"})
    view |> element("#require-node") |> render_click()
    generate(view)
    refute has_element?(view, ".node-list")
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route", "1 refunded")
    assert has_element?(view, "#confirm-route", "Evasion and Energy Shield")
    assert Builds.load(scope, ws.plan["id"])["allocated"]["52980"]
  end

  test "milestone replacement names changed Lich effects at the same socket", %{scope: scope, conn: conn} do
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    nodes = %{"2995" => true, "2516" => true}
    step = %{"ascendancy" => "Witch3b", "allocated" => nodes, "title" => "Abyss"}

    plan =
      Builds.Plan.new(tree, "Witch", false)
      |> Map.merge(%{"allocated" => nodes, "ascendancy" => "Witch3", "milestones" => [step]})

    ws = workspace(scope, plan)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?milestone=0&view=routes")
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "2516"})
    view |> element("#require-node") |> render_click()
    generate(view)
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route", "0 added · 0 refunded · 1 changed")
    assert has_element?(view, "#confirm-route", "Price of Power → Steward of Kulemak")
    refute has_element?(view, "#confirm-route", "Energy Shield if Consumed Power Charge")
  end

  test "reports a skipped over-budget extension alongside the usable alternatives", %{scope: scope, conn: conn} do
    alias Yap.Calculations.{Objective, Routes}
    plan = shadow([])
    {:ok, tree} = Yap.Trees.fetch(plan["revision"])
    pins = Map.new(~w(60267 42078 51850 55483 22247 48549 27512 49819), &{&1, true})
    goal = %Objective{ascendancy: "Shadow1", pins: pins}
    {:ok, request} = Routes.prepare(tree, "Shadow", plan, goal)
    {:ok, seed} = Routes.generate(tree, request, :fresh)
    ws = workspace(scope, Map.merge(plan, seed.tree))
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> element("#example-lethal") |> render_click()
    generating = view |> element("#generate-routes") |> render_click() |> LazyHTML.from_fragment()
    assert [_] = LazyHTML.query(generating, "#travel-str[disabled]") |> Enum.to_list()
    assert [_] = LazyHTML.query(generating, "#cancel-routes:not([disabled])") |> Enum.to_list()
    render_async(view, 5000)
    assert has_element?(view, "#route-controls", "Extend skipped.")
    assert has_element?(view, "#route-controls", "Only 123 are available.")
    refute has_element?(view, "#preview-keep")
    assert has_element?(view, "#route-copy:enabled")
  end

  test "an impossible path surfaces an actionable error", %{view: view} do
    for key <- ["10364", "52980"] do
      render_click(with_target(view, ".route-finder"), "inspect", %{"key" => key})
      view |> element("#avoid-node") |> render_click()
    end

    generate(view)
    assert has_element?(view, "#route-error[role=alert][phx-mounted]", "No path found")
    refute has_element?(view, "#route-replace")
    assert has_element?(view, "#required-33755")
  end

  test "requirements beside the actions distinguish new problems from existing ones", ctx do
    %{scope: scope, ws: ws, conn: conn} = ctx
    assert {:ok, _} = Explore.change(scope, ws, {:save, nil, item("unique:83"), "gloves", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> element("#travel-str") |> render_click()
    generate(view)

    assert has_element?(
             view,
             "#route-requirements p[data-new=false]",
             "still needs a compatible weapon for Viper Strike"
           )

    refute has_element?(view, "#route-requirements p[data-new=true]")
    view |> element("#preview-fresh") |> render_click()
    assert has_element?(view, "#route-requirements > p[data-new=true]", "can no longer equip Gloves")
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-requirements > p[data-new=true]", "can no longer equip Gloves")
    assert has_element?(view, "#confirm-requirements p[data-new=false]", "Viper Strike")
  end
end
