defmodule YapWeb.StashLiveTest do
  use YapWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Explore, Stash}

  setup do
    scope = user_scope_fixture()
    %{scope: scope}
  end

  test "stash requires a signed-in owner and works without a build", %{conn: conn, scope: scope} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/stash")
    {:ok, guest, _} = live(conn, ~p"/builds")
    refute has_element?(guest, "#my-stash")
    conn = log_in_user(conn, scope.user)
    {:ok, library, _} = live(conn, ~p"/builds")
    assert has_element?(library, "#my-stash[href='/stash']")
    {:ok, view, _} = live(conn, ~p"/stash")
    assert has_element?(view, "#empty-stash")
    view |> element("#add-item") |> render_click()
    view |> form("#search-catalogue", catalogue: %{query: "Glass Shank", slot: "main1"}) |> render_change()
    view |> element("#catalogue-results button[phx-value-id='#{dagger()}']") |> render_click()
    refute has_element?(view, "#equipment-preview")

    view
    |> form("#owned-item",
      equipment: %{label: "Fang", rolls: %{life: "77"}, damage: %{physical: %{min: "13", max: "80"}}}
    )
    |> render_submit()

    assert has_element?(view, "#stash-details", "Fang")
    assert has_element?(view, "#stash-items .values", "13–80 physical")
    assert has_element?(view, "#stash-items .usage", "Spare")
    assert {:ok, %{rows: [row]}} = Stash.open(scope)

    view |> element("#duplicate-item") |> render_click()
    assert has_element?(view, "#roll-life[value='77']")
    view |> form("#owned-item", equipment: %{label: "Shadow", rolls: %{life: "60"}}) |> render_submit()
    assert has_element?(view, "#stash-count", "2 items")
    assert has_element?(view, "#stash-details", "Shadow")
    assert has_element?(view, "#stash-details", "60 life")
    view |> form("#stash-filters", filter: %{query: "life 77", kind: "base", status: "spare"}) |> render_change()
    assert has_element?(view, "#items-#{row.id}")
    refute has_element?(view, "#stash-items", "Shadow")
    view |> form("#stash-filters", filter: %{query: "something else"}) |> render_change()
    assert has_element?(view, "#stash-no-results")
    view |> element("#clear-filters") |> render_click()
    view |> element("#items-#{row.id} button") |> render_click()
    view |> element("#edit-item") |> render_click()
    view |> form("#owned-item", equipment: %{label: "Knife"}) |> render_submit()
    assert has_element?(view, "#items-#{row.id}", "Knife")
    view |> element("#remove-item") |> render_click()
    view |> element("#cancel-remove") |> render_click()
    assert has_element?(view, "#items-#{row.id}")
    view |> element("#remove-item") |> render_click()
    view |> element("#confirm-remove") |> render_click()
    refute has_element?(view, "#items-#{row.id}")
    assert has_element?(view, "#stash-items", "Shadow")
  end

  test "usage includes all sets, preserves the guide and requires separate release and deletion", %{
    conn: conn,
    scope: scope
  } do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:equip, ws.slots["main1"], "off2", :current, "2"})
    conn = log_in_user(conn, scope.user)
    {:ok, view, _} = live(conn, ~p"/stash")
    assert has_element?(view, "#stash-details a[href='/builds/#{ws.plan["id"]}/explore']", "Set I · Main hand")
    assert has_element?(view, "#stash-details .build", "Set II · Off hand")
    view |> element("#remove-item") |> render_click()
    assert has_element?(view, "#confirm-remove", "Unequip")
    view |> element("#confirm-remove") |> render_click()
    assert has_element?(view, "#stash-details", "Spare")
    assert {:ok, %{rows: [_]}} = Stash.open(scope)
    view |> element("#remove-item") |> render_click()
    view |> element("#confirm-remove") |> render_click()
    assert has_element?(view, "#empty-stash")
    {:ok, refreshed} = Explore.open(scope, ws.plan["id"])
    assert refreshed.slots == %{}
    assert refreshed.plan == ws.plan
  end

  test "direct paste reviews the displayed stash and Gear version without overwriting an open draft", %{
    conn: conn,
    scope: scope
  } do
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/stash")
    {:ok, %{stash: stash, catalogues: [first, second | _]}} = Stash.open(scope)
    assert has_element?(view, "#stash[data-stash='#{stash.id}'][data-gear='#{first.revision}']")
    text = "Item Class: Daggers\r\nRarity: Rare\r\nKnife Edge\r\nGlass Shank\r\n--------\r\nPhysical Damage: 3-17"
    payload = %{equipment: %{text: text}, stash: stash.id, gear: first.revision}

    for bad <- [%{payload | gear: second.revision}, %{payload | stash: Ecto.UUID.generate()}] do
      render_hook(view, "paste-item", bad)
      refute has_element?(view, "#stash-dialog")
    end

    unknown = "Rarity: Normal\nUnknown Dagger\n--------"
    render_hook(view, "paste-item", %{payload | equipment: %{text: unknown}})
    assert has_element?(view, "#paste-item + #paste-error[role=alert]", "No exact match")

    render_hook(view, "paste-item", payload)
    refute has_element?(view, "#paste-error")
    assert has_element?(view, "#damage-physical-max[value='17']")
    assert has_element?(view, "#stash-dialog", first.name)
    render_hook(view, "paste-item", %{payload | equipment: %{text: "Rarity: Normal\nGauze Wraps\n--------"}})
    assert has_element?(view, "#damage-physical-max[value='17']")
    assert {:ok, %{rows: []}} = Stash.open(scope)
    render_click(view, "close")
    view |> element("#add-item") |> render_click()
    view |> form("#search-catalogue", catalogue: %{gear: second.revision}) |> render_change()
    render_hook(view, "paste-item", %{payload | gear: second.revision})
    assert has_element?(view, "#stash-dialog", second.name)
    view |> form("#owned-item") |> render_submit()
    assert {:ok, %{rows: [row]}} = Stash.open(scope)
    assert row.pin.revision == second.revision
    assert row.label == "Knife Edge"
  end

  test "ambiguous pastes only offer matching variants and carry the measurements through the choice", ctx do
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/stash")
    view |> element("#add-item") |> render_click()
    view |> form("#search-catalogue", catalogue: %{query: "Gloves", slot: "gloves"}) |> render_change()
    text = "Item Class: Sceptres\nRarity: Rare\nShard Breaker\nShrine Sceptre\n--------\n+12 to Dexterity"
    view |> form("#read-item", equipment: %{text: text}) |> render_submit()
    assert has_element?(view, "#catalogue-results button", "Purity of Lightning")
    assert has_element?(view, "#catalogue-results button", "Impurity")
    refute has_element?(view, "#catalogue-results button", "Gloves")
    render_click(view, "choose", %{"id" => dagger()})
    refute has_element?(view, "#owned-item")
    view |> element("#catalogue-results button", "Impurity") |> render_click()
    assert has_element?(view, "#roll-dex[value='12']")
    view |> element("#item-back") |> render_click()
    view |> element("#catalogue-results button", "Purity of Lightning") |> render_click()
    assert has_element?(view, "#selected-item", "Purity of Lightning")
    assert has_element?(view, "#roll-dex[value='12']")
    assert {:ok, %{rows: []}} = Stash.open(ctx.scope)
    view |> form("#owned-item") |> render_submit()
    assert {:ok, %{rows: [row]}} = Stash.open(ctx.scope)
    assert row.label == "Shard Breaker"
    assert row.data["rolls"]["dex"] == 12
  end

  test "a catalogue refresh just ahead of paste updates the destination for retry", ctx do
    ws = workspace(ctx.scope)
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/stash?#{[build: ws.plan["id"]]}")
    {:ok, %{stash: stash}} = Stash.open(ctx.scope)
    payload = %{equipment: %{text: "Rarity: Normal\nGlass Shank\n--------"}, stash: stash.id, gear: ws.revision}
    revision = another_catalogue(ws, 1000)
    render_hook(view, "paste-item", payload)
    refute has_element?(view, "#stash-dialog")
    assert has_element?(view, "#stash[data-gear='#{revision}']")
    render_hook(view, "paste-item", %{payload | gear: revision})
    assert has_element?(view, "#selected-item", "Glass Shank")
  end

  test "a rename updates the destination without resetting a pasted draft", ctx do
    alias Yap.Stash.Rollover
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/stash")
    {:ok, %{stash: stash, catalogues: [first | _]}} = Stash.open(ctx.scope)
    text = "Rarity: Normal\nGlass Shank\n--------\nPhysical Damage: 3-17"
    render_hook(view, "paste-item", %{equipment: %{text: text}, stash: stash.id, gear: first.revision})
    view |> form("#owned-item", equipment: %{label: "Edited"}) |> render_change()
    {:ok, review} = Rollover.preview(ctx.scope, stash, {:rename, "Winter season"})
    assert {:ok, _} = Rollover.confirm(ctx.scope, review)
    assert has_element?(view, "#stash-dialog", "Winter season")
    assert has_element?(view, "#owned-item input[value='Edited']")
    assert has_element?(view, "#damage-physical-max[value='17']")
    view |> form("#owned-item") |> render_submit()
    assert has_element?(view, "#stash-details", "Edited")
  end

  test "pasting is private and reviewable, and a stale edit cannot overwrite another tab", %{conn: conn, scope: scope} do
    conn = log_in_user(conn, scope.user)
    {:ok, view, _} = live(conn, ~p"/stash")
    view |> element("#add-item") |> render_click()
    view |> form("#read-item", equipment: %{text: "Not an item"}) |> render_submit()
    assert has_element?(view, "#paste-item + #paste-error[role=alert]")

    for event <- [:stash_changed, :trees_changed] do
      send(view.pid, event)
      assert has_element?(view, "#paste-item + #paste-error[role=alert]")
    end

    text = "Rarity: Rare\nKnife Edge\nGlass Shank\n--------\nPhysical Damage: 3-17\n+5 to Dexterity"
    view |> form("#read-item", equipment: %{text: text}) |> render_submit()
    assert has_element?(view, "#damage-physical-min[value='3']")
    assert has_element?(view, "#roll-dex[value='5']")
    assert {:ok, %{rows: []}} = Stash.open(scope)
    view |> form("#owned-item") |> render_submit()
    assert has_element?(view, "#stash-details", "Knife Edge")
    {:ok, other, _} = live(conn, ~p"/stash")
    view |> element("#edit-item") |> render_click()
    other |> element("#edit-item") |> render_click()
    other |> form("#owned-item", equipment: %{label: "Latest"}) |> render_submit()
    view |> form("#owned-item", equipment: %{label: "Outdated"}) |> render_submit()
    assert has_element?(view, "#stash-details", "Latest")
    assert has_element?(view, "#flash-group", "changed elsewhere")
  end

  test "a pasted unique explains its granted skill during review and after saving", ctx do
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/stash")
    view |> element("#add-item") |> render_click()
    view |> form("#read-item", equipment: %{text: "Rarity: Unique\nLifesprig\n--------"}) |> render_submit()
    tip = "[data-game-tip^='Mana Drain'][data-game-tip*='Leech Mana']"
    assert has_element?(view, "#owned-item .effects #{tip}", "Mana Drain")
    view |> form("#owned-item") |> render_submit()
    assert has_element?(view, "#stash-details .effects #{tip}", "Mana Drain")
  end

  test "same-art sceptres can be found and reviewed by their different granted skills", ctx do
    lightning = "base:Metadata/Items/Weapons/OneHandWeapons/Sceptres/FourSceptre6c"
    impurity = "base:Metadata/Items/Weapons/OneHandWeapons/Sceptres/FourSceptreUnique1"
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/stash")
    view |> element("#add-item") |> render_click()
    view |> form("#search-catalogue", catalogue: %{query: "Shrine Sceptre", slot: "main1"}) |> render_change()
    assert has_element?(view, "#catalogue-results button[phx-value-id='#{lightning}']", "Purity of Lightning")

    assert has_element?(
             view,
             "#catalogue-results button[phx-value-id='#{lightning}'] [data-game-tip^='Purity of Lightning']",
             "Purity of Lightning"
           )

    assert has_element?(view, "#catalogue-results button[phx-value-id='#{impurity}']", "Impurity")
    view |> form("#search-catalogue", catalogue: %{query: "Purity of Lightning"}) |> render_change()
    refute has_element?(view, "#catalogue-results button[phx-value-id='#{impurity}']")
    view |> element("#catalogue-results button[phx-value-id='#{lightning}']") |> render_click()
    assert has_element?(view, "#selected-item", "Purity of Lightning")
    assert has_element?(view, "#selected-item [data-game-tip^='Purity of Lightning']", "Purity of Lightning")
    view |> form("#owned-item") |> render_submit()
    assert has_element?(view, "#stash-details", "Purity of Lightning")
    assert has_element?(view, "#stash-details [data-game-tip^='Purity of Lightning']", "Purity of Lightning")
    view |> form("#stash-filters", filter: %{query: "Purity of Lightning"}) |> render_change()
    assert has_element?(view, "#stash-items", "Purity of Lightning")
    assert {:ok, %{rows: [%{data: %{"item" => ^lightning}}]}} = Stash.open(ctx.scope)
  end

  test "pasted level requirements follow the item from the editor to the equipped character", ctx do
    %{scope: scope, conn: conn} = ctx

    text = """
    Item Class: Daggers
    Rarity: Rare
    Ember Tooth
    Glass Shank
    --------
    Physical Damage: 10-20 (augmented)
    --------
    Requires: Level 47
    --------
    Item Level: 80
    --------
    +77 to maximum Life
    """

    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/stash")
    view |> element("#add-item") |> render_click()
    view |> form("#read-item", equipment: %{text: text}) |> render_submit()
    assert has_element?(view, "#equipment_required_level[value='47']")
    assert has_element?(view, "#selected-item", "Requires level 47")
    view |> form("#owned-item") |> render_submit()
    assert has_element?(view, "#stash-details", "Requires level 47")
    {:ok, %{rows: [row]}} = Stash.open(scope)
    assert row.data["rolls"]["life"] == 77
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:level, 10})
    {:ok, before} = Explore.report(scope, ws, :current, "1")
    {:ok, ws} = Explore.change(scope, ws, {:equip, row.id, "main1", :current, "1"})
    assert {:ok, report} = Explore.report(scope, ws, :current, "1")
    assert report.blocked["main1"] == ["Level 47 required."]
    assert report.totals[:life] == before.totals[:life]
    {:ok, ws} = Explore.change(scope, ws, {:level, 47})
    assert {:ok, active} = Explore.report(scope, ws, :current, "1")
    refute active.blocked["main1"]
    assert active.totals.life == Map.get(before.totals, :life, 0) + 77
  end

  test "the editor and stash distinguish unverified requirements from an exact stat check", ctx do
    text = """
    Item Class: Boots
    Rarity: Unique
    Trampletoe
    Trimmed Greaves
    --------
    Armour: 122
    --------
    Requires: Level 27, 57 Str
    --------
    50% increased Attribute Requirements
    """

    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ~p"/stash")
    view |> element("#add-item") |> render_click()
    view |> form("#read-item", equipment: %{text: text}) |> render_submit()
    assert has_element?(view, "#selected-item", "Attribute requirements unverified")
    refute has_element?(view, "#selected-item", "38 STR")
    view |> form("#owned-item") |> render_submit()
    assert has_element?(view, "#stash-details", "Attribute requirements unverified")
    refute has_element?(view, "#stash-details", "38 STR")
  end

  test "a planner edit updates the build name, usage and preferred export in an open stash", ctx do
    %{scope: scope, conn: conn} = ctx
    ws = workspace(scope)
    id = ws.plan["id"]
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    conn = log_in_user(conn, scope.user)
    {:ok, stash, _} = live(conn, ~p"/stash?#{[build: id]}")
    {:ok, planner, _} = live(conn, ~p"/builds/#{id}")
    assert has_element?(stash, "#stash-details .build", ws.plan["name"])
    revision = another_catalogue(ws, -1000)
    target = %{"ring1" => %{"item" => ring(), "stats" => []}}
    plan = Map.merge(ws.plan, %{"name" => "Revised", "gear_revision" => revision, "gear" => target})
    render_hook(planner, "save", plan)
    assert_reply planner, %{sequence: 2, id: ^id}
    assert has_element?(stash, "#stash-details", "Revised")
    assert has_element?(stash, "#stash-details", "Previous Gear version")
    refute has_element?(stash, "#stash-details .build")
    stash |> element("#add-item") |> render_click()
    assert has_element?(stash, "#add-gear option[value='#{revision}'][selected]")
    stash |> form("#search-catalogue", catalogue: %{query: "Glass Shank", slot: "main1"}) |> render_change()
    stash |> element("#catalogue-results button[phx-value-id='#{dagger()}']") |> render_click()
    stash |> form("#owned-item", equipment: %{label: "For revised build"}) |> render_submit()
    assert {:ok, updated} = Explore.open(scope, id)
    assert [%{"label" => "For revised build"}] = Map.values(updated.items)
  end

  test "an open draft cannot silently land in a Gear version its build no longer uses", ctx do
    %{scope: scope, conn: conn} = ctx
    ws = workspace(scope)
    revision = another_catalogue(ws, -1000)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/stash?#{[build: ws.plan["id"]]}")
    view |> element("#add-item") |> render_click()
    view |> form("#search-catalogue", catalogue: %{query: "Glass Shank", slot: "main1"}) |> render_change()
    view |> element("#catalogue-results button[phx-value-id='#{dagger()}']") |> render_click()
    target = %{"ring1" => %{"item" => ring(), "stats" => []}}
    {:ok, 2} = Yap.Builds.save(scope, Map.merge(ws.plan, %{"gear_revision" => revision, "gear" => target}))
    view |> form("#owned-item", equipment: %{label: "My draft"}) |> render_submit()
    assert has_element?(view, "#equipment-error", "Gear version")
    assert has_element?(view, "#equipment_label[value='My draft']")
    assert {:ok, %{rows: []}} = Stash.open(scope)
    view |> element("#item-back") |> render_click()
    assert has_element?(view, "#add-gear option[value='#{revision}'][selected]")
    # Choosing the older export explicitly is still allowed.
    view |> form("#search-catalogue", catalogue: %{gear: ws.revision}) |> render_change()
    view |> element("#catalogue-results button[phx-value-id='#{dagger()}']") |> render_click()
    view |> form("#owned-item", equipment: %{label: "Older export"}) |> render_submit()
    assert has_element?(view, "#stash-details", "Older export")
    assert {:ok, %{rows: [row]}} = Stash.open(scope)
    assert row.pin.revision == ws.revision
  end

  test "an old confirmation cannot unequip an assignment restored by a guide edit", ctx do
    %{scope: scope, conn: conn} = ctx
    ws = workspace(scope)
    id = ws.plan["id"]
    {:ok, equipped} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    target = %{"ring1" => %{"item" => ring(), "stats" => []}}
    revision = another_catalogue(ws, -1000)
    {:ok, 2} = Yap.Builds.save(scope, Map.merge(ws.plan, %{"gear_revision" => revision, "gear" => target}))
    {:ok, stash, _} = live(log_in_user(conn, scope.user), ~p"/stash")
    stash |> element("#remove-item") |> render_click()
    assert has_element?(stash, "#stash-dialog", "Previous Gear version")
    # A save can reach the database before its notification reaches this dialog.
    {:ok, 3} = Yap.Builds.save(scope, Map.put(ws.plan, "sequence", 2))
    stash |> element("#confirm-remove") |> render_click()
    assert {:ok, current} = Explore.open(scope, id)
    assert current.slots == equipped.slots
    assert has_element?(stash, "#stash-details a.build")
    assert has_element?(stash, "#flash-group", "changed elsewhere")
    refute has_element?(stash, "#stash-dialog")
    stash |> element("#remove-item") |> render_click()
    refute has_element?(stash, "#stash-dialog", "Previous Gear version")
    stash |> element("#confirm-remove") |> render_click()
    assert has_element?(stash, "#stash-details", "Spare")
  end

  test "a newly synced catalogue follows the originating build and invalidates previews on the old export", %{
    scope: scope,
    conn: conn
  } do
    ws = workspace(scope)
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/stash?#{[build: ws.plan["id"]]}")
    revision = another_catalogue(ws, 1000)
    send(view.pid, :trees_changed)
    view |> element("#add-item") |> render_click()
    assert has_element?(view, "#add-gear option[value='#{revision}'][selected]")
    render_click(view, "close")
    assert {:ok, %{revision: ^revision} = fresh} = Explore.open(scope, ws.plan["id"])
    assert {:ok, _} = Explore.change(scope, fresh, {:save, nil, item(dagger()), "main1", :current, "1"})
    assert has_element?(view, "#stash-details", "Glass Shank")
    view |> element("#add-item") |> render_click()
    assert has_element?(view, "#add-gear option[value='#{revision}'][selected]")
    assert {:error, :stale} = Explore.encounter(scope, ws, :current, "1", %{})
    assert {:error, :stale} = Explore.discover(scope, ws, :current, "1")
  end

  test "the planner opens the correct Gear catalogue and old assignments are releasable", %{conn: conn, scope: scope} do
    alias Yap.Builds
    ws = workspace(scope)
    id = ws.plan["id"]
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    revision = another_catalogue(ws, -1000)

    target = %{"ring1" => %{"item" => ring(), "stats" => []}}
    {:ok, 2} = Builds.save(scope, Map.merge(ws.plan, %{"gear_revision" => revision, "gear" => target}))
    assert {:ok, %{revision: ^revision, slots: slots}} = Explore.open(scope, id)
    assert slots == %{}
    conn = log_in_user(conn, scope.user)
    {:ok, planner, _} = live(conn, ~p"/builds/#{id}")
    path = ~p"/stash?#{[build: id]}"
    assert has_element?(planner, "#my-stash[href='#{path}']")
    assert has_element?(planner, "#planner-more a[href='#{path}']")
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#stash-details", "Previous Gear version")
    refute has_element?(view, "#stash-details a.build")
    view |> element("#add-item") |> render_click()
    assert has_element?(view, "#add-gear option[value='#{revision}'][selected]")
    {:ok, %{rows: rows}} = Stash.open(scope)
    assert Stash.filter(rows, %{Stash.filters() | "status" => "equipped"}) == []
    {:ok, view, _} = live(conn, path)
    view |> element("#remove-item") |> render_click()
    refute has_element?(view, "#stash-dialog", "will lose")
    view |> element("#confirm-remove") |> render_click()
    assert has_element?(view, "#stash-details", "Spare")

    view |> element("#manage-stash") |> render_click()
    view |> element("#transfer-stash") |> render_click()
    view |> form("#confirm-season") |> render_submit()
    assert has_element?(view, "#stash-season option[selected]", "Standard")
    view |> element("#add-item") |> render_click()
    assert has_element?(view, "#add-gear option[value='#{revision}'][selected]")
    view |> form("#search-catalogue", catalogue: %{query: "Glass Shank", slot: "main1"}) |> render_change()
    view |> element("#catalogue-results button[phx-value-id='#{dagger()}']") |> render_click()
    view |> form("#owned-item", equipment: %{label: "For pinned build"}) |> render_submit()
    assert {:ok, updated} = Explore.open(scope, id)
    assert [%{"label" => "For pinned build"}] = Map.values(updated.items)
  end

  test "the build link opens the weapon set actually using this copy", %{conn: conn, scope: scope} do
    ws = workspace(scope)
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main2", :current, "2"})
    conn = log_in_user(conn, scope.user)
    {:ok, stash, _} = live(conn, ~p"/stash")
    path = ~p"/builds/#{ws.plan["id"]}/explore?set=2"
    assert has_element?(stash, "#stash-details .build[href='#{path}']", "Set II · Main hand")
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#equip-main2", "Glass Shank")
  end

  test "manual choice shows the differences between identically named rings before saving", %{conn: conn, scope: scope} do
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/stash")
    view |> element("#add-item") |> render_click()
    view |> form("#search-catalogue", catalogue: %{query: "Two-Stone Ring", slot: "ring1"}) |> render_change()
    assert has_element?(view, "#catalogue-results button", "Fire and Cold")
    assert has_element?(view, "#catalogue-results button", "Fire and Lightning")
    view |> element("#catalogue-results button[phx-value-id='base:Metadata/Items/Rings/FourRing13a']") |> render_click()
    assert has_element?(view, "#stash-editor", "Fire and Cold")
  end

  test "a confirmation identifies the exact variant even when both names are the same", %{conn: conn, scope: scope} do
    {:ok, %{catalogues: [pin | _]}} = Stash.open(scope)
    {:ok, _} = Stash.change(scope, pin, {:save, nil, item("unique:403")})
    {:ok, %{rows: [one]}} = Stash.open(scope)
    {:ok, _} = Stash.change(scope, one.pin, {:save, nil, item("unique:391")})
    {:ok, %{rows: [first, second]}} = Stash.open(scope)
    assert first.item.variant != second.item.variant
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/stash")

    for row <- [first, second] do
      view |> element("#items-#{row.id} button") |> render_click()
      view |> element("#remove-item") |> render_click()
      assert has_element?(view, "#stash-dialog", row.item.variant)
      view |> element("#cancel-remove") |> render_click()
    end
  end

  test "the last page keeps the selected copy in view and clamps after removal", %{conn: conn, scope: scope} do
    alias Yap.Explore.Collection
    {:ok, %{catalogues: [pin | _]}} = Stash.open(scope)
    items = Map.new(1..31, fn i -> {Ecto.UUID.generate(), Map.put(item(dagger()), "label", "Knife #{i}")} end)
    original = Collection.load(scope, %{"gear_revision" => pin.revision})
    {:ok, _} = Collection.store(scope, %{original | items: items})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/stash")
    assert has_element?(view, "#stash-pages", "1–30 of 31")
    view |> element("#stash-pages [phx-value-dir=next]") |> render_click()
    assert has_element?(view, "#stash-pages", "31–31 of 31")
    assert has_element?(view, "#stash-items button[aria-pressed=true]")
    view |> element("#remove-item") |> render_click()
    view |> element("#confirm-remove") |> render_click()
    refute has_element?(view, "#stash-pages")
    assert has_element?(view, "#stash-count", "30 items")
    assert has_element?(view, "#stash-items button[aria-pressed=true]")
  end

  test "a shared third set can be reachable only in one saved milestone", %{conn: conn, scope: scope} do
    alias Yap.{Builds, Trees}
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    base = Builds.Plan.new(tree, "Duelist", false)
    step = Map.take(duelist_milestone(), ~w(title ascendancy allocated))
    ws = workspace(scope, Map.put(base, "milestones", [step]))
    id = ws.plan["id"]
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main3", 0, "3"})
    conn = log_in_user(conn, scope.user)
    {:ok, stash, _} = live(conn, ~p"/stash")
    path = ~p"/builds/#{id}/explore?#{[sequence: 1, milestone: 0, set: 3]}"
    assert has_element?(stash, "#stash-details .build[href='#{path}']", "Masteries")
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#equip-main3", "Glass Shank")
    {:ok, 2} = Builds.save(scope, %{base | "sequence" => 1})
    {:ok, stale, _} = live(conn, path)
    assert has_element?(stale, "#explore-stale")
    {:ok, hidden, _} = live(conn, ~p"/stash")
    refute has_element?(hidden, "#stash-details .build")
    assert has_element?(hidden, "#stash-details", "Set no longer available")
    assert has_element?(hidden, "#remove-item", "Unequip everywhere")
  end

  test "the quiver editor records attack ranges separately from weapon properties", %{conn: conn, scope: scope} do
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/stash")
    {:ok, %{stash: stash, catalogues: [first | _]}} = Stash.open(scope)

    copy = """
    Item Class: Quivers
    Rarity: Rare
    Fletching
    Broadhead Quiver
    --------
    Requires: Level 22
    --------
    Adds 1 to 3 Physical Damage to Attacks (implicit)
    Adds 9(8-10) to 17(15-18) Physical Damage to Attacks
    Adds 2 to 7 Fire Damage to Attacks
    Adds 12 to 22 Cold Damage to Attacks while moving
    +20 to Dexterity
    """

    render_hook(view, "paste-item", %{equipment: %{text: copy}, stash: stash.id, gear: first.revision})
    assert has_element?(view, "#owned-item .damage", "Added attack damage")
    refute has_element?(view, "#selected-item", "Attribute requirements unverified")
    refute has_element?(view, "#weapon-paste")
    assert has_element?(view, "#damage-physical-min[value='10']")
    assert has_element?(view, "#damage-physical-max[value='20']")
    assert has_element?(view, "#damage-fire-max[value='7']")
    refute has_element?(view, "#damage-cold-max[value='22']")
    view |> form("#owned-item", equipment: %{damage: %{physical: %{min: "1", max: "2"}}}) |> render_submit()
    assert has_element?(view, "#equipment-error", "1–3 physical")
    assert has_element?(view, "#damage-physical-max[value='2']")
    view |> form("#owned-item", equipment: %{damage: %{physical: %{min: "11", max: "23"}}}) |> render_submit()
    assert has_element?(view, "#stash-items .values", "11–23 physical")
    refute has_element?(view, "#stash-details", "Attribute requirements unverified")
    assert {:ok, %{rows: [row]}} = Stash.open(scope)
    assert row.data["damage"]["fire"] == %{"min" => 2, "max" => 7}
    refute row.data["damage"]["cold"]
    assert row.data["required_level"] == 22
  end
end
