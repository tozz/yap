defmodule Yap.Explore.CharacterSequencesTest do
  use Yap.DataCase, async: true, group: :foreground_routes
  alias Yap.{Builds, Explore}
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft
  alias Yap.Calculations.Synergies.{Combinations, Recipes}
  import Yap.UsersFixtures
  import Yap.MechanicsFixtures, only: [versions: 0]

  defp run(scope, draft) do
    assert {:ok, result} = CharacterPlan.generate(scope, draft)
    result
  end

  defp edit(scope, draft, action) do
    assert {:ok, next} = Draft.change(scope, draft, action)
    next
  end

  defp save(scope, draft, choice) do
    assert {:ok, id} = CharacterPlan.save(scope, draft, choice, choice.direction.title)
    assert {:ok, ws} = Explore.open(scope, id)
    assert Builds.load(scope, id)["notes"] == choice.plan["notes"]
    refute Map.has_key?(ws.plan, "notes")

    for key <- ~w(allocated skills gear ascendancy revision gear_revision gem_revision) do
      assert ws.plan[key] == choice.plan[key]
    end

    assert ws.items == %{}
    assert ws.slots == %{}
    ws
  end

  test "Huntress plans check and preserve the whole skill sequence with both weapon configurations" do
    for v <- versions() do
      scope = user_scope_fixture()
      assert {:ok, d} = Draft.open(scope, "Huntress", v.revision)
      draft = edit(scope, d, {:settings, %{"mechanic" => "skill:twister", "scenario" => "boss"}})
      assert Draft.target(draft) == "skill:twister"
      assert %{issues: [], choices: [close, ranged, fire, parry]} = run(scope, draft)
      assert close.sequence.id == :close
      assert ranged.sequence.id == :ranged
      assert parry.sequence.id == :riposte
      assert parry.plan["gear"]["off1"]["item"] =~ "ShieldDex"
      refute Map.has_key?(fire.plan["gear"], "off1")
      assert fire.sequence.cost.base == 30
      assert fire.plan["ascendancy"] == "Huntress1"
      assert fire.budget.ascendancy > 0
      assert fire.budget.ascendancy <= fire.budget.ascendancy_limit
      assert fire.plan["notes"] =~ "Boss without adds"
      assert fire.plan["notes"] =~ "Prolonged Duration"
      refute fire.plan["notes"] =~ "Multishot"

      assert Enum.map(fire.sequence.steps, & &1.skill) ==
               ~w(SkillGemCombatFrenzy SkillGemWhirlingSlash SkillGemExplosiveSpear SkillGemTwister)

      assert fire.plan["notes"] =~ "4. Twister"
      assert length(fire.plan["skills"]) == 4
      assert fire.goal.weights.fire_damage > 0
      assert "IncreasedWeaponElementalDamagePercent" in fire.plan["gear"]["main1"]["stats"]
      assert {:error, :stale} = CharacterPlan.save(scope, draft, %{fire | sequence: close.sequence}, "Swapped")
      assert {:error, :stale} = CharacterPlan.save(scope, %{draft | scenario: :packs}, fire, "Wrong encounter")
      assert Builds.list(scope) == []
      save(scope, draft, fire)
      save(scope, draft, parry)
    end
  end

  test "a spear chain is independent of the order of requested gems and preserves user priorities" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Ranger")
    skills = ~w(SkillGemExplosiveSpear SkillGemWhirlingSlash SkillGemTwister)

    for ids <- [skills, Enum.reverse(skills)] do
      draft = %{d | skills: ids, weights: %{life_percent: 9}, ascendancy: "Ranger1"}
      assert %{issues: [], choices: [fire]} = run(scope, draft)
      assert fire.sequence.id == :fire
      assert hd(fire.plan["skills"])["id"] == "SkillGemTwister"
      assert fire.plan["ascendancy"] == "Ranger1"
      assert fire.goal.weights.life_percent == 9
      assert fire.plan["notes"] =~ "Multishot"
      assert fire.plan["notes"] =~ "Combat Frenzy"
      save(scope, draft, fire)
    end
  end

  test "Assassin and Spirit Walker retain their proven sources, fallback and exclusion rules" do
    for v <- versions() do
      scope = user_scope_fixture()
      {:ok, d} = Draft.open(scope, "Shadow", v.revision)
      draft = edit(scope, d, {:settings, %{"mechanic" => "skill:viper", "scenario" => "boss"}})
      assert %{issues: [], choices: [opening, stack, bite]} = run(scope, draft)
      assert opening.direction.item == :plaguefinger
      assert opening.equipment.ids["gloves"] == "unique:97"
      assert :plaguefinger in opening.proof.active
      assert stack.sequence.id == :stack
      assert bite.sequence.id == :bite
      assert bite.plan["notes"] =~ "Viper’s Bite"
      assert opening.plan["ascendancy"] == "Shadow1"
      assert {:ok, _} = CharacterPlan.save(scope, draft, bite, "Poison")
      excluded = edit(scope, draft, {:rule, {:exclude, "unique:97"}})
      assert %{choices: [_, _], issues: [%{reason: {:excluded, "Plaguefinger"}}]} = run(scope, excluded)
      {:ok, h} = Draft.open(scope, "Huntress", v.revision)
      walker = %{h | synergy: :companions, ascendancy: "Huntress2"}
      assert %{issues: [], choices: [wolves, pair, rhoa, trio]} = run(scope, walker)
      assert rhoa.sequence.id == :rhoa
      assert wolves.sequence.id == :wolves
      assert :kinship in pair.proof.active
      assert :effigy in trio.proof.active
      assert trio.sequence.cost.unknown == ["Tame Beast"]
      assert trio.plan["notes"] =~ "Rhoa"
      assert trio.plan["notes"] =~ "Spirit"
      excluded = edit(scope, walker, {:rule, {:exclude, "unique:443"}})
      assert %{choices: [_, alternative, _], issues: [%{reason: {:excluded, _}}]} = run(scope, excluded)
      assert alternative.sequence.id == :pair
      save(scope, excluded, alternative)
    end
  end

  @tag timeout: 120_000
  test "every expanded target and its simpler version generate, save and reopen against both exports" do
    for v <- versions(), class <- ~w(Ranger Mercenary Witch Sorceress Warrior Druid Monk Duelist) do
      scope = user_scope_fixture()
      {:ok, d} = Draft.open(scope, class, v.revision)
      {topic, branch} = Combinations.suggested(class)
      draft = %{d | synergy: topic}
      result = run(scope, draft)
      assert result.issues == []
      expected = Recipes.list(topic, :packs)
      assert Enum.map(result.choices, & &1.sequence.id) == Enum.map(expected, & &1.id)

      for {choice, recipe} <- Enum.zip(result.choices, expected) do
        assert choice.plan["ascendancy"] == branch
        assert hd(choice.plan["skills"])["id"] == Recipes.main(topic)
        assert Enum.map(choice.sequence.steps, & &1.skill) == Enum.map(recipe.steps, & &1.skill)
        assert choice.plan["notes"] =~ "1. "
        assert choice.plan["notes"] =~ hd(choice.sequence.steps).instruction
        assert choice.plan["gear"]["main1"]["stats"] != []
        assert Enum.any?(choice.plan["skills"], &(&1["supports"] != []))
        save(scope, draft, choice)
      end
    end
  end

  test "explicit hard skills, unavailable items, encounter and incompatible sources constrain targets" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Shadow")
    assert {:error, :invalid} = Draft.change(scope, d, {:settings, %{"mechanic" => "skill:invented"}})
    assert {:error, :invalid} = Draft.change(scope, d, {:settings, %{"scenario" => "invented"}})
    assert {:error, :synergy} = CharacterPlan.generate(scope, %{d | mechanic: :stack, synergy: :twister})
    assert {:error, :synergy} = CharacterPlan.generate(scope, %{d | scenario: :unknown})
    assert {:error, :synergy} = CharacterPlan.generate(scope, %{d | synergy: :unknown})
    {:ok, d} = Draft.open(scope, "Ranger")
    boss = %{d | synergy: :lightning_arrow, scenario: :boss}
    assert %{choices: [rod, _], issues: []} = run(scope, boss)
    assert rod.sequence.id == :rod
    assert "LocalLightningDamage" in rod.plan["gear"]["main1"]["stats"]
    assert %{choices: []} = run(scope, %{boss | skills: ["SkillGemTwister"]})
    forbidden = edit(scope, %{d | synergy: :fragmentation}, {:rule, {:require, "unique:97"}})
    assert %{choices: [direct], issues: [%{reason: {:blocked, reason}}]} = run(scope, forbidden)
    assert reason =~ "Plaguefinger"
    assert direct.sequence.id == :shot
    assert direct.plan["gear"]["gloves"]["item"] == "unique:97"
    switch = edit(scope, boss, {:settings, %{"mechanic" => "stack"}})
    assert switch.synergy == nil
    assert switch.mechanic == :stack
    assert Draft.target(switch) == "stack"
  end

  test "a required setup skill alone does not force its consumer or change its weapon rules" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Huntress")
    d = edit(scope, d, {:skill, "SkillGemWhirlingSlash"})
    assert %{choices: [choice]} = run(scope, edit(scope, d, {:rule, {:require, "unique:337"}}))
    assert [%{"id" => "SkillGemWhirlingSlash"}] = choice.plan["skills"]
    refute choice.sequence
  end

  test "the Rhoa can join Wolf Pack when the third type is unavailable" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Huntress")
    draft = edit(scope, %{d | synergy: :companions, skills: ["SkillGemRhoaMount"]}, {:rule, {:exclude, "unique:443"}})
    assert %{choices: [pair]} = run(scope, draft)
    assert Enum.map(pair.sequence.steps, & &1.skill) == ["SkillGemWolfPack", "SkillGemRhoaMount"]
    assert :kinship in pair.proof.active
    assert pair.sequence.cost.unknown == []
    refute pair.plan["notes"] =~ "Tame Beast"
    refute pair.plan["notes"] =~ "capturing"
    save(scope, draft, pair)
  end

  test "an owned spear with no physical hit cannot hide another base or a working copy" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Huntress")
    draft = %{d | synergy: :twister, use_owned: true}
    id = "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1"
    item = Yap.ExploreFixtures.item(id)
    ws = Yap.ExploreFixtures.workspace(scope)
    fire = Map.put(item, "damage", %{"fire" => %{"min" => 5, "max" => 80}})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, fire, "main1", :current, "1"})
    [bad] = Map.keys(ws.items)
    result = run(scope, draft)
    assert option = Enum.find(result.choices, &(&1.sequence.id == :fire))
    refute option.equipment.copies["main1"] == bad
    physical = Map.put(item, "damage", %{"physical" => %{"min" => 5, "max" => 80}})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, physical, "main1", :current, "1"})
    [good] = Map.keys(ws.items) -- [bad]
    assert option = Enum.find(run(scope, draft).choices, &(&1.sequence.id == :fire))
    assert option.equipment.copies["main1"] == good
    assert {:ok, saved} = CharacterPlan.save(scope, draft, option, "Pin with this spear")
    assert {:ok, ws} = Explore.open(scope, saved)
    assert ws.slots["main1"] == good
  end

  test "a charge diverted to allies or converted cannot fuel the next step" do
    for v <- versions(),
        {pin, passive} <- [{"33979", "Conduit"}, {"25520", "Resonance"}],
        {class, topic, blocked, alternative} <- [
          {"Huntress", :twister, [:fire, :riposte], :close},
          {"Monk", :falling_thunder, [:power], :slam}
        ] do
      scope = user_scope_fixture()
      {:ok, d} = Draft.open(scope, class, v.revision)
      result = run(scope, %{d | synergy: topic, pins: %{pin => true}})
      assert Enum.any?(result.choices, &(&1.sequence.id == alternative))
      assert Enum.all?(result.choices, &(&1.sequence.id not in blocked))
      assert length(result.issues) == length(blocked)

      for issue <- result.issues do
        assert {:blocked, reason} = issue.reason
        assert reason =~ passive
      end
    end
  end

  test "a required wand keeps a viable Volcano alternative on a Druid" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")
    wand = "base:Metadata/Items/Weapons/OneHandWeapons/Wands/FourWand1"
    result = run(scope, edit(scope, d, {:rule, {:require, wand}}))
    assert Enum.any?(result.choices, &match?(%{topic: :volcano, id: :channel}, &1.sequence))
    assert Enum.all?(result.choices, &(&1.equipment.ids["main1"] == wand))
  end

  test "recognised attack pairs use the suggested branch and save share-safe guidance" do
    scope = user_scope_fixture()
    {:ok, draft} = Draft.open(scope, "Ranger")
    assert %{choices: [rod]} = run(scope, %{draft | skills: ~w(SkillGemLightningRod SkillGemLightningArrow)})
    assert rod.plan["ascendancy"] == "Ranger1"
    assert rod.plan["notes"] =~ "within chaining range"
    {:ok, draft} = Draft.open(scope, "Huntress")
    draft = %{draft | skills: ~w(SkillGemTwister SkillGemExplosiveSpear)}
    assert %{choices: [fire]} = run(scope, draft)
    assert fire.plan["ascendancy"] == "Huntress1"
    assert fire.plan["notes"] =~ "30 base Spirit"
    assert fire.plan["notes"] =~ "Pin needs"
    save(scope, draft, fire)
  end

  test "a converted Volcano does not plan around prohibited fire damage" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Sorceress")
    draft = edit(scope, %{d | synergy: :volcano, pins: %{"42680" => true}}, {:rule, {:require, "unique:498"}})
    assert %{choices: [spell]} = run(scope, draft)
    assert spell.sequence.id == :channel
    assert Map.get(spell.goal.weights, :chaos_damage, 0) > 0
    refute Map.has_key?(spell.goal.weights, :fire_damage)
    assert spell.plan["notes"] =~ "Blackflame Covenant"
  end

  test "a mandatory unique without physical weapon damage does not promise Pin or Shock from conversion" do
    for {class, topic, key, blocked} <- [
          {"Huntress", :twister, "unique:339", :fire},
          {"Monk", :falling_thunder, "unique:204", :power}
        ] do
      scope = user_scope_fixture()
      {:ok, d} = Draft.open(scope, class)
      draft = edit(scope, %{d | synergy: topic}, {:rule, {:require, key}})
      result = run(scope, draft)
      refute Enum.any?(result.choices, &(&1.sequence.id == blocked))
      assert Enum.any?(result.issues, fn issue -> match?({:blocked, _}, issue.reason) end)
      assert result.choices != []
    end
  end

  test "gear targets include the shifted ailment source and a totem setup explains its per-totem cost" do
    scope = user_scope_fixture()

    for {class, topic, combo, priority} <- [
          {"Ranger", :lightning_arrow, :thunder, "LocalFireDamage"},
          {"Monk", :falling_thunder, :power, "LocalFireDamage"},
          {"Mercenary", :fragmentation, :shatter, "LocalLightningDamage"}
        ] do
      {:ok, d} = Draft.open(scope, class)
      draft = edit(scope, %{d | synergy: topic}, {:rule, {:require, "unique:76"}})
      choice = Enum.find(run(scope, draft).choices, &(&1.sequence.id == combo))
      assert priority in choice.plan["gear"]["main1"]["stats"]
      assert choice.plan["notes"] =~ "The Three Dragons"
    end

    {:ok, d} = Draft.open(scope, "Warrior")
    [first | _] = run(scope, %{d | synergy: :shockwave_totem, pins: %{"45202" => true}}).choices
    assert first.plan["notes"] =~ "75 Spirit"
    assert first.plan["notes"] =~ "Ancestral Bond"
  end

  test "a fire-only weapon can start the Shock chain with Shaper of Storms but not through Plaguefinger" do
    for v <- versions() do
      scope = user_scope_fixture()
      {:ok, d} = Draft.open(scope, "Sorceress", v.revision)

      draft =
        edit(
          scope,
          %{d | synergy: :falling_thunder, ascendancy: "Sorceress1", pins: %{"39640" => true}},
          {:rule, {:require, "unique:204"}}
        )

      result = run(scope, draft)
      assert power = Enum.find(result.choices, &(&1.sequence.id == :power)), inspect(result.issues)
      assert power.plan["notes"] =~ "Shaper of Storms"
      save(scope, draft, power)
      prohibited = edit(scope, draft, {:rule, {:require, "unique:97"}})
      blocked = run(scope, prohibited)
      assert Enum.all?(blocked.choices, &(&1.sequence.id != :power))
      assert Enum.any?(blocked.issues, fn issue -> match?({:blocked, _}, issue.reason) end)
    end
  end

  test "missing or changed optional support data cannot seed automatic poison links" do
    alias Yap.Explore.CharacterPlan.Directions
    scope = user_scope_fixture()
    {:ok, draft} = Draft.open(scope, "Shadow")
    {:ok, ctx} = Draft.load(scope, draft)
    base = Yap.Builds.Plan.new(ctx.tree, draft.class, false)
    {:ok, input} = Yap.Calculations.prepare(base, draft.gear_revision)
    sources = Yap.Calculations.Mechanics.Sources.load(ctx.tree, %{input | scaling_revision: draft.gem_revision})
    key = "SupportGemDeadlyPoisonTwo"

    for mechanic <- [:stack, :all_hits, :necrotic],
        gems <- [Map.delete(ctx.gems, key), put_in(ctx.gems, [key, "id"], ctx.gems["SupportGemPin"]["id"])] do
      ctx = Map.merge(ctx, %{draft: %{draft | mechanic: mechanic}, gems: gems, sources: sources, owned: %{}})
      [dir] = Directions.candidates(ctx)
      assert {:ok, setup} = Directions.setup(ctx, dir)
      refute key in hd(setup.skills)["supports"]
      if mechanic == :stack, do: assert("SupportGemComorbidity" in hd(setup.skills)["supports"])
    end
  end

  test "Ancestral Bond makes a manually required totem unusable without Spirit" do
    scope = user_scope_fixture()
    {:ok, warrior} = Draft.open(scope, "Warrior")
    draft = %{warrior | skills: ["SkillGemShockwaveTotem"], pins: %{"45202" => true, "14793" => true}}
    assert %{choices: [], issues: [%{reason: :no_spirit}]} = run(scope, draft)
  end

  test "a single required Falling Thunder starts with the uncharged slam and no missing producer" do
    scope = user_scope_fixture()
    {:ok, monk} = Draft.open(scope, "Monk")
    assert %{choices: [choice]} = run(scope, %{monk | skills: ["SkillGemFallingThunder"]})
    assert [%{"id" => "SkillGemFallingThunder", "supports" => links}] = choice.plan["skills"]
    assert length(links) == 5
    assert "SupportGemMartialTempoTwo" in links
    refute "SupportGemPerpetualCharge" in links
    assert choice.sequence.id == :slam
  end

  test "generic links account for actual restrictions on Freeze, physical damage and spending mana" do
    scope = user_scope_fixture()

    for {class, gem, pins, required, prohibited} <- [
          {"Mercenary", "SkillGemPermafrostBolts", %{}, "unique:97", ~w(SupportGemIceBite SupportGemGlaciation)},
          {"Mercenary", "SkillGemPermafrostBolts", %{}, "unique:307", ~w(SupportGemIceBite SupportGemGlaciation)},
          {"Mercenary", "SkillGemPermafrostBolts", %{"18684" => true}, nil, ~w(SupportGemIceBite SupportGemGlaciation)},
          {"Sorceress", "SkillGemSpark", %{"51749" => true}, nil, ~w(SupportGemArcaneSurge)},
          {"Warrior", "SkillGemRollingSlam", %{"18684" => true}, nil, ~w(SupportGemBrutality SupportGemBrutalityTwo)}
        ] do
      {:ok, d} = Draft.open(scope, class)
      d = if required, do: edit(scope, d, {:rule, {:require, required}}), else: d
      result = run(scope, %{d | skills: [gem], pins: pins})
      assert [choice] = result.choices, inspect(result.issues)
      [row] = choice.plan["skills"]
      assert row["supports"] != []
      assert row["supports"] -- prohibited == row["supports"], inspect({class, row})
    end
  end

  test "a starting Plague Bearer needs permission for poison damage" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Shadow")

    for pin <- ~w(59451 18684) do
      result = run(scope, %{d | skills: ["SkillGemPlagueBearer"], pins: %{pin => true}})
      assert result.choices == []
      assert [%{reason: {:blocked, _}}] = result.issues
    end
  end

  test "a verifiable shift in damage also changes template priorities and linked supports" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Ranger")
    draft = edit(scope, %{d | synergy: :lightning_arrow}, {:rule, {:require, "unique:345"}})
    result = run(scope, draft)
    assert length(result.choices) == 3, inspect(result.issues)

    for choice <- result.choices do
      assert choice.goal.weights.chaos_damage == 10
      refute Map.has_key?(choice.goal.weights, :lightning_damage)
      refute Map.has_key?(choice.goal.weights, :elemental_attack)

      for row <- choice.plan["skills"] do
        refute Enum.any?(
                 row["supports"],
                 &(&1 in ~w(SupportGemPrimalArmament SupportGemPrimalArmamentTwo SupportGemElementalPenetration))
               )
      end

      assert choice.plan["notes"] =~ "Voltaxic Rift"
    end

    save(scope, draft, hd(result.choices))

    {:ok, d} = Draft.open(scope, "Huntress")
    draft = edit(scope, %{d | synergy: :twister, pins: %{"18684" => true}}, {:rule, {:require, "unique:338"}})
    assert fire = Enum.find(run(scope, draft).choices, &(&1.sequence.id == :fire))
    refute Map.has_key?(fire.goal.weights, :physical_damage)
    refute fire.plan["notes"] =~ "Use physical hits"
    assert fire.plan["notes"] =~ "Chainsting"
    refute Enum.any?(fire.plan["skills"], &("SupportGemPin" in &1["supports"]))
    save(scope, draft, fire)
  end

  test "a required low-level targe satisfies the same Parry source as a buckler" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Huntress")
    targe = "base:Metadata/Items/Armours/Shields/FourShieldStrDex1"

    draft =
      edit(scope, %{d | synergy: :twister, level: 1, campaign: 0, ascendancy_points: 0}, {:rule, {:require, targe}})

    assert parry = Enum.find(run(scope, draft).choices, &(&1.sequence.id == :riposte))
    assert parry.plan["gear"]["off1"]["item"] == targe
    save(scope, draft, parry)
  end

  test "an owned copy that supplies a pinned damage gain survives an equal-attribute duplicate" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Monk")
    key = "base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1"

    draft =
      edit(
        scope,
        %{
          d
          | use_owned: true,
            level: 19,
            campaign: 0,
            ascendancy_points: 0,
            synergy: :falling_thunder,
            pins: %{"23907" => true}
        },
        {:rule, {:require, key}}
      )

    ws = Yap.ExploreFixtures.workspace(scope)
    bad = Map.put(Yap.ExploreFixtures.item(key), "damage", %{"chaos" => %{"min" => 5, "max" => 10}})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, bad, "main1", :current, "1"})
    [bad_id] = Map.keys(ws.items)
    weak = Map.put(bad, "damage", %{"cold" => %{"min" => 5, "max" => 10}})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, weak, "main1", :current, "1"})
    [weak_id] = Map.keys(ws.items) -- [bad_id]
    good = Map.merge(bad, %{"required_level" => 2, "damage" => %{"cold" => %{"min" => 50, "max" => 100}}})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, good, "main1", :current, "1"})
    [good_id] = Map.keys(ws.items) -- [bad_id, weak_id]
    early = run(scope, draft)
    assert Enum.any?(early.issues, &(&1.reason == {:skill_level, "Siphoning Strike", 22}))
    draft = %{draft | level: 22}
    result = run(scope, draft)
    assert power = Enum.find(result.choices, &(&1.sequence.id == :power)), inspect(result.issues)
    assert power.equipment.copies["main1"] == good_id
    assert {:ok, id} = CharacterPlan.save(scope, draft, power, "Ice Storm")
    assert {:ok, saved} = Explore.open(scope, id)
    assert saved.slots["main1"] == good_id
    assert saved.items == ws.items
  end

  test "ordinary and Plaguefinger poison targets prefer different owned daggers" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Shadow")
    draft = edit(scope, %{d | use_owned: true}, {:rule, {:require, Yap.ExploreFixtures.dagger()}})
    ws = Yap.ExploreFixtures.workspace(scope)
    elemental = Yap.ExploreFixtures.measured_dagger(fire: {40, 50})
    physical = Map.put(Yap.ExploreFixtures.measured_dagger(physical: {20, 30}), "required_level", 2)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, elemental, "main1", :current, "1"})
    [fire] = Map.keys(ws.items)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, physical, "main1", :current, "1"})
    [ordinary] = Map.keys(ws.items) -- [fire]

    for {mechanic, expected} <- [stack: ordinary, all_hits: fire] do
      assert %{choices: [choice]} = run(scope, %{draft | mechanic: mechanic})
      assert choice.equipment.copies["main1"] == expected
    end
  end

  test "a manual solo spell remains available for utility with a warning about blocked damage" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Sorceress")
    draft = edit(scope, d, {:rule, {:require, "unique:498"}})

    for {skill, topic} <- [{"SkillGemIceNova", :ice_nova}, {"SkillGemVolcano", :volcano}] do
      request = %{draft | skills: [skill]}
      result = run(scope, request)
      assert [choice] = result.choices, inspect(result.issues)
      assert [%{"id" => ^skill}] = choice.plan["skills"]
      assert Enum.any?(choice.warnings, &(&1 =~ "base elemental damage"))
      refute choice.sequence
      refute Map.has_key?(choice.goal.weights, :cold_damage)
      refute Map.has_key?(choice.goal.weights, :fire_damage)
      assert %{choices: []} = run(scope, %{request | synergy: topic})
    end
  end

  test "an optional Lightning Spear never receives detrimental Attunement under Avatar of Fire" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Huntress")

    for d <- [%{d | synergy: :companions}, %{d | mechanic: :two}] do
      result = run(scope, %{d | pins: %{"18684" => true}})
      assert pair = Enum.find(result.choices, &(&1.direction.mechanic == :two))
      assert row = Enum.find(pair.plan["skills"], &(&1["id"] == "SkillGemLightningSpear"))
      refute "SupportGemLightningInfusion" in row["supports"]
    end
  end

  test "Avatar of Fire redirects physical priorities across direct bolts and totem slams" do
    scope = user_scope_fixture()

    for {class, topic} <- [{"Mercenary", :fragmentation}, {"Warrior", :shockwave_totem}] do
      {:ok, d} = Draft.open(scope, class)
      draft = %{d | pins: %{"18684" => true}, synergy: topic}
      result = run(scope, draft)
      assert result.choices != [], inspect(result.issues)

      for choice <- result.choices do
        assert Map.get(choice.goal.weights, :fire_damage, 0) > 0
        refute Map.has_key?(choice.goal.weights, :physical_damage)
      end

      assert [explicit | _] = run(scope, %{draft | weights: %{physical_damage: 3}}).choices
      assert explicit.goal.weights.physical_damage == 3
    end
  end

  test "an unusable cannon cannot displace an owned crossbow that fires ammunition" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Mercenary")
    ws = Yap.ExploreFixtures.workspace(scope)
    base = "base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow"

    for suffix <- ~w(14Endgame 5), reduce: ws do
      ws ->
        item = Map.put(Yap.ExploreFixtures.item(base <> suffix), "damage", %{"physical" => %{"min" => 5, "max" => 40}})
        {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item, "main1", :current, "1"})
        ws
    end

    result = run(scope, %{d | synergy: :fragmentation, use_owned: true})
    assert length(result.choices) == 2, inspect(result.issues)

    for choice <- result.choices do
      assert choice.equipment.ids["main1"] == base <> "5"
      assert choice.equipment.copies["main1"]
    end
  end

  test "Cannons, Ready! uses a requested projectile attack in the same weapon set" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Mercenary")
    draft = %{d | ascendancy: "Mercenary1", pins: %{"37523" => true}, synergy: :shockwave_totem}
    result = run(scope, %{draft | skills: ["SkillGemLightningArrow"]})
    assert [choice] = result.choices, inspect(result.issues)
    assert choice.sequence.id == :slams
    assert choice.plan["notes"] =~ "Cannons, Ready!"
    assert choice.plan["notes"] =~ "Lightning Arrow"

    for {id, name} <- [
          {"SkillGemPermafrostBolts", "Permafrost Bolts"},
          {"SkillGemFragmentationRounds", "Fragmentation Rounds"}
        ] do
      result = run(scope, %{draft | skills: [id]})
      assert [choice] = result.choices, inspect(result.issues)
      assert choice.sequence.id == :slams
      assert choice.plan["notes"] =~ "Cannons, Ready!"
      assert choice.plan["notes"] =~ name
    end

    assert %{choices: []} = run(scope, %{draft | skills: ["SkillGemSpark"]})
  end

  test "a fire conversion keeps rod bursts and directs the saved priorities to their final type" do
    scope = user_scope_fixture()
    {:ok, ranger} = Draft.open(scope, "Ranger")
    draft = %{ranger | synergy: :lightning_arrow, pins: %{"18684" => true}}
    result = run(scope, draft)
    assert Enum.map(result.choices, & &1.sequence.id) == [:rod, :arrow], inspect(result.issues)
    assert [%{reason: {:blocked, _}}] = result.issues

    for choice <- result.choices do
      assert choice.goal.weights.fire_damage == 10
      refute Map.has_key?(choice.goal.weights, :lightning_damage)
      assert choice.plan["notes"] =~ "Avatar of Fire"
      assert hd(choice.plan["gear"]["main1"]["stats"]) == "LocalFireDamage"
    end

    helmet = edit(scope, draft, {:rule, {:require, "unique:76"}})
    result = run(scope, helmet)
    assert herald = Enum.find(result.choices, &(&1.sequence.id == :thunder)), inspect(result.issues)
    save(scope, helmet, herald)
  end

  test "Avatar of Fire takes priority over Voltaxic Rift without discarding the player's other goals" do
    scope = user_scope_fixture()
    {:ok, ranger} = Draft.open(scope, "Ranger")
    draft = %{ranger | synergy: :lightning_arrow, pins: %{"18684" => true}, weights: %{life_percent: 8}}
    draft = edit(scope, draft, {:rule, {:require, "unique:345"}})
    result = run(scope, draft)
    assert Enum.map(result.choices, & &1.sequence.id) == [:rod, :arrow], inspect(result.issues)

    for choice <- result.choices do
      assert choice.goal.weights.life_percent == 8
      assert choice.goal.weights.fire_damage == 10
      refute Map.has_key?(choice.goal.weights, :chaos_damage)
      assert Enum.any?(choice.plan["skills"], &("SupportGemPrimalArmamentTwo" in &1["supports"]))
      refute choice.plan["notes"] =~ "Scale the converted hit with chaos"
    end
  end
end
