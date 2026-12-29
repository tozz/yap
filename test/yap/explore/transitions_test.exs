defmodule Yap.Explore.TransitionsTest do
  use Yap.DataCase, async: false
  alias Yap.{Builds, Explore, Trees}
  alias Yap.Explore.Transitions
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup do
    %{scope: user_scope_fixture()}
  end

  defp stash(scope, ws, slot, raw) do
    {:ok, next} = Explore.change(scope, ws, {:spare, nil, raw, slot, :current, "1"})
    next
  end

  defp assassin_with_daggers(scope) do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    mixed = Map.put(measured_dagger(physical: {20, 40}, fire: {30, 60}), "label", "Ember")
    stash(scope, ws, "main1", mixed)
  end

  test "an Assassin holds the weak dagger until the matching gloves arrive", %{scope: scope} do
    ws = assassin_with_daggers(scope)
    assert {:ok, waiting} = Explore.transition(scope, ws, :current, :current, "1")
    assert waiting.status == :wait
    assert waiting.focus == :viper
    assert [%{name: "Plaguefinger"}] = waiting.missing
    assert_in_delta waiting.before.value, 1249.52, 0.01
    assert_in_delta waiting.after.value, 1745.36, 0.01
    assert waiting.change.passives.totals.refunded == 0
    assert_in_delta waiting.percent, 39.68, 0.01
    singles = Map.new(waiting.singles, &{hd(&1.swaps).slot, &1})
    assert singles["gloves"].value == waiting.before.value
    assert_in_delta singles["main1"].value, 925.57, 0.01
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])

    updated = stash(scope, ws, "gloves", item("unique:97"))
    assert {:error, :stale} = Explore.transition(scope, ws, :current, :current, "1")
    assert {:ok, ready} = Explore.transition(scope, updated, :current, :current, "1")
    assert ready.status == :ready
    assert ready.missing == []
    assert ready.after.value == waiting.after.value
    assert length(ready.after.swaps) == 2
    assert Enum.all?(ready.after.swaps, & &1.owned)
    assert {:ok, ^updated} = Explore.open(scope, ws.plan["id"])
  end

  test "Spirit Walker cannot count the Effigy's own INT and needs a real reservation check", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    ws = stash(scope, ws, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}))
    assert {:ok, lacking} = Explore.transition(scope, ws, :current, :current, "1")
    assert lacking.status == :wait
    assert Enum.any?(lacking.after.blockers, &String.contains?(&1, "12 INT"))
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"life" => 0, "int" => 5, "str" => 0})
    ws = stash(scope, ws, "boots", boots)
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.focus == :companions
    assert check.status == :review
    assert check.after.blockers == []
    assert length(check.after.swaps) == 2
    assert check.after.sets["1"].limits == :distinct
    assert check.after.sets["2"].limits == :two
    assert check.after.sets["1"].cost.unknown == ["Tame Beast"]
    assert check.after.sets["1"].spirit == 153
    assert check.after.sets["1"].cost.base == 60
    assert Transitions.verify(check, %{"1" => {153, 170}}).status == :wait
    assert Transitions.verify(check, %{"1" => {153, 120}, "2" => {100, 60}}).status == :ready
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
  end

  test "transitions require the right account and two real snapshots", %{scope: scope} do
    ws = workspace(scope)
    assert {:error, :unavailable} = Explore.transition(user_scope_fixture(), ws, :current, :current, "1")

    for {from, to, set} <- [{-1, :current, "1"}, {:current, 0, "1"}, {:current, :current, "3"}] do
      assert {:error, :invalid} = Explore.transition(scope, ws, from, to, set)
    end

    assert Builds.load(scope, ws.plan["id"]) == ws.plan
  end

  defp skill(key), do: %{"id" => "SkillGem" <> key, "supports" => [], "set" => "1"}

  defp monk(tree) do
    Map.merge(Yap.Builds.Plan.new(tree, "Monk", false), %{
      "ascendancy" => "Monk3",
      "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true})
    })
  end

  test "a Herald grant alone needs a working source, Impale and extraction must agree", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    ws = workspace(scope, monk(tree))
    assert {:ok, missing} = Explore.transition(scope, ws, :current, :current, "1")
    assert missing.focus == :decay
    assert missing.status == :wait
    assert missing.after.blockers != []

    for links <- [[], ["SupportGemImpale"]] do
      blade = %{skill("BladeVortex") | "supports" => links}
      previous = %{"allocated" => %{}, "title" => "Opening", "ascendancy" => nil, "skills" => [skill("WhirlingBlades")]}

      build =
        Map.merge(monk(tree), %{
          "gem_revision" => shadow()["gem_revision"],
          "skills" => [skill("WhirlingBlades"), blade],
          "milestones" => [previous]
        })

      ws = stash(scope, workspace(scope, build), "main1", item(dagger()))
      assert {:ok, route} = Explore.transition(scope, ws, 0, :current, "1")
      assert route.orbit
      assert route.change.passives.ascendancy
      assert route.change.passives.totals.added == 4
      assert route.after.budget.ascendancy == 4

      if links == [] do
        assert route.status == :ready
        assert "Build and consume Decay" in route.sets["1"].gained
        assert [%{owned: true}] = route.after.swaps
      else
        assert route.status == :wait
        refute route.after.active
        assert Enum.any?(route.after.blockers, &String.contains?(&1, "Impale"))
      end
    end
  end

  test "Flame of Hope is a preview until the real bow enables a compatible attack", %{scope: scope} do
    alias Yap.Explore.CharacterPlan
    alias Yap.Explore.CharacterPlan.Draft
    {:ok, draft} = Draft.open(scope, "Ranger", shadow()["revision"])
    {:ok, draft} = Draft.change(scope, draft, {:rule, {:require, "unique:470"}})
    draft = %{draft | ascendancy: "Ranger1", skills: ["SkillGemIceShot"]}
    {:ok, %{choices: [choice | _]}} = CharacterPlan.generate(scope, draft)
    {:ok, id} = CharacterPlan.save(scope, draft, choice, "Copies")
    {:ok, ws} = Explore.open(scope, id)
    assert {:ok, later} = Explore.transition(scope, ws, :current, :current, "1")
    assert later.focus == :vortex
    assert later.status == :wait
    assert [%{owned: false, name: "The Flame of Hope"}] = later.missing
    assert later.after.active
    assert later.after.sets["1"].capabilities["vortex"]
    assert Enum.any?(later.after.sets["1"].notes, &String.contains?(&1, "Only fire"))

    ws = stash(scope, ws, "main1", item("unique:470"))
    assert {:ok, now} = Explore.transition(scope, ws, :current, :current, "1")
    assert now.status == :ready
    assert now.after.active
    assert now.missing == []
    assert now.after.value == nil
    assert now.percent == nil
  end

  test "an excluded provider cannot be recommended, even if it is in the stash", %{scope: scope} do
    ws = stash(scope, assassin_with_daggers(scope), "gloves", item("unique:97"))
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:97"})
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.status == :keep
    assert check.after.swaps == []
    assert check.missing == []
    assert check.before.value == check.after.value
  end

  test "an earlier milestone can be the destination, pricing actual refunds while preserving the original", %{
    scope: scope
  } do
    early = Map.take(shadow([]), ~w(allocated ascendancy skills)) |> Map.put("title", "Opening")
    ws = workspace(scope, Map.put(poison_assassin(), "milestones", [early]))
    assert {:ok, check} = Explore.transition(scope, ws, :current, 0, "1")
    assert check.change.passives.totals.refunded == map_size(ws.plan["allocated"])
    assert check.change.passives.totals.added == 0
    assert check.before.value == nil
    assert check.percent == nil
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
  end

  test "a move between hands never tests one copy in two slots", %{scope: scope} do
    plan =
      spirit_walker()
      |> put_in(["allocated", "1140"], "int")
      |> Map.merge(%{
        "gear_revision" => Yap.Gear.latest()["1.0.1"],
        "gear" => %{
          "off1" => %{"item" => "unique:443", "importance" => "essential"},
          "main1" => %{"item" => dagger(), "stats" => []}
        }
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})

    {:ok, ws} =
      Explore.change(
        scope,
        ws,
        {:save, nil, item("unique:443", %{"all" => 12, "spirit" => 153}), "main1", :current, "1"}
      )

    ws = stash(scope, ws, "main1", item(dagger()))
    {:ok, result} = Explore.transition(scope, ws, :current, :current, "1")
    assert [%{from: "main1", slot: "off1"}, %{slot: "main1"}] = result.after.swaps
    assert [%{sets: %{"1" => %{hands: [%{slot: "off1"}]}}}, %{}] = result.singles
    assert {:ok, ^ws} = Explore.open(scope, plan["id"])
  end

  test "required owned bases matter even when they have no numerical bonuses", %{scope: scope} do
    id = "base:Metadata/Items/Armours/Boots/FourBootsInt1"
    ws = stash(scope, workspace(scope, poison_assassin()), "boots", item(id))
    {:ok, ws} = Explore.availability(scope, ws, {:require, id})
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert [%{item: ^id, owned: true}] = check.after.swaps
    refute Enum.any?(check.after.blockers, &String.contains?(&1, "required items"))
  end

  test "a missing essential weapon on another set blocks the transition, an optional upgrade does not", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    before = %{"allocated" => %{}, "title" => "Starter", "ascendancy" => nil}

    for importance <- ["essential", "upgrade"] do
      plan =
        Map.merge(Yap.Builds.Plan.new(tree, "Ranger", false), %{
          "gear_revision" => Yap.Gear.latest()["1.0.1"],
          "gear" => %{"main2" => %{"item" => "unique:470", "importance" => importance}},
          "milestones" => [before]
        })

      ws = workspace(scope, plan)
      {:ok, result} = Explore.transition(scope, ws, 0, :current, "1")

      if importance == "essential" do
        assert result.status == :wait
        assert Enum.any?(result.after.blockers, &String.contains?(&1, "The Flame of Hope"))
      else
        refute Enum.any?(result.after.blockers, &String.contains?(&1, "The Flame of Hope"))
      end
    end
  end

  test "an optional pair works between saved snapshots even when the unused set is missing its weapon", %{scope: scope} do
    plan = poison_assassin()
    previous = Map.take(plan, ~w(allocated ascendancy skills)) |> Map.put("title", "Opening")
    linked = put_in(previous, ["skills", Access.at(0), "supports"], ["SupportGemDeadlyPoisonTwo"])
    {key, _} = Enum.find(plan["allocated"], fn {_, v} -> v == "dex" end)

    optional =
      plan
      |> put_in(["allocated", key], "int")
      |> Map.merge(%{
        "milestones" => [previous, linked],
        "gear_revision" => Yap.Gear.latest()["1.0.1"],
        "gear" => %{"gloves" => %{"item" => "unique:97", "importance" => "upgrade"}}
      })

    ws = workspace(scope, optional)
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    assert {:ok, optional} = Explore.transition(scope, ws, 0, :current, "1")
    assert optional.status == :ready
    assert optional.missing == []
    assert optional.change.refunds == 1
    assert optional.change.passives.totals.changed == 1
    assert {:ok, support} = Explore.transition(scope, ws, 0, 1, "1")
    assert support.after.blockers == []

    ws = stash(scope, ws, "main1", measured_dagger(physical: {20, 40}, fire: {30, 60}))
    ws = stash(scope, ws, "gloves", item("unique:97"))
    assert {:ok, pair} = Explore.transition(scope, ws, :current, 0, "1")
    assert_in_delta pair.after.value, 1745.36, 0.01
    assert length(pair.singles) == 2
  end

  test "a bow that is being replaced cannot dictate the next mechanic", %{scope: scope} do
    opening =
      poison_assassin()
      |> Map.take(~w(ascendancy allocated))
      |> Map.merge(%{"skills" => [skill("IceShot")], "title" => "Ice"})

    plan = Map.merge(poison_assassin(), %{"skills" => [skill("ViperStrike")], "milestones" => [opening]})
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:470"), "main1", :current, "1"})
    ws = stash(scope, ws, "main1", measured_dagger(physical: {30, 60}))
    assert {:ok, next} = Explore.transition(scope, ws, 0, :current, "1")
    assert next.focus == :viper
    assert next.after.active
    assert [%{name: "Glass Shank"}] = next.after.swaps
  end

  test "a new extraction conflict cannot hide on the other set", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    base = monk(tree)
    attack = %{skill("WhirlingBlades") | "set" => "all"}
    blade = %{skill("BladeVortex") | "set" => "2", "supports" => ["SupportGemImpale"]}
    previous = base |> Map.take(~w(allocated ascendancy)) |> Map.merge(%{"title" => "Start", "skills" => [attack]})

    ws =
      workspace(
        scope,
        Map.merge(base, %{
          "milestones" => [previous],
          "gem_revision" => shadow()["gem_revision"],
          "skills" => [attack, blade]
        })
      )

    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:equip, ws.slots["main1"], "main2", :current, "2"})
    assert {:ok, check} = Explore.transition(scope, ws, 0, :current, "1")
    assert check.status == :wait
    assert Enum.any?(check.after.blockers, &(&1 =~ "Set II" and &1 =~ "Impale"))
  end

  test "zero poison remains a measurable starting point without recommending a zero-damage switch", %{scope: scope} do
    plan = Map.put(shadow([]), "skills", [skill("ViperStrike")])
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    ws = stash(scope, ws, "main1", measured_dagger(fire: {20, 40}))
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:97"})
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.status == :wait
    assert check.after.value == 0
    refute check.after.active
  end

  test "a wearable spare can replace an unusable copy of the same unique", %{scope: scope} do
    plan =
      Map.merge(poison_assassin(), %{
        "gear_revision" => Yap.Gear.latest()["1.0.1"],
        "gear" => %{"gloves" => %{"item" => "unique:97", "importance" => "essential"}}
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})

    {:ok, ws} =
      Explore.change(scope, ws, {:save, nil, Map.put(item("unique:97"), "required_level", 95), "gloves", :current, "1"})

    ws = stash(scope, ws, "gloves", item("unique:97"))
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert [%{name: "Plaguefinger", owned: true}] = check.after.swaps
    assert check.after.blockers == []
  end

  test "an immediate upgrade beats waiting for an even better hypothetical pair", %{scope: scope} do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    ws = stash(scope, ws, "main1", measured_dagger(physical: {40, 80}, fire: {30, 60}))
    {:ok, ws} = Explore.availability(scope, ws, {:mode, :ssf})
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.status == :ready
    assert [%{name: "Glass Shank", owned: true}] = check.after.swaps
    assert_in_delta check.after.value, 1758.58, 0.01
    assert_in_delta check.later.value, 2578.38, 0.01
    assert check.missing == []
  end

  test "an unusable large INT roll cannot crowd out wearable boots", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    ws = stash(scope, ws, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}))
    ws = stash(scope, ws, "boots", item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"int" => 5}))
    ws = stash(scope, ws, "boots", item("unique:112", %{"int" => 20}))
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.status == :review
    assert [%{name: "Sylvan's Effigy"}, %{name: "Straw Sandals"}] = check.after.swaps
  end

  test "a two-type guide can use Yriel's Fostering without waiting for excluded items", %{scope: scope} do
    old = spirit_walker() |> Map.take(~w(ascendancy allocated skills)) |> Map.put("title", "Two")
    plan = spirit_walker() |> Map.put("milestones", [old]) |> update_in(["allocated"], &Map.delete(&1, "41861"))
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:443"})
    assert {:ok, existing} = Explore.transition(scope, ws, 0, 0, "1")
    assert existing.status == :keep
    ws = stash(scope, ws, "body", item("unique:283"))
    assert {:ok, next} = Explore.transition(scope, ws, 0, :current, "1")
    assert next.status == :review
    assert [%{name: "Yriel's Fostering", owned: true}] = next.after.swaps
  end

  test "a shared Monk chain can work on one set when the other already had no hands", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    skills = for name <- ~w(WhirlingBlades BladeVortex), do: %{skill(name) | "set" => "all"}
    ws = workspace(scope, Map.merge(monk(tree), %{"gem_revision" => shadow()["gem_revision"], "skills" => skills}))
    ws = stash(scope, ws, "main1", item(dagger()))
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.status == :ready
    assert check.after.sets["2"].issues != []
  end

  test "weapon requirements can select a weapon without a hand-authored gear target", %{scope: scope} do
    ws = workspace(scope, Map.put(shadow([]), "skills", [skill("IceShot")]))
    ws = stash(scope, ws, "main1", item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"))
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.status == :ready
    assert [%{slot: "main1"}] = check.after.swaps
  end

  test "off-set attacks still need eligible poison and an essential bow needs a consumer", %{scope: scope} do
    early = %{"title" => "Start", "ascendancy" => nil, "allocated" => %{}}

    plan =
      Map.merge(shadow([]), %{
        "skills" => [%{skill("ViperStrike") | "set" => "2"}, skill("IceShot")],
        "milestones" => [early]
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(fire: {20, 40}), "main2", :current, "2"})

    {:ok, ws} =
      Explore.change(
        scope,
        ws,
        {:save, nil, item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"), "main1", :current, "1"}
      )

    assert {:ok, check} = Explore.transition(scope, ws, 0, :current, "1")
    assert check.status == :wait
    assert Enum.any?(check.after.blockers, &(&1 =~ "Set II" and &1 =~ "poison"))

    plan =
      Map.merge(poison_assassin(), %{
        "skills" => [skill("ViperStrike")],
        "gear_revision" => Yap.Gear.latest()["1.0.1"],
        "gear" => %{"main2" => %{"item" => "unique:470", "importance" => "essential"}},
        "milestones" => [early]
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:470"), "main2", :current, "2"})
    assert {:ok, check} = Explore.transition(scope, ws, 0, :current, "1")
    assert check.status == :wait
    assert Enum.any?(check.after.blockers, &(&1 =~ "Set II" and &1 =~ "projectile"))
  end

  test "set III can open for the comparison, and free nodes do not charge a refund", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    before = %{"allocated" => %{}, "title" => "Starter", "ascendancy" => nil}

    plan =
      Yap.Builds.Plan.new(tree, "Duelist", false)
      |> Map.merge(Map.drop(duelist_milestone(), ~w(title skills)))
      |> Map.put("milestones", [before])

    ws = workspace(scope, plan)
    assert {:ok, step} = Explore.transition(scope, ws, 0, :current, "3")
    assert step.sets["3"] == :new
    assert {:ok, closing} = Explore.transition(scope, ws, :current, 0, "1")
    assert closing.sets["3"] == :closed
    assert closing.change.passives.totals.refunded == 5
    assert closing.change.refunds == 3
  end

  test "a bow in the stash cannot make a dagger attack a bow build", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])

    plan =
      Map.merge(Yap.Builds.Plan.new(tree, "Ranger", false), %{
        "gem_revision" => shadow()["gem_revision"],
        "ascendancy" => "Ranger1",
        "skills" => [skill("WhirlingBlades")]
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    ws = stash(scope, ws, "main1", item("unique:470"))
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.focus == :plan
    assert check.status == :keep
  end

  test "a dagger and attribute item can unlock each other without a unique", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])

    ws =
      workspace(
        scope,
        Map.merge(monk(tree), %{
          "gem_revision" => shadow()["gem_revision"],
          "skills" => [skill("WhirlingBlades"), skill("BladeVortex")]
        })
      )

    ws = stash(scope, ws, "main1", item(String.replace(dagger(), "FourDagger1", "FourDagger3")))
    ws = stash(scope, ws, "boots", item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 25, "int" => 25}))
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.status == :ready
    assert length(check.singles) == 2
    assert Enum.all?(check.singles, &(&1.blockers != []))
    assert check.after.active
  end

  test "owned permission wins over an unnecessary hypothetical second source", %{scope: scope} do
    plan = spirit_walker() |> put_in(["allocated", "1140"], "int") |> update_in(["allocated"], &Map.delete(&1, "41861"))
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    ws = stash(scope, ws, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}))
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert [%{name: "Sylvan's Effigy", owned: true}] = check.after.swaps
    assert check.status == :review
    assert check.after.sets["1"].limits == :distinct
  end

  test "a known dagger cannot establish a gain over an unmeasured equipped dagger", %{scope: scope} do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    ws = stash(scope, ws, "main1", measured_dagger(physical: {30, 60}))
    assert {:ok, advice} = Explore.transition(scope, ws, :current, :current, "1")
    assert advice.percent == nil
    assert advice.status == :review
    assert Enum.any?(advice.reviews, &String.contains?(&1, "starting dagger"))
  end

  test "an unusually high Viper Strike rank needs confirmation at the current character level", %{scope: scope} do
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:level, 10})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 20})
    ws = stash(scope, ws, "main1", measured_dagger(physical: {30, 60}))
    assert {:ok, advice} = Explore.transition(scope, ws, :current, :current, "1")
    assert advice.status == :review
    assert Enum.any?(advice.reviews, &String.contains?(&1, "Viper Strike rank 20"))
  end

  test "a lost poison multiplier is reported on the other equipped set too", %{scope: scope} do
    plan = shadow([])
    start = plan |> Map.take(~w(ascendancy allocated skills)) |> Map.put("title", "With supports")
    next = plan |> put_in(["skills", Access.at(0), "supports"], []) |> Map.put("milestones", [start])
    ws = workspace(scope, next)
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    dagger = measured_dagger(physical: {30, 60})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, dagger, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, dagger, "main2", :current, "2"})
    assert {:ok, advice} = Explore.transition(scope, ws, 0, :current, "1")
    assert advice.status == :review
    assert Enum.any?(advice.reviews, &String.contains?(&1, "Set II loses opening poison"))
  end
end
