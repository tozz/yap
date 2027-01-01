defmodule Yap.Explore.IdentityTest do
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.{Builds, Calculations, Explore, Trees}
  alias Yap.Calculations.{Grants, Objective, Routes}
  alias Yap.Calculations.Ascendancy.Selection
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft
  import Yap.UsersFixtures
  import Yap.MechanicsFixtures, only: [versions: 0]

  setup do
    %{scope: user_scope_fixture()}
  end

  defp generate(scope, draft) do
    assert {:ok, result} = CharacterPlan.generate(scope, draft)
    result
  end

  defp target(scope, draft, value) do
    assert {:ok, draft} = Draft.change(scope, draft, {:settings, %{"mechanic" => value}})
    assert Draft.target(draft) == value
    draft
  end

  test "a setup spell, curse or travel skill never steals the damage role", %{scope: scope} do
    for {class, main, other, weight} <- [
          {"Shadow", "SkillGemSunder", "SkillGemEclipse", :attack_damage},
          {"Sorceress", "SkillGemArc", "SkillGemElementalWeakness", :spell_damage},
          {"Shadow", "SkillGemViperStrike", "SkillGemShroud", :poison}
        ] do
      {:ok, d} = Draft.open(scope, class)
      left = generate(scope, %{d | skills: [main, other]})
      right = generate(scope, %{d | skills: [other, main]})
      assert left.choices != []
      assert Enum.map(left.choices, & &1.direction) == Enum.map(right.choices, & &1.direction)

      for {a, b} <- Enum.zip(left.choices, right.choices) do
        assert Map.fetch!(a.goal.weights, weight) > 0
        assert a.plan["skills"] == b.plan["skills"]
        assert hd(a.plan["skills"])["id"] == main
        assert a.plan["allocated"] == b.plan["allocated"]
        assert a.equipment.ids == b.equipment.ids
      end
    end

    {:ok, d} = Draft.open(scope, "Sorceress")
    assert %{choices: [curse]} = generate(scope, %{d | skills: ["SkillGemElementalWeakness"]})
    refute Map.has_key?(curse.goal.weights, :spell_damage)
    refute Map.has_key?(curse.goal.weights, :cold_damage)
    assert %{choices: [one, two]} = generate(scope, %{d | skills: ~w(SkillGemFireball SkillGemArc)})
    assert Enum.sort([hd(one.direction.skills), hd(two.direction.skills)]) == ~w(SkillGemArc SkillGemFireball)
  end

  test "physical, ordinary and necrotic Assassin use connected, distinct branches on both exports", %{scope: scope} do
    for version <- versions() do
      {:ok, d} = Draft.open(scope, "Shadow", version.revision)
      blades = target(scope, d, "skill:blades")
      assert %{choices: [stealth, eclipse], issues: []} = generate(scope, blades)
      assert stealth.sequence.id == :ambush
      assert eclipse.sequence.id == :eclipse
      assert eclipse.sequence.cost.base == 60

      for result <- [stealth, eclipse] do
        assert result.budget.ascendancy == 8
        assert result.plan["allocated"]["63282"]
        assert result.plan["allocated"]["19530"]
        assert result.plan["allocated"]["12799"]
        assert result.goal.pins == %{}
        refute result.plan["allocated"]["22050"]
        assert result.plan["notes"] =~ "Dark Fortune"
        links = hd(result.plan["skills"])["supports"]
        assert length(links) == 5
        assert "SupportGemMartialTempoTwo" in links
      end

      assert %{choices: [boss | _]} = generate(scope, %{blades | scenario: :boss})
      refute boss.plan["allocated"]["29307"]
      assert boss.plan["allocated"]["12799"]

      d = %{d | ascendancy: "Shadow1"}
      assert %{choices: [ordinary]} = generate(scope, %{d | mechanic: :stack})
      assert ordinary.plan["allocated"]["42596"]
      refute ordinary.plan["allocated"]["22050"]
      assert "22050" in ordinary.goal.excluded
      assert %{choices: [converted]} = generate(scope, %{d | mechanic: :necrotic})
      assert converted.plan["allocated"]["22050"]
      assert converted.plan["allocated"]["63282"]
    end
  end

  test "the connected search honours protected purchases, choices, exclusions and the actual allowance" do
    plan = Yap.ExploreFixtures.shadow([])
    {:ok, tree} = Trees.fetch(plan["revision"])
    {:ok, input} = Calculations.prepare(plan, Yap.Gear.latest()["1.0.1"])
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, weights: %{poison: 8}, excluded: MapSet.new(["19530"])}

    for n <- 0..8 do
      {:ok, request} = Routes.prepare(tree, "Shadow", plan, %{goal | ascendancy_points: n})
      next = Selection.plan(tree, request, input, :packs, Selection.entries(tree, request, input.gear))
      assert next.goal == request.goal
      assert next.required == request.required
      assert {:ok, route} = Routes.generate(tree, next, :fresh)
      profile = Yap.Calculations.Priorities.prepare(tree, input.gear, next)
      selected = Selection.spend(tree, next, profile, route.tree["allocated"])
      assert map_size(selected) <= n
      refute selected["19530"]
      refute selected["11312"]
      refute selected["63282"]
      assert {:ok, _} = Routes.finish(tree, next, :complete, selected)
    end

    pinned = %{goal | pins: %{"11312" => "176"}, ascendancy_points: 4}
    {:ok, request} = Routes.prepare(tree, "Shadow", plan, pinned)
    entries = Selection.entries(tree, request, input.gear)
    selected = Selection.plan(tree, request, input, :boss, entries)
    assert selected.required["11312"] == "176"
    assert selected.goal.pins == pinned.pins
    assert {:ok, route} = Routes.generate(tree, selected, :fresh)
    profile = Yap.Calculations.Priorities.prepare(tree, input.gear, selected)
    assert Selection.spend(tree, selected, profile, route.tree["allocated"])["11312"] == "176"
    assert request == Selection.plan(tree, request, put_in(input.gear["patch"], "2.0.0"), :boss, entries)
  end

  test "level, critical restriction and granted-skill availability are hard constraints", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Shadow")
    d = target(scope, d, "skill:blades")

    assert %{choices: [early], issues: [%{reason: {:skill_level, "Eclipse", 52}}]} =
             generate(scope, %{d | level: 51})

    assert early.sequence.id == :ambush
    locked = generate(scope, %{d | pins: %{"44017" => true}})
    assert [_, fortune] = locked.choices
    assert fortune.goal.pins["63282"]
    assert fortune.sequence.cost.base == 0
    refute Enum.any?(fortune.plan["skills"], &(&1["id"] == "SkillGemGrimBargain"))
    required = generate(scope, %{d | pins: %{"44017" => true}, skills: ["SkillGemGrimBargain"]})
    assert Enum.any?(required.issues, &match?(%{reason: {:blocked, "Grim Bargain" <> _}}, &1))
    assert {:error, :grant} = Draft.change(scope, d, {:settings, %{"mechanic" => "grant:Duelist2:52006"}})
    assert {:error, :grant} = Draft.change(scope, d, {:skill, "grant:Shadow1:52006"})
    assert {:error, :skills} = Draft.change(scope, d, {:skill, "SkillGemAscendancySquireCompanion"})
    assert {:error, :choice} = Draft.change(scope, d, {:skill, "grant:Shadow1:11312"})
    assert {:ok, chosen} = Draft.change(scope, d, {:grant, "grant:Shadow1:11312", "176"})
    assert chosen.pins["11312"] == "176"
  end

  test "all direct grants resolve to their true provider across class and branch overrides", %{scope: scope} do
    for version <- versions() do
      {:ok, tree} = Trees.fetch(version.revision)

      grants =
        for class <- Map.keys(tree.classes),
            {:ok, d} = Draft.open(scope, class, version.revision),
            {:ok, ctx} = Draft.load(scope, d),
            grant <- Grants.options(ctx) do
          assert is_binary(grant.provider)
          refute Draft.skill?(ctx.gems, Path.basename(grant.id))
          grant
        end

      assert length(Enum.uniq_by(grants, & &1.id)) == 66
      refute Enum.any?(grants, &String.contains?(&1.name, "{"))
      assert Enum.any?(grants, &(&1.key == "45602" and &1.name == "Navira's Oasis"))
      assert Enum.any?(grants, &(&1.key == "14131" and &1.name == "Ruzhan's Fury"))
      assert Enum.any?(grants, &(&1.branch == "Witch3b" and &1.key == "2516"))
    end
  end

  test "Squire targets stay on the ally through verification and save", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Duelist", v.revision)
      d = target(scope, d, "grant:Duelist2:52006")
      assert d.ascendancy == "Duelist2"
      assert %{choices: [result], issues: []} = generate(scope, d)
      assert result.goal.pins == %{"52006" => true}
      assert result.budget.ascendancy == 8
      assert %{name: "Whirling Assault", weapon: "Quarterstaff", level: 89, minimum: 41} = result.squire
      assert Enum.map(result.plan["skills"], & &1["id"]) == ~w(SkillGemChargedSlash SkillGemWarBanner)
      assert result.equipment.ids["main1"] =~ "Sword"
      assert result.plan["allocated"]["39210"]
      assert result.plan["notes"] =~ "Whirling Assault"
      assert {:error, :stale} = CharacterPlan.save(scope, d, put_in(result.squire.level, 90), "Tampered")
      assert {:ok, id} = CharacterPlan.save(scope, d, result, "The Knight")
      assert Builds.load(scope, id)["notes"] == result.plan["notes"]
      {:ok, ws} = Explore.open(scope, id)
      assert {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
      assert "Metadata/Items/Gems/SkillGemAscendancySquireCompanion" in input.granted_skills
      assert Enum.map(input.skills, & &1.name) == ["Charged Slash", "War Banner"]
      assert ws.items == %{}
      assert ws.squire_skill == "SkillGemWhirlingAssault"
      assert {:ok, adjusted} = Explore.change(scope, ws, {:level, 91})
      assert adjusted.squire_skill == ws.squire_skill
      refute Map.has_key?(Builds.load(scope, id), "squire_skill")
    end
  end

  test "Squire attack choice uses companion level and handles duplicate companion permissions", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Duelist")
    d = target(scope, d, "grant:Duelist2:52006")
    assert %{choices: [low]} = generate(scope, %{d | level: 41})
    assert low.squire.name == "Ice Strike"

    assert %{choices: [], issues: [%{reason: {:squire_level, "Whirling Assault", 42}}]} =
             generate(scope, %{d | level: 41, squire_skill: "SkillGemWhirlingAssault"})

    assert {:error, :invalid} = Draft.change(scope, d, {:settings, %{"squire_skill" => "SkillGemLightningArrow"}})

    assert %{choices: [], issues: [%{reason: {:ascendancy_limit, _}}]} =
             generate(scope, %{d | ascendancy_points: 1})

    assert %{choices: [pair]} = generate(scope, %{d | skills: ["SkillGemWolfPack"]})
    assert pair.plan["allocated"]["41861"]
  end

  test "a Ritual unlock cannot be inferred from points, level or a forced pin", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Huntress")
    d = target(scope, d, "grant:Huntress3:38813")

    for draft <- [d, %{d | grant: nil, pins: %{"38813" => true}}] do
      assert %{choices: [], issues: [%{reason: :ritual}]} = generate(scope, draft)
    end

    ready = %{d | ritual_unlocked: true}
    assert %{choices: [result]} = generate(scope, ready)
    refute Map.has_key?(result.plan, "skills")
    assert result.plan["allocated"]["38813"]
    assert {:ok, _id} = CharacterPlan.save(scope, ready, result, "Swarm")
  end

  test "physical and poison alternatives survive either order and infer only accessible producers", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Shadow")
    both = ~w(SkillGemWhirlingBlades SkillGemViperStrike)

    for skills <- [both, Enum.reverse(both)] do
      result = generate(scope, %{d | ascendancy: "Shadow1", skills: skills, weights: %{poison: 10}})
      assert hd(result.choices).direction.mechanic in [:stack, :all_hits, :necrotic]
      assert Enum.any?(result.choices, &match?(%{id: :ambush}, &1.sequence))

      for choice <- result.choices do
        assert both -- Enum.map(choice.plan["skills"], & &1["id"]) == []
      end
    end

    skills = ~w(SkillGemWhirlingBlades SkillGemGrimBargain)
    assert %{choices: [early]} = generate(scope, %{d | skills: skills, level: 26})
    assert early.sequence.id == :ambush
    refute Enum.any?(early.plan["skills"], &(&1["id"] == "SkillGemEclipse"))
    assert %{choices: [late]} = generate(scope, %{d | skills: skills, level: 52})
    assert late.sequence.id == :eclipse

    for {class, main, helper} <- [
          {"Monk", "SkillGemIceStrike", "SkillGemChargedStaff"},
          {"Warrior", "SkillGemSunder", "SkillGemIntimidate"}
        ] do
      {:ok, start} = Draft.open(scope, class)

      for skills <- [[main, helper], [helper, main]] do
        assert %{choices: [choice]} = generate(scope, %{start | skills: skills})
        assert hd(choice.plan["skills"])["id"] == main
      end
    end

    {:ok, hunter} = Draft.open(scope, "Huntress")

    for {id, level} <- [{"SkillGemLightningSpear", 18}, {"SkillGemTameBeast", 22}] do
      assert %{choices: [choice]} = generate(scope, %{hunter | skills: [id], level: level})
      assert [%{"id" => ^id}] = choice.plan["skills"]
    end
  end

  test "confirmed restrictions override recommendations and block impossible grants", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Shadow")
    blades = target(scope, d, "skill:blades")
    assert %{choices: [ambush, fortune]} = generate(scope, %{blades | pins: %{"44017" => true}})

    for direction <- [ambush, fortune] do
      refute Map.has_key?(direction.goal.weights, :critical_damage)
      refute direction.direction.play =~ "critical damage"
    end

    assert {:ok, _} = CharacterPlan.save(scope, %{blades | pins: %{"44017" => true}}, fortune, "Dark Fortune")
    assert %{choices: [fire | _]} = generate(scope, %{blades | pins: %{"18684" => true}})
    assert fire.direction.play =~ "Avatar of Fire"
    assert {:ok, _} = CharacterPlan.save(scope, %{blades | pins: %{"18684" => true}}, fire, "Fire")

    for {class, grant} <- [{"Sorceress", "grant:Sorceress1:12882"}, {"Monk", "grant:Monk2:52448"}] do
      {:ok, d} = Draft.open(scope, class)
      d = target(scope, d, grant)

      assert %{choices: [], issues: [%{reason: {:blocked, "This skill requires a critical hit." <> _}}]} =
               generate(scope, %{d | pins: %{"44017" => true}})
    end

    {:ok, hunter} = Draft.open(scope, "Huntress")
    queen = target(scope, hunter, "grant:Huntress3:38813")
    {:ok, queen} = Draft.change(scope, queen, {:rule, {:require, "unique:336"}})

    assert %{choices: [], issues: [%{reason: {:blocked, reason}}]} =
             generate(scope, %{queen | ritual_unlocked: true, pins: %{"18684" => true}})

    assert reason =~ "prevent all"

    {:ok, knight} = Draft.open(scope, "Duelist")
    honour = target(scope, knight, "grant:Duelist2:39210")

    assert %{choices: [], issues: [%{reason: {:blocked, "Honourbound needs a strike" <> _}}]} =
             generate(scope, %{honour | skills: ["SkillGemNightmare"]})

    assert %{choices: [_]} = generate(scope, %{honour | skills: ["SkillGemIceStrike"]})
  end

  test "a player weapon does not constrain a Squire and granting it is an explicit choice", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Duelist")
    d = %{d | ascendancy: "Duelist2", squire_skill: "SkillGemIceStrike"}
    assert %{choices: [chosen]} = generate(scope, %{d | skills: ["SkillGemChargedSlash"]})
    assert chosen.squire.name == "Ice Strike"
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
    quiver = "base:Metadata/Items/Quivers/FourQuiver1"
    {:ok, d} = Draft.change(scope, d, {:rule, {:require, bow}})
    {:ok, d} = Draft.change(scope, d, {:rule, {:require, quiver}})
    assert %{choices: [_ | _] = choices} = generate(scope, d)

    for choice <- choices do
      assert choice.equipment.ids["main1"] == bow
      assert choice.squire.weapon == "Quarterstaff"
      assert choice.squire.name == "Ice Strike"
    end

    assert Enum.any?(choices, & &1.plan["skills"])
    assert archer = Enum.find(choices, &is_nil(&1.plan["skills"]))
    assert archer.equipment.ids["off1"] == quiver
    assert "PhysicalDamage" in archer.plan["gear"]["off1"]["stats"]
    refute archer.plan["notes"] =~ "War Banner"
    assert {:ok, _} = CharacterPlan.save(scope, d, archer, "Archer")
  end

  test "count required companion grants before adding gems and when discovering new skills", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Duelist")
    d = %{d | ascendancy: "Duelist2", pins: %{"52006" => true}}
    assert %{choices: [two]} = generate(scope, %{d | mechanic: :two})
    assert two.plan["allocated"]["41861"]
    refute "unique:443" in Map.values(two.equipment.ids)
    assert Enum.count(two.plan["skills"], &(&1["id"] in ~w(SkillGemWolfPack SkillGemTameBeast SkillGemRhoaMount))) == 1
    assert %{choices: [three]} = generate(scope, %{d | mechanic: :three})
    assert "unique:443" in Map.values(three.equipment.ids)

    assert Enum.count(three.plan["skills"], &(&1["id"] in ~w(SkillGemWolfPack SkillGemTameBeast SkillGemRhoaMount))) ==
             2

    assert %{choices: [_ | _] = choices} = generate(scope, d)
    assert Enum.all?(choices, & &1.plan["allocated"]["52006"])
    assert only = Enum.find(choices, &is_nil(&1.plan["allocated"]["41861"]))
    assert {:ok, id} = CharacterPlan.save(scope, d, only, "One")
    {:ok, ws} = Explore.open(scope, id)
    assert {:ok, choices} = Explore.synergies(scope, ws, :current, "1", :companions, :packs)
    assert %{status: :blocked, issues: issues} = Enum.find(choices, &(&1.id == :wolves))
    assert Enum.any?(issues, fn {_, reason} -> reason =~ "two different types" end)

    for {class, grant} <- [
          {"Warrior", "grant:Warrior3:47184"},
          {"Monk", "grant:Monk3:18826"},
          {"Witch", "grant:Witch1:13174"},
          {"Huntress", "grant:Huntress2:62743"}
        ] do
      {:ok, start} = Draft.open(scope, class)
      focused = target(scope, start, grant)
      assert %{choices: [result]} = generate(scope, %{focused | skills: ["SkillGemWolfPack"]})
      assert Map.has_key?(result.plan["allocated"], "41861") == (class != "Huntress")
    end
  end

  test "automatic benefits require a compatible weapon, relevant hit and usable defence", %{scope: scope} do
    for {class, branch, skill, pins, forbidden} <- [
          {"Warrior", "Warrior3", "SkillGemLunarAssault", %{}, ~w(60298)},
          {"Sorceress", "Sorceress1", "SkillGemEssenceDrain", %{}, ~w(12882)},
          {"Sorceress", "Sorceress3", "SkillGemArc", %{"57513" => true}, ~w(46091 56857)}
        ] do
      {:ok, d} = Draft.open(scope, class)
      assert %{choices: [choice | _]} = generate(scope, %{d | ascendancy: branch, skills: [skill], pins: pins})
      assert Map.take(choice.plan["allocated"], forbidden) == %{}
    end
  end

  test "an unreachable notable explains which manual decision opens it", %{scope: scope} do
    for {class, asc, key, decision} <- [
          {"Ranger", "Ranger1", "12033", "Projectile Proximity Specialisation"},
          {"Ranger", "Ranger3", "46454", "Path Seeker"},
          {"Duelist", "Duelist1", "34566", "Formative Years"},
          {"Duelist", "Duelist1", "57008", "Formative Years"}
        ] do
      {:ok, d} = Draft.open(scope, class)
      {:ok, tree} = Trees.fetch(d.revision)
      choice = get_in(tree.choices, ["options", key, Access.at(0), "key"]) || true
      result = generate(scope, %{d | ascendancy: asc, pins: %{key => choice}})
      assert result.choices == []
      assert Enum.any?(result.issues, &match?(%{reason: {:choice_before, ^decision, _}}, &1))
    end
  end

  test "an unresolved pinned path stops before catalogue trials and opens with the player's choice", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Ranger")
    d = %{d | ascendancy: "Ranger1", style: "ranged", weapon: "bow", pins: %{"12033" => true}}
    publish = fn progress, _ -> send(self(), {:checked, progress.candidates, progress.compared}) end

    assert {:ok, %{choices: [], issues: [%{reason: {:choice_before, "Projectile Proximity Specialisation", _}}]}} =
             CharacterPlan.search(scope, d, :latest, 0, publish)

    assert_received {:checked, 0, 0}
    fixed = %{d | pins: Map.put(d.pins, "42416", "59542"), skills: ["SkillGemIceShot"]}
    assert {:ok, %{choices: [_ | _] = choices}} = CharacterPlan.plan(scope, fixed)
    assert Enum.all?(choices, &(Map.take(&1.plan["allocated"], Map.keys(fixed.pins)) == fixed.pins))
  end

  test "a weapon swap cannot silently disable an allocated skill grant", %{scope: scope} do
    alias Yap.Calculations.{Mechanics.Sources, Safeguards}
    {:ok, d} = Draft.open(scope, "Warrior")
    temper = target(scope, d, "grant:Warrior3:60298")
    assert %{choices: [choice]} = generate(scope, temper)
    eq = fn main -> %{level: 100, items: %{"main1" => Yap.ExploreFixtures.item(main)}} end

    {:ok, input} =
      Calculations.prepare(choice.plan, d.gear_revision,
        equipment: eq.("base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1")
      )

    {:ok, tree} = Trees.fetch(d.revision)
    sources = Sources.load(tree, input)
    baseline = Safeguards.baseline(sources, input, Calculations.evaluate(input))
    assert {:grant, "TemperWeaponPlayer"} in baseline.weapons
    {:ok, changed} = Calculations.with_equipment(input, eq.("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"))
    assert Safeguards.check(baseline, sources, changed, Calculations.evaluate(changed), nil) == :weapon
  end

  test "a pinned Darkness source avoids extra sockets and retains an explicitly required buff", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Shadow")
    d = target(scope, d, "skill:blades")
    d = %{d | ascendancy: "Shadow1"}
    passive = generate(scope, %{d | pins: %{"63282" => true}})
    fortune = Enum.find(passive.choices, &(&1.sequence.id == :eclipse))
    assert fortune.sequence.cost.base == 0
    refute Enum.any?(fortune.plan["skills"], &(&1["id"] == "SkillGemGrimBargain"))

    both = %{
      d
      | pins: %{"63282" => true, "44017" => true},
        skills: ~w(SkillGemWhirlingBlades SkillGemEclipse SkillGemGrimBargain)
    }

    choice = Enum.find(generate(scope, both).choices, &(&1.sequence.id == :eclipse))
    assert choice.sequence.cost.base == 60
    assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemGrimBargain"))
    assert choice.direction.fortune
    assert {:ok, _} = CharacterPlan.save(scope, both, choice, "Dark Fortune and Grim Bargain")
  end

  test "a mandatory path can grant a companion without a separate pin", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Monk", v.revision)
      focused = target(scope, d, "grant:Monk3:41076")
      assert %{choices: [two]} = generate(scope, %{focused | skills: ["SkillGemWolfPack"]})
      assert two.plan["allocated"]["18826"]
      assert two.plan["allocated"]["41861"]
      refute "unique:443" in Map.values(two.equipment.ids)
      assert %{choices: [three]} = generate(scope, %{focused | skills: ~w(SkillGemWolfPack SkillGemTameBeast)})
      assert "unique:443" in Map.values(three.equipment.ids)

      pinned = %{d | ascendancy: "Monk3", pins: %{"41076" => true}, mechanic: :two}
      assert %{choices: [path]} = generate(scope, pinned)
      assert path.plan["allocated"]["41861"]

      assert Enum.count(path.plan["skills"], &(&1["id"] in ~w(SkillGemWolfPack SkillGemTameBeast SkillGemRhoaMount))) ==
               1
    end
  end

  test "only usable shields at the goal level justify Righteous Bastion", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Duelist", v.revision)
      {:ok, tree} = Trees.fetch(d.revision)
      plan = Map.put(Yap.Builds.Plan.new(tree, "Duelist", false), "ascendancy", "Duelist2")

      for {suffix, level, expected} <- [
            {"Str1", 20, true},
            {"StrInt1", 20, true},
            {"Dex1", 20, true},
            {"StrDex1", 20, true},
            {"Dex9Endgame", 20, false},
            {"Dex9Endgame", 90, true}
          ] do
        shield = Yap.ExploreFixtures.item("base:Metadata/Items/Armours/Shields/FourShield" <> suffix)

        ws = %Explore{
          plan: plan,
          owner: scope.user.id,
          revision: d.gear_revision,
          version: 1,
          items: %{"s" => shield},
          slots: %{"off1" => "s"},
          level: 90
        }

        goal = %Objective{
          ascendancy: "Duelist2",
          kind: :tree,
          level: level,
          campaign: 0,
          ascendancy_points: 2,
          weights: %{life_percent: 8}
        }

        assert {:ok, result} = Yap.Explore.Routing.run(ws, :current, goal)
        route = hd(result.routes)
        assert Map.has_key?(route.tree["allocated"], "60095") == expected, "shield #{suffix} at level #{level}"
      end
    end
  end

  test "an attack linked to Pure Brutality cannot justify a poison preference", %{scope: scope} do
    for v <- versions(), supports <- [[], ~w(SupportGemBrutalityThree)] do
      {:ok, d} = Draft.open(scope, "Shadow", v.revision)
      {:ok, tree} = Trees.fetch(d.revision)
      row = %{"id" => "SkillGemViperStrike", "set" => "1", "supports" => supports}

      plan =
        Map.merge(Yap.Builds.Plan.new(tree, "Shadow", false), %{
          "ascendancy" => "Shadow1",
          "gem_revision" => d.gem_revision,
          "skills" => [row]
        })

      dagger = Yap.ExploreFixtures.measured_dagger(physical: {80, 100})

      ws = %Explore{
        plan: plan,
        owner: scope.user.id,
        revision: d.gear_revision,
        version: 1,
        items: %{"d" => dagger},
        slots: %{"main1" => "d"},
        level: 90
      }

      goal = %Objective{
        ascendancy: "Shadow1",
        kind: :tree,
        level: 35,
        campaign: 0,
        ascendancy_points: 2,
        weights: %{life_percent: 8}
      }

      assert {:ok, result} = Yap.Explore.Routing.run(ws, :current, goal)
      assert Map.has_key?(hd(result.routes).tree["allocated"], "42596") == (supports == [])
    end
  end

  test "persistent minions and converted evasion do not justify unrelated notables", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Mercenary", v.revision)

      for skill <- ~w(SkillGemSkeletalSniper SkillGemWolfPack SkillGemWarBanner) do
        assert %{choices: [result | _]} = generate(scope, %{d | ascendancy: "Mercenary1", skills: [skill], level: 55})
        # A spare point can unlock the buff branch without activating
        # the discount. A permanent minion alone is not a permanent buff.
        assert result.budget.ascendancy == 8
        assert Enum.any?(result.branches, &(&1.key == "15044" and &1.verified)) == (skill == "SkillGemWarBanner")
      end

      {:ok, ranger} = Draft.open(scope, "Ranger", v.revision)
      d = %{ranger | ascendancy: "Ranger3", skills: ["SkillGemArc"]}
      assert %{choices: [normal | _]} = generate(scope, d)
      assert normal.plan["allocated"]["40"]
      assert %{choices: [converted | _]} = generate(scope, %{d | pins: %{"28492" => true}})
      refute converted.plan["allocated"]["40"]
    end
  end

  test "Knight strikes include travelling strikes and exclude passive triggers", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Duelist", v.revision)
      focused = target(scope, d, "grant:Duelist2:39210")

      for skill <- ~w(SkillGemDisengage SkillGemSkewer) do
        assert %{choices: [choice | _]} = generate(scope, %{focused | skills: [skill], level: 55})
        assert choice.plan["allocated"]["39210"]
      end

      assert %{choices: [herald | _]} =
               generate(scope, %{d | ascendancy: "Duelist2", skills: ["SkillGemHeraldOfThunder"], level: 55})

      assert herald.budget.ascendancy == 8
      refute Enum.any?(herald.branches, &(&1.key == "7040" and &1.verified))
    end
  end

  test "an Offering supports the selected minion instead of becoming the main summon", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Witch")
    d = %{d | ascendancy: "Witch1", level: 55}

    for skills <- [~w(SkillGemBoneOffering SkillGemSkeletalSniper), ~w(SkillGemSkeletalSniper SkillGemBoneOffering)] do
      assert %{choices: [choice | _]} = generate(scope, %{d | skills: skills})
      assert hd(choice.plan["skills"])["id"] == "SkillGemSkeletalSniper"
      assert choice.goal.weights.minion_damage > 0
    end

    assert %{choices: [offering | _]} = generate(scope, %{d | skills: ~w(SkillGemSoulOffering)})
    refute Map.has_key?(offering.goal.weights, :minion_damage)
  end

  test "Knight plans require an independently usable strike for automatic Honourbound", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Duelist", v.revision)
      {:ok, tree} = Trees.fetch(d.revision)
      template = Map.put(Yap.Builds.Plan.new(tree, "Duelist", false), "ascendancy", "Duelist2")
      dagger = Yap.ExploreFixtures.item(Yap.ExploreFixtures.dagger())
      spear = Yap.ExploreFixtures.item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")

      for {skill, links, item, level, expected} <- [
            {"ViperStrike", [], dagger, 20, true},
            {"ViperStrike", ["SupportGemDarkTorture"], dagger, 20, false},
            {"ViperStrike", ["SupportGemOlrothsHubris"], dagger, 20, false},
            {"ViperStrike", [], spear, 20, false},
            {"VipersBite", [], dagger, 20, false},
            {"VipersBite", [], dagger, 40, true}
          ] do
        skills = [%{"id" => "SkillGem" <> skill, "set" => "1", "supports" => links}]
        plan = Map.merge(template, %{"skills" => skills, "gem_revision" => d.gem_revision})

        ws = %Explore{
          plan: plan,
          owner: scope.user.id,
          revision: d.gear_revision,
          version: 1,
          items: %{"d" => item},
          slots: %{"main1" => "d"},
          level: 90
        }

        goal = %Objective{
          ascendancy: "Duelist2",
          kind: :tree,
          level: level,
          campaign: 0,
          ascendancy_points: 2,
          weights: %{life_percent: 8}
        }

        assert {:ok, result} = Yap.Explore.Routing.run(ws, :current, goal)

        assert Map.has_key?(hd(result.routes).tree["allocated"], "39210") == expected,
               "#{skill} with #{inspect(links)} at level #{level} on #{item["item"]}"
      end

      # A chosen strike can require a setup. It must not be used as an
      # unlimited source in the combat simulation.
      honour = target(scope, d, "grant:Duelist2:39210")

      assert %{choices: [choice | _]} =
               generate(scope, %{honour | skills: ~w(SkillGemRendingDash SkillGemEviscerate), level: 55})

      assert choice.plan["allocated"]["39210"]
      refute Enum.any?(choice.encounter.fields, &(&1.key == :strikes))
    end
  end

  test "a cooldown added by a support can justify a cooldown branch", %{scope: scope} do
    for v <- versions(),
        {class, asc, key} <- [{"Shadow", "Shadow2", "58418"}, {"Sorceress", "Sorceress2", "3605"}] do
      {:ok, d} = Draft.open(scope, class, v.revision)
      {:ok, tree} = Trees.fetch(d.revision)
      template = Map.put(Builds.Plan.new(tree, class, false), "ascendancy", asc)

      for links <- [[], ~w(SupportGemHourglass)] do
        skills = [%{"id" => "SkillGemArc", "set" => "1", "supports" => links}]
        plan = Map.merge(template, %{"skills" => skills, "gem_revision" => d.gem_revision})

        ws = %Explore{
          plan: plan,
          owner: scope.user.id,
          revision: d.gear_revision,
          version: 1,
          items: %{},
          slots: %{},
          level: 90
        }

        goal = %Objective{
          ascendancy: asc,
          kind: :tree,
          level: 50,
          campaign: 0,
          ascendancy_points: 8,
          weights: %{life_percent: 8}
        }

        assert {:ok, result} = Yap.Explore.Routing.run(ws, :current, goal)
        assert Map.has_key?(hd(result.routes).tree["allocated"], key) == (links != [])
      end
    end
  end

  test "stacked prohibitions still apply when finding a spell to trigger Align Fate", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Druid", v.revision)
      {:ok, ctx} = Draft.load(scope, d)
      tree = ctx.tree
      goal = %Objective{ascendancy: "Druid1", kind: :tree, weights: %{spell_damage: 8}, pins: %{"18684" => true}}

      for gear <- [%{}, %{"amulet" => %{"item" => "unique:255", "rolls" => %{}}}] do
        skills = [%{"id" => "SkillGemContagion", "supports" => [], "set" => "all"}]

        plan =
          Builds.Plan.new(tree, "Druid", false)
          |> Map.merge(%{"ascendancy" => "Druid1", "gem_revision" => d.gem_revision, "skills" => skills})

        {:ok, input} = Calculations.prepare(plan, d.gear_revision, equipment: %{level: 90, items: gear})
        {:ok, request} = Routes.prepare(tree, "Druid", plan, goal)
        request = Selection.plan(tree, request, input, :boss, Selection.entries(tree, request, input.gear))
        refute request.selection.fresh["37782"]
      end
    end
  end

  test "Elemental Storm needs a single spell hit that is elemental and can crit", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Sorceress")
    {:ok, ctx} = Draft.load(scope, d)
    tree = ctx.tree
    fire = %{"id" => "SkillGemFireball", "supports" => ["SupportGemControlledDestruction"], "set" => "all"}
    physical = %{"id" => "SkillGemBonestorm", "supports" => [], "set" => "all"}
    arc = %{"id" => "SkillGemArc", "supports" => [], "set" => "all"}

    for {skills, expected} <- [{[fire], false}, {[fire, physical], false}, {[fire, arc], true}] do
      plan =
        Builds.Plan.new(tree, "Sorceress", false)
        |> Map.merge(%{"ascendancy" => "Sorceress1", "gem_revision" => d.gem_revision, "skills" => skills})

      {:ok, input} = Calculations.prepare(plan, d.gear_revision, equipment: %{level: 90, items: %{}})
      goal = %Objective{ascendancy: "Sorceress1", kind: :tree, weights: %{spell_damage: 8}}
      {:ok, request} = Routes.prepare(tree, "Sorceress", plan, goal)
      request = Selection.plan(tree, request, input, :boss, Selection.entries(tree, request, input.gear))
      assert Map.has_key?(request.selection.fresh, "12882") == expected
    end
  end
end
