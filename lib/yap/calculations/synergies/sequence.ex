defmodule Yap.Calculations.Synergies.Sequence do
  @moduledoc """
  A small dependency graph for one reviewed way of playing a skill.
  Effects belong to this particular player and target. A step runs once,
  even when it supplies several prerequisites. A consumed effect is gone.
  Alternative producers (for example the two different Whirlwinds) have
  separate sequences so their costs and positioning rules stay distinct.
  """

  def build(id, title, outcome, steps, opts \\ []) do
    %{
      id: id,
      title: title,
      outcome: outcome,
      steps: steps,
      buttons: Keyword.fetch!(opts, :buttons),
      fallback: Keyword.get(opts, :fallback),
      checks: Keyword.get(opts, :checks, [])
    }
  end

  def step(skill, gives, instruction, opts \\ []) do
    %{
      skill: skill,
      gives: List.wrap(gives),
      instruction: instruction,
      needs: Keyword.get(opts, :needs, []),
      spends: Keyword.get(opts, :spends, []),
      links: Keyword.get(opts, :links, []),
      suggestions: Keyword.get(opts, :suggestions, [])
    }
  end

  def keys(%{steps: steps}) do
    Enum.flat_map(steps, fn step ->
      [step.skill | Enum.map(step.links ++ step.suggestions, &elem(&1, 0))]
    end)
  end

  def resolve(%{steps: steps, outcome: outcome}, available) do
    producers = for step <- steps, effect <- step.gives, into: %{}, do: {effect, step}
    state = %{available: MapSet.new(available), used: MapSet.new(), ordered: []}

    with {:ok, result} <- provide(outcome, producers, state, []) do
      {:ok, Enum.reverse(result.ordered)}
    end
  end

  defp provide(effect, producers, state, visiting) do
    step = producers[effect]

    cond do
      effect in state.available -> {:ok, state}
      is_nil(step) -> {:error, {:missing, effect}}
      step in visiting -> {:error, {:cycle, effect}}
      step in state.used -> {:error, {:spent, effect}}
      true -> perform(step, producers, state, [step | visiting])
    end
  end

  defp perform(step, producers, state, visiting) do
    required = step.needs ++ step.spends

    prerequisites =
      Enum.reduce_while(required, {:ok, state}, fn effect, {:ok, acc} ->
        case provide(effect, producers, acc, visiting) do
          {:ok, _} = success -> {:cont, success}
          error -> {:halt, error}
        end
      end)

    # A later prerequisite may have spent an earlier one.
    with {:ok, before} <- prerequisites,
         nil <- Enum.find(required, &(&1 not in before.available)),
         {:ok, after_cost} <- spend(step.spends, before.available) do
      {:ok,
       %{
         available: Enum.into(step.gives, after_cost),
         used: MapSet.put(before.used, step),
         ordered: [step | before.ordered]
       }}
    else
      {:error, _} = error -> error
      missing -> {:error, {:spent, missing}}
    end
  end

  defp spend([], available), do: {:ok, available}

  defp spend([effect | rest], available) do
    if effect in available do
      spend(rest, MapSet.delete(available, effect))
    else
      {:error, {:spent, effect}}
    end
  end
end
