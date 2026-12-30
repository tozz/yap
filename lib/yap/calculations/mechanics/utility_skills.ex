defmodule Yap.Calculations.Mechanics.UtilitySkills do
  @moduledoc """
  Optional player actions with an independently checked purpose. These
  readers authorize a suggestion, never a damage multiplier or uptime.
  """
  alias Yap.Calculations.Mechanics.{Checks, Values}
  alias Yap.Calculations.Progression

  @curses %{
    "SkillGemDespair" => {"DespairPlayer", "base_skill_buff_chaos_damage_resistance_%_to_apply", :negative},
    "SkillGemElementalWeakness" =>
      {"ElementalWeaknessPlayer", "base_skill_buff_all_elements_resistance_%_to_apply", :negative},
    "SkillGemVulnerability" => {"VulnerabilityPlayer", "base_skill_buff_total_armour_-_to_grant", :positive},
    "SkillGemEnfeeble" => {"EnfeeblePlayer", "base_skill_buff_damage_+%_final_to_apply", :negative}
  }

  @buffs %{
    "SkillGemTimeOfNeed" => {"TimeOfNeedPlayer", "skill_time_of_need_gain_x_life", :positive},
    "SkillGemWindDancer" => {"WindDancerPlayer", "wind_dancer_evasion_rating_+%_final_per_stage", :positive},
    "SkillGemWitheringPresence" => {"WitheringPresencePlayer", "skill_withering_presence_frequency_ms", :positive},
    "SkillGemOverwhelmingPresence" =>
      {"OverwhelmingPresencePlayer", "skill_overwhelming_pressure_aura_enemy_stun_threshold_+%_final", :negative},
    "SkillGemAttrition" =>
      {"AttritionPlayer",
       "skill_attrition_hit_damage_+%_final_vs_rare_or_unique_enemy_per_second_ever_in_presence_up_to_max", :positive},
    "SkillGemPlagueBearer" =>
      {"PlagueBearerPlayer", "plague_bearer_gains_%_of_damage_from_inflicted_poisons", :positive},
    "SkillGemHeraldOfPlague" =>
      {"HeraldOfPlaguePlayer", "herald_of_agony_poison_spread_on_kill_radius_base_magnitude_to_grant", :positive}
  }

  @rules Map.merge(@curses, @buffs)

  def keys, do: Map.keys(@rules)

  def read(key, gem, [main | _] = parts) when is_map_key(@rules, key) do
    {effect, field, sign} = @rules[key]

    if main["id"] == effect and signed?(main, field, sign) do
      cond do
        Checks.curse?(main) and is_map_key(@curses, key) and gem["kind"] == "skill" ->
          :curse

        is_map_key(@buffs, key) and gem["kind"] == "spirit" and gem["spirit"] == 30 and
          main["static"]["reservations"]["spirit"] == 30 and
          "Persistent" in main["active_skill"]["types"] and valid?(key, main, parts) ->
          :buff

        true ->
          nil
      end
    end
  end

  def read(_, _, _), do: nil

  defp signed?(main, id, sign) do
    Enum.all?(1..Progression.rank(100), fn rank ->
      value = Values.value(main, id, rank)
      is_integer(value) and ((sign == :positive and value > 0) or (sign == :negative and value < 0))
    end)
  end

  defp valid?("SkillGemPlagueBearer", _, [_, %{"id" => "PlagueBearerNovaPlayer"} = nova]),
    do: nova["active_skill"]["is_manually_casted"] == true

  defp valid?("SkillGemPlagueBearer", _, _), do: false

  # Older exports provide only the spread radius. If the count is
  # present it must work at every rank. Never assume a target count.
  defp valid?("SkillGemHeraldOfPlague", main, _) do
    count = "skill_spreads_each_poison_X_times_across_available_targets_when_spreading_poisons"
    fields = Values.primary(main)["static"]["stats"] || []
    not Enum.any?(fields, &(&1["id"] == count)) or signed?(main, count, :positive)
  end

  defp valid?("SkillGemWitheringPresence", main, _),
    do:
      "AffectsPresence" in main["active_skill"]["types"] and
        String.contains?(main["active_skill"]["description"] || "", "Wither")

  defp valid?("SkillGemTimeOfNeed", main, _),
    do: signed?(main, "base_cooldown_modifiable_repeat_interval_ms", :positive)

  defp valid?("SkillGemWindDancer", main, _), do: signed?(main, "wind_dancer_maximum_number_of_stages", :positive)
  defp valid?("SkillGemAttrition", main, _), do: signed?(main, "skill_attrition_presence_max_seconds", :positive)
  defp valid?(_, _, _), do: true
end
