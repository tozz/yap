defmodule Yap.Explore.CharacterPlan.Composition do
  @moduledoc """
  Compose an existing direction without changing its identity, required
  skills or the player's pins. Each optional action must pass the same
  fitted weapon, resource, interaction and save checks as the main one.
  """
  alias Yap.Calculations.{Fight, SkillRole}
  alias Yap.Explore.CharacterPlan.{Chains, Draft, Enablers, EquipmentPlans, Loadout, Sequences, Utility}

  def base(dir), do: Map.drop(dir, [:composition, :refit])

  def core(ctx, dir) do
    skills =
      case {dir.skills, Enum.sort(ctx.draft.skills)} do
        {[], [_, _ | _] = required} ->
          [lead | _] = SkillRole.outputs(ctx, required)
          [lead | List.delete(required, lead)]

        {planned, required} ->
          Enum.uniq(planned ++ required)
      end

    Sequences.complete(ctx, skills ++ List.wrap(dir[:composition][:director]))
  end

  def effects(ctx, dir) do
    base = ctx.draft |> Draft.objective() |> Enablers.pin(dir)
    flags = EquipmentPlans.effects(ctx, dir, Draft.effects(ctx, %{base | ascendancy: dir.branch}))
    Map.put(flags, :weapon_damage, Loadout.required_damage(ctx))
  end

  def variants(ctx, dir) do
    skills = core(ctx, dir)
    flags = effects(ctx, dir)
    d = ctx.draft

    # A direct catalogue query audits just the supplied skills. An open
    # search starts from class and Ascendancy even without a style filter.
    explicit = d.skills != [] or d.synergy != nil or d.mechanic != nil or d.grant != nil
    compose = not (is_nil(d.style) and explicit)
    action = if compose, do: Chains.complement(ctx, dir, skills, flags)

    trials =
      for grant <- Enum.uniq([action, nil]),
          extra = if(compose, do: Utility.suggest(ctx, dir, skills, grant, flags), else: []),
          {keys, minimal} <- [
            {extra, false},
            {Enum.filter(extra, &(ctx.gems[&1]["kind"] == "skill")), false},
            {Enum.filter(extra, &(ctx.gems[&1]["kind"] == "spirit")), false},
            {[], false},
            {[], true}
          ],
          trial <- trials(dir, keys, grant, minimal, d.support_limit),
          uniq: true,
          do: trial

    # Try a spare directing attack only if none of the original
    # combinations could be fitted. Never displace a required action.
    case Sequences.fallback_director(ctx, skills) do
      nil ->
        trials

      key ->
        spare =
          for minimal <- [false, true] do
            Map.put(dir, :composition, %{grant: nil, extra: [], minimal: minimal, director: key})
          end

        trials ++ spare
    end
  end

  defp trials(dir, keys, grant, minimal, limit) do
    plan = %{grant: grant, extra: keys, minimal: minimal}

    base =
      if is_nil(grant) and keys == [] and not minimal do
        dir
      else
        Map.put(dir, :composition, plan)
      end

    # A costly rotation can leave no time for the skill it funds.
    # Reduce only repeated actions, preserving the spender's links.
    if not minimal and is_map_key(dir, :glory) do
      repeated = [dir.glory.builder | List.wrap(dir.glory[:charge][:skill])]

      lighter =
        for n <- (limit - 1)..0//-1 do
          choice = Map.put(plan, :limits, Map.new(repeated, &{&1, n}))
          Map.put(dir, :composition, choice)
        end

      [base | lighter]
    else
      [base]
    end
  end

  # The same base can have several owned copies with different damage.
  # Keep the original trial so rechecking the preview can reconstruct
  # its equipment options before selecting the fitted actions again.
  def proposal(%{composition: trial} = dir), do: %{dir | composition: Map.delete(trial, :equipped)}
  def proposal(dir), do: dir

  def equip(ctx, %{composition: %{extra: [_ | _] = keys, grant: grant}} = dir, effects) do
    available = Utility.suggest(ctx, dir, core(ctx, dir), grant, effects)

    kinds = Enum.map(keys, &ctx.gems[&1]["kind"])
    fitted = Enum.filter(available, &(ctx.gems[&1]["kind"] in kinds))

    if fitted == keys, do: dir, else: put_in(dir.composition[:equipped], fitted)
  end

  def equip(_, dir, _), do: dir

  def extra(%{composition: %{equipped: skills}}), do: skills
  def extra(%{composition: %{extra: skills}}), do: skills
  def extra(_), do: []

  # Carry only the intent of the final setup to the earlier checkpoints.
  # Their weapons, optional actions and available grants are checked anew.
  def progression(%{direction: dir, draft: d}) do
    intent = Map.take(dir, [:weights, :swap, :mechanic, :sequence, :fortune, :sockets, :pair])

    d
    |> Map.take([:support_limit, :scenario, :ascendancy, :weights])
    |> Map.merge(%{extra: extra(dir), direction: intent})
  end

  def stage(%{planning: nil}, _, rows, _), do: rows
  def stage(%{planning: %{extra: []}}, _, rows, _), do: rows

  def stage(%{planning: plan} = ctx, state, rows, effects) do
    ctx = put_in(ctx.draft.scenario, plan.scenario)
    keys = Enum.map(rows, & &1["id"]) -- plan.extra
    grant = if ctx.dreamer and is_map_key(state["allocated"], "34817"), do: %{kind: :decay}
    available = Utility.suggest(ctx, plan.direction, keys, grant, effects)
    Enum.filter(rows, &(&1["id"] in keys or &1["id"] in available))
  end

  def check(ctx, setup, cost, totals) do
    more = extra(setup.direction)
    buff = Enum.any?(more, &(ctx.gems[&1]["kind"] == "spirit"))

    cond do
      more == [] ->
        :ok

      buff and (cost.unknown != [] or cost.base > Utility.budget(ctx.draft)) ->
        {:error, :reservation}

      true ->
        dir = setup.direction
        flags = Map.merge(setup.effects, totals)
        allowed = Utility.suggest(ctx, dir, core(ctx, dir), dir[:composition][:grant], flags)
        if Enum.all?(more, &(&1 in allowed)), do: :ok, else: {:error, :skills}
    end
  end

  def notes(dir, gems) do
    for id <- extra(dir) do
      {_, reason} = Utility.describe(id)
      "#{gems[id]["name"]} · #{reason}"
    end
  end

  def pin(goal, %{composition: %{grant: %{provider: key}}}), do: %{goal | pins: Map.put_new(goal.pins, key, true)}
  def pin(goal, _), do: goal

  def minimal?(direction), do: direction[:composition][:minimal] == true

  # A usable attack must survive the loss of optional links or an
  # incompatible secondary grant. Never relax a requested input.
  def fit(ctx, dir, generate) do
    variants(ctx, dir)
    |> Enum.reduce_while({:error, :no_route}, fn trial, previous ->
      limited = is_map(trial[:composition][:limits])

      cond do
        match?({:retry, _, _}, previous) and not limited -> {:halt, previous}
        (minimal?(trial) or limited) and not retry_links?(previous) -> {:cont, previous}
        true -> select(previous, generate.(ctx, trial))
      end
    end)
    |> case do
      {:retry, _, best} -> {:ok, best}
      result -> result
    end
  end

  # Compare every shorter link with the same original bar. An intermediate
  # attempt that happens to end on a paid action cannot invalidate an
  # earlier, longer-lasting cast on the next attempt.
  defp select({:retry, baseline, best} = previous, {:ok, next}) do
    before = best.encounter.fight.normal
    candidate = next.encounter.fight.normal

    if candidate.first_ms < before.first_ms and Fight.preserves?(baseline.encounter, next.encounter) do
      select(baseline, {:ok, next})
    else
      {:cont, previous}
    end
  end

  defp select({:retry, _, _} = previous, {:error, _}), do: {:cont, previous}

  # A single late tick is technically possible. When recovery cut the
  # first activation short, see if the same skills can run long enough
  # for a full disc. This does not assign a damage value to a support.
  defp select(previous, {:ok, %{encounter: %{fight: %{metric: :glory, normal: run}}} = choice} = success) do
    if run.sandblast && run.waits > 0 && run.uptime_ms < run.sandblast.duration do
      baseline = if is_map(previous), do: previous, else: choice
      {:cont, {:retry, baseline, choice}}
    else
      {:halt, success}
    end
  end

  defp select(_, {:ok, _} = success), do: {:halt, success}
  defp select(_, {:error, _} = error), do: {:cont, error}

  defp retry_links?({:retry, _, _}), do: true
  defp retry_links?({:error, {:blocked, _}}), do: true
  defp retry_links?({:error, reason}), do: reason in [:skills, :source, :no_spirit, :skill_data]
end
