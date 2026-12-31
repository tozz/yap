defmodule Yap.Explore.RotationsTest do
  use Yap.DataCase, async: false
  alias Yap.{Builds, Explore, Trees}
  alias Yap.Builds.Plan
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  @whirl {:chain, :decay, "SkillGemWhirlingBlades", "1", "1"}
  @base %{"attack_ms" => "500", "hit_left" => "300", "contacts" => "4", "herald" => "20", "cycle" => "3"}

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    %{scope: user_scope_fixture(), tree: tree}
  end

  defp monk(scope, tree) do
    plan = Plan.new(tree, "Monk", false)

    workspace(
      scope,
      Map.merge(plan, %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true})
      })
    )
  end

  defp propose(s, ws, action) do
    assert {:ok, p} = Explore.preview_sets(s, ws, :current, %{}, action)
    p
  end

  defp combat(s, ws, p, values) do
    assert {:ok, report} = Explore.combat(s, ws, :current, "1", p, values)
    report
  end

  test "Whirling Blades feeds a same-set Blade Vortex before the Herald consumes Decay", %{scope: s} do
    for v <- Yap.MechanicsFixtures.versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      ws = monk(s, tree)
      p = propose(s, ws, {:orbit, "1"})

      assert Enum.map(p.steps, & &1.skill) == [
               "Herald of Chayula",
               "Whirling Blades",
               "Blade Vortex",
               "Dreamer's Wrath"
             ]

      assert p.copy?

      results =
        combat(
          s,
          ws,
          p,
          Map.merge(@base, %{"extract" => "1", "blade_hits" => "2", "blade_ms" => "500", "blade_hit" => "100"})
        )

      run = results.right.output
      assert results.mode == :rotation
      assert results.right.skill == "Whirling Blades"
      assert results.left.output.total == 72000
      assert run.first_burst == 2600
      # 12 connected knives, the extraction and 2 blade contacts by 2.6 s
      assert run.peak_decay == 15 * 108
      # 11 complete cycles plus a final extraction at 29.6 seconds.
      assert run.blade_contacts == 34
      assert run.extractions == 12
      assert_in_delta run.opening, 12 * 300 + 3 * 100 + 15 * 108 * 1.11, 0.00001
      assert_in_delta run.total, run.direct + run.blade_damage + run.detonated, 0.0001
      assert run.blade_damage == 3400
      assert results.right.accountable
      assert {:ok, id} = Explore.copy_sets(s, ws, p, "Orbital blades")

      assert Enum.map(Builds.load(s, id)["skills"], &{&1["id"], &1["set"]}) == [
               {"SkillGemWhirlingBlades", "1"},
               {"SkillGemBladeVortex", "1"}
             ]

      refute Builds.load(s, ws.plan["id"])["skills"]
    end
  end

  test "Herald display threshold is not a storage cap and a sensitivity limit applies before mitigation", %{
    scope: s,
    tree: t
  } do
    ws = monk(s, t)
    p = propose(s, ws, @whirl)
    base = combat(s, ws, p, @base)
    assert base.right.output.peak_decay == 1296
    clipped = combat(s, ws, p, Map.merge(@base, %{"decay_cap" => "1000", "target_chaos" => "30"}))
    assert clipped.right.output.peak_decay == 1000
    assert_in_delta clipped.right.output.detonated, 14 * 1000 * 1.11 * 0.7, 0.00001
    assert clipped.left.output.total == base.left.output.total
    assert clipped.left.output.peak_decay == 1000
    assert {:error, {:field, _}} = Explore.combat(s, ws, :current, "1", p, %{"decay_cap" => "-1"})
  end

  test "new blades require a landed Impale and time to extract it, with distinct cost and unknown damage", %{
    scope: s,
    tree: t
  } do
    ws = monk(s, t)
    p = propose(s, ws, {:orbit, "1"})
    values = Map.merge(@base, %{"extract" => "8", "blade_hits" => "20", "blade_ms" => "500", "contacts" => "1"})
    partial = combat(s, ws, p, values)
    assert partial.right.output.first_burst == 2600
    assert partial.right.output.extractions == 12
    refute partial.right.accountable
    assert partial.summary =~ "Partial"
    assert partial.right.output.blade_damage == nil
    missed = combat(s, ws, p, Map.put(values, "contacts", "0"))
    assert missed.right.output.extractions == 0
    assert missed.right.output.bursts == 0
    unpaid = combat(s, ws, p, Map.put(values, "resources", "limited"))
    assert unpaid.right.timeline.stopped =~ "Missing action cost"
  end

  defp advise(s, ws, p, inputs) do
    combat(s, ws, p, Map.merge(inputs, %{"recommend" => "true", "against" => "rotation"})).recommendations
  end

  test "search includes attacks alone and optimizes separately for fresh packs, opening and a sustained boss", %{
    scope: s,
    tree: t
  } do
    ws = monk(s, t)
    p = propose(s, ws, @whirl)
    [boss, packs] = advise(s, ws, p, @base)
    assert boss.scenario == "boss"
    assert packs.scenario == "packs"
    assert boss.best.params["cycle"] == "8"
    assert boss.best.burst == 4600
    assert_in_delta boss.best.total, 52 * 4 * 300 + 6 * 8 * 4 * 108 * 1.11, 0.0001
    assert boss.baseline.total == 72000
    assert packs.best.params["cycle"] == "4"
    assert packs.best.burst == 2600
    assert packs.threshold =~ "per hit"

    for r <- [boss, packs] do
      check = combat(s, ws, p, Map.merge(@base, r.best.params))
      assert check.right.output.total == r.best.total
      assert check.scenario == r.scenario
    end

    [opening | _] = advise(s, ws, p, Map.put(@base, "goal", "opening"))
    assert opening.best.kind == :direct
    [capped | _] = advise(s, ws, p, Map.put(@base, "decay_cap", "200"))
    assert capped.best.kind == :direct
    [earlier | _] = advise(s, ws, p, Map.put(@base, "deadline", "2"))
    assert earlier.best.kind == :direct
  end

  test "missing hits show a timing experiment, never a measured winner or an invented Blade Vortex hit", %{
    scope: s,
    tree: t
  } do
    ws = monk(s, t)
    [missing | _] = advise(s, ws, propose(s, ws, @whirl), Map.delete(@base, "hit_left"))
    assert missing.best == nil
    assert missing.preview.peak > 1000
    assert missing.threshold =~ "per hit"
    p = propose(s, ws, {:orbit, "1"})
    [trial | _] = advise(s, ws, p, Map.merge(@base, %{"blade_hits" => "9"}))
    assert trial.best.kind != :blades
    assert trial.note =~ "Blade Vortex"
    [priced | _] = advise(s, ws, p, Map.merge(@base, %{"blade_hits" => "9", "blade_hit" => "250"}))
    assert priced.best.kind == :blades
    assert priced.best.blades > 0
    [starved | _] = advise(s, ws, p, Map.merge(@base, %{"resources" => "limited", "mana" => "5", "regen" => "0"}))
    assert starved.best == nil
    assert starved.note =~ "Mana"
  end

  test "the Flame of Hope replays direct, one and repeated placements at the actual distance", %{scope: s, tree: t} do
    ws = workspace(s, Map.put(Plan.new(t, "Ranger", false), "ascendancy", "Ranger1"))
    p = propose(s, ws, {:chain, :vortex, "SkillGemIceShot", "1", "1"})

    for {distance, copies, expected} <- [{1, 1, :direct}, {6, 2, :vortex}, {7, 4, :direct}] do
      params = %{"distance" => to_string(distance), "copies" => to_string(copies), "hit_left" => "100"}
      [boss | _] = advise(s, ws, p, params)
      assert boss.best.kind == expected
      assert boss.tried == 3

      if distance <= 6 do
        assert boss.threshold =~ "copies"
      else
        assert is_nil(boss.threshold)
      end

      if expected == :vortex do
        assert boss.best.total == 6220
      end
    end
  end

  test "Assassin compares refresh, continuous and paced stabs with and without Plaguefinger", %{scope: s} do
    {:ok, ws} = Explore.change(s, workspace(s), {:viper_level, 15})

    {:ok, ws} =
      Explore.change(s, ws, {:save, nil, measured_dagger(physical: {20, 50}, fire: {200, 300}), "main1", :current, "1"})

    [plain | _] = advise(s, ws, :equipped, %{})
    {:ok, ws} = Explore.change(s, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    [all | _] = advise(s, ws, :equipped, %{})
    assert all.tried > 2
    assert all.best.total > plain.best.total
    assert all.best.total >= all.baseline.total
    assert all.threshold =~ "poison"
    [simple | _] = advise(s, ws, :equipped, %{"goal" => "simple"})
    assert simple.best.total >= all.best.total * 0.95
    assert simple.best.actions <= all.best.actions
  end

  test "Spirit Walker shows observed ally uptime rather than awarding a player rotation", %{scope: s} do
    ws = workspace(s, spirit_walker())
    [a, b] = advise(s, ws, :equipped, %{"ally" => "100", "uptime" => "17"})

    for row <- [a, b] do
      assert row.best == nil
      assert row.note =~ "companion"
      assert hd(row.allies).total == 1700
    end
  end

  test "assumptions use the account lock, only retain parsed values and never enter a guide or a copy", %{
    scope: s,
    tree: t
  } do
    ws = monk(s, t)
    id = ws.plan["id"]
    assert {:ok, token} = Builds.share(s, id, 1)
    assert {:error, :unavailable} = Explore.save_combat(user_scope_fixture(), ws, :current, "1", %{})
    assert {:error, :invalid} = Explore.save_combat(s, ws, :current, "3", %{})
    assert {:error, :invalid} = Explore.save_combat(s, ws, :current, "1", %{"against" => "2"})
    assert {:error, {:field, _}} = Explore.save_combat(s, ws, :current, "1", %{"hit" => "-1"})

    assert {:ok, saved} =
             Explore.save_combat(s, ws, :current, "1", %{"hit" => "636", "recommend" => "true", "secret" => "ignore"})

    assert {:error, :stale} = Explore.save_combat(s, ws, :current, "1", :forget)
    assert {:ok, ^saved} = Explore.open(s, id)
    assert {:ok, %{"hit" => "636"} = params} = Explore.CombatProfile.fetch(saved, :current, "1")
    refute params["recommend"] || params["secret"]
    assert :none = Explore.CombatProfile.fetch(saved, :current, "2")
    assert {:ok, ^token} = Builds.share(s, id, 1)
    assert Builds.load(s, id) == ws.plan
    assert {:ok, copy} = Explore.copy_sets(s, saved, propose(s, saved, @whirl), "New fighter")
    assert {:ok, other} = Explore.open(s, copy)
    assert :none = Explore.CombatProfile.fetch(other, :current, "1")
    {:ok, saved} = Explore.open(s, id)

    {:ok, changed} =
      Explore.change(s, saved, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})

    assert :changed = Explore.CombatProfile.fetch(changed, :current, "1")
    {:ok, forgotten} = Explore.save_combat(s, changed, :current, "1", :forget)
    refute forgotten.goals.data["combat"]
  end

  test "milestone assumptions survive moving, renaming and route target changes", %{scope: s, tree: t} do
    plan = shadow()
    first = Map.take(plan, ~w(allocated ascendancy skills)) |> Map.put("title", "Late")
    next = %{"allocated" => %{}, "ascendancy" => nil, "title" => "Early"}
    ws = workspace(s, Map.put(plan, "milestones", [first, next]))
    assert {:ok, saved} = Explore.save_combat(s, ws, 0, "1", %{"goal" => "opening"})
    goal = poison_goal(t, plan, :stacking)
    assert {:ok, saved} = Explore.change_goals(s, saved, :current, {:save, "Poison", goal})
    id = hd(Map.keys(saved.goals.data["named"]))
    assert {:ok, saved} = Explore.change_goals(s, saved, :current, {:load, id})
    assert {:ok, saved} = Explore.save_goal(s, saved, :current, goal, :reset)
    moved = %{saved | plan: Map.put(saved.plan, "milestones", [next, %{first | "title" => "Boss"}])}
    assert {:ok, %{"goal" => "opening"}} = Explore.CombatProfile.fetch(moved, 1, "1")
    assert :none = Explore.CombatProfile.fetch(moved, 0, "1")
    assert :none = Explore.CombatProfile.fetch(moved, :current, "1")
  end

  test "speed sensitivity replays the same rotation, and the deadline still applies", %{scope: s, tree: t} do
    ws = monk(s, t)
    p = propose(s, ws, @whirl)
    [boss | _] = advise(s, ws, p, @base)
    assert [%{ms: 400, delta: gain}, %{ms: 600, issue: :late}] = boss.speed
    fast = combat(s, ws, p, Map.merge(@base, boss.best.params) |> Map.put("attack_ms", "400"))
    assert_in_delta gain, fast.right.output.sustain - fast.left.output.sustain, 0.00001
    [missing | _] = advise(s, ws, p, Map.delete(@base, "hit_left"))
    assert missing.speed == []

    for {input, replays} <- [{"100", [80, 120]}, {"5000", [4000, 6000]}] do
      [edge | _] = advise(s, ws, p, Map.merge(@base, %{"attack_ms" => input, "deadline" => "30"}))
      assert Enum.map(edge.speed, & &1.ms) == replays
    end
  end

  test "search limits the length of the channel by contacts, and identifies a shorter profitable sequence", %{
    scope: s,
    tree: t
  } do
    ws = monk(s, t)
    p = propose(s, ws, {:orbit, "1"})
    params = Map.merge(@base, %{"extract" => "8", "blade_hit" => "250", "blade_hits" => "9"})
    [boss, packs] = advise(s, ws, p, params)
    assert boss.tried > 1 + 2 * 8
    assert boss.tried <= 1 + 5 * 8
    assert boss.best.kind == :blades
    assert String.to_integer(boss.best.params["extract"]) in 1..4
    assert boss.best.title =~ "throw"

    for r <- [boss, packs] do
      manual = combat(s, ws, p, Map.merge(params, r.best.params))
      side = if r.best.kind == :direct, do: manual.left, else: manual.right
      assert side.output.total == r.best.total
    end
  end

  test "the earliest Blade Vortex uses the durability on its own export", %{scope: s} do
    for v <- Yap.MechanicsFixtures.versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      {:ok, ws} = Explore.change(s, monk(s, tree), {:level, 41})
      p = propose(s, ws, {:orbit, "1"})
      expected = if v.version == "1.0.0c", do: 6, else: 7
      assert Enum.any?(p.conditions, &(&1 =~ "up to #{expected} hits"))
      report = combat(s, ws, p, %{"cycle" => "50", "attack_ms" => "1000", "blade_hits" => "20"})
      assert report.right.output.blade_contacts == expected + 1
    end
  end

  test "a pack gone by the time Mana recovers cannot supply an Impale or take a late Wrath", %{scope: s, tree: t} do
    ws = monk(s, t)
    p = propose(s, ws, {:orbit, "1"})

    params =
      Map.merge(@base, %{
        "scenario" => "packs",
        "cycle" => "1",
        "resources" => "limited",
        "mana" => "71",
        "regen" => "10",
        "blade_mana" => "35",
        "blade_hit" => "200"
      })

    r = combat(s, ws, p, params)
    assert r.right.output.extractions == 0
    assert r.right.output.bursts > 0
    assert r.right.timeline.cost.mana == r.right.output.attacks * 71
    assert r.right.output.first_burst == 1100
    # Open spending, no channel. A completed throw at 2.5 seconds has
    # no time for the 600 ms cast on that target.
    late = combat(s, ws, p, Map.merge(@base, %{"scenario" => "packs", "cycle" => "5", "extract" => "0"}))
    assert late.right.output.bursts == 0
    assert late.right.output.attacks == late.left.output.attacks
  end

  test "survival cannot recommend a nonexistent player attack and missed contacts cannot win by damage", %{
    scope: s,
    tree: t
  } do
    ws = workspace(s, spirit_walker())
    [boss | _] = advise(s, ws, :equipped, %{"goal" => "survival", "ally" => "100", "uptime" => "17"})
    assert boss.best == nil
    assert boss.note =~ "companion"
    ws = monk(s, t)
    [boss | _] = advise(s, ws, propose(s, ws, @whirl), Map.put(@base, "contacts", "0"))
    assert boss.best == nil
    assert boss.note =~ "connect"
  end

  defp socketed_monk(s, t, supports) do
    plan =
      Map.merge(Plan.new(t, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true}),
        "gem_revision" => shadow()["gem_revision"],
        "skills" => [
          %{"id" => "SkillGemWhirlingBlades", "set" => "1", "supports" => []},
          %{"id" => "SkillGemBladeVortex", "set" => "1", "supports" => supports}
        ]
      })

    ws = workspace(s, plan)
    {:ok, ws} = Explore.change(s, ws, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})
    ws
  end

  test "a Blade Vortex cooldown limits the channel without stopping the knives or the Herald", %{scope: s, tree: t} do
    for {support, count} <- [{"SupportGemHourglass", 3}, {"SupportGemExpanse", 4}] do
      ws = socketed_monk(s, t, [support])

      run =
        combat(s, ws, :equipped, Map.merge(@base, %{"cycle" => "1", "blade_hits" => "9", "blade_hit" => "300"})).right

      assert run.output.extractions == count
      assert run.output.bursts > count
      assert run.accountable
    end
  end

  test "durability supports can extend orbits and incompatible Impale links cannot price them", %{scope: s, tree: t} do
    ws = socketed_monk(s, t, ["SupportGemDurabilityTwo"])

    run =
      combat(s, ws, :equipped, Map.merge(@base, %{"cycle" => "50", "attack_ms" => "1000", "blade_hits" => "14"})).right

    assert run.output.blade_contacts == 13

    for support <- ["SupportGemImpale", "SupportGemExcision"] do
      ws = socketed_monk(s, t, [support])

      report =
        combat(s, ws, :equipped, Map.merge(@base, %{"blade_hits" => "9", "blade_hit" => "250", "recommend" => "true"}))

      assert report.right.output.extractions == 0
      assert Enum.any?(report.right.issues, &(&1 =~ "Blade Vortex"))
      assert {:error, reason} = Explore.preview_sets(s, ws, :current, %{}, {:orbit, "1"})
      assert reason =~ "Impale"
    end
  end

  test "Viper rotations with companions can replay expiry, and custom pauses can reduce effort", %{scope: s} do
    for allies <- [[], [hd(spirit_walker()["skills"])]] do
      plan = Map.update!(shadow(), "skills", &(&1 ++ allies))
      {:ok, ws} = Explore.change(s, workspace(s, plan), {:viper_level, 20})
      {:ok, ws} = Explore.change(s, ws, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})
      params = %{"resources" => "limited", "mana" => "400", "regen" => "0"}
      [boss | _] = advise(s, ws, :equipped, params)
      assert boss.best.kind == :refresh
      applied = combat(s, ws, :equipped, Map.merge(params, boss.best.params))
      assert applied.right.output.total == boss.best.total
      refute applied.right.timeline.stopped
      assert applied.left.output.total == boss.baseline.total
      [simple | _] = advise(s, ws, :equipped, %{"goal" => "simple", "pause_ms" => "15"})
      assert simple.best.actions < 60
      assert simple.best.total >= simple.baseline.total * 0.95
      assert simple.best.params["pause_ms"] != "0"
    end
  end

  test "an attack with both poison and Wrath cannot give a direct-hit-only threshold", %{scope: s, tree: t} do
    plan =
      Map.merge(Plan.new(t, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true}),
        "gem_revision" => shadow()["gem_revision"],
        "skills" => shadow()["skills"]
      })

    {:ok, ws} = Explore.change(s, workspace(s, plan), {:viper_level, 20})

    ws =
      Enum.reduce(~w(main1 off1), ws, fn hand, w ->
        {:ok, next} = Explore.change(s, w, {:save, nil, measured_dagger(physical: {25, 100}), hand, :current, "1"})
        next
      end)

    [_, packs] = advise(s, ws, :equipped, %{"attack_ms" => "2300", "deadline" => "30"})
    assert packs.preview.burst
    assert packs.threshold == nil
  end

  test "a simpler recommendation and the displayed verdict use the same damage tolerance", %{scope: s, tree: t} do
    ws = monk(s, t)
    p = propose(s, ws, @whirl)
    inputs = Map.merge(@base, %{"hit_left" => "9999", "goal" => "simple"})
    [boss | _] = advise(s, ws, p, inputs)
    assert boss.best.kind == :direct
    shown = combat(s, ws, p, Map.merge(inputs, boss.preview.params))
    assert shown.summary =~ "5%"
  end

  test "a distinct copy with the same displayed rolls requires fresh observations", %{scope: s, tree: t} do
    ws = socketed_monk(s, t, [])
    first = ws.slots["main1"]
    {:ok, ws} = Explore.save_combat(s, ws, :current, "1", %{"hit_left" => "98765"})
    {:ok, ws} = Explore.change(s, ws, {:spare, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})
    assert {:ok, %{"hit_left" => "98765"}} = Explore.CombatProfile.fetch(ws, :current, "1")
    [other] = Map.keys(ws.items) -- [first]
    {:ok, changed} = Explore.change(s, ws, {:equip, other, "main1", :current, "1"})
    original = Explore.equipment(ws, "1")
    assert original.instances == %{"main1" => first}
    assert Explore.equipment(changed, "1") == %{original | instances: %{"main1" => other}}
    assert :changed = Explore.CombatProfile.fetch(changed, :current, "1")

    {:ok, restored} = Explore.change(s, changed, {:equip, first, "main1", :current, "1"})
    assert {:ok, %{"hit_left" => "98765"}} = Explore.CombatProfile.fetch(restored, :current, "1")
  end

  test "vortex guidance respects its rank cap, firing distance and a delayed opening", %{scope: s, tree: t} do
    ws = workspace(s, Map.put(Plan.new(t, "Ranger", false), "ascendancy", "Ranger1"))
    p = propose(s, ws, {:chain, :vortex, "SkillGemIceShot", "1", "1"})
    [boss | _] = advise(s, ws, p, %{"placement" => "5000", "hit_left" => "100", "copies" => "7"})
    assert boss.threshold =~ "Even 3 copies"
    [outside | _] = advise(s, ws, p, %{"distance" => "7", "hit_left" => "100", "copies" => "7"})
    assert outside.threshold == nil

    [late | _] =
      advise(s, ws, p, %{"vortex" => "20", "copies" => "7", "start" => "5", "goal" => "opening", "hit_left" => "100"})

    assert late.best == nil
    assert late.note =~ "3 s"
  end

  test "a pure extraction measurement loses no orbital hits beyond the active blade limit", %{scope: s, tree: t} do
    ws = socketed_monk(s, t, [])

    run =
      combat(
        s,
        ws,
        :equipped,
        Map.merge(@base, %{
          "cycle" => "1",
          "attack_ms" => "100",
          "extract" => "2",
          "blade_ms" => "100",
          "blade_hit" => "200",
          "blade_hits" => "0"
        })
      ).right

    assert run.output.extractions > 50
    assert run.output.extractions == run.output.blade_contacts
    assert run.accountable
  end

  test "an existing Blade Vortex does not change the proposed direct Whirling sequence", %{scope: s, tree: t} do
    ws = socketed_monk(s, t, [])
    ordinary = propose(s, ws, @whirl)
    both = propose(s, ws, {:orbit, "1"})
    assert combat(s, ws, ordinary, %{}).right.output.first_burst == 2100
    assert combat(s, ws, ordinary, %{"against" => "change"}).right.output.first_burst == 2100
    assert combat(s, ws, ordinary, %{"extract" => "1"}).right.output.first_burst == 2600
    assert combat(s, ws, both, %{}).right.output.first_burst == 2600
    assert combat(s, ws, both, %{"extract" => "0"}).right.output.first_burst == 2100
  end
end
