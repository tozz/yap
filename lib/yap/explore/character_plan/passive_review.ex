defmodule Yap.Explore.CharacterPlan.PassiveReview do
  @moduledoc """
  Compare legal alternatives for one equipped attack. Search prices
  nominate paths. Only the complete character replay can displace an
  inferred priority. Preserve explicit weights and measured defences.
  """
  alias Yap.Calculations
  alias Yap.Calculations.{Fight, Priorities}
  alias Yap.Calculations.Combat.Passives
  alias Yap.Calculations.Fight.Delivery
  alias Yap.Calculations.Interactions.Context

  def prepare(search, %{swap: nil, encounter: %{fight: %{metric: type}}} = choice)
      when type in [:attack, :linked, :companions] do
    ws = %{search.ws | plan: choice.plan}

    with {_, _, _} <- Fight.quality(choice.encounter),
         %{} <- Delivery.measure(choice.encounter.fight),
         {:ok, input} <- Calculations.prepare_saved(ws, :current, "1"),
         {:ok, %{"gems" => gems}} <- Yap.Gems.fetch(input.scaling_revision),
         targets = Map.keys(choice.equipment.ids) -- Map.keys(choice.equipment.copies),
         {input, report, _} =
           Yap.Calculations.Fight.Projection.prepare(input, Calculations.evaluate(input), %{
             targets: targets,
             skills: choice.direction.skills
           }),
         active =
           Context.build(input, report, choice.plan["skills"], gems, scenario: choice.draft.scenario),
         %{} = factors <- Passives.generated(active, choice.encounter) do
      profile = Passives.profile(search.tree, input.gear, search.request, "1", factors)
      profile = Priorities.for_routes(profile, [search.best])
      nodes = choice.plan["allocated"]
      profile = preserve_defences(profile, input)
      seeds = Passives.exchanges(search.tree, search.request, profile, nodes, 32)
      audit = refresh(search[:combat], choice, nodes, profile, seeds)
      Map.put(search, :combat, audit)
    else
      _ -> search
    end
  end

  def prepare(search, _), do: search

  # A cheaper attack can free up enough time to make speed worth buying
  # again. Re-price at each accepted tree and finish trying branches that
  # were already on the list. Only keep untested allocations.
  defp refresh(nil, choice, nodes, profile, seeds) do
    %{profile: profile, initial: choice, seeds: seeds, seen: MapSet.new([nodes])}
  end

  defp refresh(review, _, _, profile, seeds) do
    pending = Enum.uniq(review.seeds ++ seeds) |> Enum.reject(&MapSet.member?(review.seen, &1))
    %{review | profile: profile, seeds: pending}
  end

  # Reserve existing protection when nominating damage clusters. The
  # regular search is still free to move it to an equivalent source.
  @protection ~w(life life_percent armour armour_percent shield shield_percent evasion evasion_percent)a
  defp preserve_defences(profile, input) do
    reserved =
      for {key, entry} <- input.passives,
          bonuses = Calculations.Rules.contributions(entry, input),
          Enum.any?(@protection, &(Map.get(bonuses, &1, 0) > 0)),
          into: MapSet.new(),
          do: key

    %{profile | available: MapSet.difference(profile.available, reserved)}
  end

  def select(search, best, pairs) do
    {key, _, _} = Fight.quality(best.encounter)
    pairs = Enum.filter(pairs, fn {_, choice} -> match?({^key, _, _}, Fight.quality(choice.encounter)) end)

    ranked =
      Enum.sort_by(
        pairs,
        fn {route, choice} ->
          {Fight.quality(choice.encounter), preference(search, route), -travel(choice.plan["allocated"])}
        end,
        :desc
      )

    winner =
      Enum.find(ranked, fn {route, choice} ->
        approved?(search, best, route, choice)
      end)

    alternative =
      Enum.find_value(ranked, fn {_, choice} ->
        if choice.budget.passive == best.budget.passive and
             Map.keys(choice.plan["allocated"]) -- Map.keys(best.plan["allocated"]) != [] do
          choice
        end
      end)

    {winner, alternative}
  end

  # Compare the same player priority vector, independent of the
  # automatically inferred weights used to find the initial tree.
  defp preference(search, route) do
    weights = search.combat.initial.draft.weights
    totals = Priorities.totals(search.profile, route)

    Enum.sum_by(weights, fn {key, _} -> Map.get(totals, key, 0) * Map.get(search.profile.factors, key, 0) end)
  end

  defp approved?(search, best, route, choice) do
    a = Fight.quality(best.encounter)
    b = Fight.quality(choice.encounter)
    weight = preference(search, route)
    current = preference(search, search.best)

    choice.budget.passive == best.budget.passive and
      Fight.preserves?(best.encounter, choice.encounter) and
      weight >= current and
      (b > a or
         (b == a and
            (weight > current or Priorities.rank(search.profile, route) < Priorities.rank(search.profile, search.best))))
  end

  def remember(search, trial) do
    {tested, pending} = Enum.split(search.combat.seeds, 4)

    seen =
      Enum.reduce(
        trial.routes,
        MapSet.union(search.combat.seen, MapSet.new(tested)),
        &MapSet.put(&2, &1.tree["allocated"])
      )

    %{search | combat: %{search.combat | seen: seen, seeds: pending}}
  end

  def describe(search, winner, alternative, previous) do
    initial = search.combat.initial

    cond do
      winner.plan["allocated"] != initial.plan["allocated"] -> comparison(search, initial, winner, :changed)
      previous != nil -> previous
      alternative != nil -> comparison(search, alternative, winner, :retained)
      true -> nil
    end
  end

  defp comparison(search, before, winner, kind) do
    left = before.plan["allocated"]
    right = winner.plan["allocated"]
    dropped = for {key, value} <- left, right[key] != value, do: key
    added = for {key, value} <- right, left[key] != value, do: key
    reassigned = Enum.count(added, &(left[&1] in ~w(str dex int) and right[&1] in ~w(str dex int)))

    %{
      kind: kind,
      points: length(added),
      reassigned: reassigned,
      before: summary(search.tree, before, dropped),
      after: summary(search.tree, winner, added)
    }
  end

  defp summary(tree, choice, keys) do
    fight = choice.encounter.fight
    nodes = choice.plan["allocated"]

    highlights =
      keys
      |> Enum.sort_by(fn key -> {tree.nodes[key]["isNotable"] != true, key} end)
      |> Enum.reject(&is_binary(nodes[&1]))

    Map.merge(Delivery.measure(fight), %{
      travel: travel(Map.take(nodes, keys)),
      highlights: highlights,
      defences: Map.put(fight.defences, :minimum_life, fight.normal.minimum_life),
      waits: fight.normal.waits,
      count: fight.normal.count,
      scenario: fight.scenario,
      mana: fight.pools.max_mana,
      recovery: fight.pools.mana_rate
    })
  end

  defp travel(nodes), do: Enum.count(nodes, fn {_, value} -> value in ~w(str dex int) end)
end
