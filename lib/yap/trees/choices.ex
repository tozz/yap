defmodule Yap.Trees.Choices do
  @moduledoc """
  Additional allocation rules and skill descriptions for one export. Some
  choices are effects of a single socket, others have child sockets. Both
  cost one point at the parent.
  """
  alias Yap.Trees.Graph

  # Path Seeker's extra starts are in the English effect text, not edges.
  # Resolve the game IDs against this release's roster, never against coordinates.
  @paths %{"AscendancyRanger3Notable8_1" => "Sorceress", "AscendancyRanger3Notable8_3" => "Warrior"}
  @manifold "AscendancyDuelist1ThreeWeaponSetsNode_"
  @weapon_master "AscendancyMercenary2Notable8"
  @wisdom "AscendancyRanger3Notable9"
  @entwined "AscendancyDruid1Notable1"
  @entwined_condition " of allocated Keystone Passive Skills can be allocated without being connected to your tree"
  @travel_effects %{
    "Damage" => "damage",
    "[Armour], [Evasion] and [EnergyShield|Energy Shield]" => "defences",
    "Cost [Efficiency]" => "efficiency"
  }

  def overrides(data) do
    used =
      for c <- data["classes"],
          branch <- [c | c["ascendancies"]],
          {_, key} <- branch["overridePairs"] || %{},
          do: to_string(key)

    Map.take(data["skillOverrides"] || %{}, used)
  end

  def extract!(nodes, roster, overrides) do
    check_rule_overrides!(nodes, roster)
    links = Graph.links(nodes)
    tabs = grant_tabs(nodes, overrides)
    starts = Map.new(roster, &{&1.name, &1.start})
    ascendancies = for c <- roster, a <- c.ascendancies, into: MapSet.new(), do: a.id

    # Check both halves of each pair. A partial export must not silently
    # turn an allocation with restrictions into an ordinary passive.
    variants =
      for {key, %{"ascendancyId" => _} = node} <- nodes,
          node["isMultipleChoiceVariant"] == true or Map.has_key?(node, "variantEffects"),
          into: %{} do
        unless node["isMultipleChoiceVariant"] == true and is_list(node["variantEffects"]) and
                 node["isMultipleChoice"] != true do
          raise ArgumentError, "Invalid choice variant at #{key}"
        end

        options = Enum.map(node["variantEffects"], &option!(&1, tabs))
        check_options!(key, options)
        {key, options}
      end

    effects = for {key, options} <- variants, option <- options, do: {option["key"], key}
    owners = Map.new(effects)

    if length(effects) != map_size(owners) or Enum.any?(Map.keys(owners), &Map.has_key?(nodes, &1)) do
      raise ArgumentError, "Ambiguous passive variant IDs"
    end

    children =
      for {key, node} <- nodes,
          node["isMultipleChoiceOption"] == true or Map.has_key?(node, "multipleChoiceParent") do
        parent = to_string(node["multipleChoiceParent"])

        unless node["isMultipleChoiceOption"] == true and nodes[parent]["isMultipleChoice"] == true and
                 links[key] == [parent] do
          raise ArgumentError, "Invalid choice parent at #{key}"
        end

        option = %{"key" => key, "child" => true}

        case @paths[node["id"]] do
          nil -> {parent, option}
          name -> {parent, Map.put(option, "start", Map.fetch!(starts, name))}
        end
      end

    grouped = Enum.group_by(children, &elem(&1, 0), &elem(&1, 1))

    for {key, %{"isMultipleChoice" => true}} <- nodes do
      check_options!(key, Map.get(grouped, key, []))
    end

    # Check known conversions even if both fields vanished in a new export.
    conversions =
      for {key, node} <- nodes,
          node["id"] in [@manifold, @weapon_master] or Map.has_key?(node, "passivePointsGranted") or
            Map.has_key?(node, "weaponPassivePointsGranted"),
          into: %{} do
        change = node["passivePointsGranted"]

        unless is_integer(change) and change < 0 and node["weaponPassivePointsGranted"] === -change do
          raise ArgumentError, "Invalid weapon set conversion at #{key}"
        end

        {key, -change}
      end

    manifold = Enum.find(Map.keys(conversions), &(nodes[&1]["id"] == @manifold))
    masteries = Enum.filter(Map.get(links, manifold, []), &(nodes[&1]["isFree"] == true))

    # An incomplete mastery must not become an ordinary shared ascendancy passive.
    for {key, %{"name" => "Weapon Mastery: " <> _}} <- nodes, key not in masteries do
      raise ArgumentError, "Invalid weapon mastery at #{key}"
    end

    # Each Warband position has one inert placeholder and several unlockable
    # passives. Explicitly exclude the placeholder from *both* validators.
    placeholders =
      for {key, _} <- variants,
          base <- links[key],
          is_nil(nodes[base]["unlockConstraint"]),
          Enum.any?(links[key], &same_position?(nodes[base], nodes[&1])),
          do: base

    for {key, %{"unlockConstraint" => constraint}} <- nodes do
      requirements = constraint["nodes"]

      unless (is_nil(constraint["ascendancy"]) or MapSet.member?(ascendancies, constraint["ascendancy"])) and
               is_list(requirements) and requirements != [] and
               Enum.all?(requirements, fn id ->
                 is_integer(id) and (Map.has_key?(nodes, to_string(id)) or Map.has_key?(owners, to_string(id)))
               end) do
        raise ArgumentError, "Invalid unlock requirement at #{key}"
      end
    end

    %{
      "options" => Map.merge(variants, grouped),
      "grantTabs" => tabs,
      "owners" => owners,
      "conversions" => conversions,
      "manifold" => manifold,
      "wisdom" => rule(nodes, @wisdom, &wisdom!/1),
      "entwined" => rule(nodes, @entwined, &entwined!/1),
      "masteries" => Enum.sort(masteries),
      "placeholders" => Enum.sort(placeholders)
    }
  end

  # Both validators use a single unlock socket for the whole export. An
  # override may change its artwork, but changing the rule needs branch data.
  defp check_rule_overrides!(nodes, roster) do
    for character <- roster,
        branch <- [character | character.ascendancies],
        {key, replacement} <- Map.get(branch, :overrides, %{}),
        original = nodes[key],
        original["id"] in [@wisdom, @entwined] or replacement["id"] in [@wisdom, @entwined],
        original["id"] != replacement["id"] or original["stats"] != replacement["stats"] do
      raise ArgumentError, "Unsupported allocation rule override at #{key}"
    end
  end

  defp rule(nodes, id, extract) do
    Enum.find_value(nodes, fn
      {key, %{"id" => ^id, "stats" => stats}} -> Map.put(extract.(stats), "key", key)
      _ -> nil
    end)
  end

  # The export describes the extra travel effects in prose rather than as
  # variantEffects. Keep their markup and values from the pinned release.
  defp wisdom!(stats) do
    lines = Enum.flat_map(stats, &String.split(&1, "\n"))

    effects =
      for "Attribute Passive Skills can instead grant " <> effect <- lines,
          [_, subject] <- [Regex.run(~r/^\d+% increased (.+)$/, effect)],
          id = @travel_effects[subject],
          into: %{},
          do: {id, effect}

    unless map_size(effects) == map_size(@travel_effects) and map_size(effects) == length(lines) do
      raise ArgumentError, "Unknown Traveller's Wisdom effects"
    end

    %{"effects" => effects}
  end

  # Base radii in tree coordinates × 0.84. The 1.0.1 export still lists
  # Medium neighbours and only one keystone per node even in overlapping areas.
  defp entwined!(["Non-Keystone Passive Skills in Medium Radius" <> @entwined_condition]), do: %{"radius" => 966}
  defp entwined!(["Non-Keystone Passive Skills in Very Large Radius" <> @entwined_condition]), do: %{"radius" => 1260}
  defp entwined!(_), do: raise(ArgumentError, "Unknown Entwined Realities effect")

  defp same_position?(a, %{"unlockConstraint" => _} = b) do
    (a["x"] - b["x"]) ** 2 + (a["y"] - b["y"]) ** 2 < 4
  end

  defp same_position?(_, _), do: false

  defp option!(%{"effect" => id, "stats" => stats} = effect, tabs) when is_integer(id) and is_list(stats) do
    unless stats != [] and Enum.all?(stats, &(is_binary(&1) and String.trim(&1) != "")) do
      raise ArgumentError, "Invalid choice effects"
    end

    option = %{"key" => to_string(id), "stats" => stats}

    case effect["grantedSkill"] do
      nil ->
        option

      %{"typeLine" => name} = skill ->
        actions = actions(skill)
        info = grant(skill)
        info = if actions == Map.get(tabs, name, []), do: info, else: Map.put(info, "tabs", actions)
        Map.put(option, "grants", %{name => info})
    end
  end

  defp option!(_, _), do: raise(ArgumentError, "Invalid passive choice")

  defp check_options!(key, options) do
    if length(options) < 2 or length(Enum.uniq_by(options, & &1["key"])) != length(options) do
      raise ArgumentError, "Missing or duplicate choices at #{key}"
    end
  end

  # The first tab describes the grant itself. Further named tabs describe
  # actions, commands or triggered effects, never additional passive stats.
  # Omit the example gem's level-specific values and anonymous stat pages.
  defp grant_tabs(nodes, overrides) do
    effects = Stream.concat(nodes, overrides)
    variants = Stream.flat_map(effects, fn {_, node} -> node["variantEffects"] || [] end)

    # Keep one shared entry for identical actions. A choice can have
    # the same display name as another choice or the base grant. Give
    # the base grant priority and store differing actions on the choice.
    by_name = fn sources ->
      for %{"grantedSkill" => %{"typeLine" => name} = skill} <- sources,
          is_binary(name),
          reduce: %{} do
        acc ->
          tabs = actions(skill)
          Map.update(acc, name, tabs, fn prior -> if prior == tabs, do: tabs, else: [] end)
      end
    end

    primary = by_name.(Stream.map(effects, &elem(&1, 1)))
    Map.merge(by_name.(variants), primary) |> Map.reject(fn {_, tabs} -> tabs == [] end)
  end

  defp actions(%{"gemTabs" => [_ | tabs]}), do: Enum.flat_map(tabs, &tab/1)
  defp actions(_), do: []

  defp tab(%{"name" => name, "pages" => pages}) when is_binary(name) and is_list(pages) do
    name = String.trim(name)

    descriptions =
      for %{"description" => text} <- pages,
          is_binary(text),
          text = String.trim(text),
          text != "",
          uniq: true,
          do: text

    if name == "" or descriptions == [] do
      []
    else
      [%{"name" => name, "description" => Enum.join(descriptions, "\n")}]
    end
  end

  defp tab(_), do: []

  def grant(%{"secDescrText" => description} = skill) when is_binary(description) do
    tags = for %{"name" => "[" <> _ = tags, "values" => []} <- skill["properties"] || [], do: tags
    %{description: description, tags: Enum.join(tags, ", ")}
  end
end
