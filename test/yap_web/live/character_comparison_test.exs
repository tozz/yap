defmodule YapWeb.CharacterComparisonTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear, Gems, Trees}
  alias Yap.Calculations.Interactions
  alias Yap.Calculations.Interactions.Context
  alias Yap.Explore.CharacterPlan.Refit
  alias YapWeb.CharacterLive.Options
  alias YapWeb.ExploreLive.{FightReport, Passives}
  import Yap.ExploreFixtures

  defp replay(speed) do
    plan = %{shadow([]) | "skills" => [hd(spirit_walker()["skills"])]}
    {:ok, input} = Calculations.prepare(plan, Gear.latest()["1.0.1"])
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)

    input
    |> Context.build(Calculations.evaluate(input), plan["skills"], gems, [])
    |> put_in([:stats, "companion_attack_speed_+%"], speed)
    |> Interactions.run(%{"wolves_base" => "100", "spirit" => "100"}, :equipped)
  end

  test "a version gaining only ally speed compares the measured damage subtotal in all four windows" do
    a = FightReport.comparison(replay(0))
    b = FightReport.comparison(replay(50))
    assert a.key == b.key
    extract = fn comparison -> for {label, :subtotal, rate} <- comparison.rows, do: {label, rate} end
    assert {"Packs", "600/s"} in extract.(a)
    assert length(extract.(a)) == 4
    for {{label, first}, {label, second}} <- Enum.zip(extract.(a), extract.(b)), do: refute(first == second)
  end

  test "a changed Ascendancy option keeps its own description on each side of a refit" do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    ctx = %{tree: tree, draft: %{class: "Ranger"}}
    encounter = replay(0)

    choice = fn option ->
      %{
        plan: %{"id" => "choice", "allocated" => %{"42416" => option}, "skills" => []},
        equipment: %{ids: %{}, copies: %{}},
        branches: [%{key: "42416"}],
        encounter: encounter,
        goal: %{ascendancy: "Ranger1"}
      }
    end

    first = choice.("59542")
    selected = choice.("41875")
    job = %{progress: %{packages: %{"choice" => %{report: Refit.describe(first, selected)}}}}
    package = Options.package(ctx, job, selected, %{})
    assert [%{branches: [left]}, %{branches: [right]}] = package.sides
    refute left.tip == right.tip

    for {entry, build} <- [{left, first}, {right, selected}] do
      nodes = Passives.context(tree, "Ranger", build.plan, build.goal)
      expected = Passives.describe(nodes, "42416", build.plan["allocated"]["42416"])
      assert entry.tip == expected.tip
      assert entry.name == expected.name <> " · " <> expected.choice
    end
  end
end
