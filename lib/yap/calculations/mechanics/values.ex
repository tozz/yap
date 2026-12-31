defmodule Yap.Calculations.Mechanics.Values do
  @moduledoc """
  Read a single granted effect. Ranks are exact and stat positions belong
  to one named set. A triggered spell must be read as its own effect.
  The compact profile keeps units and rank changes without retaining the
  export or filling holes with a neighbouring rank.
  """

  # Indexed skills are profiled at every exported rank, including ranks
  # the character has not reached. Bad data must stay local to its source.
  def valid?(%{"effects" => [_ | _] = effects}), do: distinct?(effects) and Enum.all?(effects, &valid_part?/1)
  def valid?(_), do: false

  def distinct?(effects) do
    ids = for %{"id" => id} <- effects, is_binary(id), into: MapSet.new(), do: id
    MapSet.size(ids) == length(effects)
  end

  defp valid_part?(%{"id" => id, "stat_sets" => [_ | _] = sets} = effect) when is_binary(id) do
    distinct?(sets) and active?(effect["active_skill"]) and
      lists?(effect["support_gem"], ~w(added_types allowed_types excluded_types added_minion_types)) and
      valid_rows?(effect, &parameters?/1) and
      Enum.all?(sets, fn set -> valid_rows?(set, &stats?/1) end)
  end

  defp valid_part?(_), do: false

  # Internal and triggered skills can omit types. Consumers requiring
  # a particular set of types still have to prove them on that part.
  defp active?(nil), do: true

  defp active?(active) when is_map(active) do
    lists?(active, ~w(types minion_types weapon_restrictions)) and
      (is_nil(active["description"]) or is_binary(active["description"])) and
      (is_nil(active["display_name"]) or is_binary(active["display_name"]))
  end

  defp active?(_), do: false

  defp lists?(nil, _), do: true

  defp lists?(metadata, keys) when is_map(metadata) do
    Enum.all?(keys, fn key ->
      entries = metadata[key]
      is_nil(entries) or (is_list(entries) and Enum.all?(entries, &is_binary/1))
    end)
  end

  defp lists?(_, _), do: false

  defp valid_rows?(record, check) do
    levels = record["per_level"]

    check.(record["static"]) and is_map(levels) and map_size(levels) > 0 and
      Enum.all?(levels, fn
        {<<first, _::binary>> = key, row} when first in ?1..?9 ->
          match?({_, ""}, Integer.parse(key)) and check.(row)

        _ ->
          false
      end)
  end

  defp parameters?(row) when is_map(row) do
    amounts?(row["costs"]) and amounts?(row["reservations"]) and
      Enum.all?(~w(cooldown stored_uses cost_multiplier), fn name ->
        is_nil(row[name]) or (is_integer(row[name]) and row[name] > 0)
      end)
  end

  defp parameters?(_), do: false

  defp amounts?(nil), do: true

  defp amounts?(fields) when is_map(fields),
    do: Enum.all?(fields, fn {_, amount} -> is_integer(amount) and amount >= 0 end)

  defp amounts?(_), do: false

  defp stats?(row) when is_map(row) do
    stats = Map.get(row, "stats", [])

    (is_nil(row["crit_chance"]) or is_integer(row["crit_chance"])) and
      (is_nil(row["damage_multiplier"]) or is_integer(row["damage_multiplier"])) and
      is_list(stats) and Enum.all?(stats, &stat?/1)
  end

  defp stats?(_), do: false

  defp stat?(nil), do: true

  defp stat?(%{} = stat) do
    (is_nil(stat["id"]) or is_binary(stat["id"])) and (is_nil(stat["value"]) or is_integer(stat["value"]))
  end

  defp stat?(_), do: false

  def primary(effect), do: part(effect, effect["id"])

  defp part(%{"stat_sets" => sets}, id) when is_binary(id) and is_list(sets) do
    case Enum.filter(sets, &match?(%{"id" => ^id}, &1)) do
      [set] -> set
      _ -> nil
    end
  end

  defp part(_, _), do: nil

  def constants(effect), do: constants(effect, effect["id"])

  def constants(effect, part) do
    # Even a second entry with a different value type makes the stat
    # ambiguous. Callers must never price the one constant by itself.
    for %{"id" => key} = row <- part(effect, part)["static"]["stats"] || [], is_binary(key), reduce: %{} do
      acc ->
        case row do
          %{"type" => type, "value" => value} when type in ~w(constant implicit) and is_integer(value) ->
            Map.update(acc, key, value, fn _ -> :ambiguous end)

          _ ->
            Map.put(acc, key, :ambiguous)
        end
    end
    |> Map.reject(fn {_, value} -> value == :ambiguous end)
  end

  def constant?(effect, key, expected), do: value(effect, key) == expected

  def value(effect, key, rank \\ nil) do
    set = primary(effect)
    stats = set["static"]["stats"] || []

    with index when is_integer(index) <- Enum.find_index(stats, &match?(%{"id" => ^key}, &1)),
         false <- Enum.any?(Enum.drop(stats, index + 1), &match?(%{"id" => ^key}, &1)) do
      read(Enum.at(stats, index), set, index, rank)
    else
      _ -> nil
    end
  end

  defp read(%{"type" => type, "value" => n}, _, _, _) when type in ["constant", "implicit"] and is_integer(n), do: n

  defp read(%{"type" => "additional", "value" => n}, set, index, _) when is_integer(n) do
    # Some banners export fixed values in the shared table.
    if Enum.all?(set["per_level"] || %{}, fn {_, row} -> is_nil(at(row, index)) end), do: n
  end

  defp read(%{"type" => type}, set, index, rank)
       when type in ["additional", "float"] and is_integer(rank) and rank > 0 do
    case at(set["per_level"][to_string(rank)], index) do
      n when is_number(n) -> n
      _ -> nil
    end
  end

  defp read(_, _, _, _), do: nil

  defp at(%{"stats" => stats}, index) when is_list(stats) do
    case Enum.at(stats, index) do
      %{"value" => n} -> n
      nil -> nil
      _ -> :invalid
    end
  end

  defp at(_, _), do: nil

  def costs(effect, rank) do
    base = effect["static"]["costs"] || %{}
    costs = level(effect, rank)["costs"] || %{}
    if amounts?(base) and amounts?(costs), do: Map.merge(base, costs), else: %{}
  end

  # An explicitly empty action row is free. Missing or malformed cost
  # evidence must not entitle an encounter to a free cast.
  def free_at_rank?(effect, rank) do
    parameters?(level(effect, rank)) and parameters?(effect["static"] || %{}) and costs(effect, rank) == %{}
  end

  # These consumers price one payment. Partial payment is not enough
  # for a channel, a second pool, or an additional percentage cost.
  def single_cost(effect, rank, kind \\ "Mana") do
    case costs(effect, rank) do
      %{^kind => amount} = costs when map_size(costs) == 1 -> amount
      _ -> nil
    end
  end

  defp level(effect, rank) when is_integer(rank) and rank > 0, do: effect["per_level"][to_string(rank)]
  defp level(_, _), do: nil

  def cooldown(effect, rank) do
    row = level(effect, rank)
    base = effect["static"]
    delay = row["cooldown"] || base["cooldown"]

    if is_integer(delay) and delay > 0 do
      %{cooldown_ms: delay, stored_uses: row["stored_uses"] || base["stored_uses"] || 1}
    end
  end

  # Some simulations assume one charge with a fixed delay. Require
  # evidence at the active rank, including any override of the base.
  def single_charge?(effect, rank, delay) do
    row = level(effect, rank)

    parameters?(row) and (row["stored_uses"] || effect["static"]["stored_uses"]) == 1 and
      cooldown(effect, rank) == %{cooldown_ms: delay, stored_uses: 1}
  end

  # Use for checks that quote one duration for every rank. Charge count
  # is optional because some checks only describe the delay between uses.
  def fixed_cooldown?(effect, delay, stock \\ nil)

  def fixed_cooldown?(%{"static" => base, "per_level" => levels}, delay, stock)
      when is_map(base) and is_map(levels) and map_size(levels) > 0 do
    base["cooldown"] == delay and (is_nil(stock) or base["stored_uses"] == stock) and
      Enum.all?(levels, fn {_, row} ->
        is_map(row) and Map.get(row, "cooldown", delay) == delay and
          (is_nil(stock) or Map.get(row, "stored_uses", stock) == stock)
      end)
  end

  def fixed_cooldown?(_, _, _), do: false

  @costs %{
    "Mana" => :mana,
    "Life" => :life,
    "ES" => :shield,
    "Ward" => :ward,
    "ManaPerMinute" => :mana_per_minute,
    "LifePerMinute" => :life_per_minute,
    "WardPerMinute" => :ward_per_minute,
    "RagePerMinute" => :rage_per_minute,
    "LifePercent" => :life_percent,
    "ManaPercent" => :mana_percent,
    "ManaPercentPerMinute" => :mana_percent_per_minute,
    "LifePercentPerMinute" => :life_percent_per_minute,
    "ESPercentPerMinute" => :shield_percent_per_minute
  }
  @durations ~w(base_skill_effect_duration base_remnant_duration_ms)
  @types ~w(physical fire cold lightning chaos)a
  @ranges (for type <- @types do
             {type, {"spell_minimum_base_#{type}_damage", "spell_maximum_base_#{type}_damage"}}
           end)
  @special_ranges [
    linked_fire: {"flame_link_minimum_fire_attack_damage", "flame_link_maximum_fire_attack_damage"},
    physical_self_hit:
      {"active_skill_minimum_physical_self_damage_to_take", "active_skill_maximum_physical_self_damage_to_take"}
  ]

  def range(effect, kind, rank) do
    {low, high} = Keyword.fetch!(@special_ranges ++ @ranges, kind)

    with a when is_number(a) and a >= 0 <- value(effect, low, rank),
         b when is_number(b) and b >= a <- value(effect, high, rank) do
      {a, b}
    else
      _ -> nil
    end
  end

  def damage_multiplier(%{"id" => id} = effect, level) when is_integer(level) and level > 0 do
    set = primary(effect)

    case set["per_level"][to_string(level)] do
      %{"damage_multiplier" => n} when is_integer(n) and n > 0 ->
        n

      # The reviewed export elides the default 100% in the level 7
      # stab row. A missing row or invalid value is still unknown.
      %{"stats" => [_ | _]} = row
      when id == "ViperStrikePlayer" and level == 7 and not is_map_key(row, "damage_multiplier") ->
        100

      row when id == "TempestFlurryPlayer" and level == 13 and is_map(row) and map_size(row) == 0 ->
        100

      _ ->
        nil
    end
  end

  def damage_multiplier(_, _), do: nil

  @ranked %{
    "GrimBargainPlayer" => [darkness_consumed_percent: "skill_buff_grants_skills_count_as_consuming_darkness_amount_+%"],
    "SirensScalesPlayer" => [
      physical_damage_taken: "skill_physical_damage_taken_+",
      mana_drain_per_minute: "skill_mana_degeneration_per_minute"
    ],
    "EclipsePlayer" => [darkness_drain_per_minute: "eclipse_base_darkness_drain_per_minute"],
    "SquireCompanionPlayer" => [base_attributes: "additional_all_attributes"],
    "HolyflameLinkPlayer" => [minion_damage_taken_percent: "flame_link_minions_take_damage_+%_final"],
    "ArchmagePlayer" => [mana_cost_permyriad: "archmage_max_mana_permyriad_to_add_to_non_channelled_spell_mana_cost"]
  }

  def ranked(main, stat, rank) do
    if key = @ranked[main["id"]][stat], do: value(main, key, rank)
  end

  def profile(main) do
    set = primary(main)
    stats = set["static"]["stats"] || []
    keys = for %{"id" => id} <- stats, into: MapSet.new(), do: id
    durations = Enum.filter(@durations, &(&1 in keys))
    ranges = for {kind, {low, high}} <- @ranges ++ @special_ranges, low in keys and high in keys, do: kind
    fields = {durations, ranges}
    base = parameters(main, nil, fields)

    ranks =
      for key <- Enum.uniq(Map.keys(main["per_level"] || %{}) ++ Map.keys(set["per_level"] || %{})),
          {rank, ""} when rank > 0 <- [Integer.parse(key)],
          values = parameters(main, rank, fields),
          values != base,
          into: %{},
          do: {rank, values}

    # Only credit a stat whose value reached a profile. Two endpoints
    # present in the data do not by themselves prove a valid range.
    rows = [base | Map.values(ranks)]

    amounts =
      for {field, key} <- Map.get(@ranked, main["id"], []),
          Enum.any?(rows, &is_number(&1.modifies[field])),
          do: key

    endpoints =
      for {kind, {low, high}} <- @ranges ++ @special_ranges,
          kind in ranges,
          Enum.any?(rows, &is_tuple(&1.ranges[kind])),
          key <- [low, high],
          do: key

    duration_keys =
      case durations do
        [key] -> if Enum.any?(rows, &is_number(&1.timing[:duration_ms])), do: [key], else: []
        _ -> []
      end

    Map.merge(base, %{ranks: ranks, input_keys: amounts ++ endpoints ++ duration_keys})
  end

  defp parameters(main, rank, {durations, ranges}) do
    raw = costs(main, rank)
    costs = for {key, amount} when is_number(amount) <- raw, resource = @costs[key], into: %{}, do: {resource, amount}
    spirit = level(main, rank)["reservations"]["spirit"] || main["static"]["reservations"]["spirit"]

    costs =
      costs
      |> put_number(:spirit_reserved, spirit)
      |> put_number(:cost_multiplier_percent, main["static"]["cost_multiplier"])

    duration = Enum.find_value(durations, &value(main, &1, rank))
    timing = put_number(cooldown(main, rank) || %{}, :duration_ms, duration)
    damage = for kind <- ranges, pair = range(main, kind, rank), into: %{}, do: {kind, pair}

    modifiers =
      for {stat, key} <- Map.get(@ranked, main["id"], []),
          amount = value(main, key, rank),
          into: %{},
          do: {stat, amount}

    modifiers =
      if "Attack" in (main["active_skill"]["types"] || []) do
        put_number(modifiers, :attack_damage_percent, damage_multiplier(main, rank))
      else
        modifiers
      end

    %{costs: costs, timing: timing, ranges: damage, modifies: modifiers}
  end

  defp put_number(map, key, n) when is_number(n), do: Map.put(map, key, n)
  defp put_number(map, _, _), do: map
end
