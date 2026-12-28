defmodule Yap.Gems.Scaling do
  @moduledoc """
  Server-only effect data from the same commit as the public picker.
  Use full game IDs, including skills granted by equipment and passives.
  Preload a comparison's small working set before starting any workers.
  """
  import Ecto.Query
  alias Yap.{GameData, Gems, Repo}
  alias Yap.Gems.Snapshot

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
    pending =
      Repo.all(
        from s in Snapshot,
          as: :snapshot,
          where: not exists(from row in "gem_scaling", where: row.revision == parent_as(:snapshot).revision, select: 1),
          select: map(s, [:version, :revision])
      )

    failures =
      for snapshot <- pending, {:error, reason} <- [sync(snapshot.revision, source)] do
        "#{snapshot.version} — #{reason}"
      end

    case failures do
      [] -> pending
      errors -> raise "Incomplete skill scaling. #{Enum.join(errors, ", ")}"
    end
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

  defp load(revision, ids) do
    Repo.all(from s in "gem_scaling", where: s.revision == ^revision and s.gem in ^ids, select: {s.gem, s.data})
    |> Map.new(fn {id, data} -> {id, data |> :zlib.gunzip() |> JSON.decode!()} end)
  end
end
