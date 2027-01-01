defmodule Yap.Calculations.MechanicsInteractionInputsTest do
  use Yap.DataCase, async: true

  alias Yap.Calculations.Chains
  alias Yap.Calculations.Mechanics.{Facts, Frenzy, Glory, Projectiles, SocketEffects}
  import Yap.MechanicsFixtures, only: [baseline: 1, pins: 0, sample: 0]

  test "bow interactions trace only the stat sets that proved their outcomes" do
    for pin <- pins() do
      records = baseline(pin).records

      pending = records[{:skill, "SkillGemSnipe"}].untraced
      # The ordinary explosion supplies the timing flag. The frozen one does not.
      assert Enum.count(pending, &(&1 == "perfectly_timed")) == 1
      assert Enum.count(pending, &(&1 == "perfect_strike_timing_window_base_ms")) == 2
      assert Enum.count(pending, &(&1 == "attack_speed_modifiers_apply_to_over_time_cost")) == 2

      pending = records[{:skill, "SkillGemDetonatingArrow"}].untraced
      assert Enum.count(pending, &(&1 == "attack_speed_modifiers_apply_to_over_time_cost")) == 1

      pending = records[{:skill, "SkillGemGasArrow"}].untraced
      refute "display_skill_poisons_without_hit" in pending
      refute "active_skill_base_physical_damage_%_to_convert_to_fire" in pending
      refute "number_of_projectiles_cannot_be_modified" in records[{:skill, "SkillGemIceShot"}].untraced

      pending = records[{:skill, "SkillGemLightningArrow"}].untraced
      refute "is_source_of_chaining_lightning_damage" in pending
      delay = "skill_lightning_rod_burst_delay_ms_override_on_damaging_lightning_rod"
      assert Enum.count(pending, &(&1 == delay)) == 1

      tornado = records[{:skill, "SkillGemTornadoShot"}].untraced
      vortex = records[{:internal, Chains.provider(:vortex)}].untraced
      refute "tornado_shot_projectile_range" in tornado
      refute "tornado_shot_projectile_range" in vortex
      assert "tornado_shot_projectile_damage_+%_final" in tornado
      refute "tornado_shot_projectile_damage_+%_final" in vortex
      assert Enum.count(vortex, &(&1 == "active_skill_fire_tornado_cooldown_ms")) == 1
      assert Enum.count(vortex, &(&1 == "tornado_shot_number_of_hits_allowed")) == 1
    end
  end

  test "an ordinary copy does not trace a cloud whose explosion changed" do
    {_, _, gems, _, scaling} = sample()
    key = "SkillGemGasArrow"
    gem = gems[key]
    changed = put_in(scaling, [gem["id"], "effects", Access.at(0), "stat_sets", Access.at(2), "label"], ["Other"])
    proofs = Projectiles.outcomes(key, gem, changed)
    assert [%{produces: [:copied_projectile]}] = proofs

    fields = SocketEffects.extract({:skill, key}, gem, changed[gem["id"]], proofs)
    assert "display_skill_poisons_without_hit" in fields.pending
    assert "active_skill_base_physical_damage_%_to_convert_to_fire" in fields.pending
  end

  test "Sandblast, Sand Scour and the Ascendancy grant have different disk evidence" do
    for pin <- pins() do
      records = baseline(pin).records
      dunes = records[{:internal, Glory.grant()}].untraced
      blast = records[{:skill, "SkillGemSandblast"}].untraced
      scour = records[{:skill, "SkillGemSandScour"}].untraced

      for pending <- [dunes, blast, scour] do
        refute "sand_disk_base_number_of_disks_to_create" in pending
        refute "is_sand_disk_stat_set" in pending
        assert "sand_disk_final_area_of_effect_+%_final" in pending
      end

      refute "sand_disk_hit_frequency_ms" in dunes
      refute "weaponmaster_trigger_sand_disk_on_heavy_stun_%_chance" in dunes
      refute "sand_disk_hit_frequency_ms" in blast
      refute "glory_generated_from_unique_monsters_+%_final" in blast
      refute "sand_vortex_maximum_duration_+%_final_per_newly_created_disk_radius" in blast
      assert "sand_disk_hit_frequency_ms" in scour
    end
  end

  test "a repeated disk or bolt stat on the primary skill stays pending, as does a bolt without a proof" do
    {_, _, gems, _, scaling} = sample()
    key = "SkillGemSandScour"
    gem = gems[key]
    disks = "sand_disk_base_number_of_disks_to_create"
    data = add_primary(scaling[gem["id"]], disks)
    proof = Frenzy.action(key, gem, data)
    refute disks in proof.input_keys
    fields = SocketEffects.extract({:skill, key}, gem, data, [proof])
    assert Enum.count(fields.pending, &(&1 == disks)) == 1

    key = "SkillGemShockAndAwe"
    gem = gems[key]
    trigger = "charged_bolts_projectile_triggered_by_empowered_skill_on_hit"
    data = add_primary(scaling[gem["id"]], trigger)
    proof = Facts.gem(key, gems, Map.put(scaling, gem["id"], data))
    pending = fn facts -> SocketEffects.extract({:skill, key}, gem, data, facts).pending end
    assert Enum.count(pending.([proof]), &(&1 == trigger)) == 1
    assert Enum.count(pending.([]), &(&1 == trigger)) == 2
    assert Enum.count(pending.([%{proof | category: :observation}]), &(&1 == trigger)) == 2
  end

  test "a change to the triggered bolt's projectile type invalidates its planning proof" do
    {_, _, gems, _, scaling} = sample()
    id = gems["SkillGemShockAndAwe"]["id"]
    effects = scaling[id]["effects"]
    assert Glory.storm(effects)
    changed = update_in(effects, [Access.at(1), "active_skill", "types"], &List.delete(&1, "Projectile"))
    refute Glory.storm(changed)
  end

  defp add_primary(data, key) do
    path = ["effects", Access.at(0), "stat_sets", Access.at(0), "static", "stats"]
    update_in(data, path, &(&1 ++ [%{"id" => key, "value" => 1, "type" => "constant"}]))
  end
end
