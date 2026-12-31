defmodule Yap.Calculations.Mechanics.Checkpoints do
  @moduledoc """
  Account-independent smoke checks for the discovery benchmarks.
  Use only surviving effects. These check the mechanical prerequisites
  after sync. Actual equipment, paths, costs and playability are tested
  independently by generating characters against the bundled releases.
  """
  alias Yap.Calculations.Mechanics.{Index, Knowledge}
  alias Yap.Calculations.Objective

  @checks [
    {:blood_mage, "Witch", "Witch2", [:suppress_regeneration, :witchtoad, :doom_blast]},
    {:assassin, "Shadow", "Shadow1", [:eclipse, :extra_knives, :darkness_on_stealth]},
    {:ritualist, "Huntress", "Huntress3", [:illusion]},
    {:squire, "Duelist", "Duelist2", [:linked_fire, :companion_strength]},
    {:titan, "Warrior", "Warrior1", [:aftershock_chance, :ground_eruption]},
    {:companions, "Huntress", "Huntress2",
     [
       :distinct_companions,
       :wolf_companion,
       :rhoa_companion,
       :tamed_companion,
       :companion_weapon_damage,
       :ignore_main_strength,
       :oversized_weapons,
       :oversized_main_hand
     ]}
  ]

  def run(tree, knowledge) do
    common =
      for %{source: {type, _}} = f <- Knowledge.interactions(knowledge),
          type in [:unique, :skill, :support],
          :recommend in f.capabilities,
          do: f

    for {name, class, branch, goals} <- @checks, into: %{} do
      index = Index.new(common ++ passives(tree, knowledge, class, branch))

      outcomes =
        for scenario <- [:packs, :boss], into: %{} do
          found = index |> Index.paths(goals, scenario: scenario) |> Enum.any?(&connected?(name, &1))
          {scenario, if(found, do: :connected, else: :missing)}
        end

      {name, outcomes}
    end
  end

  # Resolve the same sockets as the planner. A held replacement hides
  # the base passive even if other classes can still use that passive.
  defp passives(tree, knowledge, class, asc) do
    with %{} = character <- tree.classes[class],
         %{} = branch <- Objective.branch(character, asc) do
      for key <- Index.passive_keys(tree, character, branch),
          kind = if(tree.nodes[key]["ascendancyId"], do: :ascendancy, else: :passive),
          source = provider(character, branch, class, kind, key),
          %{category: :interaction} = effect <- Knowledge.effects(knowledge, source),
          :recommend in effect.capabilities,
          do: %{effect | source: {kind, key}}
    else
      _ -> []
    end
  end

  defp provider(character, branch, class, kind, key) do
    cond do
      branch["overrides"][key] -> {:override, branch["id"] <> "/" <> key}
      character["overrides"][key] -> {:override, class <> "/" <> key}
      true -> {kind, key}
    end
  end

  # Another independent source of ground cannot replace the support.
  defp connected?(:titan, path) do
    Enum.any?(path, &match?(%{source: {:ascendancy, _}}, &1)) and
      Enum.any?(path, &(:aftershock in &1.requires and :jagged_ground in &1.produces)) and
      Enum.any?(path, &(&1.owner == :totem and :jagged_ground in &1.consumes))
  end

  # A passive granting only Giant's Blood cannot replace the gloves,
  # and an ordinary one-handed weapon would never exercise the pairing.
  defp connected?(:companions, path) do
    Enum.any?(path, &(match?({:ascendancy, _}, &1.source) and :companion_weapon_damage in &1.produces)) and
      Enum.any?(path, &(:oversized_weapons in &1.produces and :ignore_main_strength in &1.produces))
  end

  defp connected?(_, path), do: Enum.any?(path, &match?(%{source: {:ascendancy, _}}, &1))
end
