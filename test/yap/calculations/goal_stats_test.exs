defmodule Yap.Calculations.GoalStatsTest do
  use Yap.DataCase, async: false

  alias Yap.{Calculations, Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Equipment, Objective, Passives, Priorities, Routes, Rules}
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures

  defp data(version) do
    {:ok, tree} = Trees.fetch(version.revision)
    {:ok, gear} = Gear.fetch(Gear.latest()[Yap.GameData.patch(tree.version)])
    {tree, gear}
  end

  test "each picker entry has one weight, an exact scale and a positive source on both releases" do
    entries = Objective.priorities()
    weights = Map.new(entries, fn {key, _, _} -> {key, 1} end)
    assert map_size(weights) == length(entries)
    assert Enum.all?(entries, fn {_, _, scale} -> rem(60, scale) == 0 end)
    assert Objective.available_priorities("Shadow1") == entries
    assert Objective.available_priorities(nil) == List.keydelete(entries, :hit_unique, 0)
    assert Objective.valid_weights?(weights)
    refute Objective.valid_weights?(Map.put(weights, :dps, 1))
    refute Objective.valid_weights?(Map.put(weights, :elemental_damage, 11))

    for version <- Trees.versions() do
      {tree, gear} = data(version)
      plan = Plan.new(tree, "Shadow", false)
      goal = %Objective{ascendancy: "Shadow1", weights: weights, kind: :tree}
      assert {:ok, request} = Routes.prepare(tree, "Shadow", plan, goal)
      profile = Priorities.prepare(tree, gear, request)

      for {key, _, scale} <- entries do
        assert profile.factors[key] == div(60, scale)

        if key != :refunds do
          assert Enum.any?(profile.effects, fn {_, stats} -> Map.get(stats, key, 0) > 0 end),
                 "No passive for #{key} on #{tree.version}"
        end
      end
    end
  end

  test "typed bonuses stay distinct, shared ailment sources count once, conditions keep their scope" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      nodes = Map.new(~w(5936 4525 12471 419 14343 40918 34290 4739 18822 31746 61063), &{&1, true})
      {passives, _} = Passives.resolve(tree, gear, tree.classes["Witch"], nil, nodes)
      input = %{passives: passives, gear: gear, class: "Witch"}
      {stats, _, evidence} = Rules.passives(input)

      assert stats.elemental_damage == 10
      assert stats.fire_damage == 12
      assert stats.elemental_attack == 12
      assert stats.generic_damage == 10
      assert stats.fire_penetration == 8
      assert stats.elemental_penetration == 4
      refute stats[:fire]
      assert Enum.any?(evidence, &match?(%{subject: :elemental_damage, condition: :attacks, value: 12}, &1))
      assert stats.shock == 15 and stats.chill == 15
      assert stats.bleed == 25 and stats.poison == 25 and stats.ignite == 37
      assert stats.duration == 5 and stats.bleed_duration == 5 and stats.ignite_duration == 5
      assert stats.minion_damage == 10 and stats.spell_damage == 10

      override = passives["4739"]
      refute override.source
      assert Rules.contributions(override, %{input | class: "Shadow"}) == %{}
      assert Rules.contributions(%{override | hash: 0}, input) == %{}
      conditional = %{override | text: Enum.map(override.text, &(&1 <> " while moving"))}
      assert Rules.contributions(conditional, input) == %{}
    end
  end

  test "Primal Sundering counts as general penetration, unlike conditional penetration" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      nodes = Map.new(~w(50884 3985 17725), &{&1, true})
      {passives, _} = Passives.resolve(tree, gear, tree.classes["Ranger"], nil, nodes)
      {stats, gaps, _} = Rules.passives(%{passives: passives, gear: gear, class: "Ranger"})
      assert stats == %{elemental_penetration: 12}
      assert "50884" in gaps

      ws = %Explore{
        plan: Plan.new(tree, "Ranger", false),
        revision: gear["revision"],
        level: 14,
        items: %{},
        slots: %{}
      }

      goal = %Objective{kind: :tree, level: 14, campaign: 0, weights: %{elemental_penetration: 10}}
      assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, goal)
      assert route.tree["allocated"]["50884"]
      assert route.insights.benefits == [elemental_penetration: 12]
    end
  end

  test "optional Ascendancy purchases need complete matching evidence" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      {entries, _} = Passives.resolve(tree, gear, tree.classes["Monk"], "Monk2", %{"29133" => true})
      input = %{gear: gear, class: "Monk"}
      entry = entries["29133"]
      assert Rules.verified_bonuses(entry, input) == %{elemental_damage: 12}
      assert Rules.verified_bonuses(%{entry | text: entry.text ++ ["Extra condition"]}, input) == %{}
      assert Rules.verified_bonuses(%{entry | hash: 0}, input) == %{}

      {entries, _} = Passives.resolve(tree, gear, tree.classes["Huntress"], "Huntress2", %{"21519" => true})
      input = %{input | class: "Huntress"}
      assert Rules.contributions(entries["21519"], input) == %{companion_damage: 10}
      assert Rules.verified_bonuses(entries["21519"], input) == %{}
    end
  end

  test "supplemental lines stay bound to the exact passive and their own effect" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      nodes = Map.new(~w(36479 39050 39752 65248 7777 53150), &{&1, true})
      {passives, _} = Passives.resolve(tree, gear, tree.classes["Shadow"], nil, nodes)
      input = %{passives: passives, gear: gear, class: "Shadow"}
      {stats, gaps, evidence} = Rules.passives(input)
      assert stats.ignite_duration == 55 and stats.duration == 10 and stats.bleed_duration == 10
      assert stats.shock == 30 and stats.chill == 30
      assert stats.hit_rare_unique == 50
      assert Enum.any?(evidence, &match?(%{subject: :hit_damage, condition: :rare_or_unique_enemy}, &1))
      refute stats[:generic_damage]
      assert "36479" in gaps
      assert "39050" in gaps

      {druid, _} = Passives.resolve(tree, gear, tree.classes["Druid"], "Druid1", %{"12940" => true})
      entry = druid["12940"]
      input = %{gear: gear, class: "Druid"}
      assert Rules.contributions(entry, input).chaos_damage == 30
      assert Rules.contributions(put_in(entry.source["stats"]["chaos_damage_+%"], 31), input).chaos_damage == 31
      refute Rules.contributions(%{entry | text: []}, input)[:chaos_damage]
      refute Rules.contributions(%{entry | hash: 0}, input)[:chaos_damage]
    end
  end

  test "Wisdom uses only purchased choices and keeps costs, reservation and weapon sets distinct" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)

      nodes = %{
        "12183" => true,
        "16433" => "12795",
        "36676" => true,
        "46454" => true,
        "4739" => true,
        "22419" => "damage"
      }

      sets = %{"1" => %{"18407" => "defences"}, "2" => %{"18407" => "efficiency"}}

      plan =
        Map.merge(Plan.new(tree, "Ranger", false), %{"allocated" => nodes, "sets" => sets, "ascendancy" => "Ranger3"})

      for set <- ~w(1 2) do
        assert {:ok, input} = Calculations.prepare(plan, gear["revision"], weapon_set: set)
        stats = Calculations.evaluate(input).totals
        assert stats.generic_damage == 5
        refute stats[:reservation]

        if set == "1" do
          assert stats.armour_percent == 5 and stats.evasion_percent == 5 and stats.shield_percent == 5
          refute stats[:cost_efficiency]
        else
          assert stats.cost_efficiency == 5
          refute stats[:armour_percent]
        end
      end

      goal = %Objective{ascendancy: "Ranger3", kind: :tree, weights: %{generic_damage: 8, shield_percent: 5}}
      assert {:ok, request} = Routes.prepare(tree, "Ranger", plan, goal)
      assert Priorities.totals(Priorities.prepare(tree, gear, request), nodes) == %{generic_damage: 5}
      changed = put_in(tree.choices["wisdom"]["effects"]["damage"], "5% increased Damage while moving")

      for {tree, allocation} <- [{changed, nodes}, {tree, Map.delete(nodes, "46454")}] do
        {entries, _} = Passives.resolve(tree, gear, tree.classes["Ranger"], "Ranger3", allocation)
        refute Rules.contributions(entries["22419"], %{gear: gear, class: "Ranger"})[:generic_damage]
      end
    end
  end

  defp equipped(slot, id) do
    %Explore{
      plan: shadow(),
      revision: Gear.latest()["1.0.1"],
      level: 100,
      items: %{"a" => item(id)},
      slots: %{slot => "a"}
    }
  end

  test "a complete tree cannot gain its only bonus by disabling wearable gear" do
    for {class, slot, id, key, reason} <- [
          {"Shadow", "body", "unique:9", :reservation, "without Spirit"},
          {"Witch", "helmet", "unique:300", :mana_regen, "Blood Magic"}
        ] do
      ws = equipped(slot, id)
      {:ok, tree} = Trees.fetch(ws.plan["revision"])
      ws = %{ws | plan: Plan.new(tree, class, false)}
      goal = %Objective{kind: :tree, level: 85, campaign: 14, weights: %{key => 10}}

      # Discover can fit an item for its mechanic without earning a passive bonus.
      assert {:ok, %{routes: [start | _]}} = Routing.search(ws, :current, goal, :equipment)
      assert Routing.issues(start) == {0, 0}
      assert start.insights.benefits == []
      wearing = %{ws | plan: Routing.project(ws.plan, start, :copy)}

      for build <- [ws, wearing] do
        assert {:error, {:blocked_goals, warnings}} = Routing.run(build, :current, goal)
        assert Enum.any?(warnings, &String.contains?(&1, reason))
      end
    end
  end

  test "nearby notables cannot claim a benefit that their own path disables" do
    ws = equipped("helmet", "unique:57")
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    ws = %{ws | plan: Plan.new(tree, "Witch", false)}
    goal = %Objective{level: 90, campaign: 0, travel: "int", pins: %{"34006" => true}, weights: %{shield_percent: 9}}
    assert {:ok, %{routes: routes}} = Routing.run(ws, :current, goal)
    short = Enum.find(routes, &(&1.budget.passive == 3))
    assert short.changes["1"].blocked["helmet"]
    longer = Enum.find(routes, & &1.tree["allocated"]["2254"])
    assert longer.changes["1"].blockers[:shield_percent]
    assert longer.insights.benefits == []
    refute Enum.any?(short.insights.nearby, &(&1.key == "2254"))

    assert {:ok, %{routes: clear}} = Routing.run(%{ws | slots: %{}}, :current, goal)
    direct = Enum.find(clear, &(&1.budget.passive == 3))
    assert Enum.any?(direct.insights.nearby, &(&1.key == "2254" and &1.benefits[:shield_percent] == 45))
  end

  test "nearby notables need a positive bonus after the path activates equipment" do
    ws = equipped("helmet", "unique:57")
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    ws = %{ws | plan: Plan.new(tree, "Sorceress", false)}

    goal = %Objective{
      level: 90,
      campaign: 0,
      travel: "int",
      pins: %{"56216" => true},
      weights: %{shield_percent: 10, mana_percent: 1}
    }

    for {slots, include?} <- [{%{}, true}, {ws.slots, false}] do
      assert {:ok, %{routes: routes}} = Routing.run(%{ws | slots: slots}, :current, goal)
      direct = Enum.find(routes, &(&1.mode == :fresh))
      melding = Enum.find(direct.insights.nearby, &(&1.key == "3215"))

      if include? do
        assert melding.benefits[:shield_percent] == 70
        assert melding.benefits[:mana_percent] == -10
      else
        refute melding
      end
    end
  end

  test "measured and weighted objectives spend the last Ascendancy point with the fitted items in effect" do
    ws = equipped("body", "unique:9")
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    ws = %{ws | plan: Plan.new(tree, "Mercenary", false)}

    goal = %Objective{
      kind: :tree,
      level: 85,
      campaign: 14,
      primary: :life,
      ascendancy: "Mercenary1",
      ascendancy_points: 1
    }

    for objective <- [goal, %{goal | primary: :weighted, weights: %{attack_damage: 1}}] do
      assert {:ok, %{routes: [best | _]}} = Routing.run(ws, :current, objective)
      assert best.changes["1"].blockers[:reservation]
      assert best.budget.ascendancy == 1
      refute best.tree["allocated"]["29162"]
    end
  end

  test "a chest enabled during tree growth stops further investment in reservation" do
    ws = equipped("body", "unique:9")
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    ws = %{ws | plan: Plan.new(tree, "Warrior", false)}
    goal = %Objective{kind: :tree, level: 85, campaign: 14, weights: %{attack_damage: 1}}
    assert {:ok, %{routes: [baseline | _]}} = Routing.run(ws, :current, goal)
    weights = %{reservation: 10, companion_efficiency: 10, herald_efficiency: 10, attack_damage: 1}
    assert {:ok, %{routes: [best | _]}} = Routing.run(ws, :current, %{goal | weights: weights})
    assert Routing.issues(best) == {0, 0}
    original = Keyword.fetch!(baseline.insights.benefits, :attack_damage)
    improved = Keyword.fetch!(best.insights.benefits, :attack_damage)
    assert is_number(original) and is_number(improved) and improved >= original
    refute best.insights.benefits[:reservation]
    assert Enum.any?(best.insights.warnings, &String.contains?(&1, "without Spirit"))
  end

  test "amulet modifiers allocated to minions cannot equip other items on the player" do
    ws = equipped("amulet", "base:Metadata/Items/Amulets/FourAmulet3")
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    ws = %{ws | plan: Plan.new(tree, "Witch", false)}
    ws = put_in(ws.items["a"]["rolls"], %{"str" => 35, "life" => 50, "fire" => 50})
    assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, %Objective{pins: %{"39935" => true}})
    plan = Routing.project(ws.plan, route, :copy)
    assert {:ok, input} = Calculations.prepare_saved(%{ws | plan: plan}, :current, "1")
    report = Calculations.evaluate(input)
    assert report.attributes.str == 7
    assert report.coverage.items["amulet"].transformed
    assert report.coverage.items["amulet"].missing == []
    refute report.totals[:fire]
    refute report.totals[:life]
  end

  test "only recognized unique effects carry their equipment restrictions" do
    cases = [
      {72, :mana_regen},
      {300, :mana_percent},
      {57, :shield_percent},
      {59, :shield_percent},
      {69, :cold},
      {236, :chaos},
      {79, :life_regen},
      {4, :life_regen},
      {481, :lightning},
      {130, :block_chance},
      {498, :elemental_damage},
      {143, :critical_unique},
      {84, :critical_damage},
      {84, :critical_unique},
      {17, :movement_speed}
    ]

    for version <- Trees.versions() do
      {tree, gear} = data(version)

      for {id, bonus} <- cases do
        assert {:ok, %{flags: [flag]}} = Equipment.describe(gear, "unique:#{id}")
        assert Rules.blockers(%{flag => 1})[bonus]
        changed = put_in(gear["uniques"][to_string(id)]["effects"], [])
        assert {:ok, %{flags: []}} = Equipment.describe(changed, "unique:#{id}")
      end

      assert {:ok, input} =
               Calculations.prepare(Plan.new(tree, "Shadow", false), gear["revision"],
                 equipment: %{level: 100, items: %{"helmet" => item("unique:72"), "amulet" => item("unique:143")}}
               )

      report = Calculations.evaluate(input)
      assert report.blockers[:mana_regen]
      refute report.blockers[:critical_damage]
      assert report.metrics.no_critical_bonus.status == :provisional
    end
  end

  test "fixed critical and movement modifiers stop complete trees buying those bonuses" do
    for {slot, id, weights, item} <- [
          {"gloves", "unique:84", %{critical_damage: 10, critical_unique: 10}, "Maligaro"},
          {"body", "unique:17", %{movement_speed: 10}, "Queen of the Forest"}
        ] do
      ws = equipped(slot, id)
      {:ok, tree} = Trees.fetch(ws.plan["revision"])
      ws = %{ws | plan: Plan.new(tree, "Shadow", false)}
      goal = %Objective{kind: :tree, level: 85, campaign: 14, weights: weights}
      assert {:error, {:blocked_goals, warnings}} = Routing.run(ws, :current, goal)
      assert Enum.any?(warnings, &String.contains?(&1, item))
    end
  end

  test "a weapon preventing fire damage closes the remaining damage paths under Avatar of Fire" do
    for conversion <- [%{}, %{chaos_ignite: 1}, %{fire_spell_chaos: 1}, %{fire_bleed: 1}] do
      blocked = Rules.blockers(Map.merge(%{only_fire: 1, no_elemental_damage: 1}, conversion))

      for key <- ~w(generic_damage attack_damage spell_damage melee_damage projectile_damage hit_unique
                    hit_rare_unique critical_damage critical_unique poison bleed bleed_duration ignite ignite_duration)a do
        assert blocked[key], inspect(key)
      end

      refute blocked[:minion_damage]
      refute blocked[:companion_damage]
      refute blocked[:attack_speed]
    end

    ws = equipped("main1", "unique:336")
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    ws = %{ws | plan: Plan.new(tree, "Shadow", false)}

    goal = %Objective{
      kind: :tree,
      level: 85,
      campaign: 14,
      pins: %{"18684" => true, "42680" => true},
      weights: %{attack_damage: 10, ignite: 10, ignite_duration: 10}
    }

    assert {:ok, %{routes: [one | _]}} = Routing.run(ws, :current, goal)
    assert one.changes["1"].blockers[:attack_damage]
    refute one.changes["2"].blockers[:attack_damage]
    damage = Keyword.fetch!(one.insights.benefits, :attack_damage)
    assert is_number(damage) and damage > 0

    both = %{ws | slots: Map.put(ws.slots, "main2", "b"), items: Map.put(ws.items, "b", item("unique:336"))}
    assert {:ok, %{routes: [two | _]}} = Routing.run(both, :current, goal)
    assert two.insights.benefits == []
    assert Enum.any?(two.insights.warnings, &String.contains?(&1, "Avatar of Fire"))
  end

  test "Blistering Bond makes Bleeding a provisional option with Avatar of Fire" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      assert {:ok, %{flags: [:fire_bleed]}} = Equipment.describe(gear, "unique:162")
      effects = gear["uniques"]["162"]["effects"]

      for line <- effects, String.contains?(line, ["Contributes to Bleeding", "Bleeding you inflict"]) do
        changed = put_in(gear["uniques"]["162"]["effects"], List.delete(effects, line))
        assert {:ok, %{flags: []}} = Equipment.describe(changed, "unique:162")
      end

      ws = %{equipped("ring1", "unique:162") | plan: Plan.new(tree, "Shadow", false), revision: gear["revision"]}
      goal = %Objective{kind: :tree, level: 85, campaign: 14, pins: %{"18684" => true}, weights: %{bleed: 10}}
      assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, goal)
      assert [bleed: amount] = route.insights.benefits
      assert amount > 0
      assert route.insights.score > 0
      refute route.changes["1"].blockers[:bleed]
      assert route.changes["1"].blockers[:poison]

      assert {:ok, input} =
               Calculations.prepare_saved(%{ws | plan: Routing.project(ws.plan, route, :copy)}, :current, "1")

      report = Calculations.evaluate(input)
      assert report.metrics.bleed.status == :provisional
      assert Enum.any?(report.interactions, &String.contains?(&1, "Blistering Bond"))
    end

    assert Rules.blockers(%{only_fire: 1})[:bleed]
    refute Rules.blockers(%{only_fire: 1, fire_bleed: 1})[:bleed]
    assert Rules.blockers(%{no_elemental_damage: 1, fire_bleed: 1})[:bleed_duration]
    assert Rules.blockers(%{no_damage_over_time: 1, fire_bleed: 1})[:bleed]
  end

  test "provisional items cannot make spell-only Ignite unconditional or rule out an independent conversion" do
    for version <- Trees.versions() do
      {tree, gear} = data(version)
      plan = Plan.new(tree, "Shadow", false)
      ws = %{equipped("main1", "unique:336") | plan: plan, revision: gear["revision"]}
      spear = Explore.equipment(ws, "1").items
      ring = Map.put(spear, "ring1", item("unique:170"))
      both = Map.put(ring, "amulet", item("unique:255"))

      for {pins, base_status} <- [{~w(31326), :blocked}, {~w(31326 42680), :conditional}] do
        assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, %Objective{pins: Map.new(pins, &{&1, true})})
        next = Routing.project(plan, route, :copy)

        for {items, status} <- [{spear, base_status}, {ring, :provisional}, {both, :provisional}] do
          assert {:ok, input} = Calculations.prepare(next, ws.revision, equipment: %{level: 100, items: items})
          report = Calculations.evaluate(input)
          assert report.metrics.ignite.status == status
          assert report.metrics.ignite_duration.status == status
          assert Map.has_key?(report.blockers, :ignite) == (status == :blocked)
          assert [warning] = report.goal_warnings.ignite
          assert report.goal_warnings.ignite_duration == [warning]
          assert report.goal_warnings == Yap.Calculations.Report.warnings_at_level(report.requirements, 100)

          case status do
            :conditional -> assert warning =~ "fire spells"
            :provisional -> assert warning =~ "unverified"
            :blocked -> assert warning =~ "Splinter"
          end
        end
      end
    end
  end

  test "different restrictions on a shared goal retain both explanations and respect Ignite conversion" do
    ws = equipped("main1", "unique:336")
    ws = %{ws | items: Map.put(ws.items, "b", item("unique:470")), slots: Map.put(ws.slots, "main2", "b")}
    goal = %Objective{kind: :tree, ascendancy: "Shadow1", level: 75, weights: %{cold_damage: 8, attack_damage: 8}}
    assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, goal)
    refute route.insights.benefits[:cold_damage]
    assert Enum.any?(route.insights.warnings, &String.contains?(&1, "Splinter"))
    assert Enum.any?(route.insights.warnings, &String.contains?(&1, "Avatar of Fire"))
    refute route.changes["2"].blockers[:ignite]
    assert route.changes["1"].blockers[:ignite]
    refute Rules.blockers(%{no_elemental_damage: 1, chaos_ignite: 1})[:ignite]
    assert Rules.blockers(%{no_elemental_ailments: 1, chaos_ignite: 1})[:ignite]
  end

  test "Plaguefinger blocks elemental ailments on both sets without converting other stats to poison" do
    ws = equipped("gloves", "unique:97")
    goal = %Objective{kind: :tree, ascendancy: "Shadow1", level: 45, weights: %{shock: 10, poison: 3}}
    assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, goal)
    assert [poison: magnitude] = route.insights.benefits
    assert magnitude > 0
    assert Enum.any?(route.insights.warnings, &String.contains?(&1, "Plaguefinger"))
    refute Enum.any?(route.insights.sources, &Keyword.has_key?(&1.benefits, :shock))

    plan = Routing.project(ws.plan, route, :copy)
    assert {:ok, input} = Calculations.prepare_saved(%{ws | plan: plan}, :current, "1")
    report = Calculations.evaluate(input)
    assert report.totals.poison == magnitude
    assert report.blockers.ignite && report.blockers.ignite_duration && report.blockers.chill
    refute report.blockers[:elemental_damage]
    assert {:error, {:blocked_goals, reasons}} = Routing.run(ws, :current, %{goal | weights: %{shock: 10}})
    assert Enum.any?(reasons, &String.contains?(&1, "Plaguefinger"))
  end

  test "the spear blocks elemental damage in its own set only" do
    ws = equipped("main1", "unique:336")
    goal = %Objective{kind: :tree, ascendancy: "Shadow1", level: 45, weights: %{elemental_damage: 10}}
    assert {:ok, %{routes: [route | _]}} = Routing.run(ws, :current, goal)
    assert [elemental_damage: damage] = route.insights.benefits
    assert is_number(damage) and damage > 0
    assert route.changes["1"].blockers[:elemental_damage]
    refute route.changes["2"].blockers[:elemental_damage]

    for set <- ~w(1 2) do
      assert {:ok, %{routes: [option | _]}} = Routing.search(ws, :current, goal, :equipment, set)

      if set == "1" do
        assert option.insights.benefits == []
        assert Enum.any?(option.insights.warnings, &String.contains?(&1, "Splinter"))
      else
        assert [elemental_damage: bonus] = option.insights.benefits
        assert is_number(bonus) and bonus > 0
      end
    end
  end
end
