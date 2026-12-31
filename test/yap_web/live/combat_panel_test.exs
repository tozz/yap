defmodule YapWeb.CombatPanelTest do
  use YapWeb.ConnCase, async: false
  alias Yap.{Builds, Explore, Trees}
  alias Yap.Builds.Plan
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup %{conn: conn} do
    scope = user_scope_fixture()
    {:ok, tree} = Trees.fetch(shadow()["revision"])

    plan =
      Map.merge(Plan.new(tree, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true}),
        "gem_revision" => shadow()["gem_revision"],
        "skills" => [%{"id" => "SkillGemWhirlingBlades", "supports" => [], "set" => "1"}]
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})
    path = ~p"/builds/#{plan["id"]}/explore?view=combat"
    %{ws: ws, path: path, scope: scope, anonymous: conn, conn: log_in_user(conn, scope.user)}
  end

  test "leaving a set with allies restores a valid rotation goal", ctx do
    wolf = Map.put(hd(spirit_walker()["skills"]), "set", "2")
    ws = workspace(ctx.scope, update_in(shadow([])["skills"], &(&1 ++ [wolf])))
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")
    view |> form("#combat-main-form", combat: %{goal: "opening"}) |> render_submit()
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    view |> form("#combat-main-form", combat: %{goal: "combined"}) |> render_submit()
    assert has_element?(view, "#combat-main-goal option[selected][value=combined]")
    view |> form("#combat-main-form", combat: %{against: "rotation"}) |> render_submit()
    assert has_element?(view, "#combat-main-goal option[selected][value=opening]")
    refute has_element?(view, "#combat-main-goal option[value=combined]")
  end

  test "switching to a third weapon set drops an unavailable ally goal", ctx do
    base = %{shadow([]) | "class" => "Duelist", "ascendancy" => nil}
    wolf = Map.put(hd(spirit_walker()["skills"]), "set", "2")
    ws = workspace(ctx.scope, Map.put(base, "milestones", [%{duelist_milestone() | "skills" => [wolf]}]))
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat&milestone=0&set=1")
    submit = fn params -> view |> form("#combat-main-form", combat: params) |> render_submit() end
    submit.(%{against: "3", goal: "opening"})
    submit.(%{against: "2"})
    submit.(%{goal: "combined"})
    assert has_element?(view, "#combat-main-goal option[selected][value=combined]")
    submit.(%{against: "3"})
    assert has_element?(view, "#combat-main-goal option[selected][value=opening]")
    refute has_element?(view, "#combat-main-goal option[value=combined]")
  end

  test "a granted ally without a Spirit payment keeps the combined goal on returning to rotation", ctx do
    mark = %{"id" => "SkillGemSnipersMark", "set" => "all", "supports" => []}
    ws = workspace(ctx.scope, %{spirit_walker() | "skills" => [mark]})
    body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 40})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, body, "body", :current, "1"})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, item("unique:443"), "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")
    submit = fn params -> view |> form("#combat-main-form", combat: params) |> render_submit() end
    refute has_element?(view, "#combat-main-spirit")
    assert has_element?(view, "#combat-main-azmerian_base")
    submit.(%{against: "2"})
    submit.(%{goal: "combined"})
    submit.(%{against: "rotation"})
    assert has_element?(view, "#combat-main-goal option[selected][value=combined]")
  end

  test "an ally-only rotation shows the sole baseline once without a timing action", ctx do
    ws = workspace(ctx.scope, spirit_walker())
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")
    inputs = %{spirit: "200", wolves_base: "110", beast_base: "65", beast_spirit: "40", goal: "combined"}
    view |> form("#combat-main-form", combat: inputs) |> render_submit(%{"action" => "recommend"})
    render_async(view)
    assert has_element?(view, "#combat-main-boss .choice", "Keep allies attacking")
    refute has_element?(view, "#combat-main-boss .muted", "Keep allies attacking")
    refute has_element?(view, "#combat-main-use-boss")
  end

  test "changes stay in the form until submission and reset restores all assumptions", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.path)
    assert has_element?(view, "#show-combat[aria-pressed=true]")
    assert has_element?(view, "#combat-main [data-measure=sustain][data-goal=true]")
    assert has_element?(view, "#combat-main [data-measure=wrath]", "2.1 s")
    assert has_element?(view, "#combat-main [data-source=wrath] [data-game-tip*='Consume Decay']", "Dreamer’s Wrath")
    assert has_element?(view, "#combat-main h3 [data-game-tip*='Consume Decay']", "Dreamer’s Wrath")
    assert has_element?(view, "#combat-main-sources-1 summary [data-game-tip]", "Dreamer’s Wrath")
    assert has_element?(view, "#combat-main .context", "17 direct")
    assert has_element?(view, "#combat-main-group-resources select#combat-main-resources")
    params = %{combat: %{contacts: "4", goal: "opening", scenario: "boss"}}
    view |> form("#combat-main-form", params) |> render_change()
    assert has_element?(view, "#combat-main-contacts[value='4']")
    assert has_element?(view, "#combat-main-goal option[selected][value=opening]")
    assert has_element?(view, "#combat-main .context", "17 direct")
    view |> form("#combat-main-form", params) |> render_submit()
    assert has_element?(view, "#combat-main [data-measure=opening][data-goal=true]")
    assert has_element?(view, "#combat-main .context", "68 direct")
    assert has_element?(view, "#combat-main [data-measure=burst]", "20139.84")
    view |> element("#combat-main button[phx-click=reset]") |> render_click()
    assert has_element?(view, "#combat-main-contacts[value='1']")
    assert has_element?(view, "#combat-main-goal option[selected][value=sustain]")
    assert {:ok, same} = Explore.open(ctx.scope, ctx.ws.plan["id"])
    assert ctx.ws == same
  end

  test "compare across sets, switch the active set and handle missing skills", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.path)
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    assert has_element?(view, "#combat-main .pair h3", "Set II")
    assert has_element?(view, "#combat-main .pair .caution", "No repeatable")
    view |> element("#combat-main button[phx-click=sets]") |> render_click()
    assert assert_patch(view) =~ "set=2"
    assert has_element?(view, "#set-options")
    view |> element("#show-combat") |> render_click()
    view |> form("#combat-main-form", combat: %{against: "1"}) |> render_submit()
    assert has_element?(view, "#combat-main button[phx-click=sets][phx-value-set='2']")
    view |> element("#explore-set-1") |> render_click()
    view |> element("#explore-set-2") |> render_click()
    assert assert_patch(view) =~ "view=combat"
    refute has_element?(view, "#combat-main-contacts")
    view |> element("#combat-main button[phx-click=sets]") |> render_click()
    assert has_element?(view, "#set-options")
  end

  test "an intentional hit observation follows its attack across modes, never a different attack", ctx do
    knives = %{"id" => "SkillGemEtherealKnives", "supports" => [], "set" => "1"}
    plan = ctx.ws.plan |> Map.put("id", Ecto.UUID.generate()) |> Map.put("sequence", 0)
    ws = workspace(ctx.scope, update_in(plan["skills"], &[knives | &1]))
    {:ok, _} = Explore.change(ctx.scope, ws, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")

    view
    |> form("#combat-main-form", combat: %{attack: "SkillGemWhirlingBlades", hit_left: "123", contacts: "4"})
    |> render_submit()

    assert has_element?(view, "#combat-main-hit_left[value='123']")
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    assert has_element?(view, "#combat-main-attack option[selected][value=SkillGemWhirlingBlades]")
    assert has_element?(view, "#combat-main-hit_left[value='123']")
    view |> form("#combat-main-form", combat: %{attack: "SkillGemEtherealKnives"}) |> render_submit()
    refute has_element?(view, "#combat-main-hit_left[value='123']")
    assert has_element?(view, "#combat-main-contacts[value='1']")
  end

  test "changing equipment or the build elsewhere invalidates the displayed comparison", ctx do
    assert {:error, {:redirect, _}} = live(ctx.anonymous, ctx.path)
    {:ok, view, _} = live(ctx.conn, ctx.path)
    {:ok, _} = change_level_without_notification(ctx.scope, ctx.ws, 90)
    view |> form("#combat-main-form", combat: %{contacts: "4"}) |> render_submit()
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#combat-main")
  end

  test "a weapon proposal opens in place, keeps applied inputs on reopen and never equips a target", ctx do
    plan =
      ctx.ws.plan |> Map.drop(~w(skills gem_revision)) |> Map.put("id", Ecto.UUID.generate()) |> Map.put("sequence", 0)

    {:ok, 1} = Builds.save(ctx.scope, plan)
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{plan["id"]}/explore?view=sets")
    view |> element("#set-options button", "Whirling Blades") |> render_click()
    render_async(view)
    view |> element("#combat-sets-open") |> render_click()
    render_async(view)
    assert has_element?(view, "#combat-sets-dialog[data-open=true] #combat-sets-cycle")
    view |> form("#combat-sets-form", combat: %{cycle: "2", contacts: "4"}) |> render_submit()
    render_async(view)
    assert has_element?(view, "#combat-sets [data-measure=wrath]", "1.6 s")
    view |> form("#combat-sets-form", combat: %{cycle: "3"}) |> render_change()
    assert has_element?(view, "#combat-sets-cycle[value='3']")
    view |> with_target("#combat-sets") |> render_click("dismiss", %{})
    refute has_element?(view, "#combat-sets-dialog")

    Yap.Explore.Routing.exclusive(fn ->
      view |> element("#combat-sets-open") |> render_click()
      render_async(view)
      assert has_element?(view, "#combat-sets .problem", "Another search")
      refute has_element?(view, "#combat-sets-cycle[value='3']")
      view |> with_target("#combat-sets") |> render_click("dismiss", %{})
    end)

    view |> element("#combat-sets-open") |> render_click()
    render_async(view)
    assert has_element?(view, "#combat-sets-cycle[value='2']")

    for params <- [
          %{against: "change"},
          %{attack_ms: "900", hit_right: "125", other_strategy: "direct"},
          %{against: "rotation"},
          %{attack_ms: "700"},
          %{against: "change"}
        ] do
      view |> form("#combat-sets-form", combat: params) |> render_submit()
      render_async(view)
    end

    assert has_element?(view, "#combat-sets-hit_right[value='125']")
    assert has_element?(view, "#combat-sets-other_strategy option[selected][value=direct]")
    assert has_element?(view, "#combat-sets-other_cycle[value='2']")
    assert has_element?(view, "#combat-sets-attack_ms[value='700']")
    assert has_element?(view, "#copy-sets")
    assert {:ok, ws} = Explore.open(ctx.scope, plan["id"])
    assert ws.slots == %{}
    refute ws.plan["skills"]
  end

  test "the first switch to a comparison keeps the proposed bow time off the current quarterstaff", ctx do
    {:ok, tree} = Trees.fetch(shadow()["revision"])

    plan =
      Map.merge(Plan.new(tree, "Ranger", false), %{
        "ascendancy" => "Ranger1",
        "gem_revision" => shadow()["gem_revision"],
        "skills" => [%{"id" => "SkillGemFallingThunder", "set" => "1", "supports" => []}]
      })

    ws = workspace(ctx.scope, plan)
    staff = item("base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1")
    {:ok, _} = Explore.change(ctx.scope, ws, {:save, nil, staff, "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{plan["id"]}/explore?view=sets")
    view |> element("#set-options button", ~r/Blazing Vortex → Ice Shot.*The Flame of Hope/s) |> render_click()
    render_async(view)
    view |> element("#combat-sets-open") |> render_click()
    render_async(view)

    submit = fn data ->
      view |> form("#combat-sets-form", combat: data) |> render_submit()
      render_async(view)
    end

    submit.(%{attack_ms: "900"})
    submit.(%{against: "change"})
    assert has_element?(view, "#combat-sets-attack_ms[value='714']")
    assert has_element?(view, "#combat-sets-other_ms[value='900']")
    submit.(%{against: "rotation"})
    assert has_element?(view, "#combat-sets-attack_ms[value='900']")
  end

  test "changing the sole proposed attack drops its old interval when switching modes", ctx do
    knives = %{"id" => "SkillGemEtherealKnives", "supports" => [], "set" => "1"}
    plan = Map.merge(ctx.ws.plan, %{"id" => Ecto.UUID.generate(), "sequence" => 0, "skills" => [knives]})
    ws = workspace(ctx.scope, plan)
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=sets")
    view |> element("#set-options button", "Whirling Blades") |> render_click()
    render_async(view)
    view |> element("#combat-sets-open") |> render_click()
    render_async(view)

    submit = fn data ->
      view |> form("#combat-sets-form", combat: data) |> render_submit()
      render_async(view)
    end

    submit.(%{attack_ms: "900"})
    submit.(%{against: "change"})
    assert has_element?(view, "#combat-sets-attack_ms[value='900']")
    refute has_element?(view, "#combat-sets-other_ms")
    submit.(%{other: "SkillGemEtherealKnives", against: "rotation"})
    assert has_element?(view, "#combat-sets-attack_ms[value='500']")

    submit.(%{attack_ms: "820"})
    submit.(%{against: "change"})
    assert has_element?(view, "#combat-sets-attack_ms[value='820']")
    submit.(%{against: "rotation"})
    submit.(%{attack: "SkillGemWhirlingBlades", against: "change"})
    assert has_element?(view, "#combat-sets-attack_ms[value='500']")

    submit.(%{other: "SkillGemEtherealKnives", attack_ms: "740", against: "rotation"})
    assert has_element?(view, "#combat-sets-attack_ms[value='740']")
  end

  test "a proposed attack keeps its own measured time and hit in the rotation", ctx do
    knives = %{"id" => "SkillGemEtherealKnives", "supports" => [], "set" => "1"}
    plan = Map.merge(ctx.ws.plan, %{"id" => Ecto.UUID.generate(), "sequence" => 0, "skills" => [knives]})
    ws = workspace(ctx.scope, plan)
    {:ok, _} = Explore.change(ctx.scope, ws, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{plan["id"]}/explore?view=sets")
    view |> element("#set-options button", "Whirling Blades") |> render_click()
    render_async(view)
    view |> element("#combat-sets-open") |> render_click()
    render_async(view)

    for params <- [
          %{against: "change"},
          %{attack_ms: "500", other_ms: "900", hit_left: "140", hit_right: "300"},
          %{against: "rotation"}
        ] do
      view |> form("#combat-sets-form", combat: params) |> render_submit()
      render_async(view)
    end

    assert has_element?(view, "#combat-sets-hit_left[value='300']")
    assert has_element?(view, "#combat-sets-attack_ms[value='900']")
    assert has_element?(view, "#combat-sets [data-measure=first]", "0.9 s")

    Yap.Explore.Routing.exclusive(fn ->
      view |> element("#combat-sets button[phx-click=reset]") |> render_click()
      render_async(view)
      assert has_element?(view, "#combat-sets .problem", "Another search")
    end)

    view |> form("#combat-sets-form", combat: %{against: "change"}) |> render_submit()
    render_async(view)
    assert has_element?(view, "#combat-sets-hit_left[value='140']")
    assert has_element?(view, "#combat-sets-hit_right[value='300']")
    assert has_element?(view, "#combat-sets-attack_ms[value='500']")
    assert has_element?(view, "#combat-sets-other_ms[value='900']")

    for params <- [%{contacts: "4", other_contacts: "2"}, %{against: "rotation"}] do
      view |> form("#combat-sets-form", combat: params) |> render_submit()
      render_async(view)
    end

    assert has_element?(view, "#combat-sets-contacts[value='2']")
    view |> form("#combat-sets-form", combat: %{against: "change"}) |> render_submit()
    render_async(view)
    assert has_element?(view, "#combat-sets-contacts[value='4']")
    assert has_element?(view, "#combat-sets-other_contacts[value='2']")

    for params <- [%{other_ms: "500"}, %{against: "rotation"}, %{against: "change"}, %{attack_ms: "900"}] do
      view |> form("#combat-sets-form", combat: params) |> render_submit()
      render_async(view)
    end

    assert has_element?(view, "#combat-sets-other_ms[value='500']")
  end

  test "member inputs persist with the current set and vanish from the subtotal under a party override", ctx do
    ws = workspace(ctx.scope, spirit_walker())
    path = ~p"/builds/#{ws.plan["id"]}/explore?view=combat"
    {:ok, view, _} = live(ctx.conn, path)
    assert has_element?(view, "#combat-main-group-formation")

    view
    |> form("#combat-main-form", combat: %{spirit: "200", wolves_base: "110", beast_base: "65", beast_spirit: "40"})
    |> render_submit()

    assert has_element?(view, "#combat-main [data-source=wolves]", "Wolf Pack")
    assert has_element?(view, "#combat-main [data-source=beast]", "Tame Beast")
    refute has_element?(view, "#combat-main", "Check variable reservation for Tame Beast")
    view |> element("#combat-main-save") |> render_click()
    {:ok, view, _} = live(ctx.conn, path)
    assert has_element?(view, "#combat-main-wolves_base[value='110']")
    assert has_element?(view, "#combat-main-beast_spirit[value='40']")
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    assert has_element?(view, "#combat-main-other_wolves_base[value='0']")
    refute has_element?(view, "#combat-main-other_beast_base")
    view |> form("#combat-main-form", combat: %{ally: "150", other_wolves_base: "45"}) |> render_submit()
    assert has_element?(view, "#combat-main-sources-0 [data-source=observed]")
    assert has_element?(view, "#combat-main .pair p [data-game-tip]", "Wolf Pack")
    assert has_element?(view, "#combat-main .pair p [data-game-tip]", "Tame Beast")
    refute has_element?(view, "#combat-main-sources-0 [data-source=wolves]")
    assert has_element?(view, "#combat-main-sources-1 [data-source=wolves]")
    view |> form("#combat-main-form", combat: %{against: "rotation", ally: "0"}) |> render_submit()
    assert has_element?(view, "#combat-main [data-source=beast]")
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    assert has_element?(view, "#combat-main-other_wolves_base[value='45']")
  end

  test "Virulent Burst hits appear in the player total and in its source table on an equipped Assassin", ctx do
    ws = workspace(ctx.scope)

    {:ok, ws} =
      Explore.change(ctx.scope, ws, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})

    {:ok, ws} = Explore.change(ctx.scope, ws, {:viper_level, 15})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")
    refute has_element?(view, "#combat-main [data-measure=virulent]")
    view |> form("#combat-main-form", combat: %{dash_burst: "1"}) |> render_submit()
    assert has_element?(view, "#combat-main [data-measure=virulent]", "Virulent Burst hits")

    assert has_element?(
             view,
             "#combat-main [data-source=virulent] [data-game-tip*='applying Poison']",
             "Virulent Burst"
           )

    assert has_element?(view, "#combat-main [data-measure=virulent] [data-game-tip]", "Virulent Burst")
    assert has_element?(view, "#combat-main .damage-sources p [data-game-tip]", "Virulent Burst")
    assert has_element?(view, "#combat-main-sources-1", "triggered once")
  end

  test "an ally observation stays on its equipped set when switching comparisons", ctx do
    ws = workspace(ctx.scope, spirit_walker())
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")
    view |> form("#combat-main-form", combat: %{ally: "120", uptime: "15"}) |> render_submit()
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    assert has_element?(view, "#combat-main-ally[value='120']")
    assert has_element?(view, "#combat-main-other_ally[value='0']")
    assert has_element?(view, "#combat-main .pair", "1800 damage")
    view |> form("#combat-main-form", combat: %{other_ally: "80"}) |> render_submit()
    view |> form("#combat-main-form", combat: %{against: "rotation"}) |> render_submit()
    assert has_element?(view, "#combat-main-ally[value='120']")
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    assert has_element?(view, "#combat-main-other_ally[value='80']")
    view |> element("#combat-main button[phx-click=reset]") |> render_click()
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    assert has_element?(view, "#combat-main-other_ally[value='0']")
  end

  test "an empty left set does not forget the right attack's timing or observations", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.path <> "&set=2")

    for params <- [
          %{against: "1"},
          %{attack_ms: "950", other_contacts: "4", hit_right: "200", other_cycle: "2"},
          %{against: "rotation"},
          %{against: "1"}
        ] do
      view |> form("#combat-main-form", combat: params) |> render_submit()
    end

    for {field, value} <- [attack_ms: 950, other_contacts: 4, hit_right: 200, other_cycle: 2] do
      assert has_element?(view, "#combat-main-#{field}[value='#{value}']")
    end
  end

  defp third_set(ctx, equipped) do
    state = %{shadow([]) | "class" => "Duelist", "ascendancy" => nil}
    row = %{"id" => "SkillGemWhirlingBlades", "supports" => [], "set" => "all"}
    stab = %{"id" => "SkillGemViperStrike", "supports" => [], "set" => "1"}
    ws = workspace(ctx.scope, Map.put(state, "milestones", [%{duelist_milestone() | "skills" => [stab, row]}]))

    for set <- equipped, reduce: ws do
      current ->
        {:ok, updated} =
          Explore.change(ctx.scope, current, {:save, nil, measured_dagger(physical: {25, 100}), "main" <> set, 0, set})

        updated
    end

    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat&milestone=0&set=1")
    {view, fn params -> view |> form("#combat-main-form", combat: params) |> render_submit() end}
  end

  test "changing to weapon timing drops the matching interval on the other set", ctx do
    skills =
      for name <- ~w(TempestFlurry FallingThunder SiphoningStrike),
          do: %{"id" => "SkillGem" <> name, "set" => "all", "supports" => []}

    ws = workspace(ctx.scope, %{shadow([]) | "skills" => skills})
    staff = item("base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1")

    for set <- ~w(1 2), reduce: ws do
      current ->
        {:ok, next} = Explore.change(ctx.scope, current, {:save, nil, staff, "main" <> set, :current, set})
        next
    end

    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")
    submit = fn data -> view |> form("#combat-main-form", combat: data) |> render_submit() end
    submit.(%{against: "2", attack: "SkillGemTempestFlurry"})
    assert has_element?(view, "#combat-main-other_ms[value='0']")
    submit.(%{against: "rotation", attack: "SkillGemFallingThunder"})
    assert has_element?(view, "#combat-main-attack_ms[value='714']")
    assert has_element?(view, "#combat-main [data-measure=flurry_cost]", "Mana")
    assert has_element?(view, "#combat-main [data-measure=siphon_cost]", "Mana")
    submit.(%{against: "2"})
    assert has_element?(view, "#combat-main-attack_ms[value='714']")
    assert has_element?(view, "#combat-main-other_ms[value='500']")
    assert has_element?(view, "#combat-main-shock_ms")
    submit.(%{other: "SkillGemFallingThunder"})
    assert has_element?(view, "#combat-main-other_ms[value='714']")
    submit.(%{shock_ms: "0"})
    assert has_element?(view, "#combat-main th", "Set I")
    assert has_element?(view, "#combat-main th", "Set II")
  end

  test "a third set does not inherit timing when the left set has no attack", ctx do
    {view, submit} = third_set(ctx, ~w(2 3))
    submit.(%{against: "2"})
    submit.(%{attack_ms: "900", other_contacts: "4", hit_right: "222", target_armour: "55"})
    submit.(%{against: "3"})
    assert has_element?(view, "#combat-main-attack_ms[value='500']")
    assert has_element?(view, "#combat-main-other_contacts[value='1']")
    assert has_element?(view, "#combat-main-target_armour[value='55']")
    submit.(%{attack_ms: "700", other_contacts: "2", hit_right: "333"})
    submit.(%{against: "2"})

    for {field, value} <- [attack_ms: 900, other_contacts: 4, hit_right: 222] do
      assert has_element?(view, "#combat-main-#{field}[value='#{value}']")
    end
  end

  test "a single-hit attack on set I keeps hit counts on II and III independent", ctx do
    {view, submit} = third_set(ctx, ~w(1 2 3))
    submit.(%{attack: "SkillGemViperStrike"})
    refute has_element?(view, "#combat-main-contacts")
    submit.(%{against: "2"})
    submit.(%{other_contacts: "4", hit_right: "222"})
    submit.(%{against: "3"})
    assert has_element?(view, "#combat-main-other_contacts[value='1']")
    submit.(%{other_contacts: "2", hit_right: "333"})
    submit.(%{against: "2"})
    assert has_element?(view, "#combat-main-other_contacts[value='4']")
    assert has_element?(view, "#combat-main-hit_right[value='222']")
  end

  test "a bow's rank and observed copies stay with that set on Manifold Master", ctx do
    base = %{shadow([]) | "class" => "Duelist", "ascendancy" => nil}
    arrow = %{"id" => "SkillGemIceShot", "supports" => [], "set" => "23"}
    ws = workspace(ctx.scope, Map.put(base, "milestones", [%{duelist_milestone() | "skills" => [arrow]}]))
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
    {:ok, ws} = Explore.change(ctx.scope, ws, {:save, nil, boots, "boots", 0, "1"})
    bow = Map.put(measured_dagger(physical: {100, 100}, fire: {200, 200}), "item", "unique:470")

    for slot <- ~w(2 3), reduce: ws do
      current ->
        {:ok, updated} = Explore.change(ctx.scope, current, {:save, nil, bow, "main" <> slot, 0, slot})
        updated
    end

    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat&milestone=0&set=1")
    submit = fn params -> view |> form("#combat-main-form", combat: params) |> render_submit() end
    submit.(%{against: "2"})
    submit.(%{other_vortex: "20", other_placement: "925", other_copies: "5", distance: "3"})
    assert has_element?(view, "#combat-main-sources-1 [data-source=copies] [data-game-tip]", "Blazing Vortex")
    submit.(%{against: "3"})
    assert has_element?(view, "#combat-main-other_vortex[value='1']")
    assert has_element?(view, "#combat-main-distance[value='3']")
    submit.(%{other_vortex: "3", other_placement: "425", other_copies: "1"})
    submit.(%{against: "2"})

    for {field, value} <- [other_vortex: 20, other_placement: 925, other_copies: 5] do
      assert has_element?(view, "#combat-main-#{field}[value='#{value}']")
    end
  end

  test "unpriced Explosive Spear on a weapon proposal requires an explicit alternative", ctx do
    skills = [
      %{"id" => "SkillGemLightningSpear", "supports" => [], "set" => "1"},
      %{"id" => "SkillGemExplosiveSpear", "supports" => [], "set" => "2"}
    ]

    ws =
      workspace(ctx.scope, Map.merge(ctx.ws.plan, %{"id" => Ecto.UUID.generate(), "sequence" => 0, "skills" => skills}))

    spear = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")
    {:ok, _} = Explore.change(ctx.scope, ws, {:save, nil, spear, "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ws.plan["id"]}/explore?view=sets")
    view |> element("#set-options button", "Explosive Spear → Dreamer's Wrath") |> render_click()
    render_async(view)
    view |> element("#combat-sets-open") |> render_click()
    render_async(view)
    assert has_element?(view, "#combat-sets-dialog .caution", "Explosive Spear has a fuse")
    assert has_element?(view, "#combat-sets-dialog .verdict", "Choose another player attack")
    refute has_element?(view, "#combat-sets-dialog", "Damage assumes uninterrupted play")
    refute has_element?(view, "#combat-sets-dialog [data-measure=attacks]")
    refute has_element?(view, "#combat-sets-dialog [data-measure=mana_cost]")
    refute has_element?(view, "#combat-sets-dialog .pair .caution", "Explosive Spear has a fuse")

    assert has_element?(
             view,
             "#combat-sets-attack option[selected][value=SkillGemExplosiveSpear][data-game-tip^='Explosive Spear']"
           )

    refute has_element?(view, "#combat-sets-hit_left")
    # Initially only the current attack has an interval. After changing
    # the proposed skill both need their own measurement.
    for data <- [%{against: "change"}, %{attack_ms: "650"}, %{against: "rotation"}] do
      view |> form("#combat-sets-form", combat: data) |> render_submit()
      render_async(view)
    end

    view |> form("#combat-sets-form", combat: %{attack: "SkillGemLightningSpear"}) |> render_submit()
    render_async(view)
    assert has_element?(view, "#combat-sets-dialog .pair", "Lightning Spear")
    assert has_element?(view, "#combat-sets-hit_left")
    view |> form("#combat-sets-form", combat: %{attack_ms: "900", against: "change"}) |> render_submit()
    render_async(view)
    assert has_element?(view, "#combat-sets-attack_ms[value='650']")
    assert has_element?(view, "#combat-sets-other_ms[value='900']")
  end
end
