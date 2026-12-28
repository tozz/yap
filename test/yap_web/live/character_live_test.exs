defmodule YapWeb.CharacterLiveTest do
  use YapWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  alias Yap.{Builds, Explore, Trees}

  setup %{conn: conn} do
    scope = user_scope_fixture()
    %{scope: scope, anonymous: conn, conn: log_in_user(conn, scope.user)}
  end

  defp click(view, selector), do: view |> element(selector) |> render_click()
  defp choose(view, options), do: view |> form("#character-settings", options) |> render_change()

  test "changing seasons retires a generated preview without dropping the player's draft", %{scope: scope, conn: conn} do
    alias Yap.Stash.{Rollover, Season}
    ws = workspace(scope)
    {:ok, _} = Explore.change(scope, ws, {:spare, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/plan")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    run(view, mechanic: "all_hits", use_owned: "true")
    assert has_element?(view, "#save-character")
    assert has_element?(view, "#suggested-gear", "Owned")
    {:ok, change} = Rollover.preview(scope, Season.active(scope), {:start, "Dawn", :archive})
    {:ok, _} = Rollover.confirm(scope, change)
    refute has_element?(view, "#save-character")
    assert has_element?(view, "#character-stash", "Dawn")
    assert has_element?(view, "#item-rules-summary", "Solo self-found")
    assert has_element?(view, "#use_owned[checked]")
    assert has_element?(view, "#character-error", "fresh")
    assert length(Builds.list(scope)) == 1
  end

  defp run(view, options) do
    view |> form("#character-settings", options) |> render_submit()
    render_async(view, 8_000)
  end

  defp attribute(view, selector, name) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute(name)
    |> hd()
  end

  defp preview(view), do: attribute(view, "#route-map", "data-preview") |> JSON.decode!()

  test "a second tab changing the collection refreshes the SSF fallback before saving", ctx do
    ws = workspace(ctx.scope)
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    run(view, mechanic: "all_hits", use_owned: "true")
    assert has_element?(view, "#try-fallback")
    {:ok, ws} = Explore.change(ctx.scope, ws, {:spare, nil, item(dagger()), "main1", :current, "1"})
    click(view, "#try-fallback")
    render_async(view, 8_000)
    assert has_element?(view, "#suggested-gear", "Owned")
    view |> form("#save-character") |> render_submit()
    {"/builds/" <> id, _} = assert_redirect(view)
    {:ok, saved} = Explore.open(ctx.scope, id)
    assert saved.slots == %{"main1" => hd(Map.keys(ws.items))}
  end

  test "preference errors appear beside the skills search", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")

    for key <- ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount SkillGemViperStrike) do
      render_click(view, "add", %{"kind" => "skill", "key" => key})
    end

    assert has_element?(view, "#plan-preferences [role=alert]", "up to three")
    refute has_element?(view, "#character-settings [role=alert]")
    click(view, "#plan-requirements [phx-value-key='SkillGemRhoaMount']")
    refute has_element?(view, "#plan-preferences [role=alert]")
  end

  test "recovery restores one complete draft from either step and discards any stale preview", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, ascendancy: "Shadow1", level: "73", mechanic: "necrotic", use_owned: "true")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    render_click(view, "item-rule", %{"action" => "exclude", "item" => "unique:97"})
    render_click(view, "add", %{"kind" => "passive", "key" => "22050"})
    render_click(view, "add", %{"kind" => "skill", "key" => "SkillGemViperStrike"})
    render_click(view, "add", %{"kind" => "goal", "key" => "life_percent"})
    view |> form("#weight-life_percent", weight: %{life_percent: "8"}) |> render_change()
    assert has_element?(view, "#character-settings[phx-auto-recover=ignore]")
    assert has_element?(view, "#draft-recovery[phx-change=recover-draft] input[name=token]")
    token = attribute(view, "#draft-token", "value")
    run(view, [])
    assert has_element?(view, "#save-character")
    preview_token = attribute(view, "#draft-token", "value")

    for state <- [token, preview_token] do
      {:ok, recovered, _} = live(ctx.conn, ~p"/builds/plan")
      render_change(recovered, "recover-draft", %{"token" => state})
      assert has_element?(recovered, "select[name=ascendancy] option[selected]", "Assassin")
      assert has_element?(recovered, "#level[value='73']")
      assert has_element?(recovered, "#use_owned[checked]")
      assert has_element?(recovered, "#mechanic option[selected]", "Necrotic")
      assert has_element?(recovered, "#item-rules-summary", "Solo self-found · Plaguefinger · Excluded")
      assert has_element?(recovered, "#plan-requirements", "Viper Strike")
      assert has_element?(recovered, "#plan-requirements", "Lethal Venom")
      assert has_element?(recovered, "#weight-life_percent option[selected]", "8")
      refute has_element?(recovered, "#save-character")
    end

    for {conn, state} <- [
          {ctx.conn, token <> "invalid"},
          {log_in_user(ctx.anonymous, user_scope_fixture().user), token}
        ] do
      {:ok, recovered, _} = live(conn, ~p"/builds/plan")
      render_change(recovered, "recover-draft", %{"token" => state})
      refute has_element?(recovered, "#plan-requirements", "Lethal Venom")
      assert has_element?(recovered, "#item-rules-summary", "All items allowed")
      assert has_element?(recovered, "#character-error", "restore")
    end

    assert Builds.list(ctx.scope) == []
  end

  test "priority searches accept the same shorthand and word order as Routes", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")

    for {term, key} <- [{"ES", "shield_percent"}, {" dmg  ele ", "elemental_damage"}, {"hp", "life_percent"}] do
      view |> form("#plan-search", kind: "goal", query: term) |> render_change()
      assert has_element?(view, "#plan-matches [phx-value-key='#{key}']")
    end
  end

  test "an SSF fallback must satisfy all required items and companion types", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    view |> form("#item-search", query: "Plaguefinger") |> render_change()
    click(view, "#item-matches [phx-value-action=require]")
    run(view, mechanic: "all_hits")
    assert has_element?(view, "#drop-preview", "Plaguefinger")
    refute has_element?(view, "#try-fallback")
    refute has_element?(view, "#save-character")
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")

    for key <- ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount) do
      render_click(view, "add", %{"kind" => "skill", "key" => key})
    end

    run(view, mechanic: "three", ascendancy: "Huntress2")
    assert has_element?(view, "#drop-preview")
    refute has_element?(view, "#try-fallback")
    click(view, "#edit-character")
    click(view, "#plan-requirements [phx-value-key='SkillGemRhoaMount']")
    run(view, [])
    click(view, "#try-fallback")
    render_async(view, 8_000)
    assert has_element?(view, "#direction-title", "Two companions")
    assert has_element?(view, "#save-character")
    assert has_element?(view, "#suggested-skills", "Tame Beast")
    assert has_element?(view, "#suggested-skills [data-game-tip^='Tame Beast']", "Tame Beast")
    refute has_element?(view, "#suggested-gear", "Sylvan")
  end

  test "SSF distinguishes an owned copy above the target level from a missing drop", ctx do
    ws = workspace(ctx.scope)
    gloves = Map.put(item("unique:97"), "required_level", 90)
    {:ok, ws} = Explore.change(ctx.scope, ws, {:spare, nil, gloves, "gloves", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    run(view, level: "70", mechanic: "all_hits", use_owned: "true")
    assert has_element?(view, "#drop-preview", "Plaguefinger needs level 90")
    refute has_element?(view, "#save-character")
    refute render(view) =~ hd(Map.keys(ws.items))
    click(view, "#edit-character")
    run(view, level: "90")
    assert has_element?(view, "#save-character")
    assert has_element?(view, "#suggested-gear", "Owned")
    refute has_element?(view, "#drop-preview")
  end

  test "a pin that prevents changing class or Ascendancy restores the last valid selects", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, ascendancy: "Shadow1")
    render_click(view, "add", %{"kind" => "passive", "key" => "22050"})

    for settings <- [[class: "Huntress"], [ascendancy: "Shadow2"]] do
      previous = attribute(view, "select[name=class]", "id")
      choose(view, settings)
      assert has_element?(view, "#character-settings [role=alert]", "passive")
      refute attribute(view, "select[name=class]", "id") == previous
      assert has_element?(view, "select[name=class] option[selected]", "Shadow")
      assert has_element?(view, "select[name=ascendancy] option[selected]", "Assassin")
      assert has_element?(view, "#plan-requirements", "Lethal Venom")
    end

    click(view, "#plan-requirements [phx-value-key='22050']")
    choose(view, class: "Huntress")
    assert has_element?(view, "select[name=class] option[selected]", "Huntress")
    refute has_element?(view, "#character-error")
  end

  test "identical passive names remain reachable and allocated nodes can be inspected with a button", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    assert has_element?(view, "#plan-preferences[phx-mounted]")
    view |> form("#plan-search", kind: "passive", query: "Dexterity") |> render_change()
    refute has_element?(view, "#plan-matches [phx-value-key='57816']")
    click(view, "#plan-preferences [phx-value-dir=next]")
    click(view, "#plan-matches [phx-value-key='57816']")
    assert has_element?(view, "#plan-requirements", "#57816")
    run(view, mechanic: "all_hits")
    click(view, "#show-allocated")
    click(view, "#allocated-passives [phx-value-key='57816']")
    assert preview(view)["focus"] == "57816"
    assert has_element?(view, "#route-socket", "Dexterity")
  end

  test "late goal events neither reset a weight nor re-add a removed priority", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    add = %{"kind" => "goal", "key" => "life_percent"}
    weight = %{"weight" => %{"life_percent" => "9"}}
    render_click(view, "add", add)
    render_change(view, "weight", weight)
    render_click(view, "add", add)
    assert has_element?(view, "#weight-life_percent option[selected]", "9")
    render_click(view, "remove", add)
    render_change(view, "weight", weight)
    refute has_element?(view, "#weight-life_percent")
  end

  test "a stale preview is rejected even when the LiveView missed the inventory notification", ctx do
    ws = workspace(ctx.scope)
    {:ok, ws} = Explore.change(ctx.scope, ws, {:spare, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    run(view, use_owned: "true", mechanic: "all_hits")
    assert has_element?(view, "#suggested-gear", "Owned")
    inventory = Explore.Collection.load(ctx.scope, ws.plan)
    {:ok, _} = Explore.Collection.store(ctx.scope, %{inventory | items: %{}})
    view |> form("#save-character") |> render_submit()
    assert has_element?(view, "#character-error", "changed")
    click(view, "#edit-character")
    click(view, "#toggle-item-rules")
    view |> form("#item-search", query: "plaguefinger", kind: "unique") |> render_change()
    assert has_element?(view, "#item-matches", "Plaguefinger")
    refute has_element?(view, "#item-matches", "Owned")
  end

  test "a shortfall names the allowance and keeps other options usable", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    run(view, ascendancy: "Huntress2", mechanic: "two", level: "10", campaign: "0")
    assert has_element?(view, "#no-directions", "shared points")
    run(view, level: "90", mechanic: "", ascendancy_points: "0")
    assert has_element?(view, "#direction-title")
  end

  test "insufficient Ascendancy points render the missing cost", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, ascendancy: "Shadow1")
    view |> form("#plan-search", kind: "passive", query: "Lethal Venom") |> render_change()
    click(view, "#plan-matches [phx-value-key='22050']")
    run(view, mechanic: "necrotic", ascendancy_points: "0")
    assert has_element?(view, "#no-directions", "2 Ascendancy points")
  end

  test "a late exclusion cannot remove the next direction’s item", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    run(view, ascendancy: "Huntress2")
    original = view |> element("#exclude-off1") |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("button")
    token = original |> LazyHTML.attribute("phx-value-token") |> List.first()
    click(view, "#direction-1")
    assert has_element?(view, "#direction-title", "Three companions")
    render_click(view, "exclude", %{"slot" => "off1", "token" => token})
    render_async(view, 8_000)
    assert has_element?(view, "#direction-title", "Three companions")
    click(view, "#edit-character")
    assert has_element?(view, "#item-rules-summary", "All items allowed")
  end

  test "only signed in players can plan, with the selected class and revision", ctx do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(ctx.anonymous, ~p"/builds/plan")
    {:ok, guest, _} = live(ctx.anonymous, ~p"/builds")
    refute has_element?(guest, "#plan-character")
    {:ok, library, _} = live(ctx.conn, ~p"/builds")
    assert has_element?(library, "#plan-character[href='/builds/plan']")
    {:ok, picker, _} = live(ctx.conn, ~p"/")
    click(picker, "#class-huntress")
    path = attribute(picker, "#plan-selected-class", "href")
    assert path =~ "class=Huntress"
    {:ok, view, _} = live(ctx.conn, path)
    assert has_element?(view, "#class option[selected]", "Huntress")
    revision = List.last(Trees.versions()).revision
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?#{[revision: revision]}")
    assert has_element?(view, "#character-planner", "1.0.0c")
    assert {:error, {:redirect, %{to: "/builds"}}} = live(ctx.conn, ~p"/builds/plan?class=missing")
  end

  test "compare, inspect and save the exact current preview without any catalogue inventory", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    run(view, ascendancy: "Shadow1")
    assert has_element?(view, "#direction-0[aria-pressed=true]", "Stacking poison")
    assert has_element?(view, "#direction-2", "Necrotic poison")
    assert has_element?(view, "#direction-3", "Whirling Blades")
    assert has_element?(view, "#direction-3 strong [data-game-tip^='Whirling Blades']", "Whirling Blades")
    assert has_element?(view, "#character-ascendancy", "Dark Fortune")
    assert has_element?(view, "#character-budget", "8 / 8 Ascendancy")
    refute has_element?(view, "#open-ascendancy")
    physical = preview(view)
    assert Enum.sort(Map.keys(physical["plan"])) -- ~w(allocated ascendancy sets) == []
    old_name = attribute(view, "#character-name", "name")
    click(view, "#direction-1")
    assert has_element?(view, "#suggested-skills", "Deadly Poison")
    assert has_element?(view, "#suggested-gear", "Plaguefinger")
    assert has_element?(view, "#suggested-gear", "Gauze Wraps · Level 4")
    assert has_element?(view, "#character-source", "Plaguefinger")
    assert preview(view)["plan"]["allocated"] != physical["plan"]["allocated"]
    render_click(view, "inspect", %{"key" => "10364"})
    assert has_element?(view, "#route-socket", "Attack Damage")
    assert preview(view)["selected"] == "10364"
    click(view, "#route-socket button")
    assert is_nil(preview(view)["selected"])
    render_submit(view, "save", Plug.Conn.Query.decode(old_name <> "=Stale"))
    assert has_element?(view, "#character-error", "changed")
    assert Builds.list(ctx.scope) == []
    tree = preview(view)["plan"]
    view |> form("#save-character") |> render_submit()
    {"/builds/" <> id, _} = assert_redirect(view)
    assert {:ok, ws} = Explore.open(ctx.scope, id)
    assert ws.plan["allocated"] == tree["allocated"]
    assert ws.plan["gear"]["gloves"]["item"] == "unique:97"
    assert ws.items == %{}
  end

  test "an exclusion replans without dropping a hard mechanic and lets the player choose an alternative", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    run(view, ascendancy: "Shadow1", mechanic: "all_hits")
    click(view, "#exclude-gloves")
    render_async(view, 8_000)
    refute has_element?(view, "#save-character")
    assert has_element?(view, "#no-directions", "Plaguefinger is excluded")
    click(view, "#try-fallback")
    render_async(view, 8_000)
    assert has_element?(view, "#direction-title", "Stacking poison")
    refute has_element?(view, "#suggested-gear", "Plaguefinger")
    click(view, "#edit-character")
    assert has_element?(view, "#mechanic option[selected]", "Stack ordinary")
    click(view, "#toggle-item-rules")
    assert has_element?(view, "#applied-items", "Plaguefinger")
    assert Builds.list(ctx.scope) == []
  end

  test "Huntress can opt into a real sceptre, otherwise SSF can only preview the drop", ctx do
    ws = workspace(ctx.scope)
    {:ok, ws} = Explore.change(ctx.scope, ws, {:spare, nil, item("unique:443"), "main1", :current, "1"})
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, class: "Huntress")
    click(view, "#toggle-item-rules")
    click(view, "#item-rules [phx-value-action=ssf]")
    run(view, ascendancy: "Huntress2", mechanic: "three")
    assert has_element?(view, "#drop-preview", "SSF")
    assert has_element?(view, "#reservation-check", "Spirit")
    refute has_element?(view, "#save-character")
    click(view, "#edit-character")
    run(view, use_owned: "true")
    assert has_element?(view, "#suggested-gear", "Owned")
    refute render(view) =~ hd(Map.keys(ws.items))
    assert has_element?(view, "#save-character")
    view |> form("#save-character") |> render_submit()
    {"/builds/" <> id, _} = assert_redirect(view)
    {:ok, saved} = Explore.open(ctx.scope, id)
    assert saved.slots == %{"off1" => hd(Map.keys(ws.items))}
    assert saved.availability.mode == :ssf
    assert saved.plan["ascendancy"] == "Huntress2"
  end

  test "skills, passive effects and priorities are searchable, editable and retained across planning", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, ascendancy: "Shadow1")

    for {kind, term, key} <- [
          {"skill", "viper strike", "SkillGemViperStrike"},
          {"passive", "Lethal Venom", "22050"},
          {"goal", "life", "life_percent"}
        ] do
      view |> form("#plan-search", kind: kind, query: term) |> render_change()
      click(view, "#plan-matches [phx-value-key='#{key}']")
      assert has_element?(view, "#plan-requirements [phx-value-key='#{key}']")
    end

    view |> form("#weight-life_percent", weight: %{life_percent: "8"}) |> render_change()
    run(view, mechanic: "necrotic")
    assert "22050" in preview(view)["required"]
    assert has_element?(view, "#route-controls details", "8 / 10")
    click(view, "#edit-character")
    assert has_element?(view, "#plan-requirements", "Viper Strike")
    assert has_element?(view, "#weight-life_percent option[selected]", "8")
    click(view, "#plan-requirements [phx-value-key='22050']")
    refute has_element?(view, "#plan-requirements", "Lethal Venom")
  end

  test "choose a Twister encounter, recover the draft and save the complete rotation", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    assert has_element?(view, "#mechanic optgroup[label='Skill sequences'] option", "Twister")
    assert has_element?(view, "#mechanic optgroup[label='Mechanics'] option[value='all_hits']")
    choose(view, mechanic: "skill:twister", scenario: "boss")
    token = attribute(view, "#draft-token", "value")
    {:ok, restored, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    render_change(restored, "recover-draft", %{"token" => token})
    assert has_element?(restored, "#mechanic option[selected]", "Twister")
    assert has_element?(restored, "#scenario option[selected]", "Boss without adds")
    run(restored, [])
    assert has_element?(restored, "#direction-2", "Ignited Ground")
    click(restored, "#direction-2")
    assert has_element?(restored, "#character-sequence", "Boss without adds")
    assert has_element?(restored, "#character-sequence li:first-child", "Combat Frenzy")
    assert has_element?(restored, "#character-sequence li:last-child", "Prolonged Duration")
    assert has_element?(restored, "#character-sequence", "30 Spirit")
    assert has_element?(restored, "#character-sequence", "Pin needs")
    assert has_element?(restored, "#suggested-skills", "Catalysing Elements")
    refute has_element?(restored, "#route-controls", "interactions are unverified")
    restored |> form("#save-character") |> render_submit()
    {"/builds/" <> id, _} = assert_redirect(restored)
    plan = Builds.load(ctx.scope, id)
    assert length(plan["skills"]) == 4
    assert plan["notes"] =~ "4. Twister"
    assert plan["notes"] =~ "Boss without adds"
  end

  test "the bow's granted skill is inspectable in the suggested direction", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Ranger")
    click(view, "#toggle-item-rules")
    render_click(view, "item-rule", %{"action" => "require", "item" => "unique:470"})
    render_click(view, "add", %{"kind" => "skill", "key" => "SkillGemIceShot"})
    run(view, ascendancy: "Ranger1")
    assert has_element?(view, "#direction-0", "Blazing Vortex")
    assert has_element?(view, "#direction-0 [data-game-tip^='Blazing Vortex'][data-game-tip*='Fire a skyward shot']")
  end

  test "a boss plan omits on-kill variants and still offers both rod and arrow", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Ranger")
    run(view, mechanic: "skill:lightning_arrow", scenario: "boss")
    assert has_element?(view, "#direction-0", "Chain to a rod")
    assert has_element?(view, "#direction-1", "Arrow alone")
    refute has_element?(view, "#direction-2")
    assert has_element?(view, "#character-sequence li:first-child", "Lightning Rod")
    click(view, "#direction-1")
    refute has_element?(view, "#suggested-skills", "Lightning Rod")
    assert has_element?(view, "#character-sequence", "Elemental Armament")
  end

  test "recovery applies current defaults to an in-flight draft without the encounter fields", ctx do
    {:ok, draft} = Yap.Explore.CharacterPlan.Draft.open(ctx.scope, "Shadow")
    saved = Map.drop(%{draft | level: 71, mechanic: :stack}, [:synergy, :scenario])
    token = Phoenix.Token.encrypt(YapWeb.Endpoint, "character-draft", saved)
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    render_change(view, "recover-draft", %{"token" => token})
    assert has_element?(view, "#level[value='71']")
    assert has_element?(view, "#mechanic option[selected][value='stack']")
    assert has_element?(view, "#scenario option[selected]", "Packs")
  end

  test "grant search pins a provider with its real choice and no player gem", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    view |> form("#plan-search", kind: "skill", query: "into the shadows") |> render_change()
    assert has_element?(view, "#plan-matches .options button", "Deflect")
    refute has_element?(view, "#mechanic option[value='grant:Shadow1:11312']")
    click(view, "#plan-matches [phx-value-key='grant:Shadow1:11312'][phx-value-option='176']")
    assert has_element?(view, "#plan-requirements [phx-value-key='11312']")
    assert has_element?(view, "#mechanic option[value='grant:Shadow1:11312']")
    run(view, mechanic: "grant:Shadow1:11312")
    assert preview(view)["plan"]["allocated"]["11312"] == "176"
    refute has_element?(view, "#suggested-skills", "Into the Shadows")
  end

  test "Dreamer's Wrath finds the Herald provider and the preview explains its living target use", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Monk")
    choose(view, ascendancy: "Monk3")
    view |> form("#plan-search", kind: "passive", query: "Dreamer's Wrath") |> render_change()
    assert has_element?(view, "#plan-matches [phx-value-key='34817']")
    assert has_element?(view, "#plan-matches strong", "Herald of the Dreamer")

    view |> form("#plan-search", kind: "skill", query: "dreamer’s wrath") |> render_change()
    selector = "#plan-matches [phx-value-key='grant:Monk3:34817']"
    assert has_element?(view, "#plan-matches strong", "Herald of Chayula")
    assert has_element?(view, "#plan-matches", "Dreamer's Wrath")
    click(view, selector)
    assert has_element?(view, "#plan-requirements [phx-value-key='34817']")
    run(view, mechanic: "grant:Monk3:34817")
    assert preview(view)["plan"]["allocated"]["34817"]
    refute has_element?(view, "#suggested-skills", "Dreamer's Wrath")
    render_click(view, "inspect", %{"key" => "34817"})
    assert has_element?(view, "#route-socket .grant", "inflict Decay")
    assert has_element?(view, "#route-socket .related strong", "Dreamer's Wrath")
    assert has_element?(view, "#route-socket .related p", "on a living target")
    refute has_element?(view, "#route-socket .related p", "[Decay]")
    assert Builds.list(ctx.scope) == []
  end

  test "Knight plans a companion attack without giving its weapon or skill to the player", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Duelist")
    choose(view, mechanic: "grant:Duelist2:52006")
    assert has_element?(view, "#ascendancy option[selected]", "Knight")
    assert has_element?(view, "#mechanic option[selected][data-game-tip*='Summon Squire']")
    assert has_element?(view, "#mechanic option[data-game-tip^='Viper Strike']", "Viper Strike")
    assert has_element?(view, "#squire_skill option[data-game-tip^='Rolling Slam']", "Rolling Slam")
    run(view, squire_skill: "SkillGemRollingSlam")
    assert has_element?(view, "#squire-target strong[data-game-tip*='Summon Squire']")
    assert has_element?(view, "#squire-target [data-game-tip^='Rolling Slam']", "Rolling Slam")
    assert has_element?(view, "#squire-target", "Mace")
    assert has_element?(view, "#combat-check", "uses the proposed gear")
    assert has_element?(view, "#check-squire", "20% more companion damage")
    click(view, "#combat-character-open")
    assert has_element?(view, "#combat-character-dialog [data-game-tip^='Rolling Slam']", "Squire · Rolling Slam")
    view |> form("#combat-character-form", combat: %{ally: "120", uptime: "25"}) |> render_submit()
    assert has_element?(view, "#combat-character-dialog", "3000 damage")
    view |> with_target("#combat-character") |> render_click("dismiss", %{})
    click(view, "#combat-boss")
    assert has_element?(view, "#check-valour", "Ready at")
    view |> form("#combat-inputs-boss-0", used: "0", strikes: "0") |> render_change()
    assert has_element?(view, "#check-squire", "0% more companion damage")
    assert has_element?(view, "#check-valour", "0 waves")
    assert has_element?(view, "#suggested-skills", "Charged Slash")
    refute has_element?(view, "#suggested-skills", "Rolling Slam")
    click(view, "#character-ascendancy [phx-value-key='52006']")
    assert has_element?(view, "#route-socket", "Esteemed Mentor")
    click(view, "#edit-character")
    assert has_element?(view, "#squire_skill option[selected]", "Rolling Slam")
    choose(view, ascendancy: "Duelist1")
    refute has_element?(view, "#squire_skill")
    refute has_element?(view, "#mechanic option[value='grant:Duelist2:52006']")
  end

  test "the Ritual unlock is explicit and the granted attack needs no fake skill row", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    choose(view, mechanic: "grant:Huntress3:38813")
    assert has_element?(view, "#ritual_unlocked")
    run(view, [])
    assert has_element?(view, "#no-directions", "Ritual unlock")
    run(view, ritual_unlocked: "true")
    assert has_element?(view, "#character-ascendancy", "Devotion to the King")
    refute has_element?(view, "#suggested-skills")
  end

  test "a generated sequence distinguishes requested skills from suggested skills", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    render_click(view, "add", %{"kind" => "skill", "key" => "SkillGemExplosiveSpear"})
    run(view, mechanic: "skill:twister")
    assert has_element?(view, "#character-sequence", "Combat Frenzy")
    assert has_element?(view, "#suggested-skills li > div:first-child", "Explosive Spear · Required")
    refute has_element?(view, "#suggested-skills li > div:first-child", "Combat Frenzy · Required")
  end

  test "a generated draft can change encounter without changing or saving the proposed tree", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, mechanic: "skill:blades")
    run(view, [])
    assert has_element?(view, "#direction-1 strong [data-game-tip^='Eclipse']", "Eclipse")
    refute has_element?(view, "#direction-0 strong [data-game-tip^='Eclipse']")
    click(view, "#direction-1")
    assert has_element?(view, "#check-eclipse", "Ready at")
    assert has_element?(view, "#combat-packs[aria-pressed=true]")
    click(view, "#combat-opening")
    assert has_element?(view, "#check-eclipse", "0 of 100 Glory")
    refute has_element?(view, "#combat-assumptions")
    click(view, "#combat-boss")
    assert has_element?(view, "#check-bloodstalker", "No Prey kills")
    refute has_element?(view, "#combat-kills")
    view |> form("#combat-inputs-boss-0", critical: "0", ambush: "0") |> render_change()
    assert has_element?(view, "#check-eclipse", "no Eclipse")
    view |> form("#combat-inputs-boss-0", ward: "1") |> render_change()
    assert has_element?(view, "#check-kalguur", "No verified provider")
    click(view, "#combat-reset")
    refute has_element?(view, "#check-kalguur")
    assert has_element?(view, "#combat-inputs-boss-1 #combat-critical[value='2']")
    assert has_element?(view, "#character-sequence", "How to play · Packs")
    click(view, "#direction-0")
    refute has_element?(view, "#check-eclipse")
    assert has_element?(view, "#combat-packs[aria-pressed=true]")
  end

  test "skill search accepts the passive label as well as the scaling name", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Warrior")

    for term <- ["Fire Spell on Hit", "Fire Spell on Melee Hit"] do
      view |> form("#plan-search", kind: "skill", query: term) |> render_change()
      assert has_element?(view, "#plan-matches [phx-value-key='grant:Warrior3:22541']")
      assert has_element?(view, "#plan-matches", "Heat of the Forge")
    end
  end

  test "a variant grant is searchable by its follow-up and pins only the matching choice", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Shadow")

    for term <- ["Fragments of the Past", "Ice Fragments"] do
      view |> form("#plan-search", kind: "skill", query: term) |> render_change()
      assert has_element?(view, "#plan-matches", "Ice Fragments")
      assert has_element?(view, "#plan-matches", "Fragments Of The Past")
      assert has_element?(view, "#plan-matches [phx-value-option='53928']")
      refute has_element?(view, "#plan-matches [phx-value-option='53147']")
    end

    click(view, "#plan-matches [phx-value-option='53928']")
    assert has_element?(view, "#plan-requirements [phx-value-key='15622']")
    assert has_element?(view, "#plan-requirements", "Fragments Of The Past")
    refute has_element?(view, "#mechanic option[value='grant:Shadow2:15622']")
    refute has_element?(view, "#plan-requirements [phx-value-kind='skill']")
    view |> form("#plan-search", kind: "skill", query: "Leylines") |> render_change()
    refute has_element?(view, "#plan-matches", "Added")
  end
end
