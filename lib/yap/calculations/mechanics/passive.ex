defmodule Yap.Calculations.Mechanics.Passive do
  @moduledoc """
  Shared evidence for named passive mechanics. Withdrawing a provider
  also withdraws its permission or restriction from equipment reports.
  """
  # Each entry gives the relevant numeric facts. The unpriced effects are
  # still visible in the original text. A mastery belongs to a weapon set
  # and must never be suggested as a shared pin.
  @passives %{
    "passive_keystone_two_companions" => {:kinship, %{two_companions: 1}},
    "companions1_" => {:easy, %{companion_efficiency: 25}},
    "AscendancyHuntress2Notable7" => {:tame, %{unique_beast: 1}},
    "poison16" => {:building, %{extra_poison: 1, duration: -20}},
    "poison30" => {:stacking, %{extra_poison: 1, poison: -20}},
    "AscendancyShadow1Notable3" => {:lethal, %{lethal: 1, reapply: 50, faster: 30}},
    "AscendancyDuelist1Style1Choice2Notable2" => {:bombardment, %{extra_poison: 1}},
    "AscendancyRanger3Notable4" => {:toxicity, %{double_poison: 1, final_poison_duration: -50}}
  }

  @permissions ~w(two_companions unique_beast lethal reapply double_poison final_poison_duration extra_poison)a

  def candidate?(id), do: is_map_key(@passives, id)
  def identities, do: Map.keys(@passives)

  def role(%{id: id, text: lines}, values) when is_map_key(@passives, id) do
    {role, expected} = @passives[id]

    if Map.take(values, Map.keys(expected)) == expected and verified_text?(role, lines) do
      role
    end
  end

  def role(_, _), do: nil

  # Other numeric contributions such as faster poison remain independent.
  def checked(entry, %{ancestral_bond: _} = values) do
    if Yap.Calculations.Mechanics.Totems.passive?(entry) do
      values
    else
      checked(entry, Map.delete(values, :ancestral_bond))
    end
  end

  def checked(entry, values) do
    if Enum.any?(@permissions, &is_map_key(values, &1)) do
      case role(entry, values) do
        nil ->
          Map.drop(values, @permissions)

        _ ->
          {_, expected} = @passives[entry.id]
          Map.drop(values, @permissions -- Map.keys(expected))
      end
    else
      values
    end
  end

  # These details are carried by a boolean stat, without separate amounts.
  defp verified_text?(:kinship, [line]) do
    line ==
      "You can have two [Companion|Companions] of different types\n" <>
        "30% more [Reservation] [Efficiency] of [Companion] Skills\n" <>
        "20% less [Reservation] [Efficiency] of non-[Companion] Skills"
  end

  defp verified_text?(:kinship, _), do: false

  defp verified_text?(:tame, lines) do
    "Tame Beast can capture [Rarity|Unique] Beasts\nCan have up to one Unique Tamed Beast summoned" in lines
  end

  defp verified_text?(:lethal, lines) do
    "Non-[NecroticPoison|Necrotic] [Poison] you inflict has 50% chance to be re-inflicted as [NecroticPoison|Necrotic Poison] after expiring, with an unscalable duration of 16 seconds" in lines
  end

  defp verified_text?(_, _), do: true
end
