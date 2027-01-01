defmodule Yap.Calculations.Mechanics.Validation do
  @moduledoc """
  Re-run the readers for an installed revision, then compare their evidence
  with a reviewed release. Always anchor trust to the shipped data. Comparing
  two consecutive unreviewed releases cannot promote a changed mechanic.
  """
  alias Yap.Calculations.Ascendancy.{Effects, Variants}
  alias Yap.Calculations.Mechanics.{Catalogue, Fingerprint, Inventory, Quivers, Release}
  alias Yap.Calculations.{Profiles, Rules}
  alias Yap.{GameData, Trees}
  alias Yap.Gear.Equipment

  def candidate?(%{supplement: _, scaling: _, grants: _} = pin, tree, gear, gems, scaling) do
    not Release.bundled?(pin) and match?("1." <> _, pin.patch) and
      GameData.patch(tree.version) == pin.patch and tree.version == pin.version and
      tree.revision == pin.tree and gear["revision"] == pin.gear and gear["patch"] == pin.patch and
      gear["repoe_revision"] == pin.gems and gear["pob_revision"] == pin.supplement and
      Catalogue.missing(pin) == [] and map_size(scaling) == pin.scaling and
      Enum.all?(gems, fn {_, gem} -> is_map_key(scaling, gem["id"]) end)
  end

  def candidate?(_, _, _, _, _), do: false

  # The item import runs before the other inputs are guaranteed to be
  # present. Check the profiles here, but issue no runtime permission.
  def changed_profiles(%{revision: revision, patch: patch} = catalogue) do
    catalogue
    |> Map.take(~w(uniques bases mods unique_modifiers passives patch revision)a)
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
    |> stage(%{patch: patch, gear: revision})
    |> Profiles.pending()
  end

  # Only for a single private pass through the rule readers. The result
  # must be filtered before a consumer can see it.
  def stage(gear, pin) do
    Map.put(gear, :review, %{approved: true, patch: pin.patch, gear: pin.gear})
  end

  def verify(%{pin: pin, records: records, knowledge: knowledge} = scan, tree, structural, gear) do
    reference = reference(pin.patch)

    if foundation(tree) == reference.foundation do
      previous = reference.rows
      identities = Enum.frequencies_by(records, fn {id, row} -> Map.get(row, :identity, id) end)

      removed =
        for {identity, row} <- previous, not is_map_key(identities, identity) do
          Map.take(row, [:kind, :key, :name])
        end
        |> Enum.sort_by(&{&1.kind, &1.key})

      decisions =
        for {id, row} <- records, into: %{} do
          identity = Map.get(row, :identity, id)
          prior = previous[identity]

          decision =
            cond do
              identities[identity] != 1 -> :review
              row.status == :drift -> :review
              is_nil(prior) -> :added
              # Active providers can change without altering a private
              # skill. Publication of a gem revision must be independent
              # of which tree or item happened to be scanned last.
              row.kind == :internal -> Fingerprint.delta(prior, row)
              row.status != prior.status or row.capabilities != prior.capabilities -> :review
              true -> Fingerprint.delta(prior, row)
            end

          {id, decision}
        end

      held = for {id, state} <- decisions, state in [:added, :review], into: MapSet.new(), do: id

      current = weapon_inputs(gear)

      weapons =
        for key <- Map.keys(Map.merge(reference.weapons, current)),
            reference.weapons[key] != current[key],
            into: MapSet.new(),
            do: key

      held = for key <- weapons, is_map_key(records, {:dagger, key}), into: held, do: {:dagger, key}

      # Unique descriptions need not change when their base's implicit
      # modifier changes. Suspend the provider before checking its grants.
      held =
        for {key, item} <- gear["uniques"], item["base"] in weapons, into: held, do: {:unique, "unique:" <> key}

      # A public socket can also be granted by equipment or a passive.
      # Its held private row cannot be recovered via the second provider.
      skills = for id <- held, {:skill, origin} <- [records[id].binding], into: MapSet.new(), do: origin

      held =
        for {id, effects} <- knowledge.effects, Enum.any?(effects, &(&1.origin in skills)), into: held, do: id

      # Stash measurements are bound to a gear revision alone. The tree
      # used during refresh must not change its allowed measurements.
      catalogue_items = held_items(held, records)

      # A unique granting a keystone inherits its mechanics even if the
      # item still has exactly the same line of text.
      held =
        for {key, event} <- [{"32349", :oversized_weapons}, {"18684", :fire_only}, {"45202", :ancestral_bond}],
            {:passive, key} in held or not is_map_key(records, {:passive, key}),
            {{:unique, _} = source, effects} <- knowledge.effects,
            Enum.any?(effects, &(event in &1.produces)),
            into: held,
            do: source

      held =
        for {{:ascendancy, key} = id, _} <- records,
            required <- Effects.prerequisites(key) ++ Variants.children(key),
            {:ascendancy, required} in held or not is_map_key(records, {:ascendancy, required}),
            into: held,
            do: id

      # A suspended provider can no longer vouch for a private grant. Keep
      # the grant only if another independently checked provider remains.
      surviving =
        for {{kind, _} = id, facts} <- knowledge.effects,
            kind in [:ascendancy, :passive, :override, :unique],
            id not in held,
            %{origin: origin} when is_binary(origin) <- facts,
            into: MapSet.new(),
            do: origin

      held = for {{:internal, origin} = id, _} <- knowledge.effects, origin not in surviving, into: held, do: id

      passives = for id <- held, {:node, node} <- [records[id].binding], into: MapSet.new(), do: node

      review = %{
        approved: true,
        patch: pin.patch,
        tree: pin.tree,
        gems: pin.gems,
        gear: pin.gear,
        skills: skills,
        weapons: weapons,
        daggers: for({:dagger, key} <- held, into: MapSet.new(), do: key),
        items: held_items(held, records),
        catalogue_items: catalogue_items,
        passives: passives,
        allocation: for({key, _} <- passives, key in structural, into: MapSet.new(), do: key)
      }

      suspended = Enum.sort(held)

      records =
        Map.new(records, fn {id, row} ->
          decision = if id in held and decisions[id] in [:unchanged, :recalculate], do: :dependency, else: decisions[id]
          row = Map.put(row, :validation, decision)

          if id in held and row.status not in [:missing, :drift] do
            Inventory.attach({id, %{row | status: :unverified, capabilities: [], gaps: []}}, row.inputs.total, [])
          else
            {id, row}
          end
        end)

      knowledge = %{knowledge | effects: Map.drop(knowledge.effects, suspended)}

      changed_bases =
        for key <- Enum.sort(weapons), {:dagger, key} not in held do
          %{key: key, kind: :weapon, name: gear["bases"][key]["name"] || key, validation: :review}
        end

      held_rows = Enum.map(suspended, fn id -> Map.take(records[id], [:kind, :key, :name, :validation]) end)
      pending = held_rows ++ changed_bases
      complete = pending == [] and removed == [] and scan.missing == []

      report = %{
        rules: Rules.version(),
        reference: reference.version,
        status: if(complete, do: :validated, else: :partial),
        removed: removed,
        decisions: Enum.frequencies_by(records, fn {_, row} -> row.validation end),
        held: pending
      }

      Map.merge(scan, %{records: records, knowledge: knowledge, validation: report, review: review})
    else
      unverified(scan)
    end
  end

  defp held_items(held, records) do
    for id <- held, {:item, identity} <- [records[id].binding], into: MapSet.new(), do: identity
  end

  def unverified(scan) do
    records =
      Map.new(scan.records, fn {id, row} ->
        Inventory.attach({id, %{row | status: :unverified, capabilities: [], gaps: []}}, row.inputs.total, [])
      end)

    knowledge = %{scan.knowledge | effects: %{}, approved: false}
    %{pin: scan.pin, pending: [], records: records, knowledge: knowledge, validation_required: true}
  end

  # Withholding the effect alone cannot undo a free point, a radius
  # connection, an unlocked branch or an extra weapon set.
  # Include both sides of each gate and both exports. An empty socket
  # can become free, and a removed constraint can open a whole branch.
  def structural_keys(tree, patch) do
    choices = tree.choices
    initial = if patch, do: reference(patch).structural, else: MapSet.new()

    Enum.reduce(tree.nodes, initial, fn {key, node}, keys ->
      cond do
        gate = node["unlockConstraint"] ->
          for id <- gate["nodes"] || [], into: MapSet.put(keys, key), do: to_string(id)

        key in [choices["manifold"], choices["entwined"]["key"]] or
          is_map_key(choices["conversions"], key) or node["isFree"] == true or
          (node["grantedPassivePoints"] || 0) > 0 or
            Enum.any?(choices["options"][key] || [], & &1["start"]) ->
          MapSet.put(keys, key)

        true ->
          keys
      end
    end)
  end

  defp foundation(tree) do
    bases = Map.new(tree.classes, fn {class, character} -> {class, character["base"]} end)
    {tree.limits, bases}
  end

  # Ordinary weapons do not have a unique-item row. A new range, implicit
  # modifier or equipment requirement still needs review before projection.
  # Wands, staves and sceptres can grant skills without a weapon tag or
  # an attack time. Use the same class mapping as the gear importer.
  defp weapon_inputs(gear) do
    for {id, base} <- gear["bases"],
        Equipment.slot(Equipment.family(base["item_class"])) == "weapon" or base["item_class"] == "Quiver" or
          "weapon" in (base["tags"] || []) or is_integer(base["properties"]["attack_time"]),
        into: %{} do
      fields =
        Map.take(base, ~w(item_class tags requirements drop_level properties implicits skills_granted grants_buff))

      mods = Map.take(gear["mods"] || %{}, base["implicits"] || [])
      {id, {fields, mods, Quivers.affix_evidence(base, gear)}}
    end
  end

  defp reference(patch) do
    {tree_id, gem_id, gear_id} = Release.baseline(patch)
    key = {__MODULE__, Rules.version(), tree_id}

    case :persistent_term.get(key, nil) do
      nil ->
        tree = data("trees", tree_id) |> Trees.decode!()
        gems = read("gems", gem_id)
        gear = read("gear", gear_id) |> Yap.Gear.ModifierGroups.attach()
        scaling = read("gems", gem_id <> "-scaling")
        pin = %{tree: tree_id, gems: gem_id, gear: gear_id, patch: gear["patch"], version: tree.version}
        %{records: records} = Catalogue.scan(pin, tree, gems["gems"], gear, scaling)

        rows =
          Map.new(records, fn {id, row} ->
            {Map.get(row, :identity, id),
             Map.take(row, [:kind, :key, :name, :status, :digest, :signature, :capabilities])}
          end)

        reference = %{
          foundation: foundation(tree),
          weapons: weapon_inputs(gear),
          version: tree.version,
          rows: rows,
          structural: structural_keys(tree, nil)
        }

        :persistent_term.put(key, reference)
        reference

      reference ->
        reference
    end
  end

  defp read(dir, key), do: data(dir, key) |> :zlib.gunzip() |> JSON.decode!()
  defp data(dir, key), do: :yap |> Application.app_dir("priv/#{dir}/#{key}.json.gz") |> File.read!()
end
