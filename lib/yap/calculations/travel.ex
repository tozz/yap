defmodule Yap.Calculations.Travel do
  @moduledoc """
  Allocate shared travel choices against actual equipment at the target
  level. All ordinary travel sockets grant the same amount, so the search
  can work in counts and choose physical sockets only after comparing fits.
  """

  alias Yap.Calculations.{Character, Objective, Passives, Report, Requirements, Rules, Target}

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

  def fit(request, nodes, inputs, keep \\ nil)
  def fit(_, nodes, [], _), do: {nodes, %{}, {[], 0}}

  def fit(request, nodes, inputs, keep) do
    # A seed can already have been fitted. Start with the player's
    # preferences again, since later bonuses can free up travel choices.
    sockets =
      for {key, value} <- nodes,
          flexible?(request, key, value),
          not Enum.any?(inputs, &get_in(&1.passives, [key, :withheld])) do
        old = request.state["allocated"][key]
        {not is_nil(old), key, @attributes[old || Objective.travel(request.goal)]}
      end
      |> Enum.sort()

    flexible = MapSet.new(sockets, &elem(&1, 1))
    sets = Enum.map(inputs, &without_choices(&1, flexible, request))
    preferred = Enum.frequencies_by(sockets, &elem(&1, 2))
    initial = check(sets, preferred)

    {_, changes, remaining} =
      if initial.gaps == [] or sockets == [] do
        {nil, [], {initial.gaps, 0}}
      else
        score = score(initial)

        context = %{
          sets: sets,
          sockets: sockets,
          preferred: preferred,
          blocked: initial.blocked,
          score: score,
          keep: keep
        }

        best = {{score, 0, 0, length(sockets)}, [], {initial.gaps, 0}}
        search(context, [%{}], MapSet.new(), best)
      end

    defaults = for {_, key, attr} <- sockets, into: nodes, do: {key, Atom.to_string(attr)}
    assigned = for {_, key, attr} <- changes, into: defaults, do: {key, Atom.to_string(attr)}
    {assigned, Enum.frequencies_by(changes, &elem(&1, 2)), remaining}
  end

  defp without_choices(input, flexible, request) do
    totals =
      for {key, entry} <- input.passives, reduce: %{} do
        acc ->
          fixed = if MapSet.member?(flexible, key), do: %{entry | choice: nil}, else: entry
          Rules.add(acc, Rules.contributions(fixed, input))
      end

    {input, totals, mode(request, input.weapon_set)}
  end

  defp mode(%{target: {:combat, _}}, _), do: :verify
  defp mode(%{target: {key, set}}, set), do: key
  defp mode(%{goal: %{primary: :weighted}, comparison: false}, _), do: :weighted
  defp mode(_, _), do: :verify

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
      fit = check(context.sets, counts)

      # Never make a wearable item unusable on another set.
      {best, alternatives} =
        if fit.blocked -- context.blocked == [] do
          changes = reassign(context.sockets, context.preferred, counts, context.keep)
          {score, alternatives} = assignment(context, fit, changes, counts, spare)
          rank = {score, Enum.count(changes, &elem(&1, 0)), length(changes), used}
          {min(best, {rank, changes, {fit.gaps, spare}}), alternatives}
        else
          {best, []}
        end

      next = for gap <- fit.gaps, do: Rules.add(counts, cost(gap))
      search(context, alternatives ++ next ++ rest, MapSet.put(seen, counts), best)
    end
  end

  # Spare choices stay on their preferred attributes. They can activate a
  # provisional item, so test the actual distribution for calculated goals.
  defp assignment(context, _, [], _, _), do: {context.score, []}
  defp assignment(_, fit, _, _, 0), do: {score(fit), []}
  defp assignment(_, %{target: nil} = fit, _, _, _), do: {score(fit), []}

  defp assignment(context, fit, changes, reserved, _) do
    assigned = Map.new(changes, fn {_, key, attr} -> {key, attr} end)
    counts = Enum.frequencies_by(context.sockets, fn {_, key, attr} -> Map.get(assigned, key, attr) end)
    {unusable, _, _} = score = score(check(context.sets, counts))

    if unusable and usable?(fit.target) do
      {score, below_thresholds(fit.gaps, reserved, counts)}
    else
      {score, []}
    end
  end

  # Spare choices can activate an unmeasured second dagger. Move only
  # enough points to fall just short of an item threshold. Each trial
  # assigns every choice, so it cannot produce further alternatives.
  defp below_thresholds(gaps, reserved, counts) do
    for gap <- gaps,
        {attr, need} <- cost(gap),
        move = Map.get(counts, attr, 0) - Map.get(reserved, attr, 0) - need + 1,
        move > 0,
        other <- Map.values(@attributes),
        other != attr,
        uniq: true,
        do: Rules.add(counts, %{attr => -move, other => move})
  end

  # A route with no usable primary result cannot reach the shortlist.
  # Among eligible assignments match Routing.issues/1 across all sets.
  defp score(fit), do: {not usable?(fit.target), length(fit.blocked) + fit.missing, fit.uncertain}

  defp usable?(nil), do: true

  defp usable?({key, input, result}) do
    report =
      case key do
        goal when goal in [:viper_opening, :viper_limit] ->
          %{viper: Report.viper_estimate(input, result)}

        _ ->
          %{ratings: Character.estimates(input, result, %{})}
      end

    Target.measure(report, key).status in [:known, :partial]
  end

  defp check(sets, counts) do
    gains = gains(counts)

    {blocked, missing, uncertain, gaps, target} =
      for {input, base, mode} <- sets, reduce: {[], 0, 0, [], nil} do
        {blocked, missing, uncertain, goals, target} ->
          {issues, weapons, dependencies, needs, selected} = loadout(input, Rules.add(base, gains), mode)
          slots = for slot <- Map.keys(issues), do: {input.weapon_set, slot}
          {slots ++ blocked, missing + weapons, uncertain + dependencies, needs ++ goals, selected || target}
      end

    %{blocked: blocked, missing: missing, uncertain: uncertain, gaps: Enum.uniq(gaps), target: target}
  end

  defp loadout(%{skills: []} = input, passives, :weighted) do
    result = Requirements.fit(input, passives)
    {result.issues, 0, 0, Requirements.shortfalls(input, result), nil}
  end

  defp loadout(input, passives, :weighted) do
    result = Requirements.assess(input, passives)
    verified = Map.drop(result.active, result.provisional)
    missing = Report.missing_weapons(input, result.active, result.totals, verified)
    {result.issues, missing, 0, Requirements.shortfalls(input, result), nil}
  end

  # Wearing an item and verifying all its prerequisites can require
  # different attribute totals. Visit both thresholds, without treating
  # an item worn thanks to a provisional roll as an empty slot.
  defp loadout(input, passives, mode) do
    result = Requirements.assess(input, passives)
    verified = Map.drop(result.active, result.provisional)
    missing = Report.missing_weapons(input, result.active, result.totals, verified)
    fit = Requirements.shortfalls(input, result)
    confirm = Requirements.shortfalls(input, result.verified_totals, result.dependencies, result.verified_checks)
    uncertain = Enum.count(result.provisional, &(not Rules.transformed?(&1, passives)))
    selected = if mode != :verify, do: {mode, input, result}
    {result.issues, missing, uncertain, fit ++ confirm, selected}
  end

  def cost(goal) do
    Map.new(goal, fn {key, amount} -> {key, Integer.ceil_div(amount, Passives.travel_amount())} end)
  end

  def gains(counts) do
    Map.new(counts, fn {key, n} -> {key, n * Passives.travel_amount()} end)
  end

  # Use new travel before touching a saved choice. Only give up surplus
  # slots, leaving the rest on their preferred attribute.
  defp reassign(sockets, preferred, required, keep) do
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
      |> Enum.sort_by(fn {old, key, attr} -> {old, attr == keep, key} end)

    Enum.zip_with(spare, missing, fn {old, key, _}, target -> {old, key, target} end)
  end
end
