defmodule Yap.Calculations.Mechanics.Index do
  @moduledoc """
  A mechanical index for a pinned tree, gem and equipment revision.
  It is deliberately account independent. The solver receives candidates,
  never a promise of ownership, valid sockets, a budget or a combat score.
  """
  alias Yap.Calculations.{Objective, Passives, Profiles}
  alias Yap.Calculations.Mechanics.{Facts, Passive}
  alias Yap.{GameData, Gems}
  alias Yap.Gems.Scaling

  defstruct [:revision, :patch, facts: %{}, providers: %{}, changed: []]

  def reviewed?(patch), do: patch in ["1.0.0", "1.0.1"]

  def load(%{tree: tree, gear: gear, draft: d, gems: gems} = ctx) do
    patch = GameData.patch(tree.version)
    gem_revision = d.gem_revision
    revision = {tree.revision, gem_revision, gear["revision"]}

    with true <- d.version == tree.version and d.revision == tree.revision,
         true <- d.gear_revision == gear["revision"] and gear["patch"] == patch,
         true <- is_map_key(tree.classes, d.class),
         {:ok, %{"revision" => ^gem_revision, "patch" => ^patch, "gems" => ^gems}} <- Gems.fetch(gem_revision) do
      entries = passives(ctx)
      uniques = profiles(gear)

      keys = Facts.gem_keys() ++ Facts.spell_keys(ctx.gems)
      ids = for key <- keys, id = ctx.gems[key]["id"], do: id

      grants = Enum.flat_map(uniques, & &1.grants) ++ Passives.granted_skills(entries)
      scaling = Scaling.fetch(d.gem_revision, Enum.uniq(ids ++ grants))
      compile(revision, patch, ctx.gems, entries, uniques, scaling)
    else
      _ -> %__MODULE__{revision: revision}
    end
  end

  defp passives(%{tree: tree, gear: gear, draft: d}) do
    character = tree.classes[d.class]
    branch = Objective.branch(character, d.ascendancy)
    pool = branch["base"] || branch["id"]

    keys = MapSet.new(Facts.passive_keys())
    overrides = Map.merge(character["overrides"], branch["overrides"] || %{})

    nodes =
      for {key, node} <- tree.nodes,
          key in keys or Passive.candidate?((overrides[key] || node)["id"]),
          node["ascendancyId"] in [nil, pool],
          Facts.grant_socket?(key, node),
          Objective.available?(tree, key, pool, d.ascendancy),
          into: %{},
          do: {key, true}

    {entries, _} = Passives.resolve(tree, gear, character, d.ascendancy, nodes)
    entries
  end

  @doc false
  def profiles(gear) do
    for {id, item} <- gear["uniques"], flags = profile(item, gear) do
      %{key: "unique:" <> id, item: item, flags: flags, grants: Profiles.grants(item)}
    end
  end

  defp profile(item, gear) do
    case Profiles.fetch(item, gear) do
      {:ok, _, flags, _} ->
        flags

      _ ->
        with false <- item["game_id"] in Profiles.reviewed_ids(),
             {flag, _} <- Profiles.restriction(item, gear),
             true <- Facts.restriction?(flag) do
          [flag]
        else
          _ -> nil
        end
    end
  end

  @doc false
  def compile(revision, patch, gems, entries, uniques, scaling) do
    sockets =
      for key <- Facts.gem_keys() do
        type = if String.starts_with?(key, "Support"), do: :support, else: :skill
        {{type, key}, Facts.gem(key, gems, scaling)}
      end

    keys = MapSet.new(Facts.passive_keys())

    passives =
      for {key, entry} <- entries, key in keys or Passive.candidate?(entry.id) do
        kind = if String.starts_with?(entry.id || "", "Ascendancy"), do: :ascendancy, else: :passive
        {{kind, key}, Facts.passive(key, entry, kind, scaling, patch)}
      end

    items =
      for u <- uniques do
        {{:unique, u.key}, Facts.unique(u.key, u.item, u.flags, u.grants, scaling)}
      end

    known = reviewed?(patch)
    records = sockets ++ passives ++ items
    facts = for {id, %Facts{} = f} <- records, known, into: %{}, do: {id, f}
    changed = for {id, f} <- records, not known or is_nil(f), do: id

    casts =
      for key <- Facts.spell_keys(gems),
          known,
          {:skill, key} not in changed,
          cast <- Facts.casts(key, gems[key], scaling),
          do: cast

    %{new(casts ++ Map.values(facts)) | revision: revision, patch: patch, changed: Enum.sort(changed)}
  end

  def new(facts) do
    variants = facts |> Enum.group_by(& &1.source) |> Enum.map(fn {source, parts} -> {source, variants(parts)} end)
    by_source = Map.new(variants, fn {source, [main | _]} -> {source, main} end)
    facts = Enum.flat_map(variants, &elem(&1, 1))

    outputs =
      for fact <- Enum.sort_by(facts, & &1.source), event <- fact.produces, do: {event, fact}

    %__MODULE__{
      facts: by_source,
      providers: Enum.group_by(outputs, &elem(&1, 0), &elem(&1, 1))
    }
  end

  # An independent cast and its optional interaction share a socket. The
  # interaction still deals the cast's damage. Keep the unassisted cast as
  # an alternative if the interaction requires another skill or event.
  defp variants([fact]), do: [fact]

  defp variants(parts) do
    {casts, effects} = Enum.split_with(parts, &(:manual_cast in &1.conditions))

    combined =
      for effect <- effects, cast <- casts, effect.effect == cast.effect and effect.owner == cast.owner do
        %{
          effect
          | produces: Enum.uniq(effect.produces ++ cast.produces),
            spell: cast.spell,
            conditions: Enum.uniq(effect.conditions ++ cast.conditions)
        }
      end

    if combined == [], do: parts, else: combined ++ casts
  end

  def sources(index, event), do: Map.get(index.providers, event, [])

  @doc "Events prevented by verified items and passives that a player requires."
  def prevented(index, sources) do
    for source <- sources, fact = index.facts[source], event <- fact.prevents, uniq: true, do: event
  end

  @doc """
  Enumerate interactions that actually depend on the selected source kind.
  The caller supplies no skill names, recipe IDs, or desired effects.
  """
  def connections(index, kind, opts \\ []) do
    index.providers
    |> Map.keys()
    |> Enum.sort()
    |> Enum.flat_map(&paths(index, &1, opts))
    |> Enum.filter(fn steps ->
      length(steps) > 1 and Enum.any?(steps, &match?(%{source: {^kind, _}}, &1))
    end)
    |> Enum.uniq_by(fn steps -> Enum.map(steps, & &1.source) end)
  end

  @doc "Find direct extensions to a path, including alternate ways of supplying its inputs."
  def extensions(index, steps, opts \\ []) do
    scenario = Keyword.get(opts, :scenario, :packs)
    initial = MapSet.new(Keyword.get(opts, :available, []))

    available =
      Enum.reduce(steps, initial, fn step, events ->
        Enum.into(step.produces, MapSet.difference(events, MapSet.new(step.consumes)))
      end)

    required = Enum.flat_map(steps, &(&1.requires ++ &1.consumes))
    used = Enum.flat_map(steps, &(&1.produces ++ protected(&1, scenario))) ++ required
    blocked = Enum.flat_map(steps, & &1.prevents) ++ Keyword.get(opts, :blocked, [])
    excluded = Enum.map(steps, & &1.source) ++ Keyword.get(opts, :excluded, [])

    # Independent cast and conditional parts of a skill share one socket.
    # Keep both candidates visible without treating them as extra sockets.
    candidates =
      index.providers |> Map.values() |> List.flatten() |> Enum.uniq() |> Enum.sort_by(&{&1.source, &1.produces})

    for f <- candidates,
        f.source not in excluded,
        scenario == :packs or :kill not in f.conditions,
        Enum.any?(f.requires, &(&1 in available)) or Enum.any?(f.produces, &(&1 in required)),
        Enum.all?(f.requires, &(&1 in available)),
        f.consumes == [],
        not Enum.any?(f.produces ++ f.requires ++ protected(f, scenario), &(&1 in blocked)),
        not Enum.any?(f.prevents, &(&1 in used or &1 in f.produces)),
        Facts.viable_casts?([f | steps], f.prevents ++ blocked),
        do: f
  end

  @doc """
  Work backwards from events to distinct candidate explanations in play order.
  A capability is usable once, even if several events depend on it. An
  external observation is never inferred from a missing provider. Exclusions
  and blockers apply to the entire path, including earlier steps.
  """
  def paths(index, goals, opts \\ []) do
    initial = %{
      events: MapSet.new(Keyword.get(opts, :available, [])),
      blocked: MapSet.new(Keyword.get(opts, :blocked, [])),
      used: MapSet.new(),
      steps: [],
      needed: MapSet.new()
    }

    filter = %{
      excluded: Keyword.get(opts, :excluded, []),
      scenario: Keyword.get(opts, :scenario, :packs)
    }

    index
    |> provide_all(List.wrap(goals), initial, filter, [])
    |> Enum.filter(&Facts.viable_casts?(&1.steps, &1.blocked))
    |> Enum.map(&Enum.reverse(&1.steps))
    |> Enum.uniq_by(fn steps -> Enum.map(steps, & &1.source) end)
  end

  defp provide_all(index, events, state, filter, trail) do
    Enum.reduce_while(events, [state], fn event, states ->
      case Enum.flat_map(states, &provide(index, event, &1, filter, trail)) do
        [] -> {:halt, []}
        candidates -> {:cont, candidates}
      end
    end)
  end

  # A condition is still up to the player. When kills are unavailable,
  # even a conditional critical hit requires critical strikes to be possible.
  defp protected(fact, scenario) do
    Enum.flat_map(fact.conditions, fn
      :critical_hit_or_kill when scenario != :packs -> [:critical_hit]
      _ -> []
    end)
  end

  defp provide(index, event, state, filter, trail) do
    state = %{state | needed: MapSet.put(state.needed, event)}

    cond do
      event in state.blocked ->
        []

      event in state.events ->
        [state]

      true ->
        for fact <- sources(index, event),
            fact.source not in trail,
            fact.source not in state.used,
            fact.source not in filter.excluded,
            filter.scenario == :packs or :kill not in fact.conditions,
            Enum.uniq(fact.consumes) == fact.consumes,
            next <- provide_all(index, fact.requires ++ fact.consumes, state, filter, [fact.source | trail]),
            Enum.all?(fact.requires ++ fact.consumes, &(&1 in next.events)),
            protected = fact.produces ++ protected(fact, filter.scenario),
            not Enum.any?(protected, &(&1 in next.blocked)),
            not Enum.any?(fact.prevents, &(&1 in next.needed or &1 in protected)) do
          remaining = Enum.reduce(fact.consumes, next.events, &MapSet.delete(&2, &1))

          %{
            next
            | events: Enum.into(fact.produces, remaining),
              used: MapSet.put(next.used, fact.source),
              needed: Enum.into(protected, next.needed),
              blocked: Enum.into(fact.prevents, next.blocked),
              steps: [fact | next.steps]
          }
        end
    end
  end
end
