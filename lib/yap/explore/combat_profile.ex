defmodule Yap.Explore.CombatProfile do
  @moduledoc """
  Private observations on an equipped rotation. Only normalized fields for
  the chosen attack are persisted. A hit measured on a different character
  state should never become the damage of a new weapon by accident.
  """
  alias Yap.Explore
  alias Yap.Explore.Combat

  def fetch(ws, at, set) do
    state = Explore.snapshot(ws, at)

    with %{} <- state,
         %{"source" => source, "inputs" => params} when is_map(params) <-
           get_in(ws.goals.data, ["combat", key(at, state, set)]) do
      if source == source(ws, state, set, params), do: {:ok, params}, else: :changed
    else
      _ -> :none
    end
  end

  def change(ws, at, set, params) do
    with true <- set in Explore.sets(ws, at) or {:error, :invalid},
         state = Explore.snapshot(ws, at),
         {:ok, profile} <- validated(ws, at, set, state, params) do
      # Discard deleted or replaced milestones. A moved or renamed milestone
      # keeps its values, even when it used to be the last one in the guide.
      keys =
        for {snapshot, index} <- Enum.with_index(ws.plan["milestones"] || []),
            id <- ~w(1 2 3),
            do: key(index, snapshot, id)

      all = Map.take(ws.goals.data["combat"] || %{}, ~w(current/1 current/2 current/3) ++ keys)
      k = key(at, state, set)
      next = if profile, do: Map.put(all, k, profile), else: Map.delete(all, k)

      if map_size(next) == 0 do
        {:ok, Map.delete(ws.goals.data, "combat")}
      else
        {:ok, Map.put(ws.goals.data, "combat", next)}
      end
    end
  end

  defp validated(_, _, _, _, :forget), do: {:ok, nil}

  @max_fields Yap.Calculations.Combat.Settings.max_fields()
  defp validated(ws, at, set, state, params) when is_map(params) and map_size(params) <= @max_fields do
    with true <- Map.get(params, "against", "rotation") == "rotation" or {:error, :invalid},
         {:ok, report} <- Combat.run(ws, at, set, :equipped, Map.delete(params, "recommend")) do
      inputs = Combat.inputs(report)
      {:ok, %{"source" => source(ws, state, set, inputs), "inputs" => inputs}}
    end
  end

  defp validated(_, _, _, _, _), do: {:error, :invalid}

  defp key(:current, _, set), do: "current/" <> set
  defp key(_, state, set), do: hash(selection(state)) <> "/" <> set

  defp source(ws, state, set, inputs) do
    {identities, equipped} = Map.pop!(Explore.equipment(ws, set), :instances)

    setup =
      {Map.take(ws.plan, ~w(revision gem_revision class)), ws.revision, selection(state), set, equipped, identities,
       ws.viper_level, ws.squire_skill}

    # Never reinterpret a measured attack time as a base weapon interval.
    case inputs["attack"] do
      "SkillGemFallingThunder" -> hash({setup, :quarterstaff_interval})
      _ -> hash(setup)
    end
  end

  defp selection(state), do: Map.take(state, ~w(ascendancy allocated sets skills))

  defp hash(data) do
    :crypto.hash(:sha256, :erlang.term_to_binary(data, [:deterministic])) |> Base.url_encode64(padding: false)
  end
end
