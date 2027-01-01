defmodule Yap.Calculations.Passives do
  @moduledoc false

  alias Yap.Calculations.Mechanics.Glory

  @travel_amount 5
  def travel_amount, do: @travel_amount

  defp overrides(character, ascendancy) do
    branch = Enum.find(character["ascendancies"], &(&1["id"] == ascendancy))
    Map.merge(character["overrides"], branch["overrides"] || %{})
  end

  # Alternate Ascendancies can reuse sockets. Ignore replacement hashes
  # when the actual passive name and effects are unchanged.
  def changed_overrides(_, _, same, same), do: MapSet.new()

  def changed_overrides(tree, character, from, to) do
    old = overrides(character, from)
    new = overrides(character, to)

    for key <- Map.keys(Map.merge(old, new)),
        before = old[key] || tree.nodes[key],
        after_node = new[key] || tree.nodes[key],
        before["name"] != after_node["name"] or before["stats"] != after_node["stats"],
        into: MapSet.new(),
        do: key
  end

  # Socket keys describe topology. The effect ID and hash can both
  # change when a class or alternate ascendancy replaces that socket.
  def resolve(tree, gear, character, ascendancy, allocated) do
    overrides = overrides(character, ascendancy)
    wisdom = tree.choices["wisdom"]

    effects =
      if ascendancy == "Ranger3" and wisdom != nil and is_map_key(allocated, wisdom["key"]) and
           Yap.Calculations.Mechanics.Release.passive?(gear, wisdom["key"], tree.nodes[wisdom["key"]]["skill"]) do
        wisdom["effects"]
      end

    entries =
      for {key, value} <- allocated, into: %{} do
        original = tree.nodes[key]
        node = overrides[key] || original
        option = Enum.find(tree.choices["options"][key] || [], &(&1["key"] == value))

        chosen =
          if original["isGenericAttribute"] do
            travel(value, effects)
          else
            choice(option, value, tree, gear, overrides)
          end

        entry = effect(key, node, gear) |> Yap.Calculations.Mechanics.SmallPassives.mark(ascendancy, original, node)
        {key, Map.put(entry, :choice, if(entry[:withheld], do: nil, else: chosen))}
      end

    unresolved =
      for {key, entry} <- entries,
          is_nil(entry.source) or (entry.choice != nil and is_nil(entry.choice.source)),
          do: {:passive, key}

    {entries, unresolved}
  end

  def granted_skills(entries) do
    ordinary =
      for {_, entry} <- entries,
          %{source: %{"granted_skill" => id}} <- [entry, entry.choice],
          is_binary(id),
          uniq: true,
          do: id

    if Glory.granted?(entries[Glory.socket()]) do
      [Glory.grant() | ordinary]
    else
      ordinary
    end
  end

  def withheld?(entries) do
    Enum.any?(entries, fn {_, entry} -> entry[:withheld] == true or entry[:choice][:withheld] == true end)
  end

  defp travel(key, _) when key in ~w(str dex int) do
    %{id: key, source: %{attribute: key, amount: @travel_amount}}
  end

  defp travel(key, effects) do
    effect = effects[key]
    %{id: key, source: if(effect, do: %{wisdom: effect}), text: [effect]}
  end

  defp choice(%{"child" => true}, key, tree, gear, overrides) do
    effect(key, overrides[key] || tree.nodes[key], gear)
  end

  # Variant effects have a selectable ID but no independent RePoE node.
  defp choice(%{"stats" => text} = option, key, _, _, _) do
    %{id: key, text: text, grants: option["grants"], source: nil}
  end

  defp choice(nil, _, _, _, _), do: nil

  @doc false
  def effect(key, %{"skill" => hash, "id" => id, "stats" => text} = node, gear) do
    source =
      case gear["passives"][to_string(hash)] do
        %{"id" => ^id} = matched ->
          if (matched["from_hash"] || to_string(hash)) == key, do: matched

        _ ->
          nil
      end

    # Class replacements can have flat attributes in the tree export even
    # when the numeric catalogue only contains the original socket.
    attributes =
      for key <- [:str, :dex, :int],
          amount = node[to_string(key)],
          is_integer(amount) and amount != 0,
          into: %{},
          do: {key, amount}

    if Yap.Calculations.Mechanics.Release.passive?(gear, key, hash) do
      %{id: id, hash: hash, name: node["name"], text: text, source: source, attributes: attributes}
    else
      # Some interaction checks also recognize a keystone by ID alone.
      # The stable socket still locates the unresolved passive for the UI.
      %{id: nil, hash: hash, name: node["name"], text: [], source: nil, attributes: %{}, withheld: true}
    end
  end
end
