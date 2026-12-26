defmodule Yap.Calculations.Objective do
  @moduledoc """
  Editable constraints for a shared passive route. A pin identifies a socket
  in this tree revision, including its selected effect when applicable.
  """
  alias Yap.Builds.Allocation

  defstruct kind: :route,
            origin: :current,
            ascendancy: nil,
            ascendancy_points: nil,
            pins: %{},
            excluded: MapSet.new(),
            travel: "dex",
            level: nil,
            campaign: nil,
            weights: %{}

  # Each goal has one measurable unit. The last column is a comparison
  # scale for ranking different bonuses. These are preferences, never
  # conversion rates between damage and survival.
  @priorities [
    {:poison, "Poison magnitude", 10},
    {:opening, "Extra poison magnitude vs. unpoisoned", 30},
    {:duration, "Poison duration", 10},
    {:faster, "Faster poison", 5},
    {:life_percent, "Maximum life", 3},
    {:shield_percent, "Energy shield", 12},
    {:evasion_percent, "Evasion", 12},
    {:armour_percent, "Armour", 12},
    {:attack_damage, "Attack damage", 10},
    {:hit_unique, "Hit damage vs. uniques", 20},
    {:physical_damage, "Physical damage", 10},
    {:skill_speed, "Skill speed", 3},
    {:critical_unique, "Crit bonus vs. uniques", 20},
    {:refunds, "Fewer refunds", 1}
  ]
  @keys Enum.map(@priorities, &elem(&1, 0))

  def priorities, do: @priorities
  def priorities(goal), do: for(key <- @keys, is_map_key(goal.weights, key), do: key)
  def priority_label(key), do: elem(List.keyfind(@priorities, key, 0), 1)

  # Only Assassin has the reviewed modifier for hits against uniques.
  def available_priorities("Shadow1"), do: @priorities
  def available_priorities(_), do: List.keydelete(@priorities, :hit_unique, 0)

  def valid_weights?(weights) when is_map(weights) and map_size(weights) <= length(@keys) do
    Enum.all?(weights, fn {key, value} -> key in @keys and value in 1..10 end)
  end

  def valid_weights?(_), do: false

  def ready(%{kind: :route, pins: pins}) when map_size(pins) == 0, do: {:error, :empty}

  def ready(%{kind: :tree, weights: weights}) do
    if Map.delete(weights, :refunds) == %{} do
      {:error, :no_goals}
    else
      :ok
    end
  end

  def ready(_), do: :ok

  # Only Explore narrows the allowance. The saved plan has no level and
  # always validates with the complete limits of its immutable export.
  def allowance(tree, goal) do
    limits = tree.limits

    asc =
      case goal do
        %{kind: :tree, ascendancy: nil} -> 0
        %{kind: :tree, ascendancy_points: n} when is_integer(n) -> n
        _ -> limits["ascendancy"]
      end

    %{
      limits
      | "level" => goal.level || limits["level"],
        "quests" => goal.campaign || limits["quests"],
        "ascendancy" => asc
    }
  end

  @max_pins 8
  @max_exclusions 16

  def limits, do: %{pins: @max_pins, excluded: @max_exclusions}

  def with_defaults(goal, tree, level) do
    %{
      goal
      | level: goal.level || level,
        campaign: goal.campaign || tree.limits["quests"],
        ascendancy_points: goal.ascendancy_points || tree.limits["ascendancy"]
    }
  end

  def new(tree, class, state) do
    {attribute, _} = Enum.min_by(tree.classes[class]["base"], fn {key, amount} -> {-amount, key} end)
    %__MODULE__{ascendancy: state["ascendancy"], travel: attribute}
  end

  def branch(character, id), do: Enum.find(character["ascendancies"], &(&1["id"] == id))

  def locked?(tree, state) do
    Enum.any?(state["allocated"], fn {key, _} -> not is_nil(tree.nodes[key]["ascendancyId"]) end)
  end

  defp targets(goal), do: Map.keys(goal.pins) ++ MapSet.to_list(goal.excluded)

  def constrained?(tree, goal) do
    Enum.any?(targets(goal), fn key ->
      node = tree.nodes[key]
      node["ascendancyId"] || node["unlockConstraint"]["ascendancy"]
    end)
  end

  def set_conflict?(state, goal), do: Enum.any?(targets(goal), &set_node?(state, &1))

  def validate(tree, class, state, goal, purpose \\ :routes)

  def validate(tree, class, state, %__MODULE__{pins: pins, excluded: %MapSet{} = excluded} = goal, purpose)
      when is_map(pins) and goal.travel in ~w(str dex int) and goal.kind in [:route, :tree] do
    branch = branch(tree.classes[class], goal.ascendancy)
    pool = branch["base"] || branch["id"]
    keys = targets(goal)

    cond do
      goal.origin not in [:current, :class] or (goal.kind == :route and goal.origin != :current) ->
        {:error, :origin}

      not (is_nil(goal.level) or goal.level in 1..tree.limits["level"]) or
        not (is_nil(goal.ascendancy_points) or goal.ascendancy_points in 0..tree.limits["ascendancy"]) or
          not (is_nil(goal.campaign) or goal.campaign in 0..tree.limits["quests"]) ->
        {:error, :allowance}

      not valid_weights?(goal.weights) ->
        {:error, :priority}

      above_limit?(purpose, map_size(pins), MapSet.size(excluded)) ->
        {:error, :limit}

      goal.ascendancy != nil and is_nil(branch) ->
        {:error, :ascendancy}

      state["ascendancy"] != goal.ascendancy and locked?(tree, state) ->
        {:error, :ascendancy}

      Enum.any?(pins, fn {key, _} -> MapSet.member?(excluded, key) end) ->
        {:error, :conflict}

      Enum.any?(keys, &(not available?(tree, &1, pool, goal.ascendancy))) ->
        {:error, :socket}

      Enum.any?(pins, fn {key, value} -> not choice?(tree, key, value) end) ->
        {:error, :choice}

      true ->
        :ok
    end
  end

  def validate(_, _, _, _, _), do: {:error, :invalid}

  # Saved goals have already passed the player limits. A server-generated
  # experiment may also require one source and avoid its verified blockers.
  defp above_limit?(purpose, pins, excluded) when purpose in [:fit, :equipment],
    do: pins > @max_pins + 1 or excluded > @max_exclusions + 4

  defp above_limit?(_, pins, excluded), do: pins > @max_pins or excluded > @max_exclusions

  def available?(tree, key, pool, asc) do
    Allocation.eligible?(tree, key, pool, :shared) and tree.nodes[key]["unlockConstraint"]["ascendancy"] in [nil, asc]
  end

  def set_node?(state, key), do: Enum.any?(state["sets"] || %{}, fn {_, nodes} -> Map.has_key?(nodes, key) end)

  defp choice?(tree, key, value) do
    case tree.choices["options"][key] do
      nil -> value == true
      options -> Enum.any?(options, &(&1["key"] == value))
    end
  end
end
