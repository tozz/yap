defmodule Yap.Explore.Leveling.Kit do
  @moduledoc """
  Fit a self-contained loadout on the stage's own purchases, without
  borrowing a single roll, grant or weapon from the destination or stash.
  """
  alias Yap.{Calculations, Explore}
  alias Yap.Calculations.Chains.{Orbit, Validation}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.Support
  alias Yap.Calculations.Synergies.Links
  alias Yap.Explore.CharacterPlan.{Composition, Draft, Loadout, Partnerships}
  alias Yap.Explore.Leveling.Sockets
  alias Yap.Explore.{SkillConditions, Trial}

  def build(ctx, state, stage) do
    ctx = put_in(ctx.draft.level, stage.level)
    ctx = %{ctx | grants: Enum.filter(ctx.grants, &is_map_key(state["allocated"], &1.key))}
    goal = %{ctx.goal | pins: state["allocated"], ascendancy: state["ascendancy"]}
    effects = Draft.effects(ctx, goal)
    candidates = Composition.stage(ctx, state, Sockets.candidates(ctx, state, stage), effects)

    candidates =
      case Support.conflicts(effects) do
        [] -> candidates
        keys -> Enum.map(candidates, fn row -> Map.update!(row, "supports", &(&1 -- keys)) end)
      end

    rows = Sockets.plan(ctx, state, candidates, stage, effects)
    base = %{snapshot: state, sets: [], companions: 0, cautions: []}

    result =
      case fit(ctx, state, rows) do
        nil ->
          # A new support can cost an early skill its trigger or its
          # first payment. Retry the stage's required groups before
          # dropping an action from this milestone.
          fallback = Sockets.fallback(ctx, state, candidates, stage, effects)
          kept = if ctx.planning && rows != fallback, do: fit(ctx, state, fallback)
          working = kept || reduce(ctx, state, fallback, stage.links, base)
          relink(ctx, state, working, stage, effects)

        kit ->
          kit
      end

    snapshot = result.snapshot
    gear = Map.merge(snapshot["gear"] || %{}, inherited(ctx, state))
    snapshot = if gear == %{}, do: snapshot, else: Map.put(snapshot, "gear", gear)
    %{result | snapshot: Trial.remove_excluded(snapshot, ctx.draft.availability.excluded)}
  end

  defp relink(%{planning: nil}, _, kit, _, _), do: kit

  defp relink(ctx, state, kit, stage, effects) do
    # Removing a locked companion or a setup that cannot fire yet
    # changes the support pool. Solve the surviving bar from scratch.
    # A missing partner must not empty every socket on the main attack.
    core = kit.snapshot["skills"] || []
    linked = Sockets.plan(ctx, state, core, stage, effects)

    if linked == core do
      kit
    else
      fit(ctx, state, linked) || relink_rows(ctx, state, linked, kit)
    end
  end

  # A payment or trigger can still block one row. Retain all other
  # actions and their mandatory supports during each retry.
  defp relink_rows(ctx, state, linked, kit) do
    Enum.reduce(Enum.with_index(linked), kit, fn {row, i}, best ->
      rows = best.snapshot["skills"]
      required = Enum.at(rows, i)["supports"]

      if row["supports"] == required or required -- row["supports"] != [] do
        best
      else
        fit(ctx, state, List.replace_at(rows, i, row)) || best
      end
    end)
  end

  # Preserve authored non-weapon priorities, including an explicit
  # interim type. An abstract target supplies no attributes or effects.
  defp inherited(ctx, state) do
    poison = Enum.any?(ctx.target["skills"] || [], &(&1["id"] == "SkillGemViperStrike"))

    for {slot, target} <- ctx.target["gear"] || %{},
        slot not in ~w(main1 off1 main2 off2 main3 off3),
        %{"item" => "type:" <> _} = generic <- [target["interim"] || target],
        stats = early_stats(generic["stats"], poison),
        stats != [] or generic["stats"] == [],
        into: %{} do
      {slot, %{generic | "stats" => stats}}
    end
    |> then(fn gear ->
      if gear == %{} do
        gear
      else
        ctx |> workspace(state, %{}) |> adjust(gear, ctx.picker)
      end
    end)
  end

  defp early_stats(stats, true), do: stats -- ~w(FireDamage ColdDamage LightningDamage)
  defp early_stats(stats, false), do: stats

  defp adjust(ws, gear, picker) do
    with {:ok, input} <- Calculations.prepare_saved(ws, :current, "1") do
      Loadout.adjust(gear, input, Calculations.evaluate(input), picker)
    else
      _ -> %{}
    end
  end

  # A legal link can block the first hit. Try other candidates from
  # the authored list before giving up a socket on this stage.
  defp reduce(ctx, state, rows, limit, base) do
    Enum.reduce(rows, base, fn row, best ->
      current = best.snapshot["skills"] || []

      Sockets.variants(ctx, state, current, row, limit)
      |> Enum.find_value(best, &fit(ctx, state, &1))
    end)
  end

  defp fit(%{grants: []}, _, []), do: nil

  defp fit(ctx, state, skills) do
    state = if skills == [], do: state, else: Map.put(state, "skills", skills)
    available = if is_map_key(state["allocated"], ctx.tree.choices["manifold"]), do: ~w(1 2 3), else: ~w(1 2)

    sets =
      for set <- available,
          rows = Links.active(skills, set),
          rows != [] or (skills == [] and set == "1"),
          do: equip(ctx, state, rows, set)

    if Enum.all?(sets) do
      gear = Enum.reduce(sets, %{}, fn kit, acc -> Map.merge(kit.gear, acc) end)

      %{
        snapshot: Map.put(state, "gear", gear),
        sets: Enum.map(sets, &Map.drop(&1, [:gear, :warnings])),
        companions: Enum.max(Enum.map(sets, &length(&1.cost.companions)), fn -> 0 end),
        cautions: Enum.uniq(Enum.flat_map(sets, & &1.warnings))
      }
    end
  end

  defp equip(ctx, state, rows, set) do
    pins = Map.merge(state["allocated"], state["sets"][set] || %{})
    goal = %{ctx.goal | pins: pins, ascendancy: state["ascendancy"]}
    effects = Draft.pin_effects(ctx, goal)
    ids = Enum.map(rows, & &1["id"])

    direction =
      cond do
        "SkillGemViperStrike" in ids -> %{mechanic: :stack, sequence: {:viper, :stack}}
        ctx.companions > 0 -> %{mechanic: :two}
        true -> %{mechanic: nil}
      end

    setup = %{
      goal: goal,
      skills: rows,
      grants: ctx.grants,
      effects: effects,
      direction: direction,
      key_items: MapSet.new()
    }

    # A grant can be used on a different set. Keep a working attack
    # here if this weapon cannot also carry the granted skill.
    choices = if ctx.grants != [] and rows != [], do: [setup, %{setup | grants: []}], else: [setup]

    Enum.find_value(choices, fn choice ->
      case Loadout.options(ctx, choice) do
        {:ok, options} -> Enum.find_value(options, &check(ctx, state, set, rows, &1))
        _ -> nil
      end
    end)
  end

  defp check(ctx, state, set, rows, option) do
    ws = workspace(ctx, state, remap(option.ids, set))

    with {:ok, input} <- Calculations.prepare_saved(ws, :current, set),
         report = Calculations.evaluate(input),
         :ok <- Loadout.usable(ws, input, report),
         ^rows <- Composition.stage(ctx, state, rows, report.totals),
         combat = Context.build(input, report, rows, ctx.gems, []),
         {:ok, warnings} <- Loadout.skill_constraints(ctx.gems, rows, report, combat.cost),
         partners = Partnerships.dependencies(combat, Enum.map(rows, & &1["id"]), %{}),
         false <- Keyword.has_key?(partners, :blocked),
         %{blocks: []} = gates <- SkillConditions.check(combat, rows),
         true <- supplied?(rows, gates),
         true <- gates.combo == [] or not is_nil(gates.strike),
         true <- rows == [] or Enum.any?(rows, &is_nil(SkillConditions.condition(ctx.gems[&1["id"]]))),
         orbit = Enum.any?(rows, &(&1["id"] == Orbit.consumer())),
         {:ok, source} <- impale(orbit, combat),
         true <-
           Enum.all?(combat.skills, fn {_, skill} ->
             Validation.skill(combat, skill) == :ok and is_nil(Validation.hit_blocker(combat, skill))
           end) do
      gear = Loadout.adjust(option.targets, input, report, ctx.picker)

      %{
        id: set,
        gear: remap(gear, set),
        cost: combat.cost,
        orbit: orbit,
        impale: source,
        lethal: report.poison.repeat_blocked,
        warnings: warnings ++ gates.warnings ++ gates.instructions ++ Keyword.get_values(partners, :note),
        combo: gates.combo,
        strike: gates.strike,
        grants: for(grant <- ctx.grants, is_map_key(combat.sources, grant.effect), do: grant.effect),
        decay: Validation.source(:decay, combat) |> match_decay(combat, rows)
      }
    else
      _ -> nil
    end
  end

  # A destination can rely on a unique for its charges. A milestone
  # using an ordinary sword must still prove its own resource source.
  defp supplied?(rows, gates) do
    conditional = ~w(SkillGemSandblast SkillGemShockAndAwe SkillGemEviscerate)
    Enum.all?(rows, &(&1["id"] not in conditional or &1["id"] in gates.supplied))
  end

  defp impale(true, combat), do: Orbit.supply(combat)
  defp impale(false, _), do: {:ok, nil}

  defp match_decay({:ok, _}, combat, rows) do
    Enum.any?(rows, &match?({:ok, _}, Validation.check(:decay, combat, combat, &1["id"])))
  end

  defp match_decay(_, _, _), do: false

  defp workspace(ctx, state, ids) do
    plan = Map.merge(state, %{"class" => ctx.class, "revision" => ctx.tree.revision})
    plan = if state["skills"], do: Map.put(plan, "gem_revision", ctx.draft.gem_revision), else: plan

    %Explore{
      plan: plan,
      revision: ctx.draft.gear_revision,
      availability: ctx.draft.availability,
      level: ctx.draft.level,
      slots: Map.new(ids, fn {slot, _} -> {slot, slot} end),
      items: Map.new(ids, fn {slot, id} -> {slot, %{"item" => id, "rolls" => %{}}} end)
    }
  end

  defp remap(items, set) do
    Map.new(items, fn
      {"main1", target} -> {"main" <> set, target}
      {"off1", target} -> {"off" <> set, target}
      other -> other
    end)
  end
end
