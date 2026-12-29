defmodule Yap.Explore.FeaturedBuildsTest do
  @moduledoc """
  Four independent checks of the featured mechanics, frozen 29 December 2026.
  Give the generator only a class and Ascendancy. Inspect whole, legal
  directions after generation. No guide path, equipment list or gem row
  is supplied to the planner. Access checks are a separate experiment.
  """
  use Yap.DataCase, async: false
  alias Yap.{Builds, Explore, Trees}
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft
  import Yap.UsersFixtures

  setup do
    %{scope: user_scope_fixture()}
  end

  defp versions do
    for version <- ~w(1.0.0c 1.0.1) do
      assert tree = Enum.find(Trees.versions(), &(&1.version == version))
      tree
    end
  end

  defp generate(scope, tree, class, asc, scenario, extra \\ %{}) do
    {:ok, base} = Draft.open(scope, class, tree.revision)
    draft = Map.merge(%{base | ascendancy: asc, scenario: scenario}, extra)
    assert {:ok, result} = CharacterPlan.generate(scope, draft)
    result
  end

  defp row(choice, key), do: Enum.find(choice.plan["skills"] || [], &(&1["id"] == key))
  defp event(choice, key), do: Enum.find((choice.encounter && choice.encounter.results) || [], &(&1.key == key))

  defp playable(scope, c) do
    assert c.budget.ascendancy == c.draft.ascendancy_points
    assert c.branches != []
    assert Enum.all?(c.branches, & &1.verified)
    assert {:ok, id} = CharacterPlan.save(scope, c.draft, c, "Mechanics check")
    build = Builds.load(scope, id)
    assert {:ok, ws} = Explore.open(scope, id)
    assert ws.squire_skill == (c.squire && c.squire.attack)
    assert ws.level == c.draft.level
    assert ws.slots == c.equipment.copies
    for key <- ~w(allocated skills gear ascendancy), do: assert(build[key] == c.plan[key])
  end

  for scenario <- [:packs, :boss] do
    @scenario scenario

    test "Blood Mage finds a self-cast curse with both a ground and a removal trigger against #{scenario}", %{
      scope: scope
    } do
      for tree <- versions() do
        result = generate(scope, tree, "Witch", "Witch2", @scenario)

        c =
          Enum.find(result.choices, fn c ->
            Enum.any?(c.plan["skills"] || [], fn row ->
              "SupportGemDoedresUndoing" in row["supports"] and "SupportGemImpendingDoomTwo" in row["supports"]
            end)
          end)

        assert c
        assert Enum.all?(~w(8415 27667 26383 23416), &c.plan["allocated"][&1])

        host = Enum.find(c.plan["skills"], &("SupportGemDoedresUndoing" in &1["supports"]))
        assert "SupportGemImpendingDoomTwo" in host["supports"]

        assert %{trigger: :removal, delay: 0, toads: n, events: events, burst: %{paid: paid}} =
                 event(c, host["id"]).facts

        assert paid > 0 and n > 0 and events > 0

        playable(scope, c)
      end
    end

    test "Assassin finds a physical ambush with Pin and a way to start Eclipse against #{scenario}", %{scope: scope} do
      for tree <- versions() do
        result = generate(scope, tree, "Shadow", "Shadow1", @scenario)
        c = Enum.find(result.choices, &(row(&1, "SkillGemWhirlingBlades") && row(&1, "SkillGemEclipse")))
        assert c
        assert "SupportGemPin" in row(c, "SkillGemWhirlingBlades")["supports"]
        assert "SupportGemConceal" in row(c, "SkillGemShroud")["supports"]
        assert "SupportGemGloriousCarnage" in row(c, "SkillGemEclipse")["supports"] == (@scenario == :packs)
        refute "SupportGemConceal" in row(c, "SkillGemEclipse")["supports"]
        assert c.plan["allocated"]["63282"] || row(c, "SkillGemGrimBargain")
        assert c.plan["allocated"]["20159"]
        assert %{full: full, base: base} = event(c, :blades).facts
        assert full > base and base > 0
        assert event(c, :eclipse).facts.uses > 0
        assert event(c, :eclipse).facts.first in 1..300
        assert event(c, :eclipse).facts.uptime > 0
        playable(scope, c)
      end
    end

    test "Ritualist identifies a gated self-hit interaction without conferring access against #{scenario}", %{
      scope: scope
    } do
      for tree <- versions() do
        result = generate(scope, tree, "Huntress", "Huntress3", @scenario)
        refute Enum.any?(result.choices, & &1.plan["allocated"]["38813"])
        assert Enum.any?(result.issues, &(&1.reason == :ritual and String.contains?(&1.title, "Gloomform")))

        unlocked = generate(scope, tree, "Huntress", "Huntress3", @scenario, %{ritual_unlocked: true})
        c = Enum.find(unlocked.choices, &(event(&1, :swarm) && event(&1, :illusion)))
        assert c
        assert c.plan["allocated"]["38813"]
        assert event(c, :swarm).facts.hits > 0
        assert event(c, :illusion).facts.conditional == event(c, :swarm).facts.hits
        assert event(c, :illusion).facts.incoming == 0
        playable(scope, c)
      end
    end

    test "Knight finds an attacking Squire supported by a player link against #{scenario}", %{scope: scope} do
      for tree <- versions() do
        result = generate(scope, tree, "Duelist", "Duelist2", @scenario)
        c = Enum.find(result.choices, &(&1.squire && event(&1, :holyflame)))
        assert c
        assert c.plan["allocated"]["52006"]
        assert c.squire.attack == "SkillGemWhirlingAssault"
        refute row(c, c.squire.attack)
        assert event(c, :squire).facts.used == 1
        assert event(c, :squire).facts.shared > 0
        assert %{recipient: "Squire", player: 0, per_hit: added} = event(c, :holyflame).facts
        assert added > 0
        playable(scope, c)
      end
    end
  end
end
