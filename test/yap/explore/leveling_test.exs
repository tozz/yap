defmodule Yap.Explore.LevelingTest do
  use Yap.DataCase, async: false
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  alias Yap.{Builds, Explore, Gems, Trees}
  alias Yap.Builds.{Allocation, Plan}
  alias Yap.Calculations.Progression
  alias Yap.Explore.{CharacterPlan, Leveling}
  alias Yap.Explore.CharacterPlan.Draft

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    %{scope: user_scope_fixture(), tree: tree}
  end

  defp direction(scope, tree, class, options) do
    {:ok, draft} = Draft.open(scope, class, tree.revision)
    draft = Map.merge(draft, options)

    draft =
      if class == "Ranger" do
        {:ok, bow} = Draft.change(scope, draft, {:rule, {:require, "unique:470"}})
        bow
      else
        draft
      end

    assert {:ok, %{choices: [choice | _]}} = CharacterPlan.generate(scope, draft)
    assert {:ok, guide} = CharacterPlan.progression(scope, choice)
    assert {:ok, %{"gems" => gems}} = Gems.fetch(guide.gem_revision)

    for step <- guide.stages do
      state = step.snapshot
      limited = Leveling.Path.limited(tree, step)
      assert Allocation.valid?(limited, tree.classes[class], state)
      assert :ok == Progression.check(state["skills"], gems, step.level)
      assert Enum.all?(state["skills"], &(length(&1["supports"]) <= step.links))
      assert state["notes"] =~ "Around level #{step.level}"
      refute Map.has_key?(state, "level")
      refute Enum.any?(state["gear"], fn {_, item} -> String.starts_with?(item["item"], "unique:") end)
    end

    {choice, guide}
  end

  test "a new Assassin opens with physical hits, links an earlier tier, and saves only selected stages",
       %{scope: scope, tree: tree} do
    {choice, guide} = direction(scope, tree, "Shadow", %{mechanic: :all_hits})
    assert [opening, mid, late] = guide.stages
    assert opening.snapshot["ascendancy"] == nil
    assert mid.budget.ascendancy == 2
    assert late.budget.ascendancy == 4

    assert opening.snapshot["skills"] == [
             %{"id" => "SkillGemViperStrike", "supports" => ["SupportGemDeadlyPoison"], "set" => "1"}
           ]

    assert "LocalPhysicalDamage" in opening.snapshot["gear"]["main1"]["stats"]
    refute "FireDamage" in opening.snapshot["gear"]["ring1"]["stats"]
    assert opening.snapshot["notes"] =~ "Plaguefinger"
    assert [%{"id" => "SkillGemViperStrike", "set" => "1", "supports" => early}] = late.snapshot["skills"]
    assert [%{"id" => "SkillGemViperStrike", "set" => "1", "supports" => final}] = choice.plan["skills"]
    assert length(early) == 3 and length(final) == 5
    assert "SupportGemSwiftAfflictionTwo" in early
    assert "SupportGemDeadlyPoisonTwo" in early
    refute "SupportGemPrimalArmamentTwo" in early
    assert "SupportGemPrimalArmamentTwo" in final

    for {first, second} <- [
          {opening.snapshot, mid.snapshot},
          {mid.snapshot, late.snapshot},
          {late.snapshot, guide.target}
        ] do
      assert Map.take(second["allocated"], Map.keys(first["allocated"])) == first["allocated"]
    end

    assert Builds.list(scope) == []
    forged = %{guide | stages: [late, opening]}
    assert {:error, :stale} = CharacterPlan.save(scope, choice.draft, choice, "Changed", {forged, %{0 => "Early"}})

    assert {:ok, id} =
             CharacterPlan.save(scope, choice.draft, choice, "League start", {guide, %{2 => "Maps", 0 => "Opening"}})

    saved = Builds.load(scope, id)
    assert saved["allocated"] == choice.plan["allocated"]
    assert saved["notes"] == choice.plan["notes"]
    assert saved["gear"]["gloves"]["item"] == "unique:97"
    assert Enum.map(saved["milestones"], & &1["title"]) == ["Opening", "Maps"]
    assert {:ok, ws} = Explore.open(scope, id)
    assert ws.slots == %{}
    assert ws.items == %{}
  end

  test "the Spirit Walker bridge earns its second type and prices the refund before Effigy",
       %{scope: scope, tree: tree} do
    {choice, guide} = direction(scope, tree, "Huntress", %{mechanic: :three})
    [first, second, third] = guide.stages
    refute first.snapshot["allocated"]["41861"]
    assert second.snapshot["allocated"]["41861"]
    assert [%{cost: %{companions: companions, base: 60, unknown: ["Tame Beast"]}}] = third.sets
    assert length(companions) == 2
    assert third.snapshot["notes"] =~ "variable"
    assert third.snapshot["notes"] =~ "Sylvan"
    assert choice.plan["gear"]["off1"]["item"] == "unique:443"
    delta = Leveling.changes(tree, "Huntress", third.snapshot, guide.target)
    assert "41861" in delta.passives.refunded
    assert delta.passives.totals.refunded in 1..8
    assert {"SkillGemRhoaMount", nil, _} = List.keyfind(delta.skills, "SkillGemRhoaMount", 0)
    assert {"off1", _, %{"item" => "unique:443"}} = List.keyfind(delta.gear, "off1", 0)
    assert {:ok, id} = CharacterPlan.save(scope, choice.draft, choice, "Tamer", {guide, %{1 => "Second companion"}})
    assert {:ok, ws} = Explore.open(scope, id)
    assert {:ok, again} = Explore.progression(scope, ws, :current)
    assert Builds.load(scope, id)["milestones"] == [Map.put(second.snapshot, "title", "Second companion")]
    assert Enum.map(again.stages, & &1.snapshot["allocated"]) == Enum.map(guide.stages, & &1.snapshot["allocated"])
    assert Enum.map(again.stages, & &1.snapshot["gear"]) == Enum.map(guide.stages, & &1.snapshot["gear"])
    # Generating stages from the saved editor keeps the author's links.
    # The character search can also suggest different interim families.
    for stage <- again.stages, row <- stage.snapshot["skills"] do
      final = Enum.find(choice.plan["skills"], &(&1["id"] == row["id"]))
      assert final
      assert length(row["supports"]) <= stage.links
    end

    assert {:ok, ^again} = Explore.progression(scope, ws, :current)
  end

  test "Monk and Flame of Hope start with usable dagger and bow alternatives", %{scope: scope, tree: tree} do
    {_, monk} = direction(scope, tree, "Monk", %{ascendancy: "Monk3", pins: %{"34817" => true}})
    [start, middle, _] = monk.stages
    assert [%{"id" => "SkillGemEtherealKnives"}, %{"id" => "SkillGemWindDancer"}] = start.snapshot["skills"]
    refute hd(start.sets).decay
    assert hd(middle.sets).decay
    assert middle.snapshot["notes"] =~ "Dreamer"
    {_, deadeye} = direction(scope, tree, "Ranger", %{ascendancy: "Ranger1", skills: ["SkillGemIceShot"]})
    [start, middle, _] = deadeye.stages
    assert [%{"id" => "SkillGemLightningArrow"}] = start.snapshot["skills"]
    assert [%{"id" => "SkillGemIceShot"}] = middle.snapshot["skills"]
    assert deadeye.target["gear"]["main1"]["item"] == "unique:470"
    assert middle.snapshot["notes"] =~ "Flame of Hope"
  end

  test "an existing destination retains notes and baseline across a batch insert and undo", %{scope: scope} do
    original =
      Map.merge(shadow(), %{
        "notes" => "Authored text",
        "milestones" => [
          %{"title" => "Start", "notes" => "Original stage", "allocated" => %{}, "ascendancy" => nil},
          Map.merge(Map.take(poison_assassin(), ~w(allocated ascendancy skills)), %{
            "title" => "Final",
            "notes" => "Also keep"
          })
        ],
        "gear_baseline" => 2
      })

    ws = workspace(scope, original)
    {:ok, proposal} = Explore.progression(scope, ws, 1)
    assert {:ok, {updated, undo}} = Explore.insert_progression(scope, ws, proposal, %{0 => "Act 1", 2 => "Campaign"}, 1)
    saved = Builds.load(scope, original["id"])
    assert Enum.map(saved["milestones"], & &1["title"]) == ["Start", "Act 1", "Campaign", "Final"]
    assert List.last(saved["milestones"])["notes"] == "Also keep"
    assert saved["gear_baseline"] == 4
    assert saved["notes"] == original["notes"]
    assert saved["gear_revision"] == ws.revision
    assert saved["allocated"] == original["allocated"]
    assert {:error, :stale} = Explore.insert_progression(scope, ws, proposal, %{1 => "Again"}, 0)
    assert {:ok, restored} = Explore.undo_route(scope, updated, undo)
    after_undo = Builds.load(scope, restored.plan["id"])
    refute after_undo["gear_revision"]
    assert after_undo["milestones"] == original["milestones"]
    assert after_undo["gear_baseline"] == 2
    assert after_undo["notes"] == original["notes"]
  end

  test "a grant-only Monk acquires pins on demand and a batch undo removes only the newly added pins",
       %{scope: scope, tree: tree} do
    original =
      Map.merge(Plan.new(tree, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true})
      })

    ws = workspace(scope, original)
    {:ok, guide} = Explore.progression(scope, ws, :current)
    assert Enum.any?(guide.warnings, &String.contains?(&1, "suggestions"))
    assert {:ok, {updated, undo}} = Explore.insert_progression(scope, ws, guide, %{1 => "Dreamer"}, 0)
    assert updated.plan["gem_revision"] == guide.gem_revision
    assert updated.plan["gear_revision"] == guide.gear_revision
    assert {:ok, restored} = Explore.undo_route(scope, updated, undo)
    refute restored.plan["milestones"]
    refute restored.plan["gear_revision"]
    refute restored.plan["gem_revision"]
  end

  test "a guide cannot be applied across accounts, stale inventories or invalid selections", %{scope: scope} do
    ws = workspace(scope)
    {:ok, guide} = Explore.progression(scope, ws, :current)
    assert {:error, :unavailable} = Explore.progression(user_scope_fixture(), ws, :current)
    assert {:error, :invalid} = Explore.progression(scope, ws, -1)
    assert {:error, :unavailable} = Explore.insert_progression(user_scope_fixture(), ws, guide, %{0 => "Title"}, 0)
    assert {:error, :title} = Explore.insert_progression(scope, ws, guide, %{0 => " "}, 0)
    assert {:error, :selection} = Explore.insert_progression(scope, ws, guide, %{}, 0)
    assert {:error, :selection} = Explore.insert_progression(scope, ws, guide, %{-1 => "Title"}, 0)
    assert {:error, :position} = Explore.insert_progression(scope, ws, guide, %{0 => "Title"}, 2)

    assert {:error, :milestone_limit} =
             Leveling.insert(
               Map.put(ws.plan, "milestones", List.duplicate(%{}, 99)),
               guide,
               %{0 => "Title", 1 => "Mid"},
               0
             )

    assert {:ok, updated} = Explore.change(scope, ws, {:level, 56})
    assert {:error, :stale} = Explore.insert_progression(scope, updated, guide, %{0 => "Title"}, 0)
    assert {:error, :stale} = Explore.insert_progression(scope, ws, guide, %{0 => "Title"}, 0)
    refute Builds.load(scope, ws.plan["id"])["milestones"]
  end

  test "set III and its sockets wait for Manifold and respect the campaign allowance", %{scope: scope, tree: tree} do
    plan = Map.merge(%{shadow([]) | "class" => "Duelist"}, Map.delete(duelist_milestone(), "title"))
    ws = workspace(scope, plan)
    {:ok, guide} = Explore.progression(scope, ws, :current)
    [opening | later] = guide.stages
    refute opening.snapshot["sets"]
    refute Enum.any?(opening.snapshot["skills"] || [], &String.contains?(&1["set"], "3"))
    assert Enum.any?(later, & &1.snapshot["sets"]["3"])

    for stage <- guide.stages do
      limited = Leveling.Path.limited(tree, stage)
      assert Allocation.valid?(limited, tree.classes["Duelist"], stage.snapshot)
    end
  end

  defp skill(key, set), do: %{"id" => "SkillGem" <> key, "set" => set, "supports" => []}

  test "a shared starter stays available on both bows until each set has its own skill", %{scope: scope} do
    for other <- ["TornadoShot", "LightningArrow"] do
      plan = Map.put(shadow(), "skills", [skill("IceShot", "1"), skill(other, "2")])
      ws = workspace(scope, plan)
      {:ok, guide} = Explore.progression(scope, ws, :current)
      stage = hd(guide.stages)
      assert [row] = stage.snapshot["skills"]
      assert row["id"] == "SkillGemLightningArrow"
      assert row["set"] == "all"
      for set <- ~w(1 2), do: assert(stage.snapshot["gear"]["main" <> set])
      assert Enum.map(stage.sets, & &1.id) == ["1", "2"]
    end
  end

  test "Blade Vortex needs a verified Impale source and cannot carry its own Impale support", %{
    scope: scope,
    tree: tree
  } do
    monk =
      Map.merge(Plan.new(tree, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true}),
        "gem_revision" => shadow()["gem_revision"]
      })

    blade = skill("BladeVortex", "1")
    whirl = skill("WhirlingBlades", "1")

    for rows <- [[whirl, %{blade | "supports" => ["SupportGemImpale"]}], [blade], [blade, whirl]] do
      ws = workspace(scope, Map.put(%{monk | "id" => Ecto.UUID.generate()}, "skills", rows))
      {:ok, guide} = Explore.progression(scope, ws, :current)
      late = List.last(guide.stages).snapshot
      assert late["skills"] == [whirl, blade]
      assert late["notes"] =~ "extract Impales"
      assert late["notes"] =~ "Dreamer"
      assert guide.target["skills"] == rows
    end
  end

  test "an existing Monk can unlock the Herald before other grants without a saved pin", %{scope: scope, tree: tree} do
    monk =
      Map.merge(Plan.new(tree, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(25885 34817 32771 31116 50098 34567 60251 1347), &{&1, true})
      })

    ws = workspace(scope, monk)
    assert {:ok, guide} = Explore.progression(scope, ws, :current)
    [_, mid, _] = guide.stages
    assert mid.snapshot["allocated"]["34817"]
    assert hd(mid.sets).decay
  end

  test "an Assassin stops recommending extra ordinary poison when Lethal Venom is allocated", %{scope: scope} do
    row = %{skill("ViperStrike", "1") | "supports" => ~w(SupportGemComorbidity SupportGemDeadlyPoison)}
    ws = workspace(scope, Map.put(shadow(~w(42596 22050)), "skills", [row]))
    {:ok, guide} = Explore.progression(scope, ws, :current)
    mid = Enum.find(guide.stages, &(&1.level == 36)).snapshot
    assert mid["allocated"]["22050"]
    assert hd(mid["skills"])["supports"] == ["SupportGemDeadlyPoison"]
    assert mid["notes"] =~ "Lethal Venom"
    refute mid["notes"] =~ "repeated hits"
  end

  test "a trap destination gets a compatible tier one opener instead of an empty stage", %{scope: scope} do
    ws = workspace(scope, Map.put(shadow([]), "skills", [skill("ClusterTrap", "all")]))
    {:ok, guide} = Explore.progression(scope, ws, :current)
    first = hd(guide.stages)
    assert first.level == 12
    assert [row] = first.snapshot["skills"]
    assert row["id"] == "SkillGemFreezingTrap"
    assert first.snapshot["gear"]["main1"]
  end

  test "a cooldown-granting link can enable a preceding support in either order", %{scope: scope} do
    for links <- [~w(SupportGemIngenuity SupportGemHourglass), ~w(SupportGemHourglass SupportGemIngenuity)] do
      row = %{skill("IceShot", "1") | "supports" => links}
      ws = workspace(scope, Map.put(shadow(), "skills", [row]))
      assert {:ok, guide} = Explore.progression(scope, ws, :current)
      assert [_, mid, late] = guide.stages
      assert mid.snapshot["skills"] == [row]
      assert late.snapshot["skills"] == [row]
    end
  end

  test "inherited Energy Shield priorities stay unique when Chaos Inoculation replaces Life",
       %{scope: scope, tree: tree} do
    nodes = ~w(10364 10382 17248 25557 30555 4059 41029 4203 46034 48736 49046 53960 55342 56349 61403 8569)
    body = %{"item" => "type:Body Armour", "stats" => ~w(IncreasedLife LocalEnergyShield)}

    plan =
      Map.merge(shadow(nodes), %{
        "gear_revision" => Yap.Gear.latest()["1.0.1"],
        "gear" => %{"body" => body}
      })

    ws = workspace(scope, plan)
    assert {:ok, guide} = Explore.progression(scope, ws, :current)
    assert [opening, middle, late] = guide.stages
    assert opening.snapshot["gear"]["body"] == body

    for stage <- [middle, late] do
      assert stage.snapshot["allocated"]["56349"]
      assert stage.snapshot["gear"]["body"]["stats"] == ["LocalEnergyShield"]
    end

    assert {:ok, {saved, _}} = Explore.insert_progression(scope, ws, guide, %{1 => "Shield", 2 => "Maps"}, 0)
    assert {:ok, _} = Plan.validate(tree, saved.plan)
    assert saved.plan["gear"]["body"] == body
  end

  test "a physical opener postpones only the elemental rolls, keeping the other authored priorities", %{scope: scope} do
    ring = %{"item" => "type:Ring", "stats" => ~w(FireDamage Dexterity ChaosResistance)}

    amulet = %{
      "item" => "type:Amulet",
      "stats" => ~w(Intelligence Dexterity ColdResistance FireResistance LightningResistance ChaosResistance)
    }

    plan =
      Map.merge(poison_assassin(), %{
        "gear_revision" => Yap.Gear.latest()["1.0.1"],
        "gear" => %{"ring1" => ring, "amulet" => amulet}
      })

    assert {:ok, guide} = Explore.progression(scope, workspace(scope, plan), :current)
    first = hd(guide.stages).snapshot
    assert first["gear"]["ring1"]["stats"] == ~w(Dexterity ChaosResistance)
    assert first["gear"]["amulet"] == amulet
    assert guide.target["gear"]["ring1"] == ring
  end

  test "inserting a matching passive tree keeps the manual milestone's active targets", %{scope: scope, tree: tree} do
    alias Yap.Calculations.Objective
    alias Yap.Explore.Goals

    plan =
      Map.update!(shadow(), "allocated", &Map.reject(&1, fn {key, _} -> tree.nodes[key]["ascendancyId"] != nil end))

    manual = %{"title" => "Manual", "ascendancy" => "Shadow1", "allocated" => plan["allocated"]}
    ws = workspace(scope, Map.put(plan, "milestones", [manual]))
    goal = %{Objective.new(tree, "Shadow", ws.plan) | ascendancy: "Shadow2", pins: %{"10364" => true}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {_, false} = saved = Goals.restore(tree, "Shadow", manual, ws.goals)
    {:ok, guide} = Explore.progression(scope, ws, :current)
    assert Enum.at(guide.stages, 1).snapshot["allocated"] == manual["allocated"]
    assert {:ok, {added, undo}} = Explore.insert_progression(scope, ws, guide, %{1 => "Generated"}, 1)
    assert Goals.restore(tree, "Shadow", manual, added.goals) == saved
    assert {:ok, restored} = Explore.undo_route(scope, added, undo)
    assert restored.goals == ws.goals
  end

  test "undoing a temporary Gear pin resolves a newly published catalogue", %{scope: scope} do
    ws = workspace(scope, poison_assassin())
    refute ws.plan["gear_revision"]
    {:ok, guide} = Explore.progression(scope, ws, :current)
    assert {:ok, {added, undo}} = Explore.insert_progression(scope, ws, guide, %{0 => "Start"}, 0)
    assert added.plan["gear_revision"] == ws.revision
    latest = another_catalogue(ws, 1_000)
    assert {:ok, restored} = Explore.undo_route(scope, added, undo)
    assert restored.revision == latest
    assert {:ok, ^restored} = Explore.open(scope, ws.plan["id"])
    assert {:ok, _} = Explore.progression(scope, restored, :current)
  end

  test "undoing a temporary Gear pin retains the private loadout's catalogue", %{scope: scope} do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 80})
    {:ok, guide} = Explore.progression(scope, ws, :current)
    assert {:ok, {added, undo}} = Explore.insert_progression(scope, ws, guide, %{0 => "Start"}, 0)
    another_catalogue(ws, 1_000)
    assert {:ok, restored} = Explore.undo_route(scope, added, undo)
    assert restored.revision == ws.revision
    assert restored.level == 80
    assert {:ok, ^restored} = Explore.open(scope, ws.plan["id"])
  end
end
