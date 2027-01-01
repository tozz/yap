defmodule Yap.Calculations.Combat.Glory do
  @moduledoc """
  One Glory pool per skill. A hit can credit several different skills,
  each subject to its own monster lockout, capacity and idle decay.
  Absolute combat times are in milliseconds.
  """
  @lockout 500
  @idle 15_000
  @loss 2

  defstruct [:cost, :capacity, :rate, value: 0, next: 0, decay: @idle]

  def new(cost, capacity, generation) when cost > 0 do
    %__MODULE__{cost: cost, capacity: cost * capacity, rate: max(0, 100 + generation) / 100}
  end

  def lockout, do: @lockout
  def hit(:boss), do: 10
  def hit(:packs), do: 1

  def ready?(pool), do: pool.value + 1.0e-8 >= pool.cost
  def spend(pool), do: %{pool | value: max(0, pool.value - pool.cost)}

  def advance(%{decay: from} = pool, time) when time > from do
    %{pool | value: max(0, pool.value - @loss * (time - from) / 1000), decay: time}
  end

  def advance(pool, _), do: pool

  def credit(pool, time, amount) do
    pool = advance(pool, time)
    value = min(pool.capacity, pool.value + amount * pool.rate)

    if value > pool.value do
      %{pool | value: value, decay: time + @idle}
    else
      pool
    end
  end

  # Against packs the caller supplies distinct normal enemies. The boss
  # is a single returning monster even across a spend or a weapon change.
  def contact(pool, time, amount, :boss) when time >= pool.next and amount > 0 do
    %{credit(pool, time, amount) | next: time + @lockout}
  end

  def contact(pool, time, amount, :packs), do: credit(pool, time, amount)
  def contact(pool, time, _, _), do: advance(pool, time)
end
