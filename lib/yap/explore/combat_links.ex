defmodule Yap.Explore.CombatLinks do
  @moduledoc """
  One optional open support socket on the measured attack. Validate the
  whole resulting skill list, including any shared or exclusive sockets.
  Actual effects, hand restrictions and costs are checked in the replay.
  """
  alias Yap.Builds.Skills
  alias Yap.Gems

  alias Yap.Calculations.Mechanics.Support

  def available?(key), do: Support.combat_links(key) != []

  def options(%{supports: true, combat: %{skill: key, goal: goal, rows: rows}} = ctx) when goal != "survival" do
    with true <- available?(key),
         %{"supports" => links, "set" => set} when length(links) < 5 <- Enum.find(rows, &(&1["id"] == key)),
         {:ok, %{"gems" => gems}} <- Gems.fetch(ctx.ws.plan["gem_revision"]) do
      for id <- Support.combat_links(key),
          gem = gems[id],
          support = %{skill: key, set: set, id: id, name: gem["name"], tier: gem["level"], attack: gems[key]["name"]},
          proposed = add(rows, support),
          Skills.valid?(ctx.tree, gems, %{"allocated" => ctx.request.original, "skills" => proposed}),
          do: support
    else
      _ -> []
    end
  end

  def options(_), do: []

  def add(rows, %{skill: key, id: link}) do
    Enum.map(rows, fn
      %{"id" => ^key} = row -> Map.update!(row, "supports", &(&1 ++ [link]))
      other -> other
    end)
  end
end
