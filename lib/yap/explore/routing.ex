defmodule Yap.Explore.Routing do
  @moduledoc """
  Turn route constraints into distinct, checked proposals. A proposal only
  belongs to the build revision and equipment version that produced it.
  """
  alias Yap.{Calculations, Explore, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Difference, Passives, Routes}

  @tree ~w(allocated ascendancy sets)
  @snapshot @tree ++ ~w(skills gear)
  @derive {Inspect, only: [:mode, :at, :budget]}
  defstruct [:source, :at, :mode, :tree, :budget, :sets, :delta, :changes]

  def source(ws), do: {ws.owner, ws.plan["id"], ws.plan["sequence"], ws.revision, ws.version}

  # Use one search on this server with at most two supervised workers.
  # A second tab gets a retryable result instead of an unbounded queue.
  def run(ws, at, goal) do
    case :global.trans({__MODULE__, self()}, fn -> search(ws, at, goal) end, [node()], 0) do
      :aborted -> {:error, :busy}
      result -> result
    end
  end

  defp search(ws, at, goal) do
    with %{} = state <- Explore.snapshot(ws, at),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
         {:ok, request} <- Routes.prepare(tree, ws.plan["class"], state, goal) do
      modes = Routes.modes(request)
      results = Calculations.compare(modes, &Routes.generate(tree, request, &1))

      # There are at most three proposals. A more expensive path can be
      # the only one with the attributes to keep an item or a skill active.
      # Collapse identical trees, never infer dominance from cost alone.
      distinct =
        Enum.zip(modes, results)
        |> Enum.uniq_by(fn
          {_, {:ok, {:ok, route}}} -> route.tree
          {mode, _} -> mode
        end)
        |> Enum.map(fn
          {mode, {:ok, {:ok, route}}} -> {mode, check(ws, at, tree, route)}
          {mode, {:ok, error}} -> {mode, error}
          {mode, error} -> {mode, error}
        end)

      case for({_, {:ok, proposal}} <- distinct, do: proposal) do
        [] ->
          {_, error} = List.last(distinct)
          error

        routes ->
          skipped = for {mode, {:error, reason}} <- distinct, do: {mode, reason}
          {:ok, %{routes: routes, skipped: skipped}}
      end
    else
      nil -> {:error, :invalid}
      error -> error
    end
  end

  defp check(ws, at, tree, route) do
    proposal = struct!(__MODULE__, Map.merge(route, %{source: source(ws), at: at}))
    projected = project(ws.plan, proposal, :copy)
    compare(ws, at, tree, proposal, projected)
  end

  # A copy starts with the selected snapshot's skills and Gear. Replacement
  # keeps the live guide, which can have different third-set dependencies.
  def replacement(ws, %__MODULE__{} = proposal) do
    with true <- proposal.source == source(ws),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]) do
      compare(ws, :current, tree, proposal, project(ws.plan, proposal, :replace))
    else
      _ -> {:error, :stale}
    end
  end

  defp compare(ws, at, tree, proposal, plan) do
    with {:ok, _} <- Plan.validate(tree, plan),
         {:ok, changes} <- differences(ws, at, %{ws | plan: plan}) do
      delta = delta(tree, Explore.snapshot(ws, at), plan)
      {:ok, %{proposal | delta: delta, changes: changes}}
    else
      _ -> {:error, :incompatible}
    end
  end

  defp differences(before, at, next) do
    old_sets = Explore.sets(before, at)
    new_sets = Explore.sets(next, :current)

    Enum.reduce_while(Enum.uniq(old_sets ++ new_sets), {:ok, %{}}, fn set, {:ok, changes} ->
      if set in new_sets do
        with {:ok, old} <- report(before, at, set, old_sets),
             {:ok, new} <- report(next, :current, set, new_sets) do
          diff = Difference.between(old, new)
          unchanged = new.interactions -- diff.gained
          warnings = for %{weapon: :missing} = skill <- new.skills, do: skill.name

          summary =
            Map.merge(diff, %{
              introduced: is_nil(old),
              interactions: unchanged,
              missing_weapons: warnings,
              already_blocked: if(old, do: Map.keys(old.blocked), else: [])
            })

          {:cont, {:ok, Map.put(changes, set, summary)}}
        else
          _ -> {:halt, :error}
        end
      else
        {:cont, {:ok, Map.put(changes, set, :removed)}}
      end
    end)
  end

  defp report(workspace, at, set, sets) do
    if set in sets do
      with {:ok, input} <- Calculations.prepare_saved(workspace, at, set) do
        {:ok, Calculations.evaluate(input)}
      end
    else
      {:ok, nil}
    end
  end

  defp delta(tree, previous, next) do
    character = tree.classes[next["class"]]
    replaced = Passives.changed_overrides(tree, character, previous["ascendancy"], next["ascendancy"])
    shared = changes(previous["allocated"], next["allocated"], replaced)

    sets =
      for set <- ~w(1 2 3),
          old = previous["sets"][set] || %{},
          new = next["sets"][set] || %{},
          delta = changes(old, new, replaced),
          old != new or delta.changed != [],
          into: %{} do
        {set, delta}
      end

    totals =
      for type <- [:added, :refunded, :changed], into: %{} do
        {type, length(shared[type]) + Enum.sum_by(sets, fn {_, delta} -> length(delta[type]) end)}
      end

    Map.merge(shared, %{sets: sets, totals: totals, ascendancy: previous["ascendancy"] != next["ascendancy"]})
  end

  defp changes(old, new, replaced) do
    changed =
      for {key, value} <- old,
          is_map_key(new, key),
          value != new[key] or MapSet.member?(replaced, key) or MapSet.member?(replaced, value),
          do: key

    %{
      added: Enum.sort(Map.keys(new) -- Map.keys(old)),
      refunded: Enum.sort(Map.keys(old) -- Map.keys(new)),
      changed: Enum.sort(changed)
    }
  end

  def current_tree(plan), do: Map.take(plan, @tree)

  def project(plan, %{at: at} = proposal, :copy) when is_integer(at) do
    source = Enum.fetch!(plan["milestones"], at)
    restored = plan |> Map.drop(@snapshot ++ ~w(gear_baseline)) |> Map.merge(Map.take(source, @snapshot))
    restored = if at + 1 < length(plan["milestones"]), do: Map.put(restored, "gear_baseline", at + 1), else: restored

    restored
    |> clear_unused("skills", "gem_revision")
    |> clear_unused("gear", "gear_revision")
    |> project(proposal, :replace)
  end

  def project(plan, proposal, mode) when mode in [:replace, :copy] do
    plan |> Map.drop(@tree) |> Map.merge(current_tree(proposal.tree))
  end

  defp clear_unused(plan, key, revision) do
    if Enum.any?(plan["milestones"], &Map.has_key?(&1, key)) do
      plan
    else
      Map.delete(plan, revision)
    end
  end
end
