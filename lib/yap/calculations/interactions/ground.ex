defmodule Yap.Calculations.Interactions.Ground do
  @moduledoc """
  Check one manually released stage and one possible eruption. The clock
  starts when the totem appears. The time of its hit is an observation,
  never a guaranteed attack rate, hit count or damage multiplier.
  """
  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Interactions.Resources
  alias Yap.Calculations.Mechanics.{Facts, Slams, Values}

  def find(ctx) do
    rows = ordered_skills(ctx)
    scaling = ctx.input.scaling

    for attack <- rows,
        Slams.candidate?(ctx.gems[attack.key]),
        %{produces: events} = release <- [read(ctx, attack.key)],
        :aftershock in events,
        link = terrain(ctx, attack),
        totem <- rows,
        totem.key != attack.key,
        "SummonsTotem" in (totem.main["active_skill"]["types"] || []),
        %{owner: :totem, consumes: [:jagged_ground]} = consumer <- [Facts.gem(totem.key, ctx.gems, scaling)] do
      %{attack: attack, release: release, link: link, totem: totem, consumer: consumer}
    end
    |> List.first()
  end

  defp terrain(ctx, attack) do
    reliable =
      Enum.find_value(attack.checked.links, fn key ->
        case read(ctx, key) do
          %{requires: [:aftershock], produces: [:jagged_ground]} = link -> link
          _ -> nil
        end
      end)

    gloves = ctx.items["gloves"]

    cond do
      reliable != nil ->
        reliable

      match?(%{reviewed: true}, gloves) and :slam_chance in gloves.flags and has?(ctx, :slam_chance) ->
        "unique:" <> key = gloves.id
        Facts.unique(gloves.id, ctx.input.gear["uniques"][key], gloves.flags, [], %{})

      true ->
        nil
    end
  end

  defp read(ctx, key) do
    gem = ctx.gems[key]
    Slams.socket(key, gem, ctx.input.scaling[gem["id"]])
  end

  def applies?(ctx), do: ctx.ground != nil
  def kills?(_), do: false

  def fields(%{scenario: :opening}), do: []

  def fields(ctx) do
    timing = ctx.ground.release.timing

    [
      Resources.life_field(ctx),
      if(not has?(ctx, :no_mana), do: field(:mana, "Player maximum Mana", 1000, 1..999_999)),
      field(:totem_age_ms, "Totem age when channelling starts (ms)", 0, 0..30_000),
      field(:channel_ms, "Observed channel time before release (ms)", timing.minimum_channel_ms, 0..30_000),
      field(
        :patch_delay_ms,
        "Milliseconds from release to first patch",
        timing.release_animation_ms + timing.aftershock_delay_ms,
        0..30_000
      ),
      field(:ground_hit_ms, "Milliseconds from fresh ground to a totem slam on it", 1000, 0..30_000)
    ]
    |> Enum.reject(&is_nil/1)
  end

  def evaluate(%{scenario: :opening, ground: setup}, _) do
    title = "Jagged Ground · #{setup.totem.name}"

    [
      result(
        event(setup),
        title,
        "No eruption on the first action",
        ["Place the totem and release a staged slam before the totem can trigger a fresh patch."],
        %{opportunity: false}
      )
    ]
  end

  def evaluate(ctx, values) do
    setup = ctx.ground
    title = "Jagged Ground · #{setup.totem.name}"

    with :ok <- usable(setup.attack),
         :ok <- usable(setup.totem),
         :ok <- trigger(ctx, setup.attack),
         rate when is_integer(rate) and rate > 0 <-
           Values.single_cost(setup.attack.main, setup.attack.rank, "ManaPerMinute"),
         cost when is_integer(cost) and cost > 0 <- Values.single_cost(setup.totem.main, setup.totem.rank),
         %{} = payment <- Resources.place_and_channel(ctx, setup.totem, cost, setup.attack, rate, values.channel_ms) do
      [project(ctx, values, setup, payment, title)]
    else
      {:error, reason} -> [unavailable(event(setup), title, reason)]
      _ -> [unavailable(event(setup), title, "Check the channel rate and the placement cost at these ranks.")]
    end
  end

  def event(%{link: %{source: {:unique, _}}}), do: :conditional_eruption
  def event(_), do: :ground_eruption

  defp trigger(ctx, attack) do
    cond do
      attack.checked.stats["cannot_create_jagged_ground"] == 1 ->
        {:error, "A support prevents this slam from creating Jagged Ground."}

      support(attack, :persistent_ground) > 0 ->
        {:error, "Persistent Ground prevents this patch from triggering."}

      stat(ctx, :directed_totem) > 0 ->
        {:error, "Cannons, Ready! requires an attack projectile. This check covers only placement and the slam."}

      has?(ctx, :ancestral_bond) and has?(ctx, :no_spirit) ->
        {:error, "Ancestral Bond requires a reservation for each totem. The build has no Spirit."}

      has?(ctx, :ancestral_bond) ->
        {:error, "Ancestral Bond adds a Spirit reservation per totem. Verify the reservation before placing it."}

      true ->
        :ok
    end
  end

  defp usable(%{reason: reason}) when is_binary(reason), do: {:error, reason}

  defp usable(row) do
    stats = row.checked.stats

    cond do
      Map.get(stats, "supported_skill_is_triggered", 0) > 0 or Map.get(stats, "base_deal_no_damage", 0) > 0 ->
        {:error, "Check that #{row.name} can be used manually and deal damage."}

      true ->
        :ok
    end
  end

  defp project(ctx, values, s, payment, title) do
    attack = s.attack
    totem = s.totem
    delay = s.release.timing.aftershock_delay_ms
    minimum = s.release.timing.minimum_channel_ms

    chance =
      if event(s) == :conditional_eruption do
        case ctx.totals[:ground_chance] do
          nil -> {s.link.modifies.chance_min, s.link.modifies.chance_max}
          roll -> {roll, roll}
        end
      end

    # The item creates its own patch. Global Jagged Ground modifiers
    # still apply, but the slam's linked supports do not.
    patch_ms =
      if chance do
        round(s.link.timing.duration_ms * max(0, 100 + stat(ctx, :jagged_ground_duration)) / 100)
      else
        round(s.link.timing.duration_ms * duration(ctx, attack, :jagged_ground_duration))
      end

    totem_ms = round(s.consumer.timing.duration_ms * duration(ctx, totem, :totem_duration))
    hit_ms = values.totem_age_ms + values.channel_ms + values.patch_delay_ms + values.ground_hit_ms

    paid =
      payment.total.mana <= Map.get(values, :mana, 0) and payment.total.life < Resources.spendable_life(ctx, values)

    failure =
      cond do
        values.channel_ms < minimum -> "Channel for at least #{minimum} ms before releasing."
        not paid -> "The starting pools cannot cover placement and the channel."
        values.ground_hit_ms >= patch_ms -> "The patch expires before the totem can use it."
        hit_ms >= totem_ms -> "The totem expires before the hit."
        hit_ms > 30_000 -> "The hit falls outside the 30 second check."
        true -> nil
      end

    facts = %{
      opportunity: is_nil(failure),
      additional_aftershocks: Map.get(ctx.totals, :additional_slam_aftershock, 0),
      paid: paid,
      payment: payment,
      host: attack.key,
      link: if(is_nil(chance), do: elem(s.link.source, 1)),
      chance: chance,
      provider: s.link.source,
      links: attack.checked.links,
      totem: totem.key,
      rank: attack.rank,
      auto_release_after_max_ms: s.release.timing.auto_release_after_max_ms,
      placement_rank: totem.rank,
      delay_ms: delay,
      patch_ms: patch_ms,
      totem_ms: totem_ms,
      hit_ms: hit_ms
    }

    lines = [
      damage_warning(ctx, s),
      if chance do
        {low, high} = chance
        roll = if low == high, do: "#{low}%", else: "#{low}–#{high}%"

        "Each Slam Aftershock has a #{roll} chance to create ground. Timing below assumes one patch formed. The gloves add 10% Surpassing chance for another Aftershock."
      end,
      if has?(ctx, :anchor_on_stun) and not has?(ctx, :melee_ranks) do
        "Testing the +3 melee skill level roll for cost. Enter the actual roll on your weapon."
      end,
      if facts.additional_aftershocks > 0 do
        "The equipped mace adds one Aftershock to your own slam. It does not add one to the totem or guarantee another hit."
      end,
      "Place #{totem.name} for #{Resources.describe(payment.placement)}. Channel #{attack.name} for #{values.channel_ms} ms at an estimated cost of #{Resources.describe(payment.channel)}.",
      "Assumes full pools, no recovery and at least one stored stage. Each released stage causes an Aftershock, up to #{s.release.modifies.max_stages} stages. Extra chance rolls are excluded.",
      "Channelling ends #{s.release.timing.auto_release_after_max_ms} ms after reaching maximum stages. Use your observed channel time.",
      "The default wait uses the #{s.release.timing.release_animation_ms} ms release animation plus the listed #{delay} ms Aftershock delay. Adjust it to your observed timing.",
      "#{s.link.name} leaves a patch for #{number(patch_ms / 1000)} s. The totem lasts #{number(totem_ms / 1000)} s from placement.",
      "Requires a living totem and a slam on that patch with the enemy still inside. No eruption damage or repeated hits are assumed."
    ]

    result(
      event(s),
      title,
      failure ||
        if(chance,
          do: "Conditional eruption · requires a ground roll",
          else: "One possible eruption · #{Resources.describe(payment.total)} total"
        ),
      lines,
      facts
    )
  end

  defp damage_warning(ctx, setup) do
    if Yap.Calculations.Synergies.Hit.fire_only?(ctx.report) do
      blocked =
        for skill <- [setup.attack, setup.totem], skill.checked.stats["deal_no_elemental_damage"] == 1, do: skill.name

      if blocked != [] do
        "Avatar of Fire allows only Fire damage. A support prevents #{Enum.join(blocked, " and ")} from dealing elemental damage."
      end
    end
  end
end
