defmodule Yap.GemsTest do
  use Yap.DataCase

  alias Yap.{Gems, Trees}
  alias Yap.Gems.{Importer, PendingFamiliesError, Snapshot}

  test "each supported tree has its own immutable local gem catalogue" do
    latest = Gems.latest()

    for tree <- Trees.versions() do
      patch = Gems.patch(tree.version)
      sha = Map.fetch!(latest, patch)
      assert {:ok, %{"patch" => ^patch, "revision" => ^sha, "gems" => gems}} = Gems.fetch(sha)

      assert Gems.asset(sha) == File.read!(Application.app_dir(:yap, "priv/gems/#{sha}.json.gz"))

      assert %{"skill" => 231, "spirit" => 60, "support" => supports} =
               Enum.frequencies_by(gems, fn {_, gem} -> gem["kind"] end)

      assert supports == %{"1.0.0" => 576, "1.0.1" => 578}[patch]
      assert gems["SkillGemHeraldOfIce"]["kind"] == "spirit"
      refute gems["SkillGemHeraldOfIce"]["meta"]
      assert gems["SkillGemCastOnCritical"]["meta"]
      assert gems["SkillGemGrimFeast"]["spirit"] == 30
      assert gems["SkillGemSkeletalSniper"]["spirit"] == "variable"
      assert gems["SupportGemFrozenSpite"]["ignore_minions"]
      refute gems["SupportGemMartialTempo"]["ignore_minions"]
      assert gems["SupportGemArcaneTempo"]["families"] == ["Rapid Casting"]
      assert Map.has_key?(gems, "SupportGemToxicResidue") == (patch == "1.0.1")

      for {key, gem} <- gems do
        assert String.ends_with?(gem["id"], "/" <> key)
        assert gem["name"] != ""
        refute String.contains?(gem["description"], ["[DNT", "Coming Soon"])
      end
    end

    assert :error = Gems.fetch(nil)
    assert :error = Gems.fetch(String.duplicate("0", 40))
  end

  test "release messages match the correct patch including release-letter trees" do
    meta = %{revision: String.duplicate("e", 40), published_at: ~U[2026-12-25 01:00:00Z]}
    assert Gems.patch("1.0.0c") == "1.0.0"
    assert Gems.patch("1.0.1") == "1.0.1"
    assert Gems.patch("1.0.0 Preview") == nil

    assert %{version: "1.0.1.2.2", patch: "1.0.1"} =
             Importer.release(Map.put(meta, :message, "[skip ci] Export 1.0.1.2.2"))

    assert Importer.release(Map.put(meta, :message, "Fix 1.0.1")) == nil
    assert Importer.family_patch("1.0 Export (#2725)") == "1.0.0"
    assert Importer.family_patch("Add new 1.2 Data (#2035)") == "1.2.0"
    assert Importer.family_patch("1.0.1 Skill export. Fixes #3068") == "1.0.1"
    assert Importer.family_patch("Export from 1.0.12") == "1.0.12"
    assert Importer.family_patch("Fix several gems changed in 1.0") == nil
    assert Importer.family_patch("Export 1.0.1 and 1.1.0") == nil
    assert Importer.family_patch("Export 1.0.1.2") == nil
  end

  # Simulate the independent upstream schedule without making HTTP requests.
  def releases!, do: Process.get(:gem_releases)

  def download!(release) do
    send(self(), {:download, release.revision})

    case Process.get({:reject, release.revision}) do
      :pending ->
        raise PendingFamiliesError, "waiting for families"

      :corrupt ->
        raise ArgumentError, "corrupt rules"

      nil ->
        source = Repo.get!(Snapshot, Gems.latest()[release.patch])
        updated = source.catalogue |> :zlib.gunzip() |> JSON.decode!() |> Map.put("revision", release.revision)
        struct!(Snapshot, Map.put(release, :catalogue, :zlib.gzip(JSON.encode!(updated))))
    end
  end

  defp release(patch, letter, seconds) do
    %{
      patch: patch,
      revision: String.duplicate(letter, 40),
      version: patch <> ".10",
      published_at: DateTime.add(~U[2026-12-25 00:00:00Z], seconds)
    }
  end

  test "refresh checks installed patches only, publishes after insert and preserves pins" do
    before = Gems.latest()
    old = Gems.asset(before["1.0.1"])
    new = release("1.0.1", "c", 2)

    Process.put(:gem_releases, [
      release("1.1.0", "b", 3),
      new,
      release("1.0.1", "d", 1),
      release("1.0.0", "e", -400_000)
    ])

    Trees.subscribe()

    assert [^new] = Gems.sync!(__MODULE__)
    assert_received {:download, _}
    assert_received :trees_changed
    assert Gems.latest() == Map.put(before, "1.0.1", new.revision)
    assert Gems.asset(before["1.0.1"]) == old
    assert Gems.sync!(__MODULE__) == []
    refute_received {:download, _}
    refute_received :trees_changed
  end

  test "same-second releases use the gear and database revision order on first and later syncs" do
    a = release("1.0.1", "c", 1)
    b = release("1.0.1", "d", 1)
    c = release("1.0.1", "e", 1)

    Process.put(:gem_releases, [a, b])
    assert [^b] = Gems.sync!(__MODULE__)
    assert Gems.latest()[b.patch] == b.revision
    assert Gems.asset(a.revision) == nil

    Process.put(:gem_releases, [b, a, c])
    assert [^c] = Gems.sync!(__MODULE__)
    assert Gems.latest()[c.patch] == c.revision
    assert Gems.asset(b.revision)
    Process.put(:gem_releases, [c, b, a])
    assert Gems.sync!(__MODULE__) == []
  end

  test "a rejected same-second head can recover after its fallback was installed" do
    head = release("1.0.1", "b", 2)
    fallback = release("1.0.1", "a", 2)
    Process.put(:gem_releases, [head, fallback])
    Process.put({:reject, head.revision}, :corrupt)

    assert_raise RuntimeError, ~r/Imported 1.*corrupt rules/, fn -> Gems.sync!(__MODULE__) end
    assert Gems.latest()[head.patch] == fallback.revision
    Process.delete({:reject, head.revision})
    assert [^head] = Gems.sync!(__MODULE__)
    assert Gems.latest()[head.patch] == head.revision
  end

  test "pending families and a malformed head don't block an independent patch, and both retry" do
    before = Gems.latest()
    waiting = release("1.0.1", "a", 5)
    broken = release("1.0.0", "b", 4)
    fallback = release("1.0.0", "c", 3)
    Process.put(:gem_releases, [waiting, broken, fallback, release("1.0.1", "d", 2)])
    Process.put({:reject, waiting.revision}, :pending)
    Process.put({:reject, broken.revision}, :corrupt)

    assert_raise RuntimeError, ~r/Imported 1.*waiting for families.*corrupt rules/, fn -> Gems.sync!(__MODULE__) end
    assert Gems.latest() == Map.put(before, "1.0.0", fallback.revision)
    assert Gems.asset(broken.revision) == nil
    assert Gems.asset(waiting.revision) == nil

    Process.delete({:reject, waiting.revision})
    Process.delete({:reject, broken.revision})
    assert [^waiting, ^broken] = Gems.sync!(__MODULE__)
    assert Gems.latest() == %{"1.0.0" => broken.revision, "1.0.1" => waiting.revision}
    assert is_binary(Gems.asset(fallback.revision))
  end

  test "normalization reads only the matching Lua record and rejects broken rule data" do
    meta = release("1.0.1", "a", 1)
    {gems, skills, families, flags} = fixture()

    decode = fn gems, skills, families ->
      Importer.decode!(meta, gems, skills, %{"persistent" => "Persistent"}, families, [flags], "source")
    end

    payload = decode.(gems, skills, families).catalogue |> :zlib.gunzip() |> JSON.decode!()
    assert payload["gems"]["Support1"]["families"] == ["One", "Area"]
    assert payload["gems"]["Support2"]["families"] == ["Other"]
    assert payload["gems"]["Support1"]["ignore_minions"]
    refute payload["gems"]["Support2"]["ignore_minions"]
    assert payload["gems"]["Skill1"]["description"] == "Fires a Projectile."
    assert payload["gems"]["Spirit1"]["kind"] == "spirit"

    assert_raise ArgumentError, "Invalid crafting level", fn ->
      decode.(put_in(gems, ["Metadata/Items/Gems/Skill1", "crafting_level"], nil), skills, families)
    end

    assert_raise ArgumentError, "Missing support lineage", fn ->
      decode.(put_in(gems, ["Metadata/Items/Gems/Support1", "is_lineage"], nil), skills, families)
    end

    assert_raise ArgumentError, "Invalid support expression", fn ->
      decode.(gems, put_in(skills, ["first", "support_gem", "allowed_types"], ["Attack", "AND"]), families)
    end

    assert_raise MatchError, fn -> decode.(gems, put_in(skills, ["first", "support_gem"], nil), families) end
    assert_raise ArgumentError, "Incomplete support families", fn -> decode.(gems, skills, "") end
    clipped = families |> String.split(~s|["Metadata/Items/Gems/Alias490"]|, parts: 2) |> hd()
    assert_raise ArgumentError, "Incomplete support families", fn -> decode.(gems, skills, clipped) end

    clipped = flags |> String.split(~s|skills["second"]|, parts: 2) |> hd()

    assert_raise ArgumentError, "Incomplete support effects", fn ->
      Importer.decode!(meta, gems, skills, %{"persistent" => "Persistent"}, families, [flags, clipped], "source")
    end

    assert_raise ArgumentError, "Incomplete gem catalogue", fn -> decode.(%{}, skills, families) end
  end

  defp fixture do
    gems =
      for {kind, n} <- [{"Skill", 200}, {"Spirit", 50}, {"Support", 500}], i <- 1..n, into: %{} do
        name = "#{kind}#{i}"
        id = "Metadata/Items/Gems/" <> name

        skill =
          case kind do
            "Support" when i == 1 -> "first"
            "Support" -> "second"
            _ -> "skill"
          end

        gem = %{
          "base_item" => %{"id" => id, "display_name" => name, "release_state" => "released"},
          "crafting_level" => if(kind == "Spirit", do: 4, else: 1),
          "crafting_types" => ["Spell"],
          "gem_type" => if(kind == "Support", do: "support", else: "active"),
          "color" => "b",
          "is_lineage" => false,
          "support_text" => "Supports [Spell|Spells].",
          "tags" => ["persistent"],
          "grants_skills" => [skill],
          "icon_dds_file" => "unknown.dds"
        }

        {id, gem}
      end

    rules = %{
      "support_gem" => %{
        "allowed_types" => ["Spell"],
        "excluded_types" => nil,
        "added_types" => nil,
        "added_minion_types" => nil
      }
    }

    skills = %{
      "first" => rules,
      "second" => rules,
      "skill" => %{"active_skill" => %{"types" => ["Spell"], "description" => "Fires a [Projectile]."}}
    }

    families =
      Enum.map_join(1..500, "\r\n", fn i ->
        """
          ["Metadata/Items/Gems/Alias#{i}"] = {
            gameId = "Metadata/Items/Gems/Support#{i}",
            gemFamily = "#{if i == 1, do: "One, Area", else: "Other"}",
          },
        """
      end)

    flags = """
    return function(skills, mod, flag, skill)
    skills["first"] = {
      ignoreMinionTypes = true,
    }
    skills["second"] = {
    }end
    """

    {gems, skills, "return {\r\n#{families}\r\n}", flags}
  end
end
