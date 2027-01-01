defmodule Yap.Calculations.Mechanics.ItemStats do
  @moduledoc """
  Find candidate modifier records for unresolved lines on excluded uniques.
  The two exports share descriptions but have no direct item-to-modifier
  link for explicit effects. Keep this audit out of mechanical evidence.
  """
  alias Yap.{GameData, Gear}
  alias Yap.Calculations.Mechanics.{CombatStats, Modifiers}
  alias Yap.Gear.Equipment
  alias Yap.Gems.Scaling

  def review!(current, nil), do: audit!(current)

  def review!(current, prior) do
    stats = audit!(current)
    comparison = compare({stats, current.records}, {audit!(prior), prior.records})
    Map.put(stats, :comparison, comparison)
  end

  defp audit!(%{pin: %{gear: revision, grants: repoe}, pending: [], records: rows}) do
    {:ok, %{"repoe_revision" => ^repoe} = gear} = Gear.snapshot(revision)

    mods =
      :repoe
      |> GameData.manifest!(repoe)
      |> GameData.read!("data/mods.json")
      |> JSON.decode!()

    audit(rows, gear, mods, Scaling.snapshot(repoe))
  end

  # Item fingerprints include the item's own lines and providers. The
  # modifier behind the same displayed line can change independently.
  def compare({current, rows}, {previous, prior_rows}) do
    before = by_variant(previous.items, prior_rows)

    pairs =
      for {id, now} <- by_variant(current.items, rows), old = before[id], do: {old, now}

    changes =
      for {{old, prior_digest}, {item, digest}} <- pairs,
          digest != prior_digest or item.name != old.name or item.lines != old.lines do
        %{
          key: item.key,
          previous_key: old.key,
          name: item.name,
          source_changed: digest != prior_digest or item.name != old.name,
          lines: changed_lines(old.lines, item.lines)
        }
      end
      |> Enum.sort_by(& &1.key)

    %{
      compared: length(pairs),
      current_unpaired: length(current.items) - length(pairs),
      previous_unpaired: length(previous.items) - length(pairs),
      changes: changes
    }
  end

  # A conflicting identity anywhere in the catalogue makes a comparison
  # unsafe, even if only one variant appears in the review queue.
  defp by_variant(items, rows) do
    identities = for {{:unique, _}, row} <- rows, do: row.identity
    counts = Enum.frequencies(identities)

    for item <- items,
        source = Map.fetch!(rows, {:unique, item.key}),
        counts[source.identity] == 1,
        into: %{},
        do: {source.identity, {item, source.digest}}
  end

  defp changed_lines(previous, current) do
    old = Map.new(previous, &{&1.position, &1})
    now = Map.new(current, &{&1.position, &1})

    for pos <- Enum.sort(Enum.uniq(Map.keys(old) ++ Map.keys(now))),
        old[pos] != now[pos],
        do: %{position: pos, previous: old[pos], current: now[pos]}
  end

  def audit(rows, gear, mods, scaling) do
    index = index(gear["bases"], mods)

    excluded =
      for {{:unique, "unique:" <> id}, row} <- rows,
          row.status not in [:missing, :drift, :unverified],
          :recommend not in row.capabilities,
          %{"status" => "matched"} = item <- [gear["uniques"][id]],
          do: {row, item}

    items =
      for {row, item} <- excluded, row.untraced != [] do
        base = gear["bases"][item["base"]]
        lines = lines(row, item, base, index)
        grants = Map.take(row.inputs.pending, [:missing_grant, :ambiguous_grant, :unbound_grant])

        %{
          key: row.key,
          name: row.name,
          item_class: row.item_class,
          lines: lines,
          pending_grants: Enum.sum(Map.values(grants))
        }
      end
      |> Enum.sort_by(& &1.key)

    lines = Enum.flat_map(items, & &1.lines)
    counts = Enum.frequencies_by(lines, & &1.state)
    matched = &(&1.state in [:single, :same_stats])
    all_lines = Enum.filter(items, &Enum.all?(&1.lines, matched))
    complete = Enum.filter(all_lines, &(&1.pending_grants == 0))
    stats = items_by_stat(complete)

    recurring =
      for {stat, keys} <- stats, length(keys) > 1 do
        %{stat: stat, item_keys: keys}
      end
      |> Enum.sort_by(&{-length(&1.item_keys), &1.stat})

    shared = shared(items_by_stat(items), rows, gear, scaling)
    mapped = Enum.reject(shared, &(&1.passive_keys == [] and is_nil(&1.combat_mapping)))

    summary = %{
      excluded: length(excluded),
      with_candidates: Enum.count(items, &Enum.any?(&1.lines, matched)),
      all_lines_matched: length(all_lines),
      without_grant_gaps: length(complete),
      distinct_stats: map_size(stats),
      recurring_items: item_count(recurring),
      shared_items: item_count(shared),
      mapped_stats: length(mapped),
      mapped_items: item_count(mapped),
      combat_only_stats: Enum.count(mapped, &(&1.passive_keys == [])),
      total: length(lines),
      single: counts[:single] || 0,
      same_stats: counts[:same_stats] || 0,
      ambiguous: counts[:ambiguous] || 0,
      unmatched: counts[:unmatched] || 0
    }

    %{
      summary: summary,
      items: items,
      shared: shared,
      recurring: recurring,
      recurring_review: fully_matched(complete, recurring),
      passive_review: fully_matched(complete, mapped)
    }
  end

  # Sharing one stat is useful for prioritising work. Completing an
  # item requires every stat in every group, including hidden penalties.
  defp fully_matched(items, groups) do
    ids = MapSet.new(groups, & &1.stat)

    for item <- items,
        Enum.all?(item.lines, fn %{candidates: [candidate]} -> Enum.all?(candidate.stats, &MapSet.member?(ids, &1)) end),
        do: item.key
  end

  defp item_count(groups) do
    groups |> Enum.flat_map(& &1.item_keys) |> MapSet.new() |> MapSet.size()
  end

  defp items_by_stat(items) do
    for item <- items, %{candidates: [candidate]} <- item.lines, stat <- candidate.stats, uniq: true do
      {stat, item.key}
    end
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # A shared identifier is a lead for a reusable rule. It says nothing
  # about the owner, condition or scope of either occurrence.
  defp shared(uniques, rows, gear, scaling) do
    sources =
      for {{kind, key}, row} <- rows,
          row.status not in [:missing, :drift, :unverified],
          stat <- stats(kind, key, row, gear, scaling),
          is_map_key(uniques, stat),
          uniq: true do
        {stat, kind, key}
      end

    groups =
      for {stat, group} <- Enum.group_by(sources, &elem(&1, 0)) do
        keys = group |> Enum.group_by(&elem(&1, 1), &elem(&1, 2)) |> Map.new(fn {k, ids} -> {k, Enum.sort(ids)} end)
        {passive, combat} = passive_mappings(stat, keys)

        %{
          stat: stat,
          passive_keys: passive,
          combat_mapping: combat,
          items: length(uniques[stat]),
          item_keys: uniques[stat],
          sources: Map.new(keys, fn {kind, ids} -> {kind, length(ids)} end),
          source_keys: keys
        }
      end

    Enum.sort_by(groups, &{-&1.items, &1.stat})
  end

  defp passive_mappings(stat, keys) when is_map_key(keys, :passive) or is_map_key(keys, :ascendancy),
    do: {Modifiers.keys(stat) || [], CombatStats.mapping(stat)}

  defp passive_mappings(_, _), do: {[], nil}

  defp stats(kind, key, _, gear, _) when kind in [:ascendancy, :passive] do
    Map.keys(gear["passives"][key]["stats"] || %{})
  end

  defp stats(kind, _, %{binding: {:skill, id}}, _, scaling) when kind in [:skill, :support] do
    for effect <- scaling[id]["effects"] || [],
        part <- [effect | effect["stat_sets"]],
        %{"id" => stat} <- part["static"]["stats"] || [],
        do: stat
  end

  defp stats(_, _, _, _, _), do: []

  defp index(bases, mods) do
    implicit = MapSet.new(for {_, base} <- bases, id <- base["implicits"], do: id)

    for {id, %{"generation_type" => "unique", "domain" => domain, "text" => text, "stats" => [_ | _] = stats}} <- mods,
        is_binary(text) and text != "",
        domain in ["item", "flask"] or id in implicit,
        lines = Enum.map(String.split(text, ~r/\R/), &plain/1),
        "" not in lines do
      scope = if id in implicit, do: :implicit, else: domain
      %{id: id, scope: scope, lines: lines, stats: stats}
    end
    |> Enum.group_by(&hd(&1.lines))
  end

  defp plain(line), do: line |> GameData.plain() |> String.split() |> Enum.join(" ") |> String.downcase()

  defp lines(row, item, base, index) do
    numbered = Enum.with_index(item["effects"], 1)
    text = Enum.map(item["effects"], &plain/1)
    boundary = item["implicit_count"] || 0

    # Start with the entire description. One modifier can span a
    # previously traced line and a line that's still under review.
    matches =
      for {line, first} <- Enum.with_index(text, 1),
          mod <- Map.get(index, line, []),
          count = length(mod.lines),
          compatible?(mod, first, boundary, base, row.item_class),
          Enum.slice(text, first - 1, count) == mod.lines,
          position <- first..(first + count - 1),
          reduce: %{} do
        acc ->
          match = {{first, count, mod.stats}, mod.id}
          Map.update(acc, position, [match], &[match | &1])
      end

    # ItemEffects subtracts the first occurrence of each reviewed line.
    # Work backwards to preserve the positions of identical copies.
    {[], lines} =
      Enum.reduce(Enum.reverse(numbered), {Enum.reverse(row.untraced), []}, fn
        {text, position}, {[text | rest], output} ->
          choices = candidates(Map.get(matches, position, []))
          line = %{position: position, text: text, state: state(choices), candidates: choices}
          {rest, [line | output]}

        _, acc ->
          acc
      end)

    lines
  end

  defp compatible?(mod, first, boundary, base, _) when first <= boundary do
    first + length(mod.lines) - 1 <= boundary and mod.id in base["implicits"]
  end

  defp compatible?(%{scope: "item"}, _, _, _, _), do: true
  defp compatible?(%{scope: "flask"}, _, _, _, class), do: Equipment.family(class) in ["Charm", "Flask"]
  defp compatible?(_, _, _, _, _), do: false

  defp candidates(matches) do
    # Equal stat IDs with different bounds, hidden stats or line spans
    # still disagree. Keep all modifier IDs even when the stats agree.
    for {{first, count, stats}, ids} <- Enum.group_by(matches, &elem(&1, 0), &elem(&1, 1)) do
      %{
        first: first,
        length: count,
        stats: Enum.map(stats, &Map.fetch!(&1, "id")),
        rolls: Enum.map(stats, &Map.take(&1, ~w(id min max))),
        modifiers: Enum.sort(ids)
      }
    end
    |> Enum.sort_by(& &1.modifiers)
  end

  defp state([]), do: :unmatched
  defp state([%{modifiers: [_]}]), do: :single
  defp state([_]), do: :same_stats
  defp state(_), do: :ambiguous
end
