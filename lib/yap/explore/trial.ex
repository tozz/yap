defmodule Yap.Explore.Trial do
  @moduledoc """
  Equipment changes for an Explore comparison. Discover can turn a
  hypothetical item into a guide target. Improve only previews it.
  Only a real instance can enter a private loadout.
  """

  alias Yap.Calculations.{Equipment, Requirements}

  @derive {Inspect, only: [:scenario]}
  defstruct [
    :scenario,
    :equip,
    :omit,
    :target,
    :move_from,
    :guide_warning,
    :displaced,
    :outcome,
    :set,
    :applied,
    swaps: [],
    empty: [],
    copy?: false,
    replace?: false
  ]

  def current, do: %__MODULE__{scenario: :current}

  def with_item(state, item) do
    option = Map.merge(item.selected, %{name: item.name, role: item.role})

    %__MODULE__{
      scenario: :with_item,
      equip: option,
      target: state["gear"][option.slot],
      displaced: item.trial.displaced
    }
  end

  # When moving a sceptre, promote a compatible interim in its old hand.
  # A second sceptre must stay an alternative. Keep unrelated targets
  # intact and disclose any pairing the copied guide would still need.
  def check_guide(%{equip: nil} = trial, _, _, _), do: trial

  def check_guide(%{equip: %{slot: slot, item: id}} = trial, state, picker, report) do
    hands = ["main" <> report.set, "off" <> report.set]

    with true <- slot in hands,
         [other] = hands -- [slot],
         %{} = target <- state["gear"][other] do
      move = target["item"] == id
      remaining = if move, do: target["interim"], else: target
      opposite = picker.items[remaining["item"]]
      warning = guide_pairing(picker.items[id], slot, opposite, other, report)

      cond do
        not move ->
          %{trial | guide_warning: warning}

        warning && slot in opposite.slots && is_nil(state["gear"][slot]["interim"]) ->
          %{trial | move_from: %{slot: other, interim: :move}}

        true ->
          interim = if remaining, do: :promote
          %{trial | move_from: %{slot: other, interim: interim}, guide_warning: warning}
      end
    else
      _ -> trial
    end
  end

  defp guide_pairing(_, _, nil, _, _), do: nil

  defp guide_pairing(item, slot, opposite, other, report) do
    weapons =
      for {hand, target} <- [{slot, item}, {other, opposite}], into: %{} do
        {hand, %{type: target.class, tags: [], unique: String.starts_with?(target.summary.id, "unique:")}}
      end

    Requirements.hand_conflict(weapons, report.set, report.totals)
  end

  # Control the comparison by removing the tested unique from this set.
  # A separate hand in another set may still use the same physical item.
  def without_item(ws, state, set, item) do
    slots = Equipment.slots(set)
    empty = Enum.filter(slots, &(ws.items[ws.slots[&1]]["item"] == item.key))

    targets =
      for slot <- slots,
          target = state["gear"][slot],
          target["item"] == item.key or target["interim"]["item"] == item.key,
          do: slot

    %__MODULE__{scenario: :without_item, empty: empty, omit: {item.key, targets}}
  end

  def alternative(trial, state, item) do
    %{with_item(state, item) | scenario: :without_item, empty: trial.empty, omit: trial.omit}
  end

  @doc "Materialize an already resolved choice in memory only."
  def swap(ws, %{instance: nil, slot: slot, item: id}) do
    raw = %{"item" => id, "rolls" => %{}}
    %{ws | slots: Map.put(ws.slots, slot, :hypothetical), items: Map.put(ws.items, :hypothetical, raw)}
  end

  def swap(ws, %{instance: id, slot: slot}), do: %{ws | slots: Map.put(ws.slots, slot, id)}

  def preview(ws, trial) do
    ws = %{ws | slots: Map.drop(ws.slots, trial.empty)}
    ws = Enum.reduce(trial.swaps, ws, &swap(&2, &1))
    if trial.equip, do: swap(ws, trial.equip), else: ws
  end

  def allowed?(nil, _), do: true
  def allowed?(trial, {:copy, _}), do: trial.copy?
  def allowed?(%{scenario: :improve}, :clear_weights), do: false
  def allowed?(trial, action) when action in [:replace, :clear_weights], do: trial.replace?
  def allowed?(_, _), do: false

  def copy_gear(plan, nil, _), do: plan
  def copy_gear(plan, %{scenario: :improve}, _), do: plan

  def copy_gear(plan, trial, revision) do
    slots =
      (plan["gear"] || %{})
      |> omit(trial.omit)
      |> move_target(trial.move_from, trial.equip)
      |> target(trial.equip)

    cond do
      slots != %{} ->
        Map.merge(plan, %{"gear_revision" => revision, "gear" => slots})

      Enum.any?(plan["milestones"] || [], &Map.has_key?(&1, "gear")) ->
        Map.delete(plan, "gear")

      true ->
        Map.drop(plan, ~w(gear gear_revision))
    end
  end

  defp move_target(slots, nil, _), do: slots

  defp move_target(slots, %{slot: from, interim: :move}, %{slot: to}) do
    {target, slots} = Map.pop!(slots, from)
    Map.put(slots, to, target)
  end

  defp move_target(slots, %{slot: from}, item), do: omit(slots, {item.item, [from]})

  defp omit(slots, nil), do: slots

  defp omit(slots, {id, omitted}) do
    Enum.reduce(omitted, slots, fn slot, acc ->
      case acc[slot] do
        %{"item" => ^id, "interim" => interim} ->
          promoted =
            if String.starts_with?(interim["item"], "unique:") do
              Map.put(interim, "importance", "upgrade")
            else
              interim
            end

          Map.put(acc, slot, promoted)

        %{"item" => ^id} ->
          Map.delete(acc, slot)

        %{"interim" => %{"item" => ^id}} ->
          Map.update!(acc, slot, &Map.delete(&1, "interim"))
      end
    end)
  end

  defp target(slots, nil), do: slots

  defp target(slots, %{item: id, slot: slot}) do
    case slots[slot] do
      %{"item" => ^id} ->
        slots

      previous ->
        target = %{"item" => id, "importance" => "essential"}

        case previous["interim"] do
          %{"item" => other} = interim when other != id ->
            Map.put(slots, slot, Map.put(target, "interim", interim))

          _ ->
            Map.put(slots, slot, target)
        end
    end
  end

  def copy_equipment(profile, nil), do: profile

  def copy_equipment(profile, %{scenario: :improve, swaps: swaps}) do
    installed = for %{slot: slot, instance: id} <- swaps, is_binary(id), into: %{}, do: {slot, id}
    %{profile | "slots" => Map.merge(profile["slots"], installed)}
  end

  def copy_equipment(profile, trial) do
    slots = Map.drop(profile["slots"], trial.empty)

    case trial.equip do
      %{instance: id, slot: slot} when is_binary(id) -> %{profile | "slots" => Map.put(slots, slot, id)}
      _ -> %{profile | "slots" => slots}
    end
  end
end
