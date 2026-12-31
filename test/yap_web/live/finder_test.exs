defmodule YapWeb.FinderTest do
  use YapWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Builds, Explore}

  setup %{conn: conn} = context do
    scope = user_scope_fixture()
    state = if context[:no_skills], do: Map.drop(shadow(), ~w(gem_revision skills)), else: shadow()
    first = %{"allocated" => %{}, "title" => "Act 2", "ascendancy" => nil, "notes" => "My early advice"}
    ws = workspace(scope, Map.merge(state, %{"notes" => "Guide text", "milestones" => [first]}))

    ws =
      if context[:no_targets] do
        ws
      else
        {:ok, tree} = Yap.Trees.fetch(state["revision"])
        {:ok, ws} = Explore.save_goal(scope, ws, :current, poison_goal(tree, state, :lethal))
        ws
      end

    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore")
    view |> element("#show-routes") |> render_click()
    %{scope: scope, ws: ws, view: view}
  end

  defp settings_form(view, changes) do
    for {key, _} <- changes, has_element?(view, "#add-goal-#{key}") do
      view |> element("#add-goal-#{key}") |> render_click()
    end

    form(view, "#route-settings", route: changes)
  end

  defp poison_weights(view) do
    view
    |> settings_form(%{poison: "8", life_percent: "4", evasion_percent: "2", refunds: "0"})
    |> render_change()
  end

  defp save_set(view, name) do
    view |> element("#manage-goals") |> render_click()
    view |> form("#save-goal-set", name: name) |> render_submit()
  end

  defp review_set(view, action, name) do
    view |> element("#goal-sets button[aria-label='#{action} #{name}']") |> render_click()
  end

  defp apply_set(view) do
    view |> element("#apply-goal-set") |> render_click()
  end

  defp choose_targets(view, style) do
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    goal = poison_goal(tree, shadow(), style)
    component = with_target(view, ".route-finder")
    projection = projection(view)

    for key <- projection["required"] ++ projection["excluded"] do
      render_click(component, "remove", %{"key" => key})
    end

    if projection["plan"]["ascendancy"] != "Shadow1" do
      view |> form("#route-branch", branch: "Shadow1") |> render_change()
    end

    for {keys, button} <- [{Map.keys(goal.pins), "#require-node"}, {goal.excluded, "#avoid-node"}],
        key <- keys do
      render_click(component, "inspect", %{"key" => key})
      view |> element(button) |> render_click()
    end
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

  @tag :no_targets
  test "a calculated primary is saved with the build and named goals, independently of its tie-breakers", ctx do
    %{view: view, scope: scope, ws: ws, conn: conn} = ctx
    assert has_element?(view, "#route-primary option[selected][value='weighted']")
    refute has_element?(view, "#route-primary[aria-describedby]")
    view |> form("#route-objective", primary: "life") |> render_change()
    assert has_element?(view, "#route-primary[aria-describedby='goal-scope']")
    view |> settings_form(%{level: "42", campaign: "8"}) |> render_change()
    assert has_element?(view, "#generate-routes:enabled")
    assert has_element?(view, "#weights-title", "Tie-breakers")
    assert has_element?(view, "#travel-str[aria-pressed=true][disabled]")
    view |> settings_form(%{attack_speed: "10"}) |> render_change()
    save_set(view, "Endurance")
    view |> form("#route-objective", primary: "weighted") |> render_change()
    assert has_element?(view, "#travel-dex[aria-pressed=true]:enabled")
    view |> element("#manage-goals") |> render_click()
    assert has_element?(view, "#goal-sets .entry", "Maximum life")
    review_set(view, "Load", "Endurance")
    assert has_element?(view, "#goal-sets", "Primary goal · Maximum life")
    apply_set(view)
    assert has_element?(view, "#route_attack_speed option[value='10'][selected]")
    view |> element("#reset-weights") |> render_click()

    {:ok, again, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    assert has_element?(again, "#route-primary option[selected][value='life']")
    refute has_element?(again, "#route_attack_speed")
    generate(again)
    assert has_element?(again, "#route-controls .goal-result", "Maximum life · Set I")
    assert has_element?(again, "#route-sources .node small", "maximum life")
    refute Map.has_key?(projection(again), "target")
    again |> element("#route-replace") |> render_click()
    assert has_element?(again, "#confirm-route .goal-result", "Maximum life")
    assert {:ok, before} = Explore.report(scope, ws, :current, "1")
    assert has_element?(again, "#confirm-route .goal-result", "Character level 100")
    assert has_element?(again, "#confirm-route .goal-result strong", "#{before.ratings.life} →")
    refute has_element?(again, "#confirm-route details .goal-result")
    again |> form("#confirm-route-form") |> render_submit()
    assert has_element?(again, "#route-primary option[selected][value='life']")
    assert {:ok, saved} = Explore.open(scope, ws.plan["id"])
    assert saved.goals.data["primary"] == "life"
    refute Map.has_key?(saved.plan, "primary")
  end

  @tag :no_targets
  test "a poison search follows the chosen weapon set and keeps the result labelled while inspecting another", ctx do
    %{scope: scope, ws: ws, conn: conn} = ctx
    dagger = measured_dagger(physical: {12, 21}, fire: {100, 152})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, dagger, "main2", :current, "2"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "2"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes&set=2")
    view |> form("#route-objective", primary: "viper_limit") |> render_change()
    view |> settings_form(%{level: "60"}) |> render_change()
    assert has_element?(view, "#goal-input", "gem level")
    assert has_element?(view, "#goal-input[role=status]")
    assert has_element?(view, "#route-primary[aria-describedby='goal-scope goal-input']")
    view |> element("#goal-input button") |> render_click()
    view |> form("#viper-level", level: 15) |> render_submit()
    view |> element("#show-routes") |> render_click()
    refute has_element?(view, "#goal-input")
    assert has_element?(view, "#route-primary[aria-describedby='goal-scope']")
    assert has_element?(view, "#goal-scope", "Set II")
    generate(view)
    assert has_element?(view, "#preview-complete", "poison at limit")
    assert has_element?(view, ".goal-result", "Plaguefinger")
    assert has_element?(view, ".goal-result", "Lethal Venom")
    assert has_element?(view, "#route-sources .node small", "poison/s")
    view |> element("#explore-set-1") |> render_click()
    assert has_element?(view, ".goal-result", "Set II")
    view |> element("#edit-route") |> render_click()
    assert has_element?(view, "#goal-scope", "Set I")
    assert has_element?(view, "#generate-routes[disabled]")
    assert has_element?(view, "#goal-input", "usable dagger")
    refute has_element?(view, "#route-copy")
    view |> form("#explore-snapshot", at: "0") |> render_change()
    assert has_element?(view, "#goal-input", "Add Viper Strike")
  end

  @tag :no_targets
  test "an unaffordable dagger explains the missing starting result and the check at the saved level", ctx do
    ws = workspace(ctx.scope, shadow([]))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:level, 1})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:viper_level, 15})
    weapon = measured_dagger(physical: {100, 140})
    weapon = Map.put(weapon, "item", "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger9")
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> form("#route-objective", primary: "viper_limit") |> render_change()
    assert has_element?(view, "#goal-input", "target level")
    view |> settings_form(%{level: "65", campaign: "24"}) |> render_change()
    generate(view)
    assert has_element?(view, ".goal-result", "Starting tree · No usable dagger")
    assert has_element?(view, ".goal-result strong", "— →")
    assert has_element?(view, ".goal-result strong", "/s")
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route .goal-result", "Character level 1")
    assert has_element?(view, "#confirm-route .goal-result .warning", "usable dagger")
    refute has_element?(view, "#confirm-route .goal-result strong", "/s")
  end

  @tag :no_targets
  test "a calculated life gain is distinct from a missing percentage modifier", %{view: view} do
    view |> form("#route-objective", primary: "life") |> render_change()
    view |> settings_form(%{level: "8", campaign: "0", life_percent: "5"}) |> render_change()
    generate(view)
    assert has_element?(view, ".goal-result", "Maximum life")
    assert has_element?(view, "#tree-balance", "No matching tie-breaker modifiers for maximum life")
    refute has_element?(view, "#route-controls", "No known gain for maximum life")
  end

  @tag :no_targets
  test "a failed search for one set cannot show a stale warning on another", ctx do
    ws = workspace(ctx.scope, shadow([]))
    {:ok, ws} = Explore.change(ctx.scope, ws, {:viper_level, 15})
    first = measured_dagger(cold: {80, 100})
    second = measured_dagger(physical: {80, 100})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, first, "main1", :current, "1"})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, second, "main2", :current, "2"})
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> settings_form(%{level: "2", campaign: "0"}) |> render_change()
    view |> form("#route-objective", primary: "viper_opening") |> render_change()
    generate(view)
    assert has_element?(view, "#route-error", "No eligible poison damage")
    view |> element("#explore-set-2") |> render_click()
    refute has_element?(view, "#route-error")
    view |> element("#explore-set-1") |> render_click()
    view |> element("#generate-routes") |> render_click()
    view |> element("#explore-set-2") |> render_click()
    render_async(view, 5000)
    refute has_element?(view, "#route-error")
    generate(view)
    assert has_element?(view, ".goal-result", "Set II")
  end

  @tag :no_targets
  test "searchable goals are optional until added and round-trip through named sets", ctx do
    %{view: view, scope: scope, ws: ws, conn: conn} = ctx
    assert has_element?(view, "#goal-query[role=combobox][aria-controls=goal-options]")
    assert has_element?(view, "#goal-picker .choices[hidden]")
    assert has_element?(view, "[aria-label='On this build'] #add-goal-poison")
    assert has_element?(view, "[aria-label='Damage types'] #add-goal-elemental_damage")
    refute has_element?(view, ".priorities")
    assert has_element?(view, "#generate-routes[disabled]")
    view |> element("#add-goal-elemental_damage") |> render_click()
    assert has_element?(view, "#route_elemental_damage option[value='5'][selected]")
    refute has_element?(view, "#add-goal-elemental_damage")
    refute has_element?(view, "#generate-routes[disabled]")
    view |> settings_form(%{elemental_damage: "10", cast_speed: "4"}) |> render_change()
    render_click(with_target(view, ".route-finder"), "add-goal", %{"key" => "elemental_damage"})
    assert has_element?(view, "#route_elemental_damage option[value='10'][selected]")
    save_set(view, "Elemental spell")
    view |> element("#reset-weights") |> render_click()
    refute has_element?(view, ".priorities")
    view |> element("#manage-goals") |> render_click()
    review_set(view, "Load", "Elemental spell")
    assert has_element?(view, "#goal-sets", "Elemental damage 10")
    apply_set(view)
    {:ok, again, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    assert has_element?(again, "#route_elemental_damage option[value='10'][selected]")
    assert has_element?(again, "#route_cast_speed option[value='4'][selected]")
    again |> element("#remove-goal-cast_speed") |> render_click()
    assert has_element?(again, "#add-goal-cast_speed")
    refute has_element?(again, "#route_cast_speed")
    again |> element("#add-goal-poison") |> render_click()
    generate(again)
    assert has_element?(again, "#route-sources", "elemental damage")
    assert has_element?(again, "#active-weights", "Elemental damage 10")
    assert has_element?(again, "#route-controls .build-changes dl div:first-child dt", "Elemental damage")
    refute has_element?(again, "#goal-picker")
    refute Map.has_key?(projection(again), "weights")
  end

  @tag :no_targets
  test "stale settings cannot restore removed rows or add unknown or unavailable goals", %{view: view} do
    view |> form("#explore-snapshot", at: "0") |> render_change()
    view |> settings_form(%{cold_damage: "8", life_percent: "5", level: "65"}) |> render_change()
    view |> element("#remove-goal-cold_damage") |> render_click()
    component = with_target(view, ".route-finder")

    for key <- ["hit_unique", "made_up", ""] do
      render_click(component, "add-goal", %{"key" => key})
    end

    render_change(component, "settings", %{
      "route" => %{
        "cold_damage" => "9",
        "hit_unique" => "5",
        "made_up" => "8",
        "level" => "65",
        "campaign" => "24"
      }
    })

    refute has_element?(view, "#weight-cold_damage")
    refute has_element?(view, "#weight-hit_unique")
    refute has_element?(view, "#weight-made_up")
    assert has_element?(view, "#route_life_percent option[value='5'][selected]")
    view |> settings_form(%{life_percent: "0"}) |> render_change()
    assert has_element?(view, "#generate-routes[disabled]")
    refute has_element?(view, ".priorities")
    assert has_element?(view, "#add-goal-life_percent")
  end

  @tag :no_targets
  test "editing the level updates restriction warnings and a blocked result explains why", %{scope: scope, conn: conn} do
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:level, 3})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> settings_form(%{shock: "10"}) |> render_change()
    refute has_element?(view, "#tree-weights .warning", "Plaguefinger")
    view |> settings_form(%{level: "45"}) |> render_change()
    assert has_element?(view, "#tree-weights .warning", "Plaguefinger")
    generate(view)
    assert has_element?(view, "#route-error", "Plaguefinger")
    view |> settings_form(%{level: "3"}) |> render_change()
    refute has_element?(view, "#tree-weights .warning", "Plaguefinger")
    generate(view)
    assert has_element?(view, "#preview-complete", "shock magnitude")
  end

  @tag :no_targets
  test "target level and weight edits recheck gear without rereading skill scaling", %{scope: scope, conn: conn} do
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:level, 3})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    query = [:yap, :repo, :query]
    ref = :telemetry_test.attach_event_handlers(self(), [query])
    on_exit(fn -> :telemetry.detach(ref) end)

    view |> settings_form(%{shock: "10", level: "45"}) |> render_change()
    assert has_element?(view, "#tree-weights .warning", "Plaguefinger")
    view |> settings_form(%{shock: "3", cold_damage: "9"}) |> render_change()
    view |> settings_form(%{level: "2"}) |> render_change()
    refute has_element?(view, "#tree-weights .warning", "Plaguefinger")
    refute_received {^query, ^ref, _, %{source: "gem_scaling"}}
  end

  @tag :no_targets
  test "saving a low-level preview warns about goals restricted at the saved level", %{scope: scope, conn: conn} do
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:level, 45})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> settings_form(%{shock: "10", level: "3"}) |> render_change()
    generate(view)
    assert has_element?(view, "#preview-complete", "shock magnitude")
    refute has_element?(view, "#route-controls > .warning", "Plaguefinger")

    for action <- ["#route-copy", "#route-replace", "#route-milestone"] do
      view |> element(action) |> render_click()

      assert has_element?(
               view,
               "#confirm-route .warning",
               "Set I after saving · With Plaguefinger, you cannot inflict elemental ailments."
             )

      view |> element("#cancel-route") |> render_click()
    end
  end

  @tag :no_targets
  test "a goal that depends on an unverified conversion is qualified before saving", %{scope: scope, conn: conn} do
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:162"), "ring1", :current, "1"})

    goal = %Yap.Calculations.Objective{
      kind: :tree,
      ascendancy: "Shadow1",
      level: 85,
      campaign: 14,
      pins: %{"18684" => true},
      weights: %{bleed: 10, bleed_duration: 5}
    }

    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    generate(view)
    assert has_element?(view, "#preview-complete", "bleeding magnitude")
    assert has_element?(view, "#route-controls > .warning", "Set I · Bleeding damage depends on unverified equipment.")
    view |> element("#route-copy") |> render_click()
    assert has_element?(view, "#confirm-route .warning", "Set I after saving · Bleeding damage depends")
    assert has_element?(view, "#confirm-route .warning", "Set II after saving · Bleeding damage depends")
  end

  @tag :no_targets
  test "the selected set shows its own restriction before saving a shared tree", %{scope: scope, conn: conn} do
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:336"), "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> settings_form(%{elemental_damage: "10", level: "45"}) |> render_change()
    generate(view)
    assert has_element?(view, "#preview-complete", "elemental damage")
    assert has_element?(view, "#route-controls > .warning", "Set I · Splinter")
    view |> element("#explore-set-2") |> render_click()
    refute has_element?(view, "#route-controls > .warning", "Set I · Splinter")
    view |> element("#route-copy") |> render_click()
    assert has_element?(view, "#confirm-route .warning", "Set I after saving · Splinter")
    refute has_element?(view, "#confirm-route .warning", "Set II after saving · Splinter")
  end

  @tag :no_targets
  test "complete tree comes first on a new build, and a chosen mode survives reopening", ctx do
    %{view: view, scope: scope, ws: ws, conn: conn} = ctx
    assert has_element?(view, ".strategy > #plan-tree:first-child[aria-pressed=true]")
    assert has_element?(view, "#plan-tree + #plan-route[aria-pressed=false]")
    assert has_element?(view, "#generate-routes", "Build tree")
    assert has_element?(view, "[aria-label='Primary travel nodes'] #travel-dex[aria-pressed=true]")
    view |> element("#plan-route") |> render_click()
    {:ok, again, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    assert has_element?(again, "#plan-route[aria-pressed=true]")
    assert has_element?(again, "#generate-routes", "Find routes")
  end

  @tag :no_targets
  test "a purchased Lethal Venom is never an implicit target and cleared pins stay cleared after applying", ctx do
    %{scope: scope, ws: ws, conn: conn, view: view} = ctx
    assert ws.plan["allocated"]["22050"]
    assert projection(view)["required"] == []
    refute has_element?(view, "#route-required")
    assert has_element?(view, "#generate-routes[disabled]")
    choose_targets(view, :lethal)
    assert has_element?(view, "#route-required #required-22050", "Lethal Venom")
    view |> element("#plan-tree") |> render_click()
    view |> element("#clear-route") |> render_click()
    assert projection(view)["required"] == []
    view |> settings_form(%{poison: "7", life_percent: "3", level: "65"}) |> render_change()
    view |> element("#travel-int") |> render_click()
    generate(view)
    assert projection(view)["plan"]["allocated"]["22050"]
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#clear-weights-on-replace:not([checked])")
    view |> form("#confirm-route-form") |> render_submit()
    assert has_element?(view, "#route-saved")
    assert projection(view)["required"] == []
    assert has_element?(view, "#route_poison option[value='7'][selected]")
    assert has_element?(view, "#plan-tree[aria-pressed=true]")

    account = log_in_user(conn, scope.user)
    {:ok, reloaded, _} = live(account, ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    assert projection(reloaded)["required"] == []
    assert has_element?(reloaded, "#route_poison option[value='7'][selected]")
    assert has_element?(reloaded, "#route_life_percent option[value='3'][selected]")
    assert has_element?(reloaded, "#route_level option[value='65'][selected]")
    assert has_element?(reloaded, "#travel-int[aria-pressed=true]")
    reloaded |> element("#reset-weights") |> render_click()
    refute has_element?(reloaded, "#route_poison")
    assert has_element?(reloaded, "#add-goal-poison")
    refute has_element?(reloaded, "#route_life_percent")
    assert has_element?(reloaded, "#add-goal-life_percent")
    assert has_element?(reloaded, "#route_level option[value='65'][selected]")
    assert has_element?(reloaded, "#generate-routes[disabled]")
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 2
    view |> element("#travel-str") |> render_click()
    assert has_element?(view, "#explore-stale")
  end

  test "named goals preserve separate pin lists, exclusions, weights, travel and allowances across reloads", ctx do
    %{scope: scope, ws: ws, conn: conn, view: view} = ctx
    poison_weights(view)
    save_set(view, "Bosses")
    assert has_element?(view, "#goal-notice", "Saved “Bosses”")
    choose_targets(view, :stacking)
    view |> element("#plan-tree") |> render_click()
    view |> element("#travel-int") |> render_click()

    view
    |> settings_form(%{poison: "6", level: "65", campaign: "6", ascendancy_points: "4"})
    |> render_change()

    save_set(view, "Mapping")
    assert has_element?(view, "#manage-goals", "Goal sets · 2")
    view |> element("#clear-route") |> render_click()
    view |> element("#reset-weights") |> render_click()
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    save_set(view, "bosses")
    assert has_element?(view, "#goal-sets [role=alert]", "name is taken")
    review_set(view, "Load", "Bosses")
    assert has_element?(view, "#goal-sets", "Lethal Venom")
    assert has_element?(view, "#goal-sets", "Poison magnitude 8")
    render_click(with_target(view, ".route-finder"), "confirm-set", %{"nonce" => "fake"})
    assert has_element?(view, "#apply-goal-set")
    apply_set(view)
    assert has_element?(view, "#goal-notice", "Loaded “Bosses”")
    assert has_element?(view, "#required-22050")
    assert has_element?(view, "#travel-dex[aria-pressed=true]")
    assert has_element?(view, "#plan-route[aria-pressed=true]")
    assert has_element?(view, "#route_level option[value='100'][selected]")
    assert has_element?(view, "#route_poison option[value='8'][selected]")
    view |> element("#manage-goals") |> render_click()
    review_set(view, "Load", "Mapping")
    assert has_element?(view, "#goal-sets", "Excluded · Lethal Venom")
    apply_set(view)
    assert has_element?(view, "#excluded-22050")
    assert has_element?(view, "#required-63759")
    assert has_element?(view, "#travel-int[aria-pressed=true]")
    assert has_element?(view, "#plan-tree[aria-pressed=true]")
    assert has_element?(view, "#route_level option[value='65'][selected]")
    assert has_element?(view, "#route_campaign option[value='6'][selected]")
    assert has_element?(view, "#route_ascendancy_points option[value='4'][selected]")
    assert has_element?(view, "#route_poison option[value='6'][selected]")
    generate(view)
    refute projection(view)["plan"]["allocated"]["22050"]
    view |> element("#edit-route") |> render_click()
    view |> settings_form(%{poison: "10"}) |> render_change()
    view |> element("#manage-goals") |> render_click()
    review_set(view, "Replace", "Mapping")
    assert has_element?(view, "#goal-sets", "Poison magnitude 6")
    assert has_element?(view, "#goal-sets", "Poison magnitude 10")
    apply_set(view)
    view |> element("#manage-goals") |> render_click()
    review_set(view, "Delete", "Bosses")
    apply_set(view)
    assert has_element?(view, "#manage-goals", "Goal sets · 1")
    assert has_element?(view, "#excluded-22050")
    assert {:ok, saved} = Explore.open(scope, ws.plan["id"])

    assert [{_, %{"name" => "Mapping", "settings" => %{"weights" => %{"poison" => 10}}}}] =
             Explore.Goals.list(saved.goals)

    assert saved.plan == ws.plan
    assert {:ok, link} = Builds.share(scope, ws.plan["id"], 1)
    assert Map.delete(Builds.shared(nil, link), "id") == Map.delete(ws.plan, "id")
  end

  test "a replacement can reset just the weights, and Undo respects later changes", %{view: view} do
    for edit_weight <- [false, true] do
      poison_weights(view)
      generate(view)
      view |> element("#route-replace") |> render_click()
      view |> form("#confirm-route-form", clear_weights: true) |> render_submit()
      refute has_element?(view, "#route_poison")
      assert has_element?(view, "#add-goal-poison")
      assert has_element?(view, "#required-22050")
      view |> settings_form(%{level: "85"}) |> render_change()
      if edit_weight, do: view |> settings_form(%{poison: "3"}) |> render_change()
      view |> element("#undo-route") |> render_click()
      value = if edit_weight, do: "3", else: "8"
      assert has_element?(view, "#route_poison option[value='#{value}'][selected]")
      assert has_element?(view, "#route_level option[value='85'][selected]")
    end
  end

  test "undoing a tree replacement keeps a newly loaded goal set with weights off", ctx do
    %{view: view, scope: scope, ws: ws} = ctx
    save_set(view, "By cost")
    view |> element("#plan-tree") |> render_click()
    view |> settings_form(%{level: "50", poison: "8"}) |> render_change()
    generate(view)
    view |> element("#route-replace") |> render_click()
    view |> form("#confirm-route-form", clear_weights: true) |> render_submit()
    refute has_element?(view, "#route_poison")
    assert has_element?(view, "#add-goal-poison")

    view |> element("#manage-goals") |> render_click()
    review_set(view, "Load", "By cost")
    apply_set(view)
    assert has_element?(view, "#goal-weights", "Optional")
    view |> element("#undo-route") |> render_click()
    assert has_element?(view, "#plan-route[aria-pressed=true]")
    assert has_element?(view, "#route_level option[value='100'][selected]")
    refute has_element?(view, "#route_poison")
    assert has_element?(view, "#add-goal-poison")
    assert {:ok, reopened} = Explore.open(scope, ws.plan["id"])
    assert reopened.plan["allocated"] == ws.plan["allocated"]
    assert reopened.goals.data["weights"] == %{}
  end

  test "saving from an incompatible milestone never reactivates hidden pins on the rebuilt branch", ctx do
    %{scope: scope, conn: conn} = ctx
    account = log_in_user(conn, scope.user)
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    step = %{"allocated" => %{"36668" => true}, "title" => "Infiltrator", "ascendancy" => "Shadow2"}
    unlocked = %{step | "allocated" => %{}}

    for action <- [:copy, :replace, :milestone] do
      plan = %{shadow([]) | "ascendancy" => "Shadow2"}
      ws = workspace(scope, Map.put(plan, "milestones", [step, unlocked]))
      goal = %{poison_goal(tree, ws.plan, :lethal) | kind: :tree, level: 20, campaign: 0, weights: %{poison: 8}}
      {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
      {:ok, ws} = Explore.change_goals(scope, ws, :current, {:save, "Assassin", goal})
      path = ~p"/builds/#{ws.plan["id"]}/explore?view=routes&milestone=0"
      {:ok, view, _} = live(account, path)
      assert has_element?(view, "#target-conflict")
      view |> form("#route-origin", fresh: true) |> render_change()
      view |> settings_form(%{ascendancy_points: "0"}) |> render_change()
      generate(view)
      assert projection(view)["required"] == []
      assert projection(view)["plan"]["ascendancy"] == "Shadow2"
      {:ok, previous} = Explore.open(scope, ws.plan["id"])
      view |> element("#route-#{action}") |> render_click()
      result = view |> form("#confirm-route-form") |> render_submit()

      url =
        case action do
          :copy ->
            assert {:error, {:redirect, %{to: "/builds/" <> id}}} = result
            assert {:ok, original} = Explore.open(scope, ws.plan["id"])
            assert original.goals.data["pins"] == goal.pins
            ~p"/builds/#{id}/explore?view=routes"

          :replace ->
            assert has_element?(view, "#route-saved")
            ~p"/builds/#{ws.plan["id"]}/explore?view=routes"

          :milestone ->
            assert has_element?(view, "#route-saved")
            assert projection(view)["required"] |> Enum.sort() == Enum.sort(Map.keys(goal.pins))
            ~p"/builds/#{ws.plan["id"]}/explore?view=routes&milestone=2"
        end

      {:ok, again, _} = live(account, url)
      assert projection(again)["required"] == []
      assert projection(again)["plan"]["ascendancy"] == "Shadow2"
      assert has_element?(again, "#manage-goals", "Goal sets · 1")
      generate(again)
      assert has_element?(again, "#route-copy")

      again |> form("#explore-snapshot", at: "1") |> render_change()
      assert has_element?(again, "#required-22050")

      if action != :copy do
        view |> element("#undo-route") |> render_click()
        assert projection(view)["plan"]["ascendancy"] == "Shadow1"
        assert has_element?(view, "#required-22050")
        {:ok, restored} = Explore.open(scope, ws.plan["id"])
        assert restored.goals.data == previous.goals.data
      end
    end
  end

  test "a locked milestone cannot erase hidden weights or targets from another Ascendancy", ctx do
    %{conn: conn, scope: scope} = ctx
    step = %{"allocated" => %{"36668" => true}, "title" => "Infiltrator", "ascendancy" => "Shadow2"}
    ws = workspace(scope, Map.put(shadow(), "milestones", [step]))
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    choose_targets(view, :lethal)
    view |> settings_form(%{poison: "5", hit_unique: "8"}) |> render_change()
    save_set(view, "Assassin")
    view |> form("#explore-snapshot", at: "0") |> render_change()
    assert has_element?(view, "#target-conflict")
    view |> element("#manage-goals") |> render_click()
    review_set(view, "Load", "Assassin")
    assert has_element?(view, "#goal-sets", "different Ascendancy")
    refute has_element?(view, "#apply-goal-set")
    render_click(with_target(view, ".route-finder"), "close-sets", %{})
    refute has_element?(view, "#route_hit_unique")
    refute has_element?(view, "#add-goal-hit_unique")
    refute has_element?(view, "#required-22050")
    view |> settings_form(%{level: "44", poison: "4"}) |> render_change()
    view |> element("#travel-int") |> render_click()
    view |> form("#explore-snapshot", at: "current") |> render_change()
    assert has_element?(view, "#required-22050")
    assert has_element?(view, "#route_hit_unique option[value='8'][selected]")
    assert has_element?(view, "#route_level option[value='44'][selected]")
    assert has_element?(view, "#route_poison option[value='4'][selected]")
    view |> form("#explore-snapshot", at: "0") |> render_change()
    view |> element("#reset-weights") |> render_click()
    view |> form("#explore-snapshot", at: "current") |> render_change()
    assert has_element?(view, "#required-22050")
    refute has_element?(view, "#route_hit_unique")
    assert has_element?(view, "#add-goal-hit_unique")
  end

  test "weight controls, nearby inspection and a new pin preserve the scenario across tabs", %{view: view} do
    assert has_element?(view, "#route-allowance", "123 base points")
    poison_weights(view)
    assert has_element?(view, "#route_poison option[value='8'][selected]")

    view
    |> settings_form(%{level: "40", campaign: "4", poison: "10", evasion_percent: "0"})
    |> render_change()

    assert has_element?(view, "#route-allowance", "43 base points")
    view |> element("#show-equipment") |> render_click()
    view |> element("#show-routes") |> render_click()
    assert has_element?(view, "#route_level option[value='40'][selected]")
    assert has_element?(view, "#route_campaign option[value='4'][selected]")
    assert has_element?(view, "#route_poison option[value='10'][selected]")
    assert has_element?(view, "#route_life_percent option[value='4'][selected]")
    generate(view)
    assert has_element?(view, "#active-weights", "Poison magnitude 10")
    assert has_element?(view, "#preview-weighted", "poison magnitude")
    assert has_element?(view, "#route-sources", "Crippling Toxins")
    assert has_element?(view, "#route-controls .summary", "/ 43 shared")
    refute Map.has_key?(projection(view), "weights")
    refute Map.has_key?(projection(view), "insights")
    view |> element("#preview-fresh") |> render_click()
    assert has_element?(view, "#nearby-35031", "Chakra of Life")
    refute projection(view)["plan"]["allocated"]["35031"]
    view |> element("#nearby-35031") |> render_click()
    assert projection(view)["focus"] == "35031"
    view |> element("#require-node") |> render_click()
    assert has_element?(view, "#required-35031")
    refute has_element?(view, "#route-copy")
    generate(view)
    assert projection(view)["plan"]["allocated"]["35031"]
    view |> element("#edit-route") |> render_click()
    view |> element("#reset-weights") |> render_click()
    refute has_element?(view, "#route_poison")
    assert has_element?(view, "#add-goal-poison")
    assert has_element?(view, "#route-allowance", "43 base points")
  end

  test "Connect pins suggests an Assassin bonus without spending a point until it is required", %{view: view} do
    view |> settings_form(%{hit_unique: "8"}) |> render_change()
    generate(view)
    refute projection(view)["plan"]["allocated"]["43404"]
    assert has_element?(view, "#ascendancy-43404", "Damage against Unique Targets")
    refute has_element?(view, "#ascendancy-49159")
    view |> element("#ascendancy-43404") |> render_click()
    view |> element("#require-node") |> render_click()
    generate(view)
    assert projection(view)["plan"]["allocated"]["43404"]
    assert has_element?(view, "#route-sources", "Damage against Unique Targets")
  end

  @tag :no_targets
  test "the Viper Strike tree explains the selected Assassin branch with no pins", %{view: view} do
    view |> element("#plan-tree") |> render_click()
    poison_weights(view)
    view |> settings_form(%{level: "50", campaign: "6", ascendancy_points: "3"}) |> render_change()
    generate(view)
    assert has_element?(view, "#route-controls .summary", "3 / 3 Ascendancy")
    assert has_element?(view, "#route-branches", "poison magnitude")
    assert projection(view)["plan"]["allocated"]["42596"]
    view |> element("#route-branches [phx-value-key='42596']") |> render_click()
    assert projection(view)["focus"] == "42596"
    refute has_element?(view, "#required-42596")
  end

  @tag :no_skills
  test "complete a tree without pins, then exchange an optional Ascendancy point", %{view: view} do
    view |> element("#clear-route") |> render_click()
    view |> element("#plan-tree") |> render_click()
    assert has_element?(view, "#plan-tree[aria-pressed=true]")
    assert has_element?(view, "#tree-weights", "Choose at least one bonus")
    assert has_element?(view, "#generate-routes[disabled]", "Build tree")
    view |> settings_form(%{refunds: "4"}) |> render_change()
    assert has_element?(view, "#generate-routes[disabled]")
    poison_weights(view)
    view |> settings_form(%{level: "50", campaign: "6", ascendancy_points: "3"}) |> render_change()
    view |> element("#show-equipment") |> render_click()
    view |> element("#show-routes") |> render_click()
    assert has_element?(view, "#plan-tree[aria-pressed=true]")
    assert has_element?(view, "#route_ascendancy_points option[selected][value='3']")
    generate(view)
    assert has_element?(view, "#route-title", "Best trees found")
    assert has_element?(view, "#preview-complete[aria-pressed=true]", "Best match")
    assert has_element?(view, "#route-controls .summary", "/ 55 shared")
    assert has_element?(view, "#route-controls .summary", "3 / 3 Ascendancy")
    refute has_element?(view, "#tree-balance", "point left in Ascendancy")
    assert has_element?(view, "#ascendancy-options", "Critical Hits against Unique Targets")
    assert has_element?(view, "#ascendancy-49159 .price", "swap 1")
    assert projection(view)["plan"]["allocated"]["43404"]
    refute projection(view)["plan"]["allocated"]["49159"]
    view |> element("#ascendancy-49159") |> render_click()
    assert projection(view)["focus"] == "49159"
    view |> element("#require-node") |> render_click()
    assert has_element?(view, "#required-49159")
    generate(view)
    assert projection(view)["plan"]["allocated"]["49159"]
    refute projection(view)["plan"]["allocated"]["43404"]
    refute has_element?(view, "#ascendancy-options")
    assert has_element?(view, "#route-controls .summary", "3 / 3 Ascendancy")
    view |> element("#edit-route") |> render_click()
    view |> element("#plan-route") |> render_click()
    assert has_element?(view, "#generate-routes", "Find routes")
    refute has_element?(view, "#route_ascendancy_points")
    assert has_element?(view, "#route_poison option[value='8'][selected]")
    assert has_element?(view, "#required-49159")
  end

  @tag :no_targets
  test "goals made on an unascended Shadow follow Assassin through preview, replacement and reload", ctx do
    %{scope: scope, conn: conn} = ctx
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    ws = workspace(scope, Builds.Plan.new(tree, "Shadow", false))
    path = ~p"/builds/#{ws.plan["id"]}/explore?view=routes"
    account = log_in_user(conn, scope.user)
    {:ok, view, _} = live(account, path)
    view |> element("#plan-tree") |> render_click()
    view |> settings_form(%{poison: "8", critical_unique: "5", level: "55"}) |> render_change()
    save_set(view, "Early")
    assert {:ok, 2} = Builds.save(scope, %{ws.plan | "ascendancy" => "Shadow1"})
    {:ok, view, _} = live(account, path)
    assert projection(view)["plan"]["ascendancy"] == "Shadow1"
    assert has_element?(view, "#route_ascendancy_points option[selected][value='8']")
    generate(view)
    assert has_element?(view, "#route-controls .summary", "8 / 8 Ascendancy")
    assert projection(view)["plan"]["allocated"]["42596"]
    assert projection(view)["plan"]["allocated"]["49159"]
    view |> element("#route-replace") |> render_click()
    view |> form("#confirm-route-form") |> render_submit()
    assert has_element?(view, "#route-saved")
    saved = Builds.load(scope, ws.plan["id"])
    assert saved["ascendancy"] == "Shadow1"
    assert saved["allocated"]["42596"] and saved["allocated"]["49159"]
    {:ok, view, _} = live(account, path)
    view |> element("#manage-goals") |> render_click()
    review_set(view, "Load", "Early")
    assert has_element?(view, "#goal-sets", "Assassin")
    apply_set(view)
    assert projection(view)["plan"]["ascendancy"] == "Shadow1"
    assert projection(view)["required"] == []
  end

  @tag :no_targets
  test "an explicit branch and its weights survive editing the applied tree's level before Undo", ctx do
    %{scope: scope, conn: conn} = ctx
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    ws = workspace(scope, Builds.Plan.new(tree, "Shadow", false))
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> form("#route-branch", branch: "Shadow1") |> render_change()
    view |> element("#plan-tree") |> render_click()
    view |> settings_form(%{hit_unique: "8", level: "55"}) |> render_change()
    generate(view)
    assert projection(view)["plan"]["allocated"]["43404"]
    view |> element("#route-replace") |> render_click()
    view |> form("#confirm-route-form") |> render_submit()
    view |> settings_form(%{level: "52"}) |> render_change()
    view |> element("#undo-route") |> render_click()
    refute Builds.load(scope, ws.plan["id"])["ascendancy"]
    assert projection(view)["plan"]["ascendancy"] == "Shadow1"
    assert has_element?(view, "#route_level option[value='52'][selected]")
    assert has_element?(view, "#route_hit_unique option[value='8'][selected]")
    refute has_element?(view, "#generate-routes[disabled]")
  end

  @tag :no_targets
  test "an empty Shadow can spend the first point without inheriting pins", %{view: view} do
    view |> form("#explore-snapshot", at: "0") |> render_change()
    view |> settings_form(%{attack_damage: "10", level: "2", campaign: "0"}) |> render_change()
    view |> element("#travel-int") |> render_click()
    view |> element("#show-equipment") |> render_click()
    view |> element("#show-routes") |> render_click()
    view |> element("#plan-tree") |> render_click()
    refute has_element?(view, "#required-22050")
    refute has_element?(view, "#route_ascendancy_points")
    refute has_element?(view, "#route_hit_unique")
    refute has_element?(view, "#add-goal-hit_unique")
    assert has_element?(view, "#route-allowance", "1 base point · Gear checked at level 2")
    assert has_element?(view, "#travel-int[aria-pressed=true]")
    generate(view)
    assert has_element?(view, "#preview-complete", "attack damage")
    assert projection(view)["plan"]["allocated"] == %{"10364" => true}
    refute projection(view)["plan"]["ascendancy"]
  end

  @tag :no_targets
  test "a matching notable needs inspection and a pin before it changes the playstyle", %{view: view} do
    view |> form("#explore-snapshot", at: "0") |> render_change()
    view |> element("#plan-tree") |> render_click()
    view |> form("#route-branch", branch: "Shadow1") |> render_change()
    view |> settings_form(%{poison: "7", faster: "8", ascendancy_points: "2"}) |> render_change()
    generate(view)
    assert has_element?(view, "#ascendancy-purchases", "Poison Damage")
    refute has_element?(view, "#ascendancy-purchases", "Lethal Venom")
    assert has_element?(view, "#decision-22050", "+30% faster poison")
    assert has_element?(view, "#decision-22050", "1 pt · swap 1")
    refute projection(view)["plan"]["allocated"]["22050"]
    view |> element("#decision-22050") |> render_click()
    assert has_element?(view, "#route-socket", "Cannot inflict")
    view |> element("#require-node") |> render_click()
    generate(view)
    assert has_element?(view, "#ascendancy-purchases", "Lethal Venom")
    refute has_element?(view, "#ascendancy-decisions")
    assert projection(view)["plan"]["allocated"]["22050"]
  end

  test "Routes finds a granted action only on its branch and inspecting it leaves the plan alone", ctx do
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    ws = workspace(ctx.scope, Builds.Plan.new(tree, "Monk", false))
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> form("#route-branch", branch: "Monk3") |> render_change()
    before = projection(view)
    view |> form("#find-passives", query: "on a living target") |> render_change()
    assert has_element?(view, "#passive-results button", "Herald of the Dreamer")
    assert has_element?(view, "#passive-results button[data-game-tip*='on a living target']", "Herald of the Dreamer")
    view |> form("#find-passives", query: "Dreamer’s Wrath") |> render_change()
    view |> element("#passive-results button", "Herald of the Dreamer") |> render_click()
    assert has_element?(view, "#route-socket .related strong", "Dreamer's Wrath")
    assert has_element?(view, "#route-socket .related strong[data-game-tip*='on a living target']", "Dreamer's Wrath")
    assert has_element?(view, "#route-socket [data-game-tip*='on a living target']", "Grants Skill")
    assert has_element?(view, "#route-socket .related p", "Consume Decay")
    assert projection(view)["plan"] == before["plan"]
    assert projection(view)["required"] == []

    view |> form("#route-branch", branch: "Monk1") |> render_change()
    view |> form("#find-passives", query: "Dreamer's Wrath") |> render_change()
    refute has_element?(view, "#passive-results button", "Herald of the Dreamer")
  end

  test "a player can replace the proposed Formative Years skill without losing the attack bonus", ctx do
    %{scope: scope, conn: conn} = ctx
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    ws = workspace(scope, Builds.Plan.new(tree, "Duelist", false))
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> form("#route-branch", branch: "Duelist1") |> render_change()
    view |> element("#plan-tree") |> render_click()

    view
    |> settings_form(%{attack_damage: "8", level: "20", ascendancy_points: "3"})
    |> render_change()

    generate(view)
    assert projection(view)["plan"]["allocated"]["30726"] == "52303"
    assert has_element?(view, "#route-branches", "Formative Years")
    view |> element("#route-branches [phx-value-key='30726']") |> render_click()
    assert projection(view)["required"] == []
    refute has_element?(view, "#require-node")
    assert has_element?(view, "#route-socket .option", "Blood of the Arena")
    view |> element("#route-socket .option", "Blood of the Arena") |> render_click()
    assert projection(view)["required"] == ["30726"]
    generate(view)
    assert projection(view)["plan"]["allocated"]["30726"] == "49529"
    assert projection(view)["plan"]["allocated"]["27144"]
    assert has_element?(view, "#ascendancy-purchases", "Blood of the Arena")
  end

  test "clearing pins leaves exclusions in force", %{view: view} do
    choose_targets(view, :stacking)
    view |> element("#clear-route") |> render_click()
    refute has_element?(view, "#clear-route")
    assert has_element?(view, "#excluded-22050")
    view |> element("#plan-tree") |> render_click()
    assert has_element?(view, "#excluded-22050")
    assert has_element?(view, "#add-goal-hit_unique")
  end

  @tag :no_targets
  test "a generated milestone tree can be copied without modifying the original", ctx do
    %{view: view, scope: scope, ws: ws} = ctx
    original = Builds.load(scope, ws.plan["id"])
    view |> form("#explore-snapshot", at: "0") |> render_change()
    view |> element("#plan-tree") |> render_click()
    refute has_element?(view, "#required-22050")
    choose_targets(view, :lethal)
    view |> settings_form(%{poison: "10", critical_unique: "6", level: "85"}) |> render_change()
    generate(view)
    selected = projection(view)["plan"]["allocated"]
    assert selected["49159"]
    assert selected["22050"]
    assert has_element?(view, "#route-controls .summary", "108 / 108 shared")
    assert has_element?(view, "#route-controls .summary", "8 / 8 Ascendancy")
    refute has_element?(view, "#tree-balance", "points left")
    assert has_element?(view, "#route-sources", "Critical Hits against Unique Targets")
    view |> element("#route-copy") |> render_click()
    assert has_element?(view, "#confirm-route", "Act 2")
    result = view |> form("#confirm-route-form", name: "Full Assassin") |> render_submit()
    assert {:error, {:redirect, %{to: "/builds/" <> id}}} = result
    copy = Builds.load(scope, id)
    assert copy["allocated"] == selected
    assert copy["milestones"] == original["milestones"]
    assert copy["notes"] == original["notes"]
    refute copy["skills"]
    assert Map.take(copy, ~w(weights level campaign kind ascendancy_points)) == %{}
    assert Builds.load(scope, ws.plan["id"])["allocated"] == ws.plan["allocated"]
  end

  test "work back from a finished tree on a new path and insert before a larger milestone", ctx do
    %{scope: scope, ws: ws, view: view} = ctx
    view |> element("#plan-tree") |> render_click()
    poison_weights(view)
    generate(view)
    view |> element("#route-replace") |> render_click()
    view |> form("#confirm-route-form") |> render_submit()
    finished = Builds.load(scope, ws.plan["id"])
    assert has_element?(view, "#required-22050")
    generate(view)
    view |> element("#route-milestone") |> render_click()
    assert has_element?(view, "#milestone-position option[value='1'][selected]")
    view |> form("#confirm-route-form", name: "Endgame") |> render_submit()
    assert has_element?(view, "#route-saved", "Saved milestone 2 · Endgame")

    view |> element("#clear-route") |> render_click()
    view |> form("#route-origin", fresh: true) |> render_change()

    view
    |> settings_form(%{attack_damage: "10", level: "4", campaign: "0", ascendancy_points: "0"})
    |> render_change()

    generate(view)
    early = projection(view)["plan"]["allocated"]
    assert map_size(early) == 3
    view |> element("#route-milestone") |> render_click()
    assert has_element?(view, "#milestone-title[value='3 points']")
    assert has_element?(view, "#milestone-position option[value='1'][selected]", "Before 2 · Endgame")
    view |> form("#confirm-route-form", name: "First steps", position: "0") |> render_submit()
    assert has_element?(view, "#route-saved", "Saved milestone 1 · First steps")
    saved = Builds.load(scope, ws.plan["id"])
    assert saved["allocated"] == finished["allocated"]
    assert [first, second, last] = saved["milestones"]
    assert first["title"] == "First steps"
    assert first["allocated"] == early
    assert first["skills"] == finished["skills"]
    assert second == hd(finished["milestones"])
    assert last["title"] == "Endgame"
    assert projection(view)["required"] == []
    view |> element("#undo-route") |> render_click()
    assert Builds.load(scope, ws.plan["id"])["milestones"] == [second, last]
  end

  test "a first milestone needs no position and duplicate titles identify their source", ctx do
    %{scope: scope, conn: conn} = ctx
    ws = workspace(scope)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> element("#plan-route") |> render_click()
    choose_targets(view, :lethal)

    for i <- 1..2 do
      generate(view)
      view |> element("#route-milestone") |> render_click()
      assert has_element?(view, "#milestone-position") == (i == 2)
      view |> form("#confirm-route-form", name: "Act 2") |> render_submit()
      assert has_element?(view, "#route-saved", "#{i} · Act 2")
    end

    view |> form("#explore-snapshot", at: "1") |> render_change()
    generate(view)

    for action <- ["#route-milestone", "#route-copy", "#route-replace"] do
      view |> element(action) |> render_click()
      assert has_element?(view, "#confirm-route", "2 · Act 2")
      view |> element("#confirm-route-form button", "Cancel") |> render_click()
    end
  end

  test "a saved target on a weapon-only branch needs explicit permission to rebuild for this preview", ctx do
    %{scope: scope, conn: conn} = ctx
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    plan = Builds.Plan.new(tree, "Duelist", false) |> Map.put("sets", %{"1" => %{"59915" => true}})
    ws = workspace(scope, plan)
    path = ~p"/builds/#{ws.plan["id"]}/explore?view=routes"
    account = log_in_user(conn, scope.user)
    {:ok, view, _} = live(account, path)
    view |> element("#plan-tree") |> render_click()
    view |> form("#route-origin", fresh: true) |> render_change()
    view |> settings_form(%{level: "20", campaign: "0", attack_damage: "8"}) |> render_change()
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "59915"})
    view |> element("#require-node") |> render_click()
    save_set(view, "Rebuild")
    {:ok, view, _} = live(account, path)
    refute has_element?(view, "#starting-point[checked]")
    assert has_element?(view, "#weapon-target-conflict")
    assert has_element?(view, "#generate-routes[disabled]")
    view |> element("#manage-goals") |> render_click()
    review_set(view, "Load", "Rebuild")
    assert has_element?(view, "#goal-sets .warning", "weapon set")
    assert has_element?(view, "#apply-goal-set", "Load and rebuild from class start")
    apply_set(view)
    view |> element("#toggle-item-rules") |> render_click()
    view |> element("#item-mode-ssf") |> render_click()
    assert has_element?(view, "#starting-point[checked]")
    refute has_element?(view, "#weapon-target-conflict")
    generate(view)
    assert projection(view)["plan"]["allocated"]["59915"]
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route", "removes all current weapon set passives")
    assert Builds.load(scope, ws.plan["id"]) == ws.plan
  end

  test "inspecting a refunded travel node follows the displayed weapon set", %{scope: scope, conn: conn} do
    sets = %{"1" => %{"3463" => "int"}, "2" => %{"3463" => "str"}}
    ws = workspace(scope, Map.put(shadow(), "sets", sets))
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> form("#route-origin", fresh: true) |> render_change()
    view |> settings_form(%{level: "2", campaign: "0", attack_damage: "8"}) |> render_change()
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "10364"})
    view |> element("#require-node") |> render_click()
    generate(view)

    assert "3463" in projection(view)["removed"]
    assert projection(view)["removed_choices"]["3463"] == "int"

    for {key, value} <- projection(view)["removed_choices"] do
      assert key in projection(view)["removed"]
      assert is_binary(value)
    end

    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "3463"})
    assert has_element?(view, "#route-socket", "Refunded in preview")
    assert has_element?(view, "#route-socket", "+5 to Intelligence")
    view |> element("#explore-set-2") |> render_click()
    assert projection(view)["selected"] == "3463"
    assert projection(view)["removed_choices"]["3463"] == "str"
    assert has_element?(view, "#route-socket", "Refunded in preview")
    assert has_element?(view, "#route-socket", "+5 to Strength")
    refute has_element?(view, "#route-socket", "+5 to Intelligence")
  end

  test "a shared purchase replacing a weapon set node remains inspectable on the fallback set", ctx do
    %{scope: scope, conn: conn} = ctx
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    sets = %{"1" => %{"8478" => true, "59915" => true}, "3" => %{"59915" => true, "32805" => true}}
    nodes = %{"34463" => true, "50042" => true}

    plan =
      Map.merge(Builds.Plan.new(tree, "Duelist", false), %{
        "allocated" => nodes,
        "sets" => sets,
        "ascendancy" => "Duelist1"
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:97"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes&set=3")
    view |> element("#plan-tree") |> render_click()
    view |> form("#route-origin", fresh: true) |> render_change()
    view |> settings_form(%{level: "20", campaign: "0", attack_damage: "8"}) |> render_change()
    generate(view)
    preview = projection(view)
    assert preview["set"] == "1"
    assert has_element?(view, "#route-controls", "map shows set I")
    view |> element("#combat-route-open") |> render_click()
    assert has_element?(view, "#combat-route-form")
    assert has_element?(view, "#combat-route .pair", "Set I")
    view |> with_target("#combat-route") |> render_click("dismiss", %{})
    # Keep the extra passive point and refund only the third-set grant
    # plus four weapon-set purchases. The new shared node costs one.
    assert preview["plan"]["allocated"]["34463"]
    refute preview["plan"]["allocated"]["50042"]
    assert has_element?(view, "#route-controls .summary", "20 / 20 shared")
    assert has_element?(view, "#preview-complete .cost", "−5")
    assert "59915" in preview["added"]
    refute "59915" in preview["removed"]
    assert "8478" in preview["removed"]
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "8478"})
    assert has_element?(view, "#route-socket", "Refunded in preview")
    assert has_element?(view, "#route-socket", "Weapon Mastery: Malice")
    refute has_element?(view, "#require-node")
    refute has_element?(view, "#avoid-node")
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "32805"})
    assert has_element?(view, "#route-socket", "Weapon Mastery: Ruin")
    refute has_element?(view, "#route-socket", "Refunded in preview")
    refute has_element?(view, "#require-node")
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "59915"})
    assert has_element?(view, "#route-socket", "Added in preview")
    refute has_element?(view, "#route-socket", "Refunded in preview")
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "22050"})
    refute has_element?(view, "#route-socket")
    refute projection(view)["selected"]
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "59915"})
    view |> element("#require-node") |> render_click()
    assert has_element?(view, "#required-59915")
    generate(view)
    assert projection(view)["plan"]["allocated"]["59915"]
  end

  test "replace only the current tree with a complete preview and undo it", ctx do
    %{view: view, scope: scope, ws: ws} = ctx
    original = Builds.load(scope, ws.plan["id"])
    choose_targets(view, :lethal)
    view |> element("#show-equipment") |> render_click()
    view |> element("#show-routes") |> render_click()
    view |> element("#plan-tree") |> render_click()
    assert has_element?(view, "#required-22050")
    poison_weights(view)
    view |> settings_form(%{level: "85", ascendancy_points: "1"}) |> render_change()
    generate(view)
    assert has_element?(view, "#route-error", "needs 2 Ascendancy points")
    view |> settings_form(%{ascendancy_points: "4"}) |> render_change()
    generate(view)
    assert has_element?(view, "#route-controls .summary", "108 / 108 shared")
    view |> element("#preview-economical") |> render_click()
    assert has_element?(view, "#preview-economical[aria-pressed=true]")
    selected = projection(view)["plan"]["allocated"]
    assert Map.take(selected, Map.keys(ws.plan["allocated"])) == ws.plan["allocated"]
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route", "Target level 85 · 24 campaign points")
    view |> form("#confirm-route-form") |> render_submit()
    saved = Builds.load(scope, ws.plan["id"])
    assert saved["allocated"] == selected
    assert Map.take(saved, ~w(milestones skills notes)) == Map.take(original, ~w(milestones skills notes))
    view |> element("#undo-route") |> render_click()
    assert Builds.load(scope, ws.plan["id"])["allocated"] == ws.plan["allocated"]
  end

  test "malformed settings cannot bypass the target level or inject a score", %{view: view} do
    view |> settings_form(%{level: "3", campaign: "0"}) |> render_change()
    generate(view)
    assert has_element?(view, "#route-error", "Only 2 are available")
    assert has_element?(view, "#route_level option[value='3'][selected]")
    render_change(with_target(view, ".route-finder"), "settings", %{"route" => %{"level" => "999"}})
    assert has_element?(view, "#route-error", "Check the target level")
    refute has_element?(view, "#route-copy")
    view |> settings_form(%{level: "85", campaign: "24", poison: "9"}) |> render_change()
    choose_targets(view, :stacking)
    assert has_element?(view, "#route_level option[value='85'][selected]")
    assert has_element?(view, "#route_poison option[value='9'][selected]")
    generate(view)
    assert has_element?(view, "#route-controls .summary", "/ 108 shared")
  end

  @tag :no_targets
  test "a milestone replacement shows one comparison per set at the character's saved level", ctx do
    %{scope: scope, ws: ws, view: view} = ctx
    view |> element("#show-equipment") |> render_click()
    view |> form("#character-level", level: "5") |> render_submit()
    view |> form("#explore-snapshot", at: "0") |> render_change()
    view |> element("#show-routes") |> render_click()
    view |> form("#route-objective", primary: "life") |> render_change()
    view |> settings_form(%{level: "50", campaign: "0"}) |> render_change()
    generate(view)
    assert has_element?(view, "#route-controls .goal-result strong", "630 →")
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-changes[open] summary", "Changes to the current build")

    dialog = view |> element("#confirm-route") |> render() |> LazyHTML.from_fragment()
    rows = dialog |> LazyHTML.query(".build-changes dl div:first-child dd") |> Enum.map(&LazyHTML.text/1)
    view |> form("#confirm-route-form") |> render_submit()
    assert {:ok, saved} = Explore.open(scope, ws.plan["id"])
    assert {:ok, report} = Explore.report(scope, saved, :current, "1")
    assert saved.level == 5
    expected = "90 → #{report.ratings.life}"
    assert dialog |> LazyHTML.query(".goal-result strong") |> LazyHTML.text() |> String.trim() == expected
    assert rows == [expected, expected]
  end

  test "each level appears once without empty headings or repeated checks in save dialogs", ctx do
    %{scope: scope, conn: conn} = ctx
    ws = workspace(scope, Map.drop(shadow([]), ~w(skills gem_revision)))
    assert {:ok, ws} = Explore.change(scope, ws, {:level, 40})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> settings_form(%{level: "58", poison: "8"}) |> render_change()
    generate(view)

    for action <- ["#route-copy", "#route-replace", "#route-milestone"] do
      view |> element(action) |> render_click()
      text = view |> element("#confirm-route") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()
      assert Regex.scan(~r/level \d+/i, text) == [["level 58"], ["level 40"]]
      assert has_element?(view, "#confirm-route details summary", "Compare equipment")
      refute text =~ "Preview"
      refute has_element?(view, "#confirm-route .checks")
      view |> element("#confirm-route-form button", "Cancel") |> render_click()
    end
  end

  test "both save options flag a new equipment loss even if the preview level already rules it out", ctx do
    %{conn: conn, ws: ws, scope: scope} = ctx
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:83"), "gloves", :current, "1"})
    assert {:ok, report} = Explore.report(scope, ws, :current, "1")
    refute report.blocked["gloves"]
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> element("#travel-str") |> render_click()
    view |> settings_form(%{level: "30", campaign: "4"}) |> render_change()
    generate(view)
    view |> element("#preview-fresh") |> render_click()

    for action <- ["#route-copy", "#route-replace"] do
      view |> element(action) |> render_click()
      assert has_element?(view, "#confirm-route", "Your character stays at level 100.")
      assert has_element?(view, "#confirm-requirements p[data-new=true]", "can no longer equip Gloves")
      assert has_element?(view, "#confirm-target-level", "Target level 30")

      assert has_element?(
               view,
               "#confirm-target-level + #preview-requirements p[data-new=false]",
               "still cannot equip Gloves"
             )

      view |> element("#confirm-route-form button", "Cancel") |> render_click()
    end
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
    view |> settings_form(%{poison: "7"}) |> render_change()
    assert has_element?(view, "#socket-name", "Stacking Toxins")
    assert has_element?(view, "#passive-results button[phx-value-key='63759']")
    view |> element("#reset-weights") |> render_click()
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
    choose_targets(view, :stacking)
    assert has_element?(view, "#excluded-22050")
    assert has_element?(view, "#travel-str[aria-pressed=true]")
    choose_targets(view, :stacking)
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
    assert {:ok, _} = change_level_without_notification(scope, ws, 6)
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
    view |> element("#plan-route") |> render_click()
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
    view |> element("#plan-route") |> render_click()
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "12795"})
    assert projection(view)["selected"] == "12795"
    assert has_element?(view, "#socket-choice", "Path of the Sorceress")
    assert has_element?(view, "#route-socket button[phx-value-key='16433']", "Path of the Warrior")
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "57253"})
    assert projection(view)["selected"] == "57253"
    assert has_element?(view, "#socket-choice", "Path of the Warrior")
    refute has_element?(view, "#socket-choice", "Path of the Sorceress")
    refute has_element?(view, "#route-socket > small", "Allocated")
    assert projection(view)["plan"]["allocated"]["16433"] == "12795"
    assert projection(view)["required"] == []
    view |> form("#find-passives", query: "Path of the Sorceress") |> render_change()
    assert has_element?(view, "#passive-results button", "Path Seeker")
    view |> form("#find-passives", query: "Grants 4 Passive Skill Points") |> render_change()
    view |> element("#passive-results button", "Path Seeker") |> render_click()
    assert has_element?(view, "#socket-choice", "Path of the Sorceress")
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
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "12795"})
    assert has_element?(view, "#socket-choice", "Path of the Sorceress")
    assert has_element?(view, "#route-socket > small", "Refunded in preview")
    refute has_element?(view, "#route-socket > small", "Required")
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "57253"})
    assert has_element?(view, "#route-socket > small", "Added in preview")
    assert has_element?(view, "#route-socket > small", "Required")
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "16433"})
    assert has_element?(view, "#socket-choice", "Path of the Warrior")
  end

  test "detached Entwined Realities purchases have no physical line to refund", %{scope: scope, conn: conn} do
    {:ok, tree} = Yap.Trees.fetch(shadow()["revision"])
    plan = Map.merge(Builds.Plan.new(tree, "Druid", false), entwined(~w(13468 57596)))
    ws = workspace(scope, plan)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> element("#plan-route") |> render_click()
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
    view |> element("#plan-route") |> render_click()
    component = with_target(view, ".route-finder")
    render_click(component, "inspect", %{"key" => "22419"})
    assert has_element?(view, "#route-socket", "5% increased Damage")
    refute has_element?(view, "#route-socket", "any Attribute")
    view |> element("#require-node") |> render_click()
    render_click(component, "inspect", %{"key" => "46454"})
    view |> element("#avoid-node") |> render_click()
    generate(view)
    assert has_element?(view, "#route-controls", "Damage → DEX")
    assert has_element?(view, "#route-controls", "Set I · Changed")
    assert has_element?(view, "#route-controls", "Set II · Changed")
    render_click(component, "inspect", %{"key" => "22419"})
    assert has_element?(view, "#route-socket", "+5 to Dexterity")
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
    view |> element("#plan-route") |> render_click()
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
    view |> element("#plan-route") |> render_click()
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "2516"})
    view |> element("#require-node") |> render_click()
    generate(view)
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-route", "0 added · 0 refunded · 1 changed")
    assert has_element?(view, "#confirm-route", "Price of Power → Steward of Kulemak")
    refute has_element?(view, "#confirm-route", "Energy Shield if Consumed Power Charge")
  end

  @tag :no_targets
  test "a partial timeout still shows the best finished tree", %{view: view, ws: ws} do
    view |> settings_form(%{poison: "9", level: "30"}) |> render_change()
    generate(view)
    assert has_element?(view, "#preview-complete", "Best match")

    # Simulate the worker results without waiting for the real timeout.
    Phoenix.LiveView.send_update(view.pid, YapWeb.ExploreLive.Finder,
      id: "route-finder-current-#{ws.plan["sequence"]}-#{ws.version}",
      workspace: ws,
      skipped: [complete: :timeout, weighted: :timeout]
    )

    headings =
      view
      |> element("#route-controls")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".hint strong")
      |> Enum.map(&LazyHTML.text/1)

    assert Enum.count(headings, &(&1 == "Some searches timed out.")) == 1
    refute has_element?(view, "#route-controls", "Best match skipped.")
    refute has_element?(view, "#route-controls", "Try fewer pins.")
    assert has_element?(view, "#preview-complete[aria-pressed='true']")
    assert has_element?(view, "#route-copy:enabled")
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
    view |> element("#plan-route") |> render_click()
    choose_targets(view, :lethal)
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
    assert has_element?(view, "#travel-changes", "Adjusted for equipment · 6 DEX travel nodes")
    refute has_element?(view, "#route-requirements p[data-new=true]")
    assert Enum.count(projection(view)["plan"]["allocated"], fn {_, attr} -> attr == "dex" end) == 7

    # A shorter path really does lose the gloves. There are no travel
    # choices at all between the class start and this first passive.
    view |> element("#edit-route") |> render_click()
    view |> element("#clear-route") |> render_click()
    render_click(with_target(view, ".route-finder"), "inspect", %{"key" => "10364"})
    view |> element("#require-node") |> render_click()
    generate(view)
    view |> element("#preview-reuse") |> render_click()
    refute has_element?(view, "#travel-changes")
    assert has_element?(view, "#route-requirements > p[data-new=true]", "can no longer equip Gloves")
    view |> element("#route-replace") |> render_click()
    assert has_element?(view, "#confirm-requirements > p[data-new=true]", "can no longer equip Gloves")
    assert has_element?(view, "#confirm-requirements p[data-new=false]", "Viper Strike")
  end

  test "search and inspection use the follow-up on each choice in place of its default", %{scope: scope} do
    alias Yap.Explore.CharacterPlan.Draft
    alias YapWeb.CharacterLive.Options
    alias YapWeb.ExploreLive.Passives

    {:ok, draft} = Draft.open(scope, "Shadow", shadow()["revision"])
    {:ok, setup} = Draft.load(scope, %{draft | ascendancy: "Shadow1"})
    tree = setup.tree
    tabs = fn name -> [%{"name" => name, "description" => "Available for this choice."}] end

    tree =
      tree
      |> put_in([:choices, "grantTabs", "Into The Shadows"], tabs.("Default action"))
      |> update_in([:choices, "options", "11312"], fn options ->
        Enum.map(options, &put_in(&1, ["grants", "Into The Shadows", "tabs"], tabs.("Action " <> &1["key"])))
      end)

    ctx = Passives.context(tree, "Shadow", %{"allocated" => %{}}, %{ascendancy: "Shadow1"})

    preview = %{"allocated" => %{}}

    assert %{grants: [%{tabs: [%{name: "Default action"}]}]} =
             default = Passives.inspect_node(ctx, "11312", preview, "1")

    assert length(String.split(default.tip, "Grants Skill: Into The Shadows")) == 2

    search = setup |> Map.put(:tree, tree) |> Map.put(:grants, Yap.Calculations.Grants.options(setup))
    assert {[], false} = Options.matches(search, "skill", "Default action", 0)

    for value <- ~w(176 7897) do
      name = "Action " <> value
      assert {[%{options: [{_, ^value}]} = result], false} = Options.matches(search, "skill", name, 0)
      assert result.tip =~ name
      assert result.option_tips[value] =~ name
      refute result.tip =~ "Default action"
      preview = %{"allocated" => %{"11312" => value}}
      assert %{grants: [%{tabs: [%{name: ^name}]}]} = inspected = Passives.inspect_node(ctx, "11312", preview, "1")
      assert inspected.tip == result.tip
      assert length(String.split(inspected.tip, "Grants Skill: Into The Shadows")) == 2
    end
  end

  test "weapon jobs follow their milestone on insertion and undo", %{view: view} do
    select = fn at -> view |> form("#explore-snapshot", %{"at" => at}) |> render_change() end
    job = fn name -> has_element?(view, "#job-1 option[selected][value=#{name}]") end

    view |> element("#show-sets") |> render_click()
    select.("0")
    view |> form("#set-settings", %{"1" => "defence", "points" => "12"}) |> render_change()
    assert job.("defence")
    select.("current")
    view |> element("#show-routes") |> render_click()
    view |> element("#clear-route") |> render_click()
    if has_element?(view, "#plan-tree"), do: view |> element("#plan-tree") |> render_click()
    view |> settings_form(%{attack_damage: "10", level: "4", campaign: "0"}) |> render_change()
    generate(view)
    view |> element("#route-milestone") |> render_click()
    view |> form("#confirm-route-form", name: "First steps", position: "0") |> render_submit()
    assert has_element?(view, "#route-saved", "Saved milestone 1 · First steps")
    view |> element("#show-sets") |> render_click()
    select.("0")
    assert job.("packs")
    select.("1")
    assert job.("defence")
    select.("current")

    view |> element("#show-routes") |> render_click()
    view |> element("#undo-route") |> render_click()
    view |> element("#show-sets") |> render_click()
    select.("0")
    assert job.("defence")
  end
end
