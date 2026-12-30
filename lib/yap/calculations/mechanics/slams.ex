defmodule Yap.Calculations.Mechanics.Slams do
  @moduledoc """
  Derive the three roles independently, before the index finds any paths.
  A player's staged release, a modifier on that socket and a proxy hit
  are different events. A totem that consumes ground cannot create it.
  """
  alias Yap.Calculations.Mechanics.{Checks, Facts, SupportStats, Values}

  def keys(gems) do
    for {key, gem} <- gems, candidate?(gem), do: key
  end

  def candidate?(%{"kind" => "support", "allowed" => ["Slam"]}), do: true

  def candidate?(%{"kind" => "skill", "parts" => [%{"types" => types}]}) when is_list(types) do
    "Slam" in types and "GainsStages" in types
  end

  def candidate?(_), do: false

  def socket(key, %{"id" => id, "name" => name} = gem, %{"effects" => [main]} = data) do
    with true <- id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key],
         true <- Values.valid?(data),
         {kind, fields} <- evidence(key, gem, main) do
      fact = %Facts{source: {kind, key}, name: name, effect: main["id"], origin: id}
      struct!(fact, fields)
    else
      _ -> nil
    end
  end

  def socket(_, _, _), do: nil

  defp evidence(_, %{"kind" => "skill", "name" => name, "spirit" => nil} = gem, main) do
    with true <- Checks.socket?(gem, [main]),
         %{"display_name" => ^name, "types" => types, "is_manually_casted" => true, "is_skill_totem" => false} <-
           main["active_skill"],
         [] <- ~w(Attack Slam Channel GainsStages Hit) -- types,
         false <- Enum.any?(types, &(&1 in ~w(UsedByProxy UsedByTotem CannotCreateJaggedGround Triggered))),
         [impact, %{"label" => ["Aftershock" | _]} = wave] <- main["stat_sets"],
         ^impact <- Values.primary(main),
         %{
           "channelled_slam_max_stages" => stages,
           "base_minimum_channel_time_ms" => minimum,
           "channel_skill_end_animation_duration_override_ms" => animation
         } = stats <-
           Values.constants(main),
         %{"channelled_slam_max_stages" => ^stages, "aftershock_delay_ms" => delay} = aftershock <-
           Values.constants(main, wave["id"]),
         true <- stages > 0 and minimum > 0 and delay > 0 and animation > 0,
         true <- Enum.all?([stats, aftershock], &permitted?/1),
         true <- stages?(impact, stages),
         true <- costs?(main, "ManaPerMinute") do
      {:skill,
       [
         produces: [:self_slam, :aftershock],
         modifies: %{max_stages: stages, aftershocks_per_stage: 1},
         timing: %{
           minimum_channel_ms: minimum,
           release_animation_ms: animation,
           aftershock_delay_ms: delay,
           auto_release_after_max_ms: 1000
         },
         conditions: [:channel, :release_with_stage],
         triggers: [:release]
       ]}
    else
      _ -> nil
    end
  end

  defp evidence(
         key,
         %{
           "kind" => "support",
           "allowed" => ["Slam"],
           "excluded" => ["CannotCreateJaggedGround"],
           "adds" => ~w(Duration Area CreatesGroundEffect),
           "spirit" => nil
         } = gem,
         main
       ) do
    with true <- SupportStats.provider?(key, gem, [main]),
         true <- Checks.socket_primary?(gem["id"], main["id"]),
         true <- main["support_gem"]["supports_gems_only"] == false,
         true <-
           gem["description"] == "Supports Slam Skills, causing their Aftershocks to create patches of Jagged Ground.",
         %{
           "aftershocks_create_jagged_ground" => 1,
           "can_create_jagged_ground" => 1,
           "support_jagged_ground_base_duration_ms" => duration
         } = stats <- Values.constants(main),
         true <- duration > 0 and permitted?(stats),
         n when is_integer(n) and n > 0 <- main["static"]["cost_multiplier"] do
      {:support,
       [
         requires: [:aftershock],
         produces: [:jagged_ground],
         conditions: [:linked_to_slam],
         timing: %{duration_ms: duration},
         triggers: [:aftershock]
       ]}
    else
      _ -> nil
    end
  end

  # A chance for an extra wave can complement a chance-based source
  # of terrain. Neither roll replaces a guaranteed patch.
  defp evidence(
         key,
         %{
           "kind" => "support",
           "allowed" => ["Slam"],
           "excluded" => ~w(UsedByProxy Triggered Persistent),
           "adds" => [],
           "spirit" => nil,
           "lineage" => false
         } = gem,
         main
       ) do
    with true <- SupportStats.provider?(key, gem, [main]),
         true <- Checks.socket_primary?(gem["id"], main["id"]),
         %{"slam_aftershock_chance_%" => n} = stats when map_size(stats) == 1 and n in 1..100 <- Values.constants(main),
         100 <- main["static"]["cost_multiplier"] do
      {:support,
       [
         requires: [:self_slam],
         produces: [:additional_aftershock_chance],
         modifies: %{chance: n},
         conditions: [:chance, :linked_to_slam]
       ]}
    else
      _ -> nil
    end
  end

  defp evidence(_, _, _), do: nil

  defp stages?(%{"static" => %{"stat_text" => lines}}, stages) when is_map(lines) do
    Enum.any?(lines, fn {fields, description} ->
      is_binary(fields) and is_binary(description) and
        "channelled_slam_max_stages" in String.split(fields, "\n") and
        description ==
          "Maximum #{stages} Stages\nChannelling ends 1 second after reaching maximum Stages\nReleases 1 [Aftershock|Aftershock] per Stage"
    end)
  end

  defp stages?(_, _), do: false

  defp permitted?(stats) do
    Enum.all?(
      ~w(cannot_create_jagged_ground base_deal_no_damage supported_skill_is_triggered),
      &(Map.get(stats, &1, 0) == 0)
    )
  end

  defp costs?(main, pool) do
    Enum.all?(Map.keys(main["per_level"]), fn rank ->
      case Values.single_cost(main, String.to_integer(rank), pool) do
        n when is_integer(n) and n > 0 -> true
        _ -> false
      end
    end)
  end

  # Verify the separate granted hit, its recipient and its eruption set
  # even when the primary totem has a valid duration and placement cost.
  def receiver([placement, slam] = parts) do
    with true <- Values.valid?(%{"effects" => parts}),
         %{"is_manually_casted" => true, "is_skill_totem" => true, "types" => tags} <- placement["active_skill"],
         [] <- ~w(SummonsTotem CannotCreateJaggedGround) -- tags,
         %{"base_totem_duration" => duration, "cannot_create_jagged_ground" => 1} when duration > 0 <-
           Values.constants(placement),
         %{"is_manually_casted" => false, "types" => types} <- slam["active_skill"],
         [] <- ~w(UsedByTotem UsedByProxy Slam Hit CannotCreateJaggedGround) -- types,
         [hit, %{"label" => ["JaggedGroundEruption" | _]} = eruption] <- slam["stat_sets"],
         ^hit <- Values.primary(slam),
         true <- Enum.all?([hit, eruption], &proxy?(slam, &1)),
         true <- costs?(placement, "Mana") do
      [timing: %{duration_ms: duration}, triggers: [:totem_slam]]
    else
      _ -> nil
    end
  end

  def receiver(_), do: nil

  defp proxy?(slam, set) do
    match?(%{"skill_used_by_totem" => 1, "cannot_create_jagged_ground" => 1}, Values.constants(slam, set["id"]))
  end
end
