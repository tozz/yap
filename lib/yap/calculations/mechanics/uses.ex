defmodule Yap.Calculations.Mechanics.Uses do
  @moduledoc """
  Which consumers can use an evidenced effect? A recommendation means
  there is a planning operation for this role. A combat check can measure
  events, timings or costs without pricing a hit. Neither implies activation.
  """
  alias Yap.Calculations.Mechanics.Values
  alias Yap.Calculations.Priorities

  @spells ~w(ArcPlayer SparkPlayer EssenceDrainPlayer ContagionPlayer IceNovaPlayer FrostboltPlayer FireballPlayer CometPlayer)
  def burst_spells, do: @spells

  def burst?(%{"id" => id, "active_skill" => %{"types" => types, "is_manually_casted" => true}} = main, rank)
      when id in @spells and is_list(types) do
    "Spell" in types and "Channel" not in types and
      match?(n when is_integer(n) and n > 0, Values.single_cost(main, rank))
  end

  def burst?(_, _), do: false

  @all [:recognize, :calculate, :recommend, :combat]
  def all, do: @all

  # Endpoints with a way to fit and recheck a whole direction. Other
  # providers may participate without being independent endpoints.
  @endpoints %{
    suppress_regeneration: :self_cast_curse,
    extra_knives: :extra_knives,
    linked_fire: :linked_fire,
    illusion: :illusion,
    ground_eruption: :ground_eruption
  }

  def direction(path) do
    finish = List.last(path)

    if Enum.all?(path, &(:recommend in &1.capabilities)) do
      case Enum.find_value(finish.produces, &@endpoints[&1]) do
        :extra_knives ->
          if Enum.any?(path, &(:eclipse in &1.produces)), do: :extra_knives

        :ground_eruption ->
          if Enum.any?(path, &(:aftershock in &1.requires)), do: :ground_eruption

        role ->
          role
      end
    end
  end

  @planning ~w(ritual_sacrifice anchor_drop conditional_jagged_ground additional_aftershock_chance small_passive_bonus blood_reservoir spell_leech self_cast_curse sanguimancy curse_zone witchtoad doom_blast faster_curse instant_curse
    persistent_curse darkness_gain attack_from_stealth eclipse darkness_on_stealth glory_on_kill pin_buildup
    ally_attack companion_strength sprint_self_hit companion_weapon_damage oversized_weapons ignore_main_strength main_hand_damage
    predators_mark mark_activation active_volcano extra_eruption jagged_ground self_slam aftershock_chance additional_slam_aftershock
    travelling_frostbolt remote_nova chaos_debuff totem_projectile
    attack_glory melee_shock attached_disk charged_bolts stun_disk engage_parry frenzy_charges frenzy_strikes frenzy_disks
    interception copied_projectile copied_cone timed_copy lightning_rod rod_burst copied_beam copied_cloud cloud_blast
    whirlwind empowered_twister poison_hit ordinary_poison_stacks
    necrotic_conversion necrotic_spread stronger_poison all_damage_poison single_poison
    two_companions unique_beast companion aggressive_minion defensive_minion spread)a ++ Map.keys(@endpoints)

  @encounter ~w(anchor_drop conditional_jagged_ground small_passive_bonus blood_reservoir self_cast_curse sanguimancy life_pickup curse_zone witchtoad doom_blast faster_curse
    persistent_curse instant_curse darkness_gain attack_from_stealth eclipse darkness_on_stealth glory_on_kill
    attack_glory melee_shock attached_disk charged_bolts stun_disk engage_parry frenzy_charges frenzy_strikes frenzy_disks
    redirect_charges share_charges
    interception copied_projectile copied_cone timed_copy lightning_rod rod_burst copied_beam copied_cloud cloud_blast
    extra_knives ally_attack linked_fire companion_strength sprint_self_hit illusion
    physical_reduction mana_pickup mana_defence poison_hit ordinary_poison_stacks stronger_poison
    all_damage_poison single_poison aftershock ground_eruption additional_slam_aftershock)a

  def interaction(%{produces: events, conditions: conditions}) do
    encounter =
      Enum.any?(events, &(&1 in @encounter)) or
        (:linked_to_slam in conditions and :jagged_ground in events)

    plan =
      Enum.any?(events, &(&1 in @planning)) and not (:doom_blast in events and :kill in conditions) and
        :manual_cast not in conditions

    # Pricing a range or applying an equipment rule establishes a
    # calculation without simulating a companion's attack cadence.
    calculate =
      encounter or Enum.any?(events, &(&1 in [:companion_weapon_damage, :oversized_weapons, :main_hand_damage]))

    capabilities(calculate, plan, encounter)
  end

  def modifier(stat, amount, eligible) do
    combat = stat in [:ancestral_bond, :totem_life, :additional_totems, :additional_ballistas, :quiver_effect]
    capabilities(true, eligible and Priorities.selectable?(stat, amount), combat)
  end

  def capabilities(calculate, recommend, combat) do
    for {role, true} <- [recognize: true, calculate: calculate, recommend: recommend, combat: combat], do: role
  end
end
