defmodule Yap.Calculations.Squire do
  @moduledoc """
  A Squire equips its own martial weapon and sockets its own attack.
  These targets do not occupy player sockets, use player attributes or
  create a second copy of a weapon in the player's equipment.
  """

  alias Yap.Calculations.Mechanics.{Checks, Parameters}
  alias Yap.Calculations.Progression
  alias Yap.Gems.Scaling

  @attacks [
    {"SkillGemWhirlingAssault", "WhirlingAssaultPlayer", "Quarterstaff", ["Warstaff"], 41},
    {"SkillGemIceStrike", "IceStrikePlayer", "Quarterstaff", ["Warstaff"], 17},
    {"SkillGemRollingSlam", "RollingSlamPlayer", "Mace", ["One Hand Mace", "Two Hand Mace"], 4}
  ]

  def attack_keys, do: Enum.map(@attacks, &elem(&1, 0))

  def verified_attack?(key, gem, scaling) do
    with {^key, effect, _, weapons, _} <- List.keyfind(@attacks, key, 0),
         %{"id" => id, "kind" => "skill"} <- gem,
         true <- id == "Metadata/Items/Gems/" <> key,
         %{"effects" => [%{"id" => ^effect, "active_skill" => active} | _] = parts, "weights" => weights}
         when is_map(weights) <- scaling[id],
         true <- Checks.socket?(gem, parts),
         types = active["types"] || [],
         true <- ~w(Attack Melee Hit) -- types == [],
         false <- Enum.any?(~w(InbuiltTrigger SummonsTotem), &(&1 in types)) do
      Enum.sort(active["weapon_restrictions"] || []) == weapons and not is_nil(cold_conversion(parts))
    else
      _ -> false
    end
  end

  # The observed average is per connected hit, before conversion.
  # Every stage of a combo must convert the same fraction for that
  # single input to remain meaningful.
  defp cold_conversion([%{"id" => effect, "stat_sets" => stages}]) when is_list(stages) and stages != [] do
    conversions =
      for stage <- stages do
        for %{"id" => "active_skill_base_physical_damage_%_to_convert_to_" <> _} = stat <-
              stage["static"]["stats"] || [],
            do: Map.take(stat, ["id", "type", "value"])
      end

    case {effect, Enum.uniq(conversions)} do
      {"IceStrikePlayer",
       [[%{"id" => "active_skill_base_physical_damage_%_to_convert_to_cold", "type" => "constant", "value" => 80}]]} ->
        if Enum.map(stages, & &1["id"]) == ["IceStrikePlayer", "IceStrikeThirdAttackPlayer"], do: 80

      {physical, [[]]} when physical in ["WhirlingAssaultPlayer", "RollingSlamPlayer"] ->
        0

      _ ->
        nil
    end
  end

  defp cold_conversion(_), do: nil

  def options(gems) do
    for {key, _, weapon, _, _} <- @attacks, gem = gems[key], do: {"#{gem["name"]} · #{weapon}", key}
  end

  def valid?(key), do: is_nil(key) or List.keymember?(@attacks, key, 0)

  def target(%{draft: d, gems: gems}, grant) do
    key = d.squire_skill || fallback(d.level)
    gem = gems[key]

    with {_, _, weapon, _, minimum} <- List.keyfind(@attacks, key, 0),
         %{"id" => id} <- gem,
         data = Scaling.reviewed(d.gem_revision, [grant.id, id]),
         true <- Checks.squire?(data[grant.id]["effects"]),
         [summon | _] = data[grant.id]["effects"],
         rule = Parameters.read(summon),
         level = d.level - rule.levels_below_player,
         true <- verified_attack?(key, gem, data),
         weights = data[id]["weights"],
         required when is_integer(required) <- Progression.required(gem),
         true <- level >= required or {:error, {:squire_level, gem["name"], required + rule.levels_below_player}} do
      attributes = for {attr, n} <- Enum.sort(weights), n > 0, do: attr
      bonus = if length(attributes) == 1, do: rule.attribute_per_gem * 2, else: rule.attribute_per_gem

      {:ok,
       %{
         attack: key,
         cold_conversion: cold_conversion(data[id]["effects"]),
         name: gem["name"],
         weapon: weapon,
         level: level,
         minimum: minimum,
         tier: gem["level"],
         attributes: attributes,
         bonus: bonus
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :skill_data}
    end
  end

  defp fallback(level) when level >= 42, do: "SkillGemWhirlingAssault"
  defp fallback(level) when level >= 15, do: "SkillGemIceStrike"
  defp fallback(_), do: "SkillGemRollingSlam"

  def note(squire) do
    attrs = Enum.map_join(squire.attributes, " and ", &String.capitalize/1)

    "Give the level #{squire.level} Squire a #{squire.weapon} and socket #{squire.name} on the Squire. " <>
      "At gem level #{squire.tier}, check #{squire.minimum} #{attrs} on the Squire. " <>
      "The socket contributes +#{squire.bonus} to each required attribute. Check its weapon requirements separately."
  end
end
