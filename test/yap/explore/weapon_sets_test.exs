defmodule Yap.Explore.WeaponSetsTest do
  use Yap.DataCase, async: false

  alias Yap.{Builds, Explore, Trees}
  alias Yap.Builds.Plan
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  @dagger "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger4"
  @daggers {:chain, :decay, "SkillGemWhirlingBlades", "1", "1"}
  @bow "unique:470"
  @ice {:chain, :vortex, "SkillGemIceShot", "1", "1"}

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    %{scope: user_scope_fixture(), tree: tree}
  end

  defp monk(tree) do
    Plan.new(tree, "Monk", false)
    |> Map.merge(%{
      "ascendancy" => "Monk3",
      "notes" => "Keep my guide",
      "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true})
    })
  end

  defp preview(scope, ws, action, settings \\ %{}, at \\ :current) do
    assert {:ok, proposal} = Explore.preview_sets(scope, ws, at, settings, action)
    proposal
  end

  defp saved(scope, ws, proposal) do
    assert proposal.copy?, inspect(proposal.issues)
    assert {:ok, id} = Explore.copy_sets(scope, ws, proposal, "My alternative")
    assert {:ok, copy} = Explore.open(scope, id)
    copy
  end

  test "a passive-only Monk gets a playable sequence, without inventing inventory", %{scope: scope, tree: tree} do
    ws = workspace(scope, monk(tree))
    assert {:ok, report} = Explore.weapon_sets(scope, ws, :current, %{})
    assert Enum.any?(report.options, &(&1.action == @daggers))
    result = preview(scope, ws, @daggers)
    assert result.target.name == "Glass Shank"
    assert Enum.map(result.steps, & &1.skill) == ["Herald of Chayula", "Whirling Blades", "Dreamer's Wrath"]
    assert Enum.map(result.sets, &length(&1.chains)) == [1, 0]
    copy = saved(scope, ws, result)
    assert copy.plan["gear"]["main1"]["item"] == dagger()
    assert [%{"id" => "SkillGemWhirlingBlades", "set" => "1"}] = copy.plan["skills"]
    assert copy.slots == %{}
    assert copy.items == %{}
    assert Builds.load(scope, copy.plan["id"])["notes"] == "Keep my guide"
    refute Builds.load(scope, ws.plan["id"])["skills"]
  end

  test "fit a real knife, check both sets and reject stale or tampered copies", %{scope: scope, tree: tree} do
    ws = workspace(scope, monk(tree))
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@dagger), "main1", :current, "1"})
    proposal = preview(scope, ws, @daggers)
    assert proposal.target == nil
    assert [%{id: @dagger}] = proposal.swaps
    assert proposal.budget.passive > 0
    assert {:error, :stale} = Explore.copy_sets(scope, ws, %{proposal | swaps: []}, "Tampered")
    assert {:error, :unavailable} = Explore.copy_sets(user_scope_fixture(), ws, proposal, "Not mine")
    copy = saved(scope, ws, proposal)
    assert copy.slots == %{"main1" => hd(proposal.swaps).instance}
    assert map_size(copy.items) == 1
    assert {:error, :stale} = Explore.copy_sets(scope, ws, proposal, "Again")
    assert {:ok, %{sets: [a, b], transitions: [out, back]}} = Explore.weapon_sets(scope, copy, :current, %{})
    assert a.capabilities["decay"]
    refute b.capabilities["decay"]
    assert "Build and consume Decay" in out.lost
    assert out.lost == back.gained
    assert {:error, :invalid} = Explore.preview_sets(scope, copy, :current, %{}, {:equip, "1", "body", "other"})
    assert {:error, :invalid} = Explore.weapon_sets(scope, copy, :current, %{"2" => "unknown"})
    assert {:error, :unavailable} = Explore.weapon_sets(nil, copy, :current, %{})
  end

  test "Flame of Hope fits the player, with a separate unverified cross-set test", %{scope: scope, tree: tree} do
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
    plan = Map.merge(Plan.new(tree, "Ranger", false), %{"ascendancy" => "Ranger1"})
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@bow), "main1", :current, "1"})
    m = preview(scope, ws, {:mirage, "SkillGemIceShot", "1"})
    assert Enum.any?(m.conditions, &(&1 =~ "Socket Lightning Arrow separately"))
    y = preview(scope, ws, @ice)
    assert [%{id: @bow}] = y.swaps
    assert Enum.map(y.steps, & &1.skill) == ["Blazing Vortex", "Ice Shot"]
    copy = saved(scope, ws, y)
    {:ok, copy} = Explore.change(scope, copy, {:save, nil, item(bow), "main2", :current, "2"})
    both = saved(scope, copy, preview(scope, copy, {:enable, "2", "SkillGemIceShot"}))
    cross = preview(scope, both, {:chain, :vortex, "SkillGemIceShot", "1", "2"})
    refute cross.copy?
    assert {:error, :cross_set} = Explore.combat(scope, both, :current, "2", cross, %{})
    assert Enum.any?(cross.conditions, &(&1 =~ "unverified"))
    assert {:error, :stale} = Explore.copy_sets(scope, both, cross, "Swap")
  end

  test "excluded and drop-only uniques cannot be used to create a character", %{scope: scope, tree: tree} do
    ws = workspace(scope, Map.merge(Plan.new(tree, "Ranger", false), %{"ascendancy" => "Ranger1"}))
    {:ok, ws} = Explore.availability(scope, ws, {:mode, :ssf})
    drop = preview(scope, ws, @ice)
    assert drop.target.id == @bow
    refute drop.copy?
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @bow})
    assert {:error, :invalid} = Explore.preview_sets(scope, ws, :current, %{}, @ice)
  end

  test "a shared poison restriction survives swaps while the Herald can stay on packs", %{scope: scope} do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:equip, ws.slots["main1"], "main2", :current, "2"})
    spread = preview(scope, ws, {:spread, "1"})
    [packs, boss] = spread.sets
    assert packs.cost.base == 30
    assert boss.cost.base == 0
    assert Enum.all?(spread.sets, &Enum.any?(&1.notes, fn n -> n =~ "Lethal Venom" end))
    assert Enum.any?(packs.notes, &(&1 =~ "poisoned kill"))
    copy = saved(scope, ws, spread)
    assert [%{"supports" => ["SupportGemDeadlyPoisonTwo"]}, %{"set" => "1"}] = copy.plan["skills"]
    enabled = preview(scope, copy, {:enable, "2", "SkillGemHeraldOfPlague"})
    assert Enum.any?(List.last(enabled.sets).notes, &(&1 =~ "without adds"))
    assert {:ok, data} = Explore.weapon_sets(scope, copy, :current, %{})
    assert "Herald of Plague" in hd(data.transitions).lost
    assert hd(data.transitions).reservation == -30
  end

  test "preserve companion permission on each set without inferring the price of a beast", %{scope: scope} do
    plan = update_in(spirit_walker(), ["allocated"], &Map.delete(&1, "41861")) |> put_in(["allocated", "1140"], "int")
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:283"), "body", :current, "1"})
    keep = %{"keep" => "two"}

    assert {:ok, %{sets: [a, b], unmet: ["2"], transitions: [out, _], options: options}} =
             Explore.weapon_sets(scope, ws, :current, keep)

    assert a.limits == :distinct
    assert b.limits == nil
    assert a.cost.unknown == ["Tame Beast"]
    assert Enum.any?(out.lost, &(&1 =~ "Discipline"))
    blocked = preview(scope, ws, {:enable, "2", "SkillGemTameBeast"}, keep)
    refute blocked.copy?
    assert Enum.any?(blocked.issues, &(&1 =~ "protected"))
    tree = preview(scope, ws, :kinship, keep)
    assert tree.copy?
    assert Enum.map(tree.sets, & &1.limits) == [:distinct, :two]
    coat = Enum.find(options, &(&1.title =~ "Yriel"))
    spare = preview(scope, ws, coat.action, keep)
    assert Enum.map(spare.sets, & &1.limits) == [:distinct, :two]
    assert saved(scope, ws, spare).slots["body"]
  end

  test "set III membership, support costs and global reservations survive milestone promotion", %{scope: scope} do
    base = %{shadow([]) | "class" => "Duelist", "ascendancy" => nil}
    step = Map.put(duelist_milestone(), "notes", "Keep this too")
    ws = workspace(scope, Map.put(base, "milestones", [step]))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main3", 0, "3"})
    assert {:ok, report} = Explore.weapon_sets(scope, ws, 0, %{})
    assert length(report.transitions) == 6
    assert Enum.map(report.sets, & &1.cost.base) == [110, 60, 110]
    assert Enum.all?(report.sets, &Enum.any?(&1.skills, fn s -> s.name == "Blink" and s.reserve_all end))
    assert {:error, :invalid} = Explore.preview_sets(scope, ws, 0, %{}, {:enable, "2", "SkillGemBlink"})
    copy = saved(scope, ws, preview(scope, ws, {:spread, "1"}, %{}, 0))
    assert copy.plan["sets"] == step["sets"]
    assert hd(copy.plan["skills"])["supports"] == ["SupportGemDeadlyHeralds"]
    assert hd(Builds.load(scope, copy.plan["id"])["milestones"]) == step
    assert copy.slots == ws.slots
  end

  test "joint planning charges the largest branch and keeps pinned nodes on a full tree", %{scope: scope, tree: tree} do
    ws = workspace(scope, monk(tree))
    proposal = preview(scope, ws, :branches)
    assert proposal.passives != []
    assert proposal.budget.spent == proposal.budget.passive + Enum.max(Enum.map(proposal.sets, & &1.points))
    assert proposal.copy?
    assert saved(scope, ws, proposal).plan["sets"]

    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    goal = %Yap.Calculations.Objective{level: 90, ascendancy: "Shadow1", pins: %{"42596" => true}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    refit = preview(scope, ws, :branches, %{"2" => "defence"})
    assert refit.budget.spent <= 113
    assert Enum.any?(refit.passives, &(&1.before && !&1.after))
    assert saved(scope, ws, refit).plan["allocated"]["42596"]
  end

  test "a guide target cannot stand in for a required weapon or hide an excluded one", %{scope: scope, tree: tree} do
    ws = workspace(scope, monk(tree))
    {:ok, required} = Explore.availability(scope, ws, {:require, dagger()})
    trial = preview(scope, required, @daggers)
    assert trial.target.id == dagger()
    refute trial.copy?
    assert Enum.any?(trial.issues, &(&1 =~ "required item"))
    assert {:error, :stale} = Explore.copy_sets(scope, required, trial, "Missing dagger")

    deadeye = workspace(scope, Map.put(Plan.new(tree, "Ranger", false), "ascendancy", "Ranger1"))
    {:ok, deadeye} = Explore.change(scope, deadeye, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, deadeye} = Explore.availability(scope, deadeye, {:exclude, dagger()})
    hidden = preview(scope, deadeye, @ice)
    refute hidden.copy?
    assert Enum.any?(hidden.issues, &(&1 =~ "excluded item"))
  end

  test "ordinary spending remains available with zero weapon-set points", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    goal = %Yap.Calculations.Objective{ascendancy: "Huntress2", level: 62, campaign: 0}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    result = preview(scope, ws, :branches)
    assert result.copy?
    assert result.budget.spent in 25..30
    assert result.budget.largest == 0
    assert Enum.all?(result.passives, &(&1.group == "shared" and &1.after != nil))
  end

  test "an already equipped knife gets the attribute fit before any guide target", %{scope: scope, tree: tree} do
    ws = workspace(scope, monk(tree))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@dagger), "main1", :current, "1"})
    plan = preview(scope, ws, @daggers)
    assert plan.swaps == []
    refute plan.target
    assert plan.budget.passive > 0
    copy = saved(scope, ws, plan)
    assert copy.slots == ws.slots
    same = preview(scope, copy, @daggers)
    refute same.copy?
    assert Enum.any?(same.conditions, &(&1 =~ "already in your build"))
  end

  test "connecting Mirage preserves unrelated rows and supports a separate crossbow experiment", %{
    scope: scope,
    tree: tree
  } do
    ammo = %{"id" => "SkillGemPermafrostBolts", "set" => "2", "supports" => []}

    plan =
      Plan.new(tree, "Ranger", false)
      |> Map.merge(%{
        "ascendancy" => "Ranger1",
        "skills" => [ammo],
        "gem_revision" => shadow()["gem_revision"]
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@bow), "main1", :current, "1"})
    result = preview(scope, ws, {:mirage, "SkillGemIceShot", "1"})
    assert Enum.count(hd(result.sets).grants, &(&1.name == "Mirage Deadeye")) == 1
    copy = saved(scope, ws, result)
    assert ammo in copy.plan["skills"]
    crossbow = "base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1"
    {:ok, ws} = Explore.change(scope, copy, {:save, nil, item(crossbow), "main2", :current, "2"})
    cross = preview(scope, ws, {:chain, :vortex, ammo["id"], "1", "2"})
    assert Enum.any?(cross.conditions, &(&1 =~ "carry" or &1 =~ "unverified"))
    refute cross.copy?
  end

  test "Ice Shot reveals the bow option on an unascended Ranger and identifies the required level", %{
    scope: scope,
    tree: tree
  } do
    plan =
      Plan.new(tree, "Ranger", false)
      |> Map.merge(%{
        "skills" => [%{"id" => "SkillGemIceShot", "set" => "2", "supports" => []}],
        "gem_revision" => shadow()["gem_revision"]
      })

    ws = workspace(scope, plan)
    assert {:ok, data} = Explore.weapon_sets(scope, ws, :current, %{})
    assert Enum.any?(data.options, &(&1.action == @ice))
    {:ok, ws} = Explore.change(scope, ws, {:level, 14})
    assert {:error, reason} = Explore.preview_sets(scope, ws, :current, %{}, @ice)
    assert reason =~ "level 50"
  end

  test "a second impossible reservation still blocks saving and protecting the skill", %{scope: scope} do
    plan = shadow(~w(11604 13411 14793 16387 17088 24647 31765 44343 51741 52980 55276 56045 5702 57821))
    blink = %{"id" => "SkillGemBlink", "set" => "all", "supports" => []}
    ws = workspace(scope, Map.update!(plan, "skills", &(&1 ++ [blink])))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    assert {:ok, %{unmet: ["1", "2"]}} = Explore.weapon_sets(scope, ws, :current, %{"keep" => "skill:SkillGemBlink"})
    impossible = preview(scope, ws, {:spread, "1"})
    refute impossible.copy?
    assert Enum.any?(impossible.issues, &(&1 =~ "Herald of Plague" and &1 =~ "Spirit"))
    refute hd(impossible.sets).capabilities["skill:SkillGemHeraldOfPlague"]

    ws = workspace(scope, spirit_walker())
    boots = "base:Metadata/Items/Armours/Boots/FourBootsInt1"

    {:ok, ws} =
      Explore.change(scope, ws, {:save, nil, item(boots, %{"str" => 116, "int" => 5}), "boots", :current, "1"})

    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:9", %{"int" => 5}), "body", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443", %{"spirit" => 145}), "main1", :current, "1"})

    assert {:ok, %{unmet: ["1", "2"], transitions: [out | _]}} =
             Explore.weapon_sets(scope, ws, :current, %{"keep" => "skill:SkillGemTameBeast"})

    assert out.spirit == 0
    refute preview(scope, ws, {:enable, "2", "SkillGemTameBeast"}).copy?
  end

  test "dual dagger permission is local and a spear can be paired with a smaller socket scope", %{scope: scope} do
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "off1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:equip, ws.slots["main1"], "main2", :current, "2"})

    assert {:ok, %{unmet: ["2"], transitions: [out | _]}} =
             Explore.weapon_sets(scope, ws, :current, %{"keep" => "stack"})

    assert Enum.any?(out.lost, &(&1 =~ "Viper Strike"))
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:336"), "main2", :current, "2"})
    assert {:ok, %{options: options}} = Explore.weapon_sets(scope, ws, :current, %{})
    choice = Enum.find(options, &match?({:restrict, "2", "main2", _}, &1.action))
    proposal = preview(scope, ws, choice.action)
    assert Enum.at(proposal.sets, 1).permissions["necrotic"]
    assert Enum.at(proposal.sets, 1).skills == []
    assert hd(saved(scope, ws, proposal).plan["skills"])["set"] == "1"
  end

  test "shared equipment fits all sets, respects selected requirements and overlapping permissions", %{scope: scope} do
    plan = spirit_walker() |> update_in(["allocated"], &Map.delete(&1, "41861")) |> put_in(["allocated", "1140"], "int")
    ws = workspace(scope, Map.put(plan, "sets", %{"1" => %{"30047" => "dex"}}))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:283"), "body", :current, "1"})
    {:ok, ws} = Explore.availability(scope, ws, {:require, "unique:443"})
    assert preview(scope, ws, :kinship).copy?
    refute preview(scope, ws, :kinship, %{"focus" => "2"}).copy?
    assert {:ok, %{options: options}} = Explore.weapon_sets(scope, ws, :current, %{})
    choice = Enum.find(options, &match?({:equip, "1", "body", _}, &1.action))
    coat = preview(scope, ws, choice.action, %{"keep" => "two"})
    assert Enum.map(coat.sets, & &1.limits) == [:distinct, :two]
    assert coat.passives != []
    copy = saved(scope, ws, coat)
    assert preview(scope, copy, :kinship).copy?
  end

  test "connecting pins consumes the requested count and rechecks changed mechanics", %{scope: scope} do
    ws = workspace(scope, shadow([]))
    goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", pins: %{"41861" => true}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {:error, reason} = Explore.preview_sets(scope, ws, :current, %{"points" => "2"}, :branches)
    assert reason =~ "Connecting your pins"
    {:ok, ws} = Explore.save_goal(scope, ws, :current, %{goal | pins: %{"14793" => true}, weights: %{reservation: 10}})
    result = preview(scope, ws, :branches, %{"1" => "goals", "2" => "goals", "points" => "24"})
    assert Enum.any?(result.passives, &(&1.key == "14793"))
    refute Enum.any?(result.passives, &(&1.name =~ "Reservation"))

    ws = workspace(scope, %{shadow([]) | "class" => "Duelist", "ascendancy" => "Duelist1"})
    {:ok, ws} = Explore.save_goal(scope, ws, :current, %{goal | ascendancy: "Duelist1", pins: %{"50042" => true}})
    assert {:error, reason} = Explore.preview_sets(scope, ws, :current, %{"points" => "24"}, :branches)
    assert reason =~ "Manifold"
  end

  test "a skill that requires a higher level cannot supply a protected mechanic", %{scope: scope} do
    for key <- ~w(SkillGemVipersBite SkillGemPestilentVolley) do
      ws = workspace(scope, Map.put(shadow([]), "skills", [%{"id" => key, "set" => "all", "supports" => []}]))
      {:ok, ws} = Explore.change(scope, ws, {:level, 5})
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
      assert {:ok, %{sets: [set | _]}} = Explore.weapon_sets(scope, ws, :current, %{})
      assert hd(set.skills).reason =~ "level"
      refute set.permissions["necrotic"]
    end
  end

  test "a bow grant cannot make an attack that deals no damage a viable Vortex chain", %{scope: scope, tree: tree} do
    for skill <- ~w(SkillGemIceShot SkillGemLightningArrow) do
      plan =
        Map.merge(Plan.new(tree, "Ranger", false), %{
          "ascendancy" => "Ranger1",
          "gem_revision" => shadow()["gem_revision"],
          "skills" => [%{"id" => skill, "set" => "1", "supports" => ["SupportGemBrutalityThree"]}]
        })

      ws = workspace(scope, plan)
      {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@bow), "main1", :current, "1"})
      assert {:error, problem} = Explore.preview_sets(scope, ws, :current, %{}, {:chain, :vortex, skill, "1", "1"})
      assert problem =~ "Avatar of Fire"
      boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@bow), "main1", :current, "1"})
      assert {:ok, %{sets: [set | _]}} = Explore.weapon_sets(scope, ws, :current, %{})
      assert set.capabilities["grant:BlazingVortexPlayer"]
      refute set.capabilities["vortex"]
    end
  end

  test "a hypothetical bow keeps the interim target and warns about conflicting planned equipment", %{
    scope: scope,
    tree: tree
  } do
    interim = %{"item" => "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1", "stats" => []}
    shield = %{"item" => "base:Metadata/Items/Armours/Shields/FourShieldStr1", "stats" => []}
    gear = %{"main1" => %{"item" => dagger(), "stats" => [], "interim" => interim}, "off1" => shield}

    plan =
      Map.merge(Plan.new(tree, "Ranger", false), %{
        "ascendancy" => "Ranger1",
        "gear_revision" => Yap.Gear.latest()["1.0.1"],
        "gear" => gear
      })

    ws = workspace(scope, plan)
    proposal = preview(scope, ws, @ice)
    copy = saved(scope, ws, proposal)
    assert copy.plan["gear"]["main1"] == %{"item" => @bow, "importance" => "essential", "interim" => interim}
    assert copy.plan["gear"]["off1"] == shield
    assert proposal.guide_warning =~ "both hands"
    assert Enum.any?(proposal.conditions, &(&1 =~ "replaces" and &1 =~ "Glass Shank"))
    assert Builds.load(scope, ws.plan["id"])["gear"] == gear
  end

  test "the shortlist leaves room for local bow combinations alongside equipped ammunition", %{scope: scope, tree: tree} do
    ammunition =
      ~w(SkillGemArmourPiercingRounds SkillGemExplosiveShot SkillGemFragmentationRounds SkillGemGalvanicShards SkillGemGlacialBolt)

    rows = for key <- ammunition, do: %{"id" => key, "supports" => [], "set" => "2"}

    plan =
      Map.merge(Plan.new(tree, "Ranger", false), %{
        "ascendancy" => "Ranger1",
        "gem_revision" => shadow()["gem_revision"],
        "skills" => rows
      })

    ws = workspace(scope, plan)
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 200, "str" => 200, "int" => 200})
    bolt = item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@bow), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, bolt, "main2", :current, "2"})
    assert {:ok, data} = Explore.weapon_sets(scope, ws, :current, %{})
    actions = Enum.map(data.options, & &1.action)
    assert @ice in actions
    assert {:mirage, "SkillGemIceShot", "1"} in actions
    assert {:mirage, "SkillGemIceShot", "2"} in actions
    assert {:chain, :vortex, hd(ammunition), "1", "2"} in actions
  end

  test "an active dodge replacement makes Void Illusion unavailable for protection", %{scope: scope, tree: tree} do
    plan =
      Map.merge(monk(tree), %{
        "allocated" => %{"25885" => true, "31116" => true},
        "gem_revision" => shadow()["gem_revision"],
        "skills" => [%{"id" => "SkillGemBlink", "set" => "all", "supports" => []}]
      })

    ws = workspace(scope, plan)
    keep = %{"keep" => "grant:VoidIllusionPlayer"}
    assert {:ok, sets} = Explore.weapon_sets(scope, ws, :current, keep)
    assert sets.unmet == ["1", "2"]
    refute preview(scope, ws, :branches, keep).copy?
    {:ok, ws} = Explore.change(scope, ws, {:level, 1})
    assert {:ok, low} = Explore.weapon_sets(scope, ws, :current, keep)
    assert low.unmet == []
    refute Enum.any?(hd(low.sets).notes, &(&1 =~ "needs a dodge roll"))
  end

  test "a bow without a player projectile cannot protect Mirage Deadeye", %{scope: scope, tree: tree} do
    ws = workspace(scope, Map.put(Plan.new(tree, "Ranger", false), "ascendancy", "Ranger1"))
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@bow), "main1", :current, "1"})
    copy = saved(scope, ws, preview(scope, ws, {:mirage, "SkillGemIceShot", "1"}))
    {:ok, both} = Explore.change(scope, copy, {:equip, copy.slots["main1"], "main2", :current, "2"})

    settings = %{"keep" => "grant:MetaMirageDeadeyePlayer"}
    assert {:ok, %{unmet: ["2"]}} = Explore.weapon_sets(scope, both, :current, settings)
    refute preview(scope, both, :branches, settings).copy?
    fixed = preview(scope, both, {:enable, "2", "SkillGemIceShot"}, settings)
    assert fixed.copy?
  end

  test "a shared Ascendancy path names the active overrides", %{scope: scope} do
    for v <- Yap.MechanicsFixtures.versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      ws = workspace(scope, Map.put(Plan.new(tree, "Witch", false), "ascendancy", "Witch3b"))
      target = %Yap.Calculations.Objective{level: 100, ascendancy: "Witch3b", pins: %{"2877" => true}}
      {:ok, ws} = Explore.save_goal(scope, ws, :current, target)
      changes = preview(scope, ws, :branches).passives

      assert Enum.sort(Enum.map(changes, & &1.name)) ==
               ["Minion Duration", "Minion Reservation Efficiency", "Umbral Well", "Unwilling Offering"]
    end
  end

  test "a blocked first bow attack does not hide a second Mirage trigger", %{scope: scope, tree: tree} do
    rows = [
      %{"id" => "SkillGemIceShot", "set" => "1", "supports" => ["SupportGemBrutalityThree"]},
      %{"id" => "SkillGemLightningArrow", "set" => "1", "supports" => []}
    ]

    state =
      Map.merge(Plan.new(tree, "Ranger", false), %{
        "ascendancy" => "Ranger1",
        "gem_revision" => shadow()["gem_revision"],
        "skills" => rows
      })

    ws = workspace(scope, state)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@bow), "main1", :current, "1"})
    assert {:error, _} = Explore.preview_sets(scope, ws, :current, %{}, {:mirage, "SkillGemIceShot", "1"})
    other = preview(scope, ws, {:mirage, "SkillGemLightningArrow", "1"})
    assert other.copy?
    assert Enum.any?(other.conditions, &(&1 =~ "Firing Lightning Arrow"))
  end

  test "a required equipped bow never leaves a Monk with only incompatible Decay suggestions", %{
    scope: scope,
    tree: tree
  } do
    ws = workspace(scope, monk(tree))
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(bow), "main1", :current, "1"})
    {:ok, ws} = Explore.availability(scope, ws, {:require, bow})
    {:ok, report} = Explore.weapon_sets(scope, ws, :current, %{})
    action = {:chain, :decay, "SkillGemIceShot", "1", "1"}
    assert Enum.any?(report.options, &(&1.action == action))
    proposal = preview(scope, ws, action)
    assert proposal.copy?
    assert {:ok, comparison} = Explore.combat(scope, ws, :current, "1", proposal, %{"hit_left" => "130"})
    assert comparison.right.skill == "Ice Shot"
    assert comparison.right.output.bursts > 0
    assert saved(scope, ws, proposal).slots["main1"] == ws.slots["main1"]
  end

  test "a required spare takes priority over cheaper copies in a bounded hand search", %{scope: scope, tree: tree} do
    base = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow"
    skill = %{"id" => "SkillGemIceShot", "supports" => [], "set" => "1"}
    plan = Map.merge(monk(tree), %{"gem_revision" => shadow()["gem_revision"], "skills" => [skill]})

    ws =
      for suffix <- ~w(1 1 1 2), reduce: workspace(scope, plan) do
        current ->
          {:ok, updated} = Explore.change(scope, current, {:spare, nil, item(base <> suffix), "main1", :current, "1"})
          updated
      end

    {:ok, ws} = Explore.availability(scope, ws, {:require, base <> "2"})
    proposal = preview(scope, ws, {:chain, :decay, "SkillGemIceShot", "1", "1"})
    assert proposal.copy?
    copy = saved(scope, ws, proposal)
    assert copy.items[copy.slots["main1"]]["item"] == base <> "2"
  end

  test "an active item-granted companion guides the set even without companion gems", %{scope: scope} do
    for v <- Yap.MechanicsFixtures.versions() do
      base = spirit_walker(v.revision) |> put_in(["allocated", "1140"], "int") |> Map.drop(~w(skills gem_revision))
      ws = workspace(scope, base)
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "main1", :current, "1"})
      settings = %{"1" => "boss", "2" => "goals", "points" => "6"}
      planned = preview(scope, ws, :branches, settings)
      assert Enum.any?(planned.passives, &(&1.name == "Companion Damage"))
      assert [first, second] = planned.sets
      assert first.cost.companions == ["SummonAzmerianWolfPlayer"]
      assert second.cost.companions == []
    end
  end

  test "offhand repairs check an owned quiver's copy level and exclude unknown levels", %{scope: scope} do
    alias Yap.Explore.WeaponSets
    ws = workspace(scope)
    bow = item("unique:214", %{"quiver_effect" => 200})
    base = item("base:Metadata/Items/Quivers/FourQuiver1", %{"attack_speed" => 8})
    raw = Map.put(base, "damage", %{"physical" => %{"min" => 1, "max" => 3}})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, bow, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, raw, "off1", :current, "1"})
    copy = Map.put(raw, "required_level", 1)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, copy, "off1", :current, "1"})
    assert {:ok, ctx} = WeaponSets.prepare(ws, :current, %{})
    assert [%{instance: id, level: 1}] = WeaponSets.Supply.copies(ctx, "off1", "1")
    assert ws.items[id]["damage"] == raw["damage"]
  end
end
