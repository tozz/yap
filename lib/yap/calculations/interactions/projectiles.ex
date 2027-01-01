defmodule Yap.Calculations.Interactions.Projectiles do
  @moduledoc """
  Reconstruct a projectile interaction from the active rows. Treat the
  field's creator, the outgoing shot and any receiver as distinct actions.
  No benefit is inherited from a target item or an inactive socket.
  """
  alias Yap.Calculations.Chains
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Combat.Roster
  alias Yap.Calculations.Fight
  alias Yap.Calculations.Interactions.{Context, Pairings, Timing}
  alias Yap.Calculations.Mechanics.Projectiles, as: Evidence
  alias Yap.Calculations.Mechanics.SupportStats
  alias Yap.Calculations.Synergies.Evidence, as: Sockets

  # Only offer the conditional swap from a dedicated setup set. A
  # complete local sequence keeps its replay, and viewing the receiving
  # set by itself never borrows a grant from the inactive weapon.
  def saved_swap(ctx, opts) do
    with :equipped <- opts[:fight],
         lookup when is_function(lookup, 0) <- opts[:other_sets],
         true <- ctx.scenario in [:packs, :boss],
         %{id: item} <- ctx.items["main" <> ctx.input.weapon_set],
         vortex = Context.source(ctx, "BlazingVortexPlayer"),
         clouds = cloud_sources(ctx),
         true <- not is_nil(vortex) or clouds != [],
         local = focus(Map.put(ctx, :pairs, Pairings.find(ctx)), :equipped),
         {field, sources} <- swap_sources(local, vortex, clouds) do
      Enum.find_value(lookup.(), fn {input, report, assigned} ->
        other = Context.build(input, report, ctx.rows, ctx.gems, opts)
        target = Map.put(other, :pairs, Pairings.find(other))
        rows = Context.ordered_skills(target)

        Enum.find_value(rows, fn row ->
          if row.key in assigned do
            (field && vortex_swap(ctx, target, rows, row, item)) || cloud_swap(ctx, target, sources, row)
          end
        end)
      end)
    else
      _ -> nil
    end
  end

  # A socketed field can copy Gas Arrow without detonating the cloud.
  # Prefer a complete handoff for that same shot when the second weapon
  # is available. If validation fails, keep the local copy replay.
  defp swap_sources(nil, field, clouds), do: {field, clouds}

  defp swap_sources(%{receiver: nil, shot: %{key: key}}, _, clouds) do
    if key in clouds, do: {nil, [key]}
  end

  defp swap_sources(_, _, _), do: nil

  defp vortex_swap(ctx, target, rows, row, item) do
    pair = %{event: :interception, source: Chains.provider(:vortex), payoff: row.key}

    case Pairings.handoff(ctx, target, pair) do
      {:ok, proof} ->
        actions = equipped(target, rows, row)
        copy = %{source: {:unique, item}, attack: row.key, receiver: actions.pair}
        intent = Map.merge(actions, %{copy: copy, sets: [ctx, target], pair: pair, proof: proof})
        if focus(ctx, intent), do: intent

      _ ->
        nil
    end
  end

  defp cloud_sources(ctx) do
    for row <- Context.ordered_skills(ctx),
        "CreatesGasCloud" in (row.main["active_skill"]["types"] || []),
        do: row.key
  end

  defp cloud_swap(ctx, target, clouds, row) do
    Enum.find_value(clouds, fn source ->
      pair = %{event: :gas_cloud, source: source, payoff: row.key}

      case Pairings.handoff(ctx, target, pair) do
        {:ok, %{requirements: %{stages: n}} = proof} when is_integer(n) ->
          %{
            effect: :gas_cloud,
            skills: [source, row.key],
            extra: [],
            spirit: Roster.allowance(ctx.level),
            sets: [ctx, target],
            pair: pair,
            proof: proof
          }

        _ ->
          nil
      end
    end)
  end

  def focus(_, %{effect: :unavailable}), do: nil
  def focus(_, %{sets: _, pair: %{event: event}}) when event != :interception, do: nil

  def focus(ctx, :equipped) do
    # Prefer the author's first eligible attack. A field in another set
    # is not evidence that it is currently active.
    rows = Context.ordered_skills(ctx)

    # A deliberately socketed setup takes precedence over an incidental
    # item grant. If it is disabled, the bow must pass its own checks.
    sources =
      [
        if(row = ctx.skills["TornadoShotPlayer"], do: {:skill, row.key}),
        if(Context.source(ctx, "BlazingVortexPlayer") && ctx.items["main" <> ctx.input.weapon_set],
          do: {:unique, ctx.items["main" <> ctx.input.weapon_set].id}
        )
      ]
      |> Enum.reject(&is_nil/1)

    Enum.find_value(rows, fn row ->
      request = equipped(ctx, rows, row)

      Enum.find_value(sources, fn source ->
        equipped_focus(ctx, Map.put(request, :copy, %{source: source, attack: row.key}))
      end) || equipped_focus(ctx, request)
    end)
  end

  # A manually requested item grant may have no inferred receiver. The
  # standard player timeline does not pay for channelled releases.
  def focus(ctx, %{chain: :vortex, copy: nil, skills: [key | _]} = request) do
    with %{id: item} <- ctx.items["main" <> ctx.input.weapon_set],
         %{} = shot <- Enum.find(Context.ordered_skills(ctx), &(&1.key == key)),
         %{} <- Evidence.channel(shot.main) do
      focus(ctx, %{request | copy: %{source: {:unique, item}, attack: key}})
    else
      _ -> nil
    end
  end

  def focus(ctx, %{skills: [key | _]} = request) do
    copy = request[:copy]
    pair = copy[:receiver] || request[:pair]

    rod =
      copy[:payoff] == :copied_beam or
        (request[:effect] == :lead and key == "SkillGemLightningArrow" and
           "SkillGemLightningRod" in (request[:order] || []))

    gas = match?(%{event: :gas_cloud, source: "SkillGemGasArrow", payoff: "SkillGemDetonatingArrow"}, pair)

    if copy || rod || gas do
      sides = request[:sets] || [ctx]
      target = List.last(sides)
      id = if copy, do: copy.attack, else: key

      with %{} = shot <- Enum.find(Context.ordered_skills(target), &(&1.key == id)),
           :ok <- Pairings.usable(target, shot),
           :ok <- Pairings.attack(target, shot),
           true <- Context.damaging?(target, shot),
           {:ok, field} <- field(hd(sides), target, shot, copy),
           {:ok, receiver} <- receiver(target, shot, rod, gas, pair, copy),
           true <- field != nil or receiver != nil do
        Map.merge(request, %{effect: :projectiles, shot: shot, field: field, receiver: receiver})
      else
        _ -> nil
      end
    end
  end

  def focus(_, _), do: nil

  # A legal link can leave the cost unknown. Check the actions before
  # giving this setup priority over another field or a timed follow-up.
  # The replay itself still tests the player's actual resource budget.
  defp equipped_focus(ctx, request) do
    with %{} = focus <- focus(ctx, request),
         values = Map.new(Fight.fields([ctx], focus), &{&1.key, &1.default}),
         %{} <- Fight.Projectiles.prepare([ctx], focus, values) do
      focus
    end
  end

  defp equipped(ctx, rows, row) do
    gas =
      Enum.find_value(ctx.pairs, fn
        {%{event: :gas_cloud, source: id} = pair, {:ok, %{stages: n}}} when id == row.key and is_integer(n) -> pair
        _ -> nil
      end)

    %{
      effect: :lead,
      skills: [row.key],
      extra: [],
      spirit: Roster.allowance(ctx.level),
      order: Enum.map(rows, & &1.key),
      pair: gas
    }
  end

  defp field(_, _, _, nil), do: {:ok, nil}

  defp field(setup, target, shot, %{source: origin}) do
    gem = target.gems[shot.key]

    with %{} <- Evidence.shot(shot.key, gem, target.input.scaling[gem["id"]]),
         false <- Context.has?(setup, :no_projectile_attacks),
         {:ok, field} <- provider(setup, target, shot, origin),
         true <- field.duration > 0 do
      {:ok, field}
    else
      _ -> :unavailable
    end
  end

  defp provider(setup, target, shot, {:unique, item}) do
    with %{id: ^item} <- setup.items["main" <> setup.input.weapon_set],
         {:ok, chain} <- Validation.check(:vortex, setup, target, shot.key) do
      proof = chain.proof
      times = Timing.granted(setup, proof.cooldown * 1_000, proof.duration * 1_000)
      timer = %{stored: 1 + Context.stat(setup, :extra_cooldown_uses), seconds: times.cooldown_ms / 1_000}

      {:ok, %{name: "Blazing Vortex", proof: proof, duration: times.duration_ms, timer: timer, row: nil}}
    end
  end

  defp provider(ctx, ctx, _shot, {:skill, id}) do
    with %{key: ^id} = row <- ctx.skills["TornadoShotPlayer"],
         :ok <- Pairings.usable(ctx, row),
         true <- Yap.Calculations.Mechanics.Checks.socket?(ctx.gems[id], row.effects),
         %{} = proof <- Evidence.tornado(row.main, row.rank) do
      duration = round(proof.duration * 1_000 * Context.duration(ctx, row, :skill_duration))
      proof = %{proof | limit: object_limit(ctx, row, proof.limit)}
      {:ok, %{name: row.name, proof: proof, duration: duration, row: row}}
    end
  end

  defp provider(_, _, _, _), do: nil

  # Only the object created by the linked socket gains uses. A granted
  # vortex has no socket and cannot inherit a rod's extra hits.
  defp object_limit(ctx, row, base) do
    if "ObjectDurability" in row.main["active_skill"]["types"] do
      for key <- row.checked.links,
          %{"allowed" => ["ObjectDurability"]} = gem <- [ctx.gems[key]],
          parts = ctx.input.scaling[gem["id"]]["effects"],
          %{subject: :durability, modifies: %{durability: extra}} <- SupportStats.effects({:support, key}, gem, parts),
          reduce: base do
        limit -> limit + extra
      end
    else
      base
    end
  end

  # In an equipped build a disabled receiver can leave a perfectly good
  # field and attack. A proposed end effect must pass the complete check.
  defp receiver(ctx, shot, rod, gas, pair, copy) do
    case receiver(ctx, shot, rod, gas, pair) do
      {:ok, _} = result -> result
      _ when is_map(copy) and not is_map_key(copy, :payoff) -> {:ok, nil}
      _ -> :unavailable
    end
  end

  defp receiver(ctx, shot, true, _, _) do
    with %{key: key} = rod <- ctx.skills["LightningRodPlayer"],
         true <- Sockets.matches?(key, ctx.gems[key], ctx.input.scaling),
         true <- Sockets.matches?(shot.key, ctx.gems[shot.key], ctx.input.scaling),
         :ok <- Pairings.usable(ctx, rod),
         :ok <- Pairings.attack(ctx, rod),
         true <- Context.damaging?(ctx, rod),
         duration when duration > 0 <- round(20_000 * Context.duration(ctx, rod, :skill_duration)) do
      limit = object_limit(ctx, rod, 8)
      {:ok, %{unit: :rod_burst, row: rod, duration: duration, delay: 100, limit: limit, maximum: 10}}
    end
  end

  defp receiver(ctx, _, _, true, pair) do
    # On a swap this is the receiving set, which may not be the set
    # currently displayed in the preview.
    pairs = Map.get_lazy(ctx, :pairs, fn -> Pairings.find(ctx) end)

    with {^pair, {:ok, %{stages: n} = props}} when is_integer(n) <- List.keyfind(pairs, pair, 0),
         %{} = detonator <- Enum.find(Context.ordered_skills(ctx), &(&1.key == pair.payoff)),
         %{stages: ^n} <- Evidence.channel(detonator.main) do
      {:ok, %{unit: :cloud_blast, row: detonator, duration: props.duration_ms, stages: n}}
    end
  end

  defp receiver(_, _, _, _, _), do: {:ok, nil}

  def handoff(first, second, %{source: grant, payoff: id}) do
    with true <- first.scenario == second.scenario and first.scenario in [:packs, :boss],
         true <- grant == Chains.provider(:vortex),
         %{id: bow} <- first.items["main" <> first.input.weapon_set],
         %{} = shot <- Enum.find(Context.ordered_skills(second), &(&1.key == id)),
         {:ok, field} <- field(first, second, shot, %{source: {:unique, bow}}) do
      {:ok,
       %{
         status: :conditional,
         window_ms: field.duration,
         setup: field.name,
         payoff: shot.name,
         trigger: "vortex",
         requirements: %{},
         conditions: [
           "Only the outgoing shot can be copied. The second bow supplies the attack."
         ]
       }}
    else
      _ -> {:error, "The setup bow and outgoing projectile must each work on their own weapon set."}
    end
  end
end
