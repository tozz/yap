defmodule Yap.Calculations.Interactions.Payoffs do
  @moduledoc """
  Surface the trigger, consumer and missing links even on an empty guide.
  Do not fold a copied projectile or a clone into the player's hit count.
  """
  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Chains
  alias Yap.Calculations.Chains.{Mirage, Validation}

  def applies?(ctx), do: decay?(ctx) or bow?(ctx) or mirage?(ctx)
  def kills?(_), do: false
  def fields(_), do: []

  defp decay?(ctx), do: Chains.provider(:decay) in ctx.input.granted_skills
  defp bow?(ctx), do: Enum.any?(ctx.input.equipment.items, fn {_, item} -> Chains.provider(:vortex) in item.grants end)
  defp mirage?(ctx), do: Mirage.provider() in ctx.input.granted_skills

  def evaluate(ctx, _) do
    [
      if(decay?(ctx), do: path(ctx, :decay, "Dreamer's Wrath")),
      if(bow?(ctx), do: path(ctx, :vortex, "Blazing Vortex")),
      if(mirage?(ctx), do: mirage(ctx))
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp path(ctx, kind, name) do
    with {:ok, _} <- Validation.source(kind, ctx),
         [%{name: attack} = first | _] <- paths(ctx, kind) do
      result(
        kind,
        name,
        summary(kind, attack),
        Enum.map(first.steps, & &1.instruction) ++ [first.condition, limit(kind)],
        %{status: :conditional, attack: first.key}
      )
    else
      {:error, reason} -> unavailable(kind, name, reason)
      [] -> unavailable(kind, name, "Add a compatible player attack on this set.")
    end
  end

  defp paths(ctx, kind) do
    for row <- ordered_skills(ctx), {:ok, recipe} <- [Validation.check(kind, ctx, ctx, row.key)], do: recipe
  end

  defp summary(:decay, attack), do: "Build Decay with #{attack}, then consume it before the kill."
  defp summary(:vortex, attack), do: "Place the vortex, then fire #{attack} into it."

  defp limit(:decay),
    do: "A lone boss does not need to die. Count only successful attack hits. The explosion cannot inflict Decay."

  defp limit(:vortex), do: "A copy is not a guaranteed hit. No return or extra vortex is assumed."

  defp mirage(ctx) do
    case Mirage.target(ctx) do
      nil ->
        unavailable(
          :mirage,
          "Mirage Deadeye",
          "Check the player projectile, a compatible bow, spear or crossbow and a separate socket."
        )

      target ->
        result(
          :mirage,
          "Mirage Deadeye",
          "Try #{target.attack} in the Mirage socket.",
          [
            Mirage.instruction(target),
            "Base duration #{number(target.duration_ms / 1000)} s at rank #{ctx.rank}. Base cooldown 10 s. No automatic uptime or copied hits are counted."
          ],
          %{status: :conditional, target: target.key}
        )
    end
  end
end
