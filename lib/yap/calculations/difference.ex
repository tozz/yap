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
    |> Map.merge(%{metrics: metrics, skills: skills, calculated: calculated(report), viper: status(report.viper)})
  end

  defp status(nil), do: nil
  defp status(viper), do: Map.take(viper, [:status, :burst_limit])

  defp calculated(%{calculated: values}), do: values

  defp calculated(report) do
    ratings =
      for {key, status} <- report.ratings[:status] || %{}, into: %{} do
        {key, estimate(report.ratings[key], status)}
      end

    ratings = companion_damage(ratings, report[:companion_damage])
    ratings = quiver_damage(ratings, report[:quiver_damage])

    case report.viper do
      %{status: :calculated} = viper ->
        stats =
          for key <- [:duration, :limit, :burst_limit],
              value = viper[key],
              into: ratings,
              do: {key, estimate(value, certainty(viper, key))}

        for hand <- viper.hands,
            part <- [:stab, :burst],
            hit = hand[part],
            key <- [:opening, :repeat],
            into: stats do
          label = if key == :repeat and viper.lethal, do: :necrotic_only, else: key
          {{hand.side, part, label}, estimate(hit[key], certainty(viper, :hands))}
        end

      _ ->
        ratings
    end
  end

  # Compare only measured weapon damage. Keep the range and the
  # recipient so an equal average of a different type remains visible.
  defp companion_damage(ratings, %{source: :displayed} = damage) do
    for {type, {lo, hi}} <- damage.added, into: Map.put(ratings, :companion_average, damage.average) do
      {{:companion, type}, {:range, lo, hi}}
    end
  end

  defp companion_damage(ratings, %{source: :missing}), do: Map.put(ratings, :companion_average, :unmeasured)
  defp companion_damage(ratings, _), do: ratings

  defp quiver_damage(ratings, nil), do: ratings

  defp quiver_damage(ratings, %{added: ranges, required: required, status: status}) do
    missing = for type <- required, into: ratings, do: {{:quiver, type}, :unmeasured}

    for {type, range} <- ranges, into: missing do
      {{:quiver, type}, estimate({:range, range["min"], range["max"]}, status)}
    end
  end

  defp estimate(value, :known), do: value
  defp estimate(value, status), do: {value, status}

  defp certainty(viper, key) do
    cond do
      key in viper.uncertain -> :provisional
      viper.unverified > 0 or key in Map.get(viper, :missing_inputs, []) -> :partial
      true -> :known
    end
  end

  def between(nil, next) do
    before = %{
      set: next.set,
      calculated: %{},
      viper: nil,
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
    old = calculated(before)
    new = calculated(next)

    calculated =
      for key <- Enum.uniq(Map.keys(old) ++ Map.keys(new)), old[key] != new[key], into: %{} do
        {key, {old[key], new[key]}}
      end

    %{
      set: set,
      calculated: calculated,
      viper_issue:
        if(next.viper && next.viper.status != :calculated && before.viper[:status] != next.viper.status,
          do: next.viper.status
        ),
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
