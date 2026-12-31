defmodule Yap.Explore.CharacterPlan.Refit do
  @moduledoc """
  Reopen a working character after its first passive passes. Try whole
  socket groups, complementary skills, alternative hands and connected
  Ascendancy branches. A pair can qualify even if neither change would
  have won on its own. Reprice the passive tree for the best contenders.

  Keep the original direction, explicit priorities and replay conditions.
  Changes are proposals. CharacterPlan reconstructs the loadout and
  proves each proposal, including both halves of a weapon swap, before
  it can participate in the comparison.
  """
  alias Yap.Calculations.{Fight, Priorities}
  alias Yap.Calculations.Fight.Delivery
  alias Yap.Explore.CharacterPlan.{Composition, Directions, Loadout, PassiveReview, Swaps}
  alias Yap.Explore.Routing

  # Compare duplicate owned items before pricing the tree. Reopen the
  # complete setup after the first local exchanges and deeper cuts.
  @rounds [0, 4, 20, 60]
  @links 16
  @arms 5
  @branches 6
  @pairs 12

  def first_wave(%{owned: owned}, %{equipment: equipment} = choice) do
    duplicates = Enum.any?(equipment.ids, fn {_, id} -> match?([_, _ | _], owned[id]) end)
    if duplicates or early_links?(choice.encounter), do: 0, else: 1
  end

  def first_wave(_, _), do: 1

  def due?(round, wave, choice) do
    case Enum.at(@rounds, wave) do
      nil -> false
      step -> round >= step and eligible?(choice.encounter)
    end
  end

  # A fully pinned tree can exhaust its passive moves before the
  # next equipment or support comparison. Keep both schedules alive.
  def next_round(round, wave, choice, passive_round) do
    case Enum.at(@rounds, wave) do
      nil ->
        passive_round

      step when is_integer(passive_round) and passive_round <= step ->
        passive_round

      step ->
        if eligible?(choice.encounter) do
          max(round + 1, step)
        else
          passive_round
        end
    end
  end

  defp eligible?(encounter), do: not is_nil(Fight.quality(encounter)) or blocked?(encounter)

  # A failed opener is a known inability to act. It is worth trying
  # cheaper sockets even though no attack has landed to measure yet.
  defp blocked?(%{fight: fight}), do: Delivery.blocked?(fight)

  defp blocked?(_), do: false

  # Resolve interruptions before changing gear or branches. A cheaper
  # support can keep the player attacking independently of a better
  # link, even when the opener already succeeds.
  defp early_links?(%{fight: %{metric: type, other: %{}} = fight}) when type in [:attack, :linked] do
    Enum.any?(Delivery.runs(fight), &is_binary(&1[:stopped]))
  end

  defp early_links?(_), do: false

  def run(ctx, pool, steps, best, search, wave) do
    proposals = trials(ctx, pool, best, wave)

    fitted =
      for trial <- proposals,
          {:ok, choice} <- [steps[:refit].(best, trial)],
          compatible?(best, choice),
          do: choice

    # A more expensive support may need a cost cluster. A new weapon
    # can change which damage type is worth scaling. Give close runners
    # a chance to change the tree before deciding the whole package.
    ranked =
      fitted
      |> Enum.uniq_by(&signature/1)
      |> Enum.sort_by(&performance/1, :desc)

    contenders =
      ranked
      |> Enum.filter(&Fight.preserves?(best.encounter, &1.encounter))
      |> Enum.take(2)
      |> Kernel.++(Enum.take(ranked, 1))
      |> Enum.uniq()
      |> Enum.flat_map(&reprice(&1, steps[:refine]))

    options = Enum.sort_by(ranked ++ contenders, &performance/1, :desc)
    # Try to fund the original opener first. Only set an optional
    # curse aside if no comparable setup can pay for it.
    {kept, changed} = Enum.split_with(options, &(&1.encounter.fight.setup == best.encounter.fight.setup))
    winner = Enum.find(kept ++ changed, &approved?(best, &1, search))

    branch = fn choice ->
      for {id, value} <- choice.plan["allocated"], ctx.tree.nodes[id]["ascendancyId"], into: %{}, do: {id, value}
    end

    first = branch.(best)

    stats = %{
      tried: length(proposals),
      replayed: length(fitted),
      repriced: length(contenders),
      gear: Enum.count(fitted, &different_gear?(best, &1)),
      skills: Enum.count(fitted, &(actions(&1) != actions(best))),
      supports: Enum.count(fitted, &changed_links?(best, &1)),
      ascendancies: Enum.count(fitted, &(branch.(&1) != first)),
      pairs: Enum.count(fitted, &(changes(best, &1, branch.(&1) != first) >= 2))
    }

    {stats, winner}
  end

  defp actions(choice) do
    for row <- choice.plan["skills"] || [], into: %{}, do: {row["id"], row["set"]}
  end

  defp changed_links?(a, b) do
    links = Map.new(a.plan["skills"] || [], &{&1["id"], &1["supports"]})

    Enum.any?(b.plan["skills"] || [], fn row ->
      Map.has_key?(links, row["id"]) and row["supports"] != links[row["id"]]
    end)
  end

  defp different_gear?(a, b) do
    a.equipment.ids != b.equipment.ids or a.equipment.copies != b.equipment.copies
  end

  # Count two independently changed socket groups as a pair even if
  # all equipment and connected branches stayed the same.
  defp changes(best, choice, changed_branch?) do
    setup = Map.new(best.plan["skills"] || [], &{&1["id"], &1})

    adjusted =
      Enum.count(choice.plan["skills"] || [], &(&1 != setup[&1["id"]])) +
        length(Map.keys(setup) -- Map.keys(actions(choice)))

    items = if different_gear?(best, choice), do: 1, else: 0
    branch = if changed_branch?, do: 1, else: 0
    adjusted + items + branch
  end

  # Keep a compact explanation in the job. A later passive refinement
  # must update both displayed replays to match the final preview.
  def describe(first, current) do
    %{
      before: summary(first, current),
      after: summary(current, first),
      scenario: first.encounter.fight.scenario,
      label: first.encounter.fight.label,
      partial: partial?(first) or partial?(current)
    }
  end

  defp partial?(choice), do: match?(%{partial: true}, Delivery.measure(choice.encounter.fight))

  # The comparison key establishes eligibility. A larger key does
  # not mean the build dealt more damage.
  defp performance(choice) do
    {_, reliability, scores} = Fight.quality(choice.encounter)
    {reliability, scores}
  end

  defp summary(choice, other) do
    fight = choice.encounter.fight
    restored = blocked?(choice.encounter) or blocked?(other.encounter)
    rows = Map.new(other.plan["skills"] || [], &{&1["id"], &1["supports"]})

    sockets =
      for row <- choice.plan["skills"] || [],
          skill = row["id"],
          changes = row["supports"] -- (rows[skill] || []),
          changes != [] or not is_map_key(rows, skill),
          do: {skill, changes}

    items =
      for {slot, item} <- Enum.sort(choice.equipment.ids),
          copy = Map.get(choice.equipment.copies, slot, :target),
          item != other.equipment.ids[slot] or copy != Map.get(other.equipment.copies, slot, :target),
          do: {slot, item, copy}

    branches =
      for %{key: key} <- choice.branches,
          value = choice.plan["allocated"][key],
          value != other.plan["allocated"][key],
          do: {key, value}

    runs =
      for {run, comparison} <- Enum.zip(Delivery.runs(fight), Delivery.runs(other.encounter.fight)) do
        case {Delivery.subtotal(run), Delivery.subtotal(comparison)} do
          {%{total: total}, %{}} when not restored -> {:damage, total}
          _ -> {:actions, run.count, run.uptime_ms}
        end
      end

    %{
      sockets: sockets,
      items: items,
      branches: branches,
      runs: runs,
      points: map_size(Map.drop(choice.plan["allocated"], Map.keys(other.plan["allocated"]))),
      setup: fight.setup,
      count: fight.normal.count,
      waits: fight.normal.waits,
      attacks: fight.normal[:attacks],
      sets: choice.plan["sets"] != other.plan["sets"]
    }
  end

  defp signature(choice) do
    {choice.equipment.ids, choice.equipment.copies, Map.take(choice.plan, ~w(skills allocated sets))}
  end

  defp reprice(choice, prepare) do
    with {:ok, %{combat: _} = search, verify} <- prepare.(choice) do
      trial = Routing.challenge(search, 0)

      pairs =
        for route <- trial.routes,
            {:ok, checked} <- [verify.(route)],
            compatible?(choice, checked),
            do: {route, checked}

      case PassiveReview.select(search, choice, pairs) do
        {{_, replacement}, _} -> [replacement]
        _ -> []
      end
    else
      _ -> []
    end
  end

  defp compatible?(best, choice) do
    # Rerouting an Ascendancy can move an unpinned notable. Preserve
    # confirmed granted skills and keep at least as many proven effects.
    confirmed = Enum.filter(best.branches, & &1.verified)
    verified = Enum.filter(choice.branches, & &1.verified)

    comparable?(best.encounter, choice.encounter) and
      choice.budget.ascendancy >= best.budget.ascendancy and choice.budget.passive == best.budget.passive and
      choice.optional == best.optional and is_nil(best.swap) == is_nil(choice.swap) and
      keeps_extras?(best, choice.direction) and
      length(verified) >= length(confirmed) and
      Enum.all?(confirmed, fn branch ->
        is_nil(branch[:grant]) or Enum.any?(verified, &(&1.key == branch.key and &1.grant == branch.grant))
      end) and
      Swaps.preserves?(best, choice) and preserves_warnings?(best, choice)
  end

  defp keeps_extras?(best, direction) do
    case Composition.extra(best.direction) -- Composition.extra(direction) do
      [] ->
        true

      [one] ->
        # Only the optional curse that actually failed may be set aside.
        # Core skills, grants and every other utility stay in place.
        fight = best.encounter.fight

        blocked?(best.encounter) and fight.setup_key == one and one not in best.draft.skills and
          Enum.all?(Delivery.runs(fight), &is_nil(&1.opening))

      _ ->
        false
    end
  end

  defp comparable?(best, candidate) do
    case {Fight.quality(best), Fight.quality(candidate)} do
      {{key, _, _}, {key, _, _}} ->
        true

      {nil, {_, _, _}} ->
        Delivery.restored?(best.fight, candidate.fight)

      _ ->
        false
    end
  end

  def preserves_warnings?(best, choice) do
    length(choice.payments) <= length(best.payments) and
      Enum.all?(choice.warnings -- choice.payments, &(&1 in best.warnings))
  end

  defp approved?(best, candidate, search) do
    signature(best) != signature(candidate) and compatible?(best, candidate) and
      Fight.preserves?(best.encounter, candidate.encounter) and
      delivered_more?(best, candidate) and
      score(search, best) <= score(search, candidate)
  end

  # A tie in output broken only by spending less time waiting does not
  # justify changing the skills or equipment a player would need.
  defp delivered_more?(best, candidate) do
    before = best.encounter.fight
    next = candidate.encounter.fight

    # A linked replay prices the Squire's Fire separately. With the
    # very same player attack, another paid use also counts as a gain.
    same_attack =
      before.metric == :linked and not different_gear?(best, candidate) and
        player_action(best) == player_action(candidate)

    Enum.any?(Enum.zip(Delivery.runs(before), Delivery.runs(next)), fn {a, b} ->
      (same_attack and b.attacks > a.attacks) or
        case {Delivery.subtotal(a), Delivery.subtotal(b)} do
          {%{total: left}, %{total: right}} -> right > left + 0.0001
          {nil, _} -> b.count > a.count or b.uptime_ms > a.uptime_ms
          _ -> false
        end
    end)
  end

  defp player_action(choice) do
    {_, skills, :linked, _, _, _} = choice.encounter.fight.key
    lead = List.first(skills)
    Enum.find(choice.plan["skills"] || [], &(&1["id"] == lead))
  end

  defp score(search, choice) do
    totals = Priorities.totals(search.profile, choice.plan["allocated"])

    Enum.sum_by(choice.draft.weights, fn {key, _} ->
      Map.get(totals, key, 0) * Map.get(search.profile.factors, key, 0)
    end)
  end

  # Otherwise the first few passive passes can specialise for a slightly
  # larger displayed roll before testing how another element performs.
  defp trials(ctx, _, best, 0) do
    dir = Composition.proposal(best.direction)

    copies =
      for kit <- options(ctx, dir),
          kit.ids == best.equipment.ids,
          kit.copies != best.equipment.copies,
          do: kit

    if early_links?(best.encounter) do
      home = trial(dir, best.equipment)
      links = supports(ctx, best, dir, 0)
      sockets = for change <- links, do: link(home, change)
      actions = actions(ctx, dir, best)
      Enum.uniq(copies ++ sockets ++ actions ++ combine(home, links, copies, [], actions, 0))
    else
      copies
    end
  end

  defp trials(ctx, pool, best, index) do
    wave = index - 1
    dir = Composition.proposal(best.direction)
    home = trial(dir, best.equipment)
    links = supports(ctx, best, dir, wave)
    equipment = equipment(ctx, pool, dir, best, wave)
    branches = branches(ctx, best, home, wave)

    sockets = for change <- links, do: link(home, change)
    actions = actions(ctx, dir, best)
    mixed = combine(home, links, equipment, branches, actions, wave)

    (sockets ++ actions ++ equipment ++ branches ++ mixed)
    |> Enum.uniq()
    |> Enum.reject(&(&1 == home))
  end

  defp trial(dir, gear) do
    %{direction: dir, ids: gear.ids, copies: gear.copies, allocated: nil, rebuild: false}
  end

  defp supports(ctx, best, dir, wave) do
    groups = Directions.support_groups(ctx, best)

    alternatives =
      for row <- best.plan["skills"] || [], key = row["id"] do
        defaults = if is_map_key(dir[:refit] || %{}, key), do: [nil], else: []
        changes = List.delete(Map.get(groups, key, []), row["supports"])
        for group <- defaults ++ changes, do: {key, group}
      end

    # Include the lead on every pass. Interleave the other hosts so the
    # first support-heavy skill cannot consume all available trials.
    alternatives |> interleave() |> window(wave, @links)
  end

  defp interleave(groups) do
    groups
    |> Enum.flat_map(&Enum.with_index/1)
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end

  defp window([], _, _), do: []

  defp window(list, wave, size) do
    {left, right} = Enum.split(list, rem(wave * size, length(list)))
    Enum.take(right ++ left, size)
  end

  defp link(trial, {key, group}) do
    dir = trial.direction
    held = dir[:refit] || %{}
    links = if group, do: Map.put(held, key, group), else: Map.delete(held, key)
    dir = if map_size(links) > 0, do: Map.put(dir, :refit, links), else: Map.delete(dir, :refit)
    %{trial | direction: dir}
  end

  defp actions(ctx, dir, best) do
    primary = Map.delete(dir, :refit)

    for proposal <- Composition.variants(ctx, Composition.base(dir)),
        proposal != primary,
        not Composition.minimal?(proposal),
        proposal[:composition][:grant] == primary[:composition][:grant],
        keeps_extras?(best, proposal),
        do: trial(proposal, best.equipment)
  end

  defp equipment(ctx, pool, dir, best, wave) do
    base = Composition.base(dir)
    # Vary providers within the same request. Never switch to a different
    # lead, archetype or set arrangement to inflate a comparison.
    identity = ~w(branch skills mechanic sequence pair grant swap)a
    family = Map.take(base, identity)

    others =
      pool
      |> Stream.filter(&(Map.take(&1, identity) == family))
      |> Stream.flat_map(&Directions.variants(ctx, &1))
      |> Stream.reject(&(&1 == base))
      |> Stream.uniq()
      |> Stream.take(12)
      |> Stream.map(&hd(Composition.variants(ctx, &1)))
      |> Enum.to_list()

    siblings = for proposal <- window(others, wave, @arms), do: options(ctx, proposal)
    local = options(ctx, dir)

    [local | siblings]
    |> interleave()
    |> Enum.reject(&(&1.ids == best.equipment.ids and &1.copies == best.equipment.copies))
    |> Enum.uniq_by(&{&1.ids, &1.copies})
    |> window(wave, @arms)
  end

  defp options(ctx, dir) do
    with {:ok, setup} <- Directions.setup(ctx, dir),
         {:ok, choices} <- Loadout.options(ctx, setup) do
      for gear <- choices, do: %{trial(dir, gear) | rebuild: true}
    else
      _ -> []
    end
  end

  defp branches(ctx, best, home, wave) do
    ws = Loadout.workspace(ctx, best.plan, best.equipment)
    candidates = Routing.ascendancies(ws, ctx.tree, best.goal, ctx.draft.scenario, @branches * (wave + 1))
    for nodes <- window(candidates, wave, @branches), do: %{home | allocated: nodes}
  end

  defp combine(home, links, equipment, branches, actions, wave) do
    with_links = fn options -> for option <- options, change <- links, do: link(option, change) end

    both =
      for {a, _} = one <- links, {b, _} = two <- links, a < b do
        home |> link(one) |> link(two)
      end

    together = for kit <- equipment, branch <- branches, do: %{kit | allocated: branch.allocated}

    [with_links.(equipment), with_links.(branches), both, together, with_links.(actions)]
    |> interleave()
    |> window(wave, @pairs)
  end
end
