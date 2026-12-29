defmodule Yap.Explore.CharacterPlan.Job do
  @moduledoc false

  alias Yap.Explore.CharacterPlan.Search

  @derive {Inspect, only: [:id, :status]}
  defstruct [:id, :draft, :version, :started, :reason, status: :queued, elapsed: 0, progress: %Search{}, result: nil]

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
    %{job | progress: progress, result: result, elapsed: elapsed(job)}
  end

  def complete(job, {:ok, result}) do
    %{job | status: :ready, result: result, elapsed: elapsed(job)}
  end

  def complete(job, {:error, reason}) when reason in [:timeout, :interrupted, :database, :early] do
    if ready?(job) do
      %{job | status: :ready, reason: reason, elapsed: elapsed(job)}
    else
      fail(job, reason)
    end
  end

  def complete(job, {:error, reason}), do: fail(job, reason)

  defp fail(job, reason) do
    %{job | status: :failed, result: nil, reason: reason, elapsed: elapsed(job)}
  end
end
