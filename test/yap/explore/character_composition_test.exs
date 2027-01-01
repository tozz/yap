defmodule Yap.Explore.CharacterCompositionTest do
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.{Builds, Explore, Trees}
  alias Yap.Builds.Skills
  alias Yap.Calculations.Mechanics.{Support, SupportSets, SupportStats}
  alias Yap.Calculations.Synergies.Links
  alias Yap.Explore.CharacterPlan
  alias Yap.ExploreFixtures, as: Fixture
  alias Yap.Explore.CharacterPlan.{Candidates, Draft, EquipmentPlans, Partnerships, Utility}
  alias Yap.Explore.Leveling.Sockets
  import Yap.UsersFixtures

  setup do
    scope = user_scope_fixture()
    {:ok, base} = Draft.open(scope, "Monk")
    {:ok, draft} = Draft.change(scope, base, {:settings, %{"ascendancy" => "Monk3", "style" => "melee"}})
    %{scope: scope, draft: draft}
  end

  defp row(id), do: %{"id" => id, "supports" => [], "set" => "all"}
  defp keys(rows), do: Enum.map(rows, & &1["id"])

  @tag timeout: 180_000
  test "a melee Monk composes the unlocked payoff with several distinct attacks on both releases", %{scope: scope} do
    for version <- ~w(1.0.0c 1.0.1), scenario <- [:packs, :boss] do
      tree = Enum.find(Trees.versions(), &(&1.version == version))
      {:ok, base} = Draft.open(scope, "Monk", tree.revision)
      d = %{base | ascendancy: "Monk3", style: "melee", scenario: scenario}
      {:ok, ctx} = Draft.load(scope, d)
      assert {:ok, result} = CharacterPlan.plan(scope, d)
      leads = Enum.uniq_by(result.choices, &Candidates.family(&1.direction))
      assert length(leads) == 4
      assert Enum.any?(leads, &(&1.direction[:chain] == :decay))

      assert thunder = Enum.find(leads, &(&1.direction[:sequence] == {:falling_thunder, :power}))
      assert %{metric: :rotation, normal: normal} = thunder.encounter.fight
      assert thunder.encounter.fight.label == "Tempest Flurry → Siphoning Strike → Falling Thunder"
      assert normal.first_ms == 2000
      refute Yap.Calculations.Fight.quality(thunder.encounter)

      for pick <- leads do
        skills = pick.plan["skills"]
        assert pick.budget.ascendancy == 8
        assert Enum.count(pick.branches, & &1.verified) >= 3, pick.direction.title
        assert Enum.any?(pick.branches, &(&1.key == "34817" and &1.verified))
        assert pick.plan["allocated"]["52395"] == "664"
        assert Skills.valid?(ctx.tree, ctx.gems, pick.plan)
        assert length(skills) >= 3
        assert length(hd(skills)["supports"]) == 5
        assert Enum.all?(skills, &(length(&1["supports"]) <= 5))
        assert pick.reservation.base <= 60
        assert pick.reservation.unknown == []
        assert hd(pick.sequence.steps).name == "Herald of Chayula"
        assert List.last(pick.sequence.steps).name == "Dreamer's Wrath"
        assert Enum.any?(pick.sequence.steps, &(&1.name == ctx.gems[hd(skills)["id"]]["name"]))
        refute Enum.any?(skills, &String.contains?(&1["id"], "HeraldOfChayula"))
        if scenario == :boss, do: refute("SkillGemHeraldOfPlague" in keys(skills))
        assert {:ok, id} = CharacterPlan.save(scope, d, pick, pick.direction.title)
        assert {:ok, ws} = Explore.open(scope, id)
        assert ws.plan["skills"] == skills
        assert ws.plan["allocated"] == pick.plan["allocated"]
        assert Builds.load(scope, id)["notes"] =~ "Dreamer's Wrath"
      end
    end
  end

  test "three to four sockets replaces an exact-count link and still fills the fifth", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)
    starter = row("SkillGemBloodiedBlade")

    links =
      for count <- 1..5, into: %{} do
        {:ok, [host]} = SupportSets.fit(ctx, [starter], %{limit: count, trade: true})
        assert length(host["supports"]) == count
        assert Skills.valid?(ctx.tree, ctx.gems, %{"allocated" => %{}, "skills" => [host]})
        {count, host["supports"]}
      end

    assert links[1] == ["SupportGemUhtredsExodus"]
    assert "SupportGemUhtredsOmen" in links[2]
    assert "SupportGemUhtredsAugury" in links[3]
    assert links[3] -- links[4] == ["SupportGemUhtredsAugury"]
    refute Enum.any?(links[5], &ctx.gems[&1]["lineage"])
    {:ok, [ssf]} = SupportSets.fit(ctx, [starter], %{limit: 3, trade: false})
    assert length(ssf["supports"]) == 3
    refute Enum.any?(ssf["supports"], &ctx.gems[&1]["lineage"])
    assert {:error, :support_limit} = Draft.change(scope, d, {:settings, %{"support_limit" => "6"}})
    assert {:error, :support_limit} = Draft.change(scope, d, {:settings, %{"support_limit" => "0"}})
  end

  test "ordinary support groups can change at four sockets without a Lineage gem", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)
    rows = [row("SkillGemArtilleryBallista")]

    assert {:ok, [three]} = SupportSets.fit(ctx, rows, %{limit: 3, trade: false})
    assert {:ok, [four]} = SupportSets.fit(ctx, rows, %{limit: 4, trade: false})
    assert length(three["supports"]) == 3
    assert length(four["supports"]) == 4
    assert three["supports"] -- four["supports"] == ["SupportGemMagnifiedEffectTwo"]
    assert Enum.sort(four["supports"] -- three["supports"]) == ~w(SupportGemHardyTotemsTwo SupportGemPersistenceTwo)
    refute Enum.any?(three["supports"] ++ four["supports"], &ctx.gems[&1]["lineage"])
  end

  test "reserve mandatory links before competing for spare sockets and never split the trigger", %{
    scope: scope,
    draft: d
  } do
    {:ok, ctx} = Draft.load(scope, d)
    key = "SkillGemTwister"
    required = ~w(SupportGemRetort SupportGemLunarBombardment)
    opts = %{limit: 1, required: %{key => required}, trade: true}
    assert {:error, :support_limit} = SupportSets.fit(ctx, [row(key)], opts)
    assert {:ok, [two]} = SupportSets.fit(ctx, [row(key)], %{opts | limit: 2})
    assert two["supports"] == required
    assert {:ok, [five]} = SupportSets.fit(ctx, [row(key)], %{opts | limit: 5})
    assert length(five["supports"]) == 5
    assert Enum.take(five["supports"], 2) == required
  end

  test "charge links need a guaranteed trigger on the same set", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)
    first = row("SkillGemCombatFrenzy")
    second = %{row("SkillGemWhirlingSlash") | "set" => "1", "supports" => ["SupportGemPin"]}
    opts = %{required: %{second["id"] => second["supports"]}}
    {:ok, [solo]} = SupportSets.fit(ctx, [first], opts)
    assert solo["supports"] == []
    {:ok, [other, _]} = SupportSets.fit(ctx, [%{first | "set" => "2"}, second], opts)
    assert other["supports"] == []
    {:ok, [same, _]} = SupportSets.fit(ctx, [%{first | "set" => "1"}, second], opts)
    assert same["supports"] == ["SupportGemProfusionTwo"]
    {:ok, [early, _]} = SupportSets.fit(ctx, [%{first | "set" => "1"}, second], Map.put(opts, :tier, 2))
    assert early["supports"] == ["SupportGemProfusion"]

    slash = row(second["id"])
    {:ok, [optional, unpinned]} = SupportSets.fit(ctx, [first, %{second | "set" => "all"}])
    refute "SupportGemPin" in unpinned["supports"]
    assert optional["supports"] == []
    {:ok, [guaranteed, pinned]} = SupportSets.fit(ctx, [first, slash], opts)
    assert "SupportGemPin" in pinned["supports"]
    assert guaranteed["supports"] == same["supports"]
    {:ok, [free, without]} = SupportSets.fit(ctx, [first, slash], %{effects: %{all_hits_pin: 1}})
    refute "SupportGemPin" in without["supports"]
    assert free["supports"] == same["supports"]
    {:ok, [blocked, _]} = SupportSets.fit(ctx, [first, slash], %{effects: %{all_hits_pin: 1, no_immobilise: 1}})
    assert blocked["supports"] == []

    element = %{weapon_damage: ["fire"]}
    {:ok, [no_pin, _]} = SupportSets.fit(ctx, [first, slash], Map.put(opts, :effects, element))
    assert no_pin["supports"] == []
    {:ok, [chainsting, _]} = SupportSets.fit(ctx, [first, slash], %{effects: Map.put(element, :all_hits_pin, 1)})
    assert chainsting["supports"] == same["supports"]

    attacks = Enum.map(~w(SkillGemFallingThunder SkillGemSiphoningStrike SkillGemTempestFlurry), &row/1)
    prefer = %{"SkillGemFallingThunder" => ["SupportGemPerpetualCharge"]}
    {:ok, [full | _]} = SupportSets.fit(ctx, attacks, %{prefer: prefer})
    assert "SupportGemTwofold" in full["supports"]
    assert "SupportGemPerpetualCharge" in full["supports"]
    {:ok, [lost | _]} = SupportSets.fit(ctx, attacks, %{prefer: prefer, effects: %{storm_lord: true}})
    refute "SupportGemTwofold" in lost["supports"]
    refute "SupportGemPerpetualCharge" in lost["supports"]

    for key <- ~w(25520 33979) do
      effects = Draft.effects(ctx, %{Draft.objective(d) | pins: %{key => true}})
      assert {:ok, [thunder, siphon, _]} = SupportSets.fit(ctx, attacks, %{prefer: prefer, effects: effects})
      refute "SupportGemTwofold" in thunder["supports"]
      refute "SupportGemPerpetualCharge" in thunder["supports"]
      refute "SupportGemProfusionTwo" in siphon["supports"]
      assert {:ok, [frenzy, _]} = SupportSets.fit(ctx, [first, slash], Map.put(opts, :effects, effects))
      assert frenzy["supports"] == []
    end
  end

  test "whole link groups may stack ordinary Viper poison but never offer the same trade with Lethal", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Shadow")
    {:ok, ctx} = Draft.load(scope, d)
    key = "SkillGemViperStrike"
    opts = %{alternatives: true, elemental: true, all_hits: true}
    {:ok, %{^key => groups}} = SupportSets.fit(ctx, [row(key)], opts)
    assert links = Enum.find(groups, &("SupportGemComorbidity" in &1))
    selected = opts |> Map.delete(:alternatives) |> Map.put(:selected, %{key => links})
    assert {:ok, [%{"supports" => ^links}]} = SupportSets.fit(ctx, [row(key)], selected)
    blocked = Map.put(opts, :effects, %{lethal: 1})
    {:ok, other} = SupportSets.fit(ctx, [row(key)], blocked)
    refute Enum.any?(other[key] || [], &("SupportGemComorbidity" in &1))
    assert {:error, :skills} = SupportSets.fit(ctx, [row(key)], Map.put(selected, :effects, blocked.effects))
  end

  test "elemental tags cannot justify halving a different element on the fitted bow", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)

    for {damage, expected} <- [{["fire"], false}, {["fire", "cold"], false}, {["cold"], true}, {["physical"], true}] do
      opts = %{effects: %{weapon_damage: damage}}
      assert {:ok, [host]} = SupportSets.fit(ctx, [row("SkillGemFreezingSalvo")], opts)
      assert length(host["supports"]) == 5
      assert "SupportGemColdInfusion" in host["supports"] == expected
    end
  end

  test "poison supports and actions need eligible damage on their own attack", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)
    fire = %{weapon_damage: ["fire"]}
    dir = %{mechanic: nil, weights: %{}}

    for id <- ~w(SkillGemViperStrike SkillGemPoisonBurstArrow) do
      opts = %{effects: fire, stacks: true}
      assert {:ok, [host]} = SupportSets.fit(ctx, [row(id)], opts)
      assert length(host["supports"]) == 5

      for link <- ~w(SupportGemDeadlyPoisonTwo SupportGemComorbidity SupportGemSwiftAfflictionTwo) do
        refute link in host["supports"]
      end

      extra = Utility.suggest(ctx, dir, [id], nil, fire)
      assert "SkillGemElementalWeakness" in extra
      refute "SkillGemHeraldOfPlague" in extra

      assert {:ok, [working]} = SupportSets.fit(ctx, [row(id)], Map.put(opts, :all_hits, true))
      assert "SupportGemDeadlyPoisonTwo" in working["supports"]
      assert "SkillGemHeraldOfPlague" in Utility.suggest(ctx, %{dir | mechanic: :all_hits}, [id], nil, fire)
    end
  end

  test "conversion, weapon restrictions and gains affect both curses and support families", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)

    for {id, effects, curse, forbidden} <- [
          {"SkillGemLightningArrow", %{voltaxic: 1}, "SkillGemDespair",
           ["Elemental Armament", "Elemental Penetration"]},
          {"SkillGemLightningRod", %{voltaxic: 1}, "SkillGemDespair",
           ["Elemental Armament", "Elemental Penetration", "Heft"]},
          {"SkillGemSpark", %{elemental_to_chaos: 1}, "SkillGemDespair", ["Elemental Penetration", "Shock"]},
          {"SkillGemFlameblast", %{elemental_to_chaos: 1}, "SkillGemDespair", ["Ignite", "Eternal Flame"]},
          {"SkillGemTempestFlurry", %{elemental_to_chaos: 1}, "SkillGemDespair", ["Shock"]},
          {"SkillGemIceStrike", %{cold_to_lightning: 1}, "SkillGemElementalWeakness", ["Freeze"]},
          {"SkillGemStormcallerArrow", %{storm_lord: true}, "SkillGemElementalWeakness", ["Shock"]},
          {"SkillGemWhirlingSlash", %{skysliver: 1}, "SkillGemElementalWeakness", ["Heft"]},
          {"SkillGemKillingPalm", %{sentry: 1}, "SkillGemElementalWeakness", ["Heft"]}
        ] do
      assert [^curse | _] = Utility.suggest(ctx, %{weights: %{}, mechanic: nil}, [id], nil, effects)

      for count <- [2, 4, 5] do
        {:ok, [result]} = SupportSets.fit(ctx, [row(id)], %{effects: effects, limit: count})
        families = Enum.flat_map(result["supports"], &ctx.gems[&1]["families"])
        refute Enum.any?(forbidden, &(&1 in families)), inspect({id, effects, families})
      end
    end

    {:ok, [extra]} = SupportSets.fit(ctx, [row("SkillGemLightningArrow")], %{effects: %{voltaxic: 1, extra_fire: 25}})
    assert "SupportGemPrimalArmamentTwo" in extra["supports"]

    for effects <- [
          %{},
          %{voltaxic: 1},
          %{only_fire: 1, three_dragons: 1},
          %{elemental_to_chaos: 1, all_damage_can_shock: true}
        ] do
      {:ok, [result]} = SupportSets.fit(ctx, [row("SkillGemStormcallerArrow")], %{effects: effects})
      assert "SupportGemConduction" in result["supports"]
    end
  end

  test "an elemental gear target cannot override the measured hit on either weapon set", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)

    rows = [
      %{row("SkillGemViperStrike") | "set" => "1"},
      %{row("SkillGemWhirlingBlades") | "set" => "2"}
    ]

    opts = %{
      all_hits: true,
      elemental: true,
      by_set: %{"1" => %{weapon_damage: ["physical"]}, "2" => %{weapon_damage: ["fire"]}}
    }

    assert {:ok, [physical, fire]} = SupportSets.fit(ctx, rows, opts)
    assert length(physical["supports"]) == 5
    refute "SupportGemPrimalArmamentTwo" in physical["supports"]
    assert "SupportGemPrimalArmamentTwo" in fire["supports"]
    refute "SupportGemHeft" in fire["supports"]

    assert {:ok, [target, _]} = SupportSets.fit(ctx, rows, Map.delete(opts, :by_set))
    assert "SupportGemPrimalArmamentTwo" in target["supports"]

    for stacks <- [1, 2] do
      assert {:ok, [converted]} =
               SupportSets.fit(ctx, [row("SkillGemWhirlingBlades")], %{
                 effects: %{only_fire: stacks},
                 prefer: %{"SkillGemWhirlingBlades" => ["SupportGemHeft"]}
               })

      refute "SupportGemHeft" in converted["supports"]
    end
  end

  defp fire_dagger(scope) do
    {:ok, base} = Draft.open(scope, "Shadow")
    d = %{base | ascendancy: "Shadow1", style: "melee", scenario: :boss, use_owned: true, weapon: "dagger"}
    {:ok, d} = Draft.change(scope, d, {:rule, {:require, "base:Metadata/Items/Armours/Shields/FourShieldStr1"}})
    fire = Fixture.measured_dagger(fire: {40, 50})
    {:ok, ws} = Explore.change(scope, Fixture.workspace(scope), {:spare, nil, fire, "main1", :current, "1"})
    [copy] = Map.keys(ws.items)
    {d, copy}
  end

  @tag timeout: 120_000
  test "a weapon chosen from the stash refits the utility skills, notes and supports before saving", %{scope: scope} do
    {d, copy} = fire_dagger(scope)
    blades = %{d | skills: ["SkillGemWhirlingBlades"]}
    assert {:ok, result} = CharacterPlan.plan(scope, blades)
    assert choice = Enum.find(result.choices, &(&1.equipment.copies["main1"] == copy))
    assert "SkillGemElementalWeakness" in keys(choice.plan["skills"])
    assert "SkillGemAttrition" in keys(choice.plan["skills"])
    assert "SupportGemPrimalArmamentTwo" in hd(choice.plan["skills"])["supports"]
    assert choice.plan["notes"] =~ "Elemental Weakness"
    refute choice.plan["notes"] =~ "Vulnerability"
    assert {:ok, id} = CharacterPlan.save(scope, blades, choice, "Fire dagger")
    assert Builds.load(scope, id)["skills"] == choice.plan["skills"]
    assert {:ok, saved} = Explore.open(scope, id)
    assert saved.slots["main1"] == copy
  end

  @tag timeout: 120_000
  test "a fire-only dagger needs a verified source for poison even when the ring is required", %{scope: scope} do
    {d, copy} = fire_dagger(scope)
    {:ok, required} = Draft.change(scope, %{d | skills: ["SkillGemViperStrike"]}, {:rule, {:require, Fixture.dagger()}})
    assert {:ok, %{choices: [first | _] = choices}} = CharacterPlan.plan(scope, required)
    assert first.equipment.copies["main1"] == copy
    assert first.direction.mechanic == :all_hits

    # A pure fire weapon can also poison through a planned chaos gain.
    # This never proves an amount or makes the target an owned ring.
    using_gain = Enum.filter(choices, &(&1.direction.mechanic in [:stack, :necrotic]))
    assert using_gain != []

    {:ok, ring} = Draft.change(scope, required, {:rule, {:require, "unique:169"}})
    {:ok, ring} = Draft.change(scope, ring, {:rule, {:exclude, "unique:97"}})
    assert {:ok, %{choices: [_ | _] = with_ring}} = CharacterPlan.plan(scope, ring)

    for choice <- using_gain ++ with_ring do
      assert choice.equipment.copies["main1"] == copy
      assert "unique:169" in choice.equipment.drops
      assert Enum.any?(choice.encounter.results, &(&1.key == :poison and &1.summary =~ "if eligible"))
      assert is_nil(Yap.Calculations.Fight.quality(choice.encounter))
      assert "SkillGemDespair" in keys(choice.plan["skills"])
      assert "SupportGemDeadlyPoisonTwo" in hd(choice.plan["skills"])["supports"]
      assert choice.plan["notes"] =~ "Ming's Heart"
      assert choice.plan["notes"] =~ "extra chaos to poison"
    end

    {:ok, excluded} = Draft.change(scope, required, {:rule, {:exclude, "unique:169"}})
    assert {:ok, %{choices: without_ring}} = CharacterPlan.plan(scope, excluded)
    assert Enum.any?(without_ring, &(&1.direction.mechanic == :all_hits))
    refute Enum.any?(without_ring, &(&1.direction.mechanic in [:stack, :necrotic]))

    assert "SupportGemDeadlyPoisonTwo" in hd(first.plan["skills"])["supports"]
    assert {:ok, _} = CharacterPlan.save(scope, required, first, "Poison with Plaguefinger")
  end

  test "an untargetable swarm cannot donate life to Minion Pact", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)
    drain = row("SkillGemEssenceDrain")
    {:ok, [swarm, _]} = SupportSets.fit(ctx, [drain, row("SkillGemRavenousSwarm")])
    refute "SupportGemMinionPactTwo" in swarm["supports"]
    {:ok, [real, _]} = SupportSets.fit(ctx, [drain, row("SkillGemSkeletalSniper")])
    assert "SupportGemMinionPactTwo" in real["supports"]
  end

  test "rank overrides and new effects cannot quietly become free or neutral", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)
    charge = ctx.gems["SupportGemPerpetualCharge"]["id"]
    speed = ctx.gems["SupportGemMartialTempoTwo"]["id"]
    scaling = Yap.Gems.Scaling.reviewed(d.gem_revision, [charge, speed])
    [main] = scaling[charge]["effects"]
    assert %{factor: 1.3} = Support.payment([main])
    assert %{factor: 1.3} = Support.payment([put_in(main, ["static", "cost_multiplier"], 100)])
    assert %{factor: 1.5} = Support.payment([put_in(main, ["static", "cost_multiplier"], 150)])
    tempo = scaling[speed]["effects"]
    assert SupportStats.separate_from_hit?(tempo)

    refute SupportStats.separate_from_hit?(
             put_in(tempo, [Access.at(0), "stat_sets", Access.at(0), "static", "damage_multiplier"], 350)
           )
  end

  test "a locked third companion does not strip the other skills of their supports", %{scope: scope} do
    {:ok, base} = Draft.open(scope, "Huntress")
    draft = %{base | ascendancy: "Huntress2", style: "summons"}
    assert {:ok, result} = CharacterPlan.plan(scope, draft)
    assert choice = Enum.find(result.choices, &(&1.direction.mechanic == :three))
    assert {:ok, guide} = CharacterPlan.progression(scope, choice)
    stage = List.last(guide.stages)
    assert stage.level == 68
    assert [%{cost: %{companions: companions}}] = stage.sets
    assert length(companions) == 2
    assert [attack | rest] = stage.snapshot["skills"]
    assert attack["id"] == hd(choice.plan["skills"])["id"]
    refute Enum.any?(rest, &(&1["id"] == "SkillGemSnipersMark"))
    assert length(attack["supports"]) == stage.links
    assert Enum.all?(rest, &(&1["supports"] != []))
  end

  test "a reservation on Set II stays with its trigger as the character levels", %{scope: scope} do
    {:ok, base} = Draft.open(scope, "Witch")
    {:ok, draft} = Draft.change(scope, base, {:settings, %{"ascendancy" => "Witch2", "style" => "caster"}})
    draft = %{draft | skills: ~w(SkillGemOrbOfStorms SkillGemEmberFusillade SkillGemRagingSpirits)}

    assert {:ok, result} = CharacterPlan.plan(scope, draft)
    assert choice = Enum.find(result.choices, & &1.swap)
    assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemRagingSpirits" and &1["set"] == "2"))
    assert {:ok, guide} = CharacterPlan.progression(scope, choice)
    [first | _] = guide.stages
    assert first.level == 12
    refute Enum.any?(first.snapshot["skills"], &(&1["id"] == "SkillGemRagingSpirits"))
    refute first.snapshot["notes"] =~ "Start with Raging Spirits"
    assert Links.active(first.snapshot["skills"], "2") != []
    last = List.last(guide.stages)

    assert Enum.map(last.snapshot["skills"], &Map.take(&1, ~w(id set))) ==
             Enum.map(choice.plan["skills"], &Map.take(&1, ~w(id set)))

    assert Enum.all?(last.snapshot["skills"], &(length(&1["supports"]) <= last.links))
  end

  test "a staged plan rechecks the available source and the cap before saving", %{scope: scope, draft: draft} do
    {:ok, d} = Draft.change(scope, draft, {:settings, %{"support_limit" => "2"}})
    {:ok, %{choices: [choice | _]}} = CharacterPlan.plan(scope, d)
    assert "SkillGemWitheringPresence" in keys(choice.plan["skills"])
    assert "SupportGemUhtredsOmen" in hd(choice.plan["skills"])["supports"]
    assert {:ok, guide} = CharacterPlan.progression(scope, choice)
    assert length(guide.stages) == 3

    for stage <- guide.stages do
      rows = stage.snapshot["skills"]
      assert stage.links <= 2
      assert Enum.all?(rows, &(length(&1["supports"]) <= stage.links))
      refute Enum.any?(rows, &Enum.any?(&1["supports"], fn key -> String.contains?(key, "Uhtred") end))

      unless stage.snapshot["allocated"]["34817"] do
        refute "SkillGemWitheringPresence" in keys(rows)
        refute "SkillGemDespair" in keys(rows)
      end
    end

    invalid = put_in(choice, [Access.key!(:plan), "skills", Access.at(0), "supports"], [])
    assert {:error, :stale} = CharacterPlan.save(scope, d, invalid, "Modified sockets")
    assert {:error, :stale} = CharacterPlan.save(scope, draft, choice, "Changed cap")
    assert {:ok, id} = CharacterPlan.save(scope, d, choice, "With checkpoints", {guide, %{0 => "First", 2 => "Third"}})
    saved = Builds.load(scope, id)
    assert saved["skills"] == choice.plan["skills"]

    assert Enum.map(saved["milestones"], & &1["skills"]) ==
             Enum.map(Enum.take_every(guide.stages, 2), & &1.snapshot["skills"])
  end

  test "earlier sockets cannot borrow a later glove's poison or a weapon's Pin", %{scope: scope, draft: d} do
    {:ok, ctx} = Draft.load(scope, d)
    state = %{"allocated" => %{}}
    intent = Map.put(d, :direction, %{mechanic: nil})
    ctx = Map.merge(ctx, %{planning: intent, companions: 0, dreamer: false})
    spell = %{row("SkillGemSpark") | "supports" => ~w(SupportGemDeadlyPoisonTwo SupportGemComorbidity)}
    ctx = Map.put(ctx, :target, %{"skills" => [spell]})

    for {level, tier, limit} <- [{12, 2, 1}, {36, 3, 2}, {68, 4, 3}] do
      stage = %{level: level, tier: tier, links: limit}
      rows = Sockets.candidates(ctx, state, stage)
      [chosen] = Sockets.plan(ctx, state, rows, stage, %{})
      assert length(chosen["supports"]) == limit

      for result <- [chosen | Sockets.fallback(ctx, state, rows, stage, %{})] do
        refute Enum.any?(
                 result["supports"],
                 &(&1 in ~w(SupportGemDeadlyPoison SupportGemDeadlyPoisonTwo SupportGemComorbidity))
               )
      end
    end

    ctx = put_in(ctx.planning.direction, %{sequence: {:twister, :fire}, mechanic: nil})
    stage = %{level: 68, tier: 4, links: 3}
    rows = Enum.map(~w(SkillGemTwister SkillGemWhirlingSlash SkillGemCombatFrenzy SkillGemExplosiveSpear), &row/1)
    [_, slash, frenzy, _] = Sockets.plan(ctx, state, rows, stage, %{})
    assert "SupportGemPin" in slash["supports"]
    assert frenzy["supports"] == ["SupportGemProfusion"]
    [_, blocked, uncharged, _] = Sockets.plan(ctx, state, rows, stage, %{only_fire: 1})
    refute "SupportGemPin" in blocked["supports"]
    assert uncharged["supports"] == []
  end

  test "a forced fire conversion rules out physical gear and an infused Lightning wall before routing" do
    only = %{only_fire: 1}
    wall = %{pair: %{event: :lightning_infusion, projectile: "SkillGemIceShot"}}
    assert {:error, :source} = Partnerships.permitted(wall, only)
    assert :ok = Partnerships.permitted(wall, %{})

    for role <- [:physical_pin, :chill_fire] do
      gear = %{equipment_plan: %{targets: [%{role: role}]}}
      assert {:error, :equipment} = EquipmentPlans.permitted(gear, only)
      assert :ok = EquipmentPlans.permitted(gear, %{})
    end
  end
end
