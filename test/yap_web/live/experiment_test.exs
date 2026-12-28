defmodule YapWeb.ExperimentTest do
  use YapWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Explore, Gear}
  alias Yap.Calculations.Objective

  setup %{conn: conn} do
    scope = user_scope_fixture()
    ws = workspace(scope, spirit_walker())
    goal = %Objective{ascendancy: "Huntress2", level: 62, campaign: 0, pins: %{"39887" => true, "10315" => true}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    %{scope: scope, ws: ws, conn: log_in_user(conn, scope.user)}
  end

  defp open(conn, ws, goal \\ "two") do
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=#{goal}")
    view
  end

  defp click(view, id), do: view |> element("#" <> id) |> render_click()

  defp compare(view, role) do
    click(view, "compare-" <> role)
    render_async(view, 10_000)
  end

  defp compare_gloves(ctx, plan, items, goal) do
    ws = workspace(ctx.scope, plan)
    {:ok, ws} = Explore.change(ctx.scope, ws, {:level, goal.level})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:viper_level, 16})

    equipped =
      for {slot, item} <- items, reduce: ws do
        current ->
          {:ok, next} = Explore.change(ctx.scope, current, {:save, nil, item, slot, :current, "1"})
          next
      end

    {:ok, saved} = Explore.save_goal(ctx.scope, equipped, :current, goal)
    view = open(ctx.conn, saved, "all_hits")
    compare(view, "plaguefinger")
    view
  end

  test "Connect pins and comparisons ignore the same hidden Complete tree allowance", ctx do
    view = open(ctx.conn, ctx.ws)
    click(view, "show-routes")
    click(view, "plan-tree")
    view |> form("#route-settings", route: %{ascendancy_points: "0"}) |> render_change()
    click(view, "plan-route")
    refute has_element?(view, "#route_ascendancy_points")
    click(view, "generate-routes")
    render_async(view, 10_000)
    assert has_element?(view, "#route-controls .summary", "2 / 8 Ascendancy")
    click(view, "show-discover")
    compare(view, "effigy")
    assert has_element?(view, "#scenario-with_item:enabled")
    assert has_element?(view, "#route-controls .summary", "2 / 8 Ascendancy")
    assert has_element?(view, "#equipment-comparison .context", "8 Ascendancy")
    click(view, "show-routes")
    click(view, "plan-tree")
    assert has_element?(view, "#route_ascendancy_points option[selected][value='0']")
  end

  test "a fixed tree over the target level shows zero available weapon points", ctx do
    plan = Map.put(spirit_walker(), "sets", %{"1" => %{"55118" => true}})
    ws = workspace(ctx.scope, plan)
    goal = %Objective{ascendancy: "Huntress2", level: 1, campaign: 0}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws)
    compare(view, "effigy")
    click(view, "scenario-direct")
    assert has_element?(view, "#scenario-direct", "Over budget")
    click(view, "combat-route-open")
    assert has_element?(view, "#combat-route-dialog .status", "Direct swap")
    assert has_element?(view, "#combat-route-dialog", "Over budget")
    view |> with_target("#combat-route") |> render_click("dismiss", %{})
    assert has_element?(view, "#route-controls .summary", "Set I · 1 / 0")
    refute has_element?(view, "#route-copy")
  end

  test "four views, an alternate with Kinship and a read-only tree inspector", ctx do
    view = open(ctx.conn, ctx.ws)
    compare(view, "effigy")
    assert has_element?(view, "#scenario-current", "Trusted Kinship")
    assert has_element?(view, "#scenario-direct", "Cannot equip")
    assert has_element?(view, "#scenario-with_item[aria-pressed=true]", "23 shared")
    assert has_element?(view, "#scenario-without_item", "24 shared")
    assert has_element?(view, "#equipment-comparison .reading", "1 fewer shared point")
    assert has_element?(view, "#trial-outcome", "Set II · No active source")
    assert has_element?(view, "#equipment-comparison", "30% more")
    assert has_element?(view, "#equipment-comparison", "20% less")
    assert has_element?(view, "#replan-differences", "INT")
    assert has_element?(view, "#replan-differences", "Azmerian Wolf")
    assert has_element?(view, "#route-map")
    assert has_element?(view, "#route-replace")
    assert has_element?(view, "#route-copy")
    refute has_element?(view, "#route-milestone")

    [preview] =
      view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#route-map") |> LazyHTML.attribute("data-preview")

    refute preview =~ "unique:"
    refute preview =~ "gear"
    refute preview =~ "items"
    assert JSON.decode!(preview)["plan"]["allocated"]["1140"] == "int"
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "41861"})
    assert has_element?(view, "#socket-name", "Trusted Kinship")
    refute has_element?(view, "#require-node")
    refute has_element?(view, "#edit-route")
    click(view, "trial-option-1")
    assert has_element?(view, "#scenario-with_item", "24 shared")
    assert has_element?(view, "#equipment-comparison .reading", "same number of points")
    assert has_element?(view, "#trial-outcome", "Set II · Allowed")
    refute has_element?(view, "#equipment-comparison", "30% more")
    click(view, "scenario-current")
    refute has_element?(view, "#route-copy")
    click(view, "scenario-direct")
    assert has_element?(view, "#equipment-comparison .reading", "12 INT required (7 available)")
    refute has_element?(view, "#route-copy")
    click(view, "scenario-with_item")
    assert has_element?(view, "#trial-option-1[aria-pressed=true]")
    click(view, "back-to-discovery")
    assert has_element?(view, "#source-effigy")
    assert {:ok, ws} = Explore.open(ctx.scope, ctx.ws.plan["id"])
    assert ws == ctx.ws
  end

  test "the replan without a coat honors the selected copy and hand of the spare sceptre", ctx do
    ws =
      for label <- ["Atlas", "Forest"], reduce: ctx.ws do
        ws ->
          sceptre = Map.put(item("unique:443"), "label", label)
          {:ok, next} = Explore.change(ctx.scope, ws, {:spare, nil, sceptre, "main1", :current, "1"})
          next
      end

    view = open(ctx.conn, ws)
    view |> form("#choose-effigy", %{"choice" => %{"effigy" => "2-off1"}}) |> render_change()
    compare(view, "fostering")
    click(view, "scenario-without_item")
    assert has_element?(view, "#trial-outcome", "Forest")
    click(view, "route-copy")
    assert has_element?(view, "#trial-save-details", "Off hand")

    assert {:error, {:redirect, %{to: "/builds/" <> id}}} =
             view |> form("#confirm-route-form", name: "Forest pack") |> render_submit()

    assert {:ok, copy} = Explore.open(ctx.scope, id)
    assert copy.plan["gear"]["off1"]["item"] == "unique:443"
    assert copy.items[copy.slots["off1"]]["label"] == "Forest"
  end

  test "Discover explains how to measure poison while preserving a comparison without any skill", ctx do
    plan = Map.drop(shadow([]), ~w(skills gem_revision))
    ws = workspace(ctx.scope, plan)
    view = open(ctx.conn, ws)
    click(view, "discover-all_hits")
    assert has_element?(view, "#poison-setup", "add Viper Strike to Set I in Skills")
    compare(view, "plaguefinger")
    assert has_element?(view, "#scenario-current", "Physical and chaos only")
    refute has_element?(view, "#scenario-current", "No active source")
    assert has_element?(view, "#scenario-direct", "All hit damage counts")
    assert has_element?(view, "#comparison-result", "Both replans chose the same passives")
    assert has_element?(view, "#poison-setup", "gem level and dagger damage")
    refute has_element?(view, "#equipment-comparison", "Opening poison")
    click(view, "explore-set-2")
    assert has_element?(view, "#poison-setup", "Set II")
    assert {:ok, ^ws} = Explore.open(ctx.scope, ws.plan["id"])
  end

  test "weighted comparisons show the direct swap even when both trees have the same physical hit", ctx do
    ws = workspace(ctx.scope, shadow([]))
    weapon = measured_dagger(physical: {30, 60})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, level: 20, campaign: 0, weights: %{poison: 5, faster: 5}}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws, "all_hits")
    compare(view, "plaguefinger")
    assert has_element?(view, "#comparison-result", "direct swap leaves estimated opening poison damage unchanged")
    assert has_element?(view, "#comparison-result", "no elemental damage")
    assert has_element?(view, "#comparison-metric", "Viper Strike · opening poison")

    for arm <- ~w(current direct with_item without_item) do
      assert has_element?(view, "#scenario-#{arm} .amount", "/s")
    end

    view |> element("#poison-setup button", "Routes") |> render_click()
    assert has_element?(view, "#route-primary option[selected][value=weighted]")
    assert {:ok, ^ws} = Explore.open(ctx.scope, ws.plan["id"])
  end

  test "Discover compares Viper Strike for Plaguefinger even when a different attack comes first", ctx do
    knives = %{"id" => "SkillGemEtherealKnives", "supports" => [], "set" => "1"}
    ws = workspace(ctx.scope, update_in(shadow([])["skills"], &[knives | &1]))
    weapon = measured_dagger(physical: {20, 32}, fire: {80, 175})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_opening, level: 65}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws, "all_hits")
    compare(view, "plaguefinger")
    click(view, "scenario-direct")
    click(view, "combat-route-open")
    assert has_element?(view, "#combat-route-dialog [data-measure=ordinary]")
    assert has_element?(view, "#combat-route-dialog .pair article:first-child", "Viper Strike")
    assert has_element?(view, "#combat-route-dialog .pair article:last-child", "Viper Strike")
    assert has_element?(view, "#combat-route-dialog .pair article:last-child", "Plaguefinger")
    view |> with_target("#combat-route") |> render_click("dismiss", %{})
    click(view, "scenario-current")
    click(view, "combat-route-open")
    assert has_element?(view, "#combat-route-dialog .status", "Starting tree")
    refute has_element?(view, "#combat-route-dialog .pair", "Proposed")
  end

  test "unverified daggers direct players to equipment before any damage entry or search", ctx do
    ws = workspace(ctx.scope, shadow([]))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item("unique:471"), "main1", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_opening, level: 65}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws, "all_hits")
    assert has_element?(view, "#poison-setup", "verified requirements")
    compare(view, "plaguefinger")
    assert has_element?(view, "#replan-error", "verified requirements")
    assert has_element?(view, "#scenario-with_item:disabled", "Unavailable")
    assert has_element?(view, "#scenario-without_item:disabled", "Unavailable")
    refute has_element?(view, "#poison-setup")
    refute has_element?(view, "#route-controls .goal-result")
    refute has_element?(view, "#equipment-comparison .case", "verified requirements")
    click(view, "show-routes")
    assert has_element?(view, "#goal-input", "verified requirements")
    assert has_element?(view, "#generate-routes:disabled")
    view |> element("#goal-input button", "My equipment") |> render_click()
    assert has_element?(view, "#equipment-view")
  end

  test "Discover compares the calculated goal in all scenarios and rechecks the copy", ctx do
    ws = workspace(ctx.scope, shadow([]))
    weapon = measured_dagger(physical: {20, 32}, fire: {80, 175})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_opening, level: 50}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws, "all_hits")
    compare(view, "plaguefinger")

    assert has_element?(view, "#comparison-metric", "Viper Strike · opening poison")

    for arm <- ~w(current direct with_item without_item) do
      assert has_element?(view, "#scenario-#{arm} .amount", "/s")
    end

    assert has_element?(view, "#comparison-result", "direct swap adds")
    refute has_element?(view, "#poison-setup")
    refute has_element?(view, "#comparison-result", "no elemental damage")
    assert has_element?(view, "#route-controls .goal-result", "Plaguefinger")
    click(view, "route-copy")
    assert has_element?(view, "#trial-save-details", "hypothetical")
    assert has_element?(view, "#confirm-route .goal-result", "opening poison")
    refute has_element?(view, "#confirm-route .goal-result", "Plaguefinger")
  end

  test "a replan can gain elemental damage from the same passive in both trees", ctx do
    monk = %{shadow([]) | "class" => "Monk", "ascendancy" => nil}
    goal = %Objective{kind: :route, level: 20, campaign: 0, pins: %{"32683" => true}}
    view = compare_gloves(ctx, monk, %{"main1" => measured_dagger(physical: {20, 35})}, goal)

    assert has_element?(view, "#comparison-result", "opening poison damage unchanged")
    assert has_element?(view, "#comparison-result", "cold damage through Essence of the Mountain")
    assert has_element?(view, "#scenario-with_item .amount", "30.06/s")
    assert has_element?(view, "#scenario-without_item .amount", "28.63/s")
  end

  test "the selected replan can equip a dagger the direct swap cannot", ctx do
    weapon = measured_dagger(physical: {20, 35}, fire: {35, 75})
    dagger = Map.put(weapon, "item", "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger3")
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_opening, level: 62, campaign: 0}
    view = compare_gloves(ctx, shadow([]), %{"main1" => dagger}, goal)

    assert has_element?(view, "#scenario-with_item[aria-pressed=true] .amount", "/s")
    refute has_element?(view, "#poison-setup")
    click(view, "scenario-direct")
    assert has_element?(view, "#poison-setup", "usable dagger")
  end

  test "unknown supports keep the swap estimate partial even when its starting value is zero", ctx do
    goal = %Objective{kind: :tree, level: 18, campaign: 0, ascendancy: "Shadow1", weights: %{attack_damage: 8}}

    for {support, ranges, expected} <- [
          {"SupportGemChaosInfusion", [fire: {20, 35}], "0/s partial"},
          {"SupportGemFireInfusion", [physical: {20, 35}], "20.45/s partial"}
        ] do
      plan = put_in(shadow([]), ["skills", Access.at(0), "supports"], [support])
      view = compare_gloves(ctx, plan, %{"main1" => measured_dagger(ranges)}, goal)
      assert has_element?(view, "#scenario-current .amount", expected)
      assert has_element?(view, "#comparison-result", "excludes unverified support effects")
      refute has_element?(view, "#comparison-result", "this stab deals no elemental damage")
    end
  end

  test "a glove swap can increase the opening poison and reduce the ordinary limit", ctx do
    items = %{
      "main1" => measured_dagger(physical: {20, 35}, fire: {6, 9}),
      "gloves" => item("unique:83"),
      "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 40})
    }

    goal = %Objective{kind: :tree, primary: :viper_opening, level: 37, campaign: 0, ascendancy: "Shadow1"}
    opening = compare_gloves(ctx, shadow([]), items, goal)
    assert has_element?(opening, "#comparison-result", "adds 7.81/s to estimated opening poison damage")
    assert has_element?(opening, "#comparison-result", "ordinary poison limit changes from 2 to 1")
    limit = compare_gloves(ctx, shadow([]), items, %{goal | primary: :viper_limit})
    assert has_element?(limit, "#comparison-result", "reduces estimated poison damage at the limit by 20.82/s")
    assert has_element?(limit, "#comparison-metric", "poison at limit")
  end

  test "Discover copy and replacement leave the target-level values in the preview", ctx do
    ws = workspace(ctx.scope, shadow([]))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:level, 5})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :life, level: 50, campaign: 0}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws, "all_hits")
    compare(view, "plaguefinger")
    assert has_element?(view, "#route-controls .goal-result strong", "630 →")

    for {action, label} <- [{"route-copy", "Changes in the copy"}, {"route-replace", "Changes to the current build"}] do
      click(view, action)
      assert has_element?(view, "#confirm-changes:not([open]) summary", label)
      assert has_element?(view, "#confirm-route .goal-result strong", "90 →")
      assert has_element?(view, "#confirm-route .build-changes dd", "90 →")
      refute has_element?(view, "#confirm-route .build-changes dd", "630 →")
      click(view, "cancel-route")
    end
  end

  test "weighted comparisons point to the controls that actually exist", ctx do
    plan = %{shadow([]) | "ascendancy" => nil}
    ws = workspace(ctx.scope, plan)
    goal = %Objective{kind: :tree, level: 32, weights: %{poison: 8}}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws, "all_hits")
    compare(view, "plaguefinger")
    assert has_element?(view, "#tree-balance")
    refute has_element?(view, "#tree-balance", "Edit goals")
    refute has_element?(view, "#tree-balance", "notables below")
  end

  test "replace explicitly checks actual equipment, needs confirmation and supports Undo", ctx do
    view = open(ctx.conn, ctx.ws, "three")
    compare(view, "effigy")
    click(view, "route-replace")
    assert has_element?(view, "#trial-save-details", "No active source")
    assert has_element?(view, "#trial-save-details", "equipped items stay unchanged")
    assert has_element?(view, "details#trial-passives:not([open]) summary", "refunded")
    assert has_element?(view, "details#trial-passives", "Attribute")
    assert has_element?(view, "#confirm-route details:not([open]) summary", "Changes to the current build")
    assert {:ok, ws} = Explore.open(ctx.scope, ctx.ws.plan["id"])
    assert ctx.ws == ws
    view |> form("#confirm-route-form") |> render_submit()
    assert has_element?(view, "#undo-route")
    assert has_element?(view, "#show-discover[aria-pressed=true]")
    assert has_element?(view, "#current-mechanic", "No active source")
    {:ok, changed} = Explore.open(ctx.scope, ws.plan["id"])
    assert changed.plan["allocated"] != ws.plan["allocated"]
    assert changed.slots == %{}
    refute changed.plan["gear"]
    click(view, "undo-route")
    assert {:ok, reverted} = Explore.open(ctx.scope, ws.plan["id"])
    assert reverted.plan["allocated"] == ws.plan["allocated"]
  end

  test "a hypothetical item goes into the selected slot in the copy only", ctx do
    view = open(ctx.conn, ctx.ws)
    view |> form("#choose-effigy", %{"choice" => %{"effigy" => "1-off1"}}) |> render_change()
    compare(view, "effigy")
    click(view, "route-copy")
    assert has_element?(view, "#trial-save-details", "Off hand")
    assert has_element?(view, "#trial-save-details", "essential Gear target")
    assert has_element?(view, "#trial-save-details", "hypothetical")

    assert {:error, {:redirect, %{to: "/builds/" <> id}}} =
             view |> form("#confirm-route-form", name: "One of each") |> render_submit()

    assert {:ok, copy} = Explore.open(ctx.scope, id)
    assert copy.plan["gear"]["off1"]["item"] == "unique:443"
    assert copy.items == %{}
    assert copy.slots == %{}
  end

  test "moving a sceptre target to the other hand promotes its interim only on this set", ctx do
    interim = %{"item" => dagger(), "stats" => []}
    target = %{"item" => "unique:443", "importance" => "essential", "interim" => interim}
    gear = %{"main1" => target, "main2" => target}
    plan = Map.merge(spirit_walker(), %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => gear})
    ws = workspace(ctx.scope, plan)
    view = open(ctx.conn, ws)
    view |> form("#choose-effigy", %{"choice" => %{"effigy" => "1-off1"}}) |> render_change()
    compare(view, "effigy")
    click(view, "route-copy")
    assert has_element?(view, "#trial-save-details", "Set I · Main hand")
    assert has_element?(view, "#trial-save-details", "interim")

    assert {:error, {:redirect, %{to: "/builds/" <> id}}} =
             view |> form("#confirm-route-form", name: "One sceptre") |> render_submit()

    assert {:ok, copy} = Explore.open(ctx.scope, id)
    assert copy.plan["gear"]["off1"] == Map.delete(target, "interim")
    assert copy.plan["gear"]["main1"] == interim
    assert copy.plan["gear"]["main2"] == target
    assert copy.slots == %{}
    assert {:ok, original} = Explore.open(ctx.scope, ws.plan["id"])
    assert original.plan["gear"] == gear
  end

  test "an interim sceptre moves with Effigy and stays an alternative", ctx do
    interim = %{"item" => "base:Metadata/Items/Weapons/OneHandWeapons/Sceptres/FourSceptre1", "stats" => []}
    target = %{"item" => "unique:443", "importance" => "essential", "interim" => interim}
    gear = %{"main1" => target, "main2" => target}
    plan = Map.merge(spirit_walker(), %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => gear})
    ws = workspace(ctx.scope, plan)
    view = open(ctx.conn, ws)
    view |> form("#choose-effigy", %{"choice" => %{"effigy" => "1-off1"}}) |> render_change()
    compare(view, "effigy")
    click(view, "route-copy")
    assert has_element?(view, "#trial-save-details", "interim item moves with it")

    assert {:error, {:redirect, %{to: "/builds/" <> id}}} =
             view |> form("#confirm-route-form", name: "One sceptre") |> render_submit()

    assert {:ok, copy} = Explore.open(ctx.scope, id)
    assert copy.plan["gear"] == %{"off1" => target, "main2" => target}
    assert copy.slots == %{}
  end

  test "copy and replacement show the companion permission that actual equipment loses on set II", ctx do
    ws = workspace(ctx.scope, put_in(spirit_walker(), ["allocated", "1140"], "int"))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:level, 62})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item("unique:443"), "main1", :current, "1"})
    goal = %Objective{ascendancy: "Huntress2", level: 62, campaign: 0, pins: %{"39887" => true, "10315" => true}}
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws)
    compare(view, "fostering")
    assert has_element?(view, "#trial-outcome", "Set II · Allowed")
    click(view, "route-replace")
    assert has_element?(view, "#trial-saved-set-2", "Set II · No active source")
    click(view, "cancel-route")
    click(view, "route-copy")
    assert has_element?(view, "#trial-saved-set-1", "Set I · Allowed")
    assert has_element?(view, "#trial-saved-set-2", "Set II · No active source")

    assert {:error, {:redirect, %{to: "/builds/" <> id}}} =
             view |> form("#confirm-route-form", name: "Both sets") |> render_submit()

    assert {:ok, copy} = Explore.open(ctx.scope, id)
    assert {:ok, %{current: %{status: :allowed}}} = Explore.discover(ctx.scope, copy, :current, "1", :two)
    assert {:ok, %{current: %{status: :missing}}} = Explore.discover(ctx.scope, copy, :current, "2", :two)
  end

  test "a shared swap can make the sceptre on the other set depend on an unverified ring", ctx do
    armour = item("base:Metadata/Items/Armours/BodyArmours/FourBodyDex1", %{"int" => 5})
    {:ok, ws} = Explore.change(ctx.scope, ctx.ws, {:save, nil, armour, "body", :current, "1"})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item(ring(), %{"int" => 5}), "ring1", :current, "1"})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item("unique:443"), "main2", :current, "2"})
    view = open(ctx.conn, ws)
    assert has_element?(view, "#source-fostering", "Set II")
    assert has_element?(view, "#source-fostering", "Main hand · Requirements unverified")
    compare(view, "fostering")
    click(view, "scenario-direct")
    assert has_element?(view, "#equipment-comparison .reading", "Set II · A third companion type is unverified")
    refute has_element?(view, "#equipment-comparison .reading", "Only two companion types remain")
    click(view, "scenario-with_item")
    refute has_element?(view, "#equipment-comparison .reading", "A third companion type is unverified")
  end

  test "another tab invalidates the comparison before the confirmation", ctx do
    view = open(ctx.conn, ctx.ws)
    compare(view, "effigy")
    assert {:ok, _} = Explore.change(ctx.scope, ctx.ws, {:level, 65})
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#route-copy")
    refute has_element?(view, "#confirm-route")
  end

  test "a running Routes search leaves Discover ready to retry the selected hand", ctx do
    view = open(ctx.conn, ctx.ws)
    view |> form("#choose-effigy", %{"choice" => %{"effigy" => "1-off1"}}) |> render_change()

    :ok =
      Explore.Routing.exclusive(fn ->
        compare(view, "effigy")
        assert has_element?(view, ".mechanic-discovery [role=alert]", "Another search is running")
        assert has_element?(view, "#compare-effigy:enabled")
        refute has_element?(view, "#equipment-comparison")
        :ok
      end)

    compare(view, "effigy")
    assert has_element?(view, "#equipment-comparison", "Hypothetical · Off hand")
    assert {:ok, ws} = Explore.open(ctx.scope, ctx.ws.plan["id"])
    assert ws == ctx.ws
  end

  test "Ascendancy costs and the displaced dagger matter even at the same shared cost", ctx do
    ws = workspace(ctx.scope, shadow([]))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    view = open(ctx.conn, ws, "necrotic")
    compare(view, "splinter")
    assert has_element?(view, "#equipment-comparison .reading", "2 fewer Ascendancy points")
    assert has_element?(view, "#equipment-comparison .reading", "Viper Strike needs Dagger")
    assert has_element?(view, "#replan-differences", "Spear Throw")
  end

  test "a deeper tree can enable poison only by leaving the Avatar of Fire bow unusable", ctx do
    {:ok, tree} = Yap.Trees.fetch(ctx.ws.plan["revision"])
    ws = workspace(ctx.scope, Yap.Builds.Plan.new(tree, "Witch", false))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:level, 50})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item("unique:470"), "main1", :current, "1"})

    goal = %Objective{
      kind: :tree,
      level: 50,
      campaign: 0,
      travel: "dex",
      weights: %{mana_percent: 8, shield_percent: 5}
    }

    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws, "stack")
    compare(view, "snakebite")

    assert has_element?(view, "#scenario-with_item", "Allowed")
    assert has_element?(view, "#scenario-with_item", "Snakebite")
    assert has_element?(view, "#equipment-comparison .reading .warning", "Main hand · 89 DEX required (82 available)")
    assert has_element?(view, "#route-controls", "Set I still cannot equip Main hand.")
    assert {:ok, ^ws} = Explore.open(ctx.scope, ws.plan["id"])
  end

  test "trial copy shows goals blocked by the real equipment even at the same level", ctx do
    ws = workspace(ctx.scope, shadow([]))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:level, 50})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})

    goal = %Objective{
      ascendancy: "Shadow1",
      level: 50,
      campaign: 0,
      kind: :tree,
      weights: %{shock: 10, attack_damage: 1}
    }

    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, goal)
    view = open(ctx.conn, ws, "stack")
    compare(view, "snakebite")
    click(view, "scenario-with_item")
    assert has_element?(view, "#route-controls .build-changes", "Shock magnitude")
    click(view, "route-copy")
    assert has_element?(view, "#confirm-route .build-changes dl div:first-child dt", "Shock magnitude")
    assert has_element?(view, "#confirm-route .build-changes dl div:first-child dd", "blocked")
    assert has_element?(view, "#confirm-route .warning", "Plaguefinger")
  end

  test "the pinned Assassin cannot save a blocked result or leak that result across snapshots", ctx do
    plan = Map.put(shadow(), "milestones", [%{"title" => "Act 2", "allocated" => %{}, "ascendancy" => nil}])
    ws = workspace(ctx.scope, plan)
    {:ok, tree} = Yap.Trees.fetch(plan["revision"])
    {:ok, ws} = Explore.save_goal(ctx.scope, ws, :current, poison_goal(tree, ws.plan, :lethal))
    view = open(ctx.conn, ws, "stack")
    compare(view, "snakebite")
    assert has_element?(view, "#scenario-with_item", "Blocked")
    assert has_element?(view, "#trial-outcome", "Lethal Venom")
    assert has_element?(view, "#trial-outcome", "Extra capacity from Snakebite")
    refute has_element?(view, "#route-copy")
    refute has_element?(view, "#route-replace")
    view |> form("#explore-snapshot", %{"at" => "0"}) |> render_change()
    refute has_element?(view, "#equipment-comparison")
    assert has_element?(view, "#compare-snakebite")
  end
end
