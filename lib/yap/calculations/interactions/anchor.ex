defmodule Yap.Calculations.Interactions.Anchor do
  @moduledoc """
  An observed Heavy Stun can start a delayed hit. Do not turn a Stun
  Buildup multiplier into a count of stunned enemies or free damage.
  """
  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Interactions.{Resources, Timing}
  alias Yap.Calculations.Mechanics.Checks
  alias Yap.Calculations.SkillRole

  def applies?(ctx), do: has?(ctx, :anchor_on_stun)
  def kills?(_), do: false

  def fields(%{scenario: :opening}), do: []

  def fields(ctx) do
    Resources.pools(ctx) ++
      [
        field(:stun_ms, "First Heavy Stun on a rare or unique (ms, 0 for none)", 0, 0..30_000),
        field(:stun_gap_ms, "Milliseconds between qualifying stuns (0 for one)", 0, 0..30_000)
      ]
  end

  def evaluate(ctx, values) do
    title = "Anchor Drop"
    effect = source(ctx, "AnchorDropPlayer")

    weapon =
      Enum.find_value(["main", "off"], fn slot ->
        item = ctx.items[slot <> ctx.input.weapon_set]
        if item && :anchor_on_stun in item.flags, do: item
      end)

    cond do
      is_nil(weapon) or not Checks.anchor?(effect) ->
        [unavailable(:anchor_drop, title, "Check the equipped mace and its trigger on this set.")]

      has?(ctx, :no_immobilise) or not eligible_attack?(ctx, values) ->
        [unavailable(:anchor_drop, title, "This set needs an attack that can finish a Heavy Stun.")]

      true ->
        [project(ctx, values, title, weapon)]
    end
  end

  defp eligible_attack?(ctx, values) do
    eligible =
      for {_, %{reason: nil} = skill} <- ctx.skills,
          Yap.Calculations.Chains.Validation.skill(ctx, skill) == :ok,
          Resources.affordable(ctx, skill, values) == :ok,
          into: MapSet.new(),
          do: skill.key

    skills = Enum.filter(ctx.input.skills, &(Path.basename(&1.id) in eligible))
    input = %{ctx.input | skills: skills, equipment: %{ctx.input.equipment | items: ctx.items}}
    Enum.any?(SkillRole.player_hits(input, ctx.totals, :heavy_stun), &("Attack" in &1))
  end

  defp project(ctx, values, title, weapon) do
    first = Map.get(values, :stun_ms, 0)
    gap = Map.get(values, :stun_gap_ms, 0)
    cooldown = Timing.granted(ctx, 2000, 0).cooldown_ms
    fall = 1500
    # The next eligible stun is the first observed one at or after
    # recovery. A delayed impact does not start the cooldown again.
    interval = if gap == 0, do: 30_001, else: Integer.ceil_div(cooldown, gap) * gap
    count = if first == 0, do: 0, else: 1 + div(30_000 - first, interval)
    hits = if count == 0 or first + fall > 30_000, do: 0, else: 1 + div(30_000 - first - fall, interval)

    summary =
      if count > 0,
        do: "#{count} triggers · #{hits} possible impacts in 30 s",
        else: "Requires a Heavy Stun on a rare or unique"

    result(
      :anchor_drop,
      title,
      summary,
      [
        "A qualifying Heavy Stun starts the trigger. Extra Stun Buildup does not guarantee a stun.",
        "The anchor lands #{fall} ms later and can Crush on hit. The target must still be there. Cooldown is #{cooldown} ms.",
        "The example uses a single charge. No kills, additional hits or damage are assumed."
      ],
      %{
        status: :conditional,
        weapon: weapon.id,
        triggers: count,
        impacts: hits,
        cooldown_ms: cooldown,
        fall_ms: fall,
        first_impact_ms: if(count > 0, do: first + fall)
      }
    )
  end
end
