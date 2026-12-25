defmodule Yap.ExploreTest do
  use Yap.DataCase, async: true
  alias Yap.{Builds, Explore}
  alias Yap.Calculations.Equipment
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup do
    scope = user_scope_fixture()
    %{scope: scope, ws: workspace(scope, Map.put(shadow(), "notes", "Private guide"))}
  end

  test "a collection belongs to one account and never enters a guide or a public snapshot", %{scope: scope, ws: ws} do
    stranger = user_scope_fixture()
    refute Map.has_key?(ws.plan, "notes")
    assert {:error, :unavailable} = Explore.open(stranger, ws.plan["id"])
    assert {:error, :unavailable} = Explore.open(nil, ws.plan["id"])
    assert {:error, :unavailable} = Explore.change(stranger, ws, {:level, 5})
    assert {:error, :unavailable} = Explore.report(stranger, ws, :current, "1")
    assert {:ok, next} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    assert next.version == 1
    assert {:ok, ^next} = Explore.open(scope, ws.plan["id"])
    assert {:ok, report} = Explore.report(scope, next, :current, "1")
    assert [%{weapon: :matched}] = report.skills
    assert {:ok, other_set} = Explore.report(scope, next, :current, "2")
    assert [%{weapon: :missing}] = other_set.skills
    assert {:error, :invalid} = Explore.report(scope, next, :current, "3")

    assert {:ok, token} = Builds.share(scope, ws.plan["id"], 1)

    for result <- [Builds.load(scope, ws.plan["id"]), Builds.shared(nil, token)] do
      refute Map.has_key?(result, "gear")
      refute Map.has_key?(result, "equipment")
      refute Map.has_key?(result, "items")
      assert result["sequence"] == 1
    end

    assert {:error, :unavailable} = Explore.open(scope, "share-" <> token)
    assert workspace(stranger).items == %{}
  end

  test "a ring can be used across builds but must be a different instance for the other finger", %{scope: scope, ws: ws} do
    assert {:ok, equipped} =
             Explore.change(
               scope,
               ws,
               {:save, nil, item(ring(), %{"dex" => "6", "fire" => ""}), "ring1", :current, "1"}
             )

    id = equipped.slots["ring1"]
    assert equipped.items[id]["rolls"] == %{"dex" => 6}
    assert {:error, :duplicate} = Explore.change(scope, equipped, {:equip, id, "ring2", :current, "1"})
    assert {:error, :invalid} = Explore.change(scope, equipped, {:equip, id, "main1", :current, "1"})
    assert {:error, :invalid} = Explore.change(scope, equipped, {:equip, id, "ring2", 7, "1"})
    other = workspace(scope)
    assert other.slots == %{}
    assert other.items == equipped.items
    assert {:ok, assigned} = Explore.change(scope, other, {:equip, id, "ring2", :current, "1"})
    assert {:ok, removed} = Explore.change(scope, assigned, {:unequip, "ring2"})
    assert {:error, :equipped} = Explore.change(scope, removed, {:delete, id})
    {:ok, reloaded} = Explore.open(scope, ws.plan["id"])
    assert {:ok, empty} = Explore.change(scope, reloaded, {:unequip, "ring1"})
    assert {:ok, deleted} = Explore.change(scope, empty, {:delete, id})
    assert deleted.items == %{}
  end

  test "collection inserts and updates reject a mismatched account", %{scope: scope, ws: ws} do
    stranger = user_scope_fixture()
    theirs = workspace(stranger)
    empty = Explore.Collection.load(scope, ws.plan)
    assert {:error, :unavailable} = Explore.Collection.store(stranger, empty)
    assert {:ok, _} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    assert {:ok, theirs} = Explore.change(stranger, theirs, {:level, 14})
    mine = Explore.Collection.load(scope, ws.plan)
    assert {:error, :unavailable} = Explore.Collection.store(stranger, mine)
    assert {:ok, ^theirs} = Explore.open(stranger, theirs.plan["id"])
  end

  test "stale updates never overwrite private slots or a new saved revision", %{scope: scope, ws: ws} do
    assert {:ok, updated} = Explore.change(scope, ws, {:level, 42})
    assert {:error, :stale} = Explore.change(scope, ws, {:level, 80})
    assert {:ok, 2} = Builds.save(scope, %{ws.plan | "name" => "A later edit"})
    assert {:error, :stale} = Explore.change(scope, updated, {:level, 65})
    assert {:ok, %{level: 42}} = Explore.open(scope, ws.plan["id"])
  end

  test "roll edits are validated against the original identity", %{scope: scope, ws: ws} do
    for bad <- [
          item("type:Dagger"),
          item("unique:97"),
          item("base:missing"),
          item(dagger(), %{"any" => "9"}),
          item(dagger(), %{"life" => "10text"}),
          item(dagger(), %{"life" => %{}}),
          %{}
        ] do
      assert {:error, :invalid} = Explore.change(scope, ws, {:save, nil, bad, "main1", :current, "1"})
    end

    %{items: items} = Equipment.search(ws.plan["version"], ws.revision, "main1", "dagger", 0)
    assert Enum.any?(items, &(&1.id == dagger()))
    refute Enum.any?(items, &String.starts_with?(&1.id, "type:"))
    assert {:ok, new} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    id = new.slots["main1"]
    assert {:error, :invalid} = Explore.change(scope, new, {:save, id, item("unique:336"), "main1", :current, "1"})

    assert {:ok, edited} =
             Explore.change(scope, new, {:save, id, item(dagger(), %{"life" => "50"}), "main1", :current, "1"})

    assert edited.items[id]["rolls"] == %{"life" => 50}
  end

  test "preview rechecks both hands and every affected set without changing the user or build", %{scope: scope, ws: ws} do
    action = {:save, nil, item("unique:83"), "gloves", :current, "2"}
    assert {:ok, [%{set: "2"} = preview, %{set: "1"}]} = Explore.preview(scope, ws, action)
    assert {{nil, :absent}, {1, :blocked}} = preview.metrics.extra_poison
    assert {{nil, :absent}, {nil, :unknown}} = preview.metrics.chaos
    assert {:error, :unavailable} = Explore.preview(user_scope_fixture(), ws, action)
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    assert {:ok, %{slots: %{}, items: items} = stored} = Explore.change(scope, ws, put_elem(action, 0, :spare))
    assert stored.slots == %{} and map_size(items) == 1
    assert {:ok, [diff]} = Explore.preview(scope, stored, {:save, nil, item(dagger()), "main1", :current, "1"})
    assert [%{name: "Viper Strike", weapon: :matched}] = diff.skills
    assert {:ok, ^stored} = Explore.open(scope, ws.plan["id"])
  end

  test "changes to a different build cannot supersede the latest equipment pin", %{scope: scope, ws: ws} do
    {:ok, a} = Explore.change(scope, ws, {:level, 17})
    rev1 = a.revision
    alias Yap.{Gear, Repo}
    alias Yap.Gear.Snapshot
    rev2 = :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower)
    copy = Repo.get!(Snapshot, rev1)
    {:ok, data} = Gear.fetch(rev1)
    blob = Map.put(data, "revision", rev2) |> JSON.encode!() |> :zlib.gzip()
    Repo.insert!(%{copy | revision: rev2, catalogue: blob}, log: false)
    target = %{"ring1" => %{"item" => ring(), "stats" => []}}
    assert {:ok, 2} = Builds.save(scope, Map.merge(ws.plan, %{"gear_revision" => rev2, "gear" => target}))
    {:ok, b} = Explore.open(scope, ws.plan["id"])
    assert b.revision == rev2
    {:ok, b} = Explore.change(scope, b, {:level, 33})
    assert {:ok, 3} = Builds.save(scope, Map.drop(b.plan, ~w(gear gear_revision)))
    assert {:ok, %{revision: ^rev2, level: 33}} = Explore.open(scope, ws.plan["id"])
    ws2 = workspace(scope, Map.merge(shadow(), %{"gear_revision" => rev1, "gear" => target}))
    {:ok, _} = Explore.change(scope, ws2, {:level, 70})
    assert {:ok, %{revision: ^rev2, level: 33}} = Explore.open(scope, ws.plan["id"])
  end
end
