defmodule YapWeb.SetPlannerTest do
  use YapWeb.ConnCase, async: false
  alias Yap.{Builds, Explore, Trees}
  alias Yap.Builds.Plan
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup %{conn: conn} do
    scope = user_scope_fixture()
    {:ok, tree} = Trees.fetch(shadow()["revision"])

    ws =
      workspace(
        scope,
        Map.merge(Plan.new(tree, "Monk", false), %{
          "ascendancy" => "Monk3",
          "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true})
        })
      )

    %{scope: scope, ws: ws, path: ~p"/builds/#{ws.plan["id"]}/explore", conn: log_in_user(conn, scope.user)}
  end

  test "a missing Herald dependency leads to a verified weapon proposal and a private copy", %{
    conn: conn,
    path: path,
    scope: scope,
    ws: ws
  } do
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#check-decay")
    view |> element("#see-set-combinations") |> render_click()
    assert assert_patch(view) =~ "view=sets"
    assert has_element?(view, "#weapon-summary-1", "Clear packs")
    assert has_element?(view, "#weapon-summary-2", "Lone boss")
    assert has_element?(view, "#set-options strong [data-game-tip^='Whirling Blades']", "Whirling Blades")
    assert has_element?(view, "#set-options strong [data-game-tip^='Blade Vortex']", "Blade Vortex")
    assert has_element?(view, "#set-options strong [data-game-tip*='living target']", "Dreamer's Wrath")
    assert has_element?(view, "#set-options small [data-game-tip^='Herald of the Dreamer']", "Herald of the Dreamer")
    element(view, "#set-options button", "Whirling Blades") |> render_click()
    render_async(view)
    assert has_element?(view, "#set-sequence", "Dreamer's Wrath")
    assert has_element?(view, "#set-review h3 [data-game-tip^='Whirling Blades']", "Whirling Blades")
    assert has_element?(view, "#set-review h3 [data-game-tip*='living target']", "Dreamer's Wrath")
    assert has_element?(view, "#set-sequence [data-game-tip*='living target']", "Dreamer's Wrath")
    assert has_element?(view, "#set-sequence [data-game-tip^='Whirling Blades']", "Whirling Blades")
    assert has_element?(view, "#copy-sets")
    assert has_element?(view, "#set-review", "Glass Shank")
    form(view, "#copy-sets", %{"name" => "Chosen blades"}) |> render_submit()
    {"/builds/" <> id, _} = assert_redirect(view)
    refute id == ws.plan["id"]
    assert Builds.load(scope, id)["name"] == "Chosen blades"
    assert Builds.load(scope, id)["gear"]["main1"]["item"] == dagger()
    refute Builds.load(scope, ws.plan["id"])["skills"]
  end

  test "job changes invalidate previews, survive tab switches and respect workspace changes", %{
    conn: conn,
    path: path,
    scope: scope,
    ws: ws
  } do
    {:ok, view, _} = live(conn, path <> "?view=discover")
    view |> element("#discover-swaps") |> render_click()
    view |> element("#set-options button", "Whirling Blades") |> render_click()
    render_async(view)
    view |> form("#set-settings", %{"1" => "defence", "keep" => "two"}) |> render_change()
    refute has_element?(view, "#copy-sets")
    assert has_element?(view, "#unmet-sets", "I, II")
    view |> element("#explore-set-2") |> render_click()
    assert has_element?(view, "#job-1 option[selected][value=defence]")
    view |> element("#set-options button", "Whirling Blades") |> render_click()
    render_async(view)
    assert has_element?(view, "#set-review", "Missing the protected ability")
    refute has_element?(view, "#copy-sets")
    {:ok, _} = Explore.change(scope, ws, {:level, 72})
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#set-options")
    refute has_element?(view, "#weapon-sets")
  end

  test "a private label never seeds a shareable name", %{conn: conn, path: path, scope: scope, ws: ws} do
    raw = Map.put(item(dagger()), "label", "My personal note")
    {:ok, _} = Explore.change(scope, ws, {:spare, nil, raw, "main1", :current, "1"})
    {:ok, view, _} = live(conn, path <> "?view=sets")
    view |> element("#set-options button", "Owned · Main hand") |> render_click()
    render_async(view)
    assert has_element?(view, "#set-copy-name")
    refute has_element?(view, "#set-copy-name[value*='personal note']")
  end

  test "a removed grant clears only the obsolete protection across tabs", %{
    conn: conn,
    path: path,
    scope: scope,
    ws: ws
  } do
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, view, _} = live(conn, path <> "?view=sets")
    view |> form("#set-settings", %{"1" => "defence", "keep" => "grant:HeraldOfChayulaPlayer"}) |> render_change()
    view |> element("#show-equipment") |> render_click()
    view |> element("#equip-main1") |> render_click()
    view |> element("#unequip") |> render_click()
    view |> element("#show-sets") |> render_click()
    assert has_element?(view, "#sets-notice", "no longer available")
    assert has_element?(view, "#job-1 option[selected][value=defence]")
    view |> element("#show-equipment") |> render_click()
    view |> element("#show-sets") |> render_click()
    refute has_element?(view, "#sets-notice")
    assert has_element?(view, "#job-1 option[selected][value=defence]")
  end

  test "same bases are identifiable by their label in loadout and chain preview", ctx do
    first = Map.put(measured_dagger(physical: {25, 100}), "label", "Slow blade")
    second = Map.put(measured_dagger(physical: {10, 110}), "label", "Quick blade")
    {:ok, ws} = Explore.change(ctx.scope, ctx.ws, {:save, nil, first, "main1", :current, "1"})
    {:ok, _} = Explore.change(ctx.scope, ws, {:spare, nil, second, "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ctx.path <> "?view=sets")
    assert has_element?(view, "#set-options", "Quick blade")
    view |> element("#explore-set-2") |> render_click()
    view |> element("#set-options button", "Whirling Blades") |> render_click()
    render_async(view)
    assert has_element?(view, "#set-review", "Glass Shank")
    # Either instance can also be used on set II. The preview and Combat
    # must identify the same choice regardless of how its UUID sorts.
    assert [selected] = Enum.filter(["Slow blade", "Quick blade"], &has_element?(view, "#set-review", &1))
    view |> element("#combat-sets-open") |> render_click()
    render_async(view)
    assert has_element?(view, "#combat-sets-dialog", selected)
    view |> with_target("#combat-sets") |> render_click("dismiss", %{})
    assert has_element?(view, "#weapon-summary-1", "Slow blade")
    assert has_element?(view, "#set-review", selected)
  end

  test "same bases with no label are distinguishable", ctx do
    first = measured_dagger(physical: {25, 100})
    second = measured_dagger(physical: {10, 110})
    {:ok, ws} = Explore.change(ctx.scope, ctx.ws, {:spare, nil, first, "main1", :current, "1"})
    {:ok, _} = Explore.change(ctx.scope, ws, {:spare, nil, second, "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ctx.path <> "?view=sets")

    options =
      render(view)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#set-options button")
      |> Enum.map(&LazyHTML.text(&1))
      |> Enum.filter(&String.contains?(&1, "Main hand"))

    assert length(options) == 2
    assert options == Enum.uniq(options)
  end

  test "copy numbers stay with the same item across private views", ctx do
    ws = workspace(ctx.scope, spirit_walker())

    ws =
      for roll <- [125, 159], reduce: ws do
        current ->
          {:ok, updated} =
            Explore.change(
              ctx.scope,
              current,
              {:spare, nil, item("unique:443", %{"spirit" => roll}), "main1", :current, "1"}
            )

          updated
      end

    second = Enum.max(Map.keys(ws.items))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:equip, second, "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=sets")
    assert has_element?(view, "#weapon-summary-1", "Copy 2")
    view |> element("#show-discover") |> render_click()
    assert has_element?(view, "#source-effigy", "Equipped")
    assert has_element?(view, "#pick-effigy option[selected]", "Copy 2")
  end
end
