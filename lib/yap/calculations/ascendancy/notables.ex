defmodule Yap.Calculations.Ascendancy.Notables do
  @moduledoc """
  Ascendancy preferences and the evidence each recommendation needs.
  The coverage scan checks all branches regardless of play style.
  The planner applies their eligibility conditions to one character.
  """

  @incessant {"59", 38, [:direct_curse], {:mechanic, "59"},
              "Your directly applied curses last until removed. You can apply one additional curse."}

  @rules %{
    "Shadow1" => [
      {"42596", 48, ~w(poison)a, {"base_poison_effect_+%", 12},
       "Increases poison magnitude without changing how ordinary poison stacks."},
      {"19530", {:boss, 33, 40}, ~w(ambush)a, {:grant, "BloodstalkerPlayer"},
       {:kills, "Bloodstalker enters Stealth. Kill your Prey to heal and trigger the chained dagger.",
        "Bloodstalker can start an ambush. No Prey kill reward is assumed."}},
      {"11312", 26, ~w(ambush)a, {:grant, "IntoTheShadowsPlayer"},
       "Being hit can return you to Stealth. This is a second way to ambush, with no guaranteed uptime."},
      {"63282", 46, ~w(darkness)a, {:mechanic, "63282"},
       "Regenerate 3 Darkness per second, even without kills or critical hits."},
      {"20159", 41, ~w(pin critical)a, {:mechanic, "20159"},
       "Apply Assassin’s Mark before the hit. Pinning the marked target within 4 seconds can inflict Critical Weakness. Check the target’s threshold."},
      {"12799", {:boss, 55, 38}, ~w(hit)a, {"ascendancy_assassin_damage_vs_rare_and_unique_enemies_+%_final", 15},
       "Deal 15% more damage against rare and unique enemies. Kill rewards are separate."},
      {"29307", 14, ~w(kills hit)a, {"gain_X_killstreak_per_monster_power_on_kill", 1},
       "Killing enemies builds a Killstreak based on their Power."},
      {"43404", 6, ~w(hit)a, {"hit_damage_+%_vs_unique_enemies", 20}, "Improves hits against unique targets."},
      {"30998", 8, ~w(ambush)a, {"ambushing_skill_damage_+%", 20}, "Increases damage while ambushing."}
    ],
    "Duelist2" => [
      {"39210", 48, ~w(strike)a, {:grant, "HonourboundBladeEmpowermentPlayer"},
       "Gain Valour near rare or unique enemies or by spending Glory. Your strikes can release Waves of Justice."},
      {"14460", 22, ~w(strike)a, {"honourbound_blade_gain_shrine_buff_for_x_seconds_when_honourbound", 20},
       "Becoming Honourbound grants a random Shrine buff for 20 seconds. Its effect varies."},
      {"7040", 32, ~w(attack)a, {:grant, "MountedChargePlayer"},
       "Build Glory with attacks. Liberator’s Chariot spends it and plants a Banner after the charge."},
      {"52121", 38, [{:either, :glory, :attack}], {"skill_glory_gain_per_2_seconds", 3},
       "Glory skills such as Liberator’s Chariot also recharge between attacks."},
      {"60095", 27, ~w(shield)a, {"gain_guard_equal_to_%_of_damage_blocked_on_block", 25},
       "Blocking grants Guard based on the damage blocked."}
    ],
    "Huntress2" => [
      {"39887", 48, ~w(tame)a, {:mechanic, "39887"},
       "Tame Beast can capture a unique Beast. Its possessed Spirit changes every 20 seconds."},
      {"62743", 40, ~w(companion)a, {:grant, "WildProtectorPlayer"},
       "The Bear Spirit fights alongside other companions without using a companion slot. Check reservation separately."},
      {"765", 44, ~w(companion weapon spirit)a, {"weapon_damage_%_granted_to_companions", 60},
       "Your companions’ attacks gain 60% of your main hand weapon’s damage as added damage."},
      {"41401", 34, ~w(attack elemental)a, {:grant, "VividStampedePlayer"},
       "Move to build Wisps, then attack to release Vivid Stampede."},
      {"27773", 24, ~w(attack elemental)a, {"vivid_stag_damage_%_final_per_cascade", 20},
       "Later Vivid Stampede cascades deal more damage."},
      {"46070", 23, ~w(projectile_hit dodge)a, {:grant, "PrimalBountyPlayer"},
       "Dodge with an Owl Feather to empower the next projectile skill."}
    ],
    "Huntress1" => [
      {"55796", 40, ~w(hit)a, {"damage_+%_final_against_bloodlusting_enemies", 25},
       "Reveal a rare or unique enemy’s weakness. Damage increases while it is open."},
      {"35187", 24, ~w(hit)a, {"skill_speed_+%_against_bloodlusting_enemies", 40},
       "Gain skill and movement speed near an open weakness."},
      {"9294", 32, ~w(attack critical)a, {"gain_additional_crit_chance_from_%_chance_to_hit_over_100", 25},
       "Excess chance to hit adds critical hit chance. Check accuracy against the target."},
      {"41008", 29, ~w(attack critical weapon non_fire)a,
       {"real_weapon_attack_added_physical_damage_%_of_weapon_item_accuracy", 25},
       "Weapon accuracy adds physical damage. Check the actual weapon roll."}
    ],
    "Ranger1" => [
      {"5817", 44, [:mirage], {:encounter, "5817"},
       "Fire a projectile attack to trigger Mirage Deadeye. Its separate attack cannot spend your charges."},
      {"37336", :reserve, [], {"chance_to_gain_1_more_frenzy_charge_%", 50},
       "You need a personal source of Frenzy Charges for the chance to gain an additional charge."},
      {"12033", 40, ~w(additional_projectile)a, {"number_of_additional_projectiles", 1},
       "Fire an additional projectile. Actual hits depend on the target and positioning."},
      {"30", 38, ~w(manual_use)a, {"gain_tailwind_stack_on_skill_use", 1},
       "Using a skill builds Tailwind. Continuous uptime depends on the encounter."}
    ],
    "Huntress3" => [
      {"4891", 15, ~w(active)a, %{"num_charm_slots" => 1, "primalist_charm_charges_gained_+%_final" => 20},
       "Gain a charm slot and 20% more charm charges."},
      {"30233", 18, ~w(active life)a, {:mechanic, "30233"},
       "Ritual Sacrifice uses a rare corpse or costs 20% of Life. No specific random modifier is assumed."},
      {"37046", 35, [{:either, :hit, :procession}], {:grant, "BloodBoilPlayer"},
       "Nearby enemies accumulate Blood Boils. The death effect needs a kill."},
      {"62804", 22, [{:either, :procession, :hit}],
       %{"immune_to_corrupted_blood" => 1, "life_recovery_rate_+%_per_5%_missing_life" => 10},
       {:life, "Recover life faster as life falls and gain immunity to Corrupted Blood.",
        "Gain immunity to Corrupted Blood. With Life fixed at one, do not count on faster recovery."}}
    ],
    "Shadow2" => [
      {"52001", 40, [:detonation], {"ascendancy_infiltrator_damage_+%_final_if_detonated_by_detonator", 20},
       "Use a Detonator to trigger a gas cloud or grenade. The detonated skill deals 20% more damage."},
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
      {"54838", 38, ~w(projectile_hit immobilise)a, {"all_projectile_damage_can_pin", 1},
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
      {"37078", 32, ~w(hit kills non_fire)a, {"witchhunter_chance_to_explode_enemies_for_100%_of_life_as_physical", 10},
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
      {"30115", 44, [:hulking], {:mechanic, "30115"},
       "Hulking Form adds 50% effect to small passives. Each bonus rounds separately. Travel attributes and Ascendancy nodes stay unchanged."},
      {"60634", 1, [:hulking], {:mechanic, "60634"},
       "Colossal Capacity opens the path to Hulking Form. The extra inventory space grants no combat bonus."},
      {"42275", 35, ~w(slam)a, {"your_slam_aftershock_chance_%", 35},
       "Slams you use yourself can cause an Aftershock."},
      {"3762", 37, ~w(slam)a, {"ancestral_slam_every_other_slam", 1},
       "Every second slam you use yourself gains Ancestral Boost."},
      {"59372", 29, ~w(heavy_stun immobilise)a,
       %{"crushing_blow" => 1, "titan_damage_+%_final_against_heavy_stunned_enemies" => 25},
       "Crushing Blows help Heavy Stun enemies. Damage increases while they are stunned."},
      {"59540", 32, [:non_fissure_slam], {"num_cascade_aftershocks_every_third_slam", 3},
       "Every third slam you use that creates no fissures adds three Aftershocks ahead and to the sides. Extra hits on the same enemy are not guaranteed."},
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
       "Build Jade each second and spend it on Encase in Jade."},
      {"47097", 31, ~w(warcry)a,
       %{
         "corpses_in_your_area_of_effect_explode_dealing_%_maximum_life_physical_damage_on_warcry" => 25,
         "warcries_bypass_cooldown" => 1
       }, "Warcries skip their cooldown and can explode nearby corpses. Explosions need a corpse."}
    ],
    "Warrior3" => [
      {"22541", :reserve, ~w(elemental)a, {:grant, "MetaCastFireSpellOnHitPlayer"},
       "Socket a fire spell in Fire Spell on Hit. Melee attack hits build Energy while it is active."},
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
      {"8867", 37, [:active, {:either, :spell, :mana}], {"base_should_have_arcane_surge_from_stat", 1},
       {:mana, "Arcane Surge is always active. It improves Mana regeneration and cast speed.",
        "Arcane Surge still improves cast speed with Blood Magic."}},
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
      {"34207", 19, ~w(hit elemental)a, {:grant, "SummonFireDjinnPlayer"},
       "Ruzhan strikes when you use a damaging skill, with a four-second cooldown. Command him to cast fire spells."},
      {"32705", 16, ~w(active)a, {:grant, "SummonWaterDjinnPlayer"},
       "Summon Navira and command her to restore you and your allies."},
      {"13289", 14, ~w(active)a, {:grant, "SummonSandDjinnPlayer"},
       "Summon Kelari and command him to attack. He only acts on command."},
      {"36891", :reserve, ~w(active)a, {"ascendancy_non_unique_jewel_radius_+%", 40},
       "Equip a non-unique Time-Lost Jewel to benefit from the increased radius."},
      {"46091", 32, ~w(active es)a, {"energy_shield_recharge_starts_X_ms_sooner", 1000},
       "Recharge starts sooner and becomes faster at low energy shield."},
      {"56857", 30, ~w(active es)a, {"current_energy_shield_%_as_physical_damage_reduction", 60},
       "Current energy shield contributes to armour against physical damage."}
    ],
    "Witch1" => [
      {"17754", 32, ~w(active)a, {:grant, "SummonInfernalHoundPlayer"},
       "Summon an Infernal Hound to fight nearby. Check any reservation added by supports."},
      {"10694", 27, ~w(active)a, {"number_of_infernal_familiars_allowed", 2}, "Summon two additional Infernal Hounds."}
    ],
    "Witch2" => [
      {"52703", 27, ~w(spell_hit sanguimancy life non_fire damage_over_time)a, {:mechanic, "52703"},
       "Vitality Siphon can keep leeching at full Life. Store recovery from leech and Life Remnants in Blood Reservoir, then expel it near enemies. Its physical damage over time is unscalable."},
      {"31223", 31, ~w(active life sanguimancy body_es)a, {"gain_%_life_from_body_es", 100},
       "Crimson Power grants Life from the Energy Shield on your equipped body armour."},
      {"26383", 37, ~w(critical_spell_hit sanguimancy)a, {:mechanic, "26383"},
       "Sets base spell critical hit chance to 15%. Triggered spells must still hit."},
      {"56162", 28, ~w(active life sanguimancy)a, {:mechanic, "56162"},
       "Delays 25% of Life lost to hits over four seconds. You still need to recover it."},
      {"27667", 38, ~w(curse sanguimancy)a, {:mechanic, "27667"},
       "Your curses suppress enemy life regeneration and reserve some of their life."},
      {"23416", 36, ~w(spell_hit sanguimancy life)a, {:mechanic, "23416"},
       "Spell hits can leech life. Leech needs a target and time to recover."}
    ],
    "Witch3b" => [
      {"23352", {:non_fire, 32, :reserve}, ~w(curse kills)a,
       %{
         "explode_cursed_enemies_for_25%_life_as_physical_on_kill_chance_%" => 33,
         "allies_in_presence_have_explode_cursed_enemies_for_25%_life_as_physical_on_kill_chance_%" => 33
       }, "Kills on cursed enemies can cause physical explosions."}
    ],
    "Witch3" => [
      @incessant,
      {"23352", {:non_fire, 32, :reserve}, ~w(curse kills)a,
       %{
         "explode_cursed_enemies_for_25%_life_as_chaos_on_kill_chance_%" => 33,
         "allies_in_presence_have_explode_cursed_enemies_for_25%_life_as_chaos_on_kill_chance_%" => 33
       }, "Kills on cursed enemies can cause chaos explosions."}
    ],
    "Druid1" => [
      {"37782", 35, ~w(fate_spell)a, {:mechanic, "37782"},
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
      {"28745", 32, ~w(apocalypse_hit elemental)a, {:mechanic, "28745"},
       "Build 100 Glory by hitting with elemental damage. Activate Apocalypse to trigger elemental skills while the buff lasts."},
      {"62523", 34, ~w(hit elemental)a, {:mechanic, "62523"},
       "Gain extra damage of a random element and apply Exposure to nearby enemies."},
      {"16204", 22, ~w(persistent spirit)a, {:mechanic, "16204"},
       "Empty charm slots can supply Spirit. Count only slots left empty."}
    ],
    "Monk1" => [
      {"39552", 12, ~w(active)a, {"enable_chakras", 1},
       "Adds rune-only sockets for your helmet, body armour, gloves and boots. Choose the runes separately."},
      {"41751", 27, [:combo], {"additional_combo_gain_on_hit", 1},
       "Gain additional Combo when you build Combo. Use a finisher to spend it."},
      {"61586", 29, [:combo], {"can_gain_combo_from_any_attack_hit", 1},
       "Attack hits can build Combo across weapon sets."},
      {"51546", 26, ~w(hit immobilise)a, {"chance_%_to_gain_one_stone_skin_stack_on_immobilising", 100},
       "Immobilise enemies to gain Mountain’s Teachings."}
    ],
    "Monk2" => [
      {"12876", {:body_es, 18, :reserve}, ~w(active es)a, {:grant, "MeditatePlayer"},
       "Channel Meditate to recharge and overflow Energy Shield. Taking damage ends the channel."},
      {"63236", :reserve, [],
       %{"ascendancy_energy_generated_+%_final" => 35, "reservation_efficiency_+%_of_meta_skills" => 50},
       "Use a Meta skill that builds Energy or reserves Spirit. Its trigger still has to work."},
      {"23587", {:non_fire, 32, :reserve}, ~w(hit elemental)a,
       %{"non_skill_base_all_damage_%_to_gain_as_cold" => 15, "create_chilling_ground_on_freeze" => 1},
       {:non_fire, "Gain extra cold damage. Freezing an enemy creates Chilled Ground.",
        "Opens the next Elemental Damage passive. With Avatar of Fire, no extra cold damage is assumed."}},
      {"7621", {:non_fire, 32, :reserve}, ~w(hit elemental)a,
       %{"non_skill_base_all_damage_%_to_gain_as_lightning" => 15, "chance_%_to_create_shocking_ground_on_shock" => 25},
       {:non_fire, "Gain extra lightning damage. Shock can create Shocked Ground.",
        "Opens the next Elemental Damage passive. With Avatar of Fire, no extra lightning damage is assumed."}},
      {"63713", 30, ~w(elemental_critical_hit critical elemental)a,
       {"critical_strikes_ignore_positive_elemental_resistances", 1},
       "Critical hits ignore non-negative elemental resistance."},
      {"52448", 43, ~w(melee critical elemental)a, {"trigger_wild_strike_on_attack_crit", 1},
       "Melee critical hits trigger Elemental Expression."}
    ],
    "Monk3" => [
      {"34817", 56, [:dreamer], {:encounter, "34817"},
       "Activate Herald of Chayula. Build Decay with your attack hits and use Dreamer's Wrath on a living enemy."},
      {"34567", 38, [{:either, :dreamer, :chaos_hit}], {:grant, "ArchonOfChayulaPlayer"},
       "Chaos hits can build Glory. Use Archon at 100 Glory. Check the actual time to charge it."},
      {"31116", 24, [:attack, :dodge, :non_fire], {:grant, "VoidIllusionPlayer"},
       "Dodge rolling creates a short-lived Shade. Its explosion requires an enemy hit to destroy it."},
      {"50098", 33, ~w(active)a, {:grant, "IntoTheBreachPlayer"},
       "Open a Breach to collect Flames of Chayula. Check any reservation added by supports."},
      {"52395", 30, ~w(active)a, %{"remnant_effect_+%" => 50, "remnant_pickup_range_+%" => 50},
       "Remnants become stronger and easier to collect."}
    ]
  }

  def criteria do
    for {branch, rules} <- @rules, {key, _, needs, proof, _} <- rules, do: {branch, key, needs, proof}
  end

  def evidence do
    for {branch, key, _, proof} <- criteria(), do: {branch, key, proof}
  end

  # Incessant Cacophony is a shared socket. Audit the export once under
  # Lich, but evaluate it after either version of the explosion passive.
  defp rules("Witch3b"), do: [@incessant | @rules["Witch3b"]]
  defp rules(asc), do: Map.get(@rules, asc, [])

  def reasons(asc, use) do
    for {key, rank, needs, evidence, reason} <- rules(asc),
        Enum.all?(needs, &eligible?(&1, use)) do
      {key, value(rank, use), evidence, value(reason, use)}
    end
  end

  # These effects have a useful upside even if the player needs to
  # supply a trigger later. Only relax the listed trigger, never a hard
  # constraint such as a weapon, Spirit, or an incompatible passive.
  # A reserve has zero interaction score and cannot justify a build.
  @optional %{
    "12799" => [:hit],
    "7040" => [:attack],
    "62743" => [:companion],
    "41401" => [:attack],
    "46070" => [:projectile_hit],
    "55796" => [:hit],
    "30" => [:manual_use],
    "37046" => [:hit],
    "62804" => [:hit],
    "27091" => [:shroud],
    "58418" => [:cooldown],
    "15044" => [:persistent_buff],
    "44746" => [:hit],
    "61973" => [:hit],
    "3704" => [:hit],
    "30996" => [:supports],
    "59372" => [:heavy_stun],
    "58704" => [:hit],
    "47097" => [:warcry],
    "8867" => [:spell],
    "3605" => [:cooldown],
    "34207" => [:hit],
    "23352" => [:curse, :kills],
    "62523" => [:hit],
    "16204" => [:persistent],
    "41751" => [:combo],
    "61586" => [:combo],
    "63713" => [:elemental_critical_hit],
    "7621" => [:hit],
    "23587" => [:hit]
  }

  @conditions %{
    "41751" => "Pair a Strike with a skill that spends Combo to gain the extra Combo.",
    "61586" => "Add a skill that spends Combo before relying on hits across weapon sets.",
    "8867" => "Use a spell to benefit from cast speed. Mana regeneration needs a Mana pool.",
    "7040" =>
      "Liberator’s Chariot needs full Glory. Player attacks can supplement passive Glory gain. Companion hits cannot charge it.",
    "27091" => "Blind enemies to reduce their critical hit chance and gain Stolen Sight in their presence.",
    "22541" =>
      "Fire Spell on Hit needs a socketed fire spell and melee attack hits to build Energy. Check any reservation added by supports.",
    "62523" => "Use a damaging hit to gain extra damage of a random element.",
    "58418" => "Use skills with cooldowns to benefit from faster recovery and an additional non-instant use.",
    "23352" =>
      {:non_fire, "Curse enemies before killing them to enable explosions. This needs kills.",
       "Opens the next Curse Area passive. Explosions need kills on cursed enemies by you or nearby allies. With Avatar of Fire, no explosion damage is assumed."}
  }

  def reserves(asc, use) do
    for {key, rank, needs, proof, reason} <- rules(asc),
        triggers = Map.get(@optional, key, []),
        rank == :reserve or triggers != [] or :active in needs,
        potential = Enum.reduce(triggers, %{use | active: true}, &Map.put(&2, &1, true)),
        Enum.all?(needs, &eligible?(&1, potential)),
        do: {key, 0, proof, value(Map.get(@conditions, key, reason), use)}
  end

  defp eligible?({:either, first, second}, use), do: Map.fetch!(use, first) or Map.fetch!(use, second)
  defp eligible?(condition, use), do: Map.fetch!(use, condition)

  defp value({condition, yes, no}, use) do
    if Map.fetch!(use, condition), do: yes, else: no
  end

  defp value(fixed, _), do: fixed
end
