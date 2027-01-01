defmodule Yap.Explore.CharacterPlan.Utility do
  @moduledoc """
  Complement the actions that actually produce damage. Recommend at most
  one curse, one offensive reservation and one defensive reservation.
  Uncertain Spirit costs take priority over new reservations.
  """
  alias Yap.Calculations.Mechanics.SkillHit
  alias Yap.Explore.CharacterPlan.Style

  @actions %{
    "SkillGemSnipersMark" =>
      {:setup, "Mark a priority target for your companions. Reapply the Mark after a critical hit consumes it."},
    "SkillGemFreezingMark" => {:setup, "Mark a priority target for your companions. Freezing it consumes the Mark."},
    "SkillGemVoltaicMark" =>
      {:setup, "Mark a priority target for your companions. Electrocuting it consumes the Mark."},
    "SkillGemBloodhoundsMark" =>
      {:setup, "Mark a priority target for your companions. Heavy Stun can consume the Mark."},
    "SkillGemDespair" =>
      {:setup, "Curse the target before dealing chaos damage. Wait for the resistance penalty to apply."},
    "SkillGemElementalWeakness" => {:setup, "Lower the target’s elemental resistances before the damage sequence."},
    "SkillGemVulnerability" => {:setup, "Curse the target to reduce its armour before your physical hits."},
    "SkillGemEnfeeble" => {:defence, "Curse dangerous enemies to reduce the damage they deal."},
    "SkillGemTimeOfNeed" => {:defence, "Reserve for periodic Life recovery. Keep another answer to sudden damage."},
    "SkillGemWindDancer" => {:defence, "Build Evasion stages between hits. Getting hit consumes the stages."},
    "SkillGemWitheringPresence" =>
      {:buff, "Stay near the target to apply Wither periodically before your chaos damage."},
    "SkillGemOverwhelmingPresence" => {:buff, "Stay close to lower the enemy’s Stun threshold."},
    "SkillGemAttrition" => {:buff, "Keep the boss in your Presence to build up extra hit damage over time."},
    "SkillGemPlagueBearer" => {:payoff, "Store damage from your Poisons, then release it near enemies."},
    "SkillGemHeraldOfPlague" => {:payoff, "Kill a Poisoned enemy in the pack to spread its Poison."}
  }

  def describe(key), do: @actions[key]

  # This is headroom for optional suggestions, not a measured Spirit
  # pool. User choices, required combos and granted skills have priority.
  def budget(draft), do: Map.get(draft, :spirit) || allowance(draft.level)

  defdelegate allowance(level), to: Yap.Calculations.Combat.Roster

  def suggest(_, _, [], _, _), do: []

  def suggest(ctx, dir, keys, grant, effects) do
    d = ctx.draft
    index = Style.index(ctx)
    pool = for key <- keys, skill = index[key], do: skill
    rows = Enum.filter(pool, &(&1.role == :damage))
    types = Enum.flat_map(rows, & &1.tags)
    damage = Enum.flat_map(rows, &SkillHit.damage(&1.hit, effects)) ++ payoff_damage(dir, index, effects)
    hit = "Hit" in types
    melee = Enum.any?(rows, &("Melee" in &1.tags and "Hit" in &1.tags))
    attack = Enum.any?(rows, &("Attack" in &1.tags and "Hit" in &1.tags))
    fire = enabled?(effects, :only_fire)

    all_hits = dir[:mechanic] == :all_hits or enabled?(effects, :all_hit_damage)

    poison =
      Enum.any?(keys, fn key ->
        key in ~w(SkillGemViperStrike SkillGemPoisonBurstArrow) and
          SkillHit.poison?(index[key] && index[key].hit, effects, all_hits)
      end)

    decay = (dir[:chain] == :decay or grant[:kind] == :decay) and attack

    chaos = not fire and (poison or (decay and not enabled?(effects, :no_damage_over_time)) or "chaos" in damage)
    elemental = SkillHit.elemental?(damage)
    physical = "physical" in damage
    defensible = not enabled?(effects, :fixed_life) and not enabled?(effects, :leech_only)
    evasion = not enabled?(effects, :evasion_to_armour) and Map.get(dir.weights, :evasion_percent, 0) > 0
    swapping = is_map(dir[:swap])
    cursed = Enum.any?(pool, &("AppliesCurse" in &1.tags or "Mark" in &1.tags))

    # A setup on one weapon set cannot establish a second set's damage.
    # Shared reservations below must be weapon independent.
    mark =
      if dir[:armament][:marked] == true and not cursed and not swapping do
        choose(
          ~w(SkillGemSnipersMark SkillGemFreezingMark SkillGemVoltaicMark SkillGemBloodhoundsMark),
          ctx,
          index,
          keys,
          :mark
        )
      end

    curse =
      unless not is_nil(mark) or cursed or swapping or Enum.any?(pool, & &1.form) do
        [
          if(chaos, do: "SkillGemDespair"),
          if(elemental, do: "SkillGemElementalWeakness"),
          if(physical, do: "SkillGemVulnerability"),
          "SkillGemEnfeeble"
        ]
        |> Enum.filter(&(is_nil(dir[:curses]) or &1 in dir.curses))
        |> choose(ctx, index, keys, :curse)
      end

    buff =
      unless swapping do
        [
          if(poison and d.scenario == :packs and dir.mechanic != :necrotic and not enabled?(effects, :lethal),
            do: "SkillGemHeraldOfPlague"
          ),
          if(poison and dir.mechanic != :necrotic and not enabled?(effects, :lethal), do: "SkillGemPlagueBearer"),
          if(chaos and melee, do: "SkillGemWitheringPresence"),
          if(hit and d.scenario == :boss, do: "SkillGemAttrition"),
          if(melee and not enabled?(effects, :no_immobilise), do: "SkillGemOverwhelmingPresence")
        ]
        |> choose(ctx, index, keys, :buff)
      end

    defence =
      [
        if(evasion and attack and not swapping, do: "SkillGemWindDancer"),
        if(defensible, do: "SkillGemTimeOfNeed")
      ]
      |> choose(ctx, index, keys, :buff)

    reservations = if enabled?(effects, :no_spirit), do: 0, else: room(ctx, keys)
    buffs = [defence, buff] |> Enum.reject(&is_nil/1) |> Enum.take(reservations)
    Enum.take(List.wrap(mark || curse) ++ buffs, max(9 - length(keys), 0))
  end

  # The arrow and the cloud it leaves have different conversions. Only
  # include the explosion when the plan actually supplies a Detonator.
  defp payoff_damage(%{pair: %{event: :gas_cloud, source: source}}, index, effects) do
    hit = get_in(index, [source, :actions, :gives, :gas_cloud, :cloud_hit])
    SkillHit.damage(hit, effects)
  end

  defp payoff_damage(_, _, _), do: []

  defp choose(candidates, ctx, pool, already, type) do
    Enum.find(candidates, fn key ->
      is_map_key(ctx.gems, key) and match?(%{utility: ^type}, pool[key]) and key not in already and
        pool[key].minimum <= ctx.draft.level and
        Style.fits_weapon?(pool[key], ctx.draft)
    end)
  end

  defp enabled?(effects, key), do: Map.get(effects, key, 0) > 0

  defp room(ctx, keys) do
    amounts =
      for key <- keys,
          gem = ctx.gems[key],
          gem["spirit"] != nil or "Companion" in gem["tags"] or
            Enum.any?(gem["parts"], &("HasReservation" in &1["types"])),
          do: gem["spirit"]

    if Enum.all?(amounts, &is_integer/1) do
      div(max(budget(ctx.draft) - Enum.sum(amounts), 0), 30)
    else
      0
    end
  end
end
