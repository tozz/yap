defmodule Yap.Calculations.Passives do
  @moduledoc false

  # Socket keys describe topology. The effect ID and hash can both
  # change when a class or alternate ascendancy replaces that socket.
  def resolve(tree, gear, character, ascendancy, allocated) do
    branch = Enum.find(character["ascendancies"], &(&1["id"] == ascendancy))
    overrides = Map.merge(character["overrides"], branch["overrides"] || %{})

    entries =
      for {key, value} <- allocated, into: %{} do
        original = tree.nodes[key]
        node = overrides[key] || original
        option = Enum.find(tree.choices["options"][key] || [], &(&1["key"] == value))
        chosen = choice(original, option, value, tree, gear, overrides)
        {key, Map.put(effect(key, node, gear), :choice, chosen)}
      end

    unresolved =
      for {key, entry} <- entries,
          is_nil(entry.source) or (entry.choice != nil and is_nil(entry.choice.source)),
          do: {:passive, key}

    {entries, unresolved}
  end

  def granted_skills(entries) do
    for {_, entry} <- entries,
        %{source: %{"granted_skill" => id}} <- [entry, entry.choice],
        is_binary(id),
        uniq: true,
        do: id
  end

  defp choice(%{"isGenericAttribute" => true}, _, value, tree, _, _) do
    case value do
      key when key in ~w(str dex int) ->
        %{id: key, source: %{attribute: key, amount: 5}}

      key ->
        %{id: key, source: nil, text: [tree.choices["wisdom"]["effects"][key]]}
    end
  end

  defp choice(_, %{"child" => true}, key, tree, gear, overrides) do
    effect(key, overrides[key] || tree.nodes[key], gear)
  end

  # Variant effects have a selectable ID but no independent RePoE node.
  defp choice(_, %{"stats" => text} = option, key, _, _, _) do
    %{id: key, text: text, grants: option["grants"], source: nil}
  end

  defp choice(_, nil, _, _, _, _), do: nil

  defp effect(key, %{"skill" => hash, "id" => id, "stats" => text}, gear) do
    source =
      case gear["passives"][to_string(hash)] do
        %{"id" => ^id} = matched ->
          if (matched["from_hash"] || to_string(hash)) == key, do: matched

        _ ->
          nil
      end

    %{id: id, hash: hash, text: text, source: source}
  end
end
