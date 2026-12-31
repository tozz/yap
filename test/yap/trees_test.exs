defmodule Yap.TreesTest do
  use Yap.DataCase

  alias Yap.Trees
  alias Yap.Trees.{Importer, Snapshot}

  test "connections distinguish ring arcs, explicit curve centres and straight chords" do
    source = %{"orbit" => 2, "group" => 42, "out" => ~w(2 3 4 5 6 7)}
    same_ring = %{"orbit" => 2, "group" => 42, "out" => []}

    nodes = %{
      "1" => source,
      "2" => same_ring,
      "3" => same_ring,
      "4" => same_ring,
      "5" => %{same_ring | "orbit" => 1},
      "6" => %{same_ring | "group" => 41},
      "7" => %{same_ring | "orbit" => 0}
    }

    groups = %{"42" => %{"x" => -30, "y" => 60}}
    data = %{"nodes" => nodes, "groups" => groups}

    overrides = [
      %{"to" => "3", "orbit" => 0},
      %{"to" => "4", "orbit" => 1, "orbitX" => 0, "orbitY" => 45},
      %{"to" => "7", "orbit" => 0, "orbitX" => 15, "orbitY" => -8}
    ]

    export = put_in(data, ["nodes", "1", "connections"], overrides)
    expected = %{"2" => [-30, 60], "4" => [0, 45], "7" => [15, -8]}

    assert Importer.arcs(export)["1"] == expected
    assert Importer.arcs(Map.delete(export, "groups"))["1"] == Map.delete(expected, "2")
  end

  # Serve the checked-in graph under two other revisions to exercise the
  # catalog without a network connection or writes to the original snapshot.
  defmodule Source do
    def commits! do
      original = Enum.find(Trees.versions(), &(&1.revision == "1a72b08b75823aae3110523a81f164a99511e7e7"))

      [
        %{original | revision: String.duplicate("c", 40), published_at: DateTime.add(original.published_at, 60)},
        original,
        %{original | revision: String.duplicate("a", 40), published_at: DateTime.add(original.published_at, -60)}
      ]
    end

    def download!(meta) do
      send(self(), {:download, meta.revision})
      [_, original, _] = commits!()
      snapshot = Yap.Repo.get!(Snapshot, original.revision)

      graph = revise(snapshot.graph, meta.revision)
      struct!(snapshot, Map.put(meta, :graph, graph))
    end

    defp revise(blob, revision) do
      graph = blob |> :zlib.gunzip() |> JSON.decode!()
      {:ok, tree} = Trees.fetch(graph["revision"])
      graph |> Map.merge(%{"revision" => revision, "choices" => tree.choices}) |> JSON.encode!() |> :zlib.gzip()
    end
  end

  test "concurrent first searches share a graph and replace expired handles without replacing the tree" do
    [next] = Trees.sync!(source: Source)
    on_exit(fn -> Trees.clear_cache(next.revision) end)

    workers =
      for _ <- 1..6 do
        Task.async(fn ->
          {:ok, tree} = Trees.fetch(next.revision)
          Trees.native_graph(tree)
        end)
      end

    assert [graph] = workers |> Task.await_many() |> Enum.uniq()
    assert is_reference(graph)
    {:ok, tree} = Trees.fetch(next.revision)
    assert Trees.native_graph(tree) === graph
    {:ok, snapshot} = Trees.snapshot(next.revision)
    refute Trees.native_graph(snapshot)

    # A handle from a previous library load is no longer a Graph.
    # Simulate that without unloading the library in the suite's VM.
    expired = make_ref()
    :persistent_term.put(tree.graph_key, expired)
    refute Trees.Native.connected(expired, [], %{})
    refute Trees.Native.rank(expired, [], %{available: MapSet.new(), scores: %{}}, %{}, 1)
    fresh = Trees.native_graph(tree)
    assert is_reference(fresh) and fresh not in [expired, graph]
    assert Trees.native_graph(tree) === fresh
    assert Trees.Native.connected(fresh, [], %{}) == MapSet.new()
  end

  defmodule ReleaseBoundary do
    def commits! do
      first = Enum.find(Trees.versions(), &(&1.version == "1.0.0c"))

      [
        %{first | revision: String.duplicate("d", 40)},
        %{first | revision: String.duplicate("f", 40), published_at: DateTime.add(first.published_at, -1)}
      ]
    end

    defdelegate download!(meta), to: Source
  end

  for history <- [true, false] do
    test "sync with history=#{history} includes the first release and stops before downloading earlier commits" do
      [first, earlier] = ReleaseBoundary.commits!()
      assert [^first] = Trees.sync!(source: ReleaseBoundary, history: unquote(history))
      assert_received {:download, revision}
      assert revision == first.revision
      refute_received {:download, _}
      assert Trees.asset(earlier.revision, :graph) == nil
    end
  end

  test "term IDs, class overrides and granted skills stay together in the graph" do
    data = import_fixture()
    [first | rest] = data["classes"]
    first = Map.put(first, "overridePairs", %{"28975" => 1})
    replacement = Map.put(data["nodes"]["28975"], "stats", ["[Minion|Minions] deal more damage"])

    graph =
      data
      |> Map.merge(%{"classes" => [first | rest], "skillOverrides" => %{"1" => replacement}})
      |> put_in(["nodes", "28975", "stats"], ["[Spell] Damage"])
      |> put_in(["nodes", "19530", "grantedSkill"], %{
        "typeLine" => "Bloodstalker",
        "secDescrText" => "Enter [Stealth].",
        "properties" => [%{"name" => "[Spell], [Trigger]", "values" => []}]
      })
      |> normalize()

    assert graph.nodes["28975"]["stats"] == ["[Spell] Damage"]
    assert hd(graph.classes).overrides["28975"]["stats"] == replacement["stats"]
    assert graph.grants["Bloodstalker"] == %{description: "Enter [Stealth].", tags: "[Spell], [Trigger]"}
  end

  defmodule Unavailable do
    def commits!, do: Source.commits!()
    def download!(_), do: raise("upstream unavailable")
  end

  test "granted skill tabs keep named explanations without the example gem's stats" do
    data = import_fixture()
    [first | rest] = data["classes"]
    first = Map.put(first, "overridePairs", %{"28975" => 1})

    skill = %{
      "typeLine" => "Herald of Chayula",
      "secDescrText" => "Attacks inflict [Decay].",
      "gemTabs" => [
        %{"name" => "Herald of Chayula", "pages" => [%{"description" => "Primary"}]},
        %{
          "name" => " Dreamer's Wrath ",
          "pages" => [
            %{"description" => "[Consume] [Decay].", "stats" => ["10 damage"]},
            %{"description" => "Also affects nearby targets."}
          ]
        },
        %{"name" => "Empty", "pages" => [%{"description" => " "}]},
        %{"name" => nil, "pages" => [%{"description" => "Anonymous"}]},
        %{"name" => "Stats only", "pages" => [%{"stats" => ["More damage"]}]}
      ]
    }

    replacement = Map.put(data["nodes"]["28975"], "grantedSkill", %{skill | "typeLine" => "Override"})

    graph =
      data
      |> Map.merge(%{"classes" => [first | rest], "skillOverrides" => %{"1" => replacement}})
      |> put_in(["nodes", "34817", "grantedSkill"], skill)
      |> put_in(["nodes", "635", "variantEffects", Access.at(0), "grantedSkill"], %{skill | "typeLine" => "Variant"})
      |> normalize()

    tabs = [%{"name" => "Dreamer's Wrath", "description" => "[Consume] [Decay].\nAlso affects nearby targets."}]
    assert graph.choices["grantTabs"] == %{"Herald of Chayula" => tabs, "Override" => tabs, "Variant" => tabs}
    assert graph.nodes["34817"]["stats"] == ["Grants Skill: <underline>{Herald of Chayula}"]
  end

  defmodule Incomplete do
    @broken String.duplicate("b", 40)

    def commits! do
      [next | _] = commits = Source.commits!()
      [%{next | revision: @broken, published_at: DateTime.add(next.published_at, 60)} | commits]
    end

    def download!(%{revision: @broken}), do: raise(Importer.InvalidExportError, "Incomplete artwork")
    def download!(meta), do: Source.download!(meta)
  end

  test "a malformed head is reported after installing the next valid release and backfilling history" do
    [bad, next, original, old] = Incomplete.commits!()
    Trees.subscribe()

    assert_raise Importer.InvalidExportError, ~r/Imported 2 valid revisions.*Incomplete artwork/, fn ->
      Trees.sync!(source: Incomplete, history: true)
    end

    assert [^next, ^original, ^old | _] = Trees.versions()
    assert Trees.fetch(bad.revision) == :error
    assert_received :trees_changed
    assert_received :trees_changed
    refute_received :trees_changed
  end

  test "head sync and historical backfill are independent, immutable and idempotent" do
    Trees.subscribe()
    [new, original, older] = Source.commits!()
    before = Trees.asset(original.revision, :graph)
    assert [^new] = Trees.sync!(source: Source)
    assert_receive {:download, _}
    assert_receive :trees_changed
    assert [^new, ^original | _] = Trees.versions()
    assert [^older] = Trees.sync!(source: Source, history: true)
    assert_receive {:download, _}
    assert [] = Trees.sync!(source: Source, history: true)
    refute_received {:download, _}
    assert Trees.asset(original.revision, :graph) == before

    assert Trees.asset(older.revision, :graph) |> :zlib.gunzip() |> JSON.decode!() |> Map.fetch!("revision") ==
             older.revision
  end

  test "a failed download cannot change the picker or the data used by existing builds" do
    before = Trees.versions()
    assert_raise RuntimeError, "upstream unavailable", fn -> Trees.sync!(source: Unavailable) end
    assert Trees.versions() == before
    assert {:ok, tree} = Trees.fetch(hd(before).revision)
    assert tree.version == hd(before).version
  end

  test "ingest rejects malformed links, positions and incomplete snapshots" do
    node = %{"skill" => 1, "id" => "example", "out" => ["2"], "name" => "Simple", "stats" => [], "x" => 1, "y" => 1}
    data = %{"tree" => "Default", "classes" => [], "nodes" => %{"1" => node}}
    assert_raise ArgumentError, ~r/Broken connection/, fn -> Importer.normalize!(data, %{}) end

    assert_raise ArgumentError, ~r/Invalid position/, fn ->
      Importer.normalize!(put_in(data, ["nodes", "1", "x"], nil), %{})
    end

    assert_raise ArgumentError, ~r/Incomplete class/, fn ->
      Importer.normalize!(put_in(data, ["nodes", "1", "out"], []), %{})
    end
  end

  test "an atlas must have image data and match the dimensions and bounds of its frames" do
    meta = hd(Trees.versions())
    data = import_fixture() |> JSON.encode!()
    # Two 4×2 test sheets encoded with cwebp, then the extended WebP with alpha from GGG.
    lossless = Base.decode64!("UklGRhoAAABXRUJQVlA4TA4AAAAvA0AAAAcQEf0PRET/Aw==")
    lossy = Base.decode64!("UklGRiQAAABXRUJQVlA4IBgAAAAwAQCdASoEAAIAAgA0JaQAA3AA/vv9UAA=")
    sheet = Trees.asset("1a72b08b75823aae3110523a81f164a99511e7e7", :skills)

    for {image, w, h} <- [{lossy, 4, 2}, {lossless, 4, 2}, {sheet, 1127, 1606}] do
      frame = %{frame: %{x: w - 1, y: h - 1, w: 1, h: 1}}
      atlas = %{frames: %{"normalActive:" => frame}, meta: %{size: %{w: w, h: h}}}
      assert %Snapshot{skills: ^image} = Importer.decode!(meta, data, JSON.encode!(atlas), image)

      mismatched = put_in(atlas.meta.size.w, w + 1)

      assert_raise Importer.InvalidExportError, ~r/Mismatched skills atlas dimensions/, fn ->
        Importer.decode!(meta, data, JSON.encode!(mismatched), image)
      end

      for axis <- [:w, :h] do
        outside = put_in(atlas.frames["normalActive:"].frame[axis], 2)

        assert_raise Importer.InvalidExportError, ~r/frame out of bounds/, fn ->
          Importer.decode!(meta, data, JSON.encode!(outside), image)
        end
      end
    end

    frame = %{frame: %{x: 0, y: 0, w: 4, h: 2}}
    metadata = JSON.encode!(%{frames: %{"normalActive:" => frame}, meta: %{size: %{w: 4, h: 2}}})

    for broken <- [
          <<"RIFF", 4::little-32, "WEBP">>,
          <<"RIFF", 22::little-32, "WEBPVP8X", 10::little-32, 0::32, 3::little-24, 1::little-24>>,
          :binary.replace(lossy, <<0x9D, 1, 0x2A>>, <<0, 0, 0>>),
          :binary.replace(lossless, <<0x2F>>, <<0x00>>),
          binary_part(lossy, 0, byte_size(lossy) - 1)
        ] do
      assert_raise Importer.InvalidExportError, ~r/WebP/, fn ->
        Importer.decode!(meta, data, metadata, broken)
      end
    end
  end

  test "only empty placeholders may lack stable IDs" do
    data = import_fixture()
    empty = %{"id" => nil, "name" => "", "icon" => "", "stats" => [], "out" => []}

    tree =
      data
      |> put_in(["nodes", "placeholder"], empty)
      |> put_in(["nodes", "omitted-id"], Map.delete(empty, "id"))
      |> normalize()

    refute Map.has_key?(tree.nodes, "placeholder")
    refute Map.has_key?(tree.nodes, "omitted-id")
    assert tree.nodes["28975"]["name"] == "Pure Power"

    for id <- [nil, 42, " "] do
      assert_raise ArgumentError, ~r/Invalid passive IDs/, fn ->
        data |> put_in(["nodes", "28975", "id"], id) |> normalize()
      end
    end

    # Class overrides replace the IDs used for migration, too.
    override = %{data["nodes"]["28975"] | "id" => data["nodes"]["16"]["id"]}
    [first | rest] = data["classes"]
    first = Map.put(first, "overridePairs", %{"28975" => 1})
    changed = Map.merge(data, %{"classes" => [first | rest], "skillOverrides" => %{"1" => override}})
    assert_raise ArgumentError, ~r/Invalid passive IDs/, fn -> normalize(changed) end
  end

  test "both Energy Shield sizes skip the top gutter without moving the sockets or changing neighbouring icons" do
    shield = "Art/2DArt/SkillIcons/passives/EnergyShieldNode.png"

    data =
      import_fixture()
      |> put_in(["nodes", "8349", "icon"], shield)
      |> put_in(["nodes", "42077", "icon"], shield)

    normal = %{"frame" => %{"x" => 102, "y" => 68, "w" => 34, "h" => 34}}
    notable = %{"frame" => %{"x" => 1078, "y" => 517, "w" => 49, "h" => 49}}
    frames = %{"normalActive:" => normal, "normalActive:#{shield}" => normal, "notableActive:#{shield}" => notable}
    graph = Importer.normalize!(data, frames)
    assert graph.nodes["8349"]["sprite"] == [105, 74, 28, 28]
    assert graph.nodes["42077"]["sprite"] == [1082, 525, 41, 41]
    assert graph.nodes["4739"]["sprite"] == [102, 68, 34, 34]

    for key <- ["8349", "42077"] do
      assert Map.take(graph.nodes[key], ~w(x y out)) == Map.take(data["nodes"][key], ~w(x y out))
    end
  end

  test "a familiar radius cannot hide a change to the Entwined Realities condition" do
    data = import_fixture()
    [line] = data["nodes"]["32905"]["stats"]

    for changed <- [
          String.replace(line, "allocated Keystone Passive Skills", "allocated Jewel Sockets"),
          line <> " at double cost"
        ] do
      assert_raise ArgumentError, ~r/Unknown Entwined Realities/, fn ->
        data |> put_in(["nodes", "32905", "stats"], [changed]) |> normalize()
      end
    end
  end

  test "global Wisdom and Entwined unlocks cannot silently change on an alternate ascendancy" do
    data = import_fixture()

    for {class, key} <- [{"Druid", "32905"}, {"Ranger", "46454"}] do
      alt = %{"id" => "Alternate", "name" => "Alternate", "overridePairs" => %{key => 11705}}

      classes =
        for c <- data["classes"] do
          if c["name"] == class do
            Map.update!(c, "ascendancies", &[alt | &1])
          else
            c
          end
        end

      replacement = %{
        "id" => "AlternateNotable",
        "skill" => 11705,
        "name" => "Alternate notable",
        "ascendancyId" => "Alternate",
        "stats" => ["10% increased Damage"]
      }

      changed = Map.merge(data, %{"classes" => classes, "skillOverrides" => %{"11705" => replacement}})

      assert_raise ArgumentError, "Unsupported allocation rule override at #{key}", fn -> normalize(changed) end
    end
  end

  test "incomplete choices and dangling requirements cannot become a new release" do
    data = import_fixture()

    for key <- ~w(32905 46454) do
      assert_raise ArgumentError, ~r/Unknown (Traveller's Wisdom|Entwined Realities)/, fn ->
        data |> put_in(["nodes", key, "stats"], ["Changed mechanic"]) |> normalize()
      end
    end

    # Losing both conversion fields must not turn weapon masteries into
    # unrestricted free shared passives.
    for key <- ~w(50042 8272) do
      assert_raise ArgumentError, "Invalid weapon set conversion at #{key}", fn ->
        data
        |> update_in(["nodes", key], &Map.drop(&1, ~w(passivePointsGranted weaponPassivePointsGranted)))
        |> normalize()
      end
    end

    for {key, property} <- [
          {"50042", "passivePointsGranted"},
          {"50042", "weaponPassivePointsGranted"},
          {"8478", "isFree"},
          {"42416", "isMultipleChoiceVariant"},
          {"42416", "variantEffects"},
          {"12795", "isMultipleChoiceOption"},
          {"12795", "multipleChoiceParent"}
        ] do
      assert_raise ArgumentError, fn -> data |> update_in(["nodes", key], &Map.delete(&1, property)) |> normalize() end
    end

    assert_raise ArgumentError, fn ->
      data |> put_in(["nodes", "42416", "variantEffects", Access.at(0), "stats"], [" "]) |> normalize()
    end

    assert_raise ArgumentError, fn ->
      data |> put_in(["nodes", "479", "unlockConstraint", "ascendancy"], "Unknown") |> normalize()
    end

    for {key, property, value} <- [
          {"42416", "variantEffects", []},
          {"42416", "variantEffects", List.duplicate(%{"effect" => 1, "stats" => ["Duplicate"]}, 2)},
          {"12795", "multipleChoiceParent", 34566},
          {"50042", "weaponPassivePointsGranted", 6.0},
          {"50042", "weaponPassivePointsGranted", -6},
          {"8478", "isFree", false},
          {"5252", "unlockConstraint", %{"nodes" => [999_999]}}
        ] do
      assert_raise ArgumentError, fn -> data |> put_in(["nodes", key, property], value) |> normalize() end
    end
  end

  test "point and attribute grants must be numeric before a snapshot can be used" do
    data = import_fixture()

    for field <- ~w(grantedPassivePoints grantedStrength grantedDexterity grantedIntelligence) do
      assert_raise ArgumentError, ~r/Invalid grant at 49759/, fn ->
        data |> put_in(["nodes", "49759", field], "1") |> normalize()
      end
    end
  end

  test "unnamed slots in the release roster are placeholders" do
    data = import_fixture()
    slots = [%{"id" => "Ranger2", "name" => nil}, %{"id" => "Empty", "name" => ""}]
    path = ["classes", Access.filter(&(&1["name"] == "Ranger")), "ascendancies"]
    graph = data |> update_in(path, &(&1 ++ slots)) |> normalize()
    ranger = Enum.find(graph.classes, &(&1.name == "Ranger"))
    assert Enum.map(ranger.ascendancies, & &1.id) == ~w(Ranger1 Ranger3)
  end

  test "an ordinary passive and a cluster containing its own class start must connect to the shared tree" do
    data = import_fixture()

    for detached <- [~w(28975), ~w(54447 4739 44871)] do
      nodes =
        Map.new(data["nodes"], fn {key, node} ->
          out =
            if key in detached do
              Enum.filter(node["out"], &(&1 in detached))
            else
              Enum.reject(node["out"], &(&1 in detached))
            end

          {key, Map.put(node, "out", out)}
        end)

      assert_raise ArgumentError, ~r/Disconnected passive node/, fn ->
        normalize(Map.put(data, "nodes", nodes))
      end
    end
  end

  test "an exported ascendancy must remain reachable from its own start" do
    data = import_fixture()

    # A missing start previously dropped the branch from the roster but
    # retained its nodes outside the playable tree.
    assert_raise ArgumentError, ~r/Disconnected ascendancy/, fn ->
      data |> put_in(["nodes", "40721", "isAscendancyStart"], false) |> normalize()
    end

    assert_raise ArgumentError, ~r/Disconnected ascendancy/, fn ->
      data |> put_in(["nodes", "28975", "ascendancyId"], "Sorceress1") |> normalize()
    end
  end

  test "a branch without a start inherits one parent and carries its own skills and artwork" do
    data = import_fixture()
    alt = %{"id" => "Witch3b", "name" => "Abyssal Lich", "overridePairs" => %{"2516" => 11705}}

    classes =
      for c <- data["classes"] do
        if c["name"] == "Witch" do
          Map.update!(c, "ascendancies", &(&1 ++ [alt]))
        else
          c
        end
      end

    replacement = %{
      "id" => "AbyssalNotable",
      "skill" => 11705,
      "name" => "Steward of Kulemak",
      "ascendancyId" => "Witch3b",
      "stats" => ["Consume a [Charges|Power Charge]", "Grants Skill: <underline>{Abyssal Apparition}"],
      "grantedSkill" => %{"typeLine" => "Abyssal Apparition", "secDescrText" => "Repeat a [Spell]."}
    }

    data = Map.merge(data, %{"classes" => classes, "skillOverrides" => %{"11705" => replacement}})
    graph = normalize(data)
    witch = Enum.find(graph.classes, &(&1.name == "Witch"))
    branch = Enum.find(witch.ascendancies, &(&1.id == "Witch3b"))
    assert branch.start == "23710" and branch.base == "Witch3"
    assert branch.overrides["2516"]["stats"] == replacement["stats"]
    assert branch.overrides["2516"]["sprite"] == [0, 0, 1, 1]
    assert graph.grants["Abyssal Apparition"].description == "Repeat a [Spell]."
    assert graph.nodes["2516"]["name"] == "Price of Power"

    branch_path = ["classes", Access.filter(&(&1["name"] == "Witch")), "ascendancies", Access.at(-1)]

    assert_raise ArgumentError, ~r/Disconnected ascendancy Abyssal Lich/, fn ->
      data |> put_in(branch_path ++ ["overridePairs"], %{}) |> normalize()
    end

    assert_raise ArgumentError, ~r/Duplicate ascendancy IDs/, fn ->
      data |> put_in(branch_path ++ ["id"], "Witch3") |> normalize()
    end

    for bad <- [nil, graph.nodes["2995"]["id"]] do
      assert_raise ArgumentError, ~r/Invalid passive IDs/, fn ->
        data |> put_in(["skillOverrides", "11705", "id"], bad) |> normalize()
      end
    end

    for source <- ["4739", "49759", "23710", "absent"] do
      pairs = %{"2516" => 11705, source => 11705}

      assert_raise ArgumentError, ~r/Invalid (parent|socket)/, fn ->
        data |> put_in(branch_path ++ ["overridePairs"], pairs) |> normalize()
      end
    end
  end

  # Reuse the frozen graph's real topology. Source class indexes include
  # unavailable classes, so rebuild those indexes for the playable roster.
  defp import_fixture do
    snapshot = Trees.asset("1a72b08b75823aae3110523a81f164a99511e7e7", :graph) |> :zlib.gunzip() |> JSON.decode!()
    classes = snapshot["classes"]
    starts = classes |> Enum.with_index() |> Enum.group_by(fn {c, _} -> c["start"] end, &elem(&1, 1))

    nodes =
      Enum.reduce(starts, snapshot["nodes"], fn {key, ids}, nodes -> put_in(nodes, [key, "classStartIndex"], ids) end)

    {:ok, tree} = Trees.fetch(snapshot["revision"])

    nodes =
      Enum.reduce(tree.choices["options"], nodes, fn {key, options}, nodes ->
        if hd(options)["child"] do
          Enum.reduce(options, nodes, fn option, acc ->
            put_in(acc, [option["key"], "multipleChoiceParent"], String.to_integer(key))
          end)
        else
          effects = for opt <- options, do: %{"effect" => String.to_integer(opt["key"]), "stats" => opt["stats"]}
          put_in(nodes, [key, "variantEffects"], effects)
        end
      end)

    nodes =
      Enum.reduce(tree.choices["conversions"], nodes, fn {key, amount}, nodes ->
        put_in(nodes, [key, "weaponPassivePointsGranted"], amount)
      end)

    roster =
      for c <- classes do
        c = Map.update!(c, "ascendancies", &Enum.reject(&1, fn a -> a["base"] end))
        Map.merge(c, %{"base_str" => c["base"]["str"], "base_dex" => c["base"]["dex"], "base_int" => c["base"]["int"]})
      end

    %{"tree" => "Default", "nodes" => nodes, "classes" => roster}
  end

  defp normalize(data) do
    frame = %{"frame" => %{"x" => 0, "y" => 0, "w" => 1, "h" => 1}}
    Importer.normalize!(data, %{"normalActive:" => frame})
  end

  test "each class and ascendancy starts on its own connected point pool" do
    for snapshot <- Trees.versions() do
      {:ok, tree} = Trees.fetch(snapshot.revision)
      refute Enum.any?(tree.links, fn {id, neighbours} -> id in neighbours end)

      for character <- Map.values(tree.classes) do
        assert Enum.all?(Map.fetch!(tree.links, character["start"]), &is_nil(tree.nodes[&1]["ascendancyId"]))

        for asc <- character["ascendancies"] do
          pool = asc["base"] || asc["id"]
          assert Enum.all?(Map.fetch!(tree.links, asc["start"]), &(tree.nodes[&1]["ascendancyId"] == pool))
        end
      end
    end
  end

  test "same-named variants keep their own secondary actions" do
    skill = fn tabs ->
      %{
        "typeLine" => "Into The Shadows",
        "secDescrText" => "Enter Stealth.",
        "gemTabs" => [%{"name" => "Into The Shadows"} | tabs]
      }
    end

    extra = fn name -> [%{"name" => name, "pages" => [%{"description" => "Only #{name}."}]}] end

    graph =
      import_fixture()
      |> put_in(["nodes", "11312", "grantedSkill"], skill.([]))
      |> put_in(["nodes", "11312", "variantEffects", Access.at(0), "grantedSkill"], skill.(extra.("First")))
      |> put_in(["nodes", "11312", "variantEffects", Access.at(1), "grantedSkill"], skill.(extra.("Second")))
      |> normalize()

    refute graph.choices["grantTabs"]["Into The Shadows"]
    [a, b] = graph.choices["options"]["11312"]
    assert [%{"name" => "First"}] = a["grants"]["Into The Shadows"]["tabs"]
    assert [%{"name" => "Second"}] = b["grants"]["Into The Shadows"]["tabs"]
  end
end
