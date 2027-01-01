defmodule Yap.Stash do
  @moduledoc """
  Account inventory, independent of any open build. Each copy belongs to an
  exact Gear export. Only display data and the selected editor's measurements
  are needed by the LiveView. Mutations re-read the owner's collection.
  """
  import Ecto.Query
  alias Yap.{Builds, GameData, Gear, Repo, Trees}
  alias Yap.Builds.Build
  alias Yap.Calculations.Equipment
  alias Yap.Explore.Collection
  alias Yap.Gear.{Picker, Snapshot}
  alias Yap.Users.Scope
  alias Yap.Stash.Season

  @slots ~w(main1 off1 helmet body gloves boots amulet ring1 belt)
  @filters %{"query" => "", "slot" => "", "kind" => "", "status" => "", "gear" => ""}

  # Recognise a measurement even on an item that cannot roll it. Otherwise
  # "20 shield" can match the number 20 anywhere on a tower shield.
  @measurements for {key, label} <- Equipment.measurement_labels(),
                    name <- [to_string(key), String.downcase(String.replace_suffix(label, " (%)", ""))],
                    into: %{"level" => {:level, false}},
                    do: {name, {to_string(key), String.contains?(label, "%")}}

  def filters, do: @filters

  def open(scope, selection \\ :active)

  def open(%Scope{user: %{id: owner}} = scope, selection) when is_binary(owner) do
    seasons = Season.list(scope)

    selected =
      case selection do
        :active -> List.first(seasons)
        {:build, id} -> Season.for_build(scope, id) || List.first(seasons)
        id -> Enum.find(seasons, &(&1.id == id))
      end

    case selected do
      nil -> {:error, :unavailable}
      stash -> inventory(scope, seasons, stash)
    end
  end

  def open(_, _), do: {:error, :unavailable}

  defp inventory(scope, seasons, stash) do
    collections = Map.new(Collection.list(scope, stash), &{&1.gear_revision, &1})

    catalogues =
      for snapshot <- snapshots() do
        collection = Map.get(collections, snapshot.revision, %Collection{})

        %{
          owner: scope.user.id,
          stash_id: stash.id,
          stash_updated_at: stash.updated_at,
          revision: snapshot.revision,
          patch: snapshot.patch,
          name: snapshot.label,
          version: collection.version,
          count: map_size(collection.items)
        }
      end

    builds = build_links(scope, stash, catalogues, collections)

    rows =
      for pin <- catalogues, pin.count > 0, row <- entries(pin, collections[pin.revision], builds), do: row

    {:ok,
     %{
       stash: stash,
       seasons: seasons,
       catalogues: catalogues,
       builds: builds,
       rows: Enum.sort_by(rows, &{String.downcase(&1.item.name), &1.label, &1.id})
     }}
  end

  # Match Explore's explicit pin, most recent loadout and patch fallback.
  # Saved assignments can outlive a Gear pin or access to a third set.
  defp build_links(scope, stash, catalogues, collections) do
    for build <- Builds.list(scope), build.stash_id == stash.id, into: %{} do
      patch = GameData.patch(build.version)
      pins = Enum.filter(catalogues, &(&1.patch == patch))

      previous =
        for pin <- pins, collection = collections[pin.revision], profile = collection.loadouts[build.id] do
          {-profile["sequence"], pin.revision}
        end

      revision = build.gear_revision || previous_revision(previous, pins)
      loadout = collections[revision]
      slots = if loadout, do: get_in(loadout.loadouts, [build.id, "slots"]) || %{}, else: %{}

      third =
        if Map.has_key?(slots, "main3") or Map.has_key?(slots, "off3") do
          third_set(scope, build.id)
        end

      {build.id, %{name: build.name, revision: revision, sequence: build.sequence, third: third}}
    end
  end

  defp previous_revision([], [pin | _]), do: pin.revision
  defp previous_revision([], []), do: nil
  defp previous_revision(previous, _), do: previous |> Enum.min() |> elem(1)

  defp third_set(scope, id) do
    with %{} = plan <- Builds.load(scope, id),
         {:ok, tree} <- Trees.fetch(plan["revision"]) do
      available? = fn step -> Map.has_key?(step["allocated"], tree.choices["manifold"]) end

      if available?.(plan) do
        :current
      else
        Enum.find_value(Enum.with_index(plan["milestones"] || []), fn {step, index} ->
          if available?.(step), do: {:milestone, plan["sequence"], index, step["title"]}
        end)
      end
    else
      _ -> nil
    end
  end

  defp origin(%{revision: revision}, pin, _) when revision != pin.revision, do: :previous
  defp origin(build, _, slot) when slot in ~w(main3 off3), do: build.third || :hidden
  defp origin(_, _, _), do: :current

  @doc false
  def snapshots do
    snapshots =
      Repo.all(
        from s in Snapshot,
          order_by: [
            desc: s.published_at,
            desc: s.repoe_revision,
            desc_nulls_last: s.pob_published_at,
            desc_nulls_last: s.pob_revision,
            desc: s.format
          ],
          select: map(s, [:version, :revision, :patch])
      )

    counts = Enum.frequencies_by(snapshots, & &1.version)

    for s <- snapshots do
      label = if counts[s.version] > 1, do: "#{s.version} · #{String.slice(s.revision, 0, 7)}", else: s.version
      Map.put(s, :label, label)
    end
  end

  defp entries(pin, collection, builds) do
    {:ok, picker} = Picker.inventory(pin.patch, pin.revision)
    {:ok, gear} = Gear.fetch(pin.revision)
    labels = Collection.labels(collection.items)

    used =
      for {build, profile} <- collection.loadouts,
          {slot, id} <- profile["slots"],
          link = builds[build] do
        {id, %{build: build, name: link.name, slot: slot, origin: origin(link, pin, slot)}}
      end
      |> Enum.sort_by(fn {_, use} -> {use.name, use.build, use.slot} end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    for {id, data} <- collection.items,
        item = Equipment.catalogue_item(picker, data["item"]) do
      {:ok, details} = Equipment.describe(gear, data["item"])
      fields = Equipment.fields(details)

      missing =
        for {key, label, _} <- details.bonuses ++ details.defences,
            not Map.has_key?(data["rolls"], to_string(key)),
            do: label

      missing =
        cond do
          details.weapon and is_nil(data["damage"]) ->
            ["Weapon damage" | missing]

          Yap.Calculations.Mechanics.Quivers.damage_status(details, data["damage"]) != :ok ->
            ["Added attack damage" | missing]

          true ->
            missing
        end

      level = data["required_level"] || details.requirements.level
      missing = if is_nil(level), do: ["Required level" | missing], else: missing
      used = Map.get(used, id, [])
      active = Enum.reject(used, &(&1.origin in [:previous, :hidden]))
      sequences = Map.new(used, fn use -> {use.build, builds[use.build].sequence} end)

      %{
        id: id,
        pin: Map.put(pin, :sequences, sequences),
        data: data,
        label: labels[id],
        item: item.summary,
        slots: item.slots,
        unique: details.unique,
        requirements: details.requirements,
        verified: Yap.Calculations.Requirements.attributes_verified?(details),
        missing: missing,
        effects: item.effects,
        effect_tips: Picker.effect_tips(item, picker.repoe_revision),
        used: used,
        active: active,
        search: search_text(item, labels[id], data, fields, level)
      }
    end
  end

  defp search_text(item, label, data, fields, level) do
    bonuses =
      for {key, name, _} <- fields, amount = data["rolls"][to_string(key)] do
        unit = if String.contains?(name, "%"), do: "%", else: ""
        "#{amount}#{unit} #{name} #{key}"
      end

    ranges = for {type, range} <- data["damage"] || %{}, do: "#{range["min"]}-#{range["max"]} #{type} damage"
    search = String.replace(item.search, ~r/ · level \d+/, "")
    level_text = if level, do: "level #{level}"

    Picker.search_text(
      %{item | search: search},
      Enum.join([label, level_text | bonuses ++ ranges ++ item.effects], " ")
    )
    |> normalize_dashes()
  end

  defp normalize_dashes(text), do: String.replace(text, ["–", "—", "−"], "-")

  # A value and its stat must belong to the same roll. Keep the free-text
  # search for names, effects and ranges that aren't a single measurement.
  defp measurement([first, _ | _] = words) do
    {last, leading} = List.pop_at(words, -1)
    parse_measurement(first, tl(words)) || parse_measurement(last, leading)
  end

  defp measurement(_), do: nil

  defp parse_measurement(text, words) do
    with {amount, unit} when unit in ["", "%"] <- Integer.parse(text),
         name = words |> Enum.join(" ") |> String.replace_prefix("to ", ""),
         {key, percent} <- @measurements[name] do
      {key, amount, unit == "" or percent}
    else
      _ -> nil
    end
  end

  defp search_matches?(row, words, nil), do: Picker.matches?(row.search, words)

  defp search_matches?(row, words, {key, amount, valid_unit}) do
    value =
      case key do
        :level -> row.data["required_level"] || row.requirements.level
        key -> row.data["rolls"][key]
      end

    (valid_unit and value == amount) or Picker.search_terms(row.data["label"] || "") == words
  end

  def filter(rows, filters) do
    words = filters["query"] |> normalize_dashes() |> Picker.search_terms()
    value = measurement(words)

    Enum.filter(rows, fn row ->
      (filters["gear"] == "" or row.pin.revision == filters["gear"]) and
        (filters["slot"] == "" or filters["slot"] in row.slots) and
        (filters["kind"] == "" or filters["kind"] == "unique" == row.unique) and
        matches?(row, filters["status"]) and search_matches?(row, words, value)
    end)
  end

  defp matches?(row, "equipped"), do: row.active != []
  defp matches?(row, "stored"), do: row.used != row.active
  defp matches?(row, "spare"), do: row.used == []
  defp matches?(row, "missing"), do: row.missing != [] or map_size(row.data[:excluded] || %{}) > 0
  defp matches?(_, status), do: status == ""

  def search(pin, query, slot, offset) do
    with {:ok, picker} <- Picker.inventory(pin.patch, pin.revision) do
      page =
        Picker.search(picker, %{"query" => query, "slot" => slot, "kind" => "all", "offset" => offset}, fn item, slot ->
          case Equipment.catalogue_item(picker, item.summary.id) do
            nil -> false
            entry -> allowed?(entry, slot)
          end
        end)

      %{page | items: Enum.map(page.items, &catalogue_summary(picker, &1))}
    end
  end

  # Same-name items can be distinguished by their implicits or granted skills.
  def catalogue_summary(picker, %{variant: _, id: id} = summary) do
    item = picker.items[id]
    Map.merge(summary, %{effects: item.effects, effect_tips: Picker.effect_tips(item, picker.repoe_revision)})
  end

  def catalogue_summary(_, summary), do: summary

  def allowed?(item, ""), do: Enum.any?(@slots, &(&1 in item.slots))
  def allowed?(item, slot), do: slot in @slots and slot in item.slots

  def change(%Scope{user: %{id: owner}} = scope, %{owner: owner, revision: revision} = pin, action)
      when is_binary(owner) do
    Season.transact(scope, fn ->
      with %Collection{} = collection <-
             Collection.load(scope, %{"gear_revision" => revision}, stash_id: pin.stash_id, lock: true),
           true <- pin.version == collection.version and pin.stash_updated_at == collection.stash.updated_at,
           :ok <- review(scope, collection, pin, action),
           {:ok, id, updated} <- apply_change(collection, action),
           {:ok, _} <- Collection.store(scope, updated) do
        {:ok, id}
      else
        {:error, _} = error -> error
        _ -> {:error, :stale}
      end
    end)
    |> Season.notify(scope)
  end

  def change(_, _, _), do: {:error, :unavailable}

  # A build's default catalogue can change without modifying this collection.
  # Recheck the destination unless the player chose an export explicitly.
  defp review(scope, collection, %{origin: id}, {:save, nil, _}) do
    with [{^id, _}] <- lock_builds(collection, [id]),
         %{} = plan <- Builds.load(scope, id),
         true <- Collection.revision_for(scope, collection.stash_id, plan) == collection.gear_revision do
      :ok
    else
      _ -> {:error, :catalogue_changed}
    end
  end

  # Editing a guide can bring a stored assignment back into use without
  # changing the collection. Hold only the affected builds until release.
  defp review(_, collection, pin, {:release, id}) do
    ids = for {build, profile} <- collection.loadouts, id in Map.values(profile["slots"]), do: build
    sequences = lock_builds(collection, ids)

    if length(sequences) == length(ids) and Map.new(sequences) == pin[:sequences] do
      :ok
    else
      {:error, :stale}
    end
  end

  defp review(_, _, _, _), do: :ok

  defp lock_builds(collection, ids) do
    Repo.all(
      from b in Build,
        where: b.user_id == ^collection.user_id and b.stash_id == ^collection.stash_id and b.id in ^ids,
        lock: "FOR SHARE",
        select: {b.id, b.sequence}
    )
  end

  defp apply_change(collection, {:save, instance, raw}) do
    revision = collection.gear_revision

    with :ok <- Collection.capacity(collection, instance),
         {:ok, id, items} <- Collection.put_item(collection.items, revision, instance, raw),
         {:ok, gear} <- Gear.fetch(revision),
         {:ok, picker} <- Picker.fetch(gear["patch"], revision),
         %{} = item <- Equipment.catalogue_item(picker, items[id]["item"]),
         true <- allowed?(item, "") do
      {:ok, id, %{collection | items: items}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid}
    end
  end

  defp apply_change(collection, {:release, id}) do
    with {:ok, updated} <- Collection.release(collection, id), do: {:ok, id, updated}
  end

  defp apply_change(collection, {:delete, id}) do
    with :ok <- Collection.removable(collection, id),
         true <- Map.has_key?(collection.items, id) do
      {:ok, id, %{collection | items: Map.delete(collection.items, id)}}
    else
      false -> {:error, :invalid}
      error -> error
    end
  end

  defp apply_change(_, _), do: {:error, :invalid}
end
