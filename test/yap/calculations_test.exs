defmodule Yap.CalculationsTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Gems.Scaling

  setup do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    patch = Gems.patch(tree.version)
    %{tree: tree, gear: Gear.latest()[patch], gems: Gems.latest()[patch]}
  end

  defp ranger(tree) do
    Plan.new(tree, "Ranger", false)
    |> Map.put("ascendancy", "Ranger3")
    |> Map.put("allocated", %{"12183" => true, "16433" => "12795", "4739" => true, "22419" => "int"})
    |> Map.put("sets", %{"1" => %{"18407" => "dex"}, "2" => %{"18407" => "str"}})
  end

  test "uses the selected character, weapon set, child and linked skills, without private prose", context do
    plan =
      ranger(context.tree)
      |> Map.merge(%{
        "notes" => "private strategy",
        "name" => "private draft",
        "gem_revision" => context.gems,
        "skills" => [
          %{"id" => "SkillGemSpark", "set" => "1", "supports" => ["SupportGemArcaneTempo"]},
          %{"id" => "SkillGemArc", "set" => "2", "supports" => []}
        ],
        "milestones" => [
          %{"title" => "Intro", "allocated" => %{}, "ascendancy" => nil, "notes" => "private strategy"}
        ]
      })

    assert {:ok, first} = Calculations.prepare(plan, context.gear)
    assert first.tree_revision == context.tree.revision
    assert first.gear_revision == context.gear
    assert first.gem_revision == context.gems
    assert first.attributes == context.tree.classes["Ranger"]["base"]
    assert first.passives["4739"].source["stats"] == %{"spell_damage_+%" => 10}
    assert first.passives["16433"].choice.source["skill_points"] == 4
    assert first.passives["22419"].choice.source == %{attribute: "int", amount: 5}
    assert first.passives["18407"].choice.source.attribute == "dex"
    assert first.unresolved == []
    assert [%{id: spark, supports: [support]}] = first.skills
    assert spark == "Metadata/Items/Gems/SkillGemSpark"
    assert support == "Metadata/Items/Gems/SupportGemArcaneTempo"
    assert map_size(first.scaling) == 2
    assert [%{"id" => "SparkPlayer", "per_level" => levels, "stat_sets" => [_ | _]}] = first.scaling[spark]["effects"]
    assert levels["1"]["costs"]["Mana"] == 5
    assert first.scaling[support]["weights"]
    refute Map.has_key?(first, :notes)
    refute Map.has_key?(first, :plan)
    refute Map.has_key?(first, :name)
    assert_raise Protocol.UndefinedError, fn -> Jason.encode!(first) end

    assert {:ok, second} = Calculations.prepare(plan, context.gear, weapon_set: "2")
    assert second.passives["18407"].choice.source.attribute == "str"
    assert [%{id: "Metadata/Items/Gems/SkillGemArc", supports: []}] = second.skills
    assert map_size(second.scaling) == 1

    assert {:ok, prior} = Calculations.prepare(plan, context.gear, milestone: 0)
    assert prior.passives == %{}
    assert prior.skills == []
    assert prior.scaling == %{}
    assert prior.ascendancy == nil
  end

  test "a replacement never inherits the original numeric bonuses", %{tree: tree, gear: gear} do
    plan =
      Plan.new(tree, "Witch", false)
      |> Map.merge(%{"ascendancy" => "Witch3b", "allocated" => %{"4739" => true, "2995" => true}})

    assert {:ok, input} = Calculations.prepare(plan, gear)
    assert input.passives["4739"].id == "spell_and_minion_damage1"
    assert input.passives["2995"].id == "AscendancyAltWitch3Small8"
    assert is_nil(input.passives["4739"].source)
    assert input.passives["2995"].source["from_hash"] == "2995"
    assert input.passives["2995"].source["id"] == "AscendancyAltWitch3Small8"
    assert input.unresolved == [{:passive, "4739"}]

    assert {:ok, lich} = Calculations.prepare(%{plan | "ascendancy" => "Witch3"}, gear)
    assert lich.passives["2995"].id == "AscendancyWitch3Small8"
    assert lich.passives["2995"].source["stats"]["energy_shield_+%_if_consumed_power_charge_recently"] == 30
  end

  test "passive grants have their own scaling even without a socketed gem", %{tree: tree, gear: gear} do
    plan =
      Plan.new(tree, "Sorceress", false)
      |> Map.merge(%{"ascendancy" => "Sorceress2", "allocated" => %{"1579" => true, "3605" => true}})

    assert {:ok, input} = Calculations.prepare(plan, gear)
    grant = "Metadata/Items/Gem/SkillGemAscendancyTimeSnap"
    assert input.skills == []
    assert [%{"id" => "TimeSnapPlayer"}] = input.scaling[grant]["effects"]
    assert [^grant] = input.granted_skills
    assert input.unresolved == []
    rev = input.gear["repoe_revision"]
    Repo.delete_all(from s in "gem_scaling", where: s.revision == ^rev and s.gem == ^grant)
    assert {:ok, incomplete} = Calculations.prepare(plan, gear)
    assert {:skill, grant} in incomplete.unresolved
  end

  test "private active effects keep weapon restrictions and stat conversions", %{gems: revision} do
    leap = "Metadata/Items/Gems/SkillGemLeapSlam"
    assert [%{"active_skill" => active}] = Scaling.fetch(revision, [leap])[leap]["effects"]
    assert active["stat_conversions"]["leap_slam_attack_speed_+%"] == "attack_speed_+%"
    assert active["weapon_restrictions"] == ["One Hand Mace", "Two Hand Mace"]
  end

  test "checks Wisdom choices separately from unresolved variant effects", %{tree: tree, gear: gear} do
    plan = ranger(tree)
    wisdom = Map.merge(plan["allocated"], %{"36676" => true, "46454" => true, "22419" => "damage"})
    assert {:ok, input} = Calculations.prepare(%{plan | "allocated" => wisdom}, gear)
    assert input.passives["22419"].choice.text == ["5% increased Damage"]
    assert input.unresolved == []
    assert Calculations.evaluate(input).totals.generic_damage == 5

    variant =
      Plan.new(tree, "Ranger", false)
      |> Map.merge(%{"ascendancy" => "Ranger1", "allocated" => %{"61461" => true, "42416" => "59542"}})

    assert {:ok, input} = Calculations.prepare(variant, gear)
    assert input.passives["42416"].choice.id == "59542"
    assert hd(input.passives["42416"].choice.text) =~ "20%"
    assert {:passive, "42416"} in input.unresolved
  end

  test "rejects mismatched pins, forged allocations and invalid states before scheduling", %{tree: tree, gear: gear} do
    plan = ranger(tree)
    assert {:error, :invalid} = Calculations.prepare(plan, Gear.latest()["1.0.0"])
    assert {:error, :invalid} = Calculations.prepare(plan, String.duplicate("0", 64))
    assert {:error, :invalid} = Calculations.prepare(plan, gear, milestone: -1)
    assert {:error, :invalid} = Calculations.prepare(plan, gear, milestone: 0)
    assert {:error, :invalid} = Calculations.prepare(plan, gear, weapon_set: "3")
    assert {:error, :invalid} = Calculations.prepare(put_in(plan, ["allocated", "4739"], 1000), gear)
    assert {:error, :invalid} = Calculations.prepare(%{plan | "revision" => nil}, gear)
  end

  test "a failed background fit preserves the other results and their order" do
    outcomes =
      Calculations.survey([1, 2, 3], fn
        2 -> raise "invalid setup"
        n -> Calculations.compare([n, n + 1], &(&1 * 2))
      end)

    assert Enum.to_list(outcomes) == [
             {:ok, [ok: 2, ok: 4]},
             {:error, :calculation_failed},
             {:ok, [ok: 6, ok: 8]}
           ]
  end

  test "stopping a search also stops its background fits" do
    caller = self()

    {search, monitor} =
      spawn_monitor(fn ->
        [1]
        |> Calculations.survey(fn _ ->
          send(caller, {:started, self()})

          receive do
            :release -> :ok
          after
            10_000 -> :expired
          end
        end)
        |> Stream.run()
      end)

    assert_receive {:started, worker}, 2_000
    task = Process.monitor(worker)
    Process.exit(search, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^search, :killed}, 2_000
    assert_receive {:DOWN, ^task, :process, ^worker, _}, 2_000
  end

  @tag capture_log: true
  test "parallel candidates share the pin, preserve order and isolate failures", %{tree: tree, gear: gear} do
    assert {:ok, input} = Calculations.prepare(ranger(tree), gear)
    caller = self()

    results =
      Calculations.compare(input, [1, 2, 3], fn
        _, 2 ->
          raise "invalid scenario"

        data, n ->
          send(caller, {:worker, n, self(), data.gear_revision})
          {:ok, item} = Gear.item(data.gear, {:unique, "214"})
          {n, item["name"]}
      end)

    assert results == [{:ok, {1, "Widowhail"}}, {:error, :calculation_failed}, {:ok, {3, "Widowhail"}}]
    assert_received {:worker, 1, first, ^gear}
    assert_received {:worker, 3, second, ^gear}
    assert first != second and first != caller and second != caller
  end

  test "scaling is private and independent of picker data" do
    for revision <- Map.values(Gems.latest()) do
      {:ok, %{"gems" => gems}} = Gems.fetch(revision)
      ids = Enum.map(gems, fn {_, gem} -> gem["id"] end)
      scaling = Scaling.fetch(revision, ids)
      assert map_size(scaling) == map_size(gems)
      assert MapSet.new(Map.keys(scaling)) == MapSet.new(ids)
      decoded = revision |> Gems.asset() |> :zlib.gunzip() |> JSON.decode!()
      refute Map.has_key?(decoded, "scaling")
      refute Map.has_key?(decoded["gems"]["SkillGemSpark"], "per_level")
    end

    assert_raise ArgumentError, fn ->
      gem = %{"base_item" => %{"id" => "a"}, "grants_skills" => ["skill"], "requirement_weights" => %{}}
      invalid = %{"per_level" => nil, "stat_sets" => [], "stats" => %{}, "static" => %{}}
      Scaling.extract!(%{"a" => gem}, %{"skill" => invalid})
    end
  end
end
