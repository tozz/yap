defmodule Yap.Stash.RolloverTest do
  use Yap.DataCase, async: true
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Builds, Explore, Stash}
  alias Yap.Explore.{Collection, Routing}
  alias Yap.Stash.{Rollover, Season}

  setup do
    scope = user_scope_fixture()
    [first, standard] = Season.list(scope)
    %{scope: scope, first: first, standard: standard}
  end

  defp change(scope, stash, operation, typed \\ nil) do
    {:ok, impact} = Rollover.preview(scope, stash, operation)
    {:ok, saved} = Rollover.confirm(scope, impact, typed)
    saved
  end

  defp equip(scope) do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {25, 87}), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:equip, ws.slots["main1"], "off2", :current, "2"})
    ws
  end

  test "new seasons default new builds, including empty ones, without moving existing assignments", ctx do
    %{scope: scope, first: first} = ctx
    before = workspace(scope)
    equipped = equip(scope)
    next = change(scope, first, {:start, "Dawn", :archive})
    assert next.active
    assert {:ok, %{rows: [], stash: ^next}} = Stash.open(scope)
    assert workspace(scope).stash.id == next.id
    assert {:ok, %{rows: [row]}} = Stash.open(scope, {:build, before.plan["id"]})
    assert length(row.active) == 2
    assert row.id == equipped.slots["main1"]
    {:ok, old} = Explore.open(scope, before.plan["id"])
    assert old.items == equipped.items
    refute old.stash.active
    assert {:ok, _} = Explore.change(scope, old, {:equip, row.id, "main2", :current, "2"})
    current = change(scope, old.stash, :activate)
    assert current.active and current.id == first.id
    assert length(Season.list(scope)) == 3
    assert {:ok, %{rows: [row]}} = Stash.open(scope)
    assert length(row.used) == 3
    assert {:ok, %{rows: []}} = Stash.open(scope, next.id)
  end

  test "renaming preserves bindings and the permanent stash. Names must be usable and unique per owner", ctx do
    %{scope: scope, first: first, standard: standard} = ctx
    ws = equip(scope)
    renamed = change(scope, first, {:rename, "  Breach  "})
    assert renamed.name == "Breach" and renamed.id == first.id
    assert {:ok, new} = Explore.open(scope, ws.plan["id"])
    assert new.stash == renamed and new.version == ws.version
    assert {:error, :duplicate} = Rollover.preview(scope, renamed, {:start, "breach", :archive})
    assert {:error, :duplicate} = Rollover.preview(scope, renamed, {:rename, "STANDARD"})

    for name <- [" ", <<0>>, <<255>>, "x\ny", String.duplicate("字", 41), nil, %{}] do
      assert {:error, :name} = Rollover.preview(scope, renamed, {:start, name, :archive})
    end

    for action <- [:transfer, {:start, "Next", :archive}, {:rename, "Other"}] do
      assert {:error, :invalid} = Rollover.preview(scope, standard, action)
    end

    active = change(scope, standard, :activate)
    assert {:error, :invalid} = Rollover.preview(scope, active, {:start, "Next", :wipe})
    assert {:error, :invalid} = Rollover.preview(scope, active, {:start, "Next", :transfer})
    assert change(scope, active, {:start, "Next", :archive}).active
  end

  test "transfer merges into Standard by revision without changing any copy IDs, settings, plans or old exports", ctx do
    %{scope: scope, first: first, standard: standard} = ctx
    {:ok, %{catalogues: pins}} = Stash.open(scope)
    {:ok, spare} = Stash.change(scope, List.last(pins), {:save, nil, item(ring(), %{"life" => 111})})
    {:ok, %{catalogues: [target | _]}} = Stash.open(scope, standard.id)
    {:ok, target_id} = Stash.change(scope, target, {:save, nil, item(dagger())})
    ws = equip(scope)
    {:ok, ws} = Explore.change(scope, ws, {:level, 42})
    no_items = workspace(scope)
    {:ok, share} = Builds.share(scope, ws.plan["id"], 1)
    original = Builds.shared(nil, share)
    {:ok, %{rows: original_rows}} = Stash.open(scope)
    {:ok, review} = Rollover.preview(scope, first, {:start, "Fresh", :transfer})
    assert review.count == 2 and review.standard_count == 1 and review.assignments == 2
    assert length(review.builds) == 2
    assert {:ok, fresh} = Rollover.confirm(scope, review)
    assert {:ok, %{rows: [], stash: ^fresh}} = Stash.open(scope)
    assert {:error, :unavailable} = Stash.open(scope, first.id)
    assert {:ok, %{rows: rows}} = Stash.open(scope, standard.id)
    assert MapSet.new(Enum.map(rows, & &1.id)) == MapSet.new([spare, target_id, ws.slots["main1"]])

    for row <- original_rows do
      assert Enum.find(rows, &(&1.id == row.id)).data == row.data
      assert {:error, :stale} = Stash.change(scope, row.pin, {:delete, row.id})
    end

    assert {:ok, migrated} = Explore.open(scope, ws.plan["id"])
    assert migrated.slots == ws.slots and migrated.level == 42
    assert migrated.stash.id == standard.id and migrated.plan == ws.plan
    assert Season.for_build(scope, no_items.plan["id"]).id == standard.id
    assert {:error, :stale} = Explore.change(scope, ws, {:level, 82})
    assert Builds.shared(nil, share) == original
    refute JSON.encode!(original) =~ standard.id
    assert Enum.count(Season.list(scope), & &1.active) == 1
  end

  test "a move into an empty Standard invalidates old comparisons even with identical version numbers", ctx do
    %{scope: scope, first: first} = ctx
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:level, 66})
    active = change(scope, first, :transfer)
    assert active.standard and active.active
    {:ok, migrated} = Explore.open(scope, ws.plan["id"])
    assert ws.version == migrated.version
    assert Routing.source(migrated) != Routing.source(ws)
    assert {:error, :stale} = Explore.change(scope, ws, {:level, 67})
    assert {:error, :stale} = Explore.encounter(scope, ws, :current, "1", %{})
    assert workspace(scope).stash.id == active.id
  end

  test "wipe needs a fresh review and the stash name, removes all versions, keeps profiles, goals and guide data",
       ctx do
    %{scope: scope, first: first} = ctx
    ws = equip(scope)
    {:ok, tree} = Yap.Trees.fetch(ws.plan["revision"])
    {:ok, ws} = Explore.save_goal(scope, ws, :current, poison_goal(tree, ws.plan, :stacking))
    {:ok, ws} = Explore.change(scope, ws, {:level, 57})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 17})
    {:ok, %{catalogues: pins}} = Stash.open(scope)
    {:ok, _} = Stash.change(scope, List.last(pins), {:save, nil, item(ring())})
    {:ok, old} = Rollover.preview(scope, first, :wipe)
    assert {:error, :confirm_name} = Rollover.confirm(scope, old)
    assert {:error, :confirm_name} = Rollover.confirm(scope, old, "Other")
    assert {:ok, _} = Stash.change(scope, hd(pins), {:save, nil, item("unique:97")})
    assert {:error, :stale} = Rollover.confirm(scope, old, first.name)
    {:ok, review} = Rollover.preview(scope, first, :wipe)
    assert review.count == 3 and review.assignments == 2
    assert {:ok, ^first} = Rollover.confirm(scope, review, first.name)
    assert {:ok, %{rows: []}} = Stash.open(scope)
    {:ok, empty} = Explore.open(scope, ws.plan["id"])
    assert empty.slots == %{} and empty.items == %{}
    assert empty.level == 57 and empty.viper_level == 17
    assert empty.plan == ws.plan and empty.goals == ws.goals
    assert {:error, :stale} = Explore.change(scope, ws, {:level, 20})
    assert {:error, :stale} = Rollover.confirm(scope, review, first.name)
  end

  test "another owner, a stale build list or changes to Standard cannot pass a transfer confirmation", ctx do
    %{scope: scope, first: first, standard: standard} = ctx
    other = user_scope_fixture()
    ws = equip(scope)
    assert {:error, :unavailable} = Stash.open(other, first.id)
    assert {:error, :unavailable} = Rollover.preview(other, first, :transfer)
    {:ok, review} = Rollover.preview(scope, first, :transfer)
    assert {:error, :unavailable} = Rollover.confirm(other, review)
    assert {:error, :unavailable} = Collection.store(other, Collection.load(scope, ws.plan))
    assert {:error, :conflict} = Builds.save_copy(other, shadow(), first.id)
    workspace(scope)
    assert {:error, :stale} = Rollover.confirm(scope, review)
    {:ok, review} = Rollover.preview(scope, first, :transfer)
    {:ok, %{catalogues: [pin | _]}} = Stash.open(scope, standard.id)
    {:ok, _} = Stash.change(scope, pin, {:save, nil, item(dagger())})
    assert {:error, :stale} = Rollover.confirm(scope, review)
    assert {:ok, %{rows: [_]}} = Stash.open(scope)
    assert {:ok, %{rows: []}} = Stash.open(other)
  end

  test "the name shown for a wipe identifies just one stash", ctx do
    %{scope: scope, first: first} = ctx
    assert {:error, :duplicate} = Rollover.preview(scope, first, {:start, "Season  1", :archive})
    saved = change(scope, first, {:rename, "  Frost   and   Flame "})
    assert saved.name == "Frost and Flame"
    equip(scope)
    assert %Season{} = change(scope, saved, :wipe, "Frost and Flame")
  end

  test "case-only renames work without allowing invisible lookalikes of a protected name", ctx do
    %{scope: scope, first: first} = ctx
    lowercase = change(scope, first, {:rename, "season 1"})
    assert lowercase.name == "season 1"
    assert lowercase.id == first.id

    for mark <- ["\u034F", "\uFE0F", "\u3164"] do
      assert {:error, _} = Rollover.preview(scope, lowercase, {:start, "Standard" <> mark, :archive})
      assert {:error, _} = Rollover.preview(scope, lowercase, {:rename, mark})
    end
  end

  test "the original spelling of a canonically equivalent name can confirm a wipe", ctx do
    %{scope: scope, first: first} = ctx
    name = String.duplicate("क़", 21)
    equip(scope)
    renamed = change(scope, first, {:rename, name})
    assert length(String.codepoints(renamed.name)) == 42
    assert {:ok, review} = Rollover.preview(scope, renamed, :wipe)
    assert {:error, :confirm_name} = Rollover.confirm(scope, review, <<255>>)
    assert {:error, :confirm_name} = Rollover.confirm(scope, review, name <> " ")
    assert {:ok, ^renamed} = Rollover.confirm(scope, review, name)
  end

  test "an old editor and a retry with a different stash cannot bind to a reused name", ctx do
    %{scope: scope, first: first, standard: standard} = ctx
    plan = shadow()
    assert {:ok, 1} = Builds.save_copy(scope, plan, first.id)
    assert {:ok, 1} = Builds.save_copy(scope, plan, first.id)
    assert {:error, :conflict} = Builds.save_copy(scope, plan, standard.id)
    assert {:error, :conflict} = Builds.save_copy(scope, plan, Ecto.UUID.generate())
    {:ok, %{catalogues: [pin | _]}} = Stash.open(scope)
    renamed = change(scope, first, {:rename, "Old"})
    change(scope, renamed, {:start, first.name, :archive})
    assert {:error, :stale} = Stash.change(scope, pin, {:save, nil, item(dagger())})
    assert {:ok, %{rows: []}} = Stash.open(scope, first.id)
    assert {:ok, %{rows: []}} = Stash.open(scope)
  end

  test "a full target blocks transfer before any season or build changes", ctx do
    %{scope: scope, first: first, standard: standard} = ctx
    ws = equip(scope)
    original = Collection.load(scope, %{"gear_revision" => ws.revision}, stash_id: standard.id)
    full = Map.new(1..Collection.limit(), fn _ -> {Ecto.UUID.generate(), item(ring())} end)
    {:ok, _} = Collection.store(scope, %{original | items: full})
    assert {:error, :full} = Rollover.preview(scope, first, {:start, "Fresh", :transfer})
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    assert length(Season.list(scope)) == 2
    assert change(scope, first, {:start, "Fresh", :archive}).active
  end
end
