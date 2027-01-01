defmodule Yap.Gear.Importer do
  require Logger

  @moduledoc """
  Import validated, patch-specific equipment, affixes and passive stat IDs.
  Only release commits supply versions. The unique-item supplement may
  arrive after the matching RePoE release and is discovered independently.
  """
  alias Yap.GameData
  alias Yap.Gear.{Equipment, Modifiers, Snapshot, Uniques}

  @first ~U[2026-12-17 03:02:03Z]
  # The first full unique tables include a correction after the initial
  # release. PoB's commit message for that correction has no patch label.
  @first_items %{revision: "13c66f805b8fe30bd4251dec68365b334e77fb18", published_at: ~U[2026-12-20 07:23:26Z]}

  defdelegate releases!(), to: GameData

  def supplements! do
    GameData.commits(GameData.repository(:pob), "src/Data/Uniques")
    |> Stream.take_while(&(DateTime.compare(&1.published_at, @first) != :lt))
    |> supplements()
  end

  def supplements(commits) do
    Enum.reduce(commits, %{"1.0.0" => @first_items}, fn entry, acc ->
      case GameData.export_patch(entry.message) do
        nil -> acc
        patch -> Map.update(acc, patch, entry, &newer(entry, &1))
      end
    end)
  end

  defp newer(a, b) do
    if Snapshot.order_key(a) > Snapshot.order_key(b), do: a, else: b
  end

  @files ~w(item_classes base_items uniques mods mods_by_base passive_skill_trees/Default ascendancies)
  def download!(%Snapshot{} = snapshot) do
    manifest = GameData.manifest!(:repoe, snapshot.repoe_revision)
    items = item_files!(snapshot.pob_revision)

    data =
      for file <- @files, into: %{} do
        {file, manifest |> GameData.read!("data/#{file}.json") |> JSON.decode!()}
      end

    decode!(snapshot, data, manifest.blobs, items)
  end

  defp item_files!(nil), do: []

  defp item_files!(revision) do
    files = GameData.manifest!(:pob, revision)

    for path <- Map.keys(files.blobs), Regex.match?(~r/\Asrc\/Data\/Uniques\/[a-z]+\.lua\z/, path) do
      GameData.read!(files, path)
    end
  end

  def decode!(%Snapshot{} = snapshot, data, blobs, files) do
    {bases, classes} = Equipment.bases!(data["base_items"], data["item_classes"])
    {bases, pools, mods} = Modifiers.join!(bases, classes, data["mods_by_base"], data["mods"])
    uniques = Uniques.build!(data["uniques"], bases, files)
    passives = passive_stats!(data["passive_skill_trees/Default"]["passives"], data["ascendancies"])

    # Lower bounds leave room for balancing changes while rejecting
    # truncated or mismatched sources, including a partial PoB directory.
    unless map_size(bases) >= 1_500 and map_size(classes) >= 30 and map_size(uniques) >= 450 and
             map_size(mods) >= 2_100 and map_size(passives) >= 5_000 do
      raise ArgumentError, "Incomplete equipment or passive export"
    end

    covered = Enum.count(uniques, fn {_, item} -> item["status"] == "matched" end)

    if snapshot.pob_revision && covered * 10 < map_size(uniques) * 7 do
      raise ArgumentError, "Incomplete unique item supplement"
    end

    paths =
      for collection <- [bases, uniques], {_, %{"art" => path}} <- collection, into: %{} do
        {path, blobs["data/" <> path]}
      end

    if Enum.count(paths, fn {_, sha} -> GameData.valid_sha?(sha) end) * 10 < map_size(paths) * 7 do
      raise ArgumentError, "Incomplete equipment artwork index"
    end

    catalogue = %{
      revision: snapshot.revision,
      patch: snapshot.patch,
      version: snapshot.version,
      format: snapshot.format,
      repoe_revision: snapshot.repoe_revision,
      pob_revision: snapshot.pob_revision,
      classes: classes,
      bases: bases,
      uniques: uniques,
      pools: pools,
      mods: mods,
      unique_modifiers: Yap.Gear.ModifierGroups.for_items(bases, uniques, data["mods"]),
      passives: passives
    }

    pending = Yap.Calculations.Mechanics.Validation.changed_profiles(catalogue)

    if pending != [] do
      Logger.warning("Gear #{snapshot.revision} needs calculation review for #{Enum.join(pending, ", ")}")
    end

    %{snapshot | catalogue: pack(catalogue), image_sources: pack(paths)}
  end

  defp pack(data), do: data |> JSON.encode!() |> :zlib.gzip()

  # Alternate ascendancies replace effects while retaining the original
  # socket keys. Track the expected source socket as well as the new ID.
  defp passive_stats!(base, ascendancies) do
    passives =
      for {branch, entry} <- ascendancies, replacement <- entry["passive_overrides"] || [], reduce: base do
        entries ->
          %{"from_hash" => from, "to_passive" => %{"hash" => hash} = node} = replacement
          key = to_string(hash)
          source = to_string(from)

          unless Map.has_key?(base, source) and not Map.has_key?(entries, key) and node["ascendancy"] in [nil, branch] do
            raise ArgumentError, "Invalid passive replacement for #{source}"
          end

          Map.put(entries, key, Map.put(node, "from_hash", source))
      end

    Map.new(passives, fn {key, node} ->
      %{"hash" => hash, "id" => id, "stats" => stats} = node

      unless is_integer(hash) and to_string(hash) == key and is_binary(id) and id != "" and
               is_map(stats) and Enum.all?(stats, fn {stat, value} -> stat != "" and is_integer(value) end) do
        raise ArgumentError, "Invalid passive stats at #{key}"
      end

      {key, Map.take(node, ~w(id stats skill_points weapon_set_points granted_skill buff_definitions from_hash))}
    end)
  end
end
