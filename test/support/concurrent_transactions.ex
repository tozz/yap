defmodule Yap.ConcurrentTransactions do
  @moduledoc false
  alias Ecto.Adapters.SQL.Sandbox
  alias Yap.Repo
  import ExUnit.Assertions

  # Hold the first write open until PostgreSQL confirms the second is blocked.
  def competing_write(first, second) do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, task} =
        Repo.transact(fn ->
          first.()
          parent = self()

          task =
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
                send(parent, {:backend, pid})
                second.()
              end)
            end)

          assert_receive {:backend, pid}, 5_000
          wait_for_lock(pid, System.monotonic_time(:millisecond) + 5_000)
          {:ok, task}
        end)

      Task.await(task)
    end)
  end

  defp wait_for_lock(pid, deadline) do
    %{rows: [[waiting]]} = Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid])

    unless waiting do
      assert System.monotonic_time(:millisecond) < deadline, "the second writer did not wait for the first"
      Process.sleep(5)
      wait_for_lock(pid, deadline)
    end
  end
end
