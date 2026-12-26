defmodule Yap.Calculations.Mechanics.Sources do
  @moduledoc """
  The small, reviewed part of a pinned export that can supply a mechanic.
  Discover providers by game identity and effect, never by searching names
  for a keyword. Socket numbers and inventory IDs may change between exports.
  """
  alias Yap.{GameData, Gems}
  alias Yap.Calculations.Mechanics.Passive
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
    "SkillGemViperStrike" => {:viper, "ViperStrikePlayer"},
    "SupportGemComorbidity" => {:escalating, "SupportEscalatingPoisonPlayer"},
    "SkillGemVipersBite" => {:bite, "VipersBitePlayer"},
    "SkillGemPestilentVolley" => {:volley, "PestilentVolleyPlayer"},
    "SkillGemGasArrow" => {:arrow, "GasArrowPlayer"},
    "SkillGemGasGrenade" => {:grenade, "ToxicGrenadePlayer"},
    "SkillGemPlagueBearer" => {:bearer, "PlagueBearerPlayer"}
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

  defp skills(%{gear: %{"patch" => patch}, scaling_revision: revision}) when patch in ["1.0.0", "1.0.1"] do
    case Gems.fetch(revision) do
      {:ok, %{"gems" => gems, "patch" => ^patch}} ->
        picked = Map.take(gems, Map.keys(@skills))
        scaling = Scaling.fetch(revision, Enum.map(picked, fn {_, gem} -> gem["id"] end))

        reviewed =
          for {key, gem} <- picked,
              {role, id} = @skills[key],
              gem["id"] in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key],
              %{"effects" => [primary | _]} <- [scaling[gem["id"]]],
              primary["id"] == id and verified_skill?(role, gem, primary),
              into: %{} do
            kind = if gem["kind"] == "support", do: :support, else: :skill
            {role, %{key: gem["id"], name: gem["name"], role: role, kind: kind, text: gem["description"]}}
          end

        {Map.new(gems, fn {_, gem} -> {gem["id"], gem} end), reviewed}

      _ ->
        {%{}, %{}}
    end
  end

  defp skills(_), do: {%{}, %{}}

  defp verified_skill?(:escalating, gem, primary) do
    gem["kind"] == "support" and gem["allowed"] == ["Hit"] and
      constant?(primary, "number_of_additional_poison_stacks", 1) and
      constant?(primary, "support_multi_poison_poison_duration_+%_final", -20)
  end

  defp verified_skill?(:viper, _, primary) do
    primary["active_skill"]["weapon_restrictions"] == ["Dagger"] and
      constant?(primary, "number_of_additional_poison_stacks_while_dual_wielding", 1) and
      constant?(primary, "global_poison_on_hit", 1)
  end

  # The numerical records do not distinguish converting existing poison
  # from inflicting a new one. Check the reviewed wording on that exact gem.
  defp verified_skill?(role, gem, primary) do
    {weapons, clause} =
      case role do
        :bite ->
          {["Dagger"], "all regular Poison on the target is transformed into Necrotic Poison"}

        :volley ->
          {["Dagger"], "Spreading the strongest Poison affecting the enemy the knife lodged in as Necrotic Poison"}

        :arrow ->
          {["Bow"], "inflicts Necrotic Poison on enemies within it"}

        :grenade ->
          {["Crossbow"], "inflicts Necrotic Poison on enemies within it"}

        :bearer ->
          {[], "unleashes the stored Poison to damage and apply Necrotic Poison"}
      end

    primary["active_skill"]["weapon_restrictions"] == weapons and String.contains?(gem["description"] || "", clause)
  end

  defp constant?(primary, stat, value) do
    Enum.any?(primary["stat_sets"], fn set ->
      set["id"] == primary["id"] and
        Enum.any?(set["static"]["stats"] || [], fn row ->
          row["id"] == stat and row["type"] in ["implicit", "constant"] and row["value"] == value
        end)
    end)
  end
end
