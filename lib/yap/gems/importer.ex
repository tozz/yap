defmodule Yap.Gems.Importer do
  @moduledoc """
  Normalize RePoE's crafting data and type expressions for a single release.
  Read support families from Path of Building as text, never as executable Lua.
  """

  alias Yap.GameData
  alias Yap.Gems.{Scaling, Snapshot}
  import Yap.GameData, only: [get!: 1]

  @first ~U[2026-12-17 03:02:03Z]
  @family_sources %{
    "1.0.0" => "2795edf810049af7fb4844d0282bc99d654640a3",
    "1.0.1" => "faa9f4320f54276b69c5deafcae220f9be78c65c"
  }

  defdelegate releases!(), to: GameData
  defdelegate release(meta), to: GameData
  defdelegate family_patch(message), to: GameData, as: :export_patch

  # Wait for the matching export instead of applying an older game's support families.
  defp family_source!(patch) do
    Map.get_lazy(@family_sources, patch, fn ->
      GameData.commits(GameData.repository(:pob), "src/Data/Gems.lua")
      |> Stream.take_while(&(DateTime.compare(&1.published_at, @first) != :lt))
      |> Enum.find_value(fn entry ->
        if family_patch(entry.message) == patch, do: entry.revision
      end) || raise Yap.Gems.PendingFamiliesError, "Waiting for support families for patch #{patch}"
    end)
  end

  def download!(%{revision: revision} = meta) do
    source = family_source!(meta.patch)
    root = "https://raw.githubusercontent.com"
    pob = "#{root}/#{GameData.repository(:pob)}/#{source}/src/Data"
    families = get!("#{pob}/Gems.lua")
    effects = for file <- ~w(sup_dex sup_int sup_str other), do: get!("#{pob}/Skills/#{file}.lua")
    read = fn file -> get!("#{root}/#{GameData.repository(:repoe)}/#{revision}/data/#{file}.json") |> JSON.decode!() end
    gems = read.("skill_gems")
    skills = read.("skills")
    snapshot = decode!(meta, gems, skills, read.("gem_tags"), families, effects, source)
    %{snapshot | scaling: Scaling.extract!(gems, skills, snapshot.catalogue)}
  end

  def decode!(meta, gems, skills, tags, family_text, effects_text, source) do
    families = families(family_text)
    ignore_minions = minion_exclusions(effects_text)

    rows =
      for {id, gem} <- gems, available?(gem) do
        %{"base_item" => %{"id" => ^id, "display_name" => name}} = gem
        check!(Regex.match?(~r/\AMetadata\/Items\/Gems?\/\w{1,255}\z/, id), "Invalid gem ID")
        check!(is_binary(name) and String.trim(name) != "", "Missing gem name")
        check!(gem["gem_type"] in ~w(active spirit support), "Invalid gem type")
        check!(gem["color"] in ~w(r g b w), "Invalid gem color")
        effects = Enum.map(gem["grants_skills"], &Map.fetch!(skills, &1))
        labels = for key <- gem["tags"], label = Map.fetch!(tags, key), label && key != "support", do: clean(label)
        base = %{id: id, name: name, color: gem["color"], level: gem["crafting_level"], tags: labels}
        entry = gem_data(gem, effects, families[id] || [], ignore_minions)
        {Path.basename(id), Map.merge(base, entry)}
      end

    catalogue = Map.new(rows)
    check!(map_size(catalogue) == length(rows), "Gem ID collision")
    counts = Enum.frequencies_by(rows, fn {_, gem} -> gem.kind end)

    # Even a truncated export can include all three categories. Stay
    # comfortably below the smallest supported release (231/60/576).
    check!(
      Map.get(counts, "skill", 0) >= 200 and Map.get(counts, "spirit", 0) >= 50 and
        Map.get(counts, "support", 0) >= 500,
      "Incomplete gem catalogue"
    )

    covered = Enum.count(rows, fn {_, gem} -> gem.kind == "support" and gem.families != [] end)
    check!(covered * 10 >= counts["support"] * 9, "Incomplete support families")

    payload = meta |> Map.take([:revision, :version, :patch]) |> Map.merge(%{families: source, gems: catalogue})
    struct!(Snapshot, Map.put(meta, :catalogue, payload |> JSON.encode!() |> :zlib.gzip()))
  end

  defp available?(%{"base_item" => %{"release_state" => "released"}} = gem) do
    level = gem["crafting_level"]
    check!(is_integer(level) and level >= 0, "Invalid crafting level")

    (level > 0 or gem["is_lineage"] == true) and
      not String.starts_with?(gem["base_item"]["display_name"], ["Coming Soon", "[DNT"]) and
      not String.contains?(gem["support_text"] || "", "[DNT")
  end

  defp available?(_), do: false

  defp families(text) do
    # A truncated export can still contain enough complete records to pass
    # the coverage check. Require the containing table to be complete too.
    check!(
      Regex.match?(~r/^\h*return\s+\{/m, text) and Regex.match?(~r/\},\s*\}\s*\z/, text),
      "Incomplete support families"
    )

    # The Lua table keys can be aliases. Pair each gameId with only
    # the family in its own record, regardless of indentation.
    [_header | records] = String.split(text, ~r/^\h*\["Metadata\/Items\/Gems?\/[^"]+"\]\h*=\h*\{/m)

    Map.new(records, fn record ->
      [[_, id]] = Regex.scan(~r/^\h*gameId\h*=\h*"([^"]+)"/m, record)

      case Regex.scan(~r/^\h*gemFamily\h*=\h*"([^"]+)"/m, record) do
        [[_, family]] -> {id, String.split(family, ~r/,\s*/, trim: true)}
        [] -> {id, []}
      end
    end)
  end

  # RePoE exports the minion types but omits the per-support flag
  # that prevents the summoned creature from satisfying a requirement.
  defp minion_exclusions(files) do
    check!(files != [], "Missing minion restrictions")

    Enum.reduce(files, MapSet.new(), fn text, ids ->
      check!(
        Regex.match?(~r/^\h*return\h+function\h*\(/m, text) and Regex.match?(~r/\}\s*end\s*\z/, text),
        "Incomplete support effects"
      )

      [_header | records] = String.split(text, ~r/^\h*skills\["/m)

      excluded =
        for record <- records, Regex.match?(~r/^\h*ignoreMinionTypes\h*=\h*true,/m, record) do
          [id, _] = String.split(record, "\"]", parts: 2)
          id
        end

      check!(excluded != [], "Missing minion restrictions")
      MapSet.union(ids, MapSet.new(excluded))
    end)
  end

  defp types!(nil), do: []

  defp types!(types) when is_list(types) do
    check!(Enum.all?(types, &(is_binary(&1) and &1 != "")), "Invalid skill types")
    types
  end

  defp reservation!(effect) do
    case effect["static"]["reservations"]["spirit"] do
      nil ->
        amounts = for {_, row} <- effect["per_level"] || %{}, n = row["reservations"]["spirit"], is_integer(n), do: n

        case Enum.uniq(amounts) do
          [] -> nil
          [n] -> n
          _ -> "variable"
        end

      n when is_integer(n) and n >= 0 ->
        n

      _ ->
        raise ArgumentError, "Invalid Spirit reservation"
    end
  end

  defp gem_data(%{"gem_type" => "support"} = gem, [effect | _], families, ignore_minions) do
    %{
      "support_gem" => %{
        "allowed_types" => allowed,
        "excluded_types" => excluded,
        "added_types" => adds,
        "added_minion_types" => minions
      }
    } = effect

    check!(is_boolean(gem["is_lineage"]), "Missing support lineage")

    %{
      kind: "support",
      description: clean(gem["support_text"]),
      families: families,
      lineage: gem["is_lineage"],
      spirit: reservation!(effect),
      ignore_minions: MapSet.member?(ignore_minions, hd(gem["grants_skills"])),
      allowed: expression!(types!(allowed)),
      excluded: expression!(types!(excluded)),
      adds: types!(adds),
      minions: types!(minions)
    }
  end

  defp gem_data(gem, [primary | _] = effects, _, _) do
    # In RePoE gem_type "spirit" actually denotes Meta Skill Gems.
    # The uncut Spirit levels are 4, 8 and 14. Persistent minions cut
    # from ordinary skill gems have different levels.
    spirit? = gem["crafting_level"] in [4, 8, 14] and "persistent" in gem["tags"]

    parts =
      for %{"active_skill" => active} <- effects, is_map(active) do
        %{"types" => [_ | _] = types} = active
        %{types: types!(types), minions: types!(active["minion_types"])}
      end

    check!(parts != [], "Missing active skill")
    check!(is_list(gem["crafting_types"]), "Missing skill groups")

    %{
      kind: if(spirit?, do: "spirit", else: "skill"),
      description: clean(primary["active_skill"]["description"]),
      groups: types!(gem["crafting_types"]),
      meta: "meta" in gem["tags"],
      spirit: reservation!(primary),
      recommended: Enum.map(gem["recommended_supports"] || [], &Path.basename/1),
      parts: parts
    }
  end

  defp clean(text) do
    text
    |> String.replace(~r/\[([^\]|]+)\|([^\]]+)\]/, "\\2")
    |> String.replace(~r/\[([^\]]+)\]/, "\\1")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  # Support requirements are postfix expressions with an implicit OR
  # between any terms left on the stack.
  defp expression!(tokens) do
    Enum.reduce(tokens, 0, fn
      binary, depth when binary in ["AND", "OR"] and depth >= 2 -> depth - 1
      "NOT", depth when depth >= 1 -> depth
      value, depth when is_binary(value) and value not in ["AND", "OR", "NOT"] -> depth + 1
      _, _ -> raise ArgumentError, "Invalid support expression"
    end)

    tokens
  end

  defp check!(true, _), do: :ok
  defp check!(false, message), do: raise(ArgumentError, message)
end
