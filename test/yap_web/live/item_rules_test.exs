defmodule YapWeb.ItemRulesTest do
  use YapWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  alias Yap.Explore

  setup %{conn: conn} do
    scope = user_scope_fixture()
    %{scope: scope, conn: log_in_user(conn, scope.user)}
  end

  defp open(conn, ws, outcome \\ "all_hits") do
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=#{outcome}")
    view
  end

  defp click(view, selector), do: view |> element(selector) |> render_click()

  test "an excluded item can be unequipped even when the third set no longer exists", ctx do
    step = Map.take(duelist_milestone(), ~w(title ascendancy allocated))
    plan = %{shadow([]) | "class" => "Duelist", "ascendancy" => nil}
    ws = workspace(ctx.scope, Map.put(plan, "milestones", [step]))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item(dagger()), "main3", 0, "3"})
    {:ok, _} = Explore.change(ctx.scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    current = Yap.Builds.load(ctx.scope, plan["id"])
    {:ok, _} = Yap.Builds.save(ctx.scope, Map.delete(current, "milestones"))
    {:ok, ws} = Explore.open(ctx.scope, plan["id"])
    {:ok, ws} = Explore.availability(ctx.scope, ws, {:exclude, dagger()})
    view = open(ctx.conn, ws)
    stale = open(ctx.conn, ws)
    assert has_element?(view, "#excluded-equipped", "Set III · Main hand")
    render_click(view, "unequip-excluded", %{"slot" => "gloves"})
    click(view, "#unequip-excluded-main3")
    refute has_element?(view, "#excluded-equipped")
    refute has_element?(stale, "#unequip-excluded-main3")
    assert has_element?(stale, "#explore-stale")
    render_click(stale, "unequip-excluded", %{"slot" => "main3"})
    {:ok, saved} = Explore.open(ctx.scope, plan["id"])
    assert saved.slots == Map.delete(ws.slots, "main3")
    assert saved.items == ws.items
    assert saved.availability == ws.availability
  end

  test "applying a list names the conflicting required item and leaves every rule intact", ctx do
    ws = workspace(ctx.scope)
    {:ok, picker} = Yap.Gear.Picker.fetch(ws.plan["version"], ws.revision)
    list = %Explore.Availability{excluded: MapSet.new(["unique:97", dagger()])}
    {:ok, _} = Explore.ExclusionList.save(ctx.scope, picker, list, "No luck")
    {:ok, ws} = Explore.availability(ctx.scope, ws, {:require, "unique:97"})
    view = open(ctx.conn, ws)
    click(view, "#toggle-item-rules")
    click(view, "#saved-exclusions [phx-value-action=apply]")
    assert has_element?(view, "#item-rules-error", "Plaguefinger")
    assert {:ok, ^ws} = Explore.open(ctx.scope, ws.plan["id"])
  end

  test "event logs redact private rule edits and list references" do
    params = %{"action" => "exclude", "list" => Ecto.UUID.generate(), "item" => "unique:97", "query" => "Plaguefinger"}
    assert Enum.all?(Phoenix.Logger.filter_values(params), fn {_, value} -> value == "[FILTERED]" end)
  end

  test "unverified uniques can be excluded without offering an impossible requirement", ctx do
    ws = workspace(ctx.scope)
    view = open(ctx.conn, ws)
    click(view, "#toggle-item-rules")
    view |> form("#item-search", query: "Mageblood", kind: "unique") |> render_change()
    assert has_element?(view, "#item-matches", "Requirements unverified")
    refute has_element?(view, "#item-matches [phx-value-action=require]")
    assert {:error, :unverified_item} = Explore.availability(ctx.scope, ws, {:require, "unique:448"})
    click(view, "#item-matches [phx-value-action=exclude]")
    assert has_element?(view, "#applied-items", "Mageblood")
  end

  test "search, edit and save a private list, then apply an independent copy on another build", ctx do
    ws = workspace(ctx.scope)
    view = open(ctx.conn, ws)
    click(view, "#toggle-item-rules")
    click(view, "#item-rules [phx-value-dir=next]")
    assert has_element?(view, "#item-rules .paging", "7–12")
    view |> form("#item-search", query: "plaguefinger", kind: "rare") |> render_change()
    assert has_element?(view, "#item-rules", "No matching items")
    view |> form("#item-search", query: "plaguefinger", kind: "unique") |> render_change()
    click(view, "#item-matches [phx-value-action=exclude]")
    assert has_element?(view, "#applied-items", "Plaguefinger")
    refute has_element?(view, "#source-plaguefinger")
    assert has_element?(view, "#excluded-plaguefinger button")
    view |> form("#save-exclusions", name: "League start") |> render_submit()
    assert has_element?(view, "#saved-exclusions", "League start")
    view |> form("#save-exclusions", name: "LEAGUE START") |> render_submit()
    assert has_element?(view, "#list-error", "already")
    click(view, "#item-mode-ssf")
    click(view, "#toggle-item-rules")
    assert has_element?(view, "#item-rules-summary", "Solo self-found · Plaguefinger · Excluded")

    alt = workspace(ctx.scope, poison_assassin())
    second = open(ctx.conn, alt)
    click(second, "#toggle-item-rules")
    click(second, "#saved-exclusions [phx-value-action=apply]")
    assert has_element?(second, "#item-rules-summary", "Trade · Plaguefinger · Excluded")
    click(second, "#excluded-plaguefinger button")
    assert has_element?(second, "#source-plaguefinger")
    refute has_element?(second, "#applied-items li")
    click(second, "#saved-exclusions [phx-click=ask-delete]")
    click(second, "#saved-exclusions [phx-click=delete-list]")
    refute has_element?(second, "#saved-exclusions li")
    assert has_element?(open(ctx.conn, ws), "#item-rules-summary", "Solo self-found · Plaguefinger · Excluded")
    assert has_element?(open(ctx.conn, alt), "#item-rules-summary", "Trade · All items allowed")
  end

  test "requiring a specific owned item is independent of exclusions and concurrent edits", ctx do
    ws = workspace(ctx.scope)
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    view = open(ctx.conn, ws)
    stale = open(ctx.conn, ws)
    click(view, "#toggle-item-rules")
    view |> form("#item-search", query: "Plaguefinger") |> render_change()
    assert has_element?(view, "#item-matches .owned")
    click(view, "#item-matches [phx-value-action=require]")
    assert has_element?(view, "#applied-items", "Required")
    assert has_element?(view, "#applied-items .owned", "Owned")
    render_click(view, "item-rule", %{"action" => "exclude", "item" => "unique:97"})
    assert has_element?(view, "#item-rules-error", "cannot be required and excluded")
    click(stale, "#toggle-item-rules")
    click(stale, "#item-mode-ssf")
    assert has_element?(stale, "#explore-stale")
    click(view, "#applied-items button")
    click(view, "#item-matches [phx-value-action=exclude]")
    assert has_element?(view, "#excluded-equipped", "Plaguefinger")
    refute has_element?(view, "#item-rules-error")
    assert {:ok, saved} = Explore.open(ctx.scope, ws.plan["id"])
    assert saved.slots == ws.slots
    assert saved.items == ws.items
    assert saved.availability.mode == :trade
  end

  test "guide-only slots can be excluded but cannot be required as equipment", ctx do
    view = open(ctx.conn, workspace(ctx.scope))
    click(view, "#toggle-item-rules")
    view |> form("#item-search", query: "Lesser Mana Flask", kind: "rare") |> render_change()
    assert has_element?(view, "#item-matches", "Lesser Mana Flask")
    refute has_element?(view, "#item-matches [phx-value-action=require]")
    click(view, "#item-matches [phx-value-action=exclude]")
    assert has_element?(view, "#applied-items", "Lesser Mana Flask")
  end

  test "copy and milestone confirmations both detect another tab's changed exclusions", ctx do
    for selector <- ["#route-copy", "#route-milestone"] do
      ws = workspace(ctx.scope)
      goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", pins: %{"10364" => true}}
      {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
      {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
      click(view, "#generate-routes")
      render_async(view, 10_000)
      {:ok, _} = Explore.availability(ctx.scope, ws, {:exclude, "unique:97"})
      click(view, selector)
      assert has_element?(view, "#explore-stale")
      refute has_element?(view, "#confirm-route")
    end
  end

  test "required weapons keep the checked set explicit in a weighted preview and clear errors on set changes", ctx do
    ws = workspace(ctx.scope)
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, ws} = Explore.availability(ctx.scope, ws, {:require, dagger()})
    goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", pins: %{"10364" => true}}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=routes&set=2")
    click(view, "#generate-routes")
    render_async(view, 10_000)
    assert has_element?(view, "#route-error", "required item")
    click(view, "#explore-set-1")
    refute has_element?(view, "#route-error")
    click(view, "#generate-routes")
    render_async(view, 10_000)
    assert has_element?(view, "#route-copy")
    click(view, "#explore-set-2")
    assert has_element?(view, "#route-controls", "Required items checked on set I.")
    click(view, "#route-copy")
    assert has_element?(view, "#confirm-route", "Required items checked on set I.")
  end

  test "a rule change removes an SSF comparison and does not restore excluded sources", ctx do
    view = open(ctx.conn, workspace(ctx.scope, spirit_walker()), "three")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    click(view, "#toggle-item-rules")
    click(view, "#compare-effigy")
    render_async(view, 10_000)
    assert has_element?(view, "#comparison-result")
    assert has_element?(view, ".route-finder", "Optional SSF drop")
    refute has_element?(view, "#route-copy")
    click(view, "#exclude-effigy")
    refute has_element?(view, "#comparison-result")
    refute has_element?(view, "#source-effigy")
    assert has_element?(view, "#excluded-effigy")
    click(view, "#discover-two")
    assert has_element?(view, "#current-mechanic", "Trusted Kinship")
  end
end
