defmodule YapWeb.ExploreLive.Passives do
  @moduledoc false

  alias Yap.Calculations.Objective
  alias Yap.GameData
  alias Yap.Trees.Graph

  def context(tree, class, state, goal) do
    character = tree.classes[class]
    branch = Objective.branch(character, goal.ascendancy)

    %{
      tree: tree,
      class_start: character["start"],
      state: state,
      branch: branch["id"],
      branch_start: branch["start"],
      pool: branch["base"] || branch["id"],
      overrides: Map.merge(character["overrides"], branch["overrides"] || %{})
    }
  end

  # Capture the original physical connections from a validated snapshot,
  # including alternate starts and choice children. An isolated radius
  # purchase did not have a wire to refund.
  def connections(ctx, set) do
    %{tree: tree, state: state} = ctx
    nodes = Map.merge(state["allocated"], state["sets"][set] || %{})

    options =
      for {key, value} <- nodes,
          option <- tree.choices["options"][key] || [],
          option["key"] == value,
          do: {key, option}

    starts = for {_, %{"start" => start}} <- options, do: start
    roots = [ctx.class_start | List.wrap(ctx.branch_start) ++ starts]
    connected = Graph.reachable(tree.links, roots, nodes)

    children = for {key, %{"child" => true, "key" => id}} <- options, MapSet.member?(connected, key), do: id
    Enum.sort(children ++ MapSet.to_list(connected))
  end

  def find(ctx, query, count) do
    case String.downcase(String.trim(query)) do
      "" ->
        {[], false}

      term ->
        results =
          for {key, original} <- ctx.tree.nodes,
              available?(ctx, key),
              node = ctx.overrides[key] || original,
              name = String.downcase(node["name"]),
              String.contains?(name, term) or matches?(ctx, node, key, term) do
            {name != term, not String.starts_with?(name, term), original["isNotable"] != true, name, key}
          end

        entries =
          results |> Enum.sort() |> Enum.take(count) |> Enum.map(fn record -> describe(ctx, elem(record, 4)) end)

        {entries, length(results) > count}
    end
  end

  # Both inline variants and choice children are purchased at their
  # parent socket. Match the same effect text the player can read.
  defp matches?(ctx, node, key, term) do
    Enum.any?(node["stats"], fn line ->
      String.contains?(String.downcase(GameData.plain(line)), term)
    end) or
      Enum.any?(ctx.tree.choices["options"][key] || [], fn option ->
        {label, _} = option(option, ctx)
        String.contains?(String.downcase(label), term)
      end)
  end

  defp available?(ctx, key) do
    Objective.available?(ctx.tree, key, ctx.pool, ctx.branch) and not Objective.set_node?(ctx.state, key)
  end

  def inspect_node(ctx, key) do
    if available?(ctx, key), do: describe(ctx, key)
  end

  def describe(ctx, key, choice \\ nil) do
    original = ctx.tree.nodes[key]
    node = ctx.overrides[key] || original
    options = ctx.tree.choices["options"][key] || []
    choices = Enum.map(options, &option(&1, ctx))
    effect = Enum.find_value(choices, fn {label, value} -> if value == choice, do: label end)

    %{
      key: key,
      name: node["name"],
      stats: Enum.map(node["stats"], &GameData.plain/1),
      type: type(original),
      selected: ctx.state["allocated"][key],
      options: choices,
      choice: effect || travel(original, choice)
    }
  end

  defp travel(%{"isGenericAttribute" => true}, value) when value in ~w(str dex int), do: String.upcase(value)
  defp travel(%{"isGenericAttribute" => true}, value) when is_binary(value), do: String.capitalize(value)
  defp travel(_, _), do: nil

  defp option(%{"key" => key, "child" => true}, ctx) do
    node = ctx.overrides[key] || ctx.tree.nodes[key]
    {Enum.map_join([node["name"] | node["stats"]], " · ", &GameData.plain/1), key}
  end

  defp option(%{"key" => key, "stats" => stats}, _), do: {Enum.map_join(stats, " · ", &GameData.plain/1), key}

  defp type(%{"ascendancyId" => id}) when not is_nil(id), do: "Ascendancy"
  defp type(%{"isKeystone" => true}), do: "Keystone"
  defp type(%{"isNotable" => true}), do: "Notable"
  defp type(%{"isJewelSocket" => true}), do: "Jewel socket"
  defp type(_), do: "Passive"
end
