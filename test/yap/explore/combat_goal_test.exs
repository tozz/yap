defmodule Yap.Explore.CombatGoalTest do
  use Yap.DataCase, async: false
  alias Yap.{Calculations, Explore, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Objective, Target}
  alias Yap.Explore.CombatGoal
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    %{s: user_scope_fixture(), tree: tree}
  end

  @inputs %{
    "contacts" => "4",
    "herald" => "20",
    "blade_hits" => "9",
    "attack_ms" => "500",
    "blade_ms" => "500",
    "hit_left" => "999999",
    "blade_hit" => "999999"
  }
  defp monk(s, t) do
    skills =
      for name <- ~w(WhirlingBlades BladeVortex), do: %{"id" => "SkillGem" <> name, "set" => "1", "supports" => []}

    plan =
      Map.merge(Plan.new(t, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true}),
        "skills" => skills,
        "gem_revision" => shadow()["gem_revision"]
      })

    workspace(s, plan)
  end

  defp change(ws, s, action) do
    assert {:ok, updated} = Explore.change(s, ws, action)
    updated
  end

  defp equip(ws, s, slot, gear), do: change(ws, s, {:save, nil, gear, slot, :current, "1"})
  defp spare(ws, s, slot, gear), do: change(ws, s, {:spare, nil, gear, slot, :current, "1"})

  defp save(ws, s, inputs) do
    assert {:ok, updated} = Explore.save_combat(s, ws, :current, "1", inputs)
    updated
  end

  test "the Herald benchmark replays both blade skills from ranges and never transfers recorded hits", %{s: s, tree: t} do
    ws = monk(s, t) |> equip(s, "main1", measured_dagger(physical: {25, 100}))
    assert {:error, :combat_missing} = CombatGoal.prepare(ws, :current, "1")
    ws = save(ws, s, @inputs)
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    result = spec.baseline
    assert result.status == :known
    assert result.goal == "sustain"
    assert result.skill == "Whirling Blades"
    assert result.scenario == "boss"
    assert result.value < 10_000
    assert result.peak > 1000
    assert result.kind == :blades
    assert result.inputs["hit_left"] == "0"
    assert result.inputs["blade_hit"] == "0"
    assert result.inputs["blade_source"] == "weapon"
    assert {:ok, manual} = Explore.combat(s, ws, :current, "1", :equipped, result.inputs)
    assert manual.right.output.sustain == result.value
    assert_in_delta manual.right.output.blade_damage, 62.5 * 0.21 * manual.right.output.blade_contacts, 0.0001
    # The minor passive is increased chaos damage. It applies to Wrath alone.
    assert {:ok, single} =
             Explore.combat(
               s,
               ws,
               :current,
               "1",
               :equipped,
               Map.merge(result.inputs, %{"cycle" => "1", "extract" => "0"})
             )

    assert_in_delta single.right.output.detonated, 1.11 * 4 * 108 * single.right.output.bursts, 0.001
    assert {:ok, start} = Calculations.prepare_saved(ws, :current, "1")
    assert result == CombatGoal.measure(spec, start, Calculations.evaluate(start))
    better = equip(ws, s, "main1", measured_dagger(physical: {300, 500}))
    assert {:error, :combat_changed} = CombatGoal.prepare(better, :current, "1")
    assert {:ok, new} = Calculations.prepare_saved(better, :current, "1")
    next = CombatGoal.measure(spec, new, Calculations.evaluate(new))
    assert next.value > result.value
    assert next.inputs["hit_left"] == "0"
    assert {:error, :combat_missing} = CombatGoal.prepare(better, :current, "2")
  end

  test "a hit observation alone can guide timings but cannot rank different weapons", %{s: s, tree: t} do
    ws = monk(s, t) |> equip(s, "main1", item(dagger())) |> save(s, @inputs)
    assert {:error, :combat_damage} = CombatGoal.prepare(ws, :current, "1")
  end

  test "the pack opening compares one enemy at a time even with seven Flame of Hope copies", %{s: s, tree: t} do
    skills = [%{"id" => "SkillGemIceShot", "set" => "1", "supports" => []}]
    bow = Map.put(measured_dagger(physical: {100, 100}, fire: {200, 200}), "item", "unique:470")

    plan =
      Map.merge(Plan.new(t, "Ranger", false), %{
        "ascendancy" => "Ranger1",
        "skills" => skills,
        "gem_revision" => shadow()["gem_revision"]
      })

    inputs = %{"goal" => "opening", "scenario" => "packs", "vortex" => "20", "copies" => "7", "distance" => "5"}

    ws =
      workspace(s, plan)
      |> equip(s, "boots", item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100}))
      |> equip(s, "main1", bow)
      |> save(s, inputs)

    assert {:ok, %{baseline: near}} = CombatGoal.prepare(ws, :current, "1")
    assert near.kind == :direct
    assert near.value == near.opening
    assert {:ok, placed} = Explore.combat(s, ws, :current, "1", :equipped, inputs)
    assert placed.left.output.opening == near.value
    assert placed.right.output.interceptions > 0
    assert placed.right.output.copies == placed.right.output.interceptions
    assert placed.right.output.opening < near.value
    spare = Map.put(measured_dagger(physical: {100, 100}, fire: {205, 205}), "item", "unique:470")
    ws = spare(ws, s, "main1", spare)
    options = %{primary: :combat, refunds: 0, minimum_life: nil, equipment: :owned}
    assert {:ok, result} = Explore.improve(s, ws, :current, "1", options)
    assert result.options == []
    assert result.skipped[:vortex_rank] == 1
    ws = save(ws, s, Map.put(inputs, "distance", "7"))
    assert {:ok, %{baseline: far}} = CombatGoal.prepare(ws, :current, "1")
    assert far.kind == :direct
    assert near.value == far.value
  end

  test "ordinary poison and Plaguefinger are tested on fitted weapons, with or without a resource constraint", %{s: s} do
    ws =
      workspace(s)
      |> change(s, {:viper_level, 15})
      |> equip(s, "main1", measured_dagger(physical: {30, 50}, fire: {100, 150}))
      |> save(s, %{"goal" => "simple"})

    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    new = equip(ws, s, "gloves", item("unique:97"))
    {:ok, input} = Calculations.prepare_saved(new, :current, "1")
    upgraded = CombatGoal.measure(spec, input, Calculations.evaluate(input))
    assert upgraded.sustain > spec.baseline.sustain
    assert upgraded.value == -upgraded.actions
    new = save(new, s, %{"resources" => "limited", "mana" => "5", "regen" => "0"})
    assert {:error, :combat_resources} = CombatGoal.prepare(new, :current, "1")
  end

  test "poison passive prices use the winning cadence rather than the manually entered pause", %{s: s} do
    params = %{"goal" => "sustain", "attack_ms" => "500", "pause_ms" => "30000", "scenario" => "boss"}

    ws =
      workspace(s, shadow([]))
      |> change(s, {:viper_level, 15})
      |> equip(s, "main1", measured_dagger(physical: {25, 50}))
      |> save(s, params)

    assert {:ok, saved} = CombatGoal.prepare(ws, :current, "1")
    assert saved.baseline.inputs["pause_ms"] == "0"
    assert saved.prices.extra_poison > 0

    continuous = save(ws, s, Map.put(params, "pause_ms", "0"))
    assert {:ok, same} = CombatGoal.prepare(continuous, :current, "1")
    assert saved.prices == same.prices
  end

  test "a companion setup can improve survival without inventing outgoing player or ally damage", %{s: s} do
    ws = workspace(s, spirit_walker()) |> save(s, %{"ally" => "140", "uptime" => "24"})
    assert {:error, :combat_attack} = CombatGoal.prepare(ws, :current, "1")
    ws = save(ws, s, %{"goal" => "survival", "type" => "physical", "hit" => "200"})
    assert {:ok, %{baseline: result}} = CombatGoal.prepare(ws, :current, "1")
    assert result.status == :known
    assert result.value == result.max_hit
    assert result.value > 0
    assert result.sustain == nil
    assert result.survived > 0
  end

  @tag timeout: 120_000
  test "complete Monk routes rank fitted loadouts on the same saved fight, with no silent static fallback", %{
    s: s,
    tree: t
  } do
    ws = monk(s, t) |> equip(s, "main1", measured_dagger(physical: {25, 100}))

    goal = %Objective{
      ascendancy: "Monk3",
      kind: :tree,
      primary: :combat,
      level: 76,
      campaign: 12,
      weights: %{life_percent: 5}
    }

    assert {:error, :combat_missing} = Explore.routes(s, ws, :current, goal)
    ws = save(ws, s, @inputs)
    assert {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1", 76)
    assert {:ok, %{routes: [best | _] = routes}} = Explore.routes(s, ws, :current, goal)
    assert best.target == {:combat, "1"}
    assert Target.result(best).before == spec.baseline
    assert Target.result(best).after.rank_warning =~ "Herald of Chayula rank 20"
    assert is_nil(best.saved_changes["1"].target.after.rank_warning)
    assert Target.score(best) > spec.baseline.value
    assert length(Enum.uniq_by(routes, & &1.mode)) == length(routes)
    assert length(Enum.uniq_by(routes, & &1.tree)) == length(routes)

    for route <- routes do
      assert route.budget.passive <= 87
      assert route.tree["allocated"]["34817"]
      assert Target.result(route).after.status == :known
      assert route.saved_changes["1"].target.after.status == :known
      assert {:ok, refit} = Explore.replacement(s, ws, route)
      assert Target.result(refit) == Target.result(route)
      assert {:ok, report} = Explore.combat(s, ws, :current, "1", route, %{})
      assert report.mode == :change
      assert report.left.output.sustain == spec.baseline.value
      assert report.right.output.sustain == Target.score(route)
      assert Target.result(route).after.rank_warning in report.right.issues
    end

    changed = equip(ws, s, "main1", measured_dagger(physical: {50, 105}))
    assert {:error, :combat_changed} = Explore.routes(s, changed, :current, goal)
    assert {:error, :combat_missing} = Explore.routes(s, changed, :current, goal, "2")
    assert {:error, :unavailable} = Explore.routes(user_scope_fixture(), changed, :current, goal)
  end

  @tag timeout: 180_000
  test "Discover reranks with and without Plaguefinger, then rechecks what a copy would really equip", %{s: s} do
    ws =
      workspace(s, shadow([]))
      |> change(s, {:viper_level, 15})
      |> equip(s, "main1", measured_dagger(physical: {8, 12}, fire: {180, 230}))
      |> save(s, %{"goal" => "opening"})

    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :combat, level: 65, campaign: 24}
    assert {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    assert {:ok, %{rows: rows}} = Explore.compare_item(s, ws, :current, "1", :all_hits, :plaguefinger, "1-gloves")
    current = hd(rows.current.options).route
    direct = hd(rows.direct.options).route
    proposed = hd(rows.with_item.options).route
    alternative = hd(rows.without_item.options).route
    assert Target.result(proposed).before == Target.result(current).after
    assert Target.score(direct) > Target.score(current)
    assert Target.score(proposed) > Target.score(direct)
    assert Target.score(proposed) > Target.score(alternative)
    assert {:ok, copy} = Explore.confirm_route(s, ws, proposed, :copy)
    assert Target.score(copy) < Target.score(proposed)
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", proposed, %{})
    assert report.right.output.opening == Target.score(proposed)
  end

  @settings %{primary: :combat, refunds: 3, minimum_life: nil, equipment: :owned}

  defp staff(level, amount) do
    item("base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff#{level}")
    |> Map.put("damage", %{"physical" => %{"min" => amount, "max" => amount}})
  end

  defp thunder_plan do
    skills =
      for name <- ~w(FallingThunder TempestFlurry SiphoningStrike),
          do: %{"id" => "SkillGem" <> name, "set" => "all", "supports" => []}

    %{shadow([]) | "skills" => skills}
  end

  test "Falling Thunder uses its own timing and does not inherit a measured hit profile", %{s: s} do
    ws = workspace(s, thunder_plan()) |> equip(s, "main1", staff(1, 100))
    ws = save(ws, s, %{"attack" => "SkillGemTempestFlurry", "attack_ms" => "1167", "hit_left" => "123"})
    assert {:ok, _} = Explore.CombatProfile.fetch(ws, :current, "1")
    measured = put_in(ws.goals.data["combat"]["current/1"]["inputs"]["attack"], "SkillGemFallingThunder")
    assert :changed = Explore.CombatProfile.fetch(measured, :current, "1")
    assert {:error, :combat_changed} = CombatGoal.prepare(measured, :current, "1")

    params = %{"attack" => "SkillGemFallingThunder", "attack_ms" => "700", "shock_ms" => "0", "goal" => "opening"}
    ws = save(ws, s, params)
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    assert spec.baseline.kind == :direct
    assert spec.inputs["attack_ms"] == "700"
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", :equipped, params)
    assert report.right.output.charged == 0
    refute report.right.accountable
    refute report.summary =~ "Build and spend Power Charges"
    assert Objective.valid_weights?(Explore.CombatSearch.improvement(spec, %Objective{}).weights)
  end

  test "fewer actions below the damage floor cannot crowd out a valid same-cost passive swap" do
    baseline = %{goal: "simple", sustain: 32}

    candidates =
      for {actions, index} <- Enum.with_index([30, 30, 30, 30, 31]) do
        eligible = CombatGoal.eligible?(baseline, %{sustain: actions, status: :known})

        %{
          status: if(eligible, do: :gain, else: :unchanged),
          cost: 1,
          swaps: [],
          tradeoffs: [],
          value: -actions,
          tie: actions,
          route: %{tree: %{"allocated" => %{index => true}}}
        }
      end

    assert [%{value: -31, status: :gain} | others] = Explore.Improvement.combat_candidates(candidates)
    assert Enum.any?(others, &(&1.status == :unchanged))
  end

  test "the weapon interval alone cannot time a quarterstaff with an unknown speed roll", %{s: s} do
    plan = %{thunder_plan() | "skills" => [hd(thunder_plan()["skills"])]}
    ws = workspace(s, plan) |> equip(s, "main1", staff(1, 100)) |> equip(s, "gloves", item("unique:97"))
    params = %{"attack_ms" => "667", "goal" => "sustain"}
    assert {:ok, fight} = Explore.combat(s, ws, :current, "1", :equipped, params)
    refute fight.right.accountable
    assert Enum.any?(fight.right.issues, &String.contains?(&1, "speed roll"))
    assert {:error, :combat_speed} = CombatGoal.prepare(save(ws, s, params), :current, "1")
  end

  test "a different quarterstaff or an unknown speed roll cannot inherit a saved interval", %{s: s} do
    plan = %{thunder_plan() | "skills" => [hd(thunder_plan()["skills"])]}

    ws =
      workspace(s, plan)
      |> equip(s, "main1", staff(1, 100))
      |> equip(s, "gloves", item("unique:97", %{"attack_speed" => 4}))

    ws = ws |> spare(s, "gloves", item("unique:97")) |> spare(s, "main1", staff(1, 110))
    ws = save(ws, s, %{"attack_ms" => "667", "goal" => "sustain"})
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    assert spec.baseline.value > 0
    assert spec.baseline.actions == 28
    assert {:ok, results} = Explore.improve(s, ws, :current, "1", %{@settings | refunds: 0})
    assert results.options == []
  end

  test "Improve refits equal-cost Titan branches and replays the saved quarterstaff attack", %{s: s} do
    alias Yap.Explore.CharacterPlan
    alias Yap.Explore.CharacterPlan.Draft
    {:ok, base} = Draft.open(s, "Warrior")
    draft = %{base | ascendancy: "Warrior1", style: "melee", synergy: :falling_thunder}
    {:ok, results} = CharacterPlan.plan(s, draft)
    target = Enum.find(results.choices, &(&1.direction[:sequence] == {:falling_thunder, :power}))

    params = %{
      "attack" => "SkillGemFallingThunder",
      "scenario" => "boss",
      "goal" => "sustain",
      "resources" => "limited"
    }

    staff = item(target.equipment.ids["main1"])
    ws = workspace(s, target.plan) |> equip(s, "main1", staff) |> save(s, params)
    assert {:error, :combat_damage} = CombatGoal.prepare(ws, :current, "1")
    measured = Map.put(staff, "damage", %{"physical" => %{"min" => 100, "max" => 200}})
    ws = ws |> equip(s, "main1", measured) |> save(s, params)
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    assert spec.mechanic == :thunder
    assert spec.prices.attack_damage > spec.prices.lightning_damage
    assert spec.prices.lightning_as_cold > 0
    assert spec.prices.mana_cost_efficiency > 0
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", :equipped, params)
    assert report.right.output.charged > 0
    assert report.left.output.charged == 0
    assert report.right.accountable
    opts = %{@settings | equipment: :passives, refunds: 8}
    assert {:ok, result} = Explore.improve(s, ws, :current, "1", opts)
    assert result.checked > 0 and result.replayed > 0
    assert [%{route: best} | _] = result.options
    assert best.delta.totals.added == best.delta.totals.refunded
    assert (best.delta.totals.refunded + best.delta.totals.changed) in 1..8
    assert Target.score(best) > spec.baseline.value
    assert {:ok, refit} = Explore.replacement(s, ws, best)
    assert Target.result(refit) == Target.result(best)
  end

  test "Improve replays owned weapons, checks the exact private copy, and offers no unsupported swap", %{s: s, tree: t} do
    ws = monk(s, t) |> equip(s, "main1", measured_dagger(physical: {25, 100}))
    assert {:error, :combat_missing} = Explore.improve(s, ws, :current, "1", @settings)

    ws =
      ws
      |> spare(s, "main1", measured_dagger(physical: {200, 300}))
      |> spare(s, "main1", item(dagger()))
      |> save(s, @inputs)

    assert {:ok, result} = Explore.improve(s, ws, :current, "1", @settings)
    assert result.replayed > 0
    assert result.baseline.kind == :blades
    assert %{route: route} = Enum.find(result.options, &(&1.kind == :equipment))
    assert Target.result(route).before == result.baseline
    assert Target.score(route) > result.baseline.value
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", route, %{})
    assert report.left.output.sustain == result.baseline.value
    assert report.right.output.sustain == Target.score(route)
    assert {:ok, id} = Explore.apply_route(s, ws, route, {:copy, "Monk with new dagger"})
    assert {:ok, copy} = Explore.open(s, id)
    refute copy.slots["main1"] == ws.slots["main1"] and copy.slots["off1"] == nil
    assert {:ok, original} = Explore.open(s, ws.plan["id"])
    assert original.slots == ws.slots
    assert {:error, :stale} = Explore.improve(s, ws, :current, "1", @settings)

    assert {:ok, %{options: []}} =
             Explore.improve(s, original, :current, "1", %{@settings | refunds: 0, minimum_life: 999_999})
  end

  test "Spirit Walker survival protects the companion setup and all sets", %{s: s} do
    ws =
      workspace(s, spirit_walker())
      |> spare(s, "ring1", item(ring(), %{"life" => 100}))
      |> save(s, %{"goal" => "survival"})

    assert {:ok, result} = Explore.improve(s, ws, :current, "1", @settings)
    assert [%{route: best} | _] = result.options
    assert Target.score(best) > result.baseline.value
    assert Target.result(best).after.sustain == nil
    assert best.tree["allocated"]["39887"]
    assert {:ok, x} = Explore.combat(s, ws, :current, "1", best, %{})
    assert x.right.defence.max_hit == Target.score(best)
  end

  @tag timeout: 120_000
  test "Assassin uses fitted swaps, passives, and the same poison encounter when the gloves are hypothetical", %{s: s} do
    ws =
      workspace(s)
      |> change(s, {:viper_level, 15})
      |> equip(s, "main1", measured_dagger(physical: {15, 20}, fire: {120, 180}))
      |> save(s, %{"goal" => "opening"})

    assert {:ok, result} = Explore.improve(s, ws, :current, "1", %{@settings | equipment: :upgrades})
    assert %{route: item} = Enum.find(result.options, &(&1.kind == :upgrade))
    assert Enum.any?(item.trial.swaps, &(&1.item == "unique:97"))
    refute item.trial.copy?
    assert {:ok, x} = Explore.combat(s, ws, :current, "1", item, %{})
    assert x.right.output.opening == Target.score(item)
    assert x.right.output.opening > x.left.output.opening
    assert Enum.any?(result.options, &(&1.kind == :passives))
    assert {:ok, ws} = Explore.open(s, ws.plan["id"])
    refute ws.slots["gloves"]
  end

  test "a socket recommendation can combine with a dagger and creates a copy without touching the source", %{
    s: s,
    tree: t
  } do
    ws =
      monk(s, t)
      |> equip(s, "main1", measured_dagger(physical: {25, 100}))
      |> spare(s, "main1", measured_dagger(physical: {50, 200}))
      |> save(s, @inputs)

    settings = Map.put(@settings, :supports, true)
    assert {:ok, result} = Explore.improve(s, ws, :current, "1", settings)
    assert result.supports > 0
    assert %{route: route, comparison: changes} = Enum.find(result.options, &(&1.kind == :support))
    assert route.trial.support.id in ["SupportGemHeft", "SupportGemBrutalityTwo"]
    assert route.trial.support.skill == "SkillGemWhirlingBlades"
    assert route.trial.swaps != []
    assert {:without_support, base} = List.keyfind(changes, :without_support, 0)
    assert base.value < Target.score(route)
    assert {:ok, x} = Explore.combat(s, ws, :current, "1", route, %{})
    assert x.right.output.sustain == Target.score(route)
    assert {:error, :invalid} = Explore.apply_route(s, ws, route, :replace)
    assert {:ok, id} = Explore.apply_route(s, ws, route, {:copy, "Try a socket"})
    assert {:ok, copy} = Explore.open(s, id)
    assert hd(copy.plan["skills"])["supports"] == [route.trial.support.id]
    assert List.last(copy.plan["skills"]) == List.last(ws.plan["skills"])
    assert {:ok, original} = Explore.open(s, ws.plan["id"])
    assert original.plan["skills"] == ws.plan["skills"]
    assert original.slots == ws.slots
    assert {:ok, plain} = Explore.improve(s, original, :current, "1", @settings)
    refute Enum.any?(plain.options, &(&1.kind == :support))
  end

  test "poison support search respects families and uses only one open socket", %{s: s} do
    ws =
      workspace(s)
      |> change(s, {:viper_level, 15})
      |> equip(s, "main1", measured_dagger(physical: {100, 200}))
      |> save(s, %{"goal" => "sustain"})

    params = Map.merge(@settings, %{refunds: 0, supports: true})
    assert {:ok, result} = Explore.improve(s, ws, :current, "1", params)
    assert [%{kind: :support, route: route}] = result.options
    assert route.trial.support.id not in ["SupportGemDeadlyPoison", "SupportGemDeadlyPoisonTwo"]
    assert route.trial.support.tier in 1..5
    assert {:ok, id} = Explore.apply_route(s, ws, route, {:copy, "Another support"})
    assert {:ok, copy} = Explore.open(s, id)
    assert hd(copy.plan["skills"])["supports"] == ["SupportGemDeadlyPoisonTwo", route.trial.support.id]
    assert Target.score(route) > result.baseline.value
  end

  test "a two-socket gain cannot hide a support that conflicts with Lethal Venom", %{s: s} do
    links =
      ~w(SupportGemDeadlyPoisonTwo SupportGemSwiftAfflictionTwo SupportGemHeft SupportGemInspirationTwo SupportGemPrimalArmamentTwo)

    for {passives, stacks?} <- [{~w(42596 22050), false}, {~w(42596), true}] do
      plan = put_in(shadow(passives), ["skills", Access.at(0), "supports"], links)

      ws =
        workspace(s, plan)
        |> change(s, {:viper_level, 15})
        |> equip(s, "main1", measured_dagger(physical: {10, 20}, chaos: {120, 180}))
        |> save(s, %{
          "goal" => "sustain",
          "attack_ms" => "450",
          "resources" => "limited",
          "mana" => "140",
          "regen" => "10"
        })

      params = Map.merge(@settings, %{equipment: :passives, refunds: 0, supports: :refit})
      assert {:ok, result} = Explore.improve(s, ws, :current, "1", params)
      assert [%{kind: :support, route: route}] = result.options
      assert Enum.any?(route.trial.support.additions, &(&1.id == "SupportGemComorbidity")) == stacks?
      assert Target.score(route) > result.baseline.value
      assert {:ok, id} = Explore.apply_route(s, ws, route, {:copy, "Keep Ascendancy"})
      assert {:ok, copy} = Explore.open(s, id)
      assert copy.plan["allocated"] == plan["allocated"]
      assert "SupportGemComorbidity" in hd(copy.plan["skills"])["supports"] == stacks?
      assert {:ok, original} = Explore.open(s, plan["id"])
      assert original.plan["skills"] == plan["skills"]
    end
  end

  test "a saved formation reprices individual allies and rejects unknown or removed members", %{s: s} do
    inputs = %{
      "goal" => "combined",
      "wolves_base" => "110",
      "beast_base" => "65",
      "spirit" => "200",
      "beast_spirit" => "40"
    }

    ws = workspace(s, spirit_walker())
    partial = save(ws, s, Map.delete(inputs, "beast_base"))
    assert {:error, :combat_allies} = CombatGoal.prepare(partial, :current, "1")
    unfunded = save(partial, s, %{inputs | "spirit" => "1"})
    assert {:error, :combat_allies} = CombatGoal.prepare(unfunded, :current, "1")
    observed = save(unfunded, s, Map.put(inputs, "ally", "1234"))
    assert {:error, :combat_allies} = CombatGoal.prepare(observed, :current, "1")
    ws = save(observed, s, inputs)
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    assert spec.baseline.player == 0
    assert spec.baseline.reservation.allowance == 200
    assert spec.baseline.reservation.spent in 41..200
    assert spec.baseline.value > 0
    assert spec.prices.companion_damage > 0 and spec.prices.minion_speed > 0
    assert {:ok, x} = Explore.combat(s, ws, :current, "1", :equipped, Map.put(inputs, "recommend", "true"))
    assert_in_delta spec.baseline.value, x.right.output.breakdown.total.sustain, 0.0001
    assert Enum.all?(x.recommendations, &(&1.best.combined > 0))
    assert {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
    report = Calculations.evaluate(input)
    assert CombatGoal.measure(spec, input, report) == spec.baseline
    # A proposal losing Spirit cannot fund itself with a stale amount.
    reduced = put_in(spec.supply.flat, spec.supply.flat + 180)
    assert %{status: :combat_allies} = CombatGoal.measure(reduced, input, report)
    altered = %{spec | rows: Enum.take(spec.rows, 1)}
    assert %{status: :combat_attack} = CombatGoal.measure(altered, input, report)

    assert {:ok, result} = Explore.improve(s, ws, :current, "1", %{@settings | equipment: :passives})
    assert result.baseline == spec.baseline

    for option <- result.options do
      assert Target.score(option.route) > spec.baseline.value
    end
  end

  test "replay and privately copy two ally links with no player attack", %{s: s} do
    inputs = %{
      "goal" => "combined",
      "wolves_base" => "110",
      "beast_base" => "65",
      "spirit" => "200",
      "beast_spirit" => "40"
    }

    ws = workspace(s, spirit_walker()) |> save(s, inputs)
    settings = Map.merge(@settings, %{equipment: :passives, refunds: 0, supports: :refit})

    assert {:ok, %{options: [%{kind: :support, route: route, steps: steps}]}} =
             Explore.improve(s, ws, :current, "1", settings)

    assert route.trial.support.skill == "SkillGemWolfPack"
    assert length(route.trial.support.additions) == 2
    assert [%{result: intermediate}, %{result: :final}] = steps
    assert %{before: original, after: measured} = Target.result(route)
    assert measured.value > intermediate.value and intermediate.value > original.value
    assert measured.reservation == original.reservation
    assert {:ok, comparison} = Explore.combat(s, ws, :current, "1", route, %{})
    assert_in_delta comparison.left.output.breakdown.total.sustain, original.value, 0.001
    assert_in_delta comparison.right.output.breakdown.total.sustain, measured.value, 0.001
    assert {:ok, id} = Explore.apply_route(s, ws, route, {:copy, "Wolf Pack"})
    assert {:ok, saved} = Explore.open(s, id)
    assert length(hd(saved.plan["skills"])["supports"]) == 2
    assert {:ok, unchanged} = Explore.open(s, ws.plan["id"])
    assert hd(unchanged.plan["skills"])["supports"] == []
  end

  test "a measured party rate rules out both direct and charged combined rotations", %{s: s} do
    plan = thunder_plan()
    wolf = hd(spirit_walker()["skills"])
    ws = workspace(s, %{plan | "skills" => plan["skills"] ++ [wolf]}) |> equip(s, "main1", staff(1, 100))

    params = %{
      "attack" => "SkillGemFallingThunder",
      "goal" => "combined",
      "spirit" => "250",
      "wolves_base" => "100",
      "recommend" => "true"
    }

    assert {:ok, measured} = Explore.combat(s, ws, :current, "1", :equipped, Map.put(params, "ally", "12000"))
    assert measured.right.output.breakdown.override
    assert measured.left.output.breakdown.override
    assert Enum.all?(measured.recommendations, &is_nil(&1.best))
    assert {:ok, model} = Explore.combat(s, ws, :current, "1", :equipped, params)
    assert Enum.all?(model.recommendations, &(&1.best.combined > 0))
    refute Enum.any?(model.notes, &String.contains?(&1, "Only player damage"))
  end

  test "changing level rechecks the Spirit supplied by gear even when the pack keeps its rank", %{s: s} do
    plan = %{shadow([]) | "skills" => [hd(spirit_walker()["skills"])]}
    body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"spirit" => 40})
    body = Map.put(body, "required_level", 95)
    inputs = %{"goal" => "combined", "wolves_base" => "100", "spirit" => "60"}

    ws =
      workspace(s, plan)
      |> change(s, {:level, 95})
      |> equip(s, "body", body)
      |> save(s, inputs)

    assert {:ok, _} = CombatGoal.prepare(ws, :current, "1")
    assert {:error, :combat_allies} = CombatGoal.prepare(ws, :current, "1", 90)
    funded = save(ws, s, %{inputs | "spirit" => "100"})
    assert {:ok, spec} = CombatGoal.prepare(funded, :current, "1", 90)
    assert spec.baseline.inputs["spirit"] == "60"
  end

  test "a survival upgrade keeps its own Spirit budget in the side-by-side replay", %{s: s} do
    plan = %{shadow([]) | "skills" => [hd(spirit_walker()["skills"])]}

    body = fn hp, spirit ->
      item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{
        "life" => hp,
        "spirit" => spirit,
        "str" => 0,
        "shield" => 20
      })
    end

    ws =
      workspace(s, plan)
      |> equip(s, "body", body.(10, 40))
      |> spare(s, "body", body.(100, 0))
      |> save(s, %{"goal" => "survival", "wolves_base" => "100", "spirit" => "60"})

    assert {:ok, %{options: [%{route: best} | _]}} = Explore.improve(s, ws, :current, "1", %{@settings | refunds: 0})
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", best, %{})
    assert report.left.output.breakdown.formation.total.total > 0
    assert report.right.output.breakdown.formation.budget.allowance == 20
    assert report.right.output.breakdown.formation.budget.blocked
    refute report.right.output.breakdown.formation.total
  end

  test "a combined goal binds base hits to the original rank and beast cost to its efficiency", %{s: s} do
    inputs = %{
      "goal" => "combined",
      "wolves_base" => "110",
      "beast_base" => "65",
      "spirit" => "88",
      "beast_spirit" => "40"
    }

    plan = spirit_walker()
    ws = workspace(s, plan) |> save(s, inputs)
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    assert spec.baseline.reservation.spent == 77
    assert {:ok, _} = CombatGoal.prepare(ws, :current, "1", 100)

    # Replacing Easy Going removes companion efficiency. Wolf Pack alone
    # now costs 47 Spirit. The original 40 Spirit price is stale too.
    next = update_in(plan["allocated"], &(&1 |> Map.delete("10315") |> Map.put("46386", true)))
    {:ok, tree} = Trees.fetch(plan["revision"])
    assert {:ok, _} = Plan.validate(tree, next)
    assert {:ok, input} = Calculations.prepare_saved(%{ws | plan: next}, :current, "1")
    assert %{status: :combat_allies} = CombatGoal.measure(spec, input, Calculations.evaluate(input))
    assert {:error, :combat_allies} = CombatGoal.prepare(ws, :current, "1", 65)
  end

  test "a sceptre with an unknown Spirit roll cannot fund a swap twice", %{s: s} do
    plan = spirit_walker()
    mark = %{"id" => "SkillGemSnipersMark", "set" => "all", "supports" => []}
    first = item("unique:443", %{"all" => 12, "marked_companion_damage" => 50})
    second = item("unique:443", %{"all" => 12, "marked_companion_damage" => 100, "spirit" => 150})

    inputs = %{
      "goal" => "combined",
      "wolves_base" => "100",
      "azmerian_base" => "80",
      "beast_base" => "60",
      "spirit" => "250",
      "beast_spirit" => "185",
      "marked_seconds" => "30"
    }

    ws =
      workspace(s, %{plan | "skills" => plan["skills"] ++ [mark]})
      |> equip(s, "body", item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 5}))
      |> equip(s, "main1", first)
      |> save(s, inputs)

    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    assert Enum.any?(spec.baseline.members, &(&1.id == :azmerian))
    assert {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
    assert CombatGoal.measure(spec, input, Calculations.evaluate(input)) == spec.baseline
    gear = Explore.equipment(ws, "1")
    assert {:ok, next} = Calculations.with_equipment(input, put_in(gear.items["main1"], second))
    assert %{status: :combat_allies} = CombatGoal.measure(spec, next, Calculations.evaluate(next))
  end

  test "a granted ally cannot carry a measured hit to a different source or level", %{s: s, tree: tree} do
    plan =
      Map.merge(Plan.new(tree, "Duelist", false), %{
        "ascendancy" => "Duelist2",
        "allocated" => %{"15395" => true, "52006" => true},
        "gem_revision" => shadow()["gem_revision"],
        "skills" => [%{"id" => "SkillGemWarBanner", "supports" => [], "set" => "all"}]
      })

    ws = %{workspace(s, plan) | squire_skill: "SkillGemWhirlingAssault"}

    {:ok, data} =
      Explore.CombatProfile.change(ws, :current, "1", %{"goal" => "combined", "squire_base" => "100", "spirit" => "200"})

    ws = put_in(ws.goals.data, data)
    assert {:ok, _} = CombatGoal.prepare(ws, :current, "1")
    knight = ws

    wolf = hd(spirit_walker()["skills"])
    mark = %{"id" => "SkillGemSnipersMark", "set" => "all", "supports" => []}
    first = item("unique:443", %{"all" => 12, "spirit" => 150, "marked_companion_damage" => 50})
    second = put_in(first["rolls"]["marked_companion_damage"], 100)

    ws =
      workspace(s, %{shadow([]) | "skills" => [wolf, mark]})
      |> equip(s, "body", item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 5}))
      |> equip(s, "main1", first)
      |> save(s, %{
        "goal" => "combined",
        "wolves_base" => "100",
        "azmerian_base" => "80",
        "spirit" => "250",
        "marked_seconds" => "30"
      })

    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    assert Enum.any?(spec.baseline.members, &(&1.id == :azmerian))
    assert {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
    gear = Explore.equipment(ws, "1")
    assert {:ok, next} = Calculations.with_equipment(input, put_in(gear.items["main1"], second))
    assert %{status: :combat_allies} = CombatGoal.measure(spec, next, Calculations.evaluate(next))
    assert {:error, :combat_allies} = CombatGoal.prepare(knight, :current, "1", 65)

    # A second physical copy with identical entered rolls can still
    # grant a different Wolf level.
    ws = spare(ws, s, "main1", first)
    [other] = Map.keys(ws.items) -- Map.values(ws.slots)
    trial = Explore.Trial.swap(ws, %{slot: "main1", instance: other})
    assert {:ok, next} = Calculations.prepare_saved(trial, :current, "1")
    assert %{status: :combat_allies} = CombatGoal.measure(spec, next, Calculations.evaluate(next))
  end

  test "a swap losing Spirit shows the adjusted allowance even when it cannot fund the pack", %{s: s} do
    wolf = hd(spirit_walker()["skills"])
    body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"life" => 10, "spirit" => 40})
    spare = item("unique:283", %{"spirit" => 10, "life" => 100})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :combat, level: 90, campaign: 24}

    ws =
      workspace(s, %{shadow([]) | "skills" => [wolf]})
      |> equip(s, "boots", item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 90}))
      |> equip(s, "body", body)
      |> spare(s, "body", spare)
      |> save(s, %{"goal" => "combined", "wolves_base" => "100", "spirit" => "60"})

    {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    assert {:ok, %{rows: rows}} = Explore.compare_item(s, ws, :current, "1", :two, :fostering, "1-body")
    route = hd(rows.direct.options).route
    assert Target.result(route).after.status == :combat_allies
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", route, %{})
    assert %{"other_spirit" => "30", "other_wolves_base" => "100"} = Explore.Combat.inputs(report)
    assert report.right.output.breakdown.formation.budget.blocked
    refute report.right.output.breakdown.total
  end

  test "a lost dagger keeps independently measured wolves and no combined score", %{s: s} do
    wolf = hd(spirit_walker()["skills"])
    dagger = Map.put(measured_dagger(physical: {20, 50}), "rolls", %{"spirit" => 0})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :combat, level: 90, campaign: 24}

    ws =
      workspace(s, update_in(shadow([])["skills"], &(&1 ++ [wolf])))
      |> change(s, {:viper_level, 20})
      |> equip(s, "main1", dagger)
      |> save(s, %{"goal" => "combined", "attack" => "SkillGemViperStrike", "wolves_base" => "100", "spirit" => "250"})

    {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    assert {:ok, %{rows: rows}} = Explore.compare_item(s, ws, :current, "1", :necrotic, :splinter, "1-main1")
    route = hd(rows.direct.options).route
    assert Target.result(route).after.status == :combat_attack
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", route, %{})
    assert %{"other_wolves_base" => "100"} = Explore.Combat.inputs(report)
    assert report.right.output.breakdown.formation.total.total > 0
    refute Yap.Calculations.Combat.Allies.combined(report.right)
  end

  test "a direct swap to a different Effigy cannot reuse the original wolf's measured hit", %{s: s} do
    wolf = hd(spirit_walker()["skills"])
    mark = %{"id" => "SkillGemSnipersMark", "set" => "all", "supports" => []}
    first = item("unique:443", %{"all" => 12, "spirit" => 150, "marked_companion_damage" => 50})
    second = put_in(first["rolls"]["marked_companion_damage"], 100)
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :combat, level: 90, campaign: 24}

    ws =
      workspace(s, %{shadow([]) | "skills" => [wolf, mark]})
      |> equip(s, "body", item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 5}))
      |> equip(s, "main1", first)
      |> spare(s, "main1", second)
      |> save(s, %{
        "goal" => "combined",
        "wolves_base" => "100",
        "azmerian_base" => "80",
        "spirit" => "250",
        "marked_seconds" => "30"
      })

    {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    assert {:ok, %{rows: rows}} = Explore.compare_item(s, ws, :current, "1", :two, :effigy, "2-main1")
    route = hd(rows.direct.options).route
    assert Target.result(route).after.status == :combat_allies
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", route, %{})
    inputs = Explore.Combat.inputs(report)
    assert inputs["azmerian_base"] == "80"
    assert inputs["other_azmerian_base"] == "0"
    assert inputs["other_spirit"] == "250"
    assert inputs["other_wolves_base"] == "100"
    assert inputs["other_marked_seconds"] == "30"
    refute report.right.output.breakdown.formation.budget.blocked
    assert report.right.output.breakdown.formation.total.total > 0
    refute report.right.output.breakdown.formation.complete
    refute Yap.Calculations.Combat.Allies.combined(report.right)
  end

  test "changing only an ally grant keeps a funded player attack measurable", %{s: s} do
    wolf = hd(spirit_walker()["skills"])

    dagger =
      Map.put(measured_dagger(physical: {25, 100}), "rolls", %{"str" => 0, "dex" => 0, "int" => 0, "spirit" => 0})

    effigy = item("unique:443", %{"all" => 12, "spirit" => 150, "marked_companion_damage" => 50})

    ws =
      workspace(s, update_in(shadow([])["skills"], &(&1 ++ [wolf])))
      |> change(s, {:viper_level, 20})
      |> equip(s, "body", item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 5}))
      |> equip(s, "main1", dagger)
      |> equip(s, "off1", effigy)
      |> spare(s, "off1", effigy)
      |> save(s, %{
        "goal" => "sustain",
        "attack" => "SkillGemViperStrike",
        "attack_ms" => "500",
        "resources" => "limited",
        "mana" => "1000",
        "regen" => "500",
        "wolves_base" => "100",
        "azmerian_base" => "80",
        "spirit" => "250"
      })

    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    [other] = Map.keys(ws.items) -- Map.values(ws.slots)
    trial = Explore.Trial.swap(ws, %{slot: "off1", instance: other})
    assert {:ok, input} = Calculations.prepare_saved(trial, :current, "1")
    assert %{status: :known} = result = CombatGoal.measure(spec, input, Calculations.evaluate(input))
    assert result.value == spec.baseline.value
    assert result.inputs["spirit"] == "250"
    assert result.inputs["wolves_base"] == "100"
    refute Map.has_key?(result.inputs, "azmerian_base")
  end

  test "an unpriced grant in the stash leaves valid dagger upgrades available", %{s: s} do
    wolf = hd(spirit_walker()["skills"])

    dagger = fn amount, life ->
      measured_dagger(physical: {amount, amount})
      |> Map.put("rolls", %{"life" => life, "str" => 0, "int" => 0, "dex" => 0, "spirit" => 0})
    end

    ws =
      workspace(s, update_in(shadow([])["skills"], &(&1 ++ [wolf])))
      |> change(s, {:viper_level, 20})
      |> equip(
        s,
        "body",
        item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 5, "str" => 0, "life" => 0})
      )
      |> equip(s, "main1", dagger.(50, 0))
      |> change(s, {:save, nil, dagger.(30, 20), "main2", :current, "2"})
      |> spare(s, "main1", dagger.(100, 0))
      |> spare(s, "main1", dagger.(200, 0))
      |> save(s, %{"goal" => "combined", "wolves_base" => "100", "spirit" => "250", "attack_ms" => "500"})

    settings = %{@settings | refunds: 0, minimum_life: 1240}
    assert {:ok, %{options: [%{route: best}]}} = Explore.improve(s, ws, :current, "1", settings)
    effigy = item("unique:443", %{"all" => 12, "spirit" => 150, "marked_companion_damage" => 80})
    more = spare(ws, s, "off1", effigy)
    assert {:ok, %{options: [%{route: still_best}]}} = Explore.improve(s, more, :current, "1", settings)
    assert Target.score(best) == Target.score(still_best)
    assert still_best.trial.swaps == best.trial.swaps
    assert {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
    gear = Explore.equipment(ws, "1")
    assert {:ok, proposed} = Calculations.with_equipment(input, put_in(gear.items["off1"], effigy))
    swap = %{slot: "off1", resolved: proposed.equipment.items["off1"]}
    assert Explore.Upgrades.equip(%{"1" => input}, [swap])["1"].scaling == proposed.scaling
  end

  test "a shared upgrade must still fund saved allies on the other weapon set", %{s: s} do
    wolf = Map.put(hd(spirit_walker()["skills"]), "set", "2")
    plan = %{shadow([]) | "skills" => [wolf]}

    body = fn hp, spirit ->
      item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"life" => hp, "spirit" => spirit, "str" => 0})
    end

    ws =
      workspace(s, plan)
      |> equip(s, "body", body.(10, 20))
      |> spare(s, "body", body.(100, 0))
      |> spare(s, "body", body.(50, 20))

    settings = %{@settings | primary: :life, refunds: 0}
    assert {:ok, %{options: [%{route: best}]}} = Explore.improve(s, ws, :current, "1", settings)
    params = %{"goal" => "combined", "wolves_base" => "100", "spirit" => "60"}
    assert {:ok, saved} = Explore.save_combat(s, ws, :current, "2", params)
    assert {:ok, _} = CombatGoal.prepare(saved, :current, "2")
    assert {:ok, result} = Explore.improve(s, saved, :current, "1", settings)
    assert [%{route: safe}] = result.options
    assert Target.score(best) - Target.score(safe) == 50
    assert result.blocked[{:combat, "2"}] > 0
  end

  test "a paid summon can miss its contact window and gain a first attack through speed", %{s: s} do
    wolf = hd(spirit_walker()["skills"])
    ws = workspace(s, %{shadow([]) | "skills" => [wolf]})

    params = %{
      "spirit" => "80",
      "goal" => "combined",
      "wolves_base" => "110",
      "wolves_ms" => "1100",
      "wolves_seconds" => "1"
    }

    ws = save(ws, s, params)
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
    assert spec.baseline.value == 0
    settings = Map.merge(@settings, %{equipment: :passives, refunds: 0, supports: :refit})
    assert {:ok, result} = Explore.improve(s, ws, :current, "1", settings)
    assert [%{kind: :support, route: route}] = result.options
    assert Target.score(route) > 0
    assert Enum.any?(route.trial.support.additions, &(&1.id == "SupportGemMartialTempoTwo"))
  end

  test "a Spirit change keeps outside sources and reprices only verified changes" do
    alias Yap.Calculations.Combat.Reservations
    base = %{flat: 20, factor: 100, divisor: 100, blocked: false, excluded: false}
    assert Reservations.allowance(123, base, base) == 123
    assert Reservations.allowance(123, base, %{base | flat: 0}) == 103
    assert Reservations.allowance(123, base, %{base | divisor: 200}) == 61
    assert Reservations.allowance(123, base, %{base | factor: 150}) == 184
    assert Reservations.allowance(123, base, %{base | excluded: true}) == :unknown
    assert Reservations.allowance(123, base, %{base | blocked: true}) == 0
  end

  test "a fully linked attack can change two priced gems without removing a speed or rank support", %{s: s} do
    fixed = ~w(SupportGemMartialTempoTwo SupportGemChaosMastery)
    links = fixed ++ ~w(SupportGemDeadlyPoison SupportGemPrimalArmament SupportGemSwiftAffliction)
    plan = put_in(shadow(), ["skills", Access.at(0), "supports"], links)

    ws =
      workspace(s, plan)
      |> change(s, {:viper_level, 15})
      |> equip(s, "main1", measured_dagger(physical: {100, 200}))
      |> save(s, %{"goal" => "sustain", "attack_ms" => "450"})

    params = Map.merge(@settings, %{refunds: 0, supports: true})
    assert {:ok, %{supports: 0, options: []}} = Explore.improve(s, ws, :current, "1", params)
    assert {:ok, result} = Explore.improve(s, ws, :current, "1", %{params | supports: :refit})
    assert [%{kind: :support, route: route, steps: steps}] = result.options
    assert %{additions: [_, _], removed: [_, _], set: "all"} = support = route.trial.support
    assert Enum.all?(support.removed, &(&1.id in links and &1.id not in fixed))
    assert [%{result: first}, %{result: :final}] = steps
    assert first.value >= result.baseline.value and first.value <= Target.score(route)
    assert {:ok, replay} = Explore.combat(s, ws, :current, "1", route, %{})
    assert replay.right.output.sustain == Target.score(route)
    assert {:error, :invalid} = Explore.apply_route(s, ws, route, :replace)
    assert {:ok, id} = Explore.apply_route(s, ws, route, {:copy, "Socket pair"})
    assert {:ok, copy} = Explore.open(s, id)
    assert [%{"supports" => updated, "set" => "all"}] = copy.plan["skills"]
    assert length(updated) == 5 and fixed -- updated == []
    assert Enum.sort(updated -- links) == Enum.sort(Enum.map(support.additions, & &1.id))
    assert {:ok, original} = Explore.open(s, ws.plan["id"])
    assert original.plan["skills"] == plan["skills"]
  end

  test "when an item and passive are codependent only their joint step is recommended" do
    alias Yap.Explore.Improvement.Steps
    moves = ["main1", :tree, {:add, "id", "Support"}]
    socket = List.last(moves)
    states = [{[socket], %{value: 23}}, {["main1", :tree], %{value: 25}}]

    assert [%{moves: ["main1", :tree], result: %{value: 25}}, %{moves: [^socket], result: :final}] =
             Steps.rank(states, moves)

    assert [%{moves: ^moves, result: :final}] = Steps.rank([], moves)
  end

  test "rebuilding the Monk retains the verified Herald provider and respects its exclusion", %{s: s, tree: t} do
    ws = monk(s, t) |> equip(s, "main1", measured_dagger(physical: {25, 100})) |> save(s, @inputs)
    goal = %Objective{primary: :combat, kind: :tree, ascendancy: "Monk3", origin: :class, level: 90, campaign: 24}
    assert {:ok, %{routes: routes}} = Explore.routes(s, ws, :current, goal)

    for route <- routes do
      assert route.tree["allocated"]["34817"]
      assert Target.result(route).after.peak > 0
    end

    assert {:error, :combat_attack} = Explore.routes(s, ws, :current, %{goal | excluded: MapSet.new(["34817"])})
    assert {:ok, ws} = Explore.open(s, ws.plan["id"])
    refute ws.goals.data["pins"]
  end

  test "Deadeye routes reproduce the winning direct opening both inside and outside vortex range", %{
    s: s,
    tree: t
  } do
    skills = [%{"id" => "SkillGemIceShot", "set" => "1", "supports" => []}]
    bow = Map.put(measured_dagger(physical: {100, 100}, fire: {200, 200}), "item", "unique:470")

    plan =
      Map.merge(Plan.new(t, "Ranger", false), %{
        "ascendancy" => "Ranger1",
        "skills" => skills,
        "gem_revision" => shadow()["gem_revision"]
      })

    ws =
      workspace(s, plan)
      |> equip(s, "boots", item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100}))
      |> equip(s, "main1", bow)

    params = %{"goal" => "opening", "scenario" => "packs", "vortex" => "20", "copies" => "7", "distance" => "7"}
    ws = save(ws, s, params)
    goal = %Objective{primary: :combat, kind: :tree, ascendancy: "Ranger1", level: 90, campaign: 24}
    assert {:ok, %{routes: [route | _]}} = Explore.routes(s, ws, :current, goal)
    assert Target.result(route).after.kind == :direct
    assert {:ok, r} = Explore.combat(s, ws, :current, "1", route, %{})
    assert r.left.output.opening == Target.result(route).before.value
    assert r.right.output.opening == Target.score(route)
    assert r.right.output.setup == 0
    ws = save(ws, s, %{params | "distance" => "5"})
    assert {:ok, %{routes: [near | _]}} = Explore.routes(s, ws, :current, goal)
    assert {:ok, y} = Explore.combat(s, ws, :current, "1", near, %{})
    assert y.right.output.opening == Target.score(near)
    assert y.left.output.opening == Target.result(near).before.value
    assert Target.result(near).after.kind == :direct
    assert y.right.output.interceptions == 0
    assert y.right.output.opening == r.right.output.opening
  end

  defp milestone_assassin(s) do
    plan = shadow()
    stage = Map.take(plan, ~w(allocated ascendancy skills)) |> Map.put("title", "Act 4")

    workspace(s, Map.put(plan, "milestones", [stage]))
    |> change(s, {:viper_level, 15})
    |> equip(s, "main1", measured_dagger(physical: {15, 20}, fire: {120, 180}))
  end

  test "an available socket gain precedes a hypothetical Plaguefinger", %{s: s} do
    ws = milestone_assassin(s) |> save(s, %{"goal" => "opening"})
    options = Map.merge(@settings, %{equipment: :upgrades, refunds: 0, supports: true})
    assert {:ok, result} = Explore.improve(s, ws, :current, "1", options)
    assert [%{kind: :support, route: linked}, %{kind: :upgrade, route: upgrade}] = result.options
    assert linked.trial.copy?
    refute upgrade.trial.copy?
    assert Target.score(upgrade) > Target.score(linked)
  end

  test "replacing from a milestone keeps the selected fight even if a different fight is saved on Current", %{s: s} do
    ws = milestone_assassin(s)
    {:ok, ws} = Explore.save_combat(s, ws, 0, "1", %{"goal" => "opening"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :combat, level: 65, campaign: 24}

    for choice <- [:none, :survival] do
      build = if choice == :none, do: ws, else: save(ws, s, %{"goal" => "survival"})
      assert {:ok, %{routes: [route | _]}} = Explore.routes(s, build, 0, goal)
      assert {:ok, preview} = Explore.confirm_route(s, build, route, :replace)
      assert Target.result(preview) == Target.result(route)
      assert preview.saved_changes["1"].target == route.saved_changes["1"].target
    end
  end

  test "the replan with the other finalist's tree must still meet the damage floor", %{s: s} do
    ws =
      workspace(s, poison_assassin())
      |> change(s, {:viper_level, 18})
      |> equip(s, "main1", measured_dagger(physical: {1, 2}, fire: {180, 230}))
      |> equip(s, "gloves", item("unique:97"))
      |> save(s, %{"goal" => "simple"})

    goal = %Objective{
      ascendancy: "Shadow1",
      kind: :tree,
      primary: :combat,
      level: 90,
      campaign: 24,
      ascendancy_points: 8,
      weights: %{life_percent: 5}
    }

    {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    assert {:ok, %{rows: boss}} = Explore.compare_item(s, ws, :current, "1", :all_hits, :plaguefinger, "1-gloves")
    assert [%{route: alternative} | _] = boss.without_item.options
    assert alternative.tree["allocated"]["12799"]
    result = Target.result(alternative)
    assert result.after.sustain >= result.before.sustain * 0.95

    # The same dagger loses the boss bonus on fresh targets. The other
    # finalist is legal without Plaguefinger but now costs too much damage.
    ws = save(ws, s, %{"goal" => "simple", "scenario" => "packs"})
    assert {:ok, %{rows: packs}} = Explore.compare_item(s, ws, :current, "1", :all_hits, :plaguefinger, "1-gloves")
    assert packs.with_item.options != []
    assert packs.without_item.options == []
    assert packs.without_item.error == :combat_fit
  end

  test "Chaos Inoculation has an explicit, verified survival result above any finite chaos hit", %{s: s} do
    tree = ~w(10364 10382 17248 25557 30555 4059 41029 4203 46034 48736 49046 53960 55342 56349 61403 8569)
    ws = workspace(s, shadow(tree)) |> save(s, %{"goal" => "survival", "type" => "chaos"})
    assert {:ok, %{baseline: result}} = CombatGoal.prepare(ws, :current, "1")
    assert result.max_hit == :immune
    assert result.value > 100_000_000
    assert YapWeb.ExploreLive.Estimates.target_amount(:combat, result) == "Immune"
  end

  test "an empty weight list allows Discover to refit a combat finalist with the opposite equipment", %{s: s, tree: t} do
    ws = milestone_assassin(s) |> save(s, %{"goal" => "opening"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :combat, level: 65, campaign: 24}
    assert {:ok, %{routes: [route | _]}} = Explore.routes(s, ws, :current, goal)
    assert {:ok, refit} = Explore.Routing.refit_comparison(ws, :current, t, goal, "1", route.tree["allocated"])
    assert refit.target == {:combat, "1"}
    assert {:ok, replayed} = Explore.Routing.trial(ws, ws, t, refit)
    assert Target.result(replayed) == Target.result(route)
  end

  test "fast attacks still benefit from verified speed when completing a tree", %{s: s, tree: t} do
    ws =
      monk(s, t)
      |> equip(s, "main1", measured_dagger(physical: {25, 100}))
      |> save(s, %{@inputs | "attack_ms" => "120"})

    goal = %Objective{primary: :combat, kind: :tree, origin: :class, ascendancy: "Monk3", level: 76, campaign: 12}
    assert {:ok, %{routes: [route | _]}} = Explore.routes(s, ws, :current, goal)
    assert String.to_integer(Target.result(route).after.inputs["attack_ms"]) < 100
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", route, %{})
    assert report.right.output.sustain == Target.score(route)
  end

  test "Set III and socket dependencies survive a fresh Duelist tree without editing the saved pins", %{s: s, tree: t} do
    plan =
      Plan.new(t, "Duelist", false)
      |> Map.merge(Map.take(duelist_milestone(), ~w(allocated ascendancy sets)))
      |> Map.put("gem_revision", shadow()["gem_revision"])

    for {socket, set} <- [{"all", "3"}, {"3", "3"}, {"13", "1"}] do
      row = %{"id" => "SkillGemViperStrike", "set" => socket, "supports" => []}
      ws = workspace(s, Map.merge(plan, %{"skills" => [row], "id" => Ecto.UUID.generate()}))
      ws = change(ws, s, {:viper_level, 18})

      {:ok, ws} =
        Explore.change(
          s,
          ws,
          {:save, nil, measured_dagger(physical: {45, 80}, fire: {180, 230}), "main" <> set, :current, set}
        )

      {:ok, ws} = Explore.save_combat(s, ws, :current, set, %{"goal" => "opening"})
      goal = %Objective{primary: :combat, kind: :tree, origin: :class, ascendancy: "Duelist1", level: 76, campaign: 12}
      assert {:ok, %{routes: [route | _]}} = Explore.routes(s, ws, :current, goal, set)
      assert route.tree["allocated"][t.choices["manifold"]]
      assert Target.score(route) > 0
      assert {:error, _} = Explore.routes(s, ws, :current, %{goal | excluded: MapSet.new([t.choices["manifold"]])}, set)
    end
  end

  test "a survival replay stays idle when a life bonus on a weapon also enables Viper Strike", %{s: s} do
    weapon =
      Map.put(measured_dagger(physical: {100, 200}), "rolls", %{
        "str" => 0,
        "dex" => 0,
        "int" => 0,
        "life" => 40,
        "fire" => 0
      })

    ws =
      workspace(s)
      |> change(s, {:viper_level, 15})
      |> spare(s, "main1", weapon)
      |> save(s, %{"goal" => "survival", "type" => "fire", "resources" => "limited", "mana" => "0", "regen" => "0"})

    assert {:ok, %{options: [%{route: route} | _]}} = Explore.improve(s, ws, :current, "1", %{@settings | refunds: 0})
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", route, %{})
    assert report.right.skill == nil
    assert report.right.timeline.stopped == nil
    assert report.right.defence.max_hit == Target.score(route)
    assert {:ok, again} = Explore.combat(s, ws, :current, "1", route, Explore.Combat.inputs(report))
    assert again.right.skill == nil
  end

  test "an unusable proposed weapon preserves the starting encounter, timing and goal", %{s: s} do
    ws = milestone_assassin(s) |> save(s, %{"goal" => "opening", "scenario" => "packs", "attack_ms" => "333"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :combat, level: 90, campaign: 24}
    {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    assert {:ok, %{rows: rows}} = Explore.compare_item(s, ws, :current, "1", :two, :effigy, "1-main1")
    route = hd(rows.direct.options).route
    assert Target.result(route).after.status == :combat_attack
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", route, %{})
    assert report.goal == "opening"
    assert report.scenario == "packs"
    assert report.left.output.opening == Target.result(route).before.value
    assert report.right.skill == nil
    assert Explore.Combat.inputs(report)["attack_ms"] == "333"
  end

  test "a missing Viper Strike level is reported separately from weapon ranges", %{s: s} do
    ws = workspace(s) |> equip(s, "main1", measured_dagger(physical: {25, 50})) |> save(s, %{"goal" => "opening"})
    assert {:error, :combat_viper_level} = CombatGoal.prepare(ws, :current, "1")
    ws = ws |> change(s, {:viper_level, 20}) |> save(s, %{"goal" => "opening"})
    assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1", 22)
    assert spec.baseline.rank_warning =~ "Viper Strike rank 20"
    assert spec.baseline.rank_warning =~ "level 22"
  end

  test "a blank speed roll cannot earn a gain against a known roll on otherwise identical gloves" do
    for {first, other, goal} <- [{%{"attack_speed" => 4}, %{}, "simple"}, {%{}, %{"attack_speed" => 4}, "opening"}] do
      s = user_scope_fixture()

      ws =
        workspace(s, shadow([]))
        |> change(s, {:viper_level, 20})
        |> equip(s, "main1", measured_dagger(physical: {25, 100}, fire: {120, 180}))
        |> equip(s, "gloves", item("unique:97", first))
        |> spare(s, "gloves", item("unique:97", other))
        |> save(s, %{"goal" => goal})

      assert {:ok, result} = Explore.improve(s, ws, :current, "1", %{@settings | refunds: 0})
      assert result.options == []
    end
  end

  test "comparing a missing attack speed roll removes its scaled quiver contribution from both sides" do
    plan = Map.put(shadow([]), "skills", [%{"id" => "SkillGemLightningArrow", "supports" => [], "set" => "all"}])
    bow = measured_dagger(physical: {6, 9}) |> Map.merge(item("unique:214", %{"quiver_effect" => 200}))
    quiver = fn speed -> Map.put(item("base:Metadata/Items/Quivers/FourQuiver8", speed), "required_level", 51) end

    for {left, right} <- [{%{}, %{"attack_speed" => 8}}, {%{"attack_speed" => 8}, %{}}] do
      s = user_scope_fixture()

      ws =
        workspace(s, Map.put(plan, "id", Ecto.UUID.generate()))
        |> equip(s, "main1", bow)
        |> equip(s, "off1", quiver.(left))
        |> save(s, %{"goal" => "sustain", "attack_ms" => "500"})

      assert {:ok, spec} = CombatGoal.prepare(ws, :current, "1")
      changed = equip(ws, s, "off1", quiver.(right))
      assert {:ok, trial} = Calculations.prepare_saved(changed, :current, "1")
      result = CombatGoal.measure(spec, trial, Calculations.evaluate(trial))
      assert result.inputs["attack_ms"] == "500"
      assert result.value == spec.baseline.value
    end
  end

  test "Discover uses the same sustained damage tie-break for fewer actions as Routes", %{s: s} do
    ws =
      workspace(s)
      |> change(s, {:viper_level, 18})
      |> equip(s, "main1", measured_dagger(physical: {25, 100}, fire: {180, 230}))
      |> equip(s, "gloves", item("unique:97"))
      |> save(s, %{"goal" => "simple", "attack_ms" => "5000"})

    goal = %Objective{
      ascendancy: "Shadow1",
      kind: :tree,
      primary: :combat,
      level: 55,
      campaign: 24,
      ascendancy_points: 8,
      weights: %{poison: 8}
    }

    {:ok, ws} = Explore.save_goal(s, ws, :current, goal)
    assert {:ok, %{routes: [best | _]}} = Explore.Routing.search(ws, :current, goal, :equipment, "1", {:reference, ws})
    assert {:ok, %{rows: rows}} = Explore.compare_item(s, ws, :current, "1", :all_hits, :plaguefinger, "1-gloves")
    picked = Target.result(hd(rows.with_item.options).route).after
    assert picked.actions == Target.result(best).after.actions
    assert picked.sustain >= Target.result(best).after.sustain
  end

  test "a saved boss encounter prioritises Reaper's Touch before an ambush", %{s: s} do
    ws = assassin_fight(s, "boss")

    goal = %Objective{
      ascendancy: "Shadow1",
      kind: :tree,
      primary: :combat,
      level: 76,
      campaign: 12,
      ascendancy_points: 3
    }

    assert {:ok, %{routes: [boss | _]}} = Explore.routes(s, ws, :current, goal)
    assert boss.tree["allocated"]["12799"]
    assert boss.tree["allocated"]["42596"]
    refute boss.tree["allocated"]["19530"]
    assert Target.result(boss).after.scenario == "boss"
  end

  test "a combat route considers on-kill branches only for pack encounters", %{s: s} do
    ws = assassin_fight(s, "packs")

    goal = %Objective{
      ascendancy: "Shadow1",
      kind: :tree,
      primary: :combat,
      level: 76,
      campaign: 12,
      ascendancy_points: 4,
      excluded: MapSet.new(~w(42596 43404 10414 25344))
    }

    assert {:ok, %{routes: [packs | _]}} = Explore.routes(s, ws, :current, goal)
    assert packs.tree["allocated"]["29307"]
    assert Target.result(packs).after.scenario == "packs"
    boss = save(ws, s, %{"scenario" => "boss"})
    assert {:ok, %{routes: [solo | _]}} = Explore.routes(s, boss, :current, goal)
    refute solo.tree["allocated"]["29307"]
  end

  defp assassin_fight(s, scenario) do
    workspace(s, shadow([]))
    |> change(s, {:viper_level, 18})
    |> equip(s, "main1", measured_dagger(physical: {25, 100}, fire: {35, 75}))
    |> equip(s, "gloves", item("unique:97", %{"attack_speed" => 4}))
    |> save(s, %{"scenario" => scenario})
  end

  test "Discover gives an identical combat tree the same refund score after refitting", %{s: s, tree: t} do
    ws = milestone_assassin(s) |> save(s, %{"goal" => "opening"})

    goal = %Objective{
      ascendancy: "Shadow1",
      kind: :tree,
      primary: :combat,
      level: 65,
      campaign: 24,
      weights: %{refunds: 5, poison: 3}
    }

    assert {:ok, %{routes: [route | _]}} = Explore.Routing.search(ws, :current, goal, :equipment, "1")
    assert {:ok, refit} = Explore.Routing.refit_comparison(ws, :current, t, goal, "1", route.tree["allocated"])
    assert {:ok, replayed} = Explore.Routing.trial(ws, ws, t, refit)
    assert replayed.tree == route.tree
    assert Target.result(replayed) == Target.result(route)
    assert replayed.insights.benefits == route.insights.benefits
    assert Explore.CombatSearch.order(replayed, goal) == Explore.CombatSearch.order(route, goal)
  end
end
