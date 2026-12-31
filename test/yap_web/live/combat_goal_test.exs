defmodule YapWeb.CombatGoalTest do
  use YapWeb.ConnCase, async: false
  alias Yap.Explore
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup %{conn: conn} do
    s = user_scope_fixture()
    ws = workspace(s)
    {:ok, ws} = Explore.change(s, ws, {:viper_level, 15})

    {:ok, ws} =
      Explore.change(s, ws, {:save, nil, measured_dagger(physical: {20, 50}, fire: {200, 300}), "main1", :current, "1"})

    %{ws: ws, s: s, conn: log_in_user(conn, s.user)}
  end

  defp click(view, id), do: view |> element("#" <> id) |> render_click()

  test "Improve uses the saved allowance on the set with calculated ally attacks", %{s: s, conn: conn} do
    ws = workspace(s, spirit_walker())
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")
    inputs = %{goal: "combined", wolves_base: 100, beast_base: 200, beast_spirit: 20, spirit: 200}
    view |> form("#combat-main-form", combat: inputs) |> render_submit()
    assert has_element?(view, "[data-measure=combined]")
    click(view, "combat-main-save")
    click(view, "show-improve")
    view |> form("#improve-settings", improve: %{primary: "combat"}) |> render_change()
    assert has_element?(view, "#improve-companions", "200 available Spirit in saved Combat")
    view |> form("#improve-settings", improve: %{primary: "combat", supports: "refit", refunds: 0}) |> render_submit()
    render_async(view, 30_000)
    assert has_element?(view, "#improve-support", "Wolf Pack")
    assert has_element?(view, "#improve-steps")
    assert has_element?(view, "#improve-result #improve-companions", "of 200 Spirit reserved in the replay")
    click(view, "combat-route-open")
    assert has_element?(view, "#combat-route-dialog [data-measure=combined]")
  end

  test "Improve points to missing inputs, accepts a saved pack fight, and explains the private socket copy", %{
    ws: ws,
    conn: conn
  } do
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    view |> form("#improve-settings", improve: %{primary: "combat", refunds: 0}) |> render_change()
    assert has_element?(view, "#improve-search[disabled]")
    assert has_element?(view, "#improve-missing", "Save assumptions")
    click(view, "improve-combat")
    view |> form("#combat-main-form", combat: %{scenario: "packs", goal: "opening"}) |> render_submit()
    click(view, "combat-main-save")
    assert has_element?(view, "#combat-main-profile", "Saved combat goal")
    click(view, "show-improve")
    assert has_element?(view, "#improve-baseline", "First 3 seconds")
    assert has_element?(view, "#improve-baseline", "Fresh pack targets")
    refute has_element?(view, "#improve-search[disabled]")
    view |> form("#improve-settings", improve: %{supports: true}) |> render_submit()
    render_async(view, 30_000)
    assert has_element?(view, "#improve-result", "support")
    assert has_element?(view, "#improve-support", "Viper Strike")
    assert has_element?(view, ".goal-result", "First 3 seconds")
    assert has_element?(view, ".goal-result", "Viper Strike")
    assert has_element?(view, "#improve-breakdown", "Without support")
    refute has_element?(view, "#route-replace")
    click(view, "combat-route-open")
    assert has_element?(view, "#combat-route-scenario option[selected][value=packs]")
    assert has_element?(view, "#combat-route-dialog .pair article:last-child .links", "Deadly Poison II")
    view |> with_target("#combat-route") |> render_click("dismiss", %{})
    click(view, "route-copy")
    assert has_element?(view, "#confirm-route", "Viper Strike")
    assert has_element?(view, "#confirm-route", "open socket")
  end

  test "a full socket group can opt into replacements and the copy confirms the removed gems", %{conn: conn, s: s} do
    links =
      ~w(SupportGemMartialTempoTwo SupportGemChaosMastery SupportGemDeadlyPoison SupportGemPrimalArmament SupportGemSwiftAffliction)

    plan = put_in(shadow(), ["skills", Access.at(0), "supports"], links)
    ws = workspace(s, plan)
    {:ok, ws} = Explore.change(s, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(s, ws, {:save, nil, measured_dagger(physical: {100, 200}), "main1", :current, "1"})
    {:ok, ws} = Explore.save_combat(s, ws, :current, "1", %{"goal" => "sustain", "attack_ms" => "450"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")

    view
    |> form("#improve-settings", improve: %{primary: "combat", refunds: 0, equipment: "passives"})
    |> render_change()

    refute has_element?(view, "#improve-socket option[value=true]")
    assert has_element?(view, "#improve-socket option[value=refit]")
    view |> form("#improve-settings", improve: %{supports: "refit"}) |> render_submit()
    render_async(view, 30_000)
    assert has_element?(view, "#improve-support", "No extra sockets needed")
    assert has_element?(view, "#improve-steps li [data-game-tip]")
    refute has_element?(view, "#route-replace")
    click(view, "route-copy")
    assert has_element?(view, "#confirm-route", "Unlink")
    refute has_element?(view, "#confirm-route", "open socket")
  end

  test "Routes gives an actionable explanation for a stale combat goal", %{ws: ws, s: s, conn: conn} do
    {:ok, ws} = Explore.save_combat(s, ws, :current, "1", %{"goal" => "sustain"})
    {:ok, ws} = Explore.change(s, ws, {:level, 88})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    view |> form("#route-objective", primary: "combat") |> render_change()
    assert has_element?(view, "#goal-input", "changed")
    assert has_element?(view, "#generate-routes[disabled]")
    click(view, "route-combat")
    assert has_element?(view, "#combat-main-profile", "changed")
  end

  test "Routes retains a numeric tie-breaker and shows the winning rotation", %{ws: ws, s: s, conn: conn} do
    {:ok, ws} = Explore.save_combat(s, ws, :current, "1", %{"goal" => "sustain"})

    goal = %Yap.Calculations.Objective{
      ascendancy: "Shadow1",
      kind: :tree,
      primary: :combat,
      weights: %{life_percent: 5},
      level: 75
    }

    {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=routes")
    assert has_element?(view, "#goal-scope", "Sustained damage")
    click(view, "generate-routes")
    render_async(view, 45_000)
    assert has_element?(view, ".goal-result", "Boss without adds")
    assert has_element?(view, ".goal-result", "/s")
    assert has_element?(view, ".goal-result", "Viper Strike")
    click(view, "route-copy")
    assert has_element?(view, "#confirm-route .goal-result", "Character level #{ws.level}")
  end

  test "a linked pair distinguishes a partial swap with the support from one without it", %{ws: ws, s: s, conn: conn} do
    {:ok, ws} =
      Explore.change(
        s,
        ws,
        {:spare, nil, measured_dagger(physical: {225, 250}, fire: {1000, 1500}), "main1", :current, "1"}
      )

    {:ok, ws} = Explore.change(s, ws, {:spare, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, ws} = Explore.save_combat(s, ws, :current, "1", %{"goal" => "sustain"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    view |> form("#improve-settings", improve: %{primary: "combat", refunds: 0}) |> render_change()
    view |> form("#improve-settings", improve: %{supports: true}) |> render_submit()
    render_async(view, 30_000)
    assert has_element?(view, "#improve-support")
    assert has_element?(view, "#improve-breakdown dt", "Support and main hand")
    assert has_element?(view, "#improve-breakdown dt", "Support and gloves")
  end
end
