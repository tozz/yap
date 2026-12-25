defmodule Yap.GearTest do
  use Yap.DataCase, async: true

  alias Yap.{GameData, Gear, Trees}
  alias Yap.Gear.{Artwork, Snapshot}

  @bow "Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
  @boots "Metadata/Items/Armours/Boots/FourBootsStr1"

  test "each supported patch has an immutable catalogue and an exact passive source" do
    latest = Gear.latest()

    for meta <- Trees.versions() do
      patch = GameData.patch(meta.version)
      revision = Map.fetch!(latest, patch)
      assert {:ok, %{"revision" => ^revision, "patch" => ^patch} = gear} = Gear.fetch(revision)
      assert byte_size(revision) == 64
      assert GameData.valid_sha?(gear["repoe_revision"])
      assert GameData.valid_sha?(gear["pob_revision"])
      assert map_size(gear["bases"]) == %{"1.0.0" => 1884, "1.0.1" => 1913}[patch]
      assert map_size(gear["uniques"]) == %{"1.0.0" => 517, "1.0.1" => 518}[patch]
      assert map_size(gear["mods"]) == %{"1.0.0" => 2389, "1.0.1" => 2395}[patch]
      assert map_size(gear["classes"]) == 35

      row = Repo.get!(Snapshot, revision)
      assert row.catalogue == File.read!(Application.app_dir(:yap, "priv/gear/#{revision}.json.gz"))
      {:ok, tree} = Trees.fetch(meta.revision)

      for {hash, node} <- tree.nodes do
        assert gear["passives"][hash]["id"] == node["id"]
      end

      for branch <- tree.classes["Witch"]["ascendancies"],
          branch["id"] == "Witch3b",
          {from, node} <- branch["overrides"] do
        assert %{"from_hash" => ^from, "id" => id, "stats" => stats} = gear["passives"][to_string(node["skill"])]
        assert id == node["id"]
        assert map_size(stats) > 0
      end

      for {_, item} <- gear["bases"] do
        assert gear["classes"][item["item_class"]]["slot"]
        assert gear["pools"][item["pool"]]
        for id <- item["implicits"], do: assert(gear["mods"][id])
        refute String.starts_with?(item["name"], ["[DNT", "Random "])
      end

      for {_, pool} <- gear["pools"], {type, ids} <- pool, id <- ids do
        assert mod = gear["mods"][id]
        if type != "conditional", do: assert(mod["generation_type"] == type)
      end
    end

    assert :error = Gear.fetch(nil)
    assert :error = Gear.fetch(String.duplicate("0", 64))
    assert :error = Gear.fetch(String.duplicate(<<0>>, 64))
    assert :error = Gear.fetch(hd(Trees.versions()).revision)
  end

  test "verified unique families use exact bases despite family-wide inventory dimensions" do
    {:ok, gear} = Gear.fetch(Gear.latest()["1.0.1"])
    assert %{"base" => "Metadata/Items/Armours/Shields/FourShieldDex11"} = gear["uniques"]["324"]
    assert %{"base" => staff} = gear["uniques"]["326"]
    assert gear["bases"][staff]["item_class"] == "Staff"
    assert gear["uniques"]["507"]["required_level"] == 55
    assert gear["uniques"]["271"]["required_level"] == 36
    assert gear["uniques"]["169"]["implicit_count"] == 1
  end

  test "slot search keeps the game identity, fields and artwork of distinct variants" do
    for revision <- Map.values(Gear.latest()) do
      {:ok, gear} = Gear.fetch(revision)
      assert [{:unique, "214"} = ref] = Gear.search(gear, "weapon", " WIDOWHAIL ")
      assert {:ok, %{"base" => @bow, "effects" => [description]} = unique} = Gear.item(gear, ref)
      assert description =~ "(150-250)%"
      assert description =~ "Equipped Quiver"
      assert {:ok, %{"name" => "Crude Bow"} = bow} = Gear.item(gear, {:base, @bow})
      assert bow["requirements"]["level"] == 1
      assert bow["properties"]["attack_time"] == 833
      assert "two_hand_weapon" in bow["tags"]
      assert Artwork.asset(revision, unique["art"]) != Artwork.asset(revision, bow["art"])
      assert [] = Gear.search(gear, "offhand", "Widowhail")
      assert :error = Gear.item(gear, {:unique, "Widowhail"})
      assert :error = Gear.item(gear, {:base, "214"})

      for id <- ~w(364 365 366) do
        assert {:unique, id} in Gear.search(gear, "weapon", "Guiding Palm")
        assert {:ok, %{"name" => "Guiding Palm", "status" => "ambiguous"} = palm} = Gear.item(gear, {:unique, id})
        refute Map.has_key?(palm, "base")
        refute Map.has_key?(palm, "effects")
      end
    end
  end

  test "ordinary affixes are base-specific and exclude conditional and special rolls" do
    {:ok, gear} = Gear.fetch(Gear.latest()["1.0.1"])
    assert {:ok, boots} = Gear.ordinary_modifiers(gear, @boots)
    assert {:ok, bow} = Gear.ordinary_modifiers(gear, @bow)
    assert :error = Gear.ordinary_modifiers(gear, "unknown")
    assert Map.has_key?(Map.new(boots), "IncreasedLife1")
    refute Map.has_key?(Map.new(bow), "IncreasedLife1")
    physical = Map.new(bow)["LocalAddedPhysicalDamage1"]
    assert physical["generation_type"] == "prefix"
    assert physical["required_level"] == 1
    assert [%{"id" => "local_minimum_added_physical_damage", "min" => 1, "max" => 2}, _] = physical["stats"]
    assert physical["spawn_weights"] != []
    assert physical["groups"] != []

    {id, wand} = Enum.find(gear["bases"], fn {_, b} -> gear["pools"][b["pool"]]["conditional"] != [] end)
    pool = gear["pools"][wand["pool"]]
    {:ok, modifiers} = Gear.ordinary_modifiers(gear, id)
    assert modifiers != []
    assert Enum.any?(pool["conditional"], &(&1 in (pool["prefix"] ++ pool["suffix"])))

    for {id, mod} <- modifiers do
      refute id in pool["conditional"]
      assert mod["generation_type"] in ~w(prefix suffix)
      assert mod["stats"] != []
      refute mod["is_essence_only"]
    end
  end
end
