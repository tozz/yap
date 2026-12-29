defmodule Yap.Calculations.ClusterBudgetTest do
  use ExUnit.Case, async: true
  alias Yap.Calculations.ClusterBudget

  test "two clusters can beat a stronger single cluster by sharing expensive travel" do
    steps = paths([~w(burst bridge), ~w(cold junction travel), ~w(attack junction travel)])
    scores = %{"burst" => 10, "attack" => 8, "cold" => 7, "travel" => -2}

    assert ClusterBudget.purchases(steps, scores, 1) == []
    assert Enum.sort(ClusterBudget.purchases(steps, scores, 3)) == ~w(bridge burst)
    assert Enum.sort(ClusterBudget.purchases(steps, scores, 4)) == ~w(attack cold junction travel)
    assert ClusterBudget.purchases([], %{}, 123) == []
  end

  test "a radius connection does not double-count the same socket as travel" do
    steps = paths([~w(a b c), ~w(b), ~w(d b c), ~w(x y)])
    scores = %{"a" => 5, "b" => 30, "d" => 8, "x" => 19}

    assert Enum.sort(ClusterBudget.purchases(steps, scores, 3)) == ~w(b x y)
    assert Enum.sort(ClusterBudget.purchases(Enum.reverse(steps), scores, 5)) == ~w(b c d x y)
  end

  test "matches exhaustive purchase sets on a branched forest over every budget and several score distributions" do
    parents = %{a: nil, b: :a, c: :b, d: :b, e: :a, f: nil, g: :f, h: :f, i: :h}
    steps = paths([[:c, :b, :a], [:d, :b, :a], [:e, :a], [:g, :f], [:i, :h, :f]])

    eligible =
      for keys <- subsets(Enum.sort(Map.keys(parents))),
          Enum.all?(keys, &(parents[&1] == nil or parents[&1] in keys)),
          do: keys

    for round <- 1..13, room <- 0..map_size(parents) do
      scores = Map.new(Map.keys(parents), &{&1, :erlang.phash2({round, &1}, 13) - 4})
      rank = fn keys -> {Enum.sum_by(keys, &scores[&1]), -length(keys)} end
      best = eligible |> Enum.filter(&(length(&1) <= room)) |> Enum.max_by(rank)
      actual = ClusterBudget.purchases(steps, scores, room)
      assert Enum.sort(actual) in eligible
      assert rank.(actual) == rank.(best)
    end
  end

  defp paths(paths), do: Enum.map(paths, &%{path: &1})

  defp subsets([]), do: [[]]

  defp subsets([key | rest]) do
    sets = subsets(rest)
    sets ++ Enum.map(sets, &[key | &1])
  end
end
