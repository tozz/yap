defmodule Yap.Gems.Scaling do
  @moduledoc """
  Server-only effect data from the same commit as the public picker.
  Use full game IDs, including skills granted by equipment and passives.
  Preload a comparison's small working set before starting any workers.
  """
  import Ecto.Query
  alias Yap.{GameData, Gems, Repo}
  alias Yap.Gems.Snapshot

  @doc "Use the same Spirit reservation on the public socket and private skill."
  def reservation(effect) do
    base = effect["static"]["reservations"]["spirit"]
    ranks = for {_, row} <- effect["per_level"] || %{}, do: row["reservations"]["spirit"]
    amounts = [base | ranks] |> Enum.reject(&is_nil/1) |> Enum.uniq()

    # Fixed costs can be repeated or inherited. A conflicting rank must
    # never pass as the fixed price displayed by the picker.
    cond do
      Enum.any?(amounts, &(not is_integer(&1) or &1 < 0)) -> :invalid
      amounts == [] -> nil
      length(amounts) == 1 -> hd(amounts)
      is_nil(base) -> "variable"
      true -> :invalid
    end
  end

  # Extra grants can include incomplete, unavailable placeholders. Keep
  # all usable grants and require every public picker entry to resolve.
  def extract!(gems, skills, catalogue \\ nil) do
    rows =
      for {id, gem} <- gems, data = record(id, gem, skills), into: %{} do
        {id, data}
      end

    required =
      if catalogue do
        %{"gems" => picker} = catalogue |> :zlib.gunzip() |> JSON.decode!()
        Enum.map(picker, fn {_, gem} -> gem["id"] end)
      else
        Map.keys(gems)
      end

    for id <- required, not Map.has_key?(rows, id) do
      raise ArgumentError, "Invalid skill scaling for #{id}"
    end

    rows
  end

  defp record(
         id,
         %{"base_item" => %{"id" => id}, "grants_skills" => [_ | _] = grants, "requirement_weights" => weights},
         skills
       )
       when is_map(weights) do
    effects = Enum.map(grants, &effect(&1, skills[&1]))

    if Enum.all?(~w(strength dexterity intelligence), &(is_integer(weights[&1]) and weights[&1] >= 0)) and
         Enum.all?(effects) do
      %{"weights" => weights, "effects" => effects}
    end
  end

  defp record(_, _, _), do: nil

  defp effect(
         key,
         %{"per_level" => levels, "stat_sets" => [_ | _] = sets, "stats" => stats, "static" => static} = skill
       )
       when is_binary(key) and is_map(stats) and is_map(static) do
    if levels?(levels) and Enum.all?(sets, &valid_set?/1) do
      skill
      |> Map.take(~w(cast_time is_support per_level stat_sets static stats active_skill support_gem))
      |> Map.put("id", key)
    end
  end

  defp effect(_, _), do: nil

  defp valid_set?(%{"id" => id, "per_level" => levels, "static" => static})
       when is_binary(id) and is_map(static), do: levels?(levels)

  defp valid_set?(_), do: false

  defp levels?(levels) do
    is_map(levels) and map_size(levels) > 0 and
      Enum.all?(levels, fn {key, value} -> is_map(value) and Regex.match?(~r/\A[1-9]\d*\z/, key) end)
  end

  # An installed public pin may predate the private rows or have been
  # published concurrently by another server. Repair it independently.
  def sync!(source \\ __MODULE__) do
    installed = inventory()

    pending =
      for snapshot <- Repo.all(from s in Snapshot, select: map(s, [:version, :revision])),
          not Map.has_key?(installed, snapshot.revision),
          do: snapshot

    failures =
      for snapshot <- pending, {:error, reason} <- [sync(snapshot.revision, source)] do
        "#{snapshot.version} — #{reason}"
      end

    case failures do
      [] -> pending
      errors -> raise "Incomplete skill scaling. #{Enum.join(errors, ", ")}"
    end
  end

  defp complete?(revision, ids) do
    {:ok, %{"gems" => gems}} = Gems.snapshot(revision)
    present = MapSet.new(ids)
    Enum.all?(gems, fn {_, gem} -> gem["id"] in present end)
  rescue
    # The per-snapshot sync below reports a bad picker without skipping
    # any other revisions.
    _ -> false
  end

  defp sync(revision, source) do
    {gems, skills} = source.load!(revision)
    install!(revision, extract!(gems, skills, Gems.asset(revision)))
  rescue
    error -> {:error, String.slice(Exception.message(error), 0, 240)}
  end

  def load!(revision) do
    manifest = GameData.manifest!(:repoe, revision)
    read = fn file -> manifest |> GameData.read!("data/#{file}.json") |> JSON.decode!() end
    {read.("skill_gems"), read.("skills")}
  end

  def install!(revision, scaling) do
    rows =
      for {id, data} <- scaling do
        %{revision: revision, gem: id, data: data |> JSON.encode!() |> :zlib.gzip()}
      end

    Repo.insert_all("gem_scaling", Enum.sort_by(rows, & &1.gem), on_conflict: :nothing, log: false)
  end

  # A route search evaluates many sets and levels in its own process.
  # Share immutable scaling rows for that search only. Include missing
  # grants so a partial snapshot doesn't repeat the same lookup either.
  @cache {__MODULE__, :cache}
  def with_cache(fun) do
    previous = Process.put(@cache, %{})

    try do
      fun.()
    after
      case previous do
        nil -> Process.delete(@cache)
        cache -> Process.put(@cache, cache)
      end
    end
  end

  def skill_name(row) do
    Enum.find_value(row["effects"] || [], & &1["active_skill"]["display_name"])
  end

  # Item-only skills are absent from the socketable gem picker. An item can
  # name a grant without its ID, and the same name can describe different
  # skills (e.g. Parry with a sword or a buckler). Never guess between them.
  def grant_description(revision, name, class) when is_binary(revision) do
    entries = Map.get(descriptions(revision), name, [])

    case Enum.uniq_by(entries, &elem(&1, 1)) do
      [{_, text}] ->
        text

      _ ->
        case for({classes, text} <- entries, class in classes, uniq: true, do: text) do
          [text] -> text
          _ -> nil
        end
    end
  end

  def grant_description(_, _, _), do: nil

  # Only a complete snapshot is immutable. Another process or server can
  # finish a partial installation without invalidating this VM's cache.
  defp descriptions(revision) do
    key = {__MODULE__, :descriptions, revision}

    case :persistent_term.get(key, nil) do
      nil ->
        rows = snapshot(revision)

        entries =
          for {_, row} <- rows,
              effect <- row["effects"],
              %{"display_name" => name, "description" => text} = skill <- [effect["active_skill"]],
              is_binary(text) and text != "" do
            {name, {skill["weapon_restrictions"] || [], GameData.plain(text)}}
          end

        index = Enum.group_by(entries, &elem(&1, 0), &elem(&1, 1))
        if map_size(rows) > 0 and complete?(revision, Map.keys(rows)), do: :persistent_term.put(key, index)
        index

      index ->
        index
    end
  end

  @doc "Calculation data only. Withhold providers whose mechanical evidence has changed."
  def reviewed(revision, ids), do: fetch(revision, Yap.Calculations.Mechanics.Release.allowed(revision, ids))

  def for_build(%{review: %{checked_grants: verified}}, revision, ids) when verified != revision,
    do: matching(revision, verified, ids)

  def for_build(_, revision, ids), do: reviewed(revision, ids)

  @doc "During a split refresh only trust exact copies of individually reviewed grants."
  def matching(revision, verified, ids) do
    expected = reviewed(verified, ids)
    for {id, row} <- fetch(revision, Map.keys(expected)), expected[id] == row, into: %{}, do: {id, row}
  end

  def fetch(_, []), do: %{}

  def fetch(revision, ids) do
    case Process.get(@cache) do
      nil -> load(revision, ids)
      cache -> cached(cache, revision, ids)
    end
  end

  defp cached(cache, revision, ids) do
    rows = Map.get(cache, revision, %{})

    rows =
      case Enum.reject(ids, &Map.has_key?(rows, &1)) do
        [] ->
          rows

        missing ->
          fetched = load(revision, missing)
          updated = for id <- missing, into: rows, do: {id, fetched[id]}
          Process.put(@cache, Map.put(cache, revision, updated))
          updated
      end

    for id <- ids, data = rows[id], into: %{}, do: {id, data}
  end

  @doc "Count rows for complete revisions, including non-socketable grants."
  def inventory do
    # Auxiliary skills can hide missing picker entries even when the
    # count looks sufficient. Sync and the coverage baseline must agree.
    installed =
      Repo.all(from row in "gem_scaling", select: {row.revision, row.gem})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    for {revision, ids} <- installed, complete?(revision, ids), into: %{}, do: {revision, length(ids)}
  end

  @doc false
  def snapshot(revision) do
    load(revision, :all)
  end

  defp load(revision, ids) do
    rows = from s in "gem_scaling", where: s.revision == ^revision, select: {s.gem, s.data}
    rows = if ids == :all, do: rows, else: from(s in rows, where: s.gem in ^ids)

    Repo.all(rows)
    |> Map.new(fn {id, data} -> {id, data |> :zlib.gunzip() |> JSON.decode!()} end)
  end
end
