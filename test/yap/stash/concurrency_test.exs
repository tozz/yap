defmodule Yap.Stash.ConcurrencyTest do
  use ExUnit.Case, async: false
  import Yap.ConcurrentTransactions
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Yap.{Builds, Explore, Repo, Stash}
  alias Yap.Explore.Collection
  alias Yap.Stash.{Rollover, Season}

  setup do
    scope = Sandbox.unboxed_run(Repo, &user_scope_fixture/0)
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete!(scope.user) end) end)
    %{scope: scope}
  end

  test "a transfer cannot erase an acknowledged collection edit", %{scope: scope} do
    {collection, review} =
      Sandbox.unboxed_run(Repo, fn ->
        ws = workspace(scope)
        {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
        {:ok, review} = Rollover.preview(scope, ws.stash, :transfer)
        {Collection.load(scope, ws.plan), review}
      end)

    spare = Ecto.UUID.generate()
    edited = %{collection | items: Map.put(collection.items, spare, item(ring()))}

    result =
      competing_write(
        fn -> assert {:ok, _} = Collection.store(scope, edited) end,
        fn -> Rollover.confirm(scope, review) end
      )

    assert result == {:error, :stale}

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, %{rows: rows}} = Stash.open(scope)
      assert length(rows) == 2 and Enum.any?(rows, &(&1.id == spare))
    end)
  end

  test "unequip waits for a pending guide save and rejects an out-of-date confirmation", %{scope: scope} do
    {plan, row} =
      Sandbox.unboxed_run(Repo, fn ->
        ws = workspace(scope)
        {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
        {:ok, %{rows: [row]}} = Stash.open(scope)
        {ws.plan, row}
      end)

    result =
      competing_write(
        fn -> assert {:ok, 2} = Builds.save(scope, Map.put(plan, "name", "Renamed build")) end,
        fn -> Stash.change(scope, row.pin, {:release, row.id}) end
      )

    assert result == {:error, :stale}

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, %{rows: [fresh]}} = Stash.open(scope)
      assert [%{name: "Renamed build", slot: "main1"}] = fresh.used
      assert {:ok, _} = Stash.change(scope, fresh.pin, {:release, fresh.id})
    end)
  end

  test "a new build waiting for rollover opens in the new season", %{scope: scope} do
    {plan, review} =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, review} = Rollover.preview(scope, Season.active(scope), {:start, "New", :archive})
        {shadow(), review}
      end)

    result =
      competing_write(
        fn -> assert {:ok, _} = Rollover.confirm(scope, review) end,
        fn -> Builds.save(scope, plan) end
      )

    assert result == {:ok, 1}

    Sandbox.unboxed_run(Repo, fn ->
      assert %Season{name: "New", active: true} = Season.for_build(scope, plan["id"])
    end)
  end
end
