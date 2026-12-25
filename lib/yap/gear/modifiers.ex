defmodule Yap.Gear.Modifiers do
  @moduledoc """
  Join the class → tag group → base index once per patch. Share each
  pool across its bases, and retain every referenced modifier once.
  A conditional modifier is also listed in its ordinary generation pool.
  """

  def join!(bases, classes, groups, mods) do
    {members, pools} =
      for {class, %{"name" => label}} <- classes,
          {tags, group} <- Map.fetch!(groups, label),
          ids = Enum.filter(group["bases"], &Map.has_key?(bases, &1)),
          ids != [],
          reduce: {%{}, %{}} do
        {members, pools} ->
          key = class <> "/" <> tags

          indexed =
            Enum.reduce(ids, members, fn id, acc ->
              unless bases[id]["item_class"] == class and Enum.join(bases[id]["tags"], ",") == tags and
                       not Map.has_key?(acc, id) do
                raise ArgumentError, "Conflicting mod pools for #{id}"
              end

              Map.put(acc, id, key)
            end)

          {indexed, Map.put(pools, key, pool!(group, mods))}
      end

    linked =
      Map.new(bases, fn {id, item} ->
        pool = members[id] || raise ArgumentError, "Missing mod pool for #{id}"
        {id, Map.put(item, "pool", pool)}
      end)

    implicits = Enum.flat_map(bases, fn {_, item} -> item["implicits"] end)
    ids = Enum.flat_map(pools, fn {_, types} -> types |> Map.values() |> List.flatten() end)

    modifiers =
      for id <- Enum.uniq(implicits ++ ids), into: %{} do
        mod = Map.fetch!(mods, id)
        unless valid?(mod), do: raise(ArgumentError, "Invalid modifier #{id}")
        {id, mod}
      end

    {linked, pools, modifiers}
  end

  defp pool!(%{"mods" => types, "conditional_mods" => conditional}, mods) do
    pools =
      for {kind, groups} <- types, into: %{} do
        ids =
          for {type, members} <- groups, {id, level} <- members do
            case Map.fetch(mods, id) do
              {:ok, %{"generation_type" => ^kind, "type" => ^type, "required_level" => ^level}} -> id
              _ -> raise ArgumentError, "Invalid #{kind} modifier reference #{id}"
            end
          end

        {kind, Enum.sort(ids)}
      end

    available = pools |> Map.values() |> List.flatten() |> MapSet.new()

    unless is_list(conditional || []) and Enum.all?(conditional || [], &MapSet.member?(available, &1)) do
      raise ArgumentError, "Unlisted conditional modifier"
    end

    Map.put(pools, "conditional", conditional || [])
  end

  defp valid?(%{"stats" => stats, "required_level" => level, "groups" => groups, "text" => text}) do
    is_integer(level) and level >= 0 and is_list(groups) and (is_nil(text) or is_binary(text)) and
      is_list(stats) and Enum.all?(stats, &range?/1)
  end

  defp valid?(_), do: false

  defp range?(%{"id" => key, "min" => lo, "max" => hi}) do
    is_binary(key) and key != "" and is_integer(lo) and is_integer(hi) and lo <= hi
  end

  defp range?(_), do: false

  @doc "Ordinary, unconditional stat suggestions. This does not predict crafting odds."
  def ordinary(%{"bases" => bases, "pools" => pools, "mods" => mods}, base_id) do
    case Map.fetch(bases, base_id) do
      :error ->
        :error

      {:ok, base} ->
        pool = Map.fetch!(pools, base["pool"])
        conditional = MapSet.new(pool["conditional"])

        rows =
          for kind <- ~w(prefix suffix),
              id <- Map.get(pool, kind, []),
              not MapSet.member?(conditional, id),
              mod = Map.fetch!(mods, id),
              mod["is_essence_only"] != true and mod["stats"] != [] and is_binary(mod["text"]) and mod["text"] != "" do
            {id, mod}
          end

        {:ok, rows}
    end
  end
end
