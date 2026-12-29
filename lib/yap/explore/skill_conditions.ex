defmodule Yap.Explore.SkillConditions do
  @moduledoc """
  First-use requirements shared by leveling guides and transition checks.
  A legal socket does not establish a way to pay a conditional cost.
  """
  alias Yap.Calculations.{Grants, SkillRole}
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Synergies.Evidence

  def condition(%{"id" => id, "parts" => [%{"types" => types} | _]}) do
    # A corpse can be optional for other skills such as Unearth.
    # Snap shares Sundering's ailment tags but also accepts a Frostbolt.
    case Path.basename(id) do
      "SkillGemColdSnap" -> :snap
      "SkillGemIncinerate" -> :fuel
      "SkillGemWyvernDevour" -> :devour
      key when key in ~w(SkillGemDetonateDead SkillGemProfaneRitual) -> :corpse
      _ -> condition_from_types(types)
    end
  end

  def condition(_), do: nil

  defp condition_from_types(types) do
    cond do
      "ComboStacking" in types and "HasUsageCondition" in types -> :combo
      "CanGainGlory" in types and "HasUsageCondition" in types -> :glory
      "ConsumesCharges" in types and "HasUsageCondition" in types -> :charges
      "HasUsageCondition" in types -> :other
      Enum.all?(~w(SkillConsumesFreeze SkillConsumesIgnite SkillConsumesShock), &(&1 in types)) -> :ailment
      true -> nil
    end
  end

  def strike?(%{"parts" => [%{"types" => types} | _]} = gem) do
    "Strike" in types and "Attack" in types and "Hit" in types and is_nil(condition(gem))
  end

  def strike?(_), do: false

  def parry?(rows), do: Enum.any?(rows, &("SupportGemRetort" in &1["supports"]))

  # Resolve the selected passive (including its choice) before checking
  # weapons. Equipment grants have their own provider and do not belong here.
  def weapon_grants(input) do
    for {key, entry} <- Enum.sort(input.passives),
        %{source: %{"granted_skill" => id}} <- [entry, entry.choice],
        [%{"id" => effect, "active_skill" => active} | _] <- [input.scaling[id]["effects"]],
        [_ | _] = weapons <- [active["weapon_restrictions"]],
        is_binary(active["display_name"]) do
      %{
        key: key,
        name: Grants.display_name(active["display_name"], entry.name),
        effect: effect,
        weapons: weapons,
        types: active["types"]
      }
    end
  end

  def check(combat, rows) do
    set = combat.input.weapon_set

    blocks =
      if parry?(rows) and not Evidence.grants_parry?(combat.items["off" <> set]) do
        ["Retort needs a usable buckler or targe that grants Parry on this set."]
      else
        []
      end

    conditions = for row <- rows, gem = combat.gems[row["id"]], gate = condition(gem), do: {gate, gem["name"]}
    combo = for {:combo, name} <- conditions, do: name
    strike = if combo != [], do: usable_strike(combat)
    snap = Enum.any?(conditions, &match?({:snap, _}, &1)) and frostbolt?(combat)

    warnings =
      for {gate, name} <- conditions,
          gate != :combo or is_nil(strike),
          gate != :snap or not snap do
        name <> " · " <> requirement(gate)
      end

    instructions = if snap, do: ["Cast Snap on a Frostbolt to create a larger cold blast."], else: []
    %{blocks: blocks, warnings: warnings, instructions: instructions, combo: combo, strike: strike}
  end

  defp frostbolt?(%{skills: %{"FrostboltPlayer" => skill}} = combat),
    do: Validation.skill(combat, skill) == :ok

  defp frostbolt?(_), do: false

  defp usable_strike(combat) do
    main = combat.items["main" <> combat.input.weapon_set]

    Enum.find_value(Context.ordered_skills(combat), fn skill ->
      if strike?(combat.gems[skill.key]) and SkillRole.independent_attack?(skill.effects, main, combat.totals) and
           Validation.skill(combat, skill) == :ok and is_nil(Validation.hit_blocker(combat, skill)) do
        skill.name
      end
    end)
  end

  defp requirement(:combo), do: "Check how to build Combo with a separate Strike before using this skill."
  defp requirement(:glory), do: "Check how to build Glory before using this skill."
  defp requirement(:charges), do: "Check how to gain the required charges before using this skill."
  defp requirement(:snap), do: "Target a Frostbolt or a Frozen, Ignited or Shocked enemy."
  defp requirement(:fuel), do: "Spend Mana on other skills to build fuel before channelling."
  defp requirement(:corpse), do: "Defeat an enemy first to create a corpse."
  defp requirement(:devour), do: "Target a corpse or a Cullable enemy."
  defp requirement(:ailment), do: "Apply Freeze, Ignite or Shock first. The initial pulse deals no damage."
  defp requirement(:other), do: "Check the activation requirement before relying on this skill."

  def ritual(state) do
    if state["allocated"]["38813"] do
      "Confirm the endgame Ritual unlock before using Queen’s Procession."
    end
  end
end
