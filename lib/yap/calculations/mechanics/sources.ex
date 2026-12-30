defmodule Yap.Calculations.Mechanics.Sources do
  @moduledoc """
  The small, reviewed part of a pinned export that can supply a mechanic.
  Discover providers by game identity and effect, never by searching names
  for a keyword. Socket numbers and inventory IDs may change between exports.
  """
  alias Yap.{GameData, Gems}
  alias Yap.Calculations.Mechanics.{Facts, Passive}
  alias Yap.Calculations.{Objective, Passives, Profiles, Rules}
  alias Yap.Gems.Scaling

  @permissions %{
    distinct_companions: :effigy,
    two_companions: :fostering,
    extra_poison: :snakebite,
    all_hit_damage: :plaguefinger,
    necrotic_weapon: :splinter
  }

  @skills %{
    "SkillGemViperStrike" => :viper,
    "SupportGemComorbidity" => :escalating,
    "SkillGemVipersBite" => :bite,
    "SkillGemPestilentVolley" => :volley,
    "SkillGemGasArrow" => :arrow,
    "SkillGemGasGrenade" => :grenade,
    "SkillGemPlagueBearer" => :bearer
  }

  def load(tree, input) do
    {gems, skills} = skills(input)

    %{
      passives: passives(tree, input),
      items: items(input.gear),
      skills: skills,
      gems: gems,
      pending: Profiles.pending(input.gear)
    }
  end

  defp passives(tree, input) do
    character = tree.classes[input.class]
    branch = Objective.branch(character, input.ascendancy)
    overrides = Map.merge(character["overrides"], branch["overrides"] || %{})

    sockets =
      for {key, node} <- tree.nodes,
          Passive.candidate?((overrides[key] || node)["id"]),
          into: %{},
          do: {key, true}

    {entries, _} = Passives.resolve(tree, input.gear, character, input.ascendancy, sockets)

    for {key, entry} <- entries,
        role = Passive.role(entry, Rules.contributions(entry, input)),
        into: %{} do
      branch = tree.nodes[key]["ascendancyId"]
      kind = if branch, do: :ascendancy, else: :passive
      text = Enum.map_join(entry.text, "\n", &GameData.plain/1)
      {role, %{key: key, name: entry.name, role: role, kind: kind, branch: branch, text: text}}
    end
  end

  defp items(gear) do
    for {key, item} <- gear["uniques"],
        {:ok, _, flags, _} <- [Profiles.fetch(item, gear)],
        stat <- flags,
        role = @permissions[stat],
        into: %{} do
      {role, %{key: "unique:" <> key, name: item["name"], role: role, kind: :item, stat: stat}}
    end
  end

  defp skills(%{gear: %{"patch" => patch}, scaling_revision: revision} = input) do
    case Yap.Calculations.Character.supported?(input) && Gems.fetch(revision) do
      {:ok, %{"gems" => gems, "patch" => ^patch}} ->
        picked = Map.take(gems, Map.keys(@skills))
        scaling = Scaling.reviewed(revision, Enum.map(picked, fn {_, gem} -> gem["id"] end))

        reviewed =
          for {key, gem} <- picked,
              role = @skills[key],
              %Facts{source: {kind, ^key}} <- [Facts.gem(key, gems, scaling)],
              into: %{} do
            {role, %{key: gem["id"], name: gem["name"], role: role, kind: kind, text: gem["description"]}}
          end

        {Map.new(gems, fn {_, gem} -> {gem["id"], gem} end), reviewed}

      _ ->
        {%{}, %{}}
    end
  end

  defp skills(_), do: {%{}, %{}}
end
