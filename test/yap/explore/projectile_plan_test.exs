defmodule Yap.Explore.ProjectilePlanTest do
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.{Builds, Explore}
  alias Yap.Calculations.Fight
  alias Yap.Calculations.Mechanics.Index
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.{Draft, Style}

  import Yap.ExploreFixtures, only: [duelist_milestone: 0, initial_search: 2, item: 1, item: 2, workspace: 2]
  import Yap.MechanicsFixtures, only: [versions: 0]
  import Yap.UsersFixtures

  @bow "unique:470"

  setup do
    %{scope: user_scope_fixture()}
  end

  defp ranger(scope, revision) do
    {:ok, d} = Draft.open(scope, "Ranger", revision)
    %{d | ascendancy: "Ranger1"}
  end

  defp replay(scope, choice, params, set \\ "1") do
    assert {:ok, %{fight: %{metric: :projectiles} = fight}} = CharacterPlan.encounter(scope, choice, params, set)
    fight
  end

  defp reopen(scope, choice) do
    assert {:ok, id} = CharacterPlan.save(scope, choice.draft, choice, "A new direction")
    assert {:ok, ws} = Explore.open(scope, id)
    assert ws.plan["skills"] == choice.plan["skills"]
    assert ws.plan["gear"] == choice.plan["gear"]
    assert ws.plan["allocated"] == choice.plan["allocated"]
    assert ws.slots == %{}
    assert Builds.load(scope, id)["notes"] == choice.plan["notes"]
    ws
  end

  test "reopening the infused wall rechecks the projectile and the optional opener on this set", %{scope: scope} do
    for v <- versions() do
      draft = %{
        ranger(scope, v.revision)
        | style: "ranged",
          weapon: "bow",
          skills: ~w(SkillGemOrbOfStorms SkillGemFlameWall SkillGemIceShot)
      }

      assert {:ok, %{choices: choices}} = initial_search(scope, draft)
      assert choice = Enum.find(choices, &(!&1.swap and &1.encounter.fight.metric == :follow_up))
      preview = choice.encounter.fight
      assert preview.setup == "Elemental Weakness"
      ws = reopen(scope, choice)
      refute match?({:ok, %{fight: %{metric: :follow_up}}}, Explore.encounter(scope, ws, :current, "1", %{}))

      assert {:ok, ws} =
               Explore.change(scope, ws, {:save, nil, item(choice.equipment.ids["main1"]), "main1", :current, "1"})

      assert {:ok, %{fight: %{setup: nil} = plain}} = Explore.encounter(scope, ws, :current, "1", %{})
      assert plain.normal.first_ms < preview.normal.first_ms
      assert {:ok, %{fight: replay}} = Explore.encounter(scope, ws, :current, "1", %{"open_curse" => "1"})
      assert replay.metric == :follow_up
      assert replay.normal == preview.normal
      assert replay.conservative == preview.conservative
      assert replay.other.normal == preview.other.normal
      assert replay.other.conservative == preview.other.conservative
    end
  end

  test "a field can come from an item or a socket and the endpoint can require an impact", %{scope: scope} do
    for v <- versions() do
      {:ok, ctx} = Draft.load(scope, ranger(scope, v.revision))
      index = Index.load(ctx)
      assert index.changed == []

      for {event, id} <- [timed_copy: "SkillGemSnipe", copied_cone: "SkillGemIceShot"] do
        assert [[a, shot], [b, shot]] = Index.paths(index, event)
        assert MapSet.new([a.source, b.source]) == MapSet.new([{:unique, @bow}, {:skill, "SkillGemTornadoShot"}])
        assert shot.source == {:skill, id}
        assert :impact in shot.conditions
        assert Index.paths(index, event, excluded: [shot.source]) == []
        assert Index.paths(index, event, excluded: [a.source, b.source]) == []
        assert Index.paths(index, event, blocked: [:interception]) == []
      end

      for [_, shot] <- Index.paths(index, :copied_projectile) do
        refute shot.name in ["Tornado Shot", "Lightning Rod"]
      end
    end
  end

  test "unseeded Deadeye discovers the beam and cloud receivers and checks each fixed build against both targets",
       %{scope: scope} do
    for v <- versions() do
      draft = ranger(scope, v.revision)
      assert {:ok, %{choices: choices}} = CharacterPlan.generate(scope, draft)
      assert rod = Enum.find(choices, &(get_in(&1.encounter, [:fight, :normal, :unit]) == :rod_burst))
      assert cloud = Enum.find(choices, &(get_in(&1.encounter, [:fight, :normal, :unit]) == :cloud_blast))

      for c <- [rod, cloud] do
        assert c.draft.skills == [] and c.draft.style == nil and c.draft.availability.required == MapSet.new()
        assert c.budget.ascendancy == 8
        assert c.encounter.fight.normal.via_copies > 0
        assert c.encounter.fight.other.normal.via_copies > 0
        assert c.encounter.fight.other.scenario == :boss
        assert replay(scope, c, %{"scenario" => "boss"}).normal == c.encounter.fight.other.normal
        refute Fight.quality(c.encounter)
        ws = reopen(scope, c)

        assert {:ok, ws} =
                 Explore.change(scope, ws, {:save, nil, item(c.equipment.ids["main1"]), "main1", :current, "1"})

        assert {:ok, %{fight: %{setup: nil}}} = Explore.encounter(scope, ws, :current, "1", %{})
        assert {:ok, %{fight: replay}} = Explore.encounter(scope, ws, :current, "1", %{"open_curse" => "1"})
        assert replay.setup == "Elemental Weakness"
        assert replay.normal == c.encounter.fight.normal
        assert replay.other.normal == c.encounter.fight.other.normal
      end

      assert rod.encounter.fight.conservative.count == 0
      assert Enum.any?(cloud.plan["skills"], &(&1["id"] == "SkillGemElementalWeakness"))
      refute Enum.any?(cloud.plan["skills"], &(&1["id"] == "SkillGemVulnerability"))
      assert replay(scope, rod, %{"chains" => "0"}).normal.count == 0
      assert replay(scope, rod, %{"rods" => "3", "chains" => "2", "mana" => "9000"}).normal.rod_uses >= 3
      assert replay(scope, cloud, %{"detonation_ms" => "5000"}).normal.count == 0
      assert replay(scope, cloud, %{"copy_contacts" => "0"}).normal.via_copies == 0
      assert replay(scope, cloud, %{"mana" => "1", "recovery" => "0"}).normal.count == 0
    end
  end

  test "a direct swap must fund its channel and release inside the cloud, including after saving", %{scope: scope} do
    draft = %{
      ranger(scope, hd(versions()).revision)
      | style: "ranged",
        weapon: "bow",
        skills: ~w(SkillGemGasArrow SkillGemDetonatingArrow)
    }

    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert split = Enum.find(options, &(&1.swap && is_nil(&1.direction[:copy])))
    assert %{fight: %{metric: :follow_up} = fight} = split.encounter
    assert fight == split.swap.encounter.fight
    assert fight.normal.count > 0 and fight.other.normal.count > 0
    assert fight.assumptions.detonation_ms == 1000
    assert fight.normal.first_ms == 2 * fight.assumptions.action_ms + fight.assumptions.swap_ms + 1000
    refute Fight.quality(split.encounter)

    for set <- ~w(1 2) do
      window = split.swap.proof.window_ms
      swap = div(window, 3)

      params = %{
        "action_ms" => to_string(swap),
        "detonation_ms" => to_string(window - 2 * swap),
        "swap_ms" => to_string(swap),
        "mana" => "9000"
      }

      assert {:ok, %{fight: %{normal: late}}} = CharacterPlan.encounter(scope, split, params, set)
      assert late.count == 0 and late.stopped =~ "window"

      params = Map.put(params, "swap_ms", to_string(swap - 1))
      assert {:ok, %{fight: %{normal: hit}}} = CharacterPlan.encounter(scope, split, params, set)
      assert hit.count > 0

      params = %{"mana" => "80", "recovery" => "0"}
      assert {:ok, %{fight: %{normal: dry}}} = CharacterPlan.encounter(scope, split, params, set)
      assert dry.count == 0 and dry.stopped =~ "Mana"
    end

    ws = reopen(scope, split)

    assert {:ok, ws} =
             Explore.change(scope, ws, {:save, nil, item(split.equipment.ids["main1"]), "main1", :current, "1"})

    refute match?({:ok, %{fight: %{metric: :follow_up}}}, Explore.encounter(scope, ws, :current, "1", %{}))

    assert {:ok, ws} =
             Explore.change(scope, ws, {:save, nil, item(split.equipment.ids["main2"]), "main2", :current, "2"})

    assert {:ok, %{fight: %{metric: :follow_up} = swap}} = Explore.encounter(scope, ws, :current, "1", %{})
    assert swap.normal == fight.normal and swap.other.normal == fight.other.normal
    refute match?({:ok, %{fight: %{metric: :follow_up}}}, Explore.encounter(scope, ws, :current, "2", %{}))
  end

  test "a saved cloud replays between any two unlocked sets in the assigned order", %{scope: scope} do
    {:ok, tree} = Yap.Trees.fetch(hd(versions()).revision)
    master = Map.take(duelist_milestone(), ~w(ascendancy allocated))
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow4")
    sets = [{"3", "Set III"}, {"1", "Set I"}, {"2", "Set II"}]

    for {first, from} <- sets, {last, to} <- sets, first != last do
      rows = [
        %{"id" => "SkillGemGasArrow", "supports" => [], "set" => first},
        %{"id" => "SkillGemDetonatingArrow", "supports" => [], "set" => last}
      ]

      plan =
        Builds.Plan.new(tree, "Duelist", false)
        |> Map.merge(master)
        |> Map.put("gem_revision", Yap.Gems.latest()[Yap.Gems.patch(tree.version)])
        |> Map.put("skills", rows)

      ws = workspace(scope, plan)
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, first})
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, bow, "main" <> first, :current, first})
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, bow, "main" <> last, :current, last})
      assert {:ok, %{fight: %{metric: :follow_up} = fight}} = Explore.encounter(scope, ws, :current, first, %{})
      assert fight.normal.count > 0 and fight.other.normal.count > 0
      assert fight.label == "#{from} → Gas Arrow → #{to} → Detonating Arrow"
      refute match?({:ok, %{fight: %{metric: :follow_up}}}, Explore.encounter(scope, ws, :current, last, %{}))
    end
  end

  test "a saved Gas Arrow swap keeps its detonator when a second setup skill can copy the cloud", %{scope: scope} do
    draft = %{
      ranger(scope, hd(versions()).revision)
      | style: "ranged",
        weapon: "bow",
        skills: ~w(SkillGemTornadoShot SkillGemGasArrow SkillGemDetonatingArrow)
    }

    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert split = Enum.find(options, &(&1.swap && is_nil(&1.direction[:copy])))
    assert Enum.any?(split.plan["skills"], &(&1["id"] == "SkillGemTornadoShot" and &1["set"] == "1"))
    assert %{metric: :follow_up} = preview = split.encounter.fight
    ws = reopen(scope, split)

    assert {:ok, ws} =
             Explore.change(scope, ws, {:save, nil, item(split.equipment.ids["main1"]), "main1", :current, "1"})

    assert {:ok, %{fight: %{metric: :projectiles}}} = Explore.encounter(scope, ws, :current, "1", %{})

    assert {:ok, ws} =
             Explore.change(scope, ws, {:save, nil, item(split.equipment.ids["main2"]), "main2", :current, "2"})

    assert {:ok, %{fight: %{metric: :follow_up} = saved}} = Explore.encounter(scope, ws, :current, "1", %{})
    assert saved.normal == preview.normal
    assert saved.other.normal == preview.other.normal
  end

  test "a gas arrow cannot escape a failed detonation payment by changing weapon sets", %{scope: scope} do
    draft = %{
      ranger(scope, hd(versions()).revision)
      | style: "ranged",
        weapon: "bow",
        skills: ~w(SkillGemGasArrow SkillGemDetonatingArrow),
        mana: 1,
        recovery: 0,
        support_limit: 1,
        ascendancy_points: 0
    }

    assert {:ok, result} = initial_search(scope, draft)
    refute Enum.any?(result.choices, &(get_in(&1.direction, [:pair, :event]) == :gas_cloud))
  end

  test "a timed projectile needs enough Mana for the entire sequence including the opener", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Shadow", hd(versions()).revision)

    draft = %{
      draft
      | ascendancy: "Shadow2",
        style: "ranged",
        weapon: "bow",
        skills: ~w(SkillGemToxicDomain SkillGemSnipe),
        mana: 300,
        recovery: 0
    }

    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert [_ | _] = pairs = Enum.filter(options, &(&1.direction[:pair][:event] == :toxic_bloom))

    for pair <- pairs do
      assert %{metric: :follow_up, normal: normal} = pair.encounter.fight
      assert normal.count > 0
      assert normal.spent.mana <= draft.mana
      assert {:ok, %{fight: %{normal: %{count: 0}}}} = CharacterPlan.encounter(scope, pair, %{"mana" => "1"})
    end
  end

  test "rod sequences must pay for a burst before they become recommendations", %{scope: scope} do
    draft = %{
      ranger(scope, hd(versions()).revision)
      | style: "ranged",
        weapon: "bow",
        synergy: :lightning_arrow,
        mana: 1,
        recovery: 0,
        support_limit: 1,
        ascendancy_points: 0
    }

    assert {:ok, result} = initial_search(scope, draft)
    refute Enum.any?(result.choices, &(get_in(&1.encounter, [:fight, :mechanic]) == :rod_burst))
    assert Enum.any?(result.issues, &match?({:blocked, _}, &1.reason))
  end

  test "a timed shot follows the shooting bow's damage before conversion", %{scope: scope} do
    for v <- versions() do
      assert {:ok, ctx} = Draft.load(scope, ranger(scope, v.revision))
      dir = %{skills: ["SkillGemSnipe"], copy: %{payoff: :timed_copy, attack: "SkillGemSnipe"}}
      weights = %{cold_damage: 6, attack_damage: 8}
      cold = %{weapon_damage: ["cold"]}
      lightning = %{weapon_damage: ["lightning"]}
      ctx = Map.put(ctx, :by_set, %{"1" => cold, "2" => lightning})

      assert Style.inferred_weights(ctx, dir, cold, weights) == weights

      assert Style.inferred_weights(ctx, Map.put(dir, :placements, %{"SkillGemSnipe" => "2"}), cold, weights) ==
               %{lightning_damage: 6, attack_damage: 8}
    end
  end

  test "the Ascendancy alone surfaces a working detonation alongside other interactions", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Shadow", v.revision)
      assert {:ok, %{choices: plans}} = CharacterPlan.generate(scope, %{d | ascendancy: "Shadow2"})
      assert plan = Enum.find(plans, & &1.plan["allocated"]["52001"])
      assert Enum.any?(plan.branches, &(&1.key == "52001" and &1.verified))
      assert plan.encounter.fight.normal.count > 0
      assert plan.encounter.fight.other.normal.count > 0
      assert Enum.any?(plans, &is_nil(&1.plan["allocated"]["52001"]))
    end
  end

  test "an Infiltrator can use Leave No Trace for a paid detonation without pinning a skill", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Shadow", v.revision)
      d = %{d | ascendancy: "Shadow2", style: "ranged", weapon: "bow"}
      assert {:ok, %{choices: plans}} = initial_search(scope, d)

      assert cloud =
               Enum.find(plans, &match?(%{encounter: %{fight: %{metric: :projectiles, mechanic: :cloud_blast}}}, &1))

      assert cloud.encounter.fight.normal.count > 0
      assert cloud.encounter.fight.other.normal.count > 0
      assert cloud.plan["allocated"]["52001"]
      assert cloud.budget.ascendancy == d.ascendancy_points
      assert %{verified: true, reason: reason} = Enum.find(cloud.branches, &(&1.key == "52001"))
      assert reason =~ "Detonator"
      assert reason =~ "20%"
      assert reopen(scope, cloud).plan["allocated"]["52001"]
    end
  end

  test "a bow preference finds the timed release, a lost field and an alternative that survives a blacklist",
       %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Mercenary")
    d = %{d | ascendancy: "Mercenary3", style: "ranged", weapon: "bow"}
    assert {:ok, %{choices: all}} = initial_search(scope, d)
    assert Enum.any?(all, &(get_in(&1.direction, [:copy, :payoff]) == :timed_copy))
    # A skill-only follow-up explores the alternatives in this family.
    d = %{d | skills: ["SkillGemSnipe"]}
    assert {:ok, %{choices: options}} = initial_search(scope, d)
    assert plain = Enum.find(options, &(get_in(&1.direction, [:copy, :source]) == {:skill, "SkillGemTornadoShot"}))
    assert fire = Enum.find(options, &(is_nil(&1.swap) and &1.equipment.ids["main1"] == @bow))
    refute Map.has_key?(plain.goal.weights, :cold_damage)
    assert fire.goal.weights.fire_damage > 0
    assert split = Enum.find(options, & &1.swap)
    refute Map.has_key?(split.goal.weights, :cold_damage)
    assert split.equipment.ids["main1"] == @bow and split.equipment.ids["main2"] != @bow
    assert Enum.any?(split.plan["skills"], &(&1["id"] == "SkillGemSnipe" and &1["set"] == "2"))
    assert split.encounter.fight.normal.contacts > 0
    assert split.encounter.fight.normal.perfect == 0
    assert split.encounter.fight.conservative.count == 0
    assert split.encounter.fight.normal == split.swap.encounter.fight.normal
    assert replay(scope, split, %{"distance_m" => "7"}, "2").normal.count == 0
    assert replay(scope, split, %{"perfect" => "1"}, "2").normal.perfect > 0
    early = replay(scope, split, %{"charge_ms" => "299", "perfect" => "1"}).normal
    assert early.perfect == 0 and early.count == 0 and early.stopped =~ "300 ms"
    ws = reopen(scope, split)
    assert ws.plan["sets"] == split.plan["sets"]

    assert {:ok, %{stages: [_ | _] = preview}} = CharacterPlan.progression(scope, split)
    assert {:ok, %{stages: [_ | _] = reopened}} = Explore.progression(scope, ws, :current)

    for %{snapshot: stage} <- preview ++ reopened do
      assert Enum.any?(stage["skills"], &(&1["id"] == "SkillGemSnipe" and &1["set"] == "2"))
      refute Enum.any?(stage["skills"], &(&1["id"] == "SkillGemSpark"))
      assert stage["notes"] =~ "Use Set II for damage"
    end

    {:ok, excluded} = Draft.change(scope, d, {:rule, {:exclude, @bow}})
    assert {:ok, %{choices: remaining}} = initial_search(scope, excluded)
    refute Enum.any?(remaining, &(@bow in Map.values(&1.equipment.ids)))
    assert Enum.any?(remaining, &(get_in(&1.direction, [:copy, :source]) == {:skill, "SkillGemTornadoShot"}))
    for c <- remaining, do: refute(Map.has_key?(c.goal.weights, :cold_damage), c.direction.title)
  end

  test "a Cold weight does not supply Cold damage to the helmet that scales it", %{scope: scope} do
    {:ok, d} = Draft.open(scope, "Mercenary")
    d = %{d | ascendancy: "Mercenary3", style: "ranged", weapon: "bow", weights: %{cold_damage: 9}}
    {:ok, d} = Draft.change(scope, d, {:rule, {:exclude, @bow}})
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(scope, %{d | skills: ["SkillGemSnipe"]})
    assert Enum.all?(choices, &(&1.goal.weights.cold_damage == 9))
    refute Enum.any?(choices, &(&1.equipment.ids["helmet"] == "unique:302"))

    assert {:ok, %{choices: ice}} = initial_search(scope, %{d | skills: ["SkillGemIceShot"]})
    assert Enum.any?(ice, &(&1.equipment.ids["helmet"] == "unique:302"))
  end

  test "choosing a field can discover its own attacks and receivers", %{scope: scope} do
    draft = %{ranger(scope, hd(versions()).revision) | style: "ranged", weapon: "bow", skills: ["SkillGemTornadoShot"]}
    assert {:ok, %{choices: options}} = initial_search(scope, draft)

    for event <- [:timed_copy, :copied_cone, :copied_beam, :cloud_blast] do
      assert option = Enum.find(options, &(get_in(&1.direction, [:copy, :payoff]) == event))
      assert option.direction.copy.source == {:skill, "SkillGemTornadoShot"}
      assert option.encounter.fight.normal.via_copies > 0
    end

    utility = %{draft | skills: ["SkillGemTornadoShot", "SkillGemTimeOfNeed"]}
    assert {:ok, %{choices: alternatives}} = initial_search(scope, utility)
    assert Enum.any?(alternatives, &(get_in(&1.direction, [:copy, :payoff]) == :timed_copy))

    assert {:ok, %{choices: focused}} = initial_search(scope, %{draft | synergy: :lightning_arrow})
    assert Enum.any?(focused, &(get_in(&1.direction, [:copy, :payoff]) == :copied_beam))

    for choice <- focused do
      gems = Enum.map(choice.plan["skills"], & &1["id"])
      assert "SkillGemLightningArrow" in gems
      assert "SkillGemTornadoShot" in gems
    end
  end

  test "a required bow cannot supply an unpaid copy or supersede a required socketed field", %{scope: scope} do
    draft = %{ranger(scope, hd(versions()).revision) | style: "ranged", weapon: "bow"}
    {:ok, draft} = Draft.change(scope, draft, {:rule, {:require, @bow}})
    poor = %{draft | skills: ["SkillGemSnipe"], mana: 1, recovery: 0}
    assert {:ok, %{choices: options}} = initial_search(scope, poor)
    refute Enum.any?(options, &(&1.direction[:chain] == :vortex or is_map(&1.direction[:copy])))

    both = %{draft | skills: ["SkillGemTornadoShot", "SkillGemIceShot"]}
    assert {:ok, %{choices: options}} = initial_search(scope, both)
    assert choice = Enum.find(options, & &1.direction[:copy])
    assert choice.direction.copy.source == {:skill, "SkillGemTornadoShot"}
    refute Enum.any?(options, &(&1.direction.title =~ "Blazing Vortex"))
    ws = reopen(scope, choice)
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@bow), "main1", :current, "1"})
    assert {:ok, %{fight: fight}} = Explore.encounter(scope, ws, :current, "1", %{})
    assert fight.label =~ "Tornado Shot"
    assert fight.normal.via_copies > 0
    refute fight.label =~ "Blazing Vortex"
  end

  test "a required utility stays shared without blocking a dedicated setup bow", %{scope: scope} do
    draft = %{ranger(scope, hd(versions()).revision) | style: "ranged", weapon: "bow"}
    draft = %{draft | skills: ["SkillGemIceShot", "SkillGemTimeOfNeed"]}
    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert split = Enum.find(options, &(&1.swap && &1.direction[:copy]))
    assert split.equipment.ids["main1"] == @bow and split.equipment.ids["main2"] != @bow
    assert Enum.any?(split.plan["skills"], &(&1["id"] == "SkillGemTimeOfNeed" and &1["set"] == "all"))
    assert Enum.any?(split.plan["skills"], &(&1["id"] == "SkillGemIceShot" and &1["set"] == "2"))
    assert split.encounter.fight.normal.via_copies > 0

    ws = reopen(scope, split)
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@bow), "main1", :current, "1"})

    assert {:ok, ws} =
             Explore.change(scope, ws, {:save, nil, item(split.equipment.ids["main2"]), "main2", :current, "2"})

    assert {:ok, %{fight: %{metric: :projectiles} = swap}} = Explore.encounter(scope, ws, :current, "1", %{})
    assert swap.normal.via_copies > 0
  end

  test "a dedicated first set can hand off to a skill shared by the other two sets", %{scope: scope} do
    {:ok, draft} = Draft.open(scope, "Duelist")

    draft = %{
      draft
      | ascendancy: "Duelist1",
        style: "ranged",
        weapon: "bow",
        pins: %{"50042" => true},
        skills: ["SkillGemIceShot"]
    }

    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert split = Enum.find(options, &(&1.swap && &1.direction[:copy]))
    ws = reopen(scope, split)

    plan =
      Map.update!(ws.plan, "skills", fn rows ->
        Enum.map(rows, fn
          %{"id" => "SkillGemIceShot"} = shot -> %{shot | "set" => "23"}
          skill -> skill
        end)
      end)

    assert {:ok, _} = Builds.save(scope, plan)
    assert {:ok, ws} = Explore.open(scope, plan["id"])
    assert {:ok, guide} = Explore.progression(scope, ws, :current)

    for %{snapshot: stage} <- guide.stages do
      assert stage["notes"] =~ "Use Set II for damage. Place Blazing Vortex on Set I"
      refute stage["gear"]["main1"]
      refute Enum.any?(stage["skills"], &(&1["id"] == "SkillGemSpark"))
    end

    assert Enum.any?(List.last(guide.stages).snapshot["skills"], &(&1["id"] == "SkillGemIceShot" and &1["set"] == "2"))
    view = YapWeb.ExploreLive.Progression.View.stage(ws.plan, guide, 0, %{}, 0)
    assert view.references["Blazing Vortex"] =~ "Fire a skyward shot"

    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@bow), "main1", :current, "1"})
    refute match?({:ok, %{fight: %{metric: :projectiles}}}, Explore.encounter(scope, ws, :current, "1", %{}))

    assert {:ok, ws} =
             Explore.change(scope, ws, {:save, nil, item(split.equipment.ids["main2"]), "main2", :current, "2"})

    assert {:ok, %{fight: %{metric: :projectiles} = swap}} = Explore.encounter(scope, ws, :current, "1", %{})
    assert swap.label =~ "Set I → Blazing Vortex → Set II"
    assert swap.normal.via_copies > 0
  end

  test "a lost setup bow leaves the independent receiver on the second set", %{scope: scope} do
    draft = %{ranger(scope, hd(versions()).revision) | style: "ranged", weapon: "bow"}

    for {unit, attack, partner} <- [
          {:rod_burst, "SkillGemLightningArrow", "SkillGemLightningRod"},
          {:cloud_blast, "SkillGemGasArrow", "SkillGemDetonatingArrow"}
        ] do
      assert {:ok, %{choices: options}} = initial_search(scope, %{draft | skills: [attack]})
      assert choice = Enum.find(options, &(&1.swap && get_in(&1.encounter, [:fight, :normal, :unit]) == unit))
      assert choice.equipment.ids["main1"] == @bow and choice.equipment.ids["main2"] != @bow
      [setup, switched, last] = choice.sequence.steps
      assert setup.name == "Blazing Vortex" and setup.instruction =~ "Set I"
      assert switched.instruction =~ "Switch to Set II"
      expected = if unit == :rod_burst, do: [partner, attack], else: [attack, partner]
      assert [switched.skill, last.skill] == expected
      assert choice.plan["notes"] =~ "2. #{switched.name} · Switch to Set II"

      for key <- [attack, partner] do
        assert Enum.any?(choice.plan["skills"], &(&1["id"] == key and &1["set"] == "2"))
      end

      for scenario <- ["packs", "boss"] do
        fight = replay(scope, choice, %{"scenario" => scenario})
        assert fight.normal.via_copies > 0
        assert fight.conservative.via_copies == 0
        assert fight.conservative.count > 0
        assert replay(scope, choice, %{"scenario" => scenario}, "2").normal == fight.normal
      end

      ws = reopen(scope, choice)
      assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@bow), "main1", :current, "1"})
      assert {:ok, before} = Explore.encounter(scope, ws, :current, "1", %{})
      refute match?(%{fight: %{metric: :projectiles}}, before)

      assert {:ok, ws} =
               Explore.change(scope, ws, {:save, nil, item(choice.equipment.ids["main2"]), "main2", :current, "2"})

      assert {:ok, %{fight: %{metric: :projectiles} = swap}} = Explore.encounter(scope, ws, :current, "1", %{})
      assert swap.label =~ "Set I → Blazing Vortex → Set II"
      assert swap.normal.unit == unit and swap.normal.via_copies > 0
      assert swap.other.normal.via_copies > 0 and swap.conservative.via_copies == 0
      assert {:ok, %{fight: %{metric: :projectiles} = direct}} = Explore.encounter(scope, ws, :current, "2", %{})
      assert direct.normal.unit == unit and direct.normal.via_copies == 0
      refute Map.has_key?(direct.assumptions, :swap_ms)
    end
  end

  test "a target bow becomes a real grant only when equipped, even after saving", %{scope: scope} do
    draft = %{ranger(scope, hd(versions()).revision) | style: "ranged", weapon: "bow", skills: ["SkillGemIceShot"]}
    {:ok, %{choices: choices}} = initial_search(scope, draft)
    assert choice = Enum.find(choices, &(is_nil(&1.swap) and &1.equipment.ids["main1"] == @bow))
    assert choice.encounter.fight.normal.shards == 7 * choice.encounter.fight.normal.contacts
    ws = reopen(scope, choice)
    assert {:ok, before} = Explore.encounter(scope, ws, :current, "1", %{})
    refute match?(%{fight: %{metric: :projectiles}}, before)
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@bow), "main1", :current, "1"})
    params = %{"field_count" => "3", "relays" => "2", "copy_contacts" => "20"}
    assert {:ok, %{fight: %{metric: :projectiles, normal: run}}} = Explore.encounter(scope, ws, :current, "1", params)
    assert run.relays > 0 and run.contacts == run.emitted - run.relays
    assert run.shards == 7 * run.contacts
  end
end
