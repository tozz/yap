defmodule Yap.Explore.CompanionArmsTest do
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.{Builds, Calculations, Explore, Stash}
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.{Candidates, Draft}
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  @gloves "unique:77"
  @hammer "unique:335"
  @effigy "unique:443"

  setup do
    scope = user_scope_fixture()
    {:ok, base} = Draft.open(scope, "Huntress")
    {:ok, draft} = Draft.change(scope, base, {:settings, %{"ascendancy" => "Huntress2", "style" => "summons"}})
    %{scope: scope, draft: draft}
  end

  test "a second riding option cannot crowd out a different way to equip the same weapon" do
    alternatives = [
      {:gloves, :three, false},
      {:ordinary, :two, false},
      {:ordinary, :two, true},
      {:ordinary, :three, true},
      {:passive, :three, false}
    ]

    entries =
      for {{access, count, riding} = key, rank} <- Enum.with_index(alternatives) do
        dir = %{armament: %{weapon: key}, mechanic: count}
        choice = %{direction: dir, companion_damage: %{access: access}, optional: false, encounter: nil}
        %{choice: choice, direction: dir, riding: riding, items: [key], interest: 0, potential: true, rank: rank}
      end

    selected = Candidates.retain(entries)
    assert Enum.map(selected, & &1.direction.armament.weapon) == List.delete_at(alternatives, 2)
  end

  test "an early attack does not crowd out minions available before companion unlocks", %{scope: scope, draft: d} do
    starter = %{
      d
      | level: 6,
        campaign: 0,
        ascendancy_points: 0,
        skills: ["SkillGemArmourBreaker"],
        weights: %{attack_damage: 8, evasion_percent: 5}
    }

    assert {:ok, ctx} = Draft.load(scope, starter)
    index = Yap.Explore.CharacterPlan.Style.index(ctx)
    assert {:ok, %{choices: [_ | _] = choices}} = CharacterPlan.plan(scope, starter)

    for choice <- choices do
      assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemArmourBreaker"))
      assert Enum.any?(choice.plan["skills"], &(index[&1["id"]].style == "summons"))
      assert Enum.all?(choice.plan["skills"], &(index[&1["id"]].minimum <= starter.level))
    end
  end

  test "missing companion gems leave only supported pairs and a reviewed alternative Mark", %{scope: scope, draft: d} do
    alias Yap.Calculations.Mechanics.{Index, Sources}
    alias Yap.Explore.CharacterPlan.{Directions, Utility}
    requested = %{d | skills: ["SkillGemArmourBreaker"]}
    assert {:ok, ctx} = Draft.load(scope, requested)
    assert {:ok, input} = Calculations.prepare(Builds.Plan.new(ctx.tree, d.class, false), d.gear_revision)
    sources = Sources.load(ctx.tree, %{input | scaling_revision: d.gem_revision, ascendancy: d.ascendancy})
    ctx = Map.merge(ctx, %{sources: sources, index: Index.load(ctx), owned: %{}})

    for missing <- ~w(SkillGemTameBeast SkillGemRhoaMount) do
      limited = %{ctx | gems: Map.drop(ctx.gems, [missing, "SkillGemSnipersMark"])}
      directions = Directions.candidates(limited)
      refute Map.has_key?(Yap.Explore.CharacterPlan.Style.index(limited), missing)
      assert Map.has_key?(Yap.Explore.CharacterPlan.Style.index(ctx), missing)
      assert pair = Enum.find(directions, &(is_map_key(&1, :armament) and &1.mechanic == :two))
      refute missing in pair.skills
      refute Enum.any?(directions, &(is_map_key(&1, :armament) and &1.mechanic == :three))
      marked = put_in(pair.armament.marked, true)
      assert [mark | _] = Utility.suggest(limited, marked, pair.skills, nil, %{})
      assert "Mark" in limited.gems[mark]["tags"]
      assert {:setup, _} = Utility.describe(mark)
    end
  end

  test "forced gloves do not buy a second copy of Giant's Blood or duplicate the same option", %{scope: scope, draft: d} do
    locked =
      Enum.reduce([@gloves, @hammer, @effigy], d, fn item, current ->
        {:ok, draft} = Draft.change(scope, current, {:rule, {:require, item}})
        draft
      end)

    for pins <- [%{}, %{"32349" => true}] do
      plan = %{locked | mechanic: :three, skills: ["SkillGemArmourBreaker"], pins: pins}
      assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, plan)
      assert [option] = Enum.filter(choices, &is_map_key(&1.direction, :armament))
      assert option.companion_damage.access == :gloves
      assert option.plan["allocated"]["32349"] == pins["32349"]
    end
  end

  test "a player action accompanies both companion counts without the transfer", %{scope: scope, draft: d} do
    plan = %{d | ascendancy_points: 0, skills: ~w(SkillGemWolfPack SkillGemArmourBreaker), weapon: "mace"}
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, plan)

    for count <- [:two, :three] do
      assert option = Enum.find(choices, &(&1.direction.mechanic == count))
      assert option.encounter.fight.label == "Armour Breaker"
      assert {:ok, combat} = CharacterPlan.combat(scope, option, %{})
      assert combat.right.skill == "Armour Breaker"
    end
  end

  test "excluding each link changes the working combination", %{scope: scope, draft: draft} do
    for excluded <- [@gloves, @hammer, @effigy] do
      {:ok, restricted} = Draft.change(scope, draft, {:rule, {:exclude, excluded}})
      assert {:ok, %{choices: [best | _] = choices}} = CharacterPlan.plan(scope, restricted)
      refute Enum.any?(choices, &(excluded in Map.values(&1.equipment.ids)))
      assert best.budget.ascendancy == 8

      case excluded do
        @gloves ->
          assert best.plan["allocated"]["32349"]
          assert best.companion_damage.access == :passive
          assert best.companion_damage.strength == 324
          assert best.companion_damage.attributes.str >= 324
          assert best.equipment.ids == %{"main1" => @hammer, "off1" => @effigy}

        @hammer ->
          assert best.equipment.ids == %{"main1" => "unique:334", "off1" => @effigy, "gloves" => @gloves}
          assert best.companion_damage.strength == 0
          assert_in_delta best.companion_damage.average, 111.6, 0.001

        @effigy ->
          assert best.companion_damage.companions == 2
          assert best.companion_damage.access == :ordinary
          refute best.companion_damage.mark
          refute Enum.any?(choices, &(&1.direction.mechanic == :three))
      end
    end
  end

  test "a self-found character can use an ordinary base without promising any unique drops", %{
    scope: scope,
    draft: draft
  } do
    {:ok, restricted} = Draft.change(scope, draft, {:rule, {:mode, :ssf}})
    assert {:ok, %{choices: [best | _]}} = CharacterPlan.plan(scope, restricted)
    refute best.optional
    assert best.equipment.drops == []
    assert best.companion_damage.source == :plain
    assert best.companion_damage.average > 0
    assert best.companion_damage.companions == 2
    assert best.companion_damage.access == :ordinary
    assert {:ok, id} = CharacterPlan.save(scope, restricted, best, "Early season")
    assert {:ok, saved} = Explore.open(scope, id)
    assert saved.slots == %{}
    assert Builds.load(scope, id)["notes"] =~ "plain base"
  end

  test "a requested spear attack keeps its weapon, the sceptre and the conditional Mark", %{scope: scope, draft: draft} do
    locked = %{draft | weapon: "spear", mechanic: :three, skills: ["SkillGemLightningSpear"]}
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, locked)
    assert choice = Enum.find(choices, & &1.companion_damage)
    assert choice.companion_damage.access == :ordinary
    assert choice.companion_damage.mark
    assert choice.equipment.ids["off1"] == @effigy
    assert choice.equipment.ids["main1"] =~ "Spear"
    assert hd(choice.plan["skills"])["id"] == "SkillGemLightningSpear"
    refute choice.plan["allocated"]["32349"]
  end

  test "requesting only the player attack keeps companion options open for summoners", %{scope: scope, draft: draft} do
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, %{draft | skills: ["SkillGemArmourBreaker"]})
    assert choice = Enum.find(choices, &match?(%{companions: 3}, &1.companion_damage))
    assert hd(choice.plan["skills"])["id"] == "SkillGemArmourBreaker"
  end

  test "a Rhoa on its own still receives the bonus when the player supplies the gear", %{scope: scope, draft: draft} do
    locked =
      Enum.reduce([@gloves, @hammer, @effigy], draft, fn item, current ->
        {:ok, draft} = Draft.change(scope, current, {:rule, {:require, item}})
        draft
      end)

    locked = %{locked | skills: ~w(SkillGemRhoaMount SkillGemArmourBreaker), pins: %{"765" => true}}
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, locked)
    assert single = Enum.find(choices, &(&1.direction.title == "Rhoa Mount"))
    assert %{companions: 1, average: 312.0, access: :gloves, break: "Armour Breaker"} = single.companion_damage
    assert single.encounter.fight.label == "Armour Breaker"
    assert single.plan["notes"] =~ "249.6–374.4 physical"
    refute single.plan["notes"] =~ "Tame Beast"
  end

  test "the player's repeatable attack survives a requested Rhoa and enough Spirit never repeats a capture", %{
    scope: scope,
    draft: draft
  } do
    locked = %{draft | skills: ["SkillGemRhoaMount", "SkillGemArmourBreaker"]}
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, locked)
    assert choice = Enum.find(choices, &match?(%{companions: 3}, &1.companion_damage))
    assert choice.encounter.fight.spirit > choice.encounter.fight.assumptions.spirit

    assert choice.encounter.fight.normal.stopped ==
             "The known reservations need #{choice.encounter.fight.spirit} Spirit."

    assert {:ok, %{fight: fight}} = CharacterPlan.encounter(scope, choice, %{"scenario" => "boss", "spirit" => "500"})
    assert fight.uncertain
    assert fight.metric == :attack
    assert fight.label == "Armour Breaker"
    assert fight.normal.attacks > 0
    assert fight.normal.opening == "Armour Breaker"
  end

  test "a bow can transfer damage to two companions without a conflicting offhand", %{scope: scope, draft: draft} do
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, %{draft | weapon: "bow"})
    assert choice = Enum.find(choices, & &1.companion_damage)
    assert choice.companion_damage.companions == 2
    assert choice.companion_damage.average > 0
    refute @effigy in Map.values(choice.equipment.ids)
    assert choice.equipment.ids["main1"] =~ "/Bows/"
  end

  test "a measured weapon with a projectile restriction can still use a melee action", %{scope: scope, draft: draft} do
    {:ok, required} = Draft.change(scope, draft, {:rule, {:require, "unique:337"}})
    {:ok, %{catalogues: catalogues}} = Stash.open(scope)
    pin = Enum.find(catalogues, &(&1.revision == draft.gear_revision))
    raw = Map.put(item("unique:337"), "damage", %{"physical" => %{"min" => 60, "max" => 140}})
    assert {:ok, copy} = Stash.change(scope, pin, {:save, nil, raw})
    locked = %{required | mechanic: :three, weapon: "spear", use_owned: true}
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, locked)
    assert choice = Enum.find(choices, & &1.companion_damage)
    assert choice.equipment.copies["main1"] == copy
    assert choice.companion_damage.average == 60.0
    assert hd(choice.plan["skills"])["id"] == "SkillGemWhirlingSlash"
  end

  test "the requested weapons can switch hands to transfer the stronger one", %{scope: scope, draft: draft} do
    mace = "base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace"
    {:ok, required} = Draft.change(scope, draft, {:rule, {:require, mace <> "1"}})
    {:ok, required} = Draft.change(scope, required, {:rule, {:require, mace <> "3"}})
    locked = %{required | mechanic: :two, skills: ["SkillGemArmourBreaker"]}
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, locked)
    assert best = Enum.find(choices, & &1.companion_damage)
    assert best.equipment.ids["main1"] == mace <> "3"
    assert best.equipment.ids["off1"] == mace <> "1"
    assert best.companion_damage.average == 9.0
  end

  test "an owned Runeforged spear can be used without proposing it as an ordinary drop", %{scope: scope, draft: draft} do
    spear = "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpearVerisium2a"
    {:ok, required} = Draft.change(scope, draft, {:rule, {:require, spear}})
    locked = %{required | mechanic: :three, skills: ["SkillGemLightningSpear"], use_owned: true}
    {:ok, %{catalogues: catalogues}} = Stash.open(scope)
    pin = Enum.find(catalogues, &(&1.revision == draft.gear_revision))
    raw = Map.put(item(spear), "damage", %{"physical" => %{"min" => 71, "max" => 119}})
    assert {:ok, copy} = Stash.change(scope, pin, {:save, nil, raw})
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, locked)
    assert choice = Enum.find(choices, & &1.companion_damage)
    assert choice.equipment.copies["main1"] == copy
    assert choice.companion_damage.source == :displayed
    assert choice.companion_damage.average == 57.0
  end

  test "a saved weapon swap compares the measured contribution, even between copies of one item", %{
    scope: scope,
    draft: draft
  } do
    alias Yap.Calculations.Difference
    assert {:ok, %{choices: [best | _]}} = CharacterPlan.plan(scope, draft)
    refute Map.has_key?(best.equipment.targets["gloves"], "interim")
    assert {:ok, id} = CharacterPlan.save(scope, draft, best, "A different Hammer")
    assert {:ok, ws} = Explore.open(scope, id)
    equip = fn ws, copy, slot -> Explore.change(scope, ws, {:save, nil, copy, slot, :current, "1"}) end
    assert {:ok, ws} = equip.(ws, item(@gloves), "gloves")
    assert {:ok, ws} = equip.(ws, hammer(416, 624), "main1")
    assert {:ok, old} = Calculations.prepare_saved(ws, :current, "1")
    assert {:ok, [change]} = Explore.preview(scope, ws, {:save, nil, hammer(468, 702), "main1", :current, "1"})
    assert change.calculated.companion_average == {312.0, 351.0}
    assert change.calculated[{:companion, "physical"}] == {{:range, 249.6, 374.4}, {:range, 280.8, 421.2}}
    assert {:ok, [blank]} = Explore.preview(scope, ws, {:save, nil, item(@hammer), "main1", :current, "1"})
    assert blank.calculated.companion_average == {312.0, :unmeasured}
    assert {:ok, ws} = equip.(ws, hammer(468, 702), "main1")
    assert {:ok, new} = Calculations.prepare_saved(ws, :current, "1")

    assert Difference.between(
             Difference.snapshot(Calculations.evaluate(old)),
             Difference.snapshot(Calculations.evaluate(new))
           ) == change
  end

  test "owned copies use measured ranges from the selected set, even after reopening", %{scope: scope, draft: draft} do
    add = fn raw ->
      {:ok, %{catalogues: catalogues}} = Stash.open(scope)
      pin = Enum.find(catalogues, &(&1.revision == draft.gear_revision))
      assert {:ok, id} = Stash.change(scope, pin, {:save, nil, raw})
      id
    end

    gloves = add.(item(@gloves, %{"str" => 16}))
    # A stronger Mark cannot make up for a copy that cannot fund the base reservations.
    add.(item(@effigy, %{"all" => 7, "marked_companion_damage" => 100}))
    stronger = add.(item(@effigy, %{"all" => 7, "marked_companion_damage" => 95, "spirit" => 151}))
    add.(item(@effigy, %{"all" => 7, "marked_companion_damage" => 50, "spirit" => 180}))
    add.(item(@effigy, %{"all" => 7, "marked_companion_damage" => 74, "spirit" => 151}))
    rolled = item(@effigy, %{"all" => 7, "marked_companion_damage" => 74, "spirit" => 170})
    sceptre = add.(Map.put(rolled, "required_level", 63))
    add.(item(@hammer))
    add.(hammer(416, 624))
    weapon = add.(hammer(468, 702))
    add.(Map.put(hammer(520, 780), "required_level", 91))

    {:ok, ssf} = Draft.change(scope, %{draft | use_owned: true}, {:rule, {:mode, :ssf}})
    assert {:ok, %{choices: [best | _]}} = CharacterPlan.plan(scope, ssf)
    assert best.equipment.copies == %{"main1" => weapon, "off1" => sceptre, "gloves" => gloves}
    assert best.equipment.drops == []
    assert best.companion_damage.source == :displayed
    assert best.companion_damage.added == %{"physical" => {280.8, 421.2}}
    assert best.companion_damage.mark.amount == 74
    assert {:ok, adjusted} = CharacterPlan.encounter(scope, best, %{"spirit" => "0"})
    assert adjusted.fight.normal.stopped =~ "Spirit"
    assert adjusted.fight.normal.attacks == 0
    assert {:ok, id} = CharacterPlan.save(scope, ssf, best, "My companions")
    assert {:ok, saved} = Explore.open(scope, id)
    assert saved.slots == best.equipment.copies
    assert {:ok, set1} = Calculations.prepare_saved(saved, :current, "1")
    assert {:ok, set2} = Calculations.prepare_saved(saved, :current, "2")
    equipped = Calculations.evaluate(set1)
    assert equipped.companion_damage.added == best.companion_damage.added
    assert equipped.totals.spirit >= 170
    assert best.encounter.fight.assumptions.spirit == equipped.totals.spirit
    assert best.encounter.fight.normal.attacks > 0
    assert best.encounter.fight.uncertain
    refute Calculations.evaluate(set2).companion_damage
    notes = Builds.load(scope, id)["notes"]
    assert notes =~ "displayed damage"
    assert notes =~ "74%"

    vest = "base:Metadata/Items/Armours/BodyArmours/FourBodyDex1"
    add.(item(vest))
    body = add.(Map.put(item(vest, %{"spirit" => 30}), "required_level", 15))
    {:ok, required} = Draft.change(scope, ssf, {:rule, {:require, vest}})
    assert {:ok, %{choices: [funded | _]}} = CharacterPlan.plan(scope, required)
    assert funded.equipment.copies["body"] == body
    assert funded.equipment.copies["off1"] == stronger
    assert funded.companion_damage.mark.amount == 95
    assert funded.encounter.fight.assumptions.spirit >= 181
    assert funded.encounter.fight.normal.attacks > 0
  end

  defp hammer(lo, hi), do: Map.put(item(@hammer), "damage", %{"physical" => %{"min" => lo, "max" => hi}})
end
