defmodule Yap.Calculations.Mechanics.Totems do
  @moduledoc """
  One placement rule for the passive and for an item granting it.
  The keystone's numbers are in its description. Its raw stat only
  identifies the permission, so both must agree.
  """
  alias Yap.Calculations.Mechanics.{Checks, Facts, Values}

  @price 75
  @multiplier 2
  @description "Your [Totem] [Limit] is doubled\nNo [Charges|Charge] requirement for placing [Totem|Totems]\n[Totem|Totems] reserve #{@price} [Spirit] each"
  @raw "keystone_ancestral_bond"
  @identity "passive_keystone_ancestral_bond"

  def passive?(%{id: @identity, text: [@description], source: %{"id" => @identity, "stats" => %{@raw => 1} = stats}})
      when map_size(stats) == 1, do: true

  def passive?(_), do: false

  def price, do: @price

  def keys(gems) do
    for {key, %{"kind" => "skill", "parts" => [%{"types" => types} | _]}} <- gems,
        is_list(types) and "TotemsAreBallistae" in types,
        do: key
  end

  def describe(fact) do
    %{
      fact
      | produces: [:ancestral_bond],
        prevents: [:placement_charge],
        modifies: Map.put(fact.modifies, :totem_limit_multiplier, @multiplier),
        costs: %{spirit_per_totem: @price}
    }
  end

  # A meta gem such as Mortar Cannon needs a separate payload. A
  # projectile with the word Ballista in its name is not a summoner.
  def ballista?([
        %{
          "is_support" => false,
          "active_skill" => %{"types" => types, "is_manually_casted" => true, "weapon_restrictions" => ["Crossbow"]}
        } = main,
        %{
          "is_support" => false,
          "active_skill" => %{"types" => attack, "is_manually_casted" => false, "weapon_restrictions" => ["Crossbow"]}
        } = payload
      ])
      when is_list(types) and is_list(attack) do
    ~w(SummonsTotem TotemsAreBallistae Limit Duration) -- types == [] and
      ~w(UsedByTotem Attack RangedAttack Hit) -- attack == [] and "Meta" not in types and
      match?(n when is_number(n) and n > 0, life_multiplier(main)) and
      Values.constant?(main, "base_skill_summons_ballista_totems", 1) and
      Values.constant?(main, "base_number_of_totems_allowed", 1) and
      Values.constant?(main, "base_deal_no_damage", 1) and
      Values.constant?(payload, "skill_used_by_totem", 1) and
      match?(n when is_integer(n) and n > 0, Values.value(main, "base_totem_duration"))
  end

  def ballista?(_), do: false

  def life_multiplier(main), do: main["active_skill"]["skill_totem_life_multiplier"]

  def facts(key, gem, [main, shot] = parts) do
    if ballista?(parts) and Checks.socket?(gem, parts) do
      base = %Facts{
        source: {:skill, key},
        origin: gem["id"],
        effect: main["id"],
        name: gem["name"],
        category: :placement,
        subject: :totem_limit,
        operation: :set,
        input_keys:
          ~w(base_skill_summons_ballista_totems base_number_of_totems_allowed base_totem_duration base_deal_no_damage),
        produces: [:ballista_placement],
        conditions: [:equipped_crossbow, :payable_placement, :available_totem_slot],
        modifies: %{
          totem_limit: Values.value(main, "base_number_of_totems_allowed"),
          life_multiplier: life_multiplier(main)
        },
        timing: %{duration_ms: Values.value(main, "base_totem_duration")},
        capabilities: [:recognize, :calculate, :combat]
      }

      payload = %Facts{
        source: base.source,
        origin: base.origin,
        name: base.name,
        effect: shot["id"],
        category: :placement,
        owner: :totem,
        requires: [:ballista_placement],
        subject: :ranged_attack,
        input_keys: ["skill_used_by_totem"]
      }

      [base, payload]
    else
      []
    end
  end

  def facts(_, _, _), do: []

  def ballista_limit(_, _, _, true), do: 1

  def ballista_limit(base, totals, extra, false) do
    slots = base + Map.get(totals, :additional_totems, 0) + Map.get(totals, :additional_ballistas, 0) + extra
    if totals[:ancestral_bond] == 1, do: slots * @multiplier, else: slots
  end
end
