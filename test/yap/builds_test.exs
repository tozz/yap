defmodule Yap.BuildsTest do
  use Yap.DataCase, async: true

  alias Yap.{Builds, Trees}
  alias Yap.Builds.{Plan, Revision}
  import Yap.UsersFixtures

  setup do
    [latest | _] = Trees.versions()
    {:ok, tree} = Trees.fetch(latest.revision)
    %{tree: tree, scope: user_scope_fixture(), plan: Plan.new(tree, "Sorceress", false)}
  end

  test "a retry is idempotent and only the owner can advance the pin", %{scope: owner, plan: plan} do
    stranger = user_scope_fixture()
    assert {:ok, 1} = Builds.save(owner, plan)
    assert {:ok, 1} = Builds.save(owner, plan)
    assert Builds.list(stranger) == []
    assert Builds.load(stranger, plan["id"]) == nil
    assert {:error, :conflict} = Builds.save(stranger, plan)
    assert {:error, :invalid} = Builds.save(nil, plan)

    next = %{plan | "name" => "Storm", "sequence" => 1, "allocated" => %{"4739" => true}}
    assert {:error, :conflict} = Builds.save(stranger, next)
    assert {:ok, 2} = Builds.save(owner, next)
    assert {:ok, 2} = Builds.save(owner, next)
    assert {:error, :conflict} = Builds.save(owner, %{next | "name" => "Stale"})
    assert [%{name: "Storm", sequence: 2, class: "Sorceress", level: 90}] = Builds.list(owner)
    assert %{"sequence" => 2, "allocated" => %{"4739" => true}} = Builds.load(owner, plan["id"])
    assert Repo.aggregate(Revision, :count) == 2
    assert Repo.get_by!(Revision, build_id: plan["id"], sequence: 1).plan["allocated"] == %{}
  end

  test "a saved plan cannot silently switch patch or class", %{scope: scope, plan: plan} do
    old = List.last(Trees.versions())
    original = %{plan | "revision" => old.revision}
    assert {:ok, 1} = Builds.save(scope, original)
    loaded = Builds.load(scope, plan["id"])
    assert loaded["version"] == old.version
    assert loaded["revision"] == old.revision
    assert {:error, :conflict} = Builds.save(scope, %{plan | "sequence" => 1})
    assert {:error, :conflict} = Builds.save(scope, %{loaded | "class" => "Monk"})
    assert {:ok, 1} = Builds.save(scope, %{plan | "id" => Ecto.UUID.generate()})
    assert Builds.load(scope, plan["id"]) == loaded
  end

  test "stored names can be reopened in the editor and encoded in jsonb", %{scope: scope, plan: plan} do
    for name <- ["n\0ul", "\uFEFF \u0085", String.duplicate("e\u0301", 31)] do
      assert {:error, :invalid} = Builds.save(scope, %{plan | "name" => name})
    end

    name = String.duplicate("e\u0301", 30)
    assert {:ok, 1} = Builds.save(scope, %{plan | "name" => name})
    assert %{"name" => ^name} = Builds.load(scope, plan["id"])
  end

  test "Abyssal Lich persists the selected form and shares only Lich sockets", %{scope: scope} do
    for snapshot <- Trees.versions() do
      {:ok, tree} = Trees.fetch(snapshot.revision)
      witch = tree.classes["Witch"]
      asc = Enum.find(witch["ascendancies"], &(&1["id"] == "Witch3b"))
      assert asc["start"] == Enum.find(witch["ascendancies"], &(&1["id"] == "Witch3"))["start"]
      assert map_size(asc["overrides"]) == 13
      draft = Plan.new(tree, "Witch", false)
      plan = %{draft | "ascendancy" => "Witch3b", "allocated" => %{"2995" => true, "2516" => true}}
      assert {:ok, 1} = Builds.save(scope, plan)
      loaded = Builds.load(scope, plan["id"])
      assert loaded["ascendancy"] == "Witch3b" and loaded["allocated"] == plan["allocated"]
      assert {:ok, 2} = Builds.save(scope, %{loaded | "ascendancy" => "Witch3"})
      assert Builds.load(scope, plan["id"])["allocated"] == plan["allocated"]
      assert {:error, :invalid} = Plan.validate(tree, %{plan | "class" => "Sorceress"})
      assert {:error, :invalid} = Plan.validate(tree, %{plan | "ascendancy" => "Witch1"})
      assert {:error, :invalid} = Plan.validate(tree, %{plan | "allocated" => %{"2516" => true}})
      assert {:error, :invalid} = Plan.validate(tree, %{plan | "allocated" => %{"49759" => true}})
    end
  end

  test "validates the full path, point pools and travel choices", %{tree: tree, plan: plan} do
    path = %{"4739" => true, "18845" => true, "1755" => true}
    three = %{plan | "level" => 4, "quests" => 0, "allocated" => path}
    assert {:ok, _} = Plan.validate(tree, three)
    assert {:ok, _} = Plan.validate(tree, %{plan | "allocated" => %{"4739" => true, "22419" => "int"}})
    assert {:ok, _} = Plan.validate(tree, %{plan | "ascendancy" => "Sorceress1", "allocated" => %{"49759" => true}})

    for bad <- [
          %{three | "level" => 3},
          %{three | "allocated" => Map.delete(path, "18845")},
          %{plan | "allocated" => %{"49759" => true}},
          %{plan | "ascendancy" => "Witch1"},
          %{plan | "allocated" => %{"4739" => true, "22419" => true}},
          %{plan | "allocated" => %{"54447" => true}},
          %{plan | "allocated" => %{"bad" => true}},
          %{plan | "quests" => 25},
          %{plan | "level" => 101},
          %{plan | "name" => "   "},
          %{plan | "name" => String.duplicate("x", 61)},
          %{}
        ] do
      assert {:error, :invalid} = Plan.validate(tree, bad)
    end
  end
end
