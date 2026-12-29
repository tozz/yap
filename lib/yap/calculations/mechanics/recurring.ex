defmodule Yap.Calculations.Mechanics.Recurring do
  @moduledoc """
  Additional passive families with a verified meaning but no score.
  Bind the exact stat ID, signed amount and full line together. The game
  uses some older IDs for different concepts, e.g. Flammability magnitude.
  The two families with encounter implementations live in CombatStats.
  """
  alias Yap.Calculations.Mechanics.Facts
  alias Yap.GameData

  @families %{
    "base_mana_cost_efficiency_+%_while_on_low_mana" =>
      {:mana_cost_efficiency, :increase, :low_mana, "# ~ Mana Cost Efficiency while on Low Mana"},
    "base_deflection_rating_%_of_evasion_rating" =>
      {:deflection, :gain, :evasion, "Gain Deflection Rating equal to # of Evasion Rating"},
    "hit_damage_stun_multiplier_+%" => {:stun_buildup, :increase, :hit, "# ~ Stun Buildup"},
    "hit_damage_freeze_multiplier_+%" => {:freeze_buildup, :increase, :hit, "# ~ Freeze Buildup"},
    "attack_area_of_effect_+%" => {:area_of_effect, :increase, :attacks, "# ~ Area of Effect for Attacks"},
    "ignite_chance_+%" => {:flammability_magnitude, :increase, :always, "# ~ Flammability Magnitude"},
    "flask_life_to_recover_+%" => {:life_recovery, :increase, :flasks, "# ~ Life Recovery from Flasks"},
    "flask_mana_to_recover_+%" => {:mana_recovery, :increase, :flasks, "# ~ Mana Recovery from Flasks"},
    "damage_taken_goes_to_life_over_4_seconds_%" =>
      {:life_recoup, :share, :damage_taken, "# of Damage taken Recouped as Life"},
    "base_slow_potency_+%" => {:slow_potency, :increase, :debuffs_on_player, "# ~ Slowing Potency of Debuffs on You"},
    "presence_area_+%" => {:area_of_effect, :increase, :presence, "# ~ Presence Area of Effect"},
    "shock_chance_+%" => {:shock_chance, :increase, :always, "# ~ chance to Shock"},
    "base_life_leech_amount_+%" => {:life_leech_amount, :increase, :always, "# ~ amount of Life Leeched"},
    "add_%_maximum_energy_shield_to_stun_threshold" =>
      {:stun_threshold, :gain, :maximum_shield, "Add # of maximum Energy Shield to your Stun Threshold"},
    "movement_speed_penalty_+%_while_performing_action" =>
      {:movement_penalty, :increase, :skill_while_moving, "# ~ Movement Speed Penalty from using Skills while moving"},
    "base_spell_critical_strike_multiplier_+" =>
      {:critical_damage_bonus, :increase, :spells, "# ~ Critical Spell Damage Bonus"},
    "empowered_attack_damage_+%" => {:damage, :increase, :empowered_attacks, "Empowered Attacks deal # ~ Damage"},
    "flask_charges_gained_+%" => {:flask_charges, :increase, :always, "# ~ Flask Charges gained"},
    "damage_+%_with_two_handed_weapons" =>
      {:damage, :increase, :two_handed_weapons, "# ~ Damage with Two Handed Weapons"},
    "energy_generated_+%" => {:energy_gain, :increase, :meta_skills, "Meta Skills gain # ~ Energy"},
    "life_flask_charges_gained_+%" => {:flask_charges, :increase, :life_flasks, "# ~ Life Flask Charges gained"}
  }

  def known?(id), do: is_map_key(@families, id)

  def effect(source, node, id, n) when is_integer(n) and n != 0 do
    {subject, operation, condition, line} = Map.fetch!(@families, id)
    direction = if n > 0, do: "increased", else: "reduced"
    expected = line |> String.replace("#", "#{abs(n)}%") |> String.replace("~", direction)

    if (n > 0 or String.contains?(line, "~")) and Enum.any?(node.text, &(GameData.plain(&1) == expected)) do
      %Facts{
        source: source,
        name: node.name,
        effect: node.id,
        category: :observation,
        subject: subject,
        operation: operation,
        modifies: %{subject => n},
        conditions: if(condition == :always, do: [], else: [condition]),
        timing: if(subject == :life_recoup, do: %{duration_ms: 4000}, else: %{})
      }
    end
  end

  def effect(_, _, _, _), do: nil
end
