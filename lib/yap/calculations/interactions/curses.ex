defmodule Yap.Calculations.Interactions.Curses do
  @moduledoc false

  alias Yap.Builds.Skills
  alias Yap.Calculations.Interactions.Resources
  alias Yap.Gems.Scaling
  alias Yap.Trees
  alias Yap.Calculations.Mechanics.{Checks, Parameters}
  import Yap.Calculations.Interactions.Context

  @death "ViciousHexSupportPlayer"
  @removal "SupportImpendingDoomTwoPlayer"
  @ground "SupportDoedresUndoingPlayer"
  @focus "SupportFocusedCursePlayer"
  @focus_key "SupportGemFocusedCurse"

  def applies?(ctx), do: Enum.any?(Checks.curses(), &skill(ctx, &1))
  defp curses(ctx), do: for(id <- Checks.curses(), row = ctx.skills[id], do: row)
  def kills?(ctx), do: Enum.any?(curses(ctx), &linked(&1, @death))

  def fields(ctx) do
    removals =
      if ctx.scenario != :opening and Enum.any?(curses(ctx), &linked(&1, @removal)) do
        [field(:removals, "Confirmed curse removals from the burst", 1, 0..300)]
      else
        []
      end

    Resources.fields(ctx) ++ removals
  end

  def evaluate(ctx, values) do
    Enum.map(curses(ctx), &cast(ctx, &1, values))
  end

  defp cast(ctx, row, values) do
    with true <- Checks.curse?(row.main),
         time when is_integer(time) <- value(row.main, "base_skill_effect_duration", row.rank),
         true <- checked_links?(row),
         %{} = burst <- Resources.burst(ctx, values, row) do
      focused = not is_nil(linked(row, @focus))
      instant = unique?(ctx, "Windscream")
      delay = delay(ctx, instant, row)

      duration =
        time / 1000 * duration(ctx, row, :curse_duration) *
          multiplier(row, "support_impending_doom_curse_duration_+%_final")

      zones =
        if zone?(row),
          do: min(burst.paid, support(row, "maximum_curse_zones_allowed") + support(row, :extra_limit)),
          else: 0

      ground = Parameters.read(linked(row, @ground))
      toads = if ground, do: zones * ground.toads_per_zone, else: 0
      {trigger, events, reason} = trigger(ctx, row, values, burst, delay, duration)

      summary =
        cond do
          burst.paid == 0 -> "Cannot pay for the first cast"
          delay == 0 -> "Instant activation · #{number(duration)} s duration"
          true -> "#{seconds(delay)} s activation · #{number(duration)} s duration"
        end

      lines =
        [
          if(instant, do: "Windscream removes the delay, including the penalty from Whispers of Doom."),
          if(not instant and stat(ctx, :hex_master) == 1, do: "Whispers of Doom doubles the delay."),
          if(not instant and focused, do: "Focused Curse halves the delay after passive modifiers."),
          alternative(ctx, row, delay, focused),
          reason,
          if(zones > 0,
            do: "This burst can create #{zones} curse areas. Leaving and re-entering an area can reapply the curse."
          ),
          if(toads > 0,
            do:
              "With Doedre’s Undoing each area can spawn a Witchtoad every #{seconds(ground.spawn_ms)} s up to #{ground.toads_per_zone}. A leap must land to trigger Dark Consequences."
          ),
          if(has?(ctx, :only_fire) and (toads > 0 or trigger != nil),
            do: "Avatar of Fire prevents unconverted chaos damage. Trigger events do not prove damage."
          )
        ] ++ Resources.lines(ctx, burst)

      result(row.key, row.name, summary, lines, %{
        delay: delay,
        duration: duration,
        trigger: trigger,
        events: events,
        zones: zones,
        toads: toads,
        burst: burst
      })
    else
      {:error, reason} -> unavailable(row.key, row.name, reason)
      _ -> unavailable(row.key, row.name, row.reason || "Check curse timing and support effects on this export.")
    end
  end

  defp zone?(row) do
    support(row, "curse_apply_as_curse_zone") == 1 and support(row, "maximum_curse_zones_allowed") == 2
  end

  defp checked_links?(row) do
    Enum.all?([@death, @removal, @ground, @focus], fn id ->
      case linked(row, id) do
        nil ->
          true

        effect ->
          parts = row.supports[id]

          Checks.distinct?(parts) and Checks.support?(effect, Map.new(parts, &{&1["id"], &1})) and
            (id != @ground or zone?(row))
      end
    end)
  end

  defp seconds(ms), do: Float.round(ms / 1000, 3) |> Float.to_string()

  defp delay(_, true, _), do: 0

  defp delay(ctx, false, row) do
    base = Parameters.read(row.main).base_delay_ms * max(0, 100 + stat(ctx, :curse_delay)) / 100
    adjusted = if stat(ctx, :hex_master) == 1, do: base * 2, else: base

    adjusted * multiplier(row, "support_focus_curse_curse_delay_+%_final") *
      multiplier(row, :ritual_delay)
  end

  defp alternative(_, _, delay, _) when delay == 0, do: nil
  defp alternative(_, _, _, true), do: nil

  defp alternative(ctx, row, delay, false) do
    # Fit the proposed support against all existing sockets, including
    # alternate sets and exclusive supports, before quoting a difference.
    rows =
      Enum.map(ctx.rows, fn
        %{"id" => key} = s when key == row.key -> Map.update!(s, "supports", &(&1 ++ [@focus_key]))
        other -> other
      end)

    with %{"id" => id} <- ctx.gems[@focus_key],
         {:ok, tree} <- Trees.fetch(ctx.input.tree_revision),
         true <- Skills.valid?(tree, ctx.gems, %{"skills" => rows, "allocated" => ctx.input.passives}),
         [effect] <- Scaling.reviewed(ctx.input.scaling_revision, [id])[id]["effects"],
         %{curse_delay_percent: -50} <- Parameters.read(effect),
         120 <- effect["static"]["cost_multiplier"] do
      "Focused Curse fits this row. It would leave #{seconds(delay / 2)} s delay with a 120% cost multiplier."
    else
      _ -> nil
    end
  end

  defp trigger(ctx, row, values, burst, delay, duration) do
    cond do
      linked(row, @death) ->
        # A burst is paid together. Recasting an ordinary curse immediately
        # on the same pack does not create sequential duration windows.
        covered = min(duration, max(0, 30 - delay / 1000))
        n = if burst.paid == 0, do: 0, else: floor(Map.get(values, :kills, 0) * covered)

        {:death, n,
         "Impending Doom needs a cursed enemy to die. Up to #{n} kills during one curse window could qualify before checking range and the 0.15 s cooldown."}

      linked(row, @removal) ->
        observed = Map.get(values, :removals, 0)

        n =
          cond do
            burst.paid == 0 or delay >= 30_000 -> 0
            ctx.scenario == :boss and not zone?(row) -> min(burst.paid, observed)
            true -> observed
          end

        {:removal, n,
         "Imminent Doom needs a curse to end. #{n} removals could trigger Doom Blast within 0.4 s, including against a lone boss."}

      true ->
        {nil, 0, nil}
    end
  end
end
