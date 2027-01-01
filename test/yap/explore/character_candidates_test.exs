defmodule Yap.Explore.CharacterCandidatesTest do
  use Yap.DataCase, async: true, group: :character_search
  alias Yap.{Builds, Calculations, Explore, Trees}
  alias Yap.Builds.Allocation
  alias Yap.Calculations.Interactions.{Context, Pairings}
  alias Yap.Calculations.Mechanics.CombatStats
  alias Yap.Calculations.Synergies.Links
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.{Candidates, Draft, Loadout}
  import Yap.ExploreFixtures, only: [initial_search: 2]
  import Yap.UsersFixtures

  defp start(scope, branch, style, skills, revision \\ nil) do
    {:ok, d} = Draft.open(scope, String.replace(branch, ~r/\d$/, ""), revision)
    {:ok, d} = Draft.change(scope, d, {:settings, %{"ascendancy" => branch, "style" => style}})
    %{d | skills: skills}
  end

  defp combat(ws, ctx, id) do
    {:ok, input} = Calculations.prepare_saved(ws, :current, id)
    rows = Links.active(ws.plan["skills"], id)
    Context.build(input, Calculations.evaluate(input), rows, ctx.gems, scenario: ctx.draft.scenario)
  end

  defp duration(ctx, percent) do
    %{ctx | stats: Map.put(ctx.stats, CombatStats.key(:skill_duration), percent)}
  end

  test "a bow can supply a cloud for a crossbow on a different tree without pooling bonuses" do
    scope = user_scope_fixture()

    for version <- Trees.versions() do
      d = start(scope, "Warrior1", "area", ~w(SkillGemGasArrow SkillGemExplosiveShot), version.revision)
      parent = self()
      ref = make_ref()

      track = fn report, _ ->
        if report.attempts > 0, do: send(parent, {:challenged, ref})
      end

      assert {:ok, result} = CharacterPlan.search(scope, d, :latest, 2, track)
      assert_received {:challenged, ^ref}
      assert Enum.all?(result.choices, & &1.swap)
      assert [choice | _] = result.choices
      assert choice.swap.proof.status == :conditional
      assert choice.swap.proof.trigger == "cloud"
      assert %{metric: :follow_up, normal: normal} = choice.encounter.fight
      assert choice.swap.encounter.fight == choice.encounter.fight
      assert normal.first_ms == 1500
      assert normal.count > 1
      assert normal.spent.mana > 1000

      for set <- ~w(1 2) do
        assert {:ok, %{fight: %{normal: slower}}} = CharacterPlan.encounter(scope, choice, %{"swap_ms" => "5000"}, set)
        assert slower.first_ms == 6000
        assert slower.count < normal.count
      end

      assert choice.plan["notes"] =~ "survives the swap"
      assert choice.plan["gear"]["main1"]["item"] =~ "/Bows/"
      assert choice.plan["gear"]["main2"]["item"] =~ "/Crossbows/"

      assert [
               %{"id" => "SkillGemGasArrow", "set" => "1"},
               %{"id" => "SkillGemExplosiveShot", "set" => "2"},
               %{"id" => "SkillGemTimeOfNeed", "set" => "all"}
             ] =
               choice.plan["skills"]

      assert {:ok, ctx} = Draft.load(scope, d)
      %{"1" => left, "2" => right} = choice.plan["sets"]
      assert left != right and map_size(left) > 0 and map_size(right) > 0
      assert choice.budget.ascendancy == 8

      for tree <- [left, right] do
        refute Enum.any?(Map.keys(tree), &is_map_key(choice.plan["allocated"], &1))
        assert Allocation.set_cost(ctx.tree, tree) <= d.campaign
        assert choice.budget.passive + Allocation.set_cost(ctx.tree, tree) <= choice.budget.limit
      end

      ctx = Map.put(ctx, :inventory, Draft.preview_inventory(scope, d))
      workspace = Loadout.workspace(ctx, choice.plan, choice.equipment)
      first = combat(workspace, ctx, "1")
      second = combat(workspace, ctx, "2")
      pair = choice.direction.pair

      assert Map.keys(first.input.passives) |> Enum.sort() ==
               Map.keys(Map.merge(choice.plan["allocated"], left)) |> Enum.sort()

      assert Map.keys(second.input.passives) |> Enum.sort() ==
               Map.keys(Map.merge(choice.plan["allocated"], right)) |> Enum.sort()

      assert {:ok, proof} = Pairings.handoff(first, second, pair)
      assert proof == choice.swap.proof
      assert {:ok, ^proof} = Pairings.handoff(first, duration(second, 500), pair)
      assert {:ok, base} = Pairings.handoff(duration(first, 0), second, pair)
      assert {:ok, longer} = Pairings.handoff(duration(first, 100), second, pair)
      assert longer.window_ms == 2 * base.window_ms
      assert {:error, _} = Pairings.handoff(duration(first, -100), second, pair)
      assert {:error, _} = Pairings.handoff(first, first, pair)
      refute Enum.any?(Pairings.find(first) ++ Pairings.find(second), &(elem(&1, 0) == pair))
      assert {:error, :stale} = CharacterPlan.save(scope, d, put_in(choice.plan["sets"]["2"], left), "Tampered")
      assert {:ok, id} = CharacterPlan.save(scope, d, choice, "Two weapons")
      assert {:ok, ws} = Explore.open(scope, id)
      for field <- ~w(allocated sets skills gear), do: assert(ws.plan[field] == choice.plan[field])
      assert ws.slots == %{} and ws.items == %{}
      assert Builds.load(scope, id)["notes"] =~ "Set II"
    end
  end

  test "required weapons and the campaign allowance cannot be evaded by switching sets" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemGasArrow SkillGemExplosiveShot))

    for draft <- [%{d | weapon: "bow"}, %{d | weapon: "crossbow"}, %{d | campaign: 0}] do
      assert {:ok, %{choices: []}} = initial_search(scope, draft)
    end
  end

  test "a conversion on the chosen Ascendancy can pay for a split without campaign points" do
    scope = user_scope_fixture()

    for {branch, key} <- [{"Mercenary2", "8272"}, {"Duelist1", "50042"}] do
      d = %{start(scope, branch, "ranged", ~w(SkillGemGasArrow SkillGemExplosiveShot)) | campaign: 0}
      assert {:ok, %{choices: [c | _]}} = initial_search(scope, d)
      assert c.plan["allocated"][key]
      assert Enum.any?(c.branches, &(&1.key == key and &1.verified))

      for spent <- Map.values(c.swap.spent) do
        assert spent > 0 and spent <= c.budget.set_limit
        assert spent + c.budget.passive <= c.budget.limit
      end

      assert {:ok, _} = CharacterPlan.save(scope, d, c, "Conversion")
    end
  end

  test "a required third skill follows its own compatible weapon or reservation" do
    scope = user_scope_fixture()

    for {key, set} <- [{"SkillGemBlink", "all"}, {"SkillGemLightningArrow", "1"}, {"SkillGemExplosiveGrenade", "2"}] do
      d = start(scope, "Mercenary1", "ranged", ["SkillGemGasArrow", "SkillGemExplosiveShot", key])
      assert {:ok, %{choices: [choice | _]}} = initial_search(scope, d)
      assert choice.swap
      rows = Map.new(choice.plan["skills"], &{&1["id"], &1["set"]})
      expected = %{"SkillGemGasArrow" => "1", "SkillGemExplosiveShot" => "2", key => set}

      if key == "SkillGemBlink" do
        assert rows == expected
      else
        assert rows == Map.put(expected, "SkillGemTimeOfNeed", "all")
      end
    end
  end

  defp opportunity?(nil, _), do: false

  defp opportunity?(encounter, event) do
    Enum.any?(encounter.results, &match?(%{facts: %{opportunity: true, pair: %{event: ^event}}}, &1))
  end

  test "supplying a projectile and a Skeleton still leaves room for a required Ascendancy spell" do
    scope = user_scope_fixture()
    skills = ~w(SkillGemToxicDomain SkillGemSkeletalCleric SkillGemDespair)

    for {asc, grant} <- [{"Sorceress1", "12882"}, {"Druid1", "37782"}] do
      d = start(scope, asc, "hybrid", skills)
      d = %{d | weapon: "bow", grant: grant}
      assert {:ok, %{choices: [first | _] = choices}} = initial_search(scope, d)

      for c <- choices do
        assert c.budget.ascendancy == 8
        assert Enum.any?(c.branches, &(&1.key == grant and &1.verified))
        assert skills -- Enum.map(c.plan["skills"], & &1["id"]) == []
        assert opportunity?(c.encounter, :toxic_bloom)
        assert opportunity?(c.encounter, :reviving_skeleton)
      end

      assert {:ok, _} = CharacterPlan.save(scope, d, first, "A spell and a bow")
    end
  end

  test "an explicit Ice Nova focus can supply a required Fire Spell without changing the focus" do
    scope = user_scope_fixture()
    d = start(scope, "Witch2", "caster", ~w(SkillGemRagingSpirits))
    d = %{d | weapon: "wand", synergy: :ice_nova}
    assert {:ok, %{choices: [first | _] = choices}} = initial_search(scope, d)

    for c <- choices do
      assert c.sequence.topic == :ice_nova
      assert Enum.any?(c.plan["skills"], &(&1["id"] == "SkillGemIceNova"))
      assert opportunity?(c.encounter, :raging_spirits)
    end

    assert {:ok, ctx} = Draft.load(scope, d)
    directions = YapWeb.CharacterLive.Options.directions(ctx, choices)
    {groups, versions, _} = YapWeb.CharacterLive.Options.groups(directions, 0)
    assert length(groups) == 2
    assert length(versions) in 2..4
    assert Enum.uniq_by(versions, & &1.label) == versions
    assert Enum.all?(versions, &(&1.label in &1.skills))

    assert {:ok, _} = CharacterPlan.save(scope, d, first, "Cold and Fire")
  end

  test "an explicit focus surveys combinations across sequences without returning every possible partner" do
    scope = user_scope_fixture()
    d = start(scope, "Witch2", "caster", ~w(SkillGemToxicDomain SkillGemRagingSpirits SkillGemSkeletalCleric))
    d = %{d | synergy: :ice_nova}
    assert {:ok, %{choices: choices}} = initial_search(scope, d)

    assert length(choices) in 2..8
    assert MapSet.new(choices, & &1.direction.sequence) == MapSet.new([{:ice_nova, :nova}, {:ice_nova, :frostbolt}])

    for choice <- choices, event <- [:raging_spirits, :reviving_skeleton, :toxic_bloom] do
      assert opportunity?(choice.encounter, event)
    end
  end

  test "three interactions can supply their own opening attack or use a separate melee action" do
    alias Yap.Explore.CharacterPlan.{Directions, Partnerships}

    scope = user_scope_fixture()
    skills = ~w(SkillGemToxicDomain SkillGemRagingSpirits SkillGemSkeletalCleric)
    d = start(scope, "Huntress3", "area", skills)
    d = %{d | ritual_unlocked: true}

    # Check every eligible opener before item expansion and ranking.
    # Extra solo attacks would multiply every complete setup again.
    {:ok, ctx} = Draft.load(scope, d)

    ctx =
      Map.merge(ctx, %{
        grants: Calculations.Grants.options(ctx),
        sources: %{items: %{}, passives: %{}},
        equipment_plans: []
      })

    pairs = Partnerships.suggestions(ctx, fn _, _ -> %{} end)
    directions = Directions.candidates(ctx)
    assert pairs != []
    assert Enum.all?(directions, &match?(%{pair: %{event: :toxic_bloom}}, &1))
    assert MapSet.new(directions, & &1.pair) == MapSet.new(pairs, & &1.pair)

    for style <- ~w(area melee) do
      draft = %{d | style: style}
      assert {:ok, %{choices: [c | _]}} = initial_search(scope, draft)
      assert c.budget.ascendancy == 8
      for event <- [:toxic_bloom, :raging_spirits, :reviving_skeleton], do: assert(opportunity?(c.encounter, event))

      if style == "melee" do
        assert %{metric: :attack, normal: %{count: 0}, reservation: budget} = c.encounter.fight
        assert budget.missing > 0
        assert {:ok, funded} = CharacterPlan.encounter(scope, c, %{"spirit" => to_string(budget.spent)})
        assert funded.fight.normal.count > 0
      end

      assert {:ok, _} = CharacterPlan.save(scope, draft, c, "Three interactions")
    end
  end

  test "an added Fire Spell keeps the original Mirage and Dreamer's Wrath chains intact" do
    scope = user_scope_fixture()

    for {branch, style, attack, grant, weapon, topic} <- [
          {"Ranger1", "ranged", "SkillGemIceShot", "5817", "bow", :mirage},
          {"Monk3", "hybrid", "SkillGemWhirlingBlades", "34817", "dagger", :decay}
        ] do
      d = start(scope, branch, style, [attack, "SkillGemRagingSpirits"])
      d = %{d | grant: grant, weapon: weapon}
      assert {:ok, %{choices: [c | _] = choices}} = initial_search(scope, d)
      assert c.sequence.topic == topic
      assert opportunity?(c.encounter, :raging_spirits)

      if topic == :decay do
        assert Enum.any?(choices, &("SkillGemBladeVortex" in &1.direction.skills))
      end

      assert {:ok, _} = CharacterPlan.save(scope, d, c, "Chain and Spirits")
    end
  end

  test "adding a Fire Spell still verifies the specific slam, support and totem" do
    scope = user_scope_fixture()
    d = start(scope, "Warrior1", "melee", ~w(SkillGemSuperchargedSlam SkillGemRagingSpirits))
    d = %{d | weapon: "mace"}
    assert {:ok, %{choices: [c | _]}} = initial_search(scope, d)
    assert c.direction.discovery.effect == :ground_eruption
    assert opportunity?(c.encounter, :raging_spirits)
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "Slam and Spirits")
  end

  test "a reservation required on both sets brings compatible supporting actions to a split plan" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemGasArrow SkillGemExplosiveShot SkillGemSacrifice))
    assert {:ok, %{choices: [c | _]}} = initial_search(scope, d)
    assert c.swap
    assert Enum.any?(c.plan["skills"], &match?(%{"id" => "SkillGemSacrifice", "set" => "all"}, &1))
    assert opportunity?(c.encounter, :sacrificed_skeleton)
    assert opportunity?(c.swap.encounter, :sacrificed_skeleton)
    assert {:ok, id} = CharacterPlan.save(scope, d, c, "Sacrifice")
    assert {:ok, ws} = Explore.open(scope, id)
    assert ws.plan["skills"] == c.plan["skills"]
  end

  test "a new character can separate incompatible required weapons even when two skills already match" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemToxicDomain SkillGemLightningArrow SkillGemExplosiveShot))
    assert {:ok, %{choices: [c | _]}} = initial_search(scope, d)
    assert c.swap
    assert opportunity?(c.encounter, :toxic_bloom)
    assert Enum.all?(d.skills, fn key -> Enum.any?(c.plan["skills"], &(&1["id"] == key)) end)
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "Bow and crossbow")
  end

  test "a mandatory bow attack can find its own producer alongside a required crossbow attack" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemMagneticSalvo SkillGemExplosiveShot))
    assert {:ok, %{choices: [c | _]}} = initial_search(scope, d)
    assert c.swap
    sets = Map.new(c.plan["skills"], &{&1["id"], &1["set"]})
    assert sets["SkillGemLightningRod"] == sets["SkillGemMagneticSalvo"]
    assert sets["SkillGemMagneticSalvo"] != sets["SkillGemExplosiveShot"]
    assert opportunity?(c.encounter, :lingering_arrow)
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "Split arrows")
  end

  test "splitting a Knight preserves eight player pins plus the Squire and Trusted Kinship" do
    scope = user_scope_fixture()
    d = start(scope, "Duelist2", "ranged", ~w(SkillGemGasArrow SkillGemExplosiveShot SkillGemWolfPack))
    pins = Map.new(~w(59779 59915 11311 2455 97 14254 38057 48588), &{&1, true})
    d = %{d | squire_skill: "SkillGemRollingSlam", pins: pins}
    assert {:ok, %{choices: [c | _]}} = initial_search(scope, d)
    assert c.swap
    assert c.budget.ascendancy == 8
    assert {:ok, id} = CharacterPlan.save(scope, d, c, "Companions and two weapons")
    assert {:ok, ws} = Explore.open(scope, id)
    assert (Map.keys(pins) ++ ~w(52006 41861)) -- Map.keys(ws.plan["allocated"]) == []
    assert c.plan["sets"] == ws.plan["sets"]
  end

  test "a third reservation fits either weapon but follows the spell that activates it" do
    scope = user_scope_fixture()
    d = start(scope, "Witch2", "caster", ~w(SkillGemOrbOfStorms SkillGemEmberFusillade SkillGemRagingSpirits))
    assert {:ok, result} = initial_search(scope, d)
    assert c = Enum.find(result.choices, & &1.swap)

    assert Map.new(c.plan["skills"], &{&1["id"], &1["set"]}) == %{
             "SkillGemOrbOfStorms" => "1",
             "SkillGemEmberFusillade" => "2",
             "SkillGemRagingSpirits" => "2",
             "SkillGemTimeOfNeed" => "all"
           }

    refute opportunity?(c.encounter, :raging_spirits)
    assert opportunity?(c.swap.encounter, :raging_spirits)
    assert {:ok, id} = CharacterPlan.save(scope, d, c, "A different trigger on each set")
    assert {:ok, ws} = Explore.open(scope, id)
    assert {:ok, ctx} = Draft.load(scope, d)

    for set <- ~w(1 2) do
      state = combat(ws, ctx, set)
      pairs = Pairings.find(state)
      assert Enum.any?(pairs, &match?({%{event: :raging_spirits}, {:ok, _}}, &1)) == (set == "2")
    end
  end

  test "required skills can need several independent partners" do
    scope = user_scope_fixture()

    for {branch, style, skills, events} <- [
          {"Witch1", "summons", ~w(SkillGemSkeletalCleric SkillGemRagingSpirits),
           [:raging_spirits, :reviving_skeleton]},
          {"Witch2", "caster", ~w(SkillGemFrostbolt SkillGemIceNova SkillGemRagingSpirits), [:raging_spirits]},
          {"Witch2", "caster", ~w(SkillGemFireball SkillGemRagingSpirits SkillGemSkeletalSniper), [:raging_spirits]}
        ] do
      d = start(scope, branch, style, skills)
      d = if style == "caster", do: %{d | weapon: "wand"}, else: d
      assert {:ok, %{choices: [c | _] = choices}} = initial_search(scope, d)

      for choice <- choices do
        assert skills -- Enum.map(choice.plan["skills"], & &1["id"]) == []
        for event <- events, do: assert(opportunity?(choice.encounter, event))
      end

      assert {:ok, id} = CharacterPlan.save(scope, d, c, "Partner search")
      assert {:ok, ws} = Explore.open(scope, id)
      assert ws.plan["skills"] == c.plan["skills"]
    end
  end

  for {branch, style, weapon, skills, metric, unit} <- [
        {"Duelist1", "melee", "sword", ~w(SkillGemChargedSlash SkillGemSandblast SkillGemTrinity), :glory, :disc_pulse},
        {"Ranger1", "ranged", "bow", ~w(SkillGemGasArrow SkillGemDetonatingArrow SkillGemTrinity), :projectiles,
         :cloud_blast}
      ] do
    test "Auto keeps the required #{metric} interaction conditional on funding Trinity" do
      scope = user_scope_fixture()
      draft = start(scope, unquote(branch), unquote(style), unquote(skills))
      draft = %{draft | weapon: unquote(weapon)}
      assert {:ok, %{choices: options}} = initial_search(scope, draft)

      assert choice =
               Enum.find(options, fn c ->
                 is_nil(c.swap) and
                   match?(%{metric: unquote(metric), normal: %{unit: unquote(unit)}}, get_in(c.encounter, [:fight]))
               end)

      assert %{normal: %{count: 0}, reservation: %{missing: 40, spent: 100}} = choice.encounter.fight
      assert {:ok, funded} = CharacterPlan.encounter(scope, choice, %{"spirit" => "100"})
      assert funded.fight.normal.count > 0
      assert {:ok, dry} = CharacterPlan.encounter(scope, choice, %{"spirit" => "100", "mana" => "1", "recovery" => "0"})
      assert dry.fight.normal.count == 0
    end
  end

  test "a secondary Sacrifice supplies the corpse for Detonate Dead on a lone boss" do
    scope = user_scope_fixture()
    d = start(scope, "Witch2", "caster", ~w(SkillGemSacrifice SkillGemDetonateDead SkillGemSkeletalSniper))
    d = %{d | synergy: :ice_nova, scenario: :boss}
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(scope, d)

    for c <- choices do
      assert c.plan["notes"] =~ "living Skeleton in place of a corpse"
      refute c.plan["notes"] =~ "Defeat an enemy first to create a corpse"
      assert %{normal: %{count: 0}, reservation: budget} = c.encounter.fight
      assert budget.missing > 0
      assert {:ok, funded} = CharacterPlan.encounter(scope, c, %{"spirit" => to_string(budget.spent)})
      assert funded.fight.normal.count > 0
    end

    # Auto may preview an unmet reservation. It cannot waive an entered
    # limit or hide a second payment failure behind the Spirit warning.
    for {draft, pool} <- [{%{d | spirit: 60}, "Spirit"}, {%{d | mana: 1, recovery: 0}, "Mana"}] do
      assert {:ok, %{choices: [], issues: [_ | _] = issues}} = initial_search(scope, draft)
      assert Enum.all?(issues, fn %{reason: {:blocked, reason}} -> reason =~ pool end)
    end
  end

  test "a hybrid focus can supply a second role for a required spell" do
    scope = user_scope_fixture()
    d = start(scope, "Druid1", "hybrid", ["SkillGemBoneCage"])
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(scope, %{d | weapon: "wand"})

    for c <- choices do
      ids = Enum.map(c.plan["skills"], & &1["id"])
      assert "SkillGemBoneCage" in ids
      assert length(ids) > 1
    end
  end

  test "a conditional spell cannot be the only way to start a boss fight" do
    scope = user_scope_fixture()
    d = start(scope, "Witch2", "caster", [])
    d = %{d | weapon: "wand", scenario: :boss}

    for {skill, need} <- [
          {"SkillGemHexblast", "curse"},
          {"SkillGemIncinerate", "Mana"},
          {"SkillGemLightningWarp", "Cullable"}
        ] do
      assert {:ok, %{choices: [], issues: issues}} = initial_search(scope, %{d | skills: [skill]})

      assert Enum.any?(issues, fn
               %{reason: {:blocked, message}} -> message =~ need
               _ -> false
             end)
    end

    assert {:ok, %{choices: [_ | _]}} =
             initial_search(scope, %{d | skills: ~w(SkillGemLightningWarp SkillGemBallLightning)})
  end

  test "a utility or a Squire weapon does not replace the search for player actions" do
    scope = user_scope_fixture()
    d = start(scope, "Druid1", "hybrid", ~w(SkillGemBlink))
    assert {:ok, %{choices: choices}} = initial_search(scope, %{d | weapon: "bow"})
    assert c = Enum.find(choices, &match?(%{topic: :flame_wall}, &1.sequence))
    assert Enum.any?(c.plan["skills"], &match?(%{"id" => "SkillGemBlink", "set" => "all"}, &1))

    d = %{start(scope, "Duelist2", "summons", ~w(SkillGemRagingSpirits)) | squire_skill: "SkillGemWhirlingAssault"}
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(scope, d)

    for choice <- choices do
      assert choice.squire.attack == d.squire_skill
      assert choice.plan["allocated"]["52006"]
      assert opportunity?(choice.encounter, :raging_spirits)
    end
  end

  test "a Fire Infusion must be possible before switching to consume it" do
    scope = user_scope_fixture()
    d = %{start(scope, "Witch2", "caster", ~w(SkillGemLivingBombPlayer SkillGemComet)) | scenario: :boss}
    assert {:ok, result} = initial_search(scope, d)
    assert c = Enum.find(result.choices, & &1.swap)
    assert c.plan["notes"] =~ "uninfused Comet on Set I"
    assert {:ok, ctx} = Draft.load(scope, d)
    ctx = Map.put(ctx, :inventory, Draft.preview_inventory(scope, d))
    ws = Loadout.workspace(ctx, c.plan, c.equipment)
    first = combat(ws, ctx, "1")
    second = combat(ws, ctx, "2")
    assert {:ok, _} = Pairings.handoff(first, second, c.direction.pair)
    first = %{first | skills: Map.reject(first.skills, fn {_, row} -> row.key == "SkillGemComet" end)}
    assert {:error, reason} = Pairings.handoff(first, second, c.direction.pair)
    assert reason =~ "uninfused hit"
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "Hit the seed")
  end

  test "an Ascendancy can be justified on Set II alone and conversion changes its priorities" do
    scope = user_scope_fixture()
    oracle = start(scope, "Druid1", "caster", ~w(SkillGemFrostBomb SkillGemFrostDarts))
    assert {:ok, result} = initial_search(scope, %{oracle | pins: %{"37782" => true}})
    assert c = Enum.find(result.choices, & &1.swap)
    assert Enum.any?(c.branches, &(&1.key == "37782" and &1.verified and &1.reason =~ "Set II"))

    mage = start(scope, "Witch2", "caster", ~w(SkillGemOrbOfStorms SkillGemEmberFusillade))
    assert {:ok, result} = initial_search(scope, %{mage | pins: %{"42680" => true}})
    assert c = Enum.find(result.choices, & &1.swap)
    refute Map.has_key?(c.swap.measures["2"].benefits, :fire_damage)
  end

  test "a full socket count across both sets agrees with reopening the encounter" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemGasArrow SkillGemExplosiveShot))
    assert {:ok, %{choices: [c | _]}} = initial_search(scope, %{d | pins: %{"32976" => true}})
    assert {:ok, refreshed} = CharacterPlan.encounter(scope, c, %{}, "1")
    gems = fn e -> Enum.find(e.results, &(&1.key == :gems)) end
    assert gems.(refreshed)
    assert gems.(c.encounter) == gems.(refreshed)
  end

  test "a switched Detonator pays the channel after the grenade fuse and protects both set scores" do
    scope = user_scope_fixture()
    d = start(scope, "Ranger1", "ranged", ~w(SkillGemGasGrenade SkillGemDetonatingArrow))
    d = %{d | weights: %{attack_speed: 8, attack_damage: 8}, target_armour: 1800}
    assert {:ok, result} = CharacterPlan.search(scope, d, :latest, 5, fn _, _ -> :ok end)
    assert split = Enum.find(result.choices, & &1.swap)
    assert %{fight: %{metric: :follow_up} = fight} = split.swap.encounter
    assert fight.normal.count > 0
    assert fight == split.encounter.fight
    assert fight.assumptions.detonation_ms == 1000
    refute Yap.Calculations.Fight.quality(split.encounter)
    assert CharacterPlan.Swaps.preserves?(split, split)
    refute CharacterPlan.Swaps.preserves?(split, update_in(split.swap.measures["2"].score, &(&1 - 1)))
  end

  test "long default names keep the distinguishing weapon swap" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemGasGrenade SkillGemExplosiveShot))
    assert {:ok, result} = initial_search(scope, d)

    assert single =
             Enum.find(result.choices, &(is_nil(&1.swap) and get_in(&1.direction, [:pair, :event]) == :gas_cloud))

    assert split = Enum.find(result.choices, &(&1.swap && &1.direction.pair == single.direction.pair))
    assert single.plan["name"] != split.plan["name"]
    assert split.plan["name"] =~ "Swap"
    for choice <- result.choices, do: assert(Yap.Builds.Plan.valid_name?(choice.plan["name"]))
  end

  test "compatible hands keep the simpler option alongside a separately priced alternate tree" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemExplosiveGrenade SkillGemExplosiveShot))
    parent = self()

    progress = fn p, result ->
      if p.stage == :refining, do: send(parent, {:survey, p, result})
    end

    assert {:ok, result} = CharacterPlan.search(scope, d, :latest, 4, progress)
    assert_received {:survey, report, initial}
    assert report.fitted <= report.compared and report.compared <= report.candidates
    assert [first | _] = result.choices
    refute first.swap
    assert first.direction.pair.event == :grenade
    assert split = Enum.find(result.choices, & &1.swap)
    assert split.direction.pair == first.direction.pair
    # The new picker preserves the manual detonation window instead
    # of recommending Short Fuse on the setup skill.
    refute "SupportGemExpedite" in hd(split.plan["skills"])["supports"]
    assert split.swap.proof.window_ms == 3_000
    before = Enum.find(initial.choices, &(&1.plan["id"] == split.plan["id"]))
    assert before.plan["sets"] == split.plan["sets"]

    for id <- ~w(1 2) do
      assert split.swap.measures[id].score >= before.swap.measures[id].score
      assert split.swap.measures[id].benefits != %{}
      assert {:ok, _} = CharacterPlan.encounter(scope, split, %{}, id)
    end

    assert {:error, :unavailable} = CharacterPlan.encounter(scope, first, %{}, "2")
    assert {:error, :unavailable} = CharacterPlan.combat(scope, split, %{}, "3")
    assert {:error, :stale} = CharacterPlan.save(scope, d, put_in(first.plan["sets"], split.plan["sets"]), "Unexpected")
    assert {:ok, _} = CharacterPlan.save(scope, d, split, "Grenades")
  end

  test "SSF still returns a playable baseline when a critical goal favours unowned items" do
    scope = user_scope_fixture()
    d = start(scope, "Witch2", "caster", [])
    d = %{d | weapon: "wand", weights: %{critical_damage: 10}, availability: %{d.availability | mode: :ssf}}
    assert {:ok, %{choices: [c | _]}} = initial_search(scope, d)
    assert c.goal.weights.critical_damage == 10
    refute c.optional
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "SSF caster")
  end

  test "a short fuse clearly distinguishes a missed swap from a playable handoff" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemFlashGrenade SkillGemExplosiveShot))
    assert {:ok, result} = initial_search(scope, d)
    [single | _] = result.choices
    assert single.encounter.fight.normal.count > 0
    assert split = Enum.find(result.choices, & &1.swap)
    assert split.swap.proof.window_ms == 850
    assert split.encounter.fight.normal.count == 0
    assert split.instructions =~ "misses"
    assert {:ok, faster} = CharacterPlan.encounter(scope, split, %{"swap_ms" => "300"})
    assert faster.fight.normal.count > 0
    assert {:ok, reset} = CharacterPlan.encounter(scope, split, %{"scenario" => to_string(d.scenario)})
    assert reset.fight == split.encounter.fight
  end

  test "a sequence that does not suit the style leaves room for the missing weapon attack" do
    scope = user_scope_fixture()
    d = start(scope, "Druid1", "hybrid", ~w(SkillGemToxicDomain SkillGemFrostbolt SkillGemIceNova))
    d = %{d | weapon: "bow"}
    assert {:ok, %{choices: [c | _]}} = initial_search(scope, d)
    assert c.direction.pair.event == :toxic_bloom
    assert c.plan["gear"]["main1"]["item"] =~ "/Bows/"
    assert d.skills -- Enum.map(c.plan["skills"], & &1["id"]) == []
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "Bow and spells")
  end

  test "the stash retry limit never cuts off eligible weapon classes" do
    alias Yap.Explore.CharacterPlan.Hands
    scope = user_scope_fixture()
    d = start(scope, "Warrior1", "area", ~w(SkillGemShockwaveTotem))
    assert {:ok, ctx} = Draft.load(scope, d)
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow4"
    ctx = Map.put(ctx, :owned, %{bow => [{"mine", Yap.ExploreFixtures.item(bow)}]})

    setup = %{
      goal: Draft.objective(d),
      skills: [%{"id" => "SkillGemShockwaveTotem", "supports" => []}],
      direction: %{mechanic: nil},
      grants: [],
      effects: %{},
      key_items: MapSet.new()
    }

    assert {:ok, weapons} = Hands.prepare(ctx, setup)
    compatible = Hands.complete(%{}, ctx, weapons)
    types = fn layouts -> MapSet.new(layouts, &ctx.picker.items[&1["main1"]].class) end
    assert MapSet.size(types.(compatible)) > 8
    assert {:ok, [first | _] = offered} = Loadout.options(ctx, setup)
    assert first.copies["main1"] == "mine"
    assert types.(Enum.map(offered, & &1.ids)) == types.(compatible)
  end

  test "eligible duplicate rolls and similar daggers cannot crowd out a different damage mix" do
    scope = user_scope_fixture()
    draft = start(scope, "Shadow1", "melee", ~w(SkillGemViperStrike))
    draft = %{draft | weapon: "dagger", mechanic: :all_hits, use_owned: true}
    assert {:ok, ctx} = Draft.load(scope, draft)
    physical = Yap.ExploreFixtures.measured_dagger(physical: {120, 170})
    id = physical["item"]

    setup = %{
      goal: Draft.objective(draft),
      skills: [%{"id" => "SkillGemViperStrike", "supports" => []}],
      direction: %{mechanic: :all_hits, sequence: {:viper, "SkillGemViperStrike"}},
      grants: [],
      effects: %{},
      key_items: MapSet.new()
    }

    for varied? <- [false, true] do
      elemental =
        for n <- 1..8 do
          high = if varied?, do: 9 + n, else: 9
          raw = Yap.ExploreFixtures.measured_dagger(physical: {4, high}, fire: {2, 5})
          {"elemental-#{n}", Map.put(raw, "required_level", 50 + n)}
        end

      copies = [{"physical", physical} | elemental]
      ctx = Map.merge(ctx, %{inventory: %{items: Map.new(copies)}, owned: %{id => copies}})
      assert {:ok, layouts} = Loadout.options(ctx, setup)
      offered = for %{copies: %{"main1" => id}} <- layouts, uniq: true, do: id
      assert "physical" in offered
      assert hd(offered) == if(varied?, do: "elemental-8", else: "elemental-1")
      assert length(offered) == if(varied?, do: 8, else: 2)
    end
  end

  test "many first-set weapons still leave a low-requirement second weapon to try" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemGasArrow SkillGemExplosiveShot))
    assert {:ok, ctx} = Draft.load(scope, d)
    path = "base:Metadata/Items/Weapons/TwoHandWeapons/"
    bows = for n <- 1..8, do: path <> "Bows/FourBow#{n}"
    high = path <> "Crossbows/FourCrossbow13Endgame"
    low = path <> "Crossbows/FourCrossbow1"
    owned = Map.new([high | bows], &{&1, [{&1, Yap.ExploreFixtures.item(&1)}]})

    setup = %{
      goal: Draft.objective(d),
      skills: [
        %{"id" => "SkillGemGasArrow", "supports" => [], "set" => "1"},
        %{"id" => "SkillGemExplosiveShot", "supports" => [], "set" => "2"}
      ],
      direction: %{mechanic: nil, swap: %{}},
      grants: [],
      effects: %{},
      key_items: MapSet.new()
    }

    assert {:ok, layouts} = Loadout.options(Map.put(ctx, :owned, owned), setup)
    assert Enum.any?(layouts, &(&1.ids["main2"] == high))
    assert Enum.any?(layouts, &(&1.ids["main2"] == low))

    # Each weapon can also have distinct damage rolls. A long list of
    # base pairs must leave room for another usable roll on either set.
    own = fn id ->
      for type <- ~w(lightning physical) do
        raw = Map.put(Yap.ExploreFixtures.item(id), "damage", %{type => %{"min" => 1, "max" => 2}})
        {id <> type, raw}
      end
    end

    bow = hd(bows)
    rolled = Map.merge(owned, %{bow => own.(bow), high => own.(high)})
    items = rolled |> Map.values() |> List.flatten() |> Map.new()
    ctx = Map.merge(ctx, %{inventory: %{items: items}, owned: rolled})
    assert {:ok, layouts} = Loadout.options(ctx, setup)

    for type <- ~w(lightning physical) do
      assert Enum.any?(layouts, &(&1.copies["main1"] == bow <> type and &1.copies["main2"] == high <> type))
    end
  end

  test "Toxic Domain alone discovers partners, a deeper Titan path and optional uniques" do
    scope = user_scope_fixture()
    draft = start(scope, "Warrior1", "area", ["SkillGemToxicDomain"])
    assert {:ok, %{choices: choices}} = initial_search(scope, draft)
    assert Enum.any?(choices, &(&1.equipment.drops == []))
    assert Enum.any?(choices, &(&1.equipment.drops != []))
    assert length(Enum.uniq_by(choices, &Candidates.family(&1.direction))) > 1

    for choice <- choices do
      assert choice.budget.ascendancy == 8
      assert choice.direction.pair.event == :toxic_bloom
      assert length(choice.plan["skills"]) >= 2
    end

    assert Enum.any?(choices, fn choice ->
             Enum.any?(choice.branches, &(&1.key == "30115" and &1.verified))
           end)
  end

  test "a Titan can build around Toxic Domain and an independently required poison provider" do
    scope = user_scope_fixture()
    d = start(scope, "Warrior1", "area", ~w(SkillGemToxicDomain))
    assert {:ok, d} = Draft.change(scope, d, {:rule, {:require, "unique:97"}})
    assert {:ok, result} = initial_search(scope, d)
    leaders = Enum.uniq_by(result.choices, &Candidates.family(&1.direction))
    assert length(leaders) == 4

    for c <- leaders do
      assert c.direction.pair.event == :toxic_bloom
      assert c.equipment.ids["gloves"] == "unique:97"
      assert c.plan["allocated"]["30115"]
      assert c.budget.ascendancy == 8
      assert Enum.all?(c.branches, & &1.verified)
    end

    assert {:ok, id} = CharacterPlan.save(scope, d, hd(leaders), "Toxic Domain Titan")
    assert {:ok, saved} = Explore.open(scope, id)
    assert saved.plan["gear"]["gloves"]["item"] == "unique:97"
  end

  test "a shared crossbow from the stash supports different passive branches" do
    scope = user_scope_fixture()
    d = start(scope, "Mercenary1", "ranged", ~w(SkillGemExplosiveGrenade SkillGemExplosiveShot))
    crossbow = "base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1"
    ws = Yap.ExploreFixtures.workspace(scope)
    item = Yap.ExploreFixtures.item(crossbow)
    assert {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item, "main1", :current, "1"})
    [owned] = Map.keys(ws.items)
    assert {:ok, d} = Draft.change(scope, d, {:rule, {:require, crossbow}})
    d = %{d | use_owned: true}
    assert {:ok, result} = initial_search(scope, d)
    assert split = Enum.find(result.choices, & &1.swap)
    assert %{"main1" => ^owned, "main2" => ^owned} = split.equipment.copies
    assert {:ok, id} = CharacterPlan.save(scope, d, split, "One crossbow")
    assert {:ok, saved} = Explore.open(scope, id)
    assert saved.slots == split.equipment.copies
    assert map_size(saved.items) == 1
  end

  test "an owned enabler is fitted to the action that can use it, on either side of the swap" do
    scope = user_scope_fixture()

    for {asc, style, skills, key, slot, set} <- [
          {"Warrior1", "area", ~w(SkillGemGasArrow SkillGemExplosiveShot), "unique:344", "main", "1"},
          {"Witch2", "caster", ~w(SkillGemOrbOfStorms SkillGemArc), "unique:312", "off", "2"}
        ] do
      d = start(scope, asc, style, skills)
      ws = Yap.ExploreFixtures.workspace(scope)
      item = Yap.ExploreFixtures.item(key)
      assert {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item, slot <> "1", :current, "1"})
      {owned, _} = Enum.find(ws.items, fn {_, i} -> i["item"] == key end)
      d = %{d | use_owned: true}
      assert {:ok, result} = initial_search(scope, d)
      hand = slot <> set
      assert c = Enum.find(result.choices, &(&1.swap && &1.equipment.copies[hand] == owned))
      assert c.direction.equipment_plan.set == set
      assert c.direction.equipment_plan.host == if(set == "1", do: hd(skills), else: List.last(skills))
      refute key in Map.values(Map.delete(c.equipment.ids, hand))
      assert {:ok, id} = CharacterPlan.save(scope, d, c, "Specialised weapon")
      assert {:ok, saved} = Explore.open(scope, id)
      assert saved.slots[hand] == owned
      assert saved.plan["gear"][hand]["item"] == key
      assert saved.plan["sets"] == c.plan["sets"]
    end
  end

  test "manually required actions must also have a usable partner on the finished build" do
    scope = user_scope_fixture()

    for {branch, style, key, event} <- [
          {"Warrior1", "melee", "SkillGemFortifyingCry", :shield_wave},
          {"Witch2", "caster", "SkillGemRagingSpirits", :raging_spirits},
          {"Witch1", "summons", "SkillGemSkeletalCleric", :reviving_skeleton},
          {"Witch1", "summons", "SkillGemRaiseZombie", :sacrificed_skeleton},
          {"Sorceress1", "caster", "SkillGemDetonateDead", :sacrificed_skeleton},
          {"Sorceress1", "caster", "SkillGemColdSnap", :frostbolt_blast},
          {"Ranger1", "ranged", "SkillGemMagneticSalvo", :lingering_arrow}
        ] do
      d = %{start(scope, branch, style, [key]) | scenario: :boss}
      assert {:ok, %{choices: [first | _] = choices, issues: []}} = initial_search(scope, d)

      for choice <- choices do
        assert Enum.any?(choice.plan["skills"], &(&1["id"] == key))
        assert Enum.any?(choice.encounter.results, &match?(%{facts: %{opportunity: true, pair: %{event: ^event}}}, &1))

        if event == :shield_wave do
          assert choice.direction.pair.payoff in ~w(SkillGemShieldWall SkillGemShieldCharge)
          assert "GlobalIncreaseMeleeSkillGemLevel" in choice.plan["gear"]["main1"]["stats"]
          refute "LocalPhysicalDamage" in choice.plan["gear"]["main1"]["stats"]
          assert "LocalPhysicalDamageReductionRating" in choice.plan["gear"]["off1"]["stats"]
          if choice.direction.pair.payoff == "SkillGemShieldWall", do: assert(choice.instructions =~ "shatter")
        end
      end

      assert {:ok, id} = CharacterPlan.save(scope, d, first, "A working pair")
      assert {:ok, ws} = Explore.open(scope, id)
      assert ws.plan["skills"] == first.plan["skills"]
    end
  end

  test "a second damage skill can justify its own unique on the same set" do
    scope = user_scope_fixture()
    d = start(scope, "Witch2", "summons", ~w(SkillGemRagingSpirits SkillGemFireball))
    {:ok, d} = Draft.change(scope, d, {:rule, {:require, "unique:312"}})
    assert {:ok, result} = initial_search(scope, d)
    assert c = Enum.find(result.choices, &(get_in(&1.direction, [:equipment_plan, :host]) == "SkillGemFireball"))
    refute c.swap
    assert c.equipment.ids["off1"] == "unique:312"
    assert c.plan["notes"] =~ "Effigy of Cruelty"
    assert %{metric: :rotation, label: "Fireball", normal: shots} = c.encounter.fight
    assert shots.count > 0 and shots.spent.mana > 0
    refute Yap.Calculations.Fight.quality(c.encounter)
  end

  test "an active secondary trigger cannot move to the other set" do
    scope = user_scope_fixture()
    d = start(scope, "Shadow1", "ranged", ~w(SkillGemToxicDomain SkillGemLightningArrow))
    assert {:ok, %{choices: [_ | _] = choices}} = initial_search(scope, d)
    assert Enum.any?(choices, &(get_in(&1.direction, [:pair, :event]) == :toxic_bloom))
    refute Enum.any?(choices, & &1.swap)
  end

  test "a Knight can trade mounted attacks for a strike that enables Honourbound" do
    scope = user_scope_fixture()
    d = start(scope, "Duelist2", "summons", ~w(SkillGemWolfPack SkillGemRhoaMount))
    d = %{d | weapon: "spear"}
    assert {:ok, %{choices: [first | _] = choices}} = initial_search(scope, d)
    assert first.budget.ascendancy == 8
    assert Enum.all?(first.branches, & &1.verified)
    assert first.plan["allocated"]["39210"] and first.plan["allocated"]["14460"]
    assert first.plan["notes"] =~ "Dismount before using"
    assert {:ok, id} = CharacterPlan.save(scope, d, first, first.plan["name"])
    assert {:ok, saved} = Explore.open(scope, id)
    assert saved.plan["skills"] == first.plan["skills"]
    assert Builds.load(scope, id)["notes"] == first.plan["notes"]

    mounted = fn choice -> "SkillGemLightningSpear" in choice.direction.skills end
    assert other = Enum.find(choices, mounted)
    assert other.budget.ascendancy == 8
    refute other.plan["notes"] =~ "Dismount"

    assert {:ok, %{choices: [_ | _] = fixed}} =
             initial_search(scope, %{d | skills: d.skills ++ ["SkillGemLightningSpear"]})

    assert Enum.all?(fixed, mounted)
    assert Enum.all?(fixed, &(&1.budget.ascendancy == 8))
    refute Enum.any?(fixed, & &1.plan["allocated"]["39210"])
  end

  test "a player attack for two companions respects a specified or required weapon" do
    scope = user_scope_fixture()
    d = start(scope, "Duelist2", "summons", ~w(SkillGemTameBeast SkillGemWolfPack))
    {:ok, bow} = Draft.change(scope, d, {:rule, {:require, "unique:344"}})

    for {draft, weapon, notable} <- [
          {%{d | weapon: "sword"}, "Sword", "39210"},
          {%{d | weapon: "bow"}, "Bow", "7040"},
          {bow, "unique:344", "7040"}
        ] do
      assert {:ok, %{choices: [first | _]}} = initial_search(scope, draft)
      assert first.equipment.ids["main1"] =~ weapon
      assert Enum.any?(first.branches, &(&1.verified and &1.key == notable))
      assert first.direction[:companion_attack]
      assert d.skills -- Enum.map(first.plan["skills"], & &1["id"]) == []
    end
  end

  test "a utility or the Squire's own skill cannot supply the Knight's required strike" do
    scope = user_scope_fixture()
    d = start(scope, "Duelist2", "summons", ~w(SkillGemTameBeast))
    d = %{d | pins: %{"39210" => true}}

    for draft <- [
          %{d | skills: d.skills ++ ~w(SkillGemWolfPack SkillGemBlink)},
          %{d | weapon: "sword", squire_skill: "SkillGemWhirlingAssault"}
        ] do
      assert {:ok, %{choices: [first | _]}} = initial_search(scope, draft)
      assert Enum.any?(first.branches, &(&1.verified and &1.key == "39210"))
      assert first.direction[:companion_attack]
      skills = Enum.map(first.plan["skills"], & &1["id"])
      assert draft.skills -- skills == []
      refute "SkillGemWhirlingAssault" in skills
      if draft.squire_skill, do: assert(first.squire.attack == draft.squire_skill)
    end
  end

  test "a full group of Knight alternatives can build their own Glory for attacking minions" do
    scope = user_scope_fixture()

    for scenario <- [:packs, :boss] do
      d = %{start(scope, "Duelist2", "summons", []) | scenario: scenario}
      assert {:ok, result} = initial_search(scope, d)
      leaders = Enum.uniq_by(result.choices, &Candidates.family(&1.direction))
      assert length(leaders) == 4

      for c <- leaders do
        assert c.budget.ascendancy == 8
        assert Enum.all?(c.branches, & &1.verified)
      end

      paired = Enum.filter(leaders, &(get_in(&1.direction, [:pair, :event]) == :war_banner))
      assert length(Enum.uniq_by(paired, & &1.direction.pair.source)) > 1
      ally = hd(paired)
      assert ally.plan["notes"] =~ "Glory"
      assert ally.plan["notes"] =~ "attacking allies"
      assert %{metric: :rotation, reservation: budget} = ally.encounter.fight
      # The skeleton reserves Spirit per creature as well as the banner.
      # Verify the break point, then check Glory on the funded rotation.
      assert budget.spent > 0

      replay = fn spirit ->
        params = %{"spirit" => to_string(spirit), "scenario" => to_string(scenario)}
        assert {:ok, res} = CharacterPlan.encounter(scope, ally, params)
        res
      end

      assert %{normal: %{count: 0}, reservation: %{missing: 1}} = replay.(budget.spent - 1).fight
      funded = replay.(budget.spent)
      assert funded.fight.normal.count > 0
      refute Yap.Calculations.Fight.quality(funded)

      assert Enum.any?(
               funded.results,
               &(&1.key == "WarBannerReservationPlayer" and match?([_ | _], &1.facts[:spent]))
             )

      if scenario == :packs do
        banner = Enum.find(ally.plan["skills"], &(&1["id"] == "SkillGemWarBanner"))
        assert "SupportGemGloriousCarnage" in banner["supports"]

        assert {:ok, res} =
                 CharacterPlan.encounter(scope, ally, %{"kills" => "0", "hits" => "0", "scenario" => "packs"})

        refute Enum.any?(res.results, &(&1.facts[:pair] == ally.direction.pair and &1.facts[:opportunity]))
      end

      assert {:ok, _} = CharacterPlan.save(scope, d, ally, "Banner")
    end
  end
end
