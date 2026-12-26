defmodule Yap.Calculations.Equipment do
  @moduledoc """
  Private equipment input. A reference identifies a concrete base or unique in
  the build's Gear snapshot. Player values are totals from the item, including
  implicits, never a guess at which modifiers a planned base might receive.
  """

  alias Yap.Gear.Picker

  @shared ~w(helmet body gloves boots amulet ring1 ring2 belt)
  @hands ~w(main1 off1 main2 off2 main3 off3)
  @slots @shared ++ @hands

  # Measured contributions only. Nothing here asserts that an item is
  # craftable or that all the affixes of a rare have been entered.
  @bonuses [
    {:str, "Strength", 0..999},
    {:dex, "Dexterity", 0..999},
    {:int, "Intelligence", 0..999},
    {:life, "Maximum life", 0..9999},
    {:spirit, "Spirit", 0..999},
    {:fire, "Fire resistance (%)", -200..200},
    {:cold, "Cold resistance (%)", -200..200},
    {:lightning, "Lightning resistance (%)", -200..200},
    {:chaos, "Chaos resistance (%)", -200..200}
  ]

  def slots(set) when set in ~w(1 2 3), do: ["main" <> set, "off" <> set | @shared]
  def slots(_), do: []

  def catalogue_item(picker, id) when is_binary(id) and byte_size(id) <= 512 do
    with true <- String.starts_with?(id, ["base:", "unique:"]),
         %{} = item <- picker.items[id] do
      %{item | slots: usable_slots(item)}
    else
      _ -> nil
    end
  end

  def catalogue_item(_, _), do: nil

  def search(version, revision, slot, query, offset) when slot in @slots do
    with {:ok, picker} <- Picker.fetch(version, revision) do
      Picker.search(picker, %{"slot" => slot, "query" => query, "kind" => "all", "offset" => offset}, &allowed?/2)
    end
  end

  def search(_, _, _, _, _), do: :error

  defp allowed?(%{summary: %{id: "type:" <> _}}, _), do: false
  defp allowed?(item, slot), do: slot in usable_slots(item)

  # An off-hand candidate may still need Giant's Blood to activate. The
  # normal guide picker remains independent of equipment-specific rules.
  defp usable_slots(%{class: class}) when class in ["Two Hand Mace", "Two Hand Sword", "Two Hand Axe"], do: @hands
  defp usable_slots(%{class: class}) when class in ~w(Spear Flail), do: ~w(main1 main2 main3)
  defp usable_slots(item), do: item.slots

  def describe(gear, "base:" <> key) do
    case gear["bases"][key] do
      nil ->
        :error

      base ->
        {:ok,
         %{
           name: base["name"],
           type: base["item_class"],
           tags: base["tags"],
           requirements: requirements(base, nil),
           bonuses: @bonuses,
           effects: [],
           outside: [],
           flags: [],
           unique: false
         }}
    end
  end

  def describe(gear, "unique:" <> key) do
    case gear["uniques"][key] do
      nil ->
        :error

      item ->
        base = gear["bases"][item["base"]]
        {bonuses, flags, outside, reviewed} = unique_rules(item, gear)

        {:ok,
         %{
           name: item["name"],
           type: base["item_class"] || item["item_class"],
           tags: base["tags"] || [],
           requirements: requirements(base, item["required_level"]),
           bonuses: bonuses,
           effects: item["effects"] || [],
           outside: outside,
           flags: flags,
           reviewed: reviewed,
           unique: true
         }}
    end
  end

  def describe(_, _), do: :error

  defp requirements(base, level) do
    case base["requirements"] do
      %{"level" => lvl, "strength" => str, "dexterity" => dex, "intelligence" => int} ->
        %{level: max(lvl, level || 0), str: str, dex: dex, int: int}

      _ ->
        %{level: level}
    end
  end

  defp unique_rules(item, gear) do
    case Yap.Calculations.Profiles.fetch(item, gear) do
      {:ok, fields, flags, outside} ->
        {fields, flags, outside, true}

      :unreviewed ->
        case Yap.Calculations.Profiles.restriction(item, gear) do
          {flag, remaining} -> {@bonuses, [flag], remaining, false}
          nil -> {@bonuses, [], item["effects"] || [], false}
        end
    end
  end

  def validate(gear, %{"item" => id, "rolls" => rolls} = item) when is_map(rolls) do
    name = Map.get(item, "label", "")

    with true <-
           is_binary(name) and byte_size(name) <= 160 and String.valid?(name) and not String.contains?(name, <<0>>),
         true <- String.length(name) <= 40,
         {:ok, description} <- describe(gear, id),
         {:ok, values} <- values(description.bonuses, rolls),
         {:ok, level} <- level(item["required_level"], description.requirements.level) do
      {:ok, %{"item" => id, "rolls" => values, "label" => String.trim(name), "required_level" => level}}
    else
      _ -> :error
    end
  end

  def validate(_, _), do: :error

  defp level(nil, _), do: {:ok, nil}
  defp level("", _), do: {:ok, nil}

  defp level(text, base) do
    case number(text) do
      value when value in 1..100 and (is_nil(base) or value >= base) -> {:ok, value}
      _ -> :error
    end
  end

  defp values(bonuses, rolls) do
    allowed = Map.new(bonuses, fn {key, _, range} -> {Atom.to_string(key), range} end)

    Enum.reduce_while(rolls, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      case {allowed[key], number(value)} do
        {nil, _} ->
          {:halt, :error}

        {_, :blank} ->
          {:cont, {:ok, acc}}

        {range, n} when is_integer(n) ->
          if n in range do
            {:cont, {:ok, Map.put(acc, key, n)}}
          else
            {:halt, :error}
          end

        _ ->
          {:halt, :error}
      end
    end)
  end

  defp number(""), do: :blank
  defp number(n) when is_integer(n), do: n

  defp number(text) when is_binary(text) and byte_size(text) <= 6 do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> :error
    end
  end

  defp number(_), do: :error

  def resolve(_, _, _, nil), do: {:ok, %{level: 100, items: %{}}}

  def resolve(gear, version, set, %{level: level, items: items})
      when level in 1..100 and is_map(items) and map_size(items) <= 10 do
    with {:ok, picker} <- Picker.fetch(version, gear["revision"]) do
      Enum.reduce_while(items, {:ok, %{level: level, items: %{}}}, fn {slot, raw}, {:ok, acc} ->
        with true <- slot in slots(set),
             {:ok, %{"item" => id, "rolls" => rolls, "required_level" => level}} <- validate(gear, raw),
             %{slots: permitted, class: class} <- catalogue_item(picker, id),
             true <- slot in permitted,
             {:ok, item} <- describe(gear, id) do
          bonuses = for {key, _, _} <- item.bonuses, value = rolls[Atom.to_string(key)], into: %{}, do: {key, value}
          requirements = %{item.requirements | level: level || item.requirements.level}
          equipped = Map.merge(item, %{slot: slot, type: class, values: bonuses, id: id, requirements: requirements})
          {:cont, {:ok, put_in(acc, [:items, slot], equipped)}}
        else
          _ -> {:halt, :error}
        end
      end)
    end
  end

  def resolve(_, _, _, _), do: :error
end
