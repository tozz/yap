defmodule Yap.Explore.SkillConditions do
  @moduledoc """
  First-use requirements shared by leveling guides and transition checks.
  A legal socket does not establish a way to pay a conditional cost.
  """
  alias Yap.Calculations.{Grants, SkillRole}
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Interactions.{Context, Pairings, Spenders}
  alias Yap.Calculations.Synergies.Evidence

  def condition(%{"id" => id, "parts" => [%{"types" => types} | _]}), do: SkillRole.first_use(id, types)
  def condition(_), do: nil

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
        support = combat.gems["SupportGemRetort"]["name"]
        ["#{support} needs a usable buckler or targe that grants Parry on this set."]
      else
        []
      end

    conditions =
      for row <- rows, gem = combat.gems[row["id"]], gate = condition(gem), do: {gate, row["id"], gem["name"]}

    combo = for {:combo, _, name} <- conditions, do: name
    strike = if combo != [], do: usable_strike(combat)
    actions = Map.merge(glory_actions(combat, conditions), charge_actions(combat, conditions))
    supplied = supplied_actions(combat, conditions) ++ Map.keys(actions)

    warnings =
      for {gate, key, name} <- conditions,
          gate != :combo or is_nil(strike),
          key not in supplied do
        name <> " · " <> requirement(gate)
      end

    instructions = for "SkillGemColdSnap" <- supplied, do: "Cast Snap on a Frostbolt to create a larger cold blast."
    instructions = instructions ++ Map.values(actions)

    {blocks, instructions} =
      if Enum.any?(rows, &(&1["id"] == "SkillGemToxicDomain")) do
        case toxic_trigger(combat) do
          {:ok, attack} ->
            {blocks,
             [
               "Use #{attack} to hit while standing in Toxic Bloom to trigger Toxic Pustule. Check the increased skill costs."
               | instructions
             ]}

          {:error, reason} ->
            {[reason | blocks], instructions}
        end
      else
        {blocks, instructions}
      end

    %{blocks: blocks, warnings: warnings, instructions: instructions, combo: combo, strike: strike, supplied: supplied}
  end

  defp charge_actions(combat, conditions) do
    for {:charges, key, name} <- conditions, source = Spenders.charge_source(combat, key), into: %{} do
      {key, "Hit the same enemy again with #{source.name} before Parried expires. Spend the Frenzy Charges on #{name}."}
    end
  end

  defp glory_actions(combat, conditions) do
    with true <- Enum.any?(conditions, &match?({:glory, _, _}, &1)),
         %{} = cycle <- Spenders.find(combat) do
      for row <- Spenders.recipients(cycle), into: %{} do
        action =
          if row.main["id"] == "ShockAndAwePlayer" do
            Spenders.shock_instruction(cycle.builder)
          else
            "Hit enemies with #{cycle.builder.name}"
          end

        {row.key, "#{action} to build Glory for #{row.name}."}
      end
    else
      _ -> %{}
    end
  end

  defp toxic_trigger(combat) do
    with %{effects: [domain, %{"id" => "ToxicDomainPustulePlayer"} = pustule]} = skill <-
           combat.skills["ToxicDomainPlayer"],
         :ok <- Validation.skill(combat, skill),
         true <- Context.constant?(domain, "toxic_domain_pustule_chance_%", 100),
         true <- Context.constant?(pustule, "secondary_skill_triggered_by_primary_skill_of_gem", 1) do
      case usable_attack(combat, &Evidence.projectile_attack?(&1.effects, :unconditional)) do
        nil -> {:error, "Toxic Domain needs a separate projectile attack on this set to trigger Toxic Pustule."}
        attack -> {:ok, attack}
      end
    else
      {:error, reason} -> {:error, "Toxic Domain · " <> reason}
      _ -> {:error, "Check the Toxic Pustule trigger on this version."}
    end
  end

  defp supplied_actions(combat, conditions) do
    if Enum.any?(conditions, fn {gate, _, _} -> gate in [:snap, :corpse] end) do
      for {%{event: event, payoff: id}, _} <- Pairings.opportunities(combat),
          event in [:frostbolt_blast, :sacrificed_skeleton],
          uniq: true,
          do: id
    else
      []
    end
  end

  defp usable_strike(combat) do
    usable_attack(combat, &strike?(combat.gems[&1.key]))
  end

  defp usable_attack(combat, accepts?) do
    main = combat.items["main" <> combat.input.weapon_set]

    Enum.find_value(Context.ordered_skills(combat), fn skill ->
      if accepts?.(skill) and is_nil(condition(combat.gems[skill.key])) and
           SkillRole.independent_attack?(skill.effects, main, combat.totals, skill.checked.stats) and
           skill.checked.stats["base_deal_no_damage"] != 1 and skill.checked.stats["supported_skill_is_triggered"] != 1 and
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
  defp requirement(:cursed), do: "Apply a curse before detonating it."
  defp requirement(:warp), do: "Use a Cullable enemy or a Ball Lightning projectile as the target."
  defp requirement(:detonate), do: "Deal enough damage with another skill or kill the target to detonate the seed."
  defp requirement(:incoming_hit), do: "Bait a nearby hit. The retaliation fails if the hit Heavy Stuns you."
  defp requirement(:ailment), do: "Apply Freeze, Ignite or Shock first. The initial pulse deals no damage."
  defp requirement(:other), do: "Check the activation requirement before relying on this skill."

  def ritual(state) do
    if state["allocated"]["38813"] do
      "Confirm the endgame Ritual unlock before using Queen’s Procession."
    end
  end
end
