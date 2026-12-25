defmodule Yap.GearImporterTest do
  use ExUnit.Case, async: true

  alias Yap.Gear.{Equipment, Modifiers, Uniques}

  @item %{
    "name" => "Icebow",
    "id" => "Internal name",
    "item_class" => "Bow",
    "inventory_width" => 2,
    "inventory_height" => 4,
    "visual_identity" => %{"id" => "Visual", "dds_file" => "Art/2DItems/Bows/Bow.dds"}
  }
  @base %{@item | "name" => "Crude Bow"}
  @mod %{
    "generation_type" => "prefix",
    "type" => "Damage",
    "groups" => ["Damage"],
    "stats" => [%{"id" => "damage_+%", "min" => 10, "max" => 20}],
    "required_level" => 2,
    "text" => "Damage"
  }

  defp build(text, bases \\ %{"base" => @base}, uniques \\ %{"1" => @item}) do
    Uniques.build!(uniques, bases, ["-- header\nreturn {\n-- Bows\n[[\nIcebow\n#{text}\n]],\n}"])
  end

  test "read only the current base and effects, including a non-final Current label" do
    rows =
      build("""
      {version:1,3}Old Bow
      {version:2}Crude Bow
      Version: Pre 0.9
      Version: Current
      Version: Pre 0.8
      Selected Version: 2
      League: Patch Name
      Requires Level 20
      Implicits: 1
      {version:1}{tags:damage}Old
      {version:2,3}{tags:damage,attack}Current
      Always
      """)

    assert %{"status" => "matched", "game_id" => "Internal name", "base" => "base", "effects" => ["Current", "Always"]} =
             rows["1"]
  end

  test "a name never resolves a conflicting family, size, base or current variant" do
    for bases <- [
          %{"one" => %{@base | "item_class" => "Crossbow"}},
          %{"one" => %{@base | "inventory_height" => 3}},
          %{"one" => @base, "two" => @base}
        ] do
      assert %{"1" => %{"status" => "ambiguous"}} = build("Crude Bow\nBonus", bases)
    end

    assert %{"1" => %{"base" => "two"}} =
             build("Crude Bow\nBase Type Id: two\nBonus", %{"one" => @base, "two" => @base})

    assert %{"1" => %{"status" => "ambiguous"}} =
             build("Crude Bow\nVariant: Ice\nVariant: Fire\n{variant:1}Cold\n{variant:2}Fire")

    input = %{"1" => @item, "2" => @item}
    items = build("Crude Bow\nBonus", %{"base" => @base}, input)
    assert map_size(items) == 2

    for id <- ~w(1 2) do
      assert items[id]["status"] == "ambiguous"
      refute Map.has_key?(items[id], "base")
      refute Map.has_key?(items[id], "effects")
    end

    assert %{"1" => %{"status" => "unmatched"}} = Uniques.build!(%{"1" => @item}, %{}, [])
  end

  test "preserve explicit level and implicit metadata only for the selected version" do
    item =
      build(
        "Crude Bow\nVersion: Pre 1.0\nVersion: Current\n{version:1}Requires Level 1\n{version:2}Requires Level 55\nLevelReq: 55\nImplicits: 1\nImplicit\nExplicit"
      )

    assert item["1"]["required_level"] == 55
    assert item["1"]["implicit_count"] == 1
    assert item["1"]["effects"] == ["Implicit", "Explicit"]
  end

  test "reject a match with conflicting or invalid item metadata" do
    for extra <- ["LevelReq: 5\nRequires Level 6", "Implicits: 5", "Implicits: -1", "Requires Level x"] do
      assert %{"1" => %{"status" => "ambiguous"}} = build("Crude Bow\n#{extra}\nAlways")
    end
  end

  test "never silently drop an effect with an unknown selector" do
    for extra <- [
          "{version:1}Dangling",
          "Variant: Current\n{variant:2}Dangling",
          "Version: Pre 1.0\nVersion: Current\n{version:3}Dangling"
        ] do
      assert %{"1" => %{"status" => "ambiguous"}} = build("Crude Bow\nAlways\n#{extra}")
    end
  end

  test "reject truncated and nonliteral Lua without executing it" do
    for contents <- ["return { [[\nA\nB\n]],", "return { buildItem() }", "return { --[[\nA\nB\n]] }"] do
      assert_raise ArgumentError, fn -> Uniques.build!(%{}, %{}, [contents]) end
    end
  end

  test "invalid item paths and requirements are rejected before publication" do
    item =
      Map.merge(@base, %{
        "release_state" => "released",
        "domain" => "item",
        "implicits" => [],
        "tags" => ["bow"],
        "properties" => %{},
        "drop_level" => 1
      })

    classes = %{"Bow" => %{"name" => "Bows"}}
    build = fn row -> Equipment.bases!(%{"Metadata/Items/Bow1" => row}, classes) end

    assert {bases, types} = build.(item)
    assert types["Bow"]["slot"] == "weapon"
    assert bases["Metadata/Items/Bow1"]["name"] == "Crude Bow"
    assert {%{}, %{}} == build.(%{item | "release_state" => "unreleased"})
    assert {%{}, %{}} == build.(%{item | "name" => "[DNT] Future"})
    assert_raise ArgumentError, fn -> build.(put_in(item, ["visual_identity", "dds_file"], "../x.dds")) end
    assert_raise ArgumentError, fn -> build.(Map.put(item, "requirements", %{"level" => -1})) end
  end

  test "require an unambiguous pool, valid references and ordered numeric ranges" do
    bases = %{"a" => %{"item_class" => "Bow", "implicits" => [], "tags" => ["bow"]}}
    classes = %{"Bow" => %{"name" => "Bows"}}
    pool = %{"bases" => ["a"], "mods" => %{"prefix" => %{"Damage" => %{"X" => 2}}}, "conditional_mods" => nil}
    join = fn pools, mod -> Modifiers.join!(bases, classes, %{"Bows" => pools}, %{"X" => mod}) end
    assert {_, _, %{"X" => @mod}} = join.(%{"bow" => pool}, @mod)
    assert_raise ArgumentError, ~r/Conflicting/, fn -> join.(%{"wand" => pool}, @mod) end
    assert_raise ArgumentError, ~r/Missing mod pool/, fn -> join.(%{}, @mod) end
    assert_raise ArgumentError, ~r/Conflicting/, fn -> join.(%{"bow" => pool, "b" => pool}, @mod) end
    assert_raise ArgumentError, ~r/reference/, fn -> join.(%{"bow" => pool}, %{@mod | "required_level" => 3}) end

    assert_raise ArgumentError, ~r/conditional/, fn ->
      join.(%{"bow" => %{pool | "conditional_mods" => ["Y"]}}, @mod)
    end

    broken = put_in(@mod, ["stats", Access.at(0), "min"], 999)
    assert_raise ArgumentError, ~r/Invalid modifier/, fn -> join.(%{"bow" => pool}, broken) end
  end
end
