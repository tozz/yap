defmodule Yap.Calculations.Mechanics.InteractionInputs do
  @moduledoc """
  Attribute the inputs of a verified outcome to its exact effect and stat
  set. This only accounts for evidence in the catalogue. It cannot grant an
  interaction or imply that another outcome on the same socket was verified.
  """

  def keys(%{category: :interaction, effect: id, produces: events}, id, set) do
    for event <- events, key <- fields(event, id, set), do: key
  end

  # Shock and Awe triggers a distinct effect with its own stat set.
  def keys(
        %{category: :interaction, effect: "ShockAndAwePlayer", produces: events},
        "ChargedArcBoltsPlayer",
        %{"id" => "ChargedArcBoltsPlayer"}
      ) do
    if :charged_bolts in events do
      ~w(charged_bolts_projectile_triggered_by_empowered_skill_on_hit never_shock attack_is_not_melee_override)
    else
      []
    end
  end

  def keys(_, _, _), do: []

  @nova ~w(tornado_shot_projectile_range base_skill_effect_duration base_number_of_projectiles)
  @disks ~w(is_sand_disk_stat_set sand_disk_base_number_of_disks_to_create active_skill_base_area_of_effect_radius)
  @pulses @disks ++ ~w(base_skill_effect_duration sand_disk_hit_frequency_ms)

  defp fields(:interception, "TornadoShotPlayer", %{"id" => "TornadoShotNovaPlayer"}), do: @nova

  defp fields(:interception, "BlazingVortexPlayer", %{"id" => "BlazingVortexPlayer"}),
    do: ~w(base_number_of_tornado_shots_allowed number_of_additional_projectiles active_skill_fire_tornado_cooldown_ms)

  defp fields(:interception, "BlazingVortexPlayer", %{"id" => "BlazingVortexNovaPlayer"}),
    do: @nova ++ ~w(tornado_shot_number_of_hits_allowed tornado_shot_projectile_damage_+%_final)

  defp fields(:copied_cone, "IceShotPlayer", %{"id" => "IceShotShardPlayer"}),
    do: ~w(number_of_projectiles_cannot_be_modified base_number_of_projectiles)

  defp fields(:timed_copy, "SnipePlayer", %{"id" => "SnipePlayer"}),
    do:
      ~w(attack_speed_modifiers_apply_to_over_time_cost base_minimum_channel_time_ms perfect_strike_timing_window_base_ms)

  defp fields(:timed_copy, "SnipePlayer", %{"id" => "SnipeExplosionPlayer"}), do: ["perfectly_timed"]

  defp fields(:copied_projectile, "DetonatingArrowPlayer", %{"id" => "DetonatingArrowPlayer"}),
    do: ~w(attack_speed_modifiers_apply_to_over_time_cost detonating_arrow_max_number_of_stages)

  # Pairings checks the two distinct labels, independently of the stat set IDs.
  defp fields(:copied_cloud, "GasArrowPlayer", %{"label" => ["GasCloud" | _]}),
    do: ~w(display_skill_poisons_without_hit base_skill_effect_duration)

  defp fields(:copied_cloud, "GasArrowPlayer", %{"label" => ["Explosion" | _]}),
    do: ["active_skill_base_physical_damage_%_to_convert_to_fire"]

  defp fields(event, "LightningArrowPlayer", %{"id" => "LightningArrowArcPlayer"})
       when event in [:copied_beam, :rod_burst],
       do: ~w(number_of_chains is_source_of_chaining_lightning_damage
              skill_lightning_rod_burst_delay_ms_override_on_damaging_lightning_rod)

  defp fields(:attached_disk, "SandblastPlayer", %{"id" => "SandblastPlayer"}),
    do: ["glory_generated_from_unique_monsters_+%_final"]

  defp fields(:attached_disk, "SandblastPlayer", %{"id" => "SandblastSandDiskPlayer"}),
    do:
      @pulses ++
        ~w(sand_disks_attach_to_source_object_instead sand_vortex_duration_+%_final_per_newly_created_disk_radius
           sand_vortex_maximum_duration_+%_final_per_newly_created_disk_radius)

  defp fields(:stun_disk, "SandDiskPlayer", %{"id" => "WeaponmasterEncrustSandDiskPlayer"}),
    do:
      @pulses ++
        ~w(weaponmaster_trigger_sand_disk_on_heavy_stun_%_chance cannot_stun sand_disks_do_not_move triggerable_in_any_set)

  defp fields(:frenzy_disks, "ChannelledSandScourPlayer", %{"id" => "ChannelledSandScourSandSlashPlayer"}), do: @disks
  defp fields(_, _, _), do: []
end
