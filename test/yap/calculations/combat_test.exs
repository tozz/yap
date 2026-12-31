defmodule Yap.Calculations.CombatTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear, Gems}
  alias Yap.Calculations.Combat.{Damage, Defence, Findings, Mitigation, Poison, Pool, Timeline}
  alias Yap.Calculations.Interactions.{Context, Resources}
  alias Yap.Calculations.WeaponDamage
  import Yap.ExploreFixtures

  defp sample(overrides \\ %{}, stats \\ %{}, totals \\ %{}) do
    ratings = Map.merge(%{life: 1000, armour: 0, evasion: 0, shield: 0, status: %{}}, overrides)
    %{report: %{ratings: ratings}, stats: stats, totals: totals, skills: %{}, cost: %{life: []}}
  end

  defp values(changes) do
    Map.merge(
      %{
        type: "physical",
        hit: 100,
        interval: 2,
        recovery: 0,
        mana: 1000,
        regen: 0,
        resist: 0,
        chaos: 0,
        accuracy: 500,
        resources: "open",
        scenario: "boss",
        target_chaos: 0
      },
      changes
    )
  end

  defp defence(ctx, changes \\ %{}, actions \\ []) do
    Defence.evaluate(ctx, %{actions: actions}, values(changes))
  end

  test "an exact lethal hit is excluded and avoidance never inflates the maximum" do
    plain = defence(sample())
    assert plain.max_hit == 999
    assert plain.survived == 9
    assert plain.lethal == 20_000
    evaded = defence(sample(%{evasion: 2000}))
    assert evaded.avoided == 47
    assert evaded.max_hit == plain.max_hit
    assert evaded.lethal == plain.lethal
    heavy = sample(%{armour: 10_000})
    assert defence(heavy, %{hit: 1000}).taken == 500.0
    assert defence(heavy).max_hit == 1618

    for hit <- [0, 10, 100, 1000] do
      assert_in_delta Damage.after_armour(hit, 1_000_000, 0.9), hit * 0.1, 0.001
    end
  end

  test "shield, chaos immunity, resistance caps and bypass are priced independently" do
    ctx = sample(%{shield: 300})
    assert defence(ctx).max_hit == 1299
    assert defence(ctx, %{type: "chaos"}).max_hit == 1149
    assert defence(ctx, %{type: "fire", resist: 150}).max_hit == 5199
    assert defence(ctx, %{type: "fire", resist: -100}).max_hit == 649
    no_resist = %{ctx | totals: %{no_elemental_resistances: 1}}
    assert defence(no_resist, %{type: "fire", resist: 65}).max_hit == 1299
    immune = sample(%{life: 1, shield: 100}, %{}, %{fixed_life: 1})
    assert defence(immune, %{type: "chaos"}).max_hit == :immune
    assert defence(immune, %{type: "chaos"}).life_left == 1
    assert defence(immune).max_hit == 100
    bypass = %{ctx | stats: %{"base_all_damage_bypass_energy_shield_%" => 100}}
    assert defence(bypass).max_hit == 999
  end

  test "mixed damage applies armour to the physical remainder before sharing the shield" do
    ctx =
      sample(
        %{armour: 8000, shield: 60},
        %{
          "physical_hit_and_dot_damage_%_taken_as_chaos" => 20,
          "chaos_damage_resistance_is_doubled" => 1,
          "base_maximum_chaos_damage_resistance_%" => 10
        },
        %{chaos: 9}
      )

    result = defence(ctx, %{hit: 1000, chaos: 16, interval: 30})
    assert result.taken == 500
    assert result.resistances == %{"chaos" => 50}
    assert result.life_left == 550
    assert defence(ctx, %{chaos: 91}).resistances == %{"chaos" => 85}
  end

  test "the maximum is a real boundary through varied split, armour, mana and resistance values" do
    for armour <- [0, 1900, 250_000], shifted <- [0, 20, 85], mana <- [0, 1200], chaos <- [-40, 30, 75] do
      ctx =
        sample(%{armour: armour, shield: 130}, %{
          "physical_hit_and_dot_damage_%_taken_as_chaos" => shifted,
          "base_damage_removed_from_mana_before_life_%" => 30
        })

      v = values(%{chaos: chaos, mana: mana, resources: "limited"})
      profile = Mitigation.profile(ctx, v, ctx.report.ratings)
      start = %{pool: Pool.new(ctx, v), es: 130}
      limit = Mitigation.maximum(profile, start)
      {survives, _} = Mitigation.receive_hit(profile, start, limit)
      {lethal, _} = Mitigation.receive_hit(profile, start, limit + 1)
      assert survives.pool.life > 0
      assert lethal.pool.life < 1.0e-8
    end
  end

  test "full Mana can raise the maximum even when the attacks leave none for the incoming hit" do
    shield = sample(%{}, %{"keystone_mana_shield" => 1})
    settings = %{mana: 200, resources: "limited"}
    actions = for at <- [0, 2000], do: %{start: at, cost: %{mana: 150, life: 0}}
    result = defence(shield, settings, actions)
    assert result.max_hit == 1199
    assert result.diverted == 50
    assert result.warning == 2000
    assert defence(shield, %{}, actions).max_hit == 999
    assert defence(shield, %{settings | mana: 0}, actions).diverted == 0
    assert defence(shield, Map.put(settings, :regen, 100), actions).diverted == 1500
    assert defence(%{shield | totals: %{no_mana: 1}}, settings).diverted == 0
  end

  test "an incoming hit can prevent Siphoning Strike from funding the next charge refund" do
    shield = sample(%{life: 10000}, %{"keystone_mana_shield" => 1})
    settings = %{mana: 500, regen: 300, hit: 500, interval: 3, resources: "limited"}

    cycle = fn offset, refund ->
      for {phase, ms, cost} <- [{0, 0, 37}, {1, 561, 37}, {2, 1122, 37}, {3, 1985, 37}, {4, 3004, 47}, {5, 3789, 76}] do
        %{
          phase: phase,
          start: ms + offset,
          cost: %{mana: cost, life: 0},
          recover_mana: if(phase == 5, do: refund, else: 0)
        }
      end
    end

    plain = defence(shield, settings, cycle.(0, 0))
    interrupted = defence(shield, settings, cycle.(0, 3))
    assert interrupted.warning == 3004
    assert interrupted.diverted == plain.diverted
    # A fresh paid sequence may still earn its own refund.
    next = defence(shield, settings, cycle.(0, 3) ++ cycle.(6700, 3))
    without = defence(shield, settings, cycle.(0, 0) ++ cycle.(6700, 0))
    assert_in_delta next.diverted - without.diverted, 15, 0.001
  end

  test "recovery is capped per interval and does not continue after a lethal hit" do
    ctx = sample(%{shield: 800})
    assert defence(ctx, %{interval: 4}).recharge == 0
    fast = %{ctx | stats: %{"energy_shield_delay_-%" => 10}}
    assert_in_delta defence(fast, %{interval: 4}).recharge, (4 - 4 / 1.1) * 100 * 6, 0.0001
    faster = put_in(fast.stats["energy_shield_recharge_starts_X_ms_sooner"], 200)
    assert_in_delta defence(faster, %{interval: 4}).recharge_delay, 3800 / 1.1, 0.0001
    assert defence(ctx, %{interval: 5}).recharge == 500
    assert defence(ctx, %{interval: 6}).recharge == 400
    assert defence(ctx, %{interval: 6, hit: 2000}).recharge == 0
    assert defence(sample(), %{recovery: 100}).healed == 1400
    assert defence(sample(%{}, %{}, %{leech_only: 1}), %{recovery: 100}).healed == 0
  end

  defp ghost_context(links \\ [], extra \\ []) do
    rows = [%{"id" => "SkillGemGhostDance", "supports" => links, "set" => "all"} | extra]
    plan = Map.put(shadow([]), "skills", rows)
    {:ok, input} = Calculations.prepare(plan, Gear.latest()["1.0.1"], equipment: %{level: 100, items: %{}})
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    ctx = Context.build(input, Calculations.evaluate(input), rows, gems, [])
    put_in(ctx.report.ratings, %{ctx.report.ratings | evasion: 500, shield: 1000})
  end

  test "Ghost Dance cannot recover Shield below its Spirit cost under Limit spending" do
    ctx = put_in(ghost_context().report.ratings.life, 1000)

    params = %{
      "goal" => "survival",
      "resources" => "limited",
      "shrouds" => "3",
      "interval" => "2",
      "hit" => "150",
      "spirit" => "29",
      "other_spirit" => "30"
    }

    assert {:ok, %{left: short, right: paid}} = Calculations.Combat.compare(ctx, ctx, :change, params)
    assert short.reservations == 30
    refute short.defence.ghost_active
    assert short.defence.ghost == 0
    assert paid.defence.ghost_active
    assert paid.defence.ghost == 160
    assert paid.defence.survived > short.defence.survived

    # Wind Dancer still needs Spirit. Atziri's Communion moves only
    # Ghost Dance's reservation to Life.
    extra = [%{"id" => "SkillGemWindDancer", "supports" => [], "set" => "all"}]
    reserved = ghost_context(["SupportGemAtzirisCommunion"], extra)
    params = Map.merge(params, %{"reserved" => "150", "other_reserved" => "150"})
    assert {:ok, result} = Calculations.Combat.compare(reserved, reserved, :change, params)
    assert result.left.defence.ghost_active and result.left.defence.ghost > 0
  end

  test "Ghost Dance recovers over time, consumes only available shrouds and needs a usable skill" do
    ctx = ghost_context()
    empty = defence(ctx)
    assert empty.ghost_active and empty.shrouds == 2
    assert empty.ghost == 80
    full = defence(ctx, %{shrouds: 3})
    assert full.shrouds == 5
    assert full.ghost == 160
    assert defence(ctx, %{shrouds: 3, interval: 30}).ghost == 0
    inactive = put_in(ctx.skills["GhostDancePlayer"].reason, "No Spirit")
    assert defence(inactive, %{shrouds: 3}).ghost == 0
    barred = put_in(ctx.stats["keystone_alternate_es_recovery"], 1)
    assert defence(barred, %{shrouds: 3}).ghost == 0
  end

  test "recharge blockers cannot grant automatic Shield recovery in the pressure replay" do
    for keystone <- ~w(keystone_zealots_oath keystone_alternate_es_recovery keystone_eternal_youth) do
      ctx = sample(%{shield: 800}, %{keystone => 1})
      assert defence(ctx, %{interval: 5}).recharge == 0
    end
  end

  test "cost efficiency applies to both resources but only the relevant kind of action" do
    row = %{links: []}
    ctx = sample(%{}, %{"base_attack_skill_cost_efficiency_+%" => 5})
    assert Resources.attack_cost(ctx, row, 40) == %{mana: 38, life: 0}
    assert Resources.cost(ctx, row, 40) == %{mana: 40, life: 0}
    price = %{"base_attack_skill_cost_efficiency_+%" => 15, "base_skill_cost_life_instead_of_mana_%" => 18}
    assert Resources.attack_cost(sample(%{}, price), row, 40) == %{mana: 28, life: 6}
    wisdom = sample(%{}, %{"base_skill_cost_efficiency_+%" => 5}, %{cost_efficiency: 5})
    assert Resources.attack_cost(wisdom, row, 40) == %{mana: 36, life: 0}
    assert Resources.cost(wisdom, row, 40) == %{mana: 36, life: 0}
  end

  test "a Mana-only payment does not require or restore a whole point of Life" do
    settings = %{resources: "limited", type: "fire", hit: 1333, resist: 25, interval: 5}
    result = defence(sample(), settings, [%{start: 5000, cost: %{mana: 10, life: 0}}])
    refute result.warning
    assert result.lethal == 10_000
    pool = %{Pool.new(sample(), values(settings)) | life: 0.25}
    assert {:ok, ^pool} = Pool.ready(pool, %{mana: 10, life: 0})
    assert {:ok, %{life: 0.25}} = Pool.pay(pool, %{mana: 10, life: 0})
    assert :missed = Pool.pay(pool, %{mana: 0, life: 1})
  end

  test "survival does not declare a winner with missing ratings, Nightguard or unpriced Life reservation" do
    gear = sample(%{status: %{armour: :partial}})
    night = sample(%{}, %{"keystone_darkness" => 1})
    reserved = %{sample() | cost: %{life: ["Ghost Dance"]}}
    known = %{title: "Measured", defence: defence(sample(%{armour: 40}))}

    for ctx <- [gear, night, reserved] do
      left = %{title: "Unknown", defence: defence(ctx)}
      assert Findings.summary(left, known, %{goal: "survival"}) =~ "Provisional"
    end

    left = %{title: "Reserved", defence: defence(reserved, %{reserved: 50})}
    assert Findings.summary(left, known, %{goal: "survival"}) =~ "Measured"
  end

  test "action timing uses serial cooldown stock, starts and finishes on a bounded window" do
    action = %{
      row: %{},
      ctx: sample(),
      mode: :full,
      ms: 500,
      use?: false,
      cost: %{mana: 10, life: 0},
      cooldown: %{seconds: 1.5, stored: 2}
    }

    result = Timeline.run(action, %{}, values(%{}))
    assert Enum.map(Enum.take(result.actions, 5), & &1.start) == [0, 500, 1500, 3000, 4500]
    assert length(result.actions) == 21
    assert result.cooldown_wait > 0
    simple = %{action | cooldown: nil, ms: 100}
    assert length(Timeline.run(simple, %{}, values(%{})).actions) == 300
    blocked = %{simple | cost: %{mana: 0, life: 1000}}
    assert Timeline.run(blocked, %{}, values(%{resources: "limited"})).actions == []
    assert Timeline.run(%{simple | cost: nil}, %{}, values(%{resources: "limited"})).stopped
  end

  test "poison periods end on expiry, the encounter boundary or a target change" do
    hand = %{stab: %{eligible: 5, opening: 10, repeat: 2}}
    poison = %{limit: 1, lethal: false, reapply: nil, duration: 2, hands: [hand]}
    strikes = for at <- [500, 1000, 2500], do: %{at: at, target: 0}
    report = Poison.run(poison, strikes, values(%{}))
    total = fn r -> Enum.sum(for {a, b, dps} <- r.periods, do: (b - a) * dps / 1000) end
    assert total.(report) == 24
    assert total.(Poison.run(poison, strikes, values(%{scenario: "packs"}))) == 21
    assert total.(Poison.run(poison, [%{at: 30_000, target: 0}], values(%{}))) == 0
    dual = %{poison | hands: [hand, hand], limit: 3}
    assert Poison.run(dual, strikes, values(%{})).capped == 1000
    single = Poison.run(%{dual | lethal: true, limit: 1, reapply: 50}, strikes, values(%{}))
    assert single.expected == 1
    assert single.blocked == 4
    assert total.(single) == 32
  end

  test "Avatar conversion uses only the destination once and gains do not feed a second conversion" do
    base = %{"physical" => %{"min" => 80, "max" => 120}, "fire" => %{"min" => 20, "max" => 20}}
    converted = WeaponDamage.attack_base(base, %{only_fire: 1, physical_as_fire: 50}, {"cold", 80})
    assert converted == %{"fire" => 105.0}
    assert WeaponDamage.attack_base(base, %{only_fire: 2, physical_as_fire: 50}, {"cold", 80}) == converted
    assert WeaponDamage.attack_base(base, %{only_fire: 1, extra_lightning: 100}, nil) == %{"fire" => 95.0}
  end

  test "an Invoker applies the reduced Evasion once before folding it into physical mitigation" do
    bonuses = %{"evasion_rating_also_reduces_physical_damage" => 1, "master_of_elements_evasion_rating_+%_final" => -25}
    ctx = sample(%{evasion: 8000, armour: 4000}, bonuses)
    result = defence(ctx, %{hit: 1000})
    assert result.evasion == 6000
    assert result.armour == 4000
    assert result.taken == 500
    assert result.avoided == defence(sample(%{evasion: 6000})).avoided
    assert defence(ctx, %{type: "lightning", hit: 1000}).taken == 1000
  end

  test "elemental and type-specific armour use the unresisted hit and only the allocated shares" do
    stats = %{
      "armour_%_applies_to_fire_cold_lightning_damage" => 10,
      "base_armour_%_applies_to_fire_damage" => 15,
      "elemental_damage_reduction_%_from_evasion_rating" => 60
    }

    ctx = sample(%{armour: 16000, evasion: 10000}, stats)
    assert defence(ctx, %{hit: 1000, type: "fire", resist: 50}).taken == 250
    assert defence(ctx, %{hit: 1000, type: "cold", resist: 50}).taken > 250
    assert defence(ctx, %{hit: 1000, type: "chaos"}).taken == 1000
    ctx = put_in(ctx.report.ratings.status[:evasion], :partial)
    assert defence(ctx, %{type: "cold"}).provisional
    refute defence(ctx, %{type: "physical"}).provisional
  end

  test "deferred and adaptive damage prevent unsupported survival verdicts" do
    phase = sample(%{}, %{"chronomancer_damage_taken_+%_final" => -30})
    assert defence(phase).provisional =~ "Phased Form"
    adaptive = sample(%{}, %{"ascendancy_shaman_reactive_growth_elemental_damage_taken_+%_final" => -10})
    refute defence(adaptive).provisional
    assert defence(adaptive, %{type: "fire"}).provisional =~ "Reactive Growth"
  end

  test "a missing resistance on an active unique matters only for relevant, non-fixed resistances" do
    plan = shadow()
    gloves = item("unique:83", %{"poison_chance" => 24, "evasion" => 115})

    {:ok, input} =
      Calculations.prepare(plan, Gear.latest()["1.0.1"], equipment: %{level: 100, items: %{"gloves" => gloves}})

    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    ctx = Context.build(input, Calculations.evaluate(input), plan["skills"], gems, [])
    assert ctx.report.coverage.items["gloves"].unknown == [:chaos]
    refute defence(ctx).provisional
    assert defence(ctx, %{type: "chaos"}).provisional =~ "resistance"
    shifted = put_in(ctx.stats["physical_hit_and_dot_damage_%_taken_as_chaos"], 20)
    assert defence(shifted).provisional
    fixed = put_in(shifted.totals[:no_chaos_resistance], 1)
    refute defence(fixed).provisional
    immune = put_in(shifted.totals[:fixed_life], 1)
    refute defence(immune).provisional
  end
end
