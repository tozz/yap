defmodule Yap.Calculations.Mechanics.Inventory do
  @moduledoc """
  Account for the inputs to a mechanical review independently of what a
  consumer can do with a source. One stat in one set counts once across
  ranks. Missing provider data never makes a record look fully covered.
  Unattributed inputs are a work list, not a count of missing game rules.
  """
  alias Yap.Calculations.Mechanics.{Facts, SupportStats}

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

  def passive(row, node, keys, options, eligibility) do
    count = map_size(node.source["stats"] || %{})
    grant = if node.source["granted_skill"], do: 1, else: 0
    {_, record} = row
    missing_grant = grant == 1 and not Enum.any?(record.effects, &(&1.category == :grant))

    # An unstructured replacement has no stat-to-line mapping. Keep its
    # lines in review even if a separate reader can price an attribute.
    extra = max(0, length(node.text) - count - grant)
    # A reviewed child is traced on its own row. Flat variants live on
    # the parent, and may still include choices unknown to the planner.
    reviewed =
      for %{subject: :ascendancy, operation: :choose} = effect <- record.effects,
          value <- effect.modifies.one_of,
          do: value

    variants = for option <- options, option["child"] != true, do: option["key"]
    unreviewed = List.duplicate(:choice, length(variants -- reviewed))
    point = node.source["skill_points"] == 1 and Enum.any?(record.effects, &(&1.category == :ascendancy_bonus))
    lines = if point, do: max(0, extra - 1), else: extra
    pending = unreviewed ++ List.duplicate(:stat, length(keys)) ++ List.duplicate(:passive_line, lines)
    pending = if missing_grant, do: [:missing_grant | pending], else: pending

    reason =
      case eligibility do
        :unavailable -> :unavailable_socket
        :set -> :active_weapon_set
        {:option, _} -> :selected_option
        :shared when missing_grant -> :missing_grant
        :shared when unreviewed != [] -> :unverified_choice
        :shared when pending != [] -> :unverified_modifiers
        :shared -> :no_planning_rule
      end

    row
    |> attach(count + grant + extra + length(variants), pending, keys)
    |> decision(reason, nil)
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

  # Keep the reason beside the exact evidence the planner consulted. A
  # patch hold can still revoke this decision before the report is read.
  def socket_role({{:skill, _}, _} = entry, pool, _, _, _) do
    decision(entry, pool[:reason] || :unverified_socket, pool[:style])
  end

  def socket_role({{:support, key}, _} = entry, _, gem, private, suggested) do
    reason =
      cond do
        not SupportStats.provider?(key, gem, private["effects"]) -> :unverified_link
        gem["lineage"] -> :lineage
        not is_nil(gem["spirit"]) -> :extra_reservation
        not suggested -> :no_suggesting_lead
        true -> :outside_legal_picks
      end

    decision(entry, reason, nil)
  end

  def item_role({_, row} = entry, item) do
    reason =
      cond do
        item["status"] == "ambiguous" -> :ambiguous_base
        item["status"] != "matched" -> :missing_base
        is_nil(item["base"]) -> :missing_base
        Map.has_key?(row.inputs.pending, :missing_grant) -> :missing_grant
        Map.has_key?(row.inputs.pending, :ambiguous_grant) -> :ambiguous_grant
        Map.has_key?(row.inputs.pending, :unbound_grant) -> :unbound_grant
        row.inputs.traced < row.inputs.total -> :unverified_modifiers
        true -> :no_planning_rule
      end

    decision(entry, reason, nil)
  end

  defp decision({id, row}, reason, style) do
    roles =
      for effect <- row.effects, :recommend in effect.capabilities, role <- roles(effect), uniq: true, do: role

    info = %{roles: Enum.sort(roles), style: style, reason: reason}
    {id, Map.put(row, :selection, info)}
  end

  defp roles(%Facts{produces: [_ | _] = roles}), do: roles
  defp roles(%Facts{subject: subject, category: category}), do: [subject || category]

  def recommendations(rows) do
    for {_, %{selection: info} = row} <- Enum.sort(rows) do
      public = Map.take(row, [:kind, :key, :name, :status])
      active = :recommend in row.capabilities

      reason =
        cond do
          active -> nil
          row.status == :missing and info.reason in [:ambiguous_base, :missing_base] -> info.reason
          row.status in [:missing, :drift, :unverified] -> row.status
          true -> info.reason
        end

      Map.merge(public, %{
        reason: reason,
        roles: if(active, do: info.roles, else: []),
        style: info.style,
        pending: row.inputs.pending
      })
    end
  end

  def counts(rows) do
    summary = %{total: 0, traced: 0, partial: 0, recommended_pending: 0, pending: %{}}

    Enum.reduce(rows, summary, fn row, acc ->
      case row[:inputs] do
        nil ->
          acc

        inputs ->
          partial = if inputs.pending != %{} and row[:capabilities] not in [nil, []], do: 1, else: 0
          used = if inputs.pending != %{} and :recommend in (row[:capabilities] || []), do: 1, else: 0

          %{
            total: acc.total + inputs.total,
            traced: acc.traced + inputs.traced,
            partial: acc.partial + partial,
            recommended_pending: acc.recommended_pending + used,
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
        recommend: :recommend in row.capabilities,
        partial: row.capabilities != []
      }
    end
  end
end
