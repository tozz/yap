defmodule Yap.Calculations.Mechanics.Coverage do
  @moduledoc """
  Compare game records by stable source identity after each data sync.
  Compare same-patch replacements against the previous pins if possible.
  Incomplete releases remain pending. A review failure cannot roll back
  an import, hide an older snapshot, or prevent an artwork retry.
  """
  alias Yap.Calculations.Mechanics.{Catalogue, Knowledge, Uses}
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

    groups = Enum.group_by(Map.values(rows), & &1.kind)

    capabilities =
      Map.new(groups, fn {kind, group} ->
        values = Enum.frequencies(Enum.flat_map(group, &(&1[:capabilities] || [])))
        {kind, Map.new(Uses.all(), &{&1, Map.get(values, &1, 0)})}
      end)

    counts =
      Map.new(groups, fn {kind, group} ->
        {kind, Map.put(Enum.frequencies_by(group, & &1.status), :total, length(group))}
      end)

    pairs =
      if comparison do
        now = by_identity(current)
        then = by_identity(prior)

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
      for {old, new} <- pairs,
          not validation,
          diff = change(old, new),
          lost_rule?(diff.before, diff.after) or diff.lost != [] or diff.lost_effects != [],
          do: diff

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
      capabilities: capabilities,
      changes: changes,
      drift: drift,
      regressions: regressions
    }

    report = if opts[:gaps], do: Map.put(report, :gaps, gaps(rows)), else: report

    if opts[:details] do
      details = for {id, row} <- Enum.sort(rows), do: details(row, current[:knowledge], id)
      Map.put(report, :records, details)
    else
      report
    end
  end

  defp public(row), do: Map.take(row, [:kind, :key, :name, :status, :capabilities])

  # No scaling, expressions, thresholds or private game IDs from an
  # effect are sent to the report. Source keys are public identifiers.
  defp details(row, knowledge, id) do
    effects =
      for effect <- if(knowledge, do: Knowledge.effects(knowledge, id), else: []), uniq: true do
        Map.put(meaning(effect), :capabilities, effect.capabilities)
      end

    Map.put(public(row), :effects, Enum.sort(effects))
  end

  # Use the same public description for the comparison and its details.
  # A narrower condition or a different consumer can remove an effect
  # even when the numeric subject and the source's overall uses survive.
  defp meaning(effect) do
    effect
    |> Map.take([:category, :owner, :subject, :operation, :requires, :produces, :consumes, :prevents, :triggers])
    |> Map.put(:conditions, Enum.map(effect.conditions, &condition/1))
    |> Map.put(:conversion, conversion(effect.damage))
    |> Map.reject(fn {_, value} -> value in [nil, []] end)
  end

  defp conversion(%{conversion: fields}) when is_map(fields), do: Map.take(fields, [:scope, :from, :to])
  defp conversion(_), do: nil

  defp condition({:either, first, second}), do: %{any: [first, second]}
  defp condition(name) when is_atom(name), do: name

  # Server-only diagnostic. Count each source once per unrecognized
  # primary stat. The same stat in a support has a different scope.
  defp gaps(rows) do
    families =
      for {_, %{status: :unmapped} = row} <- rows,
          stat <- Enum.uniq(row[:gaps] || []),
          reduce: %{} do
        acc -> Map.update(acc, {row.kind, stat}, [row], &[row | &1])
      end

    for {{kind, stat}, group} <- families, length(group) > 1 do
      samples = group |> Enum.sort_by(& &1.key) |> Enum.take(3) |> Enum.map(& &1.key)
      %{kind: kind, stat: stat, count: length(group), samples: samples}
    end
    |> Enum.sort_by(&{-&1.count, &1.kind, &1.stat})
  end

  defp by_identity(%{records: rows} = snapshot) do
    # Never collapse two catalogue entries if a future export reuses
    # both the game and visual identifiers.
    groups = Enum.group_by(rows, fn {id, row} -> Map.get(row, :identity, id) end)

    for {identity, items} <- groups, {id, row} <- items, into: %{} do
      facts = if snapshot[:knowledge], do: Knowledge.effects(snapshot.knowledge, id), else: []
      row = Map.put(row, :uses, uses(facts))

      case items do
        [_] -> {identity, row}
        _ -> {{identity, id}, row}
      end
    end
  end

  defp changed?(:absent, _), do: true
  defp changed?(_, :absent), do: true
  defp changed?(a, b), do: a.name != b.name or a[:digest] != b[:digest]

  defp lost_rule?(:choice, status), do: status != :choice
  defp lost_rule?(:recognized, status), do: status not in [:indexed, :recognized, :numeric, :reviewed]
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

    lost = capabilities(old) -- capabilities(new)
    missing = lost_effects(old, new)

    Map.merge(Map.take(row, [:kind, :key, :name]), %{
      change: what,
      before: from,
      after: to,
      lost: lost,
      lost_effects: missing
    })
  end

  # Keep a multiset. Two combat checks on the same socket must not hide
  # each other's removal. A grant's private identity disambiguates two
  # otherwise identical grants, and stays out of the public description.
  defp uses(facts) do
    for f <- facts, description = meaning(f), use <- f.capabilities, do: {description, use, grant_identity(f)}
  end

  defp grant_identity(%{category: :grant} = f), do: {f.origin, f.effect}
  defp grant_identity(_), do: nil

  defp lost_effects(:absent, _), do: []
  defp lost_effects(old, :absent), do: lost_effects(old, %{uses: []})
  defp lost_effects(%{uses: same}, %{uses: same}), do: []

  defp lost_effects(old, new) do
    (old.uses -- new.uses)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {description, lost} -> Map.put(description, :lost, lost) end)
    |> Enum.sort()
  end

  defp capabilities(:absent), do: []
  defp capabilities(row), do: row[:capabilities] || []

  def summary(%{pin: pin, pending: [_ | _] = missing}) do
    "Mechanics #{pin.version} pending · missing #{Enum.join(missing, ", ")}"
  end

  def summary(report) do
    total = Enum.sum_by(report.counts, fn {_, group} -> group.total end)

    counts =
      Enum.map_join(Uses.all(), ", ", fn role ->
        n = Enum.sum_by(report.capabilities, fn {_, values} -> values[role] end)
        "#{role} #{n}"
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

    "Mechanics #{report.pin.version} · #{total} sources · #{counts} · #{delta} · #{review}"
  end
end
