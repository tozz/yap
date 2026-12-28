defmodule Yap.Explore.Combat do
  @moduledoc """
  Construct both sides of a comparison from the account workspace or a
  generated direction. Proposals are values retained by LiveView, never
  submitted build, item or calculation data.
  """
  alias Yap.{Calculations, Explore, Gems}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Progression
  alias Yap.Explore.{CharacterPlan, Routing, Trial, WeaponSets}

  @sets %{"1" => "Set I", "2" => "Set II", "3" => "Set III"}
  @rotation {"Attack and rotation", "rotation"}
  @change {"Current and proposed", "change"}

  def run(ws, at, set, source, params) when is_map(params) and map_size(params) <= 64 do
    ids = Explore.sets(ws, at)
    menu = comparisons(source, ids, set)
    value = Map.get(params, "against", elem(hd(menu), 1))

    with true <- set in ids and List.keymember?(menu, value, 1),
         {:ok, first, second} <- pair(ws, at, set, source, value),
         {:ok, result} <- Calculations.Combat.compare(first, second, mode(value), params, preferred(source)) do
      {:ok, Map.merge(result, %{against: value, menu: menu})}
    else
      false -> {:error, :invalid}
      {:error, _} = error -> error
    end
  end

  def run(_, _, _, _, _), do: {:error, :invalid}

  defp preferred(%CharacterPlan{direction: %{chain: _, skills: [key]}}), do: key
  defp preferred(%WeaponSets{action: {:chain, _, key, _, _}}), do: key
  defp preferred(%WeaponSets{action: {:mirage, key, _}}), do: key
  defp preferred(%WeaponSets{action: {:enable, _, key}}), do: key
  defp preferred(%Routing{target: {key, _}}) when key in [:viper_opening, :viper_limit], do: "SkillGemViperStrike"
  defp preferred(%Routing{trial: %{outcome: key}}) when key in [:stack, :all_hits, :necrotic], do: "SkillGemViperStrike"
  defp preferred(_), do: nil

  defp comparisons(:equipped, ids, set) do
    [@rotation | for(id <- ids, id != set, do: {"#{@sets[set]} and #{@sets[id]}", id})]
  end

  defp comparisons(%CharacterPlan{}, _, _), do: [@rotation]
  defp comparisons(%Routing{trial: %{scenario: :current}}, _, _), do: [@rotation]
  defp comparisons(%WeaponSets{action: {:chain, _, _, _, _}}, _, _), do: [@rotation, @change]
  defp comparisons(_, _, _), do: [@change, @rotation]

  defp mode("rotation"), do: :rotation
  defp mode("change"), do: :change
  defp mode(_), do: :sets

  defp pair(ws, at, set, %CharacterPlan{}, "rotation") do
    with {:ok, context} <- load(%{ws | viper_level: Progression.rank(ws.level)}, at, set) do
      estimated = Map.put(context, :estimated_rank, true)
      {:ok, estimated, estimated}
    end
  end

  defp pair(ws, at, set, :equipped, "rotation") do
    with {:ok, context} <- load(ws, at, set), do: {:ok, context, context}
  end

  defp pair(ws, at, set, :equipped, other) do
    with {:ok, a} <- load(ws, at, set), {:ok, b} <- load(ws, at, other), do: {:ok, a, b}
  end

  defp pair(ws, at, set, %WeaponSets{} = proposed, _) do
    if WeaponSets.cross_set?(proposed) do
      {:error, :cross_set}
    else
      Routing.exclusive(fn -> WeaponSets.combat_pair(ws, at, set, proposed) end)
    end
  end

  defp pair(ws, at, set, %Routing{at: at} = proposed, _) do
    with true <- proposed.source == Routing.source(ws),
         base = %{ws | level: proposed.level || ws.level},
         plan = Routing.project(base, proposed, :copy),
         next = %{base | plan: plan},
         next = if(proposed.trial, do: Trial.preview(next, proposed.trial), else: next),
         true <- set in Explore.sets(next, :current),
         {:ok, a} <- load(base, at, set),
         {:ok, b} <- load(next, :current, set) do
      {:ok, a, b}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp pair(_, _, _, _, _), do: {:error, :invalid}

  defp load(ws, at, set) do
    with {:ok, input} <- Calculations.prepare_saved(ws, at, set),
         {:ok, %{"gems" => gems}} <- Gems.fetch(input.scaling_revision) do
      rows = Explore.snapshot(ws, at)["skills"] || []
      opts = [squire: ws.squire_skill]
      context = Context.build(input, Calculations.evaluate(input), rows, gems, opts)
      {:ok, label_items(context, ws)}
    else
      _ -> {:error, :unavailable}
    end
  end

  def label_items(context, ws) do
    copies = Explore.Collection.labels(ws.items)

    labels =
      for slot <- Map.keys(context.input.equipment.items),
          label = copies[ws.slots[slot]],
          into: %{},
          do: {slot, label}

    Map.put(context, :labels, labels)
  end
end
