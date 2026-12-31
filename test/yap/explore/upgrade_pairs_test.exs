defmodule Yap.Explore.UpgradePairsTest do
  use Yap.DataCase, async: false
  alias Yap.Calculations.Target
  alias Yap.Explore
  alias Yap.Explore.{Improvement, Trial, Upgrades}
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  test "a private copy can reverse two worn hands without a spare" do
    scope = user_scope_fixture()
    ws = workspace(scope, put_in(spirit_walker(), ["allocated", "1140"], "int"))
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    effigy = item("unique:443", %{"all" => 12, "spirit" => 153})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, effigy, "main1", :current, "1"})
    dagger = item(dagger(), %{"life" => 40, "str" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, dagger, "off1", :current, "1"})

    opts = %{primary: :life, refunds: 0, minimum_life: nil, equipment: :passives}
    assert {:ok, %{pairs: 0, options: []}} = Explore.improve(scope, ws, :current, "1", opts)
    assert {:ok, result} = Explore.improve(scope, ws, :current, "1", %{opts | equipment: :owned})
    assert result.singles == 0 and result.pairs == 1
    assert [%{kind: :equipment, route: route}] = result.options
    assert Target.score(route) == result.baseline.value + 40
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Reverse hands"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.slots == %{"main1" => ws.slots["off1"], "off1" => ws.slots["main1"]}
    assert {:ok, original} = Explore.open(scope, ws.plan["id"])
    assert original.slots == ws.slots
  end

  test "a replacement frees the main hand's sceptre for the off hand without duplicating it" do
    scope = user_scope_fixture()
    ws = workspace(scope, put_in(spirit_walker(), ["allocated", "1140"], "int"))
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    effigy = item("unique:443", %{"all" => 12, "spirit" => 153})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, effigy, "main1", :current, "1"})
    sceptre = ws.slots["main1"]
    {:ok, ws} = Explore.change(scope, ws, {:equip, sceptre, "main2", :current, "2"})
    spare = item(dagger(), %{"life" => 40, "str" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, spare, "main1", :current, "1"})

    opts = %{primary: :life, refunds: 0, minimum_life: nil, equipment: :owned}
    assert {:ok, result} = Explore.improve(scope, ws, :current, "1", opts)
    assert result.singles == 2 and result.pairs == 1
    assert [%{kind: :equipment, route: route} = pair] = result.options
    assert Target.score(route) == result.baseline.value + 40
    assert Map.new(pair.comparison)["off1"] == {:blocked, {:occupied, "1"}}
    assert [first, second] = pair.sets
    assert first.companions == :distinct and second.companions == :distinct
    assert second.stats.life.value == result.baseline.value

    preview = Trial.preview(ws, route.trial)
    assert preview.slots["off1"] == sceptre and preview.slots["main2"] == sceptre
    assert preview.slots["main1"] != sceptre
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Keep the Effigy"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.slots == preview.slots
  end

  test "moving the measured Effigy to the other hand keeps its grant and Spirit observation" do
    scope = user_scope_fixture()
    ws = workspace(scope, put_in(spirit_walker(), ["allocated", "1140"], "int"))
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    effigy = item("unique:443", %{"all" => 12})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, effigy, "main1", :current, "1"})
    spare = item(dagger(), %{"life" => 40, "str" => 0, "spirit" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, spare, "main1", :current, "1"})

    inputs = %{
      "goal" => "combined",
      "wolves_base" => "100",
      "azmerian_base" => "80",
      "beast_base" => "60",
      "beast_spirit" => "40",
      "spirit" => "250"
    }

    assert {:ok, ws} = Explore.save_combat(scope, ws, :current, "1", inputs)
    assert {:ok, spec} = Explore.CombatGoal.prepare(ws, :current, "1")
    assert spec.baseline.value > 0
    opts = %{primary: :life, refunds: 0, minimum_life: nil, equipment: :owned}
    assert {:ok, result} = Explore.improve(scope, ws, :current, "1", opts)
    assert [%{kind: :equipment, route: route}] = result.options
    assert Target.score(route) == result.baseline.value + 40
    assert Trial.preview(ws, route.trial).slots["off1"] == ws.slots["main1"]
  end

  test "two hypothetical placements cannot fill the same set" do
    swaps = [%{slot: "main1", instance: nil}, %{slot: "gloves", instance: nil}]
    refute Upgrades.distinct?(%{ws: %{slots: %{}}}, swaps)
  end

  test "simplifying a replan cannot put the better dagger in both hands" do
    scope = user_scope_fixture()
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:level, 62})
    stronger = item(dagger(), %{"life" => 80, "str" => 0})
    weaker = item(dagger(), %{"life" => 40, "str" => 0})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, stronger, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, weaker, "main1", :current, "1"})

    opts = %{primary: :life, refunds: 1, minimum_life: nil, equipment: :owned}
    assert {:ok, result} = Explore.improve(scope, ws, :current, "1", opts)
    assert [%{kind: :combined, route: route} | _] = result.options
    assert Target.score(route) == result.baseline.value + 40 + 10
    assert [%{slot: "off1", instance: spare}] = route.trial.swaps
    refute spare == ws.slots["main1"]
  end

  test "unwearable daggers cannot crowd out elemental damage for owned or hypothetical Plaguefinger" do
    scope = user_scope_fixture()
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    equipped = measured_dagger(physical: {30, 60})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, equipped, "main1", :current, "1"})

    items =
      for i <- 1..22, into: ws.items do
        {to_string(i), measured_dagger(physical: {20 + rem(i, 5), 50 + rem(i, 5)})}
      end

    # Both high-damage daggers require 47 Intelligence. The Assassin has 16.
    blocked = String.replace_suffix(dagger(), "FourDagger1", "FourDagger12")

    items =
      Map.merge(items, %{
        "first" => Map.put(measured_dagger(physical: {60, 120}), "item", blocked),
        "second" => Map.put(measured_dagger(physical: {61, 121}), "item", blocked),
        "ember" => measured_dagger(physical: {20, 40}, fire: {30, 60})
      })

    with_gloves = Map.put(items, "gloves", item("unique:97"))

    for {mode, kind, gloves, collection} <- [
          {:owned, :equipment, "gloves", with_gloves},
          {:upgrades, :upgrade, nil, items}
        ] do
      opts = %{primary: :viper_opening, refunds: 0, minimum_life: nil, equipment: mode}
      assert {:ok, result} = Improvement.run(%{ws | items: collection}, :current, "1", opts)
      assert result.sampled
      assert [%{kind: ^kind, route: route}] = result.options
      assert_in_delta Target.score(route), 1745.36, 0.01
      assert Map.new(route.trial.swaps, &{&1.slot, &1.instance}) == %{"main1" => "ember", "gloves" => gloves}
    end
  end
end
