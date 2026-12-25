defmodule Yap.Calculations.Difference do
  @moduledoc """
  Compare reviewed contributions. A blank roll or unimplemented effect has
  no known amount. Absence and a known zero must survive the comparison.
  """

  def between(nil, next) do
    before = %{set: next.set, metrics: %{}, attributes: %{}, skills: [], interactions: [], blocked: %{}}
    difference(before, next, false)
  end

  def between(%{set: set} = before, %{set: set} = next) do
    difference(before, next, Yap.Calculations.Report.incomplete?(before))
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

    %{
      set: set,
      metrics: metrics,
      attributes: attributes,
      gained: next.interactions -- before.interactions,
      lost: before.interactions -- next.interactions,
      blocked: next.blocked,
      unblocked: Enum.sort(Map.keys(before.blocked) -- Map.keys(next.blocked)),
      skills:
        for(skill <- next.skills, skill.weapon != weapons[skill.id], do: Map.take(skill, [:name, :weapon, :requires])),
      incomplete: incomplete or Yap.Calculations.Report.incomplete?(next)
    }
  end

  defp value(nil), do: {nil, :absent}
  defp value(metric), do: {metric.value, metric.status}
end
