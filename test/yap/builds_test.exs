defmodule Yap.BuildsTest do
  use Yap.DataCase, async: true

  alias Yap.{Builds, Gems, Trees}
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
    assert [%{name: "Storm", sequence: 2, class: "Sorceress", milestones: 0}] = Builds.list(owner)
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

  test "adding, sharing and later removing skills preserves milestone and share pins", %{scope: scope, plan: plan} do
    revision = Gems.latest()["1.0.1"]
    first = row("SkillGemSpark", ~w(SupportGemAcceleration SupportGemArcaneTempo), "2")
    current = row("SkillGemHeraldOfIce", ~w(SupportGemClarity))
    milestone = %{"title" => "Act 2", "allocated" => %{}, "ascendancy" => nil, "skills" => [first]}

    assert {:ok, 1} = Builds.save(scope, plan)

    edited =
      Map.merge(plan, %{"sequence" => 1, "gem_revision" => revision, "skills" => [current], "milestones" => [milestone]})

    assert {:ok, 2} = Builds.save(scope, edited)
    assert {:ok, 2} = Builds.save(scope, edited)
    assert {:ok, token} = Builds.share(scope, plan["id"], 2)
    assert {:ok, device} = Builds.share_device(nil, plan["id"], edited)
    saved = Builds.load(scope, plan["id"])
    assert %{"skills" => [^current], "milestones" => [^milestone], "gem_revision" => ^revision} = saved
    assert {:ok, 3} = Builds.save(scope, Map.delete(saved, "skills"))
    assert {:ok, 4} = Builds.save(scope, %{plan | "sequence" => 3})
    refute Map.has_key?(Builds.load(scope, plan["id"]), "gem_revision")

    for link <- [token, device] do
      assert %{"skills" => [^current], "milestones" => [^milestone], "gem_revision" => ^revision} =
               Builds.shared(nil, link)
    end
  end

  test "changing gem releases while a setup exists requires a new copy", %{scope: scope, plan: plan} do
    revision = Gems.latest()["1.0.1"]
    different = String.duplicate("7", 40)
    on_exit(fn -> :persistent_term.erase({Gems, different}) end)
    original = Repo.get!(Gems.Snapshot, revision)
    data = original.catalogue |> :zlib.gunzip() |> JSON.decode!() |> Map.put("revision", different)

    Repo.insert!(%Gems.Snapshot{
      patch: original.patch,
      version: original.version,
      revision: different,
      published_at: DateTime.add(original.published_at, 2),
      catalogue: :zlib.gzip(JSON.encode!(data))
    })

    pinned = Map.merge(plan, %{"skills" => [row("SkillGemSpark")], "gem_revision" => revision})
    assert {:ok, 1} = Builds.save(scope, pinned)
    replacement = %{pinned | "sequence" => 1, "gem_revision" => different}
    assert {:error, :conflict} = Builds.save(scope, replacement)
    assert {:ok, 1} = Builds.save(scope, %{replacement | "id" => Ecto.UUID.generate(), "sequence" => 0})
    assert Builds.load(scope, plan["id"])["gem_revision"] == revision
  end

  test "skills which reserve across all sets cannot be assigned to a single set", %{tree: tree, plan: plan} do
    pinned = Map.put(plan, "gem_revision", Gems.latest()["1.0.1"])

    for name <- ~w(Blink EternalRage Convalescence RavenousSwarm Sacrifice) do
      id = "SkillGem#{name}"
      assert {:ok, _} = Plan.validate(tree, Map.put(pinned, "skills", [row(id)]))
      invalid = [row(id, [], "1")]
      step = %{"allocated" => %{}, "ascendancy" => nil, "skills" => invalid, "title" => "Start"}
      assert {:error, :invalid} = Plan.validate(tree, Map.put(pinned, "skills", invalid))
      assert {:error, :invalid} = Plan.validate(tree, Map.put(pinned, "milestones", [step]))
    end
  end

  test "support requirements, grants, family conflicts and global limits apply to every snapshot", %{
    tree: tree,
    plan: plan
  } do
    pinned = Map.put(plan, "gem_revision", Gems.latest()["1.0.1"])
    spark = row("SkillGemSpark", ~w(SupportGemArcaneTempo))
    herald = row("SkillGemHeraldOfIce", ~w(SupportGemClarity))
    lineage = row("SkillGemArc", ~w(SupportGemRakiatasFlow))

    for valid <- [
          [spark, row("SkillGemArc", spark["supports"]), herald],
          [row("SkillGemArc", ~w(SupportGemPersistence SupportGemInnervate))],
          [row("SkillGemArc", ~w(SupportGemInnervate SupportGemPersistence))],
          [row("SkillGemSkeletalSniper", ~w(SupportGemMartialTempo))],
          [row("SkillGemFlickerStrike", ~w(SupportGemVampirism))],
          [row("SkillGemGasArrow", ~w(SupportGemToxicResidue))],
          [lineage, row("SkillGemCastOnCritical")],
          [
            row(
              "SkillGemSpark",
              ~w(SupportGemArcaneTempo SupportGemAcceleration SupportGemHourglass SupportGemInnervate SupportGemPersistence)
            )
          ]
        ] do
      step = %{"allocated" => %{}, "ascendancy" => nil, "skills" => valid, "title" => "Start"}
      assert {:ok, _} = Plan.validate(tree, Map.merge(pinned, %{"skills" => valid, "milestones" => [step]}))
    end

    for bad <- [
          nil,
          false,
          [],
          %{},
          [nil],
          List.duplicate(spark, 10),
          [spark, spark],
          [Map.put(spark, "level", 10)],
          [Map.delete(spark, "set")],
          [%{spark | "set" => "3"}],
          [row("SkillGemMissing")],
          [row("SupportGemAcceleration")],
          [row("SkillGemSpark", ["SkillGemArc"])],
          [row("SkillGemSpark", [nil])],
          [row("SkillGemSpark", ~w(SupportGemAcceleration SupportGemAcceleration))],
          [row("SkillGemSpark", ~w(SupportGemArcaneTempo SupportGemArcaneTempoTwo))],
          [row("SkillGemSpark", ~w(SupportGemAftershock))],
          [row("SkillGemArc", ~w(SupportGemPersistence))],
          [row("SkillGemSpark", ~w(SupportGemUnleash SupportGemHourglass))],
          [row("SkillGemSkeletalSniper", ~w(SupportGemFrozenSpite))],
          [row("SkillGemUnearth", ~w(SupportGemVampirism))],
          [row("SkillGemRaiseZombie", ~w(SupportGemSilasHunger))],
          [row("SkillGemSkeletalSniper", ~w(SupportGemVarashtasBlessing))],
          [row("SkillGemSpark", List.duplicate("SupportGemAcceleration", 6))],
          [herald, row("SkillGemHeraldOfThunder", herald["supports"])],
          [lineage, row("SkillGemSpark", lineage["supports"])]
        ] do
      step = %{"allocated" => %{}, "ascendancy" => nil, "skills" => bad, "title" => "Start"}
      assert {:error, :invalid} = Plan.validate(tree, Map.put(pinned, "skills", bad))
      assert {:error, :invalid} = Plan.validate(tree, Map.put(pinned, "milestones", [step]))
    end
  end

  test "weapon assignments are validated against each snapshot's own Manifold Master", %{tree: tree} do
    base = Plan.new(tree, "Duelist", false)
    three = %{"allocated" => %{"34463" => true, "50042" => true}, "ascendancy" => "Duelist1"}
    pinned = Map.put(base, "gem_revision", Gems.latest()["1.0.1"])

    for set <- ~w(3 12 13 23) do
      skills = [row("SkillGemSpark", [], set)]
      step = Map.merge(three, %{"title" => "After", "skills" => skills})
      assert {:ok, _} = Plan.validate(tree, Map.put(pinned, "milestones", [step]))
      assert {:error, :invalid} = Plan.validate(tree, Map.put(pinned, "skills", skills))
      invalid = %{step | "allocated" => %{}}
      assert {:error, :invalid} = Plan.validate(tree, Map.merge(pinned, Map.put(three, "milestones", [invalid])))
    end
  end

  test "a missing, unused or wrong-patch gem pin cannot enter a build or device share", %{tree: tree, plan: plan} do
    draft = Map.put(plan, "skills", [row("SkillGemSpark")])
    assert {:error, :invalid} = Plan.validate(tree, draft)
    assert {:error, :invalid} = Plan.validate(tree, Map.put(plan, "gem_revision", Gems.latest()["1.0.1"]))

    for revision <- [nil, false, String.duplicate("0", 40), "x", Gems.latest()["1.0.0"]] do
      bad = Map.merge(draft, %{"gem_revision" => revision, "sequence" => 1})
      assert {:error, :invalid} = Plan.validate(tree, bad)
      assert {:error, :invalid} = Builds.share_device(nil, plan["id"], bad)
    end
  end

  defp row(id, links \\ [], set \\ "all"), do: %{"id" => id, "supports" => links, "set" => set}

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
    three = %{plan | "allocated" => path}
    assert {:error, :invalid} = Plan.validate(%{tree | limits: %{tree.limits | "level" => 3, "quests" => 0}}, three)
    assert {:ok, _} = Plan.validate(tree, three)
    assert {:ok, _} = Plan.validate(tree, %{plan | "allocated" => %{"4739" => true, "22419" => "int"}})
    assert {:ok, _} = Plan.validate(tree, %{plan | "ascendancy" => "Sorceress1", "allocated" => %{"49759" => true}})

    for bad <- [
          %{three | "allocated" => Map.delete(path, "18845")},
          %{plan | "allocated" => %{"49759" => true}},
          %{plan | "ascendancy" => "Witch1"},
          %{plan | "allocated" => %{"4739" => true, "22419" => true}},
          %{plan | "allocated" => %{"54447" => true}},
          %{plan | "allocated" => %{"bad" => true}},
          %{plan | "name" => "   "},
          %{plan | "name" => String.duplicate("x", 61)},
          %{}
        ] do
      assert {:error, :invalid} = Plan.validate(tree, bad)
    end
  end
end
