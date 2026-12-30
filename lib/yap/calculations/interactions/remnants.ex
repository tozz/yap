defmodule Yap.Calculations.Interactions.Remnants do
  @moduledoc """
  A kill, immobilisation, hit, Remnant spawn and pickup are different
  events. Fractional counts are expectations. Only pickups in the window
  can restore resources or offer a trigger.
  """

  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.Checks
  alias Yap.Gems.Scaling

  @mana "ManaRemnantsPlayer"
  @life "LifeRemnantsPlayer"
  @ward "Metadata/Items/Gems/SkillGemRemnantsOfKalguur"
  @explosion "Metadata/Items/Gems/SkillGemExplosiveTransmutation"

  def applies?(ctx), do: source(ctx, @life) || skill(ctx, @mana) || ctx.ward || grasp(ctx)
  def kills?(ctx), do: source(ctx, @life) || skill(ctx, @mana) || ctx.ward

  def consider(ctx, params) do
    offered = skill(ctx, "WhirlingBladesPlayer") && ctx.scenario != :opening && not has?(ctx, :no_spirit)
    trial = offered && is_map(params) && params["ward"] == "1"
    Map.merge(ctx, %{offer_ward: offered, ward: trial})
  end

  def fields(%{scenario: :opening}), do: []

  def fields(ctx) do
    [
      field(:collect, "Pickups reached (%)", 100, 0..100),
      field(:delay, "Seconds to reach a Remnant", 1, 0..15),
      if(grasp(ctx), do: field(:grasp, "Grasp of Darkness explosions in 30 s", 0, 0..30)),
      if(source(ctx, @life), do: field(:hit_gap, "Seconds between hits (0 for none)", 1, 0..30)),
      if(skill(ctx, @mana), do: field(:afflicted, "Seconds enemies have an elemental ailment", 0, 0..30)),
      if(ctx.ward && not has?(ctx, :no_immobilise),
        do: field(:immobilise, "Immobilisations spaced at least 3 s apart", 0, 0..10)
      )
    ]
    |> Enum.reject(&is_nil/1)
  end

  def evaluate(ctx, values) do
    [life(ctx, values), reservoir(ctx), mana_remnants(ctx, values), ctx.darkness_pickups, hypothetical(ctx, values)]
    |> Enum.reject(&is_nil/1)
  end

  defp reservoir(ctx) do
    parts = ctx.providers["LeechBearerPlayer"]

    if source(ctx, @life) && Checks.reservoir?(parts) do
      title = "Blood Reservoir"

      cond do
        has?(ctx, :no_damage_over_time) or has?(ctx, :only_fire) ->
          unavailable(:blood_reservoir, title, "Physical damage over time is blocked.")

        true ->
          cap = value(hd(parts), "leech_bearer_maximum_stored_physical_damage", ctx.rank)

          result(
            :blood_reservoir,
            title,
            "Up to #{cap} blood stored at rank #{ctx.rank}",
            [
              if has?(ctx, :leech_only) do
                "Vaal Pact allows recovery from leech alone. Life Remnants cannot supply recovery for storage."
              else
                "Store recovery from leech and Life Remnants while active. Actual storage depends on recovery."
              end,
              "Release near enemies for unscalable physical damage over time. Base duration is four seconds. No recovery or release frequency is assumed."
            ],
            %{capacity: cap, base_duration_ms: 4000, status: :conditional}
          )
      end
    end
  end

  defp life(ctx, values) do
    if effect = source(ctx, @life) do
      with true <- Checks.life_remnants?(effect),
           raw when is_integer(raw) <- value(effect, "life_remnants_gain_per_globe", ctx.rank) do
        trials = fn seconds -> opportunities(seconds, values[:hit_gap], 3) + kills(values, seconds) / 4 end

        report(
          ctx,
          values,
          :life_remnants,
          "Life",
          raw,
          trials,
          "A hit can generate one every 3 s. Kills have a separate 25% chance."
        )
      else
        _ -> unavailable(:life_remnants, "Life Remnants", "Check the granted skill’s pickup rules.")
      end
    end
  end

  defp mana_remnants(ctx, values) do
    if effect = skill(ctx, @mana) do
      with true <- reserved?(ctx, @mana),
           true <- Checks.mana_remnants?(effect),
           true <-
             not has?(ctx, :no_mana) or support(ctx.skills[@mana], :remnant_to_allies) == 1,
           raw when is_integer(raw) <- value(effect, "mana_remnants_mana_gain_per_globe", ctx.skills[@mana].rank) do
        trials = fn window ->
          seconds = min(window, values[:afflicted] || 0)
          opportunities(seconds, values[:critical], 2) + kills(values, seconds) / 4
        end

        condition =
          if has?(ctx, :no_elemental_ailments),
            do: "An ally must supply the elemental ailment.",
            else: "Only enemies with elemental ailments qualify."

        report(
          ctx,
          values,
          :mana_remnants,
          "Mana",
          raw,
          trials,
          "#{condition} Critical hits can generate one every 2 s and kills have a 25% chance."
        )
      else
        _ -> unavailable(:mana_remnants, "Mana Remnants", "Check Mana, gem level and the 30 Spirit reservation.")
      end
    end
  end

  defp valid?(effect), do: constant?(effect, "base_remnant_duration_ms", 8000)

  defp kills(values, seconds), do: Map.get(values, :kills, 0) * seconds

  # Treat repeated events as evenly spaced from t=0. An ineligible
  # hit does not move the time when another Remnant can be generated.
  defp opportunities(_, nil, _), do: 0
  defp opportunities(_, 0, _), do: 0

  defp opportunities(seconds, gap, cooldown) do
    period = Integer.ceil_div(cooldown, gap) * gap
    Integer.ceil_div(seconds, period)
  end

  defp report(ctx, values, key, label, base, trials, condition) do
    row = if key == :mana_remnants, do: ctx.skills[@mana]
    p = pickup(ctx, values, trials, row, base, 8)
    blocked = key == :life_remnants and has?(ctx, :leech_only)
    p = if blocked, do: %{p | gain: 0, total: 0}, else: p
    recipient = if p.allies, do: " to nearby allies", else: ""

    result(
      key,
      "#{label} Remnants",
      "#{number(p.collected)} expected pickups · #{number(p.gain)} #{label}#{recipient}",
      [
        condition,
        if blocked do
          "Vaal Pact prevents Life recovery from Remnants. Pickups can still occur."
        else
          "#{number(p.spawned)} expected before collection. Collect within 8 s for #{p.amount} #{label} each."
        end,
        if(p.allies,
          do: "Selfless Remnants redirects the entire gain to allies in Presence. The player receives none."
        ),
        if(p.delay > 0,
          do: "The effect follows pickup by #{p.delay} s. Only #{number(p.paid)} expected effects arrive within 30 s."
        ),
        "Pickups are separate from steady recovery and cast budgets. Overflow limits and returning Remnants are excluded."
      ],
      p
    )
  end

  defp pickup(ctx, values, trials, row, base, duration) do
    seconds = if ctx.scenario == :opening, do: 0, else: 30
    travel = Map.get(values, :delay, 0)
    window = if travel < duration, do: max(0, seconds - travel), else: 0
    delay = div(support(row, :remnant_delay_ms), 1000)
    effect = stat(ctx, :remnant_effect) + support(row, :remnant_effect)
    amount = div(base * (100 + effect), 100)
    extra = stat(ctx, :additional_remnant) + support(row, :extra_remnant)
    spawns = (100 + extra) / 100
    collected = spawns * Map.get(values, :collect, 0) / 100
    duplicate = (100 + stat(ctx, :duplicate_pickup)) / 100
    allies = support(row, :remnant_to_allies) == 1
    paid = trials.(max(0, window - delay)) * collected
    gain = paid * amount * duplicate

    %{
      spawned: trials.(seconds) * spawns,
      collected: trials.(window) * collected,
      amount: amount,
      delay: delay,
      paid: paid,
      allies: allies,
      gain: gain,
      total: if(allies, do: 0, else: gain)
    }
  end

  # Grasp is the same secondary effect on several different skills. Use
  # one chosen provider for an observed stream, never add their counts.
  defp grasp(ctx) do
    Enum.find_value(~w(BladeOfNightPlayer DuplicityPlayer NullTrapThrowPlayer), fn key ->
      with %{reason: nil} = row <- ctx.skills[key],
           %{} = effect <- Enum.find(row.effects, &(&1["id"] == "EngulfedInDarknessPlayer")),
           true <- constant?(effect, "base_skill_effect_duration", 6000),
           true <- constant?(effect, "base_remnant_duration_ms", 12000),
           true <- String.contains?(effect["active_skill"]["description"] || "", "grants 3 [Darkness] when collected") do
        row
      else
        _ -> nil
      end
    end)
  end

  def darkness(ctx, values) do
    if row = grasp(ctx) do
      count = Map.get(values, :grasp, 0)
      trials = fn seconds -> Integer.ceil_div(count * seconds, 30) end
      p = pickup(ctx, values, trials, row, 3, 12)
      cloak = stat(ctx, :darkguard_stacks)
      timing = Map.get(values, :delay, 0) + p.delay
      schedule = schedule(p, count, timing)
      recipient = if p.allies, do: " for allies", else: ""

      result(
        :grasp,
        "Grasp of Darkness",
        "#{number(p.collected)} expected pickups · #{number(p.gain)} Darkness#{recipient} before the cap",
        [
          "#{row.name} can apply the debuff for 6 s before modifiers. Kill or immobilise the target or consume the debuff to trigger an explosion.",
          "Each explosion leaves a Remnant for 12 s. Collect it for #{p.amount} Darkness. Only confirmed explosions count.",
          if(cloak > 0, do: "Dark Fortune also grants #{cloak} Shadowcloak per pickup."),
          if(p.allies, do: "Selfless Remnants gives the resource to allies instead of the player."),
          if(skill(ctx, "EclipsePlayer") && map_size(schedule) > 0,
            do: "Eclipse includes these expected pickups at regular intervals. Exclude them from other Darkness gains."
          )
        ],
        Map.merge(p, %{schedule: schedule, cloak: cloak})
      )
    end
  end

  defp schedule(%{total: n}, _, _) when n == 0, do: %{}

  defp schedule(p, count, delay) do
    # Match the tenths-of-a-second clock used by Eclipse. Include delayed
    # pickups only once, with a proportional gain for partial collection.
    for i <- 0..(count - 1)//1,
        t = div(i * 300, count) + delay * 10,
        t < 300,
        into: %{},
        do: {max(1, t), p.total / ceil(count * (30 - delay) / 30)}
  end

  # Both effects exist in scaling but have no selectable source in these
  # exports. A player can explore them in isolation, never grant them.
  defp hypothetical(%{ward: true} = ctx, values) do
    data = Scaling.reviewed(ctx.input.scaling_revision, [@ward, @explosion])

    with [%{"id" => "MetaRemnantsOfKalguurPlayer"} = ward | _] <- data[@ward]["effects"],
         [
           %{"id" => "ExplosiveTransmutationPlayer"} = trigger,
           %{"id" => "TriggeredExplosiveTransmutationExplosionPlayer"} = blast | _
         ] <- data[@explosion]["effects"],
         true <- valid?(ward),
         amount when is_integer(amount) and amount > 0 <- value(ward, "ward_remnants_gain_per_globe", ctx.rank),
         cost when is_integer(cost) and cost > 0 <- blast["per_level"][to_string(ctx.rank)]["costs"]["Ward"],
         30 <- ward["static"]["reservations"]["spirit"],
         30 <- trigger["static"]["reservations"]["spirit"],
         true <-
           String.contains?(
             trigger["active_skill"]["description"] || "",
             "picking up [Remnant|Remnants] [Trigger|Triggers]"
           ),
         %{"cooldown" => 500, "stored_uses" => 5} <- blast["static"],
         true <- constant?(ward, "ward_remnants_chance_to_spawn_orb_on_killing_enemy_%", 25),
         true <- constant?(ward, "ward_remnants_chance_to_spawn_remnant_on_immobilise_%", 50),
         true <- constant?(ward, "ward_remnants_spawn_remnant_on_immobilise_cooldown_ms", 3000) do
      trials = fn seconds ->
        min(values[:immobilise] || 0, Integer.ceil_div(seconds, 3)) / 2 + kills(values, seconds) / 4
      end

      p = pickup(ctx, values, trials, nil, amount, 8)

      result(
        :kalguur,
        "Hypothetical · Remnants of Kalguur",
        "#{number(p.spawned)} expected spawns · #{number(p.collected)} pickups",
        [
          "No verified provider on this build. The two skills would reserve 60 more Spirit together. Neither is added to the plan.",
          "25% per kill and 50% per spaced immobilisation. Only collecting a Remnant within 8 s can trigger Explosive Transmutation.",
          "At rank #{ctx.rank}, each pickup grants #{p.amount} Ward. Each explosion separately costs #{cost} Ward before modifiers.",
          "The explosion has a 0.5 s cooldown and five stored uses. Simultaneous pickups may exceed them. No damage is credited."
        ],
        Map.put(p, :cost, cost)
      )
    else
      _ -> unavailable(:kalguur, "Hypothetical · Remnants of Kalguur", "The pinned data does not verify this pair.")
    end
  end

  defp hypothetical(_, _), do: nil
end
