defmodule Yap.Explore.CharacterRefitTest do
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.{Builds, Explore}
  alias Yap.Calculations.Fight
  alias Yap.Calculations.Fight.Delivery
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft
  import Yap.UsersFixtures
  import Yap.ExploreFixtures, only: [item: 2, workspace: 1, measured_dagger: 1]

  setup do
    %{scope: user_scope_fixture()}
  end

  defp challenge(scope, draft, rounds \\ 5) do
    publish = fn progress, result ->
      cond do
        progress.stage == :refitting ->
          for choice <- result.choices do
            key = {:before_refit, choice.plan["id"]}
            if is_nil(Process.get(key)), do: Process.put(key, choice)
          end

        progress.attempts == 0 and progress.refits == 0 ->
          Process.put(:before, result.choices)

        true ->
          :ok
      end

      Process.put(:progress, progress)
    end

    assert {:ok, result} = CharacterPlan.search(scope, draft, :latest, rounds, publish)
    p = Process.get(:progress)
    assert p.failures == 0 and p.refits > 0
    assert p.refits == Enum.sum_by(p.packages, fn {_, stats} -> stats.tried end)

    for current <- result.choices, stats = p.packages[current.plan["id"]] do
      id = current.plan["id"]
      start = Enum.find(Process.get(:before), &(&1.plan["id"] == id))
      old = Process.get({:before_refit, id})
      assert start && old
      assert current.budget.passive == start.budget.passive
      assert current.budget.ascendancy >= start.budget.ascendancy
      assert current.draft == draft
      assert current.optional == start.optional
      assert Enum.all?(draft.pins, fn {k, v} -> current.plan["allocated"][k] == v end)
      assert Fight.preserves?(old.encounter, current.encounter)
      assert Fight.preserves?(start.encounter, current.encounter)
      assert Enum.all?(start.encounter.fight.defences, fn {k, v} -> current.encounter.fight.defences[k] >= v end)
      assert Enum.all?(current.plan["skills"], &(length(&1["supports"]) <= draft.support_limit))
      assert stats.tried >= stats.replayed

      if stats.improved > 0 do
        assert Fight.quality(current.encounter) > Fight.quality(old.encounter)
        assert stats.report.before.count == start.encounter.fight.normal.count
        assert stats.report.after.waits == current.encounter.fight.normal.waits
        assert stats.report.after.runs |> length() == 4
        assert {:ok, %{fight: fresh}} = CharacterPlan.encounter(scope, current, %{})
        assert fresh == current.encounter.fight
      end

      {start, old, current, stats}
    end
  end

  test "a funded Zoo tests support groups under full and reduced uptime with a real point budget", %{scope: s} do
    {:ok, d} = Draft.open(s, "Huntress")
    {:ok, d} = Draft.change(s, d, {:settings, %{"spirit" => "240", "beast_spirit" => "50", "target_armour" => "1800"}})
    d = %{d | ascendancy: "Huntress2", style: "summons", mechanic: :three, skills: ["SkillGemArmourBreaker"]}
    options = challenge(s, d)
    assert {_, old, current, stats} = Enum.find(options, fn {_, _, c, p} -> c.companion_damage && p.improved > 0 end)
    assert stats.report.partial
    assert stats.gear > 0 and stats.supports > 0 and stats.ascendancies > 0 and stats.pairs > 0
    assert stats.report.after.sockets != []
    assert current.encounter.fight.normal.breakdown.formation.total.total > 0
    assert current.encounter.fight.normal.waits < old.encounter.fight.normal.waits
    assert current.encounter.fight.normal.breakdown.total.total > old.encounter.fight.normal.breakdown.total.total
    assert current.encounter.fight.reservation.allowance == 240
    assert {:ok, view} = CharacterPlan.combat(s, current, %{})
    assert Enum.find(view.fields, &(&1.key == :target_armour)).value == 1800
    assert Enum.find(view.fields, &(&1.key == :spirit)).value == 240
    assert view.right.output.breakdown.formation.total
    assert {:ok, id} = CharacterPlan.save(s, d, current, "Funded Zoo")
    assert {:ok, reopen} = Explore.open(s, id)
    assert reopen.plan["skills"] == current.plan["skills"]
    assert reopen.slots == %{}
  end

  defp knight(s) do
    {:ok, d} = Draft.open(s, "Duelist")
    {:ok, d} = Draft.change(s, d, {:rule, {:require, "unique:510"}})

    %{
      d
      | ascendancy: "Duelist2",
        style: "summons",
        weapon: "sword",
        pins: %{"52006" => true},
        skills: ["SkillGemChargedSlash"],
        spirit: 240,
        beast_spirit: 50
    }
  end

  test "Knight keeps the paid link, its grant and player attacks in both scenarios", %{scope: s} do
    d = knight(s)
    entries = challenge(s, d)
    assert {_, before, knight, stats} = Enum.find(entries, fn {_, _, c, _} -> c.encounter.fight.metric == :linked end)
    assert stats.replayed > 0
    assert stats.gear > 0 and stats.ascendancies > 0 and stats.supports > 0
    assert knight.encounter.fight.normal.breakdown.total.total > 0
    assert knight.encounter.fight.conservative.count == 0
    assert knight.equipment.ids["helmet"] == "unique:510"
    assert before.encounter.fight.setup == "Elemental Weakness"
    assert knight.encounter.fight.setup == before.encounter.fight.setup
    refute Fight.preserves?(before.encounter, put_in(knight.encounter.fight.setup, nil).encounter)

    for {a, b} <- Enum.zip(Delivery.runs(before.encounter.fight), Delivery.runs(knight.encounter.fight)) do
      assert b.attacks >= a.attacks
      assert b.per_hit >= a.per_hit
    end

    assert {:ok, id} = CharacterPlan.save(s, d, knight, "Squire")
    assert Builds.load(s, id)["allocated"] == knight.plan["allocated"]
  end

  test "project a target dagger, keep a five-link skill and prove the exact group again on save", %{scope: s} do
    {:ok, d} = Draft.open(s, "Shadow")

    d = %{
      d
      | ascendancy: "Shadow1",
        style: "melee",
        weapon: "dagger",
        mechanic: :all_hits,
        skills: ["SkillGemViperStrike"],
        target_armour: 1800,
        scenario: :boss
    }

    assert [{initial, before, chosen, stats}] = challenge(s, d)
    assert stats.improved > 0
    assert %{speed: speed, interval: ms, low: low, high: high} = chosen.encounter.fight.projection
    assert speed > 0 and ms > 0 and high >= low and low > 0
    assert stats.report.after.count > before.encounter.fight.normal.count
    assert Map.has_key?(chosen.direction.refit, "SkillGemViperStrike")
    assert length(hd(chosen.plan["skills"])["supports"]) == 5
    assert chosen.plan["skills"] != initial.plan["skills"]
    # The cheapest group can outscore an extra Poison stack when the
    # faster attack has to wait on Mana. Verify delivery, not a fixed gem.
    assert stats.report.after.waits < stats.report.before.waits
    assert stats.pairs > 0
    assert chosen.encounter.fight.normal.damage > 0
    assert chosen.encounter.fight.scenario == :boss
    assert {:ok, %{scenario: :packs}} = CharacterPlan.encounter(s, chosen, %{"scenario" => "packs"})
    assert {:ok, preview} = CharacterPlan.combat(s, chosen, %{})
    assert preview.right.accountable and preview.right.output.ordinary > 0
    assert Enum.any?(preview.right.issues, &String.contains?(&1, "Projected with an unmodified"))
    assert preview.right.output.poison.limit == chosen.encounter.fight.normal.poison.limit

    # A user-supplied group outside the reviewed list or a phantom
    # skill must not become a savable direction.
    altered = put_in(chosen.direction.refit["missing"], ["SupportGemHeft"])
    assert {:error, :stale} = CharacterPlan.save(s, d, altered, "Changed group")
    changed = put_in(chosen.direction.refit["SkillGemViperStrike"], ["SupportGemHeft"])
    assert {:error, :stale} = CharacterPlan.save(s, d, changed, "Wrong count")
    assert {:ok, id} = CharacterPlan.save(s, d, chosen, "Poison")
    assert {:ok, saved} = Explore.open(s, id)
    assert saved.slots == %{}
    assert saved.plan["skills"] == chosen.plan["skills"]
    assert {:ok, view} = Explore.combat(s, saved, :current, "1", :equipped, %{})
    assert view.right.output.ordinary == nil
  end

  test "a fully pinned tree still compares supports within the search budget", %{scope: s} do
    {:ok, d} = Draft.open(s, "Shadow")

    d = %{
      d
      | ascendancy: "Shadow1",
        style: "melee",
        weapon: "dagger",
        mechanic: :all_hits,
        skills: ["SkillGemViperStrike"],
        level: 7,
        campaign: 0,
        ascendancy_points: 0,
        spirit: 200,
        mana: 500,
        recovery: 20,
        pins: Map.new(~w(17366 18970 29361 48198 52980 65437), &{&1, true})
    }

    assert [{first, _, best, stats}] = challenge(s, d, 5)
    assert first.plan["allocated"] == d.pins
    assert best.plan["allocated"] == first.plan["allocated"]
    assert stats.supports > 0 and stats.improved > 0
    assert best.plan["skills"] != first.plan["skills"]
    assert best.encounter.fight.normal.damage > first.encounter.fight.normal.damage
    assert {:ok, _} = CharacterPlan.save(s, d, best, "Fixed passives")
  end

  defp limited_poison(s, mana, recovery) do
    {:ok, d} = Draft.open(s, "Shadow")

    d = %{
      d
      | ascendancy: "Shadow1",
        style: "melee",
        weapon: "dagger",
        mechanic: :all_hits,
        skills: ["SkillGemViperStrike"],
        mana: mana,
        recovery: recovery,
        target_armour: 1800
    }

    # Both versions start with the same blocked opener. The ring's
    # penalty is known, but its missing gain cannot win a damage refit.
    options = challenge(s, d, 1)
    poison = Enum.filter(options, fn {_, _, c, _} -> c.equipment.ids["gloves"] == "unique:97" end)
    with_ring = fn {_, _, c, _} -> "unique:169" in Map.values(c.equipment.ids) end
    assert {initial, _, best, stats} = Enum.find(poison, &(not with_ring.(&1)))
    assert {_, _, ring, _} = Enum.find(poison, with_ring)
    assert "unique:169" in ring.equipment.drops
    assert ring.encounter.fight.defences.life < best.encounter.fight.defences.life
    assert is_nil(Fight.quality(ring.encounter))
    {d, initial, best, stats}
  end

  test "repair a blocked opener without dropping it or scoring missing damage as zero", %{scope: s} do
    {d, initial, best, stats} = limited_poison(s, 250, 20)
    assert is_nil(Fight.quality(initial.encounter))
    assert initial.encounter.fight.normal.stopped =~ "Despair"
    assert best.encounter.fight.setup == initial.encounter.fight.setup
    assert Enum.all?(Delivery.runs(best.encounter.fight), &(is_nil(&1.stopped) and &1.count > 0))
    assert Enum.all?(stats.report.before.runs, &match?({:actions, 0, _}, &1))
    assert best.encounter.fight.normal.after_setup.pool.mana < d.mana
    assert best.encounter.fight.normal.after_setup.pool.mana_rate == d.recovery
    assert {:ok, _} = CharacterPlan.save(s, d, best, "Low Mana")
  end

  test "restore a blocked Knight's link and attacks while keeping the separated case", %{scope: s} do
    d = knight(s)

    for {mana, recovery, setup} <- [{205, 0, nil}, {250, 200, "Elemental Weakness"}, {110, 200, nil}] do
      draft = %{d | mana: mana, recovery: recovery, target_armour: 1800}
      entries = challenge(s, draft, 1)
      assert {initial, _, best, stats} = Enum.find(entries, fn {_, _, c, _} -> c.encounter.fight.metric == :linked end)
      assert initial.encounter.fight.normal.stopped =~ "Elemental Weakness"
      assert stats.improved > 0
      assert best.encounter.fight.setup == setup
      assert Enum.map(Delivery.runs(best.encounter.fight), & &1.count) == [1, 0, 1, 0]

      for run <- Delivery.runs(best.encounter.fight) do
        assert run.attacks > 0
        assert is_nil(run.stopped) == recovery > 0
      end

      assert best.encounter.fight.normal.breakdown.total.total > 0
      assert {:ok, combat} = CharacterPlan.combat(s, best, %{})
      assert %{"mana" => value, "regen" => regen, "resources" => "limited"} = Explore.Combat.inputs(combat)
      assert value == to_string(mana)
      assert regen == to_string(recovery)
      assert {:ok, _} = CharacterPlan.save(s, draft, best, "Funded link")
    end
  end

  test "supporting the opening curse can fund extra player attacks even at the same linked Fire", %{scope: s} do
    d = %{knight(s) | mana: 1000, recovery: 10, target_armour: 1800}

    entries = challenge(s, d, 1)
    assert {initial, _, best, _} = Enum.find(entries, fn {_, _, c, _} -> c.encounter.fight.metric == :linked end)
    assert best.encounter.fight.setup == initial.encounter.fight.setup
    assert best.encounter.fight.normal.attacks > initial.encounter.fight.normal.attacks
    assert is_nil(best.encounter.fight.normal.stopped)
    assert best.encounter.fight.normal.breakdown.total.total >= initial.encounter.fight.normal.breakdown.total.total
  end

  test "a blocked opener can be repaired even if Mana still runs out later", %{scope: s} do
    {d, initial, best, stats} = limited_poison(s, 250, 0)
    assert is_nil(Fight.quality(initial.encounter))
    assert initial.encounter.fight.normal.stopped =~ "Despair"
    assert stats.replayed > 0
    assert Enum.all?(Delivery.runs(best.encounter.fight), &(&1.count > 0 and is_binary(&1.stopped)))
    assert Fight.quality(best.encounter)
    assert {:ok, _} = CharacterPlan.save(s, d, best, "Limited Mana")
  end

  test "an unaffordable optional curse can give way while mandatory attacks and reservations stay", %{scope: s} do
    {d, initial, best, stats} = limited_poison(s, 110, 20)
    assert stats.skills > 0
    assert stats.report.before.setup == "Despair"
    assert is_nil(stats.report.after.setup)
    assert Delivery.measure(best.encounter.fight).damage > 0
    ids = fn c -> Enum.map(c.plan["skills"], & &1["id"]) end
    assert ids.(initial) -- ids.(best) == ["SkillGemDespair"]
    assert d.skills -- ids.(best) == []
    assert {:ok, id} = CharacterPlan.save(s, d, best, "No opening curse")
    assert Builds.load(s, id)["skills"] == best.plan["skills"]
  end

  test "the automatically chosen Lethal Venom forbids Escalating Poison in a full refit", %{scope: s} do
    {:ok, d} = Draft.open(s, "Shadow")

    d = %{
      d
      | ascendancy: "Shadow1",
        style: "melee",
        weapon: "dagger",
        mechanic: :necrotic,
        skills: ["SkillGemViperStrike"],
        mana: 4000,
        recovery: 20,
        support_limit: 4
    }

    assert [{_, _, best, stats}] = challenge(s, d)
    assert stats.supports > 0
    assert best.plan["allocated"]["22050"]
    [lead | _] = best.plan["skills"]
    refute "SupportGemComorbidity" in lead["supports"]
    assert length(lead["supports"]) == 4
    assert {:ok, _} = CharacterPlan.save(s, d, best, "Necrotic")
  end

  test "compare two owned daggers before committing to one damage mix and save the winning copy", %{scope: s} do
    {:ok, d} = Draft.open(s, "Shadow")

    d = %{
      d
      | ascendancy: "Shadow1",
        style: "melee",
        weapon: "dagger",
        mechanic: :all_hits,
        skills: ["SkillGemViperStrike"],
        use_owned: true,
        target_armour: 1800
    }

    physical = measured_dagger(physical: {120, 170}, fire: {10, 25})
    fire = measured_dagger(physical: {1, 2}, fire: {143, 177})

    gear = [
      {"gloves", item("unique:97", %{})},
      {"gloves", item("unique:97", %{"attack_speed" => 4})},
      {"main1", physical},
      {"main1", fire}
    ]

    ws =
      Enum.reduce(gear, workspace(s), fn {slot, raw}, ws ->
        {:ok, next} = Explore.change(s, ws, {:spare, nil, raw, slot, :current, "1"})
        next
      end)

    assert [{initial, _, best, stats}] = challenge(s, d)
    assert ws.items[initial.equipment.copies["gloves"]]["rolls"]["attack_speed"] == 4
    assert ws.items[initial.equipment.copies["main1"]]["damage"] == physical["damage"]
    assert ws.items[best.equipment.copies["main1"]]["damage"] == fire["damage"]
    assert is_nil(best.encounter.fight.projection)
    assert stats.gear > 0 and stats.pairs > 0
    assert [{"main1", _, winning_copy}] = stats.report.after.items
    assert winning_copy == best.equipment.copies["main1"]
    assert {:ok, view} = CharacterPlan.combat(s, best, %{})
    refute Enum.any?(view.right.issues, &String.contains?(&1, "Projected with"))
    assert {:ok, id} = CharacterPlan.save(s, d, best, "Fire and poison")
    assert {:ok, saved} = Explore.open(s, id)
    assert saved.slots == best.equipment.copies
    assert saved.items == ws.items
  end

  test "repairing a blocked Zoo attack keeps the same independently priced allies", %{scope: s} do
    {:ok, d} = Draft.open(s, "Huntress")

    d = %{
      d
      | ascendancy: "Huntress2",
        style: "summons",
        mechanic: :two,
        skills: ["SkillGemArmourBreaker"],
        spirit: 240,
        beast_spirit: 50,
        target_armour: 1800,
        mana: 110,
        recovery: 200
    }

    options = challenge(s, d, 1)
    assert {initial, _, final, stats} = Enum.find(options, fn {_, _, c, p} -> c.companion_damage && p.improved > 0 end)
    assert Delivery.blocked?(initial.encounter.fight)
    assert final.encounter.fight.normal.count > 0
    excluded = fn c -> Map.new(c.encounter.fight.normal.breakdown.formation.actors, &{&1.id, &1.excluded}) end
    assert excluded.(final) == excluded.(initial)
    assert Enum.all?(stats.report.before.runs, &match?({:actions, 0, _}, &1))
    assert Enum.all?(stats.report.after.runs, &match?({:actions, n, _} when n > 0, &1))
  end

  test "an uncharged stress run can still pay for Falling Thunder", %{scope: s} do
    {:ok, d} = Draft.open(s, "Warrior")
    d = %{d | ascendancy: "Warrior1", style: "melee", synergy: :falling_thunder, mana: 200, recovery: 200}
    options = challenge(s, d, 1)

    assert {initial, _, final, _} =
             Enum.find(options, fn {_, _, c, _} -> c.encounter.fight.normal[:unit] == :charged end)

    assert Delivery.blocked?(initial.encounter.fight)

    for side <- [final.encounter.fight, final.encounter.fight.other] do
      assert side.normal.count > 0
      assert side.conservative.count == 0
      assert side.conservative.slams > 0
    end
  end

  test "a short link can reach the Squire's first hit with or without a paid player attack", %{scope: s} do
    for {mana, sockets, attacks, setup} <- [
          {352, 5, 0, "Elemental Weakness"},
          {146, 2, 0, nil},
          {403, 5, 1, "Elemental Weakness"}
        ] do
      d = %{knight(s) | target_armour: 1800, mana: mana, recovery: 0, support_limit: sockets}
      options = challenge(s, d, 1)
      assert {initial, _, final, _} = Enum.find(options, fn {_, _, c, _} -> c.encounter.fight.metric == :linked end)
      first = initial.encounter.fight.normal
      assert first.attacks == attacks
      assert first.uptime_ms < 1000
      assert first.uptime_ms > 0 == is_binary(setup)
      refute first.breakdown.total
      assert final.encounter.fight.setup == setup

      for side <- [final.encounter.fight, final.encounter.fight.other] do
        assert Enum.any?(side.normal.breakdown.formation.actors, &(&1.id == :squire and &1.linked > 0))
        refute Enum.any?(side.conservative.breakdown.formation.actors, &(&1.id == :squire and &1.linked > 0))
        assert side.normal.breakdown.total.total > 0
      end

      for {a, b} <- Enum.zip(Delivery.runs(initial.encounter.fight), Delivery.runs(final.encounter.fight)) do
        assert b.attacks >= a.attacks and b.attacks > 0
      end

      refute Fight.preserves?(final.encounter, initial.encounter)
      assert {:ok, _} = CharacterPlan.save(s, d, final, "Longer link")
    end
  end

  test "a linked Knight uses the same default dagger projection before and after submission", %{scope: s} do
    d = %{knight(s) | weapon: "dagger", skills: ["SkillGemViperStrike"], target_armour: 1800}
    assert {:ok, %{choices: options}} = CharacterPlan.generate(s, d)
    assert c = Enum.find(options, &(&1.encounter.fight.metric == :linked))
    assert {:ok, view} = CharacterPlan.combat(s, c, %{})
    assert {:ok, submitted} = CharacterPlan.combat(s, c, Explore.Combat.inputs(view))
    assert view.right.skill == "Viper Strike"
    assert submitted.right.output.total > 0
    assert view.right.accountable
    assert submitted.right.output == view.right.output
  end

  test "resource assumptions distinguish zero from automatic and reject invalid inputs", %{scope: s} do
    {:ok, d} = Draft.open(s, "Huntress")
    {:ok, d} = Draft.change(s, d, {:settings, %{"spirit" => "0", "beast_spirit" => "30", "target_armour" => "0"}})
    assert %{"spirit" => "0", "beast_spirit" => "30", "target_armour" => "0"} = Draft.resources(d)
    assert Draft.resources(d, %{"beast_spirit" => "55"})["beast_spirit"] == "55"
    {:ok, reset} = Draft.change(s, d, {:settings, %{"spirit" => ""}})
    refute Map.has_key?(Draft.resources(reset), "spirit")

    for {key, bad} <- [
          {"spirit", "-1"},
          {"spirit", "not a number"},
          {"target_armour", "1000001"},
          {"beast_spirit", "12345"}
        ] do
      assert {:error, :conditions} = Draft.change(s, d, {:settings, %{key => bad}})
    end
  end
end
