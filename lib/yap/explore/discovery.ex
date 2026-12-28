defmodule Yap.Explore.Discovery do
  @moduledoc """
  Project reviewed sources onto the selected snapshot, set and private
  inventory. The same candidate selection is resolved again for a search.
  Choosing an item here never changes ownership or the player's equipment.
  """

  alias Yap.{Calculations, Explore, Trees}
  alias Yap.Calculations.{Equipment, Mechanics, Objective, Report, Requirements}
  alias Yap.Calculations.Mechanics.Sources
  alias Yap.Explore.{Availability, Goals, Trial}
  alias Yap.Gear.Picker

  def find(ws, at, set, outcome, selections) do
    with {:ok, result, _context} <- resolve(ws, at, set, outcome, selections) do
      {:ok, result}
    end
  end

  # A comparison reuses the exact pinned sources and resolved selection.
  # The catalogue and calculation input are never returned to the view.
  @doc false
  def resolve(ws, at, set, outcome, selections) do
    with {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
         {:ok, picker} <- Picker.fetch(ws.plan["version"], ws.revision),
         {:ok, input} <- Calculations.prepare_saved(ws, at, set),
         outcome = outcome || default(input),
         true <- List.keymember?(Mechanics.outcomes(), outcome, 0) do
      state = Explore.snapshot(ws, at)
      {objective, conflict} = Goals.restore(tree, input.class, state, ws.goals)
      catalogue = Sources.load(tree, input)
      report = Calculations.evaluate(input)
      current = Mechanics.evaluate(outcome, catalogue, input, report)
      providers = Mechanics.sources(catalogue, outcome)

      other_sets =
        for branch <- Explore.sets(ws, at) -- [set] do
          {:ok, other} = Calculations.prepare_saved(ws, at, branch)
          {other, Calculations.evaluate(other)}
        end

      items =
        for %{kind: :item} = provider <- providers,
            provider.key not in ws.availability.excluded,
            ws.availability.unresolved == [],
            %{summary: summary} = item <- [Equipment.catalogue_item(picker, provider.key)],
            options = choices(ws, state, set, provider, item.slots),
            options != [] do
          selected = selections[provider.role]

          option =
            Enum.find(options, &(&1.value == selected)) ||
              preferred(ws, options, objective.level || ws.level, input, report)

          trial = try_swap(ws, input, report, provider, option, other_sets)

          Map.merge(provider, %{
            icon: summary.icon,
            options: options,
            selected: option,
            trial: trial,
            target: target(state, provider.key, option.slot)
          })
        end

      passives =
        for %{kind: kind} = source <- providers, kind in [:ascendancy, :passive] do
          availability = availability(tree, state, objective, conflict, source)
          Map.put(source, :availability, availability)
        end

      {:ok,
       %{
         current: current,
         viper_status: report.viper[:status] || :skill,
         existing: %{blocked: report.blocked, weapons: Enum.filter(report.skills, &(&1.weapon in [:missing, :unknown]))},
         objective: objective,
         conflict: conflict,
         excluded: for(%{kind: :item} = source <- providers, source.key in ws.availability.excluded, do: source),
         passives: passives,
         items: Enum.sort_by(items, &{not &1.selected.equipped, is_nil(&1.selected.instance)}),
         skills: Enum.filter(providers, &(&1.kind in [:skill, :support])),
         related: related(outcome, catalogue, input.ascendancy),
         missing: Mechanics.roles(outcome) -- Enum.map(providers, & &1.role),
         level: ws.level
       }, %{tree: tree, state: state, input: input, catalogue: catalogue, picker: picker}}
    else
      _ -> {:error, :invalid}
    end
  end

  # Worn copies come first. Check each potential hand at most once, even
  # in a large collection. Explicit selections bypass these preferences.
  defp preferred(ws, options, level, input, report) do
    available =
      options
      |> Enum.filter(fn option ->
        required = ws.items[option.instance]["required_level"]
        is_nil(required) or required <= level
      end)
      |> Enum.uniq_by(& &1.slot)

    compatible = Enum.filter(available, &(Availability.fixed(Trial.swap(ws, &1), input.weapon_set) == :ok))
    available = if compatible == [], do: available, else: compatible

    case available do
      [] ->
        hd(options)

      [only] ->
        only

      [first | _] ->
        {:ok, item} = Equipment.describe(input.gear, first.item)

        Enum.find(available, first, fn option ->
          items = Map.put(input.equipment.items, option.slot, item)
          Requirements.verifiable_pair?(items, input.weapon_set, report.totals, level)
        end)
    end
  end

  defp default(%{ascendancy: "Shadow1"}), do: :necrotic
  defp default(%{class: "Shadow"}), do: :stack
  defp default(_), do: :two

  defp related(outcome, catalogue, asc) when outcome in [:two, :three] do
    for role <- [:easy, :tame], source = catalogue.passives[role], source.branch in [nil, asc], do: source
  end

  defp related(:necrotic, catalogue, _) do
    for role <- [:arrow, :grenade, :bearer], source = catalogue.skills[role], do: source
  end

  defp related(_, _, _), do: []

  defp availability(tree, state, goal, conflict, source) do
    key = source.key

    cond do
      key in tree.choices["masteries"] -> :mastery
      conflict -> :conflict
      source.branch && source.branch != goal.ascendancy -> {:requires, branch_name(tree, source.branch)}
      MapSet.member?(goal.excluded, key) -> :excluded
      Map.has_key?(goal.pins, key) -> :pinned
      Objective.set_node?(state, key) -> :set
      map_size(goal.pins) >= Objective.limits().pins -> :full
      true -> :available
    end
  end

  defp branch_name(tree, id) do
    Enum.find_value(tree.classes, fn {_, character} -> Objective.branch(character, id)["name"] end)
  end

  defp target(state, id, slot) do
    case state["gear"][slot] do
      %{"item" => ^id, "importance" => importance} -> importance
      %{"interim" => %{"item" => ^id}} -> "interim"
      _ -> nil
    end
  end

  # Never manufacture a known roll or duplicate a physical item between
  # hands. Different sets may refer to the same instance independently.
  def choices(ws, state, set, source, allowed) do
    slots = Enum.filter(Equipment.slots(set), &(&1 in allowed))
    equipped = Map.take(ws.slots, slots)
    numbers = Explore.Collection.copy_numbers(ws.items)

    owned =
      for {instance, %{"item" => id} = item} <- ws.items, id == source.key do
        worn = Enum.find(slots, &(equipped[&1] == instance))
        {worn, instance, item}
      end

    variants =
      case owned do
        [] -> [{nil, nil, %{"item" => source.key, "rolls" => %{}}}]
        _ -> Enum.sort_by(owned, fn {worn, id, item} -> {is_nil(worn), item["label"], id} end)
      end

    preferred = Enum.sort_by(slots, &{is_nil(target(state, source.key, &1)), Map.has_key?(equipped, &1)})

    for {{worn, instance, raw}, i} <- Enum.with_index(variants, 1),
        slot <- preferred,
        is_nil(worn) or worn == slot do
      %{
        value: "#{i}-#{slot}",
        slot: slot,
        instance: instance,
        label: raw["label"],
        item: source.key,
        equipped: worn == slot,
        index: numbers[instance] || 1
      }
    end
  end

  defp try_swap(ws, input, before, provider, option, other_sets) do
    trial = Trial.swap(ws, option)
    equipment = Explore.equipment(trial, input.weapon_set)
    {:ok, changed} = Calculations.with_equipment(input, equipment)
    report = Calculations.evaluate(changed)
    slot = option.slot
    item = changed.equipment.items[slot]
    gap = report.coverage.items[slot]
    displaced = input.equipment.items[slot]
    changes = new_problems(before, report)

    affected =
      for {other, old} <- other_sets,
          not option.equipped and slot in Equipment.slots(other.weapon_set),
          {:ok, next} = Calculations.with_equipment(other, Explore.equipment(trial, other.weapon_set)),
          delta = new_problems(old, Calculations.evaluate(next)),
          delta.blocked != %{} or delta.unverified != [] or delta.weapons != [] do
        delta
      end

    issues =
      cond do
        report.blocked[slot] -> report.blocked[slot]
        gap.transformed -> ["Way of the Stonefist replaces these glove modifiers."]
        gap.unknown_requirements -> ["This item depends on unverified requirements."]
        provider.stat == :extra_poison and report.poison.repeat_blocked -> ["Lethal Venom blocks this extra poison."]
        true -> []
      end

    %{
      displaced: if(not option.equipped && displaced, do: displaced.name),
      requirements: item.requirements,
      issues: issues,
      unknown: if(gap, do: gap.missing ++ gap.ratings, else: []),
      rolls: for({key, label, _} <- Equipment.fields(item), value = item.values[key], do: {label, value}),
      blocked: Map.delete(changes.blocked, slot),
      unverified: List.delete(changes.unverified, slot),
      weapons: changes.weapons,
      affected: affected
    }
  end

  defp new_problems(before, report) do
    previous = Map.new(before.skills, &{&1.id, &1.weapon})

    %{
      set: report.set,
      unverified: Report.unverified_slots(report) -- Report.unverified_slots(before),
      blocked: Map.reject(report.blocked, fn {slot, reasons} -> before.blocked[slot] == reasons end),
      weapons:
        for(skill <- report.skills, skill.weapon in [:missing, :unknown], previous[skill.id] != skill.weapon, do: skill)
    }
  end
end
