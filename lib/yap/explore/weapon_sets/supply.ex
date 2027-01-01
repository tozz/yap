defmodule Yap.Explore.WeaponSets.Supply do
  @moduledoc """
  Shortlist hands from the private loadout first. A planned weapon is
  only a guide target. Never copy a synthetic instance into inventory.
  """
  alias Yap.Calculations.{Chains, Equipment, Requirements}
  alias Yap.Explore.Availability

  def bow(ctx) do
    Enum.find_value(Enum.sort(ctx.gear["uniques"]), fn {key, item} ->
      id = "unique:" <> key

      if item["game_id"] == "The Flame of Hope" and Availability.available?(ctx.ws.availability, id) do
        with {:ok, %{reviewed: true, grants: grants}} <- Equipment.describe(ctx.gear, id),
             true <- Chains.provider(:vortex) in grants do
          id
        else
          _ -> nil
        end
      end
    end)
  end

  def options(ctx, set, types, required) do
    slot = "main" <> set
    equipped = ctx.combat[set].input.equipment.items[slot]
    selected = ctx.state["gear"][slot]["item"]
    owned = copies(ctx, slot, set)

    target = fn id ->
      with true <- is_binary(id) and Availability.available?(ctx.ws.availability, id),
           %{class: class, slots: slots, summary: summary} <- Equipment.catalogue_item(ctx.picker, id),
           true <- class in types and slot in slots and required in [nil, id] do
        {:ok, item} = Equipment.describe(ctx.gear, id)
        %{id: id, name: summary.name, slot: slot, instance: nil, level: item.requirements.level}
      else
        _ -> nil
      end
    end

    current =
      if not is_nil(equipped) and equipped.type in types and required in [nil, equipped.id] and
           Availability.available?(ctx.ws.availability, equipped.id), do: [:current], else: []

    choices = Enum.filter(owned, &(&1.type in types and required in [nil, &1.id]))

    planned = target.(required || selected)
    spare = if is_nil(required), do: target.(base(ctx, types, slot))
    guide = Enum.reject([planned, spare], &(is_nil(&1) or (current != [] and &1.id == equipped.id)))

    ordered =
      Enum.sort_by(choices, &{&1.id not in ctx.ws.availability.required, &1.id != selected, &1.level, &1.instance})

    current ++ Enum.take(ordered, 3) ++ Enum.uniq(guide)
  end

  def copies(ctx, slot, set) do
    for {instance, raw} <- Enum.sort(ctx.ws.items),
        ctx.ws.slots[slot] != instance,
        id = raw["item"],
        Availability.available?(ctx.ws.availability, id),
        entry = Equipment.catalogue_item(ctx.picker, id),
        slot in entry.slots,
        {:ok, description} <- [Equipment.describe(ctx.gear, id)],
        item = Equipment.copy_level(description, raw),
        Requirements.verifiable?(item),
        level = item.requirements.level,
        level <= ctx.ws.level,
        Equipment.distinct?(Map.put(ctx.ws.slots, slot, instance)),
        not displaced_required?(ctx, id, slot, set) do
      %{
        instance: instance,
        id: id,
        name: item.name,
        type: entry.class,
        slot: slot,
        label: ctx.labels[instance],
        level: level,
        flags: item.flags
      }
    end
  end

  defp displaced_required?(ctx, id, slot, set) do
    required = ctx.ws.availability.required
    current = ctx.ws.items[ctx.ws.slots[slot]]["item"]
    other = for key <- Equipment.slots(set) -- [slot], do: ctx.ws.items[ctx.ws.slots[key]]["item"]
    current in required and current != id and current not in other
  end

  defp base(ctx, types, slot) do
    for {key, %{"item_class" => type, "requirements" => %{"level" => level}} = base} <- ctx.gear["bases"],
        type in types,
        id = "base:" <> key,
        Availability.available?(ctx.ws.availability, id),
        level <= ctx.ws.level and base["drop_level"] <= ctx.ws.level,
        not String.starts_with?(base["name"], "Runeforged "),
        item = Equipment.catalogue_item(ctx.picker, id),
        slot in item.slots do
      {level, id}
    end
    |> Enum.min(fn -> nil end)
    |> case do
      {_, id} -> id
      _ -> nil
    end
  end
end
