defmodule Yap.ExploreFixtures do
  alias Yap.{Builds, Explore, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.Objective

  @tree "1a72b08b75823aae3110523a81f164a99511e7e7"
  @path ~w(10364 17248 22050 24165 25557 30555 32984 33387 33755 39105 41029 4203 42596 4328 46034 49046 53960 55342 8569)
  @dagger "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger1"
  @ring "base:Metadata/Items/Rings/FourRingLake2"

  def dagger, do: @dagger

  def measured_dagger(ranges) do
    damage = for {type, {low, high}} <- ranges, into: %{}, do: {to_string(type), %{"min" => low, "max" => high}}
    Map.put(item(@dagger), "damage", damage)
  end

  def assassin(revision) do
    {:ok, tree} = Trees.fetch(revision)

    Map.merge(Plan.new(tree, "Shadow", false), %{
      "ascendancy" => "Shadow1",
      "gem_revision" => Gems.latest()[Gems.patch(tree.version)],
      "skills" => shadow([])["skills"]
    })
  end

  def ring, do: @ring
  def item(id, rolls \\ %{}), do: %{"item" => id, "rolls" => rolls}

  # 24 ordinary points including Trusted Kinship next to Easy Going,
  # plus two Spirit Walker points ending in The Natural Order.
  def spirit_walker(revision \\ @tree) do
    {:ok, tree} = Trees.fetch(revision)

    travel =
      Map.new(~w(1140 11825 15507 21280 2582 27500 27705 28050 34015 35901 48116 48401 54984 61312 63888), &{&1, "dex"})

    nodes = Map.new(~w(10315 13828 27048 28475 31129 39495 39887 41861 45228 47375 63618), &{&1, true})

    Plan.new(tree, "Huntress", false)
    |> Map.merge(%{
      "ascendancy" => "Huntress2",
      "allocated" => Map.merge(nodes, travel),
      "gem_revision" => Gems.latest()[Gems.patch(tree.version)],
      "skills" => [
        %{"id" => "SkillGemWolfPack", "set" => "all", "supports" => []},
        %{"id" => "SkillGemTameBeast", "set" => "1", "supports" => []}
      ]
    })
  end

  def shadow(keys \\ @path) do
    {:ok, tree} = Trees.fetch(@tree)
    nodes = Map.new(keys, fn key -> {key, if(tree.nodes[key]["isGenericAttribute"], do: "dex", else: true)} end)

    Plan.new(tree, "Shadow", false)
    |> Map.merge(%{
      "ascendancy" => "Shadow1",
      "allocated" => nodes,
      "gem_revision" => Gems.latest()["1.0.1"],
      "skills" => [%{"id" => "SkillGemViperStrike", "set" => "all", "supports" => ["SupportGemDeadlyPoisonTwo"]}]
    })
  end

  # Resolve the reference by game identity, rather than assuming a socket
  # number or translated passive name belongs to the same skill next patch.
  def poison_goal(tree, state, style) when style in [:lethal, :stacking] do
    branch = Objective.branch(tree.classes["Shadow"], "Shadow1")
    ids = Map.new(tree.nodes, fn {key, node} -> {node["id"], key} end)
    lethal = ids["AscendancyShadow1Notable3"]

    {targets, avoid} =
      case style do
        :lethal -> {[lethal, ids["shadow_poison2_"], ids["poison18"]], []}
        :stacking -> {[ids["AscendancyShadow1Small3"], ids["poison18"], ids["poison30"]], [lethal]}
      end

    if branch["name"] == "Assassin" and not Enum.member?(targets ++ avoid, nil) do
      goal = %Objective{ascendancy: branch["id"], pins: Map.new(targets, &{&1, true}), excluded: MapSet.new(avoid)}
      if Objective.validate(tree, "Shadow", state, goal) == :ok, do: goal
    end
  end

  # Entwined Realities and a connected Scarred Faith keystone. The extra
  # ordinary purchases can use its radius without a physical path.
  def entwined(extra \\ []) do
    travel = Map.new(~w(28002 32194 37629 45923 48305 52319 55933), &{&1, "int"})
    passives = Map.new(~w(5571 11335 32905 47190 49547 50084) ++ extra, &{&1, true})
    %{"ascendancy" => "Druid1", "allocated" => Map.merge(travel, passives)}
  end

  def workspace(scope, plan \\ shadow()) do
    {:ok, 1} = Builds.save(scope, plan)
    {:ok, ws} = Explore.open(scope, plan["id"])
    ws
  end
end
