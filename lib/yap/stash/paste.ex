defmodule Yap.Stash.Paste do
  @moduledoc """
  Turn one English item copy into a reviewable draft. When the header matches
  several variants, return only those drafts so the player can choose one.
  The clipboard and unknown lines are never stored.
  """
  alias Yap.{Gear, Stash}
  alias Yap.Calculations.{Equipment, WeaponDamage}
  alias Yap.Gear.Picker

  @flat %{
    "to strength" => :str,
    "to dexterity" => :dex,
    "to intelligence" => :int,
    "to level of all melee skills" => :melee_ranks,
    "to maximum life" => :life,
    "to spirit" => :spirit,
    "to all attributes" => :all,
    "% to fire resistance" => :fire,
    "% to cold resistance" => :cold,
    "% to lightning resistance" => :lightning,
    "% to chaos resistance" => :chaos,
    "% to fire and cold resistances" => [:fire, :cold],
    "% to fire and lightning resistances" => [:fire, :lightning],
    "% to cold and lightning resistances" => [:cold, :lightning],
    "% to all elemental resistances" => :elemental_resistances,
    "% increased attack speed" => :attack_speed,
    "% chance to poison on hit" => :poison_chance
  }

  @properties %{
    "armour" => :armour,
    "evasion rating" => :evasion,
    "energy shield" => :shield,
    "spirit" => :spirit,
    "level" => :level
  }

  def read(pin, text) when is_binary(text) and byte_size(text) in 1..8192 do
    with true <- String.valid?(text) and not String.contains?(text, <<0>>),
         lines = String.split(text, ~r/\r?\n/, trim: true) |> Enum.map(&String.trim/1),
         {header, [_ | body]} <- Enum.split_while(lines, &(&1 != "--------")),
         false <- Enum.any?(body, &String.starts_with?(&1, ["Rarity:", "Item Class:"])),
         {:ok, gear} <- Gear.fetch(pin.revision),
         {:ok, picker} <- Picker.inventory(pin.patch, pin.revision),
         {:ok, matches, label} <- identify(header, gear, picker),
         {:ok, totals} <- properties(body) do
      entries =
        for item <- matches,
            {:ok, details} <- [Equipment.describe(gear, item.id)],
            is_nil(totals[:level]) or totals.level >= (details.requirements.level || 0) do
          draft(item, label, details, body, totals)
        end

      case entries do
        [] -> {:error, :level}
        [entry] -> {:ok, entry}
        variants -> {:choose, variants}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :format}
    end
  end

  def read(_, _), do: {:error, :format}

  defp draft(item, label, details, body, totals) do
    {damage, notice} = damage(body, details.weapon)
    {level, displayed} = Map.pop(totals, :level)
    values = Map.merge(bonuses(body, details), displayed)

    rolls =
      for {key, _, range} <- Equipment.fields(details), value = values[key], value in range, into: %{} do
        {to_string(key), value}
      end

    data = %{"label" => label, "rolls" => rolls, "required_level" => level, "damage" => damage}
    %{item: item, id: nil, data: data, notice: notice}
  end

  defp identify(["Item Class: " <> class | body], gear, picker), do: match_header(body, gear, picker, class)
  defp identify(header, gear, picker), do: match_header(header, gear, picker, nil)

  defp match_header(["Rarity: " <> rarity | names], gear, picker, class)
       when rarity in ~w(Unique Rare Magic Normal) and
              (length(names) == 1 or (length(names) == 2 and rarity in ~w(Unique Rare))) do
    if Enum.any?(names, &String.starts_with?(&1, ["Rarity:", "Item Class:"])) do
      {:error, :format}
    else
      match_names(rarity, names, gear, picker, class)
    end
  end

  defp match_header(_, _, _, _), do: {:error, :format}

  defp match_names(rarity, names, gear, picker, class) do
    name = if rarity == "Unique", do: hd(names), else: List.last(names)
    label = if rarity == "Rare" and length(names) == 2 and String.length(hd(names)) <= 40, do: hd(names), else: ""

    matches =
      for {id, %{summary: item}} <- picker.items,
          String.starts_with?(id, if(rarity == "Unique", do: "unique:", else: "base:")),
          matches?(item, name, rarity, gear),
          base_matches?(gear, id, names),
          entry = Equipment.catalogue_item(picker, id),
          Stash.allowed?(entry, ""),
          compatible_class?(class, entry.class) do
        Stash.catalogue_summary(picker, item)
      end

    case matches do
      [] -> {:error, :unknown}
      items -> {:ok, Enum.sort_by(items, & &1.detail), label}
    end
  end

  # A magic item's prefix and suffix share the line with its base. Match
  # whole words and verify both names against that base's pinned pool. The
  # affixes help identify the item, never supply a roll or a damage value.
  defp matches?(%{id: "base:" <> key, name: base}, name, "Magic", gear) do
    case String.split(" " <> normalize(name) <> " ", " " <> normalize(base) <> " ", parts: 2) do
      [prefix, suffix] ->
        pool = gear["pools"][gear["bases"][key]["pool"]]
        affix?(String.trim(prefix), pool["prefix"], gear) and affix?(String.trim(suffix), pool["suffix"], gear)

      _ ->
        false
    end
  end

  defp matches?(item, name, _, _), do: same_name?(item.name, name)

  defp affix?("", _, _), do: true

  defp affix?(name, pool, gear) do
    Enum.any?(pool || [], fn key -> same_name?(gear["mods"][key]["name"] || "", name) end)
  end

  defp base_matches?(gear, "unique:" <> key, [_, base]) do
    case gear["bases"][gear["uniques"][key]["base"]] do
      nil -> false
      item -> same_name?(item["name"], base)
    end
  end

  defp base_matches?(_, _, _), do: true

  # The clipboard uses plural family names, the export uses singular subtypes.
  defp compatible_class?(nil, _), do: true

  defp compatible_class?(class, type) do
    family = Yap.Gear.Equipment.family(type)

    alternatives = %{
      "Warstaff" => "Quarterstaves",
      "Staff" => "Staves",
      "Focii" => "Foci",
      "TrapTool" => "Traps",
      "Body Armour" => "Body Armours"
    }

    expected = [type, family, alternatives[type], alternatives[family]] |> Enum.reject(&is_nil/1)
    actual = normalize_class(class)
    Enum.any?(expected, fn name -> actual in [normalize_class(name), normalize_class(name) <> "s"] end)
  end

  defp normalize_class(class) do
    class |> String.downcase() |> String.replace(~r/[- ]/, "") |> String.replace("handed", "hand")
  end

  defp normalize(name), do: String.replace(name, "’", "'")
  defp same_name?(name, other), do: normalize(name) == normalize(other)

  defp properties(lines) do
    totals =
      for line <- lines,
          [_, property, value] <- [displayed(String.downcase(line))],
          key = @properties[property],
          uniq: true do
        {key, String.to_integer(value)}
      end

    displayed = Map.new(totals)
    level = displayed[:level]

    cond do
      map_size(displayed) != length(totals) ->
        {:error, :conflicting_totals}

      level && level not in 1..100 ->
        {:error, :level}

      true ->
        {:ok, displayed}
    end
  end

  # Item Level is the crafting level. The equip requirement can be a
  # separate Level field or the first entry in a one-line requirements list.
  defp displayed(line) do
    Regex.run(~r/^(?:requires|requirements):? (level) (\d{1,5})(?: \(unmet\))?(?:,.*)?$/, line) ||
      Regex.run(~r/^([a-z ]+): (\d{1,5})(?: \((?:augmented|unmet)\))?$/, line)
  end

  defp bonuses(lines, details) do
    fields = Enum.map(details.bonuses, &elem(&1, 0))

    for line <- lines,
        {amount, key} <- [modifier(String.downcase(line))],
        target <- targets(key, fields),
        reduce: %{} do
      acc ->
        value = String.to_integer(amount)
        Map.update(acc, target, value, &(&1 + value))
    end
  end

  # Advanced copies include the possible roll range after the actual value.
  defp modifier("companions deal " <> rest) do
    case Regex.run(~r/^(\d{1,3})(?:\(\d{1,3}-\d{1,3}\))?% increased damage to your marked targets$/, rest) do
      [_, amount] -> {amount, :marked_companion_damage}
      _ -> nil
    end
  end

  defp modifier("aftershocks of slam skills have " <> rest) do
    case Regex.run(~r/^(\d{1,3})(?:\(\d{1,3}-\d{1,3}\))?% chance to create jagged ground$/, rest) do
      [_, amount] -> {amount, :ground_chance}
      _ -> nil
    end
  end

  defp modifier(line) do
    pattern = ~r/^([+-]?\d{1,5})(?:\([+-]?\d{1,5}-[+-]?\d{1,5}\))?(%? [a-z ]+?)(?: \((?:implicit|rune|enchant)\))?$/

    case Regex.run(pattern, line) do
      [_, amount, stat] -> {amount, @flat[String.trim(stat)]}
      _ -> nil
    end
  end

  defp targets(keys, fields) when is_list(keys), do: Enum.filter(keys, &(&1 in fields))

  defp targets(key, fields) do
    cond do
      key in fields -> [key]
      key == :all -> [:str, :dex, :int]
      key == :elemental_resistances -> [:fire, :cold, :lightning]
      true -> []
    end
  end

  defp damage(_, false), do: {%{}, nil}

  defp damage(lines, true) do
    case WeaponDamage.parse(Enum.join(lines, "\n")) do
      {:ok, damage} -> {damage, nil}
      :ambiguous -> {%{}, "The copy groups elemental damage. Enter all weapon ranges by type."}
      :error -> {%{}, "Check the weapon damage and enter each range shown on the item."}
    end
  end
end
