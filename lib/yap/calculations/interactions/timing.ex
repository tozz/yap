defmodule Yap.Calculations.Interactions.Timing do
  @moduledoc """
  Schedule independent skills from full stock. Each use consumes one
  charge. Missing charges on the same skill recover in series.
  """
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Synergies.Triggers

  def recharge(ctx, row) do
    timer = row.checked.timer || innate(ctx, row)
    Triggers.recharge(%{row.checked | timer: timer}, ctx.totals)
  end

  defp innate(ctx, row) do
    level = row.main["per_level"][to_string(row.rank)]
    base = row.main["static"]
    delay = level["cooldown"] || base["cooldown"]

    if is_integer(delay) and delay > 0 do
      uses = level["stored_uses"] || base["stored_uses"] || 1
      extra = Context.stat(ctx, "added_cooldown_count_if_not_instant")
      %{name: row.name, seconds: delay / 1000, uses: uses + extra}
    end
  end

  def times(0), do: []
  def times(rate), do: for(n <- 0..(30 * rate - 1), do: n / rate)

  def attempts(_, []), do: []

  def attempts(rate, timers) do
    if nil in timers do
      times(rate)
    else
      clocks = Enum.map(timers, &{&1, []})

      {accepted, _} =
        Enum.reduce(times(rate), {[], clocks}, fn time, {accepted, clocks} ->
          case take_ready(clocks, time) do
            nil -> {accepted, clocks}
            next -> {[time | accepted], next}
          end
        end)

      Enum.reverse(accepted)
    end
  end

  defp take_ready([], _), do: nil

  defp take_ready([{timer, queue} = clock | rest], time) do
    case consume(timer, queue, time) do
      nil ->
        if tail = take_ready(rest, time), do: [clock | tail]

      next ->
        [{timer, next} | rest]
    end
  end

  def consume(%{stored: uses, seconds: delay}, queue, time) do
    pending = Enum.drop_while(queue, &(&1 <= time + 1.0e-8))

    if length(pending) < uses do
      pending ++ [(List.last(pending) || time) + delay]
    end
  end
end
