defmodule Yap.Calculations.Interactions do
  @moduledoc """
  Short encounter projections for a verified equipment set. These are
  conditional examples. They never add their output to passive totals or
  assign a steady-state damage score to an unverified rotation.
  """

  alias Yap.Calculations.{Character, Fight, Mechanics, Report}
  alias Yap.Calculations.Combat.Roster
  alias Yap.Calculations.Fight.Clock
  alias Yap.Calculations.Mechanics.UtilitySkills

  alias Yap.Calculations.Interactions.{
    Anchor,
    Ballistas,
    Assassin,
    Context,
    Curses,
    Ground,
    Knight,
    Pairings,
    Payoffs,
    Projectiles,
    Remnants,
    Resources,
    Spenders,
    Swarm
  }

  @scenarios [opening: "First action", packs: "Packs", boss: "Boss without adds"]
  @modules [Payoffs, Assassin, Knight, Remnants, Curses, Resources, Swarm, Ground, Anchor, Ballistas, Pairings]

  def scenarios, do: @scenarios

  # A selectable sequence can still miss its window or cost more Life
  # than the character has. Require a completed follow-up before crediting
  # an Ascendancy with the interaction, under the usual encounter defaults.
  def completes_detonation?(input, scenario) do
    with [_, _ | _] <- input.skills,
         {:ok, %{"gems" => gems}} <- Yap.Gems.fetch(input.scaling_revision) do
      rows =
        for row <- input.skills do
          %{
            "id" => Path.basename(row.id),
            "set" => input.weapon_set,
            "supports" => Enum.map(row.supports, &Path.basename/1)
          }
        end

      ctx = Context.build(input, Report.evaluate(input), rows, gems, scenario: scenario)
      pairs = for {pair, _} = result <- Pairings.find(ctx), Mechanics.Pairings.detonation?(pair), do: result
      Fight.completes_follow_up?(Map.put(ctx, :pairs, pairs))
    else
      _ -> false
    end
  end

  def scenario(value) do
    Enum.find_value(@scenarios, :packs, fn {id, _} -> if value == Atom.to_string(id), do: id end)
  end

  def project(input, report, rows, gems, opts \\ []) do
    if Character.supported?(input) and Keyword.get(opts, :scenario, :packs) in Keyword.keys(@scenarios) do
      {input, report, projection} = Yap.Calculations.Fight.Projection.prepare(input, report, opts[:fight])

      ctx = Context.build(input, report, rows, gems, opts) |> Map.put(:projection, projection)
      focus = Projectiles.saved_swap(ctx, opts) || opts[:fight]
      run(ctx, Keyword.get(opts, :params, %{}), focus)
    end
  end

  @doc false
  def run(ctx, params, focus) do
    result = project_one(ctx, params, focus)

    # Keep the plan fixed when the target changes. In particular, do
    # not let kills from a pack fund an activation against a lone boss.
    case result do
      %{fight: %{} = fight} ->
        other = if ctx.scenario == :boss, do: :packs, else: :boss
        alternative = other_target(ctx, params, focus, other)
        %{result | fight: Map.put(fight, :other, alternative)}

      _ ->
        result
    end
  end

  defp other_target(ctx, params, %{sets: sides} = focus, scenario) do
    [first, second] = sides = Enum.map(sides, &%{&1 | scenario: scenario})

    case Pairings.handoff(first, second, focus.pair) do
      {:ok, proof} ->
        other_target_on_set(ctx, params, %{focus | sets: sides, proof: proof}, scenario)

      _ ->
        nil
    end
  end

  defp other_target(ctx, params, focus, scenario), do: other_target_on_set(ctx, params, focus, scenario)

  defp other_target_on_set(ctx, params, focus, scenario) do
    result = project_one(%{ctx | scenario: scenario}, params, focus)
    result && result.fight
  end

  defp project_one(ctx, params, request) do
    ctx = Remnants.consider(ctx, params)
    ctx = Map.put(ctx, :ground, Ground.find(ctx))
    ctx = Map.put(ctx, :pairs, Pairings.find(ctx))
    focus = Projectiles.focus(ctx, request) || Spenders.focus(ctx, request) || Fight.focus(ctx, request)
    {focus, selection} = select_follow_up(ctx, request, focus, params)
    modules = Enum.filter(@modules, & &1.applies?(ctx))

    if modules != [] or focus != nil do
      rotation = if focus && ctx.scenario != :opening, do: Fight.fields(focus[:sets] || [ctx], focus), else: []

      base = common(ctx, modules) ++ Enum.flat_map(modules, & &1.fields(ctx))
      fields = observations(selection ++ rotation ++ base, params)
      values = Map.new(fields, &{&1.key, &1.value})
      {focus, fields} = opening_curse(ctx, request, focus, values, fields, params)
      ctx = Map.put(ctx, :darkness_pickups, Remnants.darkness(ctx, values))
      results = Enum.flat_map(modules, & &1.evaluate(ctx, values))

      fight =
        if rotation != [] do
          Fight.evaluate(focus[:sets] || [ctx], focus, values, results, ctx.input.weapon_set)
        end

      cond do
        is_nil(fight) and rotation != [] ->
          # An unpriced sequence must not change the default recovery or
          # expose unused controls on individual interactions.
          project_one(ctx, params, fallback(ctx, request, focus))

        results != [] or fight != nil or focus != nil ->
          %{
            fight: fight,
            scenario: ctx.scenario,
            window: if(ctx.scenario == :opening, do: 0, else: 30),
            rank: ctx.rank,
            viper_rank: if(Enum.any?(results, &(&1.key == :poison)), do: ctx.viper_rank),
            fields: fields,
            results: results,
            limits: limits(ctx, fight, results)
          }

        true ->
          nil
      end
    end
  end

  # Keep a dedicated replay as the default. Without one, infer a
  # sequence only if the equipped set has exactly one timed option.
  defp select_follow_up(ctx, :equipped, primary, params) do
    case Fight.follow_ups(ctx, primary) do
      [] ->
        {primary, []}

      [{_, single}] when is_nil(primary) ->
        {single, []}

      choices ->
        replays = [{replay_label(primary), primary} | choices]
        options = Enum.with_index(replays, fn {label, _}, index -> {label, index} end)
        field = Context.field(:follow_up, "Sequence to replay", 0, 0..length(choices))
        {_, selected} = Enum.at(replays, read(field, params))
        {selected, [Map.put(field, :options, options)]}
    end
  end

  defp select_follow_up(_, _, focus, _), do: {focus, []}

  defp replay_label(nil), do: "Individual checks only"
  defp replay_label(%{effect: :projectiles} = primary), do: Fight.Projectiles.label(primary)
  defp replay_label(_), do: "Default replay"

  # A saved tree has no record of the author's first action. Offer the
  # preview's opening cast only if a single manual curse fits this set.
  # A second weapon's sockets and arbitrary input keys cannot supply it.
  defp opening_curse(ctx, :equipped, %{effect: effect, extra: []} = focus, values, fields, params)
       when ctx.scenario in [:packs, :boss] and not is_map_key(focus, :sets) and
              (effect in [:glory, :projectiles] or is_map_key(focus, :pair)) do
    available =
      for row <- Context.ordered_skills(ctx),
          :curse == UtilitySkills.read(row.key, ctx.gems[row.key], row.effects),
          Pairings.usable(ctx, row) == :ok,
          Clock.manual(ctx, row, values) != nil,
          do: row

    case available do
      [row] ->
        field = Context.field(:open_curse, "Open with #{row.name}", 0, 0..1)
        value = read(field, params)
        focus = if value == 1, do: %{focus | extra: [row.key]}, else: focus
        {focus, fields ++ [Map.put(field, :value, value)]}

      _ ->
        {focus, fields}
    end
  end

  defp opening_curse(_, _, focus, _, fields, _), do: {focus, fields}

  # A channel can be outside the model even when the party's attacks
  # are known. Keep their subtotal separate from a complete replay.
  defp fallback(ctx, request, %{effect: effect} = focus)
       when effect == :attack or (request == :equipped and effect != :companions) do
    if Roster.active(ctx) != [] do
      name = get_in(ctx.gems, [List.first(focus.skills), "name"])
      Map.merge(focus, %{effect: :companions, skills: [], unpriced_attack: name})
    end
  end

  defp fallback(_, _, _), do: nil

  defp observations(fields, params) do
    fields
    |> Enum.uniq_by(& &1.key)
    |> Enum.map(&Map.put(&1, :value, read(&1, params)))
  end

  defp common(ctx, modules) do
    critical =
      if ctx.scenario != :opening and not Context.has?(ctx, :no_critical_hits) and
           (Context.skill(ctx, "GrimBargainPlayer") || Context.skill(ctx, "ManaRemnantsPlayer")) do
        Context.field(:critical, "Seconds between critical hits (0 for none)", 2, 0..30)
      end

    kills =
      if ctx.scenario == :packs and Enum.any?(modules, & &1.kills?(ctx)) do
        Context.field(:kills, "Kills per second", 2, 0..50)
      end

    ward =
      if ctx.offer_ward do
        Context.field(:ward, "Hypothetical Remnants of Kalguur and Explosive Transmutation", 0, 0..1)
      end

    Enum.reject([critical, kills, ward], &is_nil/1)
  end

  defp limits(ctx, fight, results) do
    budget = get_in(fight, [:reservation])
    # Placement proofs require every other reservation to be resolved.
    priced = Enum.any?(results, &(&1.key == :ballistas and is_integer(&1.facts[:spent])))
    unknown = if priced, do: [], else: ctx.cost.unknown

    Enum.reject(
      [
        if(!budget and not priced, do: spirit(ctx)),
        if(!budget && unknown != [],
          do: "Additional reservations need checking for #{Enum.join(unknown, ", ")}."
        ),
        if(!budget && ctx.cost.life != [], do: "Life reservation on #{Enum.join(ctx.cost.life, ", ")} is excluded."),
        if(map_size(ctx.report.blocked) > 0, do: "Equipment that fails its requirements cannot supply an effect.")
      ],
      &is_nil/1
    )
  end

  defp spirit(%{cost: %{base: 0}}), do: nil

  defp spirit(ctx) do
    if Context.has?(ctx, :no_spirit) do
      "The build has no Spirit. Skills that still require it are inactive."
    else
      "Assumes #{ctx.cost.base} base Spirit can be reserved."
    end
  end

  # Inputs are observations, never effect IDs, stats or client-supplied
  # formulae. Only parse small, whole, in-range values for visible fields.
  defp read(field, params) do
    with true <- is_map(params),
         raw when is_binary(raw) and byte_size(raw) <= 8 <- params[to_string(field.key)],
         {n, ""} when n >= field.min and n <= field.max <- Integer.parse(raw) do
      n
    else
      _ -> field.default
    end
  end
end
