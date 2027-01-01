defmodule Yap.Calculations.Combat.Speed do
  @moduledoc """
  Character speed shared by generated and saved attacks. A measured attack
  already includes it. A weapon interval still needs the character's rolls.
  """
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.SupportStats
  alias Yap.Calculations.Rules

  @keys [:attack_speed, :skill_speed]

  def bonus(ctx), do: Enum.sum_by(@keys, &Map.get(ctx.totals, &1, 0))

  # A measured interval already contains linked additive speed. Include
  # it on both sides when pricing the effect of an extra passive.
  def bonus(ctx, %{checked: %{stats: stats}} = row) do
    bonus(ctx) + Map.get(stats, SupportStats.key(:attack_speed), 0) + set_bonus(ctx, stats) + passives(ctx, row)
  end

  def bonus(ctx, _), do: bonus(ctx)

  # Each less modifier multiplies the sum of increases and reductions.
  # Apply it to the rate, never to a measured action duration a second time.
  def factor(ctx, row) do
    speed = max(1, 100 + bonus(ctx, row))
    stats = get_in(row, [:checked, :stats]) || %{}
    scatter = Map.get(stats, SupportStats.key(:scattershot_speed), 0)
    melee = Map.get(stats, SupportStats.key(:melee_speed), 0)
    speed * max(1, 100 + scatter) * max(1, 100 + melee) / 1_000_000
  end

  defp set_bonus(%{input: %{weapon_set: "1"}}, stats), do: Map.get(stats, SupportStats.key(:attack_speed_one), 0)
  defp set_bonus(%{input: %{weapon_set: "2"}}, stats), do: Map.get(stats, SupportStats.key(:attack_speed_two), 0)
  defp set_bonus(_, _), do: 0

  # A skill's own tags determine the applicable speed modifiers. A
  # Lightning roll on a bow does not make Snipe a Lightning skill.
  # Early payment checks only know which pools are blocked. Passive
  # modifiers enter once the tree and attributes have been evaluated.
  defp passives(%{attributes: %{dex: dex}} = ctx, %{main: %{"active_skill" => %{"types" => types}}})
       when is_list(types) do
    dexterity = dexterity_bonus(ctx, dex)
    bow = if "Bow" in types, do: Context.stat(ctx, :bow_speed), else: 0
    channel = if "Channel" in types, do: Context.stat(ctx, :channel_speed), else: 0
    lightning = if "Lightning" in types, do: Context.stat(ctx, :lightning_speed), else: 0
    elemental = if Enum.any?(~w(Cold Fire Lightning), &(&1 in types)), do: Context.stat(ctx, :elemental_speed), else: 0
    dexterity + bow + channel + lightning + elemental
  end

  defp passives(_, _), do: 0

  defp dexterity_bonus(ctx, dex), do: min(12, div(dex, 20) * Context.stat(ctx, :dex_speed))

  def rolls(ctx) do
    for {slot, item} <- ctx.items,
        {key, _, _} <- item.bonuses,
        key in @keys,
        Rules.applies?(item, key, ctx.report.requirements.passives),
        into: %{},
        do: {{slot, key}, Rules.item(item, ctx.totals)[key]}
  end

  def known?(ctx) do
    Enum.all?(@keys, &known_stat?(ctx, &1)) and Enum.all?(rolls(ctx), fn {_, n} -> is_integer(n) end) and
      (Context.stat(ctx, :dex_speed) == 0 or dexterity_bonus(ctx, ctx.attributes.dex) == 12 or known_stat?(ctx, :dex))
  end

  defp known_stat?(ctx, key) do
    ctx.report.metrics[key][:status] not in [:unknown, :partial, :provisional] and
      Map.get(ctx.totals, key, 0) == Map.get(ctx.report.totals, key, 0) and not Context.conditional_stat?(ctx, key)
  end

  # Use a common half-second action before character modifiers. This is
  # an editable timing assumption, independent of placement and cast time.
  def default_interval(ctx, row), do: round(500 / factor(ctx, row)) |> max(100) |> min(5000)
end
