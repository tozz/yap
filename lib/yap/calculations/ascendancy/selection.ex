defmodule Yap.Calculations.Ascendancy.Selection do
  @moduledoc """
  Choose a connected group before pricing the ordinary tree. The seed
  contains existing and mandatory purchases. Optional branches can use
  reviewed connectors and explicit, checked variants. All
  states are small (at most eight paid points in the reviewed exports).
  """

  alias Yap.Calculations.{Passives, Routes}
  alias Yap.Calculations.Ascendancy.{Bonuses, Effects}

  def supported?(%{goal: %{kind: :tree, ascendancy: branch}, fit_only: false, limits: limits}) do
    is_binary(branch) and limits["ascendancy"] in 1..8
  end

  def supported?(_), do: false

  def entries(tree, request, gear) do
    pool = Routes.purchases(tree, request, %{}, request.asc)
    {entries, _} = Passives.resolve(tree, gear, tree.classes[request.class], request.goal.ascendancy, pool)
    entries
  end

  # Determine benefits before route search. Do not turn optional
  # preferences into required pins. The keep and refund paths can have
  # different restrictions, for example Resolute Technique.
  def plan(tree, request, input, scenario, entries) do
    inputs = List.wrap(input)

    if supported?(request) and inputs != [] and Enum.all?(inputs, &Yap.Calculations.Character.supported?/1) do
      # Discover paths from the installed graph, including new sockets
      # with reviewed effects. A negative step or an unrecognised line
      # cannot silently become the cost of reaching a good notable.
      bonuses = Bonuses.additional(tree, request, entries)

      required = request.required
      optional = Map.drop(request.retained || %{}, Map.keys(required))
      # Only manual keystones can change the activation conditions
      # between retained and fresh ordinary paths.
      retained = Map.filter(optional, fn {key, _} -> tree.nodes[key]["isKeystone"] == true end)
      {choices, blocked} = reviewed(tree, request, inputs, scenario, entries, required)

      {kept, kept_blocked} =
        if map_size(retained) > 0 do
          reviewed(tree, request, inputs, scenario, entries, Map.merge(required, retained))
        else
          {choices, blocked}
        end

      selection = %{
        kept: kept,
        retained: Map.keys(retained),
        fresh: choices,
        bonuses: bonuses,
        blocked: blocked,
        kept_blocked: kept_blocked
      }

      Map.put(request, :selection, selection)
    else
      request
    end
  end

  # Require every condition on one side of the swap. One notable can
  # help both sets but only earns its strongest rank once.
  defp reviewed(tree, request, inputs, scenario, entries, required) do
    inputs
    |> Enum.map(&Effects.reviewed(tree, request, &1, scenario, entries, required))
    |> Enum.reduce(fn {choices, blocked}, {acc, common} ->
      merged = Map.merge(acc, choices, fn _, a, b -> if a.rank >= b.rank, do: a, else: b end)
      {merged, Map.intersect(common, blocked)}
    end)
  end

  defp purchases(request, choices, keys) do
    for key <- keys, into: %{} do
      {key, request.required[key] || request.state["allocated"][key] || choices[key][:value] || true}
    end
  end

  defp seed(tree, request, choices, nodes) do
    held = Map.take(nodes, request.asc ++ request.asc_choices)

    for {key, _} <- choices,
        tree.nodes[key]["isFree"] == true,
        key in (tree.links[request.branch] || []),
        Routes.unlocked?(tree, held, key),
        into: held,
        do: {key, true}
  end

  # Every state at the same depth costs the same number of paid points.
  # Score the deepest reachable layer. A connector with no direct benefit
  # (including a free entry) must not hide a valuable descendant.
  def spend(tree, %{selection: _} = request, profile, nodes) do
    hd(allocations(tree, request, profile, nodes, 1))
  end

  def spend(_, _, _, nodes), do: nodes

  defp allocations(tree, %{selection: selection} = request, profile, nodes, limit) do
    choices = choices(selection, nodes)
    seed = seed(tree, request, choices, nodes)
    room = request.limits["ascendancy"] - Yap.Builds.Allocation.set_cost(tree, seed)

    if room > 0 do
      active = Yap.Calculations.Priorities.active(profile, nodes)
      # Some gear becomes usable only after travel attributes are bought.
      # Avoid spending a spare point on a stat that gear will disable on
      # every relevant set. The final equipment check still scores the tree.
      anticipated = if retained?(selection, nodes), do: selection.kept_blocked, else: selection.blocked
      bonuses = Bonuses.values(selection.bonuses, active.ascendancies, Map.merge(anticipated, active.blocked))
      eligible = purchases(request, choices, Map.keys(bonuses) ++ Map.keys(choices))

      rank = fn plan ->
        keys = Map.keys(plan)
        # A refund credit alone cannot displace the only requested bonus.
        weighted =
          for key <- keys,
              is_map_key(active.effects, key) or Map.get(active.prices, key, 0) > 0,
              reduce: 0 do
            sum -> sum + Map.get(active.scores, key, 0)
          end

        benefit = score(choices, plan)
        # A conditional trigger beats a disabled leaf. Keep disabled
        # connectors available to reach a useful effect farther along.
        useful = Enum.sum_by(keys, &Map.get(bonuses, &1, 0))
        blocked = Enum.count(keys, &(bonuses[&1] == 0))

        if request.purpose == :character do
          {-benefit, -weighted, -useful, blocked, Enum.sort(keys)}
        else
          {-weighted, -benefit, -useful, blocked, Enum.sort(keys)}
        end
      end

      options = search(tree, request, eligible, [seed], room)
      ranked = if limit == 1, do: [Enum.min_by(options, rank)], else: Enum.take(Enum.sort_by(options, rank), limit)
      for selected <- ranked, do: if(selected == seed, do: nodes, else: Map.merge(nodes, selected))
    else
      [nodes]
    end
  end

  # Re-open optional Ascendancy purchases against the fitted character.
  # Keep the player's pins and their connectors. Enumerate only reviewed
  # choices at the maximum reachable depth, even for early characters.
  def alternatives(tree, %{selection: _} = request, profile, nodes, limit) do
    with {:ok, %{tree: %{"allocated" => required}}} <- Routes.generate(tree, request, :fresh) do
      original = Map.drop(nodes, request.asc ++ request.asc_choices)
      seed = Map.merge(original, Map.take(required, request.asc ++ request.asc_choices))

      allocations(tree, request, profile, seed, limit + 1)
      |> Enum.reject(&(&1 == nodes))
      |> Enum.take(limit)
    else
      _ -> []
    end
  end

  def alternatives(_, _, _, _, _), do: []

  # Direct, reviewed point grants can fund the last required ordinary
  # purchase before a route is eligible for the completion search.
  def grants(tree, %{selection: selection} = request, nodes) do
    for key <- Map.keys(selection.bonuses),
        tree.nodes[key]["grantedPassivePoints"] == 1,
        not is_map_key(nodes, key),
        Enum.any?(tree.links[key], &(&1 == request.branch or is_map_key(nodes, &1))),
        Routes.unlocked?(tree, nodes, key),
        do: Map.put(nodes, key, true)
  end

  def grants(_, _, _), do: []

  # Include the exact proposed variant when pricing an optional socket.
  # A manually picked value in the candidate always takes precedence.
  def variants(%{selection: selection}, candidate) do
    for {key, %{value: value}} <- selection.fresh,
        is_binary(value),
        not is_map_key(candidate, key),
        into: candidate,
        do: {key, value}
  end

  def variants(_, candidate), do: candidate

  defp choices(selection, nodes) do
    if retained?(selection, nodes), do: selection.kept, else: selection.fresh
  end

  defp retained?(selection, nodes), do: Enum.any?(selection.retained, &is_map_key(nodes, &1))

  defp search(_, _, _, current, 0), do: current

  defp search(tree, request, eligible, current, room) do
    next =
      for nodes <- current,
          root <- [request.branch | Map.keys(nodes)],
          key <- tree.links[root] || [],
          value = eligible[key],
          not is_map_key(nodes, key),
          Routes.unlocked?(tree, nodes, key),
          uniq: true,
          do: Map.put(nodes, key, value)

    case next do
      [] -> current
      _ -> search(tree, request, eligible, next, room - 1)
    end
  end

  defp score(choices, nodes) do
    Enum.sum_by(choices, fn {key, benefit} -> if is_map_key(nodes, key), do: benefit.rank, else: 0 end)
  end

  # A temporary Strength purchase can help fit an early weapon. When the
  # completed trees fit equally well, keep the same branch preferences
  # used during generation before breaking ties with ordinary stats.
  def prefer_branches(ranked, %{purpose: :character, selection: selection, target: nil}) do
    Enum.sort_by(
      ranked,
      fn route ->
        nodes = route.tree["allocated"]
        {route.budget.ascendancy, score(choices(selection, nodes), nodes)}
      end,
      :desc
    )
  end

  def prefer_branches(ranked, _), do: ranked

  def explain(%{selection: selection}, nodes) do
    selection
    |> choices(nodes)
    |> Map.take(Map.keys(nodes))
    |> Map.values()
    |> Enum.sort_by(&{-&1.rank, &1.key})
  end

  def explain(_, _), do: []
end
