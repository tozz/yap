defmodule Yap.Calculations.Mechanics.SocketEffects do
  @moduledoc """
  Read a stat on one part of a socket, including a support's triggered
  spell. Only this part can gain a capability or a restriction. Generic
  observations cannot activate a link, generate an event or price damage.
  """
  alias Yap.Calculations.Mechanics.{
    Checks,
    Conversion,
    Facts,
    InteractionInputs,
    ItemEffects,
    Knowledge,
    Quarterstaff,
    Support,
    SupportStats,
    Values
  }

  @exclusions %{
    "base_deal_no_damage" => [:damage],
    "never_freeze" => [:freeze],
    "never_ignite" => [:ignite],
    "never_shock" => [:shock],
    "active_skill_never_freeze_shock_ignite" => [:freeze, :shock, :ignite],
    "cannot_inflict_elemental_ailments" => [:elemental_ailment],
    "cannot_pin" => [:pin],
    "cannot_break_armour" => [:armour_break],
    "cannot_cause_bleeding" => [:bleed],
    "cannot_create_jagged_ground" => [:create_jagged_ground],
    "cannot_extract_impale" => [:extract_impale],
    "cannot_consume_cold_infusions" => [:consume_cold_infusion],
    "cannot_consume_fire_infusions" => [:consume_fire_infusion],
    "cannot_consume_lightning_infusions" => [:consume_lightning_infusion],
    "cannot_consume_infusions" => [:consume_infusion],
    "cannot_consume_power_frenzy_endurance_charges" => [
      :consume_power_charge,
      :consume_frenzy_charge,
      :consume_endurance_charge
    ],
    "cannot_inflict_blind" => [:blind],
    "active_skill_cannot_manually_reload" => [:manual_reload],
    "attack_speed_cannot_be_modified" => [:modify_attack_speed]
  }

  @fields %{
    "active_skill_base_area_of_effect_radius" => {:radius_dm, :set, :area},
    "active_skill_base_secondary_area_of_effect_radius" => {:secondary_radius_dm, :set, :area},
    "base_secondary_skill_effect_duration" => {:duration_ms, :set, :secondary_effect},
    "base_totem_range" => {:range_dm, :set, :totem},
    "base_skill_detonation_time" => {:detonation_ms, :set, :detonation},
    "base_maximum_seals_for_skill" => {:seals, :limit, :sealed_skill},
    "number_of_chains" => {:chains, :set, :chain},
    "base_skill_area_of_effect_+%" => {:area_of_effect, :increase, :skill_effect},
    "active_skill_damage_+%_final_while_dual_wielding" => {:damage, :multiply, :dual_wielding},
    "movement_speed_+%_final_while_performing_action" => {:movement_speed, :multiply, :during_action},
    "movement_speed_acceleration_+%_per_second_while_performing_action" =>
      {:movement_acceleration_per_second, :increase, :during_action},
    "movement_speed_while_performing_action_locked_duration_%" => {:locked_movement_percent, :set, :during_action},
    "base_number_of_projectiles" => {:projectiles, :set, :projectile},
    "base_minimum_channel_time_ms" => {:minimum_channel_ms, :set, :channel},
    "channel_skill_end_animation_duration_override_ms" => {:release_animation_ms, :set, :channel},
    "base_skill_effect_duration" => {:duration_ms, :set, :skill_effect},
    "base_number_of_crossbow_bolts" => {:bolts, :set, :crossbow},
    "base_totem_duration" => {:duration_ms, :set, :totem},
    "base_number_of_totems_allowed" => {:limit, :set, :totem},
    "support_double_barrel_number_of_crossbow_bolts_+" => {:bolts, :add, :crossbow},
    "active_skill_requires_X_glory" => {:required_glory, :require, :skill_use},
    "sacrifice_%_life_on_skill_use" => {:life_percent, :sacrifice, :skill_use},
    "base_projectile_speed_+%" => {:projectile_speed, :increase, :projectiles},
    "wall_maximum_length_+%" => {:maximum_length, :increase, :wall},
    "support_combo_finisher_required_number_of_combo_stacks" => {:combo_stacks, :require, :finisher},
    "skill_maximum_number_of_combo_stacks" => {:combo_stacks, :limit, :combo},
    "support_increased_armour_break_armour_break_amount_+%_final" => {:armour_break, :multiply, :armour_break},
    "support_overpower_hit_damage_stun_multiplier_+%_final" => {:stun_buildup, :multiply, :hit},
    "support_stronger_ignites_hit_damage_+%_final" => {:damage, :multiply, :hit},
    "support_stronger_ignites_ignite_effect_+%_final" => {:magnitude, :multiply, :ignite},
    "base_bleed_duration_+%" => {:duration, :increase, :bleed},
    "support_totem_life_+%_final" => {:life, :multiply, :totem},
    "totem_duration_+%" => {:duration, :increase, :totem},
    "channelled_slam_max_stages" => {:stages, :limit, :channelled_slam},
    "aftershock_delay_ms" => {:delay_ms, :set, :aftershock},
    "skill_jagged_ground_base_duration_ms" => {:duration_ms, :set, :jagged_ground},
    "support_jagged_ground_base_duration_ms" => {:duration_ms, :set, :jagged_ground},
    "support_toxic_residue_poison_effect_+%_final" => {:poison_magnitude, :multiply, :coated_projectile},
    "toxic_domain_mana_cost_+%" => {:mana_cost, :increase, :inside_toxic_bloom},
    "support_additional_fissures_damage_+%_final" => {:damage, :multiply, :fissure},
    "support_additional_fissures_skill_speed_+%_final" => {:speed, :multiply, :fissure},
    "base_number_of_additional_fissures" => {:fissures, :add, :fissure},
    "support_spectral_arrows_maximum_spectral_arrows" => {:spectral_arrows, :limit, :spectral_arrows},
    "support_spectral_arrows_base_duration_ms" => {:inactivity_ms, :set, :no_new_spectral_projectile},
    "support_spectral_arrows_delay_between_projectiles_ms" => {:delay_ms, :set, :spectral_arrows},
    "surpassing_chance_x%_to_gain_endurance_charge_per_monster_power_on_heavy_stun" =>
      {:endurance_charge_per_power, :surpassing_chance, :heavy_stun},
    "surpassing_chance_%_to_gain_endurance_charge_per_monster_power_on_full_armour_break" =>
      {:endurance_charge_per_power, :surpassing_chance, :full_armour_break},
    "warcry_grant_X_rage_per_5_power" => {:rage_per_five_power, :gain, :warcry}
  }

  def internal({:internal, id} = source, name, data, facts) do
    fields = extract(source, %{"id" => id, "name" => name}, data, facts)
    effects = Enum.map(fields.effects, &%{&1 | conditions: [:active_provider | &1.conditions]})
    %{fields | effects: effects}
  end

  def extract(source, gem, %{"effects" => [main | _] = parts} = data, facts) do
    bound = elem(source, 0) != :internal or facts != []
    valid = bound and Knowledge.valid?(data) and provider?(source, gem, parts)
    proofs = for fact <- facts, valid and fact.source == source and fact.origin == gem["id"], do: fact

    results =
      for part <- parts, is_map(part), set <- List.wrap(part["stat_sets"]), is_map(set) do
        primary = part == main and set["id"] == main["id"]

        traced =
          if primary do
            Enum.flat_map(
              facts,
              &(Support.inputs(&1) ++ SupportStats.inputs(&1) ++ Conversion.inputs(&1) ++ ItemEffects.inputs(&1))
            )
            |> Enum.uniq()
          else
            []
          end

        stats = for %{"id" => key} <- List.wrap(set["static"]["stats"]), is_binary(key), do: key
        constants = if valid, do: Values.constants(part, set["id"]), else: %{}

        scoped =
          for {key, amount} <- constants,
              key not in traced,
              fact = observe(source, gem, part, set, primary, key, amount),
              do: {key, fact}

        # A triggered spell may have its own rank table. Never consume a
        # stat of the same name on its parent, a sibling or another set.
        profiled =
          for fact <- facts,
              fact.origin == gem["id"] and fact.effect == part["id"],
              key <- inputs(fact, set["id"]),
              do: key

        linked = Enum.flat_map(proofs, &InteractionInputs.keys(&1, part["id"], set))
        used = Enum.uniq(traced ++ profiled ++ linked ++ Enum.map(scoped, &elem(&1, 0)))
        {Enum.map(scoped, &elem(&1, 1)), stats, stats -- used}
      end

    %{
      effects: Enum.flat_map(results, &elem(&1, 0)),
      total: Enum.sum_by(results, &length(elem(&1, 1))),
      pending: Enum.flat_map(results, &elem(&1, 2))
    }
  end

  def extract(_, _, _, _), do: %{effects: [], total: 0, pending: []}

  defp inputs(%{effect: id, input_keys: keys}, id), do: keys
  defp inputs(fact, id), do: Quarterstaff.inputs(fact, id)

  defp provider?({:support, key}, gem, parts), do: SupportStats.provider?(key, gem, parts)
  defp provider?({:internal, id}, _, parts), do: Checks.provider?(id, parts)

  defp provider?({:skill, key}, gem, parts) do
    gem["id"] in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key] and Checks.socket?(gem, parts)
  end

  defp observe(source, gem, part, set, primary, key, n) do
    if fields = rule(key, n) do
      types = part["active_skill"]["types"] || []

      scope =
        cond do
          part["is_support"] == true -> :linked_skill
          "UsedByTotem" in types -> :totem_skill
          "UsedByProxy" in types -> :proxy_skill
          primary -> :primary_part
          true -> :secondary_part
        end

      base = %Facts{
        source: source,
        origin: gem["id"],
        effect: set["id"],
        name: gem["name"],
        category: :observation,
        owner: owner(scope)
      }

      fact = struct!(base, fields)
      %{fact | conditions: [scope | fact.conditions]}
    end
  end

  defp owner(:totem_skill), do: :totem
  defp owner(:proxy_skill), do: :proxy
  defp owner(:linked_skill), do: :linked_skill
  defp owner(_), do: :player

  defp rule(key, 1) when is_map_key(@exclusions, key), do: [operation: :prevent, prevents: @exclusions[key]]
  defp rule("can_perform_skill_while_moving", 1), do: [operation: :permit, subject: :movement_during_use]
  defp rule("can_create_jagged_ground", 1), do: [operation: :permit, subject: :jagged_ground]
  defp rule("is_area_damage", 1), do: [operation: :classify, subject: :area_damage]
  defp rule("base_is_projectile", 1), do: [operation: :classify, subject: :projectile]
  defp rule("attack_is_not_melee_override", 1), do: [operation: :exclude, subject: :melee_attack]
  defp rule("attack_is_melee_override", 1), do: [operation: :classify, subject: :melee_attack]

  defp rule("ballistic_projectiles_always_bounce", 1),
    do: [operation: :permit, subject: :bounce, conditions: [:ballistic_projectile]]

  defp rule("triggerable_in_any_set", 1), do: [operation: :permit, subject: :cross_set_trigger]

  defp rule("skill_triggered_by_support_which_grants_it", 1),
    do: [operation: :trigger, subject: :granted_skill, triggers: [:granting_support], conditions: [:support_condition]]

  defp rule("secondary_skill_triggered_by_primary_skill_of_gem", 1),
    do: [operation: :trigger, subject: :secondary_skill, triggers: [:primary_skill], conditions: [:primary_condition]]

  defp rule("skill_triggered_manually_by_other_skill", 1),
    do: [operation: :trigger, subject: :dependent_skill, triggers: [:other_skill], conditions: [:manual_trigger]]

  defp rule("toxic_domain_pustule_chance_%", 100),
    do: [
      operation: :trigger,
      subject: :toxic_pustule,
      triggers: [:projectile_attack_hit],
      conditions: [:inside_toxic_bloom]
    ]

  defp rule("cannot_cause_stun_but_allow_stun_buildup", 1),
    do: [operation: :prevent, prevents: [:stun], conditions: [:stun_buildup_allowed]]

  defp rule("support_poison_gas_clouds_applies_residue_to_projectile", 1) do
    [
      operation: :apply,
      subject: :poison_coating,
      requires: [:gas_cloud],
      triggers: [:projectile_crossing],
      conditions: [:player_or_ally_projectile]
    ]
  end

  defp rule("aftershocks_create_jagged_ground", 1) do
    [operation: :create, subject: :jagged_ground, triggers: [:aftershock], conditions: [:slam]]
  end

  defp rule(key, n) when is_map_key(@fields, key) and n != 0 do
    {subject, op, condition} = @fields[key]

    if n > 0 or op in [:increase, :multiply, :add] do
      [subject: subject, operation: op, conditions: [condition], modifies: %{subject => n}]
    end
  end

  defp rule(_, _), do: nil
end
