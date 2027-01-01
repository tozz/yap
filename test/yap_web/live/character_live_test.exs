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

  defp choose(view, options) do
    {focus, settings} = Keyword.pop(options, :focus)
    view |> form("#character-settings", settings) |> render_change()

    case focus do
      nil ->
        :ok

      "" ->
        click(view, "#plan-requirements [phx-value-kind=focus]")

      key ->
        search_focus(view, key)
        click(view, "#plan-matches [phx-value-kind=focus][phx-value-key='#{key}']")
    end
  end

  defp search_focus(view, key) do
    query =
      case key do
        "skill:" <> id -> Yap.Calculations.Synergies.Recipes.label(Yap.Calculations.Synergies.Recipes.parse(id))
        "grant:Shadow1:11312" -> "Into the Shadows"
        "grant:Duelist2:52006" -> "Summon Squire"
        "grant:Huntress3:38813" -> "Queen's Procession"
        "grant:Monk3:34817" -> "Dreamer’s Wrath"
        "all_hits" -> "Plaguefinger"
        _ -> Yap.Calculations.Mechanics.label(Yap.Calculations.Mechanics.parse(key))
      end

    view |> form("#plan-search", kind: "focus", query: query) |> render_change()
  end

  test "changing seasons retires a generated preview without dropping the player's draft", %{scope: scope, conn: conn} do
    alias Yap.Stash.{Rollover, Season}
    ws = workspace(scope)
    {:ok, _} = Explore.change(scope, ws, {:spare, nil, item("unique:97"), "gloves", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/plan")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    run(view, ascendancy: "Shadow1", style: "melee", focus: "all_hits", use_owned: "true")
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
    choose(view, options)
    view |> form("#character-settings") |> render_submit()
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

  test "a full Ascendancy budget can still have unconfirmed notable effects", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/builds/plan")
    run(view, ascendancy: "Shadow1", style: "traps", scenario: "boss")
    assert has_element?(view, "#character-budget", "8 / 8 Ascendancy")
    assert has_element?(view, "#character-ascendancy summary", "Unconfirmed effects")
    assert has_element?(view, "#character-ascendancy .hint", "Conditional")
  end

  test "a second tab changing the collection refreshes the SSF fallback before saving", ctx do
    ws = workspace(ctx.scope)
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    run(view, ascendancy: "Shadow1", style: "melee", focus: "all_hits", use_owned: "true")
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
    choose(view, ascendancy: "Shadow1", style: "melee", level: "73", focus: "necrotic", use_owned: "true")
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
      assert has_element?(recovered, "#focus-label", "Necrotic")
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
    run(view, ascendancy: "Shadow1", style: "melee", focus: "all_hits")
    assert has_element?(view, "#drop-preview", "Plaguefinger")
    refute has_element?(view, "#try-fallback")
    refute has_element?(view, "#save-character")
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")

    for key <- ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount) do
      render_click(view, "add", %{"kind" => "skill", "key" => key})
    end

    run(view, focus: "three", ascendancy: "Huntress2", style: "summons")
    assert has_element?(view, "#drop-preview")
    refute has_element?(view, "#try-fallback")
    click(view, "#edit-character")
    click(view, "#plan-requirements [phx-value-key='SkillGemRhoaMount']")
    run(view, [])
    click(view, "#try-fallback")
    render_async(view, 8_000)
    assert has_element?(view, "#direction-title", "Two companions")
    assert has_element?(view, "#save-character")
    %{id: id} = Yap.Explore.CharacterPlan.Searches.latest(ctx.scope)
    {:ok, resumed, _} = live(ctx.conn, ~p"/builds/plan?#{[search: id]}")
    assert has_element?(resumed, "#direction-title", "Two companions")
    assert has_element?(resumed, "#save-character")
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
    run(view, ascendancy: "Shadow1", style: "melee", level: "70", focus: "all_hits", use_owned: "true")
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
    run(view, ascendancy: "Shadow1", style: "melee", focus: "all_hits")
    click(view, "#show-allocated")
    click(view, "#allocated-passive-57816[phx-value-key='57816']")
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
    run(view, ascendancy: "Shadow1", style: "melee", use_owned: "true", focus: "all_hits")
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
    run(view, style: "summons", ascendancy: "Huntress2", focus: "two", level: "10", campaign: "0")
    assert has_element?(view, "#no-directions", "shared points")
    run(view, level: "90", focus: "", ascendancy_points: "0")
    assert has_element?(view, "#direction-title")
  end

  test "insufficient Ascendancy points render the missing cost", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, ascendancy: "Shadow1")
    view |> form("#plan-search", kind: "passive", query: "Lethal Venom") |> render_change()
    click(view, "#plan-matches [phx-value-key='22050']")
    run(view, style: "melee", focus: "necrotic", ascendancy_points: "0")
    assert has_element?(view, "#no-directions", "2 Ascendancy points")
  end

  test "changing the source of Giant’s Blood compares the requirements and explains the projected damage", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    run(view, style: "summons", ascendancy: "Huntress2")
    assert has_element?(view, "#companion-weapon summary", "+312 average added damage (projected)")
    assert has_element?(view, "#companion-weapon", "The Mórrigan's Balance")
    assert has_element?(view, "#companion-weapon", "minimum rolls, no quality")
    assert has_element?(view, "#companion-weapon", "249.6–374.4 physical")
    assert has_element?(view, "#companion-weapon", "50–100% increased companion damage")
    assert has_element?(view, "#companion-weapon", "waive main-hand Strength")
    assert has_element?(view, "#fight-heading", "Armour Breaker")
    assert has_element?(view, "#fight-costs", "Known reservations use 114 Spirit")
    assert has_element?(view, "#fight-sources-normal", "Need 54 more Spirit")
    refute has_element?(view, "#fight-sources-normal [data-source]")
    assert has_element?(view, "#fight-replay", "change Available Spirit under Adjust assumptions")
    view |> form("#combat-inputs-packs-0", spirit: "500") |> render_change()
    refute has_element?(view, "#fight-normal .limit", "Spirit")
    refute has_element?(view, "#fight-replay", "change Available Spirit")

    assert has_element?(
             view,
             "#fight-replay",
             "Check the actual reservation costs in game"
           )

    assert has_element?(view, "#fight-sources-normal [data-source=wolves]", "Wolf Pack")
    assert has_element?(view, "#fight-sources-normal [data-actor=wolves]", "Added damage only")
    refute has_element?(view, "#fight-sources-normal [data-source=beast]")
    view |> form("#combat-inputs-packs-0", spirit: "500", beast_spirit: "32", beast_base: "40") |> render_change()
    assert has_element?(view, "#fight-sources-normal [data-source=beast]")
    refute has_element?(view, "#fight-sources-normal", "Check the reservation")
    view |> element("#compare-versions button", "Giant’s Blood on tree") |> render_click()
    assert has_element?(view, "#version-changes", "Main-hand Strength required · 0 → 324")
    assert has_element?(view, "#version-changes", "Strength from known sources")
    assert has_element?(view, "#version-changes", "Life from known sources")
    refute has_element?(view, "#version-changes", "Average added per attack")
    assert has_element?(view, "#companion-weapon", "requires 324 Strength")
    refute has_element?(view, "#companion-weapon", "waive main-hand Strength")
  end

  test "a captured beast uses its entered price and warns when another version changes reservation bonuses", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    run(view, style: "summons", ascendancy: "Huntress2", spirit: "240", beast_spirit: "50", target_armour: "1800")

    assert has_element?(view, "#reservation-check p", "50 Spirit as entered")
    assert has_element?(view, "#reservation-check p", "60 base Spirit · 43 in this plan")
    assert has_element?(view, "#fight-sources-normal", "164 of 240 Spirit")
    view |> element("#compare-versions button", "Giant’s Blood on tree") |> render_click()
    assert has_element?(view, "#version-changes", "Check your beast’s Spirit cost on each tree")
    assert has_element?(view, "#reservation-check p", "50 Spirit as entered")
    assert has_element?(view, "#reservation-check p", "60 base Spirit · 46 in this plan")
    refute has_element?(view, "#version-combat")
  end

  test "versions using the same three required items distinguish the player attack", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    click(view, "#toggle-item-rules")

    for query <- ["Treefingers", "Sylvan's Effigy", "The Hammer of Faith"] do
      view |> form("#item-search", query: query) |> render_change()
      click(view, "#item-matches [phx-value-action=require]")
    end

    run(view, style: "summons", ascendancy: "Huntress2")
    assert has_element?(view, "#compare-versions button", "Treefingers · Armour Breaker")
    assert has_element?(view, "#compare-versions button", "Treefingers · Boneshatter")
    view |> element("#compare-versions button", "Treefingers · Boneshatter") |> render_click()
    assert has_element?(view, "#suggested-skills", "Boneshatter")
  end

  test "a late exclusion cannot remove the next direction’s item", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    run(view, style: "summons", ascendancy: "Huntress2")
    original = view |> element("#exclude-off1") |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("button")
    token = original |> LazyHTML.attribute("phx-value-token") |> List.first()
    view |> element("#compare-versions button", "Giant’s Blood on tree") |> render_click()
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
    choose(view, ascendancy: "Shadow1", style: "melee")
    run(view, weapon: "dagger")
    assert has_element?(view, ".directions > button:nth-child(4)")
    refute has_element?(view, ".directions > button:nth-child(5)")
    assert has_element?(view, "#compare-versions button", "Necrotic poison")
    view |> element("#compare-versions button", "Stacking poison") |> render_click()
    assert has_element?(view, ".directions > button[aria-pressed=true]", "Stacking poison")

    assert has_element?(
             view,
             ".directions > button strong [data-game-tip^='Blade of Night']",
             "Blade of Night"
           )

    refute has_element?(view, ".directions", "Whirling Blades")
    assert has_element?(view, "#character-ascendancy", "Dark Fortune")
    assert has_element?(view, "#character-ascendancy summary", "Why these passives?")
    assert has_element?(view, "#character-budget", "8 / 8 Ascendancy")
    refute has_element?(view, "#open-ascendancy")
    physical = preview(view)
    assert Enum.sort(Map.keys(physical["plan"])) -- ~w(allocated ascendancy sets) == []
    old_name = attribute(view, "#character-name", "name")
    view |> element("#compare-versions button", "Elemental poison") |> render_click()
    assert has_element?(view, "#version-changes", "Adds Plaguefinger")
    assert has_element?(view, "#suggested-skills", "Deadly Poison")
    assert has_element?(view, "#suggested-gear", "Plaguefinger")
    assert has_element?(view, "#suggested-gear", "Gauze Wraps · Level 4")
    assert has_element?(view, "#character-source", "Plaguefinger")
    click(view, "#combat-character-open")
    assert has_element?(view, "#combat-character-dialog", "Projected with an unmodified")
    assert has_element?(view, "#combat-character-dialog", "Minimum increased attack speed")
    refute has_element?(view, "#combat-character-dialog", "Check speed rolls")
    assert attribute(view, "#combat-character-attack_ms", "value") |> String.to_integer() > 0
    view |> form("#combat-character-form", combat: %{attack_ms: "420"}) |> render_submit()
    assert has_element?(view, "#combat-character-attack_ms[value='420']")
    refute has_element?(view, "#combat-character-dialog", "Check speed rolls")
    view |> with_target("#combat-character") |> render_click("dismiss", %{})
    assert preview(view)["plan"]["allocated"] != physical["plan"]["allocated"]
    id = preview(view)["direction"]
    render_click(view, "inspect", %{"key" => "10364", "id" => physical["direction"], "set" => "1"})
    render_click(view, "allocated", %{"id" => physical["direction"], "set" => "1"})
    refute has_element?(view, "#route-socket")
    refute has_element?(view, "#allocated-passives")
    render_click(view, "inspect", %{"key" => "10364", "id" => id, "set" => "1"})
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
    run(view, ascendancy: "Shadow1", style: "melee", focus: "all_hits")
    click(view, "#exclude-gloves")
    render_async(view, 8_000)
    refute has_element?(view, "#save-character")
    assert has_element?(view, "#no-directions", "Plaguefinger is excluded")
    click(view, "#try-fallback")
    render_async(view, 8_000)
    assert has_element?(view, "#direction-title", "Stacking poison")
    refute has_element?(view, "#suggested-gear", "Plaguefinger")
    click(view, "#edit-character")
    assert has_element?(view, "#focus-label", "Stack ordinary")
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
    run(view, style: "summons", ascendancy: "Huntress2", focus: "three")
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
    run(view, style: "melee", focus: "necrotic")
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
    refute has_element?(view, "#mechanic")
    search_focus(view, "all_hits")
    assert has_element?(view, "#plan-matches [phx-value-key='all_hits']")
    choose(view, ascendancy: "Huntress1", style: "ranged", focus: "skill:twister", scenario: "boss")
    token = attribute(view, "#draft-token", "value")
    {:ok, restored, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    render_change(restored, "recover-draft", %{"token" => token})
    assert has_element?(restored, "#focus-label", "Twister")
    assert has_element?(restored, "#scenario option[selected]", "Boss without adds")
    run(restored, [])
    assert has_element?(restored, ".directions > button:nth-child(3)", "Ignited Ground")
    click(restored, ".directions > button:nth-child(3)")
    assert has_element?(restored, "#character-sequence", "Boss without adds")
    assert has_element?(restored, "#character-sequence li:first-child", "Combat Frenzy")
    assert has_element?(restored, "#character-sequence li:last-child", "Prolonged Duration")
    assert has_element?(restored, "#character-sequence .evidence", "60 Spirit in this plan")
    assert has_element?(restored, "#fight-costs", "Known reservations use 60 Spirit")
    assert has_element?(restored, "#character-sequence", "Pin needs")
    assert has_element?(restored, "#suggested-skills", "Catalysing Elements")
    refute has_element?(restored, "#route-controls", "interactions are unverified")
    restored |> form("#save-character") |> render_submit()
    {"/builds/" <> id, _} = assert_redirect(restored)
    plan = Builds.load(ctx.scope, id)

    assert Enum.map(plan["skills"], & &1["id"]) ==
             ~w(SkillGemTwister SkillGemCombatFrenzy SkillGemWhirlingSlash SkillGemExplosiveSpear
                SkillGemElementalWeakness SkillGemWindDancer)

    assert plan["notes"] =~ "4. Twister"
    assert plan["notes"] =~ "Boss without adds"
  end

  test "the bow's granted skill is inspectable in the suggested direction", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Ranger")
    click(view, "#toggle-item-rules")
    render_click(view, "item-rule", %{"action" => "require", "item" => "unique:470"})
    render_click(view, "add", %{"kind" => "skill", "key" => "SkillGemIceShot"})
    run(view, ascendancy: "Ranger1", style: "ranged")
    assert has_element?(view, ".directions > button:nth-child(1)", "Blazing Vortex")

    assert has_element?(
             view,
             ".directions > button:nth-child(1) [data-game-tip^='Blazing Vortex'][data-game-tip*='Fire a skyward shot']"
           )
  end

  test "a boss plan omits on-kill variants and still offers both rod and arrow", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Ranger")
    run(view, ascendancy: "Ranger1", style: "ranged", focus: "skill:lightning_arrow", scenario: "boss")
    assert has_element?(view, ".directions > button:nth-child(1)", "Chain to a rod")
    assert has_element?(view, ".directions > button:nth-child(2)", "Arrow alone")
    # Field variants are also available without kills. The Herald
    # opener is still restricted to packs.
    refute has_element?(view, ".directions > button", "Herald on kill")
    assert has_element?(view, ".directions > button", "Chain to a rod · Tornado Shot")
    assert has_element?(view, "#character-sequence li:first-child", "Mirage Deadeye")
    assert has_element?(view, "#character-sequence li:nth-child(2)", "Lightning Rod")
    assert has_element?(view, "#character-sequence li:last-child", "Lightning Arrow")
    click(view, ".directions > button:nth-child(2)")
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
    assert has_element?(view, "#focus-label", "Stack ordinary")
    assert has_element?(view, "#scenario option[selected]", "Packs")
  end

  test "grant search pins a provider with its real choice and no player gem", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, ascendancy: "Shadow1", style: "ranged")
    search_focus(view, "grant:Shadow1:11312")
    refute has_element?(view, "#plan-matches [phx-value-key='grant:Shadow1:11312']")
    view |> form("#plan-search", kind: "skill", query: "into the shadows") |> render_change()
    assert has_element?(view, "#plan-matches .options button", "Deflect")
    click(view, "#plan-matches [phx-value-key='grant:Shadow1:11312'][phx-value-option='176']")
    assert has_element?(view, "#plan-requirements [phx-value-key='11312']")
    search_focus(view, "grant:Shadow1:11312")
    assert has_element?(view, "#plan-matches [phx-value-key='grant:Shadow1:11312']")
    run(view, focus: "grant:Shadow1:11312")
    assert preview(view)["plan"]["allocated"]["11312"] == "176"
    refute has_element?(view, "#suggested-skills", "Into the Shadows")
  end

  test "Dreamer's Wrath finds the Herald provider and the preview explains its living target use", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Monk")
    choose(view, ascendancy: "Monk3", style: "hybrid")
    view |> form("#plan-search", kind: "passive", query: "Dreamer's Wrath") |> render_change()
    assert has_element?(view, "#plan-matches [phx-value-key='34817']")
    assert has_element?(view, "#plan-matches strong", "Herald of the Dreamer")

    view |> form("#plan-search", kind: "skill", query: "dreamer’s wrath") |> render_change()
    selector = "#plan-matches [phx-value-key='grant:Monk3:34817']"
    assert has_element?(view, "#plan-matches strong", "Herald of Chayula")
    assert has_element?(view, "#plan-matches", "Dreamer's Wrath")
    click(view, selector)
    assert has_element?(view, "#plan-requirements [phx-value-key='34817']")
    run(view, focus: "grant:Monk3:34817")
    assert preview(view)["plan"]["allocated"]["34817"]
    refute has_element?(view, "#suggested-skills", "Dreamer's Wrath")
    assert has_element?(view, "#character-composition", "verified notables")
    assert has_element?(view, "#route-controls .hint", "reserve more Spirit")
    assert has_element?(view, "#suggested-skills li:first-child .count", "5/5 sockets")
    assert has_element?(view, "#suggested-skills li:first-child strong[data-game-tip]")
    assert has_element?(view, "#suggested-skills .sockets [data-game-tip]")
    render_click(view, "inspect", %{"key" => "34817", "id" => preview(view)["direction"], "set" => "1"})
    assert has_element?(view, "#route-socket .grant", "inflict Decay")
    assert has_element?(view, "#route-socket .related strong", "Dreamer's Wrath")
    assert has_element?(view, "#route-socket .related p", "on a living target")
    refute has_element?(view, "#route-socket .related p", "[Decay]")
    assert Builds.list(ctx.scope) == []
  end

  test "the support allowance reopens with the search and applies to each skill", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Monk")
    assert has_element?(view, "#support_limit option[selected]", "5")
    run(view, ascendancy: "Monk3", style: "melee", focus: "grant:Monk3:34817", support_limit: "3")
    assert has_element?(view, "#suggested-skills li:first-child .count", "3/3 sockets")
    refute has_element?(view, "#suggested-skills .sockets span:nth-child(4)")
    assert has_element?(view, "#suggested-skills .sockets", "Uhtred's Augury")

    %{id: id} = Yap.Explore.CharacterPlan.Searches.latest(ctx.scope)
    {:ok, reopened, _} = live(ctx.conn, ~p"/builds/plan?#{[search: id]}")
    assert has_element?(reopened, "#suggested-skills li:first-child .count", "3/3 sockets")
    assert has_element?(reopened, "#suggested-skills .sockets", "Uhtred's Augury")
  end

  test "Knight plans a companion attack without giving its weapon or skill to the player", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Duelist")
    choose(view, ascendancy: "Duelist2", style: "summons", focus: "grant:Duelist2:52006")
    assert has_element?(view, "#ascendancy option[selected]", "Knight")
    assert has_element?(view, "#focus-label[data-game-tip*='Summon Squire']")
    search_focus(view, "skill:viper")
    assert has_element?(view, "#plan-matches [data-game-tip^='Viper Strike']", "Viper Strike")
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
    refute has_element?(view, "#focus-label")
    search_focus(view, "grant:Duelist2:52006")
    refute has_element?(view, "#plan-matches [phx-value-key='grant:Duelist2:52006']")
  end

  test "a locked Ritual direction explains the omission alongside the available plans", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    run(view, ascendancy: "Huntress3", style: "hybrid")
    assert has_element?(view, "#save-character")
    assert has_element?(view, "#omitted-directions:not([open]) summary", "Why other combinations were skipped")
    assert has_element?(view, "#omitted-directions", "Ritual")
  end

  test "the Ritual unlock stays explicit and the opening attack is socketed separately from the grant", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    refute has_element?(view, "#ritual_unlocked")
    choose(view, ascendancy: "Huntress3", style: "area")
    assert has_element?(view, "#ritual_unlocked:not([checked])")
    choose(view, ritual_unlocked: "true")
    choose(view, ascendancy: "Huntress2")
    refute has_element?(view, "#ritual_unlocked")
    choose(view, ascendancy: "Huntress3", style: "hybrid", focus: "grant:Huntress3:38813")
    assert has_element?(view, "#ritual_unlocked:not([checked])")
    run(view, [])
    assert has_element?(view, "#no-directions", "Ritual unlock")
    run(view, ritual_unlocked: "true")
    assert has_element?(view, "#character-ascendancy", "Devotion to the King")
    assert has_element?(view, "#suggested-skills [data-skill='SkillGemRake'] .host", "5/5")
    refute has_element?(view, "#suggested-skills", "Queen's Procession")
  end

  test "a generated sequence distinguishes requested skills from suggested skills", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Huntress")
    render_click(view, "add", %{"kind" => "skill", "key" => "SkillGemExplosiveSpear"})
    run(view, ascendancy: "Huntress1", style: "ranged", focus: "skill:twister")
    assert has_element?(view, "#character-sequence", "Combat Frenzy")
    assert has_element?(view, "#suggested-skills [data-skill='SkillGemExplosiveSpear'] .host", "Required")
    assert has_element?(view, "#suggested-skills [data-skill='SkillGemCombatFrenzy'] .host")
    refute has_element?(view, "#suggested-skills [data-skill='SkillGemCombatFrenzy'] .host", "Required")
  end

  test "a weapon swap previews each allocation and saves the selected two-set version", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Mercenary")
    choose(view, ascendancy: "Mercenary1", style: "ranged")

    for {id, term} <- [
          {"SkillGemGasArrow", "gas arrow"},
          {"SkillGemExplosiveShot", "explosive shot"},
          {"SkillGemBlink", "blink"}
        ] do
      view |> form("#plan-search", kind: "skill", query: term) |> render_change()
      click(view, "#plan-matches [phx-value-key='#{id}']")
    end

    run(view, [])
    assert has_element?(view, "#search-summary", "combinations checked")
    assert has_element?(view, "#swap-conditions", "Conditional weapon swap")
    assert has_element?(view, "#suggested-skills [data-game-tip]", "Gas Arrow · Set I")
    assert has_element?(view, "#suggested-skills [data-game-tip]", "Explosive Shot · Set II")
    assert has_element?(view, "#suggested-skills [data-game-tip]", "Blink · Both sets")
    assert has_element?(view, "#suggested-gear", "Main hand · Set II")
    assert has_element?(view, "#preview-set-1[aria-pressed=true]")
    click(view, "#combat-boss")
    view |> form("#combat-inputs-boss-0", swap_ms: "300") |> render_change()
    assert has_element?(view, "#combat-swap_ms[value='300']")
    generation = attribute(view, "#combat-generation", "value")

    assert %{"plan" => %{"sets" => %{"1" => left, "2" => right}} = tree, "set" => "1", "direction" => id} =
             preview(view)

    click(view, "#show-allocated")
    first = hd(Map.keys(left) -- Map.keys(right))
    second = hd(Map.keys(right) -- Map.keys(left))
    assert has_element?(view, "#allocated-passive-#{first}")
    refute has_element?(view, "#allocated-passive-#{second}")
    click(view, "#preview-set-2")
    assert %{"plan" => ^tree, "set" => "2"} = preview(view)
    assert has_element?(view, "#preview-set-2[aria-pressed=true]")
    assert has_element?(view, "#combat-boss[aria-pressed=true]")
    assert has_element?(view, "#combat-swap_ms[value='300']")
    refute has_element?(view, "#combat-generation[value='#{generation}']")
    assert has_element?(view, "#allocated-passive-#{second}")
    refute has_element?(view, "#allocated-passive-#{first}")
    assert has_element?(view, "#show-allocated[phx-value-id='#{id}'][phx-value-set='2']")
    render_click(view, "inspect", %{"key" => first, "id" => id, "set" => "1"})
    refute has_element?(view, "#route-socket")
    click(view, "#allocated-passive-#{second}")
    render_click(view, "uninspect", %{"id" => id, "set" => "1"})
    assert has_element?(view, "#route-socket", "Allocated")
    click(view, "#compare-versions button:nth-of-type(2)")
    render_click(view, "show-set", %{"id" => id, "set" => "2"})
    assert %{"set" => "1", "direction" => other} = preview(view)
    refute id == other
    assert has_element?(view, "#combat-swap_ms[value='500']")
    refute has_element?(view, "#route-socket")
    click(view, "#preview-set-2")
    chosen = preview(view)["plan"]
    view |> form("#save-character") |> render_submit()
    {"/builds/" <> build, _} = assert_redirect(view)
    assert {:ok, ws} = Explore.open(ctx.scope, build)
    for field <- ~w(allocated sets ascendancy), do: assert(ws.plan[field] == chosen[field])
    assert Enum.map(ws.plan["skills"], & &1["set"]) == ~w(1 2 all)
    assert ws.plan["gear"]["main2"]["item"] =~ "/Crossbows/"
    assert ws.items == %{}
  end

  test "the focus picker counts the mandatory sockets on the same host", %{scope: scope} do
    alias Yap.Explore.CharacterPlan.Draft
    alias YapWeb.CharacterLive.Options

    {:ok, d} = Draft.open(scope, "Huntress")
    {:ok, ctx} = Draft.load(scope, %{d | ascendancy: "Huntress1", style: "ranged", weapon: "spear", support_limit: 1})
    ctx = Map.put(ctx, :grants, Yap.Calculations.Grants.options(ctx))
    assert {[], _} = Options.matches(ctx, "focus", "After a parry", 0)
    {results, _} = Options.matches(put_in(ctx.draft.support_limit, 2), "focus", "After a parry", 0)
    assert Enum.any?(results, &(&1.id == "skill:twister"))
  end

  test "the Knight's required buff cannot displace the player's attack or hide a changed socket", %{scope: scope} do
    alias Yap.Explore.CharacterPlan
    alias Yap.Explore.CharacterPlan.Draft
    alias YapWeb.CharacterLive.Options

    {:ok, d} = Draft.open(scope, "Duelist")

    d = %{
      d
      | ascendancy: "Duelist2",
        style: "summons",
        weapon: "spear",
        grant: "52006",
        skills: ~w(SkillGemTimeOfNeed SkillGemTwister),
        support_limit: 1
    }

    {:ok, ctx} = Draft.load(scope, d)
    assert {:ok, %{choices: [first | _]}} = CharacterPlan.plan(scope, d)
    [main, buff | _] = Options.skills(ctx, first)
    assert {main.role, main.skill.id} == {"Main skill", "SkillGemTwister"}
    assert {buff.role, buff.skill.id} == {"Persistent skill", "SkillGemTimeOfNeed"}
    assert Enum.map(main.supports, & &1.id) == ["SupportGemUhtredsExodus"]

    # Keep one host using the shared support. Losing it from another
    # host must still show up in the comparison.
    [attack, other | _] = first.plan["skills"]
    linked = for row <- [attack, other], do: %{row | "supports" => ["SupportGemMagnifiedEffectTwo"]}
    one = put_in(first.plan["skills"], linked)

    two =
      one
      |> put_in([Access.key(:plan), "id"], Ecto.UUID.generate())
      |> put_in([Access.key(:plan), "skills", Access.at(0), "supports"], [])

    {_, _, comparison} = Options.groups(Options.directions(ctx, [one, two]), 1)
    assert [{"Supports", [], [removed]}] = comparison.lines
    assert removed == "Twister · " <> ctx.gems["SupportGemMagnifiedEffectTwo"]["name"]
  end

  test "a required unique can change tree priorities without making the two versions indistinguishable", %{scope: scope} do
    alias Yap.Explore.CharacterPlan
    alias Yap.Explore.CharacterPlan.Draft
    alias YapWeb.CharacterLive.Options

    {:ok, draft} = Draft.open(scope, "Warrior")

    draft = %{
      draft
      | ascendancy: "Warrior1",
        style: "melee",
        weapon: "mace",
        skills: ["SkillGemRollingSlam"],
        ascendancy_points: 2
    }

    {:ok, draft} = Draft.change(scope, draft, {:rule, {:require, "unique:1"}})
    draft = put_in(draft.availability.excluded, MapSet.new(~w(unique:107 unique:193 unique:199 unique:42 unique:43)))
    assert {:ok, ctx} = Draft.load(scope, draft)
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, draft)
    directions = Options.directions(ctx, choices)
    {_, versions, changes} = Options.groups(directions, 1)
    assert Enum.map(versions, & &1.label) == ["Blackbraid", "Standard"]
    assert Enum.all?(versions, &(&1.uniques == ["Blackbraid"]))
    assert {"Tree priorities", [], ["Armour 8/10"]} in changes.lines
    assert changes.added > 0 and changes.removed > 0
  end

  test "comparing two choices on the same Ascendancy socket keeps both descriptions and tooltips", %{scope: scope} do
    alias Yap.Explore.CharacterPlan
    alias Yap.Explore.CharacterPlan.Draft
    alias YapWeb.CharacterLive.Options

    {:ok, draft} = Draft.open(scope, "Duelist")
    draft = %{draft | ascendancy: "Duelist2", skills: ["SkillGemHeraldOfThunder"]}
    {:ok, ctx} = Draft.load(scope, draft)
    {:ok, %{choices: [first | _]}} = CharacterPlan.generate(scope, draft)
    assert first.plan["allocated"]["52121"] == "996"

    second =
      first
      |> put_in([Access.key(:plan), "allocated", "52121"], "48839")
      |> put_in([Access.key(:plan), "id"], Ecto.UUID.generate())

    directions = Options.directions(ctx, [first, second])
    {_, _, comparison} = Options.groups(directions, 1)
    assert [{"Ascendancy", [added], [removed]}] = comparison.lines
    assert added =~ "more Damage while a single Rare"
    assert removed =~ "more Damage while Surrounded"
    assert comparison.references[added] =~ "more Damage while a single Rare"
    assert comparison.references[removed] =~ "more Damage while Surrounded"
  end

  test "an unpaid opener compares actual attacks and explains why the optional curse was dropped", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Shadow")
    choose(view, ascendancy: "Shadow1", style: "melee", focus: "all_hits")
    render_click(view, "add", %{"kind" => "skill", "key" => "SkillGemViperStrike"})
    run(view, weapon: "dagger", mana: "110", target_armour: "1800")

    assert has_element?(view, "#build-comparison", "couldn’t pay for Despair")
    assert has_element?(view, "#build-comparison", "An extra 250 ms between attacks.")
    assert has_element?(view, "#build-comparison th", "Packs · player attacks")
    assert has_element?(view, "#build-comparison th", "Boss · player attacks · harder conditions")
    refute has_element?(view, "#build-comparison th", "Payoffs")
    refute has_element?(view, "#build-comparison th", "Player attacks")
    assert has_element?(view, "#suggested-skills", "Viper Strike")
  end

  test "a Titan can reopen the passive comparison with the resource assumptions used for ranking", ctx do
    alias Yap.Explore.CharacterPlan.Searches
    alias YapWeb.CharacterLive
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Warrior")
    assert has_element?(view, "#combat-resources", "1000 Mana")
    run(view, ascendancy: "Warrior1", style: "melee", focus: "skill:falling_thunder", mana: "980", recovery: "21")
    assert has_element?(view, "#passive-comparison", "980 Mana · 21 recovered per second")
    assert has_element?(view, "#passive-comparison [data-game-tip]")
    assert has_element?(view, "#passive-comparison table", "Charged slams")
    assert has_element?(view, "#passive-comparison table", "Travel points")
    assert has_element?(view, "#passive-comparison table", "Boss damage/s")
    assert has_element?(view, "#passive-comparison table", "Packs damage/s")

    [node | _] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#passive-comparison button")
      |> LazyHTML.attribute("phx-value-key")

    button = "#passive-comparison button[phx-value-key='#{node}']"
    name = view |> element(button) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.trim()
    click(view, button)
    assert has_element?(view, "#socket-name", name)
    %{id: id} = Searches.latest(ctx.scope)
    {:ok, other, _} = live(ctx.conn, ~p"/builds/plan?#{[search: id]}")
    assert has_element?(other, "#passive-comparison", "980 Mana · 21 recovered per second")
    assert preview(other)["plan"] == preview(view)["plan"]
    assert Builds.list(ctx.scope) == []

    # A rejected challenger may arrive after the initial tree. No
    # change of leader or page reload is needed to show the comparison.
    {:ok, job} = Searches.get(ctx.scope, id)
    initial = progress_socket(ctx.scope, job)
    first = %{job | status: :running, progress: %{job.progress | exchanges: %{}}}
    {:noreply, first_view} = CharacterLive.handle_info({:search_progress, id, first}, initial)
    refute first_view.assigns.exchange
    key = first_view.assigns.selected.plan["id"]
    retained = put_in(first.progress.exchanges[key], %{job.progress.exchanges[key] | kind: :retained})
    {:noreply, next_view} = CharacterLive.handle_info({:search_progress, id, retained}, first_view)
    assert next_view.assigns.exchange.kind == :retained
    assert next_view.assigns.ticket == first_view.assigns.ticket
  end

  test "passive comparisons use the same class overrides as the tooltip" do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    choice = %{plan: shadow(), goal: %{ascendancy: "Shadow1"}}
    ctx = %{draft: %{class: "Shadow"}, tree: tree}
    exchange = %{before: %{highlights: ["36778"]}, after: %{highlights: []}}
    report = %{progress: %{exchanges: %{choice.plan["id"] => exchange}}}
    result = YapWeb.CharacterLive.Options.exchange(ctx, report, choice)
    assert [%{name: "Attack Damage", tip: tip}] = result.before.highlights
    assert tip =~ "Attack Damage"
  end

  test "the same focused sequence with different Ascendancy branches shares a version picker", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Warrior")
    choose(view, ascendancy: "Warrior1", style: "ranged")
    run(view, weapon: "spear", focus: "skill:twister")
    assert has_element?(view, "#compare-versions button", "Hulking Form")
    assert has_element?(view, "#compare-versions button", "Without Hulking Form")
    refute has_element?(view, ".directions button:nth-of-type(5)")
    assert preview(view)["plan"]["allocated"]["30115"]
    view |> element("#compare-versions button", "Without Hulking Form") |> render_click()
    refute preview(view)["plan"]["allocated"]["30115"]
    assert has_element?(view, "#version-changes", "Hulking Form")
  end

  test "a charged copy separates a paid shot, contact and the player's timing", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/builds/plan?class=Mercenary")
    choose(view, ascendancy: "Mercenary3", style: "ranged")
    view |> form("#plan-search", kind: "skill", query: "Snipe") |> render_change()
    click(view, "#plan-matches [phx-value-key='SkillGemSnipe']")
    run(view, weapon: "bow")

    assert has_element?(view, "#fight-normal", "possible hits from copies")
    assert has_element?(view, "#fight-normal", "0 possible Perfect Timing explosions")
    assert has_element?(view, "#fight-stress", "0 possible hits from copies")
    assert has_element?(view, "#fight-replay", "Player damage is unconfirmed")
    assert has_element?(view, "#combat-perfect option[selected][value='0']")
    original = preview(view)["plan"]
    view |> form("#combat-inputs-packs-0", perfect: "1") |> render_change()
    assert has_element?(view, "#fight-normal", ~r/\b[1-9]\d* possible Perfect Timing explosion/)
    view |> form("#combat-inputs-packs-0", perfect: "1", charge_ms: "299") |> render_change()
    assert has_element?(view, "#fight-normal .limit", "300 ms")
    assert has_element?(view, "#fight-normal", "0 possible hits from copies")
    assert preview(view)["plan"] == original
  end

  defp glory_preview(conn, limit) do
    {:ok, view, _} = live(conn, ~p"/builds/plan?class=Duelist")
    choose(view, ascendancy: "Duelist1", style: "melee")
    view |> form("#plan-search", kind: "skill", query: "Sandblast") |> render_change()
    click(view, "#plan-matches [phx-value-key='SkillGemSandblast']")
    view |> form("#plan-search", kind: "skill", query: "Shock and Awe") |> render_change()
    click(view, "#plan-matches [phx-value-key='SkillGemShockAndAwe']")
    run(view, weapon: "sword", support_limit: limit)
    view
  end

  test "a cheaper Glory builder explains why it leaves support sockets open", %{conn: conn} do
    view = glory_preview(conn, "5")
    assert has_element?(view, "#suggested-skills .count", ~r/[0-4]\/5 sockets/)
    assert has_element?(view, ".hint", "cost of repeated attacks")
    assert has_element?(view, "#fight-replay p", "Open with Elemental Weakness")
    refute has_element?(view, "#character-planner p", "Open with Charged Slash")
  end

  test "a Glory cycle reports the first cast and switches from a pack to one returning enemy", %{conn: conn} do
    view = glory_preview(conn, "2")

    assert has_element?(view, "#fight-heading", "Sandblast")
    assert has_element?(view, "#suggested-skills", "Build Glory with this attack.")
    assert has_element?(view, "#fight-normal", "disc intervals")
    assert has_element?(view, "#fight-normal", "first at")
    assert has_element?(view, "#combat-pack_contacts")
    assert has_element?(view, "#fight-stress", "0 bolt triggers")
    click(view, "#combat-boss")
    refute has_element?(view, "#combat-pack_contacts")
    assert has_element?(view, "#combat-boss_contact")
    view |> form("#combat-inputs-boss-0", boss_contact: "0") |> render_change()
    assert has_element?(view, "#fight-normal", "0 disc intervals")
    assert has_element?(view, "#fight-normal", "0 bolt triggers")
    assert has_element?(view, "#fight-other", "Packs")
  end

  test "a generated draft can change encounter without changing or saving the proposed tree", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, ascendancy: "Shadow1", style: "ranged", focus: "skill:blades")
    run(view, [])
    assert has_element?(view, ".directions > button:nth-child(2) strong [data-game-tip^='Eclipse']", "Eclipse")
    refute has_element?(view, ".directions > button:nth-child(1) strong [data-game-tip^='Eclipse']")
    click(view, ".directions > button:nth-child(2)")
    assert has_element?(view, "#check-eclipse", "Ready at")
    assert has_element?(view, "#fight-normal")
    assert has_element?(view, "#fight-stress")
    assert has_element?(view, "#fight-other", "Boss without adds")
    assert has_element?(view, "#fight-costs")
    original = preview(view)["plan"]
    assert has_element?(view, "#combat-packs[aria-pressed=true]")
    click(view, "#combat-opening")
    assert has_element?(view, "#check-eclipse", "0 of 100 Glory")
    refute has_element?(view, "#fight-replay")
    refute has_element?(view, "#fight-summary")
    assert has_element?(view, "#combat-assumptions #combat-mana")
    refute has_element?(view, "#combat-kills")
    refute has_element?(view, "#combat-critical")
    refute has_element?(view, "#combat-ambush")
    click(view, "#combat-boss")
    assert has_element?(view, "#check-bloodstalker", "No Prey kills")
    assert has_element?(view, "#fight-other", "Packs")
    view |> form("#combat-inputs-boss-0", spirit: "0") |> render_change()
    assert has_element?(view, "#fight-normal .limit", "Spirit")
    assert has_element?(view, "#fight-summary", "0 volleys")
    assert has_element?(view, "#fight-stress .limit", "Spirit")
    assert preview(view)["plan"] == original
    refute has_element?(view, "#combat-kills")
    view |> form("#combat-inputs-boss-0", critical: "0", ambush: "0") |> render_change()
    assert has_element?(view, "#check-eclipse", "no Eclipse")
    view |> form("#combat-inputs-boss-0", ward: "1") |> render_change()
    assert has_element?(view, "#check-kalguur", "No verified provider")
    click(view, "#combat-reset")
    refute has_element?(view, "#check-kalguur")
    refute has_element?(view, "#fight-normal .limit", "Spirit")
    assert has_element?(view, "#fight-heading", "Eclipse")
    assert has_element?(view, "#combat-inputs-boss-1 #combat-critical[value='2']")
    assert has_element?(view, "#character-sequence", "How to play · Packs")
    click(view, ".directions > button:nth-child(1)")
    refute has_element?(view, "#check-eclipse")
    assert has_element?(view, "#combat-packs[aria-pressed=true]")
  end

  test "changing replay inputs keeps the original version comparison", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Shadow")
    run(view, ascendancy: "Shadow1", style: "ranged")
    click(view, "#compare-versions button:nth-of-type(2)")
    assert has_element?(view, "#version-combat p", "volleys")
    assert has_element?(view, "#fight-replay p", "Open with")
    comparison = fn -> view |> element("#version-combat") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text() end
    original = comparison.()
    view |> form("#combat-inputs-packs-0", spirit: "0") |> render_change()
    assert has_element?(view, "#fight-normal .limit", "Spirit")
    refute has_element?(view, "#fight-replay p", "Open with")
    assert comparison.() == original
  end

  test "skill search accepts the passive label as well as the scaling name", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Warrior")

    choose(view, ascendancy: "Warrior3")

    for term <- ["Fire Spell on Hit", "Fire Spell on Melee Hit"] do
      view |> form("#plan-search", kind: "skill", query: term) |> render_change()
      assert has_element?(view, "#plan-matches [phx-value-key='grant:Warrior3:22541']")
      assert has_element?(view, "#plan-matches", "Heat of the Forge")
    end
  end

  test "a variant grant is searchable by its follow-up and pins only the matching choice", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Shadow")

    choose(view, ascendancy: "Shadow2")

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
    view |> form("#plan-search", kind: "focus", query: "Ice Fragments") |> render_change()
    refute has_element?(view, "#plan-matches [phx-value-key='grant:Shadow2:15622']")
    refute has_element?(view, "#plan-requirements [phx-value-kind='skill']")
    view |> form("#plan-search", kind: "skill", query: "Leylines") |> render_change()
    refute has_element?(view, "#plan-matches", "Added")
  end

  test "the server refuses to choose a class branch or style on behalf of the player", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Druid")
    assert has_element?(view, "#ascendancy[required] option[value=''][selected]", "Choose an Ascendancy")
    assert has_element?(view, "#style[required] option[value=''][selected]")
    assert has_element?(view, "#weapon[disabled]")
    refute has_element?(view, "#ascendancy", "Suggest one")
    render_submit(view, "generate", %{"mechanic" => "grant:Druid2:28745", "style" => "melee"})
    assert has_element?(view, "#settings-error", "Ascendancy")
    refute has_element?(view, "#character-pending")
    render_click(view, "add", %{"kind" => "skill", "key" => "grant:Druid2:28745"})
    assert has_element?(view, "#preference-error", "Ascendancy")
    assert has_element?(view, "#ascendancy option[selected][value='']")
    choose(view, ascendancy: "Druid2", style: "")
    view |> form("#character-settings") |> render_submit()
    assert has_element?(view, "#settings-error", "play style")
    assert Builds.list(ctx.scope) == []
  end

  test "a Shaman can pick a form, return to edit it and start a wand Oracle without stale requirements", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Druid")
    choose(view, ascendancy: "Druid2", style: "melee")
    assert has_element?(view, ".portrait img[src$='/ascendancies/shaman.webp']")
    refute has_element?(view, "#weapon option[value=bow]")
    choose(view, weapon: "talisman")
    choose(view, form: "wolf")
    view |> form("#plan-search", kind: "focus", query: "Predator's Mark") |> render_change()
    assert has_element?(view, "#plan-matches [phx-value-key='skill:cross_slash']")
    run(view, form: "wolf", damage: "cold")
    assert has_element?(view, "#chosen-style", "Melee · Talisman · Werewolf · Cold")
    assert has_element?(view, "#direction-title", "Lunar Assault")
    assert has_element?(view, "#character-ascendancy", "Bringer of the Apocalypse")
    assert has_element?(view, "#character-budget", "8 / 8 Ascendancy")
    refute has_element?(view, "#open-ascendancy")
    click(view, "#edit-character")
    assert has_element?(view, "#character-form option[value=wolf][selected]")
    choose(view, ascendancy: "Druid1", style: "caster")
    refute has_element?(view, "#character-form option[value=wolf]")
    assert has_element?(view, "#character-form option[value=''][selected]")
    choose(view, weapon: "wand", damage: "fire")
    refute has_element?(view, "#character-form")
    view |> form("#plan-search", kind: "focus", query: "Rolling Magma") |> render_change()
    refute has_element?(view, "#plan-matches [phx-value-key='skill:volcano']")
    view |> form("#plan-search", kind: "focus", query: "Volcano") |> render_change()
    assert has_element?(view, "#plan-matches", "Channel the eruption")
    refute has_element?(view, "#plan-matches", "Rolling Magma")
    click(view, "#plan-matches [phx-value-key='skill:volcano']")
    assert has_element?(view, "#focus-label[data-game-tip^='Volcano']")
    run(view, [])
    assert has_element?(view, "#character-preview", "Oracle")
    assert has_element?(view, "#direction-title", "Channel the eruption")
    refute has_element?(view, "#suggested-skills", "Rolling Magma")
    refute has_element?(view, "#character-ascendancy", "Fateful Vision")
    assert has_element?(view, "#character-budget", "8 / 8 Ascendancy")
    refute has_element?(view, "#open-ascendancy")
    click(view, "#edit-character")
    click(view, "#plan-requirements [phx-value-kind=focus]")
    refute has_element?(view, "#focus-label")
  end

  test "the optional focus is searchable, paged, replaceable and independent of hard pins", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Shadow")
    choose(view, ascendancy: "Shadow1", style: "melee")
    view |> form("#plan-search", kind: "focus", query: "") |> render_change()
    assert has_element?(view, "#plan-matches li:nth-child(6)")
    refute has_element?(view, "#plan-matches li:nth-child(7)")
    click(view, "#plan-preferences [phx-value-dir=next]")
    assert has_element?(view, "#plan-preferences .paging", "Page 2")
    search_focus(view, "all_hits")
    click(view, "#plan-matches [phx-value-key=all_hits]")
    assert has_element?(view, "#focus-label", "Use all hit damage for poison")
    render_click(view, "add", %{"kind" => "skill", "key" => "SkillGemViperStrike"})
    search_focus(view, "stack")
    assert has_element?(view, "#plan-matches [phx-value-key=stack]", "Replace")
    click(view, "#plan-matches [phx-value-key=stack]")
    render_click(view, "remove", %{"kind" => "focus", "key" => "all_hits"})
    assert has_element?(view, "#focus-label", "Stack ordinary")
    assert has_element?(view, "#plan-requirements [phx-value-key=SkillGemViperStrike]")
    choose(view, style: "ranged")
    run(view, weapon: "bow")
    assert has_element?(view, "#no-directions", "No verified setup")
    refute has_element?(view, "#save-character")
    assert has_element?(view, "#weapon option[value=bow][selected]")
    assert has_element?(view, "#focus-label", "Stack ordinary")
  end

  test "My builds and a restarted tab can reopen only the owner’s private search", ctx do
    alias Yap.Explore.CharacterPlan.Searches
    {:ok, library, _} = live(ctx.conn, ~p"/builds")
    refute has_element?(library, "#resume-search")
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Druid")
    choose(view, ascendancy: "Druid2", style: "melee")
    choose(view, weapon: "talisman")
    choose(view, form: "wolf", damage: "cold", level: "73")
    view |> form("#character-settings") |> render_submit()
    %{id: id} = Searches.latest(ctx.scope)
    url = ~p"/builds/plan?#{[search: id]}"
    assert_patch(view, url)
    assert has_element?(view, "#character-preview h1", "Shaman")
    assert has_element?(view, "#character-pending")
    assert has_element?(library, "#resume-search[href='#{url}']")
    assert Builds.list(ctx.scope) == []

    {:ok, other, _} = live(log_in_user(ctx.anonymous, user_scope_fixture().user), url)
    refute has_element?(other, "#route-map")
    refute has_element?(other, "#character-pending")
    assert has_element?(other, "#character-error")

    {:ok, resumed, _} = live(ctx.conn, url)
    render_async(resumed, 8_000)
    assert has_element?(resumed, "#character-preview h1", "Shaman")
    assert has_element?(resumed, "#chosen-style", "Cold")
    assert has_element?(resumed, "#save-character")
    assert has_element?(resumed, "#search-summary")
    assert has_element?(library, "#resume-search", "Review results")
    render_async(view, 8_000)
    assert preview(view) == preview(resumed)

    {:ok, ready, _} = live(ctx.conn, url)
    render_change(ready, "recover-draft", %{"token" => "outdated"})
    assert preview(ready) == preview(resumed)
    assert has_element?(ready, "#save-character")
    ready |> form("#save-character") |> render_submit()
    {"/builds/" <> _, _} = assert_redirect(ready)
    assert Searches.latest(ctx.scope) == nil
    refute has_element?(view, "#save-character")
    refute has_element?(resumed, "#save-character")
    refute has_element?(library, "#resume-search")
    assert length(Builds.list(ctx.scope)) == 1
  end

  test "cancelling preserves the draft and ignores events for a different search", ctx do
    alias Yap.Explore.CharacterPlan.Searches
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Druid")
    choose(view, ascendancy: "Druid1", style: "caster", level: "88")
    view |> form("#character-settings") |> render_submit()
    assert has_element?(view, "#cancel-plan")
    render_click(view, "cancel", %{"search" => Ecto.UUID.generate()})
    assert has_element?(view, "#character-pending")
    # The coordinator discards the job immediately and lets the worker
    # finish a checkout before stopping it. Keep the sandbox owner alive
    # through that handoff, even if the draft has already reappeared.
    workers = Enum.map(Task.Supervisor.children(Yap.Calculations.Supervisor), &Process.monitor/1)
    click(view, "#cancel-plan")
    assert has_element?(view, "#level[value='88']")
    assert has_element?(view, "#ascendancy option[selected]", "Oracle")
    assert has_element?(view, "#style option[selected][value=caster]")
    refute has_element?(view, "#character-pending")
    refute has_element?(view, "#route-map")
    refute has_element?(view, "#save-character")
    assert Searches.latest(ctx.scope) == nil
    assert Builds.list(ctx.scope) == []
    for ref <- workers, do: assert_receive({:DOWN, ^ref, :process, _, _}, 2_000)
  end

  defp progress_socket(scope, job) do
    %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        current_scope: scope,
        draft: job.draft,
        search_id: job.id,
        job: {:directions, job.id},
        selected: nil,
        choices: [],
        index: nil,
        picked: false,
        inspected: nil,
        allocated: nil,
        copy_labels: %{},
        stage_edits: %{}
      }
    }
  end

  test "a preview click in flight retains the displayed result if a different leader arrives first", ctx do
    alias Yap.Explore.CharacterPlan.{Draft, Searches}
    alias YapWeb.CharacterLive

    {:ok, draft} = Draft.open(ctx.scope, "Mercenary")
    draft = %{draft | ascendancy: "Mercenary1", style: "ranged", skills: ~w(SkillGemGasArrow SkillGemExplosiveShot)}
    version = Draft.version(draft, Draft.preview_inventory(ctx.scope, draft))
    {:ok, search} = Searches.start(ctx.scope, draft, version)

    assert {:ok, %{status: :ready, result: %{choices: [first, second | _]}} = job} =
             Searches.follow(ctx.scope, search.id, self())

    # Replay the last two reports before the completion message.
    initial = progress_socket(ctx.scope, job)

    report = fn socket, leader ->
      progress = %{job | status: :running, result: %{job.result | choices: [leader]}}
      {:noreply, updated} = CharacterLive.handle_info({:search_progress, job.id, progress}, socket)
      updated
    end

    original = report.(initial, first)
    assert first.swap
    promoted = report.(original, second)
    assert promoted.assigns.selected.plan["id"] == second.plan["id"]

    key = first.plan["sets"]["1"] |> Map.keys() |> hd()

    for event <- ~w(allocated inspect show-set) do
      set = if event == "show-set", do: "2", else: "1"
      params = %{"id" => first.plan["id"], "set" => set, "key" => key}
      {:noreply, viewed} = CharacterLive.handle_event(event, params, promoted)
      assert viewed.assigns.selected.plan["id"] == first.plan["id"]
      assert viewed.assigns.picked

      case event do
        "allocated" -> assert [%{} | _] = viewed.assigns.allocated
        "inspect" -> assert viewed.assigns.inspected.socket == key
        "show-set" -> assert viewed.assigns.weapon_set == "2"
      end
    end
  end

  test "a ready result cannot follow an account to a different season", ctx do
    alias Yap.Explore.CharacterPlan.Searches
    alias Yap.Stash.{Rollover, Season}
    alias Yap.Explore.CharacterPlan.Draft
    {:ok, draft} = Draft.open(ctx.scope, "Druid")
    draft = %{draft | ascendancy: "Druid1", style: "caster", damage: "fire"}
    version = Draft.version(draft, Draft.preview_inventory(ctx.scope, draft))
    {:ok, search} = Searches.start(ctx.scope, draft, version)
    assert {:ok, %{status: :ready}} = Searches.follow(ctx.scope, search.id, self())

    {:ok, change} = Rollover.preview(ctx.scope, Season.active(ctx.scope), {:start, "Spring", :archive})
    {:ok, _} = Rollover.confirm(ctx.scope, change)
    {:ok, library, _} = live(ctx.conn, ~p"/builds")
    assert has_element?(library, "#resume-search", "Resume draft")
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?#{[search: search.id]}")
    assert has_element?(view, "#character-error", "fresh")
    assert has_element?(view, "#ascendancy option[selected]", "Oracle")
    assert has_element?(view, "#character-stash", "Spring")
    refute has_element?(view, "#save-character")
    assert Searches.latest(ctx.scope) == nil
  end

  test "an early SSF preview keeps its own name when an available direction moves ahead of it", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    choose(view, ascendancy: "Shadow1", style: "melee")
    choose(view, weapon: "dagger")
    click(view, "#toggle-item-rules")
    click(view, "#item-mode-ssf")
    render_click(view, "add", %{"kind" => "goal", "key" => "elemental_attack"})
    view |> form("#weight-elemental_attack", weight: %{elemental_attack: "10"}) |> render_change()
    run(view, [])
    assert has_element?(view, "#save-character")
    view |> element("#compare-versions button", ~r/^Elemental poison\s*·\s*Drop needed$/) |> render_click()
    assert has_element?(view, "#drop-preview", "Plaguefinger")
    refute has_element?(view, "#drop-preview", "Ming's Heart")
    refute has_element?(view, "#save-character")
    view |> element("#compare-versions button", "Stacking poison") |> render_click()
    assert has_element?(view, "#direction-title", "Stacking poison")
    assert attribute(view, "#character-name", "value") == "Shadow · Stacking poison"
  end

  test "a second tab cannot keep a savable preview after its job is discarded", ctx do
    alias Yap.Explore.CharacterPlan.Searches
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan")
    run(view, ascendancy: "Shadow1", style: "melee", focus: "all_hits")
    %{id: id} = Searches.latest(ctx.scope)
    {:ok, %{result: %{choices: [choice | _]}}} = Searches.get(ctx.scope, id)
    other = %{choice | plan: Map.put(choice.plan, "id", Ecto.UUID.generate())}
    assert {:error, :stale} = Searches.save(ctx.scope, id, other, "Edited choice")
    assert {:error, :stale} = Searches.save(user_scope_fixture(), id, choice, "Another user")
    {:ok, reopened, _} = live(ctx.conn, ~p"/builds/plan?#{[search: id]}")
    assert has_element?(reopened, "#save-character")
    click(view, "#edit-character")
    refute has_element?(reopened, "#save-character")
    assert {:error, :stale} = Searches.save(ctx.scope, id, choice, "Outdated preview")
    assert has_element?(reopened, "#character-settings")
    assert has_element?(reopened, "#ascendancy option[selected]", "Assassin")
    assert Builds.list(ctx.scope) == []
  end

  test "a saved search reopens from its own catalogue when the latest tree cannot create the default draft", ctx do
    alias Yap.Explore.CharacterPlan.Searches
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Druid")
    run(view, ascendancy: "Druid2", style: "melee")
    %{id: id} = Searches.latest(ctx.scope)
    latest = hd(Trees.versions())
    snapshot = Yap.Repo.get!(Trees.Snapshot, latest.revision)
    {:ok, tree} = Trees.fetch(latest.revision)
    next = String.duplicate("b", 40)
    on_exit(fn -> Trees.clear_cache(next) end)

    graph =
      snapshot.graph
      |> :zlib.gunzip()
      |> JSON.decode!()
      |> Map.merge(%{"revision" => next, "choices" => tree.choices})
      |> Map.update!("classes", fn roster -> Enum.reject(roster, &(&1["name"] == "Shadow")) end)
      |> JSON.encode!()
      |> :zlib.gzip()

    Yap.Repo.insert!(%Trees.Snapshot{
      revision: next,
      version: latest.version,
      published_at: DateTime.add(latest.published_at, 60),
      skills: snapshot.skills,
      graph: graph
    })

    assert hd(Trees.versions()).revision == next
    assert {:ok, reopened, _} = live(ctx.conn, ~p"/builds/plan?#{[search: id]}")
    assert has_element?(reopened, "#route-map[data-revision='#{latest.revision}']")
    assert has_element?(reopened, "#save-character")
  end

  test "a cancel click already in flight still returns to the draft if completion wins the race", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Druid")
    run(view, ascendancy: "Druid2", style: "melee")
    %{id: id} = Yap.Explore.CharacterPlan.Searches.latest(ctx.scope)
    render_click(view, "cancel", %{"search" => id})
    assert has_element?(view, "#character-settings")
    refute has_element?(view, "#save-character")
    assert Yap.Explore.CharacterPlan.Searches.latest(ctx.scope) == nil
  end

  test "removing an explicit provider pin keeps an independent focus unless it needs a variant", ctx do
    for {class, branch, style, key, query} <- [
          {"Monk", "Monk3", "hybrid", "34817", "Dreamer's Wrath"},
          {"Shadow", "Shadow1", "ranged", "11312", "Into the Shadows"}
        ] do
      {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?#{[class: class]}")
      choose(view, ascendancy: branch, style: style)
      view |> form("#plan-search", kind: "skill", query: query) |> render_change()
      focus = "grant:#{branch}:#{key}"
      option = if key == "11312", do: "[phx-value-option='176']", else: ""
      click(view, "#plan-matches [phx-value-key='#{focus}']#{option}")
      choose(view, focus: focus)
      remove = "#plan-requirements [phx-value-kind=passive][phx-value-key='#{key}']"
      required = "#plan-requirements [phx-value-kind=focus][phx-value-key='#{focus}']"
      assert has_element?(view, required)
      click(view, remove)
      refute has_element?(view, remove)

      if option == "" do
        assert has_element?(view, required)
        run(view, [])
        assert preview(view)["plan"]["allocated"][key]
      else
        refute has_element?(view, required)
        refute has_element?(view, "#focus-label")
      end
    end
  end

  test "a tab waiting for a different search updates when results become ready", ctx do
    alias Yap.Explore.CharacterPlan.{Draft, Searches}
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Druid")
    choose(view, ascendancy: "Druid1", style: "caster")
    {:ok, d} = Draft.open(ctx.scope, "Druid")
    draft = %{d | ascendancy: "Druid2", style: "melee", use_owned: true}
    version = Draft.version(draft, Draft.preview_inventory(ctx.scope, draft))
    {:ok, active} = Searches.start(ctx.scope, draft, version)
    view |> form("#character-settings") |> render_submit()
    assert has_element?(view, "#character-error", "already have a search")
    assert {:ok, %{status: :ready}} = Searches.follow(ctx.scope, active.id, self())
    refute has_element?(view, "#character-error", "in progress")
    assert has_element?(view, "#character-error a[href='/builds/plan?search=#{active.id}']", "Review results")
    {:ok, %{catalogues: catalogues}} = Yap.Stash.open(ctx.scope)
    pin = Enum.find(catalogues, &(&1.revision == draft.gear_revision))
    assert {:ok, _} = Yap.Stash.change(ctx.scope, pin, {:save, nil, item(dagger())})
    assert has_element?(view, "#character-error a", "Resume draft")
    assert has_element?(view, "#ascendancy option[selected]", "Oracle")
  end

  test "recovery keeps the reason for an expired search while restoring its character", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?class=Druid")
    choose(view, ascendancy: "Druid1", style: "caster", level: "65")
    token = attribute(view, "#draft-token", "value")
    {:ok, expired, _} = live(ctx.conn, ~p"/builds/plan?#{[search: Ecto.UUID.generate()]}")
    assert has_element?(expired, "#character-error", "no longer available")
    render_change(expired, "recover-draft", %{"token" => token})
    assert has_element?(expired, "#level[value='65']")
    assert has_element?(expired, "#ascendancy option[selected]", "Oracle")
    assert has_element?(expired, "#character-error", "no longer available")
    refute has_element?(expired, "#save-character")
  end

  test "recovery follows a saved revision unless the page explicitly requested a different one", ctx do
    [latest | _] = Trees.versions()
    older = Enum.find(Trees.versions(), &(&1.version == "1.0.0c"))
    refute latest.revision == older.revision
    {:ok, view, _} = live(ctx.conn, ~p"/builds/plan?#{[class: "Druid", revision: older.revision]}")
    choose(view, ascendancy: "Druid1", style: "caster", level: "65")
    token = attribute(view, "#draft-token", "value")
    {:ok, unpinned, _} = live(ctx.conn, ~p"/builds/plan")
    render_change(unpinned, "recover-draft", %{"token" => token})
    assert has_element?(unpinned, "#level[value='65']")
    assert has_element?(unpinned, "#ascendancy option[selected]", "Oracle")
    run(unpinned, [])
    assert has_element?(unpinned, "#route-map[data-revision='#{older.revision}']")
    {:ok, pinned, _} = live(ctx.conn, ~p"/builds/plan?#{[revision: latest.revision]}")
    render_change(pinned, "recover-draft", %{"token" => token})
    assert has_element?(pinned, "#character-error", "restore")
    refute has_element?(pinned, "#level[value='65']")
  end
end
