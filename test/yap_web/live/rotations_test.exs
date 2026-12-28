defmodule YapWeb.RotationsTest do
  use YapWeb.ConnCase, async: false
  alias Yap.{Explore, Trees}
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
        "skills" => [%{"id" => "SkillGemWhirlingBlades", "set" => "1", "supports" => []}]
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})
    path = ~p"/builds/#{plan["id"]}/explore?view=combat"
    %{ws: ws, path: path, scope: scope, conn: log_in_user(conn, scope.user)}
  end

  @values %{contacts: "4", hit_left: "300", attack_ms: "500", herald: "20"}

  defp advise(view, id, fields) do
    view |> form("##{id}-form", combat: fields) |> put_submitter("##{id}-recommend") |> render_submit()
    render_async(view)
  end

  test "search uses form values and opens either encounter timing in the normal comparison", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.path)
    assert has_element?(view, "#combat-main-recommend")
    advise(view, "combat-main", @values)
    assert has_element?(view, "#combat-main-boss", "8 attacks")
    assert has_element?(view, "#combat-main-packs", "4 attacks")
    assert has_element?(view, "#combat-main-boss", "4.6 s")
    assert has_element?(view, "#combat-main-boss", "per hit")
    view |> element("#combat-main-use-packs") |> render_click()
    assert has_element?(view, "#combat-main-scenario option[selected][value=packs]")
    assert has_element?(view, "#combat-main-cycle[value='4']")
    assert has_element?(view, "#combat-main [data-measure=peak_decay]", "1728")
    refute has_element?(view, "#combat-main-boss")
    advise(view, "combat-main", Map.put(@values, :decay_cap, "50"))
    assert has_element?(view, "#combat-main-boss", "Attack without Wrath")
    view |> form("#combat-main-form", combat: %{attack_ms: "700"}) |> render_change()
    refute has_element?(view, "#combat-main-use-boss")
    assert has_element?(view, "#combat-main-save[disabled]")
    view |> form("#combat-main-form", combat: %{against: "2"}) |> render_submit()
    refute has_element?(view, "#combat-main-recommend")
    refute has_element?(view, "#combat-main-save")
  end

  test "applied assumptions survive reconnect, reset is temporary, forget removes only this private context", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.path)
    view |> form("#combat-main-form", combat: @values) |> render_submit()
    view |> element("#combat-main-save") |> render_click()
    assert has_element?(view, "#combat-main-forget")
    assert has_element?(view, "#combat-main-profile", "Saved")
    {:ok, view, _} = live(ctx.conn, ctx.path)
    assert has_element?(view, "#combat-main-hit_left[value='300']")
    view |> element("#combat-main button", "Reset") |> render_click()
    assert has_element?(view, "#combat-main-hit_left[value='0']")
    assert has_element?(view, "#combat-main-forget")
    {:ok, view, _} = live(ctx.conn, ctx.path)
    assert has_element?(view, "#combat-main-contacts[value='4']")
    view |> element("#combat-main-forget") |> render_click()
    refute has_element?(view, "#combat-main-forget")
    {:ok, view, _} = live(ctx.conn, ctx.path)
    assert has_element?(view, "#combat-main-hit_left[value='0']")
    assert {:ok, ws} = Explore.open(ctx.scope, ctx.ws.plan["id"])
    assert ws.plan == ctx.ws.plan
  end

  test "stale and changed profiles never reapply an old hit to new gear", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.path)
    assert {:ok, saved} = Explore.save_combat(ctx.scope, ctx.ws, :current, "1", %{"hit_left" => "500"})
    view |> element("#combat-main-save") |> render_click()
    assert has_element?(view, "#explore-stale")
    {:ok, _} = Explore.change(ctx.scope, saved, {:level, 90})
    {:ok, view, _} = live(ctx.conn, ctx.path)
    assert has_element?(view, "#combat-main-hit_left[value='0']")
    assert has_element?(view, "#combat-main-profile", "changed")
  end

  test "try the combined Monk proposal without assigning measurements to owned gear", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/builds/#{ctx.ws.plan["id"]}/explore?view=sets")
    view |> element("#set-options button", "Blade Vortex") |> render_click()
    render_async(view)
    view |> element("#combat-sets-open") |> render_click()
    render_async(view)
    assert has_element?(view, "#combat-sets-group-blades #combat-sets-blade_ms")
    refute has_element?(view, "#combat-sets-save")
    advise(view, "combat-sets", Map.merge(@values, %{blade_hits: "9", blade_hit: "250"}))
    assert has_element?(view, "#combat-sets-boss", "Blade Vortex")
    assert has_element?(view, "#combat-sets [data-measure=blade_contacts]")
    assert has_element?(view, "#combat-sets [data-measure=blade_damage]")
    assert {:ok, ws} = Explore.open(ctx.scope, ctx.ws.plan["id"])
    assert ws == ctx.ws
  end

  test "show speed changes for a measured burst without replacing the entered attack speed", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.path)
    advise(view, "combat-main", @values)
    assert has_element?(view, "#combat-main-boss .speed", "400 ms")
    assert has_element?(view, "#combat-main-boss .speed", "600 ms")
    assert has_element?(view, "#combat-main-attack_ms[value='500']")
  end

  test "changing arrows keeps the bow measurements but clears the attack observation", %{conn: c, scope: s} do
    {:ok, t} = Trees.fetch(shadow()["revision"])
    arrows = for id <- ~w(SkillGemIceShot SkillGemLightningArrow), do: %{"id" => id, "supports" => [], "set" => "1"}

    plan =
      Map.merge(Plan.new(t, "Ranger", false), %{
        "ascendancy" => "Ranger1",
        "skills" => arrows,
        "gem_revision" => shadow()["gem_revision"]
      })

    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
    bow = Map.put(measured_dagger(physical: {100, 100}, fire: {200, 200}), "item", "unique:470")
    {:ok, ws} = Explore.change(s, workspace(s, plan), {:save, nil, boots, "boots", :current, "1"})
    {:ok, ws} = Explore.change(s, ws, {:save, nil, bow, "main1", :current, "1"})
    {:ok, view, _} = live(c, ~p"/builds/#{ws.plan["id"]}/explore?view=combat")
    submit = fn data -> view |> form("#combat-main-form", combat: data) |> render_submit() end

    submit.(%{
      attack: "SkillGemIceShot",
      vortex: "20",
      placement: "925",
      placement_mode: "once",
      copies: "5",
      hit_left: "123"
    })

    submit.(%{attack: "SkillGemLightningArrow"})
    assert has_element?(view, "#combat-main-vortex[value='20']")
    assert has_element?(view, "#combat-main-placement[value='925']")
    assert has_element?(view, "#combat-main-placement_mode option[value=once][selected]")
    assert has_element?(view, "#combat-main-hit_left[value='0']")
    assert has_element?(view, "#combat-main-copies[value='1']")
  end
end
