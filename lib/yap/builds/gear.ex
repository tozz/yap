defmodule Yap.Builds.Gear do
  @moduledoc """
  A slot holds one planned target and at most one interim option. Only
  catalogue references and author choices may be saved or shared.
  """
  alias Yap.Gear.Picker

  def catalogue(tree, %{"gear_revision" => revision} = plan) do
    steps = plan["milestones"]

    if Map.has_key?(plan, "gear") or (is_list(steps) and Enum.any?(steps, &match?(%{"gear" => _}, &1))) do
      Picker.fetch(tree.version, revision)
    else
      :error
    end
  end

  def catalogue(_, _), do: {:ok, nil}

  def valid?(tree, %{items: items}, %{"gear" => slots, "allocated" => nodes})
      when is_map(slots) and map_size(slots) in 1..19 do
    third? = Map.has_key?(nodes, tree.choices["manifold"])

    Enum.all?(slots, fn {slot, target} ->
      (third? or slot not in ~w(main3 off3)) and valid_target?(items, slot, target)
    end)
  end

  def valid?(_, _, %{"gear" => _}), do: false
  def valid?(_, _, _), do: true

  defp valid_target?(items, slot, %{"interim" => interim} = target) do
    primary = Map.delete(target, "interim")

    valid_item?(items, slot, primary, :target) and valid_item?(items, slot, interim, :interim) and
      Map.delete(primary, "importance") != interim
  end

  defp valid_target?(items, slot, target), do: valid_item?(items, slot, target, :target)

  defp valid_item?(items, slot, %{"item" => "unique:" <> _ = id} = value, position) do
    allowed?(items[id], slot) and
      case position do
        :target -> map_size(value) == 2 and value["importance"] in ~w(essential upgrade)
        :interim -> map_size(value) == 1
      end
  end

  defp valid_item?(items, slot, %{"item" => id, "stats" => stats} = value, _)
       when map_size(value) == 2 and is_binary(id) and is_list(stats) and length(stats) <= 6 do
    item = items[id]
    allowed?(item, slot) and Enum.uniq(stats) == stats and Enum.all?(stats, &Map.has_key?(item.stats, &1))
  end

  defp valid_item?(_, _, _, _), do: false

  defp allowed?(nil, _), do: false
  defp allowed?(item, slot), do: slot in item.slots
end
