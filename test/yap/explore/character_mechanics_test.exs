defmodule Yap.Explore.CharacterMechanicsTest do
  use Yap.DataCase, async: false
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft
  import Yap.UsersFixtures

  setup do
    %{scope: user_scope_fixture()}
  end

  defp start(scope, branch, style) do
    {:ok, d} = Draft.open(scope, String.replace(branch, ~r/\d$/, ""))
    {:ok, d} = Draft.change(scope, d, {:settings, %{"ascendancy" => branch, "style" => style}})
    d
  end

  defp discovered(result, effect) do
    Enum.find(result.choices, &(get_in(&1.direction, [:discovery, :effect]) == effect))
  end

  for {branch, style, effect} <- [
        {"Shadow1", "ranged", :extra_knives},
        {"Duelist2", "summons", :linked_fire},
        {"Witch2", "caster", :self_cast_curse},
        {"Huntress3", "area", :illusion},
        {"Warrior1", "melee", :ground_eruption}
      ] do
    @branch branch
    @style style
    @effect effect
    test "#{branch} discoveries survive style, background search and save", %{scope: scope} do
      d = start(scope, @branch, @style)
      d = %{d | ritual_unlocked: @branch == "Huntress3"}
      assert {:ok, result} = CharacterPlan.search(scope, d, :latest, 2, fn _, _ -> :ok end)
      assert choice = discovered(result, @effect), inspect(result.issues)
      assert choice.draft == d
      assert {:ok, _} = CharacterPlan.save(scope, d, choice, "A new season")
    end
  end

  test "excluded activation boots use a legal delay support instead", %{scope: scope} do
    d = start(scope, "Witch2", "caster")
    {:ok, d} = Draft.change(scope, d, {:rule, {:exclude, "unique:112"}})
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    assert c = discovered(result, :self_cast_curse)
    refute "unique:112" in Map.values(c.equipment.ids)
    [row | _] = c.plan["skills"]
    assert "SupportGemFocusedCurse" in row["supports"]
    assert Enum.find(c.encounter.results, &(&1.key == row["id"])).facts.delay > 0
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "No boots")
  end

  test "the sprint trigger disappears when the grant is locked or its item is excluded", %{scope: scope} do
    d = start(scope, "Huntress3", "area")
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    refute discovered(result, :illusion)
    assert Enum.any?(result.issues, &(&1.reason == :ritual))
    {:ok, d} = Draft.change(scope, d, {:rule, {:exclude, "unique:38"}})
    assert {:ok, result} = CharacterPlan.plan(scope, %{d | ritual_unlocked: true})
    refute discovered(result, :illusion)
    refute Enum.any?(result.choices, &("unique:38" in Map.values(&1.equipment.ids)))
  end

  test "a drop-only helmet leaves a playable unlinked alternative", %{scope: scope} do
    d = start(scope, "Duelist2", "summons")
    {:ok, d} = Draft.change(scope, d, {:rule, {:mode, :ssf}})
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    assert c = discovered(result, :linked_fire)
    assert c.optional and c.equipment.drops == ["unique:510"]
    assert {:error, :drop_only} = CharacterPlan.save(scope, d, c, "No helmet")
    assert other = Enum.find(result.choices, &(&1.squire && !&1.optional))
    assert {:ok, _} = CharacterPlan.save(scope, d, other, "No helmet")
  end

  test "discovery cannot supersede explicit requests, unsupported openings or damage blockers", %{scope: scope} do
    d = start(scope, "Shadow1", "ranged")
    assert {:error, :synergy} = CharacterPlan.plan(scope, %{d | scenario: :opening})

    assert {:ok, result} = CharacterPlan.plan(scope, %{d | skills: ["SkillGemLightningArrow"]})
    refute discovered(result, :extra_knives)

    d = start(scope, "Witch2", "caster")
    assert {:ok, result} = CharacterPlan.plan(scope, %{d | pins: %{"18684" => true}})
    refute discovered(result, :self_cast_curse)
  end

  test "the Knight keeps an independent player attack when Spirit prevents the banner", %{scope: scope} do
    d = start(scope, "Duelist2", "summons")
    {:ok, d} = Draft.change(scope, %{d | scenario: :boss, weapon: "sword"}, {:rule, {:require, "unique:9"}})
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    assert choice = discovered(result, :linked_fire)
    assert [%{"id" => "SkillGemChargedSlash"}, %{"id" => "SkillGemElementalWeakness"}] = choice.plan["skills"]
    assert choice.budget.ascendancy == 8
    assert Enum.all?(choice.branches, & &1.verified)
    assert choice.plan["notes"] =~ "Holyflame Link"
    refute choice.plan["notes"] =~ "War Banner"
    assert {:ok, _} = CharacterPlan.save(scope, d, choice, "Without a banner")
  end

  test "Eclipse still works with a required elemental dagger and no way to Pin", %{scope: scope} do
    alias Yap.Explore
    alias Yap.ExploreFixtures, as: Fixture

    d = start(scope, "Shadow1", "ranged")
    d = %{d | scenario: :boss, use_owned: true, weapon: "dagger"}
    {:ok, d} = Draft.change(scope, d, {:rule, {:require, Fixture.dagger()}})
    shield = "base:Metadata/Items/Armours/Shields/FourShieldStr1"
    {:ok, d} = Draft.change(scope, d, {:rule, {:require, shield}})
    fire = Fixture.measured_dagger(fire: {40, 50})
    {:ok, ws} = Explore.change(scope, Fixture.workspace(scope), {:spare, nil, fire, "main1", :current, "1"})
    [copy] = Map.keys(ws.items)

    for draft <- [d, %{d | pins: %{"18684" => true}}, %{d | skills: ~w(SkillGemWhirlingBlades SkillGemRagingSpirits)}] do
      assert {:ok, result} = CharacterPlan.plan(scope, draft)
      assert c = discovered(result, :extra_knives), inspect(result.issues)
      assert c.equipment.copies["main1"] == copy and c.equipment.ids["off1"] == shield
      refute "SupportGemPin" in hd(c.plan["skills"])["supports"]
      refute c.plan["allocated"]["20159"]
      refute c.plan["notes"] =~ "build Pin"
      refute Map.has_key?(c.goal.weights, :physical_damage)
      assert Enum.find(c.encounter.results, &(&1.key == :eclipse)).facts.uptime > 0

      if draft.skills != [] do
        assert Enum.any?(
                 c.encounter.results,
                 &match?(%{facts: %{opportunity: true, pair: %{event: :raging_spirits}}}, &1)
               )
      end

      assert {:ok, _} = CharacterPlan.save(scope, draft, c, "Dagger and shield")
    end
  end

  test "unavailable combat facts never verify a discovery or crash a search" do
    alias Yap.Explore.CharacterPlan.Discovery
    alias Yap.Calculations.Interactions.Context
    report = %{totals: %{}}

    make = fn event ->
      %{direction: %{skills: ["SkillGemDespair"], discovery: %{effect: event, outputs: [], conditions: []}}}
    end

    curse = Context.unavailable("SkillGemDespair", "Despair", "Missing rank")

    assert {:error, {:blocked, "Missing rank"}} =
             Discovery.verify(make.(:self_cast_curse), report, %{results: [curse]}, nil)

    burst = %{paid: 0, cost: %{mana: 150, life: 150}, after_burst: %{mana: 100, life: 300}}
    unpaid = %{key: "SkillGemDespair", facts: %{burst: burst}}

    assert {:error, {:blocked, payment}} =
             Discovery.verify(make.(:self_cast_curse), report, %{results: [unpaid]}, nil)

    assert payment =~ "first curse costs 150 Mana and 150 Life"
    assert payment =~ "100 Mana and 300 Life"

    missing = put_in(unpaid.facts.burst.cost, nil)
    assert {:error, :source} = Discovery.verify(make.(:self_cast_curse), report, %{results: [missing]}, nil)

    blades = Context.unavailable(:blades, "Whirling Blades", "Projectile attacks are disabled.")
    eclipse = %{key: :eclipse, facts: %{first: 100, uses: 1, uptime: 20}}

    assert {:error, {:blocked, "Projectile attacks are disabled."}} =
             Discovery.verify(make.(:extra_knives), report, %{results: [blades, eclipse]}, nil)

    empty = %{key: :eclipse, facts: %{uses: 0, first: nil}}
    assert {:error, {:blocked, message}} = Discovery.verify(make.(:extra_knives), report, %{results: [empty]}, nil)
    assert message =~ "100 Glory"
  end

  test "a low level or a required pair of boots keeps the curse and falls back to legal support links", %{scope: scope} do
    d = start(scope, "Witch2", "caster")
    boots = "base:Metadata/Items/Armours/Boots/FourBootsInt1"
    {:ok, other} = Draft.change(scope, d, {:rule, {:require, boots}})

    for draft <- [%{d | level: 31}, other] do
      assert {:ok, result} = CharacterPlan.plan(scope, draft)
      assert c = discovered(result, :self_cast_curse), inspect(result.issues)
      refute "unique:112" in Map.values(c.equipment.ids)
      assert "SupportGemFocusedCurse" in hd(c.plan["skills"])["supports"]
      if draft == other, do: assert(boots in Map.values(c.equipment.ids))
      assert {:ok, _} = CharacterPlan.save(scope, draft, c, "Fallback")
    end
  end

  test "requiring drop-only boots in SSF keeps the unique preview without redundant delay reduction", %{scope: scope} do
    draft = start(scope, "Witch2", "caster")
    {:ok, d} = Draft.change(scope, draft, {:rule, {:mode, :ssf}})
    {:ok, d} = Draft.change(scope, d, {:rule, {:require, "unique:112"}})
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    assert c = discovered(result, :self_cast_curse)
    assert hd(result.choices) == c
    assert Enum.all?(result.choices, &(&1.optional and "unique:112" in &1.equipment.drops))
    assert c.optional and c.equipment.drops == ["unique:112"]
    refute "SupportGemFocusedCurse" in hd(c.plan["skills"])["supports"]
    assert {:error, :drop_only} = CharacterPlan.save(scope, d, c, "Conditional")
  end

  test "a discretionary transfer cannot displace the player's seven pins or the grant", %{scope: scope} do
    draft = start(scope, "Duelist2", "summons")
    pins = Map.new(~w(1019 10998 1221 13942 14394 14418 14539), &{&1, true})
    d = %{draft | pins: pins}
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    assert c = discovered(result, :linked_fire), inspect(result.issues)
    assert c.plan["allocated"]["52006"]
    assert Enum.all?(Map.keys(pins), &c.plan["allocated"][&1])
    assert {:ok, saved} = CharacterPlan.save(scope, d, c, "Required pins")
    assert {:ok, ws} = Yap.Explore.open(scope, saved)
    assert {:ok, tree} = Yap.Trees.fetch(ws.plan["revision"])
    expected = Map.put(pins, "52006", true)
    assert {%{pins: ^expected}, false} = Yap.Explore.Goals.restore(tree, d.class, ws.plan, ws.goals)
    assert c.goal.pins == expected
    refute c.goal.pins["8791"]
  end

  test "switching the player's weapon keeps the Squire's link instructions", %{scope: scope} do
    draft = start(scope, "Duelist2", "summons")
    d = %{draft | weapon: "wand"}
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    assert c = discovered(result, :linked_fire)
    assert c.plan["notes"] =~ "Holyflame Link"
    assert c.plan["notes"] =~ "Squire"
    refute c.plan["notes"] =~ "Charged Slash"
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "Wand")
  end

  test "a cost in Life cannot be paid at one maximum Life", %{scope: scope} do
    for {branch, style, effect} <- [{"Shadow1", "ranged", :extra_knives}, {"Duelist2", "summons", :linked_fire}] do
      d = start(scope, branch, style)
      d = %{d | pins: %{"56349" => true, "51749" => true}}
      assert {:ok, result} = CharacterPlan.plan(scope, d)
      refute discovered(result, effect), branch
      assert Enum.any?(result.issues, &match?({:blocked, _}, &1.reason))
    end
  end

  test "a Blood Mage cannot pay Sanguimancy at one Life but can cast an alternative for Mana", %{scope: scope} do
    d = start(scope, "Witch2", "caster")
    d = %{d | scenario: :boss, pins: %{"56349" => true}}
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    refute discovered(result, :self_cast_curse)
    assert %{reason: {:blocked, reason}} = Enum.find(result.issues, &String.contains?(&1.title, "Imminent Doom"))
    assert reason =~ "Despair"
    assert reason =~ "one maximum Life"
    assert result.choices != []
    assert Enum.all?(result.choices, &is_nil(&1.plan["allocated"]["8415"]))
    requested = %{d | skills: ["SkillGemSpark"]}
    assert {:ok, %{choices: [choice | _]}} = CharacterPlan.plan(scope, requested)
    assert Enum.any?(choice.plan["skills"], &(&1["id"] == "SkillGemSpark"))
    assert {:ok, _} = CharacterPlan.save(scope, requested, choice, "Mana instead")
  end

  test "Blood Magic and one maximum Life also rule out unpayable fallback skills", %{scope: scope} do
    d = start(scope, "Witch2", "caster")
    d = %{d | scenario: :boss, pins: %{"56349" => true, "51749" => true}}
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    assert result.choices == []
    assert Enum.any?(result.issues, &match?(%{reason: {:blocked, _}}, &1))

    for {style, skill} <- [
          {"caster", "SkillGemSpark"},
          {"caster", "SkillGemBonestorm"},
          {"melee", "SkillGemRollingSlam"}
        ] do
      draft = %{d | style: style, skills: [skill]}
      assert {:ok, %{choices: [], issues: [%{reason: {:blocked, reason}} | _]}} = CharacterPlan.plan(scope, draft)
      assert reason =~ "one maximum Life"
    end
  end

  test "a secondary skill may cost Life directly while a Spirit reservation remains usable", %{scope: scope} do
    d = start(scope, "Witch2", "melee")
    d = %{d | skills: ~w(SkillGemRollingSlam SkillGemBloodRage), pins: %{"56349" => true}}
    assert {:ok, %{choices: [], issues: [%{reason: {:blocked, reason}} | _]}} = CharacterPlan.plan(scope, d)
    assert reason =~ "Blood Rage"

    d = %{d | style: "summons", skills: ["SkillGemSkeletalSniper"], pins: Map.put(d.pins, "51749", true)}
    assert {:ok, %{choices: [c | _]}} = CharacterPlan.plan(scope, d)
    assert {:ok, _} = CharacterPlan.save(scope, d, c, "Spirit only")
  end

  test "a Pin source respects measured weapons and verified gains from the player's tree", %{scope: scope} do
    alias Yap.Explore
    alias Yap.ExploreFixtures, as: Fixture
    d = start(scope, "Shadow1", "ranged")
    {:ok, d} = Draft.change(scope, %{d | use_owned: true}, {:rule, {:require, Fixture.dagger()}})
    ws = Fixture.workspace(scope)
    fire = Fixture.measured_dagger(fire: {40, 50})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, fire, "main1", :current, "1"})
    [copy] = Map.keys(ws.items)
    assert {:ok, result} = CharacterPlan.plan(scope, %{d | pins: %{"7128" => true}})
    assert c = discovered(result, :extra_knives), inspect(result.issues)
    assert c.equipment.copies["main1"] == copy
    physical = Map.put(Fixture.measured_dagger(physical: {20, 30}), "required_level", 2)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, physical, "main1", :current, "1"})
    [preferred] = Map.keys(ws.items) -- [copy]
    assert {:ok, result} = CharacterPlan.plan(scope, d)
    assert c = discovered(result, :extra_knives)
    assert c.equipment.copies["main1"] == preferred
  end

  test "a matching implicit brings Eclipse online earlier without displacing owned or excluded choices", %{scope: scope} do
    d = start(scope, "Shadow1", "ranged")
    d = %{d | scenario: :boss}
    darkness = "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger10"

    project = fn draft ->
      assert {:ok, result} = CharacterPlan.plan(scope, draft)
      assert choice = discovered(result, :extra_knives), inspect(result.issues)
      {choice.equipment.ids["main1"], Enum.find(choice.encounter.results, &(&1.key == :eclipse)).facts}
    end

    {:ok, excluded} = Draft.change(scope, d, {:rule, {:exclude, darkness}})
    {fallback_id, also} = project.(excluded)
    assert fallback_id == darkness <> "Endgame"
    {:ok, neither} = Draft.change(scope, excluded, {:rule, {:exclude, fallback_id}})
    {base, fallback} = project.(neither)
    refute base == darkness
    assert {^darkness, selected} = project.(d)
    assert selected.first == also.first
    assert selected.first < fallback.first
    assert selected.maximum > fallback.maximum
    alias Yap.ExploreFixtures, as: Fixture
    alias Yap.Explore
    ws = Fixture.workspace(scope)

    {:ok, _} =
      Explore.change(scope, ws, {:spare, nil, Fixture.measured_dagger(physical: {20, 30}), "main1", :current, "1"})

    assert {owned, _} = project.(%{d | use_owned: true})
    assert owned == Fixture.dagger()
  end

  test "a socketless discovery checks actual equipment grant data when the upstream releases differ", %{scope: scope} do
    alias Yap.Calculations.Grants
    alias Yap.Explore.CharacterPlan.{Directions, Discovery}
    d = start(scope, "Huntress3", "area")
    {:ok, ctx} = Draft.load(scope, %{d | ritual_unlocked: true})
    ctx = Map.merge(ctx, %{owned: %{}, grants: Grants.options(ctx), sources: %{passives: %{}, items: %{}}})
    assert dir = Enum.find(Discovery.suggestions(ctx), &(&1.discovery.effect == :illusion))
    assert {:ok, setup} = Directions.setup(ctx, dir)
    assert setup.skills == []
    %{id: grant} = dir.grant
    [item] = dir.discovery.items
    "unique:" <> key = item
    [granted] = Yap.Calculations.Profiles.grants(ctx.gear["uniques"][key])
    ids = [grant, granted]
    data = Yap.Gems.Scaling.fetch(d.gem_revision, ids)

    # Revisions may legitimately differ if the rows the plan uses agree.
    for {char, remap, result} <- [
          {"b", data, :ok},
          {"c", Map.delete(data, granted), :error},
          {"d", put_in(data, [grant, "effects"], []), :error}
        ] do
      revision = String.duplicate(char, 40)

      Yap.Repo.insert!(%Yap.Gems.Snapshot{
        revision: revision,
        patch: "1.0.1",
        version: "1.0.1.1",
        published_at: ~U[2026-12-01 01:00:00Z],
        catalogue: Yap.Gems.asset(d.gem_revision)
      })

      Yap.Gems.Scaling.install!(revision, remap)
      split = put_in(ctx.gear["repoe_revision"], revision)
      assert {^result, _} = Directions.setup(split, dir)
    end
  end

  test "a Squire can still benefit from Holyflame's base Fire when the player has only one Life", %{scope: scope} do
    d = start(scope, "Duelist2", "summons")
    draft = %{d | pins: %{"56349" => true}}
    assert {:ok, result} = CharacterPlan.plan(scope, draft)
    assert c = discovered(result, :linked_fire), inspect(result.issues)

    assert %{recipient: "Squire", base: {8, 11}, per_hit: 0, mana: mana, life_cost: cost} =
             Enum.find(c.encounter.results, &(&1.key == :holyflame)).facts

    assert mana > 0 and cost == 0
    assert c.plan["notes"] =~ "base Fire"
    assert {:ok, _} = CharacterPlan.save(scope, draft, c, "Squire")
  end

  test "a compatible Squire choice or Ritual pin keeps both the interaction and the plain grant", %{scope: scope} do
    d = start(scope, "Duelist2", "summons")
    attack = "SkillGemWhirlingAssault"
    {:ok, knight} = Draft.change(scope, d, {:settings, %{"squire_skill" => attack}})
    ritualist = %{start(scope, "Huntress3", "area") | pins: %{"38813" => true}, ritual_unlocked: true}

    for {draft, key, effect} <- [{knight, "52006", :linked_fire}, {ritualist, "38813", :illusion}] do
      assert {:ok, result} = CharacterPlan.plan(scope, draft)
      assert choice = discovered(result, effect), inspect(result.issues)
      assert choice.plan["allocated"][key]
      assert Enum.all?(result.choices, & &1.plan["allocated"][key])
      assert Enum.any?(result.choices, &is_nil(&1.direction[:discovery]))
      if effect == :linked_fire, do: assert(choice.squire.attack == attack)
      assert {:ok, _} = CharacterPlan.save(scope, draft, choice, "A compatible interaction")
    end
  end
end
