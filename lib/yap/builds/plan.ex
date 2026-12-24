defmodule Yap.Builds.Plan do
  @moduledoc """
  Validates final allocations independently of the browser pathfinder.
  Starts are implicit. Each selected key holds true or a travel attribute.
  """

  alias Yap.Trees.Graph

  @keys ~w(class ascendancy name level quests allocated)

  def new(tree, class_name, example?) do
    %{
      "id" => Ecto.UUID.generate(),
      "sequence" => 0,
      "revision" => tree.revision,
      "version" => tree.version,
      "name" => if(example?, do: "Arc Stormweaver", else: "#{class_name} build"),
      "class" => class_name,
      "ascendancy" => if(example?, do: "Sorceress1", else: nil),
      "level" => 90,
      "quests" => tree.limits["quests"],
      "allocated" => %{},
      "example" => example?
    }
  end

  def validate(
        tree,
        %{
          "class" => class,
          "name" => name,
          "level" => level,
          "quests" => quests,
          "allocated" => nodes,
          "ascendancy" => asc
        } = plan
      )
      when is_binary(name) and byte_size(name) in 1..256 and is_integer(level) and is_integer(quests) and
             is_map(nodes) and map_size(nodes) <= 200 do
    with true <- valid_name?(name),
         true <- level in 1..tree.limits["level"] and quests in 0..tree.limits["quests"],
         {:ok, character} <- Map.fetch(tree.classes, class),
         {:ok, roots, pool} <- starts(character, asc),
         true <- Enum.all?(nodes, fn {key, value} -> legal?(tree.nodes[key], value, pool) end),
         true <- within_budget?(tree, nodes, level + quests - 1),
         true <- connected?(tree, roots, nodes) do
      {:ok, Map.take(plan, @keys)}
    else
      _ -> {:error, :invalid}
    end
  end

  def validate(_, _), do: {:error, :invalid}

  # Count Unicode code points like the editor. PostgreSQL jsonb rejects NUL.
  defp valid_name?(name) do
    String.valid?(name) and not String.contains?(name, <<0>>) and
      Regex.match?(~r/[^\s\x{FEFF}]/u, name) and length(String.codepoints(name)) <= 60
  end

  defp starts(character, nil), do: {:ok, [character["start"]], nil}

  defp starts(character, asc) do
    case Enum.find(character["ascendancies"], &(&1["id"] == asc)) do
      nil -> :error
      match -> {:ok, [character["start"], match["start"]], match["base"] || asc}
    end
  end

  defp legal?(nil, _, _), do: false

  defp legal?(node, value, asc) do
    blocked = ~w(classStartIndex isAscendancyStart isMastery isBlighted isMultipleChoiceOption
                 isMultipleChoiceVariant isMultipleChoice unlockConstraint passivePointsGranted)

    (is_nil(node["ascendancyId"]) or node["ascendancyId"] == asc) and
      not Enum.any?(blocked, &node[&1]) and
      if node["isGenericAttribute"] do
        value in ~w(str dex int)
      else
        value == true
      end
  end

  defp within_budget?(tree, nodes, budget) do
    {normal, asc} =
      Enum.reduce(nodes, {0, 0}, fn {key, _}, {normal, asc} ->
        node = tree.nodes[key]
        cost = if node["isFree"], do: 0, else: 1

        if node["ascendancyId"] do
          {normal - (node["grantedPassivePoints"] || 0), asc + cost}
        else
          {normal + cost, asc}
        end
      end)

    normal <= budget and asc <= tree.limits["ascendancy"]
  end

  defp connected?(tree, roots, nodes) do
    reached = Graph.reachable(tree.links, roots, nodes)
    MapSet.size(reached) == map_size(nodes) + length(roots)
  end
end
