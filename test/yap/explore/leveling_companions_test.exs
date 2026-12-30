defmodule Yap.Explore.LevelingCompanionsTest do
  use Yap.DataCase, async: false
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  alias Yap.{Explore, Gear}
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft

  setup do
    %{scope: user_scope_fixture()}
  end

  defp squire(scope) do
    {:ok, draft} = Draft.open(scope, "Duelist", shadow()["revision"])
    {:ok, draft} = Draft.change(scope, draft, {:settings, %{"mechanic" => "grant:Duelist2:52006"}})
    draft
  end

  test "a Squire and Wolf Pack can bridge to a unique with Trusted Kinship", %{scope: scope} do
    draft = squire(scope)

    for item <- ["unique:283", "unique:443"] do
      {:ok, target} = Draft.change(scope, %{draft | skills: ["SkillGemWolfPack"]}, {:rule, {:require, item}})
      assert {:ok, %{choices: [choice]}} = CharacterPlan.generate(scope, target)
      refute choice.plan["allocated"]["41861"]

      assert {:ok, guide} = CharacterPlan.progression(scope, choice)
      assert [first, middle, late] = guide.stages
      refute first.snapshot["allocated"]["41861"]

      for step <- [middle, late] do
        assert step.snapshot["allocated"]["52006"]
        assert step.snapshot["allocated"]["41861"]
        assert [%{cost: %{companions: companions}}] = step.sets
        assert Enum.sort(companions) == ~w(SkillGemWolfPack SquireCompanionPlayer)
        assert step.snapshot["notes"] =~ "Trusted Kinship"
        refute step.snapshot["notes"] =~ "third companion"
      end
    end
  end

  test "a companion attack must be active on the same set as the companion", %{scope: scope} do
    rows = [skill("LightningArrow", "1"), skill("WolfPack", "2")]
    ws = workspace(scope, Map.put(shadow(), "skills", rows))
    assert {:ok, guide} = Explore.progression(scope, ws, :current)
    assert [_, middle, late] = guide.stages

    for step <- [middle, late] do
      assert skill("Twister", "2") in step.snapshot["skills"]
      assert step.snapshot["notes"] =~ "Attack alongside them with Twister"
      refute step.snapshot["notes"] =~ "alongside them with Lightning Arrow"
    end
  end

  test "a Squire without socketed companions keeps the player's chosen weapon", %{scope: scope} do
    assert {:ok, %{choices: [choice]}} = CharacterPlan.generate(scope, squire(scope))
    assert {:ok, guide} = CharacterPlan.progression(scope, choice)
    assert Enum.any?(guide.stages, & &1.snapshot["allocated"]["52006"])

    for step <- guide.stages do
      assert [
               %{"id" => "SkillGemChargedSlash", "supports" => attack},
               %{"id" => "SkillGemWarBanner", "supports" => banner}
             ] =
               step.snapshot["skills"]

      assert length(attack) == step.links
      assert length(banner) == min(step.links, 2)
      assert step.snapshot["gear"]["main1"]["item"] =~ "Sword"
      refute step.snapshot["gear"]["off1"]
      refute step.snapshot["allocated"]["41861"]
    end
  end

  test "Effigy only unlocks a third type when three companions share one set", %{scope: scope} do
    for set <- ~w(1 2) do
      plan =
        spirit_walker()
        |> Map.put("gear_revision", Gear.latest()["1.0.1"])
        |> Map.put("gear", %{"off1" => %{"item" => "unique:443", "importance" => "essential"}})
        |> Map.update!("skills", &(&1 ++ [skill("RhoaMount", set)]))

      assert {:ok, guide} = Explore.progression(scope, workspace(scope, plan), :current)
      notes = List.last(guide.stages).snapshot["notes"]
      assert notes =~ "Sylvan"
      assert notes =~ "third companion" == (set == "1")
    end
  end

  defp skill(name, set), do: %{"id" => "SkillGem" <> name, "set" => set, "supports" => []}
end
