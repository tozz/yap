defmodule Yap.ExploreFixtures do
  alias Yap.{Builds, Explore, Gems, Trees}
  alias Yap.Builds.Plan

  @tree "1a72b08b75823aae3110523a81f164a99511e7e7"
  @path ~w(10364 17248 22050 24165 25557 30555 32984 33387 33755 39105 41029 4203 42596 4328 46034 49046 53960 55342 8569)
  @dagger "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger1"
  @ring "base:Metadata/Items/Rings/FourRingLake2"

  def dagger, do: @dagger
  def ring, do: @ring
  def item(id, rolls \\ %{}), do: %{"item" => id, "rolls" => rolls}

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
