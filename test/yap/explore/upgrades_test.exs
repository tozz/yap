defmodule Yap.Explore.UpgradesTest do
  use Yap.DataCase, async: false
  alias Yap.{Builds, Explore}
  alias Yap.Calculations.{Mechanics, Target}
  alias Yap.Explore.{Improvement, Trial, Upgrades}
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup do
    %{scope: user_scope_fixture()}
  end

  defp settings(primary, refunds \\ 0, equipment \\ :owned),
    do: %{primary: primary, refunds: refunds, minimum_life: nil, equipment: equipment}

  defp with_spare_dagger(scope) do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {30, 60}), "main1", :current, "1"})
    spare(scope, ws, "main1", Map.put(measured_dagger(physical: {20, 40}, fire: {30, 60}), "label", "Ember"))
  end

  defp spare(scope, ws, slot, item) do
    {:ok, next} = Explore.change(scope, ws, {:spare, nil, item, slot, :current, "1"})
    next
  end

  test "a failed search worker never becomes an empty or partial recommendation" do
    for mode <- [:swaps, :replan] do
      assert {:ok, [6, 2, 4]} = Upgrades.batches([3, 1, 2], &(&1 * 2), mode)
      assert {:error, :interrupted} = Upgrades.batches([1, 0, 3], &div(3, &1), mode)
    end
  end

  test "a Plaguefinger pair beats either item in isolation and the private copy reproduces the preview", %{scope: scope} do
    ws = with_spare_dagger(scope)
    settings = settings(:viper_opening)
    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", settings)
    ws = spare(scope, ws, "gloves", item("unique:97"))
    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", %{settings | equipment: :passives})
    assert {:ok, result} = Explore.improve(scope, ws, :current, "1", settings)
    assert {:ok, ^result} = Explore.improve(scope, ws, :current, "1", settings)
    assert result.singles == 3
    # Both hands can pair with the gloves. Moving the original dagger to
    # the off hand while equipping the spare is also a legal two-item trial.
    assert result.pairs == 3
    assert result.checked == 0
    assert [%{kind: :equipment, cost: 0, route: route} = pair] = result.options
    assert_in_delta result.baseline.value, 1249.52, 0.01
    assert_in_delta Target.score(route), 1745.36, 0.01
    assert_in_delta Map.new(pair.comparison)["main1"].value, 925.57, 0.01
    assert Map.new(pair.comparison)["gloves"].value == result.baseline.value
    assert route.delta.totals == %{changed: 0, added: 0, refunded: 0}
    assert route.tree["allocated"] == ws.plan["allocated"]
    assert Target.result(route).after.all_damage
    assert {:error, :invalid} = Explore.confirm_route(scope, ws, route, :replace)
    assert {:error, :invalid} = Explore.apply_route(scope, ws, route, :replace)
    assert {:error, :invalid} = Explore.apply_route(scope, ws, route, :clear_weights)
    assert {:error, :unavailable} = Explore.apply_route(user_scope_fixture(), ws, route, {:copy, "Other"})
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])

    assert {:ok, ^route} = Explore.confirm_route(scope, ws, route, :copy)
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Better poison"})
    {:ok, copy} = Explore.open(scope, id)
    {:ok, original} = Explore.open(scope, ws.plan["id"])
    assert copy.items == original.items and copy.items == ws.items
    assert original.plan == ws.plan
    assert original.slots == ws.slots
    assert copy.slots != original.slots
    assert copy.slots == Trial.preview(ws, route.trial).slots
    assert copy.level == ws.level and copy.viper_level == ws.viper_level
    assert copy.plan["gear"] == ws.plan["gear"]
    refute JSON.encode!(Builds.load(scope, id)) =~ "Ember"

    for row <- pair.sets do
      {:ok, report} = Explore.report(scope, copy, :current, row.set)
      assert row == Improvement.summary(report)
    end

    assert {:error, :stale} = Explore.apply_route(scope, ws, route, {:copy, "Stale"})
  end

  test "passive changes are priced with the proposed pair and only offered if they improve it", %{scope: scope} do
    ws = spare(scope, with_spare_dagger(scope), "gloves", item("unique:97"))
    assert {:ok, result} = Explore.improve(scope, ws, :current, "1", settings(:viper_opening, 5))
    assert [%{kind: :combined} = combined, %{kind: :equipment} = pair] = result.options
    assert combined.cost in 1..5
    assert combined.route.budget.passive == 113
    assert Target.score(combined.route) > Target.score(pair.route)
    assert Map.new(combined.comparison)[:gear].value == Target.score(pair.route)
    assert Map.new(combined.comparison)[:passives].value < result.baseline.value
    assert {:error, :invalid} = Explore.apply_route(scope, ws, combined.route, :replace)
    assert {:ok, id} = Explore.apply_route(scope, ws, combined.route, {:copy, "Combined"})
    {:ok, next} = Explore.open(scope, id)
    assert next.plan["allocated"] == combined.route.tree["allocated"]
    {:ok, report} = Explore.report(scope, next, :current, "1")
    assert Target.measure(report, :viper_opening) == Target.result(combined.route).after
  end

  test "one unowned unique is opt-in and cannot become inventory or a saved plan", %{scope: scope} do
    ws = with_spare_dagger(scope)
    opts = settings(:viper_opening, 0, :upgrades)
    assert {:ok, %{options: [%{kind: :upgrade, route: route}]}} = Explore.improve(scope, ws, :current, "1", opts)
    assert_in_delta Target.score(route), 1745.36, 0.01
    assert [%{item: "unique:97", slot: "gloves"}] = Enum.filter(route.trial.swaps, &is_nil(&1.instance))
    refute route.trial.copy?
    refute route.trial.replace?

    for action <- [:replace, :copy] do
      assert {:error, :invalid} = Explore.confirm_route(scope, ws, route, action)
    end

    for action <- [:replace, :clear_weights, {:copy, "Guess"}, {:milestone, "Guess", 0}] do
      assert {:error, :invalid} = Explore.apply_route(scope, ws, route, action)
    end

    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    assert {:error, :invalid} = Explore.improve(scope, ws, :current, "1", %{opts | equipment: :other})
    ws = spare(scope, ws, "gloves", item("unique:97"))
    assert {:ok, %{options: [%{kind: :equipment}]}} = Explore.improve(scope, ws, :current, "1", opts)
  end

  test "a verified zero can improve without inventing damage or a new weapon", %{scope: scope} do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(fire: {50, 100}), "main1", :current, "1"})
    ws = spare(scope, ws, "gloves", item("unique:97"))
    {:ok, result} = Explore.improve(scope, ws, :current, "1", settings(:viper_opening))
    assert result.baseline.value == 0
    assert [%{route: route}] = result.options
    assert Target.score(route) > 0
  end

  test "an attribute enabler unlocks the Effigy, but only on the hand that receives it", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    ws = spare(scope, ws, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}))
    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", settings(:life))
    assert {:ok, %{options: [best | _]}} = Explore.improve(scope, ws, :current, "1", settings(:life, 1))
    assert best.kind == :combined
    assert best.cost == 1
    assert hd(best.sets).companions == :distinct
    assert List.last(best.sets).companions == :two
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"life" => 0, "int" => 5, "str" => 0})
    ws = spare(scope, ws, "boots", boots)
    assert {:ok, %{options: [direct], baseline: life}} = Explore.improve(scope, ws, :current, "1", settings(:life))
    assert direct.kind == :equipment and direct.cost == 0
    assert Target.score(direct.route) == life.value + 24
    assert length(direct.route.trial.swaps) == 2
    assert hd(direct.sets).spirit.value == 153
    assert List.last(direct.sets).stats.life.value == life.value
    assert {:ok, id} = Explore.apply_route(scope, ws, direct.route, {:copy, "Companions"})
    {:ok, copy} = Explore.open(scope, id)

    for {set, expected} <- [{"1", :distinct}, {"2", :two}] do
      {:ok, report} = Explore.report(scope, copy, :current, set)
      assert Mechanics.companion_limit(report) == expected
      assert report.totals.unique_beast == 1
    end
  end

  test "unknown requirements and over-level equipment stay out of verified suggestions", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:level, 61})
    ws = spare(scope, ws, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}))
    ws = spare(scope, ws, "ring1", item(ring(), %{"life" => 40, "str" => 0}))
    {:ok, result} = Explore.improve(scope, ws, :current, "1", settings(:life))
    assert result.options == []
    assert result.skipped == %{unverified: 2, level: 2}
  end

  test "a provisional ring cannot prove the Effigy fits, but one travel change can", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    ring = item(ring(), %{"life" => 0, "str" => 0, "int" => 5})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, ring, "ring1", :current, "1"})
    ws = spare(scope, ws, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}))
    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", settings(:life))
    {:ok, %{options: [best | _]}} = Explore.improve(scope, ws, :current, "1", settings(:life, 1))
    assert best.kind == :combined and best.cost == 1
    assert Target.score(best.route) == 798
    assert hd(best.sets).companions == :distinct
  end

  test "an unrelated blocked item does not spend the refund needed to verify the Effigy", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt2", %{"life" => 0, "str" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
    ws = spare(scope, ws, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}))

    for {limit, expected} <- [{1, 798}, {2, 808}] do
      {:ok, %{options: [best | _]}} = Explore.improve(scope, ws, :current, "1", settings(:life, limit))
      assert best.kind == :combined and best.cost == limit
      assert Target.score(best.route) == expected
      assert hd(best.sets).companions == :distinct
    end
  end

  test "one dagger cannot fill both hands, while two distinct copies can", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    weapon = item(dagger(), %{"life" => 40, "str" => 0})
    ws = spare(scope, ws, "main1", weapon)
    {:ok, result} = Explore.improve(scope, ws, :current, "1", settings(:life))
    assert [%{route: route}] = result.options
    assert length(route.trial.swaps) == 1
    assert Target.score(route) == result.baseline.value + 40
    ws = spare(scope, ws, "main1", weapon)
    {:ok, result} = Explore.improve(scope, ws, :current, "1", settings(:life))
    assert [%{route: route}] = result.options
    assert length(route.trial.swaps) == 2
    assert Enum.uniq_by(route.trial.swaps, & &1.instance) == route.trial.swaps
    assert Target.score(route) == result.baseline.value + 80
  end

  test "a shared life upgrade cannot deactivate an item on another set", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    base = "base:Metadata/Items/Armours/Boots/FourBootsInt1"
    boots = item(base, %{"life" => 0, "str" => 0, "int" => 5})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
    effigy = item("unique:443", %{"all" => 12, "spirit" => 153})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, effigy, "main2", :current, "2"})
    {:ok, other} = Explore.report(scope, ws, :current, "2")
    assert Mechanics.companion_limit(other) == :distinct
    ws = spare(scope, ws, "boots", item(base, %{"life" => 150, "str" => 0, "int" => 0}))
    {:ok, result} = Explore.improve(scope, ws, :current, "1", settings(:life))
    assert Map.has_key?(result.blocked, {:equipment, "2"})
    assert Enum.all?(result.options, fn option -> Enum.all?(option.route.trial.swaps, &(&1.slot != "boots")) end)
    {:ok, result} = Explore.improve(scope, ws, :current, "1", settings(:life, 1))
    assert [%{kind: :combined, sets: [_, second]} | _] = result.options
    assert second.companions == :distinct
    assert second.spirit.value == 153
  end

  test "a changed spare invalidates both confirmation and saving", %{scope: scope} do
    ws = spare(scope, with_spare_dagger(scope), "gloves", item("unique:97"))
    {:ok, %{options: [%{route: route}]}} = Explore.improve(scope, ws, :current, "1", settings(:viper_opening))
    assert {:ok, ^route} = Explore.confirm_route(scope, ws, route, :copy)
    id = Enum.find(route.trial.swaps, &(&1.slot == "main1")).instance
    {:ok, revised} = Explore.change(scope, ws, {:spare, id, measured_dagger(physical: {2, 4}), "main1", :current, "1"})
    assert {:error, :stale} = Explore.confirm_route(scope, ws, route, :copy)
    assert {:error, :stale} = Explore.apply_route(scope, ws, route, {:copy, "Outdated"})
    assert {:error, :stale} = Explore.apply_route(scope, revised, route, {:copy, "Outdated"})
    assert {:ok, ^revised} = Explore.open(scope, ws.plan["id"])
  end

  test "a third-set milestone copy keeps the linked skills and publishes no private equipment", %{scope: scope} do
    step = Map.put(duelist_milestone(), "gear", %{"main3" => %{"item" => dagger(), "stats" => []}})
    plan = %{shadow([]) | "class" => "Duelist", "ascendancy" => nil}
    plan = Map.merge(plan, %{"gear_revision" => Yap.Gear.latest()["1.0.1"], "milestones" => [step], "notes" => "Guide"})
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 18})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {35, 45}), "main3", 0, "3"})
    weapon = Map.put(measured_dagger(physical: {50, 100}), "label", "Personal dagger")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})

    assert {:ok, %{options: [%{route: route, sets: sets}]}} =
             Explore.improve(scope, ws, 0, "3", settings(:viper_opening))

    assert Enum.map(sets, & &1.set) == ~w(1 2 3)
    assert {:error, :invalid} = Explore.apply_route(scope, ws, route, :replace)
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Third set"})
    {:ok, copy} = Explore.open(scope, id)
    assert copy.slots["main3"] == ws.slots["main1"]
    assert copy.slots["main1"] == ws.slots["main1"]
    assert copy.plan["gear"] == step["gear"]
    assert copy.plan["skills"] == step["skills"]
    assert copy.plan["sets"] == step["sets"]
    assert copy.plan["milestones"] == [step]
    assert Builds.load(scope, id)["notes"] == "Guide"
    {:ok, token} = Builds.share(scope, id, 1)
    shared = JSON.encode!(Builds.shared(nil, token))
    refute shared =~ "Personal dagger"
    refute shared =~ ws.slots["main1"]
  end

  test "a full collection still nominates the elemental dagger and gloves before other pairs", %{scope: scope} do
    ws = spare(scope, with_spare_dagger(scope), "gloves", item("unique:97"))

    items =
      for i <- 1..297, into: ws.items do
        weapon = measured_dagger(physical: {rem(i, 25), 45}) |> Map.put("rolls", %{"str" => rem(i, 60), "life" => i})
        {to_string(i), weapon}
      end

    {:ok, result} = Improvement.run(%{ws | items: items}, :current, "1", settings(:viper_opening))
    assert result.sampled
    assert result.singles == 597
    assert result.pairs in 1..100
    assert [%{kind: :equipment, route: route}] = result.options
    assert_in_delta Target.score(route), 1745.36, 0.01
    assert Enum.any?(route.trial.swaps, &(&1.entry["label"] == "Ember"))
  end

  test "other weapon types and optional unique previews cannot crowd out owned Viper pairs", %{scope: scope} do
    ws = spare(scope, with_spare_dagger(scope), "gloves", item("unique:97"))

    mace =
      Map.put(
        measured_dagger(physical: {120, 180}),
        "item",
        "base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1"
      )

    items =
      for i <- 1..20, into: ws.items do
        {to_string(i), measured_dagger(physical: {20 + rem(i, 5), 50 + rem(i, 5)})}
      end

    for count <- [2, 3], mode <- [:owned, :upgrades] do
      items = for n <- 1..count, into: items, do: {"mace-#{n}", mace}
      {:ok, result} = Improvement.run(%{ws | items: items}, :current, "1", settings(:viper_opening, 0, mode))
      assert [%{kind: :equipment, route: route} | _] = result.options
      assert_in_delta Target.score(route), 1745.36, 0.01
    end
  end

  test "the shortlist retains a life enabler when the primary goal is poison", %{scope: scope} do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    weapon = Map.put(measured_dagger(physical: {30, 60}), "rolls", %{"str" => 0, "life" => 100})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    ws = put_in(ws.slots["main2"], ws.slots["main1"])
    {:ok, report} = Explore.report(scope, ws, :current, "1")
    better = Map.put(measured_dagger(physical: {50, 90}), "rolls", %{"str" => 0, "life" => 0})

    boots = fn life ->
      item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"life" => life, "str" => 0, "int" => 0})
    end

    items = for i <- 1..46, into: ws.items, do: {to_string(i), boots.(i)}
    items = Map.merge(items, %{"better" => better, "z_boots" => boots.(100)})
    options = %{settings(:viper_opening) | minimum_life: Target.measure(report, :life).value}
    {:ok, result} = Improvement.run(%{ws | items: items}, :current, "1", options)
    assert result.sampled
    assert [%{kind: :equipment, route: route}] = result.options
    assert_in_delta Target.score(route), 1943.70, 0.01
    assert Enum.any?(route.trial.swaps, &(&1.instance == "z_boots"))
  end

  test "tied daggers favor keeping known defences over inventory order", %{scope: scope} do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})

    weapon = fn damage, life ->
      Map.put(measured_dagger(physical: damage), "rolls", %{"str" => 0, "life" => life})
    end

    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon.({30, 60}, 100), "main1", :current, "1"})

    items =
      Map.merge(ws.items, %{
        "a" => weapon.({50, 90}, 0),
        "b" => weapon.({50, 90}, 120),
        "c" => weapon.({50, 90}, 145),
        "d" => weapon.({50, 90}, 130)
      })

    for collection <- [items, put_in(items, [ws.slots["main1"], "rolls"], %{})] do
      {:ok, result} = Improvement.run(%{ws | items: collection}, :current, "1", settings(:viper_opening))
      assert [%{route: route, sets: [first, _]}] = result.options
      assert [%{instance: "c", slot: "main1"}] = route.trial.swaps
      assert first.stats.life.value == 1275
      assert_in_delta Target.score(route), 1943.70, 0.01
    end
  end
end
