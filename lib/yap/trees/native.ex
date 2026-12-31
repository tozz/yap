defmodule Yap.Trees.Native do
  @moduledoc """
  Immutable socket graphs shared by a tree revision's search workers.
  A nil result requests the Elixir walk, including its special allocation
  rules. An empty set or list is a completed search.
  """
  alias __MODULE__.NIF

  # The first search builds the graph. A Phoenix code reload registers
  # new Rustler resource types, so rebuild stale handles the same way.
  # Serialize only these cold paths, never the searches themselves.
  def fetch(%{graph_key: key} = tree) do
    cached = :persistent_term.get(key, :missing)

    if is_nil(cached) or NIF.current(cached) do
      cached
    else
      :global.trans(
        {key, self()},
        fn ->
          case :persistent_term.get(key, :missing) do
            ^cached ->
              graph = build(tree)
              :persistent_term.put(key, graph)
              graph

            graph ->
              graph
          end
        end,
        [node()]
      )
    end
  end

  def build(tree) do
    rows =
      for {key, node} <- tree.nodes do
        gate = node["unlockConstraint"]
        starts = Enum.any?(tree.choices["options"][key] || [], & &1["start"])
        needs = Enum.map(gate["nodes"] || [], &requirement(tree.choices, to_string(&1)))
        {key, tree.links[key] || [], needs, not is_nil(gate) or starts}
      end

    NIF.graph(rows, tree.choices["entwined"]["key"])
  end

  # Match Routes.unlocked?/3. A variant requires that exact choice at
  # its owner. A normal prerequisite only needs to have been purchased.
  defp requirement(choices, id) do
    case choices["owners"][id] do
      nil -> {id, nil}
      owner -> {owner, id}
    end
  end

  def connected(nil, _, _), do: nil

  def connected(graph, roots, nodes) do
    case NIF.reachable(graph, roots, nodes) do
      nil -> nil
      keys -> MapSet.new(keys)
    end
  end

  def rank(nil, _, _, _, _), do: nil

  def rank(graph, roots, profile, nodes, limit) do
    with ref when not is_nil(ref) <- prepare(graph, profile.available, profile.scores),
         rows when not is_nil(rows) <- NIF.branches(ref, roots, nodes, limit) do
      for {score, [key | _] = path} <- rows do
        %{key: key, cost: length(path), score: score, path: path}
      end
    end
  end

  # Keep just the last mask and prices in each short-lived solver task.
  # Spread reprices a mask, while cuts and swaps change the mask itself.
  # Calls outside these tasks must not retain a user's search in a LiveView.
  @cache {__MODULE__, :profile}
  def with_cache(fun) do
    previous = Process.put(@cache, :empty)

    try do
      fun.()
    after
      case previous do
        nil -> Process.delete(@cache)
        entry -> Process.put(@cache, entry)
      end
    end
  end

  defp prepare(graph, keys, scores) do
    case Process.get(@cache) do
      {^graph, ^keys, ^scores, _, ref} ->
        ref

      previous ->
        mask =
          case previous do
            {^graph, ^keys, _, mask, _} -> mask
            _ -> NIF.allowed(graph, MapSet.to_list(keys))
          end

        ref = mask && NIF.profile(mask, scores)
        if previous, do: Process.put(@cache, {graph, keys, scores, mask, ref})
        ref
    end
  end
end
