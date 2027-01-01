defmodule Yap.Explore.CharacterPlan do
  @moduledoc """
  Generate a few distinct target guides from a private draft. Searching
  never creates a build. On acceptance reconstruct the guide against its
  original pins and atomically save only real inventory references.
  """
  alias Yap.{Builds, Calculations, Explore}
  alias Yap.Stash.Season
  alias Yap.Builds.{Allocation, Plan}
  alias Yap.Calculations.{Grants, Interactions, Mechanics, Objective, Progression, Routes, SkillRole, Squire}
  alias Yap.Calculations.Ascendancy.Effects
  alias Yap.Calculations.Interactions.Resources
  alias Yap.Calculations.Mechanics.{Index, SkillHit, Sources, Support}
  alias Yap.Calculations.Synergies.{Checks, Hit, Links}
  alias Yap.Explore.{Availability, Collection, Goals, Leveling, Routing}

  alias Yap.Explore.CharacterPlan.{
    CompanionArms,
    Composition,
    Directions,
    Discovery,
    Draft,
    Enablers,
    EquipmentPlans,
    Granted,
    Loadout,
    PassiveReview,
    Partnerships,
    Search,
    Sequences,
    Style,
    Swaps,
    Utility
  }

  @derive {Inspect, only: [:budget]}
  defstruct [
    :draft,
    :inventory_version,
    :direction,
    :instructions,
    :goal,
    :plan,
    :equipment,
    :budget,
    :proof,
    :companion_damage,
    :reservation,
    :sequence,
    :branches,
    :encounter,
    :swap,
    :squire,
    :optional,
    :payments,
    :warnings
  ]

  @doc "Re-evaluate a generated preview without applying it or saving encounter settings."
  def encounter(scope, preview, params, set \\ "1") do
    with :ok <- active_set(preview, set) do
      with_preview(scope, preview, fn ws ->
        params =
          if is_map(params) do
            preview.draft
            |> Draft.resources(params)
            |> Map.put_new("scenario", to_string(preview.draft.scenario))
          else
            params
          end

        if preview.swap do
          Swaps.encounter(ws, preview.direction, params, set)
        else
          focus = fight(preview.draft, preview.direction, preview.sequence, preview.equipment, set)
          Explore.encounter(scope, ws, :current, set, params, focus)
        end
      end)
    end
  end

  defp fight(draft, direction, sequence, equipment, set) do
    if focus = fight(draft, direction, sequence) do
      targets = Map.keys(equipment.ids) -- Map.keys(equipment.copies)

      Map.merge(focus, %{
        project_weapon: ("main" <> set) in targets,
        targets: targets,
        copy: direction[:copy],
        chain: direction[:chain],
        glory: direction[:glory]
      })
    end
  end

  defp fight(draft, %{pair: pair} = dir, _) do
    %{
      effect: pair.event,
      skills: dir.skills,
      pair: pair,
      extra: Composition.extra(dir),
      spirit: Utility.allowance(draft.level)
    }
  end

  defp fight(draft, %{discovery: discovery} = dir, _) do
    %{
      effect: discovery.effect,
      skills: dir.skills,
      extra: Composition.extra(dir),
      spirit: Utility.allowance(draft.level)
    }
  end

  defp fight(draft, %{skills: [_ | _] = skills} = dir, sequence) do
    order =
      if dir[:sequence] && sequence && !match?({:companions, _}, dir.sequence) do
        # Companion steps describe reservation and capture, separate
        # from the player's repeatable attack.
        # Combined sequences also carry instructions for granted skills.
        # Time only the actual socketed steps in their verified order.
        for step <- sequence.steps, step.skill in skills, do: step.skill
      else
        []
      end

    %{
      effect: :lead,
      skills: skills,
      order: order,
      extra: Composition.extra(dir) -- order,
      spirit: Utility.allowance(draft.level)
    }
  end

  defp fight(_, _, _), do: nil

  def combat(scope, preview, params, set \\ "1") do
    with :ok <- active_set(preview, set) do
      with_preview(scope, preview, fn ws ->
        Yap.Gems.Scaling.with_cache(fn -> Explore.Combat.run(ws, :current, set, preview, params) end)
      end)
    end
  end

  defp active_set(_, "1"), do: :ok
  defp active_set(%__MODULE__{swap: %{}}, "2"), do: :ok
  defp active_set(_, _), do: {:error, :unavailable}

  def progression(scope, %__MODULE__{} = preview) do
    with_preview(scope, preview, fn ws ->
      Routing.exclusive(fn -> Leveling.generate(ws, :current, preview.goal, Composition.progression(preview)) end)
    end)
  end

  defp with_preview(
         %Yap.Users.Scope{user: %{id: owner}} = scope,
         %__MODULE__{draft: %{owner: owner} = draft} = preview,
         run
       )
       when is_binary(owner) do
    inventory = Draft.preview_inventory(scope, draft)

    with true <- Draft.version(draft, inventory) == preview.inventory_version,
         {:ok, gear} <- Yap.Gear.fetch(draft.gear_revision) do
      ctx = %{draft: draft, inventory: inventory, gear: Yap.Calculations.Mechanics.Release.for_items(gear)}
      ws = Loadout.workspace(ctx, preview.plan, preview.equipment)
      ws = %{ws | squire_skill: preview.squire && preview.squire.attack}
      result = run.(ws)

      if Draft.version(draft, Draft.preview_inventory(scope, draft)) != Draft.version(draft, inventory) do
        {:error, :stale}
      else
        result
      end
    else
      _ -> {:error, :stale}
    end
  end

  defp with_preview(_, _, _), do: {:error, :unavailable}

  @doc "Start a player-requested search only after both required choices."
  def plan(scope, draft, expected \\ :latest) do
    with :ok <- Style.ready(draft), do: generate(scope, draft, expected)
  end

  @doc "Evaluate candidate directions, including unconstrained catalogue comparisons."
  def generate(scope, draft, expected \\ :latest) do
    with {:ok, ctx} <- context(scope, draft) do
      Routing.exclusive(fn -> evaluate(scope, ctx, expected, 0, fn _, _ -> :ok end) end)
    end
  end

  @doc "Run a supervised search outside the foreground route lock."
  def search(scope, draft, expected, rounds, publish) do
    with :ok <- Style.ready(draft), {:ok, ctx} <- context(scope, draft) do
      Calculations.with_search_cache(fn -> evaluate(scope, ctx, expected, rounds, publish) end)
    end
  end

  defp evaluate(scope, %{draft: draft} = ctx, expected, rounds, publish) do
    inventory = Draft.preview_inventory(scope, draft)
    version = Draft.version(draft, inventory)

    if expected in [:latest, version] do
      ctx = with_inventory(ctx, inventory)

      result =
        case missing_choice(ctx) do
          nil ->
            Search.run(ctx, rounds, publish,
              generate: &generate_direction(ctx, &1),
              fallback: &fallback(ctx, &1),
              refine: &refinement(ctx, &1),
              refit: &refit(ctx, &1, &2)
            )

          {:choice_before, _, target} = reason ->
            result = %{choices: [], issues: [%{title: target, reason: reason}], fallback: nil}
            publish.(%Search{stage: :comparing}, result)
            result
        end

      if Collection.current?(scope, draft.gear_revision, version) do
        {:ok, result}
      else
        {:error, :stale}
      end
    else
      {:error, :stale}
    end
  end

  defp refinement(ctx, choice) do
    equipment = choice.equipment

    with {:ok, setup} <- Directions.setup(ctx, Composition.proposal(choice.direction)),
         {:ok, setup} <- Directions.equip(ctx, setup, equipment),
         false <- empty_start?(setup.goal),
         plan = Map.put(template(ctx, setup, equipment), "id", choice.plan["id"]),
         # Keep the fixed branches in the routing request. Routes excludes
         # their nodes and reserves the larger set's cost exactly once.
         source = if(choice.swap, do: choice.plan, else: plan),
         ws = Loadout.workspace(ctx, source, equipment),
         {:ok, search} <- Routing.refinement(ws, ctx.tree, choice.goal, choice.plan["allocated"]) do
      verify = fn route ->
        candidate = Routing.project(plan, route, :copy)
        verify(ctx, setup, equipment, candidate)
      end

      {:ok, PassiveReview.prepare(search, choice), verify}
    else
      _ -> :unavailable
    end
  end

  # Changing a mechanic cannot remove a required item, pin or skill.
  # Offer a switch only when we have a savable alternative in hand.
  defp fallback(%{draft: draft} = ctx, mechanic) do
    next = %{ctx | draft: %{draft | mechanic: mechanic}}

    Enum.find_value(Directions.candidates(next), fn dir ->
      case generate_direction(next, dir) do
        {:ok, %{optional: false} = choice} -> choice
        _ -> nil
      end
    end)
  end

  defp context(scope, draft) do
    with {:ok, ctx} <- Draft.load(scope, draft),
         :ok <- Draft.validate(ctx),
         :ok <- Availability.ready(draft.availability),
         base = Plan.new(ctx.tree, draft.class, false),
         {:ok, input} <- Calculations.prepare(base, draft.gear_revision) do
      sources = Sources.load(ctx.tree, %{input | scaling_revision: draft.gem_revision, ascendancy: draft.ascendancy})
      ctx = Map.merge(ctx, %{sources: sources, grants: Grants.options(ctx), index: Index.load(ctx)})
      {:ok, Map.put(ctx, :equipment_plans, EquipmentPlans.catalogue(ctx))}
    end
  end

  defp with_inventory(ctx, inventory) do
    owned =
      if ctx.draft.use_owned do
        inventory.items
        |> Enum.filter(fn {_, item} ->
          # An unmeasured quiver can stay in the stash without taking
          # the place of a separate, level-appropriate catalogue target.
          missing = match?("base:Metadata/Items/Quivers/" <> _, item["item"]) and is_nil(item["required_level"])
          not missing and is_nil(item[:excluded]["required_level"]) and (item["required_level"] || 0) <= ctx.draft.level
        end)
        |> Enum.sort_by(fn {id, item} -> {item["required_level"] || 0, id} end)
        |> Enum.group_by(fn {_, item} -> item["item"] end)
      else
        %{}
      end

    Map.merge(ctx, %{inventory: inventory, owned: owned})
  end

  defp generate_direction(ctx, dir) do
    case Directions.variants(ctx, dir) do
      [] -> {:error, :style_conflict}
      variants -> first_working(variants, fn dir -> Composition.fit(ctx, dir, &generate_variant/2) end)
    end
  end

  defp generate_variant(ctx, dir) do
    with {:ok, setup} <- Directions.setup(ctx, dir),
         {:ok, options} <- Loadout.options(ctx, setup) do
      # Check a simpler base when a mid-level weapon cannot be equipped.
      first_working(options, &generate_equipped(ctx, setup, &1))
    end
  end

  defp generate_equipped(ctx, setup, equipment) do
    with {:ok, setup} <- Directions.equip(ctx, setup, equipment),
         plan = template(ctx, setup, equipment),
         ws = Loadout.workspace(ctx, plan, equipment),
         {:ok, _} <- Plan.validate(ctx.tree, plan),
         :ok <- fixed_weapon_spell(ctx, setup, ws) do
      if empty_start?(setup.goal) do
        verify(ctx, setup, equipment, plan)
      else
        with {:ok, results} <- Routing.search(ws, :current, setup.goal, :character, "1", ctx.draft.scenario) do
          first_working(results.routes, fn route ->
            shared = Routing.project(plan, route, :copy)

            with {:ok, projected} <- Swaps.extend(ctx, setup, equipment, shared) do
              verify(ctx, setup, equipment, projected)
            end
          end)
        else
          {:error, {:unreachable, key}} -> prerequisite(ctx.tree, plan, setup.goal, key)
          error -> error
        end
      end
    end
  end

  # Start by trying the incumbent tree. Rebuild where the new hands,
  # shared passives or Ascendancy prerequisites require a different path.
  defp refit(ctx, current, trial) do
    with {:ok, setup} <- Directions.setup(ctx, trial.direction),
         {:ok, options} <- Loadout.options(ctx, setup),
         %{} = gear <- Enum.find(options, &(&1.ids == trial.ids and &1.copies == trial.copies)) do
      case try_allocations(ctx, current, trial, setup, gear) do
        {:ok, _} = success ->
          success

        _ when trial.rebuild ->
          with {:ok, fitted} <- generate_equipped(ctx, setup, gear) do
            {:ok, put_in(fitted.plan["id"], current.plan["id"])}
          end

        error ->
          error
      end
    else
      _ -> :unavailable
    end
  end

  defp try_allocations(ctx, current, trial, setup, gear) do
    held = Map.take(current.plan, ~w(id allocated sets))

    with {:ok, setup} <- Directions.equip(ctx, setup, gear) do
      plan = Map.merge(template(ctx, setup, gear), held)
      plan = Map.put(plan, "allocated", trial.allocated || current.plan["allocated"])

      if current.swap && trial.rebuild do
        with {:ok, split} <- Swaps.extend(ctx, setup, gear, Map.delete(plan, "sets")) do
          verify(ctx, setup, gear, split)
        end
      else
        verify(ctx, setup, gear, plan)
      end
    end
  end

  # When a required weapon disables elemental damage, changing ordinary
  # passives cannot restore it. Check the actual links, all fitted items
  # and pinned conversions before routing each variation. Swaps still
  # need the complete tree and the active skills on each set.
  defp fixed_weapon_spell(ctx, %{effects: %{no_elemental_damage: n}, direction: dir} = setup, ws)
       when n > 0 and not is_map_key(dir, :swap) do
    with {:ok, input} <- Calculations.prepare_saved(ws, :current, "1") do
      totals =
        for {_, item} <- input.equipment.items, flag <- item.flags, into: Draft.pin_effects(ctx, setup.goal) do
          {flag, 1}
        end

      main_spell(input, totals, ctx.draft)
    end
  end

  defp fixed_weapon_spell(_, _, _), do: :ok

  # A mandatory Ascendancy path through an unselected effect cannot
  # be opened by changing skills or equipment. Check it once before
  # expanding the catalogue, allowing any alternative path first.
  defp missing_choice(%{tree: tree, draft: draft}) do
    pins = Map.filter(Draft.objective(draft).pins, fn {key, _} -> not is_nil(tree.nodes[key]["ascendancyId"]) end)

    with true <- map_size(pins) > 0,
         goal = %Objective{ascendancy: draft.ascendancy, pins: pins},
         plan = Plan.new(tree, draft.class, false),
         {:ok, %{asc_choices: [_ | _]} = request} <- Routes.prepare(tree, draft.class, plan, goal, :character),
         {:error, {:unreachable, key}} <- Routes.generate(tree, request, :fresh),
         {:error, {:choice_before, _, _} = reason} <- prerequisite(tree, request, key) do
      reason
    else
      _ -> nil
    end
  end

  defp prerequisite(tree, plan, goal, key) do
    case Routes.prepare(tree, plan["class"], plan, goal, :character) do
      {:ok, request} -> prerequisite(tree, request, key)
      _ -> {:error, {:unreachable, key}}
    end
  end

  defp prerequisite(tree, request, key) do
    with true <- key in request.asc,
         {:ok, path} <- Routes.review_path(tree, request, %{}, key),
         needed when is_binary(needed) <- Enum.find(request.asc_choices, &(&1 in path)) do
      {:error, {:choice_before, tree.nodes[needed]["name"], tree.nodes[key]["name"]}}
    else
      _ -> {:error, {:unreachable, key}}
    end
  end

  defp empty_start?(goal) do
    goal.level == 1 and goal.campaign == 0 and map_size(goal.pins) == 0 and
      (goal.ascendancy == nil or goal.ascendancy_points == 0)
  end

  defp first_working(items, check) do
    Enum.reduce_while(items, {:error, :no_route}, fn item, _ ->
      case check.(item) do
        {:ok, _} = success ->
          {:halt, success}

        {:error, _} = error when is_map_key(item, :enabler) ->
          {:cont, error}

        {:error, _} = error
        when is_map_key(item, :discovery) and (is_map_key(item, :fallback) or item.transfers != []) ->
          {:cont, error}

        {:error, reason} = error when reason in [:equipment, :hands, :weapon] ->
          {:cont, error}

        # A different owned weapon can supply a missing hit type.
        {:error, :source} = error when map_size(item.copies) > 0 ->
          {:cont, error}

        {:error, :no_spirit} = error when is_map_key(item, :grant) ->
          {:cont, error}

        {:error, {:skill_level, _, _}} = error when is_map_key(item, :sequence) or is_map_key(item, :grant) ->
          {:cont, error}

        {:error, {:blocked, _}} = error when is_map_key(item, :sequence) or map_size(item.copies) > 0 ->
          {:cont, error}

        error ->
          {:halt, error}
      end
    end)
  end

  defp template(ctx, setup, equipment) do
    d = ctx.draft
    dir = setup.direction

    Plan.new(ctx.tree, d.class, false)
    |> Map.merge(%{
      "name" => build_name(ctx, dir),
      "ascendancy" => dir.branch,
      "gear" => equipment.targets,
      "gear_revision" => d.gear_revision
    })
    |> player_skills(setup.skills, d.gem_revision)
  end

  # Keep the action and variant in the default name, even if the full
  # description is too long for the library.
  defp build_name(ctx, %{title: title} = dir) do
    class = ctx.draft.class
    suffix = if String.contains?(title, " · Weapon swap"), do: " · Swap", else: ""

    compact =
      title
      |> String.replace(" · Weapon swap", "")
      |> String.replace(~r/ \(Set II?\)/u, "")
      |> String.replace(" · Detonate a ", " · ")

    [main | parts] = String.split(compact, " · ")

    # An Ascendancy can follow the item in the title. Keeping only the
    # last part would give every unique on that branch the same name.
    items = Enum.uniq(Discovery.items(dir) ++ EquipmentPlans.ids(dir))
    names = Enum.map(items, &ctx.picker.items[&1].summary.name)
    variant = if names == [], do: Enum.take(parts, 1), else: [Enum.join(names, " + ")]
    details = Enum.uniq(variant ++ (Enum.take(parts, -1) -- names))
    name = fn action, keep -> Enum.join([action | keep], " · ") <> suffix end

    payoff =
      case String.split(main, " → ") do
        [_, last] -> last
        [start, _ | _] = chain -> start <> " … " <> List.last(chain)
        [_] -> main
      end

    # Avoid cutting off the final item when three uniques contribute.
    # If even the short list is too long, retain both ends of the title.
    list = if names != [], do: Enum.join([payoff | names], ", ") <> suffix
    points = String.codepoints(compact)
    start = points |> Enum.take(29) |> Enum.join() |> String.trim_trailing()
    ending = points |> Enum.take(String.length(suffix) - 30) |> Enum.join() |> String.trim_leading()

    Enum.find(
      [
        class <> " · " <> title,
        title,
        compact <> suffix,
        name.(main, details),
        name.(main, variant),
        name.(payoff, details),
        name.(payoff, variant),
        list,
        start <> "…" <> ending <> suffix
      ],
      class <> " build",
      &Plan.valid_name?/1
    )
  end

  defp player_skills(plan, [], _), do: plan
  defp player_skills(plan, rows, revision), do: Map.merge(plan, %{"skills" => rows, "gem_revision" => revision})

  defp verify(ctx, setup, equipment, plan) do
    %{tree: tree, draft: draft} = ctx
    goal = setup.goal
    ws = Loadout.workspace(ctx, plan, equipment)

    with {:ok, _} <- Plan.validate(tree, plan),
         {:ok, budget} <- allocation(tree, goal, plan),
         :ok <- valid_targets(draft, plan),
         :ok <- Progression.check(setup.skills, ctx.gems, draft.level),
         {:ok, first} <- measure(ctx, setup, ws, "1"),
         {:ok, proof} <- prove(setup.direction.mechanic, tree, first.input, first.report),
         {:ok, transfer} <- CompanionArms.verify(ctx, setup, first, equipment),
         {:ok, encounter} <- forecast(ctx, setup, first, equipment),
         {:ok, instructions, gear, swap, encounter} <- finish(ctx, setup, first, ws, encounter),
         :ok <- verify_encounter(ctx, setup, first, equipment, encounter),
         branches = Swaps.branches(Granted.confirm(first.branches, encounter), swap, ctx),
         {:ok, benefits} <- Enablers.verify(Map.put(setup, :budget, budget), first.input, branches, first.report),
         :ok <- Granted.check_focus(draft, branches),
         warnings = Enum.uniq(first.warnings ++ ((swap && swap.warnings) || [])),
         sequence = first.sequence,
         plan = %{plan | "gear" => gear},
         details = CompanionArms.notes(transfer) ++ benefits,
         plan = Map.put(plan, "notes", notes(setup, proof, details ++ warnings, sequence, branches, instructions)),
         {:ok, _} <- Plan.validate(tree, plan) do
      {:ok,
       %__MODULE__{
         draft: draft,
         inventory_version: Draft.version(draft, ctx.inventory),
         direction: setup.direction,
         instructions: instructions,
         goal: goal,
         plan: plan,
         payments: first.payments ++ ((swap && swap.payments) || []),
         warnings: warnings,
         equipment: equipment,
         budget: budget,
         proof: proof,
         companion_damage: transfer,
         reservation: first.reservation,
         sequence: sequence,
         branches: branches,
         encounter: encounter,
         swap: swap,
         squire: setup.squire,
         optional: draft.availability.mode == :ssf and equipment.drops != []
       }}
    end
  end

  defp forecast(_, %{direction: %{swap: _}}, _, _), do: {:ok, nil}

  defp forecast(ctx, setup, first, equipment) do
    encounter =
      Interactions.project(first.input, first.report, setup.skills, ctx.gems,
        scenario: ctx.draft.scenario,
        params: Draft.resources(ctx.draft),
        fight: fight(ctx.draft, setup.direction, first.sequence, equipment, "1"),
        squire: setup.squire && setup.squire.attack
      )

    with :ok <- Discovery.verify(setup, first.report, encounter, first.input) do
      {:ok, encounter}
    end
  end

  # With Spirit on Auto, the allowance controls optional suggestions.
  # Preserve the visible shortfall on required skills, but prove that
  # meeting it would actually pay for the required actions. An explicit
  # limit and every other resource stay fixed.
  defp verify_encounter(
         %{draft: %{spirit: nil}} = ctx,
         setup,
         first,
         equipment,
         %{fight: %{metric: metric, normal: %{count: 0}, reservation: %{missing: missing, spent: spent}}} = preview
       )
       when metric in [:attack, :rotation, :follow_up, :glory, :projectiles] and not is_map_key(setup.direction, :swap) and
              missing > 0 and
              spent <= 9999 do
    with {:error, _} <- verify_effect(setup.direction, preview) do
      case forecast(put_in(ctx.draft.spirit, spent), setup, first, equipment) do
        {:ok, %{fight: %{metric: ^metric, normal: %{count: n}}} = funded} when is_integer(n) and n > 0 ->
          verify_effect(setup.direction, funded)

        {:ok, %{fight: %{metric: ^metric}} = failed} ->
          failed_effect(failed)

        _ ->
          failed_effect(preview)
      end
    end
  end

  defp verify_encounter(_, setup, _, _, encounter), do: verify_effect(setup.direction, encounter)

  defp verify_effect(%{copy: _}, %{fight: %{metric: :projectiles, normal: %{via_copies: n}}}) when n > 0, do: :ok
  defp verify_effect(%{copy: _}, encounter), do: failed_effect(encounter)

  defp verify_effect(%{sequence: {:lightning_arrow, id}}, encounter) when id in [:rod, :thunder] do
    case encounter do
      %{fight: %{mechanic: :rod_burst, normal: %{count: n}}} when n > 0 -> :ok
      _ -> failed_effect(encounter)
    end
  end

  defp verify_effect(%{pair: %{event: :gas_cloud}}, %{fight: %{metric: metric, normal: %{count: n}}})
       when metric in [:follow_up, :projectiles] and n > 0, do: :ok

  defp verify_effect(%{pair: %{event: :gas_cloud}}, encounter), do: failed_effect(encounter)

  # Affording the actions separately does not prove they can be paid
  # in sequence. Let composition retry without optional casts or links.
  # Swaps retain a separate preview for testing shorter handoff times.
  defp verify_effect(%{pair: _} = dir, %{fight: %{metric: :follow_up, normal: %{count: 0}}} = encounter)
       when not is_map_key(dir, :swap),
       do: failed_effect(encounter)

  defp verify_effect(_, %{fight: %{metric: :rotation, normal: %{count: 0, stopped: reason}}} = encounter)
       when is_binary(reason),
       do: failed_effect(encounter)

  # A standalone attack must get past its own opener. A companion
  # package can already deal damage while its player attack is blocked.
  # Refit keeps that contribution when testing a cheaper attack.
  defp verify_effect(
         %{mechanic: nil},
         %{fight: %{metric: :attack, mechanic: :direct, normal: %{count: 0, attacks: 0, stopped: reason}}} = encounter
       )
       when is_binary(reason),
       do: failed_effect(encounter)

  # Direct catalogue and granted-skill requests also need an affordable
  # interception. An ordinary attack uses the measured player timeline.
  defp verify_effect(%{chain: :vortex}, %{fight: %{metric: :attack, normal: %{unit: :copy, count: n}}}) when n > 0,
    do: :ok

  defp verify_effect(%{chain: :vortex}, %{fight: %{metric: :projectiles, normal: %{via_copies: n}}}) when n > 0, do: :ok
  defp verify_effect(%{chain: :vortex}, encounter), do: failed_effect(encounter)

  defp verify_effect(%{glory: cycle}, %{fight: %{metric: :glory, normal: run}} = encounter) do
    charge =
      case cycle.charge do
        nil -> true
        %{event: :frenzy_strikes} -> run[:frenzy] != nil and run.frenzy.strikes > 0
        %{event: :frenzy_disks} -> run[:frenzy] != nil and run.charge_extension_ms > 0
      end

    if run.count > 0 and charge and (is_nil(cycle.storm) or run.bolts > 0) and
         (is_nil(cycle[:pin]) or run.extension_ms > run.charge_extension_ms) do
      :ok
    else
      failed_effect(encounter)
    end
  end

  defp verify_effect(%{glory: _}, _), do: {:error, :source}
  defp verify_effect(_, _), do: :ok

  defp failed_effect(%{fight: %{normal: %{count: 0, stopped: reason}}}) when is_binary(reason),
    do: {:error, {:blocked, reason}}

  defp failed_effect(_), do: {:error, :source}

  defp finish(ctx, %{direction: %{swap: _}} = setup, first, ws, _) do
    Swaps.verify(ctx, setup, first, ws, fn -> measure(ctx, setup, ws, "2") end)
  end

  defp finish(_, _, _, %{plan: %{"sets" => _}}, _), do: {:error, :specialization}

  defp finish(ctx, setup, first, ws, encounter) do
    with {:ok, instructions} <- Partnerships.verify(setup.direction, encounter) do
      gear = Loadout.adjust(ws.plan["gear"], first.input, first.report, ctx.picker)
      {:ok, instructions, gear, nil, encounter}
    end
  end

  defp measure(ctx, setup, ws, set) do
    rows = Links.active(setup.skills, set)
    active = %{setup | skills: rows}

    with {:ok, input} <- Calculations.prepare_saved(ws, :current, set),
         report = Calculations.evaluate(input),
         :ok <- Loadout.usable(ws, input, report),
         :ok <- Granted.verify(active, input, report),
         :ok <- main_spell(input, report.totals, ctx.draft),
         linked = Links.cost(rows, ctx.gems, input, report.totals),
         {:ok, skill_warnings} <- Loadout.skill_constraints(ctx.gems, rows, report, linked),
         cost = Links.before_placement(linked, rows, ctx.gems, input),
         :ok <- poison_weapon(input, report, rows, active.effects),
         :ok <- support_links(report.totals, rows),
         :ok <- Composition.check(ctx, active, cost, report.totals),
         :ok <- Resources.check_skills(input, report, rows, ctx.gems, active.grants),
         {:ok, director} <- EquipmentPlans.verify(active, input, report, ctx.gems, ctx.draft),
         active = Map.put(active, :totem_director, director),
         {:ok, additional} <- prove(active.additional, ctx.tree, input, report),
         {:ok, primary} <- Sequences.verify(ctx, active, input, report, cost),
         {:ok, sequence} <- Yap.Explore.CharacterPlan.Chains.combine(ctx, active, input, report, cost, primary),
         {:ok, dependencies} <- Sequences.dependencies(ctx, active, input, report, cost, sequence),
         {:ok, payments} <- Resources.life_payments(input, report, rows, ctx.gems, active.grants) do
      warnings =
        payments ++ dependencies ++ skill_warnings ++ restrictions(rows, input, report.totals, additional, sequence)

      {:ok,
       %{
         rows: rows,
         input: input,
         report: report,
         reservation: cost,
         payments: payments,
         warnings: warnings,
         sequence: sequence,
         branches: Effects.allocated(ctx.tree, input, ctx.draft.scenario)
       }}
    end
  end

  # An optional Ascendancy branch can also introduce Lethal Venom
  # after the links were fitted. Check the actual allocation on save.
  defp support_links(totals, rows) do
    conflicts = Support.conflicts(totals)

    if Enum.any?(conflicts, fn key -> Enum.any?(rows, &(key in &1["supports"])) end) do
      {:error, :skills}
    else
      :ok
    end
  end

  # A poison opener can have a weapon target without known rolls. A
  # measured hand that cannot poison must give way to a different copy.
  defp poison_weapon(%{skills: [first | _]} = input, report, [%{"id" => id} | _], effects)
       when id in ~w(SkillGemViperStrike SkillGemPoisonBurstArrow) do
    checked = Checks.linked_skill(input, first, hd(report.skills))

    blocked =
      case id do
        "SkillGemViperStrike" ->
          hands = Hit.poison_hands(input, report, checked)
          hands != [] and Enum.all?(hands, &(&1 == :ineligible))

        "SkillGemPoisonBurstArrow" ->
          # Only the presence check can use a planned gain. EquipmentPlans
          # verifies the source and rejects incompatible links on this set.
          possible = Map.merge(report.totals, Map.take(effects, [:planned_gain]))
          damage = SkillHit.fitted(input, first, checked.stats, possible)

          not Enum.any?(damage, &(&1 in ["physical", "chaos"])) and
            not (damage != [] and report.totals[:all_hit_damage] == 1)
      end

    if blocked do
      {:error, {:blocked, "The weapon cannot supply poison damage for #{first.name}. Try physical or chaos damage."}}
    else
      :ok
    end
  end

  defp poison_weapon(_, _, _, _), do: :ok

  defp main_spell(%{skills: [first | _]} = input, totals, draft) do
    automatic = Directions.automatic?(draft) and Path.basename(first.id) not in draft.skills

    case SkillRole.blocked_spell(input, first, totals) do
      :converted ->
        Directions.conversion_conflict(first.name)

      :elemental when automatic ->
        {:error, {:blocked, "Your weapon prevents #{first.name}’s base elemental damage."}}

      _ ->
        :ok
    end
  end

  defp main_spell(_, _, _), do: :ok

  defp restrictions(skills, input, totals, additional, sequence) do
    main = input.equipment.items["main" <> input.weapon_set]

    flags =
      for {flag, note} <- [
            hollow_palm: "Leave both hands empty to use Hollow Palm Technique.",
            normal_body_only: "Smith’s Masterwork requires normal body armour without affixes.",
            no_item_spirit: "This tree cannot gain Spirit from equipment.",
            no_spirit: "This setup removes Spirit."
          ],
          Map.get(totals, flag, 0) > 0,
          do: note

    companions =
      if additional do
        "Companions enabled by #{Enum.join(additional.names, ", ")}. Check the Spirit needed for each type."
      end

    mount = if Enum.any?(skills, &(&1["id"] == "SkillGemRhoaMount")), do: riding(main, input)

    pact =
      if Enum.any?(skills, fn row ->
           Enum.any?(row["supports"], &(&1 in ~w(SupportGemMinionPact SupportGemMinionPactTwo)))
         end) do
        "Minion Pact only boosts damage if a nearby minion has enough Life to pay the full cost."
      end

    Enum.reject([companions, mount, pact | flags], &is_nil/1) ++ elemental_warnings(input, totals, sequence)
  end

  # Wielding a spear lets you mount, but a melee strike still needs you
  # to dismount. Check the player's action, never the Squire's weapon.
  defp riding(%{type: type}, input) when type in ~w(Spear Bow) do
    on_foot =
      for row <- input.skills,
          active = Style.primary(input.scaling[row.id]["effects"]),
          active["is_manually_casted"] == true,
          types = active["types"],
          "Attack" in types and not Style.mounted?(types),
          do: row.name

    if on_foot != [] do
      "Dismount before using #{Enum.join(on_foot, " or ")}. Your Rhoa can fight alongside you on foot."
    end
  end

  defp riding(_, _), do: "Your Rhoa fights unmounted. Riding requires a bow or spear."

  defp elemental_warnings(input, %{no_elemental_damage: n} = totals, _) when n > 0 do
    notes =
      for skill <- input.skills,
          source = SkillRole.elemental_spell(input.scaling, skill.id, totals) do
        case source do
          :converted ->
            "Your weapon prevents elemental damage. Blackflame Covenant converts #{skill.name}’s fire damage to chaos."

          :elemental ->
            "Your weapon prevents #{skill.name}’s base elemental damage. Check for a non-elemental damage source."
        end
      end

    case notes do
      [] -> ["Your weapon prevents elemental damage. Check any skills that convert damage to an element."]
      _ -> Enum.uniq(notes)
    end
  end

  defp elemental_warnings(input, %{fire_spell_chaos: n} = totals, sequence) when n > 0 do
    for skill <- input.skills,
        SkillRole.elemental_spell(input.scaling, skill.id, totals) == :converted,
        not (match?(%{topic: :volcano}, sequence) and Path.basename(skill.id) == "SkillGemVolcano") do
      if SkillRole.blocked_spell(input, skill, totals) == :converted do
        "Avatar of Fire prevents #{skill.name}’s converted chaos damage."
      else
        "Blackflame Covenant converts #{skill.name}’s fire damage to chaos."
      end
    end
  end

  defp elemental_warnings(_, _, _), do: []

  defp allocation(tree, goal, plan) do
    nodes = plan["allocated"]
    limited = %{tree | limits: Objective.allowance(tree, goal)}
    budget = Allocation.budget(limited, nodes)

    missing =
      Enum.any?(goal.pins, fn {key, choice} ->
        not is_map_key(nodes, key) or (choice != true and nodes[key] != choice)
      end)

    cond do
      goal.ascendancy != plan["ascendancy"] or missing ->
        {:error, :conflict}

      Enum.any?(goal.excluded, &is_map_key(nodes, &1)) ->
        {:error, :conflict}

      budget.passive > budget.limit or budget.ascendancy > budget.ascendancy_limit ->
        {:error, :allowance}

      is_map(plan["sets"]) and not Allocation.valid?(limited, tree.classes[plan["class"]], plan) ->
        {:error, :allowance}

      Enum.any?(Map.values(plan["sets"] || %{}), fn branch -> Enum.any?(goal.excluded, &is_map_key(branch, &1)) end) ->
        {:error, :conflict}

      true ->
        {:ok, budget}
    end
  end

  defp valid_targets(draft, plan) do
    excluded = draft.availability.excluded

    forbidden =
      Enum.any?(plan["gear"], fn {_, target} ->
        target["item"] in excluded or target["interim"]["item"] in excluded
      end)

    if forbidden, do: {:error, :excluded_item}, else: :ok
  end

  defp prove(nil, _, _, _), do: {:ok, nil}

  defp prove(key, tree, input, report) do
    result = Mechanics.evaluate(key, Sources.load(tree, input), input, report)

    if Mechanics.permits?(result) do
      {:ok, Map.take(result, [:status, :names, :notes, :resources, :active])}
    else
      {:error, {:mechanic, key, result.blockers}}
    end
  end

  defp notes(setup, proof, warnings, sequence, branches, instructions) do
    direction = setup.direction
    ally = if setup.squire, do: Squire.note(setup.squire)

    reasons =
      for branch <- branches, branch.reason do
        status = if branch.verified, do: "", else: "Conditional · "
        "#{branch.name} · #{status}#{branch.reason}"
      end

    caution =
      case direction.mechanic do
        key when key in [:two, :three] ->
          if "SkillGemTameBeast" in direction.skills do
            "Companion type permission is separate from Spirit. Check reservation after capturing the beast."
          else
            "Check that you have enough Spirit for both companion types."
          end

        _ ->
          nil
      end

    label = if direction[:swap], do: "Targets for Sets I and II.", else: "Set I target."
    limits = label <> " Check gem tiers, sockets, reservation and actual item rolls before switching."

    ([direction.play, instructions, ally] ++
       setup.notes ++
       reasons ++
       Sequences.notes(sequence) ++ [caution, limits | warnings ++ ((proof && proof.notes) || [])])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.join("\n\n")
  end

  def save(scope, draft, preview, name, progression \\ nil)

  def save(scope, draft, %__MODULE__{draft: draft, optional: false} = preview, name, progression)
      when is_binary(name) do
    with true <- Plan.valid_name?(name) or {:error, :name},
         {:ok, ctx} <- context(scope, draft) do
      Season.transact(scope, fn ->
        inventory = Draft.inventory(scope, draft, lock: true)
        ctx = with_inventory(ctx, inventory)

        with true <- preview.inventory_version == Draft.version(draft, inventory) or {:error, :stale},
             {:ok, checked} <- recheck(ctx, preview),
             {:ok, checked} <- add_progression(ctx, checked, progression),
             {:ok, id} <- persist(scope, ctx, checked, String.trim(name)) do
          {:ok, id}
        end
      end)
      |> Season.notify(scope)
    end
  end

  def save(_, _, %__MODULE__{optional: true}, _, _), do: {:error, :drop_only}
  def save(_, _, _, _, _), do: {:error, :stale}

  defp add_progression(_, preview, nil), do: {:ok, preview}

  defp add_progression(ctx, preview, {%Leveling{at: :current} = proposal, choices}) do
    ws = Loadout.workspace(ctx, preview.plan, preview.equipment)
    ws = %{ws | version: elem(preview.inventory_version, 1)}

    with :ok <- Leveling.confirm(ws, proposal, preview.goal, Composition.progression(preview)),
         {:ok, plan, _} <- Leveling.insert(preview.plan, proposal, choices, 0) do
      {:ok, %{preview | plan: plan}}
    end
  end

  defp add_progression(_, _, _), do: {:error, :invalid}

  defp recheck(ctx, preview) do
    dir = Composition.proposal(preview.direction)

    base = Composition.base(dir)

    with true <- Enum.any?(Directions.candidates(ctx), &(base in Directions.variants(ctx, &1))),
         true <- Map.delete(dir, :refit) in Composition.variants(ctx, base),
         {:ok, setup} <- Directions.setup(ctx, dir),
         {:ok, options} <- Loadout.options(ctx, setup),
         true <- preview.equipment in options,
         {:ok, setup} <- Directions.equip(ctx, setup, preview.equipment),
         snapshot = Map.take(preview.plan, ~w(id allocated sets)),
         plan = Map.merge(template(ctx, setup, preview.equipment), snapshot),
         {:ok, ^preview} <- verify(ctx, setup, preview.equipment, plan) do
      {:ok, preview}
    else
      _ -> {:error, :stale}
    end
  end

  defp persist(scope, ctx, checked, name) do
    plan = Map.put(checked.plan, "name", name)
    id = plan["id"]
    inventory = ctx.inventory
    actual = %{"slots" => checked.equipment.copies, "level" => ctx.draft.level, "sequence" => 1}
    actual = if checked.squire, do: Map.put(actual, "squire_skill", checked.squire.attack), else: actual
    loadouts = Map.put(inventory.loadouts, id, actual)
    ws = %Explore{plan: plan, level: ctx.draft.level}

    goal = editable_goal(ctx.draft, checked.goal)

    with {:ok, data} <- Goals.change(ws, ctx.tree, plan, {:edit, goal, :targets}),
         data = Availability.store(data, ctx.draft.gear_revision, ctx.draft.availability),
         {:ok, 1} <- Builds.save(scope, plan),
         {:ok, _} <- Goals.store(scope, %{plan | "sequence" => 1}, %Goals{}, data),
         {:ok, _} <- Collection.store(scope, %{inventory | loadouts: loadouts}) do
      {:ok, id}
    end
  end

  # Keep a complete set of targets. If the generated prerequisites
  # would overflow the editor, they stay allocated in the saved build.
  # A player's explicit choices always take precedence.
  defp editable_goal(draft, goal) do
    limit = Objective.limits().pins
    pins = Enum.find([goal.pins, Draft.objective(draft).pins, draft.pins], &(map_size(&1) <= limit))
    %{goal | pins: pins}
  end
end
