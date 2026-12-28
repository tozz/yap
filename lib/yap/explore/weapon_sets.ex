defmodule Yap.Explore.WeaponSets do
  @moduledoc """
  Compare all active sets on the same saved snapshot. A preview is an
  immutable server result. Confirm it again against the locked workspace
  before creating a private copy, retaining the author's notes.
  """
  alias Yap.{Calculations, Explore, Gems, Trees}
  alias Yap.Builds.{Allocation, Plan}
  alias Yap.Calculations.{Difference, Equipment, Loadout, Objective}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Explore.{Availability, Goals, Routing, Trial}
  alias Yap.Explore.WeaponSets.{Options, Specialize}
  alias Yap.Gear.Picker

  @derive {Inspect, only: [:at, :action]}
  defstruct [
    :source,
    :at,
    :settings,
    :action,
    :title,
    :sets,
    :changes,
    :passives,
    :steps,
    :conditions,
    :reports,
    :excluded?,
    :issues,
    :target,
    :guide_warning,
    :swaps,
    :copy?,
    :selected,
    :budget
  ]

  @jobs [
    {"Build goals", "goals"},
    {"Clear packs", "packs"},
    {"Lone boss", "boss"},
    {"Set up", "setup"},
    {"Stay alive", "defence"}
  ]
  @sizes ~w(2 4 6 8 12 16 24)
  def jobs, do: @jobs
  def sizes, do: @sizes

  def run(ws, at, params) do
    with {:ok, ctx} <- prepare(ws, at, params) do
      {:ok,
       %{
         sets: ctx.sets,
         settings: ctx.settings,
         protections: protections(ctx.sets),
         transitions: Loadout.transitions(ctx.sets),
         options: Options.list(ctx),
         budget: budget(ctx, ctx.state),
         unmet: unmet(ctx.settings, ctx.sets),
         deferred: ctx.deferred,
         availability: availability(ws, ctx.combat, nil)
       }}
    end
  end

  defp protections(sets) do
    skills = for set <- sets, skill <- set.skills, do: {"skill:" <> skill.key, skill.name}
    grants = for set <- sets, grant <- set.grants, do: {"grant:" <> grant.id, grant.name}

    capabilities =
      (skills ++ grants ++ Enum.flat_map(sets, &Map.to_list(&1.capabilities)))
      |> Enum.uniq()
      |> Enum.sort_by(&elem(&1, 1))

    ([{"No extra requirement", ""}, {"Two companion types", "two"}, {"Three companion types", "three"}] ++
       for({key, text} <- capabilities, do: {text, key}))
    |> Enum.uniq_by(&elem(&1, 1))
  end

  defp unmet(%{"keep" => ""}, _), do: []
  defp unmet(%{"keep" => key}, sets), do: for(set <- sets, not is_map_key(set.capabilities, key), do: set.id)

  def prepare(ws, at, params) when is_map(params) do
    ids = Explore.sets(ws, at)
    state = Explore.snapshot(ws, at)

    settings =
      Map.merge(%{"keep" => "", "points" => "6", "focus" => "1", "1" => "packs", "2" => "boss", "3" => "setup"}, params)

    with true <- settings["focus"] in ids and valid?(settings),
         {:ok, tree} <- Trees.fetch(ws.plan["revision"]),
         {:ok, picker} <- Picker.fetch(ws.plan["version"], ws.revision),
         {:ok, combat, sets} <- resolve(ws, tree, at, ids, settings),
         true <- Enum.any?(protections(sets), &(elem(&1, 1) == settings["keep"])),
         {goal, deferred} = Goals.restore(tree, ws.plan["class"], state, ws.goals) do
      goal = Objective.with_defaults(goal, tree, ws.level)
      goal = %{goal | ascendancy: state["ascendancy"], level: min(goal.level, ws.level), kind: :tree, origin: :current}
      limited = %{tree | limits: Objective.allowance(tree, goal)}

      {:ok,
       %{
         ws: ws,
         labels: Explore.Collection.labels(ws.items),
         at: at,
         settings: settings,
         tree: tree,
         limited: limited,
         state: state,
         picker: picker,
         sets: sets,
         combat: combat,
         ids: ids,
         goal: goal,
         deferred: deferred,
         gear: combat["1"].input.gear,
         gems: combat["1"].gems,
         revision: combat["1"].input.scaling_revision
       }}
    else
      _ -> {:error, :invalid}
    end
  end

  def prepare(_, _, _), do: {:error, :invalid}

  defp valid?(params) do
    map_size(params) == 6 and params["points"] in @sizes and
      Enum.all?(~w(1 2 3), fn id -> Enum.any?(@jobs, &(elem(&1, 1) == params[id])) end)
  end

  defp resolve(ws, tree, at, ids, settings) do
    state = Explore.snapshot(ws, at)

    combat =
      for id <- ids,
          {:ok, input} <- [Calculations.prepare_saved(ws, at, id)],
          {:ok, %{"gems" => gems}} <- [Gems.fetch(input.scaling_revision)],
          into: %{} do
        opts = [squire: ws.squire_skill, scenario: if(settings[id] == "boss", do: :boss, else: :packs)]
        context = Context.build(input, Calculations.evaluate(input), state["skills"] || [], gems, opts)
        {id, Explore.Combat.label_items(context, ws)}
      end

    if map_size(combat) == length(ids) do
      {:ok, combat, for(id <- ids, do: Loadout.summarize(combat[id], tree, state, settings[id]))}
    else
      {:error, :invalid}
    end
  end

  def budget(ctx, state) do
    paid = Allocation.budget(ctx.limited, state["allocated"])
    largest = Enum.max(for(id <- ctx.ids, do: Allocation.set_cost(ctx.tree, state["sets"][id] || %{})))
    Map.merge(paid, %{largest: largest, spent: paid.passive + largest})
  end

  defp availability(ws, results, focus) do
    for {id, ctx} <- results,
        focus == nil or focus == id,
        {:error, code} <- [Availability.check(ws, ws.slots, id, ctx.report)],
        into: %{},
        do: {id, code}
  end

  def preview(ws, at, params, action) do
    with {:ok, ctx} <- prepare(ws, at, params),
         {:ok, proposal, _, _} <- simulate(ctx, action) do
      {:ok, proposal}
    end
  end

  def cross_set?(%__MODULE__{action: {:chain, _, _, source, target}}), do: source != target
  def cross_set?(_), do: false

  @doc "Recreate a server proposal including any temporary target. Neither workspace is written."
  def combat_pair(ws, at, set, %__MODULE__{at: at} = proposal) do
    with true <- proposal.source == Routing.source(ws),
         {:ok, ctx} <- prepare(ws, at, proposal.settings),
         true <- set in ctx.ids,
         {:ok, ^proposal, _, after_change} <- simulate(ctx, proposal.action) do
      {:ok, ctx.combat[set], after_change[set]}
    else
      _ -> {:error, :stale}
    end
  end

  def combat_pair(_, _, _, _), do: {:error, :stale}

  defp simulate(ctx, action) do
    case Enum.find(Options.list(ctx), &(&1.action == action)) do
      nil ->
        {:error, :invalid}

      %{group: :chain, hands: [_ | _] = hands} = option ->
        hands
        |> Enum.reduce_while(nil, fn hand, first ->
          case evaluate(ctx, %{option | hands: [hand]}) do
            {:ok, %{issues: []}, _, _} = success -> {:halt, success}
            {:ok, _, _, _} = preview -> {:cont, preview}
            error -> {:cont, first || error}
          end
        end)

      option ->
        evaluate(ctx, option)
    end
  end

  defp evaluate(%{ws: ws, at: at} = ctx, option) do
    with {:ok, change} <- Options.edit(ctx, option),
         edit = fit(ctx, change),
         copy = project(ws, at, edit),
         {:ok, _} <- Plan.validate(ctx.tree, copy),
         trial = project_items(ws, copy, edit),
         true <- Equipment.distinct?(trial.slots),
         true <-
           Explore.sets(trial, :current) == ctx.ids or
             {:error, "Activate Manifold Master in Routes first so you can select a job for set III."},
         {:ok, combat, sets} <- resolve(trial, ctx.tree, :current, ctx.ids, ctx.settings),
         {:ok, steps, notes} <- Options.verify(option, edit, combat) do
      differences = Enum.zip_with(ctx.sets, sets, &Loadout.delta/2)
      focus = option.set || ctx.settings["focus"]
      issues = Enum.uniq(safety(ctx, trial, combat, sets, focus) ++ saved_issues(ctx, copy, edit, focus))
      changed = copy != project(ws, at, Options.empty(ctx)) or edit.swaps != []
      {replacement, warning} = guide_changes(ctx, edit.target, copy, combat[focus].report)

      conditions =
        if not changed and edit.save? and issues == [] do
          notes ++ ["This setup is already in your build. There are no changes to save."]
        else
          notes
        end

      proposal = %__MODULE__{
        source: Routing.source(ws),
        at: at,
        settings: ctx.settings,
        action: option.action,
        title: option.title,
        sets: sets,
        changes: differences,
        passives: Specialize.changes(ctx, copy, combat),
        reports: for(id <- ctx.ids, do: Difference.between(ctx.combat[id].report, combat[id].report)),
        excluded?: Trial.remove_excluded(ws.plan, ws.availability.excluded) != ws.plan,
        budget: budget(ctx, copy),
        steps: steps,
        conditions: conditions ++ replacement,
        guide_warning: warning,
        issues: issues,
        target: edit.target,
        swaps: edit.swaps,
        selected: option.set,
        copy?: issues == [] and edit.save? and changed
      }

      {:ok, proposal, edit, combat}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      _ -> {:error, :invalid}
    end
  end

  # First check the actual hand. Try the same fit-only search as Discover
  # when a missing attribute prevents activation. It preserves purchases
  # and evaluates all sets before changing a shared travel choice.
  defp fit(_, %{fit_slot: nil} = edit), do: edit
  defp fit(%{deferred: true}, edit), do: edit

  defp fit(ctx, edit) do
    ids = if edit.focus, do: [edit.focus], else: ctx.ids
    trial = project_items(ctx.ws, project(ctx.ws, ctx.at, edit), edit)
    goal = %{ctx.goal | kind: :route, primary: :weighted, weights: %{}}

    blocked =
      Enum.find(ids, fn id ->
        with {:ok, input} <- Calculations.prepare_saved(trial, :current, id) do
          report = Calculations.evaluate(input)
          is_map_key(report.blocked, edit.fit_slot) and report.shortfalls != []
        else
          _ -> false
        end
      end)

    with set when not is_nil(set) <- blocked,
         {:ok, result} <- Routing.search(trial, :current, goal, :fit, set),
         %{} = route <-
           result.routes
           |> Enum.filter(fn route ->
             Enum.all?(ids, &(not is_map_key(route.changes[&1].blocked, edit.fit_slot))) and
               Map.keys(edit.state["allocated"]) -- Map.keys(route.tree["allocated"]) == []
           end)
           |> Enum.min_by(fn route -> {Routing.issues(route), route.budget.passive} end, fn -> nil end) do
      %{edit | state: route.tree}
    else
      _ -> edit
    end
  end

  # A guide preview can use a hypothetical hand. A private copy keeps
  # its actual equipment. A target cannot mask an excluded hand, unlock a
  # dependent item or satisfy a required item in the real collection.
  defp saved_issues(_, _, %{target: nil}, _), do: []

  defp saved_issues(ctx, copy, edit, focus) do
    real = project_items(ctx.ws, copy, %{edit | target: nil})

    case resolve(real, ctx.tree, :current, ctx.ids, ctx.settings) do
      {:ok, combat, sets} ->
        invalid = availability(real, combat, focus) |> Map.values()

        blocked =
          for {id, next} <- combat,
              key <- Map.keys(ctx.combat[id].items) -- Map.keys(next.items),
              do: "The copy would lose #{ctx.combat[id].items[key].name} before the target is equipped."

        errors =
          for {true, reason} <- [
                {:excluded_item in invalid, "An excluded item is equipped. Check Item rules."},
                {:required_item in invalid, "A required item must be usable in the copy before equipping the target."},
                {unmet(ctx.settings, sets) != [], "The protected ability must work before equipping the target."}
              ],
              do: reason

        errors ++ blocked

      _ ->
        ["Could not verify the equipment that would remain on the copy."]
    end
  end

  defp safety(ctx, trial, combat, sets, focus) do
    lost = unmet(ctx.settings, sets)
    rule = availability(trial, combat, focus)

    new_issues =
      for {before, current} <- Enum.zip(ctx.sets, sets),
          problem <- current.issues -- before.issues,
          do: "Set #{roman(current.id)} · #{problem}"

    errors =
      for {true, reason} <- [
            {lost != [], "Missing the protected ability on set #{Enum.map_join(lost, ", ", &roman/1)}."},
            {:excluded_item in Map.values(rule), "An excluded item is equipped. Check Item rules."},
            {:required_item in Map.values(rule),
             "A required item would be missing or unusable on set #{roman(focus)}."},
            {not Allocation.valid?(ctx.limited, ctx.tree.classes[ctx.ws.plan["class"]], trial.plan),
             "The result exceeds the level, campaign or Ascendancy allowance for this snapshot."}
          ],
          do: reason

    errors ++ new_issues
  end

  defp roman(id), do: String.duplicate("I", String.to_integer(id))

  defp project_items(ws, plan, edit) do
    slots = for swap <- edit.swaps, into: ws.slots, do: {swap.slot, swap.instance}
    trial = %{ws | slots: slots, plan: plan}

    case edit.target do
      nil ->
        trial

      %{slot: slot, id: id} ->
        item = %{"item" => id, "rolls" => %{}}
        %{trial | slots: Map.put(slots, slot, :guide), items: Map.put(ws.items, :guide, item)}
    end
  end

  defp guide_changes(_, nil, _, _), do: {[], nil}

  defp guide_changes(ctx, hand, copy, report) do
    previous = ctx.state["gear"][hand.slot]["item"]
    warning = Trial.guide_pairing(copy["gear"], ctx.picker, report)

    replacement =
      if previous && previous != hand.id do
        ["This replaces #{ctx.picker.items[previous].summary.name} as the Gear target on the copy."]
      else
        []
      end

    {replacement, warning}
  end

  defp project(ws, at, edit) do
    copy = Routing.project(ws, %{at: at, tree: edit.state}, :copy)
    copy = if edit.rows, do: Map.merge(copy, %{"skills" => edit.rows, "gem_revision" => edit.revision}), else: copy

    case edit.target do
      nil ->
        copy

      %{slot: slot, id: id} ->
        Trial.copy_gear(copy, %Trial{equip: %{slot: slot, item: id}}, ws.revision)
    end
  end

  def confirm(ws, %__MODULE__{} = proposal, plan) do
    with true <- proposal.source == Routing.source(ws) or {:error, :stale},
         :ok <- Availability.ready(ws.availability),
         {:ok, ctx} <- prepare(ws, proposal.at, proposal.settings),
         {:ok, checked, edit, _} <- simulate(ctx, proposal.action),
         true <- (checked == proposal and checked.copy?) or {:error, :stale} do
      {:ok, project(%{ws | plan: plan}, proposal.at, edit)}
    end
  end
end
