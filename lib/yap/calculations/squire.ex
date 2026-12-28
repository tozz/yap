defmodule Yap.Calculations.Squire do
  @moduledoc """
  A Squire equips its own martial weapon and sockets its own attack.
  These targets do not occupy player sockets, use player attributes or
  create a second copy of a weapon in the player's equipment.
  """

  alias Yap.Calculations.Progression
  alias Yap.Gems.Scaling

  @attacks [
    {"SkillGemWhirlingAssault", "WhirlingAssaultPlayer", "Quarterstaff", ["Warstaff"], 41},
    {"SkillGemIceStrike", "IceStrikePlayer", "Quarterstaff", ["Warstaff"], 17},
    {"SkillGemRollingSlam", "RollingSlamPlayer", "Mace", ["One Hand Mace", "Two Hand Mace"], 4}
  ]

  def options(gems) do
    for {key, _, weapon, _, _} <- @attacks, gem = gems[key], do: {"#{gem["name"]} · #{weapon}", key}
  end

  def valid?(key), do: is_nil(key) or List.keymember?(@attacks, key, 0)

  def target(%{draft: d, gems: gems}, grant) do
    key = d.squire_skill || fallback(d.level)
    {_, effect, weapon, weapons, minimum} = List.keyfind(@attacks, key, 0)
    gem = gems[key]
    level = d.level - 1
    data = Scaling.fetch(d.gem_revision, [grant.id, gem["id"]])

    with %{"effects" => [%{"id" => "SquireCompanionPlayer"} = summon | _]} <- data[grant.id],
         %{"effects" => [%{"id" => ^effect, "active_skill" => active} | _], "weights" => weights} <- data[gem["id"]],
         true <- Enum.all?(~w(Attack Melee Hit), &(&1 in active["types"])),
         true <- Enum.sort(active["weapon_restrictions"]) == weapons,
         true <- constant?(summon, "mercenary_companion_level_equals_player_level_minus_1", 1),
         true <- constant?(summon, "mercenary_companion_attributes_per_socketed_gem_of_attribute", 25),
         true <- constant?(summon, "mercenary_companion_equipment_and_skill_restriction", 1),
         required when is_integer(required) <- Progression.required(gem),
         true <- level >= required or {:error, {:squire_level, gem["name"], required + 1}} do
      attributes = for {attr, n} <- Enum.sort(weights), n > 0, do: attr
      bonus = if length(attributes) == 1, do: 50, else: 25

      {:ok,
       %{
         attack: key,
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

  defp constant?(effect, key, value) do
    Enum.any?(effect["stat_sets"], fn set ->
      set["id"] == effect["id"] and
        Enum.any?(
          set["static"]["stats"],
          &match?(%{"id" => ^key, "value" => ^value, "type" => kind} when kind in ["constant", "implicit"], &1)
        )
    end)
  end

  def note(squire) do
    attrs = Enum.map_join(squire.attributes, " and ", &String.capitalize/1)

    "Give the level #{squire.level} Squire a #{squire.weapon} and socket #{squire.name} on the Squire. " <>
      "At gem level #{squire.tier}, check #{squire.minimum} #{attrs} on the Squire. " <>
      "The socket contributes +#{squire.bonus} to each required attribute. Check its weapon requirements separately."
  end
end
