defmodule Yap.Explore.CombatGoal do
  @moduledoc """
  A private, set-specific benchmark for fitted builds. Compare a freshly
  optimised rotation on each setup. Observed damage belongs to the original
  loadout and cannot price a different weapon, socket or passive tree.
  """
  alias Yap.{Calculations, Explore, Gems}
  alias Yap.Calculations.{Chains, Equipment, Passives}
  alias Yap.Calculations.Combat.{Allies, Attack, Mitigation, Pool, Reservations, Roster, Rotations, Settings, Speed}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Explore.{Combat, CombatProfile}

  def prepare(ws, at, set, level \\ nil) do
    with {:ok, inputs} <- CombatProfile.fetch(ws, at, set),
         {:ok, ctx} <- Combat.load(%{ws | level: level || ws.level}, at, set),
         attack = Attack.select(ctx, inputs["attack"]),
         {:ok, measured} <- measured_attack(ws, at, set, inputs, attack) do
      spec = %{
        inputs: model_inputs(inputs),
        goal: inputs["goal"],
        scenario: inputs["scenario"],
        skill: inputs["attack"],
        mechanic: attack.mechanic,
        members: roster(measured),
        supply: Reservations.supply(measured.ctx),
        providers: providers(attack),
        speed: speed(measured),
        squire: ws.squire_skill,
        rows: Explore.snapshot(ws, at)["skills"] || [],
        set: set
      }

      # A measured aggregate supersedes the actor inputs. Asking the
      # player to clear it prevents silently ranking a different baseline.
      result =
        if spec.goal == "combined" and inputs["ally"] not in [nil, "0"] do
          unavailable(:combat_allies)
        else
          play(spec, attack)
        end

      case result do
        %{status: :known} = baseline ->
          prices =
            if spec.goal != "survival" do
              Yap.Calculations.Combat.Passives.equipped(attack, baseline)
            end

          {:ok, Map.merge(spec, %{baseline: baseline, prices: prices})}

        %{status: reason} ->
          {:error, reason}
      end
    else
      :none -> {:error, :combat_missing}
      :changed -> {:error, :combat_changed}
      {:error, _} = error -> error
    end
  end

  # The observations belong to the equipped level. Reprice the very
  # first requested replay too, since an item can become inactive even
  # when the skill ranks stay the same.
  defp measured_attack(ws, at, set, inputs, attack) when ws.level != attack.ctx.level do
    with {:ok, original} <- Combat.load(ws, at, set) do
      {:ok, Attack.select(original, inputs["attack"])}
    end
  end

  defp measured_attack(_, _, _, _, attack), do: {:ok, attack}

  # A fresh start frees optional Ascendancy purchases, but the verified
  # source of the chosen encounter must still be paid for on the new tree.
  defp providers(%{mechanic: :decay, ctx: ctx}) do
    for {id, entry} <- ctx.input.passives,
        Chains.provider(:decay) in Passives.granted_skills(%{id => entry}),
        into: %{},
        do: {id, true}
  end

  defp providers(_), do: %{}

  defp roster(attack) do
    for actor <- Enum.sort_by(attack.roster, & &1.id) do
      {actor.id, observation(attack.ctx, actor), actor[:cold_conversion]}
    end
  end

  defp observation(%{squire: {:ok, squire}}, %{id: :squire}), do: {squire.attack, squire.level}

  # The Azmerian Wolf's granted level varies between sceptres. Keep its
  # hit only while the same private copy and measured rolls are equipped.
  defp observation(ctx, %{id: :azmerian, source: source}) do
    for {slot, item} <- ctx.items,
        id <- item.grants,
        [%{"id" => ^source} | _] <- [ctx.input.scaling[id]["effects"]],
        into: %{},
        do: {Equipment.source(ctx.input.equipment, slot), {item.id, item.values, item.requirements}}
  end

  defp observation(_, %{row: row}), do: row.rank

  defp same_members(members, members), do: :ok

  defp same_members(members, now) do
    if Enum.map(members, &elem(&1, 0)) == Enum.map(now, &elem(&1, 0)) do
      :unmeasured
    else
      :different
    end
  end

  defp model_inputs(inputs) do
    inputs
    |> Map.merge(%{"hit_left" => "0", "blade_hit" => "0", "blade_source" => "weapon", "ally" => "0", "clone" => "0"})
    |> Map.delete("against")
  end

  def measure(spec, input, report, stage \\ :replay)

  def measure(%{set: set} = spec, %{weapon_set: set} = input, report, stage) do
    with {:ok, %{"gems" => gems}} <- Gems.fetch(input.scaling_revision),
         %{} <- report.ratings do
      ctx = Context.build(input, report, spec.rows, gems, squire: spec.squire)
      attack = Attack.select(ctx, spec.skill)
      result = play(Map.put(spec, :stage, stage), attack)

      # A direct swap can invalidate the player's attack or leave the party
      # underfunded. The preview can still show the same actors and the
      # remaining allowance, without awarding a combat score.
      if stage == :preview and result.status != :known do
        inputs = preview_inputs(spec, attack, spec.inputs)
        Map.put(result, :party, Roster.observations(inputs))
      else
        result
      end
    else
      _ -> unavailable(:combat_changed)
    end
  end

  def measure(_, _, _, _), do: unavailable(:combat_changed)

  def rebase(spec, current) do
    starting = measure_build(spec, current)
    labels = Map.take(spec.baseline, [:inputs, :skill])
    %{spec | baseline: Map.merge(labels, starting)}
  end

  defp measure_build(spec, ws) do
    case Calculations.prepare_saved(ws, :current, spec.set) do
      {:ok, input} ->
        spec = %{spec | rows: ws.plan["skills"] || []}
        measure(spec, input, Calculations.evaluate(input), :preview)

      _ ->
        unavailable(:combat_attack)
    end
  end

  def compare(changes, %{set: set} = spec, next) do
    if is_map(changes[set]) do
      target = %{key: :combat, set: set, before: spec.baseline, after: measure_build(spec, next)}
      {:ok, put_in(changes[set].target, target)}
    else
      {:error, :combat_attack}
    end
  end

  def eligible?(%{goal: "simple"} = first, %{status: :known} = second) do
    second.sustain >= first.sustain * 0.95
  end

  def eligible?(_, result), do: result.status == :known

  def tie(%{goal: "simple", sustain: rate}), do: rate
  def tie(%{goal: "survival", survived: hits}), do: hits
  def tie(_), do: 0

  defp speed(%{ctx: ctx, row: row}) do
    weapon = ctx.items["main" <> ctx.input.weapon_set]

    %{
      total: 100 + Speed.bonus(ctx, row),
      rolled: Speed.rolls(ctx),
      weapon: weapon && Map.take(weapon, [:id, :values, :damage])
    }
  end

  # A missing roll is not zero. Omit the same part of both loadouts so
  # changing copies cannot claim a speed difference we haven't measured.
  defp comparable_speed(current, other) do
    unknown = for {key, nil} <- other.rolled, do: key
    current.total - Enum.sum_by(unknown, &(current.rolled[&1] || 0))
  end

  # Hold the underlying attack interval fixed. Only supported additive speed
  # changes are known. Item ranges do not include a weapon's base attack time.
  defp adjust(%{mechanic: type} = spec, %{ctx: ctx} = attack) when type in [:thunder, :slam] do
    proposed = speed(attack)
    # The weapon interval includes local speed only. Even a roll missing
    # on both sides can change how many attacks fit before the cutoff.
    cond do
      spec.speed.weapon != proposed.weapon -> nil
      not Speed.known?(ctx) -> :unknown_speed
      true -> spec.inputs
    end
  end

  defp adjust(%{inputs: %{"attack_ms" => ms}} = spec, attack) do
    proposed = speed(attack)

    interval =
      round(
        String.to_integer(ms) * comparable_speed(spec.speed, proposed) / max(1, comparable_speed(proposed, spec.speed))
      )

    Map.put(spec.inputs, "attack_ms", to_string(interval))
  end

  defp adjust(spec, _), do: spec.inputs

  defp observations(%{goal: "combined"} = spec, attack, inputs) when is_map(inputs) do
    with :ok <- same_members(spec.members, roster(attack)) do
      adjust_budget(spec, inputs, attack.ctx)
    end
  end

  defp observations(spec, attack, inputs) when is_map(inputs), do: preview_inputs(spec, attack, inputs)
  defp observations(_, _, error), do: error

  # A changed grant blocks a combined ranking. It need not invalidate
  # the Spirit allowance, a player-only score or the other allies' hits.
  defp preview_inputs(spec, attack, inputs) do
    case adjust_budget(spec, inputs, attack.ctx) do
      %{} = updated ->
        changed = for {id, _, _} <- spec.members -- roster(attack), do: id
        Roster.without_hits(updated, changed)

      :unknown_budget ->
        Roster.clear_observations(inputs)
    end
  end

  defp adjust_budget(%{supply: supply}, %{"spirit" => amount} = inputs, ctx) do
    case Reservations.allowance(String.to_integer(amount), supply, Reservations.supply(ctx)) do
      n when n in 0..9999 -> %{inputs | "spirit" => to_string(n)}
      _ -> :unknown_budget
    end
  end

  defp adjust_budget(_, inputs, _), do: inputs

  defp play(%{goal: goal, skill: skill}, %{row: nil}) when goal not in ["survival", "combined"] or not is_nil(skill),
    do: unavailable(:combat_attack)

  defp play(%{goal: goal}, %{mechanic: :viper, ctx: %{viper_rank: nil}}) when goal != "survival",
    do: unavailable(:combat_viper_level)

  defp play(spec, attack) do
    inputs = observations(spec, attack, adjust(spec, attack))
    fields = Settings.fields(attack, attack, true, true)

    with true <- spec.mechanic == attack.mechanic,
         true <- Pool.available_life(attack.ctx) > 0,
         %{} <- inputs,
         :ok <- interval(inputs),
         {:ok, values} <- Settings.parse(fields, inputs) do
      evaluate(spec, attack, inputs, values)
    else
      false -> unavailable(:combat_attack)
      :different -> unavailable(:combat_attack)
      :unmeasured -> unavailable(:combat_allies)
      :unknown_speed -> unavailable(:combat_speed)
      :unknown_budget -> unavailable(:combat_allies)
      nil -> unavailable(:combat_changed)
      :outside -> unavailable(:combat_interval)
      {:error, _} -> unavailable(:combat_changed)
    end
  end

  defp interval(%{"attack_ms" => ms}) do
    if String.to_integer(ms) in Settings.replay_interval(), do: :ok, else: :outside
  end

  defp interval(_), do: :ok

  # Screen swaps on one schedule, then search the full set of possible
  # rotations for each finalist. A screen is never returned as a result.
  # With Falling Thunder one speed change can move Siphoning Strike
  # outside Shock. Always replay both of its short schedules.
  defp evaluate(%{stage: :nominate, baseline: base}, attack, inputs, values) when attack.mechanic != :thunder do
    params = Map.take(base.inputs, ~w(pause_ms rhythm extract placement_mode cycle))

    timing =
      for key <- Map.keys(values), value = params[to_string(key)], into: %{} do
        {key, if(is_integer(values[key]), do: String.to_integer(value), else: value)}
      end

    mode = if base.kind == :direct and attack.mechanic in [:decay, :vortex], do: :plain, else: :full
    side = Yap.Calculations.Combat.simulate(attack, mode, base.title, Map.merge(values, timing))

    if (side.accountable or base.goal in ["survival", "combined"]) and is_nil(side.timeline.stopped) do
      score(%{side: side, kind: base.kind, params: params}, inputs)
    else
      unavailable(:combat_damage)
    end
  end

  defp evaluate(spec, attack, inputs, values) do
    result = Rotations.search(attack, values)
    selected = result.winner || if(is_nil(attack.row), do: result.baseline)

    cond do
      selected -> score(selected, inputs)
      result.baseline.side.timeline.stopped -> unavailable(:combat_resources)
      spec.goal == "survival" -> unavailable(:combat_defence)
      spec.goal == "combined" -> unavailable(:combat_allies)
      true -> unavailable(:combat_damage)
    end
  end

  defp score(%{side: side} = candidate, inputs) do
    x = side.output
    defence = side.defence
    combined = if inputs["goal"] == "combined", do: Allies.combined(side)

    value =
      case inputs["goal"] do
        "opening" -> x.opening
        "sustain" -> x.sustain
        "combined" -> combined && combined.sustain
        "simple" -> -x.actions
        "survival" -> if is_nil(defence.provisional), do: Mitigation.order(defence.max_hit)
      end

    if is_number(value) do
      result = %{
        status: :known,
        value: value,
        goal: inputs["goal"],
        scenario: inputs["scenario"],
        skill: side.skill,
        kind: candidate.kind,
        title: side.title,
        rank_warning: side.rank_warning,
        peak: x.peak_decay,
        first_burst: x.first_burst,
        sustain: if(side.accountable, do: x.sustain),
        opening: if(side.accountable, do: x.opening),
        actions: x.actions,
        wait: side.timeline.cost_wait,
        paid_life: if(inputs["resources"] == "limited", do: side.timeline.cost.life),
        weapon_interval: side.weapon_interval,
        minimum_life: floor(side.timeline.minimum_life),
        charged: x.charged,
        charges: x.charges,
        slams: x.slams,
        max_hit: if(is_nil(defence.provisional), do: defence.max_hit),
        survived: defence.survived,
        inputs: Map.merge(inputs, candidate.params)
      }

      if combined do
        members =
          for actor <- combined.members do
            actor
            |> Map.take(~w(id name speed increased companion)a)
            |> Map.put(:source, Map.take(actor.source, [:total]))
          end

        Map.merge(result, %{
          members: members,
          reservation: combined.reservation,
          combined: combined.total,
          player: x.total || 0
        })
      else
        result
      end
    else
      unavailable(if(inputs["goal"] == "combined", do: :combat_allies, else: :combat_defence))
    end
  end

  defp unavailable(reason), do: %{status: reason, value: nil}
end
