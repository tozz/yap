defmodule Yap.Explore.WeaponSets.Specialize do
  @moduledoc """
  Price short paths independently for each set, then move common,
  independently reachable purchases into the shared pool. The largest paid
  branch counts against the level. Preserve existing set assignments.
  """
  alias Yap.Calculations
  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Branches, Chains, Objective, Priorities, Routes}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Explore.Routing
  alias Yap.Trees.Graph

  def connect(ctx, key) do
    pins = Map.put(ctx.goal.pins, key, true)
    with {:ok, _, route} <- start(ctx, pins), do: {:ok, route.tree}
  end

  defp start(ctx, pins, refit \\ false)
  defp start(%{deferred: true}, _, _), do: {:error, "Review the saved targets in Routes for this snapshot first."}

  defp start(ctx, pins, refit) do
    goal = %{ctx.goal | pins: pins, kind: :route, primary: :weighted}

    with {:ok, req} <- Routes.prepare(ctx.tree, ctx.ws.plan["class"], ctx.state, goal, :equipment),
         true <- is_map(req.retained),
         true <- req.retained == ctx.state["allocated"],
         {:ok, result} <- connect_pins(ctx, req, refit) do
      {:ok, req, result}
    else
      _ ->
        {:error,
         "These targets cannot connect within your point limits without changing existing purchases. Review Routes first."}
    end
  end

  defp connect_pins(ctx, req, refit) do
    case Routes.generate(ctx.tree, req, :keep) do
      {:ok, route} ->
        {:ok, route}

      _ when refit ->
        prices = profiles(ctx, req, ctx.combat)

        ctx
        |> seeds(req, ctx.state, prices, 6)
        |> Enum.drop(1)
        |> Enum.find_value(:error, fn candidate ->
          case Routes.generate(ctx.tree, %{req | retained: candidate["allocated"]}, :keep) do
            {:ok, route} -> {:ok, route}
            _ -> nil
          end
        end)

      failure ->
        failure
    end
  end

  defp profiles(ctx, req, results) do
    for id <- ctx.ids, into: %{} do
      combat = results[id]
      weights = priorities(combat, ctx.settings[id], ctx.goal)
      weighted = %{req | goal: %{req.goal | weights: weights}}
      profile = Priorities.prepare(ctx.tree, ctx.gear, weighted, id)
      profile = Priorities.for_set(profile, combat.report.blockers)
      {id, Branches.prepare(ctx.tree, weighted, profile)}
    end
  end

  # Apply a mandatory keystone and any equipment it enables *before*
  # valuing optional purchases. Its prohibitions apply to both branches.
  defp pinned(ctx, origin) do
    plan = Routing.project(ctx.ws, %{at: ctx.at, tree: origin}, :copy)

    for id <- ctx.ids, into: %{} do
      {:ok, input} = Calculations.prepare_saved(%{ctx.ws | plan: plan}, :current, id)
      {id, Context.build(input, Calculations.evaluate(input), plan["skills"] || [], ctx.gems, [])}
    end
  end

  @doc """
  Complete a freshly routed shared core using separate priorities for
  setup and payoff. Rejoin purchases reachable on both trees. Keep a
  split only when both branches beat the other's picks for their own job.
  """
  def pair(ws, tree, gear, goal, jobs) do
    limited = %{tree | limits: Objective.allowance(tree, goal)}
    ctx = %{ws: ws, ids: ~w(1 2), tree: tree, limited: limited}
    budget = Allocation.budget(limited, ws.plan["allocated"])
    state = Map.take(ws.plan, ["allocated", "ascendancy"])
    retained = %{goal | origin: :current}

    with true <- budget.set_limit > 0,
         {:ok, req} <- Routes.prepare(tree, ws.plan["class"], state, retained, :character),
         true <- req.retained == state["allocated"],
         {:ok, profiles} <- paired_profiles(ws, tree, gear, req, jobs) do
      plans =
        for candidate <- alternatives(ctx, req, state, profiles, budget.set_limit),
            valid?(ctx, candidate),
            specialized?(profiles, candidate["sets"]),
            do: {Enum.sum(gains(ctx, profiles, state, candidate)), candidate}

      case Enum.max_by(plans, &elem(&1, 0), fn -> nil end) do
        nil -> {:error, :specialization}
        {_, best} -> {:ok, Map.merge(ws.plan, best)}
      end
    else
      _ -> {:error, :specialization}
    end
  end

  # Verify the split on the final two trees, including their active
  # restrictions. Recheck this after each change to the shared core.
  def assess_pair(ws, tree, gear, goal, jobs) do
    plan = ws.plan
    state = Map.take(plan, ~w(allocated ascendancy))
    retained = %{goal | origin: :current}

    with {:ok, req} <- Routes.prepare(tree, plan["class"], state, retained, :character),
         {:ok, profiles} <- paired_profiles(ws, tree, gear, req, jobs),
         true <- specialized?(profiles, plan["sets"]) do
      measures =
        for {id, profile} <- profiles, into: %{} do
          branch = plan["sets"][id]
          totals = Priorities.totals(profile, branch) |> Map.take(profile.keys)
          {id, %{score: value(profile, Map.merge(state["allocated"], branch)), benefits: totals}}
        end

      {:ok, measures}
    else
      _ -> {:error, :specialization}
    end
  end

  defp specialized?(profiles, %{"1" => first, "2" => second} = sets)
       when map_size(sets) == 2 and map_size(first) > 0 and map_size(second) > 0 do
    value(profiles["1"], first) > value(profiles["1"], second) and
      value(profiles["2"], second) > value(profiles["2"], first)
  end

  defp specialized?(_, _), do: false

  defp paired_profiles(ws, tree, gear, req, jobs) do
    profiles =
      for id <- ~w(1 2),
          {:ok, input} <- [Calculations.prepare_saved(ws, :current, id)],
          into: %{} do
        report = Calculations.evaluate(input)
        weighted = %{req | goal: %{req.goal | weights: Map.fetch!(jobs, id)}}
        profile = Priorities.prepare(tree, gear, weighted, id) |> Priorities.for_set(report.blockers)
        profile = Branches.prepare(tree, weighted, profile)
        available = MapSet.filter(profile.available, &Allocation.eligible?(tree, &1, nil, :set))
        {id, %{profile | available: available}}
      end

    if map_size(profiles) == 2, do: {:ok, profiles}, else: {:error, :incompatible}
  end

  defp value(profile, branch), do: Priorities.benefit(profile, Map.keys(branch))

  def plan(ctx) do
    with {:ok, req, route} <- start(ctx, ctx.goal.pins, true) do
      amount = String.to_integer(ctx.settings["points"])
      origin = route.tree
      initial = ctx.state["allocated"]
      added = Map.drop(origin["allocated"], Map.keys(initial))
      refunded = map_size(Map.drop(initial, Map.keys(origin["allocated"])))
      combat = if origin["allocated"] == initial, do: ctx.combat, else: pinned(ctx, origin)
      profiles = profiles(ctx, req, combat)
      remaining = amount - Allocation.budget(ctx.limited, added).passive
      largest = Enum.max(Map.values(route.sets), fn -> 0 end)
      spare = route.budget.limit - route.budget.passive - largest
      refit = min(6 - refunded, max(0, remaining - spare))

      results =
        for seed <- seeds(ctx, req, origin, profiles, refit),
            candidate <- alternatives(ctx, req, seed, profiles, remaining),
            valid?(ctx, candidate),
            gains = gains(ctx, profiles, origin, candidate),
            Enum.all?(gains, &(&1 >= 0)) and Enum.any?(gains, &(&1 > 0)) do
          refunds = map_size(origin["allocated"]) - map_size(seed["allocated"])
          penalty = Map.get(ctx.goal.weights, :refunds, 0) * refunds * 60
          {Enum.sum(gains) - penalty, candidate}
        end

      results = Enum.filter(results, fn {gain, _} -> gain > 0 end)

      case {remaining, Enum.max_by(results, &elem(&1, 0), fn -> nil end)} do
        {n, _} when n < 0 ->
          {:error, "Connecting your pins needs #{amount - n} shared points. Increase Points to plan or adjust Routes."}

        {_, nil} when map_size(added) > 0 ->
          {:ok, origin}

        {_, nil} ->
          {:error, "No higher-scoring branch fits. Try different jobs or change the goals in Routes."}

        {_, {_, tree}} ->
          {:ok, tree}
      end
    end
  end

  defp priorities(ctx, job, goal) do
    base =
      case goal.primary do
        :life -> %{life_percent: 10}
        :armour -> %{armour_percent: 10}
        :evasion -> %{evasion_percent: 10}
        :shield -> %{shield_percent: 10}
        viper when viper in [:viper_opening, :viper_limit] -> %{poison: 10}
        _ -> %{}
      end

    preferences = Map.merge(base, Map.delete(goal.weights, :refunds))
    suited = role(ctx, job)
    valid = Enum.map(Objective.available_priorities(goal.ascendancy), &elem(&1, 0))
    preferences |> Map.merge(suited, fn _, x, y -> max(x, y) end) |> Map.take(valid)
  end

  defp role(_, "goals"), do: %{}
  defp role(_, "defence"), do: %{life_percent: 10, evasion_percent: 6, shield_percent: 6, armour_percent: 6}
  defp role(_, "setup"), do: %{skill_speed: 9, skill_duration: 8, movement_speed: 6, reservation: 4}

  defp role(ctx, job) do
    common =
      cond do
        ctx.cost.companions != [] -> %{companion_damage: 8, companion_life: 6, minion_damage: 5}
        Chains.identify(ctx.input) -> %{decay: 10, attack_speed: 8}
        ctx.sources["BlazingVortexPlayer"] -> %{fire_damage: 10, projectile_damage: 8}
        ctx.skills["ViperStrikePlayer"] && ctx.report.poison.status == :available -> %{poison: 9, faster: 6}
        true -> %{skill_speed: 5}
      end

    case job do
      "packs" -> Map.merge(common, %{movement_speed: 10, area_of_effect: 7})
      "boss" when ctx.cost.companions != [] -> Map.merge(common, %{life_percent: 5, companion_damage: 10})
      "boss" -> Map.merge(common, %{hit_rare_unique: 8, hit_unique: 8, life_percent: 4})
    end
  end

  # Consider a handful of safe unpinned endpoints when the build is full.
  # Attribute choices, keystones, granted skills and special sockets remain
  # shared. Every intermediate allocation must still be connected.
  defp seeds(_, _, origin, _, 0), do: [origin]

  defp seeds(ctx, req, origin, profiles, count) do
    candidates =
      for {key, true} <- origin["allocated"],
          is_map_key(ctx.state["allocated"], key),
          not is_map_key(req.required, key),
          Allocation.eligible?(ctx.tree, key, nil, :set),
          ctx.tree.nodes[key]["isFree"] != true,
          entry = ctx.combat["1"].input.passives[key],
          entry.source != nil and is_nil(entry.source["granted_skill"]),
          Enum.all?(profiles, fn {_, p} ->
            not is_map_key(p.attributes, key) and not is_map_key(p.modifiers, key)
          end) do
        {Enum.sum_by(profiles, fn {_, p} -> Map.get(p.scores, key, 0) end), key}
      end

    candidates
    |> Enum.sort()
    |> Enum.reduce_while([origin], fn {_, key}, [tree | _] = acc ->
      next = Map.update!(tree, "allocated", &Map.delete(&1, key))

      cond do
        length(acc) > count -> {:halt, acc}
        valid?(ctx, next) -> {:cont, [next | acc]}
        true -> {:cont, acc}
      end
    end)
    |> Enum.reverse()
  end

  defp valid?(ctx, plan), do: Allocation.valid?(ctx.limited, ctx.tree.classes[ctx.ws.plan["class"]], plan)

  # Ordinary points can be spent even without a single weapon point.
  # Compare fully shared and split plans against individual set branches.
  defp alternatives(_, _, _, _, amount) when amount <= 0, do: []

  defp alternatives(ctx, req, seed, profiles, amount) do
    combined =
      Enum.reduce(Map.values(profiles), fn p, acc ->
        %{acc | scores: Map.merge(p.scores, acc.scores, fn _, a, b -> a + b end)}
      end)

    budget = Allocation.budget(ctx.limited, seed["allocated"])
    largest = Enum.max(for(id <- ctx.ids, do: Allocation.set_cost(ctx.tree, seed["sets"][id] || %{})))
    ceiling = min(amount, budget.limit - budget.passive - largest)

    for count <- Enum.uniq([0, div(ceiling, 2), ceiling]) do
      shared = grow(ctx.tree, req, combined, seed["allocated"], count)
      paid = map_size(shared) - map_size(seed["allocated"])
      extend(ctx, req, %{seed | "allocated" => shared}, profiles, amount - paid)
    end
    |> Enum.uniq()
  end

  defp extend(ctx, req, state, profiles, amount) do
    budget = Allocation.budget(ctx.limited, state["allocated"])

    new =
      for id <- ctx.ids do
        branch = state["sets"][id] || %{}
        room = min(amount, budget.set_limit - Allocation.set_cost(ctx.tree, branch))
        base = Map.merge(state["allocated"], branch)
        additions = grow(ctx.tree, req, profiles[id], base, room) |> Map.drop(Map.keys(base))
        {id, additions}
      end

    common =
      Enum.reduce(new, elem(hd(new), 1), fn {_, added}, acc ->
        Map.filter(acc, fn {key, value} -> added[key] == value end)
      end)

    connected = Graph.reachable(ctx.tree.links, req.roots, Map.merge(state["allocated"], common))
    shared = Map.take(common, MapSet.to_list(connected))

    branches =
      for {id, added} <- new,
          branch = Map.merge(state["sets"][id] || %{}, Map.drop(added, Map.keys(shared))),
          map_size(branch) > 0,
          into: %{},
          do: {id, branch}

    state = Map.update!(state, "allocated", &Map.merge(&1, shared))
    if map_size(branches) > 0, do: Map.put(state, "sets", branches), else: Map.delete(state, "sets")
  end

  defp grow(_, _, _, nodes, room) when room <= 0, do: nodes

  defp grow(tree, req, profile, nodes, room) do
    case Branches.options(tree, req, profile, nodes, room, 5) do
      [] ->
        nodes

      [best | _] ->
        next = Routes.purchases(tree, req, nodes, best.path)
        grow(tree, req, profile, next, room - best.cost)
    end
  end

  defp gains(ctx, profiles, before, plan) do
    for id <- ctx.ids do
      scores = profiles[id].scores

      value = fn state ->
        nodes = Map.merge(state["allocated"], state["sets"][id] || %{})
        Enum.sum_by(nodes, fn {key, _} -> Map.get(scores, key, 0) end)
      end

      value.(plan) - value.(before)
    end
  end

  def changes(ctx, plan, combat) do
    for id <- ["shared" | ctx.ids],
        before = group(ctx.state, id),
        current = group(plan, id),
        key <- Enum.sort(Enum.uniq(Map.keys(before) ++ Map.keys(current))),
        before[key] != current[key] do
      # Use the same class and Ascendancy overrides as the priced version
      # of the node, including removals and moves between sets.
      set = if id == "shared", do: "1", else: id
      side = if current[key], do: combat, else: ctx.combat
      entry = side[set].input.passives[key]
      %{group: id, key: key, name: entry.name, before: before[key], after: current[key]}
    end
  end

  defp group(state, "shared"), do: state["allocated"]
  defp group(state, set), do: state["sets"][set] || %{}
end
