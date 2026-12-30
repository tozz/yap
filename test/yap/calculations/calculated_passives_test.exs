defmodule Yap.Calculations.CalculatedPassivesTest do
  use Yap.DataCase, async: false

  alias Yap.{Calculations, Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Character, Objective, Passives, Priorities, Routes, Rules, Target}
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures

  defp data(version) do
    {:ok, tree} = Trees.fetch(version.revision)
    {:ok, gear} = Gear.fetch(Gear.latest()[Yap.GameData.patch(tree.version)])
    {tree, gear}
  end

  defp blank(tree, gear, class, level) do
    %Explore{plan: Plan.new(tree, class, false), revision: gear["revision"], level: level, items: %{}, slots: %{}}
  end

  defp best(ws, goal) do
    assert {:ok, %{routes: [route | _], skipped: []}} = Routing.run(ws, :current, goal)
    route
  end

  test "grouping unrelated passive effects never changes Viper prices" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      plan = assassin(tree.revision)
      main = measured_dagger(physical: {20, 40}, fire: {30, 60}, cold: {2, 8}, lightning: {1, 21}, chaos: {10, 30})
      dual = %{"main1" => main, "off1" => main, "gloves" => item("unique:97")}

      for items <- [%{"main1" => main}, dual], primary <- [:viper_opening, :viper_limit] do
        goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: primary, level: 90, campaign: 24}
        assert {:ok, request} = Routes.prepare(tree, "Shadow", plan, goal)

        assert {:ok, input} =
                 Calculations.prepare(plan, gear["revision"], equipment: %{level: 90, items: items}, viper_level: 15)

        assert {:ok, basis} = Target.prepare(input, tree, request)
        target = Priorities.prepare(tree, gear, request, "1", basis).target
        groups = Enum.group_by(target.effects, &elem(&1, 1), &elem(&1, 0))
        assert map_size(target.groups) < map_size(groups)

        for nodes <- [%{}, poison_assassin()["allocated"]] do
          assert Target.prices(target, nodes) == Target.prices(%{target | groups: groups}, nodes)
        end
      end
    end
  end

  test "life per Dexterity and evasion per Intelligence use whole units and track missing rolls" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      base = %{"str" => 7, "int" => 19, "dex" => 15}
      input = %{gear: gear, class: "Witch", attributes: base, equipment: %{level: 60}}
      {entries, _} = Passives.resolve(tree, gear, tree.classes["Witch"], nil, %{"54031" => true, "53185" => true})
      boar = Rules.contributions(entries["54031"], input)
      owl = Rules.contributions(entries["53185"], input)
      stats = Rules.add(boar, owl) |> Map.put(:evasion, 93)
      baseline = Character.ratings(60, base, Map.drop(stats, [:life_per_four_dex, :evasion_per_ten_int]))
      assessment = %{totals: stats, active: %{}, verified_totals: stats, provisional: []}
      result = Character.estimates(input, assessment, %{"ring1" => %{unknown: [:dex, :int]}})
      assert result.life == baseline.life + 3
      assert result.evasion == 106
      assert %{life: :partial, evasion: :partial, armour: :known, shield: :known} = result.status
      next = Character.ratings(60, base, Map.put(stats, :all, 1))
      assert next.life == result.life + 3
      assert next.evasion == 109
    end
  end

  test "cross-slot bonuses use only the source item's local value on both patches" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      input = %{gear: gear, class: "Witch"}
      base = tree.classes["Witch"]["base"]
      without = Character.ratings(60, base, %{})

      for {key, slot, source, destination, amount} <- [
            {"51446", "gloves", :armour, :evasion, 29},
            {"55193", "helmet", :shield, :evasion, 29},
            {"31724", "boots", :shield, :armour, 58},
            {"18959", "helmet", :armour, :shield, 3},
            {"34324", "body", :evasion, :shield, 2},
            {"31223", "body", :shield, :life, 29}
          ] do
        {entries, _} = Passives.resolve(tree, gear, tree.classes["Witch"], "Witch2", %{key => true})
        stats = Rules.contributions(entries[key], input)
        local = %{slot: slot, values: %{source => 29}}
        items = %{slot => local, "ring1" => %{slot: "ring1", values: %{source => 100}}}
        assert Character.ratings(60, base, stats, items)[destination] == without[destination] + amount
        assert Character.ratings(60, base, stats, Map.delete(items, slot))[destination] == without[destination]
      end
    end
  end

  test "starting Armour can supply its own base without equipment" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)

      for {class, keys, amount} <- [
            {"Warrior", ~w(38646 1913), 20},
            {"Mercenary", ~w(59779 11311), 10},
            {"Duelist", ~w(59779 11311), 10}
          ],
          points <- 1..2 do
        ws = blank(tree, gear, class, points + 1)
        route = best(ws, %Objective{kind: :tree, primary: :armour, level: ws.level, campaign: 0})
        assert route.tree["allocated"] == Map.new(Enum.take(keys, points), &{&1, true})
        assert Target.score(route) == points * amount
        assert length(route.insights.sources) == points
        assert Enum.all?(route.insights.sources, &(&1.gain == amount))
      end
    end
  end

  test "reviewed class lines include the matching damage type and preserve adjacent effects" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)

      for {class, key, values} <- [
            {"Druid", "64299", %{generic_damage: 10, area_damage: 10}},
            {"Warrior", "53443", %{attack_area_damage: 10}},
            {"Warrior", "20645", %{attack_area_damage: 10}},
            {"Monk", "32683", %{extra_cold: 5}},
            {"Monk", "36479", %{extra_lightning: 5}},
            {"Witch", "51335", %{extra_physical: 5, physical_damage: 20}},
            {"Mercenary", "59779", %{armour: 10, evasion: 8}}
          ] do
        {entries, _} = Passives.resolve(tree, gear, tree.classes[class], nil, %{key => true})
        input = %{gear: gear, class: class}
        entry = entries[key]
        assert Rules.contributions(entry, input) == values
        assert Rules.contributions(%{entry | hash: 0}, input) == %{}
        changed = %{entry | text: Enum.map(entry.text, &(&1 <> " while moving"))}
        assert Rules.contributions(changed, input) == %{}
      end
    end
  end

  test "measured goals compare free entrances and chosen variants before dropping empty starts" do
    for v <- Trees.versions() do
      {tree, gear} = data(v)

      for {class, asc, level, points, purchase} <- [
            {"Witch", "Witch2", 1, 2, {"3165", true}},
            {"Witch", "Witch2", 1, 8, {"3165", true}},
            {"Duelist", "Duelist1", 2, 4, {"34566", "49874"}}
          ] do
        ws = blank(tree, gear, class, level)

        goal = %Objective{
          kind: :tree,
          primary: :life,
          level: level,
          campaign: 0,
          ascendancy: asc,
          ascendancy_points: points
        }

        route = best(ws, goal)
        assert route.budget.ascendancy == points
        assert purchase in route.tree["allocated"]
        assert Enum.any?(route.insights.sources, &(&1.key == elem(purchase, 0) and &1.gain > 0))
      end
    end
  end

  test "calculated Evasion can use an extra ordinary point before the tree is scored" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      ws = blank(tree, gear, "Ranger", 2)

      goal = %Objective{
        kind: :tree,
        primary: :evasion,
        level: 2,
        campaign: 0,
        ascendancy: "Ranger3",
        ascendancy_points: 8
      }

      route = best(ws, goal)
      assert route.budget.ascendancy == 8
      assert route.budget.passive == 2
      assert Enum.all?(~w(12183 13828 49691), &route.tree["allocated"][&1])
      assert Target.score(route) > Target.score(best(ws, %{goal | excluded: MapSet.new(["12183"])}))
    end
  end

  test "a small Ascendancy attribute bonus can improve calculated life without a weight" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)

      for {class, branch, key} <- [
            {"Monk", "Monk1", "20437"},
            {"Warrior", "Warrior1", "19424"},
            {"Warrior", "Warrior3", "20895"},
            {"Mercenary", "Mercenary3", "1442"}
          ] do
        ws = blank(tree, gear, class, 25)
        goal = %Objective{kind: :tree, primary: :life, level: 25, campaign: 0, ascendancy: branch, ascendancy_points: 2}

        route =
          if branch == "Warrior1" do
            lineage = best(ws, goal)
            strength = best(ws, %{goal | excluded: MapSet.new(["12000"])})
            assert lineage.tree["allocated"]["12000"]
            assert Target.score(lineage) > Target.score(strength)
            strength
          else
            best(ws, goal)
          end

        assert route.tree["allocated"][key]
        assert route.insights.benefits == []
        assert Enum.any?(route.insights.sources, &(&1.key == key and is_number(&1.gain) and &1.gain > 0))
        assert Target.score(route) > Target.score(best(ws, %{goal | ascendancy_points: 0}))
      end
    end
  end

  test "a verified small can combine with ordinary travel to equip the only source of armour" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      base = blank(tree, gear, "Monk", 11)
      gloves = item("base:Metadata/Items/Armours/Gloves/FourGlovesStr2", %{"armour" => 80})
      ws = %{base | items: %{"a" => gloves}, slots: %{"gloves" => "a"}}

      goal = %Objective{
        kind: :tree,
        primary: :armour,
        pins: %{"49220" => true, "29361" => true},
        level: 11,
        campaign: 0,
        ascendancy: "Monk1",
        ascendancy_points: 2
      }

      # Connecting the pins leaves one ordinary point. Starting at 7 STR,
      # the Monk needs both +5 bonuses to meet the gloves' 16 STR requirement.
      route = best(ws, goal)
      assert route.budget.passive == 10
      assert route.budget.ascendancy == 2
      assert route.tree["allocated"]["20437"]
      assert route.changes["1"].blocked == %{}
      assert Target.score(route) == 80

      for restricted <- [
            %{goal | ascendancy_points: 0},
            %{goal | excluded: MapSet.new(["20437"])},
            %{goal | kind: :route}
          ] do
        assert {:error, {:target, :armour, :base}} = Routing.run(ws, :current, restricted)
      end

      usable = item("base:Metadata/Items/Armours/Gloves/FourGlovesStr1", %{"armour" => 80})
      route = best(%{ws | items: %{"a" => usable}}, goal)
      assert Target.score(route) == 80
      assert route.budget.ascendancy == 2

      # Even if the spare Ascendancy points buy Strength, a smaller
      # deficit alone cannot confer the blocked item's bonuses.
      full = %{goal | primary: :evasion, pins: Map.put(goal.pins, "14725", true)}
      route = best(ws, full)
      assert route.changes["1"].blocked["gloves"]
      assert route.budget.ascendancy == 2
      assert Target.score(route) == Target.score(best(ws, %{full | excluded: MapSet.new(["20437"])}))
    end
  end

  test "a small can meet a dagger requirement when all ordinary points are committed" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      base = blank(tree, gear, "Monk", 10)
      skills = Map.take(assassin(tree.revision), ~w(gem_revision skills))
      travel = Map.new(~w(55342 17248 53960 30555 4203), &{&1, "str"})
      plan = Map.merge(base.plan, skills) |> Map.put("allocated", Map.put(travel, "10364", true))

      weapon = "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger3"
      dagger = Map.put(measured_dagger(physical: {20, 35}), "item", weapon)
      ws = %{base | plan: plan, viper_level: 1, items: %{"a" => dagger}, slots: %{"main1" => "a"}}

      goal = %Objective{
        kind: :tree,
        primary: :viper_opening,
        pins: Map.new(["46972" | Map.keys(travel)], &{&1, true}),
        level: 10,
        campaign: 0,
        ascendancy: "Monk1",
        ascendancy_points: 2
      }

      route = best(ws, goal)
      assert route.budget.passive == 9
      assert route.budget.ascendancy == 2
      assert route.tree["allocated"]["20437"]
      assert Map.take(route.tree["allocated"], Map.keys(travel)) == travel
      assert route.changes["1"].blocked == %{}
      assert Target.result(route).after.status == :known
      assert Target.score(route) > 0
    end
  end

  test "attribute bonuses behind unreviewed or trade-off notables still need a pin" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)

      for {class, branch, notable, key} <- [
            {"Huntress", "Huntress3", "34785", "3223"},
            {"Warrior", "Warrior1", "60634", "27418"}
          ] do
        ws = blank(tree, gear, class, 25)
        goal = %Objective{kind: :tree, primary: :life, level: 25, campaign: 0, ascendancy: branch, ascendancy_points: 8}
        route = best(ws, goal)
        refute route.tree["allocated"][notable]
        refute route.tree["allocated"][key]
        pinned = best(ws, %{goal | pins: %{notable => true}})
        assert pinned.tree["allocated"][key]
        assert Target.score(pinned) > Target.score(route)
      end

      ws = blank(tree, gear, "Mercenary", 25)

      goal = %Objective{
        kind: :tree,
        primary: :life,
        level: 25,
        campaign: 0,
        ascendancy: "Mercenary3",
        ascendancy_points: 8
      }

      route = best(ws, goal)
      assert route.tree["allocated"]["53108"]
      assert route.tree["allocated"]["36822"]
      assert Target.score(route) >= Target.score(best(ws, %{goal | pins: %{"53108" => true}}))
    end
  end

  test "a small Ascendancy bonus granting extra Chaos improves poison from an elemental dagger" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      ws = blank(tree, gear, "Monk", 25)
      skills = Map.take(assassin(tree.revision), ~w(gem_revision skills))

      ws = %{
        ws
        | plan: Map.merge(ws.plan, skills),
          viper_level: 15,
          items: %{"a" => measured_dagger(fire: {23, 41})},
          slots: %{"main1" => "a"}
      }

      goal = %Objective{
        kind: :tree,
        primary: :viper_opening,
        level: 25,
        campaign: 0,
        ascendancy: "Monk3",
        ascendancy_points: 2
      }

      route = best(ws, goal)
      assert route.tree["allocated"]["25885"]
      assert Target.score(route) > Target.score(best(ws, %{goal | excluded: MapSet.new(["25885"])}))
    end
  end

  test "calculated-only Ascendancy steps require complete text and stay out of weighted suggestions" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      ws = blank(tree, gear, "Monk", 2)

      for {branch, key} <- [{"Monk1", "20437"}, {"Monk3", "25885"}] do
        {entries, _} = Passives.resolve(tree, gear, tree.classes["Monk"], branch, %{key => true})
        entry = entries[key]
        input = %{gear: gear, class: "Monk"}
        assert Rules.verified_bonuses(entry, input) != %{}
        assert Rules.verified_bonuses(%{entry | text: ["Extra condition" | entry.text]}, input) == %{}
        assert Rules.verified_bonuses(%{entry | hash: 0}, input) == %{}

        goal = %Objective{
          kind: :tree,
          weights: %{attack_damage: 1},
          level: 2,
          campaign: 0,
          ascendancy: branch,
          ascendancy_points: 2
        }

        route = best(ws, goal)
        assert route.budget.ascendancy == 2
        refute Enum.any?(route.insights.ascendancy, &(&1.key == key))

        for option <- route.insights.ascendancy do
          assert option.refunds == 1
          assert option.benefits != []
          for {stat, _} <- option.benefits, do: assert(List.keymember?(Objective.priorities(), stat, 0))
        end

        refute Enum.any?(route.insights.sources, &(&1.key == key))
      end
    end
  end

  test "optional bonuses scored for equipment, character ratings and poison carry a recommendation" do
    alias Yap.Calculations.{Branches, Mechanics.Catalogue}

    for version <- Trees.versions() do
      {tree, gear} = data(version)
      pin = Enum.find(Catalogue.pins(), &(&1.tree == tree.revision))
      records = Catalogue.load(pin).records
      plan = assassin(tree.revision)
      goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_opening, level: 90, campaign: 24}
      {:ok, request} = Routes.prepare(tree, "Shadow", plan, goal)
      items = %{"main1" => measured_dagger(physical: {20, 40}), "gloves" => item("unique:97")}

      {:ok, input} =
        Calculations.prepare(plan, gear["revision"], equipment: %{level: 90, items: items}, viper_level: 15)

      for {primary, keys} <- [armour: ~w(11311 13855), shield: ~w(13855 21164), viper_opening: ~w(3419 6544)] do
        {:ok, target} = Target.prepare(input, tree, put_in(request.goal.primary, primary))
        priorities = Priorities.prepare(tree, gear, request, "1", target)
        profile = Branches.prepare(tree, request, priorities)
        for key <- keys, do: assert(Map.get(profile.prices, key, 0) > 0, key)
        for key <- ~w(42226 34813), do: assert(Map.has_key?(profile.attributes, key), key)
        for key <- ~w(57047 45278), do: assert(Map.has_key?(profile.modifiers, key), key)

        for key <- keys ++ ~w(42226 34813 57047 45278) do
          assert key in profile.available
          assert :recommend in records[{:passive, key}].capabilities, key
        end
      end
    end
  end

  test "Viper route prices follow the converted hit and keep gains separate" do
    for version <- Trees.versions(), version.version in ~w(1.0.0c 1.0.1) do
      {tree, gear} = data(version)
      plan = put_in(assassin(tree.revision), ["skills", Access.at(0), "supports"], [])
      goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_opening, level: 100, campaign: 24}
      assert {:ok, request} = Routes.prepare(tree, "Shadow", plan, goal)
      items = %{"main1" => measured_dagger(lightning: {100, 100}), "ring1" => item("unique:171")}

      assert {:ok, input} =
               Calculations.prepare(plan, gear["revision"], equipment: %{level: 100, items: items}, viper_level: 1)

      assert {:ok, basis} = Target.prepare(input, tree, request)

      target =
        Target.index(basis, %{
          "chaos" => %{chaos_damage: 100},
          "lightning" => %{lightning_damage: 100},
          "elemental" => %{elemental_damage: 100},
          "extra" => %{extra_lightning: 100},
          "gain" => %{extra_chaos: 100}
        })

      report = Calculations.evaluate(input)
      assert_in_delta Target.estimate(target, %{}), Target.measure(report, goal.primary).value, 0.00001
      assert Target.prices(target, %{}) == %{"chaos" => 264_000, "gain" => 264_000}
    end
  end
end
