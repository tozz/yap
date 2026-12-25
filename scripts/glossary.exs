# Rebuild with "mix run scripts/glossary.exs" after syncing tree history.
# RePoE's data releases and GGG's tree releases have separate version numbers.
defmodule Glossary do
  @sources [
    {~w(1.0.1 1.0.0c), "a7e97e56aace74a9101d06475e71db1c95fc21a0"}
  ]

  def build do
    trees = Yap.Trees.versions()

    entries =
      Enum.flat_map(@sources, fn {versions, sha} ->
        url = "https://raw.githubusercontent.com/repoe-fork/poe2/#{sha}/data/keywords.json"
        %{status: 200, body: body} = Req.get!(url, decode_body: false)
        dictionary = JSON.decode!(body)

        Enum.map(versions, fn version ->
          snapshots = Enum.filter(trees, &(&1.version == version))

          if snapshots == [] do
            raise "Sync the missing #{version} history first"
          end

          ids = snapshots |> Enum.flat_map(&references/1) |> Enum.uniq()
          {version, Map.new(ids, &{&1, entry(&1, dictionary[&1])})}
        end)
      end)

    # Store one copy of shared terms, plus only the historical differences.
    [{_, latest} | older] = entries

    patches =
      Map.new(older, fn {version, terms} ->
        {version, Map.reject(terms, fn {id, term} -> term == latest[id] end)}
      end)

    File.mkdir_p!("priv/static/glossary")
    File.write!("priv/static/glossary/en.json", :json.format(%{"terms" => latest, "patches" => patches}))
  end

  defp references(tree) do
    data = tree.revision |> Yap.Trees.asset(:graph) |> :zlib.gunzip()
    data = data <> Yap.Trees.asset(tree.revision, :choices)
    for [id] <- Regex.scan(~r/\[([a-zA-Z][\w-]*)(?:\||\])/, data, capture: :all_but_first), do: id
  end

  # The release dictionary has no description for Fists of Stone.
  defp entry("HandWraps", _),
    do: [
      "Fists of Stone",
      "Equipped gloves become Fists of Stone. Their explicit modifiers change into stronger, related modifiers."
    ]

  defp entry(id, %{"term" => term, "definition" => text}) when is_binary(term) and is_binary(text) do
    body =
      text
      |> String.replace(~r/\[([^\]|]+)\|([^\]]+)\]/, "\\2")
      |> String.replace(~r/\[([^\]]+)\]/, "\\1")
      |> String.replace("\r", "")
      |> String.split("\n\n", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    if body != [] and String.trim(term) != "" do
      [term, summary(id, body)]
    end
  end

  # A missing definition keeps search working and masks newer text in older patches.
  defp entry(_, _), do: nil

  defp summary("LichSkeletalBuff", [_, bonuses | _]) do
    types =
      bonuses
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(&1, "• "))
      |> Enum.map_join("\n", fn line ->
        line
        |> String.replace_prefix("• Skeletal ", "")
        |> String.replace(" grant ", " · ")
        |> String.trim_trailing(".")
        |> String.replace("chance to Pierce a target", "Pierce chance")
        |> String.replace("of Damage Gained as Extra Cold Damage", "of damage as extra Cold")
      end)

    "Each replaced skeleton adds its own bonus.\n" <> types
  end

  defp summary("Stealth", _),
    do:
      "Enemies lose track of you. Leave their detection range before the cone reaches you. Sprinting in range, dealing or taking hit damage, or using most skills reveals you. Traps and Marks are exceptions."

  defp summary("Stun", _),
    do:
      "A hit can briefly interrupt the target and stop it from acting. Light Stun is a short interruption. Heavy Stun lasts longer and occurs when the stun bar fills."

  defp summary("Power", _),
    do:
      "Monster Power measures how dangerous an enemy is. Higher rarities count for more Power when a skill checks the enemies around it."

  defp summary("TacticianTotemBuff", _),
    do: "A placed totem grants an aura to players in range. The type of totem determines the bonus."

  defp summary(_, [first | rest]) do
    Enum.reduce_while(rest, first, fn line, result ->
      if String.length(result) + String.length(line) <= 265 and not String.ends_with?(line, ":") do
        {:cont, result <> "\n" <> line}
      else
        {:halt, result}
      end
    end)
  end
end

Glossary.build()
