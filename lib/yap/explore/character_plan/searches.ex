defmodule Yap.Explore.CharacterPlan.Searches do
  @moduledoc """
  Account-owned, short-lived searches for a single YAP server. Only one
  background calculation runs at a time. A LiveView follows the job and
  may go away without interrupting the calculation or keeping a lock.
  """
  use GenServer

  alias Yap.Explore.{CharacterPlan, Collection}
  alias Yap.Stash.Season
  alias Yap.Explore.CharacterPlan.{Draft, Job, Style}
  alias Yap.Users.{Scope, User}

  @limit :timer.minutes(5)
  @retention :timer.minutes(30)
  @stop_grace 150
  @max_waiting 8
  @restart "character:server-restarted"

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def start(scope, draft, version, server \\ __MODULE__)

  def start(%Scope{user: %{id: owner}} = scope, %Draft{owner: owner} = draft, version, server) when is_binary(owner) do
    with :ok <- Style.ready(draft) do
      # An old job may be queued or between checkpoints, with no tab
      # left to retire it. The ID guards a simultaneous replacement.
      stale_id =
        case latest(scope, server) do
          %{status: :stale, id: id} -> id
          _ -> nil
        end

      call(server, {:start, draft, version, stale_id})
    end
  end

  def start(_, _, _, _), do: {:error, :unavailable}

  def latest(scope, server \\ __MODULE__)

  def latest(%Scope{user: %{id: owner}} = scope, server) when is_binary(owner) do
    case call(server, {:latest, owner}) do
      {summary, revision, version} ->
        if stale?(scope, revision, version), do: %{summary | status: :stale}, else: summary

      _ ->
        nil
    end
  end

  def latest(_, _), do: nil

  defp stale?(scope, revision, {_, _} = version) do
    not Collection.current?(scope, revision, version)
  rescue
    # A connection outage must never discard a valid search.
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> false
  end

  defp stale?(_, _, _), do: false

  # A tab can receive a submit just before the PubSub update that closes
  # its preview. Require the exact finished choice, then recheck it against
  # the current collection in the normal save transaction.
  def save(scope, id, choice, name, progression \\ nil)

  def save(%Scope{user: %{id: owner}} = scope, id, choice, name, progression)
      when is_binary(owner) and is_binary(id) do
    # Two directions have different build IDs. Claim the search across
    # lookup, account transaction and retirement, even for progression saves.
    run = fn -> save_choice(scope, id, choice, name, progression) end

    case :global.trans({{__MODULE__, owner, id}, self()}, run, [node()], 0) do
      :aborted -> {:error, :saving}
      result -> result
    end
  end

  def save(_, _, _, _, _), do: {:error, :stale}

  defp save_choice(scope, id, choice, name, progression) do
    case get(scope, id) do
      {:ok, %Job{status: :ready, result: results, draft: draft}} ->
        with true <- choice in results.choices or {:error, :stale},
             {:ok, _} = saved <- CharacterPlan.save(scope, draft, choice, name, progression) do
          discard(scope, id)
          saved
        end

      _ ->
        {:error, :stale}
    end
  end

  def get(scope, id, server \\ __MODULE__), do: request(scope, id, server, :get)
  def keep(scope, id, choice, server \\ __MODULE__), do: request(scope, id, server, {:keep, choice})
  def finish(scope, id, server \\ __MODULE__), do: request(scope, id, server, :finish)
  def discard(scope, id, server \\ __MODULE__), do: request(scope, id, server, :discard)

  defp request(%Scope{user: %{id: owner}}, id, server, action) when is_binary(owner) and is_binary(id) do
    call(server, {action, owner, id})
  end

  defp request(_, _, _, _), do: {:error, :unavailable}

  # Saved builds and drafts are still usable during a search supervisor
  # restart. The in-memory previews disappear with the old process.
  defp call(server, message) do
    GenServer.call(server, message)
  catch
    :exit, {reason, {GenServer, :call, _}} when reason in [:noproc, :shutdown, :normal, :killed] ->
      {:error, :interrupted}
  end

  def subscribe(%Scope{user: %{id: owner}}) when is_binary(owner) do
    Phoenix.PubSub.subscribe(Yap.PubSub, @restart)
    Phoenix.PubSub.subscribe(Yap.PubSub, library(owner))
  end

  defp library(owner), do: "character:#{owner}"
  defp topic(owner, id), do: "character:#{owner}:#{id}"

  # Subscribe before reading the snapshot to include a concurrent finish.
  # PubSub carries only the id. Read all private data via the caller's scope.
  def follow(%Scope{user: %{id: owner}} = scope, id, listener, server \\ __MODULE__) do
    ref = Process.monitor(server)
    Phoenix.PubSub.subscribe(Yap.PubSub, topic(owner, id))

    try do
      receive_updates(scope, id, listener, server, ref)
    after
      Process.demonitor(ref, [:flush])
      Phoenix.PubSub.unsubscribe(Yap.PubSub, topic(owner, id))
    end
  end

  defp receive_updates(scope, id, listener, server, ref) do
    case get(scope, id, server) do
      {:ok, %Job{status: status} = job} when status in [:queued, :running] ->
        send(listener, {:search_progress, id, job})

        receive do
          {:search_changed, ^id} -> receive_updates(scope, id, listener, server, ref)
          {:DOWN, ^ref, :process, _, _} -> {:error, :interrupted}
        end

      done ->
        done
    end
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    rounds = Application.get_env(:yap, __MODULE__, [])[:rounds] || :infinity

    # A coordinator restart also loses retention timers. Existing library
    # and preview tabs must recheck their links against the empty server.
    if Keyword.get(opts, :name, __MODULE__) == __MODULE__ do
      Phoenix.PubSub.local_broadcast(Yap.PubSub, @restart, :character_search_changed)
    end

    {:ok,
     %{
       jobs: %{},
       waiting: :queue.new(),
       active: nil,
       supervisor: Keyword.get(opts, :supervisor, Yap.Calculations.Supervisor),
       limit: Keyword.get(opts, :limit, @limit),
       retention: Keyword.get(opts, :retention, @retention),
       run:
         Keyword.get(opts, :run, fn scope, draft, version, report ->
           CharacterPlan.search(scope, draft, version, rounds, report)
         end)
     }}
  end

  @impl true
  def terminate(_, %{active: %{task: task}}), do: Task.shutdown(task, :brutal_kill)
  def terminate(_, %{active: %{stopping: task}}), do: Task.shutdown(task, :brutal_kill)
  def terminate(_, _), do: :ok

  @impl true
  def handle_call({:start, draft, version, stale_id}, _, state) do
    owner = draft.owner
    previous = state.jobs[owner]
    queued = match?(%Job{status: :queued}, previous)

    cond do
      previous && previous.id != stale_id && Job.running?(previous) ->
        if previous.draft == draft and previous.version == version do
          apply_action(:get, previous, state)
        else
          {:reply, {:error, :running}, state}
        end

      not queued and :queue.len(state.waiting) >= @max_waiting ->
        {:reply, {:error, :busy}, state}

      true ->
        # Do not lose a resumable draft on a rejected submission. A
        # replacement for a queued job keeps its existing place in line.
        if previous, do: notify(previous)
        state = if match?(%Job{status: :running}, previous), do: stop_worker(state), else: state
        waiting = if queued, do: state.waiting, else: :queue.in(owner, state.waiting)
        job = %Job{id: Ecto.UUID.generate(), draft: draft, version: version}
        next = %{state | jobs: Map.put(state.jobs, owner, job), waiting: waiting}
        next = dispatch(next)
        if next.jobs[owner].status == :queued, do: announce(job)
        {:reply, {:ok, next.jobs[owner]}, next}
    end
  end

  def handle_call({:latest, owner}, _, state) do
    job = state.jobs[owner]
    {:reply, job && {Job.summary(job), job.draft.gear_revision, job.version}, state}
  end

  def handle_call(
        {:publish, id, progress, result},
        {pid, _},
        %{active: %{id: id, task: %{pid: pid}, owner: owner}} = state
      ) do
    previous = state.jobs[owner]
    job = Job.checkpoint(previous, progress, result)
    active = state.active

    # Store every checkpoint for early finish. Coalesce ordinary visual
    # updates but always announce the first direction or a better tree.
    tell =
      job.elapsed - active.sent >= 350 or job.progress.stage != previous.progress.stage or
        job.progress.improved != previous.progress.improved or Job.ready?(job) != Job.ready?(previous)

    if tell, do: notify(job)
    active = if tell, do: %{active | sent: job.elapsed}, else: active
    {:reply, :ok, %{state | active: active, jobs: Map.put(state.jobs, owner, job)}}
  end

  def handle_call({:publish, _, _, _}, _, state), do: {:reply, :discarded, state}

  def handle_call({action, owner, id}, _, state) do
    case state.jobs[owner] do
      %Job{id: ^id} = job -> apply_action(action, job, state)
      _ -> {:reply, {:error, :unavailable}, state}
    end
  end

  defp apply_action(:get, job, state) do
    view = Job.view(job)
    {:reply, {:ok, view}, put_in(state.jobs[job.draft.owner], Job.remember(job, view))}
  end

  defp apply_action({:keep, choice}, job, state) do
    case Job.keep(job, choice) do
      {:ok, kept} -> {:reply, :ok, put_in(state.jobs[job.draft.owner], kept)}
      :error -> {:reply, {:error, :stale}, state}
    end
  end

  defp apply_action(:discard, job, state), do: {:reply, :ok, remove(state, job)}

  defp apply_action(:finish, job, state) do
    cond do
      not Job.running?(job) -> {:reply, :ok, state}
      not Job.finishable?(job) -> {:reply, {:error, :not_ready}, state}
      true -> {:reply, :ok, complete(state, {:error, :early})}
    end
  end

  @impl true
  def handle_info({ref, result}, %{active: %{task: %{ref: ref}}} = state) do
    {:noreply, complete(state, result)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{active: %{task: %{ref: ref}}} = state) do
    {:noreply, complete(state, {:error, :interrupted})}
  end

  def handle_info({:deadline, id}, %{active: %{id: id}} = state) do
    {:noreply, complete(state, {:error, :timeout})}
  end

  def handle_info({:stop, ref}, %{active: %{stopping: %{ref: ref, pid: pid}}} = state) do
    Process.exit(pid, :kill)
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{active: %{stopping: %{ref: ref}, timer: timer}} = state) do
    Process.cancel_timer(timer)
    {:noreply, dispatch(%{state | active: nil})}
  end

  def handle_info({:expire, owner, id}, state) do
    case state.jobs[owner] do
      %Job{id: ^id} = job -> {:noreply, remove(state, job)}
      _ -> {:noreply, state}
    end
  end

  def handle_info(:retry_dispatch, %{active: :restarting} = state) do
    {:noreply, dispatch(%{state | active: nil})}
  end

  # Discard late messages from cancelled tasks and superseded timers.
  def handle_info(_, state), do: {:noreply, state}

  defp dispatch(%{active: nil} = state) do
    case :queue.out(state.waiting) do
      {{:value, owner}, waiting} ->
        job = Job.begin(state.jobs[owner])

        case launch(job, state.supervisor, state.run) do
          %Task{} = task ->
            deadline = Process.send_after(self(), {:deadline, job.id}, state.limit)
            active = %{task: task, id: job.id, owner: owner, deadline: deadline, sent: 0}
            announce(job)
            %{state | active: active, jobs: Map.put(state.jobs, owner, job), waiting: waiting}

          :restarting ->
            # A worker DOWN may arrive before the calculation supervisor
            # is back. Keep the queue and completed previews intact.
            Process.send_after(self(), :retry_dispatch, 200)
            %{state | active: :restarting}
        end

      {:empty, _} ->
        state
    end
  end

  defp dispatch(state), do: state

  defp launch(%Job{id: id, draft: draft, version: version}, supervisor, run) do
    server = self()
    scope = Scope.for_user(%User{id: draft.owner})

    # Keep the coordinator linked so a restart also terminates its workers.
    Task.Supervisor.async(supervisor, fn ->
      Process.flag(:priority, :low)

      try do
        Season.subscribe(scope)

        run.(scope, draft, version, fn progress, result ->
          # Only revisit the database after an account-scoped change.
          # The worker may keep running after all listeners disconnect.
          receive do
            :stash_changed ->
              if stale?(scope, draft.gear_revision, version), do: throw(:stale)
          after
            0 -> :ok
          end

          case GenServer.call(server, {:publish, id, progress, result}) do
            :ok -> :ok
            :discarded -> throw(:discarded)
          end
        end)
      rescue
        _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :database}
      catch
        :throw, :stale -> {:error, :stale}
        _, _ -> {:error, :interrupted}
      end
    end)
  catch
    :exit, {reason, {GenServer, :call, _}} when reason in [:noproc, :shutdown, :normal, :killed] -> :restarting
  end

  defp complete(state, result) do
    %{owner: owner, id: id} = state.active
    job = Job.complete(state.jobs[owner], result)
    Process.send_after(self(), {:expire, owner, id}, state.retention)

    state =
      case result do
        {:error, reason} when reason in [:early, :timeout] -> stop_worker(state)
        _ -> release(state)
      end

    announce(job)
    dispatch(%{state | jobs: Map.put(state.jobs, owner, job)})
  end

  defp remove(state, job) do
    owner = job.draft.owner
    state = if job.status == :running, do: stop_worker(state), else: state
    announce(job)
    dispatch(%{state | jobs: Map.delete(state.jobs, owner), waiting: :queue.delete(owner, state.waiting)})
  end

  defp release(%{active: active} = state) do
    Process.cancel_timer(active.deadline)
    Process.demonitor(active.task.ref, [:flush])
    %{state | active: nil}
  end

  # Invalidate the job immediately. Let a worker checking out the stash
  # finish that read and stop at its next checkpoint. Hold the queue slot
  # until it exits, with a hard stop for a long CPU pass and its children.
  defp stop_worker(%{active: active} = state) do
    Process.cancel_timer(active.deadline)
    timer = Process.send_after(self(), {:stop, active.task.ref}, @stop_grace)
    %{state | active: %{stopping: active.task, timer: timer}}
  end

  defp announce(job) do
    Phoenix.PubSub.broadcast(Yap.PubSub, library(job.draft.owner), :character_search_changed)
    notify(job)
  end

  defp notify(job) do
    Phoenix.PubSub.broadcast(Yap.PubSub, topic(job.draft.owner, job.id), {:search_changed, job.id})
  end
end
