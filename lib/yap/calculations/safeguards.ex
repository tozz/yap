defmodule Yap.Calculations.Safeguards do
  @moduledoc """
  Minimum guarantees for a recommendation, evaluated independently on each
  weapon set. Compare capabilities, not the names of their providers.
  An already missing weapon on a different set is not a new loss.
  """

  alias Yap.Calculations.{Grants, Mechanics, Report, Requirements, Target}

  def baseline(catalogue, input, report) do
    permissions =
      for {key, _, _} <- Mechanics.outcomes(),
          Mechanics.permits?(Mechanics.evaluate(key, catalogue, input, report)),
          do: key

    %{
      permissions: permissions,
      grants: grants(input, report),
      weapons: usable(input, report),
      missing_weapons: missing_weapons(report),
      hand_conflict: report.hand_conflict,
      blocked: Map.keys(report.blocked),
      inactive: Map.keys(report.blocked) -- report.coverage.conditional,
      unverified: Report.unverified_slots(report),
      spirit: not is_map_key(report.totals, :no_spirit),
      viper: Target.measure(report, :viper_opening)
    }
  end

  # A measured zero can be a valid starting point. A zero from a blank
  # roll, unknown support or uncertain prerequisite cannot establish a gain.
  def measured?(%{partial: true}), do: false
  def measured?(%{status: status, value: n}) when is_number(n) and status in [:known, :base, :fixed, :damage], do: true
  def measured?(_), do: false

  def check(baseline, catalogue, input, report, minimum, swaps \\ []) do
    usable = usable(input, report)

    cond do
      invalid_pair?(baseline, report, swaps) ->
        :equipment

      Enum.any?(swaps, &inactive?(&1, input, report)) ->
        :equipment

      Map.keys(report.blocked) -- baseline.blocked != [] ->
        :equipment

      # A missing roll may be supporting another weapon set. A swap
      # cannot turn a possible dependency into a certain failure.
      (Map.keys(report.blocked) -- report.coverage.conditional) -- baseline.inactive != [] ->
        :equipment

      Report.unverified_slots(report) -- baseline.unverified != [] ->
        :equipment

      baseline.weapons -- usable != [] or missing_weapons(report) -- baseline.missing_weapons != [] ->
        :weapon

      loses_poison?(baseline.viper, Target.measure(report, :viper_opening)) ->
        :weapon

      baseline.grants -- grants(input, report) != [] ->
        :grant

      baseline.spirit and is_map_key(report.totals, :no_spirit) ->
        :spirit

      minimum_life(report, minimum) != :ok ->
        :life

      true ->
        Enum.find(baseline.permissions, fn key ->
          not Mechanics.permits?(Mechanics.evaluate(key, catalogue, input, report))
        end)
    end
  end

  defp missing_weapons(report), do: for(skill <- report.skills, skill.weapon == :missing, do: skill.id)

  defp invalid_pair?(_, %{hand_conflict: nil}, _), do: false

  defp invalid_pair?(baseline, report, swaps) do
    report.hand_conflict != baseline.hand_conflict or
      Enum.any?(swaps, &(&1.slot in ["main" <> report.set, "off" <> report.set]))
  end

  defp inactive?(%{slot: slot}, input, report) do
    Map.has_key?(input.equipment.items, slot) and
      not match?(%{unknown_requirements: false, transformed: false}, report.coverage.items[slot])
  end

  defp loses_poison?(before, proposed) do
    measured?(before) and (not measured?(proposed) or (before.value > 0 and proposed.value <= 0))
  end

  def minimum_life(_, nil), do: :ok

  def minimum_life(report, minimum) do
    life = Target.measure(report, :life)

    cond do
      not measured?(life) -> :unknown
      life.value < minimum -> :below
      true -> :ok
    end
  end

  defp usable(input, report) do
    active = Map.drop(input.equipment.items, Map.keys(report.blocked))
    gems = for skill <- report.skills, skill.weapon in [:matched, :unrestricted], do: skill.id

    grants =
      for effect <- Grants.effects(input),
          {status, _} = Requirements.weapon(effect["active_skill"], active, input.weapon_set, report.totals),
          status == :matched,
          do: {:grant, effect["id"]}

    gems ++ grants
  end

  defp grants(input, report) do
    items =
      for {slot, item} <- input.equipment.items,
          match?(%{unknown_requirements: false, transformed: false}, report.coverage.items[slot]),
          grant <- item.grants,
          do: grant

    Enum.uniq(items ++ input.granted_skills)
  end
end
