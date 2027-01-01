defmodule Yap.Calculations.Mechanics.Pairings do
  @moduledoc """
  Read a skill's contribution to an interaction independently
  of class, ascendancy and equipment. Join only complementary actions.
  These are opportunities, subject to hands, reservation, hit and timing
  checks on the actual character. No inferred DPS or sustained rate.
  """
  alias Yap.Calculations.Mechanics.{Encounters, Projectiles, Values}
  alias Yap.Calculations.Synergies.Evidence

  @elements [{"cold", :cold_infusion}, {"lightning", :lightning_infusion}, {"fire", :fire_infusion}]

  def actions(gem, [main | _] = effects, reason) do
    active = main["active_skill"]
    types = active["types"]
    stats = Values.constants(main)
    manual = active["is_manually_casted"] == true
    skeleton = skeleton?(main, types) and reason == :lead

    gives = [
      cloud(main, types, manual),
      infusion(main, types, stats, manual),
      domain(effects, stats, manual),
      spirits(gem, main, types, stats),
      shield_wave(effects, types, stats, manual),
      frostbolt(main, types, manual, reason),
      rod(main, types, stats, manual),
      if(skeleton, do: {:reviving_skeleton, %{}}),
      if(skeleton, do: {:sacrificed_skeleton, %{}}),
      grenade(types, stats, manual),
      glory(types, manual, reason)
    ]

    uses =
      if manual and reason == :lead do
        [
          detonator(effects, types),
          projectile(effects, types),
          fire_spell(types),
          ignite_fuse(effects, types) | consumes(main, types, stats)
        ]
      else
        []
      end

    # A projectile can carry a separate damage source. An explicit
    # non-hitting carrier cannot stand in for the hit through a wall.
    projectile =
      manual and reason == :lead and not contains?(main, "[Projectile] itself does not [Hit]") and
        (Evidence.projectile_attack?(effects, :player) or
           all?(types, ~w(Spell Projectile ProjectilesFromUser Hit)))

    uses = [
      ally(gem, types, reason),
      shield_hit(main, types, stats, manual, reason),
      missiles(main, types, manual),
      cleric(main, types),
      snap(main, types, manual),
      corpse(main, types, manual) | uses
    ]

    banner =
      main["id"] == "WarBannerReservationPlayer" and
        match?(%{subject: :banner_placement}, Encounters.socket({:skill, "SkillGemWarBanner"}, gem, effects))

    %{
      gives: collect(gives),
      uses: collect(uses),
      projectile: projectile,
      banner: banner,
      sacrifice: sacrifice?(gem, main, types)
    }
  end

  # A player's attack earns Glory. An attack by a minion can benefit
  # from the aura, but cannot supply that Glory itself.
  defp glory(types, true, :lead) do
    if all?(types, ~w(Attack Hit)) and
         not Enum.any?(~w(Minion HasUsageCondition Totem Trap Mine Triggered), &(&1 in types)) do
      {:war_banner, %{strike: "Strike" in types}}
    end
  end

  defp glory(_, _, _), do: nil

  defp ally(%{"parts" => [%{"minions" => parts} | _], "description" => "Activate to summon" <> _}, types, :lead)
       when is_list(parts) do
    if all?(types, ~w(Minion CreatesMinion HasReservation Persistent)) and all?(parts, ~w(Attack Hit)) do
      {:war_banner, %{}}
    end
  end

  defp ally(_, _, _), do: nil

  defp collect(entries), do: entries |> Enum.reject(&is_nil/1) |> Map.new()
  defp all?(types, required), do: Enum.all?(required, &(&1 in types))
  defp contains?(part, phrase), do: String.contains?(part["active_skill"]["description"] || "", phrase)

  defp cloud(main, types, true) do
    with true <- all?(types, ~w(CreatesGroundEffect CreatesGasCloud Hit Fire Attack)),
         true <- contains?(main, "[Detonator"),
         %{"display_skill_poisons_without_hit" => 1, "base_skill_effect_duration" => duration}
         when duration > 0 <- labeled(main, "GasCloud"),
         %{"active_skill_base_physical_damage_%_to_convert_to_fire" => 100} = stats <- labeled(main, "Explosion") do
      hit = {:attack, %{to: :fire, percent: 100}, stats}
      {:gas_cloud, %{duration_ms: duration, cloud_hit: hit}}
    else
      _ -> nil
    end
  end

  defp cloud(_, _, _), do: nil

  defp labeled(main, label) do
    case Enum.filter(main["stat_sets"], &match?([^label | _], &1["label"])) do
      [set] -> Values.constants(main, set["id"])
      _ -> nil
    end
  end

  defp detonator([main | rest], types) do
    part =
      if "CrossbowAmmoSkill" in types do
        Enum.find(rest, &all?(&1["active_skill"]["types"] || [], ~w(Detonator CrossbowSkill Attack Hit)))
      else
        main
      end

    tags = part["active_skill"]["types"] || []

    if all?(tags, ~w(Detonator Attack Hit)) and "Triggered" not in tags do
      stages = Values.value(part, "detonating_arrow_max_number_of_stages")
      fuse = Values.value(part, "base_skill_detonation_time")

      charged = "Channel" in tags or part["id"] == "DetonatingArrowPlayer" or not is_nil(stages)

      cond do
        charged and not match?(%{stages: ^stages}, Projectiles.channel(part)) -> nil
        "DetonatesAfterTime" in tags and not (is_integer(fuse) and fuse > 0) -> nil
        true -> {:gas_cloud, %{stages: stages, fuse_ms: fuse}}
      end
    end
  end

  defp grenade(types, %{"base_skill_detonation_time" => fuse}, true) when fuse > 0 do
    if all?(types, ~w(Grenade Attack DetonatesAfterTime)), do: {:grenade, %{fuse_ms: fuse}}
  end

  defp grenade(_, _, _), do: nil

  defp ignite_fuse([%{"id" => "ExplosiveShotAmmoPlayer"} = main, %{"id" => "ExplosiveShotPlayer"} = shot], types) do
    if "CrossbowAmmoSkill" in types and
         all?(shot["active_skill"]["types"], ~w(CrossbowSkill Detonator Attack Hit)) and
         contains?(main, "[Grenade|Grenades]") and contains?(main, "also explode") do
      {:grenade, %{}}
    end
  end

  defp ignite_fuse(_, _), do: nil

  defp infusion(main, types, %{"infusions_have_infinite_pickup_range" => 1} = stats, true) do
    if all?(types, ~w(Spell GeneratesInfusion GeneratesRemnants)) and contains?(main, "[ElementalInfusion") do
      case {main["id"], stats} do
        {"OrbOfStormsPlayer", %{"base_skill_effect_duration" => time, "orb_of_storms_maximum_number_of_hits" => hits}}
        when time > 0 and hits > 0 ->
          if "Lightning" in types, do: {:lightning_infusion, %{expiry_ms: time, hits: hits}}

        {"FrostBombPlayer", %{"base_skill_detonation_time" => fuse}} when fuse > 0 ->
          if "Cold" in types, do: {:cold_infusion, %{expiry_ms: fuse}}

        {"LivingBombPlayer",
         %{"living_bomb_damage_threshold_%_of_ailment_threshold" => threshold, "base_skill_effect_duration" => time}}
        when threshold > 0 and time > 0 ->
          if "Fire" in types, do: {:fire_infusion, %{threshold: threshold, duration_ms: time}}

        _ ->
          nil
      end
    end
  end

  defp infusion(_, _, _, _), do: nil

  # Infusing a wall changes the projectiles that travel through it.
  # The wall itself is not a projectile or the recipient of the damage.
  defp consumes(%{"id" => "FlameWallPlayer"} = main, types, stats) do
    if all?(types, ~w(Spell ConsumesInfusion Wall)) and
         stats["active_skill_consumes_a_lightning_infusion"] == 1 and
         Values.constants(main, "FlameWallProjectileBuffPlayer")["firewall_attached_projectile_effect_mtx"] == 1 and
         contains?(main, "also add [Lightning] damage to the [Projectile|Projectiles]") do
      [{:lightning_infusion, %{through_wall: true}}]
    else
      []
    end
  end

  defp consumes(main, types, stats) do
    for {element, event} <- @elements,
        all?(types, ~w(Spell ConsumesInfusion)),
        stats["active_skill_consumes_a_" <> element <> "_infusion"] == 1,
        do: {event, %{benefit: infusion_benefit(main, element)}}
  end

  # The stat above establishes consumption. Only use text to explain
  # what changes on the infused cast, including conditions like shattering.
  defp infusion_benefit(main, element) do
    title = String.capitalize(element)
    text = Yap.GameData.plain(main["active_skill"]["description"] || "")

    case String.split(text, "Consumes a #{title} Infusion if possible to ", parts: 2) do
      [_, action] ->
        "The infused cast can " <> action

      _ ->
        if String.contains?(text, "#{title}-Infused") do
          text |> String.split(". ") |> Enum.find(&String.contains?(&1, "#{title}-Infused"))
        end
    end
  end

  defp domain(
         [%{"id" => "ToxicDomainPlayer"} = domain, %{"id" => "ToxicDomainPustulePlayer"} = secondary],
         %{
           "toxic_domain_pustule_chance_%" => 100,
           "toxic_domain_mana_cost_+%" => extra,
           "base_skill_effect_duration" => time
         },
         true
       )
       when extra > 0 and time > 0 do
    if contains?(domain, "[Projectile] [Attack") and
         Values.constant?(secondary, "secondary_skill_triggered_by_primary_skill_of_gem", 1) and
         Values.constant?(secondary, "base_chance_to_poison_on_hit_%", 100) and
         Values.constant?(secondary, "base_skill_detonation_time", 15_000) do
      {:toxic_bloom, %{duration_ms: time, extra_cost: extra, base_fuse_ms: 15_000}}
    end
  end

  defp domain(_, _, _), do: nil

  defp projectile(effects, types) do
    if all?(types, ~w(Attack Hit)) and Evidence.projectile_attack?(effects, :unconditional) do
      {:toxic_bloom, %{}}
    end
  end

  defp spirits(%{"spirit" => cost}, %{"id" => "RagingSpiritsPlayer"} = main, types, %{
         "base_number_of_raging_spirits_allowed" => limit,
         "skill_raging_spirits_max_per_action" => per_cast,
         "base_skill_effect_duration" => time
       })
       when is_integer(cost) and cost > 0 and limit > 0 and per_cast > 0 and time > 0 do
    if all?(types, ~w(CreatesMinion HasReservation Persistent)) and contains?(main, "[Fire|Fire] [Spell|Spells]") do
      {:raging_spirits, %{limit: limit, per_cast: per_cast, duration_ms: time}}
    end
  end

  defp spirits(_, _, _, _), do: nil

  defp fire_spell(types) do
    if all?(types, ~w(Fire Spell)) and "Triggered" not in types, do: {:raging_spirits, %{}}
  end

  # A projectile that hits an enemy isn't necessarily left in the
  # ground. A conditional rod after a chain still needs its own setup.
  defp rod(main, types, %{"number_of_lightning_rods_allowed" => n, "base_skill_effect_duration" => time}, true)
       when n > 0 and time > 0 do
    if all?(types, ~w(Attack Lightning RangedAttack Hit Duration)) and
         contains?(main, "The arrow remains in the ground") do
      {:lingering_arrow, %{duration_ms: time}}
    end
  end

  defp rod(_, _, _, _), do: nil

  defp missiles(main, types, true) do
    if all?(types, ~w(Attack Lightning Projectile Hit)) and
         contains?(main, "lingering bolts or arrows created by other [Lightning] [Attack") and
         contains?(main, "destroying that bolt or arrow") do
      {:lingering_arrow, %{}}
    end
  end

  defp missiles(_, _, _), do: nil

  defp shield_wave([main, %{"id" => "FortifyingCryShockwavePlayer"} = wave], types, stats, true) do
    power = stats["shielding_cry_an_additional_empowered_attack_per_X_mp"]
    cap = stats["shielding_cry_an_additional_empowered_attack_per_X_mp_mp_cap"]

    if all?(types, ~w(Warcry ShieldSkill EmpowersOtherSkill)) and
         all?(wave["active_skill"]["types"], ~w(Attack Hit Triggered ShieldSkill)) and
         Values.constant?(wave, "skill_triggered_manually_by_other_skill", 1) and
         is_integer(power) and power > 0 and is_integer(cap) and cap >= power and
         stats["warcry_minimum_benefit_if_monster_power_present"] == 1 and
         contains?(main, "Shield Wave when subsequent Shield [Attack|Attacks] deal damage") do
      {:shield_wave, %{power: power, cap: cap}}
    end
  end

  defp shield_wave(_, _, _, _), do: nil

  # Shield Charge can inflict an empowered hit despite its Travel role.
  # Resonating Shield explicitly forbids empowerment by Warcries.
  defp shield_hit(main, types, stats, true, reason) do
    if (reason == :lead or main["id"] == "ShieldChargePlayer") and
         all?(types, ~w(Attack ShieldSkill Hit NonWeaponAttack)) and "Triggered" not in types and
         not is_map_key(stats, "cannot_be_empowered_by_warcries") do
      cond do
        "Wall" not in types -> {:shield_wave, %{shatter: false}}
        contains?(main, "segments explode when shattered") -> {:shield_wave, %{shatter: true}}
        true -> nil
      end
    end
  end

  defp shield_hit(_, _, _, _, _), do: nil

  defp skeleton?(main, types) do
    all?(types, ~w(CreatesSkeletonMinion CreatesUndeadMinion HasReservation Persistent)) and
      contains?(main, "[Reviving]")
  end

  defp cleric(main, types) do
    if skeleton?(main, types) and contains?(main, "heal other minions and revive fallen Skeletons") do
      {:reviving_skeleton, %{}}
    end
  end

  defp sacrifice?(%{"spirit" => cost}, %{"id" => "SacrificePlayer"} = main, types) when is_integer(cost) and cost > 0 do
    all?(types, ~w(HasReservation Persistent Minion)) and
      contains?(main, "[Undead] [Reviving] [Minion|Minions] can be used in place of [Corpse|Corpses]") and
      contains?(main, "[Reviving|Revive] more slowly")
  end

  defp sacrifice?(_, _, _), do: false

  # A manually fired Frostbolt provides a second way to activate
  # Snap, without assuming that we can inflict an ailment on a boss.
  defp frostbolt(%{"id" => "FrostboltPlayer"}, types, true, :lead) do
    if all?(types, ~w(Spell Projectile ProjectilesFromUser Cold Hit)), do: {:frostbolt_blast, %{}}
  end

  defp frostbolt(_, _, _, _), do: nil

  defp snap(%{"id" => "SnapPlayer"} = main, types, true) do
    if all?(types, ~w(Spell Hit Cold SkillConsumesFreeze)) and
         contains?(main, "cast on a Frostbolt to create a larger cold blast") and
         Enum.any?(main["stat_sets"], &(&1["id"] == "SnapColdPlayer")) do
      {:frostbolt_blast, %{}}
    end
  end

  defp snap(_, _, _), do: nil

  defp corpse(%{"id" => "DetonateDeadPlayer"} = main, types, true) do
    if all?(types, ~w(TargetsDestructibleCorpses Spell Hit Area)) and contains?(main, "[Corpse] to violently explode") do
      {:sacrificed_skeleton, %{blast: true}}
    end
  end

  defp corpse(main, types, true) do
    if all?(types, ~w(TargetsDestructibleCorpses CreatesUndeadMinion Duration)) and
         contains?(main, "Consume a [Corpse|Corpse] or [Charges|Power Charge] to create a short-lived Zombie") do
      {:sacrificed_skeleton, %{}}
    end
  end

  defp corpse(_, _, _), do: nil

  def join(pool) do
    uses =
      for {key, skill} <- pool, {event, _} <- skill.actions.uses, reduce: %{} do
        acc -> Map.update(acc, event, [key], &[key | &1])
      end

    for {source, skill} <- pool,
        {event, _} <- skill.actions.gives,
        payoff <- Map.get(uses, event, []),
        payoff != source,
        path <- finish(pool, %{event: event, source: source, payoff: payoff}, pool[payoff].actions.uses[event]) do
      path
    end
    |> Enum.sort_by(&{&1.event, &1.source, &1.payoff, &1[:projectile]})
  end

  defp finish(pool, %{event: :war_banner} = pair, _) do
    if get_in(pool, ["SkillGemWarBanner", :actions, :banner]) do
      [Map.put(pair, :banner, "SkillGemWarBanner")]
    else
      []
    end
  end

  defp finish(pool, %{event: :sacrificed_skeleton} = pair, _) do
    if get_in(pool, ["SkillGemSacrifice", :actions, :sacrifice]) do
      [Map.put(pair, :sacrifice, "SkillGemSacrifice")]
    else
      []
    end
  end

  defp finish(pool, pair, %{through_wall: true}) do
    for {key, skill} <- pool,
        skill.actions.projectile,
        key not in [pair.source, pair.payoff],
        do: Map.put(pair, :projectile, key)
  end

  defp finish(_, pair, _), do: [pair]

  def steps(%{projectile: key} = pair), do: [pair.source, pair.payoff, key]
  def steps(%{banner: key} = pair), do: [pair.payoff, pair.source, key]
  def steps(%{sacrifice: key} = pair), do: [pair.source, key, pair.payoff]
  def steps(pair), do: [pair.source, pair.payoff]

  # Both readers require a separate action with an actual Detonator part.
  # A fuse expiring by itself does not qualify.
  def detonation?(%{event: event}), do: event in [:gas_cloud, :grenade]
  def detonation?(_), do: false

  # A projectile passing through an infused wall needs a third action.
  # A persistent reservation cannot be moved off its active set. Only
  # try transitions with an identifiable window between two actions.
  # Toxic Pustule is a triggered secondary skill of Toxic Domain. A
  # Bloom's duration alone cannot establish that grant on another set.
  def swappable?(%{projectile: _}), do: false

  def swappable?(%{event: event}),
    do: event in [:gas_cloud, :grenade, :fire_infusion, :cold_infusion, :lightning_infusion]

  def same_hands?(pool, pair) when is_map(pair), do: same_hands?(pool, steps(pair))

  def same_hands?(pool, keys) do
    case for(key <- keys, %{types: [_ | _] = types} <- [pool[key]], do: types) do
      [] -> true
      [first | rest] -> Enum.any?(first, fn weapon -> Enum.all?(rest, &(weapon in &1)) end)
    end
  end

  def roles(pool, changed) do
    for pair <- join(pool),
        Enum.all?(steps(pair), &({:skill, &1} not in changed)),
        same_hands?(pool, pair) or swappable?(pair),
        skill <- steps(pair),
        role = if(skill == pair.source, do: :supply, else: :follow_up) do
      {skill, {role, pair.event}}
    end
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end
end
