defmodule Yap.Calculations.Combat.Reservations do
  @moduledoc """
  Reserve each active socket separately. Keep the catalogue base price for
  display. A captured beast uses its final displayed price exactly once.
  A rank-priced skeleton reserves per creature and a pack reserves once.
  Round each price up so a borderline setup still needs checking in game.
  """
  alias Yap.Calculations.Combat.Roster
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.Passive
  alias Yap.Calculations.{Equipment, Rules}
  alias Yap.Calculations.Synergies.Links

  # The entered allowance can include campaign rewards and other
  # sources outside the planner. Keep those fixed when replacing items.
  # Recover the smallest pre-multiplier pool consistent with the displayed
  # integer so a fractional change never funds an extra summon.
  def supply(ctx) do
    totals = ctx.totals

    %{
      observations: {unknown_rolls(ctx), beast_basis(ctx)},
      flat: Map.get(totals, :spirit, 0),
      factor: max(0, 100 + Map.get(totals, :spirit_percent, 0)),
      divisor: if(Context.has?(ctx, :lord_of_wilds), do: 200, else: 100),
      excluded: Context.has?(ctx, :no_item_spirit),
      blocked: Context.has?(ctx, :no_spirit)
    }
  end

  # An entered pool already includes the old gear. A blank roll can
  # cancel out only while that same source and its scaling stay fixed.
  defp unknown_rolls(ctx) do
    passives = ctx.totals

    for {slot, item} <- ctx.items,
        {key, _, _} <- item.bonuses,
        key in [:spirit, :spirit_percent],
        Rules.applies?(item, key, passives),
        is_nil(item.values[key]) or unknown_scale?(ctx, item, key),
        into: %{} do
      source = Equipment.source(ctx.input.equipment, slot)
      factor = Rules.item_factor(item, passives)

      scale =
        if unknown_scale?(ctx, item, key),
          do: {factor, Equipment.source(ctx.input.equipment, "main" <> ctx.input.weapon_set)},
          else: factor

      {{source, key}, {item.id, item.values, item.damage, scale}}
    end
  end

  defp unknown_scale?(ctx, %{type: "Quiver", values: values}, key) do
    values[key] != 0 and ctx.report.metrics[:quiver_effect][:status] in [:unknown, :partial]
  end

  defp unknown_scale?(_, _, _), do: false

  # A captured beast's displayed reservation is already discounted.
  # We cannot recover its undiscounted price by reversing rounding.
  defp beast_basis(ctx) do
    with %{key: key} <- ctx.skills["TameBeastPlayer"],
         row when is_map(row) <- Enum.find(Links.active(ctx.rows, ctx.input.weapon_set), &(&1["id"] == key)) do
      pricing(ctx, ctx.gems[key], row, kinship?(ctx))
    else
      _ -> nil
    end
  end

  def allowance(_, _, %{blocked: true}), do: 0
  def allowance(_, %{observations: a}, %{observations: b}) when a != b, do: :unknown
  def allowance(value, same, same), do: value

  def allowance(value, %{excluded: excluded, factor: n} = from, %{excluded: excluded} = to) when n > 0 do
    pool = Integer.ceil_div(value * from.divisor, n) + to.flat - from.flat
    div(max(0, pool) * to.factor, to.divisor)
  end

  def allowance(_, _, _), do: :unknown

  defp kinship?(ctx) do
    Context.has?(ctx, :two_companions) and
      Enum.any?(ctx.input.passives, fn {_, node} ->
        node.id == "passive_keystone_two_companions" and
          Passive.role(node, Rules.contributions(node, ctx.input)) == :kinship
      end)
  end

  def assess(ctx, values, roster) do
    by_socket = for %{row: %{key: key}} = a <- roster, into: %{}, do: {key, a}
    kinship = kinship?(ctx)

    entries =
      for row <- Links.active(ctx.rows, ctx.input.weapon_set),
          gem = ctx.gems[row["id"]],
          gem["name"] not in ctx.cost.life,
          price = price(gem, by_socket[row["id"]], row, ctx, values, kinship),
          do: price

    base = ctx.cost.base - Enum.sum_by(entries, & &1.base)
    resolved = for entry <- entries, entry.resolved, do: entry.name
    unknown = Enum.uniq((ctx.cost.unknown -- resolved) ++ for(e <- entries, e.incomplete, do: e.name))
    {reserved, unknown} = totems(ctx, unknown)
    spent = base + Enum.sum_by(entries, & &1.cost) + reserved
    allowance = if Context.has?(ctx, :no_spirit), do: 0, else: Map.get(values, :spirit, 0)
    missing = max(0, spent - allowance)
    conflict = not Roster.permitted?(ctx)
    invalid = ctx.cost.companions -- Enum.map(roster, & &1.source) != []

    issue =
      cond do
        conflict -> "These companions cannot be active together on this set."
        missing > 0 -> "Need #{missing} more Spirit for the known reservations."
        invalid -> "Check the companion grant, socket and requirements."
        unknown != [] -> "Check the reservation for #{Enum.join(unknown, ", ")}."
        ctx.cost.life != [] -> "Verify the Life reservation before comparing allies."
        true -> nil
      end

    %{
      base: ctx.cost.base,
      beast_basis: if(Map.get(values, :beast_spirit, 0) > 0, do: beast_basis(ctx)),
      spent: spent,
      allowance: allowance,
      unknown: unknown,
      missing: missing,
      issue: issue,
      blocked: conflict or missing > 0,
      entries: entries
    }
  end

  # Each placement starts from an empty field. Fund the most expensive
  # alternative once. Where the final headcount is unverified, require
  # enough Spirit for at least one totem and keep the warning.
  defp totems(ctx, unknown) do
    if Context.has?(ctx, :ancestral_bond) do
      placed = Map.get(ctx, :placed_totems, %{})
      unresolved = unknown -- Map.keys(placed)
      prices = unpriced_totems(ctx, unresolved)
      {Enum.max(Map.values(placed) ++ Enum.reject(prices, &is_nil/1), fn -> 0 end), unresolved}
    else
      {0, unknown}
    end
  end

  def unpriced_totems(ctx, unknown) do
    for row <- Links.active(ctx.rows, ctx.input.weapon_set),
        gem = ctx.gems[row["id"]],
        gem["name"] in unknown and "Totem" in gem["tags"],
        do: totem_cost(ctx, gem["tags"])
  end

  defp pricing(ctx, gem, row, kinship) do
    supports = Enum.map(row["supports"], &ctx.gems[&1])
    extra = Enum.sum(for %{"spirit" => n} <- supports, is_integer(n), do: n)
    base = extra + fixed(gem["spirit"])
    tags = gem["tags"] || []
    efficiency = efficiency(ctx, tags, kinship)

    final =
      if "Persistent" in tags and "Buff" in tags do
        max(0, 100 + Context.stat(ctx, :buff_reservation))
      else
        100
      end

    {base, extra, efficiency, final}
  end

  defp price(gem, actor, row, ctx, values, kinship) do
    {base, extra, efficiency, final} = pricing(ctx, gem, row, kinship)

    {cost, resolved} =
      case actor do
        %{id: :beast} ->
          observed = Map.get(values, :beast_spirit, 0)

          if observed > 0 do
            {observed, true}
          else
            {rounded(base, efficiency, final), false}
          end

        %{companion: false, row: summon} ->
          rank = to_string(summon.rank)
          per = summon.main["per_level"][rank]["reservations"]["spirit"]
          {rounded(per + extra, efficiency, final) * Roster.count(actor, values), per > 0}

        nil ->
          # A variable summon outside the attack roster has no observed
          # headcount. Charge one, keeping the final total unverified.
          per = if gem["spirit"] == "variable", do: Roster.minimum_reservation(ctx, row["id"])
          amount = if per, do: per + extra, else: base
          {rounded(amount, efficiency, final), false}

        _ ->
          {rounded(base, efficiency, final), false}
      end

    if base > 0 or resolved or gem["name"] in ctx.cost.unknown do
      %{name: gem["name"], base: base, cost: cost, resolved: resolved, incomplete: efficiency <= 0}
    end
  end

  defp fixed(n) when is_integer(n), do: n
  defp fixed(_), do: 0

  def totem_cost(ctx, tags) do
    efficiency = efficiency(ctx, tags, kinship?(ctx))
    if efficiency > 0, do: rounded(Yap.Calculations.Mechanics.Totems.price(), efficiency, 100)
  end

  defp efficiency(ctx, tags, kinship) do
    companion = "Companion" in tags
    specific = if "Minion" in tags, do: :minion_efficiency, else: :non_minion_efficiency

    increased =
      100 + Map.get(ctx.totals, :reservation, 0) + Context.stat(ctx, specific) +
        if(companion, do: Map.get(ctx.totals, :companion_efficiency, 0), else: 0) +
        if("Herald" in tags, do: Map.get(ctx.totals, :herald_efficiency, 0), else: 0) +
        if("Totem" in tags, do: Map.get(ctx.totals, :totem_efficiency, 0), else: 0) +
        if("Meta" in tags, do: Context.stat(ctx, :meta_efficiency), else: 0)

    factor =
      cond do
        not kinship -> 100
        companion -> 130
        true -> 80
      end

    if "Minion" not in tags and Context.has?(ctx, :lord_of_wilds) do
      div(increased * factor, 2)
    else
      increased * factor
    end
  end

  defp rounded(n, efficiency, final) when efficiency > 0, do: Integer.ceil_div(n * 100 * final, efficiency)
  defp rounded(n, _, _), do: n
end
