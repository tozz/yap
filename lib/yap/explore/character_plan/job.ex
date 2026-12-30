defmodule Yap.Explore.CharacterPlan.Job do
  @moduledoc false

  alias Yap.Explore.CharacterPlan.Search

  @derive {Inspect, only: [:id, :status]}
  defstruct [
    :id,
    :draft,
    :version,
    :started,
    :reason,
    :kept,
    offered: [],
    status: :queued,
    elapsed: 0,
    progress: %Search{},
    result: nil
  ]

  def running?(job), do: job.status in [:queued, :running]

  def ready?(%{result: %{choices: [_ | _]}}), do: true
  def ready?(_), do: false

  def finishable?(%{progress: %{stage: :alternative}}), do: false
  def finishable?(job), do: ready?(job)

  def summary(job) do
    %{id: job.id, status: job.status, class: job.draft.class, ascendancy: job.draft.ascendancy}
  end

  def elapsed(%{started: nil}), do: 0
  def elapsed(%{started: started}), do: System.monotonic_time(:millisecond) - started

  def begin(job), do: %{job | status: :running, started: System.monotonic_time(:millisecond)}

  def checkpoint(job, progress, result) do
    update(%{job | progress: progress}, result)
  end

  def complete(job, {:ok, result}) do
    job |> update(result) |> finish(nil)
  end

  def complete(job, {:error, reason}) when reason in [:timeout, :interrupted, :database, :early] do
    if ready?(job) do
      finish(job, reason)
    else
      fail(job, reason)
    end
  end

  def complete(job, {:error, reason}), do: fail(job, reason)

  # Freeze the exact choices eligible for saving. A second tab processing
  # an earlier progress report can no longer displace the retained plan.
  defp finish(job, reason) do
    %{view(job) | status: :ready, reason: reason, elapsed: elapsed(job)}
  end

  defp fail(job, reason) do
    %{job | status: :failed, result: nil, kept: nil, offered: [], reason: reason, elapsed: elapsed(job)}
  end

  # Keep a bounded history by ID. The listener may fetch a replacement
  # before LiveView processes a click. Repeated reads by the listener or
  # another tab must not flush the previous shortlist.
  def remember(%{status: :running} = job, %{result: %{choices: choices}}) do
    recent =
      (choices ++ job.offered)
      |> Enum.uniq_by(fn
        %{plan: %{"id" => id}} -> id
        other -> other
      end)
      |> Enum.take(34)

    %{job | offered: recent}
  end

  def remember(job, _), do: job

  def keep(%{status: :ready, result: %{choices: choices}} = job, id) when is_binary(id) do
    if find(choices, id), do: {:ok, job}, else: :error
  end

  def keep(%{result: %{choices: choices}} = job, id) when is_binary(id) do
    case find(choices, id) || find(job.offered, id) do
      nil -> :error
      choice -> {:ok, %{job | kept: choice}}
    end
  end

  def keep(_, _), do: :error

  def view(job) do
    shown = %{job | offered: []}

    if job.kept && is_nil(find(job.result.choices, job.kept.plan["id"])) do
      update_in(shown.result.choices, &(&1 ++ [job.kept]))
    else
      shown
    end
  end

  defp update(job, result) do
    kept = if job.kept, do: find(result.choices, job.kept.plan["id"]) || job.kept
    %{job | result: result, kept: kept, elapsed: elapsed(job)}
  end

  defp find(choices, id), do: Enum.find(choices, &match?(%{plan: %{"id" => ^id}}, &1))
end
