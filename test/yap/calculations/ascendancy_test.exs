defmodule Yap.Calculations.AscendancyTest do
  use Yap.DataCase, async: false

  alias Yap.{Calculations, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Objective, Priorities, Routes}
  alias Yap.Calculations.Ascendancy.{Bonuses, Selection, Variants}
  alias Yap.Calculations.Mechanics.Release

  defp blank(tree, class, asc) do
    {revision, _} = Release.available_pair(tree)
    plan = Map.put(Plan.new(tree, class, false), "ascendancy", asc)
    {:ok, input} = Calculations.prepare(plan, revision)
    goal = %Objective{ascendancy: asc, kind: :tree, weights: %{life_percent: 5}, ascendancy_points: 8}
    {:ok, request} = Routes.prepare(tree, class, plan, goal)
    {input, request, Selection.entries(tree, request, input.gear)}
  end

  test "every installed branch spends the selected allowance independently of ordinary points" do
    for v <- Trees.versions(), v.version in ["1.0.0c", "1.0.1"] do
      {:ok, tree} = Trees.fetch(v.revision)

      for {class, character} <- tree.classes, %{"id" => asc} <- character["ascendancies"] do
        {input, base, entries} = blank(tree, class, asc)
        profile = Priorities.prepare(tree, input.gear, base)

        for budget <- 0..8 do
          goal = %{base.goal | ascendancy_points: budget}
          {:ok, request} = Routes.prepare(tree, class, base.state, goal)
          request = Selection.plan(tree, request, input, :packs, entries)
          nodes = Selection.spend(tree, request, profile, %{})
          assert {:ok, route} = Routes.finish(tree, request, :complete, nodes)
          assert route.budget.ascendancy == budget, inspect({v.version, asc, budget, nodes})
          assert route.budget.passive == 0
          assert Map.take(nodes, ~w(17058 42017 58574 22050 9988)) == %{}
          assert Selection.spend(tree, request, profile, nodes) == nodes
        end
      end
    end
  end

  defp sample(tree, class, asc, gems, points \\ 8, options \\ []) do
    {revision, gem_revision} = Release.available_pair(tree)
    rows = for id <- gems, do: %{"id" => id, "set" => "all", "supports" => get_in(options, [:supports, id]) || []}
    plan = Map.put(Plan.new(tree, class, false), "ascendancy", asc)
    plan = if rows == [], do: plan, else: Map.merge(plan, %{"skills" => rows, "gem_revision" => gem_revision})
    equipment = %{items: options[:items] || %{}, level: 90}
    {:ok, input} = Calculations.prepare(plan, revision, equipment: equipment)

    goal = %Objective{
      ascendancy: asc,
      kind: :tree,
      weights: %{life_percent: 8},
      ascendancy_points: points,
      pins: options[:pins] || %{}
    }

    {:ok, request} = Routes.prepare(tree, class, plan, goal)
    request = Selection.plan(tree, request, input, :packs, Selection.entries(tree, request, input.gear))
    {:ok, route} = Routes.generate(tree, request, :fresh)
    nodes = Selection.spend(tree, request, Priorities.prepare(tree, input.gear, request), route.tree["allocated"])
    assert {:ok, result} = Routes.finish(tree, request, :complete, nodes)
    assert result.budget.ascendancy == points
    {nodes, Selection.explain(request, nodes), request.selection.fresh, input}
  end

  test "a real spell does not hide a weighted Life path behind the free Blood Mage entrance" do
    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      {nodes, _, _, _} = sample(tree, "Witch", "Witch2", ["SkillGemArc"], 2)
      assert Map.keys(nodes) |> Enum.sort() == ~w(3165 56162 8415)
    end
  end

  test "the last point avoids bonuses that a required keystone disables" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)

    for {class, asc, pin, unusable} <- [
          {"Warrior", "Warrior1", "33369", "51690"},
          {"Mercenary", "Mercenary1", "14793", "29162"}
        ] do
      {nodes, _, _, _} = sample(tree, class, asc, [], 1, pins: %{pin => true})
      assert nodes[pin]
      refute nodes[unusable]
    end
  end

  test "pinned restrictions leave other benefits and conditional branches available" do
    for v <- Trees.versions(),
        {:ok, tree} = Trees.fetch(v.revision),
        {class, asc, pin, choice, text} <- [
          {"Druid", "Druid2", "14793", "62523", "damaging hit"},
          {"Huntress", "Huntress3", "56349", "62804", "immunity"},
          {"Monk", "Monk3", "14793", "50098", "Flames of Chayula"},
          {"Sorceress", "Sorceress3", "57513", "34207", "Ruzhan"},
          {"Warrior", "Warrior3", "14793", "22541", "melee attack"},
          {"Witch", "Witch1", "14793", "17754", "Infernal Hound"},
          {"Witch", "Witch3b", "18684", "23352", "no explosion damage"}
        ] do
      {nodes, guidance, _, _} = sample(tree, class, asc, [], 8, pins: %{pin => true})
      assert nodes[pin]
      assert nodes[choice]
      assert Enum.any?(guidance, &(&1.key == choice and &1.rank == 0 and &1.reason =~ text)), inspect(guidance)
    end
  end

  test "Lucid Dreaming requires the reviewed Flame provider and a choice that helps the active skill" do
    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      {nodes, guidance, _, input} = sample(tree, "Monk", "Monk3", ["SkillGemSpark"])
      assert nodes["50098"]
      assert nodes["52395"] == "664"
      assert Enum.any?(guidance, &(&1.key == "52395" and &1.reason =~ "Purple Flames"))

      {fire, _, _, _} = sample(tree, "Monk", "Monk3", ["SkillGemFireball"], 8, pins: %{"18684" => true})
      assert fire["52395"] == "56331"
      {pinned, _, _, _} = sample(tree, "Monk", "Monk3", ["SkillGemSpark"], 8, pins: %{"52395" => "26283"})
      assert pinned["52395"] == "26283"

      bad = put_in(input.gear["passives"]["52395"]["stats"]["remnant_effect_+%"], 0)
      assert Variants.reviewed(tree, bad.gear, "52395") == :drift
    end
  end

  test "a free grant can still be selected with no Spirit or Energy Shield" do
    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)

      {nodes, _, choices, _} =
        sample(tree, "Sorceress", "Sorceress3", ["SkillGemSpark"], 8, pins: %{"14793" => true, "57513" => true})

      for key <- ~w(34207 32705 13289) do
        assert nodes[key]
        assert choices[key].rank > 0
      end

      refute nodes["46091"]
    end
  end

  test "no Spirit does not prevent Align Fate from working with a cast of Spark" do
    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)

      {_, guidance, _, _} =
        sample(tree, "Druid", "Druid1", ["SkillGemSpark"], 8, pins: %{"14793" => true, "37782" => true})

      assert Enum.any?(guidance, &(&1.key == "37782" and &1.rank > 0))
    end
  end

  test "an Invoker can still reach elemental damage with fire-only and no critical hits" do
    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)

      {_, _, choices, _} = sample(tree, "Monk", "Monk2", [], 8, pins: %{"18684" => true})
      assert %{rank: 0, reason: "Critical hits" <> _} = choices["63713"]
      {_, with_hits, _, _} = sample(tree, "Monk", "Monk2", ["SkillGemSpark"], 8, pins: %{"18684" => true})
      assert Enum.any?(with_hits, &(&1.key == "63713" and &1.rank > 0))

      links = %{"SkillGemSpark" => ["SupportGemControlledDestruction"]}
      {_, _, linked, _} = sample(tree, "Monk", "Monk2", ["SkillGemSpark"], 8, supports: links)
      assert linked["63713"].rank == 0
      {_, _, other, _} = sample(tree, "Monk", "Monk2", ~w(SkillGemSpark SkillGemFrostbolt), 8, supports: links)
      assert other["63713"].rank > 0

      {nodes, guidance, _, _} =
        sample(tree, "Monk", "Monk2", ["SkillGemSpark"], 8, pins: %{"18684" => true, "44017" => true})

      assert nodes["55611"] || nodes["29133"]
      refute nodes["44357"] || nodes["63713"]
      assert Enum.any?(guidance, &(&1.key in ["7621", "23587"] and &1.rank == 0 and &1.reason =~ "Avatar of Fire"))
    end
  end

  test "Tailwind starts on a skill use even without a hit and cannot be sustained by a reservation alone" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)

    for gem <- ~w(SkillGemDespair SkillGemClusterTrap SkillGemShockwaveTotem) do
      {nodes, _, choices, _} = sample(tree, "Ranger", "Ranger1", [gem])
      assert nodes["30"]
      assert choices["30"].rank > 0
    end

    for gem <- ~w(SkillGemHeraldOfThunder SkillGemWolfPack SkillGemHexblast) do
      {_, _, choices, _} = sample(tree, "Ranger", "Ranger1", [gem])
      assert choices["30"].rank == 0
    end
  end

  test "Constant Gale improves Mana regeneration for noncasters unless the character has no Mana" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    {nodes, _, choices, _} = sample(tree, "Sorceress", "Sorceress1", ["SkillGemRollingSlam"])
    assert nodes["8867"]
    assert choices["8867"].rank > 0
    assert choices["8867"].reason =~ "Mana"

    for {skill, benefits} <- [{"SkillGemRollingSlam", false}, {"SkillGemSpark", true}] do
      {_, _, choices, _} = sample(tree, "Sorceress", "Sorceress1", [skill], 8, pins: %{"51749" => true})
      assert choices["8867"].rank > 0 == benefits
    end
  end

  test "a conditional purchase carries its trigger even with no active interaction" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    {nodes, guidance, _, _} = sample(tree, "Witch", "Witch3", [])
    assert nodes["23352"]
    assert Enum.any?(guidance, &(&1.key == "23352" and &1.rank == 0 and &1.reason =~ "kills"))
  end

  test "both Lich variants can use a self-cast curse beyond their distinct kill effects" do
    for v <- Trees.versions(), v.version in ["1.0.0c", "1.0.1"], asc <- ~w(Witch3 Witch3b) do
      {:ok, tree} = Trees.fetch(v.revision)
      {nodes, _, choices, _} = sample(tree, "Witch", asc, ["SkillGemDespair"])
      assert nodes["23352"] and nodes["59"]
      assert choices["59"].rank > 0
      {_, _, choices, _} = sample(tree, "Witch", asc, ["SkillGemSpark"])
      refute Map.has_key?(choices, "59")

      {_, _, choices, _} =
        sample(tree, "Witch", asc, ["SkillGemDespair"], 8,
          supports: %{"SkillGemDespair" => ["SupportGemDoedresUndoing"]}
        )

      refute Map.has_key?(choices, "59")
    end
  end

  test "projectile count, projectile hits and dodge requirements are checked independently" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)

    for gem <- ~w(SkillGemLightningRod SkillGemRainOfArrows) do
      {nodes, _, choices, _} = sample(tree, "Ranger", "Ranger1", [gem])
      assert nodes["12033"]
      assert choices["12033"].rank > 0
      assert choices["42416"].rank == 0
    end

    {_, _, spell, _} = sample(tree, "Ranger", "Ranger1", ["SkillGemSpark"])
    assert spell["12033"].rank > 0
    {_, _, fixed, _} = sample(tree, "Ranger", "Ranger1", ["SkillGemExplosiveSpear"])
    refute fixed["12033"]

    for skill <- ~w(SkillGemLightningSpear SkillGemSpark) do
      {_, _, dodge, _} = sample(tree, "Huntress", "Huntress2", [skill])
      assert dodge["46070"].rank > 0
      {_, _, blink, _} = sample(tree, "Huntress", "Huntress2", [skill, "SkillGemBlink"])
      refute blink["46070"]
    end
  end

  test "the fired crossbow shot determines projectile bonuses on its own set" do
    crossbow = Yap.ExploreFixtures.item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")

    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)

      for {gem, count, hit} <- [
            {"SkillGemExplosiveShot", true, true},
            {"SkillGemHailstormRounds", true, false},
            {"SkillGemSiegeCascade", false, false}
          ] do
        {_, _, choices, _} = sample(tree, "Ranger", "Ranger1", [gem], 8, items: %{"main1" => crossbow})
        assert match?(%{rank: n} when n > 0, choices["12033"]) == count, gem
        assert match?(%{rank: n} when n > 0, choices["42416"]) == hit, gem
      end
    end
  end

  test "a physical hit or slam must come from the player and match the actual selected variant" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)

    for {gem, option} <- [{"SkillGemLightningRod", "49529"}, {"SkillGemSkeletalSniper", "19496"}] do
      {nodes, _, choices, _} = sample(tree, "Duelist", "Duelist1", [gem], 8, pins: %{"30726" => option})
      assert nodes["30726"] == option
      assert choices["30726"].rank == 0
    end
  end

  test "a later Spirit cost also disables a follow-up that depends on the grant" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    {revision, gems} = Release.available_pair(tree)
    {nodes, _, _, _} = sample(tree, "Witch", "Witch1", ["SkillGemSpark"], 8, pins: %{"14793" => true})

    plan =
      Map.merge(Plan.new(tree, "Witch", false), %{
        "ascendancy" => "Witch1",
        "skills" => [%{"id" => "SkillGemSpark", "set" => "all", "supports" => []}],
        "gem_revision" => gems,
        "allocated" => nodes
      })

    {:ok, input} = Calculations.prepare(plan, revision)
    grant = input.passives["17754"].source["granted_skill"]
    [primary | _] = input.scaling[grant]["effects"]
    refute Calculations.Grants.reserves_spirit?(primary)

    status = fn input ->
      Map.new(Calculations.Ascendancy.Effects.allocated(tree, input, :packs), &{&1.key, &1.verified})
    end

    assert %{"17754" => true, "10694" => true} = status.(input)

    changed = put_in(primary["per_level"]["40"]["reservations"], %{"spirit" => 20})
    assert Calculations.Grants.reserves_spirit?(changed)
    input = put_in(input.scaling[grant]["effects"], [changed])
    assert %{base: 20, unknown: []} = Calculations.Synergies.Links.cost([], %{}, input)
    assert %{"17754" => false, "10694" => false} = status.(input)

    variable = put_in(changed["per_level"]["39"]["reservations"], %{"spirit" => 10})
    input = put_in(input.scaling[grant]["effects"], [variable])
    assert %{base: 0, unknown: ["Summon Infernal Hound"]} = Calculations.Synergies.Links.cost([], %{}, input)
    assert %{"17754" => false, "10694" => false} = status.(input)
  end

  test "an allocated grant must still work with the weapon on the final tree" do
    for v <- Trees.versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      {revision, gems} = Release.available_pair(tree)
      row = %{"id" => "SkillGemLunarAssault", "set" => "all", "supports" => []}

      plan =
        Map.merge(Plan.new(tree, "Warrior", false), %{
          "ascendancy" => "Warrior3",
          "skills" => [row],
          "gem_revision" => gems,
          "allocated" => %{"47236" => true, "60298" => true}
        })

      item = Yap.ExploreFixtures.item("base:Metadata/Items/Weapons/TwoHandWeapons/Talismans/Talisman5")
      equipment = %{items: %{"main1" => item}, level: 90}
      assert {:ok, input} = Calculations.prepare(plan, revision, equipment: equipment)
      assert [%{key: "60298", verified: false}] = Yap.Calculations.Ascendancy.Effects.allocated(tree, input, :packs)
    end
  end

  test "supplemental effects require exact text, approved metadata and a beneficial sign" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    {_, request, entries} = blank(tree, "Duelist", "Duelist2")
    key = "62406"
    assert Bonuses.additional(tree, request, entries)[key]

    for changed <- [
          put_in(entries[key].source["stats"]["skill_glory_gain_per_2_seconds"], -1),
          put_in(entries[key].source["weapon_set_points"], 1),
          put_in(entries[key].source["buff_definitions"], ["extra"]),
          put_in(entries[key].source, nil),
          update_in(entries[key].text, &["Unreviewed drawback" | &1])
        ] do
      refute Bonuses.additional(tree, request, changed)[key]
    end
  end

  test "the Knight can choose between encounter bonuses without treating a changed variant as safe" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    {input, request, _} = blank(tree, "Duelist", "Duelist2")
    use = %{active: true, boss: false}
    packs = Variants.propose(tree, request, input.gear, use, %{})
    boss = Variants.propose(tree, request, input.gear, %{use | boss: true}, %{})
    assert packs["52121"].value == "996"
    assert boss["52121"].value == "48839"
    refute Variants.propose(tree, %{request | required: %{"52121" => "48839"}}, input.gear, use, %{})["52121"]
    held = Map.put(input.gear, :review, %{allocation: MapSet.new(["996"]), passives: MapSet.new()})
    refute Variants.propose(tree, request, held, use, %{})["52121"]

    changed =
      update_in(tree.choices["options"]["52121"], fn options ->
        Enum.map(options, &Map.put(&1, "stats", ["Unknown"]))
      end)

    refute Variants.propose(changed, request, input.gear, use, %{})["52121"]
  end
end
