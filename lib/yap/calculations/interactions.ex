defmodule Yap.Calculations.Interactions do
  @moduledoc """
  Short encounter projections for a verified equipment set. These are
  conditional examples. They never add their output to passive totals or
  assign a steady-state damage score to an unverified rotation.
  """

  alias Yap.Calculations.{Character, Fight}
  alias Yap.Calculations.Combat.Roster

  alias Yap.Calculations.Interactions.{
    Anchor,
    Assassin,
    Context,
    Curses,
    Ground,
    Knight,
    Pairings,
    Payoffs,
    Remnants,
    Resources,
    Swarm
  }

  @scenarios [opening: "First action", packs: "Packs", boss: "Boss without adds"]
  @modules [Payoffs, Assassin, Knight, Remnants, Curses, Resources, Swarm, Ground, Anchor, Pairings]

  def scenarios, do: @scenarios

  def scenario(value) do
    Enum.find_value(@scenarios, :packs, fn {id, _} -> if value == Atom.to_string(id), do: id end)
  end

  def project(input, report, rows, gems, opts \\ []) do
    if Character.supported?(input) and Keyword.get(opts, :scenario, :packs) in Keyword.keys(@scenarios) do
      {input, report, projection} = Yap.Calculations.Fight.Projection.prepare(input, report, opts[:fight])

      input
      |> Context.build(report, rows, gems, opts)
      |> Map.put(:projection, projection)
      |> run(Keyword.get(opts, :params, %{}), opts[:fight])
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
    focus = Fight.focus(ctx, request)
    modules = Enum.filter(@modules, & &1.applies?(ctx))

    if modules != [] or focus != nil do
      rotation = if focus && ctx.scenario != :opening, do: Fight.fields(focus[:sets] || [ctx], focus), else: []

      base = common(ctx, modules) ++ Enum.flat_map(modules, & &1.fields(ctx))
      fields = observations(rotation ++ base, params)

      values = Map.new(fields, &{&1.key, &1.value})
      ctx = Map.put(ctx, :darkness_pickups, Remnants.darkness(ctx, values))
      results = Enum.flat_map(modules, & &1.evaluate(ctx, values))

      fight = if rotation != [], do: Fight.evaluate(focus[:sets] || [ctx], focus, values, results)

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
            limits: limits(ctx, fight)
          }

        true ->
          nil
      end
    end
  end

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

  defp limits(ctx, fight) do
    budget = get_in(fight, [:reservation])

    Enum.reject(
      [
        if(!budget, do: spirit(ctx)),
        if(!budget && ctx.cost.unknown != [],
          do: "Additional reservations need checking for #{Enum.join(ctx.cost.unknown, ", ")}."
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
