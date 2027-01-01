defmodule Yap.Explore.GloryPlanTest do
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.Calculations.Fight
  alias Yap.Calculations.Mechanics.Index
  alias Yap.Explore
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft

  import Yap.ExploreFixtures, only: [initial_search: 2, item: 1, workspace: 1]
  import Yap.MechanicsFixtures, only: [versions: 0]
  import Yap.UsersFixtures

  defp duelist(scope, revision) do
    {:ok, draft} = Draft.open(scope, "Duelist", revision)
    %{draft | ascendancy: "Duelist1"}
  end

  defp replay(scope, choice, params) do
    assert {:ok, %{fight: %{metric: :glory} = fight}} = CharacterPlan.encounter(scope, choice, params)
    fight
  end

  test "an attack supplies two independent events and can unlock an optional disc on both releases" do
    scope = user_scope_fixture()

    for v <- versions() do
      {:ok, ctx} = Draft.load(scope, duelist(scope, v.revision))
      index = Index.load(ctx)
      assert index.changed == []
      goals = [:charged_bolts, :attached_disk, :stun_disk]
      assert [[builder, buff, sand, grant]] = Index.paths(index, goals)
      assert builder.source == {:skill, "SkillGemChargedSlash"}
      assert buff.source == {:skill, "SkillGemShockAndAwe"}
      assert sand.source == {:skill, "SkillGemSandblast"}
      assert grant.source == {:ascendancy, "30726"}
      assert grant.modifies.choice == "52303"
      assert Index.paths(index, goals, excluded: [builder.source]) == []
      assert Index.paths(index, goals, blocked: [:stunning_hit]) == []
      assert Index.paths(index, goals, blocked: [:melee_shock]) == []
      blocked = Index.prevented(index, [{:unique, "unique:307"}])
      assert Index.paths(index, :stun_disk, blocked: blocked) == []
      assert [[slash, ^buff, ^sand]] = Index.paths(index, [:charged_bolts, :attached_disk], blocked: blocked)
      assert slash.source == builder.source and :stunning_hit not in slash.produces

      for target <- [:charged_bolts, :attached_disk] do
        goals = [target, :no_immobilise]
        forward = Index.paths(index, goals)
        backwards = Index.paths(index, Enum.reverse(goals))
        assert forward != []
        assert Enum.map(forward, &Enum.sort/1) == Enum.map(backwards, &Enum.sort/1)
        for path <- forward, step <- path, do: refute(:stunning_hit in step.produces)
      end

      assert Index.paths(index, [:stun_disk, :no_immobilise]) == []
      assert Index.paths(index, [:no_immobilise, :stun_disk]) == []
      assert slash in Index.extensions(index, [sand], blocked: blocked)
      poison = Index.prevented(index, unique: "unique:97")
      assert Index.paths(index, :charged_bolts, blocked: poison) == []
      assert Index.paths(index, :attached_disk, blocked: poison) != []
      isolated = Index.paths(index, :attached_disk, blocked: [:stunning_hit, :melee_shock, :frenzy_charges])
      assert Enum.any?(isolated, fn [opener, _] -> opener.source == builder.source end)
      assert Enum.all?(isolated, fn [opener, _] -> opener.produces == [:attack_glory] end)
      others = Index.paths(index, :attached_disk, excluded: [builder.source, grant.source], blocked: [:frenzy_charges])
      assert length(others) > 1
      assert Enum.all?(others, fn [opener, spend] -> :attack_glory in opener.produces and spend == sand end)

      for event <- [:frenzy_disks, :frenzy_strikes] do
        assert [[sword, engage, use, ^sand]] = Index.paths(index, [event, :attached_disk])
        assert :off_hand in sword.conditions and sword.source == {:unique, "unique:466"}
        assert engage.source == {:skill, "SkillGemEngage"}
        assert use.consumes == [:frenzy_charges]
        assert Index.paths(index, event, excluded: [sword.source]) == []
        assert Index.paths(index, event, blocked: [:frenzy_charges]) == []

        for key <- ~w(25520 33979) do
          assert Index.paths(index, event, blocked: Index.prevented(index, passive: key)) == []
        end
      end

      assert Index.paths(index, [:frenzy_strikes, :frenzy_disks]) == []
    end
  end

  test "a charge-dependent attack needs a repeated hit, the active off hand and its own payment" do
    scope = user_scope_fixture()
    draft = %{duelist(scope, hd(versions()).revision) | style: "melee", weapon: "sword", skills: ["SkillGemEviscerate"]}
    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert choice = Enum.find(options, &(get_in(&1.direction, [:glory, :charge, :event]) == :frenzy_strikes))
    refute Enum.any?(options, &(&1.direction.skills == draft.skills))
    assert choice.equipment.ids["off1"] == "unique:466"
    assert {:ok, %{choices: [], issues: issues}} = initial_search(scope, %{draft | mana: 1, recovery: 0})

    assert Enum.any?(issues, fn
             %{reason: {:blocked, reason}} -> reason =~ "Engage" and reason =~ "Mana"
             _ -> false
           end)

    assert choice.plan["notes"] =~ "Parried"
    refute choice.plan["notes"] =~ "Check how to gain the required charges"
    assert %{normal: run, conservative: missed} = choice.encounter.fight
    assert run.sandblast.first_wait > 0
    assert run.sandblast.first + run.sandblast.duration <= 30_000
    assert run.frenzy.spent > 0 and run.frenzy.spent <= run.frenzy.earned
    assert run.frenzy.strikes > 0 and run.frenzy.strikes <= run.frenzy.spent * 3
    without_strikes = put_in(choice.encounter.fight.normal.frenzy.strikes, 0)
    refute Fight.preserves?(choice.encounter, without_strikes.encounter)
    assert missed.frenzy.spent == 0 and missed.frenzy.strikes == 0
    assert replay(scope, choice, %{"parried" => "0"}).normal == missed
    assert replay(scope, choice, %{"action_ms" => "3000"}).normal.frenzy.earned == 0

    assert {:ok, id} = CharacterPlan.save(scope, draft, choice, "A second hit")
    assert {:ok, ws} = Explore.open(scope, id)
    assert {:ok, %{stages: [_ | _] = preview}} = CharacterPlan.progression(scope, choice)
    assert {:ok, %{stages: [_ | _] = reopened}} = Explore.progression(scope, ws, :current)

    for %{snapshot: stage} <- preview ++ reopened do
      assert Enum.any?(stage["skills"], &(&1["id"] == "SkillGemEngage"))
      refute Enum.any?(stage["skills"], &(&1["id"] == "SkillGemEviscerate"))
      assert stage["notes"] =~ "Greentusk"
    end

    for stages <- [preview, reopened] do
      assert Enum.any?(List.last(stages).snapshot["skills"], &(&1["id"] == "SkillGemSandblast"))
    end

    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:466"), "main1", :current, "1"})
    assert {:ok, %{fight: %{metric: :glory, normal: %{frenzy: nil}}}} = Explore.encounter(scope, ws, :current, "1", %{})

    assert {:ok, ws} =
             Explore.change(scope, ws, {:save, nil, item(choice.equipment.ids["main1"]), "main1", :current, "1"})

    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:466"), "off1", :current, "1"})
    assert {:ok, %{fight: %{metric: :glory, normal: active}}} = Explore.encounter(scope, ws, :current, "1", %{})
    assert active.frenzy.spent > 0
  end

  test "an excluded Frenzy provider cannot be replaced by an unrelated lead" do
    scope = user_scope_fixture()

    draft = %{
      duelist(scope, hd(versions()).revision)
      | style: "melee",
        weapon: "sword",
        skills: ["SkillGemEngage", "SkillGemEviscerate"]
    }

    {:ok, draft} = Draft.change(scope, draft, {:rule, {:exclude, "unique:466"}})
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(scope, draft)

    for choice <- choices do
      refute hd(choice.direction.skills) == "SkillGemEviscerate"
      assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemEviscerate"))
      refute "unique:466" in Map.values(choice.equipment.ids)
    end
  end

  test "a manual opener cannot make an unaffordable spender a standalone recommendation" do
    scope = user_scope_fixture()

    draft = %{
      duelist(scope, hd(versions()).revision)
      | style: "melee",
        weapon: "sword",
        skills: ~w(SkillGemEngage SkillGemSandblast SkillGemShockAndAwe),
        ascendancy_points: 0,
        support_limit: 1,
        mana: 1,
        recovery: 0
    }

    assert {:ok, %{choices: [], issues: issues}} = initial_search(scope, draft)
    assert Enum.any?(issues, &match?(%{reason: {:blocked, _}}, &1))

    # Engage can now land but cannot fund the entire Glory cycle.
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(scope, %{draft | mana: 120})

    for choice <- choices do
      assert hd(choice.direction.skills) == "SkillGemEngage"
      assert choice.encounter.fight.normal.attacks > 0
      assert draft.skills -- Enum.map(choice.plan["skills"], & &1["id"]) == []
    end
  end

  test "a required utility keeps sword cycles open and stays in the finished sockets" do
    scope = user_scope_fixture()

    draft = %{
      duelist(scope, hd(versions()).revision)
      | style: "melee",
        weapon: "sword",
        skills: ["SkillGemTimeOfNeed"],
        support_limit: 1
    }

    assert {:ok, %{choices: choices}} = initial_search(scope, draft)
    assert choice = Enum.find(choices, &get_in(&1.direction, [:glory, :disk]))
    assert choice.encounter.fight.normal.count > 0
    assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemTimeOfNeed"))
  end

  test "a failed Shock source retries a different owned copy of the same sword" do
    scope = user_scope_fixture()
    ws = workspace(scope)
    # A two-handed sword forces a choice. Charged Slash can legitimately
    # source Lightning from the other hand when using two one-handers.
    sword = "base:Metadata/Items/Weapons/TwoHandWeapons/TwoHandSwords/FourTwoHandSword12"
    chaos = Map.put(item(sword), "damage", %{"chaos" => %{"min" => 500, "max" => 600}})
    physical = Map.put(item(sword), "damage", %{"physical" => %{"min" => 50, "max" => 100}})
    assert {:ok, ws} = Explore.change(scope, ws, {:spare, nil, chaos, "main1", :current, "1"})
    assert {:ok, ws} = Explore.change(scope, ws, {:spare, nil, physical, "main1", :current, "1"})
    {copy, _} = Enum.find(ws.items, fn {_, i} -> i["damage"]["physical"] end)

    draft = %{
      duelist(scope, ws.plan["revision"])
      | style: "melee",
        weapon: "sword",
        skills: ["SkillGemSandblast"],
        use_owned: true
    }

    {:ok, draft} = Draft.change(scope, draft, {:rule, {:require, sword}})
    assert {:ok, %{choices: choices}} = initial_search(scope, draft)
    assert choice = Enum.find(choices, &get_in(&1.direction, [:glory, :storm]))
    assert choice.equipment.copies["main1"] == copy
    assert choice.encounter.fight.normal.bolts > 0
  end

  test "a measured sword can supply the Shock that Engage lacks on its own" do
    scope = user_scope_fixture()
    ws = workspace(scope)
    sword = "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSwords/FourOneHandSword1"
    damage = %{"physical" => %{"min" => 50, "max" => 100}, "lightning" => %{"min" => 1, "max" => 50}}
    measured = Map.put(item(sword), "damage", damage)
    assert {:ok, ws} = Explore.change(scope, ws, {:spare, nil, measured, "main1", :current, "1"})
    [copy] = Map.keys(ws.items)

    draft = %{
      duelist(scope, ws.plan["revision"])
      | style: "melee",
        weapon: "sword",
        skills: ~w(SkillGemEngage SkillGemSandblast SkillGemShockAndAwe),
        support_limit: 2,
        ascendancy_points: 0,
        use_owned: true
    }

    assert {:ok, %{choices: options}} = initial_search(scope, draft)

    charged = &match?(%{glory: %{builder: "SkillGemEngage", storm: "SkillGemShockAndAwe"}}, &1.direction)
    assert choice = Enum.find(options, &(charged.(&1) and is_nil(&1.direction.glory.charge)))

    refute choice.direction.glory[:pin]
    assert choice.equipment.copies["main1"] == copy
    assert choice.encounter.fight.normal.bolts > 0
    assert choice.encounter.fight.normal.sandblast.casts > 0
    refute choice.plan["notes"] =~ "Ready Stance"
    assert replay(scope, choice, %{"shock_every" => "0"}).normal.bolts == 0

    assert {:ok, id} = CharacterPlan.save(scope, draft, choice, "A measured sword")
    assert {:ok, saved} = Explore.open(scope, id)
    assert saved.slots["main1"] == copy
    assert {:ok, %{fight: equipped}} = Explore.encounter(scope, saved, :current, "1", %{})
    assert equipped.normal.bolts == choice.encounter.fight.normal.bolts

    assert {:ok, swapped} = Explore.change(scope, saved, {:save, nil, item(sword), "main1", :current, "1"})
    assert {:ok, %{fight: without}} = Explore.encounter(scope, swapped, :current, "1", %{})
    assert without.normal.bolts == 0 and without.normal.sandblast.casts > 0

    # Even requiring the same base cannot prove its Lightning roll.
    {:ok, required} = Draft.change(scope, draft, {:rule, {:require, sword}})
    assert {:ok, %{choices: [_ | _] = unmeasured}} = initial_search(scope, %{required | use_owned: false})
    refute Enum.any?(unmeasured, charged)
  end

  test "a different payoff spends one charge per three discs while Sandblast is active" do
    scope = user_scope_fixture()

    draft = %{
      duelist(scope, hd(versions()).revision)
      | style: "melee",
        weapon: "sword",
        scenario: :boss,
        skills: ["SkillGemSandblast", "SkillGemSandScour"]
    }

    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert choice = Enum.find(options, &(get_in(&1.direction, [:glory, :charge, :event]) == :frenzy_disks))
    assert %{normal: run, conservative: missed} = choice.encounter.fight
    assert run.frenzy.spent > 0 and run.charge_extension_ms > 0
    assert run.frenzy.disks == run.frenzy.spent * 3
    assert run.frenzy.strikes == 0
    assert missed.frenzy.spent == 0 and missed.charge_extension_ms == 0
  end

  test "only class and Ascendancy discover the paid cycle, retain it on save, and never equip a guide target" do
    scope = user_scope_fixture()

    for v <- versions() do
      draft = duelist(scope, v.revision)
      assert {:ok, %{choices: options}} = CharacterPlan.generate(scope, draft)
      assert choice = Enum.find(options, &get_in(&1.direction, [:glory, :pin]))
      assert choice.budget.ascendancy == 8
      assert choice.plan["allocated"]["30726"] == "52303"
      assert choice.draft.skills == [] and choice.draft.pins == %{} and choice.draft.style == nil
      assert choice.plan["notes"] =~ "Sand of the Dunes"
      refute choice.plan["notes"] =~ "Check how to build Glory"
      assert %{metric: :glory, other: %{scenario: :boss}} = fight = choice.encounter.fight
      refute Fight.quality(choice.encounter)

      for side <- [fight, fight.other] do
        assert side.normal.sandblast.casts > 0 and side.normal.empowerment.casts > 0
        assert side.normal.count > 0 and side.normal.bolts > 0
        assert side.conservative.empowerment.casts == 0
        assert side.conservative.extension_ms == 0
      end

      assert fight.normal.extension_ms > 0
      assert fight.normal.sandblast.first > fight.normal.empowerment.first
      assert replay(scope, choice, %{"scenario" => "boss"}).normal == fight.other.normal
      assert {:ok, id} = CharacterPlan.save(scope, draft, choice, "A new direction")
      assert {:ok, ws} = Explore.open(scope, id)
      assert ws.plan["allocated"] == choice.plan["allocated"]
      assert ws.plan["skills"] == choice.plan["skills"]
      assert ws.slots == %{}
      assert {:ok, before} = Explore.encounter(scope, ws, :current, "1", %{})
      refute match?(%{fight: %{metric: :glory}}, before)

      assert {:ok, ws} =
               Explore.change(scope, ws, {:save, nil, item(choice.equipment.ids["main1"]), "main1", :current, "1"})

      assert {:ok, %{fight: %{metric: :glory, normal: run}}} = Explore.encounter(scope, ws, :current, "1", %{})
      assert run.count > 0 and run.bolts > 0
      assert {:ok, %{fight: with_curse}} = Explore.encounter(scope, ws, :current, "1", %{"open_curse" => "1"})
      assert with_curse.setup == "Elemental Weakness"
      assert with_curse.normal == fight.normal and with_curse.other.normal == fight.other.normal
      assert with_curse.normal.spent != run.spent

      # Keep the same eight-point allocation and change only Formative Years.
      alternate = put_in(ws.plan["allocated"]["30726"], "49529")
      assert {:ok, tree} = Yap.Trees.fetch(v.revision)
      assert {:ok, _} = Yap.Builds.Plan.validate(tree, alternate.plan)
      assert {:ok, %{fight: other}} = Explore.encounter(scope, alternate, :current, "1", %{"open_curse" => "1"})

      for {dunes, arena} <- [{with_curse.normal, other.normal}, {with_curse.other.normal, other.other.normal}] do
        assert arena.extension_ms == 0
        assert arena.count < dunes.count
        assert arena.bolts == dunes.bolts
      end
    end
  end

  test "a costly repeating attack can lose a link without emptying the Knight's other sockets" do
    scope = user_scope_fixture()

    draft = %{
      duelist(scope, hd(versions()).revision)
      | ascendancy: "Duelist2",
        style: "melee",
        weapon: "sword",
        skills: ["SkillGemSandblast", "SkillGemBloodiedBlade"]
    }

    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert choice = Enum.find(options, &(&1.direction[:glory] != nil))
    sockets = Map.new(choice.plan["skills"], &{&1["id"], length(&1["supports"])})
    assert sockets["SkillGemSandblast"] == 5
    assert sockets["SkillGemBloodiedBlade"] in 1..4
    assert choice.encounter.fight.normal.count > 0
    assert {:ok, id} = CharacterPlan.save(scope, draft, choice, "A shorter link")
    assert {:ok, ws} = Explore.open(scope, id)
    assert ws.plan["skills"] == choice.plan["skills"]
  end

  test "an optional curse cannot consume the only affordable slash or prevent a full stance cycle" do
    scope = user_scope_fixture()

    draft = %{
      duelist(scope, hd(versions()).revision)
      | style: "melee",
        weapon: "sword",
        recovery: 0,
        synergy: :charged_slash,
        skills: ["SkillGemChargedSlash"],
        mana: 50
    }

    assert {:ok, %{choices: [slash | _]}} = initial_search(scope, draft)
    assert %{metric: :attack, normal: %{attacks: 1}} = slash.encounter.fight
    assert {:ok, _} = CharacterPlan.save(scope, draft, slash, "One affordable swing")

    both = %{draft | skills: ["SkillGemBloodiedBlade" | draft.skills], mana: 100}
    assert {:ok, %{choices: [ready | _]}} = initial_search(scope, both)
    assert %{metric: :rotation, normal: %{count: 1}} = ready.encounter.fight
  end

  test "a player can isolate a missing Shock, stun, payment or hit without changing the saved plan" do
    scope = user_scope_fixture()
    draft = %{duelist(scope, hd(versions()).revision) | style: "melee", weapon: "sword", skills: ["SkillGemSandblast"]}
    assert {:ok, %{choices: options}} = initial_search(scope, draft)
    assert choice = Enum.find(options, &get_in(&1.direction, [:glory, :pin]))
    refute Enum.any?(options, &(&1.direction.skills == draft.skills))

    # The unpinned tree also selects Sand of the Dunes. It must not
    # use up one of the two comparison slots with the identical result.
    fits = Enum.map(options, &{&1.plan["allocated"], &1.plan["skills"], &1.equipment})
    assert length(Enum.uniq(fits)) >= 3

    links = Map.new(choice.plan["skills"], &{&1["id"], length(&1["supports"])})
    assert links["SkillGemSandblast"] == 5 and links["SkillGemShockAndAwe"] == 5
    storm = Enum.find(choice.plan["skills"], &(&1["id"] == "SkillGemShockAndAwe"))
    refute "SupportGemMartialTempoTwo" in storm["supports"]
    assert links["SkillGemChargedSlash"] in 1..4

    assert Enum.all?(
             ~w(SkillGemElementalWeakness SkillGemTimeOfNeed SkillGemOverwhelmingPresence),
             &Map.has_key?(links, &1)
           )

    run = choice.encounter.fight.normal
    assert run.sandblast.first + run.sandblast.duration <= 30_000

    missed = replay(scope, choice, %{"shock_every" => "0"}).normal
    assert missed.empowerment.casts == 0 and missed.bolts == 0 and missed.count > 0
    fresh = replay(scope, choice, %{"stun_every" => "0"}).normal
    assert fresh.stuns == 0 and fresh.extension_ms == 0 and fresh.bolts > 0
    empty = replay(scope, choice, %{"mana" => "1", "recovery" => "0"}).normal
    assert empty.attacks == 0 and empty.count == 0 and empty.bolts == 0

    boss =
      replay(scope, choice, %{
        "scenario" => "boss",
        "boss_contact" => "0",
        "pack_contacts" => "20",
        "attack_kills" => "10"
      })

    assert boss.normal.hits == 0 and boss.normal.bolts == 0 and boss.normal.count == 0
    refute Map.has_key?(boss.assumptions, :pack_contacts)
    refute Map.has_key?(boss.assumptions, :attack_kills)
    assert replay(scope, choice, %{}).normal == choice.encounter.fight.normal
  end
end
