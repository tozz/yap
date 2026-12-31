defmodule Yap.Calculations.Combat.Allies do
  @moduledoc """
  Price ordinary connected ally attacks against one target. The summoner's
  weapon contributes only its reviewed transfer. An actor's own Physical
  hit, attack interval, effectiveness and contact window are independent.
  An omitted base is unknown, even when a transfer can be estimated.
  """
  alias Yap.Calculations.CompanionDamage
  alias Yap.Calculations.Combat.{ArmourBreak, Damage, Pool, Reservations, Roster, Sources}
  alias Yap.Calculations.Interactions.{Context, Resources}
  alias Yap.Calculations.Mechanics.{Parameters, SupportStats}

  # A build comparison needs a repeatable input for every member.
  # Observed totals, unpriced supports and uncertain reservations can
  # explain a subtotal in Combat but cannot rank different loadouts.
  def combined(%{missing_attack: true}), do: nil

  def combined(%{output: output, timeline: %{stopped: nil}} = side) do
    with %{override: false, formation: %{complete: true, actors: [_ | _] = actors, total: total, budget: budget}} <-
           output.breakdown,
         true <- is_nil(side.skill) or (side.accountable and output.attacks > 0),
         true <- is_number(total.sustain) do
      %{
        total: total.total + (output.total || 0),
        sustain: total.sustain + (output.sustain || 0),
        opening: total.opening + (output.opening || 0),
        reservation: Map.take(budget, [:spent, :allowance]),
        members: Enum.sort_by(actors, & &1.id)
      }
    else
      _ -> nil
    end
  end

  def combined(_), do: nil

  def prepare(_, [], _), do: nil

  def prepare(ctx, roster, values) do
    transfer = transfer(ctx)
    budget = Reservations.assess(ctx, values, roster)
    {marked, reason} = marked(ctx, values)

    %{
      actors: Enum.map(roster, &prepare_actor(&1, ctx, values, transfer)),
      budget: budget,
      marked: marked * 1000,
      mark_issue: reason,
      mark: Map.get(ctx.totals, :marked_companion_damage, 0),
      armour: Map.get(values, :target_armour, 0),
      elemental: Map.get(values, :target_elemental, 0),
      chaos: Map.get(values, :target_chaos, 0)
    }
  end

  # Time on pre-marked targets is an observation, not an automatic
  # recast in the rotation. The character must still be able to cast it.
  defp marked(ctx, %{marked_seconds: seconds} = values) when seconds > 0 do
    maximum = Resources.life(ctx, values)
    reserved = Pool.reserved(put_in(ctx.report.ratings.life, maximum), values)

    # The observation is time on any marked target. An expensive Mark
    # earlier in the skill list cannot rule out a second payable one.
    issue = {0, "Check the Mark and its cost before using the damage bonus."}

    Enum.reduce_while(Roster.marks(ctx), issue, fn row, failure ->
      with :ok <- Resources.affordable(ctx, row, values),
           {%{life: life}, _} <- Resources.payment(ctx, row, values),
           true <- life + reserved < maximum do
        {:halt, {seconds, nil}}
      else
        {:error, reason} -> {:cont, {0, reason}}
        _ -> {:cont, failure}
      end
    end)
  end

  defp marked(_, _), do: {0, nil}

  defp transfer(%{project_weapon: true, report: %{companion_damage: %{id: id, percent: n}}} = ctx) do
    CompanionDamage.project(ctx.input.gear, id, n) || %{source: :missing}
  end

  defp transfer(ctx), do: ctx.report.companion_damage

  defp prepare_actor(actor, ctx, values, weapon) do
    %{id: id, row: row, companion: companion} = actor
    transfer = if companion, do: weapon
    count = Roster.count(actor, values)
    used = Map.get(values, :used, 1)

    more =
      if id == :squire do
        %{recent_damage_percent: n} = Parameters.read(ctx.sources["SquireCompanionPlayer"])
        used * n
      else
        0
      end

    {bonuses, excluded} = modifiers(ctx, row)
    # These are modifiers on the minion's attack. The player’s speed,
    # penetration, weapon damage increases and hit restrictions do not apply.
    speed =
      Context.stat(ctx, :minion_speed) + Context.stat(ctx, :minion_attack_speed) +
        if(companion, do: Context.stat(ctx, :companion_speed), else: 0) +
        Context.support(bonuses, "attack_speed_+%")

    base_ms = Roster.get(values, actor, :ms, 1000)
    final_speed = Context.multiplier(bonuses, "support_melee_physical_damage_attack_speed_+%_final")
    rate = (100 + speed) / 100 * final_speed
    ms = if rate > 0, do: max(50, round(base_ms / rate))
    seconds = Roster.get(values, actor, :seconds, 30)
    raw = Roster.get(values, actor, :base, 0)
    effectiveness = Roster.get(values, actor, :effect, 100) / 100

    increased =
      Map.get(ctx.totals, :minion_damage, 0) +
        if(companion, do: Map.get(ctx.totals, :companion_damage, 0), else: 0)

    multiplier =
      (100 + more) / 100 *
        Context.multiplier(bonuses, :feeding_frenzy) * Context.multiplier(bonuses, :meat_shield)

    harmless = Context.support(row, :harmless_minions) > 0 or Context.support(row, "base_deal_no_damage") > 0

    stopped =
      cond do
        harmless ->
          "A linked support prevents this minion from dealing damage."

        id == :beast and Map.get(values, :beast_spirit, 0) == 0 ->
          "Confirm a captured attacking beast and enter its displayed Spirit."

        id == :squire and used == 0 ->
          "The Squire has no active attack."

        is_nil(ms) ->
          "This attack has no usable speed."

        true ->
          nil
      end

    %{
      id: id,
      name: actor.name,
      count: count,
      companion: companion,
      stopped: stopped,
      observable: not harmless and not is_nil(ms) and (id != :squire or used > 0),
      seconds: seconds,
      interval: ms,
      speed: speed,
      raw: raw,
      cold_conversion: Map.get(actor, :cold_conversion, 0),
      physical_increase: Context.stat(ctx, :minion_physical),
      physical_as_chaos: Context.stat(ctx, :minion_physical_as_chaos),
      elemental_as_chaos: Context.stat(ctx, :minion_elemental_as_chaos),
      extra_cold: if(companion, do: Context.stat(ctx, :companion_extra_cold), else: 0),
      extra_chaos: if(companion, do: Context.stat(ctx, :companion_extra_chaos), else: 0),
      effectiveness: effectiveness,
      increased: increased,
      multiplier: multiplier,
      excluded: excluded,
      elemental:
        Context.multiplier(bonuses, "support_attack_skills_elemental_damage_+%_final") *
          Context.multiplier(bonuses, "support_steel_infusion_elemental_damage_+%_final"),
      physical_gain: Context.support(bonuses, "non_skill_base_all_damage_%_to_gain_as_physical") / 100,
      no_elemental: Context.support(row, "deal_no_elemental_damage") > 0,
      no_chaos: Context.support(row, "base_deal_no_chaos_damage") > 0,
      added: (transfer && transfer[:added]) || %{},
      weapon: transfer && transfer.source,
      physical:
        Context.multiplier(bonuses, "support_melee_physical_damage_+%_final") *
          Context.multiplier(bonuses, "support_brutality_physical_damage_+%_final"),
      heft: Context.multiplier(bonuses, "support_heft_maximum_physical_damage_+%_final")
    }
  end

  # A recognized effect is not necessarily a complete damage model. Keep
  # secondary explosions, conditions, and other unpriced links visible.
  @supported ~w(attack_speed_+% feeding_frenzy_minion_damage_+%_final feeding_frenzy_minion_damage_taken_+%_final
    support_meat_shield_minion_damage_+%_final support_minion_defensive_stance_minion_damage_taken_+%_final
    support_melee_physical_damage_+%_final support_melee_physical_damage_attack_speed_+%_final
    support_heft_maximum_physical_damage_+%_final minions_cannot_be_damaged minions_deal_no_damage
    support_attack_skills_elemental_damage_+%_final non_skill_base_all_damage_%_to_gain_as_physical
    support_steel_infusion_elemental_damage_+%_final support_brutality_physical_damage_+%_final base_deal_no_chaos_damage deal_no_elemental_damage
    minion_elemental_resistance_% support_last_gasp_duration_ms support_overpower_hit_damage_stun_multiplier_+%_final
    support_loyalty_parent_damage_takes_%_from_companion_life support_trusty_companion_minion_life_+%_final)
  defp modifiers(_, nil), do: {nil, []}

  defp modifiers(ctx, row) do
    {known, omitted} =
      Enum.split_with(row.checked.links, fn key ->
        gem = ctx.gems[key]
        parts = ctx.input.scaling[gem["id"]]["effects"]

        not gem["ignore_minions"] and SupportStats.provider?(key, gem, parts) and
          (SupportStats.separate_from_hit?(parts) or SupportStats.constant_effect?(parts, @supported))
      end)

    links = for key <- known, [main] <- [ctx.input.scaling[ctx.gems[key]["id"]]["effects"]], do: main
    {%{links: links}, Enum.map(omitted, &ctx.gems[&1]["name"])}
  end

  def run(setup, link, breaks \\ [])
  def run(nil, _, _), do: nil

  def run(%{budget: %{blocked: true}} = setup, _, _),
    do: %{budget: setup.budget, actors: [], total: nil, complete: false, breaks: false}

  def run(setup, link, breaks) do
    setup = Map.put(setup, :breaks, breaks)
    actors = for actor <- setup.actors, do: simulate(actor, setup, link)
    priced = for actor <- actors, actor.source, do: actor.source
    total = Sources.combine(priced)
    complete = is_nil(setup.budget.issue) and is_nil(setup.mark_issue) and Enum.all?(actors, & &1.complete)

    %{
      budget: setup.budget,
      actors: actors,
      total: total,
      complete: complete,
      breaks: breaks != [],
      marked: setup.marked,
      mark_issue: setup.mark_issue
    }
  end

  defp simulate(%{stopped: reason} = actor, _, _) when is_binary(reason) do
    Map.merge(actor, %{source: nil, hits: 0, complete: false, linked: 0})
  end

  defp simulate(actor, setup, link) do
    n = div(round(actor.seconds * 1000), actor.interval)
    fire = if actor.id == :squire && link, do: link.fire, else: 0
    # Compute each state once. Hits are simultaneous within a pack, but
    # armour applies to each member separately, before multiplying by count.
    amounts =
      for marked <- [false, true], linked <- [false, true], into: %{} do
        bonus = if marked, do: setup.mark, else: 0
        {{marked, linked}, amount(actor, setup, bonus, if(linked, do: fire, else: 0))}
      end

    impacts =
      for i <- 1..n//1 do
        at = actor.interval * i
        linked = fire > 0 and at > link.start and at <= link.finish
        marked = actor.companion and at <= setup.marked
        {physical, other} = amounts[{marked, linked}]
        armour = ArmourBreak.at(setup.breaks, at, setup.armour)
        damage = Damage.after_armour(physical, armour, 0.75) + other
        {at, damage * actor.count, linked}
      end

    linked = Enum.count(impacts, &elem(&1, 2))

    source =
      if actor.raw > 0 or actor.added != %{} or linked > 0 do
        Sources.hits(actor.id, actor.name, Enum.map(impacts, fn {at, amount, _} -> {at, amount} end))
      end

    complete = actor.raw > 0 and actor.weapon != :missing and actor.excluded == [] and actor.heft == 1
    Map.merge(actor, %{source: source, hits: n * actor.count, complete: complete, linked: linked})
  end

  defp amount(actor, setup, mark, fire) do
    factor = actor.multiplier * max(0, 100 + actor.increased + mark) / 100
    {low, high} = Map.get(actor.added, "physical", {0, 0})
    elemental = fire + added(actor, "fire") + added(actor, "cold") + added(actor, "lightning")
    chaos = added(actor, "chaos")
    base = actor.raw + (low + high * actor.heft) * actor.effectiveness / 2
    # Each gain uses the same original damage. Do not feed one
    # companion-only gain back into another or amplify the base twice.
    original = actor.raw + ((low + high) / 2 + elemental + chaos) * actor.effectiveness
    # Heft scales the maximum after gain-as-extra. The transfer has
    # endpoints, but an observed average has no known maximum.
    maximum = Enum.sum_by(actor.added, fn {_, {_, high}} -> high end)
    gain = (original + maximum * actor.effectiveness * (actor.heft - 1) / 2) * actor.physical_gain
    converted = base * actor.cold_conversion / 100
    physical_factor = actor.multiplier * max(0, 100 + actor.increased + mark + actor.physical_increase) / 100
    physical = (base - converted + gain) * actor.physical * physical_factor
    from_physical = actor.raw + (low + high) / 2 * actor.effectiveness - converted
    from_elemental = elemental * actor.effectiveness + converted
    elemental = from_elemental + original * actor.extra_cold / 100

    chaos =
      chaos * actor.effectiveness +
        (original * actor.extra_chaos + from_physical * actor.physical_as_chaos +
           from_elemental * actor.elemental_as_chaos) / 100

    elemental = if actor.no_elemental, do: 0, else: elemental * actor.elemental
    chaos = if actor.no_chaos, do: 0, else: chaos
    other = (elemental * (100 - setup.elemental) + chaos * (100 - setup.chaos)) / 100 * factor
    {physical, other}
  end

  defp added(actor, type) do
    {low, high} = Map.get(actor.added, type, {0, 0})
    (low + high) / 2
  end
end
