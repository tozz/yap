defmodule Yap.Calculations.CompanionDamage do
  @moduledoc """
  Added damage per companion attack at 100% effectiveness. Transfer the
  main hand's local ranges only. The player's attack speed, damage bonuses,
  off hand and flat additions on gloves don't change the weapon's ranges.

  An acquisition target is a separate estimate. Never fill in missing
  measurements on a player's weapon, or write a projection into a loadout.
  """
  alias Yap.Calculations.{Profiles, WeaponDamage}
  alias Yap.Calculations.Mechanics.Release
  alias Yap.Calculations.Synergies.Hit

  # Only reviewed profiles with all local modifiers accounted for. Bind
  # the unmodified range and implicits as well as the entire unique text.
  # Each end is independently rounded to the displayed weapon damage.
  @local %{
    "The Hammer of Faith" => {{104, 156}, [], 300, 0, 0},
    "Tidebreaker" => {{62, 93}, [], 140, 0, 0},
    "Hrimnor's Hymn" => {{14, 25}, ["MaceImplicitStunDamageIncrease1"], 80, 0, 0},
    "Trenchtimbre" => {{15, 25}, ["MaceImplicitWeaponRange1"], 0, 13, 22}
  }

  def local?(name), do: is_map_key(@local, name)

  def measured(%{weapon: true, damage: ranges} = weapon, %{companion_weapon_damage: percent}) when percent > 0 do
    case displayed(weapon, ranges, percent) do
      nil -> %{id: weapon.id, name: weapon.name, percent: percent, source: :missing}
      result -> result
    end
  end

  def measured(_, _), do: nil

  # A manually entered range cannot override a reviewed weapon
  # restriction. Presence alone is also insufficient to price a hit.
  def displayed(item, ranges, percent) do
    if Hit.consistent?(item, ranges) do
      from_ranges(item.id, item.name, ranges, percent, :displayed)
    end
  end

  def project(gear, "unique:" <> key = id, percent) do
    with %{"game_id" => name, "base" => base} = item <- gear["uniques"][key],
         true <- Release.weapon?(gear, id),
         {{lo, hi}, implicits, increase, left, right} <- @local[name],
         {:ok, _, _, _} <- Profiles.fetch(item, gear),
         %{"implicits" => ^implicits} = weapon <- gear["bases"][base],
         true <- neutral?(gear, implicits),
         {^lo, ^hi} <- physical(weapon) do
      low = round((lo + left) * (100 + increase) / 100)
      high = round((hi + right) * (100 + increase) / 100)
      from_ranges(id, item["name"], range(low, high), percent, :minimum)
    else
      _ -> nil
    end
  end

  def project(gear, "base:" <> key = id, percent) do
    with true <- Release.weapon?(gear, key),
         %{"implicits" => implicits} = base <- gear["bases"][key],
         true <- neutral?(gear, implicits),
         {lo, hi} <- physical(base) do
      from_ranges(id, base["name"], range(lo, hi), percent, :plain)
    else
      _ -> nil
    end
  end

  defp neutral?(gear, implicits) when is_list(implicits) do
    Enum.all?(implicits, fn id ->
      case {id, gear["mods"][id]["stats"]} do
        {"SpearImplicitDisplaySpearThrow1", []} -> true
        {"MaceImplicitWeaponRange1", [%{"id" => "local_+%_weapon_range"}]} -> true
        {"MaceImplicitStunDamageIncrease1", [%{"id" => "local_hit_damage_stun_multiplier_+%"}]} -> true
        _ -> false
      end
    end)
  end

  defp neutral?(_, _), do: false

  defp physical(%{
         "properties" => %{
           "physical_damage_min" => lo,
           "physical_damage_max" => hi,
           "attack_time" => time
         },
         "tags" => tags
       })
       when is_integer(lo) and lo > 0 and is_integer(hi) and hi >= lo and is_integer(time) and time > 0 do
    if "weapon" in tags, do: {lo, hi}
  end

  defp physical(_), do: nil

  defp range(lo, hi), do: %{"physical" => %{"min" => lo, "max" => hi}}

  defp from_ranges(id, name, ranges, percent, source) do
    added =
      for {type, {lo, hi}} <- WeaponDamage.base(ranges), hi > 0, into: %{} do
        {type, {lo * percent / 100, hi * percent / 100}}
      end

    if added != %{} do
      average = Enum.sum_by(added, fn {_, {lo, hi}} -> (lo + hi) / 2 end)
      %{id: id, name: name, percent: percent, added: added, average: average, source: source}
    end
  end

  def average(%{average: n}), do: n
  def average(_), do: 0

  def statement(%{source: :missing} = result) do
    transfer(result) <> " Enter the displayed damage on #{result.name} to calculate the added range."
  end

  def statement(result) do
    ranges =
      for type <- WeaponDamage.types(), {lo, hi} <- [result.added[type]] do
        "#{number(lo)}–#{number(hi)} #{type}"
      end

    source =
      case result.source do
        :displayed -> "displayed damage"
        :minimum -> "minimum rolls, no quality"
        :plain -> "plain base, no quality"
      end

    transfer(result) <>
      " #{result.name} (#{source}) adds #{Enum.join(ranges, ", ")} at 100% effectiveness, " <>
      "before the companion’s own modifiers and attack speed."
  end

  defp transfer(%{providers: [_ | _] = names, percent: percent}) do
    "With #{Enum.join(names, " and ")}, companion attacks gain #{percent}% of main-hand damage."
  end

  defp transfer(result), do: "Companion attacks gain #{result.percent}% of main-hand damage."

  defp number(n), do: :erlang.float_to_binary(n, [:compact, decimals: 2])
end
