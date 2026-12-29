defmodule Yap.Calculations.Mechanics.Coverage do
  @moduledoc """
  Compare game records by stable source identity after each data sync.
  Compare same-patch replacements against the previous pins if possible.
  Incomplete releases remain pending. A review failure cannot roll back
  an import, hide an older snapshot, or prevent an artwork retry.
  """
  alias Yap.Calculations.Mechanics.Catalogue
  require Logger

  def before_sync do
    Catalogue.pins()
  rescue
    error ->
      Logger.warning("Could not read the previous mechanics inventory (#{inspect(error.__struct__)}).")
      nil
  end

  def after_sync(before, opts \\ []) do
    refresh(Catalogue.pins(), before, opts, &review/2)
  rescue
    error ->
      Logger.warning("Could not refresh the mechanics inventory (#{inspect(error.__struct__)}).")
      # No releases have been inspected. In particular, do not mark
      # the pre-sync inventory as reviewed on the first attempt.
      {:error, nil}
  end

  # Keep the last good pin for a failed release and retry it next time.
  # A failure during an initial review must also cause a retry, even
  # when the snapshot already existed before the first sync.
  @doc false
  def refresh(pins, before, opts, run) do
    outcomes =
      Map.new(comparisons(pins, before, opts), fn {pin, previous} ->
        {pin.tree, inspect_release(pin, previous, run)}
      end)

    saved = Map.new(before || [], &{&1.tree, &1})
    status = if :error in Map.values(outcomes), do: :error, else: :ok

    retained =
      Enum.flat_map(pins, fn pin ->
        prior = saved[pin.tree]

        case outcomes[pin.tree] do
          :error when prior in [nil, pin] -> []
          :error -> [prior]
          # Gems and gear can publish hours apart. Keep comparing against
          # the last complete pair while the next release is incomplete.
          :pending when not is_nil(prior) -> [prior]
          _ -> [pin]
        end
      end)

    {status, retained}
  end

  defp inspect_release(pin, previous, run) do
    overview = run.(pin, previous)
    log = summary(overview)

    if overview.regressions == [] and overview.drift == [] and not overview.validation_required do
      Logger.info(log)
    else
      Logger.warning(log)
    end

    if overview.pending == [], do: :ok, else: :pending
  rescue
    error ->
      Logger.warning("Mechanics review failed for #{pin.version} (#{inspect(error.__struct__)}).")
      :error
  end

  def comparisons(pins, before, opts \\ []) do
    saved = Map.new(before || [], &{&1.tree, &1})

    for pin <- pins, old = saved[pin.tree] || :absent, opts[:all] || pin != old do
      if old not in [:absent, pin] and Catalogue.missing(old) == [] and
           (old.gems != pin.gems or old.scaling == pin.scaling) do
        {pin, old}
      else
        {pin, previous(pins, pin)}
      end
    end
  end

  def previous(pins, pin) do
    List.first(predecessors(pins, pin))
  end

  defp predecessors(pins, pin) do
    pins
    |> Enum.drop_while(&(&1.tree != pin.tree))
    |> Enum.drop(1)
    |> Enum.filter(&(Catalogue.missing(&1) == []))
  end

  def review(pin, previous, opts \\ []) do
    current = Catalogue.load(pin)
    prior = if previous && current.pending == [], do: baseline(pin, previous)
    compare(current, prior, opts)
  end

  # Each release is reviewed independently. A broken predecessor still
  # fails its own check and is retried, but cannot mask later changes.
  defp baseline(pin, previous) do
    load_baseline(previous) ||
      Catalogue.pins()
      |> predecessors(pin)
      |> Enum.reject(&(&1 == previous))
      |> Enum.find_value(&load_baseline/1)
  end

  defp load_baseline(pin) do
    case Catalogue.load(pin) do
      %{pending: []} = snapshot -> snapshot
      _ -> nil
    end
  rescue
    error ->
      Logger.warning("Skipping mechanics baseline #{pin.version} (#{inspect(error.__struct__)}).")
      nil
  end

  def compare(current, prior \\ nil, opts \\ []) do
    rows = current.records
    comparison = current.pending == [] and match?(%{pending: []}, prior)
    validation = Map.get(current, :validation_required, false)

    counts =
      rows
      |> Map.values()
      |> Enum.group_by(& &1.kind)
      |> Map.new(fn {kind, group} ->
        {kind, Map.put(Enum.frequencies_by(group, & &1.status), :total, length(group))}
      end)

    pairs =
      if comparison do
        now = by_identity(rows)
        then = by_identity(prior.records)

        for key <- Enum.sort(Enum.uniq(Map.keys(now) ++ Map.keys(then))) do
          {Map.get(then, key, :absent), Map.get(now, key, :absent)}
        end
      else
        []
      end

    # A new rule or an unsupported patch can change coverage without a
    # single edit to the underlying data. Report these independently.
    changes = for {old, new} <- pairs, changed?(old, new), do: change(old, new)

    regressions =
      for {old, new} <- pairs, not validation, diff = change(old, new), lost_rule?(diff.before, diff.after), do: diff

    expected = Map.get(current, :expected, MapSet.new())

    failures =
      for {id, r} <- rows,
          r.status == :drift or (r.status == :missing and id in expected),
          do: public(r)

    drift = Enum.sort_by(failures ++ Map.get(current, :missing, []), &{&1.kind, &1.key})

    report = %{
      validation_required: validation,
      pin: current.pin,
      previous: if(comparison, do: prior.pin),
      pending: current.pending,
      counts: counts,
      changes: changes,
      drift: drift,
      regressions: regressions
    }

    if opts[:details] do
      Map.put(report, :records, Enum.map(Enum.sort(rows), fn {_, r} -> public(r) end))
    else
      report
    end
  end

  defp public(row), do: Map.take(row, [:kind, :key, :name, :status])

  defp by_identity(rows) do
    # Never collapse two catalogue entries if a future export reuses
    # both the game and visual identifiers.
    groups = Enum.group_by(rows, fn {id, row} -> Map.get(row, :identity, id) end)

    for {identity, items} <- groups, {id, row} <- items, into: %{} do
      case items do
        [_] -> {identity, row}
        _ -> {{identity, id}, row}
      end
    end
  end

  defp changed?(:absent, _), do: true
  defp changed?(_, :absent), do: true
  defp changed?(a, b), do: a.name != b.name or a[:digest] != b[:digest]

  defp lost_rule?(:indexed, status), do: status != :indexed
  defp lost_rule?(prior, status) when prior in [:reviewed, :numeric], do: status not in [:indexed, prior]
  defp lost_rule?(_, _), do: false

  defp change(old, new) do
    {row, what, from, to} =
      case {old, new} do
        {:absent, r} -> {r, :added, nil, r.status}
        {r, :absent} -> {r, :removed, r.status, nil}
        {a, b} -> {b, :changed, a.status, b.status}
      end

    Map.merge(Map.take(row, [:kind, :key, :name]), %{change: what, before: from, after: to})
  end

  def summary(%{pin: pin, pending: [_ | _] = missing}) do
    "Mechanics #{pin.version} pending · missing #{Enum.join(missing, ", ")}"
  end

  def summary(report) do
    counts =
      report.counts
      |> Enum.sort()
      |> Enum.map_join(", ", fn {kind, values} ->
        "#{kind} #{values[:indexed] || 0}/#{values.total}"
      end)

    delta =
      case report.previous do
        nil ->
          "initial inventory"

        other ->
          changes = Enum.frequencies_by(report.changes, & &1.change)

          "since #{other.version} · #{changes[:added] || 0} added, #{changes[:changed] || 0} changed, #{changes[:removed] || 0} removed"
      end

    flagged = (report.regressions ++ report.drift) |> Enum.uniq_by(&{&1.kind, &1.key})
    samples = flagged |> Enum.take(6) |> Enum.map_join(", ", & &1.key)

    review =
      cond do
        report.validation_required -> "new patch requires validation"
        flagged == [] -> "no failed rules"
        true -> "#{length(flagged)} to review (#{samples})"
      end

    "Mechanics #{report.pin.version} · indexed #{counts} · #{delta} · #{review}"
  end
end
