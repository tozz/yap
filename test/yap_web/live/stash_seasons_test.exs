defmodule YapWeb.StashSeasonsTest do
  use YapWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Explore, Stash}
  alias Yap.Stash.{Rollover, Season}

  setup %{conn: conn} do
    scope = user_scope_fixture()
    ws = workspace(scope, Map.put(shadow(), "name", "Assassin"))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    [first, standard] = Season.list(scope)
    conn = log_in_user(conn, scope.user)
    {:ok, view, _} = live(conn, ~p"/stash")
    %{scope: scope, ws: ws, conn: conn, view: view, first: first, standard: standard}
  end

  defp click(view, id), do: view |> element(id) |> render_click()
  defp submit(view, id, opts \\ []), do: view |> form(id, opts) |> render_submit()
  defp switch(view, id), do: view |> form("#stash-switch", stash: id) |> render_change()

  test "a stash opened from a build follows its transfer even with another season active", ctx do
    %{scope: scope, conn: conn, ws: ws, first: first} = ctx
    {:ok, review} = Rollover.preview(scope, first, {:start, "New", :archive})
    {:ok, fresh} = Rollover.confirm(scope, review)
    {:ok, view, _} = live(conn, ~p"/stash?#{[build: ws.plan["id"]]}")
    assert has_element?(view, "#stash-details", "Glass Shank")
    archived = Season.for_build(scope, ws.plan["id"])
    {:ok, transfer} = Rollover.preview(scope, archived, :transfer)
    {:ok, _} = Rollover.confirm(scope, transfer)
    assert has_element?(view, "#stash-season option[selected]", "Standard")
    assert has_element?(view, "#stash-details", "Glass Shank")
    assert Season.active(scope).id == fresh.id
  end

  test "My builds follows renamed and transferred stashes while the library is open", ctx do
    %{scope: scope, conn: conn, first: first} = ctx
    {:ok, library, _} = live(conn, ~p"/builds")
    assert has_element?(library, "#account-builds", first.name)
    {:ok, rename} = Rollover.preview(scope, first, {:rename, "Former"})
    {:ok, renamed} = Rollover.confirm(scope, rename)
    assert has_element?(library, "#account-builds", "Former")
    {:ok, transfer} = Rollover.preview(scope, renamed, :transfer)
    {:ok, _} = Rollover.confirm(scope, transfer)
    assert has_element?(library, "#account-builds", "Standard")
    refute has_element?(library, "#account-builds", "Former")
  end

  test "an unrelated level change does not prevent editing a stash item", ctx do
    %{view: view, scope: scope, ws: ws} = ctx
    {:ok, _} = Explore.change(scope, ws, {:level, 79})
    click(view, "#edit-item")
    submit(view, "#owned-item", equipment: %{label: "New label"})
    assert has_element?(view, "#stash-details", "New label")
    assert {:ok, %{level: 79} = updated} = Explore.open(scope, ws.plan["id"])
    assert updated.items[ws.slots["main1"]]["label"] == "New label"
  end

  test "while adding an item, other saves preserve the catalogue page and independent draft", ctx do
    %{view: view, scope: scope, ws: ws} = ctx
    click(view, "#add-item")
    click(view, "#catalogue-pages button[phx-value-dir=next]")
    assert has_element?(view, "#catalogue-pages", "31–60")
    {:ok, ws} = Explore.change(scope, ws, {:level, 79})
    assert has_element?(view, "#catalogue-pages", "31–60")
    view |> form("#search-catalogue", catalogue: %{query: "Glass Shank", slot: "main1"}) |> render_change()
    click(view, "#catalogue-results button[phx-value-id='#{dagger()}']")
    view |> form("#owned-item", equipment: %{label: "Second knife"}) |> render_change()
    {:ok, _} = Explore.change(scope, ws, {:spare, nil, item(ring()), "ring1", :current, "1"})
    assert has_element?(view, "#equipment_label[value='Second knife']")
    submit(view, "#owned-item")
    assert has_element?(view, "#stash-details", "Second knife")
    assert {:ok, %{level: 79} = updated} = Explore.open(scope, ws.plan["id"])
    assert map_size(updated.items) == 3
    assert updated.slots == ws.slots
  end

  test "Explore can finish an item edit after a different build changes level", ctx do
    %{scope: scope, conn: conn, ws: ws} = ctx
    other = workspace(scope)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore")
    click(view, "#equip-main1")
    click(view, "#inventory button[phx-click=edit]")
    view |> form("#owned-item", equipment: %{label: "An open draft", rolls: %{life: "27"}}) |> render_change()
    {:ok, _} = Explore.change(scope, other, {:level, 79})
    assert has_element?(view, "#equipment_label[value='An open draft']")
    assert has_element?(view, "#roll-life[value='27']")
    submit(view, "#owned-item")
    assert has_element?(view, "#equip-main1", "An open draft")
    assert {:ok, %{level: 79} = updated} = Explore.open(scope, other.plan["id"])
    assert updated.items[ws.slots["main1"]]["rolls"]["life"] == 27
  end

  test "Explore cannot reuse an equipment draft after its item changed", ctx do
    %{scope: scope, conn: conn, ws: ws, view: stash} = ctx
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore")
    click(view, "#equip-main1")
    click(view, "#inventory button[phx-click=edit]")
    view |> form("#owned-item", equipment: %{label: "An open draft"}) |> render_change()
    click(stash, "#edit-item")
    submit(stash, "#owned-item", equipment: %{label: "Changed in stash"})
    assert has_element?(view, "#explore-stale")
    refute has_element?(view, "#owned-item")
    assert {:ok, fresh} = Explore.open(scope, ws.plan["id"])
    assert fresh.items[ws.slots["main1"]]["label"] == "Changed in stash"
  end

  test "an open stash edit survives renaming and archiving the same unchanged copy", ctx do
    %{view: view, scope: scope, ws: ws, first: first} = ctx
    click(view, "#edit-item")
    view |> form("#owned-item", equipment: %{label: "Keep my edit"}) |> render_change()
    {:ok, rename} = Rollover.preview(scope, first, {:rename, "Former"})
    {:ok, renamed} = Rollover.confirm(scope, rename)
    {:ok, archive} = Rollover.preview(scope, renamed, {:start, "New", :archive})
    {:ok, active} = Rollover.confirm(scope, archive)
    assert has_element?(view, "#equipment_label[value='Keep my edit']")
    submit(view, "#owned-item")
    assert has_element?(view, "#stash-season option[selected]", "Archived · Former")
    assert has_element?(view, "#stash-details", "Keep my edit")
    assert {:ok, %{rows: [], stash: ^active}} = Stash.open(scope)
    assert {:ok, updated} = Explore.open(scope, ws.plan["id"])
    assert updated.items[ws.slots["main1"]]["label"] == "Keep my edit"
  end

  test "a transfer or wipe identifies each equipped variant by name and variant", ctx do
    %{view: view, scope: scope, ws: ws} = ctx
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:391"), "ring1", :current, "1"})
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item("unique:403"), "ring2", :current, "1"})
    {:ok, %{rows: rows}} = Stash.open(scope)
    [a, b] = for row <- rows, row.item[:variant], do: row.item
    assert a.name == b.name and a.variant != b.variant
    click(view, "#manage-stash")

    for action <- ["#transfer-stash", "#wipe-stash"] do
      click(view, action)

      for item <- [a, b] do
        assert has_element?(view, "#affected-builds dd", "#{item.name} · #{item.variant}")
      end

      click(view, "#cancel-season")
    end
  end

  test "an archive stays available from Explore while the new season starts clean", ctx do
    %{view: view, scope: scope, ws: ws, conn: conn, first: first} = ctx
    click(view, "#manage-stash")
    click(view, "#new-season")
    assert has_element?(view, "#season-mode option[value=archive][selected]")
    submit(view, "#season-setup", name: "Standard")
    assert has_element?(view, "#season-setup [role=alert]", "already uses")
    submit(view, "#season-setup", name: "Rise")
    assert has_element?(view, "#affected-builds", "Assassin")
    assert has_element?(view, "#season-impact", "1 slot")
    assert has_element?(view, "#affected-builds details dt", "Set I · Main hand · Gear")
    assert has_element?(view, "#affected-builds details dd", "Glass Shank")
    click(view, "#cancel-season")
    assert has_element?(view, "#season-name[value=Rise]")
    submit(view, "#season-setup", name: "Rise")
    submit(view, "#confirm-season")
    assert has_element?(view, "#empty-stash")
    assert has_element?(view, "#stash-season option[selected]", "Active · Rise")
    assert has_element?(view, "#stash-season option", "Archived · Season 1")
    assert {:ok, %{items: items}} = Explore.open(scope, ws.plan["id"])
    assert items == ws.items
    {:ok, explore, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore")
    path = ~p"/stash?#{[build: ws.plan["id"]]}"
    assert has_element?(explore, "#my-stash[href='#{path}']")
    assert has_element?(explore, "#explore-stash", first.name)
    {:ok, archive, _} = live(conn, path)
    assert has_element?(archive, "#stash-details", "Glass Shank")
    {:ok, character, _} = live(conn, ~p"/builds/plan")
    assert has_element?(character, "#character-stash", "Rise")
    switch(view, first.id)
    assert has_element?(view, "#stash-details", "Glass Shank")
    click(view, "#edit-item")
    submit(view, "#owned-item", equipment: %{label: "Archived knife"})
    assert has_element?(view, "#stash-details", "Archived knife")
    assert {:ok, %{rows: []}} = Stash.open(scope)
    click(view, "#manage-stash")
    click(view, "#activate-stash")
    assert has_element?(view, "#season-impact", "Rise")
    submit(view, "#confirm-season")
    assert has_element?(view, "#stash-season option[selected]", "Active · Season 1")
    assert Season.active(scope).id == first.id
  end

  test "a transfer identifies the destination, works from an archive and keeps a separate active season", ctx do
    %{view: view, scope: scope, ws: ws, first: first, standard: standard} = ctx
    click(view, "#manage-stash")
    click(view, "#rename-stash")
    submit(view, "#season-setup", name: "Dusk")
    assert has_element?(view, "#season-impact", "Dusk")
    submit(view, "#confirm-season")
    assert has_element?(view, "#stash-season option[selected]", "Dusk")
    click(view, "#manage-stash")
    click(view, "#new-season")
    submit(view, "#season-setup", name: "Dawn")
    submit(view, "#confirm-season")
    assert has_element?(view, "#empty-stash")
    switch(view, first.id)
    click(view, "#manage-stash")
    click(view, "#transfer-stash")
    assert has_element?(view, "#season-impact", "Standard will hold 1 item")
    submit(view, "#confirm-season")
    assert has_element?(view, "#stash-season option[selected]", "Standard")
    assert has_element?(view, "#stash-details", "Assassin")
    refute has_element?(view, "#stash-season option", "Dusk")
    assert Season.for_build(scope, ws.plan["id"]).id == standard.id
    assert Season.active(scope).name == "Dawn"
    click(view, "#manage-stash")
    refute has_element?(view, "#transfer-stash")
    refute has_element?(view, "#rename-stash")
  end

  test "wipe counts items outside the filters, guards the name and detects another tab", ctx do
    %{view: view, scope: scope, ws: ws, first: first} = ctx
    view |> form("#stash-filters", filter: %{query: "empty"}) |> render_change()
    assert has_element?(view, "#stash-no-results")
    click(view, "#manage-stash")
    click(view, "#wipe-stash")
    assert has_element?(view, "#season-impact", "1 item")
    assert has_element?(view, "#affected-builds", "Assassin")
    submit(view, "#confirm-season", name: "wrong")
    assert has_element?(view, "#confirm-season [role=alert]", "exactly")
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item(ring()), "ring1", :current, "1"})
    submit(view, "#confirm-season", name: first.name)
    refute has_element?(view, "#season-dialog")
    assert has_element?(view, "#flash-group", "changed elsewhere")
    assert {:ok, %{rows: [_, _]}} = Stash.open(scope)
    click(view, "#manage-stash")
    click(view, "#wipe-stash")
    assert has_element?(view, "#season-impact", "2 items")
    assert has_element?(view, "#season-impact", "2 slots")
    submit(view, "#confirm-season", name: first.name)
    assert has_element?(view, "#empty-stash")
    assert {:ok, %{items: empty}} = Explore.open(scope, ws.plan["id"])
    assert empty == %{}
  end

  test "a stash transferred in another tab cannot be edited or reopened using a stale URL", ctx do
    %{view: view, scope: scope, conn: conn, first: first} = ctx
    click(view, "#edit-item")
    {:ok, review} = Rollover.preview(scope, first, :transfer)
    {:ok, _} = Rollover.confirm(scope, review)
    submit(view, "#owned-item", equipment: %{label: "Outdated"})
    assert_redirect(view, ~p"/stash")

    for id <- [first.id, Season.active(user_scope_fixture()).id, "bad-id"] do
      assert {:error, {:redirect, %{to: "/stash"}}} = live(conn, ~p"/stash?#{[stash: id]}")
    end

    {:ok, %{rows: [row]}} = Stash.open(scope)
    refute row.label == "Outdated"
  end

  test "renaming and archiving keep an open item editor and active route intact", ctx do
    %{scope: scope, conn: conn, ws: ws, first: first} = ctx
    path = ~p"/builds/#{ws.plan["id"]}/explore"
    {:ok, view, _} = live(conn, path)
    {:ok, routes, _} = live(conn, path <> "?view=routes")
    click(view, "#equip-main1")
    click(view, "#inventory button[phx-click=edit]")
    view |> form("#owned-item", equipment: %{label: "Still editing"}) |> render_change()
    {:ok, rename} = Rollover.preview(scope, first, {:rename, "Earlier"})
    {:ok, renamed} = Rollover.confirm(scope, rename)
    {:ok, archive} = Rollover.preview(scope, renamed, {:start, "New", :archive})
    {:ok, _} = Rollover.confirm(scope, archive)
    assert has_element?(routes, "#explore-stash", "Earlier")
    refute has_element?(routes, "#explore-stale")
    assert has_element?(view, "#owned-item input[value='Still editing']")
    submit(view, "#owned-item")
    assert has_element?(view, "#equip-main1", "Still editing")
  end

  test "wiping refreshes equipped items, discovery and ownership in another tab", ctx do
    %{scope: scope, conn: conn, ws: ws, first: first} = ctx
    gloves = Map.put(item("unique:97"), "label", "Erased gloves")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, gloves, "gloves", :current, "1"})
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore")
    assert has_element?(view, "#equip-gloves", "Erased gloves")
    {:ok, wipe} = Rollover.preview(scope, first, :wipe)
    {:ok, _} = Rollover.confirm(scope, wipe, first.name)
    refute has_element?(view, "#equip-gloves", "Erased gloves")
    click(view, "#toggle-item-rules")
    view |> form("#item-search", query: "Plaguefinger") |> render_change()
    refute has_element?(view, "#item-matches .owned")
    click(view, "#explore-set-2")
    click(view, "#show-discover")
    render_click(view, "mechanic", %{"goal" => "all_hits"})
    refute has_element?(view, "#source-plaguefinger", "Erased gloves")
    assert {:error, :stale} = Explore.discover(scope, ws, :current, "1", :all_hits)
    action = {:save, ws.slots["main1"], item(dagger(), %{"life" => "41"}), "main1", :current, "1"}
    assert {:error, :stale} = Explore.preview(scope, ws, action)
  end

  test "a recovery copy follows its private build while a published guide uses the new active stash", ctx do
    %{scope: scope, conn: conn, ws: ws, first: first} = ctx
    {:ok, original, _} = live(conn, ~p"/builds/#{ws.plan["id"]}")
    {:ok, review} = Rollover.preview(scope, first, {:start, "New", :archive})
    {:ok, active} = Rollover.confirm(scope, review)
    id = Ecto.UUID.generate()

    render_hook(
      original,
      "copy",
      Map.merge(ws.plan, %{"copy_id" => id, "name" => "Recovery copy", "stash_id" => active.id})
    )

    assert_reply original, %{sequence: 1, id: ^id}
    assert Season.for_build(scope, id).id == first.id
    {:ok, token} = Yap.Builds.share(scope, ws.plan["id"], 1)
    {:ok, shared, _} = live(conn, ~p"/s/#{token}")
    copy = Ecto.UUID.generate()
    render_hook(shared, "copy", %{"copy_id" => copy, "stash_id" => first.id})
    assert_reply shared, %{sequence: 1, id: ^copy}
    assert Season.for_build(scope, copy).id == active.id
  end
end
