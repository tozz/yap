defmodule Yap.Trees.NativeTest do
  use Yap.DataCase

  alias Yap.Builds.Allocation
  alias Yap.Calculations.Branches
  alias Yap.Trees
  alias Yap.Trees.{Graph, Native}

  import Yap.ExploreFixtures, only: [entwined: 0]

  # Use an unindexed copy as the reference. Assert the native result
  # separately so falling back on every call cannot pass the comparison.
  test "every class start on each release ranks the same paths and reaches the same purchases" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      reference = Map.delete(tree, :revision)
      graph = Trees.native_graph(tree)
      assert is_reference(graph)
      refute Trees.native_graph(reference)
      {:ok, again} = Trees.fetch(version.revision)
      assert Trees.native_graph(again) === graph

      scores = Map.new(tree.nodes, fn {key, _} -> {key, rem(String.to_integer(key), 9) - 3} end)
      profile = %{available: MapSet.new(Map.keys(tree.nodes)), scores: scores}

      Native.with_cache(fn ->
        for {_, character} <- tree.classes do
          roots = [character["start"]]
          request = %{roots: roots}
          expected = Branches.options(reference, request, profile, %{}, 12)
          assert [_ | _] = expected
          assert Native.rank(graph, roots, profile, %{}, 12) === expected
          assert Branches.options(tree, request, profile, %{}, 12) === expected

          paid = expected |> Enum.take(8) |> Enum.flat_map(& &1.path) |> Map.new(&{&1, true})

          for nodes <- [paid, Map.drop(paid, tree.links[hd(roots)])] do
            reachable = Allocation.reachable(reference, roots, nodes, nil)
            assert Native.connected(graph, roots, nodes) == reachable
            assert Allocation.reachable(tree, roots, nodes, nil) == reachable

            assert Native.rank(graph, roots, profile, nodes, 6) ===
                     Branches.options(reference, request, profile, nodes, 6)
          end
        end
      end)
    end
  end

  test "a revision never supplies a graph for modified links, gates or choices" do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    root = tree.classes["Shadow"]["start"]
    [key | _] = tree.links[root]
    assert Native.connected(Trees.native_graph(tree), [root], %{key => true}) == MapSet.new([key])

    cut = put_in(tree, [:links, root], [])
    refute Trees.native_graph(cut)
    refute Trees.native_graph(put_in(tree, [:nodes, key, "unlockConstraint"], %{"nodes" => [1]}))
    refute Trees.native_graph(put_in(tree, [:choices, "entwined", "key"], key))
    assert Allocation.reachable(cut, [root], %{key => true}, nil) == MapSet.new()
    assert Branches.options(cut, %{roots: [root]}, profile([key], %{key => 1}), %{}, 1) == []
  end

  test "best path per depth, binary ties, exclusions and repricing within one worker" do
    tree = fixture()
    graph = Native.build(tree)
    keys = ~w(2 10 end)
    equal = profile(keys, %{"2" => 1, "10" => 1, "end" => 1})
    high = %{equal | scores: Map.put(equal.scores, "2", 4)}
    cut = %{high | available: MapSet.delete(high.available, "2")}
    penalty = %{equal | scores: %{"10" => -5, "2" => -2, "end" => 2}}
    changed = put_in(tree, [:links, "start"], ["2"])

    Native.with_cache(fn ->
      assert [%{key: "end", path: ~w(end 10), score: 2, cost: 2}, %{key: "10"}, %{key: "2"}] =
               rank(tree, graph, equal)

      assert [%{key: "2"}, %{path: ~w(end 2)}, %{key: "10"}] = rank(tree, graph, high)
      assert [%{path: ~w(end 10)}, %{key: "10"}] = rank(tree, graph, cut)
      assert [] = rank(tree, graph, penalty)
      assert [%{key: "10"}, %{key: "2"}] = rank(tree, graph, equal, %{}, 1)
      assert [%{path: ~w(10 end 2)}, %{path: ~w(end 2)}, %{key: "2"}] = rank(changed, Native.build(changed), equal)
      assert [%{path: ~w(end 10)} | _] = rank(tree, graph, equal)
    end)
  end

  test "paid sockets do not become roots and multiple implicit starts are excluded" do
    tree = fixture()
    graph = Native.build(tree)
    paid = %{"start" => true, "end" => true, "far" => true}
    roots = ~w(start start other)
    assert Native.connected(graph, roots, paid) == MapSet.new(["far"])
    assert Native.connected(graph, [], paid) == MapSet.new()
    assert Native.connected(graph, roots, %{}) == MapSet.new()
    joined = Map.put(paid, "2", "dex")
    assert Native.connected(graph, roots, joined) == MapSet.new(~w(far end 2))
    prices = profile(~w(leaf), %{"leaf" => 9})
    assert [] = rank(tree, graph, prices, paid)
    assert [%{path: ["leaf"], score: 9, cost: 1}] = rank(tree, graph, prices, joined)
  end

  test "a gate requires both the purchased socket and the exact variant, never a step on the proposed path" do
    tree = fixture()
    graph = Native.build(tree)
    prices = profile(~w(10 gate), %{"gate" => 8})
    assert [] = rank(tree, graph, prices, %{"pick" => "yes"})
    assert [] = rank(tree, graph, prices, %{"10" => true, "pick" => "no"})
    assert [%{path: ["gate"]}] = rank(tree, graph, prices, %{"10" => true, "pick" => "yes"})

    # An allocated gate must go through the full recursive unlock checks.
    refute Native.connected(graph, ["start"], %{"gate" => true})
    refute Native.connected(graph, ["start"], %{"jump" => "extra"})
  end

  test "Entwined Realities still grants a direct radius purchase on each release" do
    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      graph = Trees.native_graph(tree)
      nodes = entwined()["allocated"]
      roots = [tree.classes["Druid"]["start"]]
      prices = profile(["13468"], %{"13468" => 5})
      refute Trees.native_graph(tree, nodes)
      refute Native.rank(graph, roots, prices, nodes, 1)
      refute Native.connected(graph, roots, nodes)
      assert [%{key: "13468", cost: 1}] = Branches.options(tree, %{roots: roots}, prices, nodes, 1)
      asc = Enum.find(tree.classes["Druid"]["ascendancies"], &(&1["id"] == "Druid1"))
      assert "13468" in Allocation.reachable(tree, [asc["start"] | roots], Map.put(nodes, "13468", true), "Druid1")
    end
  end

  test "pricing stays within its search, including nested work and failed calculations" do
    tree = fixture()
    graph = Native.build(tree)
    prices = profile(["2"], %{"2" => 3})
    key = {Native, :profile}
    assert Process.get(key) == nil
    assert [_] = rank(tree, graph, prices)
    assert Process.get(key) == nil

    assert catch_throw(
             Yap.Calculations.with_search_cache(fn ->
               assert [_] = rank(tree, graph, prices)
               previous = Process.get(key)
               assert {^graph, _, _, _, ref} = previous
               assert is_reference(ref)

               Native.with_cache(fn ->
                 assert [_] = rank(tree, graph, %{prices | scores: %{"2" => 10}})
                 refute Process.get(key) === previous
               end)

               assert Process.get(key) === previous
               throw(:stopped)
             end)
           ) == :stopped

    assert Process.get(key) == nil
  end

  test "unknown sockets and unrepresentable scores decline the entire operation" do
    tree = fixture()
    graph = Native.build(tree)
    roots = ["start"]
    paid = %{"2" => true, "unknown" => true}
    refute Native.connected(graph, roots, paid)
    refute Native.connected(graph, ["unknown"], %{})
    refute Native.rank(graph, roots, profile(["unknown"], %{"2" => 1}), %{}, 1)
    refute Native.rank(graph, roots, profile(["2"], %{"2" => 1}), paid, 1)
    refute Native.build(put_in(tree, [:links, "start"], ["unknown"]))

    for score <- [0.25, 2 ** 80, 2 ** 53] do
      prices = profile(~w(2 end), %{"2" => score, "end" => 2})
      refute Native.rank(graph, roots, prices, %{}, 2)
      total = score + 2
      assert Enum.any?(Branches.options(tree, %{roots: roots}, prices, %{}, 2), &(&1.score == total))
    end
  end

  defp rank(tree, graph, profile, nodes \\ %{}, limit \\ 4) do
    result = Native.rank(graph, ["start"], profile, nodes, limit)
    assert result === Branches.options(tree, %{roots: ["start"]}, profile, nodes, limit)
    result
  end

  defp profile(keys, scores), do: %{available: MapSet.new(keys), scores: scores}

  defp fixture do
    nodes = %{
      "start" => %{"out" => ~w(2 10 pick jump)},
      "2" => %{"out" => ~w(end)},
      "10" => %{"out" => ~w(end gate)},
      "end" => %{"out" => ~w(leaf)},
      "leaf" => %{"out" => []},
      "other" => %{"out" => ~w(far)},
      "far" => %{"out" => []},
      "pick" => %{"out" => []},
      "gate" => %{"out" => [], "unlockConstraint" => %{"nodes" => [10, "yes"]}},
      "jump" => %{"out" => []}
    }

    choices = %{
      "owners" => %{"yes" => "pick"},
      "options" => %{"jump" => [%{"key" => "extra", "start" => "other"}]}
    }

    %{nodes: nodes, links: Graph.links(nodes), choices: choices}
  end
end
