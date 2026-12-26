defmodule Yap.Calculations.Difference do
  @moduledoc """
  Compare reviewed contributions. A blank roll or unimplemented effect has
  no known amount. Absence and a known zero must survive the comparison.
  """
  alias Yap.Calculations.Report

  @doc "Keep only what later comparisons between two previews need."
  def snapshot(report) do
    metrics = Map.new(report.metrics, fn {key, metric} -> {key, Map.take(metric, [:value, :status])} end)
    skills = Enum.map(report.skills, &Map.take(&1, [:id, :name, :weapon, :requires, :other_supports]))

    report
    |> Map.take([:set, :attributes, :blocked, :interactions, :coverage])
    |> Map.merge(%{metrics: metrics, skills: skills})
  end

  def between(nil, next) do
    before = %{
      set: next.set,
      metrics: %{},
      attributes: %{},
      skills: [],
      interactions: [],
      blocked: %{},
      coverage: %{items: %{}}
    }

    difference(before, next, false)
  end

  def between(%{set: set} = before, %{set: set} = next) do
    difference(before, next, Report.incomplete?(before))
  end

  defp difference(%{set: set} = before, next, incomplete) do
    keys = Enum.uniq(Map.keys(before.metrics) ++ Map.keys(next.metrics))

    metrics =
      for key <- keys,
          left = value(before.metrics[key]),
          right = value(next.metrics[key]),
          left != right,
          into: %{},
          do: {key, {left, right}}

    attributes =
      for key <- [:str, :dex, :int],
          before.attributes[key] != next.attributes[key],
          into: %{},
          do: {key, {before.attributes[key], next.attributes[key]}}

    weapons = Map.new(before.skills, &{&1.id, &1.weapon})
    unverified = Report.unverified_slots(next)

    %{
      set: set,
      metrics: metrics,
      attributes: attributes,
      gained: next.interactions -- before.interactions,
      lost: before.interactions -- next.interactions,
      blocked: next.blocked,
      unverified: unverified -- Report.unverified_slots(before),
      unverified_count: length(unverified),
      unblocked: before.blocked |> Map.take(Map.keys(next.coverage.items) -- unverified) |> Map.keys() |> Enum.sort(),
      skills:
        for(skill <- next.skills, skill.weapon != weapons[skill.id], do: Map.take(skill, [:name, :weapon, :requires])),
      incomplete: incomplete or Report.incomplete?(next)
    }
  end

  defp value(nil), do: {nil, :absent}
  defp value(metric), do: {metric.value, metric.status}
end
