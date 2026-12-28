defmodule YapWeb.ImproveTest do
  use YapWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.Explore

  setup %{conn: conn} do
    scope = user_scope_fixture()
    %{scope: scope, conn: log_in_user(conn, scope.user)}
  end

  defp click(view, id), do: view |> element("#" <> id) |> render_click()

  defp search(view, options \\ %{}) do
    view |> form("#improve-settings", improve: options) |> render_submit()
    render_async(view, 10_000)
  end

  defp equipped(scope) do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})

    {:ok, ws} =
      Explore.change(
        scope,
        ws,
        {:save, nil, measured_dagger(physical: {20, 50}, fire: {200, 300}), "main1", :current, "1"}
      )

    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    ws
  end

  defp with_mixed_spare(scope, plan) do
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    spare = Map.put(measured_dagger(physical: {20, 40}, fire: {30, 60}), "label", "Ember Edge")
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, spare, "main1", :current, "1"})
    ws
  end

  test "an owned pair explains the combined gain and confirms only a private copy", %{conn: conn, scope: scope} do
    ws = with_mixed_spare(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 0, equipment: "passives"})
    assert has_element?(view, "#keep-build")
    search(view, %{refunds: 0, equipment: "owned"})
    assert has_element?(view, "#improve-option-0", "1745.36/s")
    refute has_element?(view, "#improve-skills")
    assert has_element?(view, "#improve-result .item-substitutions", "Ember Edge")
    assert has_element?(view, "#improve-result .item-substitutions", "30–60 fire")
    assert has_element?(view, "#improve-result .warning", "With Plaguefinger, you cannot inflict elemental ailments.")
    assert has_element?(view, "#improve-breakdown", "1249.52/s")
    assert has_element?(view, "#improve-breakdown", "925.57/s")
    assert has_element?(view, "#improve-breakdown strong", "1745.36/s")
    click(view, "combat-route-open")
    assert has_element?(view, "#combat-route-dialog", "Proposed tree and equipment")
    assert has_element?(view, "#combat-route-dialog .pair", "Ember Edge")
    assert has_element?(view, "#combat-route-dialog .pair", "Plaguefinger")
    assert has_element?(view, "#combat-route [data-measure=ordinary] td:last-child")
    refute has_element?(view, "#combat-route [data-measure=ordinary] td:last-child", "—")
    view |> with_target("#combat-route") |> render_click("dismiss", %{})
    refute has_element?(view, "#route-replace")
    refute has_element?(view, "#route-milestone")
    html = render(view)
    for id <- Map.keys(ws.items), do: refute(html =~ id)
    [map] = html |> LazyHTML.from_fragment() |> LazyHTML.query("#route-map") |> LazyHTML.attribute("data-preview")
    refute map =~ "Ember Edge"
    refute map =~ "Plaguefinger"
    click(view, "route-copy")
    assert has_element?(view, "#confirm-route .item-substitutions", "Ember Edge")
    assert has_element?(view, "#confirm-route .item-substitutions", "Plaguefinger")
    assert has_element?(view, "#confirm-route", "No passive changes")
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    view |> form("#confirm-route-form", name: "Scorched") |> render_submit()
    {"/builds/" <> copy_id, _} = assert_redirect(view)
    assert {:ok, copy} = Explore.open(scope, copy_id)
    assert copy.plan["name"] == "Scorched"
    assert copy.items[copy.slots["main1"]]["label"] == "Ember Edge"
    assert copy.items[copy.slots["gloves"]]["item"] == "unique:97"
  end

  test "excluding a suggested item clears the preview and suppresses owned and hypothetical copies", %{
    conn: conn,
    scope: scope
  } do
    ws = with_mixed_spare(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 0, equipment: "upgrades"})
    assert has_element?(view, "#route-map")
    view |> element("#improve-result [aria-label='Exclude Plaguefinger']") |> render_click()
    refute has_element?(view, "#route-map")
    refute has_element?(view, "#route-copy")
    refute has_element?(view, "#improve-result")
    search(view, %{refunds: 0, equipment: "upgrades"})
    refute has_element?(view, "#improve-result .item-substitutions", "Plaguefinger")
    assert {:ok, current} = Explore.open(scope, ws.plan["id"])
    assert current.items == ws.items
    assert "unique:97" in current.availability.excluded
  end

  test "does not recommend keeping an excluded loadout", %{conn: conn, scope: scope} do
    ws = equipped(scope)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:97"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 0, equipment: "passives"})
    assert has_element?(view, "#unmet-items", "No improvement met your item rules")
    refute has_element?(view, "#keep-build")
  end

  test "the one-new-unique experiment stays separate from a real respec and clears its save actions", %{
    conn: conn,
    scope: scope
  } do
    ws = with_mixed_spare(scope, shadow())
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{equipment: "upgrades", refunds: 1})
    assert has_element?(view, "#improve-result h3", "Requires a new unique")
    assert has_element?(view, "#route-replace")
    assert has_element?(view, "#route-copy")
    view |> element("#improve-result .option", "With Plaguefinger") |> render_click()
    assert has_element?(view, "#route-controls", "Preview only")
    assert has_element?(view, "#improve-result .item-substitutions", "Not owned")
    refute has_element?(view, "#route-replace")
    refute has_element?(view, "#route-copy")

    for action <- ["copy", "replace"] do
      view |> with_target(".route-finder") |> render_click(action, %{})
    end

    refute has_element?(view, "#confirm-route")
    click(view, "improve-option-0")
    assert has_element?(view, "#route-copy")
    assert has_element?(view, "#route-replace")
    refute has_element?(view, "#improve-result .item-substitutions")
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
  end

  test "compare a cheaper respec, confirm, undo, and recalculate at the same level", %{conn: conn, scope: scope} do
    ws = equipped(scope)
    goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", weights: %{life_percent: 8}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore")
    click(view, "show-improve")
    assert has_element?(view, "#improve-baseline", "447.07/s")
    search(view)
    assert has_element?(view, "#improve-option-0[aria-pressed=true]", "5 refunds")
    assert has_element?(view, "#improve-option-1", "1 refund")
    assert has_element?(view, "#route-map")
    assert has_element?(view, "#route-controls", "Plaguefinger")
    refute has_element?(view, "#route-milestone")
    click(view, "improve-option-1")
    assert has_element?(view, "#improve-option-1[aria-pressed=true]")
    assert has_element?(view, "#route-controls", "487.71/s")

    [data] =
      render(view) |> LazyHTML.from_fragment() |> LazyHTML.query("#route-map") |> LazyHTML.attribute("data-preview")

    refute data =~ "unique:"
    refute data =~ "damage"
    assert length(JSON.decode!(data)["removed"]) == 1
    click(view, "route-replace")
    refute has_element?(view, "#clear-weights-on-replace")
    assert has_element?(view, "#trial-passives summary", "1 refund · 1 added · 1 removed")
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    view |> form("#confirm-route-form") |> render_submit()
    assert has_element?(view, "#undo-route")
    assert {:ok, saved} = Explore.open(scope, ws.plan["id"])
    assert saved.goals == ws.goals
    assert has_element?(view, "#improve-baseline", "487.71/s")
    click(view, "undo-route")
    assert has_element?(view, "#improve-baseline", "447.07/s")
    assert {:ok, restored} = Explore.open(scope, ws.plan["id"])
    assert restored.plan["allocated"] == ws.plan["allocated"]
    assert restored.slots == ws.slots
    assert restored.goals == ws.goals
  end

  test "Replace and Undo retain this search's goal, refund limit and life minimum", %{conn: conn, scope: scope} do
    ws = equipped(scope)
    id = ws.slots["main1"]
    weapon = Map.put(ws.items[id], "rolls", %{"str" => 0, "life" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:save, id, weapon, "main1", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 3, minimum_life: 1100, primary: "life"})
    click(view, "route-replace")
    assert has_element?(view, "#trial-passives summary", "3 refunds")
    view |> form("#confirm-route-form") |> render_submit()

    for level <- [1260, 1230] do
      if level == 1230, do: click(view, "undo-route")
      assert has_element?(view, "#improve-baseline", to_string(level))
      assert has_element?(view, "#improve_refunds option[value='3'][selected]")
      assert has_element?(view, "#improve_minimum_life[value='1100']")
      refute has_element?(view, "#route-map")
    end
  end

  test "missing life rolls name the actual fields on a unique", %{conn: conn, scope: scope} do
    ws = workspace(scope, spirit_walker())
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"str" => 0, "life" => 0, "int" => 5})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443", %{"spirit" => 153}), "main1", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    assert has_element?(view, "#improve-missing", "Main hand (All attributes)")
    refute has_element?(view, "#improve-missing", "Strength")
  end

  test "an opening hit gain discloses a lower full-stack estimate on each set", %{conn: conn, scope: scope} do
    plan = shadow([])
    {:ok, tree} = Yap.Trees.fetch(plan["revision"])
    goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", pins: %{"15986" => true}}
    {:ok, request} = Yap.Calculations.Routes.prepare(tree, "Shadow", plan, goal)
    {:ok, result} = Yap.Calculations.Routes.generate(tree, request, :fresh)
    ws = workspace(scope, Map.merge(plan, result.tree))
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    weapon = measured_dagger(physical: {20, 50}, fire: {200, 300})

    ws =
      for set <- ~w(1 2), slot <- ["main" <> set, "off" <> set], reduce: ws do
        ws ->
          {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, slot, :current, set})
          ws
      end

    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 1})

    for set <- ~w(I II) do
      assert has_element?(
               view,
               "#improve-result .warning",
               "Set #{set} · Viper Strike · poison at limit 741.54/s → 543.79/s"
             )
    end
  end

  test "companion and Spirit details reflect a newly active Effigy", %{conn: conn, scope: scope} do
    ws = workspace(scope, spirit_walker())
    effigy = item("unique:443", %{"all" => 12, "spirit" => 153})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, effigy, "main1", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    assert has_element?(view, "#improve-view", "two different companion types")
    search(view)
    assert has_element?(view, "#improve-result", "With these changes")
    assert has_element?(view, "#improve-result", "one companion of each type")
    assert has_element?(view, "#improve-result", "153 Spirit")
  end

  test "a life minimum constrains suggestions without hiding a measured individual swap", %{conn: conn, scope: scope} do
    ws = workspace(scope, spirit_walker())
    dagger = item(dagger(), %{"life" => 100, "str" => 0})
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"life" => 150, "str" => 0, "int" => 5})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, dagger, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, boots, "boots", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 0, minimum_life: 1360})
    assert has_element?(view, "#improve-breakdown", "1330")
    assert has_element?(view, "#improve-breakdown", "Below minimum life on Set I")
    assert has_element?(view, "#improve-breakdown", "1380")
    assert has_element?(view, "#improve-breakdown strong", "1480")
  end

  test "unmeasurable goals point to inputs and settings invalidate the preview", %{conn: conn, scope: scope} do
    ws = equipped(scope)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view)
    assert has_element?(view, "#route-map")
    view |> form("#improve-settings", improve: %{primary: "life"}) |> render_change()
    refute has_element?(view, "#route-map")
    assert has_element?(view, "#improve-search:disabled")
    assert has_element?(view, "#improve-missing", "Strength")
    click(view, "explore-set-2")
    assert has_element?(view, "#improve-missing", "dagger")
    assert has_element?(view, "#show-improve[aria-pressed=true]")
    view |> element("#improve-missing button") |> render_click()
    assert has_element?(view, "#equipment-view")
  end

  test "a roll that could activate a second dagger leads to equipment rather than support links", %{
    conn: conn,
    scope: scope
  } do
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:level, 20})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    zero = %{"life" => 0, "str" => 0, "dex" => 0, "int" => 0}
    main = Map.put(measured_dagger(physical: {31, 61}), "rolls", Map.delete(zero, "dex"))

    off =
      Map.merge(measured_dagger(physical: {2, 4}), %{
        "item" => String.replace_suffix(dagger(), "1", "3"),
        "rolls" => zero
      })

    {:ok, ws} = Explore.change(scope, ws, {:save, nil, main, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, off, "off1", :current, "1"})

    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    assert has_element?(view, "#improve-missing", "Main hand (Dexterity)")
    refute has_element?(view, "#improve-missing", "support")
    assert has_element?(view, "#improve-search:disabled")
    view |> element("#improve-missing button") |> render_click()
    assert has_element?(view, "#equipment-view")
  end

  test "a missing life minimum input identifies the item and field on the affected set", %{conn: conn, scope: scope} do
    ws = equipped(scope)
    id = ws.slots["main1"]
    weapon = Map.put(ws.items[id], "rolls", %{"str" => 0, "life" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:save, id, weapon, "main1", :current, "1"})
    other = update_in(weapon["rolls"], &Map.delete(&1, "life"))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, other, "main2", :current, "2"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 3, minimum_life: 1, equipment: "passives"})
    assert has_element?(view, "#no-match", "Set II · life is unverified")
    assert has_element?(view, "#no-match", "Main hand (Maximum life)")
    refute has_element?(view, "#no-match", "Set I ·")
    refute has_element?(view, "#route-map")
  end

  test "changing the primary goal still updates its estimate with an invalid life minimum", %{conn: conn, scope: scope} do
    ws = equipped(scope)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 1})
    assert has_element?(view, "#route-map")
    view |> form("#improve-settings", improve: %{minimum_life: 0}) |> render_change()
    assert has_element?(view, "#improve-search:disabled")
    search(view, %{minimum_life: 0})
    assert has_element?(view, "#improve-error", "whole number")
    refute has_element?(view, "#improve-result")
    view |> form("#improve-settings", improve: %{primary: "life", minimum_life: 0}) |> render_change()
    assert has_element?(view, "#improve-error")
    assert has_element?(view, "#improve_primary option[value='life'][selected]")
    assert has_element?(view, "#improve_minimum_life[value='0']")
    assert has_element?(view, "#improve-missing", "Strength")
    refute has_element?(view, "#route-map")
    view |> form("#improve-settings", improve: %{minimum_life: ""}) |> render_change()
    refute has_element?(view, "#improve-error")
    assert has_element?(view, "#improve-missing", "Strength")
  end

  test "completing equipment keeps the active search settings scoped to this set", %{
    conn: conn,
    scope: scope
  } do
    ws = equipped(scope)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    fields = %{primary: "life", equipment: "passives", refunds: 2, minimum_life: 900}
    view |> form("#improve-settings", improve: fields) |> render_change()
    view |> element("#improve-missing button") |> render_click()
    click(view, "equip-main1")
    view |> element("#inventory button[phx-click=edit]") |> render_click()
    view |> form("#owned-item", equipment: %{rolls: %{life: "27", str: "0"}}) |> render_submit()
    click(view, "show-improve")
    assert has_element?(view, "#improve_primary option[value='life'][selected]")
    assert has_element?(view, "#improve_equipment option[value='passives'][selected]")
    assert has_element?(view, "#improve_refunds option[value='2'][selected]")
    assert has_element?(view, "#improve_minimum_life[value='900']")
    assert has_element?(view, "#improve-baseline", "1257")
    assert has_element?(view, "#improve-search:enabled")
    refute has_element?(view, "#improve-missing")
    refute has_element?(view, "#improve-result")
    click(view, "explore-set-2")
    assert has_element?(view, "#improve_primary option[value='viper_opening'][selected]")
    click(view, "explore-set-1")
    assert has_element?(view, "#improve_primary option[value='life'][selected]")
  end

  test "a zero refund budget can recommend no change and a stale save cannot apply", %{conn: conn, scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    search(view, %{refunds: 0})
    assert has_element?(view, "#keep-build")
    refute has_element?(view, "#route-copy")

    for refunds <- [0, 3] do
      search(view, %{refunds: refunds, minimum_life: 99999})
      refute has_element?(view, "#keep-build")
      assert has_element?(view, "#no-match", "Set II · 1230 life")
    end

    assert has_element?(view, "#improve-blocked", "Minimum life")
    search(view, %{refunds: 3, minimum_life: ""})
    assert has_element?(view, "#route-copy")
    assert has_element?(view, "#route-controls", "Trusted Kinship")
    click(view, "route-replace")
    assert has_element?(view, "#trial-passives summary", "3 refunds · 0 added · 0 removed · 3 changed")
    {:ok, _} = change_level_without_notification(scope, ws, 99)
    view |> form("#confirm-route-form") |> render_submit()
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#improve-view")
    {:ok, current} = Explore.open(scope, ws.plan["id"])
    assert current.plan == ws.plan
  end
end
