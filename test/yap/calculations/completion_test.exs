defmodule Yap.Calculations.CompletionTest do
  use Yap.DataCase, async: false

  alias Yap.{Calculations, Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Branches, Detours, Objective, Priorities, Routes, Rules}
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures

  @weights %{poison: 8, life_percent: 4, evasion_percent: 2}

  setup do
    plan = shadow()
    {:ok, tree} = Trees.fetch(plan["revision"])
    goal = %{poison_goal(tree, plan, :lethal) | kind: :tree, level: 85, campaign: 24, weights: @weights}
    %{tree: tree, goal: goal, plan: plan}
  end

  defp blank(tree, class), do: workspace_for(tree, Plan.new(tree, class, false))

  defp workspace_for(tree, plan) do
    %Explore{plan: plan, revision: Gear.latest()[Yap.GameData.patch(tree.version)], level: 100, items: %{}, slots: %{}}
  end

  defp run(tree, ws, goal) do
    assert {:ok, %{routes: [_ | _] = routes}} = Routing.run(ws, :current, goal)
    assert routes == Enum.uniq_by(routes, & &1.tree)
    assert routes == Enum.uniq_by(routes, & &1.mode)
    assert length(routes) <= 3

    for r <- routes do
      nodes = r.tree["allocated"]
      assert {:ok, _} = Plan.validate(tree, Map.merge(ws.plan, r.tree))
      assert r.budget.passive <= Detours.capacity(r)
      assert r.budget.ascendancy <= r.budget.ascendancy_limit
      assert Map.keys(goal.pins) -- Map.keys(nodes) == []
      refute Enum.any?(goal.excluded, &is_map_key(nodes, &1))
      assert {:ok, input} = Calculations.prepare_saved(%{ws | plan: Routing.project(ws.plan, r, :copy)}, :current, "1")
      report = Calculations.evaluate(input)
      for {key, amount} <- r.insights.benefits, do: assert(report.totals[key] == amount)
      assert Enum.all?(r.insights.sources, &is_map_key(nodes, &1.key))
    end

    routes
  end

  test "refund credit alone cannot take an Ascendancy point from the only matching bonus", ctx do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      plan = Map.merge(Plan.new(tree, "Shadow", false), Map.take(ctx.plan, ~w(allocated ascendancy)))
      ws = workspace_for(tree, plan)

      goal = %Objective{
        ascendancy: "Shadow1",
        kind: :tree,
        origin: :class,
        campaign: 0,
        level: 10,
        ascendancy_points: 1
      }

      for {stat, key} <- [hit_unique: "43404", critical_unique: "49159"], refunds <- [1, 10] do
        [result | _] = run(tree, ws, %{goal | weights: %{stat => 1, refunds: refunds}})
        assert result.tree["allocated"][key]
        refute result.tree["allocated"]["42596"]
        assert result.insights.benefits[stat] == 20
      end
    end
  end

  test "starting at class frees weapon and Ascendancy points but never relaxes a pin or an exclusion", ctx do
    %{tree: tree, goal: goal, plan: plan} = ctx
    ws = workspace_for(tree, Map.put(plan, "sets", %{"1" => %{"52980" => true}}))
    early = %{goal | pins: %{}, weights: %{attack_damage: 8}, campaign: 0, level: 8, ascendancy_points: 0}
    assert {:error, {:ascendancy_limit, _}} = Routing.run(ws, :current, early)
    assert {:error, :origin} = Routing.run(ws, :current, %{early | origin: :invalid})
    assert {:error, :origin} = Routing.run(ws, :current, %{goal | kind: :route, origin: :class})

    pinned = %{early | pins: %{"22050" => true}}

    assert {:error, {:ascendancy_limit, _}} = Routing.run(ws, :current, %{pinned | origin: :class})
    [result | _] = run(tree, ws, %{early | origin: :class})
    refute result.tree["sets"]
    assert result.delta.sets["1"].refunded == ["52980"]
    assert result.budget.ascendancy == 0
    assert result.tree["allocated"]["10364"]
    assert result.delta.added != []
    limited = %{early | origin: :class, excluded: MapSet.new(["10364", "52980"])}
    assert {:error, :no_bonuses} = Routing.run(ws, :current, limited)
  end

  test "complete trees can begin with just weights, including on an unallocated class", ctx do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      ws = blank(tree, "Shadow")
      goal = %{ctx.goal | pins: %{}, weights: Map.put(@weights, :critical_unique, 6)}
      [result | _] = run(tree, ws, goal)
      assert result.budget.passive == 108
      assert result.budget.ascendancy == 8
      assert result.tree["allocated"]["42596"]
      assert result.tree["allocated"]["49159"]
      refute result.tree["allocated"]["22050"]
      assert Keyword.fetch!(result.insights.benefits, :poison) > 100
      assert Keyword.fetch!(result.insights.benefits, :evasion_percent) > 0
      assert result.tree["allocated"]["43404"]
      assert result.insights.ascendancy == []

      for {key, _} <- result.tree["allocated"] do
        refute tree.nodes[key]["isKeystone"]
        refute tree.choices["options"][key]
      end
    end
  end

  test "compare a full redraw and an extension, including a different mix at the same level", ctx do
    %{goal: goal, tree: tree, plan: plan} = ctx
    ws = workspace_for(tree, plan)
    [best | others] = routes = run(tree, ws, goal)
    assert routes == run(tree, ws, goal)
    assert best.mode == :complete
    assert best.budget.passive == 108
    assert best.budget.ascendancy == 8
    for key <- ~w(22050 12799 63282 19530), do: assert(best.tree["allocated"][key])
    assert Enum.any?(best.insights.branches, &(&1.name == "Dark Fortune"))
    assert Enum.any?(others, &(&1.delta.refunded == []))

    assert Enum.any?(others, fn route ->
             Enum.any?(route.insights.benefits, fn {key, amount} ->
               amount > Keyword.get(best.insights.benefits, key, 0)
             end)
           end)

    assert Enum.all?(routes, &(Map.take(&1.tree["allocated"], Map.keys(goal.pins)) == goal.pins))
    [life | _] = run(tree, ws, %{goal | weights: %{life_percent: 10, poison: 2}})
    assert Keyword.fetch!(life.insights.benefits, :life_percent) > 0
    assert Keyword.fetch!(life.insights.benefits, :poison) < Keyword.fetch!(best.insights.benefits, :poison)
  end

  test "longer branches can improve the poison trade-off at the same allowance", ctx do
    ws = workspace_for(ctx.tree, ctx.plan)
    weights = %{poison: 9, life_percent: 7, evasion_percent: 4}
    [best | _] = run(ctx.tree, ws, %{ctx.goal | pins: %{}, weights: weights})

    # The short search reached 245 poison and 618 evasion. Weigh both
    # gains, so a large loss in evasion cannot pass on poison alone.
    assert best.budget.passive == 108
    assert Keyword.fetch!(best.insights.benefits, :poison) >= 261
    assert Keyword.fetch!(best.insights.benefits, :evasion_percent) >= 614
  end

  test "a better short branch survives the wider search", %{tree: tree} do
    ws = blank(tree, "Warrior")
    weights = %{attack_damage: 9, skill_speed: 5, armour_percent: 7, life_percent: 5}
    goal = %Objective{kind: :tree, ascendancy: "Warrior2", level: 85, campaign: 24, weights: weights}
    [best | _] = run(tree, ws, goal)

    # Searching only deeper trades too much armour for attack damage.
    assert Keyword.fetch!(best.insights.benefits, :armour_percent) >= 843
    assert Keyword.fetch!(best.insights.benefits, :attack_damage) >= 234
  end

  test "a deeper tree activating Blood Magic keeps the original Discover options", %{tree: tree} do
    items = %{
      "a" => item("unique:283"),
      "b" => item("unique:300"),
      "c" => item("base:Metadata/Items/Armours/Boots/FourBootsInt7Verisium")
    }

    slots = %{"body" => "a", "helmet" => "b", "boots" => "c"}
    ws = %{blank(tree, "Shadow") | items: items, slots: slots, level: 54}

    goal = %Objective{
      kind: :tree,
      level: 54,
      campaign: 0,
      pins: Map.new(~w(36778 36931 10364 20916 37691 12925 64462), &{&1, true}),
      excluded: MapSet.new(["41861"]),
      weights: %{armour_percent: 8, mana_regen: 1, generic_damage: 3}
    }

    assert {:ok, %{routes: [best | _] = choices}} = Routing.search(ws, :current, goal, :equipment, "1")
    assert choices == Enum.uniq_by(choices, & &1.tree)
    assert best.insights.benefits == [armour_percent: 138]
    assert best.changes["1"].blockers[:mana_regen]
    assert best.changes["1"].blocked["boots"]

    # Only the deeper trial can wear the helmet. Its second pass must
    # not displace either previous option before the mechanic check.
    existing = for r <- choices, r.changes["1"].blocked["helmet"], do: r.insights.benefits
    assert [armour_percent: 130] in existing
    assert [armour_percent: 74, mana_regen: 93] in existing
  end

  test "a new offshoot does not hide a better Evasion cluster one level later", %{tree: tree} do
    ws = blank(tree, "Shadow")

    for {level, minimum} <- [{27, 219}, {73, 661}, {93, 861}] do
      goal = %Objective{kind: :tree, level: level, campaign: 0, weights: %{evasion_percent: 4}}
      [earlier | _] = run(tree, ws, goal)
      [later | _] = run(tree, ws, %{goal | level: level + 1})
      assert [evasion_percent: before] = earlier.insights.benefits
      assert [evasion_percent: after_gain] = later.insights.benefits
      assert is_number(before) and before >= minimum
      assert is_number(after_gain) and after_gain >= before
    end
  end

  test "a one-point swap keeps the higher Evasion bonus when its weight increases", ctx do
    %{tree: tree, goal: goal, plan: plan} = ctx
    ws = workspace_for(tree, plan)

    [lower, higher] =
      for weight <- [4, 5] do
        [result | _] = run(tree, ws, %{goal | weights: %{@weights | evasion_percent: weight}})
        result
      end

    assert lower.budget.passive == higher.budget.passive
    evasion = Keyword.fetch!(higher.insights.benefits, :evasion_percent)
    assert evasion >= Keyword.fetch!(lower.insights.benefits, :evasion_percent)
    assert evasion >= 643
  end

  test "a single goal can run out of ordinary passives while filling the independent Ascendancy", ctx do
    %{tree: tree, goal: current} = ctx
    ws = blank(tree, "Shadow")
    goal = %{current | weights: %{faster: 8}}
    [best | _] = run(tree, ws, goal)
    assert best.budget.passive > 35
    assert best.budget.passive < 108
    assert best.tree["allocated"]["55"]
    assert best.insights.benefits[:faster] == 92
    assert best.budget.ascendancy == 8
    assert best.insights.ascendancy == []
    assert best.tree["allocated"]["43404"] && best.tree["allocated"]["49159"]
    refute best.insights.benefits[:critical_unique]
    {:ok, request} = Routes.prepare(tree, "Shadow", ws.plan, goal)
    {:ok, gear} = Gear.fetch(ws.revision)
    profile = Branches.prepare(tree, request, Priorities.prepare(tree, gear, request))
    assert Branches.options(tree, request, profile, best.tree["allocated"], 108 - best.budget.passive) == []
  end

  test "Ascendancy budget, weights and exclusions control which verified steps can be added", ctx do
    %{tree: tree, goal: current} = ctx
    ws = blank(tree, "Shadow")

    goal = %{
      current
      | pins: %{},
        level: 1,
        campaign: 0,
        ascendancy_points: 1,
        weights: %{hit_unique: 8, critical_unique: 5}
    }

    assert [best] = run(tree, ws, goal)
    assert best.tree["allocated"] == %{"43404" => true}
    assert best.insights.benefits == [hit_unique: 20]
    assert best.insights.ascendancy == []
    assert [second] = run(tree, ws, %{goal | excluded: MapSet.new(["43404"])})
    assert second.tree["allocated"] == %{"49159" => true}
    assert {:error, :no_bonuses} = Routing.run(ws, :current, %{goal | ascendancy_points: 0})

    assert {:error, {:ascendancy_limit, _}} = Routing.run(ws, :current, %{current | ascendancy_points: 1})
    assert {:error, :allowance} = Routing.run(ws, :current, %{current | ascendancy_points: 9})
    assert {:error, :no_goals} = Routing.run(ws, :current, %{current | weights: %{refunds: 9}})
    assert {:error, :invalid} = Routing.run(ws, :current, %{current | kind: "tree"})
    assert {:error, :empty} = Routing.run(ws, :current, %{goal | kind: :route})
  end

  test "a mixed Armour and Evasion step works with either goal", %{tree: tree} do
    ws = blank(tree, "Duelist")

    for key <- [:armour_percent, :evasion_percent] do
      goal = %Objective{
        kind: :tree,
        ascendancy: "Duelist1",
        ascendancy_points: 1,
        level: 1,
        campaign: 0,
        weights: %{key => 5}
      }

      assert [best] = run(tree, ws, goal)
      assert best.tree["allocated"] == %{"45394" => true}
      assert best.insights.benefits == [{key, 15}]
    end
  end

  test "Chronomancer checks both bonuses but only scores Skill Speed" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      ws = blank(tree, "Sorceress")

      goal = %Objective{
        kind: :tree,
        ascendancy: "Sorceress2",
        ascendancy_points: 1,
        level: 1,
        campaign: 0,
        weights: %{skill_speed: 5}
      }

      assert [best] = run(tree, ws, goal)
      assert best.tree["allocated"] == %{"43128" => true}
      assert best.insights.benefits == [skill_speed: 4]
      assert {:error, :no_bonuses} = Routing.run(ws, :current, %{goal | weights: %{attack_damage: 5}})

      assert {:ok, input} =
               Calculations.prepare_saved(%{ws | plan: Routing.project(ws.plan, best, :copy)}, :current, "1")

      report = Calculations.evaluate(input)
      assert report.coverage.passives == []
      assert report.totals.area_of_effect == 6
      assert report.totals.skill_speed == 4
    end
  end

  test "Chronomancer does not approve a partial, changed or extended effect", %{tree: tree} do
    ws = blank(tree, "Sorceress")
    plan = Map.merge(ws.plan, %{"ascendancy" => "Sorceress2", "allocated" => %{"43128" => true}})
    {:ok, input} = Calculations.prepare_saved(%{ws | plan: plan}, :current, "1")
    entry = input.passives["43128"]
    assert Rules.verified_bonuses(entry, input) == %{skill_speed: 4, area_of_effect: 6}
    area = "base_skill_area_of_effect_+%"
    speed_only = update_in(entry.source["stats"], &Map.delete(&1, area))

    for changed <- [
          %{entry | text: tl(entry.text)},
          %{entry | text: ["Extra effect" | entry.text]},
          %{entry | hash: 0},
          put_in(entry.source["id"], "unknown"),
          put_in(entry.source["granted_skill"], "extra"),
          put_in(entry.source["skill_points"], 1),
          speed_only,
          %{speed_only | text: ["4% increased [SkillSpeed|Skill Speed]"]},
          put_in(entry.source["stats"][area], -6),
          put_in(entry.source["stats"]["unreviewed"], 1),
          put_in(entry.source["stats"]["maximum_life_+%"], -5)
        ] do
      assert Rules.verified_bonuses(changed, input) == %{}
    end
  end

  test "a high refund weight leaves room for a matching bonus, then keeps affordable purchases", %{tree: tree} do
    ws = workspace_for(tree, shadow(~w(52980 18970)))
    goal = %Objective{kind: :tree, level: 2, campaign: 0, weights: %{attack_damage: 1, refunds: 10}}
    [one | _] = run(tree, ws, goal)
    assert one.tree["allocated"] == %{"10364" => true}
    [two | _] = run(tree, ws, %{goal | level: 3})
    assert two.tree["allocated"] == %{"10364" => true, "52980" => true}
    assert two.delta.refunded == ["18970"]
  end

  test "saving refunds cannot erase the only positive goal by repurchasing an old penalty", %{tree: tree} do
    ws = blank(tree, "Warrior")
    {:ok, request} = Routes.prepare(tree, "Warrior", ws.plan, %Objective{pins: %{"56776" => true}})
    {:ok, original} = Routes.generate(tree, request, :fresh)
    ws = %{ws | plan: Map.merge(ws.plan, original.tree)}
    goal = %Objective{kind: :tree, level: 35, campaign: 0, weights: %{evasion_percent: 1, refunds: 10}}
    [best | _] = run(tree, ws, goal)
    assert Keyword.fetch!(best.insights.benefits, :evasion_percent) > 0
    assert best.delta.refunded == ["56776"]
  end

  test "short level allowances can reuse the more rewarding path through the pins", %{tree: tree} do
    ws = blank(tree, "Shadow")
    example = poison_goal(tree, ws.plan, :stacking)

    for {level, weights} <- [{27, %{skill_speed: 8}}, {28, %{poison: 5, opening: 10}}] do
      path = %{example | level: level, campaign: 0, weights: weights}
      assert {:ok, %{routes: [reference | _]}} = Routing.run(ws, :current, path)
      [best | _] = run(tree, ws, %{path | kind: :tree})
      assert reference.insights.benefits != []

      for {key, amount} <- reference.insights.benefits,
          do: assert(Keyword.get(best.insights.benefits, key, 0) >= amount)

      assert best.budget.passive == level - 1
    end
  end

  test "Avatar of Fire prevents spending the allowance on physical damage", %{tree: tree} do
    ws = blank(tree, "Warrior")

    goal = %Objective{
      kind: :tree,
      level: 85,
      campaign: 24,
      pins: %{"18684" => true, "15443" => true},
      weights: %{physical_damage: 10}
    }

    [best | _] = run(tree, ws, goal)
    assert best.insights.benefits == []
    assert [warning] = best.insights.warnings
    assert warning =~ "physical damage"
    assert best.budget.passive < 108
    assert {_, {_, :blocked}} = best.changes["1"].metrics.physical_damage
  end

  test "manual Ascendancy decisions respect exclusions, remaining points and blocker effects", ctx do
    %{tree: tree, goal: current} = ctx
    ws = blank(tree, "Shadow")
    goal = %{current | pins: %{}, weights: %{faster: 10}, ascendancy_points: 2}
    [best | _] = run(tree, ws, goal)
    assert best.budget.ascendancy == 2
    expected = if best.tree["allocated"]["42596"], do: 1, else: 2

    assert [%{key: "22050", target: "22050", cost: ^expected, refunds: ^expected, benefits: [faster: 30]}] =
             best.insights.decisions

    for changed <- [
          %{goal | ascendancy_points: 1},
          %{goal | excluded: MapSet.new(["22050"])},
          %{goal | excluded: MapSet.new(["42596"])},
          %{goal | pins: %{"18684" => true}}
        ] do
      [result | _] = run(tree, ws, changed)
      assert result.insights.decisions == []
      refute result.tree["allocated"]["22050"]
    end
  end

  test "the last Ascendancy point can buy a better weighted bonus on the ordinary tree", %{tree: tree} do
    ws = blank(tree, "Ranger")

    goal = %Objective{
      kind: :tree,
      weights: %{projectile_damage: 10, poison: 1},
      level: 2,
      campaign: 0,
      ascendancy: "Ranger3",
      ascendancy_points: 1
    }

    [best | _] = run(tree, ws, goal)
    assert best.budget.ascendancy == 1
    assert Enum.all?(~w(12183 56651 35234), &best.tree["allocated"][&1])
    assert best.insights.benefits[:projectile_damage] == 20
  end

  test "a required ordinary path can spend a passive point from the Ascendancy", %{tree: tree} do
    ws = blank(tree, "Duelist")

    goal = %Objective{
      ascendancy: "Duelist1",
      kind: :tree,
      weights: %{life_percent: 8},
      pins: %{"23078" => true},
      level: 32,
      campaign: 0,
      ascendancy_points: 8
    }

    [best | _] = run(tree, ws, goal)
    assert best.tree["allocated"]["34463"]
    assert best.budget.passive == best.budget.limit
    assert best.budget.limit == 32
    assert best.budget.ascendancy == 8
    assert {:error, _} = Routing.run(ws, :current, %{goal | excluded: MapSet.new(["34463"])})
  end

  test "a Blood Mage can reach Life through the free entrance and respects a one-Life restriction", %{tree: tree} do
    ws = blank(tree, "Witch")
    goal = %Objective{ascendancy: "Witch2", kind: :tree, weights: %{life_percent: 8}, ascendancy_points: 2}
    [best | _] = run(tree, ws, goal)
    assert best.budget.ascendancy == 2
    # Sanguimancy itself is free, the Life passive costs one point.
    assert tree.nodes["8415"]["isFree"]
    assert best.tree["allocated"]["8415"]
    assert best.tree["allocated"]["3165"]
    assert Enum.any?(best.insights.branches, &(&1.key == "8415" and &1.reason =~ "Life cost"))
    [chosen | _] = run(tree, ws, %{goal | pins: %{"8415" => true}})
    assert chosen.budget.ascendancy == 2
    assert chosen.tree["allocated"]["3165"]
    assert chosen.insights.decisions == []
    [blocked | _] = run(tree, ws, %{goal | weights: %{shield_percent: 8}, pins: %{"56349" => true}})
    refute blocked.tree["allocated"]["8415"]
    assert blocked.budget.ascendancy == 0
  end

  test "an Ascendancy swap can be pinned from the source without an unconfirmed prerequisite", %{tree: tree} do
    ws = blank(tree, "Duelist")

    goal = %Objective{
      ascendancy: "Duelist1",
      kind: :tree,
      weights: %{attack_damage: 8},
      ascendancy_points: 4,
      level: 20,
      excluded: MapSet.new(["34463"])
    }

    [best | _] = run(tree, ws, goal)
    assert best.tree["allocated"]["30726"] == "52303"
    refute Enum.any?(best.insights.ascendancy, &(&1.key == "1276"))
    assert {:error, {:unreachable, "1276"}} = Routing.run(ws, :current, %{goal | pins: %{"1276" => true}})

    saved = %{
      ws.plan
      | "ascendancy" => goal.ascendancy,
        "allocated" => Map.take(best.tree["allocated"], ~w(45394 30726))
    }

    for {source, fixed} <- [{ws, %{goal | pins: %{"30726" => "52303"}}}, {%{ws | plan: saved}, goal}] do
      [other | _] = run(tree, source, fixed)
      assert Enum.any?(other.insights.ascendancy, &(&1.key == "1276" and &1.refunds == 1))

      [pinned | _] = run(tree, source, %{fixed | pins: Map.put(fixed.pins, "1276", true)})
      assert pinned.budget.ascendancy == 4
      assert pinned.tree["allocated"]["1276"]
      assert pinned.tree["allocated"]["30726"] == "52303"
    end
  end

  test "a reviewed variant can open a goal without overriding a player's choice", %{tree: tree} do
    ws = blank(tree, "Duelist")

    goal = %Objective{
      ascendancy: "Duelist1",
      kind: :tree,
      weights: %{attack_damage: 8},
      ascendancy_points: 3,
      level: 20
    }

    [best | _] = run(tree, ws, goal)
    assert best.budget.ascendancy == 3
    assert best.tree["allocated"]["30726"] == "52303"
    assert best.tree["allocated"]["27144"]
    [blocked | _] = run(tree, ws, %{goal | excluded: MapSet.new(["30726"])})
    assert blocked.insights.decisions == []
    refute blocked.tree["allocated"]["30726"]
    refute blocked.tree["allocated"]["27144"]
    [limited | _] = run(tree, ws, %{goal | ascendancy_points: 2})
    assert limited.insights.decisions == []
    assert limited.budget.ascendancy == 2
    refute limited.tree["allocated"]["27144"]

    for %{"key" => choice} <- tree.choices["options"]["30726"] do
      [result | _] = run(tree, ws, %{goal | pins: %{"30726" => choice}})
      assert result.tree["allocated"]["30726"] == choice
      assert result.tree["allocated"]["27144"]
      assert result.budget.ascendancy == 3
    end
  end

  test "unreviewed or partial Ascendancy effects and automatic playstyle switches stay out", ctx do
    %{tree: tree, goal: current} = ctx
    ws = blank(tree, "Shadow")
    goal = %{current | pins: %{}, weights: %{poison: 8, faster: 10}}
    [best | _] = run(tree, ws, goal)
    refute best.tree["allocated"]["22050"]
    assert [%{key: "22050", cost: 1, benefits: [faster: 30]}] = best.insights.decisions
    refute Enum.any?(best.insights.ascendancy, &(&1.key == "22050"))
    {:ok, req} = Routes.prepare(tree, "Shadow", ws.plan, goal)
    {:ok, gear} = Gear.fetch(ws.revision)
    key = to_string(tree.nodes["42596"]["skill"])
    assert Priorities.prepare(tree, gear, req).ascendancies["42596"] == %{poison: 12}
    partial = put_in(gear["passives"][key]["stats"]["unreviewed"], 1)
    refute Priorities.prepare(tree, partial, req).ascendancies["42596"]

    for {field, value} <- [
          {"stats", %{"base_poison_effect_+%" => 420}},
          {"stats", %{"ailment_effect_+%" => 12}},
          {"skill_points", 2},
          {"buff_definitions", ["additional"]}
        ] do
      mismatch = put_in(gear["passives"][key][field], value)
      refute Priorities.prepare(tree, mismatch, req).ascendancies["42596"]
    end

    missing = put_in(gear["passives"]["22050"]["stats"], %{"faster_poison_%" => 30})
    refute Priorities.prepare(tree, missing, req).ascendancies["22050"]
    wrong = put_in(gear["passives"][key]["id"], "unknown")
    refute Priorities.prepare(tree, wrong, req).ascendancies["42596"]
    refute Priorities.prepare(tree, Map.put(gear, "patch", "other"), req).ascendancies["42596"]
  end

  test "an excluded Lethal Venom stays out even if faster poison has the highest weight", ctx do
    %{tree: tree, plan: plan} = ctx
    goal = poison_goal(tree, plan, :stacking)
    trial = %{goal | kind: :tree, weights: %{faster: 10, poison: 5}, level: 40, campaign: 8}

    for r <- run(tree, workspace_for(tree, plan), trial) do
      refute r.tree["allocated"]["22050"]
      assert r.tree["allocated"]["63759"]
      assert "22050" in r.delta.refunded
      assert r.budget.passive <= 47
    end
  end

  test "reserve the largest weapon branch, preserve purchases, and honour class start grants", ctx do
    %{tree: tree, plan: plan, goal: goal} = ctx
    sets = %{"1" => %{"52980" => true}, "2" => %{"52980" => true}}
    ws = workspace_for(tree, Map.put(plan, "sets", sets))
    assert {:error, :set_limit} = Routing.run(ws, :current, %{goal | campaign: 0})
    [best | _] = run(tree, ws, %{goal | level: 40, campaign: 2})
    assert best.budget.limit == 41
    assert best.tree["sets"] == sets
    assert best.budget.passive == 40
    assert best.budget.set_limit == 1

    goal = %{
      goal
      | ascendancy: "Ranger3",
        pins: %{"16433" => "12795", "22419" => true},
        travel: "int",
        weights: %{shield_percent: 6},
        level: 24,
        campaign: 5
    }

    [best | _] = run(tree, blank(tree, "Ranger"), goal)
    assert best.budget.limit == 34
    assert best.tree["allocated"]["12183"]
    assert best.tree["allocated"]["16433"] == "12795"
    assert best.tree["allocated"]["22419"] == "int"
  end

  test "a useful Assassin branch leaves a point for the only requested bonus", %{tree: tree} do
    ws = workspace_for(tree, shadow([]))

    for allowance <- [1, 2, 4, 8] do
      goal = %Objective{
        ascendancy: "Shadow1",
        kind: :tree,
        level: 85,
        campaign: 24,
        ascendancy_points: allowance,
        weights: %{hit_unique: 10}
      }

      assert [best | _] = run(tree, ws, goal)
      assert best.tree["allocated"]["43404"]
      assert Keyword.fetch!(best.insights.benefits, :hit_unique) > 0
    end
  end

  test "retaining a keystone suppresses incompatible optional purchases in that proposal", %{tree: tree} do
    start = shadow([])
    goal = %Objective{ascendancy: "Shadow1", pins: %{"59451" => true}}
    {:ok, request} = Routes.prepare(tree, "Shadow", start, goal)
    {:ok, connected} = Routes.generate(tree, request, :fresh)
    ws = workspace_for(tree, Map.merge(start, connected.tree))

    [best | _] =
      run(tree, ws, %Objective{
        kind: :tree,
        ascendancy: "Shadow1",
        level: 85,
        campaign: 24,
        weights: %{attack_damage: 1, refunds: 10}
      })

    assert best.tree["allocated"]["59451"]
    refute best.tree["allocated"]["42596"]
    refute Enum.any?(best.insights.branches, &(&1.key == "42596"))
  end
end
