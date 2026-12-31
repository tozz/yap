defmodule Yap.Explore.CombatLinks do
  @moduledoc """
  Shortlist individual links or coordinated socket changes. Only replace
  effects the combat model can price. Rank, measured player speed, trigger
  and situational links stay in place. Validate the entire resulting bar.
  """
  alias Yap.Builds.Skills
  alias Yap.Calculations.Mechanics.{Checks, Support}
  alias Yap.Calculations.Synergies.Links
  alias Yap.Gems

  def capacity(skill, goal, rows, set) do
    options = hosts(skill, goal, rows, set)
    room = Enum.any?(options, fn {row, _} -> length(row["supports"]) < 5 end)
    removable = Enum.any?(options, fn {row, gems} -> Enum.any?(row["supports"], &(&1 in gems)) end)
    {room, room or removable}
  end

  defp hosts(_, "survival", _, _), do: []

  defp hosts(skill, goal, rows, set) do
    for row <- Links.active(rows, set),
        keys = candidates(row["id"], skill, goal),
        keys != [],
        do: {row, keys}
  end

  defp candidates(skill, skill, _), do: Support.combat_links(skill)
  defp candidates(key, _, "combined"), do: if(Checks.summon?(key), do: Support.ally_links(), else: [])
  defp candidates(_, _, _), do: []

  def options(%{supports: mode, combat: %{skill: key, goal: goal, rows: rows}} = ctx)
      when mode in [true, :refit] and goal != "survival" do
    with {:ok, %{"gems" => gems}} <- Gems.fetch(ctx.ws.plan["gem_revision"]) do
      # Improve keeps the current Ascendancy. Filter new links only so
      # an existing conflict can still be resolved with a replacement.
      conflicts = Support.conflicts(ctx.reports[ctx.set].totals)

      for {%{"supports" => links} = row, candidates} <- hosts(key, goal, rows, ctx.set),
          keys = Enum.filter(candidates, &is_map(gems[&1])),
          removable = Enum.filter(links, &(&1 in keys)),
          added <- groups(keys -- (links ++ conflicts), mode),
          dropped <- drops(removable, mode, length(added), 5 - length(links)),
          change = change(row, gems, added, dropped),
          valid?(ctx, gems, change),
          do: change
    else
      _ -> []
    end
  end

  def options(_), do: []

  # A single addition keeps every existing gem. The extended mode may
  # change up to two sockets, always keeping at least the original count.
  defp groups(available, true), do: Enum.map(available, &[&1])
  defp groups(available, :refit), do: groups(available, true) ++ pairs(available)

  defp pairs(keys), do: for({a, i} <- Enum.with_index(keys), b <- Enum.drop(keys, i + 1), do: [a, b])

  defp drops(_, true, _, free), do: if(free > 0, do: [[]], else: [])

  defp drops(removable, :refit, needed, free) do
    for group <- [[] | groups(removable, :refit)],
        length(group) <= needed and length(group) + free >= needed,
        do: group
  end

  defp valid?(ctx, gems, support) do
    Skills.valid?(ctx.tree, gems, %{"allocated" => ctx.request.original, "skills" => add(ctx.combat.rows, support)})
  end

  defp change(%{"id" => key, "set" => set}, gems, added, dropped) do
    gem = fn id -> %{id: id, name: gems[id]["name"], tier: gems[id]["level"]} end
    additions = Enum.map(added, gem)

    Map.merge(hd(additions), %{
      skill: key,
      set: set,
      attack: gems[key]["name"],
      additions: additions,
      removed: Enum.map(dropped, gem)
    })
  end

  def add(rows, %{skill: key, set: set, additions: entries, removed: removed}) do
    added = Enum.map(entries, & &1.id)
    dropped = Enum.map(removed, & &1.id)

    Enum.map(rows, fn
      %{"id" => ^key, "set" => ^set} = row ->
        Map.update!(row, "supports", &((&1 -- dropped) ++ added))

      other ->
        other
    end)
  end

  # A legal pair need not have a legal first socket in both orders.
  # Only offer an intermediate step after validating the exact bar.
  def singles(ctx, %{additions: [_, _]} = change) do
    {:ok, %{"gems" => gems}} = Gems.fetch(ctx.ws.plan["gem_revision"])
    options = if length(change.removed) < 2, do: [[]], else: []

    for added <- change.additions,
        removed <- options ++ groups(change.removed, true),
        step = Map.merge(change, added) |> Map.merge(%{additions: [added], removed: removed}),
        valid?(ctx, gems, step),
        do: step
  end

  def singles(_, _), do: []
end
