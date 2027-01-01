defmodule Yap.InteractionFixtures do
  @moduledoc """
  Prepare equipment and skill rows from the pinned export. Tests can vary
  individual passive effects here. Character planning tests check full paths.
  """
  alias Yap.{Calculations, Gear, Gems, Trees}
  alias Yap.Calculations.{Interactions, Passives}
  alias Yap.Gems.Scaling
  import Yap.ExploreFixtures, only: [assassin: 1, item: 1, shadow: 1]

  def row(id, supports \\ []), do: %{"id" => id, "set" => "all", "supports" => supports}

  def prepare(rows, slots, keys \\ [], opts \\ []) do
    base =
      case opts[:revision] do
        nil -> shadow([])
        revision -> assassin(revision)
      end

    plan =
      case rows do
        [] -> Map.drop(base, ~w(skills gem_revision))
        rows -> Map.put(base, "skills", rows)
      end

    level = Keyword.get(opts, :level, 90)
    {:ok, tree} = Trees.fetch(plan["revision"])
    equip = %{level: level, items: slots}
    gear = Gear.latest()[Gems.patch(tree.version)]
    set = Keyword.get(opts, :weapon_set, "1")
    {:ok, input} = Calculations.prepare(plan, gear, equipment: equip, weapon_set: set, viper_level: 20)
    {nodes, _} = Passives.resolve(tree, input.gear, tree.classes["Shadow"], "Shadow1", Map.new(keys, &{&1, true}))
    ids = Passives.granted_skills(nodes)
    data = Scaling.fetch(input.scaling_revision, ids)
    %{input | passives: nodes, granted_skills: ids, scaling: Map.merge(input.scaling, data)}
  end

  def run(input, scenario \\ :packs, params \\ %{}, opts \\ []) do
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    rows = for s <- input.skills, do: row(Path.basename(s.id), Enum.map(s.supports, &Path.basename/1))
    settings = [scenario: scenario, params: params] ++ opts
    Interactions.project(input, Calculations.evaluate(input), rows, gems, settings)
  end

  def measured_weapon(key, types) do
    damage = Map.new(types, &{&1, %{"min" => 1, "max" => 10}})
    Map.put(item(key), "damage", damage)
  end

  # Vary just the skill, link or equipment being checked. Keep the
  # weapon's requirements independent of a particular route.
  def equipped(rows, slots, keys \\ [], opts \\ []) do
    input = prepare(rows, slots, keys, opts)
    %{input | attributes: %{"str" => 200, "dex" => 200, "int" => 200}}
  end
end
