defmodule Yap.Explore.CharacterSearchesTest do
  use ExUnit.Case, async: true
  alias Yap.Explore.CharacterPlan.{Draft, Search, Searches}
  alias Yap.Users.{Scope, User}

  defp scope, do: Scope.for_user(%User{id: Ecto.UUID.generate()})
  defp draft(s), do: %Draft{owner: s.user.id, class: "Druid", ascendancy: "Druid2", style: "melee"}

  defp start(opts \\ []) do
    parent = self()

    run = fn scope, d, version, publish ->
      send(parent, {:started, self(), scope.user.id, d.owner, version})
      work(parent, publish)
    end

    start_supervised!({Searches, [name: nil, run: run] ++ opts})
  end

  defp work(parent, publish) do
    receive do
      {:checking, result} ->
        :ok = publish.(%Search{stage: :alternative}, result)
        send(parent, :reported)
        work(parent, publish)

      {:publish, result} ->
        :ok = publish.(%Search{stage: :refining}, result)
        send(parent, :reported)
        work(parent, publish)

      :link ->
        caller = self()

        Yap.Calculations.compare(
          [1, 2, 3],
          fn _ ->
            send(parent, {:worker, self(), caller})

            receive do
              :stop -> :ok
            end
          end,
          3
        )

      {:return, value} ->
        value

      :fail ->
        raise "unavailable"
    end
  end

  defp result(label), do: %{choices: [label], fallback: nil, issues: []}

  defp watch(s, id, server) do
    parent = self()
    start_supervised!({Task, fn -> send(parent, {:done, Searches.follow(s, id, parent, server)}) end})
  end

  test "a running search is unique to its owner and a detached listener can safely return" do
    server = start()
    s = scope()
    stranger = scope()
    d = draft(s)
    owner = d.owner

    assert {:error, :unavailable} = Searches.start(stranger, d, 4, server)
    assert {:error, :unavailable} = Searches.start(nil, d, 4, server)
    assert {:error, :style} = Searches.start(s, %{d | style: nil}, 4, server)
    assert {:ok, %{id: id, status: :running}} = Searches.start(s, d, 4, server)
    assert_receive {:started, pid, ^owner, ^owner, 4}, 1_000
    assert {:ok, %{id: ^id}} = Searches.start(s, d, 4, server)
    assert {:error, :running} = Searches.start(s, %{d | level: 50}, 4, server)
    assert {:error, :running} = Searches.start(s, d, 5, server)
    assert Searches.latest(stranger, server) == nil
    assert Searches.latest(nil, server) == nil

    for other <- [stranger, nil] do
      assert {:error, :unavailable} = Searches.get(other, id, server)
      assert {:error, :unavailable} = Searches.finish(other, id, server)
      assert {:error, :unavailable} = Searches.discard(other, id, server)
    end

    assert {:error, :not_ready} = Searches.finish(s, id, server)
    watcher = watch(s, id, server)
    assert_receive {:search_progress, ^id, %{result: nil}}, 1_000
    first = result(:first)
    send(pid, {:publish, first})
    assert_receive {:search_progress, ^id, %{result: ^first}}, 1_000
    ref = Process.monitor(watcher)
    stop_supervised!(Task)
    assert_receive {:DOWN, ^ref, :process, ^watcher, _}, 1_000
    send(pid, {:return, {:ok, result(:better)}})
    watch(s, id, server)
    assert_receive {:done, {:ok, %{status: :ready, result: %{choices: [:better]}}}}, 1_000
    assert %{id: ^id, status: :ready} = Searches.latest(s, server)
    assert :ok = Searches.finish(s, id, server)
    assert :ok = Searches.discard(s, id, server)
    assert Searches.latest(s, server) == nil
  end

  test "finish returns only verified results, releases the linked workers and starts the next account" do
    server = start()
    s = scope()
    next = scope()
    withdrawn = scope()
    {:ok, %{id: id}} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    {:ok, pending} = Searches.start(withdrawn, draft(withdrawn), 2, server)
    assert pending.status == :queued
    assert :ok = Searches.discard(withdrawn, pending.id, server)
    assert {:ok, %{status: :queued, id: second}} = Searches.start(next, draft(next), 3, server)
    refute_received {:started, _, _, _, 3}
    send(pid, {:publish, result(:first)})
    send(pid, :link)
    assert_receive {:worker, worker, ^pid}, 1_000
    ref = Process.monitor(worker)
    assert :ok = Searches.finish(s, id, server)
    assert_receive {:DOWN, ^ref, :process, ^worker, _}, 1_000
    assert_receive {:started, other, _, _, 3}, 1_000
    assert {:ok, %{status: :ready, result: %{choices: [:first]}, reason: :early}} = Searches.get(s, id, server)
    assert {:error, :unavailable} = Searches.discard(s, second, server)
    ref = Process.monitor(other)
    assert :ok = Searches.discard(next, second, server)
    assert_receive {:DOWN, ^ref, :process, ^other, _}, 1_000
    refute_received {:started, _, _, _, 2}
  end

  test "a stale collection invalidates partial results, and old messages cannot affect the next run" do
    server = start()
    s = scope()
    {:ok, first} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    watch(s, first.id, server)
    send(pid, {:publish, result(:stale)})
    send(pid, {:return, {:error, :stale}})
    assert_receive {:done, {:ok, %{status: :failed, result: nil, reason: :stale}}}, 1_000
    {:ok, %{id: id}} = Searches.start(s, draft(s), 2, server)
    assert_receive {:started, pid, _, _, 2}, 1_000
    send(server, {:expire, s.user.id, first.id})
    send(server, {:deadline, first.id})
    assert {:error, :unavailable} = Searches.discard(s, first.id, server)
    assert {:error, :unavailable} = Searches.finish(s, first.id, server)
    assert %{status: :running, id: ^id} = Searches.latest(s, server)
    send(pid, {:publish, result(:new)})
    assert_receive :reported, 1_000
    assert_receive :reported, 1_000
    send(server, {:deadline, id})
    assert {:ok, %{status: :ready, reason: :timeout, result: %{choices: [:new]}}} = Searches.get(s, id, server)
  end

  test "timeouts without a result fail, then expire and notify My builds" do
    server = start(limit: 100, retention: 300)
    s = scope()
    Searches.subscribe(s)
    {:ok, job} = Searches.start(s, draft(s), 1, server)
    assert_receive :character_search_changed, 1_000
    assert_receive :character_search_changed, 1_000
    assert {:ok, %{status: :failed, result: nil, reason: :timeout}} = Searches.get(s, job.id, server)
    assert_receive :character_search_changed, 1_000
    assert Searches.latest(s, server) == nil
  end

  test "a failure does not leak inputs to the listener or leave the queue stuck" do
    server = start()
    s = scope()
    {:ok, job} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    watch(s, job.id, server)
    send(pid, :fail)
    assert_receive {:done, {:ok, %{status: :failed, reason: :interrupted, result: nil}}}, 1_000
    assert {:ok, %{status: :running}} = Searches.start(s, draft(s), 2, server)
  end

  test "a cancelled worker can finish its in-flight read before the next search starts" do
    server = start()
    s = scope()
    {:ok, job} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    ref = Process.monitor(pid)
    assert :ok = Searches.discard(s, job.id, server)
    send(pid, {:publish, result(:outdated)})
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000
    refute_received :reported
    assert Searches.latest(s, server) == nil
  end

  test "a database interruption keeps the last checked choice and a full queue cannot replace it" do
    server = start()
    s = scope()
    {:ok, job} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    watch(s, job.id, server)
    send(pid, {:publish, result(:checked)})
    send(pid, {:return, {:error, :database}})
    assert_receive {:done, {:ok, %{status: :ready, reason: :database, result: %{choices: [:checked]}}}}, 1_000

    active = scope()
    assert {:ok, %{status: :running}} = Searches.start(active, draft(active), 2, server)
    assert_receive {:started, _, _, _, 2}, 1_000

    for _ <- 1..8 do
      waiting = scope()
      assert {:ok, %{status: :queued}} = Searches.start(waiting, draft(waiting), 3, server)
    end

    assert {:error, :busy} = Searches.start(s, draft(s), 4, server)
    assert {:ok, %{status: :ready, result: %{choices: [:checked]}}} = Searches.get(s, job.id, server)
  end

  test "the library and edit flow stay available if the search server goes away" do
    server = start()
    s = scope()
    {:ok, job} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, _, _, _, 1}, 1_000
    watch(s, job.id, server)
    assert_receive {:search_progress, _, _}, 1_000
    stop_supervised!(Searches)
    assert_receive {:done, {:error, :interrupted}}, 1_000
    assert Searches.latest(s, server) == nil
    assert {:error, :interrupted} = Searches.start(s, draft(s), 1, server)
    assert {:error, :interrupted} = Searches.discard(s, job.id, server)
  end

  test "a normal server restart also stops the coordinator and linked calculation workers" do
    server = start()
    s = scope()
    {:ok, _} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    send(pid, :link)
    assert_receive {:worker, child, ^pid}, 1_000
    coordinator = Process.monitor(pid)
    worker = Process.monitor(child)
    GenServer.stop(server, :normal)
    assert_receive {:DOWN, ^coordinator, :process, ^pid, _}, 1_000
    assert_receive {:DOWN, ^worker, :process, ^child, _}, 1_000
  end

  test "restarting the calculation supervisor keeps the queue and completed previews" do
    workers = {Task.Supervisor, name: __MODULE__.Workers}
    start_supervised!(workers, id: :workers)
    server = start(supervisor: __MODULE__.Workers)
    current = scope()
    waiting = scope()
    {:ok, first} = Searches.start(current, draft(current), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    send(pid, {:publish, result(:checked)})
    assert_receive :reported, 1_000
    assert {:ok, %{status: :queued}} = Searches.start(waiting, draft(waiting), 2, server)
    watch(current, first.id, server)
    stop_supervised!(:workers)
    assert_receive {:done, {:ok, %{status: :ready, reason: :interrupted, result: %{choices: [:checked]}}}}, 1_000
    assert %{status: :queued} = Searches.latest(waiting, server)
    start_supervised!(workers, id: :workers)
    assert_receive {:started, _, _, _, 2}, 1_000
    assert %{status: :ready} = Searches.latest(current, server)
  end

  test "a selected preview survives re-ranking, uses its improved tree and stays scoped to the job" do
    server = start()
    s = scope()
    {:ok, job} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    chosen = %{plan: %{"id" => "original"}, score: 2}
    refined = %{chosen | score: 5}
    better = %{plan: %{"id" => "competing"}, score: 4}

    publish = fn choice ->
      send(pid, {:publish, result(choice)})
      assert_receive :reported, 1_000
    end

    publish.(chosen)
    assert {:ok, %{result: %{choices: [^chosen]}}} = Searches.get(s, job.id, server)
    publish.(better)
    # The listener and a second tab can both fetch before the click
    # from the original render reaches this process.
    for _ <- 1..3, do: assert({:ok, %{result: %{choices: [^better]}}} = Searches.get(s, job.id, server))
    assert {:error, :unavailable} = Searches.keep(scope(), job.id, "original", server)
    assert {:error, :stale} = Searches.keep(s, job.id, "invented", server)
    assert :ok = Searches.keep(s, job.id, "original", server)
    assert {:ok, %{result: %{choices: [^better, ^chosen]}}} = Searches.get(s, job.id, server)
    publish.(refined)
    assert {:ok, %{result: %{choices: [^refined]}}} = Searches.get(s, job.id, server)
    publish.(better)
    assert :ok = Searches.finish(s, job.id, server)
    assert {:ok, %{status: :ready, result: %{choices: [^better, ^refined]}}} = Searches.get(s, job.id, server)
    assert :ok = Searches.keep(s, job.id, "competing", server)
    assert {:ok, %{result: %{choices: [^better, ^refined]}}} = Searches.get(s, job.id, server)
    assert {:error, :stale} = Searches.keep(s, job.id, "invented", server)
  end

  test "changing the selection only keeps the last pick outside the result" do
    server = start()
    s = scope()
    {:ok, job} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    [a, b, c] = for id <- ~w(a b c), do: %{plan: %{"id" => id}}

    for item <- [a, b] do
      send(pid, {:publish, result(item)})
      assert_receive :reported, 1_000
      assert :ok = Searches.keep(s, job.id, item.plan["id"], server)
    end

    watch(s, job.id, server)
    assert_receive {:search_progress, _, _}, 1_000
    send(pid, {:return, {:ok, result(c)}})
    assert_receive {:done, {:ok, %{result: %{choices: [^c, ^b]}}}}, 1_000
  end

  test "a drop-only preview cannot finish in the middle of checking its alternative" do
    server = start()
    s = scope()
    {:ok, job} = Searches.start(s, draft(s), 1, server)
    assert_receive {:started, pid, _, _, 1}, 1_000
    send(pid, {:checking, result(:drop)})
    assert_receive :reported, 1_000
    assert {:ok, %{result: %{choices: [:drop]}}} = Searches.get(s, job.id, server)
    assert {:error, :not_ready} = Searches.finish(s, job.id, server)
    send(pid, {:publish, %{result(:drop) | fallback: :available}})
    assert_receive :reported, 1_000
    assert :ok = Searches.finish(s, job.id, server)
    assert {:ok, %{result: %{fallback: :available}, reason: :early}} = Searches.get(s, job.id, server)
  end
end
