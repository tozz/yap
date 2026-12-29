defmodule Yap.Calculations.Mechanics.Catalogue do
  @moduledoc """
  Inventory the immutable inputs used by the mechanical rules. Only a
  digest and a short description survive the scan. A matched rule covers
  that effect, never every stat, trigger or roll on its source.
  """
  alias Yap.Calculations.{Passives, Profiles, Rules, Squire}
  alias Yap.Calculations.Ascendancy.{Effects, Notables}
  alias Yap.Calculations.Interactions.Darkness
  alias Yap.Calculations.Mechanics.{Facts, Index, Passive}
  alias Yap.Calculations.Synergies.Evidence
  alias Yap.{GameData, Gear, Gems, Trees}
  alias Yap.Gems.Scaling

  def pins do
    gem = Gems.latest()
    gear = Map.new(Gear.latest_snapshots(), &{&1.patch, &1})
    rows = Scaling.inventory()

    for tree <- Trees.versions(), patch = GameData.patch(tree.version) do
      %{
        version: tree.version,
        patch: patch,
        tree: tree.revision,
        gems: gem[patch],
        gear: gear[patch][:revision],
        grants: gear[patch][:repoe_revision],
        supplement: gear[patch][:pob_revision],
        scaling: Map.get(rows, gem[patch], 0)
      }
    end
  end

  def missing(pin) do
    missing = for field <- [:gems, :gear, :scaling], pin[field] in [nil, 0], do: field

    cond do
      missing != [] -> missing
      is_nil(pin.supplement) -> [:uniques]
      pin.grants != pin.gems -> [:grant_revision]
      true -> []
    end
  end

  def load(pin) do
    patch = pin.patch
    gems_revision = pin.gems

    with [] <- missing(pin),
         {:ok, tree} <- Trees.snapshot(pin.tree),
         true <- tree.revision == pin.tree and tree.version == pin.version and GameData.patch(tree.version) == patch,
         {:ok, %{"revision" => ^gems_revision, "gems" => gems, "patch" => ^patch}} <- Gems.snapshot(pin.gems),
         {:ok, %{"patch" => ^patch} = gear} <- Gear.snapshot(pin.gear),
         true <- gear["repoe_revision"] == pin.grants and gear["pob_revision"] == pin.supplement do
      scaling = Scaling.snapshot(pin.gems)

      if map_size(scaling) == pin.scaling and Enum.all?(gems, fn {_, gem} -> Map.has_key?(scaling, gem["id"]) end) do
        scan(pin, tree, gems, gear, scaling)
      else
        incomplete(pin, [:scaling])
      end
    else
      gaps when is_list(gaps) -> incomplete(pin, gaps)
      _ -> incomplete(pin, [:revision])
    end
  end

  defp incomplete(pin, gaps), do: %{pin: pin, pending: gaps, records: %{}}

  @doc false
  def scan(pin, tree, gems, gear, scaling) do
    entries = for {key, node} <- tree.nodes, into: %{}, do: {key, Passives.effect(key, node, gear)}
    profiles = Index.profiles(gear)
    revisions = {pin.tree, pin.gems, pin.gear}
    graph = Index.compile(revisions, pin.patch, gems, entries, profiles, scaling)
    known = MapSet.new(graph.changed)
    fixtures = MapSet.new(Evidence.keys())
    attacks = MapSet.new(Squire.attack_keys())
    reviewed = MapSet.new(profiles, & &1.key)
    pending = MapSet.new(Profiles.pending(gear))
    public = MapSet.new(gems, fn {_, gem} -> gem["id"] end)

    sockets =
      for {key, gem} <- gems do
        type = if gem["kind"] == "support", do: :support, else: :skill
        id = {type, key}
        private = scaling[gem["id"]]

        status =
          cond do
            is_nil(private) -> :missing
            id in known -> :drift
            key in attacks and not Squire.verified_attack?(key, gem, scaling) -> :drift
            key in fixtures and not Evidence.matches?(key, gem, scaling) -> :drift
            Map.has_key?(graph.facts, id) -> :indexed
            key in fixtures or key in attacks -> :reviewed
            true -> :unmapped
          end

        entry(id, gem["name"], status, {Map.drop(gem, ~w(icon recommended groups)), private})
      end

    # Class and Ascendancy substitutions can keep the same socket while
    # changing both the numeric source and the actual granted skill.
    rules = ascendancies(tree, entries, gear, scaling)
    review = %{gear: gear, scaling: scaling, graph: graph, known: known, rules: rules}

    base =
      for {key, node} <- tree.nodes, node["stats"] != [] or node["isNotable"] == true or key in Facts.passive_keys() do
        kind = if node["ascendancyId"], do: :ascendancy, else: :passive
        passive({kind, key}, entries[key], node, review, tree.choices["options"][key])
      end

    overrides =
      for {class, character} <- tree.classes,
          owner <- [%{"id" => class, "overrides" => character["overrides"]} | character["ascendancies"]],
          {key, node} <- owner["overrides"] || %{} do
        passive(
          {:override, owner["id"] <> "/" <> key},
          Passives.effect(key, node, gear),
          tree.nodes[key],
          review,
          nil,
          {class, key, entries[key]}
        )
      end

    items =
      for {key, item} <- gear["uniques"] do
        provider = "unique:" <> key
        id = {:unique, provider}
        base = gear["bases"][item["base"]]
        grants = Profiles.grants(item)

        data =
          {Map.drop(item, ~w(art inventory_height inventory_width)), base["requirements"], Map.take(scaling, grants)}

        status =
          cond do
            item["game_id"] in pending ->
              :drift

            item["status"] != "matched" or is_nil(base) ->
              :missing

            Enum.any?(grants, &is_nil(scaling[&1])) ->
              :missing

            id in known ->
              :drift

            Map.has_key?(graph.facts, id) ->
              :indexed

            provider in reviewed or Profiles.cold_dagger?(item, gear) or not is_nil(Profiles.restriction(item, gear)) ->
              :reviewed

            true ->
              :unmapped
          end

        {id, row} = entry(id, item["name"], status, data)
        # Unique inventory numbers are reused. The game word and visual
        # identify the variant across releases, just as in the gear picker.
        {id, Map.put(row, :identity, {item["game_id"], item["visual_id"]})}
      end

    # The private catalogue also contains unsupported and provisional
    # entries. Presence here is never permission to add a socket.
    referenced =
      for {_, f} <- graph.facts, elem(f.source, 0) in [:unique, :ascendancy], into: MapSet.new(), do: f.effect

    grants =
      for {id, data} <- scaling, id not in public do
        indexed = Enum.any?(data["effects"] || [], &(&1["id"] in referenced))
        status = if indexed, do: :indexed, else: :unmapped
        entry({:internal, id}, Scaling.skill_name(data) || Path.basename(id), status, data)
      end

    # The Assassin search reads maximum Darkness from the base's
    # implicit mod. A changed roll matters even if the base ID is stable.
    daggers =
      for {id, %{"item_class" => "Dagger"} = dagger} <- gear["bases"] do
        implicits = dagger["implicits"] || []
        bonus = Darkness.dagger_bonus(gear, implicits)
        status = if bonus == [], do: :unmapped, else: :reviewed
        data = {dagger["requirements"], implicits, bonus}
        entry({:dagger, id}, dagger["name"], status, data)
      end

    records = Map.new(sockets ++ base ++ overrides ++ items ++ grants ++ daggers)
    expected = fixtures |> MapSet.union(attacks) |> MapSet.union(MapSet.new(Facts.gem_keys()))

    expected_gems = for key <- expected, do: {gem_kind(key), key}
    expected_passives = for key <- Facts.passive_keys(), do: {Facts.passive_kind(key), key}
    passive_ids = MapSet.new(entries, fn {_, e} -> e.id end)
    item_ids = MapSet.new(gear["uniques"], fn {_, item} -> item["game_id"] end)

    # A missing game identity has no current socket or inventory number.
    # Still show it on the first scan, without requiring an older snapshot.
    gone = for name <- pending, name not in item_ids, do: {:unique, name}

    missing_roles =
      for id <- Passive.identities(), id not in passive_ids do
        if String.starts_with?(id, "Ascendancy"), do: {:ascendancy, id}, else: {:passive, id}
      end

    expected =
      MapSet.new(
        expected_gems ++
          expected_passives ++ gone ++ missing_roles ++ Map.keys(graph.facts) ++ graph.changed ++ Map.keys(rules)
      )

    if Index.reviewed?(pin.patch) do
      missing =
        for {kind, key} = id <- expected,
            not is_map_key(records, id),
            do: %{kind: kind, key: key, name: key, status: :missing}

      %{pin: pin, pending: [], records: records, expected: expected, missing: missing}
    else
      # Keep the raw comparison meaningful while all effects await a
      # deliberate review of the new patch.
      records = Map.new(records, fn {id, r} -> {id, %{r | status: :unverified}} end)
      %{pin: pin, pending: [], records: records, validation_required: true}
    end
  end

  defp gem_kind("Support" <> _), do: :support
  defp gem_kind(_), do: :skill

  # Include the same evidence the planner requires for a recommendation,
  # even on a release with no prior inventory. A branch substitution must
  # prove its own version of the effect against the original socket.
  @override_sockets %{{"Witch3b", "23352"} => "Witch3"}

  defp ascendancies(tree, entries, gear, scaling) do
    branches = for {_, c} <- tree.classes, branch <- c["ascendancies"], into: %{}, do: {branch["id"], branch}

    for {owner, key, proof} <- Notables.evidence(), into: %{} do
      branch = branches[owner]
      socket = tree.nodes[key]
      # Use the expected identity even if the entire alternate branch
      # has disappeared. Its failure must not overwrite the base rule.
      base = @override_sockets[{owner, key}]
      override = branch["overrides"][key]
      id = if base, do: {:override, owner <> "/" <> key}, else: {:ascendancy, key}
      entry = if override, do: Passives.effect(key, override, gear), else: entries[key]

      valid =
        branch != nil and branch["base"] == base and is_nil(override) == is_nil(base) and
          socket["ascendancyId"] == (base || owner) and
          (not match?({:grant, _}, proof) or socket["isNotable"] == true) and
          Effects.evidenced?(key, entry, proof, entries, scaling, gear["patch"])

      {id, if(valid, do: :reviewed, else: :drift)}
    end
  end

  @allocation ~w(ascendancyId isAscendancyStart isNotable isFree isKeystone isGenericAttribute
    isMastery isJewelSocket isMultipleChoice isMultipleChoiceOption isMultipleChoiceVariant
    multipleChoiceParent grantedPassivePoints passivePointsGranted unlockConstraint)

  defp passive(id, node, socket, review, choices, override \\ nil) do
    %{gear: gear, scaling: scaling, graph: graph, known: known, rules: rules} = review
    class = if override, do: elem(override, 0)
    key = if override, do: elem(override, 1), else: elem(id, 1)
    grant = node.source["granted_skill"]

    data =
      {node.id, node.text, node.source, node.attributes, choices, scaling[grant], Map.take(socket || %{}, @allocation)}

    bonuses = Rules.contributions(Map.put(node, :choice, nil), %{gear: gear, class: class})

    status =
      cond do
        not is_nil(grant) and is_nil(scaling[grant]) ->
          :missing

        rules[id] == :drift or not Facts.grant_socket?(key, socket) ->
          :drift

        override != nil and override_rule?(override, node) ->
          if Facts.passive(key, node, :override, scaling, gear["patch"]), do: :indexed, else: :drift

        id in known ->
          :drift

        Map.has_key?(graph.facts, id) ->
          :indexed

        rules[id] == :reviewed ->
          :reviewed

        map_size(bonuses) > 0 ->
          :numeric

        is_nil(node.source) and is_nil(class) ->
          :missing

        true ->
          :unmapped
      end

    entry(id, node.name, status, data)
  end

  defp override_rule?({_, key, base}, node) do
    key in Facts.passive_keys() or Passive.candidate?(node.id) or (base != nil and Passive.candidate?(base.id))
  end

  defp entry({kind, key} = id, name, status, data) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary(data, [:deterministic]))
    {id, %{kind: kind, key: key, name: name, status: status, digest: digest}}
  end
end
