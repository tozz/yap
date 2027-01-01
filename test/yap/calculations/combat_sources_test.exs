defmodule Yap.Calculations.CombatSourcesTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear, Gems}
  alias Yap.Calculations.{Combat, Interactions}
  alias Yap.Calculations.Combat.{Allies, ArmourBreak, Reservations, Roster, Sources}
  alias Yap.Calculations.Interactions.Context
  import Yap.ExploreFixtures

  defp context(plan, options \\ []) do
    items = Keyword.get(options, :items, %{})
    set = Keyword.get(options, :set, "1")
    level = Keyword.get(options, :level, 100)

    {:ok, input} =
      Calculations.prepare(plan, Gear.latest()["1.0.1"],
        equipment: %{level: level, items: items},
        weapon_set: set,
        viper_level: 20
      )

    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    # Resolve isolated mechanics on their actual class sockets. The featured
    # benchmark exercises connected plans and the save/reopen path.
    input =
      case options[:nodes] do
        nil ->
          input

        {class, asc, keys} ->
          {:ok, tree} = Yap.Trees.fetch(plan["revision"])

          {nodes, _} =
            Calculations.Passives.resolve(tree, input.gear, tree.classes[class], asc, Map.new(keys, &{&1, true}))

          ids = Calculations.Passives.granted_skills(nodes)

          %{
            input
            | passives: nodes,
              ascendancy: asc,
              granted_skills: ids,
              scaling: Map.merge(input.scaling, Gems.Scaling.fetch(input.scaling_revision, ids))
          }
      end

    input = %{input | attributes: Keyword.get(options, :attributes, input.attributes)}
    Context.build(input, Calculations.evaluate(input), plan["skills"], gems, Keyword.take(options, [:squire]))
  end

  defp socket(key, links \\ []) do
    %{"id" => key, "supports" => links, "set" => "all"}
  end

  defp replay(ctx, params) do
    assert {:ok, result} = Combat.compare(ctx, ctx, :rotation, params)
    result.right.output
  end

  test "a generated dagger and glove estimate uses only eligible target slots and applies linked speed once" do
    alias Yap.Calculations.Fight.Projection
    lead = "SkillGemViperStrike"
    plan = %{shadow([]) | "skills" => [socket(lead, ["SupportGemMartialTempoTwo"])]}
    base = "Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger9"
    items = %{"main1" => item("base:" <> base), "gloves" => item("unique:97")}
    ctx = context(plan, items: items, attributes: %{"str" => 300, "dex" => 300, "int" => 300})
    request = %{targets: ["main1", "gloves"], skills: [lead]}
    {input, report, projection} = Projection.prepare(ctx.input, ctx.report, request)
    assert %{low: 17, high: 35, interval: 556, speed: 4} = projection
    active = Context.build(input, report, plan["skills"], ctx.gems, []) |> Map.put(:projection, projection)
    assert Projection.interval(active, lead) == round(556 * 10_000 / (85 * 124))
    assert ctx.items["main1"].damage == %{} and ctx.items["gloves"].values == %{}

    {_, _, held} = Projection.prepare(ctx.input, ctx.report, %{request | targets: ["main1"]})
    assert held.speed == 0
    assert {_, _, nil} = Projection.prepare(ctx.input, ctx.report, %{request | targets: ["gloves"]})
    assert {_, _, nil} = Projection.prepare(ctx.input, ctx.report, %{request | skills: ["SkillGemWhirlingBlades"]})
    source = ctx.input
    changed = put_in(source.gear["bases"][base]["implicits"], ["Unconfirmed"])
    assert {_, _, nil} = Projection.prepare(changed, ctx.report, request)
    measured = put_in(source.equipment.items["main1"].damage, %{"fire" => %{"min" => 20, "max" => 30}})
    assert {^measured, _, nil} = Projection.prepare(measured, ctx.report, request)

    # A measured owned hand and an unowned speed roll can be combined.
    {copy, _, gloves} = Projection.prepare(measured, Calculations.evaluate(measured), %{request | targets: ["gloves"]})
    assert copy.equipment.items["main1"] == measured.equipment.items["main1"]
    assert copy.equipment.items["gloves"].values[:attack_speed] == 4
    assert gloves == %{speed: 4}
    assert Projection.note(%{projection: gloves}) =~ "4%"
    refute Projection.note(%{projection: gloves}) =~ "unmodified"
  end

  test "one timeline includes hits at the end of a bucket and only the active part of a period" do
    hits = Sources.hits(:attack, "Strike", [{0, 100}, {3000, 10}, {3001, 50}, {30000, 12}, {30001, 100}])
    dot = Sources.periods(:cloud, "Cloud", [{2000, 3500, 10}, {29000, 32000, 7}])
    combined = Sources.combine([hits, dot])
    assert combined.buckets == [20.0, 55.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 19.0]
    assert combined.opening == 20
    assert combined.total == 94
    assert combined.sustain == 94 / 30
    refute Sources.combine([])
    assert Sources.combine([Sources.hits(:known, "Known", [])]).total == 0
  end

  test "the pack reserves once, mitigation applies per wolf and player-only bonuses stay on the player" do
    ctx = context(spirit_walker())

    a =
      replay(ctx, %{
        "wolves_base" => "100",
        "wolves_ms" => "500",
        "wolves_seconds" => "2",
        "beast_spirit" => "20",
        "target_armour" => "1120"
      })

    refute a.total
    group = a.breakdown.formation
    assert [%{count: 6, hits: 24} = wolves, beast] = group.actors
    assert group.budget.spent == 37 + 20
    refute group.budget.issue
    refute beast.source
    assert_in_delta wolves.source.total, 24 * 112 / 2, 0.0001
    assert a.breakdown.total.opening == a.breakdown.total.total
    assert a.breakdown.total.total == wolves.source.total

    boosted = update_in(ctx.totals, &Map.merge(&1, %{physical_damage: 400, attack_speed: 200, melee_damage: 80}))
    assert replay(boosted, %{"wolves_base" => "100"}).breakdown == replay(ctx, %{"wolves_base" => "100"}).breakdown

    faster = put_in(ctx.stats["companion_attack_speed_+%"], 50)
    b = replay(faster, %{"wolves_base" => "100", "wolves_ms" => "600", "wolves_seconds" => "3"})
    assert hd(b.breakdown.formation.actors).hits == 7 * 6
  end

  test "unconfirmed, underfunded and observed parties cannot double-count or supply unused sockets" do
    ctx = context(spirit_walker())
    a = replay(ctx, %{"beast_base" => "120"})
    assert a.breakdown.formation.budget.unknown == ["Tame Beast"]
    refute a.breakdown.total
    b = replay(ctx, %{"beast_base" => "120", "wolves_base" => "10", "beast_spirit" => "35", "ally" => "25"})
    assert %{blocked: true, spent: 72, missing: 12} = b.breakdown.formation.budget
    refute b.breakdown.total
    c = replay(ctx, %{"beast_spirit" => "5", "wolves_base" => "20", "ally" => "25", "uptime" => "5"})
    assert [%{key: :observed}] = c.breakdown.rows
    assert c.breakdown.total.total == 125
    assert c.breakdown.total.opening == 75
    assert c.breakdown.override

    other = context(spirit_walker(), set: "2")
    {:ok, result} = Combat.compare(ctx, other, :sets, %{"wolves_base" => "100", "other_beast_base" => "15"})
    assert result.left.output.breakdown.total.total > 0
    refute result.right.output.breakdown.total
    assert [%{id: :wolves}] = result.right.output.breakdown.formation.actors
    refute Enum.any?(result.fields, &(&1.key == :other_beast_base))
    assert {:error, {:field, _}} = Combat.compare(ctx, other, :sets, %{"other_wolves_ms" => "99"})
  end

  test "only the active host receives linked minion multipliers, including a prohibition" do
    rows = [
      socket("SkillGemWolfPack", ["SupportGemFeedingFrenzyTwo"]),
      socket("SkillGemRhoaMount", ["SupportGemMeatShield"])
    ]

    ctx = context(%{spirit_walker() | "skills" => rows})
    a = replay(ctx, %{"wolves_base" => "100", "rhoa_base" => "100", "spirit" => "200"})
    assert [wolf, rhoa] = a.breakdown.formation.actors
    assert wolf.multiplier == 1.35 and rhoa.multiplier == 0.65
    assert_in_delta wolf.source.total, 30 * 6 * 112 * 1.35, 0.001
    assert_in_delta rhoa.source.total, 30 * 112 * 0.65, 0.001
    ctx = context(%{spirit_walker() | "skills" => [socket("SkillGemWolfPack", ["SupportGemBrutusBrain"])]})
    group = replay(ctx, %{"wolves_base" => "100"}).breakdown.formation
    assert hd(group.actors).stopped =~ "prevents"
    refute group.total
    refute replay(ctx, %{"ally" => "100"}).breakdown.total
  end

  test "summoned skeletons have a per-member price and no companion weapon inheritance" do
    ctx = context(%{shadow() | "skills" => [socket("SkillGemSkeletalSniper")]})
    assert [%{companion: false}] = roster = Roster.active(ctx)
    ctx = put_in(ctx.report.companion_damage, %{source: :displayed, added: %{"physical" => {200, 400}}})
    ctx = update_in(ctx.totals, &Map.merge(&1, %{minion_damage: 10, companion_damage: 100}))
    setup = Allies.prepare(ctx, roster, %{snipers_base: 100, snipers_count: 3, spirit: 90})
    assert %{spent: 90, unknown: [], blocked: false} = setup.budget
    assert [%{hits: 90, count: 3} = squad] = Allies.run(setup, nil).actors
    assert_in_delta squad.source.total, 9900, 0.0001
    b = replay(ctx, %{"snipers_base" => "100", "snipers_count" => "4", "spirit" => "90"})
    assert b.breakdown.formation.budget.blocked
    refute b.breakdown.total
    assert Roster.active(context(%{shadow() | "skills" => [socket("SkillGemSkeletalCleric")]})) == []
  end

  test "a distinct socket or missing rank cannot impersonate a pack" do
    ctx = context(spirit_walker())
    wrong = put_in(ctx.skills["WolfPackPlayer"].key, "SkillGemRhoaMount")
    assert [%{id: :beast}] = Roster.active(wrong)
    missing = put_in(ctx.skills["WolfPackPlayer"].rank, 999)
    assert [%{id: :beast}] = Roster.active(missing)
    assert [] == Roster.active(put_in(ctx.report.blockers[:reservation], ["No Spirit"]))
  end

  test "only later contacts benefit from a paid armour break on the same enemy, until expiry" do
    model = %{armour: 1200, amount: 800, duration: 15000, packs: true}
    hits = [%{at: 1000, kind: :attack, target: 0}, %{at: 2000, kind: :attack, target: 0}]
    packs = ArmourBreak.timeline(model, hits)
    assert ArmourBreak.at(packs, 1000, 1200) == 1200
    assert ArmourBreak.at(packs, 2000, 1200) == 400
    assert ArmourBreak.at(packs, 3000, 1200) == 0
    assert ArmourBreak.at(packs, 3001, 1200) == 1200
    boss = ArmourBreak.timeline(%{model | packs: false}, hits)
    assert ArmourBreak.at(boss, 16_000, 1200) == 0
    assert ArmourBreak.at(boss, 17_001, 1200) == 1200
    assert ArmourBreak.timeline(model, []) == []
  end

  test "a funded mixed party includes eligible minions in an observed rate, even without companions" do
    sniper = socket("SkillGemSkeletalSniper")
    ctx = context(%{shadow() | "skills" => [sniper]})
    assert [%{key: :observed, total: 750.0}] = replay(ctx, %{"ally" => "25"}).breakdown.rows
    rows = [socket("SkillGemWolfPack", ["SupportGemBrutusBrain"]), sniper]
    ctx = context(%{spirit_walker() | "skills" => rows})
    assert [%{key: :observed, name: name}] = replay(ctx, %{"spirit" => "250", "ally" => "100"}).breakdown.rows
    assert name =~ "Skeletal"
    refute name =~ "Wolf Pack"
  end

  test "a beast with unknown final cost still needs its linked Spirit" do
    plan = put_in(spirit_walker(), ["skills", Access.at(1), "supports"], ["SupportGemTangmazusThurible"])
    ctx = context(plan)
    low = replay(ctx, %{"spirit" => "37", "wolves_base" => "100"})
    assert low.breakdown.formation.budget.spent == 37 + 19
    assert low.breakdown.formation.budget.blocked
    refute low.breakdown.total
    funded = replay(ctx, %{"spirit" => "150", "beast_spirit" => "50", "wolves_base" => "100"})
    assert funded.breakdown.formation.budget.spent == 37 + 50
    assert funded.breakdown.total.total > 0
  end

  test "transformed skeletons disappear and reservation modifiers keep their own scope" do
    sniper = socket("SkillGemSkeletalSniper")
    plan = %{shadow([]) | "skills" => [sniper]}
    ctx = context(plan, nodes: {"Witch", "Witch3b", ~w(51142 26085)})
    assert Roster.active(ctx) == []
    ctx = context(plan, nodes: {"Witch", "Witch3b", ~w(51142)})
    assert [%{id: :snipers}] = Roster.active(ctx)
    ctx = context(%{plan | "skills" => [sniper, socket("SkillGemWindDancer")]}, nodes: {"Druid", "Druid1", ~w(61942)})
    group = replay(ctx, %{"snipers_base" => "100", "spirit" => "60"}).breakdown.formation
    assert group.budget.spent == 90
    assert group.budget.blocked

    for {id, n} <- [{"SkillGemRhoaMount", 50}, {"SkillGemWolfPack", 60}] do
      ctx = context(%{plan | "skills" => [socket(id)]}, nodes: {"Mercenary", "Mercenary1", ~w(29162 15044)})
      group = replay(ctx, %{"spirit" => "50"}).breakdown.formation
      assert group.budget.spent == n
      assert group.budget.blocked == n > 50
    end
  end

  test "a failed opening cast leaves independent hits, an impossible Life reservation leaves none" do
    rows = [
      socket("SkillGemWolfPack"),
      socket("SkillGemDespair"),
      socket("SkillGemWindDancer", ["SupportGemAtzirisCommunion"])
    ]

    ctx = context(%{shadow([]) | "skills" => rows})
    focus = %{effect: :lead, skills: ["SkillGemWolfPack"], extra: ["SkillGemDespair"], spirit: 100}
    params = %{"life" => "100", "reserved" => "100", "mana" => "1", "wolves_base" => "100"}

    assert %{count: 0, stopped: "No Life" <> _, breakdown: %{total: nil}} =
             Interactions.run(ctx, params, focus).fight.normal

    run = Interactions.run(ctx, Map.put(params, "reserved", "1"), focus).fight.normal
    assert run.stopped =~ "Mana"
    assert run.count == 6 * 30
    assert run.breakdown.total.total == 18000
  end

  test "Squire Cold conversion applies to the base hit, independent of both added damage effectiveness and the player" do
    for {attack, damage} <- [{"SkillGemIceStrike", 40}, {"SkillGemWhirlingAssault", 100}, {"SkillGemRollingSlam", 100}] do
      ctx =
        context(%{shadow([]) | "skills" => [socket("SkillGemWarBanner")]},
          nodes: {"Duelist", "Duelist2", ~w(52006)},
          squire: attack
        )

      params = %{"squire_base" => "100", "squire_seconds" => "1", "squire_effect" => "0", "target_elemental" => "75"}
      actor = hd(replay(ctx, params).breakdown.formation.actors)
      assert_in_delta actor.source.total, damage * 1.2, 0.0001
      refute replay(ctx, Map.merge(params, %{"used" => "0", "ally" => "100"})).breakdown.total
    end
  end

  test "companion-only gains use the same base once and never reach other minions" do
    rows = [socket("SkillGemWolfPack"), socket("SkillGemSkeletalSniper")]
    ctx = context(%{shadow([]) | "skills" => rows}, nodes: {"Huntress", "Huntress2", ~w(52568 47853)})

    params = %{
      "wolves_base" => "100",
      "wolves_seconds" => "1",
      "snipers_base" => "100",
      "snipers_seconds" => "1",
      "spirit" => "200"
    }

    [wolves, snipers] = replay(ctx, params).breakdown.formation.actors
    assert_in_delta wolves.source.total, 124 * 6, 0.001
    assert_in_delta snipers.source.total, 100, 0.001
    resisted = Map.merge(params, %{"target_elemental" => "75", "target_chaos" => "50"})
    assert_in_delta hd(replay(ctx, resisted).breakdown.formation.actors).source.total, 109 * 6, 0.001
  end

  test "Armour Breaker checks both Demolisher tiers and respects Hulking Form and duration" do
    mace =
      item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1")
      |> Map.put("damage", %{"physical" => %{"min" => 60, "max" => 80}})

    for {support, n} <- [{"SupportGemDemolisher", 7377}, {"SupportGemDemolisherTwo", 8360}] do
      plan = %{shadow([]) | "skills" => [socket("SkillGemArmourBreaker", [support])]}
      ctx = context(plan, items: %{"main1" => mace})
      row = ctx.skills["ArmourBreakerPlayer"]
      values = %{target_armour: 5000, target_elemental: 0, target_chaos: 0, scenario: "boss"}
      model = ArmourBreak.prepare(%{row: row, ctx: ctx, rank: 20}, values)
      assert model.amount == n
      assert model.parts
      empowered = context(plan, items: %{"main1" => mace}, nodes: {"Warrior", "Warrior1", ~w(30115 42111 22626)})
      assert Context.stat(empowered, :armour_break_amount) == 30
      improved = ArmourBreak.prepare(%{row: row, ctx: empowered, rank: 20}, values)
      assert improved.amount > n
      assert improved.duration == 30_000
      windows = ArmourBreak.timeline(improved, [%{kind: :attack, at: 1000, target: 0}])
      assert ArmourBreak.at(windows, 20000, 5000) == 0
    end
  end

  test "activation and cost evidence must survive for both the ambush and burst" do
    ctx =
      context(%{shadow([]) | "skills" => [socket("SkillGemViperStrike")]},
        items: %{"main1" => measured_dagger(physical: {25, 100})}
      )

    attack = Combat.Attack.select(ctx, "SkillGemViperStrike")
    [main, nova] = attack.row.effects
    stats = ["stat_sets", Access.at(1), "static", "stats"]

    changed = [
      [pop_in(main, stats) |> elem(1), nova],
      [update_in(main, stats, &[%{"id" => "base_osm_duration", "type" => "constant", "value" => 1} | &1]), nova],
      [main, put_in(nova, ["per_level", "20", "costs"], %{"Mana" => 20})],
      [main, put_in(nova, ["per_level", "20", "cooldown"], 5000)]
    ]

    assert Combat.VirulentBurst.fields(attack) != []
    for effects <- changed, do: assert(Combat.VirulentBurst.fields(put_in(attack.row.effects, effects)) == [])
  end

  test "minion Physical, elemental and Chaos gains use only the damage left after conversion" do
    plan = %{shadow([]) | "skills" => [socket("SkillGemWolfPack"), socket("SkillGemSkeletalSniper")]}
    ctx = context(plan, nodes: {"Witch", "Witch1", ~w(49088 30720 53910)})

    params = %{
      "wolves_base" => "100",
      "wolves_seconds" => "1",
      "snipers_base" => "100",
      "snipers_seconds" => "1",
      "spirit" => "250"
    }

    for actor <- replay(ctx, params).breakdown.formation.actors do
      assert_in_delta actor.source.total, 140 * actor.count, 0.0001
    end

    ctx =
      context(%{plan | "skills" => [socket("SkillGemWarBanner")]},
        nodes: {"Duelist", "Duelist2", ~w(52006 49088 30720 53910)},
        squire: "SkillGemIceStrike"
      )

    [squire] = replay(ctx, %{"squire_base" => "100", "squire_seconds" => "1"}).breakdown.formation.actors
    assert_in_delta squire.source.total, 1.2 * (20 * 1.3 + 80 + 20 * 0.1 + 80 * 0.2), 0.0001
  end

  test "a Squire link requires a compatible party on a reopened loadout" do
    items = %{
      "helmet" => item("unique:510"),
      "body" => item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"str" => 80, "int" => 80})
    }

    opts = [items: items, nodes: {"Duelist", "Duelist2", ~w(15395 52006)}, squire: "SkillGemWhirlingAssault"]

    for {key, active} <- [{"SkillGemWarBanner", true}, {"SkillGemWolfPack", false}] do
      ctx = context(%{shadow([]) | "skills" => [socket(key)]}, opts)
      result = Interactions.run(ctx, %{"spirit" => "200"}, :equipped).fight
      assert result.metric == :linked
      assert result.normal.uptime_ms > 0 == active
      assert result.normal.per_hit > 0 == active
      assert result.normal.spent.mana > 0 == active
      assert is_map(result.normal.breakdown.total) == active
    end
  end

  test "losing the only measured Squire hit prevents a comparison with an empty subtotal" do
    alias Yap.Calculations.Fight
    alias Yap.Calculations.Fight.Delivery

    items = %{
      "helmet" => item("unique:510"),
      "body" => item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"str" => 80, "int" => 80})
    }

    opts = [items: items, nodes: {"Duelist", "Duelist2", ~w(15395 52006)}, squire: "SkillGemWhirlingAssault"]
    ctx = context(%{shadow([]) | "skills" => [socket("SkillGemWarBanner")]}, opts)
    values = %{"spirit" => "200", "mana" => "1", "recovery" => "0", "action_ms" => "500"}
    fast = put_in(ctx.stats["minion_attack_and_cast_speed_+%"], 20)
    a = Interactions.run(fast, values, :equipped)
    b = Interactions.run(ctx, values, :equipped)
    assert a.fight.normal.uptime_ms in 330..350
    assert Delivery.measure(a.fight).damage > 0
    assert is_nil(Delivery.measure(b.fight))
    assert {basis, _, _} = Fight.quality(a)
    refute match?({^basis, _, _}, Fight.quality(b))
    refute Fight.preserves?(a, b)
    assert Delivery.restored?(b.fight, a.fight)
  end

  test "a solo attack reserves the same adjusted Spirit in Combat and the equipped replay" do
    plan = %{shadow([]) | "skills" => [socket("SkillGemViperStrike"), socket("SkillGemWindDancer")]}
    items = %{"main1" => measured_dagger(physical: {20, 50})}

    for {nodes, available, spent} <- [{~w(37778), 30, 38}, {~w(29162 15044), 15, 15}] do
      ctx = context(plan, nodes: {"Mercenary", "Mercenary1", nodes}, items: items)
      params = %{"spirit" => to_string(available), "resources" => "limited"}
      assert {:ok, combat} = Combat.compare(ctx, ctx, :rotation, params)
      assert combat.right.reservations == spent
      assert Enum.find(combat.fields, &(&1.key == :spirit)).value == available
      assert combat.right.accountable == available >= spent

      if available < spent do
        assert Enum.any?(combat.right.issues, &(&1 =~ "Need 8 more Spirit"))
      end

      fight = Interactions.run(ctx, params, :equipped).fight
      assert fight.spirit == spent
      assert fight.normal.count > 0 == available >= spent
      assert fight.uncertain == available < spent
    end
  end

  test "a non-attacking Skeleton has a per-member minimum even without any fixed reservations" do
    items = %{"main1" => measured_dagger(physical: {20, 50})}

    for {key, amount} <- [
          {"SkillGemSkeletalFrostMage", 41},
          {"SkillGemSkeletalStormMage", 40},
          {"SkillGemSkeletalCleric", 21}
        ] do
      plan = %{shadow([]) | "skills" => [socket("SkillGemViperStrike"), socket(key)]}
      ctx = context(plan, level: 64, items: items)
      assert Roster.active(ctx) == []
      assert ctx.cost.base == 0

      for available <- [amount - 1, amount] do
        params = %{"spirit" => to_string(available), "resources" => "limited"}
        assert {:ok, combat} = Combat.compare(ctx, ctx, :rotation, params)
        assert combat.right.reservations == amount
        fight = Interactions.run(ctx, params, :equipped).fight
        assert fight.spirit == amount
        assert fight.normal.count > 0 == available >= amount
        # Additional summons and caster damage remain unverified.
        assert fight.uncertain
        assert fight.reservation.unknown == [ctx.gems[key]["name"]]
      end
    end
  end

  test "a caster's linked rank, extra Spirit and efficiency apply once alongside Sacrifice" do
    mage = socket("SkillGemSkeletalFrostMage", ~w(SupportGemMinionMastery SupportGemClarity))
    rows = [mage, socket("SkillGemSacrifice"), socket("SkillGemDetonateDead")]
    ctx = context(%{shadow([]) | "skills" => rows}, level: 90)
    assert ctx.skills["SummonSkeletalFrostMagesPlayer"].rank == 21
    assert %{spent: 108, missing: 1} = Reservations.assess(ctx, %{spirit: 107}, [])
    efficient = put_in(ctx.totals[:reservation], 10)
    assert %{spent: 99, missing: 0} = Reservations.assess(efficient, %{spirit: 99}, [])

    missing = put_in(ctx.skills["SummonSkeletalFrostMagesPlayer"].rank, 999)
    assert %{spent: 70, unknown: ["Skeletal Frost Mage"]} = Reservations.assess(missing, %{spirit: 70}, [])
    other_set = context(%{shadow([]) | "skills" => [%{mage | "set" => "2"} | tl(rows)]})
    assert %{spent: 60, unknown: []} = Reservations.assess(other_set, %{spirit: 60}, [])
  end

  test "turning skeletons into buffs removes sacrifice, revival and attacking ally interactions" do
    for {keys, event} <- [
          {~w(SkillGemSkeletalFrostMage SkillGemSacrifice SkillGemDetonateDead), :sacrificed_skeleton},
          {~w(SkillGemSkeletalBrute SkillGemSkeletalCleric), :reviving_skeleton},
          {~w(SkillGemSkeletalSniper SkillGemWarBanner SkillGemViperStrike), :war_banner}
        ] do
      items = %{"main1" => measured_dagger(physical: {20, 50})}
      plan = %{shadow([]) | "skills" => Enum.map(keys, &socket/1)}
      enabled = context(plan, items: items)
      replaced = context(plan, nodes: {"Witch", "Witch3b", ["26085"]}, items: items)

      usable = fn ctx ->
        Enum.any?(Interactions.Pairings.find(ctx), &match?({%{event: ^event}, {:ok, _}}, &1))
      end

      assert usable.(enabled)
      refute usable.(replaced)
      assert Roster.active(replaced) == []
      budget = Reservations.assess(replaced, %{spirit: 120}, [])
      assert budget.spent == replaced.cost.base
      assert budget.unknown != []
    end
  end

  test "an unavailable selected attack keeps independent ally damage without ranking the lost attack" do
    key = "SkillGemViperStrike"
    plan = %{shadow([]) | "skills" => [socket(key), socket("SkillGemWolfPack")]}
    first = context(plan, items: %{"main1" => measured_dagger(physical: {20, 50})})
    missing = context(plan)

    params = %{
      "goal" => "combined",
      "attack_ms" => "1000",
      "wolves_base" => "100",
      "spirit" => "250",
      "other_wolves_base" => "100",
      "other_spirit" => "250",
      "recommend" => "true"
    }

    assert {:ok, change} = Combat.compare(first, missing, :change, params, key)
    assert Allies.combined(change.left)
    assert change.right.output.breakdown.total.total == 18_000
    refute Allies.combined(change.right)
    refute change.summary =~ "more combined"
    assert {:ok, blocked} = Combat.compare(missing, missing, :rotation, params, key)
    assert Enum.all?(blocked.recommendations, &is_nil(&1.best))
    assert {:ok, party} = Combat.compare(missing, missing, :rotation, params, "idle")
    assert Allies.combined(party.right).sustain == 600
    assert Enum.all?(party.recommendations, &(&1.best.combined == 600))
  end

  test "a fully blocked player attack cannot gain a combat score from the wolves alone" do
    plan = %{shadow([]) | "skills" => [socket("SkillGemViperStrike"), socket("SkillGemWolfPack")]}
    first = context(plan, items: %{"main1" => measured_dagger(physical: {20, 50})})
    params = %{"mana" => "1", "recovery" => "0", "wolves_base" => "100", "spirit" => "250"}
    result = Interactions.run(first, params, :equipped)
    assert result.fight.normal.breakdown.total.total == 18_000
    assert Yap.Calculations.Fight.Delivery.blocked?(result.fight)
    refute Yap.Calculations.Fight.quality(result)
  end

  test "an unpriced channel leaves a saved build's independently measured companions available" do
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
    items = %{"main1" => item(bow)}
    params = %{"spirit" => "250", "wolves_base" => "100"}
    rows = [socket("SkillGemWolfPack"), socket("SkillGemSnipe")]
    ctx = context(%{shadow([]) | "skills" => rows}, items: items)
    request = %{effect: :lead, skills: ["SkillGemSnipe", "SkillGemWolfPack"], extra: [], spirit: 60}

    for focus <- [request, :equipped] do
      result = Interactions.run(ctx, params, focus)
      assert %{metric: :companions, normal: %{count: 180, breakdown: %{total: %{total: total}}}} = result.fight
      assert total == 18_000
      assert result.fight.other.normal.breakdown.total.total == total
      assert Enum.any?(result.fields, &(&1.key == :wolves_base))
      assert result.fight.unpriced_attack == "Snipe"
      refute Yap.Calculations.Fight.quality(result)
    end
  end

  test "pre-marked uptime uses an affordable Mark regardless of socket order" do
    items = %{
      "main1" => item("unique:443", %{"spirit" => 162, "marked_companion_damage" => 50}),
      "body" => item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 5})
    }

    marks = [socket("SkillGemSnipersMark"), socket("SkillGemVoltaicMark", ["SupportGemInspirationTwo"])]
    params = %{"marked_seconds" => "30", "wolves_base" => "100", "mana" => "60"}

    for order <- [marks, Enum.reverse(marks)] do
      ctx = context(%{shadow([]) | "skills" => [socket("SkillGemWolfPack") | order]}, items: items)
      result = Interactions.run(ctx, params, :equipped).fight.normal.breakdown
      assert result.total.total == 27_000
      refute result.formation.mark_issue
    end
  end

  test "Inspiring Ally applies companion increases once to the player's strike and poison" do
    rows = [socket("SkillGemWolfPack"), socket("SkillGemViperStrike")]
    items = %{"main1" => measured_dagger(physical: {20, 50})}
    params = %{"spirit" => "250", "wolves_base" => "100", "attack_ms" => "1000"}

    measure = fn keys ->
      ctx = context(%{shadow([]) | "skills" => rows}, nodes: {"Duelist", "Duelist2", keys}, items: items)
      replay(ctx, params)
    end

    base = measure.([])
    boosted = measure.(~w(15395))
    shared = measure.(~w(15395 16150))
    assert base.direct == boosted.direct
    assert boosted.breakdown.formation.total == shared.breakdown.formation.total
    assert_in_delta shared.direct, base.direct * 1.15, 0.0001
    assert_in_delta shared.ordinary, base.ordinary * 1.15, 0.0001
  end

  test "only affordable Marks can supply a pre-marked target bonus" do
    items = %{
      "main1" => item("unique:443", %{"spirit" => 162, "marked_companion_damage" => 50}),
      "body" => item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"int" => 5})
    }

    row = socket("SkillGemWolfPack")
    ctx = context(%{shadow([]) | "skills" => [row, socket("SkillGemSnipersMark")]}, items: items)
    params = %{"marked_seconds" => "30", "wolves_base" => "100"}
    assert Interactions.run(ctx, params, :equipped).fight.normal.breakdown.total.total == 27000
    poor = Interactions.run(ctx, Map.put(params, "mana", "1"), :equipped).fight.normal.breakdown
    assert poor.total.total == 18000
    assert poor.formation.mark_issue =~ "Mana"
    no_mark = context(%{shadow([]) | "skills" => [row]}, items: items)
    assert Roster.marks(no_mark) == []
    assert Interactions.run(no_mark, params, :equipped).fight.normal.breakdown.total.total == 18000

    rows = [
      row,
      socket("SkillGemSnipersMark", ["SupportGemLifetap"]),
      socket("SkillGemWindDancer", ["SupportGemAtzirisCommunion"])
    ]

    ctx =
      context(%{shadow([]) | "skills" => rows}, items: items, nodes: {"Witch", "Witch1", ~w(7793 18348 46016 24039)})

    scarce = Interactions.run(ctx, Map.merge(params, %{"life" => "1000", "reserved" => "600"}), :equipped).fight
    assert scarce.pools.max_life == 70
    assert scarce.normal.breakdown.total.total == 18000

    assert Interactions.run(ctx, Map.merge(params, %{"life" => "1100", "reserved" => "600"}), :equipped).fight.normal.breakdown.total.total ==
             27000
  end

  test "Heft scales the maximum of the physical gain on a known transfer" do
    ctx = context(%{shadow([]) | "skills" => [socket("SkillGemWolfPack", ~w(SupportGemHeft SupportGemBrutality))]})

    for {type, n} <- [{"physical", 143.75}, {"fire", 78.75}] do
      ctx = put_in(ctx.report.companion_damage, %{source: :displayed, added: %{type => {100, 100}}})
      out = replay(ctx, %{"wolves_seconds" => "1"})
      assert_in_delta out.breakdown.total.total, 6 * n, 0.0001
    end
  end

  test "a conditional gain needs an earlier hit that fully broke armour and sharing needs its passive" do
    mace =
      item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1")
      |> Map.put("damage", %{"physical" => %{"min" => 60, "max" => 80}})

    trial = fn keys, armour, links ->
      ctx =
        context(%{shadow([]) | "skills" => [socket("SkillGemArmourBreaker", links)]},
          items: %{"main1" => mace},
          nodes: {"Duelist", "Duelist2", keys}
        )

      replay(ctx, %{"attack_ms" => "1000", "target_armour" => to_string(armour)})
    end

    base = trial.([], 1000, [])
    assert base.armour_broken and base.direct > 0
    assert trial.(["30136"], 1000, []).direct > base.direct
    assert trial.(["30136"], 0, []).direct == trial.([], 0, []).direct
    assert trial.(["15395"], 1000, []).direct == base.direct
    assert_in_delta trial.(["15395", "16150"], 0, []).direct, trial.([], 0, []).direct * 1.15, 0.0001

    for link <- ~w(SupportGemRage SupportGemRageTwo SupportGemRageThree SupportGemBreakPosture) do
      assert trial.([], 1000, [link]).direct == base.direct
    end

    for roll <- [%{}, %{"melee_ranks" => 2}] do
      tide = item("unique:334", roll) |> Map.put("damage", %{"physical" => %{"min" => 200, "max" => 200}})

      ctx =
        context(%{shadow([]) | "skills" => [socket("SkillGemArmourBreaker")]},
          items: %{"main1" => tide},
          attributes: %{"str" => 300, "int" => 10, "dex" => 10}
        )

      output = replay(ctx, %{"target_armour" => "7000"})
      assert output.armour_broken == (roll != %{})
      assert is_number(output.direct) == (roll != %{})
    end
  end

  test "only connected dashes and empowered attacks add a burst, without another ordinary slot" do
    ctx =
      context(%{shadow([]) | "skills" => [socket("SkillGemViperStrike")]},
        items: %{"main1" => measured_dagger(physical: {25, 100})}
      )

    base = replay(ctx, %{})
    burst = replay(ctx, %{"dash_burst" => "1", "empowered" => "3"})
    assert base.poison.triggered == 0
    assert burst.poison.triggered == 4
    assert burst.poison.peak == 1
    assert burst.ordinary == base.ordinary
    assert burst.poison.uptime_ms == 29_500
    assert_in_delta burst.total - base.total, 4 * hd(ctx.report.viper.hands).burst.total, 0.0001
    packs = replay(ctx, %{"scenario" => "packs", "dash_burst" => "1", "empowered" => "3", "attack_ms" => "1500"})
    assert packs.poison.triggered == 12
    assert packs.poison.uptime_ms == 15000
    assert packs.poison.expired == 0
    limited = replay(ctx, %{"empowered" => "5", "attack_ms" => "5000"})
    assert limited.poison.triggered == 2
    assert_in_delta limited.total, limited.direct + limited.ordinary + limited.virulent, 0.0001

    assert replay(ctx, %{"scenario" => "packs", "empowered" => "5", "dash_burst" => "1", "attack_ms" => "5000"}).poison.triggered ==
             6

    focus = %{effect: :lead, skills: ["SkillGemViperStrike"], extra: [], spirit: 60}
    result = Interactions.run(ctx, %{"dash_burst" => "1", "empowered" => "3", "mana" => "10000"}, focus)
    assert result.fight.normal.poison.triggered == 13
    assert result.fight.other.normal.poison.triggered == 4
  end

  test "Lethal Venom blocks an immediate burst poison and hand selection never produces two bursts" do
    items = %{"main1" => measured_dagger(physical: {10, 10}), "off1" => measured_dagger(physical: {200, 200})}
    plan = %{shadow([]) | "skills" => [socket("SkillGemViperStrike")]}
    ctx = context(plan, items: items)
    weak = replay(ctx, %{"dash_burst" => "1"})
    strong = replay(ctx, %{"dash_burst" => "1", "burst_hand" => "2", "empowered" => "2"})
    assert strong.poison.triggered == 3 and strong.poison.peak == 2
    assert strong.poison.burst_poison > 0
    assert strong.ordinary > weak.ordinary
    assert strong.total == strong.breakdown.total.total
    poison = %{ctx.report.viper | lethal: true, limit: 1, reapply: 50}
    lethal = replay(put_in(ctx.report.viper, poison), %{"dash_burst" => "1", "burst_hand" => "2"})
    assert lethal.poison.blocked > lethal.attacks
    assert lethal.poison.burst_poison == 0
    assert lethal.poison.triggered == 1
  end
end
