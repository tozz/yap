defmodule Yap.Calculations.Combat.Mitigation do
  @moduledoc """
  One connected hit. Split damage taken as another type before mitigation.
  Apply the armour curve separately to each affected part. The maximum
  whole hit is an independent full-pool test, without avoidance or recovery.
  """
  alias Yap.Calculations.Combat.Damage
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Rules

  @elements ~w(fire cold lightning)
  @types %{"fire" => :fire, "cold" => :cold, "lightning" => :lightning, "chaos" => :chaos}
  @upper 100_000_000
  @coal "modifiers_to_fire_resistance_also_apply_to_cold_lightning_resistance_at_%_value"

  def ratings(ctx) do
    ratings = ctx.report.ratings
    final = Context.stat(ctx, "master_of_elements_evasion_rating_+%_final")
    %{ratings | evasion: round(ratings.evasion * max(0, 100 + final) / 100)}
  end

  def profile(ctx, values, ratings) do
    type = values.type
    parts = portions(ctx, type)
    limits = for {kind, _} <- parts, kind != "physical", into: %{}, do: {kind, resistance(ctx, kind, values)}
    shares = for {kind, _} <- parts, into: %{}, do: {kind, reductions(ctx, kind)}
    defend = if Context.stat(ctx, "double_armour_effect") == 1, do: 2, else: 1

    effective =
      for {kind, {armour, evasion}} <- shares, into: %{} do
        {kind, (ratings.armour * defend * armour + ratings.evasion * evasion) / 100}
      end

    max_evade = if Context.stat(ctx, "maximum_chance_to_evade_is_50%") == 1, do: 50, else: 95
    evade = round(100 * (1 - 0.95 * ratings.evasion / (ratings.evasion + 4 * values.accuracy)))

    %{
      parts: parts,
      resistances: limits,
      missing_resist: missing_resistance(ctx, limits),
      effective: effective,
      from_shield: Context.stat(ctx, "current_energy_shield_%_as_physical_damage_reduction"),
      physical_limit: if(Context.stat(ctx, "maximum_physical_damage_reduction_is_50%") == 1, do: 0.50, else: 0.90),
      uses_armour: Enum.any?(shares, fn {_, {n, _}} -> n > 0 end),
      uses_evasion: Enum.any?(shares, fn {_, {_, n}} -> n > 0 end),
      avoidance: max(0, min(max_evade, 100 - evade)),
      bypass: clamp(Context.stat(ctx, "base_all_damage_bypass_energy_shield_%"), 0, 100),
      shield: Context.stat(ctx, "keystone_mana_shield") == 1,
      harmony: Context.stat(ctx, "hit_damage_remove_from_mana_before_life_while_mana_higher_than_life") == 1,
      redirect: clamp(Context.stat(ctx, "base_damage_removed_from_mana_before_life_%"), 0, 100),
      elemental: Context.stat(ctx, "elemental_damage_removed_from_mana_before_life_%")
    }
  end

  defp reductions(ctx, "physical") do
    evasion = if Context.stat(ctx, "evasion_rating_also_reduces_physical_damage") > 0, do: 100, else: 0
    {100, evasion}
  end

  defp reductions(ctx, "chaos") do
    extra = body(ctx, "body_armour_grants_base_armour_applies_to_chaos_damage") * 100
    {Context.stat(ctx, "base_armour_%_applies_to_chaos_damage") + extra, 0}
  end

  defp reductions(ctx, type) do
    armour =
      Context.stat(ctx, "base_armour_%_applies_to_" <> type <> "_damage") +
        Context.stat(ctx, "armour_%_applies_to_fire_cold_lightning_damage") +
        body(ctx, "body_armour_grants_armour_%_applies_to_fire_cold_lightning_damage")

    {armour, Context.stat(ctx, "elemental_damage_reduction_%_from_evasion_rating")}
  end

  defp body(%{items: %{"body" => _}} = ctx, stat), do: Context.stat(ctx, stat)
  defp body(_, _), do: 0

  defp shift(ctx, "physical", "fire"), do: body(ctx, "body_armour_grants_x_physical_damage_taken_%_as_fire")
  defp shift(_, _, _), do: 0

  defp portions(ctx, type) do
    shifted =
      for dest <- ["chaos" | @elements],
          type != dest,
          share = Context.stat(ctx, type <> "_hit_and_dot_damage_%_taken_as_" <> dest) + shift(ctx, type, dest),
          share > 0,
          do: {dest, share}

    total = Enum.sum_by(shifted, &elem(&1, 1))
    for {key, amount} <- [{type, 100 - total} | shifted], amount > 0, do: {key, amount / max(100, total)}
  end

  defp fixed_resistance(ctx, type) do
    cond do
      type == "chaos" and Context.has?(ctx, :fixed_life) -> 100
      type == "chaos" and Context.has?(ctx, :no_chaos_resistance) -> 0
      type in @elements and Context.has?(ctx, :no_elemental_resistances) -> 0
      type == "lightning" and Context.has?(ctx, :no_lightning_resistance) -> 0
      true -> nil
    end
  end

  defp missing_resistance(ctx, limits) do
    gaps = get_in(ctx.report, [:coverage, :items]) || %{}

    required =
      for type <- Enum.sort(Map.keys(limits)),
          is_nil(fixed_resistance(ctx, type)),
          key <- if(coal?(ctx, type), do: [type, "fire"], else: [type]),
          do: key

    Enum.find(required, fn type ->
      key = @types[type]

      Enum.any?(gaps, fn {_, gap} -> gap.reviewed and key in gap.unknown end) or
        unconfirmed?(ctx, key) or Enum.any?(restrictions(type), &unconfirmed?(ctx, &1))
    end)
  end

  defp unconfirmed?(ctx, key) do
    totals = ctx.report[:totals] || ctx.totals
    Map.get(totals, key, 0) != Map.get(ctx.totals, key, 0) or Context.conditional_stat?(ctx, key)
  end

  defp restrictions("chaos"), do: [:no_chaos_resistance]
  defp restrictions("lightning"), do: [:no_lightning_resistance, :no_elemental_resistances]
  defp restrictions(_), do: [:no_elemental_resistances]

  defp resistance(ctx, type, values) do
    base = Map.get(ctx.totals, @types[type], 0)
    maximum = 75 + Context.stat(ctx, "base_maximum_" <> type <> "_damage_resistance_%")

    case fixed_resistance(ctx, type) do
      fixed when is_integer(fixed) ->
        fixed

      nil when type == "chaos" ->
        multiplier = if Context.stat(ctx, "chaos_damage_resistance_is_doubled") == 1, do: 2, else: 1
        clamp(multiplier * (base + values.chaos), -200, min(90, maximum))

      nil ->
        elements = Context.stat(ctx, "additional_maximum_all_elemental_resistances_%")
        total = base + values.resist + fire_bonus(ctx, type)
        clamp(trunc(total), -200, min(90, maximum + elements))
    end
  end

  defp coal?(ctx, type), do: type in ["cold", "lightning"] and Context.stat(ctx, @coal) > 0

  # Coal Stoker copies only fire-specific modifiers. An all-element roll
  # already contributes to each element, and the encounter input may include
  # a campaign penalty. Neither is another fire modifier.
  defp fire_bonus(ctx, type) do
    if coal?(ctx, type) do
      passive = Context.stat(ctx, "base_fire_damage_resistance_%")

      gear =
        for {_, item} <- ctx.items, not item.unique or item.reviewed, reduce: 0 do
          total ->
            specific = %{item | values: Map.take(item.values, [:fire])}
            total + Map.get(Rules.item(specific, ctx.totals), :fire, 0)
        end

      (passive + gear) * Context.stat(ctx, @coal) / 100
    else
      0
    end
  end

  defp clamp(n, low, high), do: max(low, min(high, n))

  # Sacred Rituals depends on current Shield, including partial depletion
  # and recovery. The summary shows the rating before the first hit.
  def effective(%{from_shield: 0} = profile, _), do: profile.effective

  def effective(profile, shield) do
    for {type, amount} <- profile.effective, into: %{} do
      bonus = if type == "physical", do: shield * profile.from_shield / 100, else: 0
      {type, amount + bonus}
    end
  end

  def receive_hit(profile, state, raw) do
    effective = effective(profile, state.es)

    parts =
      for {type, share} <- profile.parts, into: %{} do
        hit = raw * share

        resistance = Map.get(profile.resistances, type, 0)
        limit = if type == "physical", do: profile.physical_limit, else: 0.90
        reduced = Damage.after_armour(hit, effective[type], limit)
        {type, reduced * (100 - resistance) / 100}
      end

    damage = Enum.sum(Map.values(parts))
    shield_cost = damage + Map.get(parts, "chaos", 0)

    # For simultaneous mixed damage, split a partial shield proportionally.
    fraction = if shield_cost > 0, do: min((100 - profile.bypass) / 100, state.es / shield_cost), else: 0
    shield = max(0, state.es - fraction * shield_cost)
    pool = state.pool
    redirect = redirect(profile, pool)

    mana_share =
      Enum.sum(
        for {type, amount} <- parts do
          extra = if type in @elements, do: profile.elemental, else: 0
          amount * (1 - fraction) * clamp(redirect + extra, 0, 100) / 100
        end
      )

    diverted = min(pool.mana, mana_share)
    life = max(0, pool.life - max(0, damage * (1 - fraction) - diverted))

    {%{state | pool: %{pool | life: life, mana: pool.mana - diverted}, es: shield}, damage}
  end

  defp redirect(%{shield: true}, _), do: 100
  defp redirect(%{harmony: true}, %{life: life, mana: mana}) when mana > life, do: 100
  defp redirect(profile, _), do: profile.redirect

  # Every finite result is strictly below the search ceiling. Keep the
  # numeric ordering key separate from the displayed hit or immunity.
  def order(:immune), do: @upper + 1
  def order(hit) when is_integer(hit), do: hit

  def maximum(profile, state) do
    if survives?(profile, state, @upper) do
      :immune
    else
      bisect(profile, state, 0, @upper)
    end
  end

  defp survives?(profile, state, raw) do
    {next, _} = receive_hit(profile, state, raw)
    next.pool.life > 1.0e-8
  end

  defp bisect(_, _, low, high) when high - low <= 1, do: low

  defp bisect(profile, state, low, high) do
    mid = div(low + high, 2)

    if survives?(profile, state, mid) do
      bisect(profile, state, mid, high)
    else
      bisect(profile, state, low, mid)
    end
  end
end
