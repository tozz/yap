defmodule Yap.Calculations.Interactions.Ballistas do
  @moduledoc """
  One placement from an empty field. Each Ballista skill is an alternative
  use of the same pool. Neither an available totem slot nor a placement
  proves how many projectiles will hit.
  """
  import Yap.Calculations.Interactions.Context
  alias Yap.Builds.Skills
  alias Yap.Calculations.Combat.{Reservations, Roster}
  alias Yap.Calculations.Interactions.Resources
  alias Yap.Calculations.Mechanics.Totems
  alias Yap.Calculations.Synergies.{Evidence, Links}

  def applies?(ctx), do: Enum.any?(ctx.skills, fn {_, row} -> Totems.ballista?(row.effects) end)
  def kills?(_), do: false

  def fields(ctx) do
    roster = Roster.active(ctx)
    Roster.fields(ctx, roster, Roster.allowance(ctx.level)) ++ Resources.pools(ctx)
  end

  def evaluate(ctx, values) do
    for row <- ordered_skills(ctx), Totems.ballista?(row.effects) do
      title = "#{row.name} · one placement"

      case assess(ctx, row, values) do
        {:ok, facts} ->
          summary = "#{facts.placed} of #{facts.limit} placed · #{facts.reserved} Spirit reserved"
          result(:ballistas, title, summary, explain(facts), facts)

        {:error, reason} ->
          unavailable(:ballistas, title, reason)
      end
    end
  end

  def assess(ctx, row, values) do
    # Keep persistent reservations and grants. Charge totems separately
    # below, since the player controls how many are on the field.
    with {:ok, attack} <- usable(ctx, row, values),
         :ok <- Resources.affordable(ctx, row, values),
         {%{} = payment, %{mana: mana, life: life}} when mana == 0 and life == 0 <- Resources.payment(ctx, row, values),
         %{issue: nil} = pool <- remaining(ctx, values),
         cost when is_integer(cost) <- price(ctx, row) do
      {total, available} = {pool.allowance, max(0, pool.allowance - pool.spent)}
      row = placement(ctx, row)
      extra = support(row, :extra_limit)
      cap = support(row, :single_totem) > 0
      base = value(row.main, "base_number_of_totems_allowed")
      limit = Totems.ballista_limit(base, ctx.totals, extra, cap)
      capacity = if cost == 0, do: limit, else: min(limit, div(available, cost))
      count = if has?(ctx, :place_ballistas), do: capacity, else: min(capacity, 1)
      duration = value(row.main, "base_totem_duration") * duration(ctx, row, :totem_duration)

      {:ok,
       %{
         key: row.key,
         name: row.name,
         duration_ms: round(duration),
         life_factor: life_factor(ctx, row),
         directed_by: attack,
         physical: added(ctx.totals, total),
         cost: cost,
         payment: payment,
         spent: pool.spent,
         total: total,
         limit: limit,
         capacity: capacity,
         reserved: count * cost,
         placed: count
       }}
    else
      {:error, _} = error -> error
      %{issue: issue} -> {:error, issue}
      _ -> {:error, "Check the placement cost and reservation efficiency."}
    end
  end

  # Socket costs apply to the gem. A support that qualifies only for
  # the projectile cannot change the independent placement.
  defp placement(ctx, row) do
    [part | _] = ctx.gems[row.key]["parts"]
    socket = Enum.find(ctx.rows, &(&1["id"] == row.key))
    supports = Enum.map(socket["supports"], &Map.fetch!(ctx.gems, &1))

    links =
      for gem <- Skills.linked(part, supports),
          [main | _] <- [ctx.input.scaling[gem["id"]]["effects"]],
          do: main

    %{row | links: links}
  end

  defp life_factor(ctx, row) do
    unless ctx.report.metrics[:totem_life][:status] in [:unknown, :partial] do
      vitality = max(0, 100 + Map.get(ctx.totals, :totem_life, 0)) / 100
      Totems.life_multiplier(row.main) * vitality * multiplier(row, :totem_life)
    end
  end

  defp usable(ctx, row, values) do
    cond do
      row.reason != nil ->
        {:error, row.reason}

      not Totems.ballista?(row.effects) ->
        {:error, "Check the Ballista and its projectile."}

      has?(ctx, :ancestral_bond) and has?(ctx, :no_spirit) ->
        {:error, "Ancestral Bond requires a reservation for each totem. The build has no Spirit."}

      has?(ctx, :no_projectile_attacks) ->
        {:error, "This setup prevents projectile attacks."}

      true ->
        director(ctx, values)
    end
  end

  @doc "Check the player attack required by Cannons, Ready! on this set for any totem."
  def director(ctx, values) do
    cond do
      stat(ctx, :directed_totem) <= 0 -> {:ok, nil}
      has?(ctx, :no_projectile_attacks) -> {:error, "This setup prevents projectile attacks."}
      true -> projectile(ctx, values)
    end
  end

  # The player can recover after placement, but a shot costing more
  # than the entire pool can never direct the Ballistas.
  defp projectile(ctx, values) do
    main = ctx.items["main" <> ctx.input.weapon_set]
    ammo? = not is_nil(main) and Evidence.allows_ammo?(main.implicits)

    attacks =
      for skill <- ordered_skills(ctx),
          is_nil(skill.reason),
          Evidence.projectile_attack?(skill.effects, :player, ammo?),
          do: skill

    missing = "Cannons, Ready! requires you to fire an attack projectile to direct these totems."

    Enum.reduce_while(attacks, {:error, missing}, fn skill, _ ->
      with :ok <- Resources.affordable(ctx, skill, values),
           {%{}, %{}} <- Resources.payment(ctx, skill, values) do
        {:halt, {:ok, skill.name}}
      else
        {:error, reason} -> {:cont, {:error, "Cannons, Ready! · #{reason}"}}
        _ -> {:cont, {:error, "Check the firing cost of #{skill.name} for Cannons, Ready!"}}
      end
    end)
  end

  defp remaining(ctx, values) do
    active = %{ctx | cost: Links.before_placement(ctx.cost, ctx.rows, ctx.gems, ctx.input)}
    Reservations.assess(active, values, Roster.active(active))
  end

  defp price(ctx, row) do
    if has?(ctx, :ancestral_bond) do
      Reservations.totem_cost(ctx, ctx.gems[row.key]["tags"])
    else
      0
    end
  end

  defp added(%{physical_min_per_spirit: low, physical_max_per_spirit: high}, spirit),
    do: {low * div(spirit, 10), high * div(spirit, 10)}

  defp added(_, _), do: nil

  defp explain(f) do
    [
      if(f.cost > 0,
        do: "Ancestral Bond · #{f.cost} Spirit each, rounded up. Other skills reserve #{f.spent} of #{f.total}."
      ),
      if f.capacity < f.limit do
        shortfall = (f.capacity + 1) * f.cost + f.spent - f.total
        "You need #{shortfall} more Spirit for the next totem."
      end,
      "Allow #{Resources.describe(f.payment)} for placement based on the socket cost.",
      if(f.directed_by,
        do:
          "After placement, pay for and fire #{f.directed_by}. Cannons, Ready! requires a projectile attack before these totems can act."
      ),
      "Each lasts up to #{number(f.duration_ms / 1000)} s.",
      if f.life_factor do
        "Each has #{number(f.life_factor * 100)}% of base totem Life."
      else
        "Enter the Totem Life roll to check each Ballista’s Life."
      end,
      if(f.physical,
        do:
          "Weapon hits gain #{elem(f.physical, 0)}–#{elem(f.physical, 1)} physical damage from total Spirit before skill scaling."
      ),
      "Starts with no active totems. Projectile hits and sustained damage are unpriced."
    ]
  end
end
