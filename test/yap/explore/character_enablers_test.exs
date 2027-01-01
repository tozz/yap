defmodule Yap.Explore.CharacterEnablersTest do
  use Yap.DataCase, async: true, group: :character_search
  alias Yap.Explore.CharacterPlan
  alias Yap.Calculations.Mechanics.Index
  alias Yap.Explore.CharacterPlan.{Composition, Discovery, Draft, EquipmentPlans}
  import Yap.ExploreFixtures, only: [initial_search: 2]
  import Yap.UsersFixtures

  setup do
    %{scope: user_scope_fixture()}
  end

  defp start(scope, branch, style, skills, targets) do
    {:ok, d} = Draft.open(scope, String.replace(branch, ~r/\d$/, ""))
    {:ok, d} = Draft.change(scope, d, {:settings, %{"ascendancy" => branch, "style" => style}})

    Enum.reduce(targets, %{d | skills: skills}, fn id, d ->
      {:ok, draft} = Draft.change(scope, d, {:rule, {:require, id}})
      draft
    end)
  end

  defp fitted(scope, d, accepts) do
    assert {:ok, result} = initial_search(scope, d)
    assert c = Enum.find(result.choices, accepts), inspect(result.issues)
    assert :ok == elem(CharacterPlan.save(scope, d, c, "Mechanic test"), 0)
    c
  end

  test "a lone boss can justify a Lich curse without credit for explosions on kill", %{scope: s} do
    for {asc, style, skills} <- [
          {"Witch3", "caster", ~w(SkillGemEssenceDrain SkillGemDespair)},
          {"Witch3b", "melee", []}
        ] do
      {:ok, d} = Draft.open(s, "Witch")
      {:ok, d} = Draft.change(s, d, {:settings, %{"ascendancy" => asc, "style" => style}})
      d = %{d | skills: skills, scenario: :boss}
      choice = fitted(s, d, & &1.plan["allocated"]["59"])
      assert choice.budget.ascendancy == 8
      assert Enum.any?(choice.branches, &(&1.key == "59" and &1.verified))
      assert Enum.any?(choice.branches, &(&1.key == "23352" and not &1.verified))
      assert Enum.count(choice.encounter.results, &(&1.facts[:duration] == :infinite)) == 1
    end
  end

  test "lasting curses follow conversion and leave player choices alone", %{scope: s} do
    d = start(s, "Witch3", "melee", [], [])
    d = %{d | scenario: :boss, damage: "physical", pins: %{"18684" => true}}
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(s, d)
    assert Enum.any?(choices, &(&1.direction[:enabler] == "59"))

    for c <- choices do
      refute Enum.any?(c.plan["skills"], &(&1["id"] == "SkillGemVulnerability"))
    end

    explicit = %{d | skills: ~w(SkillGemRollingSlam SkillGemVulnerability)}
    assert {:ok, %{choices: [first | _]}} = initial_search(s, explicit)
    assert Enum.any?(first.plan["skills"], &(&1["id"] == "SkillGemVulnerability"))
  end

  test "a forced purchase is not a second benefit when its trigger is blocked", %{scope: s} do
    for {branch, key, pin} <- [
          {"Shadow1", "22050", "18684"},
          {"Shadow1", "22050", "59451"},
          {"Huntress3", "30233", "56349"}
        ] do
      d = start(s, branch, "caster", ["SkillGemFireball"], [])
      request = %{d | pins: %{key => true, pin => true}, scenario: :boss, weapon: "wand"}
      assert {:ok, %{choices: [first | _]}} = initial_search(s, request)
      assert first.plan["allocated"][key]
      assert Enum.any?(first.branches, &(&1.key == key and not &1.verified))
    end
  end

  test "Martial Artist needs a Combo spender beside a usable Strike", %{scope: s} do
    d = start(s, "Monk1", "melee", ["SkillGemTempestFlurry"], [])
    d = %{d | weapon: "quarterstaff"}
    assert {:ok, %{choices: [_ | _] = solo}} = initial_search(s, d)

    for c <- solo do
      refute Enum.any?(c.branches, &(&1.key in ["41751", "61586"] and &1.verified))
    end

    combo = %{d | skills: ["SkillGemTempestBell" | d.skills]}
    assert {:ok, %{choices: [first | _]}} = initial_search(s, combo)
    assert Enum.count(first.branches, &(&1.key in ["41751", "61586"] and &1.verified)) == 2
  end

  test "Lich alternatives require both a reviewed branch and eligible skills", %{scope: s} do
    alias Yap.Explore.CharacterPlan.Enablers

    ctx = catalogue(s, start(s, "Witch3", "caster", [], []))
    spell = %{skills: ["SkillGemEssenceDrain"], title: "Essence Drain"}
    assert [%{enabler: "59"}, ^spell] = Enablers.expand(ctx, [spell])

    [source] = Index.sources(ctx.index, :persistent_curse)
    held = put_in(ctx.index.providers[:persistent_curse], [%{source | capabilities: [:recognize]}])
    assert [^spell] = Enablers.expand(held, [spell])

    unknown = %{spell | skills: spell.skills ++ ["unavailable"]}
    assert [^unknown] = Enablers.expand(ctx, [unknown])
  end

  test "a Titan can choose between a slam branch and repricing small passives", %{scope: s} do
    d = start(s, "Warrior1", "melee", ~w(SkillGemRollingSlam), ["unique:1"])
    c = fitted(s, d, &(&1.direction[:enabler] == "30115"))
    assert c.equipment.ids["body"] == "unique:1"
    assert c.plan["allocated"]["60634"]
    assert c.plan["allocated"]["30115"]
    assert c.goal.weights.armour_percent >= 8
    assert c.plan["notes"] =~ "Hulking Form improves"
    assert c.budget.ascendancy == 8
    assert Enum.all?(c.branches, & &1.verified)
    refute Map.has_key?(d.pins, "30115")
    assert {:ok, short} = initial_search(s, %{d | ascendancy_points: 3})
    refute Enum.any?(short.choices, & &1.plan["allocated"]["30115"])
  end

  test "short library names still distinguish items before the same Ascendancy", %{scope: s} do
    names =
      for {id, item} <- [{"unique:1", "Blackbraid"}, {"unique:107", "Bushwhack"}] do
        d = start(s, "Warrior1", "area", ~w(SkillGemFallingThunder), [id])
        c = fitted(s, d, &(&1.direction[:enabler] == "30115" and id in EquipmentPlans.ids(&1.direction)))
        assert c.plan["name"] =~ "Falling Thunder"
        assert c.plan["name"] =~ item
        assert c.plan["name"] =~ "Hulking Form"
        c.plan["name"]
      end

    assert names == Enum.uniq(names)
  end

  test "all eight manual targets leave room for the Blood Mage entrance", %{scope: s} do
    d = start(s, "Witch2", "caster", ["SkillGemSpark"], [])
    pins = Map.new(~w(2254 51184 59636 9642 36302 17973 61027 3823), &{&1, true})
    d = %{d | weapon: "wand", level: 90, pins: pins}
    assert {:error, :limit} = Draft.change(s, d, {:pin, "8415", true})
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(s, d)

    for c <- choices do
      assert c.budget.ascendancy == 8
      assert c.plan["allocated"]["8415"]
      assert Map.take(c.plan["allocated"], Map.keys(pins)) == pins
      assert Enum.any?(c.warnings, &(&1 =~ "Life per use"))
    end

    assert {:ok, id} = CharacterPlan.save(s, d, hd(choices), "Full set of targets")
    assert {:ok, ws} = Yap.Explore.open(s, id)
    assert {:ok, tree} = Yap.Trees.fetch(ws.plan["revision"])
    assert {%{pins: ^pins}, false} = Yap.Explore.Goals.restore(tree, d.class, ws.plan, ws.goals)
    assert ws.plan["allocated"]["8415"]
  end

  test "Ascendancy points alone can buy useful effects with no ordinary passive allowance", %{scope: s} do
    d = start(s, "Mercenary2", "caster", ["SkillGemSpark"], [])
    d = %{d | level: 1, campaign: 0, ascendancy_points: 8}
    assert {:ok, %{choices: [c | _]}} = initial_search(s, d)
    assert c.budget.passive == 0
    assert c.budget.ascendancy == 8
    assert Enum.any?(c.branches, & &1.verified)
    assert {:ok, _} = CharacterPlan.save(s, d, c, "Only Ascendancy")
  end

  test "a Blood Mage built around a granted skill uses the full Ascendancy", %{scope: s} do
    d = start(s, "Witch2", "caster", [], [])
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(s, %{d | grant: "26282"})

    for c <- choices do
      assert c.plan["allocated"]["26282"]
      assert c.plan["allocated"]["8415"]
      assert c.budget.ascendancy == 8
    end
  end

  test "Blood Mage plans for the sequence, spell criticals and both Life payments", %{scope: s} do
    d = start(s, "Witch2", "caster", ~w(SkillGemOrbOfStorms SkillGemArc), ["unique:312"])
    c = fitted(s, d, &(get_in(&1.direction, [:pair, :event]) == :lightning_infusion))
    assert c.equipment.ids["off1"] == "unique:312"
    assert c.goal.weights.critical_damage > 0
    assert c.plan["allocated"]["8415"]
    assert c.plan["allocated"]["26383"]
    assert c.budget.ascendancy == 8
    assert Enum.all?(c.branches, & &1.verified)
    assert Enum.any?(c.warnings, &(&1 =~ "Arc · " and &1 =~ "Orb of Storms · " and &1 =~ "Life per use"))
    assert c.plan["notes"] =~ "Collect the Lightning Infusion"
    assert Enum.all?(c.plan["skills"], &(&1["supports"] != []))
  end

  test "an attack, a separate trigger, a weapon gain and poison gloves can drive one tree", %{scope: s} do
    required = ~w(unique:97 unique:344)
    d = start(s, "Shadow1", "ranged", ~w(SkillGemToxicDomain SkillGemLightningArrow), required)

    c =
      fitted(s, d, fn choice ->
        get_in(choice.direction, [:pair, :event]) == :toxic_bloom and
          Enum.sort(EquipmentPlans.ids(choice.direction)) == Enum.sort(required)
      end)

    assert c.equipment.ids["main1"] == "unique:344"
    assert c.equipment.ids["gloves"] == "unique:97"
    assert c.goal.weights.elemental_attack > 0 and c.goal.weights.poison > 0
    assert c.budget.ascendancy == 8
    assert c.plan["allocated"]["19530"]
    assert c.plan["notes"] =~ "cannot inflict elemental ailments"
    [main, trigger | _] = c.plan["skills"]
    assert main["id"] == "SkillGemLightningArrow"
    assert length(main["supports"]) == 5
    assert ~w(SupportGemDeadlyPoisonTwo SupportGemComorbidity) -- main["supports"] == []
    assert trigger["id"] == "SkillGemToxicDomain"
    assert trigger["supports"] != []
    assert Enum.any?(c.encounter.results, &(&1.facts[:pair] == c.direction.pair))
    assert Enum.all?(c.branches, & &1.verified)

    modified = put_in(c.direction.equipment_plan.host, "SkillGemToxicDomain")
    assert {:error, :stale} = CharacterPlan.save(s, d, modified, "Different host")
  end

  test "a three-skill plan keeps the infused projectile and its final timings", %{scope: s} do
    d = start(s, "Witch2", "caster", ~w(SkillGemOrbOfStorms SkillGemFlameWall SkillGemFireball), [])
    c = fitted(s, d, &(get_in(&1.direction, [:pair, :projectile]) == "SkillGemFireball"))
    assert c.instructions =~ "Fireball through"
    assert c.plan["notes"] =~ c.instructions
    result = Enum.find(c.encounter.results, &(&1.facts[:pair] == c.direction.pair))
    assert Enum.all?(result.lines, &(c.instructions =~ &1))
  end

  test "an Undead minion's variable reservation can justify Bones of Ullr without another reservation", %{scope: s} do
    d = start(s, "Witch1", "summons", ["SkillGemSkeletalSniper"], ["unique:110"])

    c =
      fitted(s, d, fn c ->
        c.direction.skills == d.skills and "unique:110" in EquipmentPlans.ids(c.direction)
      end)

    assert c.direction.equipment_plan.host == "SkillGemSkeletalSniper"
    assert c.reservation.base == 0
    assert c.reservation.unknown == ["Skeletal Sniper"]
  end

  test "an ambushing hit requires a real Stealth source and Pin uses the actual boots", %{scope: s} do
    d = start(s, "Shadow1", "melee", ~w(SkillGemShadowAssault), ~w(unique:74))
    c = fitted(s, d, &("unique:74" in EquipmentPlans.ids(&1.direction)))
    assert c.plan["allocated"]["19530"]
    assert c.plan["notes"] =~ "breaks Stealth"
    assert c.plan["allocated"]["42596"]
    assert c.goal.pins["19530"]
    refute d.pins["19530"]
    assert {:ok, result} = initial_search(s, %{d | ascendancy_points: 0})
    refute Enum.any?(result.choices, &("unique:74" in EquipmentPlans.ids(&1.direction)))

    boots = start(s, "Shadow1", "melee", ~w(SkillGemShadowAssault), ~w(unique:107))
    p = fitted(s, boots, &("unique:107" in EquipmentPlans.ids(&1.direction)))
    assert Enum.any?(p.branches, &(&1.key == "20159" and &1.verified))
  end

  test "Shroud can supply an ambush without spending Ascendancy points but an uncharged Eclipse cannot", %{scope: s} do
    d = start(s, "Shadow1", "melee", ~w(SkillGemShadowAssault SkillGemShroud), ["unique:74"])
    d = %{d | ascendancy_points: 0, scenario: :boss}
    ambush = &("unique:74" in EquipmentPlans.ids(&1.direction))
    c = fitted(s, d, ambush)
    refute c.goal.pins["19530"]
    assert c.budget.ascendancy == 0
    assert c.equipment.ids["helmet"] == "unique:74"

    eclipse = %{d | skills: ~w(SkillGemShadowAssault SkillGemEclipse)}
    assert {:ok, result} = initial_search(s, eclipse)
    refute Enum.any?(result.choices, ambush)
  end

  test "Chill and Shock do not need an immobilised enemy", %{scope: s} do
    for {id, skill, element} <- [
          {"unique:302", "SkillGemIceNova", "cold"},
          {"unique:116", "SkillGemSpark", "lightning"}
        ] do
      d = start(s, "Witch2", "caster", [skill], [id, "unique:307"])
      c = fitted(s, %{d | damage: element}, &(id in EquipmentPlans.ids(&1.direction)))
      assert c.equipment.ids["gloves"] == "unique:307"
    end
  end

  test "a Presence hypothesis can only weight stats usable by that Ascendancy", %{scope: s} do
    d = start(s, "Witch2", "caster", ["SkillGemSpark"], ["unique:65"])
    c = fitted(s, %{d | scenario: :boss}, &("unique:65" in EquipmentPlans.ids(&1.direction)))
    assert c.goal.weights.hit_rare_unique > 0
    refute c.goal.weights[:hit_unique]
  end

  test "a hit that cannot Poison never earns a Poison branch by wearing gloves", %{scope: s} do
    d = start(s, "Shadow1", "ranged", ~w(SkillGemPestilentVolley), ~w(unique:97))
    d = %{d | ascendancy_points: 1}

    direct = fn draft, choice ->
      core = Enum.map(choice.plan["skills"], & &1["id"]) -- Composition.extra(choice.direction)

      Enum.sort(core) == Enum.sort(draft.skills) and
        choice.equipment.drops == ["unique:97"]
    end

    alone = fitted(s, d, &direct.(d, &1))
    refute alone.plan["allocated"]["42596"]
    both = %{d | skills: d.skills ++ ["SkillGemWhirlingBlades"]}
    c = fitted(s, both, &direct.(both, &1))
    assert c.plan["allocated"]["42596"]
  end

  test "Voltaxic reprices the Lightning hit and cannot justify the gloves with Chaos", %{scope: s} do
    pair = ~w(SkillGemToxicDomain SkillGemLightningArrow)

    for gloves <- ~w(unique:97 unique:253) do
      d = start(s, "Shadow1", "ranged", pair, ["unique:345", gloves])
      d = %{d | weapon: "bow"}
      assert {:ok, result} = initial_search(s, d)
      selected = Enum.filter(result.choices, &(get_in(&1.direction, [:pair, :payoff]) == "SkillGemLightningArrow"))
      assert selected != []

      for c <- selected do
        assert c.goal.weights.chaos_damage > 0
        refute c.goal.weights[:lightning_damage]
        refute c.goal.weights[:elemental_damage]
        refute c.goal.weights[:elemental_attack]
        refute "unique:97" in EquipmentPlans.ids(c.direction)
      end

      override = %{d | weights: %{lightning_damage: 3}}
      c = fitted(s, override, &(get_in(&1.direction, [:pair, :payoff]) == "SkillGemLightningArrow"))
      assert c.goal.weights.lightning_damage == 3
    end
  end

  test "a verified Pin source can choose the second copy of the same bow", %{scope: s} do
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow4"

    ws =
      Enum.reduce(~w(lightning physical), Yap.ExploreFixtures.workspace(s), fn type, ws ->
        item = Map.put(Yap.ExploreFixtures.item(bow), "damage", %{type => %{"min" => 1, "max" => 2}})
        item = if type == "physical", do: Map.put(item, "required_level", 80), else: item
        {:ok, ws} = Yap.Explore.change(s, ws, {:spare, nil, item, "main1", :current, "1"})
        ws
      end)

    {physical, _} = Enum.find(ws.items, fn {_, item} -> item["damage"]["physical"] end)
    d = start(s, "Shadow1", "ranged", ~w(SkillGemLightningArrow), [bow, "unique:107"])
    c = fitted(s, %{d | weapon: "bow", use_owned: true}, &("unique:107" in EquipmentPlans.ids(&1.direction)))
    assert c.equipment.copies["main1"] == physical
  end

  test "a weapon requirement can select a different owned base before suggesting a purchase", %{scope: s} do
    ws =
      Enum.reduce([{"FourBow1", "lightning"}, {"FourBow4", "physical"}], Yap.ExploreFixtures.workspace(s), fn {base,
                                                                                                               type},
                                                                                                              ws ->
        bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/" <> base
        item = Map.put(Yap.ExploreFixtures.item(bow), "damage", %{type => %{"min" => 1, "max" => 2}})
        {:ok, ws} = Yap.Explore.change(s, ws, {:spare, nil, item, "main1", :current, "1"})
        ws
      end)

    {physical, _} = Enum.find(ws.items, fn {_, item} -> item["damage"]["physical"] end)
    d = start(s, "Shadow1", "ranged", ~w(SkillGemLightningArrow), ["unique:107"])
    c = fitted(s, %{d | weapon: "bow", use_owned: true}, &("unique:107" in EquipmentPlans.ids(&1.direction)))
    assert c.equipment.copies["main1"] == physical
  end

  test "a new anti-ailment restriction prevents the cold-to-fire equipment proposal", %{scope: s} do
    d = start(s, "Witch2", "caster", ~w(SkillGemIceNova), ~w(unique:302 unique:97))
    assert {:ok, result} = initial_search(s, d)
    assert result.choices != []

    for c <- result.choices do
      refute "unique:302" in EquipmentPlans.ids(c.direction)
    end
  end

  defp catalogue(scope, d) do
    alias Yap.Calculations.{Grants, Mechanics.Sources}

    {:ok, ctx} = Draft.load(scope, d)
    {:ok, input} = Yap.Calculations.prepare(Yap.Builds.Plan.new(ctx.tree, d.class, false), d.gear_revision)
    sources = Sources.load(ctx.tree, %{input | scaling_revision: d.gem_revision, ascendancy: d.ascendancy})
    Map.merge(ctx, %{sources: sources, index: Index.load(ctx), owned: %{}, grants: Grants.options(ctx)})
  end

  test "a melee slash needs a projectile source before the tree pursues projectile damage", %{scope: scope} do
    alias Yap.Explore.CharacterPlan.Directions
    draft = %{start(scope, "Duelist1", "melee", [], []) | weapon: "sword"}
    ctx = catalogue(scope, draft)
    options = Directions.candidates(ctx)
    assert solo = Enum.find(options, &(&1.skills == ["SkillGemChargedSlash"] and is_nil(&1[:sequence])))

    storms =
      for %{glory: %{builder: "SkillGemChargedSlash", disk: "SkillGemSandblast"} = cycle} = choice <- options,
          into: %{},
          do: {cycle.storm, choice}

    refute Map.has_key?(solo.weights, :projectile_damage)
    refute Map.has_key?(storms[nil].weights, :projectile_damage)
    assert storms["SkillGemShockAndAwe"].weights.projectile_damage > 0
    assert {:ok, setup} = Directions.setup(put_in(ctx.draft.weights, %{projectile_damage: 9}), solo)
    assert setup.goal.weights.projectile_damage == 9
  end

  test "an optional companion attack gets independent supports against a lone boss", %{scope: s} do
    alias Yap.Explore.CharacterPlan.Directions
    draft = start(s, "Duelist2", "summons", ~w(SkillGemTameBeast SkillGemWolfPack), [])

    for {weapon, attack} <- [{"sword", "SkillGemEngage"}, {"spear", "SkillGemCullTheWeak"}] do
      ctx = catalogue(s, %{draft | weapon: weapon, scenario: :boss})

      assert dir =
               Enum.find(
                 Directions.candidates(ctx),
                 &(&1.mechanic == :two and &1[:companion_attack] == attack and is_nil(&1[:enabler]))
               )

      assert {:ok, setup} = Directions.setup(ctx, dir)
      assert [%{"id" => ^attack, "supports" => [_ | _] = links} | _] = setup.skills

      refute Enum.any?(
               links,
               &(&1 in ~w(SupportGemProfusion SupportGemBehead SupportGemLunarBombardment SupportGemBounty SupportGemTear))
             )

      assert Enum.any?(setup.skills, &(&1["id"] == "SkillGemWolfPack" and &1["supports"] != []))
    end
  end

  test "a chance to make terrain and an extra weapon effect can work on the same slam", %{scope: s} do
    for {id, weapon, count} <- [{"unique:197", "Hrimnor's Hymn", 1}, {"unique:334", "Tidebreaker", 0}] do
      d = start(s, "Warrior1", "area", ~w(SkillGemSuperchargedSlam SkillGemShockwaveTotem), ["unique:517", id])
      assert {:ok, %{choices: [c | _] = choices}} = initial_search(s, d)
      names = Enum.map(choices, & &1.plan["name"])
      assert names == Enum.uniq(names)
      assert c.direction.discovery.effect == :conditional_eruption
      assert Enum.sort(c.direction.discovery.items) == [id, "unique:517"]
      assert c.equipment.ids["main1"] == id
      assert c.equipment.ids["gloves"] == "unique:517"
      assert c.plan["notes"] =~ "successful roll"
      assert c.plan["notes"] =~ weapon
      assert c.plan["name"] =~ "Caged Mammoth"
      assert c.plan["name"] =~ weapon
      assert event = Enum.find(c.encounter.results, &(&1.key == :conditional_eruption))
      assert event.facts.additional_aftershocks == count
      refute Enum.any?(c.encounter.results, &(&1.key == :ground_eruption))
      assert {:ok, _} = CharacterPlan.save(s, d, c, c.plan["name"])
    end
  end

  test "a discovery and its optional item each appear once in the saved name", %{scope: s} do
    d = start(s, "Warrior1", "area", ~w(SkillGemSuperchargedSlam SkillGemShockwaveTotem), ["unique:197"])
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(s, d)
    assert Enum.any?(choices, &(EquipmentPlans.ids(&1.direction) != []))
    assert length(Enum.uniq_by(choices, & &1.plan["name"])) == length(choices)

    for c <- choices do
      assert c.plan["name"] =~ "Hrimnor's Hymn"

      for target <- get_in(c.direction, [:equipment_plan, :targets]) || [] do
        assert length(String.split(c.plan["name"], target.name)) == 2
      end
    end
  end

  defp ranked(scope, d, choose, publish \\ fn _, _ -> :ok end) do
    alias Yap.Explore.CharacterPlan.Search
    ctx = catalogue(scope, d)

    # Hold the outcome constant so this tests the actual survey and
    # ranking with the whole export, independently of the route solver.
    generate = fn dir ->
      actual = choose.(dir)

      {:ok,
       %{
         plan: %{"id" => Ecto.UUID.generate()},
         direction: actual,
         proposal: dir,
         encounter: nil,
         branches: [%{verified: true}, %{verified: true}],
         draft: d,
         budget: %{ascendancy: d.ascendancy_points},
         optional: false,
         swap: actual[:swap]
       }}
    end

    Search.run(ctx, :infinity, publish, generate: generate, refine: fn _ -> :skip end).choices
  end

  test "a full survey retains interactions after fitting four solo variants", %{scope: scope} do
    d = start(scope, "Warrior1", "melee", ~w(SkillGemSuperchargedSlam), [])
    choices = ranked(scope, %{d | weapon: "mace"}, & &1)
    assert Enum.any?(choices, &(&1.direction.skills == d.skills))
    assert Enum.any?(choices, &(get_in(&1.direction, [:discovery, :effect]) == :ground_eruption))
    assert Enum.any?(choices, &(get_in(&1.direction, [:discovery, :effect]) == :conditional_eruption))

    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemGasGrenade SkillGemExplosiveShot), [])
    approaches = for c <- ranked(scope, d, & &1), c.direction[:pair], do: {c.direction.pair.event, not is_nil(c.swap)}
    assert Enum.sort(approaches) == [{:gas_cloud, false}, {:gas_cloud, true}, {:grenade, false}, {:grenade, true}]
  end

  test "a fallback loses the discarded goal and repeated fits keep the first preview ID", %{scope: scope} do
    d = start(scope, "Witch2", "caster", ~w(SkillGemFireball), [])
    d = %{d | weapon: "wand", weights: %{minion_damage: 10, spell_damage: 1}}
    parent = self()
    fallback = %{title: "Fallback", skills: d.skills, weights: %{}, branch: "Witch2", mechanic: nil, item: nil}

    # Model several combinations falling back to the exact same plain
    # action. Their original minion and spell priorities no longer apply.
    choose = fn dir -> if dir[:pair], do: fallback, else: dir end

    report = fn _, result ->
      for c <- result.choices, c.direction == fallback, do: send(parent, {:seen, c.plan["id"]})
    end

    choices = ranked(scope, d, choose, report)

    assert [%{direction: ^fallback, proposal: proposal, plan: %{"id" => id}}] =
             Enum.filter(choices, &(&1.direction == fallback))

    assert proposal[:pair]
    assert_received {:seen, first_id}
    assert first_id == id
    assert List.last(choices).direction == fallback
    assert hd(choices).direction.weights.spell_damage > 0
  end

  test "the conditional opportunity does not depend on a working reliable support", %{scope: s} do
    d = start(s, "Warrior1", "melee", [], [])
    {:ok, ctx} = Draft.load(s, d)
    index = Index.load(ctx)
    held = %{index | providers: Map.delete(index.providers, :jagged_ground)}
    assert Index.paths(held, :ground_eruption) == []
    choices = Discovery.suggestions(Map.merge(ctx, %{owned: %{}, index: held}))
    refute Enum.any?(choices, &(&1.discovery.effect == :ground_eruption))
    assert Enum.any?(choices, &(&1.discovery.effect == :conditional_eruption and &1.discovery.items == ["unique:517"]))
  end

  test "gloves, mace and reliable support supply distinct Titan choices", %{scope: s} do
    for {id, event} <- [{"unique:517", :conditional_eruption}, {"unique:334", :ground_eruption}] do
      d = start(s, "Warrior1", "melee", ~w(SkillGemSuperchargedSlam), [id])
      c = fitted(s, d, &(id in (get_in(&1.direction, [:discovery, :items]) || [])))
      assert Enum.any?(c.encounter.results, &(&1.key == event and &1.facts.opportunity))

      if event == :conditional_eruption do
        assert "SupportGemAftershockTwo" in hd(c.plan["skills"])["supports"]
        refute Enum.any?(c.encounter.results, &(&1.key == :ground_eruption))
      else
        assert Enum.any?(c.encounter.results, &(&1.key == :anchor_drop and &1.facts.triggers == 0))
      end
    end
  end

  test "a bow that magnifies quiver bonuses needs an actual off hand in its plan", %{scope: s} do
    d = start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), ["unique:214"])
    d = %{d | weapon: "bow"}
    c = fitted(s, d, &("unique:214" in EquipmentPlans.ids(&1.direction)))
    assert c.equipment.ids["main1"] == "unique:214"
    assert c.equipment.ids["off1"] == "base:Metadata/Items/Quivers/FourQuiver1"
    priorities = c.plan["gear"]["off1"]["stats"]
    assert "IncreasedAttackSpeed" in priorities
    assert "DamageWithBowSkills" in priorities
    assert "LightningDamage" in priorities
    assert "PhysicalDamage" in priorities
    assert c.plan["notes"] =~ "quiver"
    assert c.plan["notes"] =~ "bow"
    refute c.equipment.copies["main1"]
    assert {:ok, _} = CharacterPlan.encounter(s, c, %{})

    {:ok, d} = Draft.change(s, d, {:rule, {:exclude, c.equipment.ids["off1"]}})
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(s, d)
    assert Enum.all?(choices, &(&1.equipment.ids["off1"] != c.equipment.ids["off1"]))
  end

  test "an unfinished copy leaves an independent bare quiver target available", %{scope: s} do
    base = "base:Metadata/Items/Quivers/FourQuiver1"
    blank = Yap.ExploreFixtures.item(base, %{"life" => 80})
    {:ok, _} = Yap.Explore.change(s, Yap.ExploreFixtures.workspace(s), {:spare, nil, blank, "off1", :current, "1"})
    d = start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), ["unique:214"])

    {:ok, d} =
      Draft.change(
        s,
        %{d | weapon: "bow", use_owned: true},
        {:rule, {:exclude, "base:Metadata/Items/Quivers/FourQuiver2"}}
      )

    assert {:ok, result} = initial_search(s, d)
    assert c = Enum.find(result.choices, &("unique:214" in EquipmentPlans.ids(&1.direction)))
    assert c.equipment.ids["off1"] == base
    refute c.equipment.copies["off1"]
  end

  test "a required quiver pins its base without certifying a player's unfinished copy", %{scope: s} do
    for {base, level} <- [{"FourQuiver2", 8}, {"FourQuiver8", 51}] do
      id = "base:Metadata/Items/Quivers/" <> base
      d = start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), ["unique:214", id])
      d = %{d | weapon: "bow"}
      assert {:ok, result} = initial_search(s, d)
      assert c = Enum.find(result.choices, &("unique:214" in EquipmentPlans.ids(&1.direction)))
      assert c.equipment.ids["off1"] == id
      refute c.equipment.copies["off1"]

      if level == 51 do
        assert {:ok, uncovered} = initial_search(s, %{d | level: 49})
        refute Enum.any?(uncovered.choices, &(&1.equipment.ids["off1"] == id))
      end
    end
  end

  test "a quiver's measured or guaranteed damage complements the expected physical bow hit", %{scope: s} do
    d = start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), [])
    {:ok, ctx} = Draft.load(s, d)
    base = "base:Metadata/Items/Quivers/FourQuiver2"

    raw =
      Map.put(Yap.ExploreFixtures.item(base), "damage", %{"fire" => %{"min" => 4, "max" => 10}})
      |> Map.put("required_level", 8)

    ctx = Map.put(ctx, :inventory, %{items: %{"quiver" => raw}})

    for copies <- [%{}, %{"off1" => "quiver"}] do
      equipment = %{ids: %{"main1" => "unique:214", "off1" => base}, copies: copies}
      assert ~w(physical fire) == Yap.Explore.CharacterPlan.Loadout.weapon_damage(ctx, equipment, "1")
    end
  end

  test "owned bow and quiver copies reopen together, leaving hypothetical targets out of the stash", %{scope: s} do
    bow =
      Yap.ExploreFixtures.item("unique:214", %{"quiver_effect" => 200})
      |> Map.put("damage", %{"physical" => %{"min" => 6, "max" => 9}})

    quiver =
      Yap.ExploreFixtures.item("base:Metadata/Items/Quivers/FourQuiver3", %{"life" => 20})
      |> Map.put("required_level", 16)

    ws = Yap.ExploreFixtures.workspace(s)
    {:ok, ws} = Yap.Explore.change(s, ws, {:spare, nil, bow, "main1", :current, "1"})
    {:ok, _} = Yap.Explore.change(s, ws, {:spare, nil, quiver, "off1", :current, "1"})

    d = start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), ["unique:214"])
    d = %{d | weapon: "bow", use_owned: true}
    assert {:ok, %{choices: choices}} = initial_search(s, d)
    assert c = Enum.find(choices, &("unique:214" in EquipmentPlans.ids(&1.direction)))
    assert c.equipment.ids["off1"] == quiver["item"]
    assert {:ok, id} = CharacterPlan.save(s, d, c, "Quiver planning")
    assert {:ok, opened} = Yap.Explore.open(s, id)
    assert Map.take(opened.slots, ~w(main1 off1)) == c.equipment.copies
    assert {:ok, input} = Yap.Calculations.prepare_saved(opened, :current, "1")
    actual = Yap.Calculations.evaluate(input)
    assert actual.totals.quiver_effect >= 200
    assert [%{value: life} | _] = Enum.filter(actual.metrics.life.sources, &(&1.source[:key] == "off1"))
    assert life == div(20 * (100 + actual.totals.quiver_effect), 100)
  end

  test "a poison attack can deliberately trade Life and defences for extra chaos", %{scope: s} do
    d = start(s, "Shadow1", "melee", ~w(SkillGemViperStrike), ["unique:169"])
    d = %{d | damage: "poison", weapon: "dagger"}
    c = fitted(s, d, &("unique:169" in EquipmentPlans.ids(&1.direction)))
    assert c.plan["notes"] =~ "20% reduced maximum Life"
    assert c.plan["notes"] =~ "30% reduced Global Armour, Evasion and Energy Shield"
    assert "unique:169" in c.equipment.drops
    assert :ok == EquipmentPlans.permitted(c.direction, %{})
    assert {:error, :equipment} == EquipmentPlans.permitted(c.direction, %{only_fire: 1})
  end

  test "a Ballista plan can pay to place two totems and must respect an explicit Spirit cap", %{scope: s} do
    d = start(s, "Mercenary1", "totems", ~w(SkillGemArtilleryBallista), ["unique:476"])
    d = %{d | weapon: "crossbow", spirit: 120, scenario: :boss}
    c = fitted(s, d, &("unique:476" in EquipmentPlans.ids(&1.direction)))
    assert c.plan["notes"] =~ "Spirit"
    assert Enum.any?(c.encounter.results, &(&1.key == :ballistas and &1.facts.placed >= 2))

    for n <- [0, 37] do
      assert {:ok, result} = initial_search(s, %{d | spirit: n})
      refute Enum.any?(result.choices, &("unique:476" in Map.values(&1.equipment.ids)))
    end
  end

  test "an alternative bow keeps an eligible owned quiver when the magnifying bow is excluded", %{scope: s} do
    quiver =
      Yap.ExploreFixtures.item("base:Metadata/Items/Quivers/FourQuiver3", %{"life" => 20})
      |> Map.put("required_level", 16)

    ws = Yap.ExploreFixtures.workspace(s)
    {:ok, _} = Yap.Explore.change(s, ws, {:spare, nil, quiver, "off1", :current, "1"})

    d = start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), [])
    {:ok, d} = Draft.change(s, %{d | weapon: "bow", use_owned: true}, {:rule, {:exclude, "unique:214"}})
    assert {:ok, %{choices: [c | _] = choices}} = initial_search(s, d)
    assert c.equipment.ids["off1"] == quiver["item"]
    assert c.equipment.copies["off1"]
    refute Enum.any?(choices, &("unique:214" in Map.values(&1.equipment.ids)))

    {:ok, d} = Draft.change(s, d, {:rule, {:exclude, quiver["item"]}})
    assert {:ok, %{choices: [_ | _] = alternatives}} = initial_search(s, d)
    refute Enum.any?(alternatives, &(quiver["item"] in Map.values(&1.equipment.ids)))
  end

  test "an eligible copy with stronger measured modifiers beats a blank or weaker roll in either order" do
    for {branch, style, weapon, skill, target, slot, stat, low, high} <- [
          {"Mercenary1", "totems", "crossbow", "SkillGemArtilleryBallista", "unique:476", "main1", "totem_life", 25,
           50},
          {"Shadow1", "melee", "dagger", "SkillGemViperStrike", "unique:169", "ring1", "extra_chaos", 30, 40},
          {"Ranger1", "ranged", "bow", "SkillGemLightningArrow", "unique:214", "main1", "quiver_effect", 150, 250}
        ],
        order <- [
          [{50, %{}}, {55, %{stat => low}}, {60, %{stat => high}}],
          [{50, %{stat => high}}, {55, %{stat => low}}, {60, %{}}]
        ] do
      s = user_scope_fixture()

      Enum.reduce(order, Yap.ExploreFixtures.workspace(s), fn {level, rolls}, ws ->
        raw = Map.put(Yap.ExploreFixtures.item(target, rolls), "required_level", level)
        {:ok, next} = Yap.Explore.change(s, ws, {:spare, nil, raw, slot, :current, "1"})
        next
      end)

      d = start(s, branch, style, [skill], [target])
      d = %{d | weapon: weapon, spirit: 180, use_owned: true, scenario: :boss}
      assert {:ok, result} = initial_search(s, d)
      assert choice = Enum.find(result.choices, &(target in Map.values(&1.equipment.ids))), inspect(result.issues)
      assert {:ok, id} = CharacterPlan.save(s, d, choice, "Pick the stronger copy")
      assert {:ok, reopened} = Yap.Explore.open(s, id)

      assert copy =
               Enum.find_value(reopened.slots, fn {_, key} ->
                 if reopened.items[key]["item"] == target, do: reopened.items[key]
               end)

      assert copy["rolls"][stat] == high
    end
  end

  test "a Ballista build keeps affordable Spirit buffs and prices placements separately", %{scope: s} do
    d = start(s, "Mercenary1", "totems", ~w(SkillGemArtilleryBallista), ["unique:476"])
    d = %{d | weapon: "crossbow", spirit: 180, scenario: :boss}

    for {spirit, buff} <- [{180, true}, {76, false}] do
      d = %{d | spirit: spirit}
      c = fitted(s, d, &("unique:476" in EquipmentPlans.ids(&1.direction)))
      assert Enum.any?(c.plan["skills"], &(&1["id"] == "SkillGemTimeOfNeed")) == buff
      assert c.reservation.unknown == []
      result = Enum.find(c.encounter.results, &(&1.key == :ballistas))
      assert result.facts.placed >= 2
      assert result.facts.spent + result.facts.reserved <= spirit
      label = YapWeb.CharacterLive.Options.reservation(c.reservation, c.encounter)
      assert label =~ "#{result.facts.reserved} Spirit"

      if buff do
        assert label =~ "#{result.facts.spent} Spirit for other skills"
      end

      refute label =~ "Check Spirit"
    end
  end

  test "an elemental quiver does not disprove the physical source on an unmeasured alternative bow", %{scope: s} do
    d =
      start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), [
        "unique:344",
        "base:Metadata/Items/Quivers/FourQuiver2"
      ])

    d = %{d | weapon: "bow"}
    c = fitted(s, d, &("unique:344" in EquipmentPlans.ids(&1.direction)))
    assert c.equipment.ids["main1"] == "unique:344"
    assert c.equipment.ids["off1"] == "base:Metadata/Items/Quivers/FourQuiver2"
  end

  test "a stashed quiver with a verified attack bonus wins over a blank base and a weaker roll", %{scope: s} do
    bow =
      Yap.ExploreFixtures.item("unique:214", %{"quiver_effect" => 200})
      |> Map.put("damage", %{"physical" => %{"min" => 6, "max" => 9}})

    blank = Map.put(Yap.ExploreFixtures.item("base:Metadata/Items/Quivers/FourQuiver1"), "required_level", 1)
    primed = "base:Metadata/Items/Quivers/FourQuiver8"
    ws = Yap.ExploreFixtures.workspace(s)
    {:ok, ws} = Yap.Explore.change(s, ws, {:spare, nil, bow, "main1", :current, "1"})

    for quiver <- [
          blank,
          Map.put(Yap.ExploreFixtures.item(primed, %{"attack_speed" => 7}), "required_level", 51),
          Map.put(Yap.ExploreFixtures.item(primed, %{"attack_speed" => 10}), "required_level", 55)
        ],
        reduce: ws do
      current ->
        {:ok, updated} = Yap.Explore.change(s, current, {:spare, nil, quiver, "off1", :current, "1"})
        updated
    end

    # No required item, socket or goal. The bow is an option because the player owns it.
    d = start(s, "Ranger1", "ranged", [], [])
    d = %{d | weapon: "bow", use_owned: true}
    assert {:ok, %{choices: [c | _]}} = initial_search(s, d)
    assert c.equipment.ids["main1"] == "unique:214"
    assert c.equipment.ids["off1"] == primed
    assert {:ok, id} = CharacterPlan.save(s, d, c, "Quiver choices")
    assert {:ok, opened} = Yap.Explore.open(s, id)
    assert opened.items[opened.slots["off1"]]["rolls"]["attack_speed"] == 10
  end

  test "Cannons, Ready! names the paid projectile in both the encounter and saved guide", %{scope: s} do
    skills = ~w(SkillGemRipwireBallista SkillGemPlasmaBlast SkillGemRapidShot)
    d = start(s, "Mercenary1", "totems", skills, [])
    d = %{d | weapon: "crossbow", support_limit: 1, pins: %{"37523" => true}, spirit: 152, scenario: :boss}

    for {mana, expected} <- [{100, "Rapid Shot"}, {1000, "Plasma Blast"}] do
      draft = %{d | mana: mana}
      assert {:ok, result} = initial_search(s, draft)
      assert choice = Enum.find(result.choices, &("unique:476" in EquipmentPlans.ids(&1.direction)))
      placement = Enum.find(choice.encounter.results, &(&1.key == :ballistas))
      assert placement.facts.directed_by == expected
      assert {:ok, id} = CharacterPlan.save(s, draft, choice, "Affordable projectile")
      assert Yap.Builds.load(s, id)["notes"] =~ "Use #{expected} after placing the totem"
    end
  end

  test "fully measured quivers come before extra damage types on an incomplete copy", %{scope: s} do
    alias Yap.Explore.CharacterPlan.{Directions, Loadout}
    d = start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), ["unique:214"])
    ctx = catalogue(s, %{d | weapon: "bow"})
    dir = Enum.find(Directions.candidates(ctx), &("unique:214" in EquipmentPlans.ids(&1)))
    assert {:ok, setup} = Directions.setup(ctx, dir)
    broadhead = "base:Metadata/Items/Quivers/FourQuiver1"
    fire = "base:Metadata/Items/Quivers/FourQuiver2"
    unfinished = %{"cold" => %{"min" => 1, "max" => 2}, "lightning" => %{"min" => 1, "max" => 2}}

    for {id, type} <- [{broadhead, "physical"}, {fire, "fire"}] do
      ready = %{type => %{"min" => 10, "max" => 20}}

      copies = [
        {"draft", %{"item" => broadhead, "required_level" => 1, "damage" => unfinished, "rolls" => %{}}},
        {"ready", %{"item" => id, "required_level" => 8, "damage" => ready, "rolls" => %{"attack_speed" => 8}}}
      ]

      owned = Enum.group_by(copies, fn {_, raw} -> raw["item"] end)
      check = Map.merge(ctx, %{inventory: %{items: Map.new(copies)}, owned: owned})
      assert {:ok, [first | _] = choices} = Loadout.options(check, setup)
      assert first.copies["off1"] == "ready"
      assert Enum.any?(choices, &(&1.copies["off1"] == "draft"))
    end
  end

  test "a stronger quiver survives the search limit even with many mixed weak damage ranges", %{scope: s} do
    alias Yap.Explore.CharacterPlan.{Directions, Loadout}
    d = start(s, "Ranger1", "ranged", ~w(SkillGemLightningArrow), ["unique:214"])
    ctx = catalogue(s, %{d | weapon: "bow"})
    dir = Enum.find(Directions.candidates(ctx), &("unique:214" in EquipmentPlans.ids(&1)))
    assert {:ok, setup} = Directions.setup(ctx, dir)
    id = "base:Metadata/Items/Quivers/FourQuiver3"
    base = %{"item" => id, "required_level" => 16, "rolls" => %{"attack_speed" => 8}}

    weak =
      for a <- ~w(physical fire cold lightning chaos), b <- ~w(physical fire cold lightning chaos), a < b do
        ranges = Map.new([a, b], &{&1, %{"min" => 1, "max" => 3}})
        {a <> b, Map.put(base, "damage", ranges)}
      end

    strong = Map.put(base, "damage", %{"physical" => %{"min" => 19, "max" => 32}})
    copies = [{"strong", strong} | weak]
    ctx = Map.merge(ctx, %{inventory: %{items: Map.new(copies)}, owned: %{id => copies}})
    assert {:ok, [first | _]} = Loadout.options(ctx, setup)
    assert first.copies["off1"] == "strong"

    primed = "base:Metadata/Items/Quivers/FourQuiver8"
    broadhead = "base:Metadata/Items/Quivers/FourQuiver1"

    competing = [
      {"weak", %{base | "item" => broadhead} |> Map.put("damage", %{"physical" => %{"min" => 1, "max" => 3}})},
      {"strong", %{strong | "item" => primed, "rolls" => %{"attack_speed" => 16}, "required_level" => 51}}
    ]

    ctx = %{
      ctx
      | inventory: %{items: Map.new(competing)},
        owned: Enum.group_by(competing, fn {_, raw} -> raw["item"] end)
    }

    assert {:ok, [best | _]} = Loadout.options(ctx, setup)
    assert best.copies["off1"] == "strong"
  end

  test "a pinned Cannons, Ready! can find a payable projectile after an incompatible ranged action", %{scope: s} do
    for {skill, mana} <- [
          {"SkillGemExplosiveGrenade", 1000},
          {"SkillGemHailstormRounds", 1000},
          {"SkillGemPlasmaBlast", 100}
        ] do
      d = start(s, "Mercenary1", "totems", ["SkillGemRipwireBallista", skill], ["unique:476"])

      d = %{
        d
        | weapon: "crossbow",
          support_limit: 1,
          mana: mana,
          pins: %{"37523" => true},
          spirit: 152,
          scenario: :boss
      }

      assert {:ok, result} = initial_search(s, d)
      assert [choice | _] = result.choices
      assert Enum.any?(choice.plan["skills"], &(&1["id"] == skill))
      assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemPermafrostBolts"))
      assert Enum.any?(choice.encounter.results, &(&1.facts[:directed_by] == "Permafrost Bolts"))
      assert {:ok, id} = CharacterPlan.save(s, d, choice, "A payable projectile")
      assert Yap.Builds.load(s, id)["notes"] =~ "Use Permafrost Bolts after placing the totem"
    end
  end

  test "an Arbalest does not promise a Dark Effigy rotation without Spirit", %{scope: s} do
    d = start(s, "Mercenary1", "totems", ~w(SkillGemDarkEffigy SkillGemEssenceDrain), ["unique:476"])
    d = %{d | weapon: "crossbow", scenario: :boss}

    for spirit <- [0, 37] do
      assert {:ok, result} = initial_search(s, %{d | spirit: spirit})
      assert result.choices == []
    end

    assert {:ok, %{choices: [_ | _]}} = initial_search(s, %{d | spirit: 90})
  end

  test "a Ballista with a captured beast only asks for Spirit still unaccounted for", %{scope: s} do
    d = start(s, "Mercenary1", "totems", ~w(SkillGemArtilleryBallista SkillGemTameBeast), ["unique:476"])
    d = %{d | weapon: "crossbow", spirit: 250, beast_spirit: 30, scenario: :boss}
    c = fitted(s, d, &("unique:476" in EquipmentPlans.ids(&1.direction)))
    description = YapWeb.CharacterLive.Options.reservation(c.reservation, c.encounter)
    assert description =~ "76 Spirit for Siege Ballista"
    refute description =~ "Check Spirit for Tame Beast"
  end

  test "Cannons, Ready! requires a payable player shot for Dark Effigy too", %{scope: s} do
    d =
      start(s, "Mercenary1", "totems", ~w(SkillGemDarkEffigy SkillGemEssenceDrain SkillGemPlasmaBlast), ["unique:476"])

    d = %{d | weapon: "crossbow", support_limit: 1, mana: 100, pins: %{"37523" => true}, spirit: 152, scenario: :boss}
    assert {:ok, result} = initial_search(s, d)
    assert [choice | _] = result.choices
    assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemPermafrostBolts"))
    assert choice.plan["notes"] =~ "Use Permafrost Bolts after placing the totem"
  end

  test "a Squire with a separate weapon keeps its socket during a Ballista check", %{scope: s} do
    d = start(s, "Duelist2", "totems", ["SkillGemArtilleryBallista"], ["unique:476"])
    {:ok, d} = Draft.change(s, d, {:settings, %{"squire_skill" => "SkillGemRollingSlam", "weapon" => "crossbow"}})
    d = %{d | spirit: 250}
    assert {:ok, result} = initial_search(s, d)
    assert [choice | _] = result.choices
    assert choice.squire.name == "Rolling Slam"
    assert Enum.any?(choice.encounter.results, &(&1.facts[:placed] == 2))
    assert {:ok, id} = CharacterPlan.save(s, d, choice, "A Squire with Ballistas")
    assert {:ok, reopened} = Yap.Explore.open(s, id)
    assert reopened.squire_skill == "SkillGemRollingSlam"
  end

  test "utility follows the fitted chaos gain without assuming a roll on the target" do
    for {roll, curse} <- [{%{}, "SkillGemElementalWeakness"}, {%{"extra_chaos" => 30}, "SkillGemDespair"}] do
      scope = user_scope_fixture()
      ws = Yap.ExploreFixtures.workspace(scope)
      copy = Yap.ExploreFixtures.item("unique:169", roll)
      assert {:ok, _} = Yap.Explore.change(scope, ws, {:spare, nil, copy, "ring1", :current, "1"})

      d = start(scope, "Ranger1", "ranged", ["SkillGemLightningArrow"], ["unique:169"])
      d = %{d | weapon: "bow", use_owned: true, spirit: 0, scenario: :boss, support_limit: 1}
      assert {:ok, result} = initial_search(scope, d)
      assert choice = Enum.find(result.choices, &(&1.direction.skills == ["SkillGemLightningArrow"]))
      assert choice.equipment.copies["ring1"]
      assert Enum.any?(choice.plan["skills"], &(&1["id"] == curse)), "Expected #{curse} with #{inspect(roll)}"
      assert {:ok, id} = CharacterPlan.save(scope, d, choice, "A fitted curse")
      assert Enum.any?(Yap.Builds.load(scope, id)["skills"], &(&1["id"] == curse))
    end
  end

  test "an elemental bow can target a verified chaos gain for Poisonburst Arrow", %{scope: scope} do
    alias Yap.ExploreFixtures, as: Fixture
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
    quiver = "base:Metadata/Items/Quivers/FourQuiver2"
    fire = Fixture.item(bow) |> Map.put("damage", %{"fire" => %{"min" => 40, "max" => 50}})
    {:ok, _} = Yap.Explore.change(scope, Fixture.workspace(scope), {:spare, nil, fire, "main1", :current, "1"})

    d = start(scope, "Ranger1", "ranged", ~w(SkillGemPoisonBurstArrow), [bow, quiver, "unique:169"])
    settings = %{d | weapon: "bow", use_owned: true, damage: "poison", scenario: :boss}
    {:ok, d} = Draft.change(scope, settings, {:rule, {:exclude, "unique:97"}})
    pick = fitted(scope, d, &("unique:169" in EquipmentPlans.ids(&1.direction)))
    assert pick.equipment.copies["main1"]
    assert pick.equipment.drops == ["unique:169"]
    assert pick.plan["notes"] =~ "extra chaos to poison"
    assert Enum.any?(pick.plan["skills"], &(&1["id"] == "SkillGemDespair"))
    assert "SupportGemDeadlyPoisonTwo" in hd(pick.plan["skills"])["supports"]
  end
end
