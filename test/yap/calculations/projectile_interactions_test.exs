defmodule Yap.Calculations.ProjectileInteractionsTest do
  use Yap.DataCase, async: true

  alias Yap.Gems
  alias Yap.Calculations.Interactions
  import Yap.ExploreFixtures, only: [item: 1, shadow: 1]
  import Yap.InteractionFixtures

  @plain_bow "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow4"

  test "a second weapon must fund its own summons without adding the first set's cost" do
    rows = [
      %{row("SkillGemGasArrow") | "set" => "1"},
      %{row("SkillGemSkeletalCleric") | "set" => "1"},
      %{row("SkillGemDetonatingArrow") | "set" => "2"},
      %{row("SkillGemSkeletalFrostMage") | "set" => "2"}
    ]

    setup = equipped(rows, %{"main1" => item(@plain_bow)})
    target = equipped(rows, %{"main2" => item(@plain_bow)}, [], weapon_set: "2")
    {:ok, %{"gems" => gems}} = Gems.fetch(setup.scaling_revision)
    sets = fn -> [{target, Yap.Calculations.evaluate(target), ["SkillGemDetonatingArrow"]}] end

    for available <- [38, 39] do
      check =
        Interactions.project(setup, Yap.Calculations.evaluate(setup), rows, gems,
          scenario: :boss,
          fight: :equipped,
          other_sets: sets,
          params: %{"spirit" => to_string(available)}
        )

      assert check.fight.metric == :follow_up
      assert check.fight.spirit == 39
      assert check.fight.reservation.spent == 20
      assert check.fight.uncertain
      assert check.fight.normal.count > 0 == (available == 39)
    end

    left = Interactions.Context.build(setup, Yap.Calculations.evaluate(setup), rows, gems, scenario: :boss)
    focus = Interactions.Projectiles.saved_swap(left, fight: :equipped, other_sets: sets, scenario: :boss)
    [_, right] = focus.sets
    replay = Interactions.run(right, %{"spirit" => "39"}, focus)
    assert replay.fight.reservation.spent == 39
    assert replay.fight.other.reservation.spent == 39
    assert replay.fight.normal.count > 0

    efficient = put_in(right.totals[:reservation], 10)
    adjusted = Interactions.run(left, %{"spirit" => "36"}, %{focus | sets: [left, efficient]})
    assert adjusted.fight.spirit == 36
    assert adjusted.fight.reservation.spent == 20
    assert adjusted.fight.normal.count > 0
  end

  test "detonation requires two working skills on one set and the current Ascendancy stat" do
    bow = %{"main1" => item(@plain_bow)}
    crossbow = %{"main1" => item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")}
    gas = row("SkillGemGasArrow")
    fire = row("SkillGemDetonatingArrow")

    assert detonation_bonus?(equipped([gas, fire], bow))
    assert detonation_bonus?(equipped([row("SkillGemGasGrenade"), row("SkillGemExplosiveShot")], crossbow))
    refute detonation_bonus?(equipped([gas], bow))
    refute detonation_bonus?(equipped([fire], bow))
    refute detonation_bonus?(equipped([gas, row("SkillGemTornadoShot")], bow))
    refute detonation_bonus?(equipped([gas, fire], crossbow))
    refute detonation_bonus?(equipped([%{gas | "supports" => ["SupportGemBrutalityThree"]}, fire], bow))
    refute detonation_bonus?(equipped([gas, %{fire | "set" => "2"}], bow))
    refute detonation_bonus?(equipped([gas, fire], bow), 19)
  end

  test "a Detonator must be able to pay for the setup and the follow-up" do
    bow = %{"main1" => item(@plain_bow)}
    gas = row("SkillGemGasArrow")
    fire = row("SkillGemDetonatingArrow")

    for pair <- [
          [%{gas | "supports" => ["SupportGemLifetap"]}, fire],
          [gas, %{fire | "supports" => ["SupportGemLifetap"]}]
        ] do
      assert detonation_bonus?(equipped(pair, bow))
      refute detonation_bonus?(equipped(pair, bow, ["56349"]))
    end

    refute detonation_bonus?(equipped([gas, fire], bow, ~w(56349 51749)))
    unpriced = row("SkillGemGasArrow", ~w(SupportGemExpanse SupportGemAtzirisImpatience))
    refute detonation_bonus?(equipped([unpriced, fire], bow))
  end

  defp detonation_bonus?(input, amount \\ 20) do
    {:ok, tree} = Yap.Trees.fetch(input.tree_revision)

    {nodes, _} =
      Yap.Calculations.Passives.resolve(tree, input.gear, tree.classes["Shadow"], "Shadow2", %{"52001" => true})

    key = "ascendancy_infiltrator_damage_+%_final_if_detonated_by_detonator"
    nodes = put_in(nodes["52001"].source["stats"][key], amount)
    input = %{input | passives: Map.merge(input.passives, nodes), ascendancy: "Shadow2"}
    [effect] = Yap.Calculations.Ascendancy.Effects.allocated(tree, input, :boss)
    effect.verified
  end

  test "the pairing catalogue needs a projectile even before checking Toxic Domain's weapon" do
    for {skill, weapon} <- [
          {"SkillGemChargedSlash", "OneHandWeapons/OneHandSwords/FourOneHandSword1"},
          {"SkillGemFallingThunder", "TwoHandWeapons/Staves/FourQuarterstaff1"}
        ] do
      rows = [row("SkillGemToxicDomain"), row(skill)]
      input = equipped(rows, %{"main1" => item("base:Metadata/Items/Weapons/" <> weapon)})
      {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
      combat = Interactions.Context.build(input, Yap.Calculations.evaluate(input), rows, gems, [])
      refute Enum.any?(Interactions.Pairings.find(combat), fn {pair, _} -> pair.event == :toxic_bloom end)
      effects = input.scaling[gems[skill]["id"]]["effects"]
      assert Yap.Calculations.Synergies.Evidence.projectile_attack?(effects, :any)
      refute Yap.Calculations.Synergies.Evidence.projectile_attack?(effects, :unconditional)
    end
  end

  test "a pinned Life payment checks channelled costs before any weapon or attributes are fitted" do
    revision = shadow([])["gem_revision"]
    {:ok, %{"gems" => gems}} = Gems.fetch(revision)
    ctx = %{draft: %{level: 90, gem_revision: revision}, gems: gems}

    for key <- ~w(SkillGemCyclone SkillGemDetonatingArrow) do
      assert {:error, {:blocked, reason}} =
               Interactions.Resources.pinned_costs(%{no_mana: 1, fixed_life: 1}, [row(key)], ctx)

      assert reason =~ "one maximum Life"
    end
  end

  test "saved replays never guess between curses or add one to a first-action check" do
    shot = [row("SkillGemIceShot"), row("SkillGemTornadoShot")]
    curse = row("SkillGemElementalWeakness")
    bow = %{"main1" => item(@plain_bow)}
    params = %{"open_curse" => "1"}

    input = equipped([curse | shot], bow)
    assert run(input, :packs, params, fight: :equipped).fight.setup == "Elemental Weakness"
    first = run(input, :opening, params, fight: :equipped)
    refute first && Enum.any?(first.fields, &(&1.key == :open_curse))

    unpriced = row("SkillGemElementalWeakness", ~w(SupportGemExpanse SupportGemAtzirisImpatience))

    for rows <- [shot, [curse, row("SkillGemVulnerability") | shot], [unpriced | shot]] do
      available = run(equipped(rows, bow), :packs, %{}, fight: :equipped)
      refute Enum.any?(available.fields, &(&1.key == :open_curse))
      result = run(equipped(rows, bow), :packs, params, fight: :equipped)
      assert result.fight.normal == available.fight.normal
      assert is_nil(result.fight.setup)
    end
  end

  test "Snipe pays for the channel inside Toxic Domain and needs the full minimum before release" do
    bow = %{"main1" => item(@plain_bow)}
    input = equipped([row("SkillGemToxicDomain"), row("SkillGemSnipe")], bow)

    fire = fn mana, duration ->
      params = %{"mana" => mana, "recovery" => "0", "charge_ms" => duration}
      assert %{fight: %{metric: :follow_up} = fight} = run(input, :boss, params, fight: :equipped)
      fight.normal
    end

    shot = fire.("181", "1000")
    assert shot.count == 1
    assert shot.first_ms == 2000
    assert_in_delta shot.spent.mana, 106 + 3557 * 1.25 / 60, 0.001
    assert fire.("180", "1000").count == 0
    assert fire.("181", "299").count == 0
    assert fire.("181", "300").count == 1
  end

  test "an equipped projectile field still allows replaying another setup for the same shot" do
    pair = [row("SkillGemToxicDomain"), row("SkillGemSnipe")]
    bow = %{"main1" => item(@plain_bow)}
    input = equipped(pair ++ [row("SkillGemTornadoShot")], bow)
    alone = equipped(pair, bow)

    for scenario <- [:packs, :boss] do
      primary = run(input, scenario, %{}, fight: :equipped)
      assert primary.fight.metric == :projectiles
      assert primary.fight.label == "Tornado Shot → Snipe"
      assert selector = Enum.find(primary.fields, &(&1.key == :follow_up))
      assert selector.value == 0
      assert {primary.fight.label, 0} in selector.options
      assert {"Toxic Domain → Snipe", 1} in selector.options
      assert Enum.any?(primary.fields, &(&1.key == :placement_ms))

      selected = run(input, scenario, %{"follow_up" => "1"}, fight: :equipped)
      expected = run(alone, scenario, %{}, fight: :equipped)
      assert selected.fight.metric == :follow_up
      assert selected.fight.label == "Toxic Domain → Snipe"
      assert selected.fight.normal == expected.fight.normal
      assert selected.fight.conservative == expected.fight.conservative
      assert selected.fight.other.label == selected.fight.label
      assert Enum.count(selected.fields, &(&1.key == :charge_ms)) == 1
      refute Enum.any?(selected.fields, &(&1.key == :placement_ms))
      assert run(input, scenario, %{"follow_up" => "0"}, fight: :equipped).fight == primary.fight
    end
  end

  test "a field with an unknown payment cannot hide another payable setup" do
    for {field, shot} <- [{"SkillGemTornadoShot", "SkillGemSnipe"}, {"SkillGemLightningRod", "SkillGemLightningArrow"}],
        cooldown <- ~w(SupportGemExpanse SupportGemHourglass) do
      pair = [row("SkillGemToxicDomain"), row(shot)]
      rows = [row(field, [cooldown, "SupportGemAtzirisImpatience"]) | pair]
      input = equipped(rows, %{"main1" => item(@plain_bow)})

      for params <- [%{}, %{"follow_up" => "1"}] do
        replay = run(input, :packs, params, fight: :equipped)
        assert %{metric: :follow_up} = replay.fight
        assert replay.fight.label =~ "Toxic Domain"
        assert replay.fight.other.label == replay.fight.label
        refute Enum.any?(replay.fields, &(&1.key in [:placement_ms, :rods, :follow_up]))
      end
    end
  end

  test "a channeled projectile must finish before the infused Flame Wall expires" do
    wall = row("SkillGemFlameWall", ["SupportGemIntenseAgony"])
    rows = [row("SkillGemOrbOfStorms"), wall, row("SkillGemSnipe")]
    input = equipped(rows, %{"main1" => item(@plain_bow)})

    for scenario <- [:packs, :boss] do
      fire = fn duration ->
        params = %{"mana" => "9999", "charge_ms" => duration}
        assert %{fight: %{metric: :follow_up} = fight} = run(input, scenario, params, fight: :equipped)
        assert fight.assumptions.charge_ms == String.to_integer(duration)
        fight
      end

      assert fire.("3299").conservative.count == 1
      assert fire.("3300").conservative.count == 0
      assert fire.("3300").normal.count == 1
      assert fire.("4299").normal.count == 1
      late = fire.("4300").normal
      assert late.count == 0
      assert late.stopped =~ "wall"
    end
  end

  test "Phasing prevents nearby enemy impacts without changing the vortex output" do
    for skill <- ~w(SkillGemIceShot SkillGemSnipe SkillGemLightningArrow) do
      links = ["SupportGemAccelerationTwo"]
      extras = if skill == "SkillGemLightningArrow", do: [row("SkillGemLightningRod")], else: []
      rows = [row(skill, links), row("SkillGemTornadoShot") | extras]
      input = equipped(rows, %{"main1" => item(@plain_bow)})

      [near, edge, far] =
        for metres <- ~w(5 6 7) do
          params = %{"mana" => "99999", "distance_m" => metres, "perfect" => "1"}
          run(input, :boss, params, fight: :equipped).fight.normal
        end

      assert near.emitted > 0 and near.contacts == 0 and near.via_copies == 0
      assert edge.contacts > 0 and edge.via_copies > 0
      assert far.contacts == 0 and far.via_copies == 0
      if skill == "SkillGemIceShot", do: assert(near.shards == 0 and edge.shards > 0)
      if skill == "SkillGemSnipe", do: assert(near.perfect == 0 and edge.perfect > 0)
    end
  end

  test "simultaneous copies can hit a boss only once per source without limiting distinct enemies or ground placements" do
    params = %{"mana" => "99999", "copy_contacts" => "20", "perfect" => "1"}

    for skill <- ~w(SkillGemIceShot SkillGemSnipe SkillGemLightningArrow) do
      rows = [row(skill), row("SkillGemTornadoShot")]
      input = equipped(rows, %{"main1" => item(@plain_bow)})
      boss = run(input, :boss, params, fight: :equipped).fight.normal
      pack = run(input, :packs, params, fight: :equipped).fight.normal
      assert boss.interceptions > 0 and boss.contacts == boss.interceptions
      assert pack.contacts == pack.emitted and pack.contacts > boss.contacts
      if skill == "SkillGemIceShot", do: assert(boss.shards == 7 * boss.interceptions)
      if skill == "SkillGemSnipe", do: assert(boss.perfect == boss.interceptions)
    end

    field = equipped([row("SkillGemIceShot")], %{"main1" => item("unique:470")})
    params = Map.merge(params, %{"field_count" => "8", "relays" => "7"})
    hits = run(field, :boss, params, fight: :equipped).fight.normal
    assert hits.relays > 0 and hits.contacts == hits.interceptions and hits.contacts > hits.attacks

    rows = [row("SkillGemGasArrow"), row("SkillGemTornadoShot"), row("SkillGemDetonatingArrow")]
    cloud = equipped(rows, %{"main1" => item(@plain_bow)})
    result = run(cloud, :boss, params, fight: :equipped)
    assert Enum.count(result.fields, &(&1.key == :detonation_ms)) == 1
    refute Enum.any?(result.fields, &(&1.key == :charge_ms))
    refute Enum.any?(result.fields, &(&1.key == :follow_up))
    ground = result.fight.normal
    assert ground.contacts == ground.emitted and ground.contacts > ground.interceptions
    assert ground.count > 0 and ground.count <= ground.detonators
  end

  test "Spiral Volley hits a lone enemy at most once per paid shot across all interceptions" do
    for {bow, extra} <- [{@plain_bow, [row("SkillGemTornadoShot")]}, {"unique:470", []}] do
      rows = [row("SkillGemSpiralVolley") | extra]
      input = equipped(rows, %{"main1" => item(bow)})
      params = %{"mana" => "99999", "copy_contacts" => "20", "field_count" => "8", "relays" => "7"}
      boss = run(input, :boss, params, fight: :equipped).fight.normal
      pack = run(input, :packs, params, fight: :equipped).fight.normal
      assert boss.count > 0 and boss.count <= boss.attacks
      assert boss.emitted == pack.emitted and pack.count > boss.count
      if extra == [], do: assert(boss.relays > 0 and boss.interceptions > boss.attacks)
    end
  end

  test "a disabled Lightning Rod drops only the receiver of an equipped arrow" do
    slots = %{"main1" => item("unique:470")}
    shot = row("SkillGemLightningArrow")
    linked = [shot, row("SkillGemLightningRod", ["SupportGemBrutalityThree"])]
    plain = run(equipped([shot], slots), :boss, %{}, fight: :equipped)
    without_rod = run(equipped(linked, slots), :boss, %{}, fight: :equipped)
    assert plain.fight.normal.via_copies > 0
    assert without_rod.fight.normal == plain.fight.normal
  end

  test "channelled releases pay for their actual charge time at the supported attack speed" do
    [base, faster] =
      for links <- [[], ["SupportGemMartialTempoTwo"]] do
        tornado = row("SkillGemTornadoShot")

        fire = fn rows, mana ->
          input = equipped(rows ++ [tornado], %{"main1" => item(@plain_bow)})
          run(input, :boss, %{"mana" => mana, "recovery" => "0"}, fight: :equipped).fight.normal
        end

        %{
          snipe: fire.([row("SkillGemSnipe", links)], "150"),
          gas: fire.([row("SkillGemGasArrow"), row("SkillGemDetonatingArrow", links)], "190")
        }
      end

    assert base.snipe.via_copies == 2 and faster.snipe.via_copies == 1
    assert base.gas.via_copies == 1 and faster.gas.via_copies == 0
    assert_in_delta base.gas.spent.mana, 186.85, 0.001
    assert faster.gas.spent.mana == 150
    assert faster.gas.stopped =~ "Detonating Arrow"
  end

  test "less skill speed multiplies the channel rate independently of additive attack speed" do
    for link <- ~w(SupportGemScattershot SupportGemScattershotTwo SupportGemHyrrisDraw) do
      field = row("SkillGemTornadoShot")

      fire = fn rows, mana ->
        input = equipped(rows ++ [field], %{"main1" => item(@plain_bow)})
        params = %{"mana" => mana, "recovery" => "0", "charge_ms" => "1000", "detonation_ms" => "1000"}
        run(input, :boss, params, fight: :equipped).fight.normal
      end

      snipe = fire.([row("SkillGemSnipe", [link])], "140")
      assert snipe.via_copies == 1
      assert_in_delta snipe.spent.mana, 88 + 59.28333 * 0.8, 0.001

      both = fire.([row("SkillGemSnipe", [link, "SupportGemRigwaldsFerocity"])], "160")
      assert both.via_copies == 1
      assert_in_delta both.spent.mana, 88 + 59.28333 * 1.3 * 0.8, 0.001

      gas = fire.([row("SkillGemGasArrow"), row("SkillGemDetonatingArrow", [link])], "180")
      assert gas.via_copies == 1
      assert_in_delta gas.spent.mana, 150 + 36.85 * 0.8, 0.001
    end
  end

  test "the active weapon set changes the speed and channel cost of Rigwald's Ferocity" do
    link = ["SupportGemRigwaldsFerocity"]
    field = row("SkillGemTornadoShot")

    shot = fn skills, set, mana ->
      input = prepare(skills ++ [field], %{("main" <> set) => item(@plain_bow)}, [], weapon_set: set)
      input = %{input | attributes: %{"str" => 200, "dex" => 200, "int" => 200}}
      params = %{"mana" => mana, "recovery" => "0", "charge_ms" => "1000", "detonation_ms" => "1000"}
      run(input, :boss, params, fight: :equipped).fight.normal
    end

    snipe = [row("SkillGemSnipe", link)]
    gas = [row("SkillGemGasArrow"), row("SkillGemDetonatingArrow", link)]

    # One second of channel costs 130% of the exported rate on I,
    # 90% on II. The placement and unlinked Gas Arrow cost the same.
    assert shot.(snipe, "1", "150").via_copies == 0
    assert shot.(gas, "1", "190").via_copies == 0
    assert_in_delta shot.(snipe, "2", "145").spent.mana, 88 + 3557 * 0.9 / 60, 0.001
    assert_in_delta shot.(gas, "2", "185").spent.mana, 150 + 2211 * 0.9 / 60, 0.001
  end

  test "the channel rate uses the applicable bow, skill and attribute passives once" do
    rate = fn keys, dex ->
      rows = [row("SkillGemSnipe"), row("SkillGemTornadoShot")]
      input = equipped(rows, %{"main1" => item(@plain_bow)}, keys)
      params = %{"mana" => "185", "recovery" => "0", "charge_ms" => "1000"}
      run(put_in(input.attributes["dex"], dex), :boss, params, fight: :equipped).fight.normal.spent.mana
    end

    # Snipe is a Cold channel. A Lightning-only speed bonus does not apply.
    assert_in_delta rate.(["27875"], 200), 88 + 3557 / 60, 0.001

    for {id, bonus} <- [{"8423", 5}, {"30896", 3}, {"38535", 5}, {"31172", 10}] do
      assert_in_delta rate.([id], 200), 88 + 3557 * (100 + bonus) / 6000, 0.001
    end

    assert_in_delta rate.(~w(8423 30896 38535 31172 27875), 280), 88 + 3557 * 1.25 / 60, 0.001
  end

  test "recovery cannot finance a channel with no spendable Life" do
    rows = [row("SkillGemSnipe", ["SupportGemLifetap"]), row("SkillGemTornadoShot")]
    input = equipped(rows, %{"main1" => item(@plain_bow)})
    params = %{"life" => "1", "life_recovery" => "100"}
    failed = run(input, :packs, params, fight: :equipped).fight.normal
    assert failed.count == 0 and failed.spent.life == 0
    assert failed.stopped =~ "Life"
    assert run(input, :packs, %{params | "life" => "100"}, fight: :equipped).fight.normal.count > 0
  end

  test "the copied shot and its rod must each retain a damage type after conversion" do
    field = row("SkillGemTornadoShot")
    linked = ["SupportGemBrutalityThree"]
    physical = %{"main1" => measured_weapon(@plain_bow, ["physical"])}
    cold = %{"main1" => measured_weapon(@plain_bow, ["cold"])}

    for links <- [[], linked] do
      rows = [row("SkillGemLightningArrow"), row("SkillGemLightningRod", links), field]
      result = run(equipped(rows, physical), :boss, %{}, fight: :equipped).fight.normal
      assert result.count > 0
      assert result.unit == if(links == [], do: :rod_burst, else: :copied_hit)
      ice = run(equipped([row("SkillGemIceShot", links), field], cold), :boss, %{}, fight: :equipped)
      assert match?(%{fight: %{metric: :projectiles}}, ice) == (links == [])
    end
  end
end
