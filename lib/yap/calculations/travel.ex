defmodule Yap.Calculations.Travel do
  @moduledoc """
  Allocate shared travel choices against actual equipment at the target
  level. All ordinary travel sockets grant the same amount, so the search
  can work in counts and choose physical sockets only after comparing fits.
  """

  alias Yap.Calculations.{Passives, Report, Requirements, Rules}

  @attributes %{"str" => :str, "dex" => :dex, "int" => :int}

  # Connect pins preserves purchases. A complete tree can also change an
  # unpinned shared attribute. Never trade a Wisdom effect for an attribute.
  def flexible?(request, key, value) when is_map_key(@attributes, value) do
    case request.state["allocated"][key] do
      nil ->
        true

      _ ->
        (request.goal.kind == :tree or request[:comparison] == true) and not is_map_key(request.required, key) and
          is_map_key(@attributes, request.original[key])
    end
  end

  def flexible?(_, _, _), do: false

  def fit(_, nodes, []), do: {nodes, %{}, {[], 0}}

  def fit(request, nodes, inputs) do
    # A seed can already have been fitted. Start with the player's
    # preferences again, since later bonuses can free up travel choices.
    sockets =
      for {key, value} <- nodes, flexible?(request, key, value) do
        old = request.state["allocated"][key]
        {not is_nil(old), key, @attributes[old || request.goal.travel]}
      end
      |> Enum.sort()

    flexible = MapSet.new(sockets, &elem(&1, 1))
    sets = Enum.map(inputs, &without_choices(&1, flexible, request[:comparison]))
    preferred = Enum.frequencies_by(sockets, &elem(&1, 2))
    {blocked, missing, gaps} = check(sets, preferred)
    initial = {{length(blocked), missing, 0, 0, length(sockets)}, [], {gaps, 0}}

    {_, changes, remaining} =
      if gaps == [] or sockets == [] do
        initial
      else
        context = %{sets: sets, sockets: sockets, preferred: preferred, blocked: blocked}
        search(context, [%{}], MapSet.new(), initial)
      end

    defaults = for {_, key, attr} <- sockets, into: nodes, do: {key, Atom.to_string(attr)}
    assigned = for {_, key, attr} <- changes, into: defaults, do: {key, Atom.to_string(attr)}
    {assigned, Enum.frequencies_by(changes, &elem(&1, 2)), remaining}
  end

  defp without_choices(input, flexible, comparison) do
    totals =
      for {key, entry} <- input.passives, reduce: %{} do
        acc ->
          fixed = if MapSet.member?(flexible, key), do: %{entry | choice: nil}, else: entry
          Rules.add(acc, Rules.contributions(fixed, input))
      end

    {input, totals, comparison}
  end

  # Start with no reserved travel. The next useful distribution must
  # unlock at least one item, possibly a prerequisite for others. Only
  # visit those thresholds, once each, across all sets together.
  defp search(_, [], _, best), do: best

  defp search(context, [counts | rest], seen, best) do
    used = Enum.sum(Map.values(counts))
    spare = length(context.sockets) - used

    if spare < 0 or MapSet.member?(seen, counts) do
      search(context, rest, seen, best)
    else
      {blocked, missing, gaps} = check(context.sets, counts)

      # Never make a wearable item unusable on another set. At equal
      # item coverage, prefer weapons needed by skills, then paid choices.
      best =
        if blocked -- context.blocked == [] do
          changes = reassign(context.sockets, context.preferred, counts)
          rank = {length(blocked), missing, Enum.count(changes, &elem(&1, 0)), length(changes), used}
          min(best, {rank, changes, {gaps, spare}})
        else
          best
        end

      next = for gap <- gaps, do: Rules.add(counts, cost(gap))
      search(context, next ++ rest, MapSet.put(seen, counts), best)
    end
  end

  defp check(sets, counts) do
    gains = gains(counts)

    {blocked, missing, gaps} =
      for {input, base, comparison} <- sets, reduce: {[], 0, []} do
        {blocked, missing, goals} ->
          {totals, issues, weapons} = loadout(input, Rules.add(base, gains), comparison)
          slots = for slot <- Map.keys(issues), do: {input.weapon_set, slot}
          {slots ++ blocked, missing + weapons, Requirements.shortfalls(input, totals, issues) ++ goals}
      end

    {blocked, missing, Enum.uniq(gaps)}
  end

  # A provisional prerequisite may make an item look wearable. During
  # comparison, search the independent thresholds that would prove it.
  defp loadout(input, passives, true) do
    result = Requirements.assess(input, passives)
    verified = Map.drop(result.active, result.provisional)
    missing = Report.missing_weapons(input, result.active, result.totals, verified)
    {result.verified_totals, Map.merge(result.issues, result.dependencies), missing}
  end

  defp loadout(%{skills: [_ | _]} = input, passives, _) do
    {totals, active, issues, provisional} = Requirements.equip(input, passives)
    missing = Report.missing_weapons(input, active, totals, Map.drop(active, provisional))
    {totals, issues, missing}
  end

  defp loadout(input, passives, _) do
    {totals, _, issues} = Requirements.activate(input, passives)
    {totals, issues, 0}
  end

  def cost(goal) do
    Map.new(goal, fn {key, amount} -> {key, Integer.ceil_div(amount, Passives.travel_amount())} end)
  end

  def gains(counts) do
    Map.new(counts, fn {key, n} -> {key, n * Passives.travel_amount()} end)
  end

  # Use new travel before touching a saved choice. Only give up surplus
  # slots, leaving the rest on their preferred attribute.
  defp reassign(sockets, preferred, required) do
    missing =
      for {key, n} <- Enum.sort(required), reduce: [] do
        list -> List.duplicate(key, max(0, n - Map.get(preferred, key, 0))) ++ list
      end

    spare =
      sockets
      |> Enum.group_by(&elem(&1, 2))
      |> Enum.flat_map(fn {attr, group} ->
        Enum.take(group, max(0, length(group) - Map.get(required, attr, 0)))
      end)
      |> Enum.sort()

    Enum.zip_with(spare, missing, fn {old, key, _}, target -> {old, key, target} end)
  end
end
