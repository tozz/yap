defmodule Yap.Calculations.Combat.Speed do
  @moduledoc """
  Character speed shared by generated and saved attacks. A measured attack
  already includes it. A weapon interval still needs the character's rolls.
  """
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Rules

  @keys [:attack_speed, :skill_speed]

  def bonus(ctx), do: Enum.sum_by(@keys, &Map.get(ctx.totals, &1, 0))

  # A measured interval already contains linked additive speed. Include
  # it on both sides when pricing the effect of an extra passive.
  def bonus(ctx, %{checked: %{stats: stats}}), do: bonus(ctx) + Map.get(stats, "attack_speed_+%", 0)
  def bonus(ctx, _), do: bonus(ctx)

  def rolls(ctx) do
    for {slot, item} <- ctx.items,
        {key, _, _} <- item.bonuses,
        key in @keys,
        Rules.applies?(item, key, ctx.report.requirements.passives),
        into: %{},
        do: {{slot, key}, item.values[key]}
  end

  def known?(ctx) do
    Enum.all?(@keys, fn key ->
      Map.get(ctx.totals, key, 0) == Map.get(ctx.report.totals, key, 0) and not Context.conditional_stat?(ctx, key)
    end) and Enum.all?(rolls(ctx), fn {_, n} -> is_integer(n) end)
  end

  # Use a common half-second action before character modifiers. This is
  # an editable timing assumption, independent of placement and cast time.
  def default_interval(ctx, row), do: round(50_000 / max(1, 100 + bonus(ctx, row))) |> max(100) |> min(5000)
end
