defmodule Yap.Explore.Availability do
  @moduledoc """
  Item rules are private to a build, independent of both inventory and
  named route goals. Each reference is relative to an immutable Gear pin.
  Only actual bases and unique variants can be required or excluded.
  """

  alias Yap.{Calculations, Gear}
  alias Yap.Calculations.{Equipment, Requirements}
  alias Yap.Explore.{ExclusionList, Routing, Trial}
  alias Yap.Gear.Picker

  @derive {Inspect, only: [:mode]}
  defstruct mode: :trade, excluded: MapSet.new(), required: MapSet.new(), unresolved: []

  def restore(_, nil), do: %__MODULE__{}

  def restore(picker, data) do
    {excluded, lost} = translate(picker, data["revision"], data["excluded"])
    {mapped, missing} = translate(picker, data["revision"], data["required"])
    {required, unknown} = Enum.split_with(mapped, &(requirement(picker, &1) == :ok))

    %__MODULE__{
      mode: if(data["mode"] == "ssf", do: :ssf, else: :trade),
      excluded: excluded,
      required: MapSet.new(required),
      unresolved: lost ++ missing ++ Enum.map(unknown, &picker.items[&1].summary.name)
    }
  end

  def store(data, revision, rules) do
    if rules == %__MODULE__{} do
      Map.delete(data, "availability")
    else
      Map.put(data, "availability", %{
        "mode" => Atom.to_string(rules.mode),
        "excluded" => Enum.sort(rules.excluded),
        "required" => Enum.sort(rules.required),
        "revision" => revision
      })
    end
  end

  defp translate(_, _, []), do: {MapSet.new(), []}

  defp translate(%{revision: revision}, revision, ids), do: {MapSet.new(ids), []}

  defp translate(picker, revision, ids) do
    with {:ok, catalogue} <- Gear.fetch(revision),
         {:ok, previous} <- Picker.fetch(catalogue["patch"], revision) do
      Enum.reduce(ids, {MapSet.new(), []}, fn id, {mapped, missing} ->
        case Picker.equivalent(picker, previous, id) do
          %{summary: %{id: current}} -> {MapSet.put(mapped, current), missing}
          _ -> {mapped, [get_in(previous, [:items, id, :summary, :name]) || id | missing]}
        end
      end)
    else
      _ -> {MapSet.new(), ["Unavailable Gear revision"]}
    end
  end

  def change(_, _, rules, :drop_unmatched), do: {:ok, %{rules | unresolved: []}}
  def change(_, _, %{unresolved: [_ | _]}, _), do: {:error, :unmatched}

  def change(_, _, rules, {:mode, mode}) when mode in [:trade, :ssf], do: {:ok, %{rules | mode: mode}}

  def change(_, picker, rules, {choice, id}) when choice in [:require, :exclude, :allow] do
    with %{slots: [_ | _]} <- Equipment.catalogue_item(picker, id) do
      cond do
        choice == :allow ->
          {:ok, %{rules | excluded: MapSet.delete(rules.excluded, id), required: MapSet.delete(rules.required, id)}}

        choice == :exclude and id in rules.required ->
          {:error, :item_conflict}

        choice == :require and id in rules.excluded ->
          {:error, :item_conflict}

        choice == :exclude ->
          {:ok, %{rules | excluded: MapSet.put(rules.excluded, id)}}

        true ->
          case requirement(picker, id) do
            :ok ->
              required = MapSet.put(rules.required, id)
              if fit_slots?(picker, required), do: {:ok, %{rules | required: required}}, else: {:error, :item_slots}

            reason ->
              {:error, reason}
          end
      end
    else
      _ -> {:error, :invalid}
    end
  end

  def change(scope, picker, rules, {:apply, id}) do
    with {:ok, list} <- ExclusionList.fetch(scope, id) do
      {ids, missing} = translate(picker, list.gear_revision, list.items)
      conflicts = MapSet.intersection(ids, rules.required)

      cond do
        missing != [] ->
          {:error, {:unmatched, missing}}

        MapSet.size(conflicts) > 0 ->
          names = Enum.map(conflicts, &picker.items[&1].summary.name)
          {:error, {:list_conflict, Enum.sort(names)}}

        true ->
          {:ok, %{rules | excluded: MapSet.union(rules.excluded, ids)}}
      end
    end
  end

  def change(_, _, _, _), do: {:error, :invalid}

  def requirement(picker, id) do
    with %{} = item <- Equipment.catalogue_item(picker, id),
         true <- Enum.any?(Equipment.slots("1"), &(&1 in item.slots)),
         {:ok, gear} <- Gear.fetch(picker.revision),
         {:ok, description} <- Equipment.describe_target(gear, id) do
      if Requirements.verifiable?(description), do: :ok, else: :unverified_item
    else
      _ -> :guide_only
    end
  end

  # Check slot capacity here. Actual hand combinations and prerequisites
  # must be checked on the fitted tree with the chosen character.
  defp fit_slots?(picker, required) do
    options =
      for id <- required do
        item = Equipment.catalogue_item(picker, id)
        Enum.filter(Equipment.slots("1"), &(&1 in item.slots))
      end

    assign_slots(Enum.sort_by(options, &length/1), [])
  end

  defp assign_slots([], _), do: true
  defp assign_slots([options | rest], taken), do: Enum.any?(options -- taken, &assign_slots(rest, [&1 | taken]))

  def available?(rules, id), do: not MapSet.member?(rules.excluded, id)

  # Apply forced main hands before bounding a shortlist of attacks.
  # An off-hand sceptre or wand leaves room for a different primary.
  def required_weapons(rules, picker) do
    for id <- rules.required,
        %{class: type, slots: slots} <- [Equipment.catalogue_item(picker, id)],
        type == "Quiver" or ("main1" in slots and type not in ~w(Sceptre Wand)),
        uniq: true,
        do: if(type == "Quiver", do: "Bow", else: type)
  end

  def owned(items), do: MapSet.new(items, fn {_, item} -> item["item"] end)

  def worn_exclusions(ws) do
    for {slot, instance} <- ws.slots, ws.items[instance]["item"] in ws.availability.excluded, do: slot
  end

  def ready(%{unresolved: []}), do: :ok
  def ready(_), do: {:error, :unmatched}

  def fixed(ws, set) do
    selected = for slot <- Equipment.slots(set), id = ws.slots[slot], into: MapSet.new(), do: ws.items[id]["item"]

    cond do
      ws.availability.unresolved != [] -> {:error, :unmatched}
      worn_exclusions(ws) != [] -> {:error, :excluded_item}
      not MapSet.subset?(ws.availability.required, selected) -> {:error, :required_item}
      true -> :ok
    end
  end

  # Required items must actually work on the selected set. An excluded
  # hand cannot pay for a gain in a different set, even if a milestone
  # temporarily hides that hand.
  def check(ws, slots, set, report) do
    rules = ws.availability
    equipped = Map.new(slots, fn {slot, id} -> {slot, ws.items[id]["item"]} end)
    check_items(rules, equipped, set, report)
  end

  def candidate(ws, set, report, swaps) do
    rules = ws.availability

    if MapSet.size(rules.excluded) == 0 and MapSet.size(rules.required) == 0 do
      :ok
    else
      current = Map.new(ws.slots, fn {slot, id} -> {slot, ws.items[id]["item"]} end)
      equipped = for swap <- swaps, into: current, do: {swap.slot, swap.item}
      check_items(rules, equipped, set, report)
    end
  end

  def check_items(rules, equipped, set, report) do
    cond do
      rules.unresolved != [] ->
        {:error, :unmatched}

      Enum.any?(equipped, fn {_, id} -> id in rules.excluded end) ->
        {:error, :excluded_item}

      MapSet.size(rules.required) == 0 ->
        :ok

      true ->
        usable =
          for slot <- Equipment.slots(set),
              id = equipped[slot],
              match?(%{unknown_requirements: false, transformed: false}, report.coverage.items[slot]),
              into: MapSet.new(),
              do: id

        if MapSet.subset?(rules.required, usable), do: :ok, else: {:error, :required_item}
    end
  end

  # A route can target a future level. Saving retains the current
  # equipment level and only equips real instances in a new copy.
  def preview(ws, proposal) do
    verify_loadout(%{ws | level: proposal.level || ws.level}, proposal, :copy)
  end

  def validate(ws, proposal, action) do
    trial = proposal.trial

    cond do
      ws.availability.unresolved != [] ->
        {:error, :unmatched}

      ws.availability.mode == :ssf and match?(%{equip: %{instance: nil}}, trial) ->
        {:error, :drop_only}

      true ->
        mode = if action in [:replace, :clear_weights], do: :replace, else: :copy
        verify_loadout(ws, proposal, mode)
    end
  end

  defp verify_loadout(ws, proposal, mode) do
    trial = proposal.trial
    set = (trial && trial.set) || proposal.focus_set || "1"
    saved = if mode == :copy, do: Trial.saved(ws, trial), else: ws

    cond do
      worn_exclusions(saved) != [] ->
        {:error, :excluded_item}

      MapSet.size(ws.availability.required) == 0 ->
        :ok

      true ->
        projected = %{saved | plan: Routing.project(ws, proposal, mode)}

        case Calculations.prepare_saved(projected, :current, set) do
          {:ok, input} -> check(projected, projected.slots, set, Calculations.evaluate(input))
          _ -> {:error, :required_item}
        end
    end
  end
end
