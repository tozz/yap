defmodule Yap.Calculations.Combat.Effect do
  @moduledoc """
  One instance on the combat clock, in milliseconds. Placing, contacting
  and delivering an effect are separate events. The instance must still
  exist when a delayed trigger resolves. Expiry is exclusive.
  """
  defstruct [:start, :expires, :ready, :remaining]

  def place(now, lifetime, uses) do
    %__MODULE__{start: now, expires: now + lifetime, ready: now, remaining: uses}
  end

  def active?(nil, _), do: false
  def active?(effect, at), do: effect.start <= at and at < effect.expires and effect.remaining > 0

  # A refresh cannot revive an expired effect or reset the phase of
  # its ticks. The lifetime limit is measured from the first placement.
  def extend(effect, at, extra, limit) do
    if active?(effect, at) do
      expires = min(effect.expires + extra, effect.start + limit)
      %{effect | expires: max(effect.expires, expires)}
    else
      effect
    end
  end

  # Count complete intervals strictly before expiry. Placing an object
  # is not itself a hit, even when an enemy is already inside it.
  def pulses(effect, interval, until) do
    div(max(0, min(effect.expires, until) - effect.start - 1), interval)
  end

  # Repeated contacts with the same object cannot bypass its internal
  # cooldown. A pending activation also occupies it until delivery.
  def trigger(effect, at, interval, delay \\ 0) do
    delivered = at + delay

    if active?(effect, at) and at >= effect.ready and delivered < effect.expires do
      next = %{effect | remaining: effect.remaining - 1, ready: max(delivered, at + interval)}
      {:ok, delivered, next}
    else
      :miss
    end
  end

  # One impact may reach several different objects, once each. Keep
  # their individual charges and cooldowns. Rotate successful ones to
  # the back so the next impact can reach a fresh object.
  def contact(objects, at, maximum, interval, delay \\ 0) do
    {others, used} =
      Enum.reduce(objects, {[], []}, fn object, {others, used} ->
        with true <- length(used) < maximum,
             {:ok, _, next} <- trigger(object, at, interval, delay) do
          {others, [next | used]}
        else
          _ -> {[object | others], used}
        end
      end)

    {length(used), Enum.reverse(others, Enum.reverse(used))}
  end
end
