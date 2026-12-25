defmodule Yap.GemIconsTest do
  use Yap.DataCase

  alias Yap.Gems
  alias Yap.Gems.{IconImporter, Icons, Snapshot}

  # A 16×16 lossless WebP that is not already in the offline seed.
  @new_image Base.decode64!("UklGRhoAAABXRUJQVlA4TA4AAAAvD8ADAAcQEf0PRET/Aw==")

  test "both offline catalogues cover every gem, sharing immutable WebPs by content" do
    icons = Repo.all(from i in "gem_icons", select: {i.sha, i.image, i.url})
    assert length(icons) == 722

    for {sha, image, url} <- icons do
      assert %{sha: ^sha} = IconImporter.verify!(image, sha, url)

      assert String.starts_with?(url, [
               "https://raw.githubusercontent.com/repoe-fork/poe2/",
               "https://cdn.poe2db.tw/image/Art/"
             ])
    end

    for {_, revision} <- Gems.latest() do
      {:ok, %{"gems" => gems}} = Gems.fetch(revision)
      links = Repo.all(from l in "gem_icon_links", where: l.revision == ^revision, select: {l.gem, l.sha}) |> Map.new()
      assert MapSet.new(Map.keys(links)) == MapSet.new(Map.keys(gems))
      assert links["SupportGemAcceleration"] == links["SupportGemAccelerationTwo"]

      lineage = for {key, %{"lineage" => true}} <- gems, do: Map.fetch!(links, key)
      assert length(lineage) == 90
      assert length(Enum.uniq(lineage)) == 90
    end

    assert Icons.sync!(__MODULE__) == []
  end

  test "the pinned socket wins, and Lineage and placeholder gems resolve to their own item art" do
    revision = String.duplicate("d", 40)
    sha = String.duplicate("1", 40)

    skills = %{
      "a" => %{"icon_dds_file" => "Art/2DArt/SkillIcons/Support/4k/Shock.dds"},
      "b" => %{"icon_dds_file" => "Art/2DArt/SkillIcons/Support/4k/BlankGreenSupport.dds"},
      "c" => %{"icon_dds_file" => "4k/"},
      "d" => %{"icon_dds_file" => "Art/2DArt/SkillIcons/4k/Freezing.dds"},
      "e" => %{"icon_dds_file" => "Art/2DArt/../other.dds"},
      "f" => %{"icon_dds_file" => "https://other.invalid/file.dds"},
      "g" => %{"icon_dds_file" => "Art/2DArt/SkillIcons/Support/4k/Shock.dds"}
    }

    gems = Map.new(Map.keys(skills), &{&1, %{"id" => &1, "lineage" => &1 in ~w(c g)}})

    items =
      for id <- ~w(b c), into: %{}, do: {id, %{"visual_identity" => %{"dds_file" => "Art/2DItems/Gems/#{id}.dds"}}}

    file = "data/Art/2DArt/SkillIcons/Support/4k/Shock.webp"
    sources = IconImporter.sources(revision, gems, skills, items, [%{"type" => "blob", "path" => file, "sha" => sha}])
    assert sources["a"] == {sha, ["https://raw.githubusercontent.com/repoe-fork/poe2/#{revision}/#{file}"]}
    assert sources["b"] == {nil, ["https://cdn.poe2db.tw/image/Art/2DItems/Gems/b.webp"]}
    assert sources["c"] == {nil, ["https://cdn.poe2db.tw/image/Art/2DItems/Gems/c.webp"]}

    assert sources["d"] ==
             {nil,
              [
                "https://cdn.poe2db.tw/image/Art/2DArt/SkillIcons/4k/Freezing.webp",
                "https://cdn.poe2db.tw/image/Art/2DArt/SkillIcons/Freezing.webp"
              ]}

    assert is_nil(sources["e"])
    assert is_nil(sources["f"])
    assert sources["g"] == sources["a"]
  end

  # Simulate the independent HTTP tasks while keeping tests entirely offline.
  def sources!(revision, gems) do
    send(self(), {:requested, revision, Map.keys(gems)})
    Map.take(Process.get(:sources), Map.keys(gems))
  end

  def get(url) do
    send(:ets.info(__MODULE__, :owner), {:download, url})

    case :ets.lookup(__MODULE__, url) do
      [] -> :missing
      [{_, :offline}] -> raise "offline"
      [{_, :limited}] -> {:stop, "HTTP 429"}
      [{_, bytes}] -> {:ok, bytes}
    end
  end

  defp snapshot(keys, patch \\ "1.0.1") do
    revision = Base.encode16(:crypto.strong_rand_bytes(20), case: :lower)
    data = %{"revision" => revision, "gems" => Map.new(keys, &{&1, %{"id" => &1}})}

    Repo.insert!(%Snapshot{
      revision: revision,
      patch: patch,
      version: "#{patch}.3",
      published_at: ~U[2026-12-25 01:00:00Z],
      catalogue: data |> JSON.encode!() |> :zlib.gzip()
    })

    on_exit(fn -> :persistent_term.erase({Gems, revision}) end)
    revision
  end

  test "a partial refresh reuses known blobs, downloads shared art once and retries only missing files" do
    :ets.new(__MODULE__, [:named_table])
    original = Gems.latest()["1.0.1"]
    spark = Icons.asset(original, "SkillGemSpark")
    support = Icons.asset(original, "SupportGemAcceleration")
    %{sha: sha} = IconImporter.verify!(spark, nil, "")
    revision = snapshot(~w(SkillGemSpark RankOne RankTwo Missing Broken))

    Process.put(:sources, %{
      "SkillGemSpark" => {sha, ["cached"]},
      "RankOne" => {nil, ["not-found", "regular"]},
      "RankTwo" => {nil, ["not-found", "regular"]},
      "Missing" => {nil, ["later"]},
      "Broken" => {nil, ["corrupt"]}
    })

    :ets.insert(__MODULE__, [{"regular", support}, {"corrupt", "no image"}])

    assert_raise RuntimeError, ~r/Invalid WebP/, fn -> Icons.sync!(__MODULE__) end
    assert_received {:requested, ^revision, _}
    assert_received {:download, "not-found"}
    assert_received {:download, "regular"}
    refute_received {:download, "regular"}
    refute_received {:download, "cached"}
    refute Repo.get!(Snapshot, revision).icons_ready
    assert Icons.asset(revision, "SkillGemSpark") == spark
    assert Icons.asset(revision, "RankOne") == support
    assert Icons.asset(revision, "RankTwo") == support
    assert is_nil(Icons.asset(revision, "Missing"))
    assert is_nil(Icons.asset(revision, "Broken"))

    :ets.insert(__MODULE__, [{"later", spark}, {"corrupt", support}])
    assert [%{revision: ^revision}] = Icons.sync!(__MODULE__)
    assert_received {:requested, ^revision, remaining}
    assert Enum.sort(remaining) == ["Broken", "Missing"]
    assert Repo.get!(Snapshot, revision).icons_ready
    assert Icons.asset(revision, "Broken") == support
    assert Icons.asset(revision, "Missing") == spark
    assert Icons.sync!(__MODULE__) == []
    refute_received {:requested, _, _}
  end

  test "failed requests and mismatched bytes never replace images on a pinned revision" do
    :ets.new(__MODULE__, [:named_table])
    original = Gems.latest()["1.0.1"]
    spark = Icons.asset(original, "SkillGemSpark")
    arc = Icons.asset(original, "SkillGemArc")
    revision = snapshot(["SkillGemSpark"])
    Process.put(:sources, %{"SkillGemSpark" => {String.duplicate("1", 40), ["changed"]}})
    :ets.insert(__MODULE__, {"changed", :offline})
    assert_raise RuntimeError, ~r/offline/, fn -> Icons.sync!(__MODULE__) end
    :ets.insert(__MODULE__, {"changed", arc})
    assert_raise RuntimeError, ~r/does not match/, fn -> Icons.sync!(__MODULE__) end
    assert is_nil(Icons.asset(revision, "SkillGemSpark"))
    assert Icons.asset(original, "SkillGemSpark") == spark

    Process.put(:sources, %{"SkillGemSpark" => {nil, ["changed"]}})
    assert [%{revision: ^revision}] = Icons.sync!(__MODULE__)
    assert Icons.asset(revision, "SkillGemSpark") == arc
    assert Icons.asset(original, "SkillGemSpark") == spark
  end

  test "an outage on one host still publishes new art from the other and notifies open planners" do
    :ets.new(__MODULE__, [:named_table])
    Yap.Trees.subscribe()
    image = @new_image
    %{sha: sha} = IconImporter.verify!(image, nil, "")
    refute Repo.exists?(from i in "gem_icons", where: i.sha == ^sha)
    revision = snapshot(~w(NewSupport OtherSupport))
    Process.put(:sources, %{"NewSupport" => {sha, ["pinned"]}, "OtherSupport" => {nil, ["cdn"]}})
    :ets.insert(__MODULE__, [{"pinned", :offline}, {"cdn", image}])
    assert_raise RuntimeError, ~r/offline/, fn -> Icons.sync!(__MODULE__) end
    assert_receive {:gem_icons, ^revision}
    assert is_nil(Icons.asset(revision, "NewSupport"))
    assert Icons.asset(revision, "OtherSupport") == image
    assert_received {:download, "pinned"}
    assert_received {:download, "cdn"}

    # The pinned file now matches a local blob, even though its host is still down.
    assert [%{revision: ^revision}] = Icons.sync!(__MODULE__)
    assert_receive {:gem_icons, ^revision}
    assert Icons.asset(revision, "NewSupport") == image
    assert Icons.sync!(__MODULE__) == []
    refute_received {:gem_icons, _}
    refute_received {:download, _}
  end

  test "an unversioned fallback URL is reused within a patch and fetched anew for the next one" do
    :ets.new(__MODULE__, [:named_table])
    replacement = Icons.asset(Gems.latest()["1.0.1"], "SkillGemSpark")
    Process.put(:sources, %{"Support" => {nil, ["cdn"]}})
    :ets.insert(__MODULE__, {"cdn", @new_image})
    first = snapshot(["Support"])
    assert [%{revision: ^first}] = Icons.sync!(__MODULE__)
    assert_received {:download, "cdn"}

    :ets.insert(__MODULE__, {"cdn", replacement})
    hotfix = snapshot(["Support"])
    assert [%{revision: ^hotfix}] = Icons.sync!(__MODULE__)
    refute_received {:download, "cdn"}

    next = snapshot(["Support"], "1.0.2")
    assert [%{revision: ^next}] = Icons.sync!(__MODULE__)
    assert_received {:download, "cdn"}
    assert Icons.asset(next, "Support") == replacement
    assert Icons.asset(hotfix, "Support") == @new_image
    assert Icons.asset(first, "Support") == @new_image
  end

  test "a shared blob does not carry its first CDN source across patches" do
    :ets.new(__MODULE__, [:named_table])
    replacement = Icons.asset(Gems.latest()["1.0.1"], "SkillGemSpark")
    %{sha: sha} = IconImporter.verify!(@new_image, nil, "")
    Process.put(:sources, %{"Support" => {nil, ["cdn"]}, "Pinned" => {sha, ["repo"]}})
    :ets.insert(__MODULE__, {"cdn", @new_image})
    old = snapshot(["Support"])
    assert [%{revision: ^old}] = Icons.sync!(__MODULE__)
    assert_received {:download, "cdn"}

    :ets.insert(__MODULE__, {"cdn", replacement})
    pinned = snapshot(["Pinned"], "1.0.2")
    assert [%{revision: ^pinned}] = Icons.sync!(__MODULE__)
    refute_received {:download, _}
    next = snapshot(["Support"], "1.0.2")
    assert [%{revision: ^next}] = Icons.sync!(__MODULE__)
    assert_received {:download, "cdn"}
    assert Icons.asset(next, "Support") == replacement
    assert Icons.asset(pinned, "Pinned") == @new_image
    assert Icons.asset(old, "Support") == @new_image

    # The new response shares bytes with a pre-existing, pinned icon.
    # Its CDN URL still belongs to this patch.
    later = snapshot(["Support"], "1.0.2")
    assert [%{revision: ^later}] = Icons.sync!(__MODULE__)
    refute_received {:download, _}
    assert Icons.asset(later, "Support") == replacement
  end

  test "images with valid dimensions and empty prefix codes remain pending until the next refresh" do
    :ets.new(__MODULE__, [:named_table])
    corrupt = Base.decode64!("UklGRhoAAABXRUJQVlA4TA4AAAAvD8ADAAAAAAAAAAAAAA==")
    assert Yap.WebP.size!(corrupt) == {16, 16}
    Process.put(:sources, %{"Support" => {nil, ["cdn"]}})
    :ets.insert(__MODULE__, {"cdn", corrupt})
    revision = snapshot(["Support"])
    assert_raise RuntimeError, ~r/Invalid WebP prefix table/, fn -> Icons.sync!(__MODULE__) end
    assert is_nil(Icons.asset(revision, "Support"))
    refute Repo.get!(Snapshot, revision).icons_ready

    :ets.insert(__MODULE__, {"cdn", @new_image})
    assert [%{revision: ^revision}] = Icons.sync!(__MODULE__)
    assert Icons.asset(revision, "Support") == @new_image
  end

  test "icons require a complete keyframe partition and a static image" do
    lossy = Base.decode64!("UklGRiQAAABXRUJQVlA4IBgAAAAwAQCdASoQABAAAgA0JaQAA3AA/vv9UAA=")
    assert %{image: ^lossy} = IconImporter.verify!(lossy, nil, "valid")
    <<header::binary-20, _tag::24, rest::binary>> = lossy
    oversized = <<header::binary, 0x7FFFF0::little-24, rest::binary>>
    assert_raise ArgumentError, ~r/Invalid WebP frame/, fn -> IconImporter.verify!(oversized, nil, "broken") end

    <<"RIFF", _::32, "WEBP", frame::binary>> = @new_image

    animated =
      <<"RIFF", 22 + byte_size(frame)::little-32, "WEBPVP8X", 10::little-32, 2, 0::24, 15::little-24, 15::little-24,
        frame::binary>>

    assert_raise ArgumentError, ~r/Animated WebP/, fn -> IconImporter.verify!(animated, nil, "animated") end
  end

  test "an invalid fallback can use another size but a rate limit stops further requests" do
    :ets.new(__MODULE__, [:named_table])
    :ets.insert(__MODULE__, [{"large", "<html>"}, {"standard", @new_image}, {"limited", :limited}])
    assert %{url: "standard"} = IconImporter.fetch({nil, ["large", "standard"]}, __MODULE__)
    assert_received {:download, "large"}
    assert_received {:download, "standard"}
    assert {:stop, "HTTP 429"} = IconImporter.fetch({nil, ["limited", "standard"]}, __MODULE__)
    refute_received {:download, "standard"}
  end

  test "a single request failure cannot starve the rest of the same provider" do
    :ets.new(__MODULE__, [:named_table])
    keys = for i <- 1..12, do: "Gem#{i}"
    revision = snapshot(keys)
    Process.put(:sources, Map.new(keys, &{&1, {nil, [&1]}}))
    for key <- keys, do: :ets.insert(__MODULE__, {key, @new_image})
    :ets.insert(__MODULE__, {hd(keys), :offline})
    assert_raise RuntimeError, ~r/offline/, fn -> Icons.sync!(__MODULE__) end
    assert is_nil(Icons.asset(revision, hd(keys)))
    for key <- tl(keys), do: assert(Icons.asset(revision, key) == @new_image)
  end

  test "a provider outage halts the batch and leaves all missing links available for retry" do
    :ets.new(__MODULE__, [:named_table])
    keys = for i <- 1..24, do: "Gem#{i}"
    revision = snapshot(keys)
    Process.put(:sources, Map.new(keys, &{&1, {nil, [&1]}}))
    for key <- keys, do: :ets.insert(__MODULE__, {key, :offline})
    assert_raise RuntimeError, ~r/offline/, fn -> Icons.sync!(__MODULE__) end
    refute Repo.get!(Snapshot, revision).icons_ready
    # Three failures plus up to two already in flight.
    {:messages, messages} = Process.info(self(), :messages)
    assert Enum.count(messages, &match?({:download, _}, &1)) in 3..5

    for key <- keys, do: :ets.insert(__MODULE__, {key, @new_image})
    assert [%{revision: ^revision}] = Icons.sync!(__MODULE__)
    assert Repo.get!(Snapshot, revision).icons_ready
    for key <- keys, do: assert(Icons.asset(revision, key) == @new_image)
  end
end
