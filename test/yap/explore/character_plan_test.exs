defmodule Yap.Explore.CharacterPlanTest do
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.{Builds, Explore, Trees}
  alias Yap.Explore.{CharacterPlan, Goals}
  alias Yap.Explore.CharacterPlan.{Candidates, Draft}
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  @gloves "unique:97"
  @effigy "unique:443"

  test "a fire-tagged curse has no base damage for Blackflame Covenant to convert", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Sorceress")
    draft = edit(scope, draft, {:rule, {:require, "unique:498"}})
    draft = %{draft | pins: %{"42680" => true}, skills: ["SkillGemElementalWeakness"]}
    assert %{choices: [curse]} = run(scope, draft)
    refute Map.has_key?(curse.goal.weights, :chaos_damage)
    refute Enum.any?(curse.warnings, &(&1 =~ "Blackflame Covenant"))
  end

  test "automatic support links only suggest Minion Pact with a minion to drain", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Witch")
    draft = %{draft | skills: ["SkillGemBonestorm"]}
    assert %{choices: [solo]} = run(scope, draft)
    refute "SupportGemMinionPact" in hd(solo.plan["skills"])["supports"]
    assert length(hd(solo.plan["skills"])["supports"]) == 5

    buff = %{draft | skills: ["SkillGemBonestorm", "SkillGemSacrifice"]}
    assert %{choices: [without_minion]} = run(scope, buff)
    refute "SupportGemMinionPact" in hd(without_minion.plan["skills"])["supports"]

    pair = %{draft | skills: ["SkillGemBonestorm", "SkillGemSkeletalSniper"]}
    assert %{choices: [summoner]} = run(scope, pair)
    assert "SupportGemMinionPact" in hd(summoner.plan["skills"])["supports"]
    assert Enum.any?(summoner.warnings, &(&1 =~ "Minion Pact"))
    assert summoner.plan["notes"] =~ "nearby minion"
    refute solo.plan["notes"] =~ "Minion Pact"
  end

  test "Screamcatcher steers automatic spell choices away from blocked base damage", %{scope: scope} do
    for class <- ~w(Sorceress Druid) do
      {:ok, draft} = Draft.open(scope, class)
      draft = edit(scope, draft, {:rule, {:require, "unique:498"}})
      assert %{choices: [_ | _] = choices} = run(scope, draft)

      {:ok, ctx} = Draft.load(scope, draft)
      assert length(Enum.uniq_by(choices, &Candidates.family(&1.direction))) == 4
      assert Enum.any?(choices, &(hd(&1.plan["skills"])["id"] == "SkillGemBoneCage"))

      for choice <- choices do
        lead = ctx.gems[hd(choice.plan["skills"])["id"]]
        assert "Spell" in lead["tags"] and "Physical" in lead["tags"]
        refute Enum.any?(choice.warnings, &(&1 =~ "base elemental damage"))
        assert choice.goal.weights.physical_damage > 0
        assert choice.equipment.ids["main1"] == "unique:498"
        assert {:ok, _} = CharacterPlan.save(scope, draft, choice, "Physical spells")
      end
    end
  end

  test "the planner explains blocked spell damage and honours a pinned fire conversion", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Sorceress")
    draft = edit(scope, draft, {:rule, {:require, "unique:498"}})
    assert %{choices: [spark]} = run(scope, %{draft | skills: ["SkillGemSpark"]})
    assert hd(spark.plan["skills"])["id"] == "SkillGemSpark"
    refute Map.has_key?(spark.goal.weights, :lightning_damage)
    assert Enum.any?(spark.warnings, &(&1 =~ "Spark" and &1 =~ "base elemental damage"))

    fire = %{draft | pins: %{"42680" => true}}
    assert %{choices: choices} = run(scope, fire)
    assert fireball = Enum.find(choices, &(&1.direction.title == "Fireball"))
    assert fireball.goal.weights.chaos_damage > 0
    assert Enum.any?(fireball.warnings, &(&1 =~ "Blackflame Covenant" and &1 =~ "Fireball"))
    refute Enum.any?(fireball.warnings, &(&1 =~ "base elemental damage"))

    required = %{fire | skills: ["SkillGemFireball"], weights: %{fire_damage: 8}}
    assert %{choices: [explicit]} = run(scope, required)
    assert explicit.goal.weights.fire_damage == 8
    assert {:ok, _} = CharacterPlan.save(scope, required, explicit, "Converted spell")
  end

  test "an elemental prohibition does not force an optional Lightning Spear on companions", %{
    scope: scope,
    walker: walker
  } do
    draft = edit(scope, %{walker | mechanic: :two}, {:rule, {:require, "unique:336"}})

    for pins <- [%{}, %{"18684" => true}] do
      assert %{choices: [choice]} = run(scope, %{draft | pins: pins})
      assert choice.equipment.ids["main1"] == "unique:336"
      refute "SkillGemLightningSpear" in choice.direction.skills
      refute choice.plan["notes"] =~ "Lightning Spear"
      assert choice.proof.active != []
    end

    for mechanic <- [:two, nil] do
      requested = %{draft | mechanic: mechanic, skills: ["SkillGemLightningSpear"]}
      assert %{choices: [_ | _] = choices} = run(scope, requested)

      for choice <- choices do
        assert hd(choice.plan["skills"])["id"] == "SkillGemLightningSpear"
        refute "SupportGemLightningInfusion" in hd(choice.plan["skills"])["supports"]
        refute "SupportGemPrimalArmament" in hd(choice.plan["skills"])["supports"]
        assert choice.plan["notes"] =~ "elemental damage"
      end
    end
  end

  test "Spirit Walker compares all-attribute rolls on duplicate Effigies", %{scope: scope, walker: walker} do
    ws = workspace(scope)
    weak = item(@effigy, %{"all" => 6})
    strong = Map.put(item(@effigy, %{"all" => 12}), "required_level", 63)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, weak, "off1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, strong, "off1", :current, "1"})
    {expected, _} = Enum.find(ws.items, fn {_, entry} -> entry["rolls"]["all"] == 12 end)
    draft = %{walker | mechanic: :three, use_owned: true}
    assert %{choices: [choice]} = run(scope, draft)
    assert choice.equipment.copies["off1"] == expected
    assert {:ok, id} = CharacterPlan.save(scope, draft, choice, "Effigy")
    {:ok, saved} = Explore.open(scope, id)
    assert saved.slots["off1"] == expected
  end

  test "a damage-over-time prohibition rejects a damage-only spell and warns for mixed skills", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Witch")
    draft = %{draft | pins: %{"59451" => true}, skills: ["SkillGemContagion"]}
    assert %{choices: [], issues: [%{reason: {:blocked, reason}}]} = run(scope, draft)
    assert reason =~ "Contagion"
    assert reason =~ "Withering Disintegration"
    mixed = %{draft | skills: ["SkillGemEssenceDrain", "SkillGemContagion"]}
    assert %{choices: [choice]} = run(scope, mixed)
    assert Enum.any?(choice.warnings, &(&1 =~ "Withering Disintegration"))
    assert choice.plan["notes"] =~ "Contagion"
    assert choice.plan["notes"] =~ "Essence Drain"
  end

  test "Chaos Inoculation targets Energy Shield where available, including interim gear", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Sorceress")
    draft = %{draft | skills: ["SkillGemSpark"], pins: %{"56349" => true}}
    draft = edit(scope, draft, {:rule, {:require, @gloves}})
    assert %{choices: [choice]} = run(scope, draft)
    {:ok, id} = CharacterPlan.save(scope, draft, choice, "Inoculated")
    gear = Builds.load(scope, id)["gear"]

    for {_, target} <- gear do
      stats = target["stats"] || target["interim"]["stats"] || []
      refute "IncreasedLife" in stats
      refute "ChaosResistance" in stats
    end

    assert "LocalEnergyShield" in gear["body"]["stats"]
    assert "LocalEnergyShield" in gear["gloves"]["interim"]["stats"]
  end

  test "items that prevent movement or resistances change the suggested priorities", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Ranger")
    draft = %{draft | skills: ["SkillGemLightningArrow"]}

    for {id, blocked} <- [
          {"unique:17", ~w(MovementVelocity)},
          {"unique:69", ~w(LightningResistance ColdResistance FireResistance)}
        ] do
      draft = edit(scope, draft, {:rule, {:require, id}})
      assert %{choices: [choice]} = run(scope, draft)

      for {_, target} <- choice.plan["gear"] do
        stats = target["stats"] || target["interim"]["stats"] || []
        refute Enum.any?(stats, &(&1 in blocked))
      end
    end
  end

  test "two required oversized maces need Giant's Blood and survive a guide round trip", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Warrior")
    mace = "base:Metadata/Items/Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace"
    draft = %{draft | skills: ["SkillGemRollingSlam"]}
    draft = edit(scope, draft, {:rule, {:require, mace <> "1"}})
    draft = edit(scope, draft, {:rule, {:require, mace <> "2"}})
    assert %{choices: [], issues: [%{reason: :hands}]} = run(scope, draft)
    pinned = edit(scope, draft, {:pin, "32349", true})
    assert %{choices: [choice]} = run(scope, pinned)
    assert {:ok, id} = CharacterPlan.save(scope, pinned, choice, "Dual maces")
    gear = Builds.load(scope, id)["gear"]
    assert Enum.sort([gear["main1"]["item"], gear["off1"]["item"]]) == [mace <> "1", mace <> "2"]
    assert {:ok, reopened} = Explore.open(scope, id)
    assert reopened.plan["allocated"]["32349"]
  end

  test "a proposed companion attack yields to a required utility weapon", %{scope: scope, walker: walker} do
    for skills <- [~w(SkillGemEmergencyReload), ~w(SkillGemTameBeast SkillGemWolfPack SkillGemEmergencyReload)] do
      draft = %{walker | mechanic: :two, skills: skills}
      assert %{choices: [choice]} = run(scope, draft)
      assert choice.equipment.ids["main1"] =~ "/Crossbows/"
      assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemEmergencyReload"))
      refute Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemLightningSpear"))
      assert :kinship in choice.proof.active
    end
  end

  test "a required bow works with two companions but not an explicit spear skill", %{scope: scope, walker: walker} do
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
    draft = edit(scope, %{walker | mechanic: :two}, {:rule, {:require, bow}})
    assert %{choices: [choice]} = run(scope, draft)
    assert choice.equipment.ids["main1"] == bow
    assert :kinship in choice.proof.active
    refute Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemLightningSpear"))
    assert %{choices: [], issues: [%{reason: :hands}]} = run(scope, %{draft | skills: ["SkillGemLightningSpear"]})
  end

  test "a required companion source leaves all eight passive pins available", %{scope: scope, walker: walker} do
    pins = Map.new(~w(13828 56651 49691 35234 31409 61106 35660 6789), &{&1, true})

    for {id, provider} <- [{"unique:283", :fostering}, {@effigy, :effigy}] do
      draft = edit(scope, %{walker | mechanic: :two, pins: pins}, {:rule, {:require, id}})
      assert %{choices: [choice]} = run(scope, draft)
      assert provider in choice.proof.active
      assert choice.goal.pins == pins
      assert choice.budget.ascendancy == 8
      assert choice.plan["allocated"]["39887"]
      refute choice.direction.switch =~ "Trusted Kinship"
      assert {:ok, saved} = CharacterPlan.save(scope, draft, choice, "A different source")
      assert {:ok, ws} = Explore.open(scope, saved)
      assert {:ok, tree} = Trees.fetch(ws.plan["revision"])
      assert {%{pins: ^pins}, false} = Goals.restore(tree, draft.class, ws.plan, ws.goals)
    end
  end

  test "pinning Hollow Palm uses empty hands for quarterstaff attacks", %{scope: scope} do
    {:ok, monk} = Draft.open(scope, "Monk")
    draft = %{monk | skills: ["SkillGemIceStrike"], pins: %{"64601" => true}}
    assert %{choices: [choice]} = run(scope, draft)
    assert choice.equipment.ids == %{}
    refute choice.plan["gear"]["main1"]
    refute choice.plan["gear"]["off1"]
    assert choice.plan["notes"] =~ "Hollow Palm"
    assert {:ok, _} = CharacterPlan.save(scope, draft, choice, "Open hands")
    conflict = edit(scope, draft, {:rule, {:require, dagger()}})
    assert %{choices: [], issues: [%{reason: :hands}]} = run(scope, conflict)
  end

  test "a weaker duplicate in the collection does not displace a usable required pair", %{scope: scope, walker: walker} do
    gloves = "base:Metadata/Items/Armours/Gloves/FourGlovesStr1"
    armour = "base:Metadata/Items/Armours/BodyArmours/FourBodyStr2"
    usable = Map.put(item(gloves, %{"str" => 3}), "required_level", 2)
    {:ok, ws} = Explore.change(scope, workspace(scope), {:spare, nil, usable, "gloves", :current, "1"})
    [copy] = Map.keys(ws.items)
    pins = Map.new(~w(56651 35234 35660), &{&1, true})

    draft = %{
      walker
      | level: 4,
        campaign: 0,
        ascendancy_points: 0,
        skills: ["SkillGemTwister"],
        use_owned: true,
        pins: pins
    }

    draft = edit(scope, draft, {:rule, {:require, gloves}})
    draft = edit(scope, draft, {:rule, {:require, armour}})
    assert %{choices: [first]} = run(scope, draft)
    assert first.equipment.copies["gloves"] == copy
    {:ok, _} = Explore.change(scope, ws, {:spare, nil, item(gloves), "gloves", :current, "1"})
    assert %{choices: [next]} = run(scope, draft)
    assert next.equipment.copies["gloves"] == copy
    assert {:ok, id} = CharacterPlan.save(scope, draft, next, "Spare gloves")
    {:ok, result} = Explore.open(scope, id)
    assert result.slots["gloves"] == copy
    {:ok, _} = Explore.change(scope, result, {:spare, nil, item(gloves, %{"dex" => 4}), "gloves", :current, "1"})
    early = %{draft | skills: ["SkillGemShockwaveTotem"]}
    assert %{choices: [], issues: [%{reason: {:skill_level, "Shockwave Totem", 6}}]} = run(scope, early)
    assert %{choices: [totem]} = run(scope, %{early | level: 6})
    assert totem.equipment.copies["gloves"] == copy
  end

  test "an unusable owned weapon cannot consume all the alternatives for both hands", %{scope: scope} do
    ws = workspace(scope)
    mace = "base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace4"
    {:ok, _} = Explore.change(scope, ws, {:spare, nil, item(mace), "main1", :current, "1"})
    {:ok, warrior} = Draft.open(scope, "Warrior")

    draft = %{
      warrior
      | level: 17,
        campaign: 0,
        ascendancy_points: 0,
        skills: ~w(SkillGemRollingSlam SkillGemMagmaBarrier),
        pins: %{"32349" => true}
    }

    assert %{choices: [_]} = run(scope, draft)
    assert %{choices: [choice]} = run(scope, %{draft | use_owned: true})
    refute choice.equipment.ids["main1"] == mace
  end

  test "a utility skill and companion work in either order", %{scope: scope, walker: draft} do
    pair = ~w(SkillGemWolfPack SkillGemEmergencyReload)

    for skills <- [pair, Enum.reverse(pair)] do
      assert %{choices: [choice]} = run(scope, %{draft | skills: skills})
      assert choice.equipment.ids["main1"] =~ "/Crossbows/"
      assert length(choice.plan["skills"]) == 2
    end
  end

  test "a Rhoa may fight unmounted with a quarterstaff", %{scope: scope, walker: draft} do
    draft = %{draft | skills: ~w(SkillGemIceStrike SkillGemRhoaMount)}
    assert %{choices: [choice]} = run(scope, draft)
    assert choice.plan["notes"] =~ "unmounted"
  end

  test "a poison requirement cannot silently bypass a companion limit", %{scope: scope, assassin: draft} do
    draft = %{draft | mechanic: :stack, skills: ~w(SkillGemWolfPack SkillGemTameBeast)}
    assert %{choices: [choice]} = run(scope, draft)
    assert :escalating in choice.proof.active
    assert choice.plan["allocated"]["41861"]
    assert choice.plan["notes"] =~ "Trusted Kinship"
  end

  test "a variable Spirit cost cannot be ignored with no Spirit", %{scope: scope} do
    {:ok, witch} = Draft.open(scope, "Witch")
    draft = %{witch | skills: ["SkillGemSkeletalSniper"], pins: %{"14793" => true}}
    assert %{choices: [], issues: [%{reason: :no_spirit}]} = run(scope, draft)
  end

  test "a required offhand takes priority over an optional companion sceptre", %{scope: scope, walker: walker} do
    for skill <- ~w(SkillGemMagmaBarrier SkillGemGladiatorsProwess) do
      draft = %{walker | mechanic: :two, skills: [skill]}
      result = run(scope, draft)
      assert result.issues == [], "Failed #{skill} with #{inspect(result.issues)}"
      assert [choice] = result.choices
      assert :kinship in choice.proof.active
      assert choice.equipment.ids["off1"]
      assert Enum.any?(choice.plan["skills"], &(&1["id"] == skill))
    end
  end

  test "a bow can use an off-hand wand only with the verified passive", %{scope: scope} do
    {:ok, ranger} = Draft.open(scope, "Ranger")
    wand = "base:Metadata/Items/Weapons/OneHandWeapons/Wands/FourWand1"
    draft = edit(scope, ranger, {:rule, {:require, wand}})
    draft = edit(scope, draft, {:skill, "SkillGemLightningArrow"})
    assert %{choices: [], issues: [%{reason: :hands}]} = run(scope, draft)
    draft = edit(scope, draft, {:pin, "55208", true})
    assert %{choices: [bow]} = run(scope, draft)
    assert bow.equipment.ids["off1"] == wand
    assert bow.plan["allocated"]["55208"]
    assert {:ok, _} = CharacterPlan.save(scope, draft, bow, "Arcane Archery")
  end

  test "two identical bases never put a single owned copy in both hands", %{scope: scope, assassin: draft} do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(dagger()), "main1", :current, "1"})
    draft = %{draft | skills: ["SkillGemDuplicity"], use_owned: true}
    assert %{choices: [pair]} = run(scope, draft)
    assert pair.equipment.ids["main1"] == dagger()
    assert pair.equipment.ids["off1"] == dagger()
    assert map_size(pair.equipment.copies) == 1
    {:ok, id} = CharacterPlan.save(scope, draft, pair, "Daggers")
    {:ok, saved} = Explore.open(scope, id)
    assert saved.slots == pair.equipment.copies
    assert saved.items == ws.items
  end

  test "required poison and personal attacks cannot ignore a verified damage prohibition", %{scope: scope} do
    for {class, skill, actions, cause} <- [
          {"Ranger", "SkillGemPoisonBurstArrow", [{:pin, "59451", true}], "Withering Disintegration"},
          {"Ranger", "SkillGemPoisonBurstArrow", [{:rule, {:require, "unique:470"}}], "Avatar of Fire"},
          {"Sorceress", "SkillGemSpark", [{:pin, "18684", true}, {:rule, {:require, "unique:498"}}],
           "Screamcatcher and Avatar of Fire"}
        ] do
      {:ok, draft} = Draft.open(scope, class)
      draft = Enum.reduce(actions, %{draft | skills: [skill]}, &edit(scope, &2, &1))
      assert %{choices: [], issues: [%{reason: {:blocked, reason}}]} = run(scope, draft)
      assert reason =~ "prevent"
      assert reason =~ cause
    end
  end

  test "skill requirements work in either order without inventing a required weapon", %{scope: scope, walker: draft} do
    skills = ~w(SkillGemTameBeast SkillGemLightningArrow)

    for ids <- [skills, Enum.reverse(skills)] do
      assert %{choices: [choice]} = run(scope, %{draft | skills: ids})
      assert Enum.sort(Enum.map(choice.plan["skills"], & &1["id"])) == Enum.sort(skills)
      assert choice.equipment.ids["main1"] =~ "/Bows/"
    end

    draft = edit(scope, draft, {:rule, {:exclude, @effigy}})
    assert %{choices: [rhoa]} = run(scope, %{draft | skills: ["SkillGemRhoaMount"]})
    assert Enum.any?(rhoa.plan["skills"], &(&1["id"] == "SkillGemRhoaMount"))
    assert :kinship in rhoa.proof.active

    assert %{choices: [pair]} =
             run(scope, %{draft | skills: ~w(SkillGemLightningSpear SkillGemWolfPack SkillGemRhoaMount)})

    assert :kinship in pair.proof.active
    refute Enum.any?(pair.plan["skills"], &(&1["id"] == "SkillGemTameBeast"))
  end

  test "optional Ascendancy additions yield to pins and lower budgets", %{
    scope: scope,
    walker: walker,
    assassin: assassin
  } do
    draft = %{walker | ascendancy_points: 2, mechanic: :two, pins: %{"41401" => true}}
    assert %{choices: [choice]} = run(scope, draft)
    assert choice.plan["allocated"]["41401"]
    refute choice.plan["allocated"]["39887"]
    assert :kinship in choice.proof.active

    draft = %{assassin | ascendancy_points: 0, mechanic: :necrotic, skills: ["SkillGemVipersBite"]}
    assert %{choices: [choice]} = run(scope, draft)
    assert :bite in choice.proof.active
    assert choice.budget.ascendancy == 0

    assert %{choices: [], issues: [%{reason: {:ascendancy_limit, _}}]} =
             run(scope, %{draft | pins: %{"22050" => true}})
  end

  test "known equipment restrictions change the actual guide, not just its report", %{scope: scope} do
    for {class, asc, skill, pin} <- [
          {"Warrior", "Warrior3", "SkillGemRollingSlam", "9988"},
          {"Monk", "Monk2", "SkillGemIceStrike", "8143"}
        ] do
      {:ok, draft} = Draft.open(scope, class)
      draft = %{draft | ascendancy: asc, skills: [skill], pins: %{pin => true}}
      assert %{choices: [choice]} = run(scope, draft)
      {:ok, id} = CharacterPlan.save(scope, draft, choice, "Constrained")
      plan = Builds.load(scope, id)
      assert plan["gear"] == choice.plan["gear"]

      if pin == "9988" do
        assert plan["gear"]["body"]["stats"] == []
        assert plan["notes"] =~ "normal body armour"
      else
        refute "BaseSpirit" in plan["gear"]["body"]["stats"]
        refute "BaseSpirit" in plan["gear"]["amulet"]["stats"]
        assert plan["notes"] =~ "Spirit from equipment"
      end
    end
  end

  test "an empty starting tree remains valid but unmet pins and socketed skills do not", %{
    scope: scope,
    assassin: draft
  } do
    draft = %{draft | level: 1, campaign: 0, ascendancy_points: 0, mechanic: :stack}
    assert %{choices: [choice]} = run(scope, draft)
    assert choice.plan["allocated"] == %{}
    assert {:ok, _} = CharacterPlan.save(scope, draft, choice, "A fresh start")
    assert %{choices: []} = run(scope, %{draft | pins: %{"10364" => true}})
    assert %{choices: [], issues: [%{reason: {:level, "Plaguefinger", 4}}]} = run(scope, %{draft | mechanic: :all_hits})

    for gem <- ~w(SkillGemCastOnCritical SkillGemBlasphemy SkillGemSpellTotem) do
      assert %{choices: [], issues: [%{reason: {:payload, _}}]} = run(scope, %{draft | mechanic: nil, skills: [gem]})
    end
  end

  test "no Spirit cannot power a required Spirit skill even outside a companion direction", %{
    scope: scope,
    assassin: draft
  } do
    draft = edit(scope, draft, {:pin, "14793", true})
    result = run(scope, %{draft | mechanic: :stack, skills: ["SkillGemHeraldOfPlague"]})
    assert result.choices == []
    assert [%{reason: :no_spirit}] = result.issues
  end

  test "ordinary weapons in both hands can satisfy dual wield and parry skills", %{scope: scope} do
    for {class, skills} <- [
          {"Duelist", ["SkillGemGladiatorsProwess"]},
          {"Shadow", ["SkillGemDuplicity"]},
          {"Warrior", ["SkillGemRollingSlam", "SkillGemMagmaBarrier"]}
        ] do
      {:ok, draft} = Draft.open(scope, class)
      draft = %{draft | skills: skills}
      result = run(scope, draft)
      assert result.issues == [], "Failed #{class} with #{inspect(result.issues)}"
      assert [choice | _] = result.choices
      assert choice.equipment.ids["main1"] && choice.equipment.ids["off1"]
      assert {:ok, _} = CharacterPlan.save(scope, draft, choice, "A pair")
    end
  end

  setup do
    scope = user_scope_fixture()
    {:ok, shadow} = Draft.open(scope, "Shadow")
    {:ok, huntress} = Draft.open(scope, "Huntress")
    %{scope: scope, assassin: %{shadow | ascendancy: "Shadow1"}, walker: %{huntress | ascendancy: "Huntress2"}}
  end

  defp run(scope, draft) do
    assert {:ok, result} = CharacterPlan.generate(scope, draft)
    result
  end

  defp edit(scope, draft, action) do
    assert {:ok, next} = Draft.change(scope, draft, action)
    next
  end

  test "dagger copies use only eligible poison damage until a provider enables all hits",
       %{scope: scope, assassin: draft} do
    physical = measured_dagger(physical: {45, 80}, fire: {1, 2})
    elemental = measured_dagger(physical: {4, 8}, fire: {90, 150})
    {:ok, ws} = Explore.change(scope, workspace(scope), {:spare, nil, physical, "main1", :current, "1"})
    [a] = Map.keys(ws.items)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, elemental, "main1", :current, "1"})
    [b] = Map.keys(ws.items) -- [a]

    for {mechanic, expected} <- [stack: a, all_hits: b] do
      assert %{choices: [choice]} = run(scope, %{draft | use_owned: true, mechanic: mechanic})
      assert choice.equipment.copies["main1"] == expected
    end
  end

  test "a generated Viper Strike uses the estimated gem rank on the original and reopened preview",
       %{scope: scope, assassin: draft} do
    weapon = measured_dagger(physical: {45, 80})
    {:ok, _} = Explore.change(scope, workspace(scope), {:spare, nil, weapon, "main1", :current, "1"})
    d = %{draft | use_owned: true, skills: ["SkillGemViperStrike"], level: 24}
    [choice | _] = run(scope, d).choices
    assert choice.equipment.copies["main1"]
    assert "SupportGemChaosMastery" in hd(choice.plan["skills"])["supports"]
    assert choice.encounter.viper_rank == Yap.Calculations.Progression.rank(d.level) + 1
    assert {:ok, projected} = CharacterPlan.encounter(scope, choice, %{"scenario" => to_string(d.scenario)})
    assert projected.fight == choice.encounter.fight
    assert is_number(projected.fight.normal[:damage]) and projected.fight.normal.damage > 0
    assert {:ok, id} = CharacterPlan.save(scope, d, choice, "Viper with a dagger")
    assert {:ok, saved} = Explore.open(scope, id)
    assert is_nil(saved.viper_level)
  end

  test "Combat projects target glove speed but keeps an owned missing roll provisional until measured",
       %{scope: scope, assassin: draft} do
    weapon = measured_dagger(physical: {45, 80})
    {:ok, ws} = Explore.change(scope, workspace(scope), {:spare, nil, weapon, "main1", :current, "1"})
    draft = edit(scope, draft, {:rule, {:require, @gloves}})
    draft = %{draft | use_owned: true, skills: ["SkillGemViperStrike"], level: 24}
    [target | _] = run(scope, draft).choices
    assert target.equipment.copies["main1"]
    refute target.equipment.copies["gloves"]
    assert target.encounter.fight.projection == %{speed: 4}
    assert is_number(target.encounter.fight.normal.damage) and target.encounter.fight.normal.damage > 0
    assert {:ok, preview} = CharacterPlan.combat(scope, target, %{})
    assert preview.right.accountable
    assert Enum.any?(preview.right.issues, &String.contains?(&1, "minimum increased attack speed"))

    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@gloves), "gloves", :current, "1"})
    [choice | _] = run(scope, draft).choices
    assert %{"item" => @gloves, "rolls" => rolls} = ws.items[choice.equipment.copies["gloves"]]
    refute Map.has_key?(rolls, "attack_speed")
    refute choice.encounter.fight.projection
    assert choice.encounter.fight.assumptions.assumed_speed
    refute choice.encounter.fight.normal[:damage]
    assert {:ok, report} = CharacterPlan.combat(scope, choice, %{})
    refute report.right.accountable
    assert Enum.any?(report.right.issues, &String.contains?(&1, "speed roll"))
    inputs = Explore.Combat.inputs(report)
    assert inputs["attack_ms"] == ""
    assert {:ok, reopened} = CharacterPlan.combat(scope, choice, inputs)
    refute reopened.right.accountable
    assert {:ok, measured} = CharacterPlan.combat(scope, choice, Map.put(inputs, "attack_ms", "420"))
    assert measured.right.accountable
    assert Explore.Combat.inputs(measured)["attack_ms"] == "420"
  end

  test "Assassin choices identify real poison providers and spend only the requested allowance",
       %{scope: scope, assassin: draft} do
    draft = edit(scope, draft, {:settings, %{"level" => "72", "campaign" => "18", "ascendancy_points" => "4"}})
    draft = edit(scope, draft, {:pin, "10364", true})
    draft = edit(scope, draft, {:weight, "life_percent", 9})
    assert %{choices: choices, issues: []} = run(scope, draft)
    assert 4 == length(Enum.uniq_by(choices, &Candidates.family(&1.direction)))
    assert eclipse = Enum.find(choices, &(get_in(&1.direction, [:discovery, :effect]) == :extra_knives))
    assert eclipse.plan["allocated"]["63282"]
    assert elemental = Enum.find(choices, &(&1.direction.mechanic == :all_hits))
    assert %{choices: [physical]} = run(scope, %{draft | mechanic: :stack})
    assert %{choices: [necrotic]} = run(scope, %{draft | mechanic: :necrotic})

    assert :escalating in physical.proof.active
    assert :plaguefinger in elemental.proof.active
    assert :lethal in necrotic.proof.active
    assert physical.plan["gear"]["gloves"]["item"] == "type:Gloves"
    refute physical.plan["allocated"]["22050"]
    assert necrotic.plan["allocated"]["22050"]
    assert elemental.plan["gear"]["gloves"]["item"] == @gloves
    assert elemental.plan["gear"]["gloves"]["interim"]["item"] == "type:Gloves"
    assert "LocalFireDamage" in elemental.plan["gear"]["main1"]["stats"]
    assert "LocalPhysicalDamage" in physical.plan["gear"]["main1"]["stats"]
    assert physical.plan["allocated"] != elemental.plan["allocated"]

    for result <- choices ++ [physical, necrotic] do
      assert result.plan["ascendancy"] == "Shadow1"
      assert result.plan["allocated"]["10364"]
      assert result.goal.weights.life_percent == 9
      assert result.budget.passive == 89
      assert result.budget.ascendancy <= 4
    end

    for result <- [physical, elemental, necrotic] do
      assert hd(result.plan["skills"])["id"] == "SkillGemViperStrike"
      assert hd(result.plan["skills"])["supports"] != []
    end

    assert Builds.list(scope) == []
    assert Draft.inventory(scope, draft).version == 0
    assert {:ok, id} = CharacterPlan.save(scope, draft, elemental, "  A new season  ")
    assert {:ok, ws} = Explore.open(scope, id)
    assert ws.plan["name"] == "A new season"
    assert ws.plan["allocated"] == elemental.plan["allocated"]
    assert ws.plan["skills"] == elemental.plan["skills"]
    assert ws.plan["gear"] == elemental.plan["gear"]
    assert Builds.load(scope, id)["notes"] =~ "Plaguefinger"
    refute Map.has_key?(ws.plan, "notes")
    assert ws.level == 72 and ws.items == %{} and ws.slots == %{}
    assert {:ok, tree} = Trees.fetch(draft.revision)
    assert {goal, false} = Goals.restore(tree, draft.class, ws.plan, ws.goals)
    assert goal == elemental.goal
    refute Builds.load(user_scope_fixture(), id)
  end

  test "a hard all-hit request stays blocked when the gloves are excluded, then loosens only on request",
       %{scope: scope, assassin: draft} do
    draft = edit(scope, draft, {:rule, {:exclude, @gloves}})
    hard = edit(scope, draft, {:settings, %{"mechanic" => "all_hits"}})
    assert %{choices: [], issues: [%{reason: {:excluded, "Plaguefinger"}}]} = run(scope, hard)
    assert %{choices: choices} = run(scope, draft)
    assert Enum.any?(choices, &(get_in(&1.direction, [:discovery, :effect]) == :extra_knives))
    assert Enum.any?(choices, &(&1.direction.mechanic == :necrotic))
    assert %{choices: [physical]} = run(scope, %{draft | mechanic: :stack})

    for result <- [physical | choices] do
      refute @gloves in Map.values(result.equipment.ids)
      refute inspect(result.plan) =~ @gloves
    end

    {:ok, id} = CharacterPlan.save(scope, physical.draft, physical, "Without the gloves")
    {:ok, ws} = Explore.open(scope, id)
    assert ws.availability.excluded == MapSet.new([@gloves])
    refute Map.has_key?(Builds.load(scope, id), "availability")
  end

  test "SSF separates drop previews from viable directions and honours opt-in for real copies",
       %{scope: scope, assassin: draft} do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@gloves), "gloves", :current, "1"})
    draft = edit(scope, draft, {:rule, {:mode, :ssf}})
    draft = edit(scope, draft, {:rule, {:require, @gloves}})
    draft = %{draft | mechanic: :all_hits}
    assert %{choices: [drop]} = run(scope, draft)
    assert drop.optional and drop.equipment.drops == [@gloves]
    assert {:error, :drop_only} = CharacterPlan.save(scope, draft, drop, "Drop")

    draft = edit(scope, draft, {:settings, %{"use_owned" => "true"}})
    assert %{choices: [owned]} = run(scope, draft)
    refute owned.optional
    assert owned.equipment.drops == []
    [copy] = Map.keys(ws.items)
    assert owned.equipment.copies == %{"gloves" => copy}
    assert {:ok, id} = CharacterPlan.save(scope, draft, owned, "League start")
    {:ok, saved} = Explore.open(scope, id)
    assert saved.slots == owned.equipment.copies
    assert saved.items == ws.items
    refute inspect(Builds.load(scope, id)) =~ copy
    {:ok, original} = Explore.open(scope, ws.plan["id"])
    assert original.slots == %{}
    assert original.items == ws.items
    assert saved.availability == draft.availability
  end

  test "account, revision, rules, inventory and route changes cannot be smuggled through a save",
       %{scope: scope, assassin: draft} do
    other = user_scope_fixture()
    draft = %{draft | use_owned: true, mechanic: :all_hits}
    assert {:error, :unavailable} = CharacterPlan.generate(other, draft)
    assert {:error, :unavailable} = Draft.open(nil, "Huntress")
    assert {:error, :catalogue} = Draft.open(scope, "Shadow", "missing")
    assert {:error, :catalogue} = CharacterPlan.generate(scope, %{draft | gem_revision: "missing"})
    assert %{choices: [preview]} = run(scope, draft)
    assert {:error, :name} = CharacterPlan.save(scope, draft, preview, " ")
    assert {:error, :unavailable} = CharacterPlan.save(other, draft, preview, "No")
    edited = edit(scope, draft, {:rule, {:exclude, @gloves}})
    assert {:error, :stale} = CharacterPlan.save(scope, edited, preview, "No")
    forged = put_in(preview.plan["gear"]["gloves"]["item"], @effigy)
    assert {:error, :stale} = CharacterPlan.save(scope, draft, forged, "No")
    ws = workspace(scope)
    {:ok, _} = Explore.change(scope, ws, {:spare, nil, item(@gloves), "gloves", :current, "1"})
    assert {:error, :stale} = CharacterPlan.save(scope, draft, preview, "No")
    assert [%{id: only}] = Builds.list(scope)
    assert only == ws.plan["id"]
  end

  test "Spirit Walker uses two different types without the sceptre and requires it for three",
       %{scope: scope, walker: draft} do
    assert %{choices: choices, issues: []} = run(scope, draft)
    assert pair = Enum.find(choices, &(&1.direction.mechanic == :two))
    assert trio = Enum.find(choices, &(&1.direction.mechanic == :three))
    assert independent = Enum.find(choices, &is_nil(&1.direction.mechanic))
    assert :kinship in pair.proof.active
    assert pair.plan["allocated"]["41861"]
    assert pair.plan["allocated"]["39887"]
    assert :effigy in trio.proof.active
    assert trio.plan["gear"]["off1"]["item"] == @effigy
    assert length(trio.proof.resources.sockets) > length(pair.proof.resources.sockets)
    assert trio.plan["notes"] =~ "Spirit"
    assert independent.proof == nil

    blocked = edit(scope, draft, {:rule, {:exclude, @effigy}})
    hard = edit(scope, blocked, {:settings, %{"mechanic" => "three"}})
    assert %{choices: [], issues: [%{reason: {:excluded, _}}]} = run(scope, hard)
    assert %{choices: choices} = run(scope, blocked)
    assert pair = Enum.find(choices, &(&1.direction.mechanic == :two))
    refute Enum.any?(choices, &(@effigy in Map.values(&1.equipment.ids)))
    assert pair.plan["gear"]["off1"]["stats"] != []
    assert {:ok, _} = CharacterPlan.save(scope, blocked, pair, "Two types")

    assert %{choices: [], issues: [%{reason: :third_companion}]} =
             run(scope, %{draft | mechanic: :two, skills: ~w(SkillGemTameBeast SkillGemWolfPack SkillGemRhoaMount)})
  end

  test "an impossible pin, skill pairing, hand or required level is reported", %{
    scope: scope,
    assassin: draft,
    walker: walker
  } do
    draft = edit(scope, draft, {:settings, %{"mechanic" => "stack"}})
    conflict = edit(scope, draft, {:pin, "22050", true})
    assert %{choices: [], issues: [%{reason: :poison_conflict}]} = run(scope, conflict)
    incompatible = edit(scope, draft, {:skill, "SkillGemLightningArrow"})
    assert %{choices: [], issues: [%{reason: :hands}]} = run(scope, incompatible)
    too_soon = %{walker | level: 10, mechanic: :three}
    assert %{choices: [], issues: [%{reason: {:level, _, level}}]} = run(scope, too_soon)
    assert level > 10
    assert {:error, :skills} = Draft.change(scope, draft, {:skill, "SupportGemDeadlyPoisonTwo"})
    assert {:error, :priority} = Draft.change(scope, draft, {:weight, "poison", 11})
    assert {:error, :ascendancy} = Draft.change(scope, draft, {:settings, %{"ascendancy" => "Huntress2"}})
    assert {:error, :allowance} = Draft.change(scope, draft, {:settings, %{"level" => "101"}})
    assert {:error, :socket} = Draft.change(scope, draft, {:pin, "not-a-node", true})
  end

  test "class-only and custom skill directions are pinned independently on each export", %{scope: scope} do
    for version <- Trees.versions() do
      assert {:ok, draft} = Draft.open(scope, "Sorceress", version.revision)
      assert %{choices: choices, issues: []} = run(scope, draft)
      assert first = Enum.find(choices, &match?(%{id: :frostbolt}, &1.sequence))
      assert %{choices: [spark]} = run(scope, %{draft | skills: ["SkillGemSpark"]})
      assert %{choices: [fireball]} = run(scope, %{draft | skills: ["SkillGemFireball"]})
      assert spark.direction.title == "Spark"
      assert fireball.direction.title == "Fireball"

      for spell <- [spark, fireball] do
        assert %{fight: %{metric: :rotation, normal: paid, conservative: late}} = spell.encounter
        assert paid.count > 0 and paid.spent.mana > 0
        assert paid.first_ms == 500 and late.first_ms == 750
        refute Yap.Calculations.Fight.quality(spell.encounter)
      end

      assert Enum.all?(choices ++ [spark, fireball], &(&1.plan["revision"] == version.revision))
      assert first.plan["revision"] == version.revision
      assert first.plan["gear_revision"] == draft.gear_revision
      assert first.plan["gem_revision"] == draft.gem_revision
      assert "WandMoreSpellDamage" in first.plan["gear"]["main1"]["stats"]
      assert first.proof == nil
      assert {:ok, _} = CharacterPlan.save(scope, draft, first, "A spellcaster")
      custom = edit(scope, draft, {:skill, "SkillGemIceStrike"})
      assert %{choices: [choice]} = run(scope, custom)
      assert [%{"id" => "SkillGemIceStrike"}] = choice.plan["skills"]
    end
  end
end
