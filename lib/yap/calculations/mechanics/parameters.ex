defmodule Yap.Calculations.Mechanics.Parameters do
  @moduledoc """
  Checked quantities shared by the graph and encounter calculations.
  Each entry names a field on the primary part of one granted effect.
  A changed value needs review before either consumer can use the rule.
  """
  alias Yap.Calculations.Mechanics.{Uses, Values}

  @curses ~w(TemporalChainsPlayer DespairPlayer VulnerabilityPlayer EnfeeblePlayer ElementalWeaknessPlayer)
  @fields %{
    "WhirlingBladesPlayer" => [
      base_knives: {"base_number_of_projectiles", 20},
      knives_per_darkness: {"num_additional_projectiles_per_darkness_consumed", 1},
      dual_percent: {"active_skill_projectile_count_+%_final_while_dual_wielding", 35}
    ],
    "EclipsePlayer" => [
      glory_required: {"active_skill_requires_X_glory", 100},
      darkness_as_glory_percent: {"active_skill_generates_%_of_darkness_gained_as_glory", 100},
      drain_delay_ms: {"eclipse_duration_until_darkness_drain_starts_ms", 3000},
      increased_drain_percent: {"eclipse_darkness_drain_+%", 100},
      drain_interval_ms: {"eclipse_darkness_drain_update_delay_ms", 1000},
      darkness_gain_percent: {"darkness_gained_+%_final_from_eclipse_to_grant", -80}
    ],
    "SupportDoedresUndoingPlayer" => [
      zones: {"maximum_curse_zones_allowed", 2},
      toads_per_zone: {"max_toads_per_doedre_cursed_ground", 4},
      spawn_ms: {"doedre_cursed_ground_toad_spawn_interval_ms", 250}
    ],
    "SupportImpendingDoomTwoPlayer" => [
      curse_duration_percent: {"support_impending_doom_curse_duration_+%_final", -60},
      delay_ms: {"vicious_hex_explosion_delay_ms_maximum", 400}
    ],
    "SupportFocusedCursePlayer" => [curse_delay_percent: {"support_focus_curse_curse_delay_+%_final", -50}],
    "HolyflameLinkPlayer" => [player_life_percent: {"flame_link_added_fire_attack_damage_from_life_%", 2}],
    "SquireCompanionPlayer" => [
      recent_damage_percent: {"dynamic_minion_skills_used_in_8_seconds_damage_+%_final", 20},
      levels_below_player: {"mercenary_companion_level_equals_player_level_minus_1", 1},
      attribute_per_gem: {"mercenary_companion_attributes_per_socketed_gem_of_attribute", 25}
    ],
    "AssassinsMarkPlayer" => [
      stacks: {"apply_X_critical_weakness_when_your_marks_activate", 10},
      mark_ms: {"base_skill_effect_duration", 4000}
    ]
  }

  def curses, do: @curses

  # A resource model can have unchanged constants but lose the stat
  # it actually uses at the character's rank. Verify the base ranks a
  # level 1–100 character can reach. Higher linked ranks remain exact
  # lookups when the user has equipped that support.
  @bursts Uses.burst_spells()
  @ranked ~w(EclipsePlayer SquireCompanionPlayer HolyflameLinkPlayer QueensProcessionReservationPlayer
              ArchmagePlayer SirensScalesPlayer WhirlingBladesPlayer BloodstalkerPlayer) ++ @curses ++ @bursts
  def ranks?(%{"effects" => [%{"id" => id} = main | _]}) when id in @ranked do
    Enum.all?(1..Yap.Calculations.Progression.rank(100), &valid_rank?(id, main, &1))
  end

  def ranks?(_), do: true

  defp valid_rank?(id, main, rank) when id in @bursts, do: Uses.burst?(main, rank)

  defp valid_rank?("EclipsePlayer", main, rank) do
    positive?(Values.ranked(main, :darkness_drain_per_minute, rank)) and positive?(Values.single_cost(main, rank))
  end

  defp valid_rank?("SquireCompanionPlayer", main, rank), do: positive?(Values.ranked(main, :base_attributes, rank))
  defp valid_rank?("ArchmagePlayer", main, rank), do: positive?(Values.ranked(main, :mana_cost_permyriad, rank))

  defp valid_rank?("HolyflameLinkPlayer", main, rank) do
    match?({a, b} when is_integer(a) and a > 0 and is_integer(b), Values.range(main, :linked_fire, rank)) and
      is_integer(Values.ranked(main, :minion_damage_taken_percent, rank)) and
      positive?(Values.single_cost(main, rank, "ManaPerMinute"))
  end

  defp valid_rank?("QueensProcessionReservationPlayer", main, rank) do
    match?({a, b} when is_integer(a) and is_integer(b), Values.range(main, :physical_self_hit, rank))
  end

  defp valid_rank?("SirensScalesPlayer", main, rank) do
    match?(n when is_integer(n) and n < 0, Values.ranked(main, :physical_damage_taken, rank)) and
      positive?(Values.ranked(main, :mana_drain_per_minute, rank))
  end

  defp valid_rank?(id, main, rank) when id in @curses do
    positive?(Values.value(main, "base_skill_effect_duration", rank)) and positive?(Values.single_cost(main, rank))
  end

  defp valid_rank?(_, main, rank), do: positive?(Values.single_cost(main, rank))
  defp positive?(n), do: is_integer(n) and n > 0

  def read(effect, patch \\ nil) do
    {values, _} = read_with_inputs(effect, patch)
    values
  end

  def read_with_inputs(%{"id" => "QueensProcessionReservationPlayer"} = main, "1." <> _ = patch) do
    more = if patch == "1.0.0", do: 100, else: 300

    match_fields(main,
      interval_ms: {"base_cooldown_modifiable_repeat_interval_ms", 300},
      more_stun: {"locust_dash_self_hit_stun_multiplier_+%_final", more}
    )
  end

  def read_with_inputs(%{"id" => id} = main, _) when id in @curses do
    match_fields(main, base_delay_ms: {"curse_delay_duration_ms", 1500})
  end

  def read_with_inputs(%{"id" => id} = main, _) when is_map_key(@fields, id), do: match_fields(main, @fields[id])
  def read_with_inputs(_, _), do: {nil, []}

  defp match_fields(main, fields) do
    Enum.reduce_while(fields, {%{}, []}, fn {field, {id, expected}}, {values, keys} ->
      case Values.value(main, id) do
        ^expected -> {:cont, {Map.put(values, field, expected), [id | keys]}}
        _ -> {:halt, {nil, []}}
      end
    end)
  end
end
