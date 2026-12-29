defmodule Yap.Calculations.Mechanics.Checks do
  @moduledoc """
  Evidence shared by discovery and encounter calculations. Each check is
  scoped to a single provider, including secondary parts. A support in
  another row cannot supply a missing trigger. These are capabilities,
  not a claim that the event has happened or that a build can sustain it.
  """

  import Yap.Calculations.Interactions.Context, only: [constant?: 3, value: 3]

  # Both socket metadata and private scaling come from the same feed.
  # Agreement alone cannot tell us whether a support still works on the
  # reviewed host. Preserve the order of the game's type expressions.
  @hit {["Hit"], [], []}
  @minion {["CreatesMinion"], ["MinionsAreUndamagable"], []}
  @doom_exclusions ~w(UsedByProxy Triggered Persistent Aura)
  @doom {["AppliesCurse"], @doom_exclusions, []}
  @support_types %{
    "SupportPinPlayer" => @hit,
    "SupportDeadlyPoisonPlayerTwo" => @hit,
    "SupportEscalatingPoisonPlayer" => @hit,
    "SupportFreezePlayer" => @hit,
    "SupportShockPlayer" => @hit,
    "SupportAddedLightningDamagePlayer" => @hit,
    "SupportMeatShieldPlayer" => @minion,
    "SupportFeedingFrenzyPlayer" => @minion,
    "SupportConcealPlayer" => {["GrantsStealth"], [], []},
    "SupportGloryOnKillPlayer" => {["CanGainGlory"], [], []},
    "ViciousHexSupportPlayer" => @doom,
    "SupportImpendingDoomTwoPlayer" => @doom,
    "SupportDoedresUndoingPlayer" => {["AppliesCurse"], [], ["Limit"]},
    "SupportFocusedCursePlayer" => {["AppliesCurse"], [], []},
    "SupportElementalArmamentPlayer" => {~w(Attack Hit AND), [], []},
    "SupportMagnifiedAreaPlayer" => {~w(Area MinionsCanExplode), [], []},
    "SupportSwiftAfflictionPlayer" => {~w(Hit DamageOverTime), [], []},
    "SupportRapidAttacksPlayer" => {["Attack"], ~w(Herald NoAttackOrCastTime), []},
    "SupportNimbleReloadPlayer" => {~w(CrossbowAmmoSkill CrossbowSkill), [], []},
    "SupportRapidCastingPlayer" => {["Spell"], ~w(Instant FixedCastTime NoAttackOrCastTime), []},
    "SupportMultishotPlayerTwo" => {~w(Projectile ProjectileNumber), ["ProjectilesNumberModifiersNotApplied"], []},
    "ProlongedDurationSupportPlayer" => {["Duration"], [], []},
    "SupportPerpetualChargePlayer" => {["ConsumesCharges"], [], []},
    "SupportCatalysingElementsPlayer" => {["InteractsWithElementalGround"], [], []},
    "SupportFrenziedRipostePlayer" =>
      {~w(Attack Hit AND), ~w(UsedByProxy Persistent SkillConsumesParried SupportedByFrenziedRiposte NOT AND),
       ~w(SkillConsumesParried SupportedByFrenziedRiposte GeneratesCharges)},
    "SupportLunarBombardmentPlayer" => {["GeneratesCharges"], [], []}
  }
  @ignore_minions ~w(ViciousHexSupportPlayer SupportImpendingDoomTwoPlayer SupportFrenziedRipostePlayer)

  def socket?(%{"kind" => "support"} = gem, [%{"id" => id} = main | _]) do
    support_types?(main) and {gem["allowed"], gem["excluded"], gem["adds"]} == @support_types[id] and
      gem["minions"] == [] and gem["ignore_minions"] == id in @ignore_minions and
      gem["lineage"] == (id == "SupportDoedresUndoingPlayer") and is_nil(gem["spirit"])
  end

  def socket?(%{"kind" => kind, "parts" => [_ | _] = parts}, [%{"active_skill" => active} | _] = effects)
      when kind in ["skill", "spirit"] and is_map(active) do
    parts ==
      for(
        %{"active_skill" => a} <- effects,
        is_map(a),
        do: %{"types" => a["types"], "minions" => a["minion_types"] || []}
      )
  end

  def socket?(_, _), do: false

  defp support_types?(%{"id" => id, "is_support" => true, "support_gem" => data}) when is_map(data) do
    @support_types[id] == {data["allowed_types"], data["excluded_types"] || [], data["added_types"] || []} and
      (data["added_minion_types"] || []) == []
  end

  defp support_types?(_), do: false

  defp has_types?(effect, types), do: types -- (effect["active_skill"]["types"] || []) == []

  def verified?("SkillGemWolfPounce", [primary | _] = effects) do
    wolf?(primary) and Enum.any?(effects, &(&1["id"] == "WolfPounceMarkPlayer" and has_types?(&1, ~w(Triggered Mark))))
  end

  def verified?("SkillGemWolfCrossSlash", [primary | _]), do: wolf?(primary)
  def verified?("SkillGemEclipse", [primary | _]), do: eclipse?(primary)
  def verified?("SkillGemShroud", [primary | _]), do: has_types?(primary, ["GrantsStealth"])
  def verified?("SkillGemWhirlingBlades", [primary | _]), do: blades?(primary)
  def verified?("SupportGemPin", [primary | _]), do: pin?(primary)

  def verified?("SkillGemViperStrike", [primary | _]) do
    has_types?(primary, ~w(Attack Hit)) and primary["active_skill"]["weapon_restrictions"] == ["Dagger"] and
      constant?(primary, "number_of_additional_poison_stacks_while_dual_wielding", 1)
  end

  def verified?("SkillGemVipersBite", [primary | _]), do: primary["active_skill"]["weapon_restrictions"] == ["Dagger"]
  def verified?("SkillGemGrimBargain", [primary | _]), do: primary["static"]["reservations"]["spirit"] == 60

  def verified?(key, [main | _]) when key in ["SkillGemWolfPack", "SkillGemRhoaMount"] do
    has_types?(main, ~w(CreatesMinion Companion)) and not has_types?(main, ["MinionsAreUndamagable"])
  end

  def verified?(_, _), do: true

  defp wolf?(effect) do
    effect["active_skill"]["weapon_restrictions"] == ["Talisman"] and has_types?(effect, ~w(Attack Hit Wolf))
  end

  def blades?(effect) do
    effect["active_skill"]["weapon_restrictions"] == ["Dagger"] and
      has_types?(effect, ~w(Attack Hit Projectile Physical)) and
      constant?(effect, "base_number_of_projectiles", 20) and
      constant?(effect, "num_additional_projectiles_per_darkness_consumed", 1) and
      constant?(effect, "active_skill_projectile_count_+%_final_while_dual_wielding", 35)
  end

  @curses ~w(TemporalChainsPlayer DespairPlayer VulnerabilityPlayer EnfeeblePlayer ElementalWeaknessPlayer)
  def curses, do: @curses

  def curse?(%{"id" => key} = effect) when key in @curses do
    types = effect["active_skill"]["types"] || []

    constant?(effect, "curse_delay_duration_ms", 1500) and
      constant?(effect, "base_deal_no_damage", 1) and
      effect["active_skill"]["is_manually_casted"] == true and
      "AppliesCurse" in types and not Enum.any?(@doom_exclusions, &(&1 in types))
  end

  def curse?(_), do: false

  @triggers %{
    "SupportDoedresUndoingPlayer" => "ChaosFrogExplosionPlayer",
    "SupportImpendingDoomTwoPlayer" => "DoomBlastPlayerTwo",
    "ViciousHexSupportPlayer" => "DoomBlastPlayer"
  }

  # A non-damaging host can trigger a real hit. Verify the granted spell
  # on that support, separately from the curse's own damage and cast type.
  def curse_hit?(support, parts, scenario, mode \\ :any)

  def curse_hit?(%{"id" => key} = support, parts, scenario, mode) when is_map_key(@triggers, key) do
    id = @triggers[key]

    with true <- key != "ViciousHexSupportPlayer" or scenario == :packs,
         true <- support?(support, parts),
         %{"id" => ^id, "active_skill" => %{"types" => types}} = hit <- parts[id],
         true <- ~w(Spell Chaos Hit Triggered SkillGrantedBySupport) -- types == [],
         true <-
           mode != :critical or
             Enum.any?(hit["stat_sets"] || [], &(&1["id"] == id and (&1["static"]["crit_chance"] || 0) > 0)),
         low when is_number(low) and low > 0 <- value(hit, "spell_minimum_base_chaos_damage", 1),
         high when is_number(high) and high >= low <- value(hit, "spell_maximum_base_chaos_damage", 1) do
      true
    else
      _ -> false
    end
  end

  def curse_hit?(_, _, _, _), do: false

  def mark?(effect) do
    constant?(effect, "active_skill_show_assassins_mark_pin_range", 1) and
      constant?(effect, "apply_X_critical_weakness_when_your_marks_activate", 10) and
      constant?(effect, "base_skill_effect_duration", 4000) and
      String.contains?(
        effect["active_skill"]["description"] || "",
        "[Immobilised|Immobilising] the target [MarkActivate|Activates]"
      )
  end

  def life_remnants?(effect) do
    constant?(effect, "base_remnant_duration_ms", 8000) and
      constant?(effect, "life_remnants_spawn_remnant_on_hit_vs_enemy_every_X_ms", 3000) and
      constant?(effect, "life_remnants_chance_to_spawn_orb_on_killing_enemy_%", 25)
  end

  def mana_remnants?(effect) do
    effect["static"]["reservations"]["spirit"] == 30 and
      constant?(effect, "base_remnant_duration_ms", 8000) and
      constant?(effect, "mana_remnants_spawn_remnant_on_crit_vs_elemental_ailment_enemy_every_X_ms", 2000) and
      constant?(effect, "mana_remnants_chance_to_spawn_orb_on_killing_enemy_with_elemental_ailment_%", 25)
  end

  def pin?(%{"is_support" => true, "id" => "SupportPinPlayer"} = effect) do
    support_types?(effect) and
      constant?(effect, "support_pin_physical_damage_can_pin", 1) and
      constant?(effect, "support_pin_buildup_pin_instead_of_stun", 1)
  end

  def pin?(_), do: false

  def support?(effect, parts), do: support_types?(effect) and curse_support?(effect, parts)

  defp curse_support?(%{"id" => "ViciousHexSupportPlayer"} = effect, parts) do
    constant?(effect, "trigger_doom_blast_when_target_is_killed", 1) and
      parts["DoomBlastPlayer"]["static"]["cooldown"] == 150
  end

  defp curse_support?(%{"id" => "SupportImpendingDoomTwoPlayer"} = effect, parts) do
    constant?(effect, "trigger_doom_blast_when_curse_is_removed", 1) and
      constant?(effect, "support_impending_doom_curse_duration_+%_final", -60) and
      constant?(effect, "vicious_hex_explosion_delay_ms_maximum", 400) and
      constant?(parts["DoomBlastPlayerTwo"], "skill_triggered_manually_by_other_skill", 1)
  end

  defp curse_support?(%{"id" => "SupportDoedresUndoingPlayer"} = effect, parts) do
    constant?(effect, "curse_apply_as_curse_zone", 1) and
      constant?(effect, "maximum_curse_zones_allowed", 2) and
      constant?(effect, "max_toads_per_doedre_cursed_ground", 4) and
      constant?(effect, "doedre_cursed_ground_toad_spawn_interval_ms", 250) and
      constant?(effect, "spawn_doedre_toads_on_cursed_ground", 1) and
      constant?(parts["ChaosFrogExplosionPlayer"], "triggered_by_chaos_frog_explosion_chance_%", 100)
  end

  defp curse_support?(%{"id" => "SupportFocusedCursePlayer"} = effect, _) do
    constant?(effect, "support_focus_curse_curse_delay_+%_final", -50)
  end

  defp curse_support?(_, _), do: false

  def eclipse?(effect) do
    has_types?(effect, ["CanGainGlory"]) and
      String.contains?(
        effect["active_skill"]["description"] || "",
        "every [Attack] you make counts as being used from [Stealth]"
      ) and
      constant?(effect, "active_skill_requires_X_glory", 100) and
      constant?(effect, "active_skill_generates_%_of_darkness_gained_as_glory", 100) and
      constant?(effect, "eclipse_duration_until_darkness_drain_starts_ms", 3000) and
      constant?(effect, "eclipse_darkness_drain_+%", 100) and
      constant?(effect, "eclipse_darkness_drain_update_delay_ms", 1000) and
      constant?(effect, "darkness_gained_+%_final_from_eclipse_to_grant", -80)
  end

  def squire?([%{"id" => "SquireCompanionPlayer"} = effect | parts]) do
    permission = Enum.find(parts, &(&1["id"] == "SquireCompanionSupport"))

    permission["is_support"] == true and
      permission["support_gem"]["allowed_types"] == ~w(Melee Warcry Mark) and
      permission["support_gem"]["excluded_types"] == ~w(InbuiltTrigger SummonsTotem) and
      constant?(permission, "used_by_squire", 1) and constant?(permission, "skill_unusable", 1) and
      constant?(effect, "dynamic_minion_skills_used_in_8_seconds_damage_+%_final", 20) and
      constant?(effect, "mercenary_companion_level_equals_player_level_minus_1", 1) and
      constant?(effect, "mercenary_companion_attributes_per_socketed_gem_of_attribute", 25) and
      constant?(effect, "mercenary_companion_equipment_and_skill_restriction", 1)
  end

  def squire?(_), do: false

  def link?(effect) do
    constant?(effect, "flame_link_added_fire_attack_damage_from_life_%", 2) and
      constant?(effect, "link_skills_can_target_minions", 1)
  end

  def procession?(effect, patch) when patch in ["1.0.0", "1.0.1"] do
    more = if patch == "1.0.1", do: 300, else: 100

    constant?(effect, "base_cooldown_modifiable_repeat_interval_ms", 300) and
      constant?(effect, "cooldown_recovery_modifiers_also_apply_to_repeat_interval", 1) and
      constant?(effect, "self_hits_apply_heavy_stun", 1) and
      constant?(effect, "locust_dash_self_hit_stun_multiplier_+%_final", more) and
      is_integer(value(effect, "active_skill_minimum_physical_self_damage_to_take", 1)) and
      is_integer(value(effect, "active_skill_maximum_physical_self_damage_to_take", 1))
  end

  def procession?(_, _), do: false

  def illusion?(effect, explosion) do
    String.contains?(effect["active_skill"]["description"] || "", "[Hit] while [Sprint|Sprinting]") and
      constant?(explosion, "triggered_by_shadow_illusion_death", 1) and
      is_nil(explosion["static"]["cooldown"])
  end

  def apocalypse?(effect) do
    constant?(effect, "active_skill_requires_X_glory", 100) and
      constant?(effect, "active_skill_generates_mp_%_glory_per_elemental_hit", 100)
  end

  def fate?(effect) do
    String.contains?(
      effect["active_skill"]["description"] || "",
      "non-[Channelling], non-[Buff] [Spell|Spells] you could cast that have no cooldown"
    ) and
      constant?(effect, "spellflux_spell_damage_+%_final_if_matching_flux_cast", 30)
  end
end
