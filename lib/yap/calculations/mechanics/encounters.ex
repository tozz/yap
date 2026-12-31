defmodule Yap.Calculations.Mechanics.Encounters do
  @moduledoc """
  Evidence for standalone combat checks. Unlike an interaction, these
  effects do not provide a new event to the route generator. A supported
  weapon hit can be priced separately from a skill's other parts.
  """
  alias Yap.Calculations.{Chains, Progression}
  alias Yap.Calculations.Chains.Mirage
  alias Yap.Calculations.Mechanics.{Checks, CombatStats, Conversion, Facts, Knowledge, Quarterstaff, Values}
  import Yap.Calculations.Mechanics.Values, only: [constant?: 3]

  @banners Checks.banners()
  @skills Checks.encounter_skills()

  def banners, do: @banners
  def keys, do: Map.keys(@skills)

  def socket({:skill, key} = source, gem, [main | _] = parts) when is_map_key(@skills, key) do
    with %{"id" => origin, "name" => name} <- gem,
         true <- origin in ["Metadata/Items/Gem/" <> key, "Metadata/Items/Gems/" <> key],
         %{"id" => id, "active_skill" => %{"display_name" => ^name}} <- main,
         true <- id == @skills[key] and Checks.socket?(gem, parts) do
      base = fact(source, name, origin, id)

      case List.keyfind(@banners, id, 0) do
        nil ->
          attack(base, main)

        {_, part, _, _, _} ->
          effect = Enum.find(parts, &(&1["id"] == part))

          if banner?(main, effect) do
            %{
              base
              | subject: :banner_placement,
                operation: :spend,
                effect: part,
                costs: %{glory_required: 100, spirit_reserved: 30},
                timing: %{duration_ms: 10_000},
                conditions: [:reserve_spirit, :enough_glory],
                triggers: [:eligible_attack_hit]
            }
          end
      end
    else
      _ -> nil
    end
  end

  def socket(_, _, _), do: nil

  @staff Quarterstaff.attacks()
  defp attack(%{effect: effect} = base, main) when effect in @staff do
    if Quarterstaff.reviewed?(main) do
      extra = if effect == "FallingThunderPlayer", do: [], else: [:falling_thunder_sequence]
      hit(base, main, extra)
    end
  end

  defp attack(base, main) do
    active = main["active_skill"]
    weapon = if base.effect in ["IceShotPlayer", "LightningArrowPlayer"], do: "Bow", else: "Dagger"
    conversion = Conversion.weapon(main)

    if active["weapon_restrictions"] == [weapon] and is_list(active["types"]) and "Attack" in active["types"] and
         "Hit" in active["types"] and
         conversion != :changed and Enum.all?(1..20, &is_integer(Values.damage_multiplier(main, &1))) do
      hit(base, main, [])
    end
  end

  defp hit(base, main, extra) do
    conversion = Conversion.primary(main)
    damage = if conversion, do: %{conversion: conversion}, else: %{}

    Knowledge.profile(
      %{
        base
        | subject: :weapon_hit,
          operation: :scale,
          damage: damage,
          conditions: [:legal_socket, :weapon_requirements, :measured_weapon, :verified_links | extra]
      },
      main
    )
  end

  defp fact(source, name, origin, id) do
    %Facts{
      source: source,
      name: name,
      origin: origin,
      effect: id,
      category: :encounter,
      capabilities: [:recognize, :calculate, :combat]
    }
  end

  def grant(
        {:ascendancy, key} = source,
        %{id: id, source: %{"granted_skill" => origin} = data} = node,
        [main | _] = parts
      ) do
    with {^id, ^origin, expected} <- Checks.encounter_grants()[key],
         %{effect: ^expected} <- Knowledge.grant(origin, %{"effects" => parts}) do
      f = fact(source, node.name, origin, expected)

      case expected do
        "HeraldOfChayulaPlayer" ->
          chain(f, parts, :decay)

        "MetaMirageDeadeyePlayer" ->
          chain(f, parts, :mirage)

        _ ->
          if checked = granted(f, main, parts, data["stats"]) do
            Knowledge.profile(%{checked | conditions: [:allocated_notable | checked.conditions]}, main)
          end
      end
    else
      _ -> nil
    end
  end

  def grant(_, _, _), do: nil

  def item(activations, scaling) do
    origin = Chains.provider(:vortex)

    if grant = Enum.find(activations, &(&1.origin == origin)) do
      base = fact(grant.source, grant.name, origin, grant.effect)
      chain(base, scaling[origin]["effects"], :vortex) || :drift
    end
  end

  # Use the same evidence as the encounter, including secondary stat
  # sets. Never count a placed vortex or a Mirage as a successful hit.
  defp chain(f, [main | _] = parts, kind) do
    scaling = %{f.origin => %{"effects" => parts}}

    proofs =
      for rank <- 1..Progression.rank(100) do
        case kind do
          :mirage -> Mirage.evidence(scaling, rank)
          _ -> Chains.evidence(kind, scaling, rank)
        end
      end

    if Enum.all?(proofs) do
      chain_effects(kind, Knowledge.profile(f, main), proofs)
    end
  end

  defp chain_effects(:decay, f, [proof | _] = ranks) do
    decay = %{
      f
      | subject: :decay,
        operation: :apply,
        triggers: [:non_herald_attack_hit],
        produces: [:decay],
        conditions: [:allocated_notable, :compatible_weapon],
        capabilities: [:recognize, :calculate, :recommend, :combat]
    }

    wrath = fact(f.source, f.name, f.origin, proof.action["id"])

    wrath = %{
      wrath
      | subject: :dreamers_wrath,
        operation: :consume,
        consumes: [:decay],
        conditions: [:allocated_notable, :living_target, :manual_activation],
        damage: %{scope: :explosion, types: [:chaos]},
        prevents: [:inflict_decay],
        timing: %{cast_ms: proof.cast_ms},
        modifies: %{chaos_per_decay: 1}
    }

    [ranked(decay, ranks, &%{modifies: %{decay_per_hit: &1.per_hit}}), Knowledge.profile(wrath, proof.action)]
  end

  defp chain_effects(:mirage, f, [proof | _] = ranks) do
    mirage = %{
      f
      | subject: :mirage,
        operation: :summon,
        owner: :clone,
        triggers: [:player_projectile_attack],
        conditions: [:allocated_notable, :separate_socket, :compatible_weapon],
        modifies: %{damage_percent: proof.modifier},
        timing: %{cooldown_ms: proof.cooldown_ms},
        capabilities: [:recognize, :calculate, :recommend, :combat]
    }

    ranked(mirage, ranks, &%{timing: %{duration_ms: &1.duration_ms}})
  end

  defp chain_effects(:vortex, f, [proof | _] = ranks) do
    vortex = %{
      f
      | subject: :projectile_copy,
        operation: :copy,
        triggers: [:projectile_enters_vortex],
        conditions: [:equipped, :bow, :within_range],
        modifies: %{hit_limit: proof.limit, range_m: proof.range_m},
        timing: %{
          cooldown_ms: proof.cooldown * 1_000,
          duration_ms: proof.duration * 1_000,
          interval_ms: proof.interval_ms
        }
    }

    ranked(vortex, ranks, &%{modifies: %{max_copies: &1.copies, damage_percent: &1.modifier}})
  end

  defp ranked(f, ranks, project) do
    empty = %{modifies: %{}, ranges: %{}, timing: %{}, costs: %{}}

    scaling =
      for {proof, rank} <- Enum.with_index(ranks, 1), into: %{} do
        # Only the cost and timer of the setup carry over. A projectile
        # copy scales the intercepted hit, not the placement attack.
        setup = Map.get(f.scaling, rank, empty)
        base = %{empty | costs: setup.costs, timing: setup.timing}
        {rank, Map.merge(base, project.(proof), fn _, existing, values -> Map.merge(existing, values) end)}
      end

    %{f | scaling: scaling}
  end

  defp granted(%{effect: "BloodstalkerPlayer"} = f, main, _, _) do
    if bloodstalker?(main) do
      %{
        f
        | subject: :life_recovery,
          operation: :recover,
          triggers: [:prey_kill],
          modifies: %{maximum_life_percent: 15},
          conditions: [:prey_marked]
      }
    end
  end

  defp granted(%{effect: "IntoTheShadowsPlayer"} = f, main, _, _) do
    if shadows?(main),
      do: %{f | subject: :stealth, operation: :grant, triggers: [:hit_taken], timing: %{grace_ms: 2000}}
  end

  defp granted(%{effect: "MountedChargePlayer"} = f, main, _, _) do
    if glory?(main),
      do: %{
        f
        | subject: :first_charge,
          operation: :spend,
          costs: %{glory_required: 100},
          triggers: [:eligible_attack_hit]
      }
  end

  defp granted(%{effect: "HonourboundBladeEmpowermentPlayer"} = f, main, parts, stats) do
    wave = Enum.find(parts, &(&1["id"] == "HonourboundBladeShockwavePlayer"))

    if honour?(main, wave, stats) do
      %{
        f
        | subject: :honourbound,
          operation: :spend,
          costs: %{valour_per_attack: 5},
          triggers: [:maximum_valour],
          conditions: [:strike],
          timing: %{shockwave_cooldown_ms: 250}
      }
    end
  end

  def bloodstalker?(%{"id" => "BloodstalkerPlayer"} = effect) do
    constant?(effect, "bloodstalker_%_maximum_life_recovered_on_marked_kill", 15) and
      Values.fixed_cooldown?(effect, 9000, 1) and
      constant?(effect, "base_skill_effect_duration", 8000) and
      constant?(effect, "skill_reset_a_cooldown_charge_only_from_empty_on_kill_with_any_skill", 1)
  end

  def bloodstalker?(_), do: false

  def shadows?(%{"id" => "IntoTheShadowsPlayer"} = effect) do
    constant?(effect, "skill_into_the_shadows_triggered_when_hit", 1) and
      constant?(effect, "skill_stealth_grace_period_override_ms", 2000) and Values.fixed_cooldown?(effect, 8000, 1)
  end

  def shadows?(_), do: false

  def honour?(skill, wave, stats) do
    constant?(skill, "honourbound_blade_consumes_X_valour_per_attack", 5) and
      constant?(skill, "triggered_on_reaching_max_valour", 1) and
      constant?(skill, "skill_cannot_gain_valour_while_honourbound", 1) and
      Values.fixed_cooldown?(wave, 250, 1) and
      CombatStats.matches?(stats, :valour)
  end

  def glory?(effect) do
    constant?(effect, "active_skill_requires_X_glory", 100) and
      constant?(effect, "active_skill_generates_mp_%_glory_per_attack_hit", 100) and
      constant?(effect, "glory_generated_from_unique_monsters_+%_final", -50)
  end

  def banner?(main, effect) do
    with {_, part, key, amount, _} <- List.keyfind(@banners, main["id"], 0),
         true <- effect["id"] == part do
      glory?(effect) and constant?(effect, key, amount) and
        constant?(effect, "base_skill_effect_duration", 10000) and
        constant?(effect, "active_skill_can_generate_glory_even_if_an_instance_of_this_skill_is_active", 1) and
        main["static"]["reservations"]["spirit"] == 30 and speed?(effect)
    else
      _ -> false
    end
  end

  defp speed?(%{"id" => "WarBannerPlayer"} = effect),
    do: constant?(effect, "base_skill_buff_banner_attack_speed_+%_to_apply", 25)

  defp speed?(_), do: true
end
