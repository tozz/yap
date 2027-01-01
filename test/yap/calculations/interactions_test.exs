defmodule Yap.Calculations.InteractionsTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Explore, Gear, Gems, Trees}
  alias Yap.Calculations.{Interactions, Passives, Profiles}
  import Yap.ExploreFixtures
  import Yap.InteractionFixtures
  import Yap.UsersFixtures

  defp facts(p, key), do: Enum.find(p.results, &(&1.key == key)).facts

  defp physical(keys) do
    skills = Enum.map(~w(SkillGemWhirlingBlades SkillGemEclipse SkillGemGrimBargain), &row/1)
    prepare(skills, %{"main1" => item(dagger())}, keys)
  end

  test "a consumer cannot establish the interaction by itself or with an unrelated skill" do
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow4"

    for {keys, slot, event} <- [
          {~w(SkillGemRaiseZombie SkillGemSkeletalSniper), %{}, :sacrificed_skeleton},
          {~w(SkillGemSacrifice SkillGemRaiseZombie SkillGemRagingSpirits), %{}, :sacrificed_skeleton},
          {~w(SkillGemSkeletalCleric SkillGemRagingSpirits), %{}, :reviving_skeleton},
          {~w(SkillGemMagneticSalvo SkillGemLightningArrow), %{"main1" => item(bow)}, :lingering_arrow},
          {~w(SkillGemFortifyingCry SkillGemLightningArrow), %{"main1" => item(bow)}, :shield_wave}
        ] do
      input = prepare(Enum.map(keys, &row/1), slot)
      result = run(input, :boss)
      refute result && Enum.any?(result.results, &(&1.facts[:pair][:event] == event))
    end
  end

  test "an ally can benefit from War Banner only if the player can actually place it" do
    skills = Enum.map(~w(SkillGemSkeletalSniper SkillGemWarBanner SkillGemViperStrike), &row/1)
    input = prepare(skills, %{"main1" => item(dagger())})

    available = fn hits ->
      input
      |> run(:boss, %{"hits" => hits})
      |> Map.fetch!(:results)
      |> Enum.any?(&match?(%{facts: %{opportunity: true, pair: %{event: :war_banner}}}, &1))
    end

    assert available.("2")
    refute available.("0")
  end

  test "an unaffordable third attack cannot supply a missing Banner placement" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")}
    skills = Enum.map(~w(SkillGemSkeletalSniper SkillGemWarBanner SkillGemFlashGrenade SkillGemExplosiveShot), &row/1)
    input = prepare(skills, slots)

    for {mana, available} <- [{"63", false}, {"64", true}] do
      check = run(input, :boss, %{"hits" => "2", "mana" => mana})

      assert Enum.any?(check.results, &match?(%{facts: %{opportunity: true, pair: %{event: :war_banner}}}, &1)) ==
               available
    end
  end

  test "an unrelated variable reservation does not suppress Spirits, but minion restrictions follow the exact host" do
    sniper = row("SkillGemSkeletalSniper")
    spirits = row("SkillGemRagingSpirits")
    fire = row("SkillGemFireball")
    check = run(prepare([spirits, sniper, fire], %{}), :boss)
    assert Enum.any?(check.results, &match?(%{facts: %{opportunity: true, pair: %{event: :raging_spirits}}}, &1))

    protected = row("SkillGemSkeletalSniper", ["SupportGemBrutusBrain"])
    harmless = row("SkillGemRagingSpirits", ["SupportGemBrutusBrain"])

    for {rows, event} <- [
          {[protected, row("SkillGemWarBanner"), row("SkillGemViperStrike")], :war_banner},
          {[protected, row("SkillGemSkeletalCleric")], :reviving_skeleton},
          {[harmless, fire], :raging_spirits}
        ] do
      result = run(prepare(rows, %{"main1" => item(dagger())}), :boss, %{"hits" => "2"})
      refute Enum.any?(result.results, &match?(%{facts: %{opportunity: true, pair: %{event: ^event}}}, &1))
    end
  end

  test "the Cold blast must deal damage with the supports on Snap itself" do
    bolt = row("SkillGemFrostbolt")

    for {links, usable} <- [{[], true}, {["SupportGemBrutalityThree"], false}] do
      check = run(prepare([bolt, row("SkillGemColdSnap", links)], %{}), :boss)

      assert Enum.any?(check.results, &match?(%{facts: %{opportunity: true, pair: %{event: :frostbolt_blast}}}, &1)) ==
               usable

      unless usable, do: assert(Enum.any?(check.results, &(&1.summary =~ "prevent a Cold blast")))
    end
  end

  test "Magnetic Salvo cannot charge a banner without any lingering arrows" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1")}
    rows = [row("SkillGemMagneticSalvo"), row("SkillGemWarBanner")]
    assert facts(run(prepare(rows, slots)), "WarBannerReservationPlayer").glory == 0
    with_rod = rows ++ [row("SkillGemLightningRod")]
    assert facts(run(prepare(with_rod, slots)), "WarBannerReservationPlayer").glory > 0
  end

  test "a grenade awaiting a detonator cannot trigger Toxic Bloom on its own" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")}

    for {links, usable} <- [{[], true}, {["SupportGemPlannedFuse"], false}] do
      rows = [row("SkillGemToxicDomain"), row("SkillGemFlashGrenade", links)]
      check = run(prepare(rows, slots), :boss)

      assert Enum.any?(check.results, &match?(%{facts: %{opportunity: true, pair: %{event: :toxic_bloom}}}, &1)) ==
               usable

      unless usable, do: assert(Enum.any?(check.results, &(&1.summary =~ "Planned Fuse")))
    end
  end

  test "detonator-only grenades cannot supply an automatic explosion or a timed swap" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")}
    gas = row("SkillGemGasGrenade", ["SupportGemPlannedFuse"])
    grenade = row("SkillGemExplosiveGrenade", ["SupportGemPlannedFuse"])
    shot = row("SkillGemExplosiveShot", ["SupportGemCombatReload"])

    for rows <- [[gas, row("SkillGemExplosiveGrenade")], [row("SkillGemGasGrenade"), grenade]] do
      check = run(prepare(rows, slots), :boss)
      assert Enum.any?(check.results, &(&1.facts.status == :unavailable and &1.summary =~ "Planned Fuse"))
      refute Enum.any?(check.results, &(&1.facts[:pair][:event] == :gas_cloud))
    end

    check = run(prepare([gas, shot], slots), :boss)
    refute Enum.any?(check.results, &(&1.facts[:pair][:event] == :gas_cloud))
    assert trigger = Enum.find(check.results, &(&1.facts[:pair][:event] == :grenade))
    assert trigger.facts.requirements.fuse_ms == nil
    assert Enum.any?(trigger.lines, &(&1 =~ "Dodge Roll"))
  end

  test "infusions match the actual element and consume a second action" do
    for {first, second, kind} <- [
          {"SkillGemOrbOfStorms", "SkillGemArc", :lightning_infusion},
          {"SkillGemFrostBomb", "SkillGemIceNova", :cold_infusion},
          {"SkillGemLivingBombPlayer", "SkillGemFireball", :fire_infusion},
          {"SkillGemRagingSpirits", "SkillGemFireball", :raging_spirits}
        ] do
      input = prepare([row(first), row(second)], %{})

      find = fn mode ->
        Enum.find_value(run(input, mode).results, fn result ->
          if result.facts[:pair] == %{source: first, payoff: second, event: kind}, do: result.facts
        end)
      end

      assert %{status: :conditional, opportunity: true} = find.(:boss)
      assert %{opportunity: false} = find.(:opening)

      if kind == :lightning_infusion do
        assert find.(:boss).requirements.benefit =~ "Chain further"
      end
    end

    for keys <- [
          ~w(SkillGemFrostBomb SkillGemArc),
          ~w(SkillGemOrbOfStorms SkillGemFireball),
          ~w(SkillGemRagingSpirits SkillGemArc),
          ~w(SkillGemFireball)
        ] do
      check = run(prepare(Enum.map(keys, &row/1), %{}))
      refute check && Enum.any?(check.results, &(&1.facts[:pair] != nil))
    end
  end

  test "an unaffordable cast or a pair with all damage blocked cannot establish an Infusion" do
    for {first, second, pins} <- [
          {"SkillGemFrostBomb", "SkillGemIceNova", ~w(56349 51749)},
          {"SkillGemOrbOfStorms", "SkillGemArc", ~w(56349 51749)},
          {"SkillGemLivingBombPlayer", "SkillGemFireball", ~w(18684 42680)}
        ] do
      check = run(prepare([row(first), row(second)], %{}, pins), :boss)
      refute Enum.any?(check.results, &(&1.facts[:pair] && &1.facts[:opportunity]))
    end
  end

  test "linked and passive durations belong to the setup skill" do
    pair = [row("SkillGemLivingBombPlayer", ["SupportGemOverabundance"]), row("SkillGemFireball")]
    check = run(prepare(pair, %{}), :boss)

    assert %{requirements: %{duration_ms: 7500}} =
             Enum.find_value(check.results, fn r ->
               if r.facts[:pair][:event] == :fire_infusion, do: r.facts
             end)

    check = run(prepare(pair, %{}), :boss, %{"mana" => "1"})
    refute Enum.any?(check.results, &(&1.facts[:pair] && &1.facts[:opportunity]))
  end

  test "the infused wall needs a separate projectile from the player on this set" do
    first = row("SkillGemOrbOfStorms")
    wall = row("SkillGemFlameWall")

    find = fn extra ->
      check = run(prepare([first, wall] ++ extra, %{}), :boss)

      if check do
        Enum.find(check.results, &(&1.facts[:pair][:payoff] == "SkillGemFlameWall" and &1.facts[:opportunity]))
      end
    end

    refute find.([])
    refute find.([row("SkillGemArc")])
    refute find.([row("SkillGemBallLightning")])
    refute find.([row("SkillGemLightningArrow")])
    assert result = find.([row("SkillGemFireball")])
    assert result.facts.pair.projectile == "SkillGemFireball"
    assert result.facts.requirements.wall_ms == 6400
    assert result.facts.requirements.added_lightning == {3, 65}
    assert Enum.any?(result.lines, &(&1 =~ "Fireball through"))
    assert Enum.any?(result.lines, &(&1 =~ "6 bolts fired"))

    input = prepare([first, wall, row("SkillGemFireball")], %{})

    focus = %{
      effect: :lightning_infusion,
      pair: result.facts.pair,
      extra: [],
      spirit: 60,
      skills: [first["id"], wall["id"], "SkillGemFireball"]
    }

    assert %{fight: %{normal: active}} = run(input, :boss, %{}, fight: focus)
    assert active.count > 0
    assert active.first_ms == result.facts.requirements.expiry_ms + 500 + 3 * 500
    assert active.actions >= active.count * 3
    assert %{fight: %{normal: blocked}} = run(input, :boss, %{"mana" => "1"}, fight: focus)
    assert blocked.count == 0 and blocked.stopped =~ "Mana"

    shorter = row("SkillGemFlameWall", ["SupportGemIntenseAgony"])
    check = run(prepare([first, shorter, row("SkillGemFireball")], %{}), :boss)
    assert Enum.any?(check.results, &(&1.facts[:requirements][:wall_ms] == 4800))
    short = prepare([first, shorter, row("SkillGemFireball")], %{})
    assert %{fight: %{normal: late}} = run(short, :boss, %{"action_ms" => "4800"}, fight: focus)
    assert late.count == 0 and late.stopped =~ "wall"
  end

  test "equipped replays use one verified timed pair and never choose between competing payoffs" do
    orb = row("SkillGemOrbOfStorms")
    arc = row("SkillGemArc")
    pair = prepare([orb, arc], %{})
    assert %{fight: %{metric: :follow_up, normal: %{count: n}}} = run(pair, :boss, %{}, fight: :equipped)
    assert n > 0

    both = prepare([orb, arc, row("SkillGemFlameWall"), row("SkillGemFireball")], %{})
    check = run(both, :boss, %{}, fight: :equipped)
    assert Enum.count(check.results, &(&1.facts[:pair] && &1.facts[:opportunity])) >= 2
    refute check.fight
    assert selector = Enum.find(check.fields, &(&1.key == :follow_up))
    assert selector.value == 0

    for {label, index} <- selector.options, index > 0 do
      selected = run(both, :boss, %{"follow_up" => to_string(index)}, fight: :equipped)
      assert selected.fight.metric == :follow_up
      assert label =~ selected.fight.label
      assert selected.fight.normal.count > 0
      assert selected.fight.other.label == selected.fight.label
    end

    for invalid <- ["-1", "99", "2x", "gas_cloud"] do
      refute run(both, :packs, %{"follow_up" => invalid}, fight: :equipped).fight
    end

    wrong_set = prepare([orb, %{arc | "set" => "2"}], %{})
    refute match?(%{fight: %{metric: :follow_up}}, run(wrong_set, :boss, %{}, fight: :equipped))
  end

  test "an inhibitor on the consuming spell prevents that infusion" do
    pair = [row("SkillGemOrbOfStorms"), row("SkillGemArc", ["SupportGemLightningInhibitor"])]
    check = run(prepare(pair, %{}), :boss)
    assert Enum.any?(check.results, &(&1.facts[:status] == :unavailable and &1.summary =~ "prevents consumption"))
    refute Enum.any?(check.results, &(&1.facts[:pair] && &1.facts[:opportunity]))
  end

  test "loading ammunition does not pay for firing it" do
    rows = Enum.map(~w(SkillGemFlashGrenade SkillGemExplosiveShot), &row/1)
    slots = %{"main1" => item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")}
    input = prepare(rows, slots)

    opportunities = fn mana ->
      check = run(input, :boss, %{"mana" => to_string(mana)})
      Enum.any?(check.results, &(&1.facts[:pair] && &1.facts[:opportunity]))
    end

    assert opportunities.(64)
    refute opportunities.(63)
    mage = %{prepare(rows, slots, ~w(8415)) | ascendancy: "Witch2"}
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    assert {:ok, [note]} = Interactions.Resources.life_payments(mage, Calculations.evaluate(mage), rows, gems)
    assert note =~ "Explosive Shot · 64 Life per use"
  end

  test "a live grenade and a cloud have distinct timings, a swapped out weapon cannot supply them" do
    rows = Enum.map(~w(SkillGemGasGrenade SkillGemExplosiveShot), &row/1)
    crossbow = "base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1"
    input = prepare(rows, %{"main1" => item(crossbow)})
    check = run(input, :boss)

    assert %{requirements: %{duration_ms: 6000}} =
             Enum.find_value(check.results, fn r -> if r.facts[:pair][:event] == :gas_cloud, do: r.facts end)

    assert %{requirements: %{fuse_ms: 2000}} =
             Enum.find_value(check.results, fn r -> if r.facts[:pair][:event] == :grenade, do: r.facts end)

    saved = run(input, :boss, %{}, fight: :equipped)
    refute saved.fight
    selector = Enum.find(saved.fields, &(&1.key == :follow_up))
    assert [{_, 0}, {"Gas cloud" <> _, 1}, {"Live grenade" <> _, 2}] = selector.options

    cloud = run(input, :boss, %{"follow_up" => "1"}, fight: :equipped)
    live = run(input, :boss, %{"follow_up" => "2"}, fight: :equipped)
    assert cloud.fight.condition =~ "within 6 s of the cloud"
    assert live.fight.condition =~ "within 2 s of the live grenade"
    assert live.fight.normal.first_ms < cloud.fight.normal.first_ms
    assert live.fight.other.condition == live.fight.condition
    opening = run(input, :opening, %{"follow_up" => "1"}, fight: :equipped)
    refute opening.fight
    refute Enum.any?(opening.fields, &(&1.key == :follow_up))

    for {support, expected} <- [{"SupportGemDomain", 9000}, {"SupportGemDomainTwo", nil}] do
      extended = [row("SkillGemGasGrenade", [support]), row("SkillGemExplosiveShot")]
      fitted = run(prepare(extended, %{"main1" => item(crossbow)}), :boss)

      assert Enum.find_value(fitted.results, fn r ->
               if r.facts[:pair][:event] == :gas_cloud, do: r.facts.requirements.duration_ms
             end) == expected
    end

    invalid = run(prepare(rows, %{"main1" => item(dagger())}), :boss)
    assert invalid && Enum.all?(invalid.results, &(&1.facts.status == :unavailable))
  end

  test "an Infusion has its own duration after the producer expires" do
    skills = Enum.map(~w(SkillGemFrostBomb SkillGemFrostDarts), &row/1)

    for {nodes, ms} <- [{[], 20_000}, {["64046"], 26_000}] do
      check = run(prepare(skills, %{}, nodes), :boss)

      assert %{expiry_ms: delay, infusion_ms: ^ms} =
               Enum.find_value(check.results, fn r -> if r.facts[:pair], do: r.facts.requirements end)

      assert delay > 0 and delay < 20_000
    end
  end

  test "fuse modifiers belong to the grenade and the detonator that actually fire" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")}

    for {support, passives, ms} <- [
          {"SupportGemExpedite", [], 1800},
          {"SupportGemExpediteTwo", ["53895"], 510},
          {"SupportGemLongFuse", ["17882"], 3750},
          {"SupportGemLongFuseTwo", ["29514"], 6600}
        ] do
      rows = [row("SkillGemExplosiveGrenade", [support]), row("SkillGemExplosiveShot")]
      check = run(prepare(rows, slots, passives), :boss)

      assert %{base_fuse_ms: 3000, fuse_ms: ^ms} =
               Enum.find_value(check.results, fn r ->
                 if r.facts[:pair][:event] == :grenade, do: r.facts.requirements
               end)
    end

    rows = [row("SkillGemGasGrenade"), row("SkillGemExplosiveGrenade", ["SupportGemLongFuseTwo"])]
    check = run(prepare(rows, slots), :boss)

    assert %{fuse_ms: 5100, duration_ms: 6000} =
             Enum.find_value(check.results, fn r ->
               if r.facts[:pair][:event] == :gas_cloud, do: r.facts.requirements
             end)

    # The second grenade now explodes after the first cloud has expired.
    slow = run(prepare(rows, slots, ["29514"]), :boss)
    refute Enum.any?(slow.results, &(&1.facts[:pair][:event] == :gas_cloud and &1.facts[:opportunity]))
  end

  test "a melee hit alone cannot supply Toxic Pustule" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")}
    rows = [row("SkillGemToxicDomain"), row("SkillGemRake")]
    input = prepare(rows, slots)
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    combat = Interactions.Context.build(input, Calculations.evaluate(input), rows, gems, [])
    assert Enum.any?(Yap.Explore.SkillConditions.check(combat, rows).blocks, &(&1 =~ "projectile attack"))
    refute Enum.any?(Interactions.Pairings.find(combat), fn {pair, _} -> pair.event == :toxic_bloom end)
  end

  test "a usable projectile cannot establish Toxic Pustule when Toxic Domain itself needs review" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")}
    rows = [row("SkillGemToxicDomain", ["SupportGemCorrosion"]), row("SkillGemLightningSpear")]
    input = prepare(rows, slots)
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)

    gates = fn input ->
      input
      |> Interactions.Context.build(Calculations.evaluate(input), rows, gems, scenario: :boss)
      |> Yap.Explore.SkillConditions.check(rows)
    end

    assert %{blocks: [], instructions: [_]} = gates.(input)
    [link] = hd(input.skills).supports
    missing = %{input | scaling: Map.delete(input.scaling, link), unresolved: [{:skill, link}]}
    assert %{blocks: [_], instructions: []} = gates.(missing)
  end

  test "a missing link suspends only its host, even if an unlinked skill could work" do
    for {skill, support, event} <- [
          {"SkillGemSpark", "SupportGemInspiration", "SkillGemSpark"},
          {"SkillGemDespair", "SupportGemFocusedCurse", "SkillGemDespair"},
          {"SkillGemViperStrike", "SupportGemBrutalityThree", :poison}
        ] do
      slots = %{"main1" => measured_dagger(physical: {25, 30})}
      input = prepare([row(skill, [support]), row("SkillGemFireball")], slots)
      [link] = hd(input.skills).supports
      input = %{input | scaling: Map.delete(input.scaling, link), unresolved: [{:skill, link}]}
      report = Calculations.evaluate(input)
      assert link in report.coverage.missing
      assert [%{name: "Fireball"}] = Yap.Calculations.SkillRole.planned(input, report.totals, false).skills
      if event == :poison, do: assert(report.viper.status == :scaling)

      projection = run(input, :boss)
      assert facts(projection, event).status == :unavailable
      assert facts(projection, "SkillGemFireball").paid > 0
    end
  end

  test "a longer surface must still be triggerable by a usable totem" do
    mace = "base:Metadata/Items/Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace1"
    setup = %{"main1" => item(mace)}

    with_surface = fn extra, keys ->
      attack = row("SkillGemSuperchargedSlam", ["SupportGemJaggedGroundTwo" | extra])
      input = prepare([attack, row("SkillGemShockwaveTotem")], setup, keys)
      facts(run(input, :boss), :ground_eruption)
    end

    for {extra, keys} <- [{["SupportGemDomainTwo"], []}, {[], ["37523"]}, {[], ["45202"]}] do
      assert with_surface.(extra, keys).status == :unavailable
    end

    assert %{patch_ms: 6000, opportunity: true} = with_surface.(["SupportGemDomain"], [])
    assert %{patch_ms: 7600, opportunity: true} = with_surface.(["SupportGemDomain"], ["17330"])
    attack = row("SkillGemSuperchargedSlam", ["SupportGemJaggedGroundTwo"])
    brutal = row("SkillGemShockwaveTotem", ["SupportGemBrutalityThree"])
    combat = run(prepare([attack, brutal], setup, ["18684"]), :boss)
    result = Enum.find(combat.results, &(&1.key == :ground_eruption))
    assert result.facts.opportunity
    assert Enum.any?(result.lines, &String.contains?(&1, "Avatar of Fire"))
  end

  test "a totem needs fresh ground from the player's linked slam and a payable channel" do
    mace = "base:Metadata/Items/Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace1"
    setup = %{"main1" => item(mace)}
    attack = row("SkillGemSuperchargedSlam", ["SupportGemJaggedGroundTwo"])
    totem = row("SkillGemShockwaveTotem")
    input = prepare([attack, totem], setup)
    combat = run(input, :boss)
    projection = facts(combat, :ground_eruption)
    assert projection.opportunity
    assert projection.auto_release_after_max_ms == 1000
    assert projection.patch_ms == 4000
    assert projection.totem_ms == 12_000
    assert projection.delay_ms == 250
    data = input.scaling[hd(input.skills).id]
    cost = Yap.Calculations.Mechanics.Values.single_cost(hd(data["effects"]), projection.rank, "ManaPerMinute")
    assert_in_delta projection.payment.channel.mana, cost * 1.2 / 60, 0.0001
    placement = input.scaling[List.last(input.skills).id]

    assert projection.payment.placement.mana ==
             Yap.Calculations.Mechanics.Values.single_cost(hd(placement["effects"]), projection.placement_rank)

    efficient = prepare([attack, totem], setup, ["15435"])
    covered = facts(run(efficient, :boss, %{"mana" => "82"}), :ground_eruption)
    assert covered.paid and covered.opportunity
    assert covered.payment.placement == projection.payment.placement
    assert_in_delta covered.payment.channel.mana, projection.payment.channel.mana / 1.25, 0.0001
    refute facts(run(efficient, :boss, %{"mana" => "81"}), :ground_eruption).paid

    both = prepare([attack, totem], setup, ~w(15435 61263))
    combined = facts(run(both, :boss), :ground_eruption)
    assert_in_delta combined.payment.channel.mana, projection.payment.channel.mana / 1.3, 0.0001
    assert combined.payment.placement == projection.payment.placement

    life = row("SkillGemSuperchargedSlam", ~w(SupportGemJaggedGroundTwo SupportGemLifetap))
    payment = facts(run(prepare([life, totem], setup, ["15435"]), :boss), :ground_eruption).payment
    assert payment.channel.mana == 0
    assert_in_delta payment.channel.life, projection.payment.channel.mana, 0.0001

    for params <- [
          %{"mana" => "1"},
          %{"channel_ms" => "999"},
          %{"ground_hit_ms" => "4000"},
          %{"totem_age_ms" => "8750", "ground_hit_ms" => "1000"}
        ] do
      refute facts(run(input, :boss, params), :ground_eruption).opportunity
    end

    assert facts(run(input, :boss, %{"ground_hit_ms" => "3999"}), :ground_eruption).opportunity
    assert facts(run(input, :boss, %{"totem_age_ms" => "8749"}), :ground_eruption).opportunity
    longer = prepare([attack, row("SkillGemShockwaveTotem", ["SupportGemEscalatingTotems"])], setup)

    assert %{totem_ms: 15_600, hit_ms: 15_599, opportunity: true} =
             facts(run(longer, :boss, %{"totem_age_ms" => "12349"}), :ground_eruption)

    refute facts(run(longer, :boss, %{"totem_age_ms" => "12350"}), :ground_eruption).opportunity
    combined = prepare([attack, row("SkillGemShockwaveTotem", ["SupportGemEscalatingTotems"])], setup, ~w(17330 31112))
    assert %{totem_ms: 16_800, patch_ms: 5600} = facts(run(combined), :ground_eruption)
    assert facts(run(prepare([attack, totem], %{"main1" => item(dagger())})), :ground_eruption).status == :unavailable

    assert %{scenario: :opening, window: 0} = opening = run(input, :opening)
    refute facts(opening, :ground_eruption).opportunity
    refute Enum.any?(opening.fields, &(&1.key in [:patch_delay_ms, :channel_ms, :ground_hit_ms]))

    focus = %{effect: :ground_eruption, skills: [attack["id"], totem["id"]], spirit: 60, extra: []}
    assert %{fight: %{metric: :eruption}} = run(input, :boss, %{}, fight: focus)

    # Expanse adds an eight-second cooldown after the one-second channel.
    # The fourth hit at 30.75 s is outside the replay.
    slow = update_in(attack["supports"], &["SupportGemExpanse" | &1])
    repeated = run(prepare([slow, totem], setup), :boss, %{"recovery" => "999"}, fight: focus)
    assert %{first_ms: 3750, count: 3} = repeated.fight.normal

    for mana <- ["67", "68"] do
      params = %{"recovery" => "13", "mana" => mana}
      limited = run(input, :boss, params, fight: focus).fight.normal
      assert limited.count == 5
    end

    stripped = prepare([%{attack | "supports" => []}, totem], setup)
    unsupported = run(stripped, :boss, %{}, fight: focus)
    refute unsupported && unsupported.fight

    for check <- [
          run(stripped),
          run(prepare([attack], setup)),
          run(prepare([totem], setup))
        ] do
      refute check && Enum.any?(check.results, &(&1.key == :ground_eruption))
    end
  end

  defp titan(rows, items, nodes \\ []) do
    input = prepare(rows, items, nodes)
    %{input | class: "Warrior", ascendancy: "Warrior1", attributes: %{"str" => 300, "dex" => 7, "int" => 7}}
  end

  test "a chance on the gloves can free the ground socket but never supplies a reliable patch" do
    totem = row("SkillGemShockwaveTotem")
    slam = row("SkillGemSuperchargedSlam", ["SupportGemAftershockTwo"])
    mace = %{"main1" => item("unique:197")}
    gloves = Map.put(mace, "gloves", item("unique:517"))
    uncertain = run(titan([slam, totem], gloves), :boss)

    assert %{chance: {10, 20}, opportunity: true, link: nil, patch_ms: 4000} =
             facts(uncertain, :conditional_eruption)

    refute Enum.any?(uncertain.results, &(&1.key == :ground_eruption))

    actual = Map.put(gloves, "gloves", item("unique:517", %{"ground_chance" => 17}))
    late = run(titan([slam, totem], actual), :boss, %{"ground_hit_ms" => "4000"})
    assert %{chance: {17, 17}, opportunity: false} = facts(late, :conditional_eruption)

    longer = titan([slam, totem], actual, ["17330"])

    assert %{patch_ms: 5600, opportunity: true} =
             facts(run(longer, :boss, %{"ground_hit_ms" => "4500"}), :conditional_eruption)

    refute facts(run(longer, :boss, %{"ground_hit_ms" => "5600"}), :conditional_eruption).opportunity
    reliable = row("SkillGemSuperchargedSlam", ["SupportGemJaggedGroundTwo"])
    check = run(titan([reliable, totem], actual), :boss)
    assert %{chance: nil, link: "SupportGemJaggedGroundTwo"} = facts(check, :ground_eruption)
    refute Enum.any?(check.results, &(&1.key == :conditional_eruption))

    for input <- [
          titan([slam, totem], mace),
          titan([slam], actual),
          titan([row("SkillGemRollingSlam"), totem], actual)
        ] do
      check = run(input)
      refute check && Enum.any?(check.results, &(&1.key in [:conditional_eruption, :ground_eruption]))
    end
  end

  test "Anchor Drop waits for an observed eligible Heavy Stun, its cooldown and its fall" do
    mace = %{"main1" => item("unique:334")}
    slam = row("SkillGemSuperchargedSlam", ["SupportGemJaggedGroundTwo"])
    totem = row("SkillGemShockwaveTotem")
    input = titan([slam, totem], mace)
    assert %{triggers: 0, impacts: 0, cooldown_ms: 2000, fall_ms: 1500} = facts(run(input, :boss), :anchor_drop)

    observed = fn input, time ->
      facts(run(input, :boss, %{"stun_ms" => to_string(time), "stun_gap_ms" => "1250"}), :anchor_drop)
    end

    assert %{triggers: 12, impacts: 11, first_impact_ms: 3500} = observed.(input, 2000)
    assert %{triggers: 1, impacts: 1} = observed.(input, 28_500)
    assert %{triggers: 1, impacts: 0} = observed.(input, 28_501)
    brink = row("SkillGemSuperchargedSlam", ["SupportGemBrink"])
    assert %{status: :unavailable} = observed.(titan([brink, totem], mace), 1)
    assert %{status: :unavailable} = observed.(titan([totem], mace), 1)

    lower = titan([slam, totem], %{"main1" => item("unique:334", %{"melee_ranks" => 2})})
    assert facts(run(input), :ground_eruption).rank == facts(run(lower), :ground_eruption).rank + 1
  end

  test "Anchor Drop still needs an affordable attack even if the player reports a Heavy Stun" do
    rows = [row("SkillGemRollingSlam")]
    input = prepare(rows, %{"main1" => item("unique:334")}, ~w(56349 51749))
    input = put_in(input.attributes["str"], 500)
    assert %{status: :unavailable} = facts(run(input, :boss, %{"stun_ms" => "1000"}), :anchor_drop)
  end

  test "Tidebreaker can occupy either hand and applies the melee cost at each active rank" do
    ordinary = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1")
    mace = item("unique:334", %{"melee_ranks" => 2})

    for {first, extra} <- [{ordinary, 2}, {mace, 4}, {item("unique:334"), 5}] do
      rows = [row("SkillGemRollingSlam")]
      input = prepare(rows, %{"main1" => first, "off1" => mace}, ["32349"])
      input = put_in(input.attributes["str"], 500)
      assert %{triggers: 1, impacts: 1} = facts(run(input, :boss, %{"stun_ms" => "1000"}), :anchor_drop)
      {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
      ctx = Interactions.Context.build(input, Calculations.evaluate(input), rows, gems, [])
      assert hd(Interactions.Context.ordered_skills(ctx)).rank == ctx.rank + extra
    end
  end

  test "an extra Aftershock needs a player slam and cannot replace Tectonic Ground" do
    attack = row("SkillGemSuperchargedSlam")
    totem = row("SkillGemShockwaveTotem")
    setup = %{"main1" => item("unique:197")}
    combat = run(prepare([attack, totem], setup), :boss)
    refute combat && Enum.any?(combat.results, &(&1.key == :ground_eruption))

    for {skill, eligible} <- [
          {"SkillGemRollingSlam", true},
          {"SkillGemSunder", false},
          {"SkillGemPerfectStrike", false},
          {"SkillGemShockwaveTotem", false}
        ] do
      input = prepare([row(skill)], setup, ~w(13715 59372 56842 59540))
      {:ok, tree} = Trees.fetch(input.tree_revision)
      input = %{input | class: "Warrior", ascendancy: "Warrior1", attributes: tree.classes["Warrior"]["base"]}
      reasons = Yap.Calculations.Ascendancy.Effects.allocated(tree, input, :boss)
      assert Enum.find(reasons, &(&1.key == "59540")).verified == eligible
    end
  end

  test "a Titan needs a hit that can actually Heavy Stun before choosing Crushing Impacts" do
    mace = %{"main1" => item("unique:197")}
    slam = row("SkillGemRollingSlam")
    brink = row("SkillGemSuperchargedSlam", ["SupportGemBrink"])
    pure = row("SkillGemSuperchargedSlam", ["SupportGemBrutalityThree"])

    for {rows, keys, can_stun} <- [
          {[brink], [], false},
          {[row("SkillGemRollingSlam", ["SupportGemBrinkTwo"])], [], false},
          {[row("SkillGemRollingSlam", ["SupportGemPin"])], [], false},
          {[pure, row("SkillGemShockwaveTotem")], ["18684"], false},
          {[brink, slam], [], true},
          {[pure], [], true}
        ] do
      input = prepare(rows, mace, ~w(13715 59372 56842 59540) ++ keys)
      {:ok, tree} = Trees.fetch(input.tree_revision)
      input = %{input | class: "Warrior", ascendancy: "Warrior1", attributes: tree.classes["Warrior"]["base"]}
      reasons = Yap.Calculations.Ascendancy.Effects.allocated(tree, input, :boss)
      assert Enum.find(reasons, &(&1.key == "59372")).verified == can_stun
      assert Enum.find(reasons, &(&1.key == "59540")).verified
    end
  end

  defp withhold(input, key) do
    {:ok, tree} = Trees.fetch(input.tree_revision)
    holds = MapSet.new([{key, tree.nodes[key]["skill"]}])

    review = %{
      passives: holds,
      items: MapSet.new(),
      approved: true,
      patch: input.gear["patch"],
      gear: input.gear_revision
    }

    gear = Map.put(input.gear, :review, review)
    {nodes, missing} = Passives.resolve(tree, gear, tree.classes["Shadow"], "Shadow1", %{key => true})
    %{input | gear: gear, passives: nodes, unresolved: missing}
  end

  test "a held keystone cannot restore calculated poison or a working encounter" do
    key = "18684"
    slots = %{"main1" => measured_dagger(physical: {25, 30})}
    input = prepare([row("SkillGemViperStrike")], slots, [key])
    assert Calculations.evaluate(input).viper.status == :blocked
    input = withhold(input, key)
    report = Calculations.evaluate(input)
    assert report.viper.status == :unverified
    assert report.poison.status == :provisional
    assert facts(run(input, :boss), :poison).status == :unavailable
  end

  test "a held Blood Magic cannot turn into a verified Mana payment" do
    input = prepare([row("SkillGemSpark")], %{}, ["51749"])
    assert facts(run(input), "SkillGemSpark").cost.mana == 0
    pending = withhold(input, "51749")
    assert facts(run(pending), "SkillGemSpark").status == :unavailable
    assert Calculations.evaluate(pending).ratings.status.life == :partial
  end

  test "a held reservation or activation rule cannot turn into a working Titan setup" do
    mace = "base:Metadata/Items/Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace1"
    attack = row("SkillGemSuperchargedSlam", ["SupportGemJaggedGroundTwo"])
    input = prepare([attack, row("SkillGemShockwaveTotem")], %{"main1" => item(mace)})

    for key <- ~w(45202 37523) do
      pending = withhold(input, key)
      assert pending.passives[key].withheld
      result = run(pending, :boss)
      assert facts(result, :ground_eruption).status == :unavailable
    end
  end

  test "an empty opening, charging into a cap, real spends and no on-kill recovery against a boss" do
    input = physical(~w(63282 19530 20445 10414))
    opening = run(input, :opening, %{"kills" => "10", "critical" => "1", "prey" => "4"})
    assert opening.fields == []
    assert facts(opening, :eclipse).uses == 0
    assert facts(opening, :blades).base == 20
    assert facts(opening, :blades).full == 62
    assert facts(opening, :bloodstalker).recovery == 0
    packs = run(input, :packs, %{"ambush" => "4", "prey" => "3"})
    active = facts(packs, :eclipse)
    assert active.maximum == 33 and active.steady == 3 and active.conditional == 3
    assert active.first == 167 and active.uptime > 30 and active.uptime < active.from_full
    assert active.mana == 116
    assert facts(packs, :bloodstalker).prey == 3
    boss = run(input, :boss, %{"ambush" => "0", "kills" => "50", "prey" => "4"})
    assert facts(boss, :bloodstalker).prey == 0
    capped = facts(boss, :eclipse)
    assert is_nil(capped.first) and capped.optimistic == 167 and capped.glory < 33
    assert capped.spent == 0
    refute Enum.any?(boss.fields, &(&1.key in [:kills, :prey]))
  end

  test "criticals refresh a four-second window and a hard blocker cannot be overridden by client input" do
    input = physical([])
    untriggered = run(input, :boss, %{"critical" => "0"})
    assert facts(untriggered, :eclipse).glory == 0
    intermittent = run(input, :packs, %{"critical" => "12", "ambush" => "4"})
    assert_in_delta facts(intermittent, :eclipse).glory, 36, 0.01
    locked = run(physical(~w(44017 63282)), :boss, %{"critical" => "1"})
    assert facts(locked, :eclipse).conditional == 0
    assert facts(locked, :eclipse).steady == 3
    refute Enum.any?(locked.fields, &(&1.key == :critical))
    assert run(input, :packs, %{"ambush" => [-1], "critical" => String.duplicate("9", 100_000)}) == run(input)
  end

  test "poison overlap, ordinary expiry and expected Necrotic applications use the same weapon and durations as Viper" do
    items = %{"main1" => measured_dagger(physical: {10, 20}, fire: {30, 40}), "gloves" => item("unique:97")}
    rows = [row("SkillGemViperStrike", ["SupportGemComorbidity"])]

    for keys <- [[], ~w(22050)] do
      input = prepare(rows, items, keys)
      estimate = Calculations.evaluate(input).viper
      p = run(input)
      poison = facts(p, :poison)
      assert poison.duration == estimate.duration
      assert poison.limit == estimate.limit
      assert hd(p.results).lines |> Enum.any?(&String.contains?(&1, "Plaguefinger"))
      assert facts(run(input, :opening), :poison).peak == 1
      assert facts(run(input, :boss, %{"stabs" => "0"}), :poison).peak == 0

      if keys == [] do
        assert poison.peak == 2 and poison.expected == 0
      else
        assert poison.peak == 1 and poison.blocked > 0
        assert poison.expected == poison.expiries * 0.5
      end
    end
  end

  test "a Squire has its own attributes and recent uses and only the linked ally receives Fire" do
    chest = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"str" => 80, "int" => 80})
    slots = %{"helmet" => item("unique:510"), "body" => chest}
    input = prepare([row("SkillGemWarBanner")], slots, ~w(52006 8791 39210))

    for {life, added} <- [{2500, 50}, {3000, 60}] do
      p =
        run(input, :boss, %{"life" => to_string(life), "used" => "2", "hits" => "8", "strikes" => "8"},
          squire: "SkillGemWhirlingAssault"
        )

      ally = facts(p, :squire)
      assert ally.more == 40 and ally.level == 89
      assert ally.shared == Calculations.evaluate(input).attributes.str
      assert ally.attributes["dexterity"] == 145
      assert ally.attributes["strength"] == 120 + ally.shared
      assert facts(p, :holyflame).per_hit == added
      assert facts(p, :holyflame).player == 0
      assert facts(p, :holyflame).mana == 87
      assert facts(p, :valour).first == 20 and facts(p, :valour).waves == 0
      assert facts(p, "WarBannerReservationPlayer").glory == 0
    end

    assert facts(run(input, :opening), :squire).more == 0
    assert facts(run(input, :packs, %{"linked" => "0"}), :holyflame).per_hit == 0
    {:ok, blocked} = Calculations.with_equipment(input, %{level: 90, items: Map.delete(slots, "body")})
    refute Enum.any?(run(blocked).results, &(&1.key == :holyflame))
    provisional = %{"helmet" => item("unique:510"), "ring1" => item(ring(), %{"str" => 80, "int" => 80})}
    {:ok, uncertain} = Calculations.with_equipment(input, %{level: 90, items: provisional})
    refute Enum.any?(run(uncertain).results, &(&1.key == :holyflame))
    {:ok, removed} = Calculations.with_equipment(input, %{level: 90, items: %{}})
    refute Enum.any?(run(removed).results, &(&1.key == :holyflame))
  end

  test "a Knight without a player attack can build Glory over time but cannot spend it early" do
    input = prepare([], %{}, ~w(60949 62406 7040))
    result = Enum.find(run(input).results, &(&1.key == :chariot))
    assert result.facts.glory == 28
    assert result.facts.spent == []
    assert Enum.any?(result.lines, &(&1 =~ "2 Glory every 2 s"))
    assert facts(run(input, :opening), :chariot).glory == 0
  end

  test "each skill charges separately and spends Glory only at the cap, with no free player strikes" do
    rows = [row("SkillGemViperStrike"), row("SkillGemWarBanner")]
    input = prepare(rows, %{"main1" => item(dagger())}, ~w(39210 7040))
    assert facts(run(input), "WarBannerReservationPlayer").glory == 60
    assert facts(run(input, :opening), :valour).waves == 0
    p = run(input, :boss, %{"hits" => "10", "strikes" => "2"})
    assert facts(p, "WarBannerReservationPlayer").spent == [4.5, 14.5, 24.5]
    assert facts(p, :chariot).spent == [4.5]
    assert facts(p, :valour).waves == 24
    idle = run(input, :boss, %{"hits" => "10", "strikes" => "0"})
    assert facts(idle, :valour).waves == 0
  end

  test "unique effects fail closed and encounter access follows the account and weapon set" do
    for patch <- ["1.0.0", "1.0.1"], key <- ~w(38 510 112 306) do
      {:ok, gear} = Gear.fetch(Gear.latest()[patch])
      raw = gear["uniques"][key]
      assert {:ok, _, _, _} = Profiles.fetch(raw, gear)
      assert :unreviewed = Profiles.fetch(Map.put(raw, "effects", raw["effects"] ++ ["Unknown"]), gear)
      assert :unreviewed = Profiles.fetch(Map.put(raw, "visual_id", "x"), gear)
    end

    scope = user_scope_fixture()
    plan = put_in(shadow([]), ["skills", Access.at(0), "set"], "1")
    ws = %Explore{owner: scope.user.id, plan: plan, level: 90, slots: %{}, items: %{}, revision: Gear.latest()["1.0.1"]}
    assert {:error, :unavailable} = Explore.encounter(nil, ws, :current, "1", %{})
    assert {:error, :unavailable} = Explore.encounter(user_scope_fixture(), ws, :current, "1", %{})
    assert {:ok, nil} = Explore.encounter(scope, ws, :current, "2", %{})
    assert {:ok, %{scenario: :opening}} = Explore.encounter(scope, ws, :current, "1", %{"scenario" => "opening"})
    assert {:error, :unavailable} = Explore.encounter(scope, ws, :current, "3", %{})
  end

  test "Remnants need separate creation and pickup events and a hypothetical provider cannot grant damage" do
    input = physical(~w(19530))
    refute Enum.any?(run(input).results, &(&1.key == :kalguur))
    params = %{"ward" => "1", "immobilise" => "5", "kills" => "3", "delay" => "0", "collect" => "50"}
    assert %{spawned: 25.0, collected: 12.5} = facts(run(input, :packs, params), :kalguur)
    assert %{spawned: 2.5, collected: 1.25} = facts(run(input, :boss, params), :kalguur)
    assert facts(run(input, :boss, Map.put(params, "delay", "8")), :kalguur).collected == 0
    refute Enum.any?(run(input, :opening, params).results, &(&1.key == :kalguur))
    assert input.skills == physical(~w(19530)).skills
    assert facts(run(physical(~w(44017)), :boss, %{"ward" => "1"}), :kalguur).spawned == 0
  end

  test "Impending Doom needs deaths, Imminent Doom needs removals and a toad is not a guaranteed hit" do
    for {id, trigger} <- [{"SupportGemImpendingDoom", :death}, {"SupportGemImpendingDoomTwo", :removal}] do
      input = prepare([row("SkillGemTemporalChains", [id, "SupportGemDoedresUndoing"])], %{})
      boss = run(input, :boss, %{"removals" => "4", "kills" => "99"})
      p = facts(boss, "SkillGemTemporalChains")
      assert p.trigger == trigger
      assert p.events == if(trigger == :death, do: 0, else: 4)
      assert p.zones == 2 and p.toads == 8
      assert p.delay == 1500
      assert_in_delta p.duration, if(trigger == :death, do: 9, else: 3.6), 0.001
      assert Enum.any?(hd(boss.results).lines, &String.contains?(&1, "Focused Curse fits"))
      assert facts(run(input, :opening), "SkillGemTemporalChains").events == 0
      assert facts(run(input, :packs), "SkillGemTemporalChains").events > 0
    end
  end

  test "persistent curses outlast a single cast without inventing natural removals or permanent areas" do
    key = "SkillGemTemporalChains"
    persistent = prepare([row(key, ["SupportGemImpendingDoom"])], %{}, ["59"])
    packs = run(persistent, :packs, %{"kills" => "2"})
    assert %{duration: :infinite, events: 57} = first = facts(packs, key)
    assert first.delay == 1500
    assert facts(run(persistent, :boss), key).events == 0

    removal = prepare([row(key, ["SupportGemImpendingDoomTwo"])], %{}, ["59"])
    boss = run(removal, :boss, %{"removals" => "0"})
    assert %{duration: :infinite, events: 0} = facts(boss, key)
    assert facts(run(removal, :boss), key).events == 0
    assert Enum.any?(hd(boss.results).lines, &String.contains?(&1, "expire"))
    assert facts(run(removal, :boss, %{"removals" => "1"}), key).events == 1
    focus = %{effect: :self_cast_curse, skills: [key], extra: [], spirit: 60}
    repeat = run(removal, :boss, %{"removals" => "1", "recovery" => "999"}, fight: focus)
    assert repeat.fight.normal.count == 9
    assert repeat.fight.conservative.casts == 1
    assert repeat.fight.conservative.count == 0

    ground = prepare([row(key, ["SupportGemDoedresUndoing"])], %{}, ["59"])
    assert %{duration: duration, zones: 2} = facts(run(ground), key)
    assert is_number(duration)

    changed = put_in(persistent.passives["59"].source["stats"]["curses_never_expire"], 0)
    assert is_number(facts(run(changed), key).duration)
  end

  test "activation alternatives respect actual gear requirements, supports and Whispers of Doom" do
    rows = [row("SkillGemDespair", ["SupportGemFocusedCurse"])]
    delay = fn input -> facts(run(input), "SkillGemDespair").delay end
    boots = %{"boots" => item("unique:112")}
    assert delay.(prepare(rows, boots, ~w(21748 47759))) == 900
    assert delay.(prepare(rows, boots, ~w(21748))) == 450
    measured = Map.put(boots, "main1", item(dagger(), %{"int" => 55}))
    assert delay.(prepare(rows, measured, ~w(47759))) == 0
    assert delay.(prepare(rows, measured, ~w(47759), level: 32)) == 1500
  end

  test "Archmage, Sanguimancy and Mind Over Matter share one burst and never pre-credit future pickups" do
    input = prepare([row("SkillGemDespair"), row("SkillGemArchmage"), row("SkillGemManaRemnants")], %{}, ~w(8415 45918))

    params = %{
      "mana" => "1000",
      "life" => "2500",
      "casts" => "3",
      "damage" => "500",
      "recovery" => "100",
      "afflicted" => "30",
      "delay" => "0"
    }

    boss = run(input, :boss, params)
    p = facts(boss, "SkillGemDespair").burst
    assert p.cost == %{life: 178, mana: 239}
    assert p.after_burst == %{life: 1966, mana: 283}
    assert p.diverted == 283 and p.after_hit == %{life: 1749, mana: 0} and p.recovered == 100
    assert facts(boss, :mana_remnants).collected == 15
    assert facts(boss, :life_remnants).collected == 10
    late = run(input, :boss, Map.put(params, "delay", "8"))
    assert facts(late, :life_remnants).collected == 0 and facts(late, :mana_remnants).collected == 0
    assert facts(late, "SkillGemDespair").burst == p
    empty = run(input, :packs, %{"mana" => "100", "life" => "100"})
    assert facts(empty, "SkillGemDespair").burst.paid == 0
    assert facts(empty, "SkillGemDespair").burst.recovered == 0
    assert facts(empty, :mana_remnants).spawned == 0
  end

  test "sprinting alone cannot hit, flat mitigation does not erase the event and no explosion is guaranteed" do
    slots = %{
      "main1" => item(dagger(), %{"int" => 80, "dex" => 20}),
      "body" => item("unique:38"),
      "gloves" => item("unique:306")
    }

    input = prepare([row("SkillGemShroud")], slots, ~w(38813))
    empty = run(input, :packs, %{"nearby" => "0"})
    assert facts(empty, :swarm).hits == 0 and facts(empty, :illusion).conditional == 0
    sprint = run(input, :boss, %{"sprint" => "3", "nearby" => "30", "scales" => "20", "incoming" => "2"})
    assert %{hits: 10, base: {79, 118}, range: {18, 57}, more_stun: 300} = facts(sprint, :swarm)
    assert facts(sprint, :illusion) == %{incoming: 2, conditional: 10}
    assert facts(run(input, :opening), :illusion).conditional == 0
    assert facts(run(input), :swarm).scales == nil
  end

  test "the pinned Ritualist export decides whether Siren’s Scales absorbs the entire self-hit" do
    slots = %{"gloves" => item("unique:306"), "main1" => item(dagger(), %{"int" => 80, "dex" => 20})}

    for {version, base, remaining, stun} <- [
          {"1.0.0c", {39, 59}, {0, 0}, 100},
          {"1.0.1", {79, 118}, {18, 57}, 300}
        ] do
      tree = Enum.find(Trees.versions(), &(&1.version == version))
      input = prepare([], slots, ~w(38813), revision: tree.revision)
      result = run(input, :boss, %{"scales" => "20"})
      assert %{hits: 20, base: ^base, range: ^remaining, more_stun: ^stun} = facts(result, :swarm)
    end
  end

  test "efficiency, partial Life costs and Mana diversion share a spell budget" do
    spell = "SkillGemDespair"
    burst = fn input, params -> facts(run(input, :boss, params), spell).burst end
    cheap = prepare([row(spell, ["SupportGemInspirationTwo"])], %{})
    assert %{paid: 1, cost: %{mana: 106}} = burst.(cheap, %{"mana" => "150", "casts" => "1"})
    mixed = prepare([row(spell)], %{}, ~w(50302))
    assert %{paid: 0, cost: %{life: 10}} = burst.(mixed, %{"life" => "1"})
    protected = prepare([row(spell)], %{}, ~w(9226))
    result = burst.(protected, %{"life" => "460", "mana" => "1000", "casts" => "1", "damage" => "500"})
    assert result.diverted == 50 and result.after_hit == %{life: 10, mana: 772}
    derange = prepare([row(spell, ["SupportGemDerange"])], %{})
    assert facts(run(derange), spell).status == :unavailable
    assert hd(run(derange).results).summary =~ "Energy Shield"
  end

  test "the activation alternative includes Ritualistic Curse and the duration reflects its own links" do
    spell = "SkillGemDespair"
    input = prepare([row(spell, ~w(SupportGemRitualisticCurse SupportGemPersistenceTwo))], %{})
    p = run(input)
    assert facts(p, spell).delay == 1950
    assert_in_delta facts(p, spell).duration, 12.15, 0.001
    assert Enum.any?(hd(p.results).lines, &String.contains?(&1, "0.975 s delay"))
    reduced = prepare([row(spell, ~w(SupportGemFastForwardTwo))], %{})
    assert_in_delta facts(run(reduced), spell).duration, 5.85, 0.001
    zones = prepare([row(spell, ~w(SupportGemDoedresUndoing SupportGemOverabundanceTwo))], %{})
    assert %{zones: 3, toads: 12, duration: duration} = facts(run(zones), spell)
    assert_in_delta duration, 5.4, 0.001
  end

  test "only events in a paid curse window can trigger death or removal" do
    spell = "SkillGemDespair"
    death = prepare([row(spell, ~w(SupportGemImpendingDoom))], %{})
    removal = prepare([row(spell, ~w(SupportGemImpendingDoomTwo))], %{})
    assert facts(run(death, :packs, %{"casts" => "1"}), spell).events == 18
    assert facts(run(removal, :boss, %{"casts" => "1", "removals" => "300"}), spell).events == 1
  end

  test "a weapon-restricted grant cannot provide events on a wand while unarmed remains legal" do
    wand = item("base:Metadata/Items/Weapons/OneHandWeapons/Wands/FourWand1")
    rows = [row("SkillGemDespair")]
    slots = %{"main1" => wand, "body" => item("unique:38")}
    blocked = run(prepare(rows, slots, ~w(19530)))
    refute Enum.any?(blocked.results, &(&1.key in [:bloodstalker, :illusion]))
    refute Enum.any?(blocked.fields, &(&1.key in [:prey, :incoming]))
    assert facts(run(prepare(rows, %{}, ~w(19530))), :bloodstalker).recovery > 0
  end

  test "a fixed Life total and Blood Magic take precedence over a requested Link scenario" do
    chest = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"str" => 80, "int" => 80})
    slots = %{"helmet" => item("unique:510"), "body" => chest}
    one = run(prepare([], slots, ~w(56349)), :boss, %{"life" => "3000"})
    assert %{life: 1, per_hit: 0} = facts(one, :holyflame)
    refute Enum.any?(one.fields, &(&1.key == :life))
    blood = run(prepare([], slots, ~w(51749)), :boss, %{})
    assert facts(blood, :holyflame).mana == 0
    assert facts(blood, :holyflame).life_cost == 87
    assert facts(run(prepare([], slots, ~w(51749 56349)), :boss), :holyflame).status == :unavailable
    assert facts(run(physical(~w(51749 56349 63282)), :boss), :eclipse).status == :unavailable
    naked = prepare([], %{}, ~w(52006 8791))
    roll = prepare([], %{"ring1" => item(ring(), %{"str" => 80})}, ~w(52006 8791))
    assert facts(run(roll), :squire).shared == facts(run(naked), :squire).shared
  end

  test "sprint contacts respect cooldown recovery and the Scales control needs a payable self-hit path" do
    gear = %{
      "main1" => item(dagger(), %{"int" => 80, "dex" => 20}),
      "body" => item("unique:38"),
      "gloves" => item("unique:306")
    }

    inputs = %{"sprint" => "3", "nearby" => "3"}
    fast = run(prepare([], gear, ~w(38813 11037)), :boss, inputs)
    assert facts(fast, :swarm).hits == 11
    assert facts(fast, :illusion).conditional == 11

    for nodes <- [[], ~w(38813 51749)] do
      refute Enum.any?(run(prepare([], gear, nodes)).fields, &(&1.key == :scales))
    end
  end

  test "Glory uses each Banner’s links and only the active Banner’s spending generates Valour" do
    key = "WarBannerReservationPlayer"
    slots = %{"main1" => item(dagger())}
    attack = row("SkillGemViperStrike")
    cheap = row("SkillGemWarBanner", ["SupportGemDaressosPassion"])
    p = run(prepare([attack, cheap], slots, ~w(39210 7040)))
    assert facts(p, key).spent == [24.5]
    assert facts(p, key).required == 50 and facts(p, :valour).valour == 20
    assert facts(p, :chariot).spent == []

    kills = row("SkillGemWarBanner", ["SupportGemGloriousCarnage"])
    linked = run(prepare([kills], slots, ~w(7040)))
    assert facts(linked, key).glory == 60 and facts(linked, :chariot).glory == 0
    assert Enum.any?(linked.fields, &(&1.key == :kills))
    longer = row("SkillGemWarBanner", ["SupportGemPersistenceTwo"])
    p = run(prepare([attack, longer], slots, ~w(39210)), :boss)
    assert facts(p, key).spent == [4.5, 18.0]
    assert facts(p, key).coverage == 25.5 and facts(p, :valour).waves == 16
  end

  test "Glory and Waves of Justice respect the per-monster and per-wave cooldowns at high attack speeds" do
    rows = [row("SkillGemViperStrike"), row("SkillGemWarBanner")]
    input = prepare(rows, %{"main1" => item(dagger())}, ~w(39210))
    fast = %{"hits" => "7", "strikes" => "7"}
    boss = run(input, :boss, fast)
    packs = run(input, :packs, fast)
    assert_in_delta hd(facts(boss, "WarBannerReservationPlayer").spent), 36 / 7, 0.00001
    assert facts(packs, :valour).waves == 13
    idle = run(input, :boss, %{"hits" => "0", "strikes" => "10"})
    assert %{first: 20.0, waves: 8, ready: 22.45, valour: 12} = facts(idle, :valour)
  end

  test "a Herald cannot fund a Banner alone, even if a forged hit rate is supplied" do
    rows = [row("SkillGemHeraldOfIce"), row("SkillGemWarBanner")]
    p = run(prepare(rows, %{"main1" => item(dagger())}), :boss, %{"hits" => "10"})
    assert facts(p, "WarBannerReservationPlayer").glory == 0
    refute Enum.any?(p.fields, &(&1.key == :hits))
  end

  test "Viper counts each eligible hand even when no numerical rank was saved" do
    phys = measured_dagger(physical: {20, 35})
    fire = measured_dagger(fire: {20, 35})
    dual = %{"main1" => phys, "off1" => phys}
    mixed = %{"main1" => phys, "off1" => fire}
    strike = row("SkillGemViperStrike")

    for rank <- [nil, 20] do
      first = fn rows, slots, keys ->
        input = %{prepare(rows, slots, keys) | viper_level: rank}
        facts(run(input, :opening), :poison)
      end

      assert first.([strike], dual, []).peak == 2
      assert first.([strike], dual, ~w(22050)).peak == 1
      assert first.([strike], mixed, []).peak == 1
      assert first.([strike], Map.put(mixed, "gloves", item("unique:97")), []).peak == 2
      assert first.([strike], %{"main1" => fire}, []).status == :unavailable
      added = row("SkillGemViperStrike", ~w(SupportGemChaosInfusion))
      assert first.([added], %{"main1" => fire}, []).peak == 1
    end
  end

  test "a cooldown can outlast the poison and a second stocked use can overlap" do
    slots = %{"main1" => measured_dagger(physical: {10, 20})}

    check = fn links, keys ->
      input = prepare([row("SkillGemViperStrike", ["SupportGemComorbidity" | links])], slots, keys)
      facts(run(input), :poison)
    end

    assert %{peak: 1, duration: 3.2, stabs: 3} = check.(~w(SupportGemHourglass), [])
    assert %{peak: 1, expiries: 3, expected: 1.5} = check.(~w(SupportGemHourglass), ~w(22050))
    assert %{peak: 1, stabs: 4} = check.(~w(SupportGemExpanse), [])
    assert %{peak: 2, stabs: 3} = check.(~w(SupportGemHourglass SupportGemSecondWind), [])
  end

  test "Remnant links decide who receives the resource and which effects arrive in time" do
    params = %{"afflicted" => "30", "critical" => "2", "delay" => "0"}

    mana = fn supports ->
      input = prepare([row("SkillGemManaRemnants", supports)], %{})
      facts(run(input, :boss, params), :mana_remnants)
    end

    shared = mana.(~w(SupportGemFigurehead))
    assert shared.allies and shared.gain == 4215 and shared.total == 0
    late = mana.(~w(SupportGemInterludeTwo))
    assert late.collected == 15 and late.paid == 13 and late.amount == 393 and late.total == 5109
    extra = mana.(~w(SupportGemAdditionalRemnantTwo))
    assert_in_delta extra.spawned, 20.25, 0.0001
    enhanced = mana.(~w(SupportGemInterlude))
    assert enhanced.amount == 351
    ward = facts(run(physical([]), :packs, %{"ward" => "1"}), :kalguur)
    assert ward.amount == 205 and ward.cost == 30
  end

  test "a conditional Stealth grant needs a hit, and Conceal funds only ambushes made through Shroud" do
    slots = %{"main1" => item(dagger())}
    skills = [row("SkillGemWhirlingBlades"), row("SkillGemEclipse")]
    triggered = run(prepare(skills, slots, ~w(11312 25344)))
    assert facts(triggered, :shadows).cooldown == 8
    refute Enum.any?(triggered.fields, &(&1.key == :ambush and &1.value > 0))
    refute Enum.any?(Enum.flat_map(triggered.results, & &1.lines), &String.contains?(&1, "Find a way"))
    conceal = prepare(skills ++ [row("SkillGemShroud", ["SupportGemConceal"])], slots)
    assert facts(run(conceal), :eclipse).glory == 30
    assert facts(run(conceal, :packs, %{"ambush" => "0"}), :eclipse).glory == 0
  end

  test "Eclipse charges from its own links and respects Life reservation and payment" do
    slots = %{"main1" => item(dagger())}
    kill = prepare([row("SkillGemEclipse", ["SupportGemGloriousCarnage"])], slots)
    assert_in_delta facts(run(kill), :eclipse).glory, 60, 0.0001
    assert facts(run(kill, :boss), :eclipse).glory == 0
    life = prepare([row("SkillGemEclipse", ["SupportGemLifetap"])], slots)
    assert %{mana: 0, life: 116} = facts(run(life), :eclipse)
    assert %{mana: 0, life: 116} = facts(run(physical(~w(51749))), :eclipse)

    alternative =
      prepare([row("SkillGemGrimBargain", ["SupportGemAtzirisCommunion"]), row("SkillGemEclipse")], slots, ~w(14793))

    result = run(alternative)
    assert facts(result, :eclipse).conditional == 3
    refute Enum.any?(hd(result.results).lines, &String.contains?(&1, "needs Spirit"))
    assert facts(run(physical(~w(19530)), :packs, %{"life" => "5000"}), :bloodstalker).recovery == 750
  end

  test "Phantom Kris roll is bounded by the equipped base and reflected in both previews" do
    slots = %{
      "main1" => item("base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger10"),
      "body" => item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"dex" => 55, "int" => 40})
    }

    input = prepare([row("SkillGemWhirlingBlades"), row("SkillGemEclipse")], slots)
    assert facts(run(input), :blades).full == 55
    assert facts(run(input, :boss, %{"dagger_darkness" => "7"}), :eclipse).maximum == 37
    assert facts(run(input, :boss, %{"dagger_darkness" => "8"}), :eclipse).maximum == 35
  end

  test "confirmed Grasp explosions supply only collected Darkness to Eclipse" do
    slots = %{"main1" => item(dagger())}
    input = prepare([row("SkillGemBladeOfNight"), row("SkillGemEclipse")], slots)
    params = %{"delay" => "1", "grasp" => "5"}
    p = run(input, :boss, params)
    assert facts(p, :grasp).collected == 5
    assert facts(p, :eclipse).glory == 15
    assert facts(run(input, :boss, Map.put(params, "delay", "12")), :eclipse).glory == 0
    with_fortune = prepare([row("SkillGemBladeOfNight")], slots, ~w(63282))
    assert facts(run(with_fortune), :grasp).cloak == 5
  end

  test "a manual damage spell pays Archmage directly without requiring a curse" do
    input = prepare([row("SkillGemArc"), row("SkillGemArchmage")], %{}, ~w(45918))
    p = run(input, :boss, %{"mana" => "1000", "life" => "2000", "damage" => "500", "recovery" => "200"})
    assert %{paid: 3, cost: %{mana: 142}, diverted: 500, recovered: 200} = facts(p, "SkillGemArc")
    assert facts(p, "SkillGemArc").after_hit == %{mana: 74, life: 2000}
    assert facts(run(input, :opening), "SkillGemArc").diverted == 0
    dual = prepare([row("SkillGemDespair"), row("SkillGemArc", ~w(SupportGemHourglass))], %{})
    p = run(dual)
    assert facts(p, "SkillGemDespair").burst.paid == 3
    assert facts(p, "SkillGemArc").paid == 1
    assert Enum.count(p.fields, &(&1.key == :mana)) == 1
  end

  test "linked cooldowns limit a spell burst even without an Hourglass stat" do
    for {name, link, stock} <- [
          {"Arc", "NovaProjectilesTwo", 1},
          {"Arc", "BreachlordsAmalgam", 3},
          {"Arc", "ZarokhsRevolt", 1},
          {"IceNova", "ZarokhsRefrain", 1},
          {"Despair", "HayoxisFulmination", 1}
        ] do
      key = "SkillGem" <> name
      input = prepare([row(key, ["SupportGem" <> link])], %{})
      result = facts(run(input, :packs, %{"mana" => "4000", "casts" => "7"}), key)
      assert Map.get(result, :burst, result).paid == stock
    end

    spell = prepare([row("SkillGemArc", ~w(SupportGemHourglass))], %{}, ~w(58418))
    assert facts(run(spell), "SkillGemArc").paid == 2
  end

  test "linked ranks change the cost before affordability is checked" do
    for {link, rank, cost} <- [{"LightningMastery", 21, 90}, {"UhtredsExodus", 23, 109}] do
      spell = prepare([row("SkillGemArc", ["SupportGem" <> link])], %{})
      p = facts(run(spell, :opening, %{"mana" => "85"}), "SkillGemArc")
      assert p.rank == rank and p.cost.mana == cost and p.paid == 0
    end
  end

  test "linked conditions cannot bootstrap Viper Strike or its Glory gains" do
    for link <- ~w(SupportGemMeginordsPride SupportGemZerphisLegacy SupportGemComboFinisher SupportGemDarkTorture) do
      rows = [row("SkillGemViperStrike", [link]), row("SkillGemWarBanner")]
      input = prepare(rows, %{"main1" => measured_dagger(physical: {25, 30})}, ~w(39210))
      p = run(input, :boss)
      assert facts(run(input, :opening), :poison).status == :unavailable
      assert facts(p, :poison).status == :unavailable
      assert facts(p, "WarBannerReservationPlayer").glory == 0
      assert facts(p, :valour).waves == 0
    end

    eclipse = prepare([row("SkillGemEclipse", ["SupportGemDelayedGratification"])], %{})
    assert facts(run(eclipse), :eclipse).status == :unavailable
    assert hd(run(eclipse).results).summary =~ "Delayed Gratification"
  end

  test "the damaging parts of a manual multi-part attack can charge a Banner" do
    mace = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1")
    rows = [row("SkillGemRollingSlam"), row("SkillGemWarBanner")]
    p = run(prepare(rows, %{"main1" => mace}), :boss)
    assert hd(facts(p, "WarBannerReservationPlayer").spent) == 4.5
  end

  test "Blood Magic still allows Selfless Remnants to restore an ally's Mana" do
    input = prepare([row("SkillGemManaRemnants", ["SupportGemFigurehead"])], %{}, ~w(51749))
    p = run(input, :boss, %{"afflicted" => "30", "critical" => "2", "delay" => "0"})
    assert %{gain: 4215.0, total: 0, allies: true} = facts(p, :mana_remnants)
  end

  test "a hand cannon cannot supply attack hits from a loaded ammunition skill" do
    rows = [row("SkillGemArmourPiercingRounds"), row("SkillGemWarBanner")]
    source = "base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/"
    chest = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"str" => 80, "dex" => 80})
    gear = %{"body" => chest, "ring1" => item(ring(), %{"str" => 40})}
    normal = prepare(rows, Map.put(gear, "main1", item(source <> "FourCrossbow1")))
    cannon = prepare(rows, Map.put(gear, "main1", item(source <> "FourCrossbow14Endgame")))
    refute Map.has_key?(Calculations.evaluate(cannon).blocked, "main1")

    assert hd(facts(run(normal, :boss), "WarBannerReservationPlayer").spent) == 4.5
    p = run(cannon, :boss, %{"hits" => "10"})
    refute Enum.any?(p.fields, &(&1.key == :hits))
    assert facts(p, "WarBannerReservationPlayer").glory == 0
  end

  test "a player attack on cooldown cannot supply a continuous stream of Glory or waves" do
    slots = %{"main1" => measured_dagger(physical: {25, 30})}
    banner = row("SkillGemWarBanner")
    key = "WarBannerReservationPlayer"
    limited = row("SkillGemViperStrike", ~w(SupportGemHourglass))

    for v <- Trees.versions() do
      boss = fn attacks ->
        input = prepare(attacks ++ [banner], slots, ~w(39210 7040), revision: v.revision)
        run(input, :boss)
      end

      timed = boss.([limited])
      assert facts(timed, :poison).stabs == 3
      assert %{spent: [], glory: 30.0} = facts(timed, key)
      assert %{spent: [], glory: 30.0} = facts(timed, :chariot)
      assert %{first: 20.0, waves: 0} = facts(timed, :valour)

      shroud = boss.([row("SkillGemShroud")])
      assert %{spent: [], glory: 40.0} = facts(shroud, key)
      assert facts(shroud, :valour).waves == 0

      mixed = boss.([limited, row("SkillGemWhirlingBlades")])
      assert hd(facts(mixed, key).spent) == 4.5
      assert facts(mixed, :valour).waves == 2

      stocked = boss.([row("SkillGemViperStrike", ~w(SupportGemHourglass SupportGemSecondWind))])
      assert facts(stocked, :poison).stabs == 3
      assert %{spent: [], glory: 21.0} = facts(stocked, key)
    end
  end

  test "unsupported payment and damage conditions cannot supply free hits" do
    for v <- Trees.versions(),
        {link, weapon, reason} <- [
          {"OlrothsHubris", measured_dagger(fire: {35, 40}), "Ward"},
          {"Derange", measured_dagger(physical: {25, 30}), "Energy Shield"},
          {"EinharsBeastrite", measured_dagger(physical: {25, 30}), "Low Life"}
        ] do
      rows = [row("SkillGemViperStrike", ["SupportGem" <> link]), row("SkillGemWarBanner")]
      input = prepare(rows, %{"main1" => weapon}, ~w(39210), revision: v.revision)
      first = run(input, :opening)
      assert facts(first, :poison).status == :unavailable
      assert Enum.find(first.results, &(&1.key == :poison)).summary =~ reason
      p = run(input, :boss)
      assert facts(p, :poison).status == :unavailable
      assert facts(p, "WarBannerReservationPlayer").glory == 0
      assert facts(p, :valour).waves == 0
    end
  end

  test "an attack that requires movement needs a separate check" do
    rows = [row("SkillGemViperStrike", ["SupportGemHitAndRun"]), row("SkillGemWarBanner")]
    input = prepare(rows, %{"main1" => measured_dagger(physical: {25, 30})}, ~w(39210))
    assert facts(run(input, :opening), :poison).status == :unavailable
    boss = run(input, :boss)
    assert facts(boss, :poison).status == :unavailable
    assert facts(boss, "WarBannerReservationPlayer").glory == 0
    assert facts(boss, :valour).waves == 0
  end

  test "a short Banner still waits for its own charges and only spends Glory when placed" do
    for v <- Trees.versions() do
      boss = fn links ->
        rows = [row("SkillGemViperStrike"), row("SkillGemWarBanner", links)]
        run(prepare(rows, %{"main1" => item(dagger())}, ~w(39210), revision: v.revision), :boss)
      end

      links = ~w(SupportGemExpanse SupportGemFastForwardTwo)
      p = boss.(links)
      assert %{spent: [4.5, 12.5, 20.5, 28.5], coverage: 21.0} = facts(p, "WarBannerReservationPlayer")
      stocked = boss.(links ++ ["SupportGemSecondWind"])
      assert %{spent: [4.5, 11.0, 20.5], coverage: 19.5} = facts(stocked, "WarBannerReservationPlayer")
    end
  end

  test "only an available charge of Shroud can supply Conceal" do
    for v <- Trees.versions() do
      charge = fn links ->
        rows = [row("SkillGemShroud", ["SupportGemConceal" | links]), row("SkillGemEclipse")]
        input = prepare(rows, %{"main1" => item(dagger())}, [], revision: v.revision)
        facts(run(input, :boss, %{"ambush" => "1"}), :eclipse)
      end

      assert %{glory: 40.0, uses: 0} = charge.([])
      # Extra stock pays at 1 and 2 s. The next use at 19 s comes after
      # two seconds of Glory decay.
      assert %{spent: 30.0, uses: 0, glory: remaining} = charge.(["SupportGemSecondWind"])
      assert_in_delta remaining, 26.0, 0.00001
      assert charge.(["SupportGemIngenuity"]).glory > 40
    end
  end

  test "an ambush waits for both payments before committing a charge of Shroud" do
    order = ~w(SkillGemWhirlingBlades SkillGemEclipse SkillGemShroud)
    input = prepare(Enum.map(order, &row/1), %{"main1" => item(dagger())})
    focus = %{effect: :extra_knives, skills: order, spirit: 60, extra: []}
    params = %{"ambush" => "9", "mana" => "120", "recovery" => "20"}
    blocked = run(input, :boss, params, fight: focus).fight.normal
    assert blocked.ambushes == 0
    assert blocked.spent.mana == 0
    assert blocked.stopped =~ "Shroud"

    working = run(input, :boss, %{params | "mana" => "158"}, fight: focus).fight.normal
    assert working.ambushes > 0
    assert working.actions == working.ambushes * 2
  end

  test "only an independently damaging attack can supply the opening Glory" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")}

    talisman = item("base:Metadata/Items/Weapons/TwoHandWeapons/Talismans/Talisman1")

    for {name, slots} <- [
          {"ToxicDomain", slots},
          {"ElementalSundering", slots},
          {"WyvernDevour", %{"main1" => talisman}},
          {"Duplicity", %{"main1" => item(dagger()), "off1" => item(dagger())}}
        ] do
      input = prepare([row("SkillGem" <> name), row("SkillGemWarBanner")], slots)

      for scenario <- [:opening, :boss] do
        banner = facts(run(input, scenario), "WarBannerReservationPlayer")
        assert banner.glory == 0
        assert banner.spent == []
      end
    end

    rows = [row("SkillGemViperStrike"), row("SkillGemWarBanner")]
    first = run(prepare(rows, %{"main1" => item(dagger())}), :opening)
    assert facts(first, "WarBannerReservationPlayer").glory == 1
  end

  test "a channel must be affordable for its minimum duration before it can enable an interaction" do
    mace = item("base:Metadata/Items/Weapons/TwoHandWeapons/TwoHandMaces/FourTwoHandMace1")
    rows = [row("SkillGemSuperchargedSlam"), row("SkillGemWarBanner")]
    attack = prepare(rows, %{"main1" => mace})
    glory = fn input, pools -> facts(run(input, :boss, pools), "WarBannerReservationPlayer").glory end
    # 3,203 Mana per minute for at least 1,000 ms at rank 20.
    assert glory.(attack, %{"mana" => "53"}) == 0
    assert glory.(attack, %{"mana" => "54"}) > 0

    life = prepare(rows, %{"main1" => mace}, ["51749"])
    assert glory.(life, %{"life" => "53"}) == 0
    assert glory.(life, %{"life" => "55"}) > 0

    fire = prepare([row("SkillGemRagingSpirits"), row("SkillGemFlameblast")], %{})
    # 3,450 Mana per minute for at least 490 ms.
    for {mana, enabled} <- [{"28", false}, {"29", true}] do
      check = run(fire, :boss, %{"mana" => mana})

      assert Enum.any?(check.results, &match?(%{facts: %{opportunity: true, pair: %{event: :raging_spirits}}}, &1)) ==
               enabled
    end
  end

  test "a worn body armour supplies Kitavan Imprint and a Banner can restore both pools" do
    rows = [row("SkillGemWarBanner"), row("SkillGemViperStrike")]
    slots = %{"main1" => item(dagger())}
    nodes = ~w(16276 53367)
    unarmoured = run(prepare(rows, slots, nodes), :boss)
    assert hd(facts(unarmoured, "WarBannerReservationPlayer").spent) == 4.5
    armour = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1")
    armoured = run(prepare(rows, Map.put(slots, "body", armour), nodes), :boss)
    banner = Enum.find(armoured.results, &(&1.key == "WarBannerReservationPlayer"))
    assert hd(banner.facts.spent) == 3.0
    assert Enum.any?(banner.lines, &String.contains?(&1, "8% of maximum Life and 8% of maximum Mana"))
  end

  test "Harmony Within compares current pools after casting and keeps normal Mana recovery" do
    for v <- Trees.versions() do
      input = prepare([row("SkillGemArc")], %{}, ~w(30904), revision: v.revision)

      burst = fn mana ->
        p = %{"mana" => mana, "life" => "1300", "damage" => "1500", "casts" => "1", "recovery" => "25"}
        facts(run(input, :boss, p), "SkillGemArc")
      end

      protected = burst.("3000")
      assert protected.after_hit == %{life: 1300, mana: 1419}
      assert protected.recovered == 50
      assert burst.("1381").after_hit == %{life: 0, mana: 1300}
      assert burst.("1382").after_hit == %{life: 1101, mana: 0}
    end
  end

  test "a curse zone can reapply on the same boss, but only Doedre’s creates toads" do
    for {link, zones, toads} <- [
          {[], 0, 0},
          {~w(CursedGround), 1, 0},
          {~w(DoedresUndoing), 1, 4},
          {~w(HayoxisFulmination), 1, 0}
        ] do
      ids = Enum.map(["ImpendingDoomTwo" | link], &("SupportGem" <> &1))
      input = prepare([row("SkillGemDespair", ids)], %{})
      focus = %{effect: :self_cast_curse, skills: ["SkillGemDespair"], extra: [], spirit: 60}
      result = run(input, :boss, %{"casts" => "1", "removals" => "3"}, fight: focus)
      p = facts(result, "SkillGemDespair")
      assert p.zones == zones and p.toads == toads
      assert p.events == if(zones > 0, do: 3, else: 1)
      one = %{"casts" => "1", "removals" => "3", "mana" => to_string(p.burst.cost.mana), "recovery" => "0"}
      replay = run(input, :boss, one, fight: focus).fight.normal
      assert replay.casts == 1
      assert replay.count == p.events
      assert replay.toads == toads
    end
  end

  test "an unchanged label alone cannot verify the sprint interaction or its dependent effects" do
    alias Yap.Calculations.Ascendancy.Effects
    tree_meta = Enum.find(Trees.versions(), &(&1.version == "1.0.1"))
    {:ok, tree} = Trees.fetch(tree_meta.revision)
    input = prepare([], %{}, ~w(38813 62804), revision: tree_meta.revision)
    input = %{input | ascendancy: "Huntress3"}
    verified = fn input -> for %{key: key, verified: true} <- Effects.allocated(tree, input, :boss), do: key end
    assert Enum.sort(verified.(input)) == ~w(38813 62804)
    grant = input.passives["38813"].source["granted_skill"]
    edited = put_in(input, [Access.key!(:scaling), grant, "effects", Access.at(0), "stat_sets"], [])
    assert verified.(edited) == []
  end

  test "a missing Life Remnants grant cannot verify Blood Mage dependencies" do
    alias Yap.Calculations.Ascendancy.Effects
    tree_meta = Enum.find(Trees.versions(), &(&1.version == "1.0.1"))
    {:ok, tree} = Trees.fetch(tree_meta.revision)

    input =
      prepare([row("SkillGemDespair", ["SupportGemDoedresUndoing"])], %{}, ~w(8415 26383 23416 27667),
        revision: tree_meta.revision
      )

    input = %{input | ascendancy: "Witch2"}
    verified = fn input -> for %{key: key, verified: true} <- Effects.allocated(tree, input, :boss), do: key end
    assert Enum.sort(verified.(input)) == ~w(23416 26383 27667 8415)
    grant = input.passives["8415"].source["granted_skill"]
    edited = %{input | scaling: Map.delete(input.scaling, grant)}
    assert verified.(edited) == []
  end

  test "linked critical strike restrictions apply to the spell that would benefit from Sunder the Flesh" do
    alias Yap.Calculations.Ascendancy.Effects
    tree_meta = Enum.find(Trees.versions(), &(&1.version == "1.0.1"))
    {:ok, tree} = Trees.fetch(tree_meta.revision)

    nodes = fn rows ->
      input = prepare(rows, %{}, ~w(8415 26383 23416), revision: tree_meta.revision)
      for %{key: key, verified: true} <- Effects.allocated(tree, %{input | ascendancy: "Witch2"}, :boss), do: key
    end

    controlled = row("SkillGemSpark", ["SupportGemControlledDestruction"])
    assert "23416" in nodes.([controlled])
    refute "26383" in nodes.([controlled])
    assert "26383" in nodes.([controlled, row("SkillGemFireball")])

    for key <- ~w(SkillGemSpark SkillGemEssenceDrain) do
      refute "23416" in nodes.([row(key, ["SupportGemBrutalityThree"])])
    end

    assert "23416" in nodes.([row("SkillGemBonestorm", ["SupportGemBrutalityThree"])])

    for key <- ~w(SkillGemHexblast SkillGemLightningWarp SkillGemLivingBombPlayer) do
      refute "23416" in nodes.([row(key)])
      refute "26383" in nodes.([row(key)])
    end
  end

  test "a verified order pays the setup first without crediting a kill or an unverified payoff" do
    order = ~w(SkillGemContagion SkillGemEssenceDrain)
    focus = %{effect: :lead, order: order, skills: Enum.reverse(order), spirit: 60, extra: []}
    input = prepare(Enum.map(order, &row/1), %{})
    params = %{"recovery" => "999"}
    result = run(input, :packs, params, fight: focus)
    assert %{metric: :rotation, normal: normal, conservative: slower} = result.fight
    assert normal.opening == "Contagion"
    assert normal.actions == 60 and normal.count == 30
    assert normal.first_ms == 1000 and slower.first_ms == 1500
    assert slower.actions == 40 and slower.count == 20
    refute Yap.Calculations.Fight.quality(result)

    limited = run(input, :packs, %{"mana" => "1"}, fight: focus)
    assert %{count: 0, first_ms: nil, actions: 0} = limited.fight.normal
    without_setup = run(prepare([row("SkillGemEssenceDrain")], %{}), :packs, params, fight: focus)
    refute without_setup && without_setup.fight
  end

  @staff "base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1"
  @steps ~w(SkillGemTempestFlurry SkillGemSiphoningStrike SkillGemFallingThunder)
  @charge %{effect: :lead, order: @steps, skills: Enum.reverse(@steps), spirit: 60, extra: []}
  @steady %{"recovery" => "999", "weapon_ms" => "700"}

  defp thunder(rows \\ Enum.map(@steps, &row/1), keys \\ [], items \\ %{}) do
    staff = Map.put(item(@staff), "damage", %{"physical" => %{"min" => 100, "max" => 100}})
    prepare(rows, Map.put_new(items, "main1", staff), keys)
  end

  test "measured bows use passive speed once and an entered interval stays measured" do
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1")
    slots = %{"main1" => Map.put(bow, "damage", %{"physical" => %{"min" => 40, "max" => 80}})}

    for key <- ~w(SkillGemLightningArrow SkillGemIceShot) do
      focus = %{effect: :lead, skills: [key], spirit: 60, extra: []}

      play = fn ids, params ->
        input = prepare([row(key)], slots, ids)
        run(input, :boss, Map.put(params, "recovery", "999"), fight: focus).fight.normal
      end

      base = play.([], %{})
      fast = play.(~w(53280 65228 42459), %{})
      assert base.attacks == 60
      assert fast.attacks > base.attacks
      assert fast.damage > base.damage
      assert play.(~w(53280 65228 42459), %{"action_ms" => "500"}) == base

      pending = prepare([row(key)], Map.put(slots, "gloves", item("unique:97")))
      automatic = run(pending, :boss, %{"recovery" => "999"}, fight: focus)
      refute automatic.fight.normal[:damage]
      refute Yap.Calculations.Fight.quality(automatic)
      measured = run(pending, :boss, %{"recovery" => "999", "action_ms" => "475"}, fight: focus)
      assert measured.fight.normal.attacks == 63
      assert measured.fight.normal.damage > base.damage
      assert Yap.Calculations.Fight.quality(measured)
    end
  end

  test "Falling Thunder pays four Flurry uses and consumes a live Shock on the same enemy" do
    fight = run(thunder(), :boss, @steady, fight: @charge).fight
    assert %{metric: :attack, mechanic: :thunder, normal: normal, conservative: missed} = fight
    # 140% of weapon speed. The third and fourth uses have distinct penalties.
    assert normal.first_ms == 500 + 500 + 769 + 909 + 700 + 1167
    assert normal.charges == normal.slams and normal.slams == normal.count
    assert normal.actions == normal.slams * 6 + 4
    assert normal.spent.mana == normal.slams * (4 * 37 + 47 + 76) + 4 * 37
    assert missed.charges == 0 and missed.count == 0 and missed.slams == normal.slams
    assert missed.spent == normal.spent and missed.damage > 0
    assert_in_delta normal.damage - missed.damage, normal.slams * (724 + 437 * 3 - 437), 0.001
    assert normal.opening_damage == 5 * 140 + 452
    assert fight.other.normal.count < normal.count
    assert fight.other.normal.slams == normal.slams

    expired = run(thunder(), :boss, Map.put(@steady, "shock_ms", "700"), fight: @charge)
    assert expired.fight.normal == missed
    assert run(thunder(), :boss, Map.put(@steady, "shock_ms", "701"), fight: @charge).fight.normal == normal
    poor = run(thunder(), :boss, %{"mana" => "100", "recovery" => "0"}, fight: @charge)
    assert poor.fight.normal.count == 0 and poor.fight.normal.spent.mana == 0
  end

  test "the lightning cluster wins only when the character can afford its attacks" do
    staff = Map.put(item(@staff), "damage", %{"physical" => %{"min" => 100, "max" => 100}})
    rows = Enum.map(@steps, &row/1)
    lightning = prepare(rows, %{"main1" => staff}, ~w(11736 18651 26905 63863 8821))
    efficient = prepare(rows, %{"main1" => staff}, ~w(29408 31888 34300))

    compare = fn recovery ->
      params = %{"mana" => "415", "recovery" => recovery, "weapon_ms" => "700"}
      for input <- [lightning, efficient], do: run(input, :boss, params, fight: @charge).fight.normal
    end

    [damage, cost] = compare.("0")
    assert damage.count == 1 and cost.count == 2
    assert damage.opening_damage > cost.opening_damage and damage.sustained < cost.sustained
    assert damage.waits == 0 and damage.mana_shortfall_ms > 0
    {:ok, %{"gems" => gems}} = Gems.fetch(lightning.scaling_revision)
    ctx = Interactions.Context.build(lightning, Calculations.evaluate(lightning), rows, gems, scenario: :boss)
    dry = run(lightning, :boss, %{"mana" => "415", "recovery" => "0", "weapon_ms" => "700"}, fight: @charge)
    assert Calculations.Combat.Passives.generated(ctx, dry).mana_cost_efficiency > 0
    [damage, cost] = compare.("150")
    assert damage.mana_shortfall_ms == 0
    assert damage.count == cost.count and damage.count == 6
    assert damage.sustained > cost.sustained
  end

  test "a charged hit can cross a pack boundary, but cannot spend an expired charge" do
    fight = run(thunder(), :packs, Map.put(@steady, "weapon_ms", "550"), fight: @charge).fight
    assert fight.normal.first_ms in 3001..4500
    assert fight.normal.charges >= fight.normal.count
    slow = run(thunder(), :boss, %{"mana" => "205", "recovery" => "3"}, fight: @charge)
    assert slow.fight.normal.charges == 1
    assert slow.fight.normal.slams == 1
    assert slow.fight.normal.count == 0
    extended = thunder(Enum.map(@steps, &row/1), ~w(40480))
    live = run(extended, :boss, %{"mana" => "205", "recovery" => "3"}, fight: @charge)
    assert live.fight.normal.count == live.fight.normal.charges and live.fight.normal.count == 1
    assert live.fight.normal.spent == slow.fight.normal.spent
    assert live.fight.normal.first_ms > 15_000
  end

  test "quarterstaff branches change speed, damage, effective charges and actual Mana recovery independently" do
    compare = fn keys, params ->
      input = thunder(Enum.map(@steps, &row/1), keys)
      run(input, :boss, Map.merge(@steady, params), fight: @charge).fight.normal
    end

    plain = compare.([], %{})
    faster = compare.(~w(4536 11598 44516 37514), %{})
    assert faster.first_ms < plain.first_ms
    assert faster.count > plain.count
    heavy = compare.(~w(52392 30636), %{})
    assert heavy.first_ms > plain.first_ms
    assert_in_delta heavy.opening_damage, plain.opening_damage * 1.5, 0.001

    extra = compare.(~w(9444), %{})
    assert extra.count == plain.count and extra.charges == plain.charges
    assert_in_delta extra.damage - plain.damage, plain.count * 437, 0.001
    dry = %{"mana" => "530", "recovery" => "0"}
    assert compare.([], dry).count == 1
    assert compare.(~w(58198), dry).count == 2
    assert compare.(~w(58198), Map.put(dry, "shock_ms", "0")).slams == 1
    assert compare.(~w(58198 9444), %{dry | "mana" => "520"}).count == 1
  end

  test "the finisher must actually be able to Shock with the active equipment and Ascendancy" do
    rows = Enum.map(@steps, &row/1)

    for {keys, items} <- [
          {~w(9029), %{}},
          {[], %{"ring1" => item("unique:168")}},
          {[], %{"ring1" => item("unique:171")}}
        ] do
      normal = run(thunder(rows, keys, items), :boss, @steady, fight: @charge).fight.normal
      assert normal.charges == 0 and normal.slams > 0
    end

    shaper = thunder(rows, ~w(39640), %{"ring1" => item("unique:168")})
    empowered = run(shaper, :boss, @steady, fight: @charge).fight.normal
    assert empowered.charges > 0
    refute empowered[:damage]
  end

  test "a fixed Fire quarterstaff uses its base interval and cannot invent Physical damage for Shock" do
    fire = %{"fire" => %{"min" => 25, "max" => 40}}
    physical = %{"physical" => %{"min" => 100, "max" => 100}}

    play = fn ranges ->
      staff = Map.put(item("unique:204"), "damage", ranges)
      boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 10})
      slots = %{"main1" => staff, "boots" => boots}
      input = thunder(Enum.map(@steps, &row/1), [], slots)
      run(input, :boss, %{"recovery" => "999"}, fight: @charge)
    end

    for ranges <- [physical, Map.merge(fire, physical)] do
      invalid = play.(ranges)
      assert invalid.fight.normal.charges == 0
      refute invalid.fight.normal[:damage]
      refute Yap.Calculations.Fight.quality(invalid)
    end

    valid = play.(fire)
    assert valid.fight.normal.charges == 0
    assert is_number(valid.fight.normal.damage)
    assert valid.fight.assumptions.weapon_ms == 769
  end

  test "a conditional Shock restriction cannot prove charged damage until requirements are known" do
    rows = Enum.map(@steps, &row/1)
    held = thunder(rows, [], %{"helmet" => item("unique:76")})
    assert "helmet" in Calculations.evaluate(held).coverage.conditional
    result = run(held, :boss, @steady, fight: @charge)
    assert result.fight.normal.charges == 0
    refute Yap.Calculations.Fight.quality(result)

    active = put_in(held.equipment.items["main1"].values, %{dex: 25, int: 25})
    blocked = run(active, :boss, @steady, fight: @charge)
    assert blocked.fight.normal.charges == 0
    assert is_number(blocked.fight.normal.damage)
  end

  test "project a quarterstaff's fixed implicit once and withhold a changed implicit" do
    id = String.replace_suffix(@staff, "1", "4")
    plain = thunder(Enum.map(@steps, &row/1), ~w(58397 39567), %{"main1" => item(id)})
    "base:" <> key = id
    props = plain.gear["bases"][key]["properties"]
    average = (props["physical_damage_min"] + props["physical_damage_max"]) / 2
    focus = Map.put(@charge, :project_weapon, true)
    expected = run(thunder(), :boss, @steady, fight: @charge).fight.normal
    white = run(plain, :boss, @steady, fight: focus).fight.normal
    assert_in_delta white.damage, (average + 18) / 100 * expected.damage, 0.001
    edited = put_in(plain.gear["mods"]["QuarterstaffImplicitBaseLightningDamage1"]["stats"], [])
    refute run(edited, :boss, @steady, fight: focus).fight.normal[:damage]
    copy = Map.put(item(id), "damage", %{"lightning" => %{"min" => 100, "max" => 100}})
    measured = thunder(Enum.map(@steps, &row/1), ~w(58397 39567), %{"main1" => copy})
    assert_in_delta run(measured, :boss, @steady, fight: focus).fight.normal.damage, expected.damage, 0.001
  end

  test "separate payment supports from a link which disables the charged projectile" do
    [a, b, c] = @steps
    plain = run(thunder(), :boss, @steady, fight: @charge).fight.normal

    for id <- ~w(SupportGemInspiration SupportGemInspirationTwo) do
      cheaper = thunder([row(a, [id]), row(b), row(c)])
      result = run(cheaper, :boss, @steady, fight: @charge).fight.normal
      assert result.spent.mana < plain.spent.mana
      assert result.damage == plain.damage
    end

    for id <- ~w(SupportGemPursuit SupportGemRetreat) do
      changed = thunder([row(a), row(b), row(c, [id])])
      result = run(changed, :boss, @steady, fight: @charge).fight.normal
      refute result[:damage]
      assert result.count == 0
    end
  end

  test "only an explicit target can project a plain weapon and no unknown links can rank its damage" do
    blank = prepare(Enum.map(@steps, &row/1), %{"main1" => item(@staff)})
    owned = run(blank, :boss, @steady, fight: @charge)
    refute owned.fight.normal[:damage]
    refute Yap.Calculations.Fight.quality(owned)
    target = run(blank, :boss, @steady, fight: Map.put(@charge, :project_weapon, true))
    assert target.fight.normal.basis == :base
    assert Yap.Calculations.Fight.quality(target)
    measured = run(thunder(), :boss, @steady, fight: @charge)
    assert measured.fight.normal.basis == :weapon
    assert_in_delta target.fight.normal.damage, 0.095 * measured.fight.normal.damage, 0.001
    refute Yap.Calculations.Fight.preserves?(target, measured)
    [a, b, c] = @steps
    altered = thunder([row(a), row(b), row(c, ["SupportGemBrutality"])])
    refute Yap.Calculations.Fight.quality(run(altered, :boss, @steady, fight: @charge))
  end

  test "a held quarterstaff cannot be used to compare either a target or an owned copy" do
    "base:" <> key = @staff

    for input <- [thunder(), prepare(Enum.map(@steps, &row/1), %{"main1" => item(@staff)})] do
      review = %{
        approved: true,
        patch: input.gear["patch"],
        gear: input.gear["revision"],
        weapons: MapSet.new([key]),
        passives: MapSet.new(),
        daggers: MapSet.new()
      }

      held = %{input | gear: Map.put(input.gear, :review, review)}
      result = run(held, :boss, @steady, fight: Map.put(@charge, :project_weapon, true))
      refute Yap.Calculations.Fight.quality(result)
      refute result.fight && result.fight.normal[:damage]
    end
  end

  test "the paid attack clock needs measured weapon damage before comparing a version" do
    lead = "SkillGemViperStrike"
    focus = %{effect: :lead, skills: [lead], extra: [], spirit: 60}
    params = %{"recovery" => "999", "action_ms" => "500"}
    rows = [row(lead)]
    input = prepare(rows, %{"main1" => measured_dagger(physical: {45, 80})})
    result = run(input, :boss, params, fight: focus)
    assert %{metric: :attack, normal: normal, conservative: stress, other: other} = result.fight
    assert normal.first_ms == 500 and normal.count == 60
    assert stress.first_ms == 750 and stress.count == 40
    assert normal.opening_damage > 0 and normal.damage > normal.opening_damage
    assert_in_delta normal.sustained, normal.damage / 30, 0.0001
    assert other.scenario == :packs
    assert normal.damage > other.normal.damage
    assert Yap.Calculations.Fight.quality(result)

    unchecked = run(prepare(rows, %{"main1" => item(dagger())}), :boss, params, fight: focus)
    assert unchecked.fight.normal.count == normal.count
    refute unchecked.fight.normal[:damage]
    refute Yap.Calculations.Fight.quality(unchecked)
  end

  test "a required Blade Vortex channel with no measured cost cannot rank a partial Monk attack" do
    order = ~w(SkillGemWhirlingBlades SkillGemBladeVortex)
    input = prepare(Enum.map(order, &row/1), %{"main1" => measured_dagger(physical: {45, 80})}, ~w(34817))
    focus = %{effect: :lead, skills: order, extra: [], spirit: 60}
    result = run(%{input | ascendancy: "Monk3"}, :boss, %{"recovery" => "999"}, fight: focus)
    refute facts(result, :decay)[:status] == :unavailable
    refute Yap.Calculations.Fight.quality(result)
    assert result.fight.normal.stopped =~ "measured channel cost"
    refute result.fight.normal[:damage]
    assert result.fight.condition =~ "Herald of Chayula"
  end

  test "only volleys landing strictly before Eclipse drains the last Darkness count" do
    blades = row("SkillGemWhirlingBlades")
    eclipse = row("SkillGemEclipse", ["SupportGemGloriousCarnage"])
    input = prepare([blades, eclipse], %{"main1" => item(dagger())})
    params = %{"darkness" => "23", "kills" => "10", "recovery" => "999"}
    focus = %{effect: :extra_knives, skills: [blades["id"], eclipse["id"]], spirit: 60, extra: []}
    normal = run(input, :packs, params, fight: focus).fight.normal
    assert normal.casts == 2 and normal.uptime_ms == 12_000
    assert normal.count == 22
  end

  test "Eclipse pays the active Archmage cost in the individual check and the replay" do
    blades = row("SkillGemWhirlingBlades")
    eclipse = row("SkillGemEclipse", ["SupportGemGloriousCarnage"])
    input = prepare([blades, eclipse, row("SkillGemArchmage")], %{"main1" => item(dagger())})
    focus = %{effect: :extra_knives, skills: [blades["id"], eclipse["id"]], spirit: 120, extra: []}
    params = %{"darkness" => "23", "kills" => "10", "mana" => "117"}
    result = run(input, :packs, params, fight: focus)
    assert result.fight.normal.casts == 0
    assert facts(result, :eclipse).mana > 117
    blood = prepare([blades, eclipse, row("SkillGemArchmage")], %{"main1" => item(dagger())}, ~w(19530))
    plain = prepare([blades, eclipse], %{"main1" => item(dagger())}, ~w(19530))
    assert facts(run(blood, :packs), :bloodstalker).cost.mana == facts(run(plain, :packs), :bloodstalker).cost.mana + 61
  end

  test "Pin checks the linked attack, its supports and actual weapon damage" do
    alias Yap.Calculations.SkillRole
    pin = row("SkillGemWhirlingBlades", ["SupportGemPin"])
    pure = %{"main1" => measured_dagger(physical: {10, 15})}
    assert SkillRole.pin?(prepare([pin], pure), %{})
    conflict = row("SkillGemWhirlingBlades", ["SupportGemPin", "SupportGemBoneShrapnel"])
    refute SkillRole.pin?(prepare([conflict], pure), %{})
    refute SkillRole.pin?(prepare([pin], %{"main1" => item("unique:471")}), %{})
    refute SkillRole.pin?(prepare([pin], %{"main1" => measured_dagger(cold: {10, 15})}), %{})
    assert SkillRole.pin?(prepare([pin], %{"main1" => measured_dagger(fire: {40, 50})}), %{extra_physical: 10})
    assert SkillRole.pin?(prepare([pin], Map.put(pure, "off1", item("unique:471"))), %{})
    spear = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1")
    assert SkillRole.pin?(prepare([row("SkillGemWhirlingSlash", ["SupportGemPin"])], %{"main1" => spear}), %{})
    refute SkillRole.pin?(prepare([pin], pure), %{no_immobilise: 1})
    refute SkillRole.pin?(prepare([pin], pure), %{only_fire: 1})
  end

  test "an Ascendancy explanation needs the same identity and permission as its effects" do
    alias Yap.Calculations.Ascendancy.Effects
    tree_meta = Enum.find(Trees.versions(), &(&1.version == "1.0.1"))
    {:ok, tree} = Trees.fetch(tree_meta.revision)

    nodes = fn input ->
      for %{key: key, verified: true} <- Effects.allocated(tree, input, :boss), do: key
    end

    for {branch, key, pins, skill} <- [
          {"Druid1", "37782", ~w(37782), "SkillGemSpark"},
          {"Druid2", "28745", ~w(62523 28745), "SkillGemSpark"},
          {"Druid2", "62523", ~w(62523 28745), "SkillGemSpark"},
          {"Huntress2", "39887", ~w(39887), "SkillGemTameBeast"},
          {"Shadow1", "22050", ~w(22050), "SkillGemViperStrike"},
          {"Shadow1", "63282", ~w(63282), "SkillGemWhirlingBlades"}
        ] do
      slots = if branch == "Shadow1", do: %{"main1" => item(dagger())}, else: %{}
      input = prepare([row(skill)], slots, pins, revision: tree_meta.revision)
      input = %{input | ascendancy: branch}
      assert key in nodes.(input), key

      changed =
        case key do
          "22050" ->
            update_in(
              input.passives[key].source["stats"],
              &Map.delete(&1, "non_necrotic_poison_%_chance_to_reapply_on_expiry")
            )

          "39887" ->
            put_in(input.passives[key].text, [])

          "63282" ->
            put_in(input.passives[key].text, ["Regenerate 4 [Darkness] per second"])

          "62523" ->
            update_in(input.passives[key].source["stats"], &Map.delete(&1, "enemies_in_presence_have_exposure"))

          _ ->
            update_in(input.passives[key], &%{&1 | id: "other", source: Map.put(&1.source, "id", "other")})
        end

      refute key in nodes.(changed), key
    end
  end

  test "the conditional attack belongs to the Squire only with the verified secondary permission" do
    input = prepare([], %{}, ~w(52006))
    opts = [squire: "SkillGemWhirlingAssault"]
    assert facts(run(input, :boss, %{}, opts), :squire).used == 1
    grant = input.passives["52006"].source["granted_skill"]
    missing = update_in(input.scaling[grant]["effects"], &Enum.take(&1, 1))

    changed =
      update_in(input.scaling[grant]["effects"], fn [primary, support] ->
        [
          primary,
          update_in(
            support,
            ["stat_sets", Access.at(0), "static", "stats"],
            &Enum.reject(&1, fn r -> r["id"] == "used_by_squire" end)
          )
        ]
      end)

    for altered <- [missing, changed] do
      encounter = run(altered, :boss, %{}, opts)
      assert Enum.any?(encounter.results, &match?(%{key: :squire, facts: %{status: :unavailable}}, &1))

      refute Yap.Calculations.Mechanics.Facts.passive(
               "52006",
               altered.passives["52006"],
               :ascendancy,
               altered.scaling,
               altered.gear
             )
    end
  end

  test "Vaal Pact still permits Remnant pickups but denies Life recovery from them" do
    mage = prepare([row("SkillGemSpark")], %{}, ~w(33369 8415 52703))
    result = run(mage, :boss, %{"hit_gap" => "1"})
    assert %{collected: n, gain: 0, total: 0} = facts(result, :life_remnants)
    assert n > 0

    assert Enum.any?(
             result.results,
             &(&1.key == :blood_reservoir and Enum.any?(&1.lines, fn line -> line =~ "Vaal Pact" end))
           )
  end

  test "manual Ascendancy grants pay their own ranked cost, including percentage Life costs" do
    alias Interactions.Resources

    for {id, effect, name} <- [{"65518", "DominatePlayer", "Dominate"}, {"26282", "ExsanguinatePlayer", "Exsanguinate"}] do
      grants = [%{effect: effect, name: name}]
      mage = %{prepare([], %{}, ["8415", id]) | ascendancy: "Witch2"}
      report = Calculations.evaluate(mage)
      assert {:ok, []} = Resources.life_payments(mage, report, [], %{})
      assert {:ok, [note]} = Resources.life_payments(mage, report, [], %{}, grants)
      amount = if name == "Dominate", do: 178, else: div(report.ratings.life, 20)
      assert note =~ "#{name} · #{amount} Life per use"
      ci = %{prepare([], %{}, ["8415", id, "56349"]) | ascendancy: "Witch2"}
      assert {:error, {:blocked, message}} = Resources.check_skills(ci, Calculations.evaluate(ci), [], %{}, grants)
      assert message =~ name
    end
  end

  test "Convalescence pays for activation and minion commands are optional" do
    alias Interactions.Resources

    for {id, label, amount} <- [
          {"SkillGemConvalescence", "Convalescence", 20},
          {"SkillGemSkeletalSniper", "Skeletal Sniper command", 85}
        ] do
      rows = [row(id)]
      mage = %{prepare(rows, %{}, ["8415"]) | ascendancy: "Witch2"}
      {:ok, %{"gems" => gems}} = Gems.fetch(mage.scaling_revision)
      assert {:ok, [note]} = Resources.life_payments(mage, Calculations.evaluate(mage), rows, gems)
      assert note =~ "#{label} · #{amount} Life per use"
      ci = prepare(rows, %{}, ~w(56349 51749))

      if id == "SkillGemConvalescence" do
        assert {:error, {:blocked, reason}} = Resources.check_skills(ci, Calculations.evaluate(ci), rows, gems)
        assert reason =~ "Convalescence"
      else
        assert note =~ "Optional"
        assert :ok = Resources.check_skills(ci, Calculations.evaluate(ci), rows, gems)
      end
    end
  end

  test "Mana Tempest requires Mana and a percentage upkeep is never priced as free" do
    alias Interactions.Resources
    rows = [row("SkillGemManaTempest")]
    mage = %{prepare(rows, %{}, ["8415"]) | ascendancy: "Witch2"}
    {:ok, %{"gems" => gems}} = Gems.fetch(mage.scaling_revision)
    assert {:ok, [note]} = Resources.life_payments(mage, Calculations.evaluate(mage), rows, gems)
    assert note =~ "Mana Tempest"
    assert note =~ "maximum Mana"
    without_mana = prepare(rows, %{}, ["51749"])

    assert {:error, {:blocked, reason}} =
             Resources.check_skills(without_mana, Calculations.evaluate(without_mana), rows, gems)

    assert reason =~ "Mana Tempest"
  end

  test "Incinerate needs actual Mana expenditure even with another spell to generate fuel" do
    rows = [row("SkillGemSpark"), row("SkillGemIncinerate")]
    input = prepare(rows, %{}, ["51749"])
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)

    assert {:error, {:blocked, reason}} =
             Interactions.Resources.check_skills(input, Calculations.evaluate(input), rows, gems)

    assert reason =~ "Incinerate"
    assert reason =~ "Mana"
    normal = prepare(rows, %{})
    assert :ok = Interactions.Resources.check_skills(normal, Calculations.evaluate(normal), rows, gems)
  end

  test "Blood Mage pricing requires a real grant, an affordable first action and reports conditional storage" do
    rows = [row("SkillGemSpark")]
    input = prepare(rows, %{}, ~w(8415 52703))
    mage = %{input | ascendancy: "Witch2"}
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)

    price = fn input ->
      Interactions.Resources.life_payments(input, Calculations.evaluate(input), rows, gems)
    end

    assert {:ok, [note]} = price.(mage)
    assert note =~ "Spark"
    assert note =~ "Life per use"
    refute note =~ "0 Life per use"
    assert {:error, :source} = price.(%{mage | granted_skills: []})
    ci = prepare(rows, %{}, ~w(56349 8415))
    assert {:error, {:blocked, _}} = price.(%{ci | ascendancy: "Witch2"})
    assert %{capacity: amount, base_duration_ms: 4000, status: :conditional} = facts(run(mage), :blood_reservoir)
    assert amount > 0
    check = run(%{mage | granted_skills: []})
    refute check && Enum.any?(check.results, &(&1.key == :blood_reservoir))
  end

  test "a different verified passive at the same socket cannot explain the original grant" do
    alias Yap.Calculations.Ascendancy.Effects
    tree_meta = Enum.find(Trees.versions(), &(&1.version == "1.0.1"))
    {:ok, tree} = Trees.fetch(tree_meta.revision)
    input = prepare([row("SkillGemSpark")], %{}, ~w(22050 8415), revision: tree_meta.revision)
    input = %{input | ascendancy: "Witch2"}
    retained = Map.take(input.passives, ["8415"])
    working = %{input | passives: retained}
    accepted = fn char -> Enum.any?(Effects.allocated(tree, char, :boss), &(&1.key == "8415" and &1.verified)) end
    assert accepted.(working)
    refute accepted.(put_in(working.passives["8415"], input.passives["22050"]))
    refute accepted.(put_in(working.gear["patch"], "1.0.2"))
  end

  test "a manual channel with one maximum Life must also cover a direct ongoing Life payment" do
    rows = [row("SkillGemBonestorm")]
    input = prepare(rows, %{}, ~w(56349))
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    check = fn input -> Interactions.Resources.check_skills(input, Calculations.evaluate(input), rows, gems) end
    assert :ok = check.(input)

    # Keep the existing channel, but change the cost type in its scaling record.
    [skill] = input.skills
    path = [Access.key!(:scaling), skill.id, "effects", Access.at(0), "per_level", "20", "costs"]
    assert %{"ManaPerMinute" => rate} = get_in(input, path)
    assert {:error, {:blocked, reason}} = check.(put_in(input, path, %{"LifePerMinute" => rate}))
    assert reason =~ "Bonestorm"
  end

  test "an unverified linked payment cannot turn an impossible one-Life cast into a working Mana cast" do
    alias Yap.Calculations.Interactions.Resources

    for key <- ~w(SupportGemLifetap SupportGemAtaluiBloodletting) do
      rows = [row("SkillGemArc", [key])]
      input = prepare(rows, %{}, ~w(56349))
      {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
      check = fn input -> Resources.check_skills(input, Calculations.evaluate(input), rows, gems) end
      assert {:error, {:blocked, _}} = check.(input)
      assert %{paid: 0, cost: %{mana: 0, life: life}} = facts(run(input), "SkillGemArc")
      assert life > 0

      path = [gems[key]["id"], "effects", Access.at(0)]
      changed = %{input | scaling: put_in(input.scaling, path ++ ["static", "cost_multiplier"], 120)}
      assert {:error, {:blocked, _}} = check.(changed)
      assert %{status: :unavailable} = facts(run(changed), "SkillGemArc")

      changed = %{input | scaling: put_in(input.scaling, path ++ ["support_gem", "excluded_types"], [])}
      assert {:error, {:blocked, _}} = check.(changed)
      assert %{status: :unavailable} = facts(run(changed), "SkillGemArc")
    end
  end

  test "a curse support cannot borrow a trigger from another link on the same row" do
    rows = [row("SkillGemDespair", ~w(SupportGemImpendingDoomTwo SupportGemFocusedCurse))]
    input = prepare(rows, %{})
    assert %{trigger: :removal, events: 1} = facts(run(input), "SkillGemDespair")
    [spell] = input.skills
    doom = Enum.find(spell.supports, &String.ends_with?(&1, "ImpendingDoomTwo"))
    focus = Enum.find(spell.supports, &String.ends_with?(&1, "FocusedCurse"))
    [primary, trigger] = input.scaling[doom]["effects"]

    changed =
      input.scaling
      |> put_in([doom, "effects"], [primary])
      |> update_in([focus, "effects"], &(&1 ++ [trigger]))

    assert %{status: :unavailable} = facts(run(%{input | scaling: changed}), "SkillGemDespair")
  end

  test "an on-use pool loss blocks the after-burst estimate even with a known cooldown" do
    key = "SkillGemArc"
    input = prepare([row(key, ~w(SupportGemHourglass SupportGemAtzirisImpatience))], %{})
    result = run(input, :packs, %{"life" => "1000", "mana" => "1000", "casts" => "1"})
    assert %{status: :unavailable} = facts(result, key)
    assert Enum.find(result.results, &(&1.key == key)).summary =~ "resource loss"
  end

  test "Payload slows grenade recharge before awarding Glory for boss hits" do
    slots = %{"main1" => item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")}

    for v <- Trees.versions() do
      glory = fn supports ->
        rows = [row("SkillGemExplosiveGrenade", supports), row("SkillGemWarBanner")]
        input = prepare(rows, slots, [], revision: v.revision)
        facts(run(input, :boss, %{"hits" => "2"}), "WarBannerReservationPlayer").glory
      end

      # Three stored uses and five recharges. At 30% recovery only one
      # recharge fits, and a chance to explode twice is not a second use.
      assert glory.([]) == 80
      # Hits at 0, 0.5, 1 and 17 seconds. Two Glory decay in the gap.
      assert glory.(["SupportGemPayload"]) == 38
    end
  end
end
