defmodule YapWeb.ExploreLive.Transition.View do
  @moduledoc false
  alias Yap.{Explore, Gear, Gems, Trees}
  alias YapWeb.ExploreLive.{Passives, Results}
  alias YapWeb.ExploreLive.Progression.View, as: Stage
  alias YapWeb.GameTips

  def build(ws, check, references) do
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    {:ok, picker} = Gear.Picker.fetch(tree.version, ws.revision)
    before = Explore.snapshot(ws, check.from)
    target = Explore.snapshot(ws, check.to)
    previous = Passives.context(tree, ws.plan["class"], before, %{ascendancy: before["ascendancy"]})
    next = Passives.context(tree, ws.plan["class"], target, %{ascendancy: target["ascendancy"]})
    revision = ws.plan["gem_revision"] || next_revision(ws)
    {:ok, %{"gems" => gems}} = Gems.fetch(revision)

    tips =
      for id <- Map.keys(check.after.sets), reduce: references do
        acc ->
          Map.merge(acc, Passives.references(next, id, revision))
      end

    tips =
      for {_, set} <- check.after.sets, grant <- set.grants, into: tips do
        {grant.name, GameTips.lines([grant.name, grant.description])}
      end

    rows = (before["skills"] || []) ++ (target["skills"] || [])

    extra =
      for key <- ~w(SkillGemWhirlingBlades SkillGemBladeVortex),
          gem = gems[key],
          into: %{},
          do: {gem["name"], GameTips.gem(gem)}

    %{
      tips: extra |> Map.merge(tips) |> Map.merge(Map.new(GameTips.linked(revision, rows))),
      groups: Stage.groups(check.change.passives, previous, next),
      skills: for({_, _, row} <- check.change.skills, row, do: Stage.skill(row, gems, before)),
      removed: for({key, _, nil} <- check.change.skills, do: Stage.gem(gems, key)),
      entries: entries(check),
      gear: for({slot, old, target} <- check.change.gear, do: gear_change(slot, old, target, picker)),
      heading: topic(check),
      before: branch(tree, ws, before),
      after: branch(tree, ws, target)
    }
  end

  defp next_revision(ws) do
    {:ok, gear} = Yap.Gear.fetch(ws.revision)
    gear["repoe_revision"]
  end

  defp branch(tree, ws, state) do
    Enum.find_value(tree.classes[ws.plan["class"]]["ascendancies"], "None", fn branch ->
      if branch["id"] == state["ascendancy"], do: branch["name"]
    end)
  end

  defp entries(check) do
    opening = [{"Starting setup", check.before}]
    middle = if check.to != check.from, do: [{"Destination with current gear", check.target}], else: []
    parts = for single <- check.singles, do: {label(hd(single.swaps)) <> " alone", single}

    final =
      case check.after.swaps do
        [] -> []
        [one] -> [{label(one), check.after}]
        _ -> [{"Together", check.after}]
      end

    opening ++ middle ++ parts ++ final
  end

  def label(%{label: nil, name: name}), do: name
  def label(%{label: label, name: name}), do: "#{name} · #{label}"

  defp gear_change(slot, previous, nil, picker) do
    {Stage.slot_label(slot), "No longer targeting " <> picker.items[previous["item"]].summary.name}
  end

  defp gear_change(slot, previous, target, picker) do
    name = picker.items[target["item"]].summary.name
    details = Stage.target_details(picker, target, previous)
    {Stage.slot_label(slot), Enum.join([name | details], " · ")}
  end

  def item_details(swap) do
    Results.item_details(%{}, %{"rolls" => swap.rolls, "damage" => swap.damage})
  end

  defp topic(%{focus: :viper}), do: "Opening poison"
  defp topic(%{focus: focus}) when focus in [:companions, :two], do: "Companion types"
  defp topic(%{focus: :decay}), do: "Dreamer's Wrath"
  defp topic(%{focus: :vortex}), do: "Blazing Vortex"
  defp topic(_), do: "Build transition"

  def title(%{status: :wait, missing: [item | _]}), do: "Wait for #{item.name}"
  def title(%{status: :wait, shortfalls: [_ | _]}), do: "You need more Spirit"
  def title(%{status: :wait}), do: "Hold off on switching"
  def title(%{status: :keep}), do: "Keep your current setup"
  def title(%{status: :review, reviews: []}), do: "Check Spirit before switching"
  def title(%{status: :review}), do: "Review the trade-offs"
  def title(%{status: :ready, after: %{swaps: [_, _]}}), do: "Equip both items together"
  def title(%{status: :ready, after: %{swaps: [one]}}), do: "Ready to equip #{one.name}"
  def title(%{status: :ready}), do: "Ready to switch"

  def advice(%{checks: [_ | _] = checks, balances: balances, status: :ready}) do
    if Enum.all?(checks, &is_integer(balances[&1])) do
      "The reservation fits on every checked set with the totals you entered."
    else
      "Check the reservation on each set."
    end
  end

  def advice(%{later: %{} = later} = check) do
    if improves_both?(check) and later.unverified == [] and is_number(later.value) and later.value > check.after.value do
      "This change already improves opening poison. The missing item can raise it further."
    else
      "Compare the available change with the future pair before switching."
    end
  end

  def advice(check), do: guidance(check)

  # The percentage compares the pair with the starting snapshot. The
  # destination with unchanged equipment can have a different baseline.
  defp improves_both?(check) do
    is_number(check.percent) and check.percent > 0 and check.target.unverified == [] and
      is_number(check.target.value) and check.after.value > check.target.value
  end

  defp guidance(%{focus: :viper, singles: [_, _] = rows, target: base, after: next} = check) do
    loss =
      Enum.find(
        rows,
        &(&1.unverified == [] and is_number(&1.value) and is_number(base.value) and &1.value < base.value)
      )

    if loss && improves_both?(check) do
      swap = hd(loss.swaps)
      partner = hd(next.swaps -- [swap])
      "#{swap.name} alone lowers opening poison. Pair it with #{partner.name} to beat your current gear."
    else
      "Compare each item on the destination tree before making the pair permanent."
    end
  end

  defp guidance(%{focus: :viper, before: before, after: next}) do
    cond do
      is_nil(next.value) ->
        "Enter the Viper Strike rank and displayed damage ranges in Equipment for a measured comparison."

      next.value == before.value ->
        "No measured gain to opening poison. Elemental damage only helps here when it can contribute to poison."

      true ->
        "This measures the first Viper Strike poison per second. It excludes attack rate and sustained stacks."
    end
  end

  defp guidance(%{focus: :two, after: %{active: true}}), do: "The selected set allows both companion types."
  defp guidance(%{focus: :two}), do: "Stay with one companion until the second type is available."

  defp guidance(%{focus: :companions, after: %{active: true}}),
    do: "The selected set allows three different companion types. Check the full reservation before summoning them."

  defp guidance(%{focus: :companions}),
    do: "Keep the companions your current set allows until the extra type is available."

  defp guidance(%{focus: :decay, orbit: true, after: %{impale: source}}) when is_binary(source),
    do:
      "Use #{source} to Impale a living enemy. Blade Vortex extracts those Impales to supply hits for Herald of Chayula."

  defp guidance(%{focus: :decay}),
    do:
      "Herald of the Dreamer grants Herald of Chayula. Use a compatible attack to build Decay, then trigger Dreamer's Wrath on a living enemy."

  defp guidance(%{focus: :vortex}),
    do:
      "The bow grants Avatar of Fire. Blazing Vortex needs a compatible projectile attack. Check the actual rank and how many copies hit."

  defp guidance(%{from: start, to: start}),
    do: "Add a main skill or an essential gear target, or compare two milestones to check your next change."

  defp guidance(_), do: "Check new skill links, equipment requirements and refunds before changing the build."

  def reading(%{set: id}, %{sets: sets}) when not is_map_key(sets, id), do: "Set not open"
  def reading(%{focus: :viper}, %{value: value}) when is_number(value), do: decimal(value) <> "/s"
  def reading(%{focus: :viper}, _), do: "Unmeasured"

  def reading(%{focus: focus, set: set}, row) when focus in [:companions, :two] do
    case row.sets[set].limits do
      :distinct -> "Three or more types"
      :two -> "Two types"
      _ -> "One type"
    end
  end

  def reading(%{focus: :plan}, %{blockers: [_ | _]}), do: "Blocked"

  def reading(%{focus: :plan, after: row} = check, row) do
    cond do
      check.shortfalls != [] -> "Insufficient Spirit"
      Enum.any?(check.checks, &is_nil(check.balances[&1])) -> "Check Spirit"
      check.reviews != [] -> "Needs review"
      true -> "Checks pass"
    end
  end

  def reading(%{focus: :plan}, %{warnings: [_ | _]}), do: "Needs review"
  def reading(%{focus: :plan}, _), do: "Checks pass"
  def reading(_, row), do: if(row.active, do: "Enabled", else: "Inactive")

  def decimal(n), do: :erlang.float_to_binary(n * 1.0, decimals: 2)
  def signed(n) when n > 0, do: "+#{decimal(n)}%"
  def signed(n), do: "#{decimal(n)}%"
end
