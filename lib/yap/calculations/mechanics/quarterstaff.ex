defmodule Yap.Calculations.Mechanics.Quarterstaff do
  @moduledoc """
  Checked hit parts shared by release validation and Falling Thunder replays.
  The cone can still be priced alone if the charge sequence is unavailable.
  """
  alias Yap.Calculations.Mechanics.Values

  @prefix "active_skill_base_physical_damage_%_to_convert_to_"
  @conversion @prefix <> "lightning"
  @speed "supplementary_stat_container_attack_speed_+%_final"
  @third "TempestFlurryPlayerThirdStrike"
  @final "TempestFlurryPlayerFinalStrike"
  @pulse "SiphoningStrikePulsePlayer"
  @projectile "FallingThunderProjectilePlayer"
  @projectile_stats %{
    "lightning_strike_base_number_of_projectiles_per_power_charge" => 3,
    "lightning_strike_damage_+%_final_when_charged" => 100,
    "lightning_strike_damage_+%_final_per_power_charge" => 50,
    "base_is_projectile" => 1,
    "zero_projectiles_if_no_power_charges" => 1
  }
  @attacks ~w(TempestFlurryPlayer SiphoningStrikePlayer FallingThunderPlayer)

  def attacks, do: @attacks

  def inputs(%{category: :encounter, effect: "FallingThunderPlayer"}, @projectile),
    do: [@conversion, "is_area_damage" | Map.keys(@projectile_stats)]

  def inputs(%{category: :encounter, effect: "TempestFlurryPlayer"}, id) when id in [@third, @final],
    do: [@conversion, @speed]

  def inputs(%{category: :encounter, effect: "SiphoningStrikePlayer"}, @pulse), do: [@conversion]
  def inputs(_, _), do: []

  def reviewed?(%{"id" => id} = main) when id in @attacks do
    (id != "FallingThunderPlayer" or projectile?(main)) and
      Enum.all?(1..20, &hit(main, &1))
  end

  def reviewed?(_), do: false

  def hit(%{"id" => id, "active_skill" => active} = main, rank) when id in @attacks do
    with %{"types" => types, "weapon_restrictions" => ["Warstaff"], "is_manually_casted" => true} when is_list(types) <-
           active,
         true <- "Attack" in types and "Hit" in types and "Triggered" not in types,
         n when is_integer(n) <- Values.damage_multiplier(main, rank) do
      parts(main, rank, n, main["static"]["attack_speed_multiplier"])
    else
      _ -> nil
    end
  end

  def hit(_, _), do: nil

  defp parts(%{"id" => "FallingThunderPlayer"} = main, _, n, -40) do
    if conversion?(Values.primary(main), 60), do: %{slam: n}
  end

  defp parts(
         %{"id" => "TempestFlurryPlayer", "stat_sets" => [first, %{"id" => @third} = third, %{"id" => @final} = last]} =
           main,
         rank,
         n,
         40
       ) do
    with true <- conversion?(first, 60) and conversion?(third, 60) and conversion?(last, 100),
         -35 <- Values.constants(main, @third)[@speed],
         -45 <- Values.constants(main, @final)[@speed],
         row when is_map(row) and map_size(row) == 0 <- third["per_level"][to_string(rank)],
         final when is_integer(final) and final > 0 <- last["per_level"][to_string(rank)]["damage_multiplier"] do
      %{normal: n, final: final}
    else
      _ -> nil
    end
  end

  defp parts(%{"id" => "SiphoningStrikePlayer", "stat_sets" => [first, %{"id" => @pulse} = pulse]}, rank, n, nil) do
    with true <- conversion?(first, 0) and conversion?(pulse, 100),
         level when is_integer(level) and level > 0 <- pulse["per_level"][to_string(rank)]["damage_multiplier"] do
      %{strike: n, pulse: level}
    else
      _ -> nil
    end
  end

  defp parts(_, _, _, _), do: nil

  # A second conversion, even an unfamiliar one, changes the resulting split.
  defp conversion?(set, amount) do
    case for(%{"id" => @prefix <> _} = stat <- set["static"]["stats"] || [], do: stat) do
      [] -> amount == 0
      [%{"id" => @conversion, "type" => type, "value" => ^amount}] when type in ~w(constant implicit) -> true
      _ -> false
    end
  end

  # The projectile inherits the slam's rank. The additional -1 removes
  # its area flag and cannot be read as a constant.
  def projectile?(%{"stat_sets" => [_, %{"id" => @projectile, "static" => %{"stats" => stats}} = projectile]} = main)
      when is_list(stats) do
    with true <- conversion?(projectile, 100),
         %{"1" => row} when map_size(row) == 0 <- projectile["per_level"],
         true <- map_size(projectile["per_level"]) == 1,
         [%{"type" => "additional", "value" => -1}] <- Enum.filter(stats, &(&1["id"] == "is_area_damage")),
         @projectile_stats <- Values.constants(main, @projectile) do
      true
    else
      _ -> false
    end
  end

  def projectile?(_), do: false
end
