defmodule Yap.Calculations do
  @moduledoc """
  Prepare one validated build state, then evaluate alternatives in bounded
  server tasks. A candidate is a hypothetical change, never an equipped
  item inferred from a guide. No model or client supplies executable code.

  Numeric source values are inputs to future game rules, not computed
  bonuses. An unresolved effect must be accounted for before reporting
  a metric that depends on it. No combat formulas are applied here.
  """
  alias Yap.Builds.{Plan, Skills}
  alias Yap.Calculations.Passives
  alias Yap.Gems.Scaling
  alias Yap.{GameData, Gear, Trees}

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
    :unresolved
  ]

  @doc "Use :current or a zero-based :milestone index, and one available :weapon_set."
  def prepare(plan, gear_revision, opts \\ [])

  def prepare(%{"revision" => revision} = plan, gear_revision, opts) do
    milestone = Keyword.get(opts, :milestone, :current)
    weapon = Keyword.get(opts, :weapon_set, "1")

    with true <- GameData.valid_sha?(revision),
         true <- is_nil(plan["gem_revision"]) or GameData.valid_sha?(plan["gem_revision"]),
         {:ok, tree} <- Trees.fetch(revision),
         {:ok, validated} <- Plan.validate(tree, plan),
         true <- is_nil(validated["gear_revision"]) or validated["gear_revision"] == gear_revision,
         {:ok, state} <- state(validated, milestone),
         true <- available?(tree, state, weapon),
         {:ok, gear} <- Gear.fetch(gear_revision),
         true <- gear["patch"] == GameData.patch(tree.version),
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
      scaling = Scaling.fetch(scaling_revision, ids)
      unknown = for id <- ids, not Map.has_key?(scaling, id), do: {:skill, id}

      {:ok,
       %__MODULE__{
         tree_revision: revision,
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
         unresolved: Enum.sort(missing ++ unknown)
       }}
    else
      _ -> {:error, :invalid}
    end
  end

  def prepare(_, _, _), do: {:error, :invalid}

  defp state(plan, :current), do: {:ok, plan}
  defp state(plan, index) when is_integer(index) and index >= 0, do: Enum.fetch(plan["milestones"] || [], index)
  defp state(_, _), do: :error

  defp available?(_, _, weapon) when weapon in ~w(1 2), do: true
  defp available?(tree, state, "3"), do: Map.has_key?(state["allocated"], tree.choices["manifold"])
  defp available?(_, _, _), do: false

  defp active_skills(state, weapon, gems) do
    for row <- state["skills"] || [], row["set"] == "all" or String.contains?(row["set"], weapon) do
      %{id: gems[row["id"]]["id"], supports: Enum.map(row["supports"], &gems[&1]["id"])}
    end
  end

  @doc """
  Evaluate trusted server code for each candidate in input order. The
  caller gets one result per entry, including failures and timeouts.
  """
  def compare(%__MODULE__{} = input, candidates, evaluate) when is_function(evaluate, 2) do
    Yap.Calculations.Supervisor
    |> Task.Supervisor.async_stream_nolink(candidates, fn candidate -> evaluate.(input, candidate) end,
      ordered: true,
      max_concurrency: min(System.schedulers_online(), 4),
      timeout: 10_000,
      on_timeout: :kill_task
    )
    |> Enum.map(fn
      {:ok, result} -> {:ok, result}
      {:exit, :timeout} -> {:error, :timeout}
      {:exit, _} -> {:error, :calculation_failed}
    end)
  end
end
