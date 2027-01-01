defmodule Yap.Calculations.Mechanics.Glory do
  @moduledoc """
  Independent evidence for attacks that can start a Glory cycle, skills
  that spend it, and discs produced by a separate trigger. Do not infer
  an opening hit from the spender's own damage or the name of a skill.
  """
  alias Yap.Calculations.{Chains, SkillRole}
  alias Yap.Calculations.Mechanics.{Checks, Encounters, Facts, Values}

  @swords ["One Hand Sword", "Two Hand Sword"]
  @dunes "Metadata/Items/Gems/SkillGemAscendancySandOfTheSlums"
  @youth "AscendancyDuelist1StyleSelection1"

  def grant, do: @dunes
  def socket, do: "30726"
  def choice, do: "52303"

  # This is a selectable effect, not a grant of the parent socket. The
  # tree supplies the choice text while the gem export owns its triggers.
  def granted?(%{
        id: @youth,
        source: %{"id" => @youth, "stats" => %{"dummy_display_weaponmaster_youth" => 1} = stats},
        choice: %{
          id: "52303",
          grants: %{"Sand of the Dunes" => %{"description" => text}},
          text: ["Grants Skill: <underline>{Sand of the Dunes}"]
        }
      })
      when map_size(stats) == 1 and is_binary(text) do
    String.contains?(text, "[Trigger] a Sand Disk when you [HeavyStun|Heavy Stun] a target")
  end

  def granted?(_), do: false

  # Search the active delivery supported by these spenders. A different
  # weapon needs an explicit proof of carry-over before it can qualify.
  def keys(gems) do
    for {key, %{"kind" => "skill", "parts" => [%{"types" => tags} | _]}} <- gems,
        is_list(tags) and "Attack" in tags and "Hit" in tags and "Melee" in tags,
        do: key
  end

  def builder(key, %{"id" => id, "kind" => "skill", "name" => name} = gem, %{"effects" => [main | _] = effects}) do
    types = main["active_skill"]["types"] || []

    with true <- id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key],
         true <- Checks.socket?(gem, effects),
         :damage <- SkillRole.role(gem, effects),
         true <- SkillRole.independent_attack?(effects, nil, %{}),
         true <- "Melee" in types and "Channel" not in types,
         true <- Enum.any?(main["active_skill"]["weapon_restrictions"] || [], &(&1 in @swords)),
         true <- paid?(main) do
      shock = Values.value(main, "active_skill_base_physical_damage_%_to_convert_to_lightning")
      shocks = is_integer(shock) and shock > 0 and Values.value(main, "never_shock") != 1
      stuns = Values.value(main, "cannot_stun") != 1
      secondary = if(shocks, do: [:melee_shock], else: []) ++ if(stuns, do: [:stunning_hit], else: [])

      %Facts{
        source: {:skill, key},
        name: name,
        origin: id,
        effect: main["id"],
        produces: [:attack_glory | secondary],
        optional_outputs: secondary,
        triggers: [:eligible_attack_hit],
        conditions: [:attack_connects],
        input_keys: if(shocks, do: ["active_skill_base_physical_damage_%_to_convert_to_lightning"], else: [])
      }
    else
      _ -> nil
    end
  end

  def builder(_, _, _), do: nil

  defp paid?(main) do
    Enum.all?(1..20, &match?(n when is_integer(n) and n > 0, Values.single_cost(main, &1)))
  end

  defp spender?(main) do
    active = main["active_skill"]

    active["is_manually_casted"] == true and active["weapon_restrictions"] == @swords and
      ~w(CanGainGlory Duration HasUsageCondition) -- active["types"] == [] and
      Values.constant?(main, "base_deal_no_damage", 1) and paid?(main)
  end

  def sandblast([%{"id" => "SandblastPlayer"} = main]) do
    with true <- spender?(main) and Encounters.glory?(main),
         true <- ~w(Attack Melee Hit CreatesSandDisk) -- main["active_skill"]["types"] == [],
         %{} = disk <- Chains.part(main, "SandblastSandDiskPlayer"),
         true <- disk?(disk, 10_000, 30),
         1 <- Values.value(disk, "sand_disks_attach_to_source_object_instead"),
         10 <- Values.value(disk, "sand_vortex_duration_+%_final_per_newly_created_disk_radius"),
         100 <- Values.value(disk, "sand_vortex_maximum_duration_+%_final_per_newly_created_disk_radius") do
      %{cost: 100, duration: 10_000, interval: 150, extension: 10, maximum: 100, hit: disk}
    else
      _ -> nil
    end
  end

  def sandblast(_), do: nil

  def storm([%{"id" => "ShockAndAwePlayer"} = main, %{"id" => "ChargedArcBoltsPlayer"} = bolts]) do
    with true <- spender?(main) and "Buff" in main["active_skill"]["types"],
         types when is_list(types) <- bolts["active_skill"]["types"],
         true <- ~w(Attack Hit Projectile) -- types == [],
         50 <- Values.value(main, "active_skill_requires_X_glory"),
         500 <- Values.value(main, "active_skill_hundred_times_generates_glory_per_shock"),
         10_000 <- Values.value(main, "base_skill_effect_duration"),
         true <- Values.fixed_cooldown?(bolts, 100, 3),
         1 <- Values.value(bolts, "charged_bolts_projectile_triggered_by_empowered_skill_on_hit"),
         1 <- Values.value(bolts, "never_shock"),
         1 <- Values.value(bolts, "attack_is_not_melee_override") do
      %{cost: 50, per_shock: 5, duration: 10_000, interval: 100, stock: 3, hit: bolts}
    else
      _ -> nil
    end
  end

  def storm(_), do: nil

  def dunes(
        %{
          "id" => "SandDiskPlayer",
          "active_skill" => %{
            "display_name" => "Sand of the Dunes",
            "is_manually_casted" => false,
            "types" => types,
            "weapon_restrictions" => []
          }
        } = main
      )
      when is_list(types) do
    with true <- ~w(Attack Hit Triggered InbuiltTrigger CreatesSandDisk) -- types == [],
         %{} = disk <- Chains.part(main, "WeaponmasterEncrustSandDiskPlayer"),
         true <- disk?(disk, 1400, 15),
         100 <- Values.value(disk, "weaponmaster_trigger_sand_disk_on_heavy_stun_%_chance"),
         1 <- Values.value(disk, "cannot_stun"),
         1 <- Values.value(disk, "sand_disks_do_not_move"),
         1 <- Values.value(disk, "triggerable_in_any_set") do
      %{duration: 1400, interval: 150, radius: 15}
    else
      _ -> nil
    end
  end

  def dunes(_), do: nil

  defp disk?(disk, duration, radius) do
    Values.constant?(disk, "is_sand_disk_stat_set", 1) and
      Values.constant?(disk, "base_skill_effect_duration", duration) and
      Values.constant?(disk, "active_skill_base_area_of_effect_radius", radius) and
      Values.constant?(disk, "sand_disk_hit_frequency_ms", 150) and
      Values.constant?(disk, "sand_disk_base_number_of_disks_to_create", 1)
  end
end
