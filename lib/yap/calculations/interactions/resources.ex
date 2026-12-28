defmodule Yap.Calculations.Interactions.Resources do
  @moduledoc """
  A short burst of one spell from full pools. Pay each cost together or
  stop, apply a post-mitigation hit, then two seconds of Mana recovery.
  No Remnants, triggered damage, or conditional recovery are pre-credited.
  """

  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Interactions.Timing

  @archmage "ArchmagePlayer"
  @spells ~w(ArcPlayer SparkPlayer EssenceDrainPlayer ContagionPlayer IceNovaPlayer FrostboltPlayer FireballPlayer CometPlayer)

  def applies?(ctx), do: Enum.any?(@spells, &skill(ctx, &1))
  def kills?(_ctx), do: false

  def evaluate(ctx, values) do
    for id <- @spells, row = ctx.skills[id] do
      with %{"is_manually_casted" => true, "types" => types} <- row.main["active_skill"],
           true <- "Spell" in types and "Channel" not in types,
           %{"Mana" => _} = costs when map_size(costs) == 1 <- row.main["per_level"][to_string(row.rank)]["costs"],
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
      case value(
             effect,
             "archmage_max_mana_permyriad_to_add_to_non_channelled_spell_mana_cost",
             ctx.skills[@archmage].rank
           ) do
        rate when is_integer(rate) -> {:ok, values.mana * rate / 10000}
        _ -> :error
      end
    else
      {:ok, 0}
    end
  end

  def cost(ctx, row, base, extra \\ 0) do
    split(ctx, row, base, extra) |> Map.new(fn {k, value} -> {k, floor(value + 1.0e-8)} end)
  end

  def attack_cost(ctx, row, base) do
    split(ctx, row, base, 0, :attack) |> Map.new(fn {k, value} -> {k, floor(value + 1.0e-8)} end)
  end

  def continuous(ctx, base, seconds) do
    split(ctx, %{links: []}, base, 0)
    |> Map.new(fn {k, rate} -> {k, rate * seconds / 60} end)
  end

  def describe(%{mana: mana, life: life}) when life == 0, do: "#{number(mana)} Mana"
  def describe(%{mana: mana, life: life}) when mana == 0, do: "#{number(life)} Life"
  def describe(%{mana: mana, life: life}), do: "#{number(mana)} Mana and #{number(life)} Life"

  # Split the base cost before applying
  # resource-specific modifiers. A continuous Link pays per minute.
  defp split(ctx, row, base, extra, kind \\ :spell) do
    factor =
      Enum.reduce(row.links, multiplier(row, "support_inspiration_cost_+%_final"), fn link, f ->
        f * (link["static"]["cost_multiplier"] || 100) / 100
      end)

    transfer =
      if has?(ctx, :no_mana) do
        100
      else
        converted =
          stat(ctx, "base_skill_cost_life_instead_of_mana_%") +
            if(kind == :spell, do: stat(ctx, "spells_cost_life_instead_of_mana_%"), else: 0) +
            support(row, "base_skill_cost_life_instead_of_mana_%")

        min(100, max(0, converted))
      end

    life = if stat(ctx, "skill_cost_base_life_equal_to_base_mana") == 1, do: base, else: 0

    mana = (base + extra) * (100 - transfer) / 100
    life = life + (base + extra) * transfer / 100

    general =
      stat(ctx, "base_skill_cost_efficiency_+%") + Map.get(ctx.totals, :cost_efficiency, 0) +
        if(kind == :attack, do: stat(ctx, "base_attack_skill_cost_efficiency_+%"), else: 0)

    specific = support(row, "base_mana_cost_efficiency_+%")
    mana_eff = max(1, 100 + general + stat(ctx, "base_mana_cost_efficiency_+%") + specific)
    life_eff = max(1, 100 + general)

    %{
      mana: mana * factor * max(0, 100 - stat(ctx, "base_mana_cost_-%")) / mana_eff,
      life: life * factor * max(0, 100 + stat(ctx, "base_life_cost_+%")) / life_eff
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
    shield = stat(ctx, "keystone_mana_shield") == 1
    harmony = stat(ctx, "hit_damage_remove_from_mana_before_life_while_mana_higher_than_life") == 1

    redirect =
      if shield or (harmony and mana > remaining) do
        100
      else
        min(100, stat(ctx, "base_damage_removed_from_mana_before_life_%"))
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
      if(stat(ctx, "skill_cost_base_life_equal_to_base_mana") == 1,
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
