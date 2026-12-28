defmodule Yap.Calculations.Interactions.Swarm do
  @moduledoc false

  import Yap.Calculations.Interactions.Context

  @queen "QueensProcessionReservationPlayer"
  @shade "ShadowIllusionPlayer"
  @scales "SirensScalesPlayer"

  def applies?(ctx), do: source(ctx, @queen) || source(ctx, @shade)
  def kills?(_ctx), do: false

  def fields(%{scenario: :opening}), do: []

  def fields(ctx) do
    [
      field(:sprint, "Seconds sprinting", 6, 0..30),
      if(source(ctx, @queen), do: field(:nearby, "Sprint seconds hitting nearby enemies", 6, 0..30)),
      if(source(ctx, @shade), do: field(:incoming, "Enemy hits taken while sprinting", 0, 0..100)),
      if(source(ctx, @queen) && source(ctx, @scales) && not has?(ctx, :no_mana),
        do: field(:scales, "Siren’s Scales rank (0 for off)", 0, 0..20)
      )
    ]
    |> Enum.reject(&is_nil/1)
  end

  def evaluate(ctx, values) do
    time = Map.get(values, :sprint, 0)
    contact = min(time, Map.get(values, :nearby, 0))
    incoming = if time > 0, do: Map.get(values, :incoming, 0), else: 0
    scales = scales(ctx, time, values)
    swarm = swarm(ctx, contact, scales)
    shade = shade(ctx, incoming, swarm)
    Enum.reject([swarm, shade], &is_nil/1)
  end

  defp scales(ctx, time, %{scales: rank}) when rank > 0 do
    effect = source(ctx, @scales)

    with false <- has?(ctx, :no_mana),
         n when is_integer(n) and n < 0 <- value(effect, "skill_physical_damage_taken_+", rank),
         cost when is_integer(cost) and cost > 0 <- value(effect, "skill_mana_degeneration_per_minute", rank) do
      %{flat: abs(n), drain: cost * time / 60}
    else
      _ -> nil
    end
  end

  defp scales(_, _, _), do: nil

  defp swarm(ctx, time, scales) do
    if skill = source(ctx, @queen) do
      more = if ctx.patch == "1.0.1", do: 300, else: 100

      with true <- constant?(skill, "base_cooldown_modifiable_repeat_interval_ms", 300),
           true <- constant?(skill, "cooldown_recovery_modifiers_also_apply_to_repeat_interval", 1),
           true <- constant?(skill, "self_hits_apply_heavy_stun", 1),
           true <- constant?(skill, "locust_dash_self_hit_stun_multiplier_+%_final", more),
           low when is_integer(low) <- value(skill, "active_skill_minimum_physical_self_damage_to_take", ctx.rank),
           high when is_integer(high) <- value(skill, "active_skill_maximum_physical_self_damage_to_take", ctx.rank) do
        speed = max(1, 100 + stat(ctx, "base_cooldown_speed_+%"))
        hits = div(time * 1000 * speed, 300 * 100)
        flat = if scales, do: scales.flat, else: 0
        range = {max(0, low - flat), max(0, high - flat)}

        summary =
          case hits do
            0 -> "No target hit during a sprint · no self-hits"
            _ -> "#{hits} possible self-hits · #{elem(range, 0)}–#{elem(range, 1)} Physical per hit"
          end

        result(
          :swarm,
          "Queen’s Procession",
          summary,
          [
            "Requires the Ritual unlock. Count one hit every #{number(30 / speed)} s of contact after cooldown recovery, regardless of how many targets are hit.",
            "Base self-hit at rank #{ctx.rank} is #{low}–#{high} Physical with #{more}% more Heavy Stun buildup. Stun thresholds, armour and interruptions are excluded.",
            if(scales,
              do:
                "Siren’s Scales subtracts #{flat} per hit if maintained. Allow #{number(scales.drain)} Mana over this sprint before regeneration."
            ),
            if(is_nil(source(ctx, @shade)), do: "Shadow Illusion needs an active Gloomform on this set.")
          ],
          %{hits: hits, base: {low, high}, range: range, more_stun: more, scales: scales}
        )
      else
        _ -> unavailable(:swarm, "Queen’s Procession", "Check the self-hit and stun rules for this export.")
      end
    end
  end

  defp shade(ctx, hits, swarm) do
    if effect = source(ctx, @shade) do
      explosion = source(ctx, "ExplodeShadowIllusionPlayer")

      if String.contains?(effect["active_skill"]["description"] || "", "[Hit] while [Sprint|Sprinting]") and
           constant?(explosion, "triggered_by_shadow_illusion_death", 1) and
           is_nil(explosion["static"]["cooldown"]) do
        possible = get_in(swarm, [:facts, :hits]) || 0

        result(
          :illusion,
          "Shadow Illusion",
          "#{hits} enemy hits while sprinting · #{possible} possible self-hit triggers",
          [
            "Gloomform can trigger an explosion on a hit while sprinting. Its dodge-roll Shade uses a separate cooldown.",
            if(possible > 0,
              do:
                "Whether a mitigated self-hit still triggers the explosion needs in-game verification. No explosion damage or stun immunity is assumed."
            )
          ],
          %{incoming: hits, conditional: possible}
        )
      else
        unavailable(:illusion, "Shadow Illusion", "The explosion trigger needs checking on this export.")
      end
    end
  end
end
