defmodule YapWeb.ExploreLive.Progression.View do
  @moduledoc "Small, display-only projections for one step. The canvas receives public socket keys and choices."
  alias Yap.{Gear, Gems, Trees}
  alias Yap.Builds.Allocation
  alias Yap.Explore.{Leveling, Routing}
  alias YapWeb.ExploreLive.{Passives, Results}
  alias YapWeb.GameTips

  @slots ~w(main1 off1 main2 off2 main3 off3 helmet body gloves boots amulet ring1 ring2 belt life mana charm1 charm2 charm3)
  @empty %{"ascendancy" => nil, "allocated" => %{}}

  def stage(plan, guide, index, entries, position) do
    existing = plan["milestones"] || []
    target_index = if guide.at == :current, do: length(existing), else: guide.at
    successor = if target_index != position, do: Enum.at(existing, position, plan)
    point = if index != :next, do: Enum.at(guide.stages, index)

    current =
      cond do
        point -> point.snapshot
        index == :next -> successor
        true -> guide.target
      end

    {before, label} =
      if successor && !point && index != :next do
        existing_before(plan, target_index)
      else
        predecessor(plan, guide, index, entries, position)
      end

    {:ok, tree} = Trees.fetch(plan["revision"])
    {:ok, picker} = Gear.Picker.fetch(tree.version, guide.gear_revision)
    {:ok, %{"gems" => gems}} = Gems.fetch(guide.gem_revision)
    delta = Leveling.changes(tree, plan["class"], before, current)
    ctx = context(tree, plan, current)
    previous = context(tree, plan, before)

    rows = current["skills"] || []

    sets =
      if Map.has_key?(current["allocated"], tree.choices["manifold"]) or not is_nil(before["sets"]["3"]) do
        ~w(1 2 3)
      else
        ~w(1 2)
      end

    all = (guide.target["skills"] || []) ++ rows

    references =
      Passives.references(ctx, "1", guide.gem_revision)
      |> Map.merge(Map.new(GameTips.linked(guide.gem_revision, all)))

    references =
      if point && guide.placement do
        GameTips.with_grant(references, guide.gem_revision, "Blazing Vortex", "Bow")
      else
        references
      end

    %{
      label: label,
      successor: successor && (successor["title"] || "Current tree"),
      after_target: position > target_index,
      point: point,
      snapshot: current,
      previous: before,
      sets: sets,
      budget: if(point, do: point.budget, else: Allocation.budget(tree, current["allocated"])),
      delta: delta.passives,
      refunds: delta.refunds,
      passives: groups(delta.passives, previous, ctx),
      gear: gear(picker, current, before),
      removed: for({slot, old, nil} <- delta.gear, do: {slot_label(slot), picker.items[old["item"]].summary.name}),
      skills: for(row <- rows, do: skill(row, gems, before)),
      retired: for({key, _, nil} <- delta.skills, do: gem(gems, key)),
      references: references,
      branch:
        Enum.find_value(tree.classes[plan["class"]]["ascendancies"], fn branch ->
          if branch["id"] == current["ascendancy"], do: branch["name"]
        end)
    }
  end

  defp predecessor(plan, guide, index, entries, position) do
    case entries |> Map.keys() |> Enum.filter(&(index == :next or &1 < index)) |> Enum.max(fn -> nil end) do
      nil ->
        existing_before(plan, position)

      prior ->
        {Enum.fetch!(guide.stages, prior).snapshot, entries[prior]}
    end
  end

  defp existing_before(_, 0), do: {@empty, "Class start"}

  defp existing_before(plan, position) do
    prior = Enum.fetch!(plan["milestones"], position - 1)
    {prior, prior["title"]}
  end

  def groups(delta, before, current) do
    for {type, label} <- [refunded: "Refund", changed: "Change", added: "Allocate"],
        {set, part} <- [{nil, delta} | Enum.sort(delta.sets)],
        part[type] != [] do
      context = if type == :refunded, do: before, else: current

      nodes =
        for id <- part[type] do
          item = Passives.equipped(context, set, id)
          text = if item.choice, do: "#{item.name} (#{item.choice})", else: item.name
          {text, item.tip}
        end

      label = if set, do: "#{label} · Set #{Results.numeral(set)}", else: label
      # Identical travel purchases can dominate a long route. Keep
      # names with different effects or choices independently inspectable.
      grouped =
        for {{name, tip}, count} <- Enum.sort(Enum.frequencies(nodes)) do
          text = if count == 1, do: name, else: "#{name} ×#{count}"
          {text, tip}
        end

      {label, grouped}
    end
  end

  defp gear(picker, current, before) do
    for slot <- @slots, target = current["gear"][slot] do
      entry = picker.items[target["item"]]

      %{
        label: slot_label(slot),
        item: entry.summary,
        details: target_details(picker, target, before["gear"][slot]),
        changed: before["gear"][slot] != target,
        key: slot,
        previous:
          if(before["gear"][slot] && before["gear"][slot]["item"] != target["item"],
            do: picker.items[before["gear"][slot]["item"]].summary.name
          )
      }
    end
  end

  def target_details(picker, target, previous) do
    priority =
      case target["importance"] do
        "upgrade" -> "Optional upgrade"
        "essential" -> "Essential"
        _ -> priorities(picker, target, previous)
      end

    interim =
      case {target["interim"], previous["interim"]} do
        {nil, nil} ->
          nil

        {nil, _} ->
          "Interim target removed"

        {item, _} ->
          name = picker.items[item["item"]].summary.name
          stats = priorities(picker, item, previous["interim"])
          Enum.join(Enum.reject(["Until then", name, stats], &is_nil/1), " · ")
      end

    Enum.reject([priority, interim], &is_nil/1)
  end

  defp priorities(picker, %{"stats" => [_ | _] = stats, "item" => id}, _) do
    labels = picker.items[id].stats
    Enum.map_join(stats, " · ", &labels[&1])
  end

  defp priorities(_, %{"item" => id, "stats" => []}, %{"item" => id, "stats" => [_ | _]}), do: "Stat priorities removed"
  defp priorities(_, _, _), do: nil

  def slot_label("life"), do: "Life flask"
  def slot_label("mana"), do: "Mana flask"
  def slot_label("charm" <> id), do: "Charm " <> id
  def slot_label(slot), do: Results.full_slot_name(slot)

  def skill(row, gems, before) do
    previous = Enum.find(before["skills"] || [], &(&1["id"] == row["id"]))
    removed = (previous["supports"] || []) -- row["supports"]

    %{
      changed: row != previous,
      set: assignment(row["set"]),
      from: if(previous && previous["set"] != row["set"], do: assignment(previous["set"])),
      gems: Enum.map([row["id"] | row["supports"]], &gem(gems, &1)),
      removed: Enum.map(removed, &gem(gems, &1))
    }
  end

  def gem(gems, key), do: %{key: key, name: gems[key]["name"], tip: GameTips.gem(gems[key])}

  defp assignment("all"), do: "All sets"
  defp assignment(sets), do: "Set " <> Enum.map_join(String.graphemes(sets), " + ", &Results.numeral/1)

  defp context(tree, plan, state), do: Passives.context(tree, plan["class"], state, %{ascendancy: state["ascendancy"]})

  def inspect_node(plan, view, set, key) do
    {:ok, tree} = Trees.fetch(plan["revision"])
    ctx = context(tree, plan, view.snapshot)
    current = Passives.inspect_node(ctx, key, view.snapshot, set)

    if current && current.selected do
      Map.put(current, :status, "Allocated")
    else
      old = context(tree, plan, view.previous)
      original = Passives.inspect_node(old, key, view.previous, set)

      cond do
        original && original.selected -> Map.merge(original, %{status: "Refunded", selected: false})
        current -> Map.put(current, :status, "Unallocated")
        true -> nil
      end
    end
  end

  def preview(plan, view, set, selected, index) do
    {:ok, tree} = Trees.fetch(plan["revision"])
    previous = context(tree, plan, view.previous)
    delta = view.delta
    part = delta.sets[set] || %{added: [], refunded: [], changed: []}
    added = delta.added ++ delta.changed
    removed = delta.refunded ++ delta.changed
    additions = added ++ part.added ++ part.changed ++ children(tree, view.snapshot, added)
    refunds = (delta.refunded ++ part.refunded ++ children(tree, view.previous, removed)) -- additions

    # The canvas only renders one Ascendancy. Keep a departing branch
    # visible for inspection when this stage has no branch of its own.
    current = Routing.current_tree(view.snapshot)

    preview =
      if is_nil(current["ascendancy"]) and Enum.any?(refunds, &tree.nodes[&1]["ascendancyId"]) do
        Map.put(current, "ascendancy", view.previous["ascendancy"])
      else
        current
      end

    JSON.encode!(%{
      plan: preview,
      set: set,
      added: additions,
      removed: refunds,
      removed_choices: Passives.removed_choices(view.previous, set, refunds),
      previous: Passives.connections(previous, set),
      required: [],
      excluded: [],
      selected: selected && selected.socket,
      focus: nil,
      route: index
    })
  end

  defp children(tree, plan, keys) do
    for key <- keys, id = plan["allocated"][key], tree.nodes[id]["isMultipleChoiceOption"], do: id
  end
end
