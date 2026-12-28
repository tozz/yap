defmodule Yap.Stash.Rollover do
  @moduledoc """
  Preview and confirm a private season change. The LiveView retains only the
  impact, names and expected versions. Rebuild that preview under the owner's
  write lock before changing any assignments, including older Gear exports.
  """
  import Ecto.Query
  alias Yap.{Builds, Repo}
  alias Yap.Builds.{Build, Plan}
  alias Yap.Explore.Collection
  alias Yap.Stash.Season
  alias Yap.Users.Scope

  @derive {Inspect, only: [:mode, :count, :assignments]}
  defstruct [:source, :active, :mode, :name, :builds, :count, :assignments, :standard_count, :versions]

  def preview(scope, source, operation) do
    with {:ok, review, _} <- prepare(scope, source, operation), do: {:ok, review}
  end

  def confirm(scope, review, typed_name \\ nil)

  def confirm(%Scope{user: %{id: owner}} = scope, %__MODULE__{source: %{user_id: owner} = source} = review, typed_name) do
    Season.transact(scope, fn ->
      # Ordinary guide edits can update the build title independently.
      Repo.all(from b in owned_builds(scope, source), lock: "FOR UPDATE", select: b.id)

      with {:ok, ^review, data} <- prepare(scope, source, operation(review)),
           true <- review.mode != :wipe or matches_name?(typed_name, source.name) or {:error, :confirm_name} do
        apply_review(scope, review, data)
      else
        {:error, :confirm_name} = error -> error
        _ -> {:error, :stale}
      end
    end)
    |> Season.notify(scope)
  end

  def confirm(_, _, _), do: {:error, :unavailable}

  defp matches_name?(typed, name) when is_binary(typed) and byte_size(typed) <= 256 do
    String.valid?(typed) and String.normalize(typed, :nfc) == name
  end

  defp matches_name?(_, _), do: false

  defp operation(%{mode: :rename, name: name}), do: {:rename, name}
  defp operation(%{mode: mode, name: nil}), do: mode
  defp operation(%{mode: mode, name: name}), do: {:start, name, mode}

  defp prepare(%Scope{user: %{id: owner}} = scope, %Season{user_id: owner} = source, op) when is_binary(owner) do
    seasons = Season.list(scope)

    with true <- source in seasons or {:error, :stale},
         {:ok, mode, name} <- validate(source, op, seasons) do
      standard = Enum.find(seasons, & &1.standard)
      ids = if mode == :transfer, do: [source.id, standard.id], else: [source.id]
      rows = Repo.all(from(c in Collection, where: c.user_id == ^owner and c.stash_id in ^ids), log: false)
      {from, into} = Enum.split_with(rows, &(&1.stash_id == source.id))
      destination = Map.new(into, &{&1.gear_revision, &1})
      count = count_items(from)

      with :ok <- allowed(mode, count, from, destination) do
        builds = impact(scope, source, from)

        review = %__MODULE__{
          source: source,
          active: hd(seasons),
          mode: mode,
          name: name,
          count: count,
          standard_count: count_items(into),
          assignments: Enum.sum_by(builds, & &1.slots),
          builds: builds,
          versions: Map.new(rows, &{{&1.stash_id, &1.gear_revision}, &1.version})
        }

        {:ok, review, %{rows: from, destination: destination, standard: standard}}
      end
    end
  end

  defp prepare(_, _, _), do: {:error, :unavailable}

  defp count_items(rows), do: Enum.sum_by(rows, &map_size(&1.items))

  defp impact(scope, source, rows) do
    # Resolve catalogue names in the view, outside the write transaction.
    used =
      for row <- rows,
          labels = Collection.labels(row.items),
          {id, profile} <- row.loadouts,
          {slot, copy} <- profile["slots"] do
        {id, %{slot: slot, revision: row.gear_revision, item: row.items[copy]["item"], label: labels[copy]}}
      end
      |> Enum.sort_by(fn {id, assignment} -> {id, assignment.slot, assignment.revision} end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    for build <- Builds.list(scope), build.stash_id == source.id do
      assignments = Map.get(used, build.id, [])
      %{id: build.id, name: build.name, slots: length(assignments), assignments: assignments}
    end
    |> Enum.sort_by(&{&1.name, &1.id})
  end

  defp validate(%{standard: false} = stash, {:rename, name}, seasons),
    do: named(:rename, name, List.delete(seasons, stash))

  defp validate(%{active: false}, :activate, _), do: {:ok, :activate, nil}
  defp validate(%{standard: false}, :transfer, _), do: {:ok, :transfer, nil}
  defp validate(_, :wipe, _), do: {:ok, :wipe, nil}

  defp validate(%{active: true} = source, {:start, name, mode}, seasons)
       when mode == :archive or (not source.standard and mode in [:transfer, :wipe]) do
    named(mode, name, seasons)
  end

  defp validate(_, _, _), do: {:error, :invalid}

  defp named(mode, input, seasons) when is_binary(input) and byte_size(input) <= 256 do
    # HTML collapses spaces. Two names that look identical must not require
    # different typed confirmations for a destructive action.
    name =
      if String.valid?(input) do
        input |> String.trim() |> String.normalize(:nfc) |> String.replace(~r/\p{Zs}+/u, " ")
      end

    cond do
      not Plan.valid_name?(name) or invisible?(name) or String.length(name) > 40 ->
        {:error, :name}

      Enum.any?(seasons, &(String.downcase(&1.name) == String.downcase(name))) ->
        {:error, :duplicate}

      true ->
        {:ok, mode, name}
    end
  end

  defp named(_, _, _), do: {:error, :name}

  # Invisible characters can make a second name look like Standard or
  # leave no visible way to transcribe a wipe confirmation.
  defp invisible?(name) do
    Regex.match?(~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}]/u, name)
  end

  defp allowed(:wipe, 0, _, _), do: {:error, :empty}

  defp allowed(:transfer, _, rows, destination) do
    Enum.reduce_while(rows, :ok, fn row, _ ->
      target = Map.get(destination, row.gear_revision, %Collection{})

      cond do
        map_size(row.items) + map_size(target.items) > Collection.limit() ->
          {:halt, {:error, :full}}

        overlap?(row.items, target.items) or overlap?(row.loadouts, target.loadouts) ->
          {:halt, {:error, :conflict}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp allowed(_, _, _, _), do: :ok

  defp overlap?(a, b), do: Enum.any?(Map.keys(a), &Map.has_key?(b, &1))

  defp owned_builds(scope, source) do
    from b in Build, where: b.user_id == ^scope.user.id and b.stash_id == ^source.id
  end

  defp apply_review(scope, %{mode: :rename, source: source, name: name}, _) do
    update_stash(scope, source, name: name)
  end

  defp apply_review(scope, %{mode: :activate, active: active, source: source}, _) do
    with {:ok, _} <- update_stash(scope, active, active: false), do: update_stash(scope, source, active: true)
  end

  defp apply_review(scope, review, data) do
    with :ok <- change_items(scope, review, data), do: next_stash(scope, review, data)
  end

  defp change_items(_, %{mode: :archive}, _), do: :ok

  defp change_items(scope, %{mode: :wipe}, data) do
    store_rows(scope, data.rows, fn row ->
      profiles = Map.new(row.loadouts, fn {id, profile} -> {id, %{profile | "slots" => %{}}} end)
      %{row | items: %{}, loadouts: profiles}
    end)
  end

  defp change_items(scope, %{mode: :transfer, source: source}, data) do
    # Merge only identical catalogue revisions. Preserve copy UUIDs and the
    # original measurements, including ones excluded by today's calculations.
    merge = fn row ->
      target =
        Map.get(data.destination, row.gear_revision, %Collection{
          user_id: scope.user.id,
          stash_id: data.standard.id,
          gear_revision: row.gear_revision
        })

      %{target | items: Map.merge(target.items, row.items), loadouts: Map.merge(target.loadouts, row.loadouts)}
    end

    with :ok <- store_rows(scope, data.rows, merge) do
      Repo.update_all(owned_builds(scope, source), set: [stash_id: data.standard.id])
      Repo.delete_all(from c in Collection, where: c.user_id == ^scope.user.id and c.stash_id == ^source.id)

      {1, _} =
        Repo.delete_all(from s in Season, where: s.user_id == ^scope.user.id and s.id == ^source.id and not s.standard)

      :ok
    end
  end

  defp store_rows(scope, rows, change) do
    Enum.reduce_while(rows, :ok, fn row, _ ->
      case Collection.store(scope, change.(row)) do
        {:ok, _} -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp next_stash(scope, %{name: nil, mode: :transfer, source: %{active: true}}, data),
    do: update_stash(scope, data.standard, active: true)

  defp next_stash(_, %{name: nil, mode: :transfer}, data), do: {:ok, data.standard}
  defp next_stash(_, %{name: nil, source: source}, _), do: {:ok, source}

  defp next_stash(scope, review, _) do
    with {:ok, _} <- deactivate(scope, review) do
      %Season{user_id: scope.user.id, active: true}
      |> rename(review.name)
      |> Repo.insert(log: false)
      |> stored()
    end
  end

  defp deactivate(_, %{mode: :transfer}), do: {:ok, nil}
  defp deactivate(scope, review), do: update_stash(scope, review.source, active: false)

  defp update_stash(%Scope{user: %{id: owner}}, %Season{user_id: owner} = season, fields) do
    season
    |> Ecto.Changeset.change(fields)
    |> Ecto.Changeset.unique_constraint(:name, name: :stash_owner_name)
    |> Repo.update(log: false)
    |> stored()
  end

  defp rename(season, name) do
    season
    |> Ecto.Changeset.change(name: name)
    |> Ecto.Changeset.unique_constraint(:name, name: :stash_owner_name)
  end

  defp stored({:ok, saved}), do: {:ok, saved}
  defp stored({:error, _}), do: {:error, :duplicate}
end
