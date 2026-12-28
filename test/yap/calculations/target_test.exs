defmodule Yap.Calculations.TargetTest do
  use Yap.DataCase, async: false

  alias Yap.{Calculations, Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Detours, Objective, Target}
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures

  defp ws(plan, items, level \\ 15) do
    {:ok, tree} = Trees.fetch(plan["revision"])

    %Explore{
      plan: plan,
      revision: Gear.latest()[Yap.GameData.patch(tree.version)],
      level: 100,
      viper_level: level,
      items: items,
      slots: Map.new(Map.keys(items), &{&1, &1})
    }
  end

  defp fire, do: measured_dagger(physical: {8, 12}, fire: {180, 230})
  defp physical, do: measured_dagger(physical: {100, 140})
  defp poison, do: %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_limit, level: 65, campaign: 24}

  defp run(ws, goal, set \\ "1", at \\ :current) do
    assert {:ok, %{routes: [route | _] = choices, skipped: []}} = Routing.run(ws, at, goal, set)
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    assert choices == Enum.uniq_by(choices, & &1.tree)
    assert choices == Enum.uniq_by(choices, & &1.mode)
    primary = goal.primary

    for r <- choices do
      assert {^primary, ^set} = r.target
      assert r.budget.passive <= Detours.capacity(r)
      assert r.budget.ascendancy <= r.budget.ascendancy_limit
      assert Map.keys(goal.pins) -- Map.keys(r.tree["allocated"]) == []
      assert {:ok, _} = Plan.validate(tree, Routing.project(ws.plan, r, :copy))
      assert is_nil(Target.issue(r))
      assert {Routing.issues(route), -Target.score(route)} <= {Routing.issues(r), -Target.score(r)}
    end

    proposed = %{ws | plan: Routing.project(ws.plan, route, :copy), level: goal.level}
    {:ok, input} = Calculations.prepare_saved(proposed, :current, set)
    report = Calculations.evaluate(input)

    case primary do
      key when key in [:viper_opening, :viper_limit] ->
        viper = report.viper
        count = if key == :viper_limit, do: viper.limit, else: 1
        values = for hand <- viper.hands, do: hand.stab.opening + (count - 1) * hand.stab.repeat
        assert_in_delta Target.score(route), Enum.sum(values) / length(values), 1.0e-6

      key ->
        assert Target.score(route) == report.ratings[key]
    end

    {route, report}
  end

  test "a full physical tree can exchange a branch to reach greater poison damage" do
    plan = put_in(shadow([]), ["skills", Access.at(0), "supports"], [])
    dagger = measured_dagger(physical: {30, 60})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, level: 90, campaign: 24, weights: %{poison: 5, faster: 5}}
    {:ok, %{routes: [start | _]}} = Routing.run(ws(plan, %{"main1" => dagger}), :current, goal)
    current = Routing.project(plan, start, :copy)
    goal = %{goal | primary: :viper_opening}
    {ordinary, _} = run(ws(current, %{"main1" => dagger}), goal)
    equipped = ws(current, %{"main1" => dagger, "gloves" => item("unique:97")})
    {with_gloves, report} = run(equipped, goal)

    # A manually routed level 90 tree already reaches 1260.55/s. An
    # automatic search must be competitive without a forced waypoint.
    assert Target.score(ordinary) >= 1_260.55
    assert Target.score(with_gloves) > Target.score(ordinary)
    assert report.viper.all_damage

    assert Enum.any?(hd(report.viper.hands).stab.by_type, fn {type, amount} ->
             type in ~w(cold lightning fire) and amount > 0
           end)

    # Applying the ordinary result before comparing the gloves should
    # still allow the new elemental branch to compete.
    saved = Routing.project(current, ordinary, :copy)
    {after_save, _} = run(%{equipped | plan: saved}, goal)
    assert Target.score(after_save) >= Target.score(with_gloves)
  end

  test "an elemental dagger rewards elemental passives with Plaguefinger and Lethal Venom removes stack credit" do
    for version <- Trees.versions() do
      plan = assassin(version.revision)
      {physical, _} = run(ws(plan, %{"main1" => physical()}), poison())
      {plain, normal} = run(ws(plan, %{"main1" => fire()}), poison())
      owned = ws(plan, %{"main1" => fire(), "gloves" => item("unique:97")})
      {gloves, equipped} = run(owned, poison())

      refute normal.viper.all_damage
      assert equipped.viper.all_damage
      assert equipped.totals.elemental_damage + equipped.totals.elemental_attack > 0
      assert equipped.viper.limit > 1
      refute plain.tree == gloves.tree
      refute physical.tree == gloves.tree
      assert Target.score(gloves) > Target.score(plain)
      assert Enum.any?(gloves.insights.sources, &(is_number(&1.gain) and &1.gain > 0))
      assert gloves.insights.benefits == []

      {lethal, converted} = run(owned, %{poison() | pins: %{"22050" => true}})
      assert converted.viper.lethal
      assert converted.viper.limit == 1
      assert converted.viper.blocked_stacks == 0
      assert Target.result(lethal).after.lethal
      refute gloves.tree == lethal.tree
    end
  end

  test "a secondary preference cannot displace the stronger opening poison, but can break a real tie" do
    equipped = ws(shadow([]), %{"main1" => fire(), "gloves" => item("unique:97")})
    goal = %{poison() | primary: :viper_opening}
    {alone, _} = run(equipped, goal)
    {speed, _} = run(equipped, %{goal | weights: %{attack_speed: 10}})
    assert Target.score(speed) >= Target.score(alone)

    {crit, _} = run(equipped, %{goal | weights: %{hit_unique: 10, critical_unique: 10}})
    assert Target.score(crit) == Target.score(alone)
    assert Keyword.fetch!(crit.insights.benefits, :critical_unique) > 0
    assert crit.insights.score > alone.insights.score
    assert crit.tree["allocated"]["49159"]
    assert crit.budget.ascendancy == alone.budget.ascendancy

    # With one point left after Poison Damage, the secondary weight
    # decides which small bonus to buy at the same measured result.
    scarce = %{goal | ascendancy_points: 2}
    {plain, _} = run(equipped, scarce)
    {weighted, _} = run(equipped, %{scarce | weights: %{critical_unique: 10}})
    assert Target.score(plain) == Target.score(weighted)
    refute plain.tree["allocated"]["49159"]
    assert weighted.tree["allocated"]["49159"]
  end

  test "tie-breakers choose between equally good shortest paths when no points remain" do
    for version <- Trees.versions(), kind <- [:route, :tree] do
      {:ok, tree} = Trees.fetch(version.revision)
      equipped = ws(Plan.new(tree, "Shadow", false), %{})

      goal = %Objective{
        kind: kind,
        primary: :life,
        travel: "str",
        pins: %{"56045" => true},
        weights: %{attack_damage: 10},
        level: 8,
        campaign: 0
      }

      {best, _} = run(equipped, goal)
      assert best.budget.passive == 7
      assert Target.score(best) == 186
      assert best.insights.benefits[:attack_damage] == 10
    end
  end

  test "equivalent attack and poison gains tie even at a rounding boundary" do
    for version <- Trees.versions(), kind <- [:route, :tree] do
      supports = ~w(SupportGemHeft SupportGemDeadlyPoison SupportGemSwiftAffliction)
      plan = put_in(assassin(version.revision), ["skills", Access.at(0), "supports"], supports)
      equipped = ws(plan, %{"main1" => measured_dagger(physical: {42, 118})})

      goal = %{
        poison()
        | kind: kind,
          primary: :viper_opening,
          pins: %{"45304" => true},
          excluded: MapSet.new(~w(55342 31286)),
          level: 16,
          campaign: 0,
          ascendancy_points: 0
      }

      {attack, _} = run(equipped, %{goal | weights: %{attack_damage: 10}})
      {magnitude, _} = run(equipped, %{goal | weights: %{poison: 10}})
      assert_in_delta Target.score(attack), 128.286132975, 1.0e-7
      assert Target.score(attack) == Target.score(magnitude)
      assert attack.insights.benefits[:attack_damage] == 10
      assert magnitude.insights.benefits[:poison] == 10
    end
  end

  test "selected set, dual hand average, snapshot and level survive Connect pins and replacement checks" do
    plan = shadow([])
    milestone = Map.merge(Map.take(plan, ~w(skills allocated ascendancy)), %{"title" => "Daggers"})
    plan = plan |> Map.delete("skills") |> Map.put("milestones", [milestone])
    equipped = ws(plan, %{"main2" => fire(), "off2" => physical(), "gloves" => item("unique:97")})

    goal = %{poison() | kind: :route, pins: %{"33755" => true}, weights: %{poison: 8}}
    {result, report} = run(equipped, goal, "2", 0)
    assert report.viper.limit >= 2
    assert Target.result(result).after.dual
    assert result.changes["1"].target == nil
    assert result.saved_changes["2"].target.key == :viper_limit
    assert {:ok, replacement} = Routing.replacement(equipped, result)
    assert :skill == Target.issue(replacement)
    assert {:error, {:target, :viper_limit, :weapon}} = Routing.run(equipped, 0, goal, "1")
    assert {:error, {:target, :viper_limit, :set}} = Routing.run(equipped, 0, goal, "3")
  end

  test "missing inputs and unsupported objectives never fall back to weights" do
    goal = %{poison() | weights: %{attack_damage: 10}}
    plan = shadow([])

    for {items, level, reason} <- [
          {%{}, 1, :weapon},
          {%{"main1" => physical()}, nil, :level},
          {%{"main1" => item(dagger())}, 1, :main},
          {%{"main1" => physical(), "off1" => item(dagger())}, 1, :off}
        ] do
      assert {:error, {:target, :viper_limit, ^reason}} = Routing.run(ws(plan, items, level), :current, goal)
    end

    assert {:error, :priority} = Routing.run(ws(plan, %{}), :current, %{goal | primary: :invalid})
    assert {:error, :no_goals} = Objective.ready(%{goal | primary: :weighted, weights: %{refunds: 10}})
    assert {:error, :empty} = Objective.ready(%{goal | kind: :route})
  end

  test "Spirit Walker uses the equipped Effigy and keeps its skills, requirements and target level" do
    for version <- Trees.versions() do
      plan = spirit_walker(version.revision)

      equipped =
        ws(plan, %{
          "main1" => item("unique:443", %{"all" => 12, "spirit" => 153}),
          "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"int" => 5})
        })

      goal = %Objective{
        kind: :tree,
        ascendancy: "Huntress2",
        primary: :life,
        level: 65,
        campaign: 24,
        pins: %{"41861" => true}
      }

      {tree, report} = run(equipped, goal)
      assert report.ratings.life_sources.level == goal.level
      assert report.blocked == %{}
      assert tree.tree["allocated"]["41861"]
      assert report.totals.spirit >= 153
      assert length(report.skills) == 2
      assert Target.score(tree) > Target.result(tree).before.value
      assert tree.saved_changes["1"].target.after.value > Target.score(tree)

      assert {:error, {:target, :viper_opening, :skill}} =
               Routing.run(equipped, :current, %{goal | primary: :viper_opening, weights: %{companion_damage: 10}})
    end
  end

  test "an omitted target level uses the same character level for points, requirements and life" do
    equipped = %{ws(shadow([]), %{}) | level: 12}
    goal = %{poison() | primary: :life, level: nil, campaign: 0}
    assert {:ok, %{routes: [route | _]} = result} = Routing.run(equipped, :current, goal)
    assert route.level == 12
    assert route.budget.limit == 11
    assert {:ok, ^result} = Routing.run(equipped, :current, %{goal | level: 12})
    assert {:error, :allowance} = Routing.run(equipped, :current, %{goal | level: false})
  end

  test "an active unverified dagger in either hand cannot be repaired with ranges or attributes" do
    for version <- Trees.versions(), hand <- ~w(main1 off1), damage <- [nil, fire()["damage"]] do
      dagger = item("unique:471")
      dagger = if damage, do: Map.put(dagger, "damage", damage), else: dagger
      ws = ws(assassin(version.revision), Map.put(%{"main1" => physical()}, hand, dagger))
      {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
      result = Calculations.evaluate(input)
      assert result.viper.status == :unverified
      assert Target.missing(poison(), result.requirements, result.viper.status, ws.viper_level) == :unverified
      assert {:error, {:target, :viper_limit, :unverified}} = Routing.run(ws, :current, poison())
    end
  end

  test "blocked off-hand daggers need no damage inputs until a proposed route equips them" do
    for version <- Trees.versions(),
        id <- ["base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger8", "unique:472"] do
      plan = assassin(version.revision)
      goal = %{poison() | kind: :route, level: 39, campaign: 0, pins: %{"10364" => true}}
      equipped = ws(plan, %{"main1" => physical(), "off1" => item(id)})
      {:ok, input} = Calculations.prepare_saved(equipped, :current, "1")
      result = Calculations.evaluate(input)
      refute Target.missing(goal, result.requirements, result.viper.status, equipped.viper_level)
      {route, report} = run(equipped, goal)
      assert report.blocked["off1"]
      refute Target.result(route).after.dual
      assert Target.score(route) > 0
    end
  end

  test "travel protects wearable equipment before trying to remove provisional dependencies" do
    pins = Map.new(~w(42350 34061 11311 38057 13081 48588 2455 14254), &{&1, true})

    gear = %{
      "helmet" => item("base:Metadata/Items/Armours/Helmets/FourHelmetDex2"),
      "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsDex2"),
      "gloves" => item("base:Metadata/Items/Armours/Gloves/FourGlovesStr2"),
      "ring1" => item(ring(), %{"dex" => 3})
    }

    for version <- Trees.versions(), kind <- [:route, :tree] do
      {:ok, tree} = Trees.fetch(version.revision)
      plan = Plan.new(tree, "Mercenary", false)
      goal = %Objective{kind: kind, primary: :evasion, level: 11, campaign: 0, pins: pins}
      {fitted, report} = run(ws(plan, gear), goal)
      assert fitted.tree["allocated"]["42350"] == "dex"
      assert Map.keys(report.blocked) == ["gloves"]
      assert report.coverage.items["helmet"].unknown_requirements

      # Even with the ring, 14 DEX falls just short. The only travel choice
      # can make the helmet wearable, even though it cannot verify the ring.
      alone = Map.take(gear, ["helmet", "ring1"])
      {single, report} = run(ws(plan, alone), %{goal | travel: "str"})
      assert single.tree["allocated"]["42350"] == "dex"
      assert report.blocked == %{}
      assert report.coverage.items["helmet"].unknown_requirements
    end
  end

  test "a provisional ring cannot hide an achievable dagger requirement on either set" do
    weapon = Map.put(physical(), "item", "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger9")

    for set <- ~w(1 2) do
      equipped = ws(shadow([]), %{("main" <> set) => weapon, "ring1" => item(ring(), %{"int" => 40})})
      {route, report} = run(equipped, poison(), set)
      assert is_integer(route.travel_changes.int) and route.travel_changes.int >= 5
      assert Target.result(route).before.status == :weapon
      assert Target.result(route).after.status == :known
      assert report.coverage.items["ring1"].unknown_requirements
      refute report.coverage.items["main" <> set].unknown_requirements
    end
  end

  test "an existing tree that equips the target weapon survives an unusable short route" do
    weapon = Map.put(physical(), "item", "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger9")
    equipped = ws(shadow([]), %{"main1" => weapon})
    {tree, _} = run(equipped, poison())
    with_tree = %{equipped | plan: Routing.project(equipped.plan, tree, :copy)}
    {route, _} = run(with_tree, %{poison() | kind: :route, pins: %{"10364" => true}})
    assert route.mode == :keep
    assert route.tree == tree.tree
    assert Target.score(route) == Target.score(tree)
  end

  test "a pure fire dagger can gain eligible damage from passives and then benefit from Poison Damage" do
    equipped = ws(shadow([]), %{"main1" => measured_dagger(fire: {100, 200})})
    {with_asc, report} = run(equipped, poison())
    {without_asc, _} = run(equipped, %{poison() | ascendancy_points: 0})

    refute report.viper.all_damage
    assert Target.result(with_asc).before.status == :damage
    assert with_asc.tree["allocated"]["42596"]
    assert Target.score(with_asc) > Target.score(without_asc)
  end

  test "defence ratings and maximum life can each drive a tree without weights" do
    for primary <- [:life, :armour, :shield, :evasion] do
      goal = %{poison() | primary: primary}
      {route, _} = run(ws(shadow([]), %{}), goal)
      result = Target.result(route)
      assert result.after.value > result.before.value
      assert Enum.any?(route.insights.sources, &(is_number(&1.gain) and &1.gain > 0))
      if primary == :life, do: assert("str" in Map.values(route.tree["allocated"]))
    end
  end
end
