defmodule Yap.Explore.FeaturedBuildsTest do
  @moduledoc """
  Four featured mechanics, frozen 29 December 2026, plus independent
  Titan and companion discovery challenges.
  Give the generator only a class and Ascendancy. Inspect whole, legal
  directions after generation. No guide path, equipment list or gem row
  is supplied to the planner. Access checks are a separate experiment.
  """
  use Yap.DataCase, async: true, group: :foreground_routes
  alias Yap.{Builds, Explore}
  alias Yap.Calculations.Mechanics.{Index, Knowledge}
  alias Yap.Calculations.Progression
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.{Candidates, Draft}
  import Yap.UsersFixtures
  import Yap.MechanicsFixtures, only: [versions: 0]

  setup do
    %{scope: user_scope_fixture()}
  end

  defp generate(scope, tree, class, asc, scenario, extra \\ %{}) do
    {:ok, base} = Draft.open(scope, class, tree.revision)
    draft = Map.merge(%{base | ascendancy: asc, scenario: scenario}, extra)
    assert {:ok, result} = CharacterPlan.generate(scope, draft)
    if asc != "Huntress3" or draft.ritual_unlocked, do: shortlist(scope, draft, result.choices)
    result
  end

  # One good direction can mask three near duplicates or trees that only
  # take minor stats. Check every lead for verified interactions and
  # every retained alternative for its separate Ascendancy budget.
  defp shortlist(scope, draft, choices) do
    leaders = Enum.uniq_by(choices, &Candidates.family(&1.direction))
    assert length(leaders) == 4, inspect(Enum.map(leaders, & &1.direction.title))
    assert length(Enum.uniq_by(leaders, & &1.plan["skills"])) == 4
    assert Enum.any?(leaders, &(length(&1.plan["skills"] || []) >= 2))

    assert Enum.any?(leaders, &(&1.equipment.drops == []))

    for c <- leaders do
      assert Enum.count(c.branches, & &1.verified) >= 2, c.direction.title
    end

    for c <- choices do
      assert [lead | _] = c.plan["skills"]
      assert length(lead["supports"]) == draft.support_limit, c.direction.title
      assert Enum.all?(c.plan["skills"] || [], &(length(&1["supports"]) <= draft.support_limit))
      assert c.budget.ascendancy == draft.ascendancy_points, c.direction.title
      assert c.plan["ascendancy"] == draft.ascendancy
      assert c.draft.skills == [] and c.draft.pins == %{}
      assert {:ok, id} = CharacterPlan.save(scope, draft, c, "Blind shortlist")
      assert id == c.plan["id"]
      assert {:ok, ws} = Explore.open(scope, id)
      for key <- ~w(allocated sets skills gear ascendancy), do: assert(ws.plan[key] == c.plan[key])
    end
  end

  defp row(choice, key), do: Enum.find(choice.plan["skills"] || [], &(&1["id"] == key))
  defp event(choice, key), do: Enum.find((choice.encounter && choice.encounter.results) || [], &(&1.key == key))

  defp replay(scope, choice, changes) do
    fields = Map.put(changes, "scenario", to_string(choice.draft.scenario))
    assert {:ok, %{fight: %{normal: run}}} = CharacterPlan.encounter(scope, choice, fields)
    run
  end

  # Read the mechanical evidence only after generating the direction.
  # Each source used by the search needs a recommendable effect on this pin.
  defp knowledge(scope, c) do
    assert %{other: other} = c.encounter.fight
    other_scenario = if c.draft.scenario == :packs, do: :boss, else: :packs
    assert other.scenario == other_scenario
    assert {:ok, checked} = CharacterPlan.encounter(scope, c, %{"scenario" => to_string(other_scenario)})
    assert Map.delete(checked.fight, :other) == other
    assert Map.delete(c.encounter.fight, :other) == checked.fight.other

    assert {:ok, ctx} = Draft.load(scope, c.draft)
    assert %{changed: [], knowledge: %Knowledge{} = knowledge} = Index.load(ctx)
    assert knowledge.revision == {c.draft.revision, c.draft.gem_revision, c.draft.gear_revision}

    for source <- c.direction.discovery.sources do
      assert Enum.any?(Knowledge.effects(knowledge, source), &(:recommend in &1.capabilities)), inspect(source)
    end

    knowledge
  end

  defp interaction(knowledge, source, rank) do
    assert effect = Enum.find(Knowledge.effects(knowledge, source, rank), &(&1.category == :interaction))
    assert :combat in effect.capabilities
    effect
  end

  defp playable(scope, c) do
    assert c.budget.ascendancy == c.draft.ascendancy_points
    assert c.branches != []
    assert Enum.all?(c.branches, & &1.verified)
    id = c.plan["id"]
    assert build = Builds.load(scope, id)
    assert {:ok, ws} = Explore.open(scope, id)
    assert ws.squire_skill == (c.squire && c.squire.attack)
    assert ws.level == c.draft.level
    assert ws.slots == c.equipment.copies
    for key <- ~w(allocated skills gear ascendancy), do: assert(build[key] == c.plan[key])
  end

  for scenario <- [:packs, :boss] do
    @scenario scenario

    test "Spirit Walker discovers main-hand transfer and multiple companion types against #{scenario}", %{scope: scope} do
      for tree <- versions() do
        result = generate(scope, tree, "Huntress", "Huntress2", @scenario)
        assert [winner | _] = result.choices
        playable(scope, winner)
        assert winner.proof.active == [:effigy]
        assert winner.direction.mechanic == :three
        assert %{"main1" => "unique:335", "gloves" => "unique:77", "off1" => "unique:443"} = winner.equipment.ids

        assert %{
                 source: :minimum,
                 percent: 60,
                 added: %{"physical" => {249.6, 374.4}},
                 average: 312.0,
                 companions: 3,
                 strength: 0,
                 access: :gloves,
                 break: "Armour Breaker",
                 mark: %{amount: "50–100", skill: "SkillGemSnipersMark"}
               } = winner.companion_damage

        assert row(winner, "SkillGemSnipersMark")
        assert "SupportGemDemolisher" in row(winner, "SkillGemArmourBreaker")["supports"]
        assert Enum.any?(winner.branches, &(&1.verified and &1.key == "765"))
        refute winner.plan["allocated"]["32349"]
        assert winner.equipment.copies == %{}
        assert is_nil(winner.plan["gear"]["gloves"]["interim"])
        assert "Tame Beast" in winner.reservation.unknown
        # Reopen the generated loadout before supplying observations. A
        # hand range supplies added damage only after the party is funded.
        assert winner.encounter.fight.reservation.blocked
        refute winner.encounter.fight.normal.breakdown.total
        paid = replay(scope, winner, %{"spirit" => "300", "target_armour" => "5000"})
        assert paid.breakdown.formation.breaks
        assert {:ok, combat} = CharacterPlan.combat(scope, winner, %{})
        assert Enum.any?(combat.right.issues, &(&1 =~ "minimum local rolls"))
        assert paid.breakdown.formation.budget.unknown == ["Tame Beast"]
        refute Enum.any?(paid.breakdown.rows, &(&1.key == :beast))
        assert %{count: 6, weapon: :minimum, raw: 0} = Enum.find(paid.breakdown.formation.actors, &(&1.id == :wolves))
        assert paid.breakdown.total.total > paid.damage

        measured =
          replay(scope, winner, %{
            "spirit" => "300",
            "target_armour" => "5000",
            "beast_spirit" => "35",
            "beast_base" => "45"
          })

        assert measured.breakdown.formation.budget.unknown == []
        assert measured.breakdown.total.total > paid.breakdown.total.total

        assert Enum.map(measured.breakdown.rows, & &1.key) |> Enum.sort() == [
                 :azmerian,
                 :beast,
                 :direct,
                 :rhoa,
                 :wolves
               ]

        assert winner.plan["notes"] =~ "minimum rolls"
        assert winner.plan["notes"] =~ "while your Mark"
        assert Enum.any?(winner.warnings, &String.contains?(&1, "unmounted"))

        assert passive = Enum.find(result.choices, &(&1.companion_damage && &1.companion_damage.access == :passive))
        assert passive.plan["allocated"]["32349"]
        refute passive.equipment.ids["gloves"]
        assert passive.companion_damage.strength == 324
        assert passive.companion_damage.average == winner.companion_damage.average
        assert passive.companion_damage.attributes.str >= 324
        assert winner.companion_damage.attributes.str in 16..323
        assert winner.companion_damage.benefit > passive.companion_damage.benefit
      end
    end

    test "Titan discovers a supported attack that feeds a totem against #{scenario}", %{scope: scope} do
      for tree <- versions() do
        result = generate(scope, tree, "Warrior", "Warrior1", @scenario)
        c = Enum.find(result.choices, &event(&1, :ground_eruption))
        assert c, inspect({Enum.map(result.choices, & &1.direction.title), result.issues})

        assert %{opportunity: true, paid: true, host: host, link: link, totem: totem} =
                 facts =
                 event(c, :ground_eruption).facts

        assert host == "SkillGemSuperchargedSlam"
        assert link == "SupportGemJaggedGroundTwo"
        assert totem == "SkillGemShockwaveTotem"
        assert link in row(c, host)["supports"]
        refute link in row(c, totem)["supports"]
        assert c.plan["allocated"]["42275"]
        assert c.plan["allocated"]["3762"]
        assert c.plan["allocated"]["59540"]
        assert facts.additional_aftershocks == 0
        data = knowledge(scope, c)
        player = interaction(data, {:skill, host}, facts.rank)
        terrain = interaction(data, {:support, link}, 1)
        proxy = interaction(data, {:skill, totem}, facts.placement_rank)
        assert player.owner == :player and proxy.owner == :totem
        assert terrain.requires == [:aftershock] and :aftershock in player.produces
        assert terrain.produces == proxy.consumes
        assert terrain.timing.duration_ms == 4000
        assert facts.delay_ms == player.timing.aftershock_delay_ms
        assert terrain.costs.cost_multiplier_percent == 120
        assert player.costs.mana_per_minute > 0 and proxy.costs.mana > 0
        assert facts.payment.placement.mana > 0 and facts.payment.channel.mana > 0
        assert facts.hit_ms < facts.totem_ms
        assert facts.patch_ms > 1000
        assert %{metric: :eruption, normal: normal, conservative: late} = c.encounter.fight
        assert normal.count > 1
        assert normal.spent.mana > facts.payment.total.mana
        # The isolated clock starts at placement. The shared clock
        # first pays for the opening curse and the placement itself.
        assert c.encounter.fight.setup
        assert normal.first_ms == facts.hit_ms + 2 * c.encounter.fight.assumptions.action_ms
        assert late.count == 0
        assert replay(scope, c, %{"ground_hit_ms" => "4500"}) == late
        assert %{count: 0, first_ms: nil, actions: 0} = replay(scope, c, %{"spirit" => "0"})
        assert %{count: 0, actions: 0} = replay(scope, c, %{"mana" => "1"})
        # Recheck the generated Titan with everything but the terrain
        # support intact. A remembered direction cannot supply the patch.
        path = [Access.key!(:plan), "skills", Access.filter(&(&1["id"] == host)), "supports"]
        stripped = update_in(c, path, &List.delete(&1, link))
        refute link in row(stripped, host)["supports"]

        assert {:ok, result_without_link} =
                 CharacterPlan.encounter(scope, stripped, %{"scenario" => to_string(@scenario)})

        refute result_without_link && result_without_link.fight
        refute event(%{c | encounter: result_without_link}, :ground_eruption)
        playable(scope, c)

        assert bonus = Enum.find(result.choices, &(&1.equipment.ids["main1"] == "unique:197"))
        assert bonus.direction.skills == c.direction.skills
        assert bonus.equipment.drops == ["unique:197"]
        assert bonus.budget.ascendancy == 8
        assert %{opportunity: true, additional_aftershocks: 1} = event(bonus, :ground_eruption).facts
        knowledge(scope, bonus)
        playable(scope, bonus)
      end
    end

    test "Blood Mage finds a self-cast curse with both a ground and a removal trigger against #{scenario}", %{
      scope: scope
    } do
      for tree <- versions() do
        result = generate(scope, tree, "Witch", "Witch2", @scenario)

        c =
          Enum.find(result.choices, fn c ->
            Enum.any?(c.plan["skills"] || [], fn row ->
              "SupportGemDoedresUndoing" in row["supports"] and "SupportGemImpendingDoomTwo" in row["supports"]
            end)
          end)

        assert c
        assert Enum.all?(~w(8415 27667 26383 23416), &c.plan["allocated"][&1])

        host = Enum.find(c.plan["skills"], &("SupportGemDoedresUndoing" in &1["supports"]))
        assert "SupportGemImpendingDoomTwo" in host["supports"]

        assert %{trigger: :removal, delay: 0, toads: n, events: events, burst: %{paid: paid}} =
                 event(c, host["id"]).facts

        assert paid > 0 and n > 0 and events > 0

        data = knowledge(scope, c)
        result = event(c, host["id"]).facts
        curse = interaction(data, {:skill, host["id"]}, result.burst.rank)
        ground = interaction(data, {:support, "SupportGemDoedresUndoing"}, 1)
        removal = interaction(data, {:support, "SupportGemImpendingDoomTwo"}, 1)
        assert result.burst.base == curse.costs.mana
        assert n == result.zones * ground.modifies.toads_per_zone
        assert ground.triggers == [:toad_lands]
        assert removal.triggers == [:curse_removed]
        assert removal.timing.delay_ms == 400
        assert %{metric: :removal, normal: normal, conservative: locked} = c.encounter.fight
        assert normal.spent.life == normal.casts * result.burst.cost.life
        assert normal.count > 0 and normal.toads > 0
        assert locked.count == 0 and locked.toads == normal.toads
        assert replay(scope, c, %{"removals" => "0"}) == locked
        refute normal.breakdown
        observed = replay(scope, c, %{"blast_hit" => "100"})
        assert [%{key: :blast, total: amount}] = observed.breakdown.rows
        assert amount == normal.count * 100
        assert replay(scope, c, %{"blast_hit" => "100", "removals" => "0"}).breakdown.total.total == 0
        recovered = replay(scope, c, %{"life_recovery" => "500", "recovery" => "500"})
        assert recovered.casts > normal.casts

        playable(scope, c)
        assert {:ok, ws} = Explore.open(scope, c.plan["id"])

        assert {:ok, %{fight: %{metric: :removal, normal: saved}}} =
                 Explore.encounter(scope, ws, :current, "1", %{
                   "scenario" => to_string(@scenario),
                   "blast_hit" => "100",
                   "removals" => "1"
                 })

        assert saved.count > 0
        assert saved.breakdown.total.total == saved.count * 100
      end
    end

    test "Assassin finds a physical ambush with Pin and a way to start Eclipse against #{scenario}", %{scope: scope} do
      for tree <- versions() do
        result = generate(scope, tree, "Shadow", "Shadow1", @scenario)
        c = Enum.find(result.choices, &(row(&1, "SkillGemWhirlingBlades") && row(&1, "SkillGemEclipse")))
        assert c
        assert "SupportGemPin" in row(c, "SkillGemWhirlingBlades")["supports"]
        assert "SupportGemConceal" in row(c, "SkillGemShroud")["supports"]
        assert "SupportGemGloriousCarnage" in row(c, "SkillGemEclipse")["supports"] == (@scenario == :packs)
        refute "SupportGemConceal" in row(c, "SkillGemEclipse")["supports"]
        assert c.plan["allocated"]["63282"] || row(c, "SkillGemGrimBargain")
        assert c.plan["allocated"]["20159"]
        assert %{full: full, base: base} = event(c, :blades).facts
        assert full > base and base > 0
        assert event(c, :eclipse).facts.uses > 0
        assert event(c, :eclipse).facts.first in 1..300
        assert event(c, :eclipse).facts.uptime > 0
        assert %{metric: :eclipse, normal: paid, conservative: missed} = c.encounter.fight
        assert paid.first_ms > 0 and paid.first_ms + paid.uptime_ms <= 30_000
        assert paid.ambushes > 0 and paid.count > 0
        assert paid.spent.mana > event(c, :eclipse).facts.mana
        assert missed.count == 0 and missed.uptime_ms == 0
        assert replay(scope, c, %{"ambush" => "0"}) == missed
        assert %{count: 0, casts: 0} = replay(scope, c, %{"mana" => "300", "recovery" => "0"})

        data = knowledge(scope, c)
        rank = Progression.rank(c.draft.level)
        attack = interaction(data, {:skill, "SkillGemWhirlingBlades"}, rank)
        eclipse = interaction(data, {:skill, "SkillGemEclipse"}, rank)
        assert attack.triggers == [:ambush]
        assert attack.consumes == [:darkness_gain]
        assert eclipse.costs.glory_required == 100
        assert eclipse.modifies.darkness_drain_per_minute / 60 == event(c, :eclipse).facts.drain
        volley = event(c, :blades).facts
        factor = if volley.dual, do: 100 + attack.modifies.dual_percent, else: 100
        assert base == div(attack.modifies.base_knives * factor, 100)
        extra = volley.darkness * attack.modifies.knives_per_darkness
        assert full == div((attack.modifies.base_knives + extra) * factor, 100)
        playable(scope, c)
      end
    end

    test "Ritualist identifies a gated self-hit interaction without conferring access against #{scenario}", %{
      scope: scope
    } do
      for tree <- versions() do
        result = generate(scope, tree, "Huntress", "Huntress3", @scenario)
        refute Enum.any?(result.choices, & &1.plan["allocated"]["38813"])
        assert Enum.any?(result.issues, &(&1.reason == :ritual and String.contains?(&1.title, "Gloomform")))

        unlocked = generate(scope, tree, "Huntress", "Huntress3", @scenario, %{ritual_unlocked: true})
        c = Enum.find(unlocked.choices, &(event(&1, :swarm) && event(&1, :illusion)))
        assert c
        assert c.plan["allocated"]["38813"]
        assert {:ok, guide} = CharacterPlan.progression(scope, c)
        opening = hd(guide.stages)
        refute opening.snapshot["allocated"]["38813"]
        assert [%{"id" => attack, "supports" => [_]} | _] = opening.snapshot["skills"]
        assert attack == hd(c.plan["skills"])["id"]
        assert event(c, :swarm).facts.hits > 0
        assert event(c, :illusion).facts.conditional == event(c, :swarm).facts.hits
        assert event(c, :illusion).facts.incoming == 0
        assert %{metric: :self_hits, normal: sprint, conservative: brief} = c.encounter.fight
        assert sprint.count == event(c, :swarm).facts.hits
        assert brief.count < sprint.count and brief.count > 0
        assert replay(scope, c, %{"nearby" => "2"}) == brief
        assert %{count: 0, physical: {0, 0}} = replay(scope, c, %{"nearby" => "0", "incoming" => "10"})

        data = knowledge(scope, c)
        sprint = interaction(data, {:ascendancy, "38813"}, Progression.rank(c.draft.level))
        illusion = interaction(data, {:unique, "unique:38"}, 1)
        assert :ritual_unlock in sprint.conditions
        assert :self_hit_qualifies in illusion.conditions
        assert sprint.damage.ranges.physical_self_hit == event(c, :swarm).facts.base
        assert sprint.modifies.more_stun == event(c, :swarm).facts.more_stun
        assert sprint.modifies.more_stun == if(tree.version == "1.0.1", do: 300, else: 100)
        playable(scope, c)
      end
    end

    test "Knight finds an attacking Squire supported by a player link against #{scenario}", %{scope: scope} do
      for tree <- versions() do
        result = generate(scope, tree, "Duelist", "Duelist2", @scenario)
        c = Enum.find(result.choices, &(&1.squire && event(&1, :holyflame)))
        assert c
        assert c.plan["allocated"]["52006"]
        assert c.squire.attack == "SkillGemWhirlingAssault"
        refute row(c, c.squire.attack)
        assert event(c, :squire).facts.used == 1
        assert event(c, :squire).facts.shared > 0
        assert %{recipient: "Squire", player: 0, per_hit: added} = event(c, :holyflame).facts
        assert added > 0
        assert %{metric: :linked, normal: linked, conservative: separated} = c.encounter.fight
        assert linked.uptime_ms > 0 and linked.per_hit == added
        assert linked.first_ms + linked.uptime_ms <= 30_000
        assert separated.uptime_ms == 0 and separated.per_hit == 0
        assert replay(scope, c, %{"linked" => "0"}) == separated
        assert replay(scope, c, %{"used" => "0"}).uptime_ms == 0
        assert [%{key: :squire}] = linked.breakdown.rows
        refute separated.breakdown.total
        assert [squire] = linked.breakdown.formation.actors

        assert squire.linked ==
                 div(linked.first_ms + linked.uptime_ms, squire.interval) - div(linked.first_ms, squire.interval)

        assert squire.linked <= squire.hits
        {low, high} = event(c, :holyflame).facts.base
        expected = ((low + high) / 2 + added) * squire.linked * (100 + squire.increased) / 100 * squire.multiplier
        assert_in_delta linked.breakdown.total.total, expected, 0.0001
        refute replay(scope, c, %{"used" => "0", "squire_base" => "300"}).breakdown.total
        outside = replay(scope, c, %{"linked" => "0", "squire_base" => "100"})
        together = replay(scope, c, %{"squire_base" => "100"})
        assert_in_delta together.breakdown.total.total - outside.breakdown.total.total, expected, 0.0001

        data = knowledge(scope, c)
        link = interaction(data, {:unique, "unique:510"}, 1)
        squire = interaction(data, {:ascendancy, "52006"}, Progression.rank(c.draft.level))
        assert squire.owner == :squire
        assert link.owner == :linked_ally
        assert :ally_attack in link.requires
        assert link.damage.ranges.linked_fire == event(c, :holyflame).facts.base
        assert added == div(event(c, :holyflame).facts.life * link.modifies.player_life_percent, 100)
        assert event(c, :squire).facts.more == squire.modifies.recent_damage_percent
        playable(scope, c)
        assert {:ok, ws} = Explore.open(scope, c.plan["id"])
        params = %{"scenario" => to_string(@scenario), "squire_base" => "100"}
        assert {:ok, original} = Explore.encounter(scope, ws, :current, "1", params)
        refute original.fight && original.fight.metric == :linked
        helmet = Yap.ExploreFixtures.item("unique:510")
        assert {:ok, saved} = Explore.change(scope, ws, {:save, nil, helmet, "helmet", :current, "1"})
        assert {:ok, checked} = Explore.encounter(scope, saved, :current, "1", params)
        assert checked.fight.metric == :linked
        assert checked.fight.normal.breakdown.total.total > checked.fight.conservative.breakdown.total.total
      end
    end
  end
end
