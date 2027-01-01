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
    {:sandblast, "Duelist", "Duelist1", [:charged_bolts, :attached_disk, :stun_disk]},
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

  # Interception is independent of class. An alternative tornado
  # cannot hide a missing bow grant, or vice versa.
  @copies [:copied_cone, :copied_beam, :timed_copy, :cloud_blast]

  def run(tree, knowledge) do
    common =
      for %{source: {type, _}} = f <- Knowledge.interactions(knowledge),
          type in [:unique, :skill, :support],
          :recommend in f.capabilities,
          do: f

    fields = Index.new(common)

    checks =
      for goal <- @copies, into: %{} do
        {goal,
         scenarios(fields, [goal], fn paths ->
           sources = for path <- paths, fact <- path, :interception in fact.produces, do: elem(fact.source, 0)
           :unique in sources and :skill in sources
         end)}
      end

    checks =
      for goal <- [:frenzy_strikes, :frenzy_disks], into: checks do
        {goal,
         scenarios(fields, [goal, :attached_disk], fn paths ->
           Enum.any?(paths, fn path -> Enum.any?(path, &(:engage_parry in &1.produces)) end)
         end)}
      end

    for {name, class, branch, goals} <- @checks, into: checks do
      index = Index.new(common ++ passives(tree, knowledge, class, branch))
      {name, scenarios(index, goals, fn paths -> Enum.any?(paths, &connected?(name, &1)) end)}
    end
  end

  defp scenarios(index, goals, check) do
    for scenario <- [:packs, :boss], into: %{} do
      found = check.(Index.paths(index, goals, scenario: scenario))
      {scenario, if(found, do: :connected, else: :missing)}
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
