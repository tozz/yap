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
    # Despite the stat ID, the Recoup glossary gives the base interval
    # as eight seconds and limits this recovery to damage from a Hit.
    "damage_taken_goes_to_life_over_4_seconds_%" =>
      {:life_recoup, :share, :hit_damage_taken, "# of Damage taken Recouped as Life"},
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
    "life_flask_charges_gained_+%" => {:flask_charges, :increase, :life_flasks, "# ~ Life Flask Charges gained"},
    "blind_effect_+%" => {:blind_effect, :increase, :always, "# ~ Blind Effect"},
    "gain_x_rage_on_melee_hit" => {:rage, :gain, :melee_hit, "Gain @ Rage on Melee Hit"},
    "gain_x_rage_when_hit" => {:rage, :gain, :enemy_hit_received, "Gain @ Rage when Hit by an Enemy"},
    "summon_totem_cast_speed_+%" => {:placement_speed, :increase, :totem_placement, "# ~ Totem Placement speed"},
    "totem_life_+%" => {:life, :increase, :totem, "# ~ Totem Life"},
    "ambushing_skill_damage_+%" => {:damage, :increase, :ambush, "# ~ Damage with Ambushing Skills"},
    "power_charge_duration_+%" => {:duration, :increase, :power_charge, "# ~ Power Charge Duration"},
    "warcry_cooldown_speed_+%" => {:cooldown_recovery, :increase, :warcry, "# ~ Warcry Cooldown Recovery Rate"},
    "aura_effect_+%" => {:magnitude, :increase, :aura, "Aura Skills have # ~ Magnitudes"},
    "base_frenzy_charge_duration_+%" => {:duration, :increase, :frenzy_charge, "# ~ Frenzy Charge Duration"},
    "damage_+%_while_shapeshifted" => {:damage, :increase, :shapeshifted, "# ~ Damage while Shapeshifted"},
    "pin_duration_+%" => {:duration, :increase, :pin, "# ~ Pin Duration"},
    "warcry_speed_+%" => {:speed, :increase, :warcry, "# ~ Warcry Speed"},
    "ailment_chance_+%" => {:ailment_chance, :increase, :always, "# ~ chance to inflict Ailments"},
    "armour_break_amount_+%" => {:armour_break, :increase, :always, "Break # ~ Armour"},
    "life_regeneration_rate_per_minute_%" =>
      {:maximum_life_per_minute, :regenerate, :always, "Regenerate $% of maximum Life per second"},
    "maximum_rage" => {:maximum_rage, :add, :always, "+@ to Maximum Rage"},
    "recoup_speed_+%" => {:recoup_speed, :increase, :always, "# ~ speed of Recoup Effects"},
    "shade_maximum_life_+%" => {:life, :increase, :shade, "Shades have # ~ maximum Life"},
    "spell_area_of_effect_+%" => {:area_of_effect, :increase, :spells, "Spell Skills have # ~ Area of Effect"},
    "base_debuff_slow_magnitude_+%" =>
      {:slow_magnitude, :increase, :inflicted_debuffs, "Debuffs you inflict have # ~ Slow Magnitude"},
    "base_mana_leech_amount_+%" => {:mana_leech_amount, :increase, :always, "# ~ amount of Mana Leeched"},
    "exposure_effect_+%" => {:exposure_effect, :increase, :always, "# ~ Exposure Effect"},
    "flail_damage_+%" => {:damage, :increase, :flails, "# ~ Damage with Flails"},
    "hazard_area_of_effect_+%" => {:area_of_effect, :increase, :hazards, "# ~ Hazard Area of Effect"},
    "parried_magnitude_+%" => {:parried_magnitude, :increase, :always, "# ~ Parried Debuff Magnitude"},
    "placing_traps_cooldown_recovery_+%" =>
      {:cooldown_recovery, :increase, :throw_trap, "# ~ Cooldown Recovery Rate for throwing Traps"},
    "trap_arming_duration_+%" => {:detonation_time, :increase, :traps, "# ~ Trap Detonation Time"},
    "plant_skill_damage_+%" => {:damage, :increase, :plant_skills, "# ~ Damage with Plant Skills"},
    "your_slam_aftershock_chance_%" =>
      {:aftershock, :surpassing_chance, :own_slam,
       "# Surpassing chance for Slam Skills you use yourself to cause an Aftershock"},
    "archon_effect_on_you_+%" => {:buff_effect, :increase, :archon, "# ~ effect of Archon Buffs on you"},
    "attack_damage_+%_while_surrounded" =>
      {:attack_damage, :increase, :surrounded, "# ~ Attack Damage while Surrounded"},
    "attack_damage_vs_bleeding_enemies_+%" =>
      {:attack_damage, :increase, :bleeding_enemy, "# ~ Attack Damage against Bleeding Enemies"},
    "channelled_skill_damage_+%" => {:damage, :increase, :channelling, "Channelling Skills deal # ~ Damage"},
    "damage_+%_if_you_have_used_a_skill_from_readied_stance_recently" =>
      {:damage, :increase, :recent_ready_stance_use, "# ~ Damage if you have used a skill from Ready Stance Recently"},
    "faster_bleed_%" => {:bleed_speed, :accelerate, :inflicted_bleed, "Bleeding you inflict deals damage # faster"},
    "grenade_skill_damage_+%" => {:damage, :increase, :grenades, "# ~ Grenade Damage"},
    "infusion_duration_+%" => {:duration, :increase, :elemental_infusion, "# ~ Elemental Infusion duration"},
    "rage_decay_speed_+%" => {:rage_loss_speed, :increase, :inherent_decay, "Inherent loss of Rage is # slower"},
    "spell_area_damage_+%" => {:area_damage, :increase, :spells, "# ~ Spell Area Damage"},
    "spell_skills_fire_2_additional_projectiles_final_chance_%" =>
      {:two_extra_projectiles, :chance, :spells, "# chance for Spell Skills to fire 2 additional Projectiles"},
    "surpassing_chance_%_to_create_an_additional_fissure" =>
      {:extra_fissure, :surpassing_chance, :create_fissure, "# Surpassing Chance to create an additional Fissure"},
    "surpassing_chance_%_to_extract_up_to_an_additional_impale_stack" =>
      {:extra_impale, :surpassing_chance, :extract_impale, "# Surpassing chance to extract an additional Impale"},
    "archon_duration_+%" => {:duration, :increase, :archon, "# ~ Archon Buff duration"},
    "attack_critical_strike_multiplier_+" =>
      {:critical_damage_bonus, :increase, :attacks, "# ~ Critical Damage Bonus for Attack Damage"},
    "base_stun_recovery_+%" => {:stun_recovery, :increase, :always, "# ~ Stun Recovery"},
    "bow_damage_+%" => {:damage, :increase, :bows, "# ~ Damage with Bows"},
    "charm_charges_gained_+%" => {:charm_charges, :increase, :always, "# ~ Charm Charges gained"},
    "curse_effect_+%" => {:magnitude, :increase, :curse, "# ~ Curse Magnitudes"},
    "curse_effect_on_self_+%" => {:curse_effect, :increase, :on_self, "# ~ effect of Curses on you"},
    "debuff_time_passed_+%" => {:debuff_expiry, :accelerate, :on_self, "Debuffs on you expire # faster"},
    "elemental_damage_+%_while_shapeshifted" =>
      {:elemental_damage, :increase, :shapeshifted, "# ~ Elemental Damage while Shapeshifted"},
    "faster_burn_%" => {:ignite_speed, :accelerate, :inflicted_ignite, "Ignites you inflict deal Damage # faster"},
    "fragment_skill_detonation_time_+%" =>
      {:detonation_time, :increase, :fragment_skills, "Fragment Skills have # ~ Detonation Time"},
    "minion_resummon_speed_+%" => {:revival, :accelerate, :minion, "Minions Revive # faster"},
    "parry_skill_effect_duration_+%" => {:duration, :increase, :parried, "# ~ Parried Debuff Duration"},
    "recover_%_maximum_life_on_kill" => {:maximum_life, :recover, :kill, "Recover # of maximum Life on Kill"},
    "reload_speed_+%" => {:reload_speed, :increase, :crossbow, "# ~ Crossbow Reload speed"},
    "remnant_pickup_range_+%" =>
      {:pickup_range, :increase, :remnant_pickup, "Remnants can be collected from # further away"},
    "surpassing_chance_%_to_gain_1_puppeteer_stack_on_using_command_skill" =>
      {:puppet_master_stack, :surpassing_chance, :command_skill_use,
       "# Surpassing Chance to gain a Puppet Master stack whenever you use a Command Skill"},
    "thorns_damage_+%" => {:thorns_damage, :increase, :always, "# ~ Thorns damage"},
    "totem_skill_cast_speed_+%" => {:cast_speed, :increase, :totem, "Spells Cast by Totems have # ~ Cast Speed"},
    "trap_damage_+%" => {:damage, :increase, :traps, "# ~ Trap Damage"},
    "triggered_spell_spell_damage_+%" =>
      {:spell_damage, :increase, :triggered_spells, "Triggered Spells deal # ~ Spell Damage"},
    "arcane_surge_effect_on_self_+%" => {:buff_effect, :increase, :arcane_surge, "# ~ effect of Arcane Surge on you"},
    "attack_damage_+%_while_ally_in_presence" =>
      {:attack_damage, :increase, :ally_in_presence, "# ~ Attack Damage while you have an Ally in your Presence"}
  }

  def known?(id), do: is_map_key(@families, id)

  def effect(source, node, id, n) when is_integer(n) and n != 0 do
    {subject, operation, condition, line} = Map.fetch!(@families, id)
    direction = if n > 0, do: "increased", else: "reduced"

    expected =
      line
      |> String.replace("#", "#{abs(n)}%")
      |> String.replace("@", to_string(n))
      |> String.replace("~", direction)
      |> rate(n)

    valid_sign = if subject == :rage_loss_speed, do: n < 0, else: n > 0 or String.contains?(line, "~")

    if valid_sign and Enum.any?(node.text, &(GameData.plain(&1) == expected)) do
      %Facts{
        source: source,
        name: node.name,
        effect: node.id,
        category: :observation,
        owner: if(condition in [:totem, :shade, :minion], do: condition, else: :player),
        triggers: triggers(condition),
        subject: subject,
        operation: operation,
        modifies: %{subject => n},
        conditions: if(condition == :always, do: [], else: [condition]),
        timing: if(subject == :life_recoup, do: %{duration_ms: 8_000}, else: %{})
      }
    end
  end

  def effect(_, _, _, _), do: nil

  defp triggers(condition)
       when condition in [:hit_damage_taken, :kill, :melee_hit, :enemy_hit_received, :own_slam, :command_skill_use],
       do: [condition]

  defp triggers(_), do: []

  defp rate("Regenerate $" <> rest, n) do
    amount = if rem(n, 60) == 0, do: div(n, 60), else: n / 60
    "Regenerate #{amount}" <> rest
  end

  defp rate(line, _), do: line
end
