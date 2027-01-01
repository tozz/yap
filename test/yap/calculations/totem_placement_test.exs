defmodule Yap.Calculations.TotemPlacementTest do
  use Yap.DataCase, async: true

  alias Yap.Calculations.{Report, Rules}
  alias Yap.Calculations.Mechanics.Knowledge
  import Yap.ExploreFixtures, only: [item: 1, item: 2]
  import Yap.InteractionFixtures
  import Yap.MechanicsFixtures, only: [pins: 0, baseline: 1]

  @arbalest "unique:476"
  @ordinary "base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1"
  @siege "SkillGemArtilleryBallista"
  @artillery "SkillGemRipwireBallista"
  @bond "45202"

  defp crossbow do
    item(@arbalest, %{
      "spirit" => 40,
      "totem_life" => 30,
      "physical_min_per_spirit" => 1,
      "physical_max_per_spirit" => 4
    })
  end

  defp blood_magic(rows, main, keys) do
    input = equipped(rows, %{"main1" => main})
    {:ok, tree} = Yap.Trees.fetch(input.tree_revision)
    nodes = Map.new(~w(51749 7793 18348 19482 36564 8854 46644 46016 24039) ++ keys, &{&1, true})
    {passives, []} = Yap.Calculations.Passives.resolve(tree, input.gear, tree.classes["Witch"], "Witch1", nodes)
    %{input | passives: passives, class: "Witch", ascendancy: "Witch1"}
  end

  defp check(input, spirit, extra \\ %{}) do
    data = run(input, :boss, Map.put(extra, "spirit", to_string(spirit)))
    assert data, "expected a placement check"
    result = Enum.find(data.results, &(&1.key == :ballistas))
    assert result, "expected a Ballista check"
    result
  end

  test "the keystone carries the same price and placement rules on tree and item" do
    for pin <- pins(), source <- [{:passive, @bond}, {:unique, @arbalest}] do
      facts = Knowledge.effects(baseline(pin).knowledge, source)
      assert [effect] = Enum.filter(facts, &(:ancestral_bond in &1.produces))
      assert effect.input_keys == ["keystone_ancestral_bond"]
      assert effect.costs == %{spirit_per_totem: 75}
      assert :placement_charge in effect.prevents
      assert effect.modifies.ancestral_bond == 1
      assert effect.modifies.totem_limit_multiplier == 2
      assert :combat in effect.capabilities
    end

    input = equipped([row(@siege)], %{"main1" => item(@ordinary)}, [@bond])
    assert Report.evaluate(input).totals.ancestral_bond == 1
    changed = put_in(input.passives[@bond].text, ["Totems reserve 90 Spirit each"])
    refute Rules.contributions(changed.passives[@bond], changed)[:ancestral_bond]
  end

  test "the active crossbow places only prepaid Ballistas and scales hits with total Spirit" do
    for gem <- [@siege, @artillery] do
      rows = [row(gem)]

      for nodes <- [[], [@bond]] do
        input = equipped(rows, %{"main1" => crossbow()}, nodes)
        assert Report.evaluate(input).totals.ancestral_bond == 1

        for {spirit, count} <- [{0, 0}, {37, 0}, {38, 1}, {75, 1}, {76, 2}, {138, 2}] do
          facts = check(input, spirit).facts
          assert facts.limit == 2
          assert facts.cost == 38
          assert facts.placed == count
          assert facts.reserved == count * 38
          assert facts.physical == {div(spirit, 10), div(spirit, 10) * 4}
          assert_in_delta facts.life_factor, 0.65 * 1.3, 0.0001
          assert facts.duration_ms == 12_000
          refute Map.has_key?(facts, :damage)
        end
      end

      ordinary = equipped(rows, %{"main2" => item(@ordinary)}, [@bond], weapon_set: "2")
      assert %{limit: 2, cost: 75, placed: 1, capacity: 2, physical: nil} = check(ordinary, 150).facts
      assert %{limit: 1, cost: 0, placed: 1, physical: nil} = check(%{ordinary | passives: %{}}, 0).facts

      for passives <- [[], ["60938"]] do
        unmeasured = check(equipped(rows, %{"main1" => item(@arbalest)}, passives), 100)
        assert %{limit: 2, cost: 38, placed: 2, physical: nil, life_factor: nil} = unmeasured.facts
        assert Enum.any?(unmeasured.lines, &String.contains?(&1, "Totem Life roll"))
      end
    end
  end

  test "other reservations are paid before placing and a support changes both count and duration" do
    rows = [row(@siege, ["SupportGemOverabundance", "SupportGemHardyTotems"]), row("SkillGemWindDancer")]
    input = equipped(rows, %{"main1" => crossbow()})
    assert %{placed: 1, limit: 4, spent: 30, duration_ms: 6000, physical: {10, 40}} = result = check(input, 105).facts
    assert_in_delta result.life_factor, 0.65 * 1.82, 0.0001
    assert %{placed: 2, reserved: 76} = check(input, 106).facts
    assert %{placed: 4, reserved: 152} = check(input, 182).facts

    for support <- ["SupportGemSplinteringTotem", "SupportGemGreatwood"] do
      limited = equipped([row(@artillery, [support])], %{"main1" => crossbow()})
      assert %{placed: 1, limit: 1} = check(limited, 250).facts
    end
  end

  test "checks equipment, encounter restrictions and costs before claiming an action" do
    rows = [row(@siege)]

    for input <- [
          prepare(rows, %{"main1" => crossbow()}),
          equipped(rows, %{"main1" => crossbow()}, [], level: 49),
          equipped(rows, %{"main1" => crossbow()}, ["37523"])
        ] do
      assert check(input, 200).facts.status == :unavailable
    end

    valid = equipped(rows, %{"main1" => crossbow()})
    assert check(valid, 200, %{"mana" => "1"}).facts.status == :unavailable

    ordinary = equipped([row("SkillGemDarkEffigy")], %{"main1" => crossbow()})
    result = run(ordinary, :boss)
    refute result && Enum.any?(result.results, &(&1.key == :ballistas))
  end

  test "each Ballista projection names the shortfall for its next placement, without a second unknown reservation" do
    input = equipped([row(@siege), row(@artillery)], %{"main1" => crossbow()})
    data = run(input, :boss, %{"spirit" => "60"})
    assert [a, b] = for(r <- data.results, r.key == :ballistas, do: r)
    refute a.facts.key == b.facts.key

    for result <- [a, b] do
      assert result.facts.placed == 1
      assert Enum.any?(result.lines, &(&1 =~ "16 more Spirit"))
    end

    refute Enum.any?(data.limits, &String.contains?(&1, "reservations need checking"))
  end

  test "Artillery Strike applies to Ballistas before doubling and each skill supplies its own Life factor" do
    for gem <- [@siege, @artillery] do
      input = equipped([row(gem)], %{"main1" => crossbow()}, ["58817", "60938"])
      facts = check(input, 152).facts
      assert %{placed: 4, limit: 4, reserved: 152} = facts
      assert_in_delta facts.life_factor, 0.65 * 1.46, 0.0001

      plain = equipped([row(gem)], %{"main1" => item(@ordinary)}, ["58817", "26339"])
      assert %{limit: 2, placed: 1, life_factor: 0.65} = check(plain, 0).facts
      capped = equipped([row(gem, ["SupportGemGreatwood"])], %{"main1" => crossbow()}, ["58817"])
      assert %{limit: 1, placed: 1} = check(capped, 152).facts
    end
  end

  test "a directed Ballista can use a separate projectile attack on the same set" do
    input = equipped([row(@siege), row("SkillGemPermafrostBolts")], %{"main1" => crossbow()}, ["37523"])
    result = check(input, 152)
    assert %{limit: 4, placed: 4} = result.facts
    assert Enum.any?(result.lines, &String.contains?(&1, "Permafrost Bolts"))

    limited =
      equipped([row(@siege), row("SkillGemGlacialBolt", ["SupportGemHitAndRun"])], %{"main1" => crossbow()}, ["37523"])

    assert check(limited, 152).facts.status == :unavailable

    held = %{input | scaling: Map.delete(input.scaling, Enum.at(input.skills, 1).id)}
    assert check(held, 152).facts.status == :unavailable
  end

  test "a preview never counts repeated paid cycles in place of reserved totems" do
    focus = %{effect: :lead, skills: [@siege], extra: [], spirit: 60}
    input = equipped([row(@siege)], %{"main1" => crossbow()})

    for {spirit, n} <- [{0, 0}, {37, 0}, {76, 2}] do
      data = run(input, :boss, %{"spirit" => to_string(spirit)}, fight: focus)
      assert Enum.any?(data.results, &(&1.key == :ballistas and &1.facts.placed == n))
      refute match?(%{metric: :rotation, normal: %{count: m}} when m > 0, data.fight)
    end
  end

  test "pricing verified Ballistas doesn't erase the unknown reservation of a different Totem" do
    input = equipped([row(@siege), row("SkillGemDarkEffigy")], %{"main1" => crossbow()})
    result = check(input, 180)
    assert result.facts.status == :unavailable
    assert result.summary =~ "Dark Effigy"
  end

  test "a directed Ballista needs a payable attack even when the placement is affordable" do
    direct = fn attacks ->
      rows = [row(@artillery) | Enum.map(attacks, &row/1)]
      input = equipped(rows, %{"main1" => crossbow()}, ["37523"])
      check(input, 152, %{"mana" => "100"})
    end

    blocked = direct.(["SkillGemPlasmaBlast"])
    assert blocked.facts.status == :unavailable
    assert blocked.summary =~ "Mana"
    payable = direct.(["SkillGemPlasmaBlast", "SkillGemPermafrostBolts"])
    assert payable.facts.directed_by == "Permafrost Bolts"
    assert payable.facts.placed == 4
  end

  test "only supports linked to the placement affect its duration" do
    for skill <- [@siege, @artillery],
        swift <- ~w(SupportGemSwiftAffliction SupportGemSwiftAfflictionTwo SupportGemSwiftAfflictionThree) do
      input = equipped([row(skill, [swift])], %{"main1" => crossbow()})
      assert check(input, 100).facts.duration_ms == 12_000

      both = equipped([row(skill, [swift, "SupportGemPersistence"])], %{"main1" => crossbow()})
      assert check(both, 100).facts.duration_ms == 15_600
    end
  end

  test "Blood Magic cannot spend reserved Life to place or direct a Ballista" do
    for {keys, rows, blocked} <- [
          {[], [row(@siege)], "Siege Ballista"},
          {["37523"], [row(@siege), row("SkillGemPermafrostBolts")], "Cannons, Ready!"}
        ] do
      input = blood_magic(rows, crossbow(), keys)
      result = check(input, 100, %{"life" => "300"})
      assert %{status: :unavailable} = result.facts
      assert result.summary =~ "Life"
      assert result.summary =~ blocked
      assert check(input, 100, %{"life" => "20000"}).facts.placed >= 1
    end
  end

  test "a spell alongside a Ballista uses the same unreserved pool" do
    input = blood_magic([row(@siege), row("SkillGemSpark")], crossbow(), [])
    projection = run(input, :boss, %{"life" => "300", "spirit" => "100"})
    burst = Enum.find(projection.results, &(&1.key == "SkillGemSpark"))
    assert %{paid: 0, after_burst: %{life: 3}} = burst.facts
  end

  test "a priced placement and an observed companion agree on the reopened fight budget" do
    input = equipped([row(@siege), row("SkillGemTameBeast")], %{"main1" => crossbow()})
    data = run(input, :boss, %{"spirit" => "250", "beast_spirit" => "30"}, fight: :equipped)
    assert %{placed: 2, spent: 30, reserved: 76} = Enum.find(data.results, &(&1.key == :ballistas)).facts
    assert %{unknown: [], spent: 106, issue: nil} = data.fight.reservation

    unmeasured = run(input, :boss, %{"spirit" => "250"}, fight: :equipped)
    assert "Tame Beast" in unmeasured.fight.reservation.unknown
  end

  test "alternative placements share one pool after the companion price is known" do
    input = equipped([row(@siege), row("SkillGemTameBeast")], %{"main1" => crossbow()})
    preview = run(input, :boss, %{"spirit" => "250", "beast_spirit" => "30"})
    refute Enum.any?(preview.limits, &String.contains?(&1, "Tame Beast"))

    both = equipped([row(@siege), row(@artillery), row("SkillGemTameBeast")], %{"main1" => crossbow()})
    alternatives = run(both, :boss, %{"spirit" => "250", "beast_spirit" => "30"}, fight: :equipped)
    assert %{unknown: [], spent: 106, issue: nil} = alternatives.fight.reservation
  end

  test "neither source of Bond allows a paid totem rotation below its minimum reservation" do
    order = ~w(SkillGemEssenceDrain SkillGemDarkEffigy)
    focus = %{effect: :rotation, skills: order, order: order, extra: [], spirit: 100}

    for {items, pins, minimum} <- [{%{"main1" => crossbow()}, [], 38}, {%{}, [@bond], 75}] do
      input = equipped(Enum.map(order, &row/1), items, pins)
      data = run(input, :boss, %{"spirit" => to_string(minimum - 1)}, fight: focus)
      assert data.fight.normal.count == 0
      assert data.fight.reservation.missing == 1

      funded = run(input, :boss, %{"spirit" => to_string(minimum)}, fight: focus)
      assert funded.fight.uncertain
      assert funded.fight.reservation.spent == minimum
      assert "Dark Effigy" in funded.fight.reservation.unknown
    end
  end

  test "a passive removing Spirit cannot be fixed by entering a larger pool" do
    input = equipped([row(@siege)], %{"main1" => crossbow()}, ["14793"])
    result = check(input, 9999)
    assert %{status: :unavailable} = result.facts
    assert result.summary =~ "no Spirit"
    refute Enum.any?(result.lines, &String.contains?(&1, "more Spirit"))
  end

  test "the directing attack uses the channelling cost of the shot" do
    rows = [row(@artillery), row("SkillGemPlasmaBlast")]
    plain = equipped(rows, %{"main1" => crossbow()}, ["37523"])
    channel = equipped(rows, %{"main1" => crossbow()}, ["37523", "15435"])

    assert check(plain, 152, %{"mana" => "97"}).facts.status == :unavailable
    assert check(channel, 152, %{"mana" => "96"}).facts.status == :unavailable
    assert check(channel, 152, %{"mana" => "97"}).facts.directed_by == "Plasma Blast"
  end

  test "the lower bound for a Meta totem includes its own reservation modifiers" do
    for {skill, minimum} <- [{"SkillGemMortarCannon", 65}, {"SkillGemDarkEffigy", 68}] do
      input = equipped([row(skill), row("SkillGemTameBeast")], %{"main1" => crossbow()}, ["42245"])
      values = %{"spirit" => to_string(minimum), "beast_spirit" => "30"}
      data = run(input, :boss, values, fight: :equipped)
      assert %{spent: ^minimum, missing: 0, unknown: [_]} = data.fight.reservation
      assert data.fight.uncertain
      short = run(input, :boss, %{values | "spirit" => to_string(minimum - 1)}, fight: :equipped)
      assert short.fight.reservation.missing == 1
    end
  end

  test "Shockwave Totem and its slam share the unreserved Life pool" do
    mace = item("base:Metadata/Items/Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace1")
    rows = [row("SkillGemSuperchargedSlam", ["SupportGemJaggedGroundTwo"]), row("SkillGemShockwaveTotem")]
    input = blood_magic(rows, mace, [])

    for {life, paid} <- [{"300", false}, {"20000", true}] do
      data = run(input, :boss, %{"life" => life})
      assert %{facts: %{paid: ^paid, opportunity: ^paid}} = Enum.find(data.results, &(&1.key == :ground_eruption))
    end
  end
end
