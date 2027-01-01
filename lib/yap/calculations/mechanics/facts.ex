defmodule Yap.Calculations.Mechanics.Facts do
  @moduledoc """
  Small, versioned effects shared by the mechanic index and its consumers.
  One fact describes one source, never a build or a pair of recommended
  skills. Requirements are events. Conditions are observations the game
  data alone cannot promise, such as a contact, pickup or unlock.

  A socket, an item grant and an Ascendancy grant are different providers.
  Keep the owner of the effect separate from the character equipping it.
  """
  alias Yap.Calculations.Mechanics.{Checks, Conversion, Glory, Passive, Projectiles, Slams, Support, Values}
  alias Yap.Calculations.Rules
  alias Yap.Calculations.Synergies.Evidence
  alias Yap.Calculations.SkillRole

  @enforce_keys [:source, :name, :effect]
  defstruct [
    :source,
    :name,
    :effect,
    :spell,
    :origin,
    :subject,
    :operation,
    category: :interaction,
    capabilities: [:recognize],
    input_keys: [],
    triggers: [],
    damage: %{},
    costs: %{},
    timing: %{},
    scaling: %{},
    owner: :player,
    requires: [],
    produces: [],
    optional_outputs: [],
    consumes: [],
    prevents: [],
    modifies: %{},
    conditions: []
  ]

  @doc "Project only this rank. Never inherit values from a different level."
  def at_rank(%__MODULE__{} = f, rank) when is_integer(rank) and rank > 0 do
    case f.scaling[rank] do
      nil ->
        %{f | scaling: %{}}

      %{costs: costs, timing: timing, ranges: ranges, modifies: modifiers} ->
        %{
          f
          | costs: Map.merge(f.costs, costs),
            modifies: Map.merge(f.modifies, modifiers),
            timing: Map.merge(f.timing, timing),
            damage: if(ranges == %{}, do: f.damage, else: Map.put(f.damage, :ranges, ranges)),
            scaling: %{}
        }
    end
  end

  defp fact(source, name, effect, outputs, options) do
    struct!(__MODULE__, [source: source, name: name, effect: effect, produces: outputs] ++ options)
  end

  # Existing skill evidence already checks primary and secondary effect IDs,
  # the precise stat set and, when needed, the exported description.
  @socket_rules %{
    "SkillGemWolfPounce" => {[:predators_mark], [conditions: [:highest_rarity_target_hit, :no_replacement_mark]]},
    "SkillGemWolfCrossSlash" => {[:mark_activation], [consumes: [:predators_mark], conditions: [:both_gouges_hit]]},
    "SkillGemVolcano" => {[:active_volcano], [conditions: [:channel]]},
    "SkillGemRollingMagma" =>
      {[:extra_eruption], [requires: [:active_volcano], conditions: [:projectile_contacts_volcano]]},
    "SkillGemWhirlingSlash" => {[:whirlwind], [conditions: [:inside_storm]]},
    "SkillGemWhirlwindLance" => {[:whirlwind], [conditions: [:outside_storm]]},
    "SkillGemTwister" => {[:empowered_twister], [consumes: [:whirlwind], conditions: [:projectile_contacts_storm]]},
    "SkillGemLightningRod" => {[:lightning_rod], [timing: %{duration_ms: 20_000}, modifies: %{uses: 8, maximum: 10}]},
    "SkillGemLightningArrow" =>
      {[:rod_burst], [requires: [:lightning_rod], conditions: [:beam_reaches_rod], timing: %{delay_ms: 100}]},
    "SkillGemFrostbolt" => {[:travelling_frostbolt], []},
    "SkillGemIceNova" => {[:remote_nova], [requires: [:travelling_frostbolt], conditions: [:bolt_in_range]]},
    "SkillGemEarthquake" => {[:jagged_ground], []},
    "SkillGemShockwaveTotem" =>
      {[:ground_eruption], [owner: :totem, consumes: [:jagged_ground], conditions: [:slam_hits_ground]]},
    "SkillGemEssenceDrain" => {[:chaos_debuff], [conditions: [:projectile_hit]]},
    "SkillGemContagion" => {[:spread], [requires: [:chaos_debuff], conditions: [:kill, :nearby_target]]},
    "SkillGemDarkEffigy" =>
      {[:totem_projectile], [owner: :totem, requires: [:chaos_debuff], conditions: [:target_in_range]]},
    "SkillGemShroud" => {[:attack_from_stealth, :grants_stealth], [conditions: [:dash_ready]]},
    "SkillGemGrimBargain" =>
      {[:darkness_gain, :reserved_darkness],
       [requires: [:critical_hit], modifies: %{darkness_per_minute: 180}, conditions: [:recent_critical_hit]]},
    "SkillGemEclipse" =>
      {[:attack_from_stealth, :eclipse, :can_gain_glory],
       [requires: [:darkness_gain], conditions: [:build_glory, :maintain_darkness]]},
    "SkillGemWhirlingBlades" =>
      {[:extra_knives],
       [
         requires: [:attack_from_stealth],
         consumes: [:darkness_gain],
         conditions: [:ambush]
       ]},
    "SupportGemPin" => {[:pin_buildup], [requires: [:physical_hit], prevents: [:stun_buildup]]},
    "SkillGemViperStrike" => {[:poison_hit, :poison_eligible], [conditions: [:hit, :dagger]]},
    "SkillGemVipersBite" =>
      {[:necrotic_conversion], [consumes: [:poison_hit], conditions: [:existing_ordinary_poison]]},
    "SkillGemHeraldOfPlague" => {[:poison_spread], [requires: [:poison_hit], conditions: [:kill, :nearby_target]]},
    "SupportGemDeadlyPoisonTwo" => {[:stronger_poison], [requires: [:poison_hit]]},
    "SupportGemComorbidity" => {[:ordinary_poison_stacks], [requires: [:poison_hit]]},
    "SkillGemWolfPack" => {[:wolf_companion, :companion, :damageable_minion], [conditions: [:spirit_available]]},
    "SkillGemTameBeast" => {[:tamed_companion, :companion], [conditions: [:captured_beast, :spirit_available]]},
    "SkillGemRhoaMount" => {[:rhoa_companion, :companion, :damageable_minion], [conditions: [:spirit_available]]},
    "SupportGemMeatShield" =>
      {[:defensive_minion],
       [owner: :minion, requires: [:damageable_minion], modifies: %{damage_taken_percent: -35, damage_percent: -35}]},
    "SupportGemFeedingFrenzy" =>
      {[:aggressive_minion],
       [owner: :minion, requires: [:damageable_minion], modifies: %{damage_taken_percent: 20, damage_percent: 30}]}
  }

  # For constructing menus before a specific export is open. A declaration
  # has no effect ID. Only gem/3 can establish that a source actually works.
  @doc false
  def declarations do
    for {"SkillGem" <> _ = key, {outputs, opts}} <- @socket_rules do
      %{
        source: {:skill, key},
        produces: outputs,
        requires: opts[:requires] || [],
        consumes: opts[:consumes] || [],
        conditions: opts[:conditions] || [],
        prevents: opts[:prevents] || []
      }
    end
  end

  @curse_rules %{
    "SupportGemDoedresUndoing" =>
      {"SupportDoedresUndoingPlayer", [:curse_zone, :witchtoad], [conditions: [:toad_lands]]},
    "SupportGemImpendingDoom" =>
      {"ViciousHexSupportPlayer", [:doom_blast], [conditions: [:kill], modifies: %{cooldown_ms: 150}]},
    "SupportGemImpendingDoomTwo" => {"SupportImpendingDoomTwoPlayer", [:doom_blast], [conditions: [:curse_removed]]},
    "SupportGemFocusedCurse" => {"SupportFocusedCursePlayer", [:faster_curse], []}
  }

  @extra ~w(SkillGemArchmage SkillGemManaRemnants SkillGemLunarAssault SupportGemConceal SupportGemGloriousCarnage
    SkillGemGasArrow SkillGemGasGrenade SkillGemPestilentVolley SkillGemPlagueBearer SkillGemTornadoShot
    SkillGemSandblast SkillGemShockAndAwe)
  def gem_keys do
    curses = for id <- Checks.curses(), do: "SkillGem" <> String.trim_trailing(id, "Player")
    Enum.uniq(Map.keys(@socket_rules) ++ Map.keys(@curse_rules) ++ @extra ++ curses)
  end

  # Also consider the independent cast. For example, Ice Nova can be cast
  # on its own even though the remote nova effect requires a Frostbolt.
  # The same skill must pass these checks with actual links on the final set.
  def spell_keys(gems) do
    for {key, %{"kind" => "skill", "tags" => tags}} <- gems, "Spell" in tags, do: key
  end

  def spell(key, gem, scaling) do
    with %{"id" => id, "kind" => "skill", "name" => name} <- gem,
         true <- id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key],
         [%{"id" => effect, "active_skill" => %{"display_name" => ^name, "types" => types}} = main | _] <-
           scaling[id]["effects"],
         true <- Checks.socket?(gem, scaling[id]["effects"]) do
      input = %{scaling: scaling}
      row = %{id: id}

      hits = SkillRole.spell_hit?(id, scaling[id]["effects"], %{}, %{})
      fate = SkillRole.damaging_spell?(input, row, %{timer: nil, stats: %{}}, %{})

      if hits or fate do
        produces = if hits, do: [:spell_hit, :damaging_hit], else: []
        produces = if hits and "Channel" not in types, do: [:non_channelled_spell | produces], else: produces
        produces = if fate, do: [:fate_spell | produces], else: produces

        sources = SkillRole.spell_sources(main, if(hits, do: :hit, else: :any))

        fact({:skill, key}, name, effect, produces,
          origin: id,
          spell: sources,
          conditions: [:manual_cast, :check_links]
        )
      end
    else
      _ -> nil
    end
  end

  # Resolve the full set together. A ban on elemental damage can leave
  # a converted hit intact, while two individually legal modifiers can
  # remove the last usable source of damage.
  @damage_rules [
    elemental_damage: :no_elemental_damage,
    damage_over_time: :no_damage_over_time,
    non_fire_damage: :only_fire,
    unconverted_fire_spells: :fire_spell_chaos,
    unconverted_elemental_damage: :elemental_to_chaos,
    unconverted_lightning_damage: :voltaxic
  ]
  def viable_casts?(steps, blocked) do
    totals = for {lost, flag} <- @damage_rules, lost in blocked, into: %{}, do: {flag, 1}

    totals == %{} or
      Enum.all?(steps, fn
        %{spell: {_, _} = sources} -> SkillRole.spell_damage?(sources, %{}, totals)
        _ -> true
      end)
  end

  # A direct hit survives even if its damage changes type or the
  # character cannot Immobilise. Keep that cast as a separate option.
  def casts(key, gem, scaling) do
    with %{} = cast <- spell(key, gem, scaling) do
      [main | _] = effects = scaling[gem["id"]]["effects"]

      cond do
        :spell_hit not in cast.produces ->
          [cast]

        Values.constant?(main, "base_all_damage_can_pin", 1) ->
          [%{cast | produces: [:pin_buildup | cast.produces]}, cast]

        SkillRole.physical_spell_hit?(gem["id"], effects, %{}, %{}) ->
          [%{cast | produces: [:physical_hit | cast.produces]}, cast]

        true ->
          [cast]
      end
    else
      nil -> []
    end
  end

  def gem(key, gems, scaling) do
    with %{"id" => id, "kind" => kind, "name" => name} = gem <- gems[key],
         true <- id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key],
         %{"effects" => [%{"id" => effect} = primary | _] = effects} <- scaling[id],
         tag = if(kind == "support", do: :support, else: :skill),
         true <- tag == :support == String.starts_with?(key, "Support"),
         true <- Checks.socket?(gem, effects),
         {outputs, opts} <- rule(key, gem, primary, effects, scaling) do
      fact({tag, key}, name, effect, outputs, [origin: id] ++ opts)
    else
      _ -> nil
    end
  end

  defp rule(key, gem, _, _, scaling) when key in ~w(SupportGemDeadlyPoisonTwo SupportGemComorbidity) do
    with %{} = support <- Support.socket(key, gem, scaling) do
      {outputs, opts} = @socket_rules[key]
      {outputs, Keyword.put(opts, :modifies, Support.poison_modifiers(support))}
    end
  end

  defp rule("SkillGemShockwaveTotem" = key, gem, _, effects, scaling) do
    with true <- Evidence.matches?(key, gem, scaling),
         timing when is_list(timing) <- Slams.receiver(effects) do
      {outputs, opts} = @socket_rules[key]
      {outputs, [input_keys: Evidence.primary_inputs(key)] ++ opts ++ timing}
    else
      _ -> nil
    end
  end

  defp rule(key, gem, _, _, scaling) when is_map_key(@socket_rules, key) do
    if Evidence.matches?(key, gem, scaling) do
      {outputs, opts} = @socket_rules[key]
      {outputs, [input_keys: Evidence.primary_inputs(key)] ++ opts}
    end
  end

  defp rule(key, _, %{"id" => id} = main, effects, _) when is_map_key(@curse_rules, key) do
    parts = Map.new(effects, &{&1["id"], &1})

    with {^id, outputs, opts} <- @curse_rules[key],
         true <- Checks.support?(main, parts),
         true <- :faster_curse in outputs or Checks.curse_hit?(main, parts, :packs) do
      outputs = if :faster_curse in outputs, do: outputs, else: outputs ++ [:spell_hit, :chaos_damage]
      {outputs, [requires: [:self_cast_curse], input_keys: Checks.trigger_inputs(id)] ++ opts}
    else
      _ -> nil
    end
  end

  defp rule("SkillGemLunarAssault", _, %{"id" => "LunarAssaultPlayer"} = effect, _, _) do
    if match?(%{to: :cold, percent: 80}, Conversion.primary(effect)) do
      {[:damaging_hit, :elemental_hit], [conditions: [:cold_hit]]}
    end
  end

  defp rule("SkillGemTornadoShot", _, main, _, _) do
    if Enum.all?(1..20, &Projectiles.tornado(main, &1)) do
      {[:interception],
       [
         conditions: [:bow, :outgoing_projectile],
         timing: %{duration_ms: 15_000},
         input_keys: ["base_number_of_tornado_shots_allowed", "tornado_shot_number_of_hits_allowed"]
       ]}
    end
  end

  defp rule("SkillGemSandblast", _, _, effects, _) do
    if disk = Glory.sandblast(effects) do
      {[:attached_disk, :can_gain_glory],
       [
         requires: [:attack_glory],
         conditions: [:full_glory, :target_in_range],
         timing: %{duration_ms: disk.duration, interval_ms: disk.interval},
         modifies: %{glory_required: disk.cost, extension_per_metre: disk.extension, maximum_extension: disk.maximum},
         input_keys: ["active_skill_requires_X_glory", "active_skill_generates_mp_%_glory_per_attack_hit"]
       ]}
    end
  end

  defp rule("SkillGemShockAndAwe", _, _, effects, _) do
    if storm = Glory.storm(effects) do
      {[:charged_bolts, :can_gain_glory],
       [
         requires: [:melee_shock],
         triggers: [:melee_hit_while_empowered],
         conditions: [:full_glory, :shock],
         timing: %{duration_ms: storm.duration, interval_ms: storm.interval},
         modifies: %{glory_required: storm.cost, glory_per_shock: storm.per_shock},
         input_keys: ["active_skill_requires_X_glory", "active_skill_hundred_times_generates_glory_per_shock"]
       ]}
    end
  end

  @poison %{
    "SkillGemPestilentVolley" =>
      {"PestilentVolleyPlayer", ["Dagger"],
       "Spreading the strongest Poison affecting the enemy the knife lodged in as Necrotic Poison", [:necrotic_spread],
       [requires: [:poison_hit], conditions: [:knife_lodged]]},
    "SkillGemGasArrow" =>
      {"GasArrowPlayer", ["Bow"], "inflicts Necrotic Poison on enemies within it", [:necrotic_cloud],
       [conditions: [:bow, :inside_cloud]]},
    "SkillGemGasGrenade" =>
      {"ToxicGrenadePlayer", ["Crossbow"], "inflicts Necrotic Poison on enemies within it", [:necrotic_cloud],
       [conditions: [:crossbow, :inside_cloud]]},
    "SkillGemPlagueBearer" =>
      {"PlagueBearerPlayer", [], "unleashes the stored Poison to damage and apply Necrotic Poison", [:necrotic_release],
       [requires: [:poison_hit], conditions: [:poison_stored]]}
  }
  defp rule(key, gem, %{"id" => id} = main, _, _) when is_map_key(@poison, key) do
    {expected, weapons, text, outputs, options} = @poison[key]

    if expected == id and main["active_skill"]["weapon_restrictions"] == weapons and
         String.contains?(gem["description"] || "", text) do
      {outputs, options}
    end
  end

  defp rule("SupportGemConceal", %{"allowed" => ["GrantsStealth"]}, %{"id" => "SupportConcealPlayer"} = effect, _, _) do
    stat = "support_enter_shadow_gain_darkness_on_entering_stealth"

    if effect["support_gem"]["allowed_types"] == ["GrantsStealth"] and
         Values.constant?(effect, stat, 10) do
      {[:darkness_on_stealth],
       [requires: [:grants_stealth], conditions: [:enter_stealth], modifies: %{darkness: 10}, input_keys: [stat]]}
    end
  end

  defp rule(
         "SupportGemGloriousCarnage",
         %{"allowed" => ["CanGainGlory"]},
         %{"id" => "SupportGloryOnKillPlayer"} = effect,
         _,
         _
       ) do
    stat = "gain_X_glory_when_an_enemy_is_killed"

    if effect["support_gem"]["allowed_types"] == ["CanGainGlory"] and Values.constant?(effect, stat, 1) do
      {[:glory_on_kill],
       [requires: [:can_gain_glory], conditions: [:kill], modifies: %{glory_per_kill: 1}, input_keys: [stat]]}
    end
  end

  defp rule("SkillGemArchmage", _, %{"id" => "ArchmagePlayer"} = effect, _, _) do
    stat = "archmage_all_damage_%_to_gain_as_lightning_to_grant_to_non_channelling_spells_per_100_max_mana"

    if effect["static"]["reservations"]["spirit"] == 100 and Values.constant?(effect, stat, 4) do
      {[:extra_lightning],
       [
         requires: [:non_channelled_spell],
         conditions: [:mana_cost],
         modifies: %{lightning_per_100_mana: 4},
         input_keys: [stat]
       ]}
    end
  end

  defp rule("SkillGemManaRemnants", _, %{"id" => "ManaRemnantsPlayer"} = effect, _, _) do
    if Checks.mana_remnants?(effect) do
      {[:mana_pickup], [requires: [:elemental_ailment], conditions: [:critical_hit_or_kill, :collect_remnant]]}
    end
  end

  defp rule("SkillGem" <> name, gem, main, _, _) do
    if main["id"] == name <> "Player" and "Curse" in (gem["tags"] || []) and Checks.curse?(main) do
      {[:self_cast_curse], [conditions: [:curse_applied]]}
    end
  end

  defp rule(_, _, _, _, _), do: nil

  # Always check the resolved socket and its private game ID. Some branches
  # override the same socket with a different skill or effect.
  @poison_damage ~w(poison_hit poison_eligible necrotic_cloud necrotic_hit necrotic_release necrotic_spread necrotic_conversion)a
  @restrictions %{
    no_immobilise: [:pin_buildup, :critical_weakness, :stunning_hit, :stun_disk],
    only_fire: [:non_fire_damage, :chaos_damage, :chaos_debuff, :physical_hit | @poison_damage],
    no_damage_over_time: [:damage_over_time, :chaos_debuff | @poison_damage],
    no_mana: [:mana_pickup, :mana_defence, :extra_lightning, :physical_reduction],
    no_elemental_damage: [:elemental_damage, :elemental_hit, :extra_lightning, :apocalypse],
    elemental_to_chaos: [:elemental_hit, :apocalypse, :unconverted_elemental_damage],
    voltaxic: [:unconverted_lightning_damage],
    no_spirit: [
      :companion,
      :damageable_minion,
      :wolf_companion,
      :rhoa_companion,
      :tamed_companion,
      :mana_pickup,
      :extra_lightning,
      :reserved_darkness,
      :poison_spread,
      :necrotic_release
    ]
  }

  {amplifier, small_stat, gain} = Yap.Calculations.Mechanics.SmallPassives.rule()

  @passives %{
    "765" =>
      {"AscendancyHuntress2Notable4", "weapon_damage_%_granted_to_companions", {:companion_weapon_damage, 60},
       [:companion_weapon_damage], [owner: :companion, requires: [:companion], conditions: [:main_hand, :attack]]},
    "32349" =>
      {"passive_keystone_giants_blood", "keystone_giants_blood", {:giants_blood, 1}, [:oversized_weapons],
       [conditions: [:triple_martial_requirements, :half_strength_life]]},
    "59" =>
      {"AscendancyWitch3Notable9", "curses_never_expire", {:additional_curses, 1}, [:persistent_curse],
       [
         requires: [:self_cast_curse],
         conditions: [:direct_curse],
         input_keys: ~w(curses_never_expire number_of_additional_curses_allowed)
       ]},
    "30115" => {amplifier, small_stat, gain, [:small_passive_bonus], [conditions: [:allocated_small_passive]]},
    "60634" =>
      {"AscendancyWarrior1Notable6", "titan_expanded_main_inventory", {:expanded_inventory, 1}, [:expanded_inventory],
       []},
    "42275" =>
      {"AscendancyWarrior1Notable1", "your_slam_aftershock_chance_%", {:surpassing_chance, 35}, [:aftershock_chance],
       [requires: [:self_slam], conditions: [:chance]]},
    "8791" =>
      {"duelist_minions11", "companions_gain_your_strength", {:companion_strength, 1}, [:companion_strength],
       [requires: [:ally_attack], owner: :squire, conditions: [:player_strength]]},
    "63282" =>
      {"AscendancyShadow1Notable8", "base_darkness_regeneration_per_minute", {:darkness_per_minute, 180},
       [:darkness_gain], []},
    "27667" =>
      {"AscendancyWitch2Notable5", "enemies_cursed_by_you_have_life_regeneration_rate_+%",
       {:cursed_life_regeneration_percent, -100}, [:suppress_regeneration],
       [requires: [:sanguimancy, :self_cast_curse]]},
    "26383" =>
      {"AscendancyWitch2Notable2_", "base_spell_critical_strike_chance_override_permyriad",
       {:spell_critical_permyriad, 1500}, [:spell_critical_base],
       [requires: [:sanguimancy, :spell_hit], conditions: [:critical_hits_allowed]]},
    "56162" =>
      {"AscendancyWitch2Notable7", "lose_%_of_life_loss_over_4_seconds_instead", {:delayed_life_loss_percent, 25},
       [:delayed_life_loss], [requires: [:sanguimancy], conditions: [:hit_taken]]},
    "23416" =>
      {"AscendancyWitch2Notable6", "base_life_leech_from_all_spell_damage_permyriad", {:spell_leech_permyriad, 2000},
       [:spell_leech], [requires: [:sanguimancy, :spell_hit]]},
    "16204" =>
      {"AscendancyDruid2Notable7", "spirit_+_per_empty_charm_slot", {:spirit_per_empty_charm, 40}, [:spirit],
       [conditions: [:empty_charm_slot]]},
    "62523" =>
      {"AscendancyDruid2Notable1", "non_skill_base_all_damage_%_to_gain_as_random_element",
       {:random_element_percent, 10}, [:seasonal_hit, :elemental_hit], [requires: [:damaging_hit]]},
    "45918" =>
      {"passive_keystone_mind_over_matter", "keystone_mana_shield", {:mana_shield, 1}, [:mana_defence],
       [conditions: [:remaining_mana]]},
    "18684" =>
      {"passive_keystone_avatar_of_fire", "keystone_avatar_of_fire", {:only_fire, 1}, [:fire_only],
       [prevents: @restrictions.only_fire]},
    "25520" =>
      {"passive_keystone_resonance", "keystone_charge_cycle", {:charge_cycle, 1}, [:redirect_charges],
       [prevents: [:frenzy_charges]]},
    "33979" =>
      {"passive_keystone_conduit", "keystone_conduit", {:conduit, 1}, [:share_charges], [prevents: [:frenzy_charges]]},
    "44017" =>
      {"passive_keystone_resolute_technique", "resolute_technique", {:resolute_technique, 1}, [:doubled_accuracy],
       [prevents: [:critical_hit, :spell_critical_base]]},
    "59451" =>
      {"passive_keystone_withering_disintegration", "keystone_withering_disintegration", {:no_damage_over_time, 1},
       [:no_damage_over_time], [prevents: @restrictions.no_damage_over_time]},
    "51749" =>
      {"passive_keystone_blood_magic", "keystone_blood_magic", {:no_mana, 1}, [:life_cost],
       [prevents: @restrictions.no_mana]},
    "42680" =>
      {"passive_keystone_fire_spells_to_chaos", "keystone_fire_spells_become_chaos_spells", {:fire_spell_chaos, 1},
       [:chaos_spell_conversion], [prevents: [:unconverted_fire_spells]]}
  }
  @grants Checks.passive_grants()
  @grant_keys Map.keys(@grants)
  @grant_sockets Map.merge(@grants, Checks.encounter_grants())

  # A grant belongs to one Ascendancy. A moved or demoted socket can
  # retain its internal skill ID while disappearing from Grants.options.
  def grant_socket?("30726", node) do
    node["ascendancyId"] == "Duelist1" and node["isNotable"] == true and node["isMultipleChoiceVariant"] == true
  end

  def grant_socket?(key, node) when is_map_key(@grant_sockets, key) do
    {id, _, _} = @grant_sockets[key]
    branch = node["ascendancyId"]

    node["isNotable"] == true and is_binary(branch) and String.starts_with?(id, "Ascendancy" <> branch <> "Notable")
  end

  def grant_socket?(_, _), do: true

  def passive_keys, do: ["30726" | Map.keys(@passives) ++ @grant_keys]

  def passive_kind("30726"), do: :ascendancy

  def passive_kind(key) do
    id = elem(@grants[key] || @passives[key], 0)
    if String.starts_with?(id, "Ascendancy"), do: :ascendancy, else: :passive
  end

  @permissions %{
    kinship: {[:two_companions], [conditions: [:different_types, :spirit_available]]},
    easy: {[:companion_efficiency], [requires: [:companion]]},
    tame: {[:unique_beast], [requires: [:tamed_companion], conditions: [:one_unique_beast]]},
    lethal: {[:single_poison], [prevents: [:ordinary_poison_stacks], conditions: [:ordinary_poison_expires]]},
    building: {[:ordinary_poison_stacks], [requires: [:poison_hit]]},
    stacking: {[:ordinary_poison_stacks], [requires: [:poison_hit]]},
    toxicity: {[:ordinary_poison_stacks], [requires: [:poison_hit]]},
    bombardment: {[:ordinary_poison_stacks], [requires: [:poison_hit]]}
  }

  # The Ascendancy planner also looks up these named permissions by
  # socket. Another valid passive cannot serve as the old explanation.
  @expected_roles %{"22050" => :lethal, "39887" => :tame}
  def passive(key, entry, kind, scaling, gear) do
    with %{source: %{"id" => id} = source, id: id, name: name} <- entry do
      cond do
        key == "30726" ->
          origin = Glory.grant()

          with true <- Glory.granted?(entry),
               %{"effects" => [main]} <- scaling[origin],
               true <- Checks.provider?(origin, [main]),
               %{} = disk <- Glory.dunes(main) do
            fact({kind, key}, name, main["id"], [:stun_disk],
              origin: origin,
              requires: [:stunning_hit],
              triggers: [:heavy_stun],
              conditions: [:sand_of_the_dunes, :heavy_stun],
              timing: %{duration_ms: disk.duration, interval_ms: disk.interval},
              modifies: %{radius: disk.radius, choice: Glory.choice()}
            )
          else
            _ -> nil
          end

        key in @grant_keys ->
          with {^id, gem, effect} <- @grants[key],
               ^gem <- source["granted_skill"],
               %{"effects" => [%{"id" => ^effect, "active_skill" => active} = main | _]} when is_map(active) <-
                 scaling[gem],
               true <- Checks.provider?(gem, scaling[gem]["effects"]),
               true <- effect != "SquireCompanionPlayer" or Checks.squire?(scaling[gem]["effects"]),
               true <- effect != "LeechBearerPlayer" or Checks.reservoir?(scaling[gem]["effects"]),
               {outputs, opts} <- grant(effect, main, source["stats"], gear["patch"]) do
            fact({kind, key}, name, effect, outputs, [origin: gem] ++ opts)
          else
            _ -> nil
          end

        rule = @passives[key] ->
          {expected, stat, {field, value}, outputs, opts} = rule

          if id == expected and source["stats"][stat] == value and additional_stats?(key, source["stats"], entry[:text]) do
            opts = Keyword.put_new(opts, :input_keys, [stat])
            fact({kind, key}, name, id, outputs, [modifies: %{field => value}] ++ opts)
          end

        Passive.candidate?(id) ->
          modifiers = Rules.contributions(Map.put_new(entry, :choice, nil), %{gear: gear})

          with role when not is_nil(role) <- Passive.role(entry, modifiers),
               true <- Map.get(@expected_roles, key, role) == role do
            {outputs, options} = Map.fetch!(@permissions, role)
            fact({kind, key}, name, id, outputs, [modifies: modifiers] ++ options)
          else
            _ -> nil
          end

        true ->
          nil
      end
    else
      _ -> nil
    end
  end

  defp additional_stats?("59", stats, text) do
    stats["number_of_additional_curses_allowed"] == 1 and
      text == ["[Curse|Curses] you inflict have infinite Duration", "You can apply an additional [Curse]"]
  end

  defp additional_stats?("42275", _, text),
    do: text == ["35% [Surpassing] chance for [Slam] Skills you use yourself to cause an [Aftershock]"]

  defp additional_stats?("27667", stats, _),
    do: stats["ascendancy_whispers_of_the_flesh_cursed_enemies_have_at_least_life_reserved_%"] == 15

  defp additional_stats?("62523", stats, _), do: stats["enemies_in_presence_have_exposure"] == 1
  defp additional_stats?("63282", _, text), do: "Regenerate 3 [Darkness] per second" in (text || [])
  defp additional_stats?(_, _, _), do: true

  defp grant("LeechBearerPlayer", _, %{"base_life_leech_does_not_stop_at_full_life" => 1}, _) do
    {[:blood_reservoir], [requires: [:spell_leech, :life_pickup], conditions: [:recover_life, :manual_release]]}
  end

  defp grant("LifeRemnantsPlayer", effect, stats, _) do
    if stats["skill_cost_base_life_equal_to_base_mana"] == 1 and
         Checks.life_remnants?(effect) do
      {[:sanguimancy, :life_pickup], [conditions: [:pay_life_cost, :collect_remnant]]}
    end
  end

  defp grant("AssassinsMarkPlayer", effect, _, _) do
    if Checks.mark?(effect) do
      {[:critical_weakness],
       [
         requires: [:pin_buildup],
         conditions: [:marked_target, :immobilised_before_expiry]
       ]}
    end
  end

  defp grant("RitualSacrificePlayer", effect, stats, _) do
    payment = "head_hunt_%_life_to_remove_on_self_stab"

    if stats["head_hunt_without_a_corpse"] == 1 and
         Values.constant?(effect, payment, 20) do
      {[:ritual_sacrifice],
       [conditions: [:rare_corpse_or_life_cost], modifies: %{life_percent: 20}, input_keys: [payment]]}
    end
  end

  defp grant("SquireCompanionPlayer", _, _, _) do
    {[:ally_attack],
     [
       owner: :squire,
       conditions: [:own_weapon, :own_socket],
       modifies: %{recent_window_ms: 8000}
     ]}
  end

  defp grant("QueensProcessionReservationPlayer", effect, _, patch) do
    if Checks.procession?(effect, patch) do
      {[:sprint_self_hit], [conditions: [:ritual_unlock, :sprint_contact]]}
    end
  end

  defp grant("ApocalypsePlayer", effect, _, _) do
    if Checks.apocalypse?(effect),
      do:
        {[:apocalypse],
         [requires: [:seasonal_hit, :elemental_hit], conditions: [:build_glory], modifies: %{glory_required: 100}]}
  end

  defp grant("AlignFatePlayer", effect, _, _) do
    if Checks.fate?(effect), do: {[:aligned_spell], [requires: [:fate_spell], conditions: [:match_visage]]}
  end

  defp grant(_, _, _, _), do: nil

  def restriction?(flag), do: is_map_key(@restrictions, flag)

  # A local weapon range is independent of another effect on the same
  # item. A stun trigger, for example, isn't needed to transfer damage.
  def main_hand(key, item, gear) do
    if estimate = Yap.Calculations.CompanionDamage.project(gear, key, 100) do
      tags = gear["bases"][item["base"]]["tags"]
      two_handed = "twohand" in tags and Enum.any?(~w(mace axe sword), &(&1 in tags))
      events = if two_handed, do: [:main_hand_damage, :oversized_main_hand], else: [:main_hand_damage]

      fact({:unique, key}, item["name"], item["game_id"], events,
        conditions: [:equipped, :main_hand, :minimum_rolls],
        damage: %{ranges: estimate.added}
      )
    end
  end

  def unique(key, item, flags, grants, scaling) do
    {origin, primary, parts} =
      with [provider] <- grants,
           [primary | _] = effects <- scaling[provider]["effects"],
           true <- Checks.provider?(provider, effects) do
        {provider, primary, Map.new(effects, &{&1["id"], &1})}
      else
        _ -> {nil, nil, %{}}
      end

    source = {:unique, key}
    name = item["name"]

    cond do
      :offhand_engage in flags ->
        fact(source, name, item["game_id"], [:engage_parry],
          conditions: [:equipped, :off_hand, :attack_connects],
          triggers: [:engage_hit]
        )

      origin == Yap.Calculations.Chains.provider(:vortex) and :only_fire in flags ->
        if Enum.all?(1..20, &Yap.Calculations.Chains.evidence(:vortex, scaling, &1)) do
          fact(source, name, primary["id"], [:interception, :fire_only],
            origin: origin,
            prevents: @restrictions.only_fire,
            conditions: [:equipped, :bow, :outgoing_projectile]
          )
        end

      item["game_id"] == "Gloomform" and primary["id"] == "ShadowIllusionPlayer" and
          Checks.illusion?(primary, parts["ExplodeShadowIllusionPlayer"]) ->
        fact(source, name, "ShadowIllusionPlayer", [:illusion],
          origin: origin,
          requires: [:sprint_self_hit],
          conditions: [:self_hit_qualifies]
        )

      item["game_id"] == "The Hallowed Monarch" and Checks.link?(primary) ->
        fact(source, name, "HolyflameLinkPlayer", [:linked_fire],
          origin: origin,
          owner: :linked_ally,
          requires: [:ally_attack],
          conditions: [:maintain_link]
        )

      :anchor_on_stun in flags and Checks.anchor?(primary) ->
        fact(source, name, primary["id"], [:anchor_drop],
          origin: origin,
          requires: [:heavy_stun],
          triggers: [:heavy_stun],
          conditions: [:rare_or_unique_enemy, :target_at_impact],
          timing: %{cooldown_ms: 2000, fall_ms: 1500}
        )

      :slam_chance in flags ->
        fact(source, name, item["game_id"], [:conditional_jagged_ground],
          requires: [:aftershock],
          conditions: [:slam_aftershock, :chance],
          modifies: %{chance_min: 10, chance_max: 20, surpassing_chance: 10},
          timing: %{duration_ms: 4000}
        )

      :additional_slam_aftershock in flags ->
        fact(source, name, item["game_id"], [:additional_slam_aftershock],
          requires: [:self_slam],
          conditions: [:equipped],
          modifies: %{additional_aftershocks: 1}
        )

      :all_hit_damage in flags and :no_elemental_ailments in flags ->
        fact(source, name, item["game_id"], [:all_damage_poison],
          requires: [:poison_eligible],
          prevents: [:elemental_ailment, :melee_shock]
        )

      :extra_poison in flags ->
        fact(source, name, item["game_id"], [:ordinary_poison_stacks],
          requires: [:poison_hit],
          modifies: %{extra_stacks: 1}
        )

      :necrotic_weapon in flags and :poison_weapon in flags ->
        fact(source, name, item["game_id"], [:necrotic_hit],
          conditions: [:hit_with_this_weapon],
          prevents: @restrictions.no_elemental_damage
        )

      :giants_blood in flags and :ignore_main_strength in flags ->
        fact(source, name, item["game_id"], [:oversized_weapons, :ignore_main_strength],
          conditions: [:equipped, :triple_martial_requirements, :half_strength_life]
        )

      :distinct_companions in flags ->
        fact(source, name, item["game_id"], [:distinct_companions, :two_companions],
          conditions: [:different_types, :spirit_available]
        )

      :two_companions in flags ->
        fact(source, name, item["game_id"], [:two_companions], conditions: [:different_types, :spirit_available])

      item["game_id"] == "Nightscale" ->
        scales = primary

        with %{"id" => "SirensScalesPlayer"} <- scales,
             low when is_integer(low) and low < 0 <- Values.ranked(scales, :physical_damage_taken, 1),
             cost when is_integer(cost) and cost > 0 <- Values.ranked(scales, :mana_drain_per_minute, 1) do
          fact(source, name, "SirensScalesPlayer", [:physical_reduction],
            origin: origin,
            conditions: [:sustained_mana]
          )
        else
          _ -> nil
        end

      flag = Enum.find(flags, &restriction?/1) ->
        outputs = if flag == :only_fire, do: [:fire_only], else: [flag]
        fact(source, name, item["game_id"], outputs, prevents: @restrictions[flag])

      item["game_id"] == "Windscream" ->
        fact(source, name, item["game_id"], [:instant_curse], requires: [:self_cast_curse], modifies: %{delay_ms: 0})

      true ->
        nil
    end
  end
end
