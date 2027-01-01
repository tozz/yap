defmodule Yap.Calculations.Mechanics.Checks do
  @moduledoc """
  Evidence shared by discovery and encounter calculations. Each check is
  scoped to a single provider, including secondary parts. A support in
  another row cannot supply a missing trigger. These are capabilities,
  not a claim that the event has happened or that a build can sustain it.
  """

  alias Yap.Calculations.Mechanics.{Parameters, Uses, Values}
  import Yap.Calculations.Mechanics.Values, only: [constant?: 3, value: 3]

  # Both socket metadata and private scaling come from the same feed.
  # Agreement alone cannot tell us whether a support still works on the
  # reviewed host. Preserve the order of the game's type expressions.
  @hit {["Hit"], [], []}
  @minion {["CreatesMinion"], ["MinionsAreUndamagable"], []}
  @doom_exclusions ~w(UsedByProxy Triggered Persistent Aura)
  @doom {["AppliesCurse"], @doom_exclusions, []}
  @dot {~w(Hit DamageOverTime), [], []}
  @cost {[], ["Persistent"], []}
  @life {[], ~w(Blessing Persistent), []}
  @support_types %{
    "SupportEmbitterPlayer" => {["Hit"], ["DegenOnlySpellDamage"], []},
    "SupportDeadlyPoisonPlayer" => @hit,
    "SupportHeftPlayer" => @hit,
    "SupportSwiftAfflictionPlayerTwo" => @dot,
    "SupportSwiftAfflictionPlayerThree" => @dot,
    "SupportBrutalityPlayer" => @dot,
    "SupportBrutalityPlayerTwo" => @dot,
    "SupportBrutalityPlayerThree" => @dot,
    "SupportControlledDestructionPlayer" => {~w(Hit Spell AND), [], []},
    "SupportEfficiencyPlayer" => @cost,
    "SupportEfficiencyPlayerTwo" => @cost,
    "SupportBloodMagicPlayer" => @life,
    "SupportAtaluiBloodlettingPlayer" => @life,
    "SupportZenithPlayerTwo" => {~w(Spell Hit AND DegenOnlySpellDamage), [], []},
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
    "SupportElementalArmamentPlayerTwo" => {~w(Attack Hit AND), [], []},
    "SupportMagnifiedAreaPlayer" => {~w(Area MinionsCanExplode), [], []},
    "SupportSwiftAfflictionPlayer" => @dot,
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
  @ignore_minions ~w(SupportZenithPlayerTwo ViciousHexSupportPlayer SupportImpendingDoomTwoPlayer SupportFrenziedRipostePlayer)

  # Resolve a provider before indexing any of its triggers. Flattening
  # different grants can turn a secondary effect into a false primary.
  @item_primaries %{
    "Metadata/Items/Gem/SkillGemAnchorDrop" => "AnchorDropPlayer",
    "Metadata/Items/Gem/SkillGemShadowIllusion" => "ShadowIllusionPlayer",
    "Metadata/Items/Gem/SkillGemHolyflameLink" => "HolyflameLinkPlayer",
    "Metadata/Items/Gems/SkillGemSirensScales" => "SirensScalesPlayer",
    "Metadata/Items/Gem/SkillGemBlazingVortex" => "BlazingVortexPlayer",
    "Metadata/Items/Gems/SkillGemAzmerianWolf" => "SummonAzmerianWolfPlayer",
    "Metadata/Items/Gems/SkillGemDiscipline" => "DisciplinePlayer",
    "Metadata/Items/Gem/SkillGemPlayerDefaultSpearThrow" => "SpearThrowPlayer"
  }

  @passive_grants %{
    "52703" => {"AscendancyWitch2Notable1", "Metadata/Items/Gems/SkillGemLeechBearer", "LeechBearerPlayer"},
    "20159" => {"AscendancyShadow1Notable4", "Metadata/Items/Gems/SkillGemAssassinsMark", "AssassinsMarkPlayer"},
    "30233" =>
      {"AscendancyHuntress3Notable7", "Metadata/Items/Gem/SkillGemAscendancyRitualSacrifice", "RitualSacrificePlayer"},
    "8415" => {"AscendancyWitch2Notable3", "Metadata/Items/Gem/SkillGemAscendancyLifeRemnants", "LifeRemnantsPlayer"},
    "52006" =>
      {"AscendancyDuelist2Notable1", "Metadata/Items/Gems/SkillGemAscendancySquireCompanion", "SquireCompanionPlayer"},
    "38813" =>
      {"AscendancyHuntress3Notable8", "Metadata/Items/Gem/SkillGemAscendancyQueensProcession",
       "QueensProcessionReservationPlayer"},
    "37782" => {"AscendancyDruid1Notable5", "Metadata/Items/Gem/SkillGemAscendancyAlignFate", "AlignFatePlayer"},
    "28745" => {"AscendancyDruid2Notable2", "Metadata/Items/Gems/SkillGemAscendancyApocalypse", "ApocalypsePlayer"}
  }

  @encounters %{
    "19530" =>
      {"AscendancyShadow1Notable6", "Metadata/Items/Gems/SkillGemAscendancyBloodstalker", "BloodstalkerPlayer"},
    "11312" =>
      {"AscendancyShadow1Notable7", "Metadata/Items/Gems/SkillGemAscendancyIntoTheShadows", "IntoTheShadowsPlayer"},
    "39210" =>
      {"AscendancyDuelist2Notable7", "Metadata/Items/Gems/SkillGemHonourboundBlade",
       "HonourboundBladeEmpowermentPlayer"},
    "7040" => {"AscendancyDuelist2Notable5", "Metadata/Items/Gem/SkillGemMountedCharge", "MountedChargePlayer"},
    "34817" => {"AscendancyMonk3Notable9", "Metadata/Items/Gem/SkillGemHeraldOfChayula", "HeraldOfChayulaPlayer"},
    "5817" =>
      {"AscendancyRanger1Notable4", "Metadata/Items/Gem/SkillGemAscendancyMirageDeadeye", "MetaMirageDeadeyePlayer"}
  }

  @providers Map.merge(@passive_grants, @encounters)
             |> Map.new(fn {_, {_, origin, primary}} -> {origin, primary} end)
             |> Map.merge(@item_primaries)
             |> Map.put("Metadata/Items/Gems/SkillGemAscendancySandOfTheSlums", "SandDiskPlayer")
  @origins Map.new(@providers, fn {origin, primary} -> {primary, origin} end)

  def passive_grants, do: @passive_grants
  def encounter_grants, do: @encounters

  def provider?(id, [%{"id" => primary, "active_skill" => active, "is_support" => false} | rest] = effects)
      when is_binary(id) and is_binary(primary) and is_map(active) do
    is_binary(active["display_name"]) and is_list(active["types"]) and is_list(active["weapon_restrictions"]) and
      Map.get(@providers, id, primary) == primary and Map.get(@origins, primary, id) == id and
      distinct?(effects) and not Enum.any?(rest, &is_map_key(@origins, &1["id"]))
  end

  def provider?(_, _), do: false

  def anchor?(
        %{
          "id" => "AnchorDropPlayer",
          "active_skill" => %{"types" => types, "is_manually_casted" => false, "weapon_restrictions" => weapons}
        } = part
      )
      when is_list(types) and is_list(weapons) do
    ~w(Attack Melee Hit Slam Triggered InbuiltTrigger Cooldown) -- types == [] and
      "Two Hand Mace" in weapons and
      constant?(part, "trigger_anchor_drop_%", 100) and
      constant?(part, "skill_unscalable_fall_time_ms", 1500) and
      constant?(part, "chance_to_crush_on_hit_%", 100) and
      Enum.all?(1..20, &(Values.single_charge?(part, &1, 2000) and Values.single_cost(part, &1) == 0))
  end

  def anchor?(_), do: false

  defdelegate distinct?(effects), to: Values

  @attacks ~w(WhirlingBlades EtherealKnives BladeVortex ViperStrike IceShot LightningArrow)
  @banners [
    {"WarBannerReservationPlayer", "WarBannerPlayer", "base_skill_buff_attack_damage_+%_final_to_apply", 25,
     "25% more Attack damage and 25% increased Attack speed"},
    {"DefianceBannerReservationPlayer", "DefianceBannerPlayer", "base_skill_buff_armour_evasion_+%_final_to_apply", 30,
     "30% more Armour and Evasion"},
    {"DreadBannerReservationPlayer", "DreadBannerPlayer",
     "base_skill_buff_additional_maximum_all_elemental_resistances_%_to_apply", 4,
     "+4% to maximum elemental resistances"}
  ]
  @encounter_skills Map.new(@attacks, &{"SkillGem" <> &1, &1 <> "Player"})
                    |> Map.merge(
                      Map.new(Yap.Calculations.Mechanics.Quarterstaff.attacks(), fn id ->
                        {"SkillGem" <> String.trim_trailing(id, "Player"), id}
                      end)
                    )
                    |> Map.merge(
                      Map.new(@banners, fn {id, part, _, _, _} ->
                        {"SkillGem" <> String.trim_trailing(part, "Player"), id}
                      end)
                    )

  def encounter_skills, do: @encounter_skills
  def banners, do: @banners

  # A manually cast spell can be indexed without a dedicated recipe.
  # Bind the public gem to its priced primary in both directions so an
  # unrelated socket cannot supply that encounter by reusing the ID.
  @casts Uses.burst_spells() ++
           Parameters.curses() ++ ~w(ShroudPlayer EclipsePlayer ArchmagePlayer ManaRemnantsPlayer)
  @summons %{
    "SkillGemWolfPack" => "WolfPackPlayer",
    "SkillGemTameBeast" => "TameBeastPlayer",
    "SkillGemRhoaMount" => "RhoaMountPlayer",
    "SkillGemSkeletalSniper" => "SummonSkeletalSnipersPlayer",
    "SkillGemSkeletalBrute" => "SummonSkeletalBrutesPlayer",
    "SkillGemSkeletalReaver" => "SummonSkeletalReaversPlayer",
    "SkillGemSkeletalArsonist" => "SummonSkeletalArsonistsPlayer"
  }
  @primaries Map.new(@casts, fn id -> {"SkillGem" <> String.trim_trailing(id, "Player"), id} end)
             |> Map.merge(@encounter_skills)
             |> Map.merge(%{
               "SkillGemLightningRod" => "LightningRodPlayer",
               "SkillGemTornadoShot" => "TornadoShotPlayer",
               "SkillGemIceShot" => "IceShotPlayer",
               "SkillGemSkeletalFrostMage" => "SummonSkeletalFrostMagesPlayer",
               "SkillGemSkeletalStormMage" => "SummonSkeletalStormMagesPlayer",
               "SkillGemSkeletalCleric" => "SummonSkeletalClericsPlayer",
               "SkillGemSandblast" => "SandblastPlayer",
               "SkillGemArtilleryBallista" => "SiegeBallistaPlayer",
               "SkillGemRipwireBallista" => "ArtilleryBallistaPlayer",
               "SkillGemEngage" => "EngagePlayer",
               "SkillGemEviscerate" => "EvisceratePlayer",
               "SkillGemSandScour" => "ChannelledSandScourPlayer",
               "SkillGemShockAndAwe" => "ShockAndAwePlayer",
               "SkillGemSnipe" => "SnipePlayer",
               "SkillGemDetonatingArrow" => "DetonatingArrowPlayer",
               "SkillGemGasArrow" => "GasArrowPlayer"
             })
             |> Map.merge(@summons)
  @keys Map.new(@primaries, fn {key, id} -> {id, key} end)

  def summon?(key), do: is_map_key(@summons, key)

  def socket_primary?(origin, primary) when is_binary(origin) and is_binary(primary) do
    key = Path.basename(origin)
    Map.get(@primaries, key, primary) == primary and Map.get(@keys, primary, key) == key
  end

  def socket_primary?(_, _), do: false

  def reservation?(gem, main) do
    case Yap.Gems.Scaling.reservation(main) do
      :invalid -> false
      cost -> gem["spirit"] == cost
    end
  end

  def socket?(%{"kind" => "support"} = gem, [%{"id" => id} = main | _] = effects) do
    distinct?(effects) and reservation?(gem, main) and support_types?(main) and
      {gem["allowed"], gem["excluded"], gem["adds"]} == @support_types[id] and
      gem["minions"] == [] and gem["ignore_minions"] == id in @ignore_minions and
      gem["lineage"] == id in ~w(SupportDoedresUndoingPlayer SupportAtaluiBloodlettingPlayer) and is_nil(gem["spirit"])
  end

  def socket?(%{"kind" => kind, "parts" => [_ | _] = parts} = gem, [%{"active_skill" => active} = main | _] = effects)
      when kind in ["skill", "spirit"] and is_map(active) do
    main["is_support"] == false and distinct?(effects) and socket_primary?(gem["id"], main["id"]) and
      is_list(active["types"]) and
      reservation?(gem, main) and
      parts ==
        for(
          %{"active_skill" => a} <- effects,
          is_map(a),
          do: %{"types" => a["types"], "minions" => a["minion_types"] || []}
        )
  end

  def socket?(_, _), do: false

  def support_types?(%{"id" => id, "is_support" => true, "support_gem" => data}) when is_map(data) do
    @support_types[id] == {data["allowed_types"] || [], data["excluded_types"] || [], data["added_types"] || []} and
      (data["added_minion_types"] || []) == []
  end

  def support_types?(_), do: false

  defp has_types?(%{"active_skill" => %{"types" => actual}}, types) when is_list(actual), do: types -- actual == []
  defp has_types?(_, _), do: false

  defp describes?(%{"active_skill" => %{"description" => text}}, phrase) when is_binary(text),
    do: String.contains?(text, phrase)

  defp describes?(_, _), do: false

  def verified?("SkillGemWolfPounce", [primary | _] = effects) do
    wolf?(primary) and Enum.any?(effects, &(&1["id"] == "WolfPounceMarkPlayer" and has_types?(&1, ~w(Triggered Mark))))
  end

  def verified?("SkillGemWolfCrossSlash", [primary | _]), do: wolf?(primary)
  def verified?("SkillGemEclipse", [primary | _]), do: eclipse?(primary)

  def verified?("SkillGemShroud", [primary | _]) do
    has_types?(primary, ["GrantsStealth"]) and Values.fixed_cooldown?(primary, 9000, 1)
  end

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

  def blades?(%{"id" => "WhirlingBladesPlayer"} = effect) do
    effect["active_skill"]["weapon_restrictions"] == ["Dagger"] and
      has_types?(effect, ~w(Attack Hit Projectile Physical)) and
      not is_nil(Parameters.read(effect))
  end

  def blades?(_), do: false

  @curses Parameters.curses()
  def curses, do: @curses

  def curse?(%{"id" => key} = effect) when key in @curses do
    types = effect["active_skill"]["types"] || []

    not is_nil(Parameters.read(effect)) and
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

  def triggered_by(id), do: @triggers[id]

  @trigger_inputs %{
    "ViciousHexSupportPlayer" => [{"trigger_doom_blast_when_target_is_killed", 1}],
    "SupportImpendingDoomTwoPlayer" => [{"trigger_doom_blast_when_curse_is_removed", 1}],
    "SupportDoedresUndoingPlayer" => [{"curse_apply_as_curse_zone", 1}, {"spawn_doedre_toads_on_cursed_ground", 1}],
    "ChaosFrogExplosionPlayer" => [{"triggered_by_chaos_frog_explosion_chance_%", 100}]
  }

  def trigger_inputs(id), do: for({key, _} <- Map.get(@trigger_inputs, id, []), do: key)

  defp trigger?(%{"id" => id} = effect) when is_map_key(@trigger_inputs, id) do
    Enum.all?(@trigger_inputs[id], fn {key, amount} -> constant?(effect, key, amount) end)
  end

  defp trigger?(_), do: false

  # A non-damaging host can trigger a real hit. Verify the granted spell
  # on that support, separately from the curse's own damage and cast type.
  def curse_hit?(support, parts, scenario, mode \\ :any)

  def curse_hit?(%{"id" => key} = support, parts, scenario, mode) when is_map_key(@triggers, key) do
    id = @triggers[key]

    with true <- key != "ViciousHexSupportPlayer" or scenario == :packs,
         true <- support?(support, parts),
         %{"id" => ^id} = hit <- parts[id],
         true <- has_types?(hit, ~w(Spell Chaos Hit Triggered SkillGrantedBySupport)),
         true <-
           mode != :critical or
             match?(n when is_integer(n) and n > 0, Values.primary(hit)["static"]["crit_chance"]),
         low when is_number(low) and low > 0 <- value(hit, "spell_minimum_base_chaos_damage", 1),
         high when is_number(high) and high >= low <- value(hit, "spell_maximum_base_chaos_damage", 1) do
      true
    else
      _ -> false
    end
  end

  def curse_hit?(_, _, _, _), do: false

  def mark?(%{"id" => "AssassinsMarkPlayer"} = effect) do
    constant?(effect, "active_skill_show_assassins_mark_pin_range", 1) and
      not is_nil(Parameters.read(effect)) and
      describes?(
        effect,
        "[Immobilised|Immobilising] the target [MarkActivate|Activates]"
      )
  end

  def mark?(_), do: false

  def life_remnants?(effect) do
    constant?(effect, "base_remnant_duration_ms", 8000) and
      constant?(effect, "life_remnants_spawn_remnant_on_hit_vs_enemy_every_X_ms", 3000) and
      constant?(effect, "life_remnants_chance_to_spawn_orb_on_killing_enemy_%", 25)
  end

  def reservoir?([%{"id" => "LeechBearerPlayer"} = main, %{"id" => "LeechBearerActivePlayer"} = burst]) do
    "Persistent" in (main["active_skill"]["types"] || []) and
      Enum.all?(~w(Physical DamageOverTime Duration), &(&1 in (burst["active_skill"]["types"] || []))) and
      constant?(
        main,
        "leech_bearer_gains_%_of_base_physical_damage_to_deal_per_second_from_total_life_recovery_per_minute_from_leech",
        100
      ) and
      constant?(
        main,
        "leech_bearer_gains_%_of_base_physical_damage_to_deal_per_second_from_life_remnants_life_restored",
        200
      ) and
      constant?(burst, "base_skill_effect_duration", 4000) and
      Enum.all?(1..20, fn rank ->
        match?(n when is_integer(n) and n > 0, value(main, "leech_bearer_maximum_stored_physical_damage", rank))
      end)
  end

  def reservoir?(_), do: false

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
    trigger?(effect) and
      Values.fixed_cooldown?(parts["DoomBlastPlayer"], 150)
  end

  defp curse_support?(%{"id" => "SupportImpendingDoomTwoPlayer"} = effect, parts) do
    trigger?(effect) and
      not is_nil(Parameters.read(effect)) and
      constant?(parts["DoomBlastPlayerTwo"], "skill_triggered_manually_by_other_skill", 1)
  end

  defp curse_support?(%{"id" => "SupportDoedresUndoingPlayer"} = effect, parts) do
    trigger?(effect) and
      not is_nil(Parameters.read(effect)) and
      trigger?(parts["ChaosFrogExplosionPlayer"])
  end

  defp curse_support?(%{"id" => "SupportFocusedCursePlayer"} = effect, _) do
    not is_nil(Parameters.read(effect))
  end

  defp curse_support?(_, _), do: false

  def eclipse?(effect) do
    has_types?(effect, ["CanGainGlory"]) and
      describes?(
        effect,
        "every [Attack] you make counts as being used from [Stealth]"
      ) and
      match?(%{glory_required: _}, Parameters.read(effect))
  end

  def squire?([%{"id" => "SquireCompanionPlayer"} = effect | parts]) do
    permission = Enum.find(parts, &(&1["id"] == "SquireCompanionSupport"))

    permission["is_support"] == true and
      permission["support_gem"]["allowed_types"] == ~w(Melee Warcry Mark) and
      permission["support_gem"]["excluded_types"] == ~w(InbuiltTrigger SummonsTotem) and
      constant?(permission, "used_by_squire", 1) and constant?(permission, "skill_unusable", 1) and
      not is_nil(Parameters.read(effect)) and
      constant?(effect, "mercenary_companion_equipment_and_skill_restriction", 1)
  end

  def squire?(_), do: false

  def link?(effect) do
    match?(%{player_life_percent: _}, Parameters.read(effect)) and
      constant?(effect, "link_skills_can_target_minions", 1)
  end

  def procession?(effect, "1." <> _ = patch) do
    match?(%{interval_ms: _}, Parameters.read(effect, patch)) and
      constant?(effect, "cooldown_recovery_modifiers_also_apply_to_repeat_interval", 1) and
      constant?(effect, "self_hits_apply_heavy_stun", 1) and
      match?({a, b} when is_integer(a) and is_integer(b), Values.range(effect, :physical_self_hit, 1))
  end

  def procession?(_, _), do: false

  def illusion?(effect, explosion) do
    describes?(effect, "[Hit] while [Sprint|Sprinting]") and
      constant?(explosion, "triggered_by_shadow_illusion_death", 1) and
      Values.fixed_cooldown?(explosion, nil)
  end

  def apocalypse?(effect) do
    constant?(effect, "active_skill_requires_X_glory", 100) and
      constant?(effect, "active_skill_generates_mp_%_glory_per_elemental_hit", 100)
  end

  def fate?(effect) do
    describes?(
      effect,
      "non-[Channelling], non-[Buff] [Spell|Spells] you could cast that have no cooldown"
    ) and
      constant?(effect, "spellflux_spell_damage_+%_final_if_matching_flux_cast", 30)
  end
end
