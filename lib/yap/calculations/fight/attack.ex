defmodule Yap.Calculations.Fight.Attack do
  @moduledoc """
  Reuse Combat's player timeline when the lead is an independent attack.
  Only quote damage when the hit and its supports have a complete model.
  Other active skills, conditional procs and allies are outside this run.
  """
  alias Yap.Calculations.Combat.{Attack, Damage, Output, Settings, Timeline}
  alias Yap.Calculations.Fight.Clock

  def prepare(ctx, key, values) do
    with %{row: %{} = row} = selected <- Attack.select(ctx, key),
         fields = Settings.fields(selected, selected, true),
         {:ok, defaults} <- Settings.parse(fields, %{}),
         options =
           Map.merge(defaults, %{
             scenario: to_string(ctx.scenario),
             resources: "limited",
             attack_ms: values.action_ms,
             placement: values.action_ms
           }),
         %{cost: %{} = cost} = attack <- Attack.configure(selected, options, :full),
         %{} = action <- Clock.manual(ctx, %{row | rank: attack.rank}, values),
         true <- cost == action.cost,
         damage = Damage.prepare(attack, options),
         true <- attack.mechanic not in [:vortex, :decay] or (attack.use? and is_map(attack.setup)) do
      %{
        label: row.name,
        metric: :attack,
        mechanic: attack.mechanic,
        stress: "An extra 250 ms between attacks.",
        unit: unit(attack.mechanic),
        condition: limit(attack, damage, options),
        attack: attack,
        damage: damage,
        options: options
      }
    else
      _ -> nil
    end
  end

  defp unit(:decay), do: :burst
  defp unit(:vortex), do: :copy
  defp unit(_), do: :attack

  defp limit(attack, damage, options) do
    action =
      case attack.mechanic do
        :decay ->
          "Assume Herald of Chayula rank #{options.herald} and no Decay cap. " <>
            "Try Dreamer’s Wrath after #{options.cycle} attacks. Its cast takes #{attack.proof.cast_ms} ms. "

        :vortex ->
          "Place rank #{options.vortex} Blazing Vortex before shooting. " <>
            "Assume one copy hits per interception at #{options.distance} m. Check your bow’s rank in Combat. "

        _ ->
          ""
      end

    contacts = if damage.contacts == 1, do: "one contact", else: "#{damage.contacts} contacts"

    action <>
      "Player attacks only, with #{contacts} per attack and no enemy mitigation. Check other skills and allies separately."
  end

  def run(spec, clock, mode) do
    attack = if mode == :stress, do: %{spec.attack | ms: spec.attack.ms + 250}, else: spec.attack
    timeline = Timeline.run(attack, spec.damage, spec.options, clock)
    out = Output.evaluate(attack, spec.damage, timeline, spec.options)
    spent = Map.merge(clock.spent, timeline.cost, fn _, n, m -> n + m end)

    final = %{
      clock
      | actions: clock.actions + out.actions,
        spent: spent,
        opening: clock.opening || if(out.actions > 0, do: spec.label),
        waits: clock.waits + timeline.cost_wait,
        cooldown_wait: clock.cooldown_wait + timeline.cooldown_wait,
        stopped: limit_reason(attack, spec.damage, timeline)
    }

    units =
      case spec.unit do
        :burst -> %{count: out.bursts, first_ms: out.first_burst}
        :copy -> %{count: out.copies, first_ms: out.first_copy}
        :attack -> %{count: out.attacks, first_ms: out.first_attack}
      end

    priced = is_nil(attack.blade_issue) and (is_nil(spec.damage.blades) or is_map(spec.damage.blades.cost))

    known =
      priced and is_number(spec.damage.hit) and not Damage.uncertain?(attack.ctx) and not Damage.missing_rolls?(attack) and
        not spec.damage.unsupported_links and not out.blade_limit and
        not (out.blade_contacts > 0 and is_nil(out.blade_damage)) and
        not (is_map(spec.damage.viper) and spec.damage.viper.unverified > 0)

    measured = if known, do: %{damage: out.total, opening_damage: out.opening, sustained: out.sustain}, else: %{}
    {final, units |> Map.put(:attacks, out.attacks) |> Map.merge(measured)}
  end

  defp limit_reason(%{blade_issue: reason}, _, _) when is_binary(reason), do: reason

  defp limit_reason(_, %{blades: %{cost: nil}}, _) do
    "Blade Vortex needs a measured channel cost in the detailed combat comparison."
  end

  defp limit_reason(_, _, timeline), do: timeline.stopped
end
