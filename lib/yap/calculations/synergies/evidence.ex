defmodule Yap.Calculations.Synergies.Evidence do
  @moduledoc """
  Reviewed gem identities and the claims a sequence relies on. The keys
  used for sockets are stable across the two installed exports. Check
  them against their actual granted effect on the selected revision.
  Missing or changed evidence cannot unlock a step or an automatic link.
  """
  alias Yap.Calculations.Mechanics.{Checks, Support, Values}
  alias Yap.Gems.Scaling

  # Some interactions (for instance the event that produces Ignited
  # Ground) are only distinguished by the description on this exact gem.
  # Use structured stats on the named part wherever they are available.
  @checks %{
    "SkillGemDespair" => {"DespairPlayer", "lowering their Chaos Resistance", [{"curse_delay_duration_ms", 1500}]},
    "SkillGemWhirlingBlades" => {"WhirlingBladesPlayer", "When Ambushing", [{"inflict_impale_X_times_on_hit", 1}]},
    "SkillGemEtherealKnives" =>
      {"EtherealKnivesPlayer", "The spectral knives do not Hit targets or deal damage",
       [{"base_is_projectile", 1}, {"EtherealKnivesStealthPlayer", "display_statset_no_hit_damage", 1}]},
    "SkillGemShroud" => {"ShroudPlayer", "enter Stealth", [{"shadow_smoke_bomb_travel_distance", 45}]},
    "SkillGemGrimBargain" =>
      {"GrimBargainPlayer", "when you Critically Hit",
       [{"skill_buff_grants_base_darkness_regeneration_per_minute_if_have_crit_recently", 180}]},
    "SkillGemEclipse" =>
      {"EclipsePlayer", "every Attack you make counts as being used from Stealth", [{"base_deal_no_damage", 1}]},
    "SkillGemLightningArrow" =>
      {"LightningArrowPlayer", "Chaining Lightning beams",
       [
         {"LightningArrowArcPlayer", "number_of_chains", 2},
         {"LightningArrowArcPlayer", "is_source_of_chaining_lightning_damage", 1},
         {"LightningArrowArcPlayer", "skill_lightning_rod_burst_delay_ms_override_on_damaging_lightning_rod", 100},
         {"active_skill_base_physical_damage_%_to_convert_to_lightning", 80}
       ]},
    "SkillGemLightningRod" =>
      {"LightningRodPlayer", "Chaining Lightning beams can Chain to it",
       [
         {"lightning_rod_number_of_chains_allowed", 8},
         {"base_skill_effect_duration", 20000},
         {"number_of_lightning_rods_allowed", 10}
       ]},
    "SkillGemHeraldOfThunder" =>
      {"HeraldOfThunderPlayer", "killing Shocked enemies with a non-Herald Attack Hit",
       [{"HeraldOfThunderOnKillPlayer", "never_shock", 1}]},
    "SkillGemPermafrostBolts" =>
      {"PermafrostBoltsAmmoPlayer", "potent at Freezing enemies",
       [
         {:granted, "PermafrostBoltsPlayer", "PermafrostBoltsPlayer",
          "active_skill_base_physical_damage_%_to_convert_to_cold", 80}
       ]},
    "SkillGemFragmentationRounds" =>
      {"FragmentationRoundsAmmoPlayer", "Consume the Freeze and cause an explosion",
       [
         {:granted, "FragmentationRoundsPlayer", "FragmentationRoundsPlayer", "never_freeze", 1},
         {:granted, "FragmentationRoundsPlayer", "FragmentationRoundsFreezeShatterPlayer",
          "active_skill_base_physical_damage_%_to_convert_to_cold", 100}
       ]},
    "SkillGemContagion" =>
      {"ContagionPlayer", "it spreads itself, Curses, and other Chaos damage over time Debuffs",
       [{"spell_damage_modifiers_apply_to_skill_dot", 1}]},
    "SkillGemEssenceDrain" =>
      {"EssenceDrainPlayer", "Chaos damage over time debuff",
       [{"EssenceDrainDotPlayer", "spell_damage_modifiers_apply_to_skill_dot", 1}]},
    "SkillGemFrostbolt" => {"FrostboltPlayer", "explodes on colliding with terrain", [{"base_is_projectile", 1}]},
    "SkillGemIceNova" =>
      {"IceNovaPlayer", "originate from the Frostbolt", [{"ice_nova_number_of_frost_bolts_to_cast_on", 1}]},
    "SkillGemEarthquake" => {"EarthquakePlayer", "Jagged Ground erupts", [{"can_create_jagged_ground", 1}]},
    "SkillGemShockwaveTotem" =>
      {"ShockwaveTotemPlayer", "Jagged Ground erupts when hit by this Slam",
       [
         {"cannot_create_jagged_ground", 1},
         {:granted, "ShockwaveTotemQuakePlayer", "ShockwaveTotemJaggedQuakePlayer", "skill_used_by_totem", 1}
       ]},
    "SkillGemVolcano" =>
      {"VolcanoPlayer", "Slamming it will cause another Projectile spray",
       [{"VolcanoSlamPlayer", "volcano_slam_unscalable_limit", 10}]},
    "SkillGemRollingMagma" =>
      {"RollingMagmaPlayer", "Volcanos will activate them as though they were Slammed",
       [{"display_projectiles_chain_when_impacting_ground", 1}]},
    "SkillGemFuriousSlam" =>
      {"FuriousSlamPlayer", "Shapeshift into a Bear and Slam the ground",
       [{"FuriousSlamEnragedPlayer", "can_create_jagged_ground", 1}]},
    "SkillGemWolfPounce" =>
      {"WolfPouncePlayer", "Predator's Mark will be Triggered targeting the highest Rarity enemy Hit",
       [
         {:granted, "WolfPounceMarkPlayer", "WolfPounceMarkPlayer", "secondary_skill_triggered_by_primary_skill_of_gem",
          1}
       ]},
    "SkillGemWolfCrossSlash" =>
      {"WolfCrossSlashPlayer", "Hitting a Marked enemy with both gouges will Activate the Mark",
       [{"WolfCrossSlashMarkConsumedPlayer", "wolf_pounce_mark_shockwave_delay_ms", 150}]},
    "SkillGemDarkEffigy" =>
      {"DarkEffigyPlayer", "afflicted by Chaos damage over time Debuffs",
       [
         {"base_skill_summons_spell_casting_totems", 1},
         {:granted, "DarkEffigyProjectilePlayer", "DarkEffigyProjectilePlayer", "skill_used_by_totem", 1}
       ]},
    "SkillGemFlameWall" =>
      {"FlameWallPlayer", "Projectiles fired through the wall by you and Allies deal added Fire damage",
       [{"FlameWallProjectileBuffPlayer", "firewall_attached_projectile_effect_mtx", 1}]},
    "SkillGemTempestFlurry" =>
      {"TempestFlurryPlayer", "fourth use performs a Final Strike",
       [
         {"active_skill_base_physical_damage_%_to_convert_to_lightning", 60},
         {"TempestFlurryPlayerFinalStrike", "active_skill_shock_chance_+%_final", 100},
         {"TempestFlurryPlayerFinalStrike", "active_skill_base_physical_damage_%_to_convert_to_lightning", 100}
       ]},
    "SkillGemSiphoningStrike" =>
      {"SiphoningStrikePlayer", "grant you a Power Charge",
       [{"base_consume_enemy_shock_on_hit", 1}, {"never_shock", 1}]},
    "SkillGemFallingThunder" =>
      {"FallingThunderPlayer", "Consumes your Power Charges",
       [
         {"FallingThunderProjectilePlayer", "zero_projectiles_if_no_power_charges", 1},
         {"FallingThunderProjectilePlayer", "lightning_strike_base_number_of_projectiles_per_power_charge", 3}
       ]},
    "SkillGemBloodiedBlade" =>
      {"ChannelledBloodiedBladePlayer", "or Blood Stance if it Consumed Parried or expended a Frenzy Charge",
       [{:granted, "ReadiedStancePlayer", "ReadiedStancePlayer", "base_deal_no_damage", 1}]},
    "SkillGemChargedSlash" =>
      {"ChargedSlashPlayer", "If used from Ready Stance",
       [
         {"ChargedSlashReadyStancePlayer", "never_shock", 1},
         {"ChargedSlashReadyStanceBeamPlayer", "never_shock", 1},
         {"ChargedSlashReadyStanceBeamPlayer", "number_of_chains", 3}
       ]},
    "SupportGemGlaciation" =>
      {"SupportFreezePlayer", nil, [{"support_hypothermia_hit_damage_freeze_multiplier_+%_final", 50}]},
    "SupportGemConduction" => {"SupportShockPlayer", nil, [{"support_conduction_chance_to_shock_+%_final", 100}]},
    "SupportGemPrimalArmament" =>
      {"SupportElementalArmamentPlayer", nil, [{"support_attack_skills_elemental_damage_+%_final", 20}]},
    "SupportGemMagnifiedEffect" => {"SupportMagnifiedAreaPlayer", nil, [{"base_skill_area_of_effect_+%", 35}]},
    "SupportGemMartialTempo" => {"SupportRapidAttacksPlayer", nil, [{"attack_speed_+%", 15}]},
    "SupportGemNimbleReload" => {"SupportNimbleReloadPlayer", nil, [{"reload_speed_+%", 60}]},
    "SupportGemArcaneTempo" => {"SupportRapidCastingPlayer", nil, [{"base_cast_speed_+%", 15}]},
    "SkillGemTwister" =>
      {"TwisterPlayer", "Consumes the Whirlwind",
       [
         {"twister_consumes_wind_storm", 1},
         {"twister_damage_+%_final_per_whirling_slash_stage", 80},
         {"twister_gain_%_elemental_damage_of_corresponding_type", 50},
         {"twister_hit_interval_ms", 1000}
       ]},
    "SkillGemWhirlingSlash" =>
      {"WhirlingSlashPlayer", "Leaving the area collapses the storm",
       [{"WhirlingSlashSandstormPlayer", "sandstorm_swipe_max_stages", 3}]},
    "SkillGemWhirlwindLance" =>
      {"WhirlwindLancePlayer", "Entering the Whirlwind collapses it",
       [{"WhirlwindLanceStormPlayer", "windstorm_base_maximum_number_of_storms", 6}]},
    "SkillGemExplosiveSpear" =>
      {"ExplosiveSpearPlayer",
       "Consumes a Frenzy Charge if you have one to explode immediately, dealing more damage in a cross-shaped area and creating Ignited Ground",
       []},
    "SkillGemCombatFrenzy" =>
      {"CombatFrenzyPlayer", "grants you a Frenzy Charge when you Freeze, Electrocute or Pin an enemy", []},
    "SupportGemPin" =>
      {"SupportPinPlayer", "Physical damage to Pin",
       [{"support_pin_physical_damage_can_pin", 1}, {"support_pin_buildup_pin_instead_of_stun", 1}]},
    "SupportGemScattershotTwo" =>
      {"SupportMultishotPlayerTwo", nil,
       [
         {"number_of_additional_projectiles", 2},
         {"support_multiple_damage_+%_final", -25},
         {"support_scattershot_skill_speed_+%_final", -20}
       ]},
    "SupportGemPersistence" =>
      {"ProlongedDurationSupportPlayer", nil, [{"support_more_duration_skill_effect_duration_+%_final", 30}]},
    "SupportGemPerpetualCharge" => {"SupportPerpetualChargePlayer", nil, [{"charge_skip_consume_chance_%", 25}]},
    "SupportGemCatalysingElements" =>
      {"SupportCatalysingElementsPlayer", "boosted by an allied Elemental Ground Surface",
       [
         {"support_catalysing_elements_triggers_elemental_discharge", 1},
         {:granted, "TriggeredCatalysingDischargeAttackPlayer", "TriggeredCatalysingDischargeFireAttackPlayer",
          "skill_triggered_by_support_which_grants_it", 1}
       ]},
    "SupportGemRetort" =>
      {"SupportFrenziedRipostePlayer", "Consume the Parried Debuff",
       [{"consume_parry_debuff_on_hit_to_gain_X_frenzy_charges", 1}]},
    "SupportGemLunarBombardment" =>
      {"SupportLunarBombardmentPlayer", "Generating a Frenzy Charge with Supported Skills",
       [
         {"support_on_frenzy_charge_gain_next_X_attacks_trigger_empowered_moonbeam_on_use", 1},
         {:granted, "TriggeredLunarBombardmentPlayer", "TriggeredLunarBombardmentPlayer",
          "active_skill_base_physical_damage_%_to_convert_to_cold", 100}
       ]},
    "SkillGemLightningSpear" =>
      {"LightningSpearPlayer", nil, [{"active_skill_base_physical_damage_%_to_convert_to_lightning", 80}]},
    "SupportGemLightningInfusion" =>
      {"SupportAddedLightningDamagePlayer", nil,
       [
         {"non_skill_base_all_damage_%_to_gain_as_lightning", 25},
         {"support_cold_and_fire_damage_+%_final", -50}
       ]},
    "SkillGemViperStrike" => {"ViperStrikePlayer", "Poisons enemies", [{"global_poison_on_hit", 1}]},
    "SkillGemVipersBite" =>
      {"VipersBitePlayer", "all regular Poison on the target is transformed into Necrotic Poison", []},
    "SkillGemHeraldOfPlague" =>
      {"HeraldOfPlaguePlayer", "killing a Poisoned enemy spreads its Poison", [{"base_deal_no_damage", 1}]},
    "SkillGemWolfPack" => {"WolfPackPlayer", "summon a Pack of Wolf Companions", []},
    "SkillGemTameBeast" => {"TameBeastPlayer", "summon the Beast as a Reviving Companion", []},
    "SkillGemRhoaMount" => {"RhoaMountPlayer", "mount while you're wielding a Bow or Spear", []},
    "SupportGemMeatShield" =>
      {"SupportMeatShieldPlayer", nil,
       [
         {"support_minion_defensive_stance_minion_damage_taken_+%_final", -35},
         {"support_meat_shield_minion_damage_+%_final", -35}
       ]},
    "SupportGemFeedingFrenzy" =>
      {"SupportFeedingFrenzyPlayer", nil,
       [{"feeding_frenzy_minion_damage_taken_+%_final", 20}, {"feeding_frenzy_minion_damage_+%_final", 30}]}
  }

  @shared_supports ~w(SupportGemSwiftAffliction SupportGemDeadlyPoisonTwo SupportGemComorbidity)
  def keys, do: Map.keys(@checks) ++ @shared_supports

  # Call only after a match. Secondary stat sets and granted spells
  # cannot be attributed to the primary part of a socket.
  def primary_inputs(key) do
    {_, _, checks} = Map.fetch!(@checks, key)
    for {stat, _} <- checks, do: stat
  end

  @parry "Metadata/Items/Gem/SkillGemParry"
  @shields ~w(Buckler Targe)

  def allows_ammo?(implicits), do: "CannonBowImplicitCannotUseAmmoSkills1" not in implicits

  # A standing melee attack can carry the Projectile tag for a second
  # action gated behind Readied Stance or a Power Charge. The tag still
  # matters for restrictions, but cannot prove a projectile was fired.
  def conditional_projectiles?(types) do
    "Melee" in types and "ProjectilesNotFromUser" in types and
      ("ReadiedSkill" in types or "SkillConsumesPowerChargesOnUse" in types)
  end

  # For ammunition the manually used effect loads the crossbow. The
  # paired CrossbowSkill is the actual attack, not a triggered spell.
  def projectile_attack?(effects, mode, ammo? \\ true)

  def projectile_attack?([%{"active_skill" => %{"types" => types} = active} | rest], mode, ammo?) when is_list(types) do
    needed = if mode == :player, do: ~w(Attack Projectile ProjectilesFromUser), else: ~w(Attack Projectile)

    cond do
      mode == :unconditional and conditional_projectiles?(types) ->
        false

      mode == :player and active["is_manually_casted"] != true ->
        false

      "CrossbowAmmoSkill" in types ->
        ammo? and
          Enum.any?(rest, fn effect ->
            fired = effect["active_skill"]["types"] || []
            Enum.all?(["CrossbowSkill" | needed], &(&1 in fired))
          end)

      true ->
        Enum.all?(needed, &(&1 in types))
    end
  end

  def projectile_attack?(_, _, _), do: false

  def parry_shields, do: @shields

  def grants_parry?(%{type: type} = item) when type in @shields do
    if item.unique do
      "Grants Skill: Parry" in item.effects
    else
      "BucklerImplicitDisplayParry1" in item.implicits
    end
  end

  def grants_parry?(_), do: false

  def dependencies("SupportGemRetort"), do: [@parry]
  def dependencies(_), do: []

  def verified(gems, revision, keys) do
    with {:ok, %{"patch" => patch}} <- Yap.Gems.fetch(revision),
         true <- Yap.Calculations.Mechanics.Release.reviewed_gems?(revision, patch) do
      ids = for key <- Enum.uniq(keys), id = gems[key]["id"], do: id
      ids = Enum.flat_map(Enum.uniq(keys), &dependencies/1) ++ ids
      scaling = Scaling.reviewed(revision, ids)
      MapSet.new(Enum.filter(keys, &matches?(&1, gems[&1], scaling)))
    else
      _ -> MapSet.new()
    end
  end

  def matches?(key, gem, scaling) when key in @shared_supports do
    not is_nil(Support.socket(key, gem, scaling))
  end

  def matches?(key, gem, scaling) do
    with {effect, clause, stats} <- @checks[key],
         %{"id" => id} <- gem,
         true <- id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key],
         %{"effects" => [%{"id" => ^effect} = primary | _] = effects} <- scaling[id],
         true <- Checks.socket?(gem, effects),
         true <- Checks.verified?(key, effects),
         true <- key != "SupportGemRetort" or parry?(scaling[@parry]),
         true <- is_nil(clause) or String.contains?(gem["description"] || "", clause) do
      Enum.all?(stats, fn
        {stat, value} ->
          constant?(primary, effect, stat, value)

        {part, stat, value} ->
          constant?(primary, part, stat, value)

        {:granted, key, part, stat, value} ->
          Enum.any?(effects, &(&1["id"] == key and is_map(&1["active_skill"]) and constant?(&1, part, stat, value)))
      end)
    else
      _ -> false
    end
  end

  defp parry?(%{"effects" => [%{"id" => "ParryPlayer", "active_skill" => active} = effect | _]}) do
    "AppliesParried" in (active["types"] || []) and
      @shields -- (active["weapon_restrictions"] || []) == [] and
      constant?(effect, "ParryPlayer", "base_skill_applies_parry", 1)
  end

  defp parry?(_), do: false

  defp constant?(primary, part, stat, value) do
    Values.constants(primary, part)[stat] == value
  end
end
