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
    :support,
    swaps: [],
    empty: [],
    copy?: false,
    replace?: false
  ]

  def current, do: %__MODULE__{scenario: :current}

  def with_item(item) do
    option = Map.merge(item.selected, %{name: item.name, role: item.role})

    %__MODULE__{
      scenario: :with_item,
      equip: option,
      displaced: item.trial.displaced
    }
  end

  # When moving a sceptre, promote a compatible interim in its old hand.
  # A second sceptre must stay an alternative. Keep unrelated targets
  # intact and disclose any pairing the copied guide would still need.
  def check_guide(trial, %{state: state, picker: picker} = ctx, report) do
    hands = ["main" <> report.set, "off" <> report.set]
    slots = omit(state["gear"] || %{}, trial.omit)
    target = trial.equip && slots[trial.equip.slot]
    trial = %{trial | target: target, move_from: move_from(trial.equip, slots, hands)}
    planned = place(slots, trial)
    warning = guide_pairing(planned, ctx, report)

    with %{slot: other, interim: :promote} <- trial.move_from,
         true <- not is_nil(warning) and is_nil(target["interim"]),
         true <- trial.equip.slot in picker.items[planned[other]["item"]].slots do
      %{trial | move_from: %{slot: other, interim: :move}}
    else
      _ -> %{trial | guide_warning: warning}
    end
  end

  defp move_from(nil, _, _), do: nil

  defp move_from(%{slot: slot, item: id}, slots, hands) do
    with [other] <- hands -- [slot],
         %{"item" => ^id} = previous <- slots[other] do
      %{slot: other, interim: if(previous["interim"], do: :promote)}
    else
      _ -> nil
    end
  end

  def guide_pairing(slots, %{picker: picker, gear: gear}, report) do
    hands = ["main" <> report.set, "off" <> report.set]

    weapons =
      for hand <- hands, target = picker.items[slots[hand]["item"]], into: %{} do
        {hand, %{type: target.class, tags: [], unique: String.starts_with?(target.summary.id, "unique:")}}
      end

    # Check the guide independently of private equipment. As with the
    # hands, only the promoted target can grant a pairing permission.
    gloves =
      case Equipment.describe(gear, slots["gloves"]["item"]) do
        {:ok, item} -> Map.put(item, :slot, "gloves")
        :error -> nil
      end

    effects = Requirements.potential_effects(%{"gloves" => gloves}, report.requirements.passives)
    Requirements.hand_conflict(weapons, report.set, effects)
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

  def alternative(trial, item) do
    %{with_item(item) | scenario: :without_item, empty: trial.empty, omit: trial.omit}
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
    slots = (plan["gear"] || %{}) |> omit(trial.omit) |> place(trial)

    cond do
      slots != %{} ->
        Map.merge(plan, %{"gear_revision" => revision, "gear" => slots})

      Enum.any?(plan["milestones"] || [], &Map.has_key?(&1, "gear")) ->
        Map.delete(plan, "gear")

      true ->
        Map.drop(plan, ~w(gear gear_revision))
    end
  end

  defp place(slots, trial) do
    slots |> move_target(trial.move_from, trial.equip) |> target(trial.equip)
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
        target =
          case id do
            "unique:" <> _ -> %{"item" => id, "importance" => "essential"}
            "base:" <> _ -> %{"item" => id, "stats" => []}
          end

        case previous["interim"] do
          %{"item" => other} = interim when other != id ->
            Map.put(slots, slot, Map.put(target, "interim", interim))

          _ ->
            Map.put(slots, slot, target)
        end
    end
  end

  # Apply exclusions only to the new guide. An existing interim can
  # replace the excluded target unless it too was excluded.
  def remove_excluded(plan, excluded) do
    if MapSet.size(excluded) == 0 do
      plan
    else
      plan = remove_targets(plan, excluded)

      plan =
        if Map.has_key?(plan, "milestones") do
          Map.update!(plan, "milestones", &Enum.map(&1, fn snapshot -> remove_targets(snapshot, excluded) end))
        else
          plan
        end

      if Enum.any?([plan | plan["milestones"] || []], &Map.has_key?(&1, "gear")) do
        plan
      else
        Map.delete(plan, "gear_revision")
      end
    end
  end

  defp remove_targets(%{"gear" => gear} = state, excluded) do
    cleaned =
      Enum.reduce(gear, gear, fn {slot, target}, acc ->
        interim = target["interim"]["item"]
        acc = if interim in excluded, do: omit(acc, {interim, [slot]}), else: acc
        if target["item"] in excluded, do: omit(acc, {target["item"], [slot]}), else: acc
      end)

    if cleaned == %{}, do: Map.delete(state, "gear"), else: Map.put(state, "gear", cleaned)
  end

  defp remove_targets(state, _), do: state

  def saved(ws, nil), do: ws
  def saved(ws, trial), do: %{ws | slots: copy_equipment(%{"slots" => ws.slots}, trial)["slots"]}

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
