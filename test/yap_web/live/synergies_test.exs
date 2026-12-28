defmodule YapWeb.SynergiesTest do
  use YapWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Builds, Explore, Trees}
  alias Yap.Builds.Plan

  setup %{conn: conn} do
    scope = user_scope_fixture()
    %{scope: scope, conn: log_in_user(conn, scope.user)}
  end

  test "discover a fire setup, inspect its exact sockets, change encounter and save a private copy", %{
    conn: conn,
    scope: scope
  } do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    ws = workspace(scope, Plan.new(tree, "Huntress", false))
    spear = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, spear, "main1", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover")
    view |> element("#discover-skills") |> render_click()
    assert has_element?(view, "#skill-synergies", "Tornado Shot")
    assert has_element?(view, "#discover-skills[aria-pressed=true]")
    assert has_element?(view, "#sequence-close[aria-pressed=true]", "Compatible")
    assert has_element?(view, "#step-SkillGemTwister", "Multishot II")
    assert has_element?(view, "#step-SkillGemTwister strong[data-game-tip^='Twister']", "Twister")
    assert has_element?(view, "#step-SkillGemTwister [data-game-tip^='Multishot II']", "Multishot II")
    assert has_element?(view, "#synergy-topic option[selected][data-game-tip^='Twister']")
    assert has_element?(view, "#synergy-topic option[data-game-tip^='Viper Strike']")
    assert has_element?(view, "#step-SkillGemTwister img[src$='SkillGemTwister.webp']")
    view |> element("#sequence-fire") |> render_click()
    assert has_element?(view, "#sequence-detail", "30 base Spirit")
    assert has_element?(view, "#step-SkillGemWhirlingSlash", "Pin")
    assert has_element?(view, "#step-SkillGemExplosiveSpear", "Perpetual Charge")
    view |> element("#preview-skills") |> render_click()
    assert has_element?(view, "#synergy-preview", "Catalysing Elements")
    view |> element("#synergy-boss") |> render_click()
    refute has_element?(view, "#synergy-preview")
    assert has_element?(view, "#sequence-fire[aria-pressed=true]")
    assert has_element?(view, "#step-SkillGemTwister", "Prolonged Duration I")
    refute has_element?(view, "#step-SkillGemTwister", "Multishot II")
    view |> element("#preview-skills") |> render_click()
    view |> form("#copy-skills", %{"name" => "Spears"}) |> render_submit()
    {"/builds/" <> id, _} = assert_redirect(view)
    refute id == ws.plan["id"]
    copy = Builds.load(scope, id)
    assert copy["name"] == "Spears"
    assert length(copy["skills"]) == 4
    assert List.last(copy["skills"])["supports"] == ~w(SupportGemPersistence SupportGemCatalysingElements)
    refute Builds.load(scope, ws.plan["id"])["skills"]
  end

  test "a blocked alternative cannot be saved, has a fallback, and preserves selection across set changes", %{
    conn: conn,
    scope: scope
  } do
    ws = workspace(scope, spirit_walker())
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=skills")
    assert has_element?(view, "#synergy-topic option[value='companions'][selected]")
    view |> element("#sequence-trio") |> render_click()
    assert has_element?(view, "#sequence-detail", "Sylvan")
    refute has_element?(view, "#preview-skills")
    view |> element("#sequence-fallback") |> render_click()
    assert has_element?(view, "#sequence-pair[aria-pressed=true]")
    view |> form("#synergy-skill", %{"topic" => "viper"}) |> render_change()
    view |> element("#sequence-spread") |> render_click()
    view |> element("#synergy-boss") |> render_click()
    assert has_element?(view, "#sequence-detail", "no adds")
    view |> element("#explore-set-2") |> render_click()
    assert has_element?(view, "#synergy-boss[aria-pressed=true]")
    assert has_element?(view, "#sequence-spread[aria-pressed=true]", "Blocked")
    refute has_element?(view, "#preview-skills")
    view |> form("#choose-mechanic", %{"goal" => "two"}) |> render_change()
    assert has_element?(view, "#current-mechanic")
    view |> form("#choose-mechanic", %{"goal" => "skills"}) |> render_change()
    assert has_element?(view, "#sequence-detail", "no adds")
  end

  test "an unselected sequence explains its own skills", %{scope: scope, conn: conn} do
    ws = workspace(scope, shadow([]))
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=skills")
    view |> form("#synergy-skill", %{"topic" => "blades"}) |> render_change()
    assert has_element?(view, "#sequence-ambush[aria-pressed=true]")
    assert has_element?(view, "#sequence-eclipse strong [data-game-tip^='Eclipse']", "Eclipse")
    view |> element("#sequence-eclipse") |> render_click()
    assert has_element?(view, "#sequence-eclipse strong [data-game-tip^='Eclipse']", "Eclipse")
  end

  test "a sequence still explains its skills when there is no space to preview them", %{scope: scope, conn: conn} do
    ids =
      ~w(SkillGemFrostbolt SkillGemIceNova SkillGemContagion SkillGemEssenceDrain SkillGemTornado SkillGemSkeletalSniper SkillGemViperStrike)

    rows = for id <- ids, do: %{"id" => id, "set" => "2", "supports" => []}
    ws = workspace(scope, %{shadow([]) | "skills" => rows})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=skills")
    view |> form("#synergy-skill", %{"topic" => "blades"}) |> render_change()
    view |> element("#sequence-eclipse") |> render_click()
    assert has_element?(view, "#sequence-detail", "10 skill rows")
    assert has_element?(view, "#sequence-eclipse strong [data-game-tip^='Eclipse']", "Eclipse")
  end

  test "a settings change in another tab invalidates an open preview", %{scope: scope, conn: conn} do
    ws = workspace(scope, shadow([]))
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=skills")
    view |> element("#sequence-stack") |> render_click()
    view |> element("#preview-skills") |> render_click()
    assert {:ok, _} = Explore.availability(scope, ws, {:exclude, "unique:97"})
    view |> form("#copy-skills", %{"name" => "Stale"}) |> render_submit()
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#copy-skills")
  end

  test "enabling a row on one more set describes the actual change and keeps known links", %{scope: scope, conn: conn} do
    plan = put_in(shadow([]), ["skills", Access.at(0), "set"], "2")
    ws = workspace(scope, plan)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=skills")
    view |> form("#synergy-skill", %{"topic" => "viper"}) |> render_change()
    view |> element("#sequence-opening") |> render_click()
    assert has_element?(view, "#skill-synergies", "1 set change")
    assert has_element?(view, "#sequence-combat", "Viper Strike")
    assert has_element?(view, "#step-SkillGemViperStrike", "Keep Deadly Poison II")
    refute has_element?(view, "#step-SkillGemViperStrike", "is unverified")
    view |> element("#preview-skills") |> render_click()
    assert has_element?(view, "#synergy-preview", "Set II to All sets")
  end

  test "an event delayed past an unavailable preview has no selection to change" do
    socket = %Phoenix.LiveView.Socket{assigns: %{selected: nil, choices: []}}
    assert {:noreply, ^socket} = YapWeb.ExploreLive.Synergies.handle_event("situation", %{"scenario" => "boss"}, socket)
  end

  test "Improve offers a fitting skill change, keeps the selected set and preserves search preferences", %{
    scope: scope,
    conn: conn
  } do
    plan = shadow([])
    row = %{"id" => "SkillGemTwister", "supports" => [], "set" => "2"}
    ws = workspace(scope, %{plan | "skills" => [row]})
    spear = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, spear, "main2", :current, "2"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=improve")
    refute has_element?(view, "#improve-skills")
    view |> element("#explore-set-2") |> render_click()
    assert has_element?(view, "#improve-skills", "Whirling Slash")
    assert has_element?(view, "#improve-skills", "Starting equipment · Set II · Packs")
    view |> form("#improve-settings", improve: %{refunds: "3"}) |> render_change()
    view |> element("#improve-skills button") |> render_click()
    assert has_element?(view, "#synergy-topic option[selected]", "Twister")
    assert has_element?(view, "#sequence-close[aria-pressed=true]")
    assert has_element?(view, "#explore-set-2[aria-pressed=true]")
    view |> element("#synergy-boss") |> render_click()
    view |> element("#show-improve") |> render_click()
    assert has_element?(view, "#improve-settings select[name='improve[refunds]'] option[selected]", "3")
    assert has_element?(view, "#improve-skills", "Prolonged Duration")
    assert has_element?(view, "#improve-skills", "Boss without adds")
    assert Builds.load(scope, ws.plan["id"])["skills"] == [row]
  end

  test "without a manual choice the detected skill follows the active set", %{scope: scope, conn: conn} do
    plan = shadow([])

    rows =
      for {id, set} <- [{"SkillGemTwister", "1"}, {"SkillGemViperStrike", "2"}],
          do: %{"id" => id, "set" => set, "supports" => []}

    ws = workspace(scope, %{plan | "skills" => rows})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=skills")
    assert has_element?(view, "#synergy-topic option[selected]", "Twister")
    view |> element("#explore-set-2") |> render_click()
    assert has_element?(view, "#synergy-topic option[selected]", "Viper Strike")
  end

  test "Improve's optional skill check reports a stale tab instead of accepting an old baseline", %{
    scope: scope,
    conn: conn
  } do
    ws = workspace(scope, shadow([]))
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore")
    assert {:ok, _} = Explore.availability(scope, ws, {:exclude, "unique:97"})
    view |> element("#show-improve") |> render_click()
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#improve-view")
  end

  test "consecutive selections survive before the parent processes queued settings", %{scope: scope} do
    alias YapWeb.ExploreLive.Synergies
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    ws = workspace(scope, Plan.new(tree, "Huntress", false))
    params = %{current_scope: scope, workspace: ws, at: :current, set: "1", settings: %{}}
    {:ok, socket} = Synergies.update(params, %Phoenix.LiveView.Socket{})
    assert socket.assigns.topic == :twister
    {:noreply, first} = Synergies.handle_event("topic", %{"topic" => "viper"}, socket)
    {:noreply, second} = Synergies.handle_event("situation", %{"scenario" => "boss"}, first)
    assert second.assigns.topic == :viper
    assert second.assigns.scenario == :boss
    assert_received {:synergy_settings, %{topic: :viper, scenario: :boss}}
  end

  test "reconnect restores an explicit sequence and encounter without turning an automatic topic into a pin", %{
    scope: scope,
    conn: conn
  } do
    alias YapWeb.ExploreLive.Synergies
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    ws = workspace(scope, Plan.new(tree, "Huntress", false))
    params = %{current_scope: scope, workspace: ws, at: :current, set: "1", settings: %{}}
    {:ok, socket} = Synergies.update(params, %Phoenix.LiveView.Socket{})
    {:noreply, first} = Synergies.handle_event("topic", %{"topic" => "viper"}, socket)
    {:noreply, next} = Synergies.handle_event("sequence", %{"id" => "stack"}, first)
    {:noreply, boss} = Synergies.handle_event("situation", %{"scenario" => "boss"}, next)
    {:noreply, restored} = Synergies.handle_event("recover-topic", boss.assigns.topic_form.params, socket)
    assert restored.assigns.settings == %{scenario: :boss, topic: :viper, selected: :stack}
    refute restored.assigns.ticket

    {:noreply, auto} = Synergies.handle_event("situation", %{"scenario" => "boss"}, socket)
    {:noreply, restored} = Synergies.handle_event("recover-topic", auto.assigns.topic_form.params, socket)
    assert restored.assigns.settings == %{scenario: :boss}
    assert restored.assigns.topic == :twister

    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?view=discover&outcome=skills")
    assert has_element?(view, "#synergy-skill[phx-auto-recover='recover-topic']")
    view |> element("#sequence-fire") |> render_click()
    view |> element("#synergy-boss") |> render_click()
    assert has_element?(view, "#synergy-skill input[name=selected][value=fire]")
    assert has_element?(view, "#synergy-skill input[name=scenario][value=boss]")
  end
end
