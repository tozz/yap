defmodule Yap.Calculations.TravelTargetTest do
  use Yap.DataCase, async: false

  alias Yap.{Explore, Gear, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Objective, Target}
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures

  # Level 11 leaves exactly one travel choice on this path. The Mercenary
  # can meet either the 8 INT on the dagger or the 16 STR on the gloves.
  @pins Map.new(~w(42350 34061 11311 38057 13081 48588 2455 14254), &{&1, true})
  @gloves "base:Metadata/Items/Armours/Gloves/FourGlovesStr2"
  @knife "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger2"

  defp knife, do: Map.put(measured_dagger(physical: {30, 60}), "item", @knife)

  defp workspace(version, items, skills) do
    {:ok, tree} = Trees.fetch(version.revision)
    plan = Plan.new(tree, "Mercenary", false)

    plan =
      if skills == [] do
        plan
      else
        Map.merge(plan, %{"gem_revision" => Gems.latest()[Gems.patch(tree.version)], "skills" => skills})
      end

    %Explore{
      plan: plan,
      revision: Gear.latest()[Yap.GameData.patch(tree.version)],
      level: 11,
      viper_level: 1,
      items: items,
      slots: Map.new(Map.keys(items), &{&1, &1})
    }
  end

  defp best(ws, kind, primary, set) do
    goal = %Objective{kind: kind, primary: primary, pins: @pins, level: 11, campaign: 0}
    assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, goal, set)
    assert is_nil(Target.issue(route))
    route
  end

  test "travel counts blocked equipment and missing skill weapons together" do
    skills = for id <- ~w(SkillGemViperStrike SkillGemWhirlingBlades), do: %{"id" => id, "set" => "1", "supports" => []}

    for version <- Trees.versions(), kind <- [:route, :tree] do
      ws = workspace(version, %{"main1" => knife(), "gloves" => item(@gloves)}, skills)
      route = best(ws, kind, :evasion, "1")
      assert route.tree["allocated"]["42350"] == "int"
      assert Routing.issues(route) == {2, 0}
      assert route.changes["1"].missing_weapons == []
    end
  end

  test "the selected set needs verified Viper daggers, even when a ring could supply the missing INT" do
    skills = [%{"id" => "SkillGemViperStrike", "set" => "all", "supports" => []}]
    dagger = measured_dagger(physical: {30, 60})
    gear = %{"main1" => dagger, "gloves" => item(@gloves), "ring1" => item(ring(), %{"int" => 1})}

    for version <- Trees.versions(),
        kind <- [:route, :tree],
        hands <- [%{"main2" => knife()}, %{"main2" => dagger, "off2" => knife()}] do
      ws = workspace(version, Map.merge(gear, hands), skills)
      second = best(ws, kind, :viper_opening, "2")
      assert second.tree["allocated"]["42350"] == "int"
      assert Target.result(second).after.dual == Map.has_key?(hands, "off2")
      assert Map.keys(second.changes["2"].blocked) == ["gloves"]

      first = best(ws, kind, :viper_opening, "1")
      assert first.tree["allocated"]["42350"] == "str"
      assert first.changes["1"].blocked == %{}
    end
  end

  test "a blocked off-hand dagger does not invalidate a verified main hand" do
    skills = [%{"id" => "SkillGemViperStrike", "set" => "1", "supports" => []}]
    gear = %{"main1" => measured_dagger(physical: {30, 60}), "off1" => knife(), "gloves" => item(@gloves)}

    for version <- Trees.versions() do
      route = best(workspace(version, gear, skills), :tree, :viper_limit, "1")
      assert route.tree["allocated"]["42350"] == "str"
      assert Map.keys(route.changes["1"].blocked) == ["off1"]
      refute Target.result(route).after.dual

      # Activating a dagger without ranges would invalidate the estimate.
      unmeasured = %{"main1" => gear["main1"], "off1" => item(@knife)}
      single = best(workspace(version, unmeasured, skills), :tree, :viper_limit, "1")
      assert single.tree["allocated"]["42350"] == "dex"
      assert Map.keys(single.changes["1"].blocked) == ["off1"]
      refute Target.result(single).after.dual
    end
  end

  test "a calculated goal cannot sacrifice a wearable item to equip a dagger" do
    skills = [%{"id" => "SkillGemViperStrike", "set" => "1", "supports" => []}]
    gear = %{"main1" => knife(), "gloves" => item("base:Metadata/Items/Armours/Gloves/FourGlovesDex2")}
    goal = %Objective{kind: :tree, primary: :viper_opening, pins: @pins, level: 11, campaign: 0}

    for version <- Trees.versions() do
      ws = workspace(version, gear, skills)
      assert {:error, {:target, :viper_opening, :weapon}} = Routing.run(ws, :current, goal)
    end
  end

  test "spare choices preserve as much INT as possible without activating an unmeasured dagger" do
    skills = [%{"id" => "SkillGemViperStrike", "set" => "1", "supports" => []}]

    gear = %{
      "main1" => measured_dagger(physical: {30, 60}),
      "off1" => item("base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger4"),
      "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsDex2")
    }

    # Two DEX choices equip the boots. Taking both spare choices as INT
    # would activate the second dagger, which requires 16 INT.
    pins = @pins |> Map.delete("42350") |> Map.put("7741", true)
    goal = %Objective{kind: :route, primary: :viper_limit, pins: pins, level: 16, campaign: 0, travel: "int"}

    for version <- Trees.versions() do
      ws = workspace(version, gear, skills)
      assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, goal)
      assert Map.keys(route.changes["1"].blocked) == ["off1"]
      assert Enum.count(route.tree["allocated"], fn {_, attr} -> attr == "int" end) == 1
      refute Target.result(route).after.dual
    end
  end

  test "travel keeps a confirmed Evasion rating ahead of an extra item with a provisional rating" do
    gear = %{
      "helmet" => item("base:Metadata/Items/Armours/Helmets/FourHelmetDex2", %{"evasion" => 50}),
      "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 1}),
      "ring1" => item(ring(), %{"dex" => 5}),
      "gloves" => item(@gloves)
    }

    for version <- Trees.versions(), kind <- [:route, :tree] do
      route = best(workspace(version, gear, []), kind, :evasion, "1")
      assert route.tree["allocated"]["42350"] == "dex"
      assert Target.score(route) == 91
      assert Map.keys(route.changes["1"].blocked) == ["gloves"]
    end
  end
end
