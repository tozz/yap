defmodule YapWeb.ProgressionLiveTest do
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

  defp canvas(view) do
    view
    |> element("#route-map")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#route-map")
    |> LazyHTML.attribute("data-preview")
    |> hd()
    |> JSON.decode!()
  end

  test "one new build can include a renamed subset of stages with inspectable skills", %{scope: scope, conn: conn} do
    {:ok, view, _} = live(conn, ~p"/builds/plan")
    view |> form("#character-settings", ascendancy: "Shadow1", style: "melee") |> render_change()
    view |> form("#plan-search", kind: "focus", query: "Plaguefinger") |> render_change()
    click(view, "#plan-matches [phx-value-key=all_hits]")
    view |> form("#character-settings") |> render_submit()
    render_async(view, 8_000)
    click(view, "#preview-progression")
    render_async(view, 8_000)
    refute has_element?(view, "#character-route")
    assert has_element?(view, "#progression-stage [data-game-tip]", "Viper Strike")
    assert has_element?(view, "#progression-stage .links [data-game-tip]", "Deadly Poison I")
    assert map_size(canvas(view)["plan"]["allocated"]) == 11
    click(view, "#preview-stage-2")
    assert has_element?(view, "#progression-stage .links [data-game-tip]", "Deadly Poison II")
    assert has_element?(view, "#stage-changes [data-game-tip]")
    assert has_element?(view, "#stage-changes [data-game-tip]", "×")
    assert length(canvas(view)["added"]) > 0
    assert Builds.list(scope) == []

    view
    |> form("#save-progression", %{"include" => %{"1" => "false"}, "title" => %{"0" => "Act I"}, "name" => "Steps"})
    |> render_submit()

    {"/builds/" <> id, _} = assert_redirect(view)
    saved = Builds.load(scope, id)
    assert saved["name"] == "Steps"
    assert Enum.map(saved["milestones"], & &1["title"]) == ["Act I", "Before the final gear"]
    assert length(Builds.list(scope)) == 1
  end

  test "changes follow the actual selection and the insertion predecessor, then the whole batch can be undone",
       %{scope: scope, conn: conn} do
    plan =
      Map.merge(poison_assassin(), %{
        "notes" => "Authored text",
        "milestones" => [
          Map.merge(
            Map.take(shadow(), ~w(allocated ascendancy skills)),
            %{"title" => "Primer", "notes" => "Author notes"}
          )
        ]
      })

    ws = workspace(scope, plan)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore")
    click(view, "#show-progression")
    render_async(view)
    assert has_element?(view, "#stage-changes", "From Primer")
    assert "33755" in canvas(view)["removed"]
    view |> with_target(".build-progression") |> render_hook("inspect", %{"key" => "33755"})
    assert has_element?(view, "#progression-inspect small", "Refunded")
    click(view, "#preview-stage-2")
    assert has_element?(view, "#stage-changes", "From First Ascendancy")
    previous = length(canvas(view)["added"])
    fields = %{"include" => %{"1" => "false"}, "title" => %{"0" => "Opening"}, "position" => "0"}
    view |> form("#save-progression", fields) |> render_change()
    assert has_element?(view, "#stage-changes", "From Opening")
    assert length(canvas(view)["added"]) > previous
    choice = hd(Map.keys(canvas(view)["plan"]["allocated"]))
    view |> with_target(".build-progression") |> render_hook("inspect", %{"key" => choice})
    assert has_element?(view, "#progression-inspect h3[data-game-tip]")
    click(view, "#preview-stage-0")
    refute has_element?(view, "#progression-inspect")
    assert has_element?(view, "#stage-changes", "From Class start")
    click(view, "#preview-successor")
    assert has_element?(view, "#stage-changes", "From Before the final gear")
    assert canvas(view)["plan"]["allocated"] == shadow()["allocated"]
    click(view, "#preview-destination")
    assert has_element?(view, "#stage-changes", "From Primer")
    assert has_element?(view, "#stage-changes", "17 refunds")
    assert canvas(view)["plan"]["allocated"] == plan["allocated"]
    view |> form("#save-progression", fields) |> render_submit()
    render_async(view)
    assert has_element?(view, "#route-saved", "Saved 2 milestones")

    assert ["Opening", "Before the final gear", "Primer"] ==
             Enum.map(Builds.load(scope, ws.plan["id"])["milestones"], & &1["title"])

    click(view, "#undo-route")
    render_async(view)
    assert Builds.load(scope, ws.plan["id"])["milestones"] == plan["milestones"]
    refute has_element?(view, "#route-saved")
  end

  test "a stale save is rejected and an empty destination never produces a fake stage", %{scope: scope, conn: conn} do
    ws = workspace(scope)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=progression")
    render_async(view)
    assert has_element?(view, "#save-progression")
    change_level_without_notification(scope, ws, 70)
    view |> form("#save-progression") |> render_submit()
    assert has_element?(view, "#explore-stale")
    refute Builds.load(scope, ws.plan["id"])["milestones"]

    empty = shadow([]) |> Map.drop(~w(skills gem_revision)) |> Map.put("ascendancy", nil)
    ws = workspace(scope, empty)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=progression")
    render_async(view)
    assert has_element?(view, "[role=alert]", "more developed tree")
    refute has_element?(view, "#save-progression")
  end

  test "the same character direction keeps the build name, selected stages and titles across previews", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/builds/plan")
    view |> form("#character-settings", ascendancy: "Shadow1", style: "melee") |> render_change()
    view |> form("#plan-search", kind: "focus", query: "Plaguefinger") |> render_change()
    click(view, "#plan-matches [phx-value-key=all_hits]")
    view |> form("#character-settings") |> render_submit()
    render_async(view, 8_000)

    token =
      view
      |> element("#character-name")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#character-name")
      |> LazyHTML.attribute("name")
      |> hd()
      |> String.slice(5..-2//1)

    view |> form("#save-character", %{"name" => %{token => "Edit me"}}) |> render_change()
    click(view, "#preview-progression")
    render_async(view)
    assert has_element?(view, "#progression-build[value='Edit me']")

    view
    |> form("#save-progression", %{"include" => %{"1" => "false"}, "title" => %{"0" => "Early"}, "name" => "Renamed"})
    |> render_change()

    click(view, "#preview-progression")
    assert has_element?(view, "#character-name[value=Renamed]")
    click(view, "#preview-progression")
    render_async(view)
    assert has_element?(view, "#stage-title-0[value=Early]")
    refute has_element?(view, "#include-stage-1[checked]")
  end

  test "refunds remain inspectable on the departing third set", %{conn: conn, scope: scope} do
    plan = Map.merge(%{shadow([]) | "class" => "Duelist"}, Map.delete(duelist_milestone(), "title"))
    ws = workspace(scope, Map.put(plan, "milestones", [duelist_milestone()]))
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=progression")
    render_async(view)
    click(view, "[phx-click=map-set][phx-value-set='3']")
    {:ok, _} = Explore.change(scope, workspace(scope, shadow()), {:level, 80})
    render_async(view)
    assert has_element?(view, "[phx-click=map-set][phx-value-set='3'][aria-pressed=true]")
    assert canvas(view)["plan"]["ascendancy"] == "Duelist1"
    assert has_element?(view, "#stage-changes", "Ascendancy changes to none")
    assert "32805" in canvas(view)["removed"]
    assert "59915" in canvas(view)["removed"]
    view |> with_target(".build-progression") |> render_hook("inspect", %{"key" => "32805"})
    assert has_element?(view, "#progression-inspect small", "Refunded")
  end

  defp edited_stages(scope, conn) do
    primer = shadow() |> Map.take(~w(allocated ascendancy skills)) |> Map.put("title", "Primer")
    ws = workspace(scope, Map.put(poison_assassin(), "milestones", [primer]))
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=progression")
    render_async(view)
    fields = %{"include" => %{"1" => "false"}, "title" => %{"0" => "Act I"}, "position" => "0"}
    view |> form("#save-progression", fields) |> render_change()
    {ws, view}
  end

  test "a transition detour preserves the selected stages, custom titles and insertion position",
       %{scope: scope, conn: conn} do
    {ws, view} = edited_stages(scope, conn)
    click(view, "#show-transitions")
    render_async(view)
    click(view, "#plan-milestones")
    render_async(view)
    assert has_element?(view, "#stage-title-0[value='Act I']")
    refute has_element?(view, "#include-stage-1[checked]")
    assert has_element?(view, "#stage-position option[value='0'][selected]")
    view |> form("#save-progression") |> render_submit()
    render_async(view)

    assert Enum.map(Builds.load(scope, ws.plan["id"])["milestones"], & &1["title"]) ==
             ["Act I", "Before the final gear", "Primer"]

    refute has_element?(view, "#stage-title-0[value='Act I']")
  end

  test "a level change on another build in this stash keeps draft titles and the write guard current",
       %{scope: scope, conn: conn} do
    {ws, view} = edited_stages(scope, conn)
    other = workspace(scope, shadow())
    click(view, "#preview-stage-2")
    {:ok, _} = Explore.change(scope, other, {:level, 80})
    render_async(view)
    refute has_element?(view, "#explore-stale")
    assert has_element?(view, "#preview-stage-2[aria-pressed=true]")
    assert has_element?(view, "#stage-title-0[value='Act I']")
    view |> form("#save-progression") |> render_submit()
    render_async(view)
    assert has_element?(view, "#route-saved", "Saved 2 milestones")
    assert hd(Builds.load(scope, ws.plan["id"])["milestones"])["title"] == "Act I"
  end

  test "a racing save or undo can be retried after another build changes", %{scope: scope, conn: conn} do
    {ws, view} = edited_stages(scope, conn)
    other = workspace(scope, shadow())
    click(view, "#preview-stage-2")
    change_level_without_notification(scope, other, 80)
    view |> form("#save-progression") |> render_submit()
    render_async(view)
    assert Builds.load(scope, ws.plan["id"])["milestones"] == ws.plan["milestones"]
    refute has_element?(view, "#explore-stale")
    assert has_element?(view, "#preview-stage-2[aria-pressed=true]")
    assert has_element?(view, "#stage-title-0[value='Act I']")
    assert has_element?(view, "#stage-position option[value='0'][selected]")
    refute has_element?(view, "#include-stage-1[checked]")
    view |> form("#save-progression") |> render_submit()
    render_async(view)
    assert has_element?(view, "#route-saved", "Saved 2 milestones")

    change_level_without_notification(scope, other, 82)
    click(view, "#undo-route")
    render_async(view)
    refute has_element?(view, "#explore-stale")
    assert has_element?(view, "#undo-route")
    click(view, "#undo-route")
    render_async(view)
    assert Builds.load(scope, ws.plan["id"])["milestones"] == ws.plan["milestones"]
  end

  test "insertion and undo keep a saved destination selected even when the current build is empty",
       %{scope: scope, conn: conn} do
    final = poison_assassin() |> Map.take(~w(allocated ascendancy skills)) |> Map.put("title", "Final")
    empty = shadow([]) |> Map.put("ascendancy", nil) |> Map.delete("skills") |> Map.put("milestones", [final])
    ws = workspace(scope, empty)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=progression&milestone=0")
    render_async(view)
    view |> form("#save-progression") |> render_submit()
    render_async(view)
    assert has_element?(view, "#active-snapshot option[selected][value='3']", "Final")
    assert has_element?(view, "#save-progression")
    click(view, "#undo-route")
    render_async(view)
    assert has_element?(view, "#active-snapshot option[selected][value='0']", "Final")
    assert has_element?(view, "#save-progression")
    assert Builds.load(scope, ws.plan["id"])["milestones"] == [final]
  end

  test "an unrelated level change preserves Undo without losing the previous milestones", %{scope: scope, conn: conn} do
    {ws, view} = edited_stages(scope, conn)
    view |> form("#save-progression") |> render_submit()
    render_async(view)
    assert has_element?(view, "#undo-route")
    other = workspace(scope, shadow())
    {:ok, _} = Explore.change(scope, other, {:level, 80})
    render_async(view)
    assert has_element?(view, "#undo-route")
    click(view, "#undo-route")
    render_async(view)
    assert Builds.load(scope, ws.plan["id"])["milestones"] == ws.plan["milestones"]
  end

  test "each character direction keeps its own draft while comparing alternatives", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/builds/plan?class=Huntress")
    view |> form("#character-settings", ascendancy: "Huntress1", style: "ranged", scenario: "boss") |> render_change()
    view |> form("#plan-search", kind: "focus", query: "Twister") |> render_change()
    click(view, "#plan-matches [phx-value-key='skill:twister']")
    view |> form("#character-settings") |> render_submit()
    render_async(view, 12_000)
    click(view, "#preview-progression")
    render_async(view)

    view
    |> form("#save-progression", %{"name" => "Act I Test", "include" => %{"1" => "false"}, "title" => %{"0" => "Act I"}})
    |> render_change()

    click(view, ".directions > button:nth-child(3)")
    refute has_element?(view, "#character-name[value='Act I Test']")
    click(view, ".directions > button:nth-child(1)")
    click(view, "#preview-progression")
    render_async(view)
    assert has_element?(view, "#progression-build[value='Act I Test']")
    assert has_element?(view, "#stage-title-0[value='Act I']")
    refute has_element?(view, "#include-stage-1[checked]")
  end

  test "the gear comparison explains interim equipment and priority changes in both directions", %{
    conn: conn,
    scope: scope
  } do
    plan = poison_assassin()
    gloves = %{"item" => "unique:97", "importance" => "essential"}

    primer =
      Map.merge(Map.take(plan, ~w(allocated ascendancy skills)), %{
        "title" => "Primer",
        "gear" => %{"gloves" => gloves, "ring1" => %{"item" => "type:Ring", "stats" => ["Dexterity"]}}
      })

    current = Map.put(gloves, "interim", %{"item" => "type:Gloves", "stats" => ["LocalEnergyShield"]})

    ws =
      workspace(
        scope,
        Map.merge(plan, %{
          "gear_revision" => Yap.Gear.latest()["1.0.1"],
          "gear" => %{"gloves" => current, "ring1" => %{"item" => "type:Ring", "stats" => []}},
          "milestones" => [primer]
        })
      )

    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=progression")
    render_async(view)
    view |> form("#save-progression", %{"position" => "0"}) |> render_change()
    click(view, "#preview-destination")
    assert has_element?(view, "#stage-gear", "Essential")
    assert has_element?(view, "#stage-gear", "Stat priorities removed")
    assert has_element?(view, "#stage-gear", "Energy Shield")
    click(view, "#show-transitions")
    render_async(view)
    view |> form("#transition-snapshots", %{"at" => "0", "to" => "current"}) |> render_change()
    render_async(view)
    assert has_element?(view, "#transition-gear", "Energy Shield")
    assert has_element?(view, "#transition-gear", "Stat priorities removed")
    view |> form("#transition-snapshots", %{"at" => "current", "to" => "0"}) |> render_change()
    render_async(view)
    assert has_element?(view, "#transition-gear", "Interim target removed")
  end

  test "progression reports a busy route search separately from the character queue and can retry", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/builds/plan")
    view |> form("#character-settings", ascendancy: "Shadow1", style: "melee") |> render_submit()
    render_async(view, 8_000)

    lock = {Yap.Explore.Routing, self()}
    assert :global.set_lock(lock, [node()], 0)

    try do
      click(view, "#preview-progression")
      render_async(view)
      assert has_element?(view, ".build-progression [role=alert]", "route search")
    after
      :global.del_lock(lock, [node()])
    end

    click(view, ".build-progression [phx-click=retry]")
    render_async(view, 8_000)
    assert has_element?(view, "#progression-stage")
  end
end
