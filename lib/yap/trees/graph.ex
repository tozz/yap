defmodule Yap.Trees.Graph do
  @moduledoc "Connectivity shared by import checks and build validation."

  # Either end can start a path. Artwork and links between point pools
  # never connect two playable nodes.
  def links(nodes) do
    for {id, node} <- nodes,
        node["isMastery"] != true,
        other <- node["out"],
        other != id,
        nodes[other]["isMastery"] != true,
        node["ascendancyId"] == nodes[other]["ascendancyId"],
        reduce: %{} do
      links ->
        links
        |> Map.update(id, [other], &[other | &1])
        |> Map.update(other, [id], &[id | &1])
    end
  end

  # Starts are implicit. At import time every link can be followed, while
  # a build must reach each allocation using only its other allocations.
  def reachable(links, starts), do: reachable(links, starts, links)
  def reachable(links, starts, allowed), do: walk(links, starts, allowed, MapSet.new())

  defp walk(_, [], _, visited), do: visited

  defp walk(links, [id | rest], allowed, visited) do
    if MapSet.member?(visited, id) do
      walk(links, rest, allowed, visited)
    else
      next = Enum.filter(Map.get(links, id, []), &Map.has_key?(allowed, &1))
      walk(links, next ++ rest, allowed, MapSet.put(visited, id))
    end
  end
end
