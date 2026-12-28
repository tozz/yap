defmodule Yap.Explore.Goals do
  @moduledoc """
  The working goals and independent named copies on one account build.
  Edits have their own sequence so they neither create guide revisions
  nor race a preview in another tab.
  """
  import Ecto.Query, only: [from: 2]
  alias Yap.Builds.{Build, Plan}
  alias Yap.Calculations.Objective
  alias Yap.Repo
  alias Yap.Users.Scope

  @derive {Inspect, only: [:version]}
  defstruct data: %{}, version: 0

  @limit 20
  def limit, do: @limit

  def named(%__MODULE__{data: data}), do: Map.get(data, "named", %{})

  def list(goals) do
    goals |> named() |> Enum.sort_by(fn {_, item} -> String.downcase(item["name"]) end)
  end

  # A rebuild can spend zero Ascendancy points and unlock the branch
  # selector. Keep the hidden targets inactive on this specific result.
  # The same Ascendancy can still accept those targets in another snapshot.
  def for_tree(%__MODULE__{data: data}, plan, at \\ :current) do
    state = if at == :current, do: plan, else: Enum.fetch!(plan["milestones"], at)
    branch = state["ascendancy"]

    if branch && Map.get(data, "ascendancy", branch) != branch do
      snapshots = [plan | plan["milestones"] || []]
      existing = MapSet.new(snapshots, &snapshot_key/1)
      deferred = Enum.filter(data["deferred_on"] || [], &MapSet.member?(existing, &1))
      Map.put(data, "deferred_on", Enum.uniq([snapshot_key(state) | deferred]))
    else
      data
    end
  end

  # A skills-only copy preserves the chosen tree. When promoting a
  # milestone, transfer its pin visibility to the new current snapshot.
  def for_snapshot(%__MODULE__{data: data}, _, :current), do: data

  def for_snapshot(%__MODULE__{data: data}, copy, at) do
    milestone = Enum.fetch!(copy["milestones"], at)
    saved = data["deferred_on"] || []
    milestones = MapSet.new(copy["milestones"], &snapshot_key/1)
    retained = Enum.filter(saved, &MapSet.member?(milestones, &1))
    deferred = if snapshot_key(milestone) in saved, do: [snapshot_key(copy) | retained], else: retained

    case deferred do
      [] -> Map.delete(data, "deferred_on")
      keys -> Map.put(data, "deferred_on", keys)
    end
  end

  # Milestones can be moved and renamed. Keep this identity private to
  # Explore, independent of the guide's text, equipment and skills.
  defp snapshot_key(state) do
    key = {Map.has_key?(state, "title"), state["ascendancy"], state["allocated"], state["sets"] || %{}}
    :crypto.hash(:sha256, :erlang.term_to_binary(key, [:deterministic])) |> Base.url_encode64(padding: false)
  end

  def undo_tree(%__MODULE__{data: data}, undo) do
    data = if undo[:weights], do: Map.put(data, "weights", undo.weights), else: data

    case {data, undo[:deferred]} do
      {%{"deferred_on" => applied}, {before, applied}} ->
        if before, do: Map.put(data, "deferred_on", before), else: Map.delete(data, "deferred_on")

      _ ->
        data
    end
  end

  def restore(tree, class, state, %__MODULE__{data: data}) do
    default = Objective.new(tree, class, state)

    weights =
      for {key, _, _} <- Objective.priorities(),
          weight = data["weights"][Atom.to_string(key)],
          weight in 1..10,
          into: %{},
          do: {key, weight}

    settings = %{
      default
      | kind: if(data["kind"] == "route", do: :route, else: :tree),
        primary: Objective.primary(data["primary"]) || default.primary,
        weights: weights,
        travel: data["travel"] || default.travel,
        level: data["level"],
        campaign: data["campaign"],
        ascendancy_points: data["ascendancy_points"]
    }

    goal = %{
      settings
      | ascendancy: Map.get(data, "ascendancy", default.ascendancy),
        pins: data["pins"] || %{},
        excluded: MapSet.new(data["excluded"] || [])
    }

    # A different snapshot can have another locked Ascendancy.
    # Never infer replacement targets from its purchases.
    with false <- snapshot_key(state) in (data["deferred_on"] || []),
         :ok <- Objective.validate(tree, class, state, goal) do
      {compatible(goal), false}
    else
      _ -> {compatible(settings), true}
    end
  end

  defp compatible(goal) do
    available = Enum.map(Objective.available_priorities(goal.ascendancy), &elem(&1, 0))
    %{goal | weights: Map.take(goal.weights, available)}
  end

  defp encode(goal) do
    %{
      "kind" => Atom.to_string(goal.kind),
      "primary" => Atom.to_string(goal.primary),
      "ascendancy" => goal.ascendancy,
      "pins" => goal.pins,
      "excluded" => Enum.sort(goal.excluded),
      "weights" => Map.new(goal.weights, fn {key, weight} -> {Atom.to_string(key), weight} end),
      "travel" => goal.travel,
      "level" => goal.level,
      "campaign" => goal.campaign,
      "ascendancy_points" => goal.ascendancy_points
    }
  end

  def change(ws, tree, state, {:edit, goal, edit})
      when edit in [:targets, :keep_targets, :reset] do
    with :ok <- Objective.validate(tree, ws.plan["class"], state, goal) do
      settings = working_settings(tree, state, goal, ws.goals.data)
      {:ok, update(ws.goals.data, goal, settings, edit)}
    end
  end

  def change(ws, tree, state, {:save, name, goal}) do
    items = named(ws.goals)
    name = normalize_name(name)

    cond do
      is_nil(name) ->
        {:error, :goal_name}

      Enum.any?(items, fn {_, item} -> String.downcase(item["name"]) == String.downcase(name) end) ->
        {:error, :duplicate_goal}

      map_size(items) >= @limit ->
        {:error, :goal_limit}

      true ->
        with :ok <- Objective.validate(tree, ws.plan["class"], state, goal) do
          item = %{"name" => name, "settings" => snapshot(goal, tree, ws.level, state)}
          {:ok, Map.put(ws.goals.data, "named", Map.put(items, Ecto.UUID.generate(), item))}
        end
    end
  end

  def change(ws, tree, state, {:replace, id, goal}) do
    with {:ok, item} <- lookup(ws.goals, id),
         :ok <- Objective.validate(tree, ws.plan["class"], state, goal) do
      settings = snapshot(goal, tree, ws.level, state)
      {:ok, put_in(ws.goals.data, ["named", id], %{item | "settings" => settings})}
    end
  end

  def change(ws, tree, state, {:load, id}) do
    with {:ok, item} <- lookup(ws.goals, id) do
      case restore(tree, ws.plan["class"], state, %__MODULE__{data: item["settings"]}) do
        {_, false} -> {:ok, Map.merge(item["settings"], Map.take(ws.goals.data, ~w(named availability combat)))}
        {_, true} -> {:error, :incompatible_goal}
      end
    end
  end

  def change(%{goals: goals}, _, _, {:delete, id}) do
    with {:ok, _} <- lookup(goals, id) do
      {:ok, Map.update!(goals.data, "named", &Map.delete(&1, id))}
    end
  end

  def change(_, _, _, _), do: {:error, :invalid}

  defp normalize_name(name) do
    if Plan.valid_name?(name) and Regex.match?(~r/[^\p{White_Space}\p{Cc}\p{Cf}]/u, name) do
      name |> String.trim() |> String.normalize(:nfc)
    end
  end

  # Inherit the planner's branch until the player chooses a different
  # one or targets its passives. Applying a tree can temporarily make
  # both branches match. Keep explicit choices through edits and Undo.
  defp working_settings(tree, state, goal, data) do
    explicit = Map.fetch(data, "ascendancy") == {:ok, goal.ascendancy}
    settings = encode(goal)

    deferred = List.delete(data["deferred_on"] || [], snapshot_key(state))

    cond do
      explicit and deferred != [] -> Map.put(settings, "deferred_on", deferred)
      explicit or goal.ascendancy != state["ascendancy"] or Objective.constrained?(tree, goal) -> settings
      true -> Map.delete(settings, "ascendancy")
    end
  end

  # A named set captures a selected branch and the allowances shown at
  # save time. An unascended character can reuse generic goals after ascending.
  defp snapshot(goal, tree, level, state) do
    settings = goal |> Objective.with_defaults(tree, level) |> encode()

    if is_nil(goal.ascendancy) and is_nil(state["ascendancy"]) do
      Map.delete(settings, "ascendancy")
    else
      settings
    end
  end

  defp lookup(goals, id) do
    case Map.fetch(named(goals), id) do
      :error -> {:error, :missing_goal}
      item -> item
    end
  end

  defp update(data, goal, settings, edit) do
    settings = Map.merge(Map.take(data, ~w(named availability combat)), settings)

    # Hidden controls were not edited. A reset is the only weight edit
    # that should also clear an inactive Ascendancy-specific preference.
    settings =
      if edit != :reset and goal.ascendancy != "Shadow1" and is_integer(data["weights"]["hit_unique"]) do
        put_in(settings, ["weights", "hit_unique"], data["weights"]["hit_unique"])
      else
        settings
      end

    if edit in [:keep_targets, :reset] do
      Map.merge(Map.delete(settings, "ascendancy"), Map.take(data, ~w(ascendancy pins excluded deferred_on)))
    else
      settings
    end
  end

  def store(%Scope{user: %{id: owner}}, plan, %__MODULE__{} = goals, data) do
    query =
      from b in Build,
        where: b.id == ^plan["id"] and b.user_id == ^owner,
        where: b.sequence == ^plan["sequence"] and b.goals_version == ^goals.version

    case Repo.update_all(query, [set: [explore_goals: data], inc: [goals_version: 1]], log: false) do
      {1, _} -> {:ok, %__MODULE__{data: data, version: goals.version + 1}}
      {0, _} -> {:error, :stale}
    end
  end
end
