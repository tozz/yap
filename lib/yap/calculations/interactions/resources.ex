defmodule Yap.Calculations.Interactions.Resources do
  @moduledoc """
  A short burst of one spell from full pools. Pay each cost together or
  stop, apply a post-mitigation hit, then two seconds of Mana recovery.
  No Remnants, triggered damage, or conditional recovery are pre-credited.
  """

  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Combat.{Pool, Speed}
  alias Yap.Calculations.Interactions.Timing
  alias Yap.Calculations.Mechanics.{Support, SupportStats, Uses, Values}
  alias Yap.Calculations.Progression
  alias Yap.Gems.Scaling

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

  # Costs based on maximum Life still use the full amount. Only the
  # unreserved portion is available to pay them.
  def spendable_life(ctx, values), do: Pool.available_life(ctx, values, life(ctx, values))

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
  # Include explicitly required grants at their effective rank. Incidental
  # grants and the Squire's attacks are not actions the player needs to pay.
  def check_skills(input, report, rows, gems, grants \\ [])

  def check_skills(input, report, rows, gems, grants) do
    if Map.get(report.totals, :fixed_life, 0) > 0 or Map.get(report.totals, :no_mana, 0) > 0 do
      ctx = build(input, report, rows, gems, [])
      Enum.find_value(actions(ctx, grants), :ok, &payment_problem(ctx, &1))
    else
      :ok
    end
  end

  # With both keystones required there is no payable Mana or Life pool.
  # Reject a paid action before routing hundreds of equipment and skill
  # variants. Leave free skills and reservations for the normal checks.
  def pinned_costs(%{fixed_life: life, no_mana: mana} = effects, rows, %{gems: gems, draft: d})
      when life > 0 and mana > 0 do
    ids = for row <- rows, key <- [row["id"] | row["supports"]], do: gems[key]["id"]
    scaling = Scaling.reviewed(d.gem_revision, Enum.uniq(ids))
    pools = %{totals: effects, stats: %{}}

    Enum.find_value(rows, :ok, fn row ->
      gem = gems[row["id"]]
      links = for key <- row["supports"], [link | _] <- [scaling[gems[key]["id"]]["effects"]], do: link

      with [main | _] = parts <- scaling[gem["id"]]["effects"],
           true <- length(links) == length(row["supports"]),
           false <- Enum.any?(links, &Values.constant?(&1, "supported_skill_is_triggered", 1)) do
        action = %{
          name: gem["name"],
          main: main,
          effects: parts,
          links: links,
          rank: Progression.rank(d.level) + SupportStats.levels(links),
          checked: %{stats: %{}},
          reason: nil
        }

        Enum.find_value(activations(action), &payment_problem(pools, &1))
      else
        _ -> nil
      end
    end)
  end

  def pinned_costs(_, _, _), do: :ok

  defp actions(ctx, grants) do
    granted =
      for grant <- grants,
          [main | _] = effects <- [ctx.providers[grant.effect]] do
        Map.merge(granted(main, ctx.rank), %{effects: effects, name: grant.name})
      end

    Enum.flat_map(ordered_skills(ctx) ++ granted, &activations/1)
  end

  defp granted(main, rank) do
    %{main: main, effects: [main], links: [], rank: rank, reason: nil, checked: %{stats: %{}}}
  end

  def granted_payment(ctx, effect, rank, values), do: payment(ctx, granted(effect, rank), values)

  # Never charge for turning on a persistent reservation. Its manual
  # activation can have a separate ranked cost. A command is optional
  # because the summoned minion can still act without it.
  defp activations(%{main: %{"active_skill" => %{"is_manually_casted" => true}}} = row), do: [row]

  defp activations(%{effects: [_ | rest]} = row) do
    for %{"active_skill" => %{"is_manually_casted" => true, "types" => types}} = part <- rest do
      if "CommandsMinions" in types do
        Map.merge(row, %{main: part, name: "Optional #{row.name} command", command: true})
      else
        %{row | main: part}
      end
    end
  end

  # A verified grant can make an otherwise legal skill unaffordable.
  # Test one action at full Life. Remnants and leech are conditional on
  # events *after* that first payment, so cannot finance it.
  def life_payments(input, report, rows, gems, grants \\ [])

  def life_payments(%{ascendancy: "Witch2", passives: %{"8415" => _}} = input, report, rows, gems, grants) do
    ctx = build(input, report, rows, gems, [])

    if stat(ctx, :base_life_per_mana) == 1 and source(ctx, "LifeRemnantsPlayer") != nil do
      payments =
        for row <- actions(ctx, grants),
            result = manual_payment(ctx, row),
            do: {row, result}

      check_life(payments, life(ctx, %{}))
    else
      {:error, :source}
    end
  end

  def life_payments(_, _, _, _, _), do: {:ok, []}

  defp check_life(payments, maximum) do
    result =
      Enum.reduce_while(payments, [], fn
        {%{name: name}, {:conditional, reason}}, notes ->
          {:cont, notes ++ ["#{name} · #{reason}"]}

        {%{name: name, command: true}, {:error, _}}, notes ->
          {:cont, notes ++ ["#{name} · Check the cost before commanding this minion."]}

        {%{name: name}, {:error, reason}}, _ ->
          {:halt, {:error, {:blocked, "#{name} · #{reason}"}}}

        {%{name: name} = row, {upfront, ongoing}}, notes ->
          minimum = minimum_cost(row, upfront, ongoing).life

          cond do
            minimum >= maximum and row[:command] ->
              {:cont, notes ++ ["#{name} · The command costs more Life than you can spend."]}

            minimum >= maximum ->
              {:halt, {:error, {:blocked, "#{name} costs #{number(minimum)} Life. You need more than that to use it."}}}

            true ->
              prices =
                [
                  if(upfront.life > 0, do: "#{upfront.life} Life per use"),
                  if(ongoing.life > 0, do: "#{number(ongoing.life / 60)} Life per second")
                ]
                |> Enum.reject(&is_nil/1)

              note = if prices != [], do: ["#{name} · " <> Enum.join(prices, " and ")], else: []
              {:cont, notes ++ note}
          end
      end)

    case result do
      {:error, _} = error ->
        error

      [] ->
        {:ok, []}

      notes ->
        {:ok,
         [
           "Sanguimancy at full Life (#{maximum}) · " <>
             Enum.join(notes, " · ") <>
             ". Check recovery between uses. No leech or Remnant pickups are assumed."
         ]}
    end
  end

  defp payment_problem(_, %{command: true}), do: nil

  defp payment_problem(ctx, row) do
    cond do
      has?(ctx, :no_mana) and row.main["id"] == "ManaTempestPlayer" ->
        {:error, {:blocked, "Mana Tempest ends when you run out of Mana. This build has no Mana."}}

      has?(ctx, :no_mana) and (value(row.main, "incinerate_minimum_fuel_to_use", row.rank) || 0) > 0 ->
        {:error, {:blocked, "#{row.name} needs fuel from spending Mana. This build has no Mana."}}

      has?(ctx, :fixed_life) ->
        one_life_problem(ctx, row)

      true ->
        nil
    end
  end

  defp one_life_problem(ctx, row) do
    case manual_payment(ctx, row) do
      {upfront, ongoing} when is_map(upfront) ->
        if upfront.life > 0 or ongoing.life > 0 do
          {:error, {:blocked, "#{row.name} costs Life. You cannot pay that cost with one maximum Life."}}
        end

      {:error, reason} ->
        {:error, {:blocked, "#{row.name} · #{reason}"}}

      _ ->
        nil
    end
  end

  # A sequence can allow recovery between two actions, but neither
  # action can spend more than its entire pool in one payment.
  def affordable(ctx, row, values, mana_modifier \\ 0) do
    available = if has?(ctx, :no_mana), do: 0, else: Map.get(values, :mana, 1000)
    spendable = spendable_life(ctx, values)

    with {upfront, ongoing} when is_map(upfront) <- payment(ctx, row, values, mana_modifier) do
      minimum = minimum_cost(row, upfront, ongoing)

      cond do
        minimum.life >= spendable or (ongoing.life > 0 and spendable <= 1) ->
          {:error, "#{row.name} needs more Life than you can spend."}

        minimum.mana > available or (ongoing.mana > 0 and available <= 0) ->
          {:error, "#{row.name} needs more Mana than you have."}

        true ->
          :ok
      end
    else
      nil -> :ok
      {:error, reason} -> {:error, "#{row.name} · #{reason}"}
      {:conditional, reason} -> {:error, "#{row.name} · #{reason}"}
      :error -> {:error, "Check the Mana cost of #{row.name}."}
    end
  end

  # A sequence must pay the same price as the individual skill check.
  # An unknown or automatic action is never a free manual cast.
  def payment(ctx, row, values, mana_modifier \\ 0) do
    types = row.main["active_skill"]["types"] || []
    spell = "Spell" in types and "Channel" not in types
    extra = if spell, do: archmage(ctx, Map.put_new(values, :mana, 1000)), else: {:ok, 0}

    with {:ok, added} <- extra do
      manual_payment(ctx, row, added, mana_modifier, life(ctx, values))
    end
  end

  # Count only the mandatory channel before the first release. The
  # observed channel in a totem sequence is priced separately.
  defp minimum_cost(row, upfront, ongoing) do
    ms = value(row.main, "base_minimum_channel_time_ms", row.rank) || 0
    Map.merge(upfront, ongoing, fn _, amount, rate -> amount + rate * ms / 60_000 end)
  end

  defp manual_payment(ctx, row), do: manual_payment(ctx, row, 0, 0, life(ctx, %{}))

  defp manual_payment(
         ctx,
         %{reason: nil, main: %{"active_skill" => %{"is_manually_casted" => true}}} = row,
         extra,
         mana_modifier,
         maximum
       ) do
    types = row.main["active_skill"]["types"] || []

    kind =
      cond do
        "Attack" in types -> :attack
        "Spell" in types -> :spell
        true -> :skill
      end

    with true <- Map.get(row.checked.stats, "supported_skill_is_triggered", 0) <= 0,
         {:ok, action, costs} <- action_costs(row, types),
         row = %{row | main: action},
         :ok <- percentage_cost(ctx, costs),
         cost = life_cost(costs, maximum, ""),
         rate = life_cost(costs, maximum, "PerMinute"),
         %{} = upfront <- split(ctx, row, costs["Mana"] || 0, extra, kind, cost, mana_modifier),
         %{} = ongoing <- split(ctx, row, costs["ManaPerMinute"] || 0, 0, kind, rate, mana_modifier) do
      # A positive percentage Life cost cannot be waived at one Life.
      if maximum == 1 and (cost > 0 or rate > 0) do
        {:error, "A Life cost cannot be paid with one maximum Life."}
      else
        {rounded(upfront), channel_rate(ctx, row, kind, ongoing)}
      end
    else
      {:error, _} = error -> error
      {:conditional, _} = unknown -> unknown
      _ -> nil
    end
  end

  defp manual_payment(_, _, _, _, _), do: nil

  # Speed changes the exported per-minute rate independently of the
  # observed channel duration. Never apply it to a fixed release cost.
  defp channel_rate(ctx, row, :attack, %{mana: mana, life: life} = rate) when mana > 0 or life > 0 do
    if Values.value(row.main, "attack_speed_modifiers_apply_to_over_time_cost") == 1 do
      multiplier = Speed.factor(ctx, row)
      Map.new(rate, fn {pool, cost} -> {pool, cost * multiplier} end)
    else
      rate
    end
  end

  defp channel_rate(_, _, _, rate), do: rate

  # The character summary has no measured maximum Mana. Do not turn
  # a percentage into a zero payment or assume a fixed Mana pool.
  defp percentage_cost(ctx, costs) do
    cond do
      Map.get(costs, "ManaPercentPerMinute", 0) <= 0 and Map.get(costs, "ManaPercent", 0) <= 0 ->
        :ok

      has?(ctx, :no_mana) ->
        {:error, "This skill requires Mana."}

      has?(ctx, :fixed_life) and stat(ctx, :base_life_per_mana) > 0 ->
        {:error, "Check the Life cost at one maximum Life."}

      true ->
        {:conditional, "The cost depends on maximum Mana. Check the drain and any additional Life cost."}
    end
  end

  defp life_cost(costs, maximum, suffix) do
    Map.get(costs, "Life" <> suffix, 0) + Map.get(costs, "LifePercent" <> suffix, 0) * maximum / 100
  end

  defp action_costs(row, types) do
    if "CrossbowAmmoSkill" in types do
      # The manual part loads the ammunition. The separately ranked
      # weapon attack on the same socket pays for firing a round.
      shots = Enum.filter(row.effects, &("CrossbowSkill" in (&1["active_skill"]["types"] || [])))

      with true <- Values.free_at_rank?(row.main, row.rank),
           [shot] <- shots do
        ranked_costs(shot, row.rank)
      else
        _ -> {:error, "Check the ammunition and firing costs."}
      end
    else
      ranked_costs(row.main, row.rank)
    end
  end

  defp ranked_costs(effect, rank) do
    costs = Values.costs(effect, rank)

    if costs != %{} or Values.free_at_rank?(effect, rank) do
      {:ok, effect, costs}
    else
      {:error, "The cost at this rank needs review."}
    end
  end

  def pools(ctx) do
    [
      life_field(ctx),
      if(not has?(ctx, :no_mana), do: field(:mana, "Player maximum Mana", 1000, 1..999_999))
    ]
    |> Enum.reject(&is_nil/1)
  end

  def fields(ctx) do
    (pools(ctx) ++
       [
         if(ctx.scenario != :opening, do: field(:casts, "Casts in one burst", 3, 1..30)),
         if(ctx.scenario != :opening,
           do: field(:damage, "Incoming hit after mitigation and Energy Shield", 500, 0..999_999)
         ),
         if(ctx.scenario != :opening and not has?(ctx, :no_mana),
           do: field(:recovery, "Mana recovered per second before Mind Over Matter", 0, 0..99999)
         )
       ])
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

  def describe(%{mana: mana, life: life}) when life == 0, do: "#{number(mana)} Mana"
  def describe(%{mana: mana, life: life}) when mana == 0, do: "#{number(life)} Life"
  def describe(%{mana: mana, life: life}), do: "#{number(mana)} Mana and #{number(life)} Life"

  # Split the base cost before applying
  # resource-specific modifiers. A continuous Link pays per minute.
  defp split(ctx, row, base, extra, kind \\ :spell, life_cost \\ 0, mana_modifier \\ 0) do
    case Support.payment(row.links) do
      {:error, _} = error ->
        error

      payment ->
        types = row[:main]["active_skill"]["types"] || []
        channel = if "Channel" in types, do: stat(ctx, :channel_mana_efficiency), else: 0
        payment = %{payment | mana_efficiency: payment.mana_efficiency + channel}
        amounts(ctx, payment, base, extra, kind, life_cost, mana_modifier)
    end
  end

  defp amounts(ctx, payment, base, extra, kind, life_cost, mana_modifier) do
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
      mana: mana * payment.factor * max(0, 100 + mana_modifier - stat(ctx, :mana_cost_reduction)) / mana_eff,
      life: life * payment.factor * max(0, 100 + stat(ctx, :life_cost)) / life_eff
    }
  end

  defp pay(ctx, values, cost, cooldown) do
    casts = Map.get(values, :casts, 1)
    max_mana = Map.get(values, :mana, 0)
    life = max(0, spendable_life(ctx, values))
    uses = if cooldown, do: min(casts, cooldown.stored), else: casts
    paid = if life == 0, do: 0, else: uses |> afford(cost.mana, max_mana) |> afford(cost.life, life - 1)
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
