defmodule Yap.Calculations.Mechanics.Inventory do
  @moduledoc """
  Account for the inputs to a mechanical review independently of what a
  consumer can do with a source. One stat in one set counts once across
  ranks. Missing provider data never makes a record look fully covered.
  Unattributed inputs are a work list, not a count of missing game rules.
  """
  alias Yap.Calculations.Mechanics.Facts

  def attach({id, row}, total, pending, keys \\ []) do
    {issues, keys} =
      if row.status in [:missing, :drift, :unverified] do
        {%{row.status => max(1, total)}, []}
      else
        {Enum.frequencies(pending), keys}
      end

    unresolved = Enum.sum(Map.values(issues))
    total = max(total, unresolved)
    inputs = %{total: total, traced: total - unresolved, pending: issues}
    {id, Map.merge(row, %{inputs: inputs, untraced: keys})}
  end

  def passive(row, node, keys, options) do
    count = map_size(node.source["stats"] || %{})
    grant = if node.source["granted_skill"], do: 1, else: 0
    {_, record} = row
    missing_grant = grant == 1 and not Enum.any?(record.effects, &(&1.category == :grant))

    # An unstructured replacement has no stat-to-line mapping. Keep its
    # lines in review even if a separate reader can price an attribute.
    extra = max(0, length(node.text) - count - grant)
    variants = for option <- options, option["child"] != true, do: :choice
    pending = variants ++ List.duplicate(:stat, length(keys)) ++ List.duplicate(:passive_line, extra)
    pending = if missing_grant, do: [:missing_grant | pending], else: pending
    attach(row, count + grant + extra + length(variants), pending, keys)
  end

  def socket(row, fields, data) do
    {_, record} = row

    parts =
      for %{"id" => key} = part <- List.wrap(data["effects"]) do
        [key | for(%{"id" => stat_id} <- List.wrap(part["stat_sets"]), do: stat_id)]
      end

    linked = MapSet.new(record.effects, fn %Facts{effect: effect} -> effect end)
    unknown = for ids <- parts, not Enum.any?(ids, &MapSet.member?(linked, &1)), do: :skill_part
    pending = List.duplicate(:stat, length(fields.pending)) ++ unknown
    attach(row, fields.total + length(parts), pending, fields.pending)
  end

  def counts(rows) do
    Enum.reduce(rows, %{total: 0, traced: 0, partial: 0, pending: %{}}, fn row, acc ->
      case row[:inputs] do
        nil ->
          acc

        inputs ->
          partial = if inputs.pending != %{} and row[:capabilities] not in [nil, []], do: 1, else: 0

          %{
            total: acc.total + inputs.total,
            traced: acc.traced + inputs.traced,
            partial: acc.partial + partial,
            pending: Map.merge(acc.pending, inputs.pending, fn _, n, m -> n + m end)
          }
      end
    end)
  end

  def queue(rows) do
    for {_, %{inputs: %{pending: issues}} = row} <- Enum.sort(rows), issues != %{} do
      %{
        kind: row.kind,
        key: row.key,
        name: row.name,
        pending: issues,
        partial: row.capabilities != []
      }
    end
  end
end
