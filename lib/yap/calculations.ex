defmodule Yap.Calculations do
  @moduledoc """
  Prepare one validated build state, then evaluate alternatives in bounded
  server tasks. A candidate is a hypothetical change, never an equipped
  item inferred from a guide. No model or client supplies executable code.

  Supply a private loadout explicitly. The report lists known contributions,
  requirements and interactions. Missing effects remain visible.
  """
  alias Yap.Builds.{Plan, Skills}
  alias Yap.Calculations.{Equipment, Passives, Progression, Report}
  alias Yap.Gems.Scaling
  alias Yap.{GameData, Trees}
  alias Yap.Calculations.Mechanics.Release

  @derive {Inspect, only: [:tree_revision, :gear_revision, :gem_revision, :milestone, :weapon_set]}
  defstruct [
    :tree_revision,
    :gear_revision,
    :gem_revision,
    :milestone,
    :weapon_set,
    :class,
    :ascendancy,
    :attributes,
    :passives,
    :skills,
    :granted_skills,
    :scaling_revision,
    :scaling,
    :gear,
    :equipment,
    :viper_level,
    :unresolved
  ]

  @doc "Use :current or a zero-based :milestone index, and one available :weapon_set."
  def prepare(plan, gear_revision, opts \\ [])

  def prepare(%{"revision" => revision} = plan, gear_revision, opts) do
    with true <- GameData.valid_sha?(revision),
         true <- is_nil(plan["gem_revision"]) or GameData.valid_sha?(plan["gem_revision"]),
         {:ok, tree} <- Trees.fetch(revision),
         {:ok, validated} <- Plan.validate(tree, plan) do
      resolve(tree, validated, gear_revision, opts)
    else
      _ -> {:error, :invalid}
    end
  end

  def prepare(_, _, _), do: {:error, :invalid}

  # Explore loads a validated, immutable account revision. A roll preview
  # does not need to revalidate the other ninety-nine milestones per set.
  @doc false
  def prepare_saved(%Yap.Explore{} = workspace, at, set, candidate_grants \\ []) do
    with {:ok, tree} <- Trees.fetch(workspace.plan["revision"]) do
      resolve(tree, workspace.plan, workspace.revision,
        milestone: at,
        weapon_set: set,
        equipment: Yap.Explore.equipment(workspace, set),
        viper_level: workspace.viper_level,
        candidate_grants: candidate_grants
      )
    end
  end

  @doc "Re-use the same immutable skill and passive inputs for a private equipment swap."
  def with_equipment(%__MODULE__{} = input, items) do
    with {:ok, tree} <- Trees.fetch(input.tree_revision),
         {:ok, equipped} <- Equipment.resolve(input.gear, tree.version, input.weapon_set, items) do
      {:ok, with_grants(%{input | equipment: equipped})}
    end
  end

  # Trial items and passives can grant new skills. Resolve them against
  # the same release as a saved build before screening the candidate.
  def with_grants(%__MODULE__{} = input) do
    grants = input.granted_skills ++ equipment_grants(input.equipment)
    missing = for id <- grants, not is_map_key(input.scaling, id), uniq: true, do: id

    case missing do
      [] ->
        input

      ids ->
        rows = Scaling.for_build(input.gear, input.scaling_revision, ids)
        %{input | scaling: Map.merge(input.scaling, rows)}
    end
  end

  defp equipment_grants(equipment) do
    for {_, item} <- equipment.items, id <- item.grants, uniq: true, do: id
  end

  defp resolve(tree, validated, gear_revision, opts) do
    milestone = Keyword.get(opts, :milestone, :current)
    weapon = Keyword.get(opts, :weapon_set, "1")
    viper_level = Keyword.get(opts, :viper_level)

    with true <- is_nil(viper_level) or viper_level in 1..20,
         true <- is_nil(validated["gear_revision"]) or validated["gear_revision"] == gear_revision,
         {:ok, state} <- state(validated, milestone),
         true <- available?(tree, state, weapon),
         {:ok, gear} <- Release.fetch(tree, gear_revision, validated["gem_revision"]),
         true <- Release.allocation?(gear, state),
         true <- gear["patch"] == GameData.patch(tree.version),
         {:ok, equipment} <- Equipment.resolve(gear, tree.version, weapon, Keyword.get(opts, :equipment)),
         {:ok, gems} <- Skills.catalogue(tree, validated) do
      character = tree.classes[validated["class"]]
      allocated = Map.merge(state["allocated"], state["sets"][weapon] || %{})
      {passives, missing} = Passives.resolve(tree, gear, character, state["ascendancy"], allocated)
      skills = active_skills(state, weapon, gems)
      granted = Passives.granted_skills(passives)
      ids = Enum.uniq(granted ++ Enum.flat_map(skills, &[&1.id | &1.supports]))
      # A build without sockets can still grant active skills. Resolve
      # those against the exact data pin, never the newest gem release.
      scaling_revision = validated["gem_revision"] || gear["repoe_revision"]
      # Prefetch possible branch grants in the same query. Only actual
      # providers belong to this character's active skill data.
      active = Enum.uniq(ids ++ equipment_grants(equipment))
      candidates = Keyword.get(opts, :candidate_grants, [])
      wanted = Enum.uniq(active ++ candidates)

      rows = Scaling.for_build(gear, scaling_revision, wanted)
      scaling = Map.take(rows, active)
      unknown = for id <- ids, not Map.has_key?(scaling, id), do: {:skill, id}

      {:ok,
       %__MODULE__{
         tree_revision: tree.revision,
         gear_revision: gear_revision,
         gem_revision: validated["gem_revision"],
         milestone: milestone,
         weapon_set: weapon,
         class: validated["class"],
         ascendancy: state["ascendancy"],
         attributes: character["base"],
         passives: passives,
         skills: skills,
         granted_skills: granted,
         scaling_revision: scaling_revision,
         scaling: scaling,
         gear: gear,
         equipment: equipment,
         viper_level: viper_level,
         unresolved: Enum.sort(missing ++ unknown)
       }}
    else
      _ -> {:error, :invalid}
    end
  end

  @doc "Evaluate one prepared snapshot on the server. No database or model calls."
  def evaluate(%__MODULE__{} = input), do: Report.evaluate(input)

  defp state(plan, :current), do: {:ok, plan}
  defp state(plan, index) when is_integer(index) and index >= 0, do: Enum.fetch(plan["milestones"] || [], index)
  defp state(_, _), do: :error

  defp available?(_, _, weapon) when weapon in ~w(1 2), do: true
  defp available?(tree, state, "3"), do: Map.has_key?(state["allocated"], tree.choices["manifold"])
  defp available?(_, _, _), do: false

  defp active_skills(state, weapon, gems) do
    for row <- state["skills"] || [], row["set"] == "all" or String.contains?(row["set"], weapon) do
      gem = gems[row["id"]]

      %{
        id: gem["id"],
        name: gem["name"],
        minimum: Progression.required(gem),
        supports: Enum.map(row["supports"], &gems[&1]["id"])
      }
    end
  end

  @doc "Keep only the current search's scaling data and passive prices in its calling process."
  def with_search_cache(fun) do
    Scaling.with_cache(fn -> Trees.Native.with_cache(fun) end)
  end

  @doc """
  Price independent characters in parallel after the initial preview.
  Leave one scheduler available when possible. Each fit can itself
  compare routes, so serialize that inner work within its own worker.
  Linked tasks stop with the monitored search, including early finish.
  """
  def survey(candidates, evaluate) do
    workers = (System.schedulers_online() - 1) |> max(1) |> min(3)

    Task.Supervisor.async_stream(
      Yap.Calculations.Supervisor,
      candidates,
      fn entry ->
        Process.flag(:priority, :low)
        Process.put({__MODULE__, :survey}, true)
        Yap.Gems.Scaling.with_cache(fn -> candidate(evaluate, entry) end)
      end,
      max_concurrency: workers,
      ordered: true,
      timeout: :infinity
    )
    |> Stream.map(&outcome/1)
  end

  @doc "Bounded worker pool for independent server-side alternatives."
  def compare(candidates, evaluate) when is_function(evaluate, 1), do: compare(candidates, evaluate, 2)

  @doc """
  Evaluate trusted server code for each candidate in input order. The
  caller gets one result per entry, including failures and timeouts.
  """
  def compare(%__MODULE__{} = input, candidates, evaluate) when is_function(evaluate, 2) do
    compare(candidates, &evaluate.(input, &1))
  end

  def compare(candidates, evaluate, workers) when is_function(evaluate, 1) and workers in 1..3 do
    serial = Process.get({__MODULE__, :survey}, false)

    Yap.Calculations.Supervisor
    |> Task.Supervisor.async_stream(
      candidates,
      fn value ->
        if serial or workers == 3, do: Process.flag(:priority, :low)
        candidate(evaluate, value)
      end,
      ordered: true,
      max_concurrency: if(serial, do: 1, else: min(System.schedulers_online(), workers)),
      timeout: 10_000,
      on_timeout: :kill_task
    )
    |> Enum.map(&outcome/1)
  end

  defp outcome({:ok, result}), do: result
  defp outcome({:exit, :timeout}), do: {:error, :timeout}
  defp outcome({:exit, _}), do: {:error, :calculation_failed}

  # Keep the workers linked to their search so cancelling a LiveView task
  # stops its outstanding work. Isolate individual calculation failures
  # here, without logging private inputs or taking down the other workers.
  defp candidate(evaluate, value) do
    {:ok, Trees.Native.with_cache(fn -> evaluate.(value) end)}
  catch
    _, _ -> {:error, :calculation_failed}
  end
end
