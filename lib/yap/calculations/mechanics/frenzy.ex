defmodule Yap.Calculations.Mechanics.Frenzy do
  @moduledoc """
  A way to apply Parried and a way to consume it are separate capabilities.
  Consuming it produces one pool. Alternatives that use that pool compete
  even if both skills also have ordinary, unconditional attack parts.
  """
  alias Yap.Calculations.{Chains, SkillRole}
  alias Yap.Calculations.Mechanics.{Checks, Facts, Glory, Values}

  @charges "consume_parry_debuff_on_hit_to_gain_X_frenzy_charges"
  @strikes "eviscerate_number_of_flickers_per_frenzy_charges_consumed"

  def action(
        key,
        %{"id" => id, "kind" => "skill"} = gem,
        %{"effects" => [%{"active_skill" => active} = main | _] = parts} = data
      ) do
    with true <- main["id"] in ~w(EngagePlayer EvisceratePlayer ChannelledSandScourPlayer),
         true <- id == "Metadata/Items/Gems/" <> key and Checks.socket?(gem, parts),
         true <-
           active["is_manually_casted"] == true and
             active["weapon_restrictions"] == ["One Hand Sword", "Two Hand Sword"],
         true <- "Melee" in active["types"],
         true <- SkillRole.available_attack?(parts, nil, %{}, %{}, :frenzy_strikes),
         :damage <- SkillRole.role(gem, parts),
         true <- Enum.all?(1..20, &match?(n when is_integer(n) and n > 0, Values.single_cost(main, &1))) do
      build(key, gem, data, main)
    else
      _ -> nil
    end
  end

  def action(_, _, _), do: nil

  defp build(key, gem, data, %{"id" => "EngagePlayer"} = main) do
    with %{} = hit <- Glory.builder(key, gem, data),
         true <- ~w(GeneratesCharges SkillConsumesParried) -- main["active_skill"]["types"] == [],
         true <- Values.constant?(main, "base_cannot_apply_parried", 1),
         true <- Enum.all?(1..20, &(charges(main, &1) in 1..3)) do
      %{
        hit
        | requires: [:engage_parry],
          produces: [:frenzy_charges],
          conditions: [:same_parried_enemy | hit.conditions],
          triggers: [:consumes_parried],
          input_keys: [@charges, "base_cannot_apply_parried" | hit.input_keys]
      }
    else
      _ -> nil
    end
  end

  defp build(key, gem, _, main) do
    with true <- "SkillConsumesFrenzyChargesOnUse" in main["active_skill"]["types"],
         %{} = proof <- spend(main) do
      %Facts{
        source: {:skill, key},
        name: gem["name"],
        origin: gem["id"],
        effect: main["id"],
        consumes: [:frenzy_charges],
        produces: [proof.event, :attack_glory],
        conditions: [:charge_available],
        modifies: proof.effects,
        input_keys: proof.fields
      }
    else
      _ -> nil
    end
  end

  def charges(main, rank), do: Values.value(main, @charges, rank)

  def spend(%{"id" => "EvisceratePlayer"} = main) do
    if Values.constant?(main, "active_skill_requires_X_frenzy_charges", 1) and
         Values.constant?(main, "cannot_gain_frenzy_charges_during_skill", 1) and
         Values.constant?(main, @strikes, 3) and
         Values.constant?(main, "eviscerate_attack_speed_+%_final_while_flickering", 480) do
      %{
        event: :frenzy_strikes,
        effects: %{strikes: 3, more_speed: 480},
        fields: [
          @strikes,
          "active_skill_requires_X_frenzy_charges",
          "cannot_gain_frenzy_charges_during_skill",
          "eviscerate_attack_speed_+%_final_while_flickering"
        ]
      }
    end
  end

  def spend(%{"id" => "ChannelledSandScourPlayer"} = main) do
    with true <- "CreatesSandDisk" in main["active_skill"]["types"],
         true <-
           String.contains?(
             main["active_skill"]["description"] || "",
             "Consumes a [Charges|Frenzy Charge] if possible to additionally fire Sand Disks"
           ),
         %{} = disk <- Chains.part(main, "ChannelledSandScourSandSlashPlayer"),
         true <- Values.constant?(disk, "is_sand_disk_stat_set", 1),
         true <- Values.constant?(disk, "sand_disk_base_number_of_disks_to_create", 3),
         true <- Values.constant?(disk, "active_skill_base_area_of_effect_radius", 7) do
      %{
        event: :frenzy_disks,
        effects: %{disks: 3, radius: 7},
        # All three inputs belong to the separate Sand Slash stat set.
        fields: []
      }
    else
      _ -> nil
    end
  end

  def spend(_), do: nil
end
