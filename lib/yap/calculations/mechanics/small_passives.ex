defmodule Yap.Calculations.Mechanics.SmallPassives do
  @moduledoc """
  Hulking Form changes the value of individual small passives. Keep
  immutable evidence and choice values in their original units. The
  activation set is the allocation, never the pool of reachable nodes.
  """
  alias Yap.Calculations.Mechanics.{CombatStats, Release}

  @key "30115"
  @id "AscendancyWarrior1Notable5"
  @stat "small_passives_effect_+%"
  @amount 50

  def key, do: @key
  def rule, do: {@id, @stat, {:small_passive_effect, @amount}}

  def active?(%{ascendancy: "Warrior1", gear: gear, passives: %{@key => entry}}) do
    Release.checked?(gear) and
      match?(%{id: @id, hash: 30115, source: %{"id" => @id, "stats" => %{@stat => @amount}}}, entry) and
      Release.passive?(gear, @key, 30115)
  end

  def active?(_), do: false

  @excluded ~w(ascendancyId classStartIndex isAscendancyStart isNotable isKeystone isGenericAttribute
    isMastery isJewelSocket isMultipleChoice isMultipleChoiceOption isMultipleChoiceVariant multipleChoiceParent)

  def mark(entry, "Warrior1", socket, node) do
    if ordinary?(socket) and (socket == node or ordinary?(node)) do
      Map.put(entry, :small, true)
    else
      entry
    end
  end

  def mark(entry, _, _, _), do: entry

  defp ordinary?(node), do: not Enum.any?(@excluded, &node[&1])

  # Truncate each signed stat separately, before combining sources.
  def amount(n) when is_integer(n), do: div(n * (100 + @amount), 100)

  def combat_stat(%{small: true}, true, key, n) do
    if CombatStats.scalable?(key), do: amount(n), else: n
  end

  def combat_stat(_, _, _, n), do: n
end
