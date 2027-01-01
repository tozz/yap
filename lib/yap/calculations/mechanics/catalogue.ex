defmodule Yap.Calculations.Mechanics.Catalogue do
  @moduledoc """
  Inventory the immutable inputs used by the mechanical rules. The pinned
  knowledge and source digests stay on the server. A matched rule covers
  that effect, never every stat, trigger or roll on its source.
  """
  alias Yap.Builds.Allocation
  alias Yap.Calculations.{Passives, Profiles, Squire}
  alias Yap.Calculations.Ascendancy.{Effects, Notables, Variants}
  alias Yap.Calculations.Interactions.Darkness

  alias Yap.Calculations.Mechanics.{
    Checkpoints,
    Checks,
    Conversion,
    Encounters,
    EquipmentRoles,
    Extraction,
    Facts,
    Fingerprint,
    Index,
    Inventory,
    ItemEffects,
    ItemModifiers,
    Knowledge,
    Pairings,
    Passive,
    Release,
    SocketEffects,
    Starters,
    Support,
    SupportStats,
    UtilitySkills,
    Validation,
    Values
  }

  alias Yap.Calculations.Synergies.{Evidence, Recipes}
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
         true <-
           gear["revision"] == pin.gear and gear["repoe_revision"] == pin.grants and
             gear["pob_revision"] == pin.supplement do
      scaling = Scaling.snapshot(pin.gems)

      if map_size(scaling) == pin.scaling and Enum.all?(gems, fn {_, gem} -> Map.has_key?(scaling, gem["id"]) end) do
        scan(pin, tree, gems, gear, scaling) |> Release.publish()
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
    candidate = Validation.candidate?(pin, tree, gear, gems, scaling)
    scan(pin, tree, gems, gear, scaling, candidate)
  end

  @doc false
  def recheck_grants(pin, tree, gear) do
    with true <- pin.grants != pin.gems and pin.tree == tree.revision and gear["revision"] == pin.gear,
         true <- Release.bound?(gear, pin.tree, pin.grants) and Release.reviewed_gems?(pin.gems, pin.patch),
         {:ok, %{"gems" => gems}} <- Gems.fetch(pin.gems),
         scaling = Scaling.snapshot(pin.gems),
         %{review: review} <- scan(pin, tree, gems, gear, scaling, true) do
      # Retain holds from the equipment release even when an older
      # socket revision happens to have the original grant.
      original = Map.get(gear, :review, %{})

      {:ok,
       Enum.reduce([:items, :passives, :daggers, :weapons, :allocation], review, fn key, acc ->
         Map.update!(acc, key, &MapSet.union(&1, Map.get(original, key, MapSet.new())))
       end)}
    else
      _ -> :error
    end
  end

  defp scan(pin, tree, gems, gear, scaling, candidate) do
    gear = if candidate, do: Validation.stage(gear, pin), else: gear
    entries = for {key, node} <- tree.nodes, into: %{}, do: {key, Passives.effect(key, node, gear)}
    profiles = Index.profiles(gear)
    revisions = {pin.tree, pin.gems, pin.gear}
    # Check the particular option that supplies a skill, separately from
    # the parent used for the inventory and the rest of the tree.
    candidates =
      for {key, value} <- Index.grant_options(),
          selected = Variants.select(tree, gear, key, value),
          selected.hash == entries[key].hash,
          into: entries,
          do: {key, selected}

    graph = Index.compile(revisions, pin.patch, gems, candidates, profiles, scaling, gear)
    known = MapSet.new(graph.changed)
    fixtures = MapSet.new(Evidence.keys())
    sequences = Recipes.suggested_keys(fixtures)
    {starters, suggestions, pool} = Starters.options(tree, gems, scaling, known)
    partners = Pairings.roles(pool, known)
    suggested = MapSet.new(Enum.flat_map(starters, &(gems[&1]["recommended"] || [])))
    attack_links = MapSet.new(Support.combat_candidates())
    attacks = MapSet.new(Squire.attack_keys())
    encounters = MapSet.new(Encounters.keys())
    utility = MapSet.new(UtilitySkills.keys())
    reviewed = MapSet.new(profiles, & &1.key)
    pending = MapSet.new(Profiles.pending(gear))
    public = MapSet.new(gems, fn {_, gem} -> gem["id"] end)

    socket = fn key, gem, partners, suggestions, suggested, sequences ->
      type = socket_kind(gem)
      id = {type, key}
      private = scaling[gem["id"]]
      linked = if id in known, do: [], else: SupportStats.effects(id, gem, private["effects"])
      encounter = if id not in known, do: Encounters.socket(id, gem, private["effects"])
      pairs = Extraction.pairs(id, gem, private, Map.get(partners, key, []))
      effects = Knowledge.effects(graph.knowledge, id) ++ linked ++ List.wrap(encounter) ++ pairs
      conversion = if id not in known, do: Conversion.socket(key, gem, private["effects"])
      fields = SocketEffects.extract(id, gem, private, effects ++ List.wrap(conversion))

      status =
        cond do
          is_nil(private) ->
            :missing

          id in known ->
            :drift

          key in encounters and is_nil(encounter) ->
            :drift

          type == :skill and is_nil(pool[key]) ->
            :drift

          key in utility and is_nil(get_in(pool, [key, :utility])) ->
            :drift

          key in attacks and not Squire.verified_attack?(key, gem, scaling) ->
            :drift

          key in fixtures and not Evidence.matches?(key, gem, scaling) ->
            :drift

          Map.has_key?(graph.facts, id) ->
            :indexed

          key in utility or key in fixtures or key in attacks or key in starters or key in suggestions or effects != [] ->
            :reviewed

          conversion && :calculate in conversion.capabilities ->
            :reviewed

          conversion || fields.effects != [] ->
            :recognized

          true ->
            :unmapped
        end

      # Recommending the socket for a checked sequence is independent
      # of knowing how to price its individual bonuses.
      roles = [
        {:starter, key in starters},
        {:utility, key in utility},
        {:automatic_link, key in suggestions},
        {:squire_attack, key in attacks},
        {:sequence, key in fixtures and key in sequences},
        {:attack_support, key in attack_links}
      ]

      socket_roles =
        for {role, true} <- roles,
            status in [:reviewed, :indexed],
            do: Extraction.socket(id, gem, private["effects"], role)

      effects = socket_roles ++ effects ++ fields.effects

      gaps = if status == :unmapped and type == :support, do: support_stats(private), else: []

      metadata = Map.drop(gem, ~w(icon groups))
      dependencies = Map.take(scaling, Evidence.dependencies(key))
      data = if dependencies == %{}, do: {metadata, private}, else: {metadata, private, dependencies}

      entry(
        id,
        gem["name"],
        status,
        data,
        effects ++ List.wrap(conversion),
        gaps
      )
      |> binding({:skill, gem["id"]})
      |> Inventory.socket(fields, private)
      |> Inventory.socket_role(pool[key], gem, private, key in suggested)
    end

    sockets = for {key, gem} <- gems, do: socket.(key, gem, partners, suggestions, suggested, sequences)

    # Class and Ascendancy substitutions can keep the same socket while
    # changing both the numeric source and the actual granted skill.
    rules = ascendancies(tree, entries, gear, scaling)
    review = %{tree: tree, gear: gear, scaling: scaling, graph: graph, known: known, rules: rules}
    structural = Validation.structural_keys(tree, if(candidate, do: pin.patch))

    base =
      for {key, node} <- tree.nodes,
          provider?(key, node, entries[key]) or tree.choices["options"][key] not in [nil, []] or
            (key in structural and allocatable?(tree, key, node)) do
        kind = if node["ascendancyId"], do: :ascendancy, else: :passive
        passive({kind, key}, entries[key], node, review)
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
          %{class: class, key: key, base: entries[key], owner: owner["id"]}
        )
      end

    names = ItemEffects.names(scaling)

    items =
      for {key, item} <- gear["uniques"] do
        provider = "unique:" <> key
        id = {:unique, provider}
        base = gear["bases"][item["base"]]
        grants = Profiles.grants(item)
        {activated, grant_drift} = item_effects(id, item["name"], grants, scaling)
        role = EquipmentRoles.read(item, gear)
        extra = ItemEffects.inspect_lines(id, item, gear, scaling, names, activated, role)
        # Compare the declared providers even when the release is held.
        # Whether a reader can use one must not change its fingerprint.
        triggers = for %{category: :trigger, origin: origin} <- extra.effects, do: origin
        origins = grants ++ triggers ++ (base["skills_granted"] || [])

        data =
          {Map.drop(item, ~w(art inventory_height inventory_width)), base["requirements"],
           Map.take(base || %{}, ~w(item_class tags properties implicits drop_level skills_granted grants_buff)),
           Map.take(scaling, origins), ItemModifiers.evidence(item, gear)}

        status =
          cond do
            item["game_id"] in pending ->
              :drift

            item["status"] != "matched" or is_nil(base) ->
              :missing

            Enum.any?(grants, &is_nil(scaling[&1])) ->
              :missing

            id in known or grant_drift or extra.drift ->
              :drift

            Map.has_key?(graph.facts, id) ->
              :indexed

            role != nil or provider in reviewed or ItemModifiers.bind(item, gear) != nil or
              Profiles.cold_dagger?(item, gear) or
                not is_nil(Profiles.restriction(item, gear)) ->
              :reviewed

            extra.effects != [] ->
              :recognized

            true ->
              :unmapped
          end

        effects =
          Knowledge.effects(graph.knowledge, id) ++
            Extraction.unique(id, item, gear) ++ activated ++ extra.effects ++ EquipmentRoles.effects(id, item, role)

        {id, row} = entry(id, item["name"], status, data, effects)
        # Unique inventory numbers are reused. The game word and visual
        # identify the variant across releases, just as in the gear picker.
        row = Map.put(row, :identity, {item["game_id"], item["visual_id"]})

        {id, Map.put(row, :item_class, base["item_class"])}
        |> binding({:item, {item["game_id"], item["visual_id"]}})
        |> Inventory.attach(length(item["effects"] || []), extra.pending, extra.untraced)
        |> Inventory.item_role(item)
      end

    # The private catalogue also contains unsupported and provisional
    # entries. Presence here is never permission to add a socket.
    referenced =
      for {_, row} <- base ++ overrides ++ items, %{origin: id} = fact <- row.effects, is_binary(id), reduce: %{} do
        acc -> Map.update(acc, id, [fact], &[fact | &1])
      end

    grants =
      for {id, data} <- scaling, id not in public do
        internal(id, data, Map.get(referenced, id, []))
      end

    # The Assassin search reads maximum Darkness from the base's
    # implicit mod. A changed roll matters even if the base ID is stable.
    daggers =
      for {id, %{"item_class" => "Dagger"} = dagger} <- gear["bases"] do
        implicits = dagger["implicits"] || []
        bonus = Darkness.dagger_bonus(gear, implicits)
        status = if bonus == [], do: :unmapped, else: :reviewed
        data = {dagger["requirements"], implicits, bonus, Map.take(gear["mods"] || %{}, implicits)}
        effects = Extraction.dagger({:dagger, id}, dagger["name"], bonus)

        entry({:dagger, id}, dagger["name"], status, data, effects)
        |> Inventory.attach(length(implicits), List.duplicate(:implicit, max(0, length(implicits) - length(bonus))))
      end

    records = Map.new(sockets ++ base ++ overrides ++ items ++ grants ++ daggers)

    expected =
      fixtures
      |> MapSet.union(attacks)
      |> MapSet.union(encounters)
      |> MapSet.union(starters)
      |> MapSet.union(utility)
      |> MapSet.union(MapSet.new(Facts.gem_keys() ++ Support.keys()))

    expected_gems = for key <- expected, do: {gem_kind(key), key}
    expected_passives = for key <- Facts.passive_keys(), do: {Facts.passive_kind(key), key}
    encounter_grants = for key <- Map.keys(Checks.encounter_grants()), do: {:ascendancy, key}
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
          expected_passives ++
          encounter_grants ++ gone ++ missing_roles ++ Map.keys(graph.facts) ++ graph.changed ++ Map.keys(rules)
      )

    missing =
      for {kind, key} = id <- expected,
          not is_map_key(records, id),
          do: %{kind: kind, key: key, name: key, status: :missing}

    effects = for {id, row} <- records, row.effects != [], into: %{}, do: {id, row.effects}
    knowledge = %{graph.knowledge | effects: effects}

    scan = %{
      pin: pin,
      pending: [],
      records: summaries(records),
      knowledge: knowledge,
      expected: expected,
      missing: missing
    }

    result =
      cond do
        candidate -> Validation.verify(scan, tree, structural, gear)
        Release.bundled?(pin) -> scan
        true -> Validation.unverified(scan)
      end

    if result[:validation_required] do
      result
    else
      previous = {partners, suggestions, suggested, sequences}
      result = recheck_providers(result, scaling, referenced)
      result = recheck_partners(result, tree, gems, scaling, socket, previous)
      Map.put(result, :checks, Checkpoints.run(tree, result.knowledge))
    end
  end

  defp internal(id, data, providers) do
    source = {:internal, id}

    effects =
      for fact <- providers, uniq: true do
        %{
          fact
          | source: source,
            conditions: [:active_provider | fact.conditions],
            capabilities: List.delete(fact.capabilities, :recommend)
        }
      end

    status =
      cond do
        Enum.any?(effects, &(&1.category == :interaction)) -> :indexed
        Enum.any?(effects, &(&1.capabilities != [:recognize])) -> :reviewed
        effects != [] -> :recognized
        true -> :unmapped
      end

    name = Scaling.skill_name(data) || Path.basename(id)
    fields = SocketEffects.internal(source, name, data, effects)

    entry(source, name, status, data, effects ++ fields.effects)
    |> binding({:skill, id})
    |> Inventory.socket(fields, data)
  end

  # A private skill can be supplied by several items or passives. If
  # some providers failed review, trace it again with the survivors.
  # Validation already withholds skills with no remaining provider.
  defp recheck_providers(%{validation: %{status: :partial}} = scan, scaling, referenced) do
    for {id, providers} <- referenced,
        Map.has_key?(scan.knowledge.effects, {:internal, id}),
        active = Enum.filter(providers, &Map.has_key?(scan.knowledge.effects, &1.source)),
        active != providers,
        reduce: scan do
      acc -> replace_row(acc, internal(id, scaling[id], active))
    end
  end

  defp recheck_providers(scan, _, _), do: scan

  # A missing or held socket cannot supply an interaction, sequence or
  # automatic link. Rebuild only affected rows, retaining unrelated roles.
  defp recheck_partners(scan, tree, gems, scaling, socket, previous) do
    {partners, suggestions, suggested, sequences} = previous
    suspended = get_in(scan, [:review, :skills]) || MapSet.new()
    held = for {key, gem} <- gems, gem["id"] in suspended, into: MapSet.new(), do: {socket_kind(gem), key}
    usable = available_sequences(scan, sequences)

    if MapSet.size(held) == 0 and sequences == usable do
      scan
    else
      {leads, links, pool} = Starters.options(tree, gems, scaling, held)
      roles = Pairings.roles(pool, held)

      active =
        Map.new(partners, fn {key, prior} ->
          allowed = Map.get(roles, key, [])
          {key, Enum.filter(prior, &(&1 in allowed))}
        end)

      links = MapSet.intersection(suggestions, links)
      listed = MapSet.intersection(suggested, MapSet.new(Enum.flat_map(leads, &(gems[&1]["recommended"] || []))))

      for {key, gem} <- gems,
          id = {socket_kind(gem), key},
          id not in held,
          partners[key] != active[key] or (key in suggestions and key not in links) or
            (key in suggested and key not in listed) or (key in sequences and key not in usable),
          reduce: scan do
        acc ->
          replace_row(acc, socket.(key, gem, active, links, listed, usable))
      end
    end
  end

  defp replace_row(scan, {id, row}) do
    effects =
      case row.effects do
        [] -> Map.delete(scan.knowledge.effects, id)
        facts -> Map.put(scan.knowledge.effects, id, facts)
      end

    summary = Map.merge(summary(row), Map.take(scan.records[id], [:validation]))
    %{scan | records: Map.put(scan.records, id, summary), knowledge: %{scan.knowledge | effects: effects}}
  end

  defp available_sequences(scan, sequences) do
    verified =
      MapSet.filter(sequences, fn key ->
        get_in(scan.records, [{gem_kind(key), key}, :status]) in [:reviewed, :indexed]
      end)

    if verified == sequences do
      sequences
    else
      # Only a surviving, calculated substitute can replace a required socket.
      fortune = Knowledge.effects(scan.knowledge, {:ascendancy, "63282"})
      regen = Enum.any?(fortune, &(:calculate in &1.capabilities and &1.modifies[:darkness_per_minute] == 180))

      pin =
        Enum.any?(scan.knowledge.effects, fn
          {{:unique, _}, effects} ->
            Enum.any?(effects, &(:calculate in &1.capabilities and &1.modifies[:all_hits_pin] == 1))

          _ ->
            false
        end)

      Recipes.suggested_keys(verified, %{fortune: regen, all_hits_pin: if(pin, do: 1, else: 0)})
    end
  end

  # A passive can lose its visible line before the corresponding private
  # export changes. Keep that socket in the comparison to withhold its bonus.
  defp provider?(key, node, entry) do
    node["stats"] != [] or node["isNotable"] == true or entry.attributes != %{} or
      node["isGenericAttribute"] == true or
      map_size(entry.source["stats"] || %{}) > 0 or is_binary(entry.source["granted_skill"]) or
      key in Facts.passive_keys()
  end

  # A socket may change the point budget without a stat line. Decorative
  # masteries and quest markers cannot be purchased in either pool.
  defp allocatable?(tree, key, node) do
    pool = node["ascendancyId"]

    is_map_key(tree.choices["owners"], key) or Allocation.eligible?(tree, key, pool, :shared) or
      Allocation.eligible?(tree, key, pool, :set)
  end

  defp binding({id, row}, target), do: {id, %{row | binding: target}}

  defp item_effects(id, name, origins, scaling) do
    activations = Extraction.item_grants(id, name, origins, scaling)

    with false <- nil in activations,
         check when check != :drift <- Encounters.item(activations, scaling) do
      {activations ++ List.wrap(check), false}
    else
      _ -> {[], true}
    end
  end

  defp summaries(records), do: Map.new(records, fn {id, row} -> {id, summary(row)} end)

  defp summary(row), do: row |> Map.delete(:effects) |> Map.put(:capabilities, Knowledge.capabilities(row.effects))

  defp socket_kind(%{"kind" => "support"}), do: :support
  defp socket_kind(_), do: :skill

  defp support_stats(%{"effects" => [main | _]}) do
    for %{"id" => key} <- Values.primary(main)["static"]["stats"] || [], is_binary(key), uniq: true, do: key
  end

  defp support_stats(_), do: []

  defp gem_kind("Support" <> _), do: :support
  defp gem_kind(_), do: :skill

  # Include the same evidence the planner requires for a recommendation,
  # even on a release with no prior inventory. A branch substitution must
  # prove its own version of the effect against the original socket.
  @override_sockets %{{"Witch3b", "23352"} => "Witch3"}

  defp ascendancies(tree, entries, gear, scaling) do
    branches = for {_, c} <- tree.classes, branch <- c["ascendancies"], into: %{}, do: {branch["id"], branch}

    for {owner, key, needs, proof} <- Notables.criteria(), into: %{} do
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
          Effects.evidenced?(key, entry, proof, entries, scaling, gear)

      if valid do
        {id, {:reviewed, needs, notable_keys(proof)}}
      else
        {id, :drift}
      end
    end
  end

  defp notable_keys({stat, _}) when is_binary(stat), do: [stat]
  defp notable_keys(stats) when is_map(stats), do: Map.keys(stats)
  defp notable_keys(_), do: []

  @allocation ~w(ascendancyId classStartIndex isAscendancyStart isBlighted isNotable isFree isKeystone isGenericAttribute
    isMastery isJewelSocket isMultipleChoice isMultipleChoiceOption isMultipleChoiceVariant
    multipleChoiceParent grantedPassivePoints passivePointsGranted unlockConstraint)

  defp passive(id, node, socket, review, override \\ nil) do
    %{gear: gear, scaling: scaling, graph: graph, known: known, rules: rules} = review
    class = override[:class]
    key = override[:key] || elem(id, 1)
    grant = node.source["granted_skill"]
    eligibility = pool(review.tree, key, socket["ascendancyId"], override[:owner])
    choices = allocation_rules(review.tree.choices, key)

    data =
      {node.id, node.text, node.source, node.attributes, choices, eligibility, scaling[grant],
       Map.take(socket || %{}, @allocation)}

    extracted = Extraction.passive(id, node, socket, %{gear: gear, tree: review.tree, key: key, class: class}, scaling)
    replacement = override != nil and override_rule?(override, node)

    graph_effects =
      if replacement do
        case Facts.passive(key, node, :override, scaling, gear) do
          nil -> []
          effect -> Knowledge.describe(%{effect | source: id}, scaling, gear["patch"])
        end
      else
        Knowledge.effects(graph.knowledge, id)
      end

    expected_grant = is_nil(override) and Map.has_key?(Checks.encounter_grants(), key)

    encounter =
      if expected_grant do
        Encounters.grant(id, node, scaling[grant]["effects"])
      end

    notables =
      case rules[id] do
        {:reviewed, needs, inputs} -> [%{Extraction.notable(id, node, needs) | input_keys: inputs}]
        _ -> []
      end

    notables = notables ++ List.wrap(encounter)

    effects =
      case eligibility do
        :shared ->
          graph_effects ++ notables ++ extracted.effects

        :set ->
          for effect <- graph_effects ++ notables ++ extracted.effects do
            %{
              effect
              | capabilities: List.delete(effect.capabilities, :recommend),
                conditions: [:active_weapon_set | effect.conditions]
            }
          end

        {:option, _parent} ->
          for effect <- extracted.effects do
            %{
              effect
              | capabilities: List.delete(effect.capabilities, :recommend),
                conditions: [:selected_option | effect.conditions]
            }
          end

        :unavailable ->
          for effect <- extracted.effects do
            %{effect | capabilities: [:recognize], conditions: [:unavailable_socket | effect.conditions]}
          end
      end

    status =
      cond do
        not is_nil(grant) and is_nil(scaling[grant]) ->
          :missing

        not is_nil(grant) and is_nil(Knowledge.grant(grant, scaling[grant])) ->
          :drift

        expected_grant and is_nil(encounter) ->
          :drift

        extracted.drift or rules[id] == :drift or not Facts.grant_socket?(key, socket) ->
          :drift

        id in known or (replacement and graph_effects == []) ->
          :drift

        eligibility == :unavailable and (graph_effects != [] or notables != []) ->
          :drift

        eligibility == :unavailable and effects != [] ->
          :recognized

        eligibility == :unavailable ->
          :unmapped

        replacement ->
          :indexed

        Map.has_key?(graph.facts, id) ->
          :indexed

        notables != [] ->
          :reviewed

        extracted.numeric ->
          :numeric

        Enum.any?(effects, &(&1.category == :choice)) ->
          :choice

        Enum.any?(effects, &(&1.category in [:combat_stat, :ascendancy_bonus])) ->
          :reviewed

        effects != [] ->
          :recognized

        is_nil(node.source) and is_nil(class) ->
          :missing

        true ->
          :unmapped
      end

    # A grant's skill stats belong to the skill's own inventory.
    used = for %{origin: nil, input_keys: keys} <- effects, stat <- keys, do: stat
    gaps = extracted.gaps -- used

    entry(id, node.name, status, data, effects, gaps)
    |> binding({:node, {key, node.hash}})
    |> Inventory.passive(node, gaps, choices.options || [], eligibility)
  end

  # These source-specific rules change the build even when the node's
  # description and stat block are byte-for-byte identical.
  defp allocation_rules(choices, key) do
    %{
      options: choices["options"][key],
      owner: choices["owners"][key],
      converted_points: choices["conversions"][key],
      third_set: choices["manifold"] == key,
      radius: if(choices["entwined"]["key"] == key, do: choices["entwined"]["radius"]),
      travel: if(choices["wisdom"]["key"] == key, do: choices["wisdom"]["effects"])
    }
  end

  defp pool(tree, key, pool, owner) do
    cond do
      tree.nodes[key]["isMultipleChoiceOption"] == true -> selected_option(tree, key, pool, owner)
      not available_branch?(tree, key, pool, owner) -> :unavailable
      Allocation.eligible?(tree, key, pool, :shared) -> :shared
      Allocation.eligible?(tree, key, pool, :set) -> :set
      true -> :unavailable
    end
  end

  # The unlock names an Ascendancy, not its point pool. For example
  # Abyssal Lich spends Lich points but owns its replacement sockets.
  defp available_branch?(tree, key, pool, owner, parent \\ nil) do
    required = tree.nodes[key]["unlockConstraint"]["ascendancy"]
    inherited = tree.nodes[parent]["unlockConstraint"]["ascendancy"]

    if is_nil(pool) and is_nil(required) and is_nil(inherited) do
      true
    else
      Enum.any?(tree.classes, fn {class, character} ->
        Enum.any?(character["ascendancies"], fn branch ->
          id = branch["id"]

          provider =
            cond do
              # Audit the unconstrained base and its substitution independently.
              is_nil(required) and is_nil(owner) and id == pool -> nil
              branch["overrides"][key] -> id
              character["overrides"][key] -> class
              true -> nil
            end

          required in [nil, id] and inherited in [nil, id] and pool in [nil, branch["base"] || id] and owner == provider
        end)
      end)
    end
  end

  # Allocation accepts the option as the value at its parent. The child
  # is not an independent purchase and does not appear in route searches.
  defp selected_option(tree, key, pool, owner) do
    Enum.find_value(tree.choices["options"], :unavailable, fn {parent, options} ->
      if Enum.any?(options, &match?(%{"child" => true, "key" => ^key}, &1)) and
           tree.nodes[parent]["isMultipleChoice"] == true and Allocation.eligible?(tree, parent, pool, :shared) and
           available_branch?(tree, key, pool, owner, parent) do
        {:option, parent}
      end
    end)
  end

  defp override_rule?(%{key: key, base: base}, node) do
    key in Facts.passive_keys() or Passive.candidate?(node.id) or (base != nil and Passive.candidate?(base.id))
  end

  defp entry({kind, key} = id, name, status, data, effects, gaps \\ []) do
    effects = if status in [:missing, :drift], do: [], else: effects
    signature = Fingerprint.signature(id, data, effects)

    {id,
     %{
       kind: kind,
       key: key,
       name: name,
       status: status,
       digest: Fingerprint.digest(data),
       signature: signature,
       binding: nil,
       effects: effects,
       gaps: gaps
     }}
  end
end
