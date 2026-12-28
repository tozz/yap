defmodule YapWeb.ExploreLive.Passives do
  @moduledoc false

  alias Yap.Calculations.Objective
  alias Yap.Calculations.Synergies.Links
  alias Yap.{Explore, GameData, Trees}
  alias Yap.Trees.Graph
  alias YapWeb.GameTips

  def context(ws, at) do
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    snapshot = Explore.snapshot(ws, at)
    context(tree, ws.plan["class"], snapshot, %{ascendancy: snapshot["ascendancy"]})
  end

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
      %{"description" => text} = skill ->
        %{name: name, description: GameData.plain(text), tabs: tabs(tree, name, skill)}

      nil ->
        nil
    end
  end

  defp grant(_, _, _), do: nil

  defp available?(ctx, key) do
    Objective.available?(ctx.tree, key, ctx.pool, ctx.branch) and
      (ctx.from_class or not Objective.set_node?(ctx.state, key))
  end

  def inspect_node(ctx, socket, preview, set) do
    # Choice children are validated against a single parent link at import.
    # Both the purchase and the controls for choosing an effect live there.
    key =
      case ctx.tree.nodes[socket] do
        %{"isMultipleChoiceOption" => true} ->
          [parent] = ctx.tree.links[socket]
          parent

        _ ->
          socket
      end

    targetable = available?(ctx, key)

    # A passive can be visible even when only another set owns it.
    # Show its details without borrowing that set's purchase or offering
    # to pin a weapon mastery as a shared passive.
    mastery = key in ctx.tree.choices["masteries"] and ctx.tree.nodes[key]["ascendancyId"] == ctx.pool

    if targetable or mastery or Objective.set_node?(ctx.state, key) do
      original = purchase(ctx.state, set, key)
      current = purchase(preview, set, key) || original
      # The inspected child can differ from both the old and proposed
      # purchases. Keep its description and Alt-click identity independent.
      value = if key == socket, do: current, else: socket
      entry = describe(ctx, key, value)
      effect = travel_effect(ctx.tree, value)
      stats = if effect, do: [GameData.plain(effect)], else: entry.stats
      grants = grant_details(ctx, key, value)
      selected = if key == socket, do: current, else: current == socket

      Map.merge(entry, %{
        socket: socket,
        stats: stats,
        grants: grants,
        original: original,
        selected: selected,
        targetable: targetable
      })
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

  def removed_choices(state, set, removed) do
    for key <- removed, value = purchase(state, set, key), is_binary(value), into: %{}, do: {key, value}
  end

  def equipped(ctx, set, key), do: describe(ctx, key, purchase(ctx.state, set, key))

  def references(ctx, set, revision, suggestions \\ []) do
    nodes = Map.merge(ctx.state["allocated"], ctx.state["sets"][set] || %{})
    extra = for key <- suggestions, not is_map_key(nodes, key), available?(ctx, key), do: {key, nil}

    passives =
      for {key, value} <- Enum.concat(nodes, extra),
          node = ctx.tree.nodes[key],
          node["isNotable"] || node["isKeystone"] || node["ascendancyId"],
          entry = describe(ctx, key, value) do
        grant_names =
          for grant <- grant_details(ctx, key, value) do
            [
              {grant.name, GameTips.lines([grant.name, grant.description])}
              | Enum.map(grant.tabs, &{&1.name, GameTips.lines([&1.name, &1.description])})
            ]
          end

        [{entry.name, entry.tip} | grant_names]
      end

    rows = Links.active(ctx.state["skills"] || [], set)
    entries = GameTips.linked(revision, rows) ++ List.flatten(passives)

    for {name, texts} <- Enum.group_by(entries, &elem(&1, 0), &elem(&1, 1)),
        [tip] <- [Enum.uniq(texts)],
        into: %{},
        do: {name, tip}
  end

  defp travel_effect(_, "str"), do: "+5 to Strength"
  defp travel_effect(_, "dex"), do: "+5 to Dexterity"
  defp travel_effect(_, "int"), do: "+5 to Intelligence"
  defp travel_effect(tree, value), do: tree.choices["wisdom"]["effects"][value]

  def describe(ctx, key, choice \\ nil) do
    original = ctx.tree.nodes[key]
    node = ctx.overrides[key] || original
    options = for option <- ctx.tree.choices["options"][key] || [], do: {option["key"], option_lines(option, ctx)}
    choices = for {id, lines} <- options, do: {Enum.join(lines, " · "), id}
    effect = Enum.find_value(choices, fn {label, value} -> if value == choice, do: label end)
    stats = Enum.map(node["stats"], &GameData.plain/1)
    selected = choice || ctx.state["allocated"][key]
    tip = tip(ctx, key, node["name"], stats, options, selected)

    %{
      key: key,
      name: node["name"],
      stats: stats,
      tip: tip,
      option_tips: for({id, _} <- options, into: %{}, do: {id, tip(ctx, key, node["name"], stats, options, id)}),
      type: type(original),
      selected: ctx.state["allocated"][key],
      options: choices,
      choice: effect || travel(original, choice)
    }
  end

  defp tip(ctx, key, name, stats, options, selected) do
    effects =
      case travel_effect(ctx.tree, selected) do
        nil ->
          case List.keyfind(options, selected, 0) do
            {_, lines} -> [stats, lines]
            nil -> [stats, Enum.map(options, &elem(&1, 1))]
          end

        text ->
          GameData.plain(text)
      end

    grants =
      for grant <- grant_details(ctx, key, selected) do
        [grant.description, Enum.map(grant.tabs, &[&1.name, &1.description])]
      end

    GameTips.lines([name, effects, grants])
  end

  defp travel(%{"isGenericAttribute" => true}, value) when value in ~w(str dex int), do: String.upcase(value)
  defp travel(%{"isGenericAttribute" => true}, value) when is_binary(value), do: String.capitalize(value)
  defp travel(_, _), do: nil

  defp resolve(%{"key" => key, "child" => true}, ctx), do: ctx.overrides[key] || ctx.tree.nodes[key]
  defp resolve(option, _), do: option

  defp option_lines(option, ctx) do
    effect = resolve(option, ctx)
    Enum.map(List.wrap(effect["name"]) ++ effect["stats"], &GameData.plain/1)
  end

  defp type(%{"ascendancyId" => id}) when not is_nil(id), do: "Ascendancy"
  defp type(%{"isKeystone" => true}), do: "Keystone"
  defp type(%{"isNotable" => true}), do: "Notable"
  defp type(%{"isJewelSocket" => true}), do: "Jewel socket"
  defp type(_), do: "Passive"
end
