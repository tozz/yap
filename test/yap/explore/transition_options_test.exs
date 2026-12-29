defmodule Yap.Explore.TransitionOptionsTest do
  use Yap.DataCase, async: false
  alias Yap.{Explore, Trees}
  alias Yap.Builds.Plan
  alias Yap.Explore.Transitions.Options
  alias Yap.Explore.WeaponSets
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  @boots "base:Metadata/Items/Armours/Boots/FourBootsInt1"
  @gloves "base:Metadata/Items/Armours/Gloves/FourGlovesInt1"
  @shield "base:Metadata/Items/Armours/Shields/FourShieldStr1"

  setup do
    %{scope: user_scope_fixture()}
  end

  defp put(ws, scope, action, slot, raw, id \\ nil) do
    {:ok, updated} = Explore.change(scope, ws, {action, id, raw, slot, :current, "1"})
    updated
  end

  defp armed_assassin(scope) do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    put(ws, scope, :save, "main1", measured_dagger(physical: {30, 60}))
  end

  defp ranger(scope) do
    {:ok, tree} = Trees.fetch(shadow()["revision"])

    plan =
      Map.merge(Plan.new(tree, "Ranger", false), %{
        "ascendancy" => "Ranger1",
        "gem_revision" => shadow()["gem_revision"],
        "skills" => [%{"id" => "SkillGemIceShot", "set" => "1", "supports" => []}]
      })

    {:ok, ws} = Explore.change(scope, workspace(scope, plan), {:level, 90})
    put(ws, scope, :save, "main1", item("unique:470"))
  end

  test "a weaker main hand can be the best off-hand upgrade", %{scope: scope} do
    ws =
      armed_assassin(scope)
      |> put(scope, :save, "off1", measured_dagger(physical: {1, 2}))
      |> put(scope, :spare, "off1", measured_dagger(physical: {25, 52}))

    assert {:ok, result} = Explore.transition(scope, ws, :current, :current, "1")
    assert result.status == :ready
    assert [%{slot: "off1", owned: true}] = result.after.swaps
    assert_in_delta result.before.value, 451.91, 0.01
    assert_in_delta result.after.value, 811.49, 0.01
    refute result.sampled
  end

  test "a mixed off hand can improve poison now and again with Plaguefinger", %{scope: scope} do
    ws =
      armed_assassin(scope)
      |> put(scope, :save, "off1", measured_dagger(physical: {1, 2}))
      |> put(scope, :spare, "off1", measured_dagger(physical: {20, 40}, fire: {30, 60}))

    assert {:ok, result} = Explore.transition(scope, ws, :current, :current, "1")
    assert result.status == :ready
    assert [%{slot: "off1", owned: true}] = result.after.swaps
    assert_in_delta result.after.value, 761.28, 0.01
    assert [%{item: "unique:97", owned: false}, %{slot: "off1"}] = result.later.swaps
    assert_in_delta result.later.value, 1048.21, 0.01
  end

  test "a spare dagger cannot evict a shield or make a single dagger worse", %{scope: scope} do
    ws = put(armed_assassin(scope), scope, :spare, "main1", measured_dagger(physical: {1, 2}))
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:97"})
    assert {:ok, single} = Explore.transition(scope, ws, :current, :current, "1")
    assert single.status == :keep
    assert single.after.swaps == []

    ws = put(ws, scope, :save, "off1", item(@shield))
    assert {:ok, shield} = Explore.transition(scope, ws, :current, :current, "1")
    assert shield.status == :keep
    assert shield.after.swaps == []
    assert shield.checked == 1
  end

  test "two spare attribute items can jointly unlock a worn bow", %{scope: scope} do
    ws =
      ranger(scope)
      |> put(scope, :spare, "boots", item(@boots, %{"dex" => 40}))
      |> put(scope, :spare, "gloves", item(@gloves, %{"dex" => 40}))

    {:ok, ws} = Explore.availability(scope, ws, {:require, "unique:470"})
    assert {:ok, result} = Explore.transition(scope, ws, :current, :current, "1")
    assert result.status == :ready
    assert result.checked == 3
    assert Enum.sort(Enum.map(result.after.swaps, & &1.slot)) == ["boots", "gloves"]
    assert length(result.singles) == 2
    assert Enum.all?(result.singles, &(&1.blockers != []))
    assert result.after.blockers == []
  end

  test "the shortlist retains the useful copy even when its ID sorts last", %{scope: scope} do
    ws = Enum.reduce(1..7, ranger(scope), fn _, ws -> put(ws, scope, :spare, "boots", item(@boots, %{"str" => 90})) end)
    last = Enum.max(Map.keys(ws.items) -- Map.values(ws.slots))
    ws = put(ws, scope, :spare, "boots", item(@boots, %{"dex" => 80}), last)

    {:ok, ws} = Explore.availability(scope, ws, {:require, @boots})
    assert {:ok, result} = Explore.transition(scope, ws, :current, :current, "1")
    assert result.status == :ready
    assert result.sampled
    assert result.checked == 6
    assert [%{slot: "boots", rolls: %{"dex" => 80}}] = result.after.swaps
  end

  test "a large dual-wield shortlist is bounded and each pair uses two distinct copies once", %{scope: scope} do
    ws =
      Enum.reduce(1..8, armed_assassin(scope), fn n, ws ->
        put(ws, scope, :spare, "main1", measured_dagger(physical: {n, n * 2}))
      end)

    {:ok, ctx} = WeaponSets.prepare(ws, :current, %{})
    intent = Options.intent(ctx, "1", true)
    assert {:ok, groups, true} = Options.list(ctx, intent)
    assert {:ok, ^groups, true} = Options.list(ctx, intent)
    assert Enum.count(groups, &match?([_], &1)) == 13
    assert Enum.any?(groups, fn group -> Enum.sort(Enum.map(group, & &1.slot)) == ["main1", "off1"] end)

    for [left, right] <- groups do
      refute left.slot == right.slot
      refute left.instance == right.instance
    end

    keys = Enum.map(groups, &Enum.sort/1)
    assert length(keys) == length(Enum.uniq(keys))
  end
end
