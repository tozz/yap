defmodule Yap.Calculations.Mechanics.Knowledge do
  @moduledoc """
  Immutable effects for one tree, gem/scaling and equipment revision.
  Discovery compiles the usable subset. The offline catalogue adds the
  remaining sockets, class replacements, numeric effects and observations.
  Only interactions are allowed into the dependency search. A grant is
  addressed by its provider, never by somebody else's matching effect ID.
  """
  alias Yap.Calculations.Mechanics.{
    Checks,
    Conversion,
    Facts,
    Frenzy,
    Glory,
    ItemModifiers,
    Projectiles,
    Parameters,
    Passive,
    Release,
    Slams,
    Support,
    Totems,
    Uses,
    Values
  }

  @enforce_keys [:revision, :patch]
  defstruct [:revision, :patch, effects: %{}, changed: [], approved: false]

  def effects(%__MODULE__{effects: effects}, source), do: Map.get(effects, source, [])
  def effects(knowledge, source, rank), do: Enum.map(effects(knowledge, source), &Facts.at_rank(&1, rank))

  def interactions(knowledge) do
    for {{kind, _}, effects} <- knowledge.effects,
        kind not in [:internal, :override],
        %Facts{category: :interaction} = effect <- effects,
        do: effect
  end

  def capabilities(effects) do
    for use <- Uses.all(), Enum.any?(effects, &(use in &1.capabilities)), do: use
  end

  defp extend(knowledge, effects) do
    if knowledge.approved do
      groups = Enum.group_by(effects, & &1.source)
      %{knowledge | effects: Map.merge(knowledge.effects, groups, fn _, existing, extra -> existing ++ extra end)}
    else
      knowledge
    end
  end

  @doc "An active grant has its own identity and restrictions, separate from a socket."
  def grant(origin, %{"effects" => [%{"id" => effect, "active_skill" => active} = main | _] = effects} = data)
      when is_binary(effect) do
    with %{"display_name" => name, "types" => types, "weapon_restrictions" => weapons} <- active,
         true <- Checks.provider?(origin, effects) and valid?(data) do
      %{effect: effect, name: name, types: types, weapons: weapons, main: main}
    else
      _ -> nil
    end
  end

  def grant(_, _), do: nil

  def valid?(data), do: Values.valid?(data) and Parameters.ranks?(data)

  def compile(revision, patch, gems, entries, uniques, scaling, gear \\ nil) do
    approved =
      case gear do
        nil -> Release.reference?(patch, revision)
        %{"patch" => ^patch} -> Release.checked?(gear)
        _ -> false
      end

    # A damaged private record must not break the rest of character
    # discovery, even when the broken rank is on an unrelated skill.
    invalid =
      for {id, data} <- scaling,
          not valid?(data) or not Checks.socket_primary?(id, hd(data["effects"])["id"]),
          do: id

    scaling = Map.drop(scaling, invalid)

    changed_gems =
      for {key, %{"id" => id} = gem} <- gems,
          id in invalid or not matches_socket?(gem, scaling[id]),
          do: {if(gem["kind"] == "support", do: :support, else: :skill), key}

    sockets =
      for key <- Facts.gem_keys() do
        type = if String.starts_with?(key, "Support"), do: :support, else: :skill
        {{type, key}, Facts.gem(key, gems, scaling)}
      end

    keys = MapSet.new(Facts.passive_keys())

    passives =
      for {key, entry} <- entries, key in keys or Passive.candidate?(entry.id) do
        kind = if String.starts_with?(entry.id || "", "Ascendancy"), do: :ascendancy, else: :passive
        {{kind, key}, Facts.passive(key, entry, kind, scaling, gear)}
      end

    items =
      Enum.flat_map(uniques, fn u ->
        source = {:unique, u.key}
        primary = Facts.unique(u.key, u.item, u.flags, u.grants, scaling)

        if gear && Yap.Calculations.CompanionDamage.local?(u.item["game_id"]) do
          range = Facts.main_hand(u.key, u.item, gear)
          extra = if u.grants != [] or primary != nil, do: [{source, primary}], else: []
          extra ++ [{source, range}]
        else
          [{source, primary}]
        end
      end)

    supports =
      for key <- Support.keys(), do: {{:support, key}, Support.socket(key, gems[key], scaling)}

    records = sockets ++ passives ++ items
    changed = for {id, f} <- records ++ supports, not approved or is_nil(f), into: MapSet.new(changed_gems), do: id

    casts =
      for key <- Facts.spell_keys(gems),
          approved,
          {:skill, key} not in changed,
          cast <- Facts.casts(key, gems[key], scaling),
          do: cast

    slams =
      for key <- Slams.keys(gems),
          approved,
          gem = gems[key],
          fact = Slams.socket(key, gem, scaling[gem["id"]]),
          fact.source not in changed,
          do: fact

    shots =
      for key <- Projectiles.keys(gems),
          approved and {:skill, key} not in changed,
          gem = gems[key],
          shot <- Projectiles.outcomes(key, gem, scaling),
          do: shot

    builders =
      for key <- Glory.keys(gems),
          approved and {:skill, key} not in changed,
          gem = gems[key],
          data = scaling[gem["id"]],
          action <- [Glory.builder(key, gem, data), Frenzy.action(key, gem, data)],
          action != nil,
          do: action

    interactions = for {id, %Facts{} = f} <- records, approved, id not in changed, do: f
    graph = Enum.flat_map(casts ++ interactions ++ slams ++ shots ++ builders, &describe(&1, scaling, patch))

    # Checking payment for an unassisted cast is a different claim
    # from simulating that spell's damage.
    payments =
      for %{source: {:skill, _}} = f <- Enum.uniq_by(graph, & &1.source),
          [main | _] <- [scaling[f.origin]["effects"]],
          role = payment(main) do
        {subject, conditions} = role

        %Facts{
          source: f.source,
          name: f.name,
          effect: f.effect,
          origin: f.origin,
          category: :payment,
          subject: subject,
          conditions: conditions,
          requires: f.requires,
          costs: f.costs,
          timing: f.timing,
          scaling:
            Map.new(f.scaling, fn {rank, row} ->
              {rank, %{row | ranges: %{}, modifies: Map.take(row.modifies, [:mana_cost_permyriad])}}
            end),
          capabilities: [:recognize, :calculate, :combat]
        }
      end

    links =
      for {{:support, key} = id, %{} = support} <- supports,
          approved,
          id not in changed,
          effect <- support_effects(key, support, gems[key], scaling),
          do: effect

    placements =
      for key <- Totems.keys(gems),
          approved and {:skill, key} not in changed,
          gem = gems[key],
          fact <- Totems.facts(key, gem, scaling[gem["id"]]["effects"]),
          do: fact

    items = if approved, do: ItemModifiers.facts(gear), else: []

    %__MODULE__{revision: revision, patch: patch, changed: Enum.sort(changed), approved: approved}
    |> extend(graph ++ links ++ payments ++ items ++ placements)
  end

  defp matches_socket?(gem, %{"effects" => [main | _]}) do
    main["is_support"] == (gem["kind"] == "support") and Checks.reservation?(gem, main)
  end

  defp matches_socket?(_, _), do: true

  defp payment(%{"id" => "ArchmagePlayer"} = main) do
    if is_integer(Values.ranked(main, :mana_cost_permyriad, 1)), do: {:maximum_mana, [:reserved, :burst]}
  end

  defp payment(main) do
    if Uses.burst?(main, 1), do: {:burst, [:manual_cast, :check_links]}
  end

  # A class replacement has a separate source even when it happens to
  # reproduce a base effect. Only bind data from the actual grant.
  def describe(%Facts{} = f, scaling, patch) do
    parts = scaling[f.origin]["effects"] || []
    main = Enum.find(parts, &(&1["id"] == f.effect))
    {parameters, inputs} = Parameters.read_with_inputs(main, patch)
    modifies = Map.merge(f.modifies, parameters || %{})
    triggers = Enum.uniq(f.triggers ++ triggers(f.effect))

    timing =
      Map.take(modifies, [
        :delay_ms,
        :base_delay_ms,
        :interval_ms,
        :recent_window_ms,
        :drain_delay_ms,
        :drain_interval_ms,
        :spawn_ms,
        :cooldown_ms
      ])

    fact = %{
      f
      | modifies: modifies,
        input_keys: f.input_keys ++ inputs,
        triggers: triggers,
        timing: Map.merge(timing, f.timing),
        damage: Map.merge(f.damage, damage(f, main)),
        capabilities: Uses.interaction(f),
        costs: Map.take(modifies, [:glory_required])
    }

    active = profile(fact, main)
    triggered = Checks.triggered_by(f.effect)

    case Enum.find(parts, &(&1["id"] == triggered and not is_nil(triggered))) do
      nil ->
        [active]

      effect ->
        delivery = %Facts{
          source: f.source,
          name: f.name,
          origin: f.origin,
          effect: triggered,
          input_keys: Checks.trigger_inputs(triggered),
          category: :trigger,
          owner: f.owner,
          conditions: f.conditions,
          requires: f.requires,
          triggers: triggers,
          damage: %{types: [:chaos]},
          timing: Map.take(timing, [:delay_ms]),
          capabilities: [:recognize, :combat]
        }

        [active, profile(delivery, effect)]
    end
  end

  @doc false
  def profile(f, nil), do: f

  def profile(f, main) do
    p = Values.profile(main)
    damage = if p.ranges == %{}, do: f.damage, else: Map.put(f.damage, :ranges, p.ranges)

    %{
      f
      | modifies: Map.merge(p.modifies, f.modifies),
        input_keys: f.input_keys ++ p.input_keys,
        costs: Map.merge(p.costs, f.costs),
        timing: Map.merge(p.timing, f.timing),
        damage: damage,
        scaling: p.ranks
    }
  end

  defp triggers("SupportImpendingDoomTwoPlayer"), do: [:curse_removed]
  defp triggers("ViciousHexSupportPlayer"), do: [:kill]
  defp triggers("SupportDoedresUndoingPlayer"), do: [:toad_lands]
  defp triggers("ShadowIllusionPlayer"), do: [:hit_while_sprinting]
  defp triggers("QueensProcessionReservationPlayer"), do: [:sprint_contact]
  defp triggers("AssassinsMarkPlayer"), do: [:immobilised_before_expiry]
  defp triggers("WhirlingBladesPlayer"), do: [:ambush]
  defp triggers("SupportGloryOnKillPlayer"), do: [:kill]
  defp triggers("SupportConcealPlayer"), do: [:enter_stealth]
  defp triggers(_), do: []

  defp damage(%{effect: "HolyflameLinkPlayer"}, _), do: %{types: [:fire], scope: :linked_attacks}
  defp damage(%{effect: "QueensProcessionReservationPlayer"}, _), do: %{types: [:physical], scope: :self}
  defp damage(%{effect: "WhirlingBladesPlayer"}, _), do: %{scope: :weapon_hit}

  defp damage(%{spell: {_, fields}}, _) do
    types =
      for type <- ~w(physical fire cold lightning chaos)a,
          "spell_minimum_base_#{type}_damage" in fields or "base_#{type}_damage_to_deal_per_minute" in fields,
          do: type

    %{types: types, scope: :spell}
  end

  defp damage(_, main) do
    case Conversion.primary(main) do
      nil -> %{}
      conversion -> %{conversion: conversion}
    end
  end

  @unpriced ~w(non_ailment high_mana_spell_damage physical_per_life spell_damage_percent physical_damage_percent)a
  @blockers %{
    no_critical_hits: [:critical_hit],
    no_chaos_damage: [:chaos_damage],
    no_elemental_damage: [:elemental_damage]
  }
  @resource ~w(cost_percent mana_to_life_percent mana_efficiency)a

  defp support_effects(key, support, gem, scaling) do
    [main] = scaling[gem["id"]]["effects"]

    for {stat, value} <- Map.drop(support, [:id, :name]), value != 0 do
      prevents = Map.get(@blockers, stat, [])
      priced = stat not in @unpriced and prevents == []

      conditions =
        cond do
          stat in @resource or prevents != [] ->
            [:linked_skill]

          stat == :gain_as_cold ->
            [:linked_hit]

          stat == :physical_per_life ->
            [:linked_skill, :pay_life_cost]

          stat == :high_mana_spell_damage ->
            [:linked_spell, :above_90_percent_mana]

          stat == :non_ailment and support.id == "SupportSwiftAfflictionPlayerThree" ->
            [:non_ailment_damage_over_time, :duration_below_one_second]

          stat == :non_ailment ->
            [:non_ailment_damage_over_time]

          stat in [:physical_damage_percent, :spell_damage_percent] ->
            [:linked_skill]

          stat in [:extra_physical, :elemental, :max_phys] ->
            [:supported_weapon_attack]

          true ->
            [:viper_strike]
        end

      effect = %Facts{
        source: {:support, key},
        name: support.name,
        origin: gem["id"],
        effect: support.id,
        category: :support,
        subject: stat,
        modifies: %{stat => value},
        prevents: prevents,
        conditions: conditions,
        capabilities: Uses.capabilities(priced, false, priced or prevents != [])
      }

      profile(effect, main)
    end
  end
end
