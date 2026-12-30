defmodule Yap.Calculations.Interactions.Resources do
  @moduledoc """
  A short burst of one spell from full pools. Pay each cost together or
  stop, apply a post-mitigation hit, then two seconds of Mana recovery.
  No Remnants, triggered damage, or conditional recovery are pre-credited.
  """

  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Interactions.Timing
  alias Yap.Calculations.Mechanics.{Support, Uses, Values}

  @archmage "ArchmagePlayer"
  @spells Uses.burst_spells()

  def applies?(ctx), do: Enum.any?(@spells, &skill(ctx, &1))
  def kills?(_ctx), do: false

  def evaluate(ctx, values) do
    for id <- @spells, row = ctx.skills[id] do
      with true <- Uses.burst?(row.main, row.rank),
           %{} = p <- burst(ctx, values, row) do
        summary =
          if p.paid == 0 do
            "Cannot pay for the first cast"
          else
            "#{p.paid} of #{p.asked} casts · #{describe(p.cost)} each"
          end

        result(row.key, row.name, summary, lines(ctx, p), p)
      else
        {:error, reason} -> unavailable(row.key, row.name, reason)
        _ -> unavailable(row.key, row.name, row.reason || "Check the upfront spell cost on this export.")
      end
    end
  end

  def life_field(ctx) do
    if not has?(ctx, :fixed_life), do: field(:life, "Player maximum Life", ctx.report.ratings.life, 1..999_999)
  end

  def life(ctx, values) do
    if has?(ctx, :fixed_life), do: 1, else: Map.get(values, :life, ctx.report.ratings.life)
  end

  # Unknown recovery can sustain an expensive skill. It cannot cover a
  # positive Life payment when maximum Life itself is fixed at one.
  def payable(_, {:error, _} = error), do: error

  def payable(ctx, %{life: life}) do
    if life > 0 and has?(ctx, :fixed_life) do
      {:error, "A Life cost cannot be paid with one maximum Life."}
    else
      :ok
    end
  end

  # A fallback can require a skill without a dedicated encounter projection.
  # Check the player's manual sockets at their actual ranks. Leave unknown
  # costs, triggered effects and the Squire's own attacks out of this check.
  def check_skills(input, %{totals: %{fixed_life: n}} = report, rows, gems) when n > 0 do
    ctx = build(input, report, rows, gems, [])

    Enum.find_value(ordered_skills(ctx), :ok, &payment_problem(ctx, &1))
  end

  def check_skills(_, _, _, _), do: :ok

  defp payment_problem(ctx, %{reason: nil, main: %{"active_skill" => %{"is_manually_casted" => true}}} = row) do
    types = row.main["active_skill"]["types"] || []
    costs = Values.costs(row.main, row.rank)

    kind =
      cond do
        "Attack" in types -> :attack
        "Spell" in types -> :spell
        true -> :skill
      end

    with true <- Map.get(row.checked.stats, "supported_skill_is_triggered", 0) <= 0,
         %{} = upfront <- split(ctx, row, costs["Mana"] || 0, 0, kind, costs["Life"] || 0),
         %{} = ongoing <- split(ctx, row, costs["ManaPerMinute"] || 0, 0, kind, costs["LifePerMinute"] || 0) do
      if floor(upfront.life + 1.0e-8) > 0 or ongoing.life > 0 do
        {:error, {:blocked, "#{row.name} costs Life. You cannot pay that cost with one maximum Life."}}
      end
    else
      {:error, reason} -> {:error, {:blocked, "#{row.name} · #{reason}"}}
      _ -> nil
    end
  end

  defp payment_problem(_, _), do: nil

  def fields(ctx) do
    [
      life_field(ctx),
      if(not has?(ctx, :no_mana), do: field(:mana, "Player maximum Mana", 1000, 1..999_999)),
      if(ctx.scenario != :opening, do: field(:casts, "Casts in one burst", 3, 1..30)),
      if(ctx.scenario != :opening,
        do: field(:damage, "Incoming hit after mitigation and Energy Shield", 500, 0..999_999)
      ),
      if(ctx.scenario != :opening and not has?(ctx, :no_mana),
        do: field(:recovery, "Mana recovered per second before Mind Over Matter", 0, 0..99999)
      )
    ]
    |> Enum.reject(&is_nil/1)
  end

  def burst(ctx, values, row) do
    with base when is_integer(base) and base > 0 <- mana(row.main, row.rank),
         {:ok, extra} <- archmage(ctx, values),
         true <- is_nil(row.reason),
         %{} = costs <- cost(ctx, row, base, extra) do
      result = pay(ctx, values, costs, Timing.recharge(ctx, row))
      Map.merge(result, %{cost: costs, base: base, extra: extra, rank: row.rank})
    else
      {:error, _} = error -> error
      _ -> nil
    end
  end

  defp archmage(ctx, values) do
    effect = skill(ctx, @archmage)

    if effect && reserved?(ctx, @archmage) && not has?(ctx, :no_mana) do
      case Values.ranked(effect, :mana_cost_permyriad, ctx.skills[@archmage].rank) do
        rate when is_integer(rate) -> {:ok, values.mana * rate / 10000}
        _ -> :error
      end
    else
      {:ok, 0}
    end
  end

  def cost(ctx, row, base, extra \\ 0) do
    rounded(split(ctx, row, base, extra))
  end

  def attack_cost(ctx, row, base) do
    rounded(split(ctx, row, base, 0, :attack))
  end

  # Placement is a skill payment. A channel pays the linked attack's
  # rate over time. Do not truncate it to an integer before integrating.
  def place_and_channel(ctx, placement, upfront, attack, rate, ms) do
    with %{} = placement_cost <- rounded(split(ctx, placement, upfront, 0, :skill)),
         %{} = per_minute <- split(ctx, attack, rate, 0, :attack) do
      channel = Map.new(per_minute, fn {pool, cost} -> {pool, cost * ms / 60_000} end)
      total = Map.merge(placement_cost, channel, fn _, n, m -> n + m end)
      %{placement: placement_cost, channel: channel, total: total}
    end
  end

  defp rounded({:error, _} = error), do: error
  defp rounded(cost), do: Map.new(cost, fn {k, value} -> {k, floor(value + 1.0e-8)} end)

  def continuous(ctx, base, seconds) do
    split(ctx, %{links: []}, base, 0)
    |> Map.new(fn {k, rate} -> {k, rate * seconds / 60} end)
  end

  def describe(%{mana: mana, life: life}) when life == 0, do: "#{number(mana)} Mana"
  def describe(%{mana: mana, life: life}) when mana == 0, do: "#{number(life)} Life"
  def describe(%{mana: mana, life: life}), do: "#{number(mana)} Mana and #{number(life)} Life"

  # Split the base cost before applying
  # resource-specific modifiers. A continuous Link pays per minute.
  defp split(ctx, row, base, extra, kind \\ :spell, life_cost \\ 0) do
    case Support.payment(row.links) do
      {:error, _} = error ->
        error

      payment ->
        types = row[:main]["active_skill"]["types"] || []
        channel = if "Channel" in types, do: stat(ctx, :channel_mana_efficiency), else: 0
        payment = %{payment | mana_efficiency: payment.mana_efficiency + channel}
        amounts(ctx, payment, base, extra, kind, life_cost)
    end
  end

  defp amounts(ctx, payment, base, extra, kind, life_cost) do
    transfer =
      if has?(ctx, :no_mana) do
        100
      else
        converted =
          stat(ctx, :cost_as_life) +
            if(kind == :spell, do: stat(ctx, :spell_cost_as_life), else: 0) +
            payment.transfer

        min(100, max(0, converted))
      end

    life = if stat(ctx, :base_life_per_mana) == 1, do: base, else: 0

    mana = (base + extra) * (100 - transfer) / 100
    life = life_cost + life + (base + extra) * transfer / 100

    general =
      stat(ctx, :cost_efficiency) + Map.get(ctx.totals, :cost_efficiency, 0) +
        if(kind == :attack, do: stat(ctx, :attack_cost_efficiency), else: 0)

    mana_eff = max(1, 100 + general + stat(ctx, :mana_cost_efficiency) + payment.mana_efficiency)
    life_eff = max(1, 100 + general)

    %{
      mana: mana * payment.factor * max(0, 100 - stat(ctx, :mana_cost_reduction)) / mana_eff,
      life: life * payment.factor * max(0, 100 + stat(ctx, :life_cost)) / life_eff
    }
  end

  defp pay(ctx, values, cost, cooldown) do
    casts = Map.get(values, :casts, 1)
    max_mana = Map.get(values, :mana, 0)
    life = life(ctx, values)
    uses = if cooldown, do: min(casts, cooldown.stored), else: casts
    paid = uses |> afford(cost.mana, max_mana) |> afford(cost.life, life - 1)
    mana = max_mana - cost.mana * paid
    remaining = life - cost.life * paid

    hit = Map.get(values, :damage, 0)
    shield = stat(ctx, :mana_shield) == 1
    harmony = stat(ctx, :harmony) == 1

    redirect =
      if shield or (harmony and mana > remaining) do
        100
      else
        min(100, stat(ctx, :mana_before_life))
      end

    diverted = min(mana, div(hit * redirect, 100))
    after_hit = max(0, remaining - (hit - diverted))
    recovered = Map.get(values, :recovery, 0) * if(shield, do: 1, else: 2)
    recovery = if after_hit > 0, do: min(recovered, max_mana - mana + diverted), else: 0

    %{
      asked: casts,
      cooldown: cooldown,
      paid: paid,
      after_burst: %{life: remaining, mana: mana},
      after_hit: %{life: after_hit, mana: mana - diverted},
      diverted: diverted,
      recovered: recovery,
      shield: shield,
      harmony: harmony,
      redirect: redirect
    }
  end

  defp afford(casts, cost, available) when cost > 0, do: min(casts, div(available, cost))
  defp afford(casts, _, _), do: casts

  def lines(ctx, p) do
    [
      "Estimated rank #{p.rank} cost per cast · #{describe(p.cost)}. #{p.base} base Mana" <>
        if(p.extra > 0, do: " plus #{number(p.extra)} from Archmage before other modifiers.", else: "."),
      if(stat(ctx, :base_life_per_mana) == 1,
        do: "Sanguimancy adds a Life cost based on the base Mana cost."
      ),
      if(p.cooldown, do: "#{p.cooldown.support} allows #{p.cooldown.stored} stored uses before waiting for recovery."),
      "From full pools #{p.paid} of #{p.asked} casts leave #{p.after_burst.mana} Mana and #{p.after_burst.life} Life.",
      if(ctx.scenario != :opening,
        do:
          "After the hit · #{p.after_hit.mana} Mana and #{p.after_hit.life} Life." <>
            if(p.after_hit.life > 0,
              do: " Recover #{p.recovered} Mana over the next 2 s.",
              else: " The hit is lethal in this example."
            )
      ),
      if(p.harmony and not p.shield and ctx.scenario != :opening,
        do: "Harmony Within checks whether current Mana exceeds current Life after the burst, before the hit."
      ),
      if(p.shield, do: "Mind Over Matter diverts #{p.diverted} damage to Mana and halves the recovery rate."),
      if(not p.shield and p.redirect > 0,
        do: "#{p.redirect}% of the hit can be taken from Mana before Life. Mana absorbs #{p.diverted} damage."
      ),
      "Tests this spell alone. Conditional cost modifiers, triggered costs, reserved Life and pickups are excluded."
    ]
  end
end
