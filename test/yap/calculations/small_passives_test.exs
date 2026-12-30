defmodule Yap.Calculations.SmallPassivesTest do
  use Yap.DataCase, async: false

  alias Yap.{Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Objective, Passives, Priorities, Routes, Rules}
  alias Yap.Calculations.Mechanics.SmallPassives

  @branch ~w(19424 60634 27418 30115)
  @sockets ~w(6792 57039 17796 32314 5191)
  defp sample(tree, gear, asc, keys) do
    allocated = Map.put(Map.new(keys, &{&1, true}), "21746", "str")
    {entries, _} = Passives.resolve(tree, gear, tree.classes["Warrior"], asc, allocated)
    %{gear: gear, class: "Warrior", ascendancy: asc, passives: entries}
  end

  test "Hulking Form scales each ordinary passive before summing, never travel or notable stats" do
    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      {:ok, gear} = Gear.fetch(Gear.latest()[Yap.GameData.patch(v.version)])
      input = sample(tree, gear, "Warrior1", @sockets ++ @branch)
      assert SmallPassives.active?(input)

      assert {%{str: 5, str_percent: 8, cooldown: 14, physical_damage: 18, projectile_damage: 15, attack_speed: 6}, _,
              _} = Rules.passives(input)

      assert SmallPassives.combat_stat(input.passives["57039"], true, "base_cooldown_speed_+%", 5) == 7
      assert SmallPassives.combat_stat(input.passives["57039"], true, "unreviewed", 5) == 5
      assert SmallPassives.combat_stat(input.passives["5191"], true, "base_cooldown_speed_+%", 5) == 5

      for alt <- [
            sample(tree, gear, "Warrior1", @sockets),
            %{input | ascendancy: "Warrior2"},
            put_in(input.passives["30115"].source["stats"]["small_passives_effect_+%"], 49),
            put_in(input.passives["30115"].source, nil)
          ] do
        refute SmallPassives.active?(alt)

        assert {%{str: 5, cooldown: 10, physical_damage: 12, projectile_damage: 10, attack_speed: 6}, _, _} =
                 Rules.passives(alt)
      end
    end
  end

  test "the class start uses its reviewed text even without a raw stat source" do
    v = hd(Trees.versions())
    {:ok, tree} = Trees.fetch(v.revision)
    {:ok, gear} = Gear.fetch(Gear.latest()[Yap.GameData.patch(v.version)])
    input = sample(tree, gear, "Warrior1", @branch ++ ["3936"])
    assert %{small: true, source: nil} = input.passives["3936"]
    assert %{melee_damage: 15} = Rules.contributions(input.passives["3936"], input)
    setup = %{direction: %{enabler: "30115"}, goal: %{weights: %{melee_damage: 10}}}
    assert {:ok, [_]} = Yap.Explore.CharacterPlan.Enablers.verify(setup, input, [], %{blockers: %{}})
  end

  test "Hulking Form earns no credit for a blocked goal" do
    v = hd(Trees.versions())
    {:ok, tree} = Trees.fetch(v.revision)
    {:ok, gear} = Gear.fetch(Gear.latest()[Yap.GameData.patch(v.version)])
    input = sample(tree, gear, "Warrior1", @branch ++ ~w(32314 6792 18684))
    {stats, _, _} = Rules.passives(input)
    assert stats.physical_damage == 18
    report = %{blockers: Rules.blockers(stats)}
    setup = %{direction: %{enabler: "30115"}, goal: %{weights: %{physical_damage: 10}}}
    assert {:error, :source} = Yap.Explore.CharacterPlan.Enablers.verify(setup, input, [], report)
  end

  test "pinning, retaining and refunding the amplifier reprice the same candidates without double credit" do
    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      {:ok, gear} = Gear.fetch(Gear.latest()[Yap.GameData.patch(v.version)])
      state = Plan.new(tree, "Warrior", false) |> Map.put("ascendancy", "Warrior1")
      branch = Map.new(@branch, &{&1, true})

      goal = %Objective{
        ascendancy: "Warrior1",
        level: 90,
        campaign: 24,
        ascendancy_points: 8,
        kind: :tree,
        weights: %{physical_damage: 5, projectile_damage: 5}
      }

      candidate = %{"6792" => true, "32314" => true}
      base = %{projectile_damage: 10, physical_damage: 12}
      improved = %{projectile_damage: 15, physical_damage: 18}
      assert {:ok, fresh} = Routes.prepare(tree, "Warrior", state, goal)
      assert Priorities.totals(Priorities.prepare(tree, gear, fresh), candidate) == base
      assert {:ok, pinned} = Routes.prepare(tree, "Warrior", state, %{goal | pins: %{"30115" => true}})
      assert Priorities.totals(Priorities.prepare(tree, gear, pinned), Map.merge(branch, candidate)) == improved
      assert {:ok, retained} = Routes.prepare(tree, "Warrior", %{state | "allocated" => branch}, goal)
      profile = Priorities.prepare(tree, gear, retained)
      assert Priorities.totals(profile, Map.merge(branch, candidate)) == improved
      excluded = %{goal | excluded: MapSet.new(["30115"])}
      assert {:ok, refunded} = Routes.prepare(tree, "Warrior", %{state | "allocated" => branch}, excluded)
      assert Priorities.totals(Priorities.prepare(tree, gear, refunded), candidate) == base
    end
  end
end
