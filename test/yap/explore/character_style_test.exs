defmodule Yap.Explore.CharacterStyleTest do
  use Yap.DataCase, async: true
  alias Yap.Builds
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.{Candidates, Draft, Style}
  import Yap.ExploreFixtures, only: [initial_search: 2]
  import Yap.UsersFixtures
  import Yap.MechanicsFixtures, only: [versions: 0]

  setup do
    %{scope: user_scope_fixture()}
  end

  defp start(scope, branch, style, weapon, revision \\ nil) do
    {:ok, d} = Draft.open(scope, String.replace(branch, ~r/\d$/, ""), revision)
    {:ok, d} = Draft.change(scope, d, {:settings, %{"ascendancy" => branch, "style" => style, "weapon" => weapon}})
    d
  end

  defp plan(scope, d) do
    assert {:ok, result} = initial_search(scope, d)
    assert result.choices != [], inspect(result.issues)
    assert result.choices == Enum.uniq_by(result.choices, & &1.direction)
    {:ok, ctx} = Draft.load(scope, d)

    for c <- result.choices do
      assert c.plan["class"] == d.class
      assert c.plan["ascendancy"] == d.ascendancy

      if d.weapon do
        assert ctx.picker.items[c.equipment.ids["main1"]].class in Style.types(d.weapon)
      end

      assert d.skills -- Enum.map(c.plan["skills"] || [], & &1["id"]) == []
    end

    result.choices
  end

  test "Area attacks can discover a Titan slam, and a triggered follow-up cannot lead a build", %{scope: scope} do
    for v <- versions() do
      d = start(scope, "Warrior1", "area", "", v.revision)
      {:ok, ctx} = Draft.load(scope, d)
      index = Style.index(ctx)
      refute index["SkillGemToxicDomain"].style
      assert index["SkillGemSuperchargedSlam"].style == "melee"
      assert Style.matches?(ctx, %{skills: ~w(SkillGemSuperchargedSlam SkillGemShockwaveTotem), branch: "Warrior1"})
      refute Style.matches?(ctx, %{skills: ~w(SkillGemWhirlingBlades SkillGemSuperchargedSlam), branch: "Warrior1"})
      refute Style.matches?(ctx, %{skills: ~w(SkillGemShockwaveTotem), branch: "Warrior1"})
      refute Style.matches?(ctx, %{skills: ~w(SkillGemToxicDomain), branch: "Warrior1"})

      choices = plan(scope, d)
      refute Enum.any?(choices, &("SkillGemToxicDomain" in &1.direction.skills))
      assert c = Enum.find(choices, &(&1.direction.skills == ~w(SkillGemSuperchargedSlam SkillGemShockwaveTotem)))
      assert c.budget.ascendancy == 8
      assert c.plan["allocated"]["42275"]
      assert c.plan["allocated"]["3762"]
      assert c.plan["allocated"]["59540"]
      assert Enum.any?(c.branches, &(&1.key == "59540" and &1.verified))
      assert c.equipment.drops == []
      assert Enum.any?(c.encounter.results, &(&1.key == :ground_eruption and &1.facts.opportunity))
      assert bonus = Enum.find(choices, &(&1.equipment.ids["main1"] == "unique:197"))
      assert bonus.direction.skills == c.direction.skills
      assert bonus.plan["gear"]["main1"]["item"] == "unique:197"
      assert bonus.plan["notes"] =~ "Hrimnor's Hymn"
      assert bonus.equipment.drops == ["unique:197"]
      assert Enum.any?(bonus.encounter.results, &(&1.key == :ground_eruption and &1.facts.additional_aftershocks == 1))
      assert {:ok, id} = CharacterPlan.save(scope, d, bonus, "Optional aftershock")
      assert Builds.load(scope, id)["gear"] == bonus.plan["gear"]
    end
  end

  test "requested Toxic Domain needs an independent projectile hit on the same set", %{scope: scope} do
    d = start(scope, "Warrior1", "area", "spear")
    choices = plan(scope, %{d | skills: ["SkillGemToxicDomain"]})

    {:ok, ctx} = Draft.load(scope, d)
    index = Style.index(ctx)

    for c <- choices do
      assert Enum.any?(c.plan["skills"], fn row ->
               row["set"] in ["1", "all"] and Map.has_key?(index[row["id"]].actions.uses, :toxic_bloom)
             end)

      assert c.plan["notes"] =~ "Toxic Pustule"
    end

    # Rake itself cannot trigger the effect. A third skill must supply it.
    requested = ~w(SkillGemToxicDomain SkillGemRake)

    for c <- plan(scope, %{d | skills: requested}) do
      assert %{event: :toxic_bloom, payoff: id} = c.direction.pair
      assert id not in requested
      assert Enum.any?(c.plan["skills"], &(&1["id"] == id and &1["set"] == "1"))
      assert Enum.any?(c.encounter.results, &(&1.facts[:pair] == c.direction.pair and &1.facts.opportunity))
    end
  end

  test "an optional Aftershock weapon respects exclusions and solo self-found availability", %{scope: scope} do
    d = start(scope, "Warrior1", "area", "mace")

    for action <- [{:exclude, "unique:197"}, {:mode, :ssf}] do
      {:ok, draft} = Draft.change(scope, d, {:rule, action})
      choices = plan(scope, draft)
      assert Enum.any?(choices, &(&1.direction.skills == ~w(SkillGemSuperchargedSlam SkillGemShockwaveTotem)))
      refute Enum.any?(choices, &(&1.equipment.ids["main1"] == "unique:197"))
    end
  end

  test "area is an additional property of appropriate weapons and forms", %{scope: scope} do
    for {weapon, lead} <- [
          {"mace", "RollingSlam"},
          {"quarterstaff", "IceStrike"},
          {"crossbow", "PermafrostBolts"},
          {"spear", "Twister"},
          {"talisman", "FuriousSlam"}
        ] do
      d = start(scope, "Warrior1", "area", weapon)
      {:ok, ctx} = Draft.load(scope, d)
      assert Style.matches?(ctx, %{skills: ["SkillGem" <> lead], branch: d.ascendancy})
      assert Style.fits_weapon?(Style.index(ctx)["SkillGem" <> lead], d)
    end
  end

  test "a player must choose the Ascendancy and how to fight, and the server owns all dependent menus", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Druid")
    assert {:error, :ascendancy} = initial_search(scope, d)
    assert {:error, :style} = initial_search(scope, %{d | ascendancy: "Druid2"})
    assert {:error, :ascendancy} = initial_search(scope, %{d | ascendancy: "Shadow1", style: "melee"})
    d = start(scope, "Druid2", "melee", "talisman")
    assert {:error, :unavailable} = initial_search(user_scope_fixture(), d)

    for {field, value, reason} <- [
          {"style", "ranged_or_melee", :style},
          {"weapon", "bow", :weapon_choice},
          {"form", "fox", :form_choice},
          {"damage", "void", :priority}
        ] do
      assert {:error, ^reason} = Draft.change(scope, d, {:settings, %{field => value}})
    end

    {:ok, d} = Draft.change(scope, d, {:settings, %{"form" => "wolf", "damage" => "cold"}})

    assert {:ok, %{weapon: "talisman", form: nil, damage: "cold"} = d} =
             Draft.change(scope, d, {:settings, %{"style" => "ranged", "weapon" => "talisman", "form" => "wolf"}})

    assert {:ok, %{weapon: nil, form: nil}} =
             Draft.change(scope, d, {:settings, %{"style" => "traps", "weapon" => "talisman"}})
  end

  test "Shaman forms are binding across both exports and Cross Slash has a real source for the Mark", %{scope: scope} do
    for v <- versions() do
      d = start(scope, "Druid2", "melee", "talisman", v.revision)
      wolf = %{d | form: "wolf", damage: "cold", weights: %{cold_damage: 4}}
      choices = plan(scope, wolf)
      lunar = Enum.find(choices, &(&1.direction.skills == ["SkillGemLunarAssault"]))
      slash = Enum.find(choices, &(get_in(&1.sequence, [:id]) == :predator))
      assert lunar.direction.skills == ["SkillGemLunarAssault"]
      assert lunar.budget.ascendancy >= 6
      assert Enum.all?(~w(62523 28745 58646), &lunar.plan["allocated"][&1])
      assert lunar.plan["notes"] =~ "100 Glory"
      assert lunar.goal.weights.cold_damage == 4
      assert slash.sequence.id == :predator
      assert Enum.map(slash.sequence.steps, & &1.name) == ["Pounce", "Cross Slash"]
      assert slash.plan["notes"] =~ "both gouges"
      assert {:ok, id} = CharacterPlan.save(scope, wolf, slash, "Marked wolf")
      assert Builds.load(scope, id)["skills"] == slash.plan["skills"]
      assert {:error, :stale} = CharacterPlan.save(scope, %{wolf | form: "bear"}, slash, "Different form")

      for {style, form, first} <- [
            {"melee", "bear", "SkillGemFuriousSlam"},
            {"ranged", "wyvern", "SkillGemRollingMagma"}
          ] do
        requested = %{d | style: style, form: form}
        {:ok, ctx} = Draft.load(scope, requested)
        index = Style.index(ctx)

        for choice <- plan(scope, requested) do
          assert index[hd(choice.direction.skills)].form == form
        end

        assert Enum.any?(plan(scope, %{requested | skills: [first]}), &(first in &1.direction.skills))
      end

      blocked = %{wolf | skills: ["SkillGemRollingMagma"]}
      assert {:ok, %{choices: [], issues: [%{reason: :style_conflict}]}} = initial_search(scope, blocked)
    end
  end

  test "Oracle Volcano follows the selected form and weapon, including actual secondary skills", %{scope: scope} do
    for v <- versions() do
      d = start(scope, "Druid1", "caster", "talisman", v.revision)

      for {form, attack} <- [{"wyvern", "Rolling Magma"}, {"bear", "Furious Slam"}] do
        [c] = plan(scope, %{d | form: form, damage: "fire"})
        assert Enum.map(c.sequence.steps, & &1.name) == ["Volcano", attack]
        assert c.goal.weights.fire_damage == 10
        assert "SupportGemPersistenceTwo" in hd(c.plan["skills"])["supports"]
      end

      [channel] = plan(scope, %{d | weapon: "wand", synergy: :volcano})
      assert channel.sequence.id == :channel
      refute channel.plan["allocated"]["37782"]

      for fireball <- plan(scope, %{d | weapon: "wand", skills: ["SkillGemFireball"]}) do
        assert fireball.plan["allocated"]["37782"]
        assert fireball.plan["notes"] =~ "visage"
      end

      assert channel.direction.skills == ["SkillGemVolcano"]

      assert {:ok, %{choices: []}} =
               initial_search(scope, %{d | weapon: "wand", synergy: :volcano, skills: ["SkillGemRollingMagma"]})
    end
  end

  test "hybrid options cover the selected weapons and include the actual event producers", %{scope: scope} do
    for {weapon, topic} <- [
          {"dagger", :flame_wall},
          {"sword", :charged_slash},
          {"mace", :shockwave_totem},
          {"quarterstaff", :volcano},
          {"spear", :twister},
          {"bow", :flame_wall},
          {"crossbow", :flame_wall},
          {"wand", :dark_effigy},
          {"staff", :dark_effigy},
          {"sceptre", :dark_effigy}
        ] do
      d = start(scope, "Druid1", "hybrid", weapon)
      choices = plan(scope, d)
      assert choice = Enum.find(choices, &match?(%{topic: ^topic}, &1.sequence)), weapon
      assert length(choice.sequence.steps) >= 2
      if topic == :dark_effigy, do: assert(hd(choice.sequence.steps).name == "Essence Drain")
    end
  end

  test "Assassin uses the selected dagger and poison goal without losing an explicitly requested mechanic", %{
    scope: scope
  } do
    d = start(scope, "Shadow1", "melee", "dagger")
    {:ok, d} = Draft.change(scope, %{d | damage: "poison"}, {:focus, "all_hits"})
    choices = plan(scope, d)
    assert Enum.any?(choices, &("unique:169" in Map.values(&1.equipment.ids)))
    assert Enum.any?(choices, &("unique:169" not in Map.values(&1.equipment.ids)))

    for c <- choices do
      assert c.equipment.ids["gloves"] == "unique:97"
      assert c.goal.weights.poison == 10
      assert c.proof.active != []
    end

    assert {:ok, %{choices: [], fallback: nil}} = initial_search(scope, %{d | weapon: "mace"})
    {:ok, d} = Draft.change(scope, d, {:rule, {:exclude, "unique:97"}})
    assert {:ok, %{choices: [], fallback: fallback}} = initial_search(scope, d)
    assert fallback.draft == %{d | mechanic: :stack}
  end

  test "the dagger Monk finds both Impale steps before Dreamer's Wrath without a hardcoded build", %{scope: scope} do
    for v <- versions() do
      d = start(scope, "Monk3", "hybrid", "dagger", v.revision)
      [c | _] = plan(scope, %{d | scenario: :boss})
      assert c.plan["allocated"]["34817"]

      assert Enum.map(c.sequence.steps, & &1.name) == [
               "Herald of Chayula",
               "Whirling Blades",
               "Blade Vortex",
               "Dreamer's Wrath"
             ]

      assert c.plan["notes"] =~ "extract Impales"

      assert Enum.map(c.plan["skills"], & &1["id"]) ==
               ~w(SkillGemWhirlingBlades SkillGemBladeVortex SkillGemDespair SkillGemWindDancer SkillGemAttrition)

      explicit = %{d | grant: "34817", skills: ~w(SkillGemBladeVortex SkillGemWhirlingBlades)}
      [pair | _] = plan(scope, explicit)
      assert {:ok, _} = CharacterPlan.save(scope, explicit, pair, "Decay")
      assert {:ok, %{choices: []}} = initial_search(scope, %{explicit | level: 40})
    end
  end

  test "a requested Druid grant still needs a compatible setup skill", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "wand")
    {:ok, d} = Draft.change(scope, d, {:focus, "grant:Druid1:37782"})
    [spell | _] = plan(scope, %{d | skills: ["SkillGemFireball"]})
    assert spell.plan["allocated"]["37782"]
    assert spell.plan["notes"] =~ "visage"

    assert {:ok, %{choices: [], issues: [%{reason: {:blocked, reason}} | _]}} =
             initial_search(scope, %{d | skills: ["SkillGemVolcano"]})

    assert reason =~ "Align Fate"
    shaman = start(scope, "Druid2", "melee", "talisman")
    {:ok, shaman} = Draft.change(scope, %{shaman | form: "wolf"}, {:focus, "grant:Druid2:28745"})
    [wolf | _] = plan(scope, shaman)
    assert wolf.plan["allocated"]["28745"]
    assert wolf.plan["notes"] =~ "100 Glory"
    assert {:ok, _} = CharacterPlan.save(scope, shaman, wolf, "Elemental hits")
  end

  test "an item rule can eliminate the entire first page of automatic weapons", %{scope: scope} do
    staff = "base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1"
    d = start(scope, "Druid2", "melee", nil)
    {:ok, required} = Draft.change(scope, d, {:rule, {:require, staff}})
    choices = plan(scope, required)
    assert Enum.all?(choices, &(&1.equipment.ids["main1"] == staff))
    assert {:ok, _} = CharacterPlan.save(scope, required, hd(choices), "Staff")
    [early | _] = plan(scope, %{d | weapon: "quarterstaff", level: 10})
    assert early.sequence.id == :slam
    [poison | _] = plan(scope, %{d | damage: "poison"})
    assert hd(poison.direction.skills) == "SkillGemViperStrike"
    assert poison.goal.weights.poison > 0

    refute Enum.any?(
             plan(scope, %{d | weapon: "talisman", form: "wyvern", scenario: :boss}),
             &("SkillGemWyvernDevour" in &1.direction.skills)
           )
  end

  test "a damaging spell can empower a visage without hitting but cannot bypass a prohibition", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "staff")
    {:ok, d} = Draft.change(scope, d, {:skill, "grant:Druid1:37782"})

    assert {:ok, %{choices: [], issues: [%{reason: {:blocked, message}}]}} =
             initial_search(scope, %{d | skills: ["SkillGemVolcano"]})

    assert message =~ "Align Fate"

    for id <- ~w(SkillGemContagion SkillGemTornado SkillGemFireball) do
      [spell | _] = plan(scope, %{d | skills: [id]})
      assert spell.plan["notes"] =~ "visage"
      assert "StaffMoreSpellDamage" in spell.plan["gear"]["main1"]["stats"]
    end

    {:ok, blocked} = Draft.change(scope, %{d | skills: ["SkillGemFireball"]}, {:rule, {:require, "unique:498"}})
    assert {:ok, %{choices: []}} = initial_search(scope, blocked)
    converted = plan(scope, %{blocked | pins: Map.put(blocked.pins, "42680", true)})
    assert Enum.any?(converted, &(&1.direction.skills == ["SkillGemFireball"]))

    for c <- converted do
      assert c.plan["notes"] =~ "visage"
      assert c.plan["notes"] =~ "Blackflame"
      assert Enum.any?(c.branches, &(&1.key == "37782" and &1.verified))
    end
  end

  test "requiring a payoff alone preserves its producers and the attack's actual delivery", %{scope: scope} do
    d = start(scope, "Druid1", "totems", "wand")
    effigy = %{d | skills: ["SkillGemDarkEffigy"]}
    [c] = plan(scope, effigy)
    assert c.sequence.id == :debuff
    assert "SkillGemEssenceDrain" in c.direction.skills
    assert {:ok, %{choices: []}} = initial_search(scope, %{effigy | pins: %{"59451" => true}})

    for slash <- plan(scope, %{start(scope, "Druid2", "melee", "talisman") | skills: ["SkillGemWolfCrossSlash"]}) do
      assert "SkillGemWolfPounce" in slash.direction.skills
    end

    [shot] = plan(scope, %{d | style: "ranged", weapon: "bow", synergy: :flame_wall})
    assert shot.sequence.id == :arrows
    assert [_, %{name: "Lightning Arrow"}] = shot.sequence.steps

    for weapon <- ["crossbow", nil] do
      c = start(scope, "Mercenary1", "totems", weapon)
      [ballista | _] = plan(scope, %{c | pins: %{"37523" => true}, skills: ["SkillGemArtilleryBallista"]})
      assert "SkillGemPermafrostBolts" in Enum.map(ballista.plan["skills"], & &1["id"])
      assert ballista.plan["notes"] =~ "Cannons, Ready!"
    end
  end

  test "a Squire's own weapon need not match a player's sword or bow", %{scope: scope} do
    for {style, family} <- [{"melee", "sword"}, {"ranged", "bow"}] do
      d = start(scope, "Duelist2", style, family)
      {:ok, d} = Draft.change(scope, d, {:settings, %{"squire_skill" => "SkillGemRollingSlam"}})
      [choice | _] = plan(scope, d)
      assert choice.squire.name == "Rolling Slam"
      assert choice.plan["allocated"]["52006"]
      refute "SkillGemRollingSlam" in Enum.map(choice.plan["skills"], & &1["id"])
      assert {:ok, _} = CharacterPlan.save(scope, d, choice, "A separate attack")
    end
  end

  test "Assassin and Acolyte grant plans require compatible producers", %{scope: scope} do
    assassin = start(scope, "Shadow1", "melee", "dagger")
    [ambush] = plan(scope, %{assassin | grant: "19530"})
    assert ambush.direction.skills == ["SkillGemViperStrike"]
    monk = start(scope, "Monk3", "hybrid", "dagger")
    [blade | _] = plan(scope, %{monk | skills: ["SkillGemBladeVortex"]})
    assert blade.sequence.topic == :decay
    assert "SkillGemWhirlingBlades" in blade.direction.skills
    incompatible = %{monk | grant: "34817", style: "caster", skills: ["SkillGemFireball"]}
    assert {:ok, %{choices: []}} = initial_search(scope, incompatible)
    [area | _] = plan(scope, %{monk | style: "area", skills: ["SkillGemBladeVortex"]})
    assert area.plan["notes"] =~ "Impale"
    assert "SkillGemWhirlingBlades" in Enum.map(area.plan["skills"], & &1["id"])
  end

  test "requiring a granted skill from the picker needs a usable trigger", %{scope: scope} do
    for {branch, style, weapon, grant, skill} <- [
          {"Monk3", "caster", "dagger", "34817", "SkillGemFireball"},
          {"Ranger1", "melee", "spear", "5817", "SkillGemWhirlingSlash"}
        ] do
      d = start(scope, branch, style, weapon)
      {:ok, d} = Draft.change(scope, %{d | skills: [skill]}, {:skill, "grant:#{branch}:#{grant}"})
      assert {:ok, result} = initial_search(scope, d)

      assert result.choices == [] or
               Enum.all?(result.choices, fn c -> Enum.any?(c.branches, &(&1.key == grant and &1.verified)) end)

      assert result.issues != [] or result.choices != []
    end
  end

  test "a Deadeye projectile needs a different attack in its Mirage socket", %{scope: scope} do
    d = start(scope, "Ranger1", "ranged", "spear")

    d = %{
      d
      | level: 21,
        campaign: 4,
        ascendancy_points: 2,
        skills: ~w(SkillGemExplosiveSpear SkillGemLightningSpear SkillGemStormLance)
    }

    {:ok, d} = Draft.change(scope, d, {:skill, "grant:Ranger1:5817"})
    assert {:ok, result} = initial_search(scope, d)
    assert result.issues != [] or result.choices != []

    for choice <- result.choices ++ plan(scope, %{d | skills: Enum.take(d.skills, 2)}) do
      assert Enum.any?(choice.branches, &(&1.key == "5817" and &1.verified))
      assert %{facts: %{target: attack}} = Enum.find(choice.encounter.results, &(&1.key == :mirage))
      refute Enum.any?(choice.plan["skills"], &(&1["id"] == attack))
    end
  end

  test "a secondary minion or companion cannot replace the main skill’s weapon priorities", %{scope: scope} do
    for {branch, style, weapon, params, expected} <- [
          {"Druid2", "melee", "talisman", %{skills: ~w(SkillGemWolfCrossSlash)}, "LocalPhysicalDamage"},
          {"Huntress2", "summons", "spear", %{mechanic: :two}, "LocalLightningDamage"},
          {"Shadow1", "melee", "dagger", %{mechanic: :all_hits, skills: ~w(SkillGemWolfPack)}, "LocalLightningDamage"},
          {"Druid1", "caster", "wand", %{skills: ~w(SkillGemWolfPack SkillGemFireball)}, "WandMoreSpellDamage"},
          {"Witch1", "summons", "sceptre", %{skills: ~w(SkillGemSkeletalSniper)}, "MinionLife"}
        ] do
      d = Map.merge(start(scope, branch, style, weapon), params)
      [choice | _] = plan(scope, d)
      assert expected in choice.plan["gear"]["main1"]["stats"]
    end
  end

  test "a granted skill asking for a compatible producer compares up to four working directions", %{scope: scope} do
    for {branch, key, style} <- [
          {"Druid2", "28745", "melee"},
          {"Druid1", "37782", "caster"},
          {"Druid1", "4197", "melee"}
        ] do
      d = start(scope, branch, style, nil)
      choices = plan(scope, %{d | grant: key})
      assert length(Enum.uniq_by(choices, &Candidates.family(&1.direction))) == 4
      for c <- choices, do: assert(Enum.any?(c.branches, &(&1.key == key and &1.verified)))
    end
  end

  test "a required summon can lead alongside a damaging player skill", %{scope: scope} do
    for {branch, family, skills} <- [
          {"Witch3", "wand", ~w(SkillGemSkeletalStormMage SkillGemFireball)},
          {"Huntress2", "spear", ~w(SkillGemRhoaMount SkillGemLightningSpear)}
        ] do
      d = start(scope, branch, "summons", family)
      [choice | _] = plan(scope, %{d | skills: Enum.reverse(skills)})
      assert Enum.map(choice.plan["skills"], & &1["id"]) == skills ++ ["SkillGemElementalWeakness"]
    end
  end

  test "poison traps cannot be suggested as a source of poison on a tree that prevents it", %{scope: scope} do
    for {branch, key} <- [{"Druid2", "18684"}, {"Shadow1", "59451"}] do
      d = start(scope, branch, "traps", "traps")
      blocked = %{d | damage: "poison", pins: %{key => true}}
      choices = plan(scope, blocked)
      refute Enum.any?(choices, &("SkillGemPoisonTrap" in &1.direction.skills))

      assert {:ok, %{choices: [], issues: [%{reason: {:blocked, _}}]}} =
               initial_search(scope, %{blocked | skills: ["SkillGemPoisonTrap"]})
    end
  end

  test "a short Ascendancy budget buys usable branches before loose minor stats", %{scope: scope} do
    for v <- versions(),
        {branch, style, weapon, settings} <- [
          {"Druid1", "caster", "wand", %{skills: ["SkillGemVolcano"]}},
          {"Druid2", "melee", "talisman",
           %{form: "wolf", skills: ["SkillGemLunarAssault"], weights: %{armour_percent: 5}}}
        ] do
      d = Map.merge(start(scope, branch, style, weapon, v.revision), settings)

      for budget <- [2, 4], choice <- plan(scope, %{d | level: 44, ascendancy_points: budget}) do
        assert choice.budget.ascendancy == budget
        assert Enum.count(choice.branches, & &1.verified) == div(budget, 2)
      end

      pin = if branch == "Druid1", do: "56505", else: "28022"

      for pinned <- plan(scope, %{d | level: 44, ascendancy_points: 2, pins: %{pin => true}}) do
        assert pinned.budget.ascendancy <= 2
        assert pinned.plan["allocated"][pin]
      end
    end
  end

  test "a conditional first hit cannot by itself power a Druid grant", %{scope: scope} do
    for {branch, key, style, weapon, skill} <- [
          {"Druid1", "37782", "caster", "staff", "SkillGemDetonateDead"},
          {"Druid2", "28745", "melee", "talisman", "SkillGemWyvernDevour"}
        ] do
      d = start(scope, branch, style, weapon)

      assert {:ok, %{choices: [], issues: [%{reason: {:blocked, _}}]}} =
               initial_search(scope, %{d | grant: key, skills: [skill], scenario: :boss})
    end

    # Snap alone supplies no first hit. A generated option now supplies
    # the projectile itself, which can independently enable the grant.
    d = start(scope, "Druid1", "caster", "staff")

    for c <- plan(scope, %{d | grant: "4197", skills: ["SkillGemColdSnap"], scenario: :boss}) do
      assert Enum.any?(c.plan["skills"], &(&1["id"] == "SkillGemFrostbolt"))
      assert Enum.any?(c.branches, &(&1.key == "4197" and &1.verified))

      assert Enum.any?(
               c.encounter.results,
               &match?(%{facts: %{opportunity: true, pair: %{event: :frostbolt_blast}}}, &1)
             )
    end
  end

  test "another spell can open a fight without hiding the condition on Snap or Detonate Dead", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "staff")
    d = %{d | grant: "37782", scenario: :boss}

    for c <- plan(scope, %{d | skills: ~w(SkillGemColdSnap SkillGemFrostbolt)}) do
      assert c.plan["notes"] =~ "Cast Snap on a Frostbolt"
      refute c.plan["notes"] =~ "Frozen, Ignited or Shocked"
      assert Enum.any?(c.branches, &(&1.key == "37782" and &1.verified))
    end

    choices = plan(scope, %{d | skills: ~w(SkillGemDetonateDead SkillGemFireball)})
    {sacrifices, ordinary} = Enum.split_with(choices, &(get_in(&1.direction, [:pair, :event]) == :sacrificed_skeleton))
    assert ordinary != [] and sacrifices != []

    for c <- ordinary do
      assert c.plan["notes"] =~ "create a corpse"
    end

    for c <- sacrifices do
      assert c.plan["notes"] =~ "living Skeleton in place of a corpse"
      refute c.plan["notes"] =~ "create a corpse"
      assert Enum.any?(c.encounter.results, &(&1.facts[:pair] == c.direction.pair and &1.facts[:opportunity]))
    end

    for c <- choices do
      assert Enum.any?(c.branches, &(&1.key == "37782" and &1.verified))
    end
  end

  test "a caster requesting the producer alongside a totem can lead with that spell", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "wand")

    for c <- plan(scope, %{d | skills: ~w(SkillGemDarkEffigy SkillGemEssenceDrain)}) do
      assert Enum.map(c.plan["skills"], & &1["id"]) ==
               ~w(SkillGemEssenceDrain SkillGemDarkEffigy SkillGemDespair SkillGemTimeOfNeed)

      assert c.plan["notes"] =~ "give Dark Effigy a target"
    end
  end

  test "a physical dagger ambush can use Stealth without a second primer", %{scope: scope} do
    for v <- versions(), skill <- ~w(SkillGemShadowAssault SkillGemBladeOfNight) do
      d = start(scope, "Shadow1", "melee", "dagger", v.revision)

      for c <- plan(scope, %{d | damage: "physical", skills: [skill], scenario: :packs}) do
        assert Enum.any?(c.branches, &(&1.key == "19530" and &1.verified))
        assert c.plan["notes"] =~ "Bloodstalker"
      end
    end
  end

  test "a wand prioritizes spell criticals only when the chosen skill can crit", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "wand")
    fireball = %{d | skills: ["SkillGemFireball"]}
    choices = plan(scope, fireball)

    assert ordinary =
             Enum.find(
               choices,
               &(&1.direction.skills == ["SkillGemFireball"] and not is_map_key(&1.direction, :equipment_plan))
             )

    assert "SupportGemControlledDestruction" in hd(ordinary.plan["skills"])["supports"]
    refute "SpellCriticalStrikeChance" in ordinary.plan["gear"]["main1"]["stats"]

    # Select the version that uses Effigy of Cruelty's spell critical effect.
    {:ok, required} = Draft.change(scope, fireball, {:rule, {:require, "unique:312"}})
    choices = plan(scope, required)

    assert effigy =
             Enum.find(choices, fn c ->
               c.direction.skills == ["SkillGemFireball"] and c.equipment.ids["off1"] == "unique:312" and
                 get_in(c.direction, [:equipment_plan, :host]) == "SkillGemFireball"
             end)

    refute "SupportGemControlledDestruction" in hd(effigy.plan["skills"])["supports"]
    assert "SpellCriticalStrikeChance" in effigy.plan["gear"]["main1"]["stats"]

    for dot <- plan(scope, %{d | skills: ["SkillGemContagion"]}) do
      refute "SpellCriticalStrikeChance" in dot.plan["gear"]["main1"]["stats"]
    end
  end

  test "Tempest Caller keeps a working elemental spell even when it is the requested grant", %{scope: scope} do
    d = start(scope, "Sorceress1", "caster", "wand")

    for c <- plan(scope, %{d | skills: ["SkillGemFireball"]}) do
      refute "SupportGemControlledDestruction" in hd(c.plan["skills"])["supports"]
      assert Enum.any?(c.branches, &(&1.key == "12882" and &1.verified))
    end

    choices = plan(scope, %{d | grant: "12882"})

    for c <- choices do
      assert c.plan["skills"] != []
      assert Enum.any?(c.branches, &(&1.key == "12882" and &1.verified))
    end

    assert {:ok, %{choices: [], issues: [%{reason: {:blocked, message}}]}} =
             initial_search(scope, %{d | grant: "12882", skills: ["SkillGemContagion"]})

    assert message =~ "Elemental Storm"
  end

  test "Blackflame changes the preferred element without changing explicit weights or a second attack", %{scope: scope} do
    d = start(scope, "Sorceress1", "caster", "wand")
    d = %{d | damage: "fire", pins: %{"42680" => true}}

    for key <- ~w(SkillGemFireball SkillGemVolcano), c <- plan(scope, %{d | skills: [key]}) do
      assert Map.fetch!(c.goal.weights, :chaos_damage) >= 8
      refute c.goal.weights[:fire_damage]

      if "SkillGemOrbOfStorms" in c.direction.skills do
        # A separate Lightning hit can still trigger Elemental Storm.
        assert c.goal.weights.lightning_damage > 0
        assert Enum.any?(c.branches, &(&1.key == "12882" and &1.verified))
      else
        refute c.plan["allocated"]["12882"]
      end

      assert c.plan["notes"] =~ "Blackflame"
    end

    for explicit <- plan(scope, %{d | skills: ["SkillGemFireball"], weights: %{fire_damage: 3}}) do
      assert explicit.goal.weights.fire_damage == 3
    end

    [magma] = plan(scope, %{d | weapon: "talisman", form: "wyvern", synergy: :volcano})
    assert magma.goal.weights.fire_damage > 0
    assert magma.goal.weights.chaos_damage > 0
  end

  test "Avatar of Fire prevents a fully converted fire spell from leading", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "wand")
    d = %{d | damage: "fire", pins: %{"42680" => true, "18684" => true}}
    refute Enum.any?(plan(scope, d), &("SkillGemFireball" in &1.direction.skills))

    assert {:ok, %{choices: [], issues: [%{reason: {:blocked, reason}} | _] = issues}} =
             initial_search(scope, %{d | skills: ["SkillGemFireball"]})

    for %{reason: {:blocked, message}} <- issues do
      assert message =~ "Blackflame" and message =~ "Avatar of Fire"
    end

    assert reason =~ "Fireball"
    assert reason =~ "Blackflame"
    assert reason =~ "Avatar of Fire"
  end

  test "a damage-only spell cannot bypass a prohibition by adding a utility row", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "wand")

    for {pin, source} <- [{"18684", "Avatar of Fire"}, {"59451", "Withering Disintegration"}] do
      d = %{d | damage: "chaos", pins: %{pin => true}}
      for c <- plan(scope, d), do: refute("SkillGemContagion" in c.direction.skills)

      for skills <- [~w(SkillGemContagion SkillGemBlink), ~w(SkillGemSoulExtraction)] do
        assert {:ok, %{choices: [], issues: [%{reason: {:blocked, message}}]}} =
                 initial_search(scope, %{d | skills: skills})

        assert message =~ source
      end

      for mixed <- plan(scope, %{d | skills: ~w(SkillGemEssenceDrain SkillGemContagion)}) do
        assert hd(mixed.plan["skills"])["id"] == "SkillGemEssenceDrain"
        assert mixed.plan["notes"] =~ source
      end
    end
  end

  test "a staff that prevents the only hit cannot trigger Moment of Vulnerability", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "staff")
    {:ok, blocked} = Draft.change(scope, %{d | grant: "4197", level: 55}, {:rule, {:require, "unique:498"}})

    for skill <- ~w(SkillGemSpark SkillGemFireball) do
      assert {:ok, %{choices: [], issues: [%{reason: {:blocked, reason}}]}} =
               initial_search(scope, %{blocked | skills: [skill]})

      assert reason =~ "Moment of Vulnerability"
    end

    for extra <- [%{skills: ["SkillGemFireball"], pins: %{"42680" => true}}, %{skills: ["SkillGemBonestorm"]}] do
      choices = plan(scope, Map.merge(blocked, extra))
      assert Enum.any?(choices, &(&1.direction.skills == extra.skills))
      for c <- choices, do: assert(Enum.any?(c.branches, &(&1.key == "4197" and &1.verified)))
    end
  end

  test "automatic caster suggestions leave out completely blocked spells even beside Blink", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "staff")
    {:ok, blocked} = Draft.change(scope, %{d | damage: "lightning"}, {:rule, {:require, "unique:498"}})

    for required <- [[], ["SkillGemBlink"]], c <- plan(scope, %{blocked | skills: required}) do
      refute hd(c.direction.skills) in ~w(SkillGemFireball SkillGemSpark SkillGemArc SkillGemIceNova SkillGemFrostbolt)
      refute Enum.any?(c.warnings, &String.contains?(&1, "base elemental damage"))
    end

    [explicit] = plan(scope, %{blocked | skills: ["SkillGemSpark"]})
    assert Enum.any?(explicit.warnings, &String.contains?(&1, "base elemental damage"))
    refute Enum.any?(explicit.branches, &(&1.key == "4197" and &1.verified))

    # Screamcatcher cannot rule out a spell whose hit already converts.
    fire = %{blocked | damage: "fire", pins: %{"42680" => true}}
    assert converted = Enum.find(plan(scope, fire), &("SkillGemVolcano" in &1.direction.skills))
    assert converted.plan["allocated"]["42680"]
    assert converted.equipment.ids["main1"] == "unique:498"
    assert Enum.any?(converted.warnings, &(&1 =~ "Blackflame Covenant" and &1 =~ "Volcano"))
    assert {:ok, _} = CharacterPlan.save(scope, fire, converted, "Converted Volcano")
  end

  test "summon-led companions sharing a damaging weapon retain weapon priorities", %{scope: scope} do
    for {type, attack} <- [{"spear", "SkillGemLightningSpear"}, {"bow", "SkillGemLightningArrow"}] do
      d = start(scope, "Huntress2", "summons", type)

      for c <- plan(scope, %{d | skills: ["SkillGemRhoaMount", attack]}) do
        assert Enum.any?(c.branches, &(&1.key == "765" and &1.verified))
        assert "LocalPhysicalDamage" in c.plan["gear"]["main1"]["stats"]
      end
    end
  end

  test "a caster with two required companions keeps the requested spell as its main skill", %{scope: scope} do
    d = start(scope, "Druid1", "caster", "wand")

    for c <- plan(scope, %{d | skills: ~w(SkillGemTameBeast SkillGemArc SkillGemWolfPack)}) do
      assert [%{"id" => "SkillGemArc", "supports" => [_ | _]} | _] = c.plan["skills"]
      assert c.plan["notes"] =~ "Companions enabled"
    end
  end

  test "a required utility keeps the attack for the Stealth grant", %{scope: scope} do
    d = start(scope, "Shadow1", "melee", "dagger")
    d = %{d | grant: "19530", skills: ["SkillGemBlink"]}
    [first | _] = plan(scope, d)
    assert hd(first.plan["skills"])["id"] == "SkillGemViperStrike"
    assert first.plan["allocated"]["19530"]
    assert {:ok, _} = CharacterPlan.save(scope, d, first, "Ambush and Blink")
  end

  @tag timeout: 120_000
  test "Archon requires a chaos hit and can use a spell or a working Herald", %{scope: scope} do
    melee = start(scope, "Monk3", "melee", nil)
    caster = start(scope, "Monk3", "caster", nil)

    for {base, skill, mode} <- [{melee, "SkillGemBloodiedBlade", :skill}, {caster, "SkillGemFireball", :focus}] do
      {:ok, requested} = Draft.change(scope, base, {mode, "grant:Monk3:34567"})
      blocked = %{requested | pins: Map.put(requested.pins, "18684", true), skills: [skill]}
      assert {:ok, %{choices: [], issues: issues}} = initial_search(scope, blocked)
      assert Enum.any?(issues, &match?(%{reason: {:blocked, "Archon of Chayula" <> _}}, &1))
    end

    for requested <- [%{melee | grant: "34567"}, %{caster | grant: "34567", skills: ["SkillGemEssenceDrain"]}] do
      [first | _] = plan(scope, requested)
      assert Enum.any?(first.branches, &(&1.key == "34567" and &1.verified))
      assert {:ok, _} = CharacterPlan.save(scope, requested, first, "Charge Archon")
    end
  end

  @tag timeout: 120_000
  test "a Herald checks a second attack if the requested payoff cannot open independently", %{scope: scope} do
    d = start(scope, "Monk3", "ranged", "bow")
    d = %{d | skills: ["SkillGemMagneticSalvo"], scenario: :boss}
    [first | _] = plan(scope, d)
    assert first.sequence.id == "SkillGemLightningRod"
    assert Enum.any?(first.branches, &(&1.key == "34817" and &1.verified))
    assert {:ok, _} = CharacterPlan.save(scope, d, first, "Lingering arrows")
  end

  @tag timeout: 120_000
  test "a complementary Herald proves extraction on the equipped set before the burst", %{scope: scope} do
    d = start(scope, "Monk3", "area", "dagger")
    d = %{d | skills: ["SkillGemBladeVortex"]}
    [first | _] = choices = plan(scope, d)

    for choice <- choices do
      assert Enum.map(choice.sequence.steps, & &1.name) == [
               "Herald of Chayula",
               "Whirling Blades",
               "Blade Vortex",
               "Dreamer's Wrath"
             ]

      assert choice.plan["notes"] =~ "extract Impales"
    end

    assert {:ok, _} = CharacterPlan.save(scope, d, first, "Living target")

    for key <- ["37548", "18684"] do
      assert {:ok, %{choices: []}} = initial_search(scope, %{d | pins: %{key => true}})
    end
  end

  test "a ranged Dreamer's Wrath Monk must also prove the requested Blade Vortex step", %{scope: scope} do
    d = start(scope, "Monk3", "ranged", "dagger")
    d = %{d | grant: "34817", skills: ~w(SkillGemWhirlingBlades SkillGemBladeVortex)}
    [c] = plan(scope, d)
    assert c.plan["notes"] =~ "extract Impales"

    assert Enum.map(c.sequence.steps, & &1.name) == [
             "Herald of Chayula",
             "Whirling Blades",
             "Blade Vortex",
             "Dreamer's Wrath"
           ]

    assert {:ok, %{choices: []}} = initial_search(scope, %{d | pins: %{"37548" => true}})
  end
end
