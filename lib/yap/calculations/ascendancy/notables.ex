defmodule Yap.Calculations.Ascendancy.Notables do
  @moduledoc """
  Additional reviewed effects with conjunctive requirements. Match the
  actual stat or granted effect in the pinned export before considering
  any of these paths. More involved alternatives live in Effects.
  """

  @rules %{
    "Shadow2" => [
      {"27091", 32, ~w(shroud)a, {"enemies_you_blind_have_critical_strike_chance_+%", -30},
       "Shroud can Blind nearby enemies. Blinded enemies have reduced critical hit chance."},
      {"1226", 28, ~w(shroud)a, {"shade_takes_%_damage_before_you", 20},
       "A nearby living Shade takes part of incoming hit damage before you."},
      {"58418", 30, ~w(cooldown)a, {"base_cooldown_speed_+%", 30},
       "Recover cooldowns faster. Non-instant skills with cooldowns gain another use."}
    ],
    "Ranger3" => [
      {"24868", 25, ~w(active)a, {"slows_have_no_potency_on_you", 1}, "Slows leave your speed unaffected."},
      {"61991", 20, ~w(active)a, {"cannot_be_heavy_stunned_while_sprinting", 1},
       "Sprint without being Heavy Stunned. Moving attacks carry a smaller speed penalty."},
      {"40", 30, ~w(active evasion)a, {"elemental_damage_reduction_%_from_evasion_rating", 60},
       "Evasion also helps reduce elemental damage. Check the equipped evasion rating."}
    ],
    "Mercenary1" => [
      {"44746", 30, ~w(hit immobilise)a,
       {"ascendancy_tactician_suppressing_fire_hit_damage_immobilisation_multiplier_+%_final", 40},
       "Build immobilisation faster with hits."},
      {"54838", 38, ~w(projectile immobilise)a, {"all_projectile_damage_can_pin", 1},
       "Projectile damage builds Pin. Pinned enemies cannot act."},
      {"44371", 25, ~w(active)a, {"base_deflection_rating_%_of_armour", 20},
       "Armour contributes Deflection and evasion helps with the ailment threshold."},
      {"15044", 29, ~w(persistent_buff spirit)a, {"tactician_spirit_reservation_+%_final_for_permanent_buffs", -50},
       "Persistent buffs reserve less Spirit. Check the cost of each active buff."}
    ],
    "Mercenary2" => [
      {"61973", 28, ~w(hit)a, {"kill_enemy_on_hit_if_under_10%_life", 1},
       "Culling Strike can finish enemies on low life."},
      {"17646", 21, ~w(hit)a, {"decimating_strike", 1},
       "Decimating Strike helps open a fight against an enemy at full life."},
      {"3704", 42, ~w(hit)a, {"drain_focus_%_of_damage_dealt_on_hit", 100},
       "Hits break enemy Concentration, setting up No Mercy."},
      {"46535", 36, ~w(hit)a, {"witchhunter_up_to_damage_+%_final_against_targets_with_missing_focus", 40},
       "Damage increases as the target loses Concentration. The maximum is conditional."},
      {"37078", 32, ~w(hit kills physical)a, {"witchhunter_chance_to_explode_enemies_for_100%_of_life_as_physical", 10},
       "Kills can cause physical explosions near other enemies."}
    ],
    "Mercenary3" => [
      {"53108", 23, ~w(active)a, {"gem_requirements_can_be_satisfied_by_highest_attribute", 1},
       "Your highest attribute can satisfy gem requirements. Item requirements stay separate."},
      {"30996", 36, ~w(supports)a, {"skill_cost_+%_final_if_blue_support_count_highest", -30},
       "The most common socketed support colours determine which bonuses apply."},
      {"57819", 32, ~w(supports)a, {"skills_gain_skill_speed_+%_per_sockted_or_adjacent_green_support_gem", 6},
       "Connected supports can grant damage, skill speed or critical chance according to colour."}
    ],
    "Warrior1" => [
      {"42275", 35, ~w(slam)a, {"your_slam_aftershock_chance_%", 35},
       "Slams you use yourself can cause an Aftershock."},
      {"3762", 37, ~w(slam)a, {"ancestral_slam_every_other_slam", 1},
       "Every second slam you use yourself gains Ancestral Boost."},
      {"59372", 29, ~w(hit immobilise)a, {"crushing_blow", 1},
       "Crushing Blows help Heavy Stun enemies. Damage increases while they are stunned."},
      {"12000", 27, ~w(active life)a, {"titan_maximum_life_+%_final", 15}, "Gain 15% more maximum life."},
      {"24807", 22, ~w(active)a, {"ascendancy_titan_damage_reduction_rating_from_body_armour_+%_final", 50},
       "Increase armour from your body armour. Check that the equipped piece supplies armour."}
    ],
    "Warrior2" => [
      {"39411", 50, ~w(totem)a, {"number_of_additional_totems_allowed", 1},
       "Summon an additional totem and trigger Ancestral Spirits when summoning totems."},
      {"40915", 38, ~w(totem)a, {"damage_removed_from_your_nearest_totem_before_life_or_es_%", 30},
       "The nearest living totem takes some damage from hits before you."},
      {"58704", 29, ~w(hit)a, {"armour_break_damage_%_dealt_as_armour_break", 10},
       "Hits break armour based on damage dealt."},
      {"6127", 25, ~w(active)a, {"buildup_jade_every_x_ms", 1000},
       "Build Jade each second and spend it on Encase in Jade."}
    ],
    "Warrior3" => [
      {"57959", 32, ~w(active resistances)a,
       {"modifiers_to_fire_resistance_also_apply_to_cold_lightning_resistance_at_%_value", 50},
       "Fire resistance modifiers also help cold and lightning resistance."},
      {"48537", 21, ~w(active resistances)a,
       {"modifiers_to_maximum_fire_resistance_apply_to_maximum_cold_and_lightning_resistance", 1},
       "Modifiers to maximum fire resistance can raise the other elemental caps."},
      {"60298", 37, ~w(melee weapon)a, {:grant, "TemperWeaponPlayer"},
       "Channel Temper Weapon before attacking with your main hand melee weapon."}
    ],
    "Sorceress1" => [
      {"8867", 37, ~w(spell)a, {"base_should_have_arcane_surge_from_stat", 1}, "Maintain Arcane Surge between casts."},
      {"12882", 36, ~w(elemental_spell_hit critical elemental)a, {:grant, "ElementalStormPlayer"},
       "Critical spell hits that deal elemental damage can trigger Elemental Storm."}
    ],
    "Sorceress2" => [
      {"10987", 40, ~w(spell repeatable)a, {"ascendancy_spell_deja_vu_skill_echo_chance_%", 20},
       "Eligible spells can echo or repeat. Count only repeats that land."},
      {"49049", 28, ~w(active)a, {"ascendancy_chronomancer_apex_of_the_moment_base_slow_aura_value", -20},
       "Slow nearby enemies while they stay in your presence."},
      {"3605", 31, ~w(cooldown)a, {:grant, "TimeSnapPlayer"}, "Use Time Snap to reset recoverable cooldowns."},
      {"58747", 26, ~w(cooldown)a, {:grant, "TimeFreezePlayer"},
       "Time Freeze can create a window to use the refreshed skills."}
    ],
    "Sorceress3" => [
      {"46091", 32, ~w(active es)a, {"energy_shield_recharge_starts_X_ms_sooner", 1000},
       "Recharge starts sooner and becomes faster at low energy shield."},
      {"56857", 30, ~w(active es)a, {"current_energy_shield_%_as_physical_damage_reduction", 60},
       "Current energy shield contributes to armour against physical damage."}
    ],
    "Witch1" => [
      {"17754", 32, ~w(active spirit)a, {:grant, "SummonInfernalHoundPlayer"},
       "Summon an Infernal Hound to fight nearby. Check its reservation."},
      {"10694", 27, ~w(active spirit)a, {"number_of_infernal_familiars_allowed", 2},
       "Summon two additional Infernal Hounds."}
    ],
    "Witch2" => [
      {"27667", 38, ~w(curse sanguimancy)a, {"enemies_cursed_by_you_have_life_regeneration_rate_+%", -100},
       "Your curses suppress enemy life regeneration and reserve some of their life."},
      {"23416", 36, ~w(spell_hit sanguimancy life)a, {"base_life_leech_from_all_spell_damage_permyriad", 2000},
       "Spell hits can leech life. Leech needs a target and time to recover."}
    ],
    "Witch3b" => [
      {"23352", 32, ~w(curse kills physical)a, {"explode_cursed_enemies_for_25%_life_as_physical_on_kill_chance_%", 33},
       "Kills on cursed enemies can cause physical explosions."}
    ],
    "Witch3" => [
      {"23352", 32, ~w(curse kills)a, {"explode_cursed_enemies_for_25%_life_as_chaos_on_kill_chance_%", 33},
       "Kills on cursed enemies can cause chaos explosions."}
    ],
    "Druid1" => [
      {"37782", 35, ~w(fate_spell spirit)a, {:grant, "AlignFatePlayer"},
       "After a visage casts a spell, cast the same spell before the next visage to empower it. Channelled spells and spells with cooldowns cannot start this."},
      {"34313", 27, ~w(active)a, {"damage_taken_from_hits_is_unlucky", 1},
       "Enemy critical hit chance against you and damage from hits are unlucky."},
      {"52374", 42, ~w(totem)a, {"number_of_additional_totems_allowed", 1},
       "Summon another totem and extend the time totems can fight after losing their life."},
      {"4197", 25, ~w(hit immobilise)a, {:grant, "MomentOfVulnerabilityPlayer"},
       "Use Moment of Vulnerability against enemies primed for immobilisation."}
    ],
    "Druid2" => [
      {"58646", 28, ~w(active)a, {"ascendancy_shaman_reactive_growth_elemental_damage_taken_+%_final", -10},
       "Take 10% less elemental damage. Further protection depends on matching Adaptations."},
      {"28745", 32, ~w(apocalypse_hit elemental)a, {:grant, "ApocalypsePlayer"},
       "Build 100 Glory by hitting with elemental damage. Activate Apocalypse to trigger elemental skills while the buff lasts."},
      {"62523", 34, ~w(hit elemental)a, {"non_skill_base_all_damage_%_to_gain_as_random_element", 10},
       "Gain extra damage of a random element and apply Exposure to nearby enemies."},
      {"16204", 22, ~w(persistent spirit)a, {"spirit_+_per_empty_charm_slot", 40},
       "Empty charm slots can supply Spirit. Count only slots left empty."}
    ],
    "Monk1" => [
      {"41751", 27, ~w(melee)a, {"additional_combo_gain_on_hit", 1},
       "Gain additional Combo when you build Combo. Use a finisher to spend it."},
      {"61586", 29, ~w(melee)a, {"can_gain_combo_from_any_attack_hit", 1},
       "Attack hits can build Combo across weapon sets."},
      {"51546", 26, ~w(hit immobilise)a, {"chance_%_to_gain_one_stone_skin_stack_on_immobilising", 100},
       "Immobilise enemies to gain Mountain’s Teachings."}
    ],
    "Monk2" => [
      {"23587", 32, ~w(hit elemental physical)a, {"non_skill_base_all_damage_%_to_gain_as_cold", 15},
       "Gain extra cold damage. Freezing an enemy creates Chilled Ground."},
      {"7621", 32, ~w(hit elemental physical)a, {"non_skill_base_all_damage_%_to_gain_as_lightning", 15},
       "Gain extra lightning damage. Shock can create Shocked Ground."},
      {"63713", 30, ~w(hit critical elemental)a, {"critical_strikes_ignore_positive_elemental_resistances", 1},
       "Critical hits ignore non-negative elemental resistance."},
      {"52448", 43, ~w(melee critical elemental)a, {"trigger_wild_strike_on_attack_crit", 1},
       "Melee critical hits trigger Elemental Expression."}
    ],
    "Monk3" => [
      {"34567", 38, [:dreamer], {:grant, "ArchonOfChayulaPlayer"},
       "Chaos hits can build Glory. Use Archon at 100 Glory. Check the actual time to charge it."},
      {"31116", 24, [:dreamer, :dodge], {:grant, "VoidIllusionPlayer"},
       "Dodge rolling creates a short-lived Shade. Its explosion requires an enemy hit to destroy it."},
      {"50098", 33, ~w(active spirit)a, {:grant, "IntoTheBreachPlayer"}, "Open a Breach to collect Flames of Chayula."},
      {"52395", 30, ~w(active spirit)a, {"remnant_effect_+%", 50}, "Remnants become stronger and easier to collect."}
    ]
  }

  def reasons(asc, use) do
    for {key, rank, needs, evidence, reason} <- Map.get(@rules, asc, []),
        Enum.all?(needs, &Map.fetch!(use, &1)) do
      {key, rank, evidence, reason}
    end
  end
end
