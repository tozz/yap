defmodule Yap.Explore.TransitionSafetyTest do
  use Yap.DataCase, async: false
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  alias Yap.{Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Explore.Transitions

  @bow "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
  @boots "base:Metadata/Items/Armours/Boots/FourBootsInt1"
  @gloves "base:Metadata/Items/Armours/Gloves/FourGlovesInt1"
  @flame "unique:470"
  @starter %{"title" => "Opening", "ascendancy" => nil, "allocated" => %{}}

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    %{scope: user_scope_fixture(), tree: tree}
  end

  defp use_item(ws, scope, slot, raw, action \\ :save) do
    set = if slot == "main2", do: "2", else: "1"
    {:ok, next} = Explore.change(scope, ws, {action, nil, raw, slot, :current, set})
    next
  end

  defp skill(name, set \\ "1"), do: %{"id" => "SkillGem" <> name, "supports" => [], "set" => set}

  defp ranger(tree) do
    Map.merge(Plan.new(tree, "Ranger", false), %{
      "gem_revision" => shadow()["gem_revision"],
      "ascendancy" => "Ranger1",
      "skills" => [skill("IceShot")],
      "milestones" => [@starter]
    })
  end

  defp required(plan, slot, id) do
    Map.merge(plan, %{
      "gear_revision" => Gear.latest()["1.0.1"],
      "gear" => %{slot => %{"item" => id, "importance" => "essential"}}
    })
  end

  defp check(scope, ws, from \\ :current) do
    assert {:ok, result} = Explore.transition(scope, ws, from, :current, "1")
    result
  end

  test "an inferred bow upgrade cannot override a required weapon whether worn or spare", %{tree: tree} do
    for action <- [:save, :spare] do
      scope = user_scope_fixture()
      ws = workspace(scope, ranger(tree)) |> use_item(scope, "main1", item(@bow), action)
      {:ok, ws} = Explore.availability(scope, ws, {:require, @bow})
      expected = check(scope, ws)

      ws =
        use_item(ws, scope, "main1", item(@flame), :spare)
        |> use_item(scope, "boots", item(@boots, %{"dex" => 150}), :spare)

      result = check(scope, ws)
      assert result.focus == :plan
      assert result.status == expected.status
      assert result.after.blockers == []
      assert Enum.map(result.after.swaps, & &1.item) == Enum.map(expected.after.swaps, & &1.item)
    end
  end

  test "a mere spare bow must work before proposing Blazing Vortex", %{scope: scope, tree: tree} do
    ws =
      workspace(scope, ranger(tree))
      |> use_item(scope, "main1", item(@bow))
      |> use_item(scope, "main1", item(@flame), :spare)

    result = check(scope, ws)
    assert result.status == :keep
    assert result.after.blockers == []
    assert result.focus == :plan
    {:ok, explicit} = Explore.availability(scope, ws, {:require, @flame})
    blocked = check(scope, explicit)
    assert blocked.status == :wait
    assert Enum.any?(blocked.after.blockers, &String.contains?(&1, "89 DEX"))
    {:ok, ws} = Explore.availability(scope, explicit, {:allow, @flame})
    ws = use_item(ws, scope, "boots", item(@boots, %{"dex" => 150}), :spare)
    enabled = check(scope, ws)
    assert enabled.status == :ready
    assert enabled.focus == :vortex
    assert MapSet.new(enabled.after.swaps, & &1.item) == MapSet.new([@flame, @boots])
  end

  test "suggesting another companion cannot force out a required bow", %{scope: scope} do
    {:ok, ws} = Explore.change(scope, workspace(scope, spirit_walker()), {:level, 62})

    ws =
      ws
      |> use_item(scope, "main1", item(@bow))
      |> use_item(scope, "boots", item(@boots, %{"int" => 5}), :spare)
      |> use_item(scope, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}), :spare)

    {:ok, ws} = Explore.availability(scope, ws, {:require, @bow})
    result = check(scope, ws)
    assert result.focus == :plan
    assert result.after.swaps == []
    assert result.after.blockers == []
    assert Transitions.verify(result, %{"1" => {153, 120}, "2" => {100, 60}}).status == :keep
  end

  test "only the destination is blocked by its essential gloves", %{tree: tree, scope: scope} do
    plan = required(ranger(tree), "gloves", "unique:97")

    ws =
      workspace(scope, plan)
      |> use_item(scope, "main1", item(@bow))
      |> use_item(scope, "gloves", item("unique:97"), :spare)

    result = check(scope, ws, 0)
    assert result.before.blockers == []
    assert Enum.any?(result.target.blockers, &String.contains?(&1, "Plaguefinger"))
    assert result.after.blockers == []
    assert [%{item: "unique:97"}] = result.after.swaps
  end

  test "a guide-only charm on the exclusion list is a confirmed conflict", %{scope: scope, tree: tree} do
    plan = required(ranger(tree), "charm1", "unique:357")
    ws = workspace(scope, plan) |> use_item(scope, "main1", item(@bow))
    assert check(scope, ws, 0).status == :review
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:357"})
    result = check(scope, ws, 0)
    assert result.status == :wait
    assert Enum.any?(result.after.blockers, &(&1 =~ "Beira" and &1 =~ "excluded"))
    refute Enum.any?(result.reviews, &String.contains?(&1, "Check Beira"))
  end

  test "unknown Viper Strike on a new secondary set requires verification", %{tree: tree} do
    for {dagger, rank} <- [{measured_dagger(fire: {20, 40}), nil}, {item(dagger()), 15}] do
      scope = user_scope_fixture()
      plan = Map.put(ranger(tree), "skills", [skill("IceShot"), skill("ViperStrike", "2")])
      ws = workspace(scope, plan) |> use_item(scope, "main1", item(@bow)) |> use_item(scope, "main2", dagger)
      {:ok, ws} = Explore.change(scope, ws, {:viper_level, rank})
      result = check(scope, ws, 0)
      assert result.status == :review
      assert Enum.any?(result.reviews, &(&1 =~ "Set II" and &1 =~ "Viper Strike"))
      assert result.after.blockers == []
    end
  end

  test "a blade setup before the Herald is allocated does not require the Herald", %{scope: scope, tree: tree} do
    for opener <- ~w(WhirlingBlades EtherealKnives) do
      plan =
        Map.merge(Plan.new(tree, "Monk", false), %{
          "ascendancy" => "Monk3",
          "skills" => [skill(opener), skill("BladeVortex")],
          "gem_revision" => shadow()["gem_revision"],
          "milestones" => [@starter]
        })

      ws = workspace(scope, plan) |> use_item(scope, "main1", item(dagger()))
      result = check(scope, ws, 0)
      assert result.focus == :plan
      assert result.after.blockers == []
      assert result.status == :ready
      assert {:ok, guide} = Explore.progression(scope, ws, :current)
      late = List.last(guide.stages).snapshot
      assert late["skills"] == plan["skills"]

      extra = put_in(plan, ["skills", Access.at(1), "supports"], ["SupportGemExcision"])
      ws = workspace(scope, Map.put(extra, "id", Ecto.UUID.generate())) |> use_item(scope, "main1", item(dagger()))
      uncertain = check(scope, ws, 0)
      assert uncertain.status == :review
      assert Enum.any?(uncertain.reviews, &String.contains?(&1, "Extra Impale extraction"))
      assert is_nil(uncertain.after.impale)
    end
  end

  defp physical(scope, gloves) do
    {:ok, ws} = Explore.change(scope, workspace(scope, poison_assassin()), {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    ws |> use_item(scope, "main1", measured_dagger(physical: {30, 60})) |> use_item(scope, "gloves", gloves)
  end

  defp pair(ws, scope) do
    ws
    |> use_item(scope, "main1", measured_dagger(physical: {20, 40}, fire: {30, 60}), :spare)
    |> use_item(scope, "gloves", item("unique:97"), :spare)
  end

  test "removing uncertainty alone cannot justify recommending optional gloves", %{scope: scope} do
    ws = physical(scope, item("unique:85"))
    result = check(scope, ws)
    assert result.after.swaps == []
    assert result.missing == []
    assert result.status != :ready
    ws = use_item(ws, scope, "gloves", item("unique:97"), :spare)
    assert check(scope, ws).after.swaps == []
  end

  test "unverified effects on the displaced gloves make a gain uncertain", %{scope: scope} do
    ws = physical(scope, item("unique:85")) |> pair(scope)
    result = check(scope, ws)
    assert result.status == :review
    assert Enum.any?(result.reviews, &String.contains?(&1, "Painter's Servant"))
    assert result.percent == nil
    assert length(result.after.swaps) == 2
  end

  test "dropping known Life or Strength requires review even with an incomplete total" do
    for rolls <- [%{"life" => 100}, %{"str" => 25}] do
      scope = user_scope_fixture()
      ws = physical(scope, item(@gloves, rolls)) |> pair(scope)
      result = check(scope, ws)
      assert length(result.after.swaps) == 2
      assert result.status == :review
      assert Enum.any?(result.reviews, &String.contains?(&1, "Life"))
    end
  end

  @effigy "unique:443"
  @quiver "base:Metadata/Items/Quivers/FourQuiver1"
  @shield "base:Metadata/Items/Armours/Shields/FourShieldStr1"

  defp effigy, do: item(@effigy, %{"all" => 12, "spirit" => 153})

  defp walker(attack) do
    spirit_walker()
    |> put_in(["allocated", "1140"], "int")
    |> update_in(["skills"], &(&1 ++ [skill(attack)]))
  end

  test "an unusable spare cannot hide an enabler for the required sceptre already worn" do
    for requirement <- [:guide, :rule] do
      scope = user_scope_fixture()
      plan = spirit_walker()
      plan = if requirement == :guide, do: required(plan, "main1", @effigy), else: plan
      {:ok, ws} = Explore.change(scope, workspace(scope, plan), {:level, 62})

      ws =
        case requirement do
          :guide ->
            ws

          :rule ->
            {:ok, ws} = Explore.availability(scope, ws, {:require, @effigy})
            ws
        end

      ws =
        ws
        |> use_item(scope, "main1", effigy())
        |> use_item(scope, "boots", item(@boots, %{"int" => 5}), :spare)
        |> use_item(scope, "main1", Map.put(effigy(), "required_level", 80), :spare)

      result = check(scope, ws)
      assert result.after.blockers == []
      assert [%{item: @boots}] = result.after.swaps
      assert result.after.provider
    end
  end

  test "an optional third companion cannot displace the only working bow", %{scope: scope} do
    {:ok, ws} = Explore.change(scope, workspace(scope, walker("IceShot")), {:level, 62})
    ws = ws |> use_item(scope, "main1", item(@bow)) |> use_item(scope, "main1", effigy(), :spare)
    result = check(scope, ws)
    assert result.focus == :plan
    assert result.after.swaps == []
    assert result.after.blockers == []
    assert result.after.sets["1"].capabilities["skill:SkillGemIceShot"]
  end

  test "two worn weapons can trade hands without duplicating either copy", %{scope: scope} do
    plan = required(walker("WhirlingBlades"), "off1", @effigy)
    {:ok, ws} = Explore.change(scope, workspace(scope, plan), {:level, 62})
    ws = ws |> use_item(scope, "main1", effigy()) |> use_item(scope, "off1", item(dagger()))
    result = check(scope, ws)
    assert result.after.blockers == []
    assert result.after.vacant == 0
    assert result.after.sets["1"].capabilities["skill:SkillGemWhirlingBlades"]

    assert Enum.sort(Enum.map(result.after.swaps, &{&1.slot, &1.from, &1.item})) ==
             [{"main1", "off1", dagger()}, {"off1", "main1", @effigy}]

    assert length(result.singles) == 2
    assert Enum.all?(result.singles, &(&1.vacant == 1))
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
  end

  test "a bow with a provisional quiver needs review, but a quiver without a bow is blocked", %{scope: scope} do
    plan = Map.put(poison_assassin(), "skills", [skill("IceShot")])
    ws = workspace(scope, plan) |> use_item(scope, "main1", item(@bow)) |> use_item(scope, "off1", item(@quiver))
    result = check(scope, ws)
    assert result.status == :review
    assert result.after.blockers == []
    assert Enum.count(result.reviews, &String.contains?(&1, "Broadhead Quiver")) == 1
    ws = use_item(ws, scope, "main1", item(dagger()))
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @bow})
    blocked = check(scope, ws)
    assert blocked.status == :wait
    assert Enum.any?(blocked.after.blockers, &String.contains?(&1, "A quiver requires a bow"))
  end

  test "a shield also resolves an existing conflict after the bow has been put away", %{scope: scope} do
    ws =
      physical(scope, item(@gloves, %{}))
      |> use_item(scope, "off1", item(@quiver))
      |> use_item(scope, "off1", item(@shield), :spare)

    result = check(scope, ws)
    assert result.target.blockers != []
    assert result.after.blockers == []
    assert [%{slot: "off1", item: @shield}] = result.after.swaps
  end

  test "a shield with no bonuses can replace the quiver when changing from bow to dagger", %{scope: scope} do
    opening = Map.put(@starter, "skills", [skill("IceShot")])
    plan = Map.merge(poison_assassin(), %{"skills" => [skill("ViperStrike")], "milestones" => [opening]})
    {:ok, ws} = Explore.change(scope, workspace(scope, plan), {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})

    ws =
      ws
      |> use_item(scope, "main1", item(@bow))
      |> use_item(scope, "off1", item(@quiver))
      |> use_item(scope, "main1", measured_dagger(physical: {30, 60}), :spare)
      |> use_item(scope, "off1", item(@shield), :spare)

    result = check(scope, ws, 0)
    assert result.after.blockers == []
    assert MapSet.new(result.after.swaps, & &1.item) == MapSet.new([dagger(), @shield])
    assert Enum.any?(result.reviews, &String.contains?(&1, "Broadhead Quiver"))
    assert length(result.singles) == 2
  end

  test "an empty secondary set cannot hide a missing weapon on the only set using a skill", %{scope: scope} do
    strike = skill("ViperStrike")
    opening = Map.put(@starter, "skills", [strike])
    plan = Map.merge(poison_assassin(), %{"skills" => [strike], "milestones" => [opening]})
    ws = workspace(scope, plan)

    assert {:ok, result} = Explore.transition(scope, ws, 0, :current, "2")
    assert result.status == :wait
    assert Enum.any?(result.after.blockers, &(&1 =~ "Set I" and &1 =~ "Viper Strike"))

    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    ws = use_item(ws, scope, "main1", measured_dagger(physical: {30, 60}))
    assert {:ok, enabled} = Explore.transition(scope, ws, 0, :current, "2")
    assert enabled.after.blockers == []
  end

  test "a shared weapon prerequisite is one actionable check for the Monk", %{scope: scope, tree: tree} do
    plan =
      Map.merge(Plan.new(tree, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true}),
        "skills" => [skill("WhirlingBlades"), skill("BladeVortex")],
        "gem_revision" => shadow()["gem_revision"]
      })

    result = check(scope, workspace(scope, plan))
    assert result.status == :wait
    assert Enum.any?(result.after.blockers, &(&1 =~ "Whirling Blades" and &1 =~ "Blade Vortex" and &1 =~ "dagger"))
    assert length(result.after.blockers) <= 2
  end

  test "an unrelated unknown cannot hide a verified fix at equal damage" do
    for rolls <- [%{"int" => 5}, %{}] do
      scope = user_scope_fixture()

      ws =
        physical(scope, item("unique:85"))
        |> use_item(scope, "boots", Map.put(item(@boots), "required_level", 95))
        |> use_item(scope, "boots", item(@boots, rolls), :spare)

      result = check(scope, ws)
      assert Enum.any?(result.before.blockers, &String.contains?(&1, "95"))
      assert result.after.blockers == []
      assert [%{slot: "boots", owned: true}] = result.after.swaps
      assert result.after.value == result.before.value
      assert result.status == :review
      assert Enum.any?(result.reviews, &String.contains?(&1, "Painter's Servant"))
      assert result.percent == nil
    end
  end
end
