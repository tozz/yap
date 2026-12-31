defmodule YapWeb.PlannerLiveTest do
  use YapWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias Yap.Trees

  test "the planner and account pages share the minimum width notice", %{conn: conn} do
    for path <- [~p"/", ~p"/users/log-in"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, ".app-width-notice #app-width-title")
      assert has_element?(view, ".app-width-notice p", "768")
    end
  end

  test "the live socket accepts repetitive snapshots without deflate inflation limits" do
    conn =
      Plug.Test.conn(:get, "http://localhost/live/websocket?vsn=2.0.0")
      |> Map.put(:req_headers, [{"host", "localhost"}])
      |> put_req_header("connection", "Upgrade")
      |> put_req_header("upgrade", "websocket")
      |> put_req_header("sec-websocket-key", Base.encode64(:crypto.strong_rand_bytes(16)))
      |> put_req_header("sec-websocket-version", "13")
      |> put_req_header("sec-websocket-extensions", "permessage-deflate")
      |> YapWeb.Endpoint.call([])

    assert [{:websocket, {Phoenix.LiveView.Socket, _, opts}}] = Plug.Test.sent_upgrades(conn)
    refute opts[:compress]
  end

  test "an open workspace receives newly available artwork without replacing its build", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    view |> element("#start-build") |> render_click()
    assert "/builds/" <> id = assert_patch(view)
    draft = plan(view, id)
    revision = Yap.Gems.latest()["1.0.1"]
    send(view.pid, {:gem_icons, revision})
    assert_push_event view, "gem-icons", %{revision: ^revision}
    gear = Yap.Gear.latest()["1.0.1"]
    send(view.pid, {:gear_icons, gear})
    assert_push_event view, "gear-icons", %{revision: ^gear}
    assert plan(view, id) == draft
  end

  test "the Gear editor fetches only paged matches and display details for a compatible pin", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    view |> element("#start-build") |> render_click()
    assert "/builds/" <> id = assert_patch(view)
    draft = plan(view, id)
    revision = Yap.Gear.latest()["1.0.1"]
    assert has_element?(view, "#workspace-#{id}[data-gear*='#{revision}']")
    assert has_element?(view, "#view-gear[aria-controls='gear-view']", "Gear")
    assert has_element?(view, "#gear-view[hidden] #gear-slots")
    assert has_element?(view, "#gear-picker #gear-query[aria-controls='gear-results']")
    assert has_element?(view, "#gear-picker select#target-stat")
    assert has_element?(view, "#gear-picker select#interim-stat")
    assert has_element?(view, "#gear-picker #save-gear")
    assert has_element?(view, "#gear-search #gear-search-message[role=alert] + #gear-retry")
    refute has_element?(view, "#gear-options #gear-retry")
    assert has_element?(view, "#gear-picker .dialog-footer #gear-message[role=alert]")
    pin = %{tree: draft["revision"], revision: revision}
    params = Map.merge(pin, %{slot: "main1", kind: "unique", query: "Widowhail", offset: 0})
    render_hook(view, "gear_search", params)
    assert_reply view, %{items: [result], total: 1}
    assert %{id: "unique:214", name: "Widowhail", icon: url} = result
    assert Map.keys(result) |> Enum.sort() == [:detail, :icon, :id, :name]
    assert url =~ "/gear/#{revision}/icons/"
    image = get(conn, url)
    assert <<"RIFF", _::32, "WEBP", _::binary>> = response(image, 200)
    assert get_resp_header(image, "content-type") == ["image/webp"]
    assert get_resp_header(image, "cache-control") == ["public, max-age=31536000, immutable"]
    assert get_resp_header(image, "set-cookie") == []
    missing = get(conn, ~p"/gear/#{revision}/icons/invalid.webp")
    assert response(missing, 404)
    assert get_resp_header(missing, "cache-control") == ["no-store"]
    assert Phoenix.Router.route_info(YapWeb.Router, "GET", "/gear/#{revision}", "localhost") == :error
    render_hook(view, "gear_items", Map.put(pin, :items, ["type:Bow", "unique:214"]))
    assert_reply view, %{revision: ^revision, items: items}
    assert items["type:Bow"].stats["LocalIncreasedAttackSpeed"] =~ "Attack Speed"
    assert hd(items["unique:214"].effects) =~ "Equipped Quiver"
    assert items["unique:214"].unique_name == "Widowhail"

    assert Map.keys(items["unique:214"]) |> Enum.sort() == [
             :detail,
             :effects,
             :icon,
             :id,
             :name,
             :slots,
             :stats,
             :unique_name
           ]

    for invalid <- [
          %{params | tree: "missing"},
          %{params | revision: Yap.Gear.latest()["1.0.0"]},
          %{params | query: []}
        ] do
      render_hook(view, "gear_search", invalid)
      assert_reply view, %{error: :invalid}
    end

    assert plan(view, id) == draft
  end

  test "a full milestone list with three weapon sets survives saving, sharing and copying", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    {:ok, view, _} = live(conn, ~p"/")
    view |> element("#class-duelist") |> render_click()
    view |> element("#start-build") |> render_click()
    assert "/builds/" <> id = assert_patch(view)

    allocation = %{
      "allocated" => %{"34463" => true, "50042" => true},
      "ascendancy" => "Duelist1",
      "sets" => %{"1" => %{"8478" => true}, "2" => %{"13437" => true}, "3" => %{"18262" => true}}
    }

    gem_revision = Yap.Gems.latest()["1.0.1"]
    skills = [%{"id" => "SkillGemSpark", "set" => "13", "supports" => ["SupportGemAcceleration"]}]
    allocation = Map.put(allocation, "skills", skills)
    gear_revision = Yap.Gear.latest()["1.0.1"]

    gear = %{
      "main3" => %{"item" => "unique:214", "importance" => "essential"},
      "off3" => %{"item" => "type:Quiver", "stats" => ["LightningDamage"]}
    }

    allocation = Map.put(allocation, "gear", gear)
    entries = List.duplicate(Map.put(allocation, "title", String.duplicate("🌟", 60)), 100)

    draft =
      plan(view, id)
      |> Map.merge(allocation)
      |> Map.merge(%{"milestones" => entries, "gem_revision" => gem_revision, "gear_revision" => gear_revision})

    render_hook(view, "save", draft)
    assert_reply view, %{sequence: 1}
    render_hook(view, "share", %{source: "account", sequence: 1})
    assert_reply view, %{path: path}
    {:ok, reader, _} = live(conn, path)
    assert has_element?(reader, "#view-gear", "Gear")
    render_hook(reader, "gear_items", %{tree: draft["revision"], revision: gear_revision, items: ["unique:214"]})
    assert_reply reader, %{items: %{"unique:214" => %{name: "Widowhail"}}}
    copy = Ecto.UUID.generate()
    render_hook(reader, "copy", %{copy_id: copy})
    assert_reply reader, %{id: ^copy, sequence: 1}
    {:ok, reopened, _} = live(conn, ~p"/builds/#{copy}")

    assert %{"milestones" => ^entries, "sets" => sets, "skills" => ^skills, "gem_revision" => ^gem_revision} =
             plan(reopened, copy)

    assert sets == allocation["sets"]
    assert %{"gear_revision" => ^gear_revision, "gear" => ^gear} = plan(reopened, copy)
  end

  test "a new head updates the default picker without changing an explicit version or an open build", %{conn: conn} do
    [latest, previous | _] = Trees.versions()
    {:ok, default_picker, _} = live(conn, ~p"/")
    {:ok, pinned_picker, _} = live(conn, ~p"/")
    pinned_picker |> form("#tree-version", %{revision: previous.revision}) |> render_change()
    {:ok, editor, _} = live(conn, ~p"/")
    editor |> element("#start-build") |> render_click()
    assert "/builds/" <> id = assert_patch(editor)
    original = plan(editor, id)
    assert original["revision"] == latest.revision

    next = String.duplicate("e", 40)
    on_exit(fn -> Trees.clear_cache(next) end)
    {:ok, tree} = Trees.fetch(latest.revision)
    snapshot = Yap.Repo.get!(Trees.Snapshot, latest.revision)

    # This revision has no Sorceress, so an old example click must also
    # be rejected if the catalog changes while the picker is open.
    graph =
      snapshot.graph
      |> :zlib.gunzip()
      |> JSON.decode!()
      |> Map.merge(%{"revision" => next, "choices" => tree.choices})
      |> Map.update!("classes", fn roster -> Enum.reject(roster, &(&1["name"] == "Sorceress")) end)
      |> JSON.encode!()
      |> :zlib.gzip()

    Yap.Repo.insert!(%Trees.Snapshot{
      revision: next,
      version: latest.version,
      published_at: DateTime.add(latest.published_at, 60),
      skills: snapshot.skills,
      graph: graph
    })

    for view <- [default_picker, pinned_picker, editor], do: send(view.pid, :trees_changed)

    assert has_element?(default_picker, "#revision option[value='#{next}'][selected]", "eeeeeeee · Latest")
    refute has_element?(default_picker, "#open-example")
    assert has_element?(pinned_picker, "#open-example")
    render_click(default_picker, "start", %{"example" => "true"})
    assert has_element?(default_picker, "#flash-group", "Arc Stormweaver is unavailable")
    default_picker |> element("#start-build") |> render_click()
    assert "/builds/" <> new_id = assert_patch(default_picker)
    assert plan(default_picker, new_id)["class"] == "Warrior"
    assert has_element?(pinned_picker, "#revision option[value='#{previous.revision}'][selected]")
    assert has_element?(editor, "#workspace-#{id}[data-latest='#{next}']")
    assert plan(editor, id) == original
  end

  test "guests can pick a class and open the correct revision", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#class-sorceress[aria-pressed=true]")
    assert has_element?(view, "#class-shadow")
    view |> element("#class-shadow") |> render_click()
    assert has_element?(view, "#class-shadow[aria-pressed=true]")
    old = List.last(Trees.versions())
    view |> form("#tree-version", %{revision: old.revision}) |> render_change()
    assert has_element?(view, "#class-shadow[aria-pressed=true]")
    view |> element("#class-witch") |> render_click()
    assert has_element?(view, "#class-picker .identity", "Abyssal Lich")
    view |> element("#start-build") |> render_click()
    assert "/builds/" <> id = assert_patch(view)
    refute has_element?(view, "#workspace-#{id}[data-user-id]")
    assert has_element?(view, "#node-search[aria-controls=search-results]")
    assert has_element?(view, "#milestones #add-milestone")
    assert has_element?(view, "#browse-milestones[popovertarget=milestone-picker]")
    assert has_element?(view, "#milestone-picker[popover] #milestone-list")
    assert has_element?(view, "#milestone-form #milestone-title[type=text]")
    assert has_element?(view, "#milestone-title[pattern][required]")
    assert has_element?(view, "#build-name[pattern][required]")
    refute has_element?(view, "#milestone-title[maxlength], #build-name[maxlength]")
    assert has_element?(view, "#preview-actions[hidden] #use-milestone")
    assert has_element?(view, "#build-inspector progress#passive-meter")
    assert has_element?(view, "#build-inspector span#available")
    assert has_element?(view, "#build-inspector span#asc-available")
    assert has_element?(view, "#node-choices")
    assert has_element?(view, "#set-shared[aria-pressed=true]")
    assert has_element?(view, "#set-3[hidden]")
    assert has_element?(view, "#passive-map[tabindex='-1'][aria-describedby=map-hint]")
    assert has_element?(view, "#build-inspector [role=group][aria-label='Travel attribute for new nodes']")
    refute has_element?(view, "#travel-options select")

    for key <- ~w(damage defences efficiency) do
      assert has_element?(view, "#wisdom-options[hidden] button#travel-#{key} #bonus-#{key}")
      assert has_element?(view, "#node-travel[hidden] #node-wisdom[hidden] button#node-travel-#{key}")
    end

    for {value, label} <- [{"str", "Strength"}, {"dex", "Dexterity"}, {"int", "Intelligence"}] do
      assert has_element?(view, "#build-inspector button#travel-#{value}[type=button][aria-pressed=false]", label)
      assert has_element?(view, "#travel-#{value} #stat-#{value}")
      assert has_element?(view, "#node-travel button#node-travel-#{value}[aria-label='#{label}']")
      assert has_element?(view, "#node-panel #attribute option[value=#{value}]", label)
    end

    data = plan(view, id)
    refute Map.has_key?(data, "level")
    refute Map.has_key?(data, "quests")
    assert data["class"] == "Witch"
    assert data["revision"] == old.revision
    render_hook(view, "save", data)
    assert_reply view, %{error: :invalid}
  end

  test "the example can be saved and reopened by its owner", %{conn: conn} do
    %{conn: conn, user: user} = register_and_log_in_user(%{conn: conn})
    {:ok, view, _} = live(conn, ~p"/")
    view |> element("#open-example") |> render_click()
    assert "/builds/" <> id = assert_patch(view)
    assert has_element?(view, "#workspace-#{id}[data-user-id='#{user.id}']")
    draft = plan(view, id)
    assert draft["example"] and draft["ascendancy"] == "Sorceress1"
    render_hook(view, "save", draft)
    assert_reply view, %{sequence: 1}
    {:ok, library, _} = live(conn, ~p"/builds")
    assert has_element?(library, "#device-builds[data-user-id='#{user.id}']")
    assert has_element?(library, "#account-builds a[href='/builds/#{id}']")
    {:ok, editor, _} = live(conn, ~p"/builds/#{id}")
    assert plan(editor, id)["sequence"] == 1
    copy = Ecto.UUID.generate()
    retry = Map.put(draft, "copy_id", copy)
    render_hook(editor, "copy", retry)
    assert_reply editor, %{id: ^copy, sequence: 1}
    render_hook(editor, "copy", retry)
    assert_reply editor, %{id: ^copy, sequence: 1}
    refute copy == id
    {:ok, other, _} = live(build_conn(), ~p"/builds/#{id}")
    assert plan(other, id) == nil
  end

  test "a shared account build is immutable and a signed-in visitor copies only the snapshot", %{conn: conn} do
    %{conn: owner, user: author} = register_and_log_in_user(%{conn: conn})
    {:ok, editor, _} = live(owner, ~p"/")
    editor |> element("#start-build") |> render_click()
    assert "/builds/" <> id = assert_patch(editor)
    draft = plan(editor, id)
    entry = %{"allocated" => %{}, "title" => "Intro", "ascendancy" => nil}
    draft = Map.put(draft, "milestones", [entry])
    assert has_element?(editor, "#share-build")
    assert has_element?(editor, "#export-build[disabled]", "Export build")
    assert has_element?(editor, "#view-skills[aria-controls='skills-view']", "Skills")
    assert has_element?(editor, "#view-notes[aria-controls='notes-view']", "Notes")
    assert has_element?(editor, "#notes-view[hidden] textarea#overview-text[aria-labelledby=overview-heading]")
    assert has_element?(editor, "#replace-milestone #confirm-replace", "Replace milestone")
    assert has_element?(editor, "#share-notes-option[hidden] #share-notes:not([checked])")
    assert has_element?(editor, "#export-notes-option[hidden] #export-notes:not([checked])")
    assert has_element?(editor, "#skills-view[hidden] #skill-rows")
    assert has_element?(editor, "#gem-picker #gem-query[aria-controls='gem-results']")
    assert has_element?(editor, "#gem-results[role='listbox']")
    assert has_element?(editor, "[data-gems*='#{Yap.Gems.latest()["1.0.1"]}']")
    assert has_element?(editor, "#planner-more #export-build-mobile")
    assert has_element?(editor, "#export-dialog select#export-snapshot")
    assert has_element?(editor, "#export-dialog #export-gear[hidden] #export-gear-list")
    assert has_element?(editor, "#export-dialog #export-variants[hidden]")
    assert has_element?(editor, "#export-dialog #export-download[download][hidden]")
    assert has_element?(editor, "#planner-more #share-build-mobile")
    assert has_element?(editor, "#share-result[hidden] #share-url[readonly]")
    render_hook(editor, "save", draft)
    assert_reply editor, %{sequence: 1}
    render_hook(editor, "share", %{source: "account", sequence: 2})
    assert_reply editor, %{error: :conflict}
    render_hook(editor, "share", %{source: "device", plan: %{draft | "sequence" => 1}})
    assert_reply editor, %{error: :invalid}
    render_hook(editor, "share", %{source: "account", sequence: 1, plan: %{"name" => "Private draft"}})
    assert_reply editor, %{path: path}
    assert "/s/" <> token = path
    render_hook(editor, "save", %{draft | "sequence" => 1, "name" => "Later private edit"})
    assert_reply editor, %{sequence: 2}
    response = get(build_conn(), path) |> html_response(200) |> LazyHTML.from_document()
    assert LazyHTML.attribute(LazyHTML.query(response, "meta[name=robots]"), "content") == ["noindex, nofollow"]
    assert LazyHTML.attribute(LazyHTML.query(response, "meta[name=referrer]"), "content") == ["no-referrer"]
    {:ok, reader, html} = live(build_conn(), path)
    assert has_element?(reader, "#workspace-share-#{token}[data-shared=true]")
    assert has_element?(reader, "#copy-shared")
    assert has_element?(reader, "#export-build")
    assert has_element?(reader, "#view-skills")
    assert has_element?(reader, "#view-notes")
    assert has_element?(reader, "#notes-view .scroll[tabindex='0'] p#overview-text")
    refute has_element?(reader, "#notes-view textarea, #share-notes, #replace-milestone")
    assert has_element?(reader, "#export-dialog")
    assert has_element?(reader, "#milestones #browse-milestones")
    refute has_element?(reader, "#add-milestone, #milestone-form, #use-milestone")
    assert has_element?(reader, "#save-status", "Read-only")
    refute has_element?(reader, "#share-build")
    refute html =~ author.id
    refute html =~ id
    refute html =~ "Private draft"
    refute html =~ "Later private edit"
    public = plan(reader, "share-" <> token)
    assert public["name"] == draft["name"]
    assert public["sequence"] == 1
    assert public["milestones"] == [entry]
    render_hook(reader, "save", draft)
    assert_reply reader, %{error: :invalid}
    render_hook(reader, "share", %{source: "account", sequence: 1})
    assert_reply reader, %{error: :invalid}

    %{conn: recipient} = register_and_log_in_user(%{conn: build_conn()})
    {:ok, other, _} = live(recipient, ~p"/builds/#{id}")
    render_hook(other, "share", %{source: "account", sequence: 2})
    assert_reply other, %{error: :conflict}
    {:ok, shared, _} = live(recipient, path)
    render_hook(shared, "save", draft)
    assert_reply shared, %{error: :invalid}
    render_hook(shared, "copy", %{"copy_id" => id})
    assert_reply shared, %{error: :conflict}
    render_hook(shared, "copy", %{"copy_id" => "invalid"})
    assert_reply shared, %{error: :invalid}
    copy = Ecto.UUID.generate()
    request = %{"copy_id" => copy, "name" => "Tampered", "milestones" => []}
    render_hook(shared, "copy", request)
    assert_reply shared, %{id: ^copy, sequence: 1}
    # A reply lost after commit must not create another account build on retry.
    render_hook(shared, "copy", request)
    assert_reply shared, %{id: ^copy, sequence: 1}
    assert copy != id
    {:ok, editable, _} = live(recipient, ~p"/builds/#{copy}")
    saved = plan(editable, copy)
    assert saved["name"] == draft["name"] <> " (copy)"
    assert saved["milestones"] == [entry]
    assert saved["revision"] == public["revision"]
    assert Yap.Builds.shared(nil, token) == public
  end

  test "sharing and copying one revision with and without its guide never mixes the two", %{conn: conn} do
    %{conn: owner} = register_and_log_in_user(%{conn: conn})
    %{conn: visitor} = register_and_log_in_user(%{conn: conn})
    {:ok, editor, _} = live(owner, ~p"/")
    editor |> element("#start-build") |> render_click()
    assert "/builds/" <> id = assert_patch(editor)
    entry = %{"allocated" => %{}, "title" => "Act 2", "ascendancy" => nil, "notes" => "First <step>"}
    later = %{entry | "title" => "Act 3", "notes" => "Second step"}
    draft = Map.merge(plan(editor, id), %{"notes" => "Private overview", "milestones" => [entry, later]})
    render_hook(editor, "save", draft)
    assert_reply editor, %{sequence: 1}
    render_hook(editor, "share", %{source: "account", sequence: 1, include_notes: true})
    assert_reply editor, %{path: guided}
    render_hook(editor, "share", %{source: "account", sequence: 1, include_notes: "true"})
    assert_reply editor, %{path: bare}
    refute bare == guided
    render_hook(editor, "save", %{draft | "sequence" => 1, "notes" => "Changed", "milestones" => []})
    assert_reply editor, %{sequence: 2}

    for path <- [guided, bare] do
      {:ok, reader, _} = live(visitor, path)
      "/s/" <> token = path
      public = plan(reader, "share-" <> token)
      copy = Ecto.UUID.generate()
      render_hook(reader, "copy", %{copy_id: copy, notes: "Untrusted"})
      assert_reply reader, %{id: ^copy, sequence: 1}
      {:ok, reopened, _} = live(visitor, ~p"/builds/#{copy}")
      saved = plan(reopened, copy)

      for snapshot <- [public, saved] do
        if path == guided do
          assert snapshot["notes"] == draft["notes"]
          assert snapshot["milestones"] == draft["milestones"]
        else
          refute Map.has_key?(snapshot, "notes")
          assert snapshot["milestones"] == Enum.map([entry, later], &Map.delete(&1, "notes"))
        end
      end
    end
  end

  test "guests can share saved device plans and invalid links never open an editor", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    view |> element("#start-build") |> render_click()
    assert "/builds/" <> id = assert_patch(view)
    local = plan(view, id)
    render_hook(view, "share", %{source: "device", plan: local})
    assert_reply view, %{error: :invalid}
    render_hook(view, "share", %{source: "device", plan: %{local | "sequence" => 3}})
    assert_reply view, %{path: path}
    {:ok, shared, _} = live(conn, path)
    assert has_element?(shared, "#share-dialog", "on this device")
    refute has_element?(shared, "#publish-build")
    annotated = Map.merge(local, %{"sequence" => 3, "notes" => "Private unless selected"})
    render_hook(view, "share", %{source: "device", plan: annotated})
    assert_reply view, %{path: ^path}
    render_hook(view, "share", %{source: "device", plan: annotated, include_notes: true})
    assert_reply view, %{path: "/s/" <> token}
    assert Yap.Builds.shared(nil, token)["notes"] == annotated["notes"]
    {:ok, invalid, _} = live(conn, ~p"/s/incomplete")
    assert has_element?(invalid, "#unavailable-share")
    refute has_element?(invalid, ".tree-workspace")
    render_hook(invalid, "copy", local)
    assert_reply invalid, %{error: :invalid}
  end

  defp plan(view, id) do
    view
    |> element("#workspace-#{id}")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#workspace-#{id}")
    |> LazyHTML.attribute("data-plan")
    |> hd()
    |> JSON.decode!()
  end
end
