defmodule Yap.Explore.Leveling do
  @moduledoc """
  Derive optional, ordinary milestones from an immutable destination.
  The destination stays editable. Neither a character level nor private
  inventory becomes part of the milestone format.
  """
  alias Yap.{Calculations, Explore, Gear, Gems, Trees}
  alias Yap.Builds.{Allocation, Plan}
  alias Yap.Calculations.{Chains, Equipment, Grants, Objective, SkillRole}
  alias Yap.Calculations.Mechanics.{Projectiles, Sources}
  alias Yap.Calculations.Synergies.Links
  alias Yap.Explore.{Goals, Routing, SkillConditions, Trial}
  alias Yap.Explore.CharacterPlan.Draft
  alias Yap.Explore.Leveling.{Kit, Notes, Path}

  @derive {Inspect, only: [:at]}
  defstruct [:source, :at, :target, :stages, :placement, :gem_revision, :gear_revision, :warnings]

  @empty %{"allocated" => %{}, "ascendancy" => nil}
  @fields ~w(allocated ascendancy sets skills gear)
  @pins ~w(gem_revision gear_revision)

  def generate(ws, at, requested \\ nil, planning \\ nil) do
    with %{} = target <- Explore.snapshot(ws, at),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
         {:ok, picker} <- Gear.Picker.fetch(tree.version, ws.revision),
         {:ok, input} <- Calculations.prepare_saved(ws, at, "1"),
         {:ok, %{"gems" => gems, "patch" => patch}} <- Gems.fetch(input.scaling_revision),
         true <- patch == input.gear["patch"] do
      class = ws.plan["class"]
      saved = requested || elem(Goals.restore(tree, class, target, ws.goals), 0)
      goal = Objective.with_defaults(saved, tree, ws.level)
      goal = %{goal | ascendancy: target["ascendancy"]}
      sets = Explore.sets(ws, at)
      rows = target["skills"] || []

      socketed =
        Enum.max(
          for set <- sets do
            Enum.count(Links.active(rows, set), &("Companion" in gems[&1["id"]]["tags"]))
          end
        )

      # Ascendancy companions share the limit on every set. A grant by
      # itself needs neither a temporary companion socket nor its gear.
      companions =
        if socketed > 0 do
          socketed + length(Grants.companions(input))
        else
          0
        end

      draft = %Draft{
        class: class,
        version: tree.version,
        gear_revision: ws.revision,
        gem_revision: input.scaling_revision,
        availability: %{ws.availability | required: MapSet.new()}
      }

      original = Map.take(target, @fields)
      allowed = Trial.remove_excluded(original, ws.availability.excluded)

      ctx = %{
        draft: draft,
        planning: planning,
        tree: tree,
        class: class,
        character: tree.classes[class],
        gear: input.gear,
        picker: picker,
        gems: gems,
        owned: %{},
        goal: goal,
        target: allowed,
        placement: placement?(allowed, input, gems),
        dreamer: Chains.identify(input),
        grants: SkillConditions.weapon_grants(input),
        companions: companions
      }

      ctx = Map.put(ctx, :scores, Path.scores(ctx))
      bridge = bridge(ctx, input)
      stages = propose(ctx, bridge)

      if stages == [] do
        {:error, :no_stages}
      else
        {:ok,
         %__MODULE__{
           source: Routing.source(ws),
           at: at,
           target: original,
           stages: stages,
           placement: ctx.placement,
           gem_revision: draft.gem_revision,
           gear_revision: ws.revision,
           warnings: Notes.warnings(ctx, original)
         }}
      end
    else
      _ -> {:error, :invalid}
    end
  end

  # A saved build has no search direction. Recover the weapon-only
  # placement from the guide targets and assignments without treating
  # the proposed bow as owned or changing an authored first-set attack.
  defp placement?(target, input, gems) do
    with "unique:" <> _ = key <- target["gear"]["main1"]["item"],
         {:ok, %{reviewed: true, grants: grants}} <- Equipment.describe(input.gear, key),
         true <- Chains.provider(:vortex) in grants,
         [_ | _] = rows <- target["skills"],
         ^rows <- Links.active(rows, "2") do
      keys = Enum.map(rows, & &1["id"])
      roles = SkillRole.classify(gems, input.scaling_revision, keys)
      bows = Projectiles.keys(Map.take(gems, keys))
      setup = Links.active(rows, "1")

      Enum.any?(rows -- setup, &(&1["id"] in bows)) and
        Enum.all?(setup, &(roles[&1["id"]] in [:setup, :utility]))
    else
      _ -> false
    end
  end

  defp bridge(%{companions: n} = ctx, input) when n >= 2 do
    source = Sources.load(ctx.tree, input).passives[:kinship]
    extras = Path.kinship(ctx, source && source.key)

    if extras != %{} do
      alternate = update_in(ctx.target["allocated"], &Map.merge(&1, extras))
      # Prioritise reaching Kinship in this alternative alone. It never
      # becomes a required purchase on the player's destination.
      pinned = put_in(alternate.goal.pins[source.key], true)
      %{alternate | scores: Path.scores(pinned)}
    end
  end

  defp bridge(_, _), do: nil

  # Planning allowances, not a promise about quest, trial or drop timing.
  defp checkpoints(goal, draft) do
    for {title, level, quests, asc, links, tier} <- [
          {"First skills", min(12, div(goal.level, 3)), 0, 0, 1, 2},
          {"First Ascendancy", min(36, div(goal.level * 2, 3)), 6, 2, 2, 3},
          {"Before the final gear", min(68, goal.level - 1), 16, 4, 3, 4}
        ],
        level >= 2 and level < goal.level do
      campaign = min(min(quests, goal.campaign), div(level, 4))
      points = if goal.ascendancy && level >= 30, do: min(min(asc, goal.ascendancy_points), 2 * div(level, 30)), else: 0
      title = if title == "First Ascendancy" and points == 0, do: "Core skills", else: title
      limit = if draft, do: min(draft.support_limit, links), else: links
      %{title: title, level: level, campaign: campaign, asc: points, links: limit, tier: tier}
    end
    |> Enum.uniq_by(& &1.level)
  end

  defp propose(ctx, bridge) do
    {stages, _} =
      Enum.reduce(checkpoints(ctx.goal, ctx.planning), {[], @empty}, fn point, {acc, previous} ->
        standard = stage(ctx, previous, point)

        chosen =
          if bridge && point.level >= 26 && standard.companions < 2 do
            alternative = stage(bridge, previous, point)
            if alternative.companions > 1, do: alternative, else: standard
          else
            standard
          end

        snapshot = chosen.snapshot

        if snapshot in [previous, ctx.target] or empty?(snapshot) do
          {acc, previous}
        else
          notes = Notes.write(ctx, point, chosen)
          entry = Map.merge(snapshot, %{"title" => point.title, "notes" => notes})
          result = Map.merge(point, %{snapshot: entry, budget: chosen.budget, sets: chosen.sets})
          {[result | acc], snapshot}
        end
      end)

    Enum.reverse(stages)
  end

  defp empty?(state) do
    state["allocated"] == %{} and state["sets"] in [nil, %{}] and
      is_nil(state["skills"]) and is_nil(state["gear"])
  end

  defp stage(ctx, previous, point) do
    state = Path.grow(ctx, previous, point)
    result = Kit.build(ctx, state, point)
    budget = Allocation.budget(Path.limited(ctx.tree, point), state["allocated"])
    Map.put(result, :budget, budget)
  end

  @doc "Compute the changes from the actual predecessor, including skipped or older milestones."
  def changes(tree, class, previous, next) do
    from = previous || @empty
    tree_delta = Routing.delta(tree, from, Map.put(next, "class", class))
    before = Map.new(from["skills"] || [], &{&1["id"], &1})
    current = Map.new(next["skills"] || [], &{&1["id"], &1})
    gear = from["gear"] || %{}
    targets = next["gear"] || %{}

    %{
      passives: tree_delta,
      refunds: refund_cost(tree, from, next),
      skills: diff(before, current),
      gear: diff(gear, targets)
    }
  end

  # Automatic Ascendancy overrides change the text on a retained socket.
  # Only an actual purchase or reassignment has to be refunded.
  defp refund_cost(tree, previous, next) do
    branches = for set <- ~w(1 2 3), do: {previous["sets"][set] || %{}, next["sets"][set] || %{}}

    for {old, new} <- [{previous["allocated"], next["allocated"]} | branches],
        {key, choice} <- old,
        new[key] != choice and tree.nodes[key]["isFree"] != true,
        reduce: 0 do
      count -> count + 1
    end
  end

  defp diff(before, current) do
    for key <- Enum.sort(Enum.uniq(Map.keys(before) ++ Map.keys(current))),
        before[key] != current[key],
        do: {key, before[key], current[key]}
  end

  @doc "Regenerate under the write lock. Only positions and titles come from the player."
  def confirm(ws, %__MODULE__{} = proposal, goal \\ nil, planning \\ nil) do
    Gems.Scaling.with_cache(fn ->
      with true <- proposal.source == Routing.source(ws),
           {:ok, ^proposal} <- generate(ws, proposal.at, goal, planning) do
        :ok
      else
        _ -> {:error, :stale}
      end
    end)
  end

  def insert(plan, %__MODULE__{} = proposal, choices, index) when is_map(choices) do
    count = length(plan["milestones"] || [])
    stages = proposal.stages

    cond do
      not is_integer(index) or index < 0 or index > count ->
        {:error, :position}

      map_size(choices) == 0 or not Enum.all?(Map.keys(choices), &(&1 in 0..(length(stages) - 1))) ->
        {:error, :selection}

      count + map_size(choices) > Plan.max_milestones() ->
        {:error, :milestone_limit}

      not Enum.all?(Map.values(choices), &Plan.valid_name?/1) ->
        {:error, :title}

      true ->
        entries =
          for {stage, i} <- Enum.with_index(stages),
              title = choices[i],
              do: Map.put(stage.snapshot, "title", String.trim(title))

        next =
          plan
          |> Routing.insert_entries(entries, index)
          |> pin(entries, "gear", proposal.gear_revision)
          |> pin(entries, "gem", proposal.gem_revision)

        undo = %{
          inserted: index,
          count: length(entries),
          empty: not Map.has_key?(plan, "milestones"),
          added_pins: Enum.filter(@pins, &(is_map_key(next, &1) and not is_map_key(plan, &1)))
        }

        {:ok, next, undo}
    end
  end

  def insert(_, _, _, _), do: {:error, :invalid}

  defp pin(plan, entries, type, revision) do
    key = if type == "gem", do: "skills", else: "gear"

    if Enum.any?(entries, &is_map_key(&1, key)) do
      Map.put_new(plan, type <> "_revision", revision)
    else
      plan
    end
  end
end
