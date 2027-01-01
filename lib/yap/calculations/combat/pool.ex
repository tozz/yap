defmodule Yap.Calculations.Combat.Pool do
  @moduledoc """
  Available resources at an event boundary. The undisturbed sequence and
  the incoming-hit stress test share recovery and payment rules.
  """
  alias Yap.Calculations.Interactions.Context

  # Passive percentages add before rounding. Only a separate Life cost
  # from sockets uses the player's observed reservation.
  def reserved(ctx, values), do: reserved(ctx, values, ctx.report.ratings.life)

  defp reserved(ctx, values, maximum) do
    percent = Context.stat(ctx, "life_reserved_by_stat_only_for_midnight_bargain_and_infernalist_%")
    skills = if ctx.cost.life == [], do: 0, else: Map.get(values, :reserved, 0)
    div(maximum * percent + 99, 100) + skills
  end

  def available_life(ctx), do: available_life(ctx, %{}, ctx.report.ratings.life)
  def available_life(ctx, values, maximum), do: maximum - reserved(ctx, values, maximum)

  def new(ctx, values) do
    ratings = ctx.report.ratings
    mana = if Context.has?(ctx, :no_mana) or values.resources != "limited", do: 0, else: values.mana
    life = max(1, ratings.life - reserved(ctx, values))

    life_rate =
      if Enum.any?([:no_life_regen, :leech_only, :fixed_life], &Context.has?(ctx, &1)) do
        0
      else
        values.recovery
      end

    shield = Context.stat(ctx, :mana_shield) == 1
    mana_rate = if shield, do: values.regen / 2, else: values.regen

    %{
      time: 0,
      life: life,
      mana: mana,
      max_life: life,
      max_mana: mana,
      # Channel recovery can offset a running cost, but there must
      # be room for at least one spendable unit in the shared pool.
      life_rate: if(life > 1, do: life_rate, else: 0),
      mana_rate: if(mana > 0, do: mana_rate, else: 0),
      limited?: values.resources == "limited"
    }
  end

  def advance(pool, time) do
    seconds = (time - pool.time) / 1000

    %{
      pool
      | time: time,
        life: min(pool.max_life, pool.life + seconds * pool.life_rate),
        mana: min(pool.max_mana, pool.mana + seconds * pool.mana_rate)
    }
  end

  def ready(%{limited?: false} = pool, _), do: {:ok, pool}
  def ready(_, nil), do: {:error, "Missing action cost. Check the rank or use the unrestricted model."}

  def ready(pool, cost) do
    mana = wait(cost.mana - pool.mana, pool.mana_rate)
    life = if cost.life == 0, do: 0, else: wait(cost.life + 1 - pool.life, pool.life_rate)

    cond do
      cost.mana > pool.max_mana + 1.0e-8 or is_nil(mana) -> {:error, "Not enough Mana to continue."}
      cost.life + 1 > pool.max_life + 1.0e-8 or is_nil(life) -> {:error, "Paying the next Life cost would be lethal."}
      true -> {:ok, advance(pool, pool.time + max(mana, life))}
    end
  end

  # When recovery cannot resume an attack there is no recorded wait.
  # Keep that lost time separate from actual regeneration delays.
  def mana_blocked?(%{limited?: true} = pool, %{mana: mana}) do
    mana > pool.max_mana + 1.0e-8 or (pool.mana_rate == 0 and mana > pool.mana + 1.0e-8)
  end

  def mana_blocked?(_, _), do: false

  # A charge is spent when the paid action starts. Recovery cannot
  # finance that action and cannot exceed available Mana.
  def after_spend(pool, %{recover_mana: percent}) when percent > 0 do
    %{pool | mana: min(pool.max_mana, pool.mana + pool.max_mana * percent / 100)}
  end

  def after_spend(pool, _), do: pool

  defp wait(need, _) when need < 1.0e-8, do: 0
  defp wait(_, rate) when rate == 0, do: nil
  defp wait(need, rate), do: ceil(need * 1000 / rate - 1.0e-8)

  def pay(%{limited?: false} = pool, _), do: {:ok, pool}

  def pay(pool, cost) do
    if cost && pool.mana + 1.0e-8 >= cost.mana && (cost.life == 0 or pool.life >= cost.life + 1 - 1.0e-8) do
      life = if cost.life == 0, do: pool.life, else: max(1, pool.life - cost.life)
      {:ok, %{pool | mana: max(0, pool.mana - cost.mana), life: life}}
    else
      :missed
    end
  end
end
