defmodule Yap.Calculations.MechanicsCoverageTest do
  use Yap.DataCase, async: true
  alias Yap.Calculations.Mechanics.{Catalogue, Coverage}
  alias Yap.{Gear, Gems, Trees}

  defp pin(version \\ "1.0.1"), do: Enum.find(Catalogue.pins(), &(&1.version == version))

  test "installed exports expose coverage without exporting the calculation inputs" do
    current = Catalogue.load(pin())
    previous = Catalogue.load(pin("1.0.0c"))
    assert current.pending == []
    assert previous.pending == []
    assert current.records[{:override, "Druid/12462"}].status == :numeric
    assert current.records[{:unique, "unique:97"}].status == :indexed
    assert current.records[{:ascendancy, "38813"}].status == :indexed
    assert current.records[{:internal, "Metadata/Items/Gems/SkillGemExplosiveTransmutation"}].status == :unmapped
    refute Map.has_key?(current.records, {:skill, "SkillGemExplosiveTransmutation"})

    report = Coverage.compare(current, previous, details: true)
    assert report.drift == []
    assert report.regressions == []
    assert Enum.any?(report.changes, &(&1.key == "38813" and &1.change == :changed))
    assert report.counts.support.unmapped > 0
    assert report.counts.support.total == 578
    assert current.records[{:support, "SupportOlrothsConviction"}].status == :unmapped
    assert report.counts.passive.numeric > 0
    json = JSON.encode!(report)

    for private <- ~w(stat_sets per_level digest head_hunt_%_life_to_remove_on_self_stab) do
      refute json =~ private
    end

    assert JSON.decode!(json)["pin"]["version"] == "1.0.1"
  end

  test "an incomplete refresh never reports a removal, the subsequent backfill does trigger a review" do
    current = pin()
    previous = pin("1.0.0c")
    pending = %{current | gear: nil, scaling: 0}
    assert [] == Coverage.comparisons([current, previous], [current, previous])
    assert [{^pending, ^previous}] = Coverage.comparisons([pending, previous], [previous])
    assert %{pending: [:gear, :scaling], changes: [], regressions: []} = Coverage.review(pending, previous)
    assert [{^current, ^previous}] = Coverage.comparisons([current, previous], [pending, previous])
    same_patch = %{current | gems: String.duplicate("a", 40)}
    assert [{^same_patch, ^current}] = Coverage.comparisons([same_patch, previous], [current, previous])
    assert Coverage.after_sync([current, previous]) == {:ok, Catalogue.pins()}
  end

  test "a changed grant, curse trigger, item profile and absent private gem are detected, artwork is ignored" do
    current = pin()
    {:ok, tree} = Trees.fetch(current.tree)
    {:ok, gear} = Gear.fetch(current.gear)
    {:ok, %{"gems" => gems}} = Gems.fetch(current.gems)
    original = Catalogue.load(current)

    gear = put_in(gear, ["uniques", "97", "effects"], [])
    scaling = Gems.Scaling.snapshot(current.gems)
    id = gems["SupportGemImpendingDoomTwo"]["id"]
    link = "Metadata/Items/Gem/SkillGemHolyflameLink"

    scaling =
      scaling
      |> Map.delete(gems["SkillGemEclipse"]["id"])
      |> update_in([id, "effects"], &Enum.take(&1, 1))
      |> update_in([link, "effects", Access.at(0), "stat_sets"], fn _ -> [] end)

    gems = put_in(gems, ["SkillGemWolfPounce", "icon"], "new art")
    after_sync = Catalogue.scan(current, tree, gems, gear, scaling)
    report = Coverage.compare(after_sync, original)

    assert after_sync.records[{:support, "SupportGemImpendingDoomTwo"}].status == :drift
    assert after_sync.records[{:skill, "SkillGemEclipse"}].status == :missing
    assert after_sync.records[{:unique, "unique:97"}].status == :drift
    assert after_sync.records[{:unique, "unique:510"}].status == :drift
    assert Enum.any?(report.regressions, &(&1.key == "unique:510"))
    refute Enum.any?(report.changes, &(&1.key == "SkillGemWolfPounce"))
    assert Coverage.summary(report) =~ "to review"
  end

  test "a removed source and an independent newly added source remain visible" do
    id = {:skill, "prior"}
    row = %{key: "prior", kind: :skill, status: :indexed, name: "Prior"}
    old = %{pin: %{}, pending: [], records: %{id => row}}
    new = put_in(old.records, %{{:support, "new"} => %{row | kind: :support, key: "new", status: :unmapped}})
    result = Coverage.compare(new, old)
    assert [%{key: "prior", change: :removed}] = result.regressions
    assert Enum.any?(result.changes, &(&1.key == "new" and &1.change == :added))
  end

  test "the first scan flags vanished reviewed identities and verifies item restrictions independently" do
    current = pin()
    {:ok, tree} = Trees.fetch(current.tree)
    {:ok, gear} = Gear.fetch(current.gear)
    {:ok, %{"gems" => gems}} = Gems.fetch(current.gems)
    gear = update_in(gear, ["uniques"], &Map.delete(&1, "38"))
    gear = put_in(gear, ["uniques", "307", "effects"], [])
    gems = Map.delete(gems, "SkillGemShroud")
    tree = %{tree | nodes: Map.delete(tree.nodes, "8415")}
    checked = Catalogue.scan(current, tree, gems, gear, Gems.Scaling.snapshot(current.gems))
    report = Coverage.compare(checked)
    assert report.changes == []
    assert Enum.any?(report.drift, &(&1.name == "Gloomform"))
    assert Enum.any?(report.drift, &(&1.key == "unique:307"))
    assert Enum.any?(report.drift, &(&1.key == "8415" and &1.kind == :ascendancy))
    assert Enum.any?(report.drift, &(&1.key == "SkillGemShroud" and &1.status == :missing))
    assert Coverage.summary(report) =~ "to review"
    refute Coverage.summary(report) =~ "no failed rules"
  end

  defp sample do
    current = pin()
    {:ok, tree} = Trees.fetch(current.tree)
    {:ok, gear} = Gear.fetch(current.gear)
    {:ok, %{"gems" => gems}} = Gems.fetch(current.gems)
    {current, tree, gems, gear, Gems.Scaling.snapshot(current.gems)}
  end

  test "an inventory number can move between releases, even when reused for another unique" do
    {p, tree, gems, gear, scaling} = sample()
    base = Catalogue.scan(p, tree, gems, gear, scaling)
    {item, items} = Map.pop!(gear["uniques"], "38")

    for next <- [Map.put(items, "900", item), Map.merge(items, %{"38" => items["510"], "510" => item})] do
      current = Catalogue.scan(p, tree, gems, Map.put(gear, "uniques", next), scaling)
      assert Coverage.compare(current, base).changes == []
    end

    removed = Catalogue.scan(p, tree, Map.delete(gems, "SkillGemShroud"), Map.put(gear, "uniques", items), scaling)
    report = Coverage.compare(removed, base, details: true)
    assert report.counts.unique.total == map_size(items)
    assert report.counts.skill.total == Coverage.compare(base).counts.skill.total - 1
    assert Enum.any?(report.changes, &(&1.key == "SkillGemShroud" and &1.change == :removed))
    assert Enum.any?(report.regressions, &(&1.name == "Gloomform" and &1.change == :removed))
    refute Enum.any?(report.records, &(&1.name == "Gloomform"))
    assert Enum.any?(report.drift, &(&1.name == "Gloomform"))
    assert Enum.any?(report.drift, &(&1.key == "SkillGemShroud"))
  end

  test "an unreviewed patch requires validation without fabricating source edits" do
    {p, tree, gems, gear, scaling} = sample()
    base = Catalogue.scan(p, tree, gems, gear, scaling)
    next = %{p | patch: "1.0.2", version: "1.0.2"}
    gear = Map.put(gear, "patch", next.patch)
    current = Catalogue.scan(next, tree, gems, gear, scaling)
    report = Coverage.compare(current, base)
    assert report.changes == []
    assert report.validation_required
    assert report.regressions == []
    assert current.records[{:skill, "SkillGemShroud"}].status == :unverified
    assert current.records[{:unique, "unique:38"}].status == :unverified
    assert Coverage.summary(report) =~ "validation"
    refute Coverage.summary(report) =~ "no failed rules"
    changed = put_in(gems, ["SkillGemShroud", "description"], "Changed")
    compared = Coverage.compare(Catalogue.scan(next, tree, changed, gear, scaling), base)
    assert [%{key: "SkillGemShroud", change: :changed}] = compared.changes
  end

  test "a changed branch substitution or linked weapon rule invalidates only its own evidence" do
    {p, tree, gems, gear, scaling} = sample()
    node = tree.nodes["8415"]

    tree =
      update_in(tree.classes["Witch"]["ascendancies"], fn owners ->
        Enum.map(owners, fn
          %{"id" => "Witch2"} = branch -> Map.put(branch, "overrides", %{"8415" => node})
          branch -> branch
        end)
      end)

    original = Catalogue.scan(p, tree, gems, gear, scaling)
    assert original.records[{:override, "Witch2/8415"}].status == :indexed

    tree =
      update_in(tree.classes["Witch"]["ascendancies"], fn owners ->
        Enum.map(owners, fn
          %{"id" => "Witch2"} = branch -> put_in(branch, ["overrides", "8415", "id"], "new")
          branch -> branch
        end)
      end)

    key = "SkillGemWhirlingAssault"

    scaling =
      put_in(scaling, [gems[key]["id"], "effects", Access.at(0), "active_skill", "weapon_restrictions"], ["Dagger"])

    scaling =
      put_in(
        scaling,
        [gems["SkillGemEclipse"]["id"], "effects", Access.at(0), "active_skill", "description"],
        "Build [Glory] by gaining [Darkness]."
      )

    gems = put_in(gems, ["SkillGemEclipse", "description"], "Build Glory by gaining Darkness.")
    tree = put_in(tree.nodes["63282"]["stats"], ["Regenerate 4 [Darkness] per second"])
    modified = Catalogue.scan(p, tree, gems, gear, scaling)
    assert modified.records[{:ascendancy, "8415"}].status == :indexed
    report = Coverage.compare(modified, original)

    for id <- ["Witch2/8415", "63282", "SkillGemEclipse", key] do
      assert Enum.any?(report.drift, &(&1.key == id and &1.status == :drift)), id
      assert Enum.any?(report.regressions, &(&1.key == id)), id
    end
  end

  test "an incomplete private catalogue, core-only gear and split data pins are pending" do
    p = pin()

    for {incomplete, key} <- [
          {%{p | scaling: 1}, :scaling},
          {Map.put(p, :supplement, nil), :uniques},
          {Map.put(p, :grants, String.duplicate("b", 40)), :grant_revision}
        ] do
      report = Coverage.review(incomplete, pin("1.0.0c"))
      assert key in report.pending
      assert report.changes == []
      assert report.regressions == []
    end
  end

  test "after a partial scaling backfill use the preceding complete export as baseline" do
    a = pin()
    b = pin("1.0.0c")
    # This revision has gained rows. Reading it can never recover the
    # incomplete snapshot that was recorded before the repair.
    partial = %{a | scaling: 1}
    assert [{^a, ^b}] = Coverage.comparisons([a, b], [partial, b])
    assert [%{change: _} | _] = Coverage.review(a, b).changes
  end

  test "a backfilled same-patch tree is inspected against its own predecessor" do
    a = pin()
    b = %{a | tree: String.duplicate("b", 40), version: "1.0.1a"}
    c = pin("1.0.0c")
    assert [{^b, ^c}] = Coverage.comparisons([a, b, c], [a, c])
    assert [{^a, ^b}] = Coverage.comparisons([a, b, c], [b, c])
    assert [{^a, ^b}, {^b, ^c}, {^c, nil}] = Coverage.comparisons([a, b, c], [a, b, c], all: true)
  end

  test "a corrupt predecessor does not prevent reviewing or retaining a healthy release" do
    import ExUnit.CaptureLog

    a = pin()
    b = pin("1.0.0c")

    Repo.insert!(%Trees.Snapshot{
      revision: String.duplicate("d", 40),
      version: "1.0.0d",
      published_at: ~U[2026-12-17 13:00:00Z],
      graph: :zlib.gzip("{}"),
      skills: :zlib.gzip("{}")
    })

    pins = Catalogue.pins()

    capture_log(fn ->
      assert %{previous: ^b, changes: [_ | _]} = Coverage.review(a, Coverage.previous(pins, a))
      assert {:error, retained} = Coverage.refresh(pins, pins, [all: true], &Coverage.review/2)
      assert a in retained and b in retained
      assert [{%{version: "1.0.0d"}, ^b}] = Coverage.comparisons(pins, retained)
    end)
  end

  test "a bad revision cannot hide the next review, lose its last good comparison or leak private evidence" do
    import ExUnit.CaptureLog
    # Deliberately fail one release in a simulated sync.
    a = pin()
    b = pin("1.0.0c")
    old = %{a | gear: String.duplicate("d", 64)}

    runner = fn current, prior ->
      send(self(), {:inspected, current.version})
      if current == a, do: raise("private stat_sets per_level")
      Coverage.compare(%{pin: current, pending: [], records: %{}}, prior)
    end

    log =
      capture_log(fn ->
        assert {:error, [^old, ^b]} = Coverage.refresh([a, b], [old], [], runner)
        assert {:error, [^b]} = Coverage.refresh([a, b], [a, b], [all: true], runner)
      end)

    assert_received {:inspected, "1.0.1"}
    assert_received {:inspected, "1.0.0c"}
    assert log =~ "RuntimeError"
    refute log =~ "private stat_sets"
    assert [{^a, ^old}] = Coverage.comparisons([a, b], [old, b])
    assert [{^a, ^b}] = Coverage.comparisons([a, b], [b])
  end

  test "a staggered release retains the last complete pin for the same tree until the other layer arrives" do
    baseline = pin()
    pending = %{baseline | gems: String.duplicate("c", 40)}
    complete = %{pending | gear: String.duplicate("f", 64), grants: pending.gems}

    runner = fn current, prior ->
      send(self(), {:pair, current, prior})
      Coverage.compare(%{pin: current, pending: Catalogue.missing(current), records: %{}})
    end

    assert {:ok, keep} = Coverage.refresh([pending], [baseline], [], runner)
    assert_received {:pair, ^pending, ^baseline}
    assert {:ok, [^complete]} = Coverage.refresh([complete], keep, [], runner)
    assert_received {:pair, ^complete, ^baseline}
    assert Coverage.comparisons([complete], [complete]) == []
  end

  test "an Ascendancy review checks the same stats, grants and substitutions as the planner" do
    {p, tree, gems, gear, scaling} = sample()
    base = Catalogue.scan(p, tree, gems, gear, scaling)

    for key <- ~w(19530 12799 7040 37046 62804) do
      assert base.records[{:ascendancy, key}].status == :reviewed, key
    end

    assert base.records[{:override, "Witch3b/23352"}].status == :reviewed

    gear =
      put_in(gear, ["passives", "12799", "stats", "ascendancy_assassin_damage_vs_rare_and_unique_enemies_+%_final"], 30)

    id = gear["passives"]["7040"]["granted_skill"]
    scaling = put_in(scaling, [id, "effects", Access.at(0), "id"], "UnrelatedGrant")
    edited = Catalogue.scan(p, tree, gems, gear, scaling)
    difference = Coverage.compare(edited, base)

    for key <- ~w(12799 7040) do
      assert edited.records[{:ascendancy, key}].status == :drift
      assert Enum.any?(difference.regressions, &(&1.key == key))
    end

    refute Coverage.summary(difference) =~ "no failed rules"
  end

  test "mechanical changes to node availability and point cost are detected independently of their artwork" do
    {p, tree, gems, gear, scaling} = sample()
    base = Catalogue.scan(p, tree, gems, gear, scaling)

    tree =
      tree
      |> put_in([:nodes, "8415", "isFree"], false)
      |> put_in([:nodes, "52006", "ascendancyId"], "Duelist1")
      |> put_in([:nodes, "38813", "isNotable"], false)
      |> put_in([:nodes, "63282", "sprite"], [12, 12, 12, 12])

    diff = Coverage.compare(Catalogue.scan(p, tree, gems, gear, scaling), base)
    for key <- ~w(8415 52006 38813), do: assert(Enum.any?(diff.changes, &(&1.key == key)))
    for key <- ~w(52006 38813), do: assert(Enum.any?(diff.drift, &(&1.key == key)))
    refute Enum.any?(diff.changes, &(&1.key == "63282"))
  end

  test "the dagger's physical damage restriction and maximum Darkness implicits are checked" do
    {p, tree, gems, gear, scaling} = sample()
    base = Catalogue.scan(p, tree, gems, gear, scaling)
    dagger = "Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger10"
    assert base.records[{:unique, "unique:471"}].status == :reviewed
    assert base.records[{:dagger, dagger}].status == :reviewed

    gear =
      gear
      |> put_in(["uniques", "471", "effects"], [])
      |> put_in(["mods", "DaggerImplicitMaximumDarkness1", "stats"], [])

    diff = Coverage.compare(Catalogue.scan(p, tree, gems, gear, scaling), base)

    for key <- ["unique:471", dagger, dagger <> "Endgame"] do
      assert Enum.any?(diff.changes, &(&1.key == key)), key
      assert Enum.any?(diff.regressions, &(&1.key == key)), key
    end

    gone = update_in(gear, ["uniques"], &Map.delete(&1, "471"))
    report = Coverage.compare(Catalogue.scan(p, tree, gems, gone, scaling))
    assert Enum.any?(report.drift, &(&1.name == "Winter's Bite" and &1.status == :missing))
  end

  test "a missing alternate Ascendancy never overwrites the review of its base socket" do
    {p, tree, gems, gear, scaling} = sample()

    tree =
      update_in(tree.classes["Witch"]["ascendancies"], fn branches ->
        Enum.reject(branches, &(&1["id"] == "Witch3b"))
      end)

    scanned = Catalogue.scan(p, tree, gems, gear, scaling)
    assert scanned.records[{:ascendancy, "23352"}].status == :reviewed
    assert Enum.any?(scanned.missing, &(&1.kind == :override and &1.key == "Witch3b/23352"))
  end

  test "a failed initial inventory lookup leaves the first full check pending" do
    before = Catalogue.pins()
    repo = Repo.put_dynamic_repo(:offline)

    try do
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, nil} = Coverage.after_sync(before, all: true)
        assert {:error, nil} = Coverage.after_sync(before)
      end)
    after
      Repo.put_dynamic_repo(repo)
    end
  end
end
