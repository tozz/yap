defmodule Yap.Calculations.Fight.Attack do
  @moduledoc """
  Reuse Combat's player timeline when the lead is an independent attack.
  Only quote damage when the hit and its supports have a complete model.
  Other active skills, conditional procs and allies are outside this run.
  """
  alias Yap.Calculations.Combat.{Attack, Damage, Output, Settings, Thunder, Timeline}
  alias Yap.Calculations.Fight.Clock

  def prepare(ctx, key, values, focus \\ %{}) do
    with %{row: %{} = row} = selected <- Attack.select(ctx, key),
         fields = Settings.fields(selected, selected, true),
         {:ok, defaults} <- Settings.parse(fields, %{}),
         options =
           defaults
           |> Map.merge(
             Map.take(values, [:target_armour, :target_elemental, :target_chaos, :dash_burst, :empowered, :burst_hand])
           )
           |> Map.merge(%{
             scenario: to_string(ctx.scenario),
             resources: "limited",
             attack_ms: values[:weapon_ms] || values.action_ms,
             assumed_speed: values[:assumed_speed] == true,
             shock_ms: values[:shock_ms] || 0,
             project_weapon: focus[:project_weapon] == true
           }),
         mode = if(selected.mechanic == :thunder and not Thunder.sequence?(focus[:order]), do: :plain, else: :full),
         %{cost: %{} = cost} = attack <- Attack.configure(selected, options, mode),
         %{} = action <- Clock.manual(ctx, %{row | rank: attack.rank}, values),
         true <- cost == action.cost,
         damage = Damage.prepare(attack, options),
         true <- attack.mechanic not in [:vortex, :decay] or (attack.use? and is_map(attack.setup)) do
      %{
        label: if(damage[:thunder], do: "Tempest Flurry → Siphoning Strike → Falling Thunder", else: row.name),
        metric: :attack,
        mechanic: if(attack.mechanic == :thunder and mode == :plain, do: :slam, else: attack.mechanic),
        stress: if(damage[:thunder], do: "The final strike fails to Shock.", else: "An extra 250 ms between attacks."),
        unit: if(damage[:thunder], do: :charged, else: unit(attack.mechanic)),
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

  defp limit(%{mechanic: type} = attack, damage, _) when type in [:thunder, :slam] do
    hand = attack.ctx.items["main" <> attack.ctx.input.weapon_set]

    source =
      case damage.model do
        :base -> "Projected from an unmodified #{hand.name}. "
        :weapon -> "Uses displayed quarterstaff damage. "
        _ -> "Add displayed quarterstaff damage to measure hits. "
      end

    cycle =
      case damage.thunder do
        nil ->
          "One uncharged cone per slam. "

        %{shock: 0} ->
          "Four uninterrupted Flurry uses. Without Shock, Siphoning Strike grants no charge. Count one uncharged cone. "

        %{shock: duration, charge_ms: charge} ->
          "Four uninterrupted Flurry uses. Assume the final hit Shocks for #{duration} ms. " <>
            "Siphon the same enemy before it expires. Spend the charge within #{charge / 1000} s. " <>
            "Count one shockwave on consumption, then one charged projectile or the uncharged cone. "
      end

    (damage.reason || source) <>
      " " <> cycle <> "Excludes critical hits, Rage, distance bonuses and random charge effects."
  end

  defp limit(attack, damage, options) do
    timing =
      if options.assumed_speed do
        "Check speed rolls or enter the measured attack time to compare damage. "
      else
        ""
      end

    action =
      case attack.mechanic do
        :decay ->
          "Assume Herald of Chayula rank #{options.herald} and no Decay cap. " <>
            "Try Dreamer’s Wrath after #{options.cycle} attacks. Its cast takes #{attack.proof.cast_ms} ms. "

        :vortex ->
          hits =
            if damage.vortex.copies == 0,
              do: "No copies reach the target",
              else: "Assume one copy hits per interception"

          "Place rank #{options.vortex} Blazing Vortex before shooting. " <>
            "#{hits} at #{options.distance} m. Check your bow’s rank in Combat. "

        _ ->
          ""
      end

    contacts = if damage.contacts == 1, do: "one contact", else: "#{damage.contacts} contacts"

    Yap.Calculations.Fight.Projection.note(attack.ctx) <>
      timing <>
      action <>
      "Count #{contacts} per attack. " <>
      if(damage[:breaker],
        do: "Armour Break applies after contact. Proximity and Rage bonuses are excluded.",
        else: "Only listed sources enter the damage subtotal."
      )
  end

  def run(spec, clock, mode) do
    {attack, damage} =
      case {mode, spec.unit} do
        {:stress, :charged} -> {spec.attack, put_in(spec.damage, [:thunder, :shock], 0)}
        {:stress, _} -> {%{spec.attack | ms: spec.attack.ms + 250}, spec.damage}
        _ -> {spec.attack, spec.damage}
      end

    timeline = Timeline.run(attack, damage, spec.options, clock)
    out = Output.evaluate(attack, damage, timeline, spec.options, :player)
    spent = Map.merge(clock.spent, timeline.cost, fn _, n, m -> n + m end)

    final = %{
      clock
      | actions: clock.actions + out.actions,
        spent: spent,
        opening: clock.opening || if(out.actions > 0, do: List.first(String.split(spec.label, " → "))),
        waits: clock.waits + timeline.cost_wait,
        cooldown_wait: clock.cooldown_wait + timeline.cooldown_wait,
        stopped: limit_reason(attack, spec.damage, timeline)
    }

    units =
      case spec.unit do
        :burst -> %{count: out.bursts, first_ms: out.first_burst}
        :copy -> %{count: out.copies, first_ms: out.first_copy}
        :attack -> %{count: out.attacks, first_ms: out.first_attack}
        :charged -> %{count: out.charged, first_ms: out.first_charged, slams: out.slams, charges: out.charges}
      end

    priced = is_nil(attack.blade_issue) and (is_nil(spec.damage.blades) or is_map(spec.damage.blades.cost))

    known =
      priced and not spec.options.assumed_speed and is_number(spec.damage.hit) and not Damage.uncertain?(attack.ctx) and
        not Damage.missing_rolls?(attack) and
        not spec.damage.unsupported_links and not out.blade_limit and
        not (out.blade_contacts > 0 and is_nil(out.blade_damage)) and
        not (is_map(spec.damage.viper) and spec.damage.viper.unverified > 0)

    measured =
      if known do
        %{
          damage: out.total,
          opening_damage: out.opening,
          sustained: out.sustain,
          basis: if(get_in(attack.ctx, [:projection, :hand]), do: :base, else: damage.model),
          sources: out.sources,
          poison: out.poison
        }
      else
        %{}
      end

    # The opening action may have spent Mana and delayed the first
    # attack. Preserve that starting pool for marginal poison prices.
    measured =
      if mode == :normal and attack.mechanic == :viper and known do
        Map.put(measured, :after_setup, Map.take(clock, [:pool, :now]))
      else
        measured
      end

    resources = %{
      attacks: out.attacks,
      breaks: out.breaks,
      minimum_life: floor(timeline.minimum_life),
      mana_shortfall_ms: timeline.mana_shortfall_ms
    }

    {final, units |> Map.merge(resources) |> Map.merge(measured)}
  end

  defp limit_reason(%{blade_issue: reason}, _, _) when is_binary(reason), do: reason

  defp limit_reason(_, %{blades: %{cost: nil}}, _) do
    "Blade Vortex needs a measured channel cost in the detailed combat comparison."
  end

  defp limit_reason(_, _, timeline), do: timeline.stopped
end
