defmodule Yap.Calculations.Viper do
  @moduledoc """
  Average non-critical Viper Strike against a neutral target, before
  mitigation. The stab and the triggered burst are separate events. Each
  result uses one displayed weapon, never a sum of the two hands.

  Rates are for one ordinary poison. Duration, capacity and the possible
  Necrotic reapplication are separate, without assumed uptime or hit order.
  """
  alias Yap.Calculations.{Requirements, WeaponDamage}
  alias Yap.Calculations.Mechanics.Conversion
  import Yap.Calculations.WeaponDamage, only: [base: 1, gained: 4, gain_inputs: 1]

  @elements ~w(fire cold lightning)
  @types WeaponDamage.types()
  @modifiers %{
    "physical" => :physical_damage,
    "chaos" => :chaos_damage,
    "fire" => :fire_damage,
    "cold" => :cold_damage,
    "lightning" => :lightning_damage
  }
  @shared ~w(generic_damage attack_damage dagger_damage one_handed_damage one_handed_melee_damage area_damage attack_area_damage)a

  defdelegate damage_multiplier(effect, level), to: Yap.Calculations.Mechanics.Values

  # Identify the equipped gem independently of the effect export. Missing
  # game data cannot be fixed by socketing the same skill again.
  def skill?(%{id: "Metadata/Items/Gems/SkillGemViperStrike"}), do: true
  def skill?(_), do: false

  # Include gains from passives and supports, and respect damage blockers.
  # The weapon's original properties alone cannot tell us what the stab dealt.
  def elements(%{hands: hands}) do
    for type <- @elements, Enum.any?(hands, &(Map.get(&1.stab.by_type, type, 0) > 0)), do: type
  end

  def calculate(skills, active, set, stats, status) do
    case Enum.find(skills, &skill?/1) do
      nil ->
        nil

      skill ->
        case prepare(skill, active, set, status) do
          {:ok, model} -> evaluate(model, stats)
          {:error, reason} -> %{status: reason}
        end
    end
  end

  def offhand_issue(%{type: "Dagger"} = off) do
    cond do
      not Requirements.verifiable?(off) -> :unverified
      off.damage == %{} -> :off
      true -> nil
    end
  end

  def offhand_issue(_), do: nil

  def prepare(%{parts: []}, _, _, _), do: {:error, :scaling}

  def prepare(skill, items, set, status) do
    main = items["main" <> set]
    off = items["off" <> set]
    dual = match?(%{type: "Dagger"}, off)
    stab = Enum.find(skill.parts, &(not &1.triggered))
    burst = Enum.find(skill.parts, & &1.triggered)
    redirects = Conversion.equipment(items)

    cond do
      skill.no_chaos or status == :blocked ->
        {:error, :blocked}

      status == :provisional or skill.weapon == :unknown ->
        {:error, :unverified}

      skill.weapon != :matched or not match?(%{type: "Dagger"}, main) ->
        {:error, :weapon}

      not Requirements.verifiable?(main) ->
        {:error, :unverified}

      is_nil(skill.requested_level) ->
        {:error, :level}

      is_nil(skill.level) or not reviewed?(stab, dual) ->
        {:error, :scaling}

      main.damage == %{} ->
        {:error, :main}

      reason = offhand_issue(off) ->
        {:error, reason}

      split?(redirects, main) or (dual and split?(redirects, off)) ->
        {:error, :unverified}

      true ->
        hands = if dual, do: [main: main, off: off], else: [main: main]
        support = skill.supports
        {weights, unit} = range_weights(support)

        model = %{
          dual: dual,
          stab: scale_part(stab, dual, support, unit),
          burst: if(reviewed?(burst, false), do: scale_part(burst, false, support, unit)),
          hands: for({side, hand} <- hands, do: {side, base(hand.damage)}),
          weights: weights,
          redirects: redirects,
          duration: apply_ratio(1, product(support, :duration)),
          extra: sum(support, :extra),
          extra_physical: sum(support, :extra_physical),
          gain_as_cold: sum(support, :gain_as_cold),
          unverified: skill.other_supports
        }

        {:ok, model}
    end
  end

  defp split?(redirects, hand) do
    Enum.any?(redirects, fn {from, to} ->
      to == :conflict and match?(%{"max" => n} when n > 0, hand.damage[from])
    end)
  end

  defp reviewed?(%{poison: true, more: n, multiplier: damage} = part, dual)
       when is_integer(n) and is_integer(damage) do
    not dual or (part.separate and is_integer(part.dual_hit) and is_integer(part.dual))
  end

  defp reviewed?(_, _), do: false

  # Hold the changing factors as integers until the final division. In
  # particular, +10% to the eligible hit and +10% to poison magnitude
  # must tie when they yield the same damage, even with multiple supports.
  defp product(supports, stat) do
    for support <- supports, Map.has_key?(support, stat), reduce: {1, 1} do
      {n, d} -> {n * percent(support, stat), d * 100}
    end
  end

  # All five types share a denominator so they can be added exactly.
  # Gains use hundredths of the original ranges. Average the two endpoints
  # and reserve one further percentage for the increased damage modifiers.
  defp range_weights(supports) do
    {physical, maximum} = product(supports, :max_phys)
    {elemental, other} = product(supports, :elemental)

    weights =
      for type <- @types, into: %{} do
        element = if type in @elements, do: elemental, else: other
        high = if type == "physical", do: physical, else: maximum
        {type, {maximum * element, high * element}}
      end

    {weights, 100 * 2 * 100 * maximum * other}
  end

  defp scale_part(part, dual, supports, unit) do
    {hit, base} = product(supports, :hit)
    both = if dual, do: percent(part, :dual_hit), else: 100
    n = hit * part.multiplier * both
    d = base * unit * 100 * 100
    {more, divisor} = product(supports, :more)

    # Twenty percent per second, the skill's multiplier, increased
    # magnitude and faster poison each contribute a percentage.
    poison = {n * 20 * percent(part, :more) * more, d * Integer.pow(100, 4) * divisor}
    Map.merge(part, %{hit_ratio: {n, d}, poison_ratio: poison})
  end

  defp apply_ratio(amount, {n, d}), do: amount * n / d
  defp sum(supports, stat), do: Enum.sum_by(supports, &Map.get(&1, stat, 0))

  # Stacking also depends on the time between uses. The same duration
  # applies when the weapon ranges or gem level have not been entered.
  def duration(supports, stats) when is_list(supports) do
    duration(apply_ratio(1, product(supports, :duration)), stats)
  end

  def duration(multiplier, stats) do
    4 * factor(stats, :duration) * factor(stats, :final_poison_duration) * multiplier * 100 / percent(stats, :faster)
  end

  def capacity(stats, support_extra, dual_extra) do
    count = 1 + support_extra + Map.get(stats, :extra_poison, 0)
    multiplier = if stats[:double_poison] == 1, do: 2, else: 1
    capacity = multiplier * (count + dual_extra)
    limit = if stats[:lethal] == 1, do: 1, else: capacity
    %{capacity: capacity, limit: limit, burst: multiplier * count}
  end

  def evaluate(model, stats) do
    faster = percent(stats, :faster)
    duration = duration(model.duration, stats)
    poison = 100 + Map.get(stats, :poison, 0)
    opening = faster * max(0, poison + Map.get(stats, :opening, 0))
    repeat = faster * max(0, poison)
    dual = if model.dual, do: model.stab.dual, else: 0
    %{capacity: capacity, limit: limit, burst: burst_capacity} = capacity(stats, model.extra, dual)
    lethal = stats[:lethal] == 1

    common =
      Enum.sum_by(@shared, &Map.get(stats, &1, 0)) +
        if(model.dual, do: Map.get(stats, :dual_attack_damage, 0), else: 0)

    {hands, eligible} =
      Enum.map_reduce(model.hands, 0, fn {side, base}, sum ->
        damage = gained(base, stats, model, model.redirects)
        {stab, units} = hit(damage, model.stab, stats, model, common, opening, repeat)

        burst =
          if model.burst do
            {hit, _} = hit(damage, model.burst, stats, model, common, opening, repeat)
            hit
          end

        {%{side: side, stab: stab, burst: burst}, sum + units}
      end)

    # One opening stab and, at the ordinary limit, overlapping repeats.
    # Average the hands before rounding so split damage also ties correctly.
    average = fn strength ->
      apply_ratio(eligible * strength, model.stab.poison_ratio) / length(hands)
    end

    %{
      status: :calculated,
      hands: hands,
      average: %{opening: average.(opening), at_limit: average.(opening + (limit - 1) * repeat)},
      duration: duration,
      limit: limit,
      burst_limit: burst_limit(model.burst, lethal, burst_capacity),
      all_damage: stats[:all_hit_damage] == 1,
      unverified: model.unverified,
      gain_as_cold: model.gain_as_cold,
      lethal: lethal,
      reapply: if(lethal, do: stats[:reapply]),
      blocked_stacks: if(lethal, do: capacity - 1, else: 0)
    }
  end

  defp burst_limit(nil, _, _), do: nil
  defp burst_limit(_, true, _), do: 1
  defp burst_limit(_, false, limit), do: limit

  defp hit(damage, part, stats, model, common, opening, repeat) do
    melee = if part.triggered, do: 0, else: Map.get(stats, :melee_damage, 0)
    elemental = Map.get(stats, :elemental_damage, 0) + Map.get(stats, :elemental_attack, 0)

    units =
      for type <- @types, {low, high} = damage[type], low + high > 0, into: %{} do
        {a, b} = model.weights[type]
        element = if type in @elements, do: elemental, else: 0
        modifier = common + melee + element + Map.get(stats, @modifiers[type], 0)

        amount =
          if type in @elements and Map.has_key?(stats, :no_elemental_damage) do
            0
          else
            (low * a + high * b) * max(0, 100 + modifier)
          end

        {type, amount}
      end

    total = Enum.sum(Map.values(units))

    eligible =
      if stats[:all_hit_damage] == 1 do
        total
      else
        Map.get(units, "physical", 0) + Map.get(units, "chaos", 0)
      end

    hit = %{
      by_type: Map.new(units, fn {type, n} -> {type, apply_ratio(n, part.hit_ratio)} end),
      total: apply_ratio(total, part.hit_ratio),
      eligible: apply_ratio(eligible, part.hit_ratio),
      opening: apply_ratio(eligible * opening, part.poison_ratio),
      repeat: apply_ratio(eligible * repeat, part.poison_ratio)
    }

    {hit, eligible}
  end

  @gain_stats WeaponDamage.gain_stats()
  def gains_damage?(effects), do: Enum.any?(@gain_stats, &(Map.get(effects, &1, 0) > 0))

  # For branch prices only. Sockets that differ only in unrelated stats
  # can share one hit calculation. Final reports still use every stat.
  @rate_bonuses @shared ++
                  @gain_stats ++
                  Map.values(@modifiers) ++
                  ~w(dual_attack_damage melee_damage elemental_damage elemental_attack
                   faster poison opening extra_poison double_poison all_hit_damage)a
  @rate_stats @rate_bonuses ++ ~w(lethal no_elemental_damage no_damage_over_time only_fire)a
  def rate_bonus?(stat), do: stat in @rate_bonuses
  def rate_effects(bonuses), do: Map.filter(bonuses, fn {stat, _} -> stat in @rate_stats end)

  # Identify the passives behind new elemental damage in a comparison.
  # A gain from an absent damage type contributes nothing, even when a
  # different passive grants the same destination element.
  def element_sources(%{viper: viper, effects: effects, set: set}, items) do
    for hand <- viper.hands,
        sources = items[to_string(hand.side) <> set].damage |> base() |> gain_inputs(),
        type <- @elements,
        Map.get(hand.stab.by_type, type, 0) > 0,
        {origin, key} <- WeaponDamage.gains(viper)[type],
        elem(sources[origin], 1) > 0,
        %{stat: ^key, value: value, source: %{type: :passive, name: name}} <- effects,
        value > 0 and is_binary(name),
        uniq: true,
        do: {type, name}
  end

  defp percent(stats, key), do: max(0, 100 + Map.get(stats, key, 0))
  defp factor(stats, key), do: percent(stats, key) / 100
end
