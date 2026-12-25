defmodule Yap.Gear.Uniques do
  @moduledoc """
  Supplement RePoE's distinct unique records with current PoB item text.
  Uncertain matches retain their identity and artwork, with no inferred
  base or effects. PoB lines are descriptions, never executable rules.
  """
  alias Yap.Gear.Equipment

  @block ~r/\[\[(.*?)\]\]/s
  @header ~r/^(?:League|Implicits|Source|LevelReq|Sockets|Base Type Id|Selected Version|Variant|Version|Crafted): |^Requires Level /
  @complex ~r/^(?:Has Alt|Selected (?:Alt )?Variant|Allow Duplicate Variants)|\{group:/
  @condition ~r/\{(version|variant):([^}]*)\}/
  # These unique families report a single generic size even when their
  # bases differ (e.g. a buckler and a tower shield are both listed as 2×4).
  @family_sizes %{"Shield" => {2, 4}, "Staff" => {2, 4}, "Mace" => {2, 4}, "Sword" => {2, 3}, "Wand" => {1, 3}}

  def build!(uniques, bases, files) do
    names = Enum.frequencies_by(uniques, fn {_, item} -> item["name"] end)
    by_name = Enum.group_by(bases, fn {_, item} -> item["name"] end)
    records = files |> Enum.flat_map(&records!/1) |> Enum.group_by(&hd/1)

    for {id, item} <- uniques,
        Equipment.slot(item["item_class"]) != nil,
        not String.starts_with?(item["name"], ["[DNT", "Coming Soon"]),
        into: %{} do
      %{"id" => game_id, "name" => name} = item

      unless Regex.match?(~r/\A\d+\z/, id) and is_binary(game_id) and game_id != "" do
        raise ArgumentError, "Invalid unique item ID"
      end

      unique = Equipment.identity!(item) |> Map.put("game_id", game_id)

      details =
        case {names[name], records[name]} do
          {1, [[^name | lines]]} -> match_base(unique, lines, by_name)
          {_, nil} -> %{"status" => "unmatched"}
          _ -> %{"status" => "ambiguous"}
        end

      {id, Map.merge(unique, details)}
    end
  end

  # Accept only the literal multiline strings in the top-level return
  # table. Reject truncated tables, long comments and computed expressions.
  defp records!(file) do
    body = String.replace(file, ~r/^--(?!\s*\[\[)[^\r\n]*/m, "")

    unless Regex.match?(~r/\A\s*return\s*\{[\s,]*\}\s*\z/, String.replace(body, @block, "")) do
      raise ArgumentError, "Invalid unique item table"
    end

    for [_, raw] <- Regex.scan(@block, body) do
      [_, _ | _] = raw |> String.split(~r/\R/, trim: true) |> Enum.map(&String.trim/1)
    end
  end

  defp match_base(item, lines, by_name) do
    with false <- Enum.any?(lines, &Regex.match?(@complex, &1)),
         {:ok, version} <- current(lines, "Version: "),
         {:ok, variant} <- current(lines, "Variant: "),
         conditions = %{"version" => version, "variant" => variant},
         true <- valid_selectors?(lines, conditions),
         chosen = selected(lines, conditions),
         [base | [_ | _] = effects] <- Enum.reject(chosen, &Regex.match?(@header, &1)),
         [{id, matched}] <- Enum.filter(by_name[base] || [], &compatible?(&1, item, chosen)),
         {:ok, level} <- number(chosen, ["Requires Level ", "LevelReq: "], 100),
         {:ok, count} <- number(chosen, ["Implicits: "], length(effects)),
         true <- Enum.all?(effects, &(not String.contains?(&1, ["{", "}"]))) do
      %{
        "base" => id,
        "effects" => effects,
        "status" => "matched",
        "required_level" => level,
        "implicit_count" => count,
        "inventory_width" => matched["inventory_width"],
        "inventory_height" => matched["inventory_height"]
      }
    else
      _ -> %{"status" => "ambiguous"}
    end
  end

  defp compatible?({id, base}, item, lines) do
    explicit = for "Base Type Id: " <> key <- lines, do: key
    size = {item["inventory_width"], item["inventory_height"]}

    explicit in [[], [id]] and Equipment.family(base["item_class"]) == item["item_class"] and
      size in [{base["inventory_width"], base["inventory_height"]}, @family_sizes[item["item_class"]]]
  end

  defp number(lines, prefixes, limit) do
    values =
      for line <- lines, prefix <- prefixes, String.starts_with?(line, prefix), uniq: true do
        line |> String.replace_prefix(prefix, "") |> Integer.parse()
      end

    case values do
      [] -> {:ok, nil}
      [{value, ""}] when value >= 0 and value <= limit -> {:ok, value}
      _ -> :error
    end
  end

  # Current is not necessarily the last entry. Never choose one of
  # several simultaneously playable variants by position.
  defp current(lines, prefix) do
    labels = for line <- lines, String.starts_with?(line, prefix), do: String.replace_prefix(line, prefix, "")

    case Enum.reject(labels, &String.starts_with?(&1, "Pre ")) do
      [] when labels == [] ->
        {:ok, %{selected: nil, count: 0}}

      ["Current"] ->
        index = Enum.find_index(labels, &(&1 == "Current")) + 1
        {:ok, %{selected: Integer.to_string(index), count: length(labels)}}

      _ ->
        :error
    end
  end

  defp valid_selectors?(lines, choices) do
    Enum.all?(lines, fn line ->
      Enum.all?(Regex.scan(@condition, line), fn [_, type, ids] ->
        Enum.all?(String.split(ids, ","), fn id ->
          case Integer.parse(id) do
            {n, ""} when n > 0 -> n <= choices[type].count and Integer.to_string(n) == id
            _ -> false
          end
        end)
      end)
    end)
  end

  defp selected(lines, choices) do
    for line <- lines,
        filters = Regex.scan(@condition, line),
        Enum.all?(filters, fn [_, type, ids] -> choices[type].selected in String.split(ids, ",") end),
        text = line |> String.replace(@condition, "") |> String.replace(~r/\{tags:[^}]*\}/, ""),
        text != "" do
      text
    end
  end
end
