defmodule YapWeb.PlannerLiveTest do
  use YapWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias Yap.Trees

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
    on_exit(fn -> :persistent_term.erase({Trees, next}) end)
    snapshot = Yap.Repo.get!(Trees.Snapshot, latest.revision)

    # This revision has no Sorceress, so an old example click must also
    # be rejected if the catalog changes while the picker is open.
    graph =
      snapshot.graph
      |> :zlib.gunzip()
      |> JSON.decode!()
      |> Map.put("revision", next)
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
    assert has_element?(view, "#passive-map[tabindex='-1'][aria-describedby=map-hint]")
    assert has_element?(view, "#build-inspector [role=group][aria-label='Travel attribute for new nodes']")
    refute has_element?(view, "#build-inspector select#travel-attribute")

    for {value, label} <- [{"str", "Strength"}, {"dex", "Dexterity"}, {"int", "Intelligence"}] do
      assert has_element?(view, "#build-inspector button#travel-#{value}[type=button][aria-pressed=false]", label)
      assert has_element?(view, "#travel-#{value} #stat-#{value}")
      assert has_element?(view, "#node-panel #attribute option[value=#{value}]", label)
    end

    data = plan(view, id)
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
    assert has_element?(library, "#account-builds a[href='/builds/#{id}']")
    {:ok, editor, _} = live(conn, ~p"/builds/#{id}")
    assert plan(editor, id)["sequence"] == 1
    render_hook(editor, "copy", draft)
    assert_reply editor, %{id: copy}
    refute copy == id
    {:ok, other, _} = live(build_conn(), ~p"/builds/#{id}")
    assert plan(other, id) == nil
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
