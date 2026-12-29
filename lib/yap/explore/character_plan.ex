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
  alias Yap.Calculations.Mechanics.Sources
  alias Yap.Calculations.Synergies.Links
  alias Yap.Explore.{Availability, Collection, Goals, Leveling, Routing}
  alias Yap.Explore.CharacterPlan.{Directions, Discovery, Draft, Granted, Loadout, Search, Sequences, Style}

  @derive {Inspect, only: [:budget]}
  defstruct [
    :draft,
    :inventory_version,
    :direction,
    :goal,
    :plan,
    :equipment,
    :budget,
    :proof,
    :sequence,
    :branches,
    :encounter,
    :squire,
    :optional,
    :warnings
  ]

  @doc "Re-evaluate a generated preview without applying it or saving encounter settings."
  def encounter(scope, preview, params) do
    with_preview(scope, preview, &Explore.encounter(scope, &1, :current, "1", params))
  end

  def combat(scope, preview, params) do
    with_preview(scope, preview, fn ws ->
      Yap.Gems.Scaling.with_cache(fn -> Explore.Combat.run(ws, :current, "1", preview, params) end)
    end)
  end

  def progression(scope, %__MODULE__{} = preview) do
    with_preview(scope, preview, fn ws ->
      Routing.exclusive(fn -> Leveling.generate(ws, :current, preview.goal) end)
    end)
  end

  defp with_preview(
         %Yap.Users.Scope{user: %{id: owner}} = scope,
         %__MODULE__{draft: %{owner: owner} = draft} = preview,
         run
       )
       when is_binary(owner) do
    inventory = Draft.preview_inventory(scope, draft)

    if Draft.version(draft, inventory) == preview.inventory_version do
      ws = Loadout.workspace(%{draft: draft, inventory: inventory}, preview.plan, preview.equipment)
      ws = %{ws | squire_skill: preview.squire && preview.squire.attack}
      result = run.(ws)

      if Draft.version(draft, Draft.preview_inventory(scope, draft)) != Draft.version(draft, inventory) do
        {:error, :stale}
      else
        result
      end
    else
      {:error, :stale}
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
      Yap.Gems.Scaling.with_cache(fn -> evaluate(scope, ctx, expected, rounds, publish) end)
    end
  end

  defp evaluate(scope, %{draft: draft} = ctx, expected, rounds, publish) do
    inventory = Draft.preview_inventory(scope, draft)
    version = Draft.version(draft, inventory)

    if expected in [:latest, version] do
      ctx = with_inventory(ctx, inventory)

      result =
        Search.run(ctx, rounds, publish,
          generate: &generate_direction(ctx, &1),
          fallback: &fallback(ctx, &1),
          refine: &refinement(ctx, &1)
        )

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

    with {:ok, setup} <- Directions.setup(ctx, choice.direction),
         false <- empty_start?(setup.goal),
         plan = Map.put(template(ctx, setup, equipment), "id", choice.plan["id"]),
         ws = Loadout.workspace(ctx, plan, equipment),
         {:ok, search} <- Routing.refinement(ws, ctx.tree, setup.goal, choice.plan["allocated"]) do
      verify = fn route -> verify(ctx, setup, equipment, Routing.project(plan, route, :copy)) end
      {:ok, search, verify}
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
      {:ok, Map.merge(ctx, %{sources: sources, grants: Grants.options(ctx)})}
    end
  end

  defp with_inventory(ctx, inventory) do
    owned =
      if ctx.draft.use_owned do
        inventory.items
        |> Enum.filter(fn {_, item} -> (item["required_level"] || 0) <= ctx.draft.level end)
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
      variants -> first_working(variants, &generate_variant(ctx, &1))
    end
  end

  defp generate_variant(ctx, dir) do
    with {:ok, setup} <- Directions.setup(ctx, dir),
         {:ok, options} <- Loadout.options(ctx, setup) do
      # Check a simpler base when a mid-level weapon cannot be equipped.
      first_working(options, fn equipment ->
        plan = template(ctx, setup, equipment)
        ws = Loadout.workspace(ctx, plan, equipment)

        with {:ok, _} <- Plan.validate(ctx.tree, plan) do
          if empty_start?(setup.goal) do
            verify(ctx, setup, equipment, plan)
          else
            with {:ok, results} <- Routing.search(ws, :current, setup.goal, :character, "1", ctx.draft.scenario) do
              first_working(results.routes, fn route ->
                verify(ctx, setup, equipment, Routing.project(plan, route, :copy))
              end)
            else
              {:error, {:unreachable, key}} -> prerequisite(ctx.tree, plan, setup.goal, key)
              error -> error
            end
          end
        end
      end)
    end
  end

  defp prerequisite(tree, plan, goal, key) do
    with {:ok, request} <- Routes.prepare(tree, plan["class"], plan, goal),
         true <- key in request.asc,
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

        {:error, _} = error
        when is_map_key(item, :discovery) and (is_map_key(item, :fallback) or item.transfers != []) ->
          {:cont, error}

        {:error, reason} = error when reason in [:equipment, :hands, :weapon] ->
          {:cont, error}

        {:error, :no_spirit} = error when is_map_key(item, :grant) ->
          {:cont, error}

        {:error, {:skill_level, _, _}} = error when is_map_key(item, :sequence) or is_map_key(item, :grant) ->
          {:cont, error}

        {:error, {:blocked, _}} = error when is_map_key(item, :sequence) or is_map_key(item.copies, "main1") ->
          {:cont, error}

        error ->
          {:halt, error}
      end
    end)
  end

  defp template(ctx, setup, equipment) do
    d = ctx.draft
    dir = setup.direction
    name = "#{d.class} · #{dir.title}"

    Plan.new(ctx.tree, d.class, false)
    |> Map.merge(%{
      "name" => if(Plan.valid_name?(name), do: name, else: d.class <> " build"),
      "ascendancy" => dir.branch,
      "gear" => equipment.targets,
      "gear_revision" => d.gear_revision
    })
    |> player_skills(setup.skills, d.gem_revision)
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
         {:ok, input} <- Calculations.prepare_saved(ws, :current, "1"),
         report = Calculations.evaluate(input),
         :ok <- Loadout.usable(ws, input, report),
         :ok <- Progression.check(setup.skills, ctx.gems, draft.level),
         :ok <- Granted.verify(setup, input, report),
         :ok <- main_spell(input, report.totals, draft),
         cost = Links.cost(setup.skills, ctx.gems, input),
         {:ok, skill_warnings} <- Loadout.skill_constraints(ctx.gems, setup.skills, report, cost),
         :ok <- Resources.check_skills(input, report, setup.skills, ctx.gems),
         {:ok, proof} <- prove(setup.direction.mechanic, tree, input, report),
         {:ok, additional} <- prove(setup.additional, tree, input, report),
         {:ok, sequence} <- Sequences.verify(ctx, setup, input, report, cost),
         {:ok, dependencies} <- Sequences.dependencies(ctx, setup, input, report, cost, sequence),
         warnings = dependencies ++ skill_warnings ++ restrictions(setup.skills, input, report.totals, additional),
         plan = %{plan | "gear" => Loadout.adjust(plan["gear"], input, report, ctx.picker)},
         branches = Effects.allocated(tree, input, draft.scenario),
         :ok <- Granted.check_focus(draft, branches),
         encounter =
           Interactions.project(input, report, setup.skills, ctx.gems,
             scenario: draft.scenario,
             squire: setup.squire && setup.squire.attack
           ),
         :ok <- Discovery.verify(setup, report, encounter, input),
         plan = Map.put(plan, "notes", notes(setup, proof, warnings, sequence, branches)),
         {:ok, _} <- Plan.validate(tree, plan) do
      {:ok,
       %__MODULE__{
         draft: draft,
         inventory_version: Draft.version(draft, ctx.inventory),
         direction: setup.direction,
         goal: goal,
         plan: plan,
         warnings: warnings,
         equipment: equipment,
         budget: budget,
         proof: proof,
         sequence: sequence,
         branches: branches,
         encounter: encounter,
         squire: setup.squire,
         optional: draft.availability.mode == :ssf and equipment.drops != []
       }}
    end
  end

  defp main_spell(%{skills: [first | _]} = input, totals, draft) do
    automatic = draft.style != nil and is_nil(draft.synergy) and Path.basename(first.id) not in draft.skills

    case SkillRole.blocked_spell(input, first, totals) do
      :converted ->
        {:error,
         {:blocked,
          "Blackflame Covenant converts #{first.name}’s fire damage to chaos. Avatar of Fire prevents that damage."}}

      :elemental when automatic ->
        {:error, {:blocked, "Your weapon prevents #{first.name}’s base elemental damage."}}

      _ ->
        :ok
    end
  end

  defp main_spell(_, _, _), do: :ok

  defp restrictions(skills, input, totals, additional) do
    main = input.equipment.items["main1"]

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

    mount =
      if Enum.any?(skills, &(&1["id"] == "SkillGemRhoaMount")) and
           not match?(%{type: type} when type in ~w(Spear Bow), main) do
        "Your Rhoa fights unmounted. Riding requires a bow or spear."
      end

    Enum.reject([companions, mount | flags], &is_nil/1) ++ elemental_warnings(input, totals)
  end

  defp elemental_warnings(input, %{no_elemental_damage: n} = totals) when n > 0 do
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

  defp elemental_warnings(input, %{fire_spell_chaos: n} = totals) when n > 0 do
    for skill <- input.skills,
        SkillRole.elemental_spell(input.scaling, skill.id, totals) == :converted,
        Path.basename(skill.id) != "SkillGemVolcano" do
      if SkillRole.blocked_spell(input, skill, totals) == :converted do
        "Avatar of Fire prevents #{skill.name}’s converted chaos damage."
      else
        "Blackflame Covenant converts #{skill.name}’s fire damage to chaos."
      end
    end
  end

  defp elemental_warnings(_, _), do: []

  defp allocation(tree, goal, plan) do
    nodes = plan["allocated"]
    budget = Allocation.budget(%{tree | limits: Objective.allowance(tree, goal)}, nodes)

    missing =
      Enum.any?(goal.pins, fn {key, choice} ->
        not is_map_key(nodes, key) or (choice != true and nodes[key] != choice)
      end)

    cond do
      goal.ascendancy != plan["ascendancy"] or missing -> {:error, :conflict}
      Enum.any?(goal.excluded, &is_map_key(nodes, &1)) -> {:error, :conflict}
      budget.passive > budget.limit or budget.ascendancy > budget.ascendancy_limit -> {:error, :allowance}
      true -> {:ok, budget}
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

  defp notes(setup, proof, warnings, sequence, branches) do
    direction = setup.direction
    ally = if setup.squire, do: Squire.note(setup.squire)
    reasons = for branch <- branches, branch.reason, do: "#{branch.name} · #{branch.reason}"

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

    limits = "Set I target. Check gem tiers, sockets, reservation and actual item rolls before switching."

    ([direction.play, direction.switch, ally] ++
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

    with :ok <- Leveling.confirm(ws, proposal, preview.goal),
         {:ok, plan, _} <- Leveling.insert(preview.plan, proposal, choices, 0) do
      {:ok, %{preview | plan: plan}}
    end
  end

  defp add_progression(_, _, _), do: {:error, :invalid}

  defp recheck(ctx, preview) do
    dir = preview.direction

    with true <- Enum.any?(Directions.candidates(ctx), &(dir in Directions.variants(ctx, &1))),
         {:ok, setup} <- Directions.setup(ctx, dir),
         {:ok, options} <- Loadout.options(ctx, setup),
         true <- preview.equipment in options,
         %{"id" => id, "allocated" => nodes} <- preview.plan,
         plan = Map.merge(template(ctx, setup, preview.equipment), %{"id" => id, "allocated" => nodes}),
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

    with {:ok, data} <- Goals.change(ws, ctx.tree, plan, {:edit, checked.goal, :targets}),
         data = Availability.store(data, ctx.draft.gear_revision, ctx.draft.availability),
         {:ok, 1} <- Builds.save(scope, plan),
         {:ok, _} <- Goals.store(scope, %{plan | "sequence" => 1}, %Goals{}, data),
         {:ok, _} <- Collection.store(scope, %{inventory | loadouts: loadouts}) do
      {:ok, id}
    end
  end
end
