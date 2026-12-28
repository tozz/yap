defmodule Yap.Calculations.Progression do
  @moduledoc """
  Character levels for the corresponding active skill gem ranks in
  the reviewed 1.0 exports. Crafting tiers are ranks, not player levels.
  No assumption about what gems or sockets a player has found.
  """

  @levels [1, 3, 6, 10, 14, 18, 22, 26, 31, 36, 41, 46, 52, 58, 64, 66, 72, 78, 84, 90]

  def rank(level) when is_integer(level), do: Enum.count(@levels, &(&1 <= level))

  def required(%{"kind" => kind, "level" => tier}) when kind in ["skill", "spirit"] and tier in 1..14,
    do: Enum.at(@levels, tier - 1)

  def required(_), do: nil

  def check(rows, gems, level) do
    needs =
      for row <- rows,
          gem = gems[row["id"]],
          minimum = required(gem),
          minimum > level,
          do: {minimum, gem["name"]}

    case Enum.max(needs, fn -> nil end) do
      nil -> :ok
      {minimum, name} -> {:error, {:skill_level, name, minimum}}
    end
  end
end
