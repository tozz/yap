defmodule Yap.GearSyncTest do
  # A catalog broadcast reaches live editors outside the SQL sandbox.
  # Run these tests serially like the tree and gem sync tests.
  use Yap.DataCase
  alias Yap.{Gear, Trees}
  alias Yap.Gear.{Importer, Snapshot}

  def releases!, do: Process.get(:gear_releases, [])
  def supplements!, do: Process.get(:gear_supplements, %{})

  def download!(snapshot) do
    send(self(), {:download, snapshot.repoe_revision, snapshot.pob_revision})
    if Process.get({:reject, snapshot.repoe_revision}), do: raise(ArgumentError, "malformed export")
    if Process.get({:reject_items, snapshot.pob_revision}), do: raise(ArgumentError, "incomplete item supplement")

    data = %{revision: snapshot.revision, patch: snapshot.patch}
    %{snapshot | catalogue: :zlib.gzip(JSON.encode!(data)), image_sources: :zlib.gzip("{}")}
  end

  defp release(patch, letter, seconds) do
    %{
      patch: patch,
      revision: String.duplicate(letter, 40),
      version: patch <> ".10",
      published_at: DateTime.add(~U[2026-12-25 00:00:00Z], seconds)
    }
  end

  test "only an explicit patch export qualifies as a new item source" do
    a = Map.put(release("1.0.2", "a", 0), :message, "1.0.2 Export")
    b = Map.put(release("1.0.2", "b", 1), :message, "Export from 1.0.2")
    unlabelled = Map.put(release("1.0.3", "c", 2), :message, "Fix items")
    assert %{"1.0.2" => ^b} = result = Importer.supplements([b, unlabelled, a])
    refute Map.has_key?(result, "1.0.3")
    assert Importer.supplements([a, b]) == result
  end

  test "same-second releases use the database revision tiebreaker on clean and incremental sync" do
    a = release("1.0.1", "c", 1)
    b = release("1.0.1", "d", 1)
    pa = Map.put(release("1.0.1", "a", 9), :message, "Export from 1.0.1")
    pb = Map.put(release("1.0.1", "b", 9), :message, "Export from 1.0.1")
    assert Importer.supplements([pa, pb]) == Importer.supplements([pb, pa])
    :ok = Trees.subscribe()
    Process.put(:gear_releases, [a])
    Process.put(:gear_supplements, %{"1.0.1" => pa})
    assert [_] = Gear.sync!(__MODULE__)
    assert_received :trees_changed
    Process.put(:gear_releases, [a, b])
    Process.put(:gear_supplements, %{"1.0.1" => pb})
    assert [%{revision: updated}] = Gear.sync!(__MODULE__)
    assert_received :trees_changed
    assert Snapshot.new(b, pb).revision == updated
    assert Gear.latest()["1.0.1"] == updated
    assert [] == Gear.sync!(__MODULE__)
    refute_received :trees_changed
  end

  test "a late supplement creates a new revision without another RePoE release" do
    older = Gear.latest()
    previous = Repo.get!(Snapshot, older["1.0.1"])
    patch = release("1.0.1", "f", 0)
    Process.put(:gear_supplements, %{"1.0.1" => patch})
    assert [%{revision: new, repoe_revision: repoe, pob_revision: pob}] = Gear.sync!(__MODULE__)
    assert repoe == previous.repoe_revision
    assert pob == patch.revision
    assert new != previous.revision
    assert Gear.latest() == Map.put(older, "1.0.1", new)
    assert Repo.get!(Snapshot, previous.revision).catalogue == previous.catalogue
    assert_received {:download, ^repoe, ^pob}
    assert [] == Gear.sync!(__MODULE__)
    Process.delete(:gear_supplements)
    assert [] == Gear.sync!(__MODULE__)
    refute_received {:download, _, _}
    assert Gear.latest()["1.0.1"] == new
  end

  test "reject a broken head, publish other patches, retry, and never replace installed rows" do
    bad = release("1.0.1", "b", 4)
    fallback = release("1.0.1", "a", 3)
    other = release("1.0.0", "c", 1)
    unsupported = release("2.0.0", "d", 9)
    Process.put(:gear_releases, [unsupported, bad, fallback, other])
    Process.put({:reject, bad.revision}, true)
    original = Gear.latest()

    assert_raise RuntimeError, ~r/Imported 2 gear revisions.*malformed export/, fn -> Gear.sync!(__MODULE__) end
    refute_received {:download, "d" <> _, _}
    after_failure = Gear.latest()
    assert Repo.get!(Snapshot, after_failure["1.0.1"]).repoe_revision == fallback.revision
    assert Repo.get!(Snapshot, after_failure["1.0.0"]).repoe_revision == other.revision

    Process.delete({:reject, bad.revision})
    assert [%{repoe_revision: recovered}] = Gear.sync!(__MODULE__)
    assert recovered == bad.revision
    assert Gear.sync!(__MODULE__) == []
    for id <- Map.values(original) ++ Map.values(after_failure), do: assert(Repo.get!(Snapshot, id))
  end

  test "a patch can be published while an independent item source is pending" do
    Repo.delete_all(from s in Snapshot, where: s.patch == "1.0.1")
    release = release("1.0.1", "a", 0)
    Process.put(:gear_releases, [release])
    assert [%{revision: first, pob_revision: nil}] = Gear.sync!(__MODULE__)
    Process.put(:gear_supplements, %{"1.0.1" => release("1.0.1", "b", 2)})
    assert [%{revision: next, pob_revision: "b" <> _}] = Gear.sync!(__MODULE__)
    assert next != first
    assert Gear.latest()["1.0.1"] == next
  end

  test "an upstream discovery outage leaves pins available" do
    previous = Gear.latest()
    Process.put(:gear_releases, Stream.map([1], fn _ -> raise "offline" end))
    assert_raise RuntimeError, ~r/offline/, fn -> Gear.sync!(__MODULE__) end
    assert Gear.latest() == previous
    refute_received {:download, _, _}
  end

  test "an invalid new supplement leaves the last verified one in use for an updated base export" do
    before = Repo.get!(Snapshot, Gear.latest()["1.0.1"])
    release = release("1.0.1", "3", 9)
    items = release("1.0.1", "4", 10)
    Process.put(:gear_releases, [release])
    Process.put(:gear_supplements, %{"1.0.1" => items})
    Process.put({:reject_items, items.revision}, true)

    assert_raise RuntimeError, ~r/incomplete item supplement/, fn -> Gear.sync!(__MODULE__) end
    fallback = Repo.get!(Snapshot, Gear.latest()["1.0.1"])
    assert fallback.repoe_revision == release.revision
    assert fallback.pob_revision == before.pob_revision
    assert_raise RuntimeError, ~r/Imported 0/, fn -> Gear.sync!(__MODULE__) end
    assert Gear.latest()["1.0.1"] == fallback.revision

    Process.delete({:reject_items, items.revision})
    assert [%{revision: updated}] = Gear.sync!(__MODULE__)
    assert Repo.get!(Snapshot, updated).pob_revision == items.revision
    assert Gear.latest()["1.0.1"] == updated
    assert Repo.get!(Snapshot, before.revision)
    assert Repo.get!(Snapshot, fallback.revision)
  end

  test "publish an initial core catalogue even if a matching supplement is unreadable" do
    Repo.delete_all(from s in Snapshot, where: s.patch == "1.0.1")
    release = release("1.0.1", "5", 3)
    items = release("1.0.1", "6", 4)
    Process.put(:gear_releases, [release])
    Process.put(:gear_supplements, %{"1.0.1" => items})
    Process.put({:reject_items, items.revision}, true)
    assert_raise RuntimeError, ~r/Imported 1.*incomplete item supplement/, fn -> Gear.sync!(__MODULE__) end
    assert is_nil(Repo.get!(Snapshot, Gear.latest()["1.0.1"]).pob_revision)
  end

  test "an importer format change alone keeps the existing catalogue and stash pins" do
    source = release("1.0.1", "f", 1)
    next = Snapshot.new(source, nil)
    earlier = %{next | format: 1, revision: String.duplicate("b", 64)}
    Repo.insert!(download!(earlier))
    assert_received {:download, _, nil}
    Process.put(:gear_releases, [source])
    assert next.format > earlier.format

    assert [] == Gear.sync!(__MODULE__)
    refute_received {:download, _, _}
    assert Gear.latest()["1.0.1"] == earlier.revision
  end
end
