defmodule Yap.GearArtworkTest do
  use Yap.DataCase

  alias Yap.{GameData, Gear}
  alias Yap.Gear.{Artwork, Snapshot}

  @new Base.decode64!("UklGRhoAAABXRUJQVlA4TA4AAAAvD8ADAAcQEf0PRET/Aw==")
  @first "Art/2DItems/Bows/First Bow.webp"
  @second "Art/2DItems/Bows/Second.webp"
  @fallback "Art/2DItems/Bows/Missing.webp"

  def get(url) do
    send(:ets.info(__MODULE__, :owner), {:download, url})

    case :ets.lookup(__MODULE__, Path.basename(url)) do
      [] -> :missing
      [{_, :limited}] -> {:stop, "HTTP 429"}
      [{_, image}] -> {:ok, image}
    end
  end

  defp isolated do
    :ets.new(__MODULE__, [:named_table])
    Repo.update_all(Snapshot, set: [artwork_ready: true])
  end

  defp snapshot(char, patch, paths) do
    meta = %{revision: String.duplicate(char, 40), version: patch, patch: patch, published_at: ~U[2026-12-25 12:00:00Z]}
    sample = Snapshot.new(meta, nil)
    row = %{sample | catalogue: :zlib.gzip("{}"), image_sources: :zlib.gzip(JSON.encode!(paths))}
    Repo.insert!(row).revision
  end

  test "offline pictures cover every available path, verify as static WebPs and share bytes across patches" do
    files = Repo.all(from a in "gear_artwork", select: {a.sha, a.image, a.url})
    assert length(files) == 1153

    for {sha, image, url} <- files do
      assert %{sha: ^sha} = Yap.Artwork.verify!(image, sha, url, :gear)
    end

    for {patch, rev} <- Gear.latest() do
      {:ok, gear} = Gear.fetch(rev)
      paths = Repo.get!(Snapshot, rev).image_sources |> :zlib.gunzip() |> JSON.decode!()

      expected = for type <- ~w(bases uniques), {_, item} <- gear[type], into: MapSet.new(), do: item["art"]
      assert expected == MapSet.new(Map.keys(paths))
      links = Repo.all(from l in "gear_artwork_links", where: l.revision == ^rev, select: {l.path, l.sha}) |> Map.new()
      assert map_size(links) == 1153
      assert map_size(paths) - map_size(links) == %{"1.0.0" => 1, "1.0.1" => 3}[patch]
      for {path, sha} when is_binary(sha) <- paths, do: assert(links[path] == sha)

      image = Artwork.asset(rev, gear["uniques"]["214"]["art"])
      {w, h} = Yap.WebP.size!(image, static: true)
      assert w != h
      assert_raise ArgumentError, fn -> Yap.Artwork.verify!(image, nil, "", :gem) end
    end
  end

  test "only exact game paths and valid revisions can reach either fixed host" do
    sha = String.duplicate("a", 40)
    {^sha, [raw]} = Artwork.file(sha, @first, sha)
    assert raw == "https://raw.githubusercontent.com/repoe-fork/poe2/#{sha}/data/Art/2DItems/Bows/First%20Bow.webp"
    assert {nil, ["https://cdn.poe2db.tw/image/" <> _]} = Artwork.file(sha, @first, nil)

    for bad <- ["Art/2DItems/../Other.webp", "//example.invalid", "Art/2DItems/x.webp?x", "Art/2DItems/x%2fy.webp"] do
      assert_raise ArgumentError, fn -> Artwork.file(sha, bad, nil) end
    end

    assert_raise ArgumentError, fn -> Artwork.file("bad", @first, sha) end
    assert_raise ArgumentError, fn -> Artwork.file(sha, @first, "bad") end
  end

  test "one download satisfies two paths, a CDN miss retries, and subsequent runs are idle" do
    isolated()
    sha = GameData.blob_id(@new)
    rev = snapshot("a", "1.0.1", %{@first => sha, @second => sha, @fallback => nil})
    :ets.insert(__MODULE__, [{"First%20Bow.webp", @new}, {"Second.webp", @new}])
    assert [%{revision: ^rev}] = Artwork.sync!(__MODULE__)
    assert_received {:download, "https://raw." <> _}
    refute_received {:download, "https://raw." <> _}
    assert_received {:download, "https://cdn." <> _}
    assert Artwork.asset(rev, @first) == @new
    assert Artwork.asset(rev, @second) == @new
    refute Artwork.asset(rev, @fallback)
    refute Repo.get!(Snapshot, rev).artwork_ready
    assert Artwork.sync!(__MODULE__) == []
    assert_received {:download, "https://cdn." <> _}

    :ets.insert(__MODULE__, {"Missing.webp", @new})
    assert [%{revision: ^rev}] = Artwork.sync!(__MODULE__)
    assert_received {:download, "https://cdn." <> _}
    assert Repo.get!(Snapshot, rev).artwork_ready
    assert Artwork.sync!(__MODULE__) == []
    refute_received {:download, _}
  end

  test "cache pinned images globally and CDN choices only within the same patch" do
    isolated()
    sha = GameData.blob_id(@new)
    :ets.insert(__MODULE__, {"Missing.webp", @new})
    first = snapshot("a", "1.0.1", %{@fallback => nil})
    assert [_] = Artwork.sync!(__MODULE__)
    assert_received {:download, "https://cdn." <> _}

    second = snapshot("b", "1.0.1", %{@first => sha, @fallback => nil})
    assert [_] = Artwork.sync!(__MODULE__)
    refute_received {:download, _}
    assert Artwork.asset(second, @first) == @new

    replacement = Yap.Gems.Icons.asset(Yap.Gems.latest()["1.0.1"], "SkillGemSpark")
    :ets.insert(__MODULE__, {"Missing.webp", replacement})
    third = snapshot("c", "1.0.2", %{@first => sha, @fallback => nil})
    assert [_] = Artwork.sync!(__MODULE__)
    assert_received {:download, "https://cdn." <> _}
    refute_received {:download, _}
    assert Artwork.asset(first, @fallback) == @new
    assert Artwork.asset(second, @fallback) == @new
    assert Artwork.asset(third, @fallback) == replacement
  end

  test "save independent successes while a provider is blocked or a pinned file is invalid" do
    isolated()
    sha = GameData.blob_id(@new)
    rev = snapshot("a", "1.0.1", %{@first => sha, @fallback => nil})
    other = Yap.Gems.Icons.asset(Yap.Gems.latest()["1.0.1"], "SkillGemSpark")
    :ets.insert(__MODULE__, [{"First%20Bow.webp", :limited}, {"Missing.webp", other}])
    assert_raise RuntimeError, ~r/HTTP 429/, fn -> Artwork.sync!(__MODULE__) end
    assert Artwork.asset(rev, @fallback) == other
    refute Artwork.asset(rev, @first)
    :ets.delete(__MODULE__, "First%20Bow.webp")
    assert_raise RuntimeError, ~r/Missing pinned/, fn -> Artwork.sync!(__MODULE__) end
    :ets.insert(__MODULE__, {"First%20Bow.webp", other})
    assert_raise RuntimeError, ~r/does not match/, fn -> Artwork.sync!(__MODULE__) end
    :ets.insert(__MODULE__, {"First%20Bow.webp", @new})
    assert [_] = Artwork.sync!(__MODULE__)
    assert Artwork.asset(rev, @first) == @new
    assert Repo.get!(Snapshot, rev).artwork_ready
  end
end
