defmodule YapWeb.ExploreLive.Passives do
  @moduledoc false

  alias Yap.Calculations.Objective
  alias Yap.GameData
  alias Yap.Trees.Graph

  def context(tree, class, state, goal) do
    character = tree.classes[class]
    branch = Objective.branch(character, goal.ascendancy)

    %{
      tree: tree,
      class_start: character["start"],
      state: state,
      from_class: Map.get(goal, :origin) == :class,
      branch: branch["id"],
      branch_start: branch["start"],
      pool: branch["base"] || branch["id"],
      overrides: Map.merge(character["overrides"], branch["overrides"] || %{})
    }
  end

  # Capture the original physical connections from a validated snapshot,
  # including alternate starts and choice children. An isolated radius
  # purchase did not have a wire to refund.
  def connections(ctx, set) do
    %{tree: tree, state: state} = ctx
    nodes = Map.merge(state["allocated"], state["sets"][set] || %{})

    options =
      for {key, value} <- nodes,
          option <- tree.choices["options"][key] || [],
          option["key"] == value,
          do: {key, option}

    starts = for {_, %{"start" => start}} <- options, do: start
    roots = [ctx.class_start | List.wrap(ctx.branch_start) ++ starts]
    connected = Graph.reachable(tree.links, roots, nodes)

    children = for {key, %{"child" => true, "key" => id}} <- options, MapSet.member?(connected, key), do: id
    Enum.sort(children ++ MapSet.to_list(connected))
  end

  def find(ctx, query, count, offset \\ 0) do
    case query |> String.trim() |> String.downcase() |> String.replace("’", "'") do
      "" ->
        {[], false}

      term ->
        results =
          for {key, original} <- ctx.tree.nodes,
              available?(ctx, key),
              node = ctx.overrides[key] || original,
              name = String.downcase(node["name"]),
              String.contains?(name, term) or matches?(ctx, node, key, term) do
            {name != term, not String.starts_with?(name, term), original["isNotable"] != true, name, key}
          end

        entries =
          results
          |> Enum.sort()
          |> Enum.slice(offset, count)
          |> Enum.map(fn record -> describe(ctx, elem(record, 4)) end)

        {entries, length(results) > offset + count}
    end
  end

  # Both inline variants and choice children are purchased at their
  # parent socket. Match the same effect text the player can read.
  defp matches?(ctx, node, key, term) do
    matches_stats?(ctx, node, term) or
      Enum.any?(ctx.tree.choices["options"][key] || [], fn option ->
        effect = resolve(option, ctx)
        contains?(GameData.plain(effect["name"] || ""), term) or matches_stats?(ctx, effect, term)
      end)
  end

  defp matches_stats?(ctx, node, term) do
    Enum.any?(node["stats"], fn line ->
      contains?(GameData.plain(line), term) or matches_grant?(grant(ctx.tree, node, line), term)
    end)
  end

  defp contains?(text, term), do: String.contains?(String.downcase(text), term)

  defp matches_grant?(nil, _), do: false

  defp matches_grant?(grant, term) do
    contains?(grant.description, term) or
      Enum.any?(grant.tabs, &(contains?(&1.name, term) or contains?(&1.description, term)))
  end

  def tabs(tree, name, skill \\ nil) do
    for tab <- skill["tabs"] || tree.choices["grantTabs"][name] || [] do
      %{name: tab["name"], description: GameData.plain(tab["description"])}
    end
  end

  defp grant(tree, node, "Grants Skill: <underline>{" <> label) do
    name = String.trim_trailing(label, "}")

    case (node["grants"] || tree.grants)[name] do
      %{"description" => text} = skill -> %{description: GameData.plain(text), tabs: tabs(tree, name, skill)}
      nil -> nil
    end
  end

  defp grant(_, _, _), do: nil

  defp available?(ctx, key) do
    Objective.available?(ctx.tree, key, ctx.pool, ctx.branch) and
      (ctx.from_class or not Objective.set_node?(ctx.state, key))
  end

  def inspect_node(ctx, key, preview, set) do
    targetable = available?(ctx, key)

    # A passive can be visible even when only another set owns it.
    # Show its details without borrowing that set's purchase or offering
    # to pin a weapon mastery as a shared passive.
    mastery = key in ctx.tree.choices["masteries"] and ctx.tree.nodes[key]["ascendancyId"] == ctx.pool

    if targetable or mastery or Objective.set_node?(ctx.state, key) do
      value = purchase(preview, set, key) || purchase(ctx.state, set, key)
      entry = describe(ctx, key, value)
      effect = travel_effect(ctx.tree, value)
      stats = if effect, do: [GameData.plain(effect)], else: entry.stats
      grants = grant_details(ctx, key, value)
      Map.merge(entry, %{stats: stats, grants: grants, selected: value, targetable: targetable})
    end
  end

  # Include only the selected variant's skill. Descriptions stay separate
  # from the passive bonuses, links and choices used by the route planner.
  defp grant_details(ctx, key, value) do
    node = ctx.overrides[key] || ctx.tree.nodes[key]
    choice = Enum.find(ctx.tree.choices["options"][key] || [], &(&1["key"] == value))

    effects =
      case choice do
        nil ->
          [node]

        option ->
          variant = resolve(option, ctx)
          # An option can replace the same grant with a different follow-up.
          [%{node | "stats" => node["stats"] -- variant["stats"]}, variant]
      end

    for effect <- effects, line <- effect["stats"], grant = grant(ctx.tree, effect, line), uniq: true, do: grant
  end

  defp purchase(plan, set, key), do: plan["allocated"][key] || plan["sets"][set][key]

  defp travel_effect(_, "str"), do: "+5 to Strength"
  defp travel_effect(_, "dex"), do: "+5 to Dexterity"
  defp travel_effect(_, "int"), do: "+5 to Intelligence"
  defp travel_effect(tree, value), do: tree.choices["wisdom"]["effects"][value]

  def describe(ctx, key, choice \\ nil) do
    original = ctx.tree.nodes[key]
    node = ctx.overrides[key] || original
    options = ctx.tree.choices["options"][key] || []
    choices = Enum.map(options, &option(&1, ctx))
    effect = Enum.find_value(choices, fn {label, value} -> if value == choice, do: label end)

    %{
      key: key,
      name: node["name"],
      stats: Enum.map(node["stats"], &GameData.plain/1),
      type: type(original),
      selected: ctx.state["allocated"][key],
      options: choices,
      choice: effect || travel(original, choice)
    }
  end

  defp travel(%{"isGenericAttribute" => true}, value) when value in ~w(str dex int), do: String.upcase(value)
  defp travel(%{"isGenericAttribute" => true}, value) when is_binary(value), do: String.capitalize(value)
  defp travel(_, _), do: nil

  defp resolve(%{"key" => key, "child" => true}, ctx), do: ctx.overrides[key] || ctx.tree.nodes[key]
  defp resolve(option, _), do: option

  defp option(option, ctx) do
    effect = resolve(option, ctx)
    {Enum.map_join(List.wrap(effect["name"]) ++ effect["stats"], " · ", &GameData.plain/1), option["key"]}
  end

  defp type(%{"ascendancyId" => id}) when not is_nil(id), do: "Ascendancy"
  defp type(%{"isKeystone" => true}), do: "Keystone"
  defp type(%{"isNotable" => true}), do: "Notable"
  defp type(%{"isJewelSocket" => true}), do: "Jewel socket"
  defp type(_), do: "Passive"
end
