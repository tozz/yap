defmodule Yap.Calculations.Combat.Sources do
  @moduledoc """
  One time axis for discrete damage, ailments and bounded periods of
  activity. A source contributes only during the part of a bucket it owns.
  Unobserved damage stays absent, separate from a real zero.
  """
  alias Yap.Calculations.Combat.Timeline
  @window Timeline.window()
  @bucket Timeline.bucket()
  @count div(@window, @bucket)

  def hits(key, name, events) do
    # A hit at the boundary belongs to the interval just completed.
    amounts =
      for {ms, amount} <- events, ms > 0 and ms <= @window, reduce: :erlang.make_tuple(@count, 0) do
        totals ->
          i = div(ms - 1, @bucket)
          put_elem(totals, i, elem(totals, i) + amount)
      end

    source(key, name, Tuple.to_list(amounts))
  end

  def periods(key, name, periods) do
    totals =
      for i <- 0..(@count - 1) do
        start = i * @bucket
        finish = start + @bucket

        Enum.sum_by(periods, fn {from, to, rate} ->
          rate * max(0, min(finish, to) - max(start, from)) / 1000
        end)
      end

    source(key, name, totals)
  end

  @doc "Combine like time windows. A measured party rate supersedes its individual estimates."
  def breakdown(player, formation, observed \\ []) do
    override = Enum.any?(observed, &(&1.key == :observed))
    members = if formation && !override, do: for(actor <- formation.actors, actor.source, do: actor.source), else: []

    included =
      if formation && formation.budget.blocked, do: Enum.reject(observed, &(&1.key == :observed)), else: observed

    rows = player ++ members ++ included

    if rows != [] or formation != nil do
      %{rows: rows, total: combine(rows), formation: formation, override: override}
    end
  end

  def combine([]), do: nil

  def combine(sources) do
    buckets = Enum.zip_with(Enum.map(sources, & &1.buckets), &Enum.sum/1)
    source(:combined, "Combined", buckets)
  end

  defp source(key, name, buckets) do
    total = Enum.sum(buckets)
    %{key: key, name: name, opening: hd(buckets), sustain: total * 1000 / @window, total: total, buckets: buckets}
  end
end
