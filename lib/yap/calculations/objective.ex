defmodule Yap.Calculations.Objective do
  @moduledoc """
  Editable constraints for a shared passive route. A pin identifies a socket
  in this tree revision, including its selected effect when applicable.
  """
  alias Yap.Builds.Allocation

  defstruct ascendancy: nil, pins: %{}, excluded: MapSet.new(), travel: "dex"

  @max_pins 8
  @max_exclusions 16

  def limits, do: %{pins: @max_pins, excluded: @max_exclusions}

  def new(tree, class, state) do
    {attribute, _} = Enum.min_by(tree.classes[class]["base"], fn {key, amount} -> {-amount, key} end)
    %__MODULE__{ascendancy: state["ascendancy"], travel: attribute}
  end

  # Resolve the reference by game identity, rather than assuming a socket
  # number or translated passive name belongs to the same skill next patch.
  def example(tree, "Shadow", state, style) when style in [:lethal, :stacking] do
    branch = branch(tree.classes["Shadow"], "Shadow1")
    ids = Map.new(tree.nodes, fn {key, node} -> {node["id"], key} end)
    lethal = ids["AscendancyShadow1Notable3"]

    {targets, avoid} =
      case style do
        :lethal -> {[lethal, ids["shadow_poison2_"], ids["poison18"]], []}
        :stacking -> {[ids["AscendancyShadow1Small3"], ids["poison18"], ids["poison30"]], [lethal]}
      end

    if branch["name"] == "Assassin" and not Enum.member?(targets ++ avoid, nil) do
      goal = %__MODULE__{ascendancy: branch["id"], pins: Map.new(targets, &{&1, true}), excluded: MapSet.new(avoid)}
      if validate(tree, "Shadow", state, goal) == :ok, do: goal
    end
  end

  def example(_, _, _, _), do: nil

  def branch(character, id), do: Enum.find(character["ascendancies"], &(&1["id"] == id))

  def locked?(tree, state) do
    Enum.any?(state["allocated"], fn {key, _} -> not is_nil(tree.nodes[key]["ascendancyId"]) end)
  end

  def validate(tree, class, state, %__MODULE__{pins: pins, excluded: %MapSet{} = excluded} = goal)
      when is_map(pins) and goal.travel in ~w(str dex int) do
    branch = branch(tree.classes[class], goal.ascendancy)
    pool = branch["base"] || branch["id"]
    keys = Enum.sort(Map.keys(pins) ++ MapSet.to_list(excluded))

    cond do
      map_size(pins) > @max_pins or MapSet.size(excluded) > @max_exclusions ->
        {:error, :limit}

      goal.ascendancy != nil and is_nil(branch) ->
        {:error, :ascendancy}

      state["ascendancy"] != goal.ascendancy and locked?(tree, state) ->
        {:error, :ascendancy}

      Enum.any?(pins, fn {key, _} -> MapSet.member?(excluded, key) end) ->
        {:error, :conflict}

      Enum.any?(keys, &set_node?(state, &1)) ->
        {:error, :set_node}

      Enum.any?(keys, &(not available?(tree, &1, pool, goal.ascendancy))) ->
        {:error, :socket}

      Enum.any?(pins, fn {key, value} -> not choice?(tree, key, value) end) ->
        {:error, :choice}

      true ->
        :ok
    end
  end

  def validate(_, _, _, _), do: {:error, :invalid}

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
