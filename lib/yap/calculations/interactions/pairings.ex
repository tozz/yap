defmodule Yap.Calculations.Interactions.Pairings do
  @moduledoc """
  Rebuild opportunities from the active sockets, including supports,
  after equipping items and applying the final tree. A setup and its
  payoff remain separate actions even when both also deal damage.
  """
  import Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Interactions.{Glory, Resources}
  alias Yap.Calculations.Mechanics.{Pairings, SkillPool}
  alias Yap.Calculations.SkillRole
  alias Yap.Calculations.Synergies.Checks

  # Elemental Infusions start their own timer on pickup. Skill effect
  # duration affects the producer, not this timer.
  @infusion_ms 20_000

  def find(%{skills: skills}) when map_size(skills) < 2, do: []

  def find(ctx) do
    {pool, rows} = actions(ctx)

    for pair <- Pairings.join(pool) do
      proof = inspect_pair(pair, ctx, pool, rows)
      {pair, proof}
    end
  end

  # Before routing, the weapon still depends on travel attributes.
  # Use only the proposed hands and manually usable skills for this set.
  # The fitted pass checks equipment, costs and timing again.
  def planned_detonation?(input, totals) do
    with [_, _ | _] <- input.skills,
         {:ok, %{"gems" => gems}} <- Yap.Gems.fetch(input.scaling_revision) do
      rows =
        for row <- input.skills,
            checked = Checks.linked_skill(input, row),
            :ok == manual_damage(checked.stats),
            into: %{} do
          key = Path.basename(row.id)
          {key, %{key: key, checked: checked, effects: input.scaling[row.id]["effects"]}}
        end

      ctx = %{input: input, totals: totals, items: input.equipment.items, gems: gems, skills: rows}
      {pool, _} = actions(ctx)

      Enum.any?(Pairings.join(pool), fn pair ->
        Pairings.detonation?(pair) and Pairings.same_hands?(pool, pair) and
          allowed(ctx, ctx, rows[pair.source], rows[pair.payoff], pair.event) == :ok
      end)
    else
      _ -> false
    end
  end

  # Planning and transition hints must agree with the encounter result.
  # A pair of matching sockets alone is insufficient on the final set.
  def opportunities(ctx) do
    ctx = Map.put(ctx, :pairs, find(ctx))
    for %{facts: %{opportunity: true, pair: p}, lines: lines} <- evaluate(ctx, %{}), do: {p, lines}
  end

  def actions(ctx) do
    rows = Map.new(ctx.skills, fn {_, row} -> {row.key, row} end)

    pool =
      for {key, _} <- rows,
          gem = ctx.gems[key],
          descriptor = SkillPool.read(key, gem, ctx.input.scaling[gem["id"]]),
          into: %{},
          do: {key, descriptor}

    {pool, rows}
  end

  @doc """
  Verify each action on its own tree. The window is a constraint on
  a possible handoff, never proof that an entity persists through a swap.
  """
  def handoff(%{input: %{weapon_set: a}} = first, %{input: %{weapon_set: b}} = second, pair)
      when a != b and a in ~w(1 2 3) and b in ~w(1 2 3),
      do: transfer(first, second, pair)

  def handoff(_, _, _), do: {:error, "The setup and payoff need separate weapon sets."}

  defp transfer(first, second, %{event: :interception} = pair) do
    Yap.Calculations.Interactions.Projectiles.handoff(first, second, pair)
  end

  defp transfer(first, second, pair) do
    {sources, setups} = actions(first)
    {receivers, payoffs} = actions(second)
    event = pair.event

    with true <- Pairings.swappable?(pair),
         true <- first.scenario == second.scenario and first.scenario in [:packs, :boss],
         %{} = from <- get_in(sources, [pair.source, :actions, :gives, event]),
         %{} = to <- get_in(receivers, [pair.payoff, :actions, :uses, event]),
         setup = setups[pair.source],
         payoff = payoffs[pair.payoff],
         :ok <- usable(first, setup),
         :ok <- usable(second, payoff),
         :ok <- allowed(first, second, setup, payoff, event),
         :ok <- primer(pair, first, setups),
         {:ok, props} <- timing(first, second, setup, payoff, event, Map.merge(from, to)),
         :ok <- Resources.affordable(first, setup, %{}),
         :ok <- Resources.affordable(second, payoff, %{}, props[:extra_cost] || 0),
         {window, effect} <- window(event, props),
         true <- is_integer(window) and window > 0 do
      {_, lines} =
        describe(event, props, "#{setup.name} on #{set_name(first)}", "#{payoff.name} on #{set_name(second)}")

      lines = lines ++ reload([setup, payoff])

      lines =
        if event == :fire_infusion do
          ["Use an uninfused #{payoff.name} on #{set_name(first)} to hit the seed before switching." | lines]
        else
          lines
        end

      {:ok,
       %{
         status: :conditional,
         window_ms: window,
         requirements: props,
         setup: setup.name,
         payoff: payoff.name,
         trigger: effect,
         conditions: Enum.reject(lines, &is_nil/1)
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, "These actions have no verified window for switching weapons."}
    end
  end

  defp primer(%{event: :fire_infusion, payoff: id}, ctx, rows) do
    with %{} = row <- rows[id],
         :ok <- usable(ctx, row),
         true <- SkillRole.spell_hit?(row.key, row.effects, row.checked.stats, ctx.totals) do
      Resources.affordable(ctx, row, %{})
    else
      _ -> {:error, "The setup needs a usable uninfused hit to trigger Living Bomb."}
    end
  end

  defp primer(_, _, _), do: :ok

  def window(:gas_cloud, props), do: {props.duration_ms - (props[:fuse_ms] || 0), "cloud"}
  def window(:grenade, props), do: {props.fuse_ms, "live grenade"}
  def window(:toxic_bloom, props), do: {props.duration_ms, "Bloom"}
  def window(:lingering_arrow, props), do: {props.duration_ms, "lingering arrow"}
  def window(_, props), do: {props.infusion_ms, "collected Infusion"}

  # A grenade can also create the cloud or deliver the projectile hit.
  # Its own fuse elapses before that event, independently of any timer
  # on the skill being triggered.
  def impact_delay(ctx, row) do
    if "DetonatesAfterTime" in (row.main["active_skill"]["types"] || []) do
      with false <- detonator_only?(row),
           base when is_integer(base) and base > 0 <- value(row.main, "base_skill_detonation_time", row.rank) do
        detonation(ctx, row, base)
      else
        _ -> nil
      end
    else
      0
    end
  end

  defp inspect_pair(pair, ctx, pool, rows) do
    setup = rows[pair.source]
    payoff = rows[pair.payoff]

    with :ok <- usable(ctx, setup),
         :ok <- usable(ctx, payoff),
         :ok <- allowed(ctx, ctx, setup, payoff, pair.event),
         :ok <- primer(pair, ctx, rows),
         {:ok, extra} <- projectile(ctx, payoff, rows[pair[:projectile]]) do
      props = Map.merge(pool[pair.source].actions.gives[pair.event], pool[pair.payoff].actions.uses[pair.event])
      timing(ctx, ctx, setup, payoff, pair.event, Map.merge(props, extra))
    end
  end

  defp projectile(_, _, nil), do: {:ok, %{}}

  defp projectile(ctx, wall, shot) do
    stats = shot.checked.stats
    buff = %{wall.main | "id" => "FlameWallProjectileBuffPlayer"}

    with :ok <- usable(ctx, shot),
         false <-
           has?(ctx, :only_fire) or stats["deal_no_elemental_damage"] == 1 or
             stats["base_deal_no_lightning_damage"] == 1,
         :ok <- projectile_hit(ctx, shot),
         n when is_number(n) and n > 0 <- value(wall.main, "base_skill_effect_duration", wall.rank),
         window when window > 0 <- round(n * duration(ctx, wall, :skill_duration)),
         low when is_number(low) and low > 0 <-
           value(buff, "flame_wall_minimum_added_lightning_damage_to_add_to_projectile", wall.rank),
         high when is_number(high) and high >= low <-
           value(buff, "flame_wall_maximum_added_lightning_damage_to_add_to_projectile", wall.rank) do
      {:ok, %{wall_ms: window, projectile: shot.name, added_lightning: {low, high}}}
    else
      {:error, _} = error -> error
      _ -> {:error, "The infused wall needs a projectile that can benefit from its added Lightning damage."}
    end
  end

  defp projectile_hit(ctx, row) do
    if "Spell" in row.main["active_skill"]["types"] do
      if SkillRole.spell_hit?(row.key, row.effects, row.checked.stats, ctx.totals), do: :ok, else: :error
    else
      attack(ctx, row)
    end
  end

  # A detonation fuse and the duration of a summoned minion are
  # separate from skill effect duration. Never adjust them as a pair.
  defp timing(first, second, setup, payoff, event, props) do
    with {:ok, props} <- infusion_window(first, second, event, props),
         {:ok, timed} <- duration_on_setup(first, setup, event, props) do
      case event do
        :grenade ->
          if detonator_only?(setup) do
            {:ok, %{timed | fuse_ms: nil}}
          else
            fuse(first, setup, timed)
          end

        :gas_cloud when is_integer(timed.fuse_ms) ->
          with {:ok, adjusted} <- fuse(second, payoff, timed) do
            if adjusted.fuse_ms < adjusted.duration_ms do
              {:ok, adjusted}
            else
              {:error, "The detonator’s fuse is too long to hit the cloud before it expires."}
            end
          end

        :cold_infusion ->
          time = detonation(first, setup, timed.expiry_ms)
          {:ok, %{timed | expiry_ms: time}}

        _ ->
          {:ok, timed}
      end
    end
  end

  defp infusion_window(first, second, event, props)
       when event in [:cold_infusion, :lightning_infusion, :fire_infusion] do
    # Do not assume that a longer timer exclusive to either set is kept.
    increase = min(stat(first, :infusion_duration), stat(second, :infusion_duration))
    window = div(@infusion_ms * (100 + increase), 100)

    if window > 0 do
      {:ok, Map.put(props, :infusion_ms, window)}
    else
      {:error, "No time remains to consume the Infusion."}
    end
  end

  defp infusion_window(_, _, _, props), do: {:ok, props}

  defp fuse(ctx, row, %{fuse_ms: base} = props) do
    case detonation(ctx, row, base) do
      0 -> {:error, "There is no delay left to detonate the grenade."}
      ms -> {:ok, Map.merge(props, %{base_fuse_ms: base, fuse_ms: ms})}
    end
  end

  defp detonation(ctx, row, base) do
    grenade = if "Grenade" in row.main["active_skill"]["types"], do: stat(ctx, :grenade_fuse), else: 0
    increased = max(0, 100 + grenade + support(row, :detonation_time))
    round(base * increased / 100 * multiplier(row, :short_fuse))
  end

  defp duration_on_setup(ctx, row, event, props)
       when event in [:gas_cloud, :toxic_bloom, :fire_infusion, :lightning_infusion, :lingering_arrow] do
    key = if event == :lightning_infusion, do: :expiry_ms, else: :duration_ms
    type = if event == :gas_cloud, do: :ground_duration, else: :skill_duration
    window = round(props[key] * duration(ctx, row, type))

    if window > 0 do
      {:ok, Map.put(props, key, window)}
    else
      {:error, "No time remains to use the setup effect."}
    end
  end

  defp duration_on_setup(_, _, _, props), do: {:ok, props}

  def usable(ctx, row) do
    with :ok <- Validation.skill(ctx, row) do
      if skeleton_buff?(ctx, row) do
        {:error, "This Skeleton provides a buff instead of a living ally."}
      else
        manual_damage(row.checked.stats)
      end
    end
  end

  defp manual_damage(%{"supported_skill_is_triggered" => 1}), do: {:error, "A linked trigger prevents manual use."}
  defp manual_damage(%{"base_deal_no_damage" => 1}), do: {:error, "A linked support prevents direct damage."}
  defp manual_damage(_), do: :ok

  defp allowed(ctx, _, setup, payoff, :war_banner) do
    with :ok <- attack(ctx, setup),
         banner = ctx.skills["WarBannerReservationPlayer"],
         :ok <- usable(ctx, banner) do
      cond do
        payoff.checked.stats["minions_deal_no_damage"] == 1 ->
          {:error, "The linked minion cannot deal attack damage."}

        not reserved?(ctx, banner.main["id"]) or not reserved?(ctx, payoff.main["id"]) ->
          {:error, "Reserve both the Banner and the summoned ally."}

        duration(ctx, banner, :banner_duration) <= 0 ->
          {:error, "No Banner duration remains."}

        true ->
          :ok
      end
    end
  end

  defp allowed(ctx, _, spirits, _, :raging_spirits) do
    cond do
      spirits.checked.stats["minions_deal_no_damage"] == 1 -> {:error, "These Spirits cannot deal damage."}
      not reserved?(ctx, spirits.main["id"]) -> {:error, "Reserve Raging Spirits on this set first."}
      true -> :ok
    end
  end

  defp allowed(ctx, _, skeleton, cleric, :reviving_skeleton) do
    if skeleton.checked.stats["minions_cannot_be_damaged"] == 1 do
      {:error, "The Skeleton cannot take damage for the Cleric to heal."}
    else
      require_reservations(ctx, [skeleton, cleric])
    end
  end

  defp allowed(ctx, _, skeleton, consumer, :sacrificed_skeleton) do
    sacrifice = ctx.skills["SacrificePlayer"]

    if consumer.checked.stats["minions_deal_no_damage"] == 1 do
      {:error, "The raised Zombie cannot deal damage."}
    else
      with :ok <- usable(ctx, sacrifice), do: require_reservations(ctx, [sacrifice, skeleton])
    end
  end

  defp allowed(ctx, _, bolt, snap, :frostbolt_blast) do
    cold = SkillRole.spell_sources(%{snap.main | "id" => "SnapColdPlayer"}, :hit)

    if blocked_spell?(ctx, bolt) or not SkillRole.spell_damage?(cold, snap.checked.stats, ctx.totals) do
      {:error, "The active damage restrictions prevent a Cold blast."}
    else
      :ok
    end
  end

  defp allowed(ctx, _, _, attack, :shield_wave) do
    if attack.checked.stats["cannot_be_empowered_by_warcries"] == 1 do
      {:error, "The shield attack cannot be empowered."}
    else
      attack(ctx, attack)
    end
  end

  defp allowed(ctx, _, rod, salvo, :lingering_arrow) do
    with :ok <- attack(ctx, rod), do: attack(ctx, salvo, :lingering_arrow)
  end

  defp allowed(ctx, other, _, payoff, :toxic_bloom) do
    cond do
      Enum.any?([ctx, other], &(has?(&1, :only_fire) or has?(&1, :no_damage_over_time))) ->
        {:error, "Poison damage is blocked on this set."}

      true ->
        attack(other, payoff)
    end
  end

  defp allowed(ctx, other, setup, payoff, event) when event in [:gas_cloud, :grenade] do
    with :ok <- attack(ctx, setup, event), :ok <- attack(other, payoff) do
      cond do
        event == :gas_cloud and
            (has?(ctx, :no_elemental_damage) or setup.checked.stats["deal_no_elemental_damage"] == 1) ->
          {:error, "The cloud cannot deal its Fire explosion damage."}

        event == :gas_cloud and setup.checked.stats["ground_effects_cannot_trigger"] == 1 ->
          {:error, "The linked ground effect cannot trigger."}

        true ->
          :ok
      end
    end
  end

  defp allowed(ctx, other, setup, payoff, event) do
    stats = payoff.checked.stats

    cond do
      setup.checked.stats["remnants_affect_allies_in_presence_instead"] == 1 ->
        {:error, "This Remnant benefits allies instead of the caster."}

      stats["cannot_consume_infusions"] == 1 or stats["cannot_consume_#{event}s"] == 1 ->
        {:error, "A support prevents consumption of this Infusion."}

      has?(other, :no_elemental_damage) or stats["deal_no_elemental_damage"] == 1 ->
        {:error, "Check the elemental damage restrictions before using this Infusion."}

      blocked_spell?(other, payoff) or blocked_spell?(ctx, setup) ->
        {:error, "Damage conversion prevents this spell from dealing damage."}

      true ->
        :ok
    end
  end

  defp detonator_only?(row), do: row.checked.stats["grenade_only_detonate_from_detonators"] == 1

  defp reload(rows) do
    for row <- rows, row.checked.stats["active_skill_cannot_manually_reload"] == 1 do
      bolts = row.checked.stats["crossbow_load_x_bolts_on_dodge"]

      if is_integer(bolts) and bolts > 0 do
        "Dodge Roll to load #{row.name} before firing. Manual reloading is disabled."
      else
        "Start with a loaded bolt for #{row.name}. Manual reloading is disabled."
      end
    end
  end

  defp require_reservations(ctx, rows) do
    if Enum.all?(rows, &reserved?(ctx, &1.main["id"])) do
      :ok
    else
      {:error, "Reserve both skills on this set first."}
    end
  end

  defp blocked_spell?(ctx, row) do
    original = Enum.find(ctx.input.skills, &(Path.basename(&1.id) == row.key))
    not is_nil(SkillRole.blocked_spell(ctx.input, original, ctx.totals))
  end

  def attack(ctx, row), do: attack(ctx, row, nil)

  defp attack(ctx, row, event) do
    weapon = ctx.items["main" <> ctx.input.weapon_set]

    cond do
      event != :grenade and detonator_only?(row) ->
        {:error, "Planned Fuse prevents automatic detonation. Use a detonator to trigger the grenade."}

      not SkillRole.available_attack?(row.effects, weapon, ctx.totals, row.checked.stats, event) ->
        {:error, "Use a direct player attack with this weapon."}

      reason = Validation.hit_blocker(ctx, row) ->
        {:error, reason}

      true ->
        :ok
    end
  end

  def applies?(ctx), do: ctx.pairs != []
  def kills?(_), do: false
  def fields(%{scenario: :opening}), do: []
  def fields(ctx), do: Resources.pools(ctx)

  def evaluate(ctx, inputs) do
    rows = Map.new(ctx.skills, fn {_, row} -> {row.key, row} end)

    banner_ready =
      Enum.any?(ctx.pairs, fn {pair, _} -> pair.event == :war_banner end) and
        Enum.any?(
          Glory.evaluate(ctx, inputs),
          &match?(%{key: "WarBannerReservationPlayer", facts: %{spent: [_ | _]}}, &1)
        )

    for {pair, proof} <- ctx.pairs do
      first = ctx.gems[pair.source]["name"]
      second = ctx.gems[pair.payoff]["name"]
      title = Enum.map_join(Pairings.steps(pair), " → ", &ctx.gems[&1]["name"])
      key = Enum.join([pair.event | Pairings.steps(pair)], "-")

      with {:ok, values} <- proof,
           :ok <- placement(pair, ctx, banner_ready),
           :ok <- Resources.affordable(ctx, rows[pair.source], inputs),
           :ok <- Resources.affordable(ctx, rows[pair.payoff], inputs, values[:extra_cost] || 0),
           :ok <- pay_projectile(ctx, rows[pair[:projectile]], inputs) do
        {summary, lines} = describe(pair.event, values, first, second)
        lines = lines ++ reload([rows[pair.source], rows[pair.payoff]])
        opening = ctx.scenario == :opening

        result(key, title, if(opening, do: "Requires multiple actions", else: summary), lines, %{
          pair: pair,
          status: :conditional,
          requirements: values,
          opportunity: not opening
        })
      else
        {:error, reason} -> unavailable(key, title, reason)
      end
    end
  end

  defp placement(%{event: :war_banner}, %{scenario: scenario}, false) when scenario != :opening,
    do: {:error, "Insufficient Glory to place War Banner during this encounter."}

  defp placement(_, _, _), do: :ok

  defp pay_projectile(_, nil, _), do: :ok
  defp pay_projectile(ctx, row, inputs), do: Resources.affordable(ctx, row, inputs)

  def describe(:gas_cloud, props, first, second) do
    {"Detonate a gas cloud",
     [
       "Let #{first} create a cloud, then hit it with #{second} before the cloud expires. Cloud duration is #{seconds(props.duration_ms)}.",
       if(props.stages, do: "Charge to all #{props.stages} stages before firing the detonator."),
       if(props.fuse_ms, do: "Allow for the detonator’s #{seconds(props.fuse_ms)} fuse."),
       "The cloud supplies the Fire explosion. Its damage is separate from the detonating hit. Early detonation trades away remaining poison exposure."
     ]}
  end

  def describe(:grenade, %{fuse_ms: nil}, first, second) do
    {"Detonate a live grenade",
     [
       "Fire #{first}, then hit the grenade with the explosion from #{second}.",
       "Planned Fuse prevents automatic detonation. Trigger the grenade before replacing it at the active limit."
     ]}
  end

  def describe(:grenade, props, first, second) do
    {"Detonate a live grenade",
     [
       "Fire #{first}, then hit the grenade with the explosion from #{second} before its fuse runs out.",
       "The fuse lasts #{seconds(props.fuse_ms)}. Account for reloading and projectile travel. A cloud that forms afterwards needs another hit."
     ]}
  end

  def describe(:toxic_bloom, props, _, second) do
    {"Trigger Toxic Pustule",
     [
       "Stand in the Bloom and hit with #{second}. The window is #{seconds(props.duration_ms)}. Budget for #{props.extra_cost}% increased Mana cost while inside.",
       "Poison accelerates the burst. Base detonation time is #{seconds(props.base_fuse_ms)}. Neither stored poison nor an immediate explosion is assumed."
     ]}
  end

  def describe(:war_banner, _, first, second) do
    {"Strengthen allied attacks",
     [
       "Activate #{second} and War Banner. Hit enemies with #{first} to build Glory. Your summons cannot earn it for you.",
       "Place War Banner at full Glory. Keep your attacking allies inside its aura. Check the Banner timing and total Spirit reservation before relying on it."
     ]}
  end

  def describe(:raging_spirits, props, first, second) do
    {"Summon with Fire Spells",
     [
       "Keep #{first} active and cast #{second} yourself. Up to #{props.per_cast} Spirits can join per action, with a base limit of #{props.limit}.",
       "Base duration is #{seconds(props.duration_ms)}. The Spirits attack as minions. Your spell modifiers do not automatically boost their hits."
     ]}
  end

  def describe(:lingering_arrow, props, first, second) do
    {"Explode a lingering arrow",
     [
       "Plant #{first} ahead of you. Aim #{second} at it within #{seconds(props.duration_ms)}, while the arrow remains.",
       "A missile landing close enough destroys the arrow for a larger explosion. Replace spent arrows before firing again."
     ]}
  end

  def describe(:shield_wave, props, first, second) do
    hit =
      if props.shatter do
        "Place #{second} and let enemies shatter a segment, or shatter it yourself with a Slam, Warcry or Shield Charge. The explosion must hit."
      else
        "Hit an enemy with #{second} while empowered."
      end

    {"Trigger Shield Wave",
     [
       "Use #{first} near enemies. #{hit}",
       "Gain one possible Shield Wave per #{props.power} enemy Power, counting up to #{props.cap}. Any positive Power allows at least one."
     ]}
  end

  def describe(:reviving_skeleton, _, first, second) do
    {"Heal and revive Skeletons",
     [
       "Reserve Spirit for both #{first} and #{second}. The Cleric can heal other minions and revive fallen Skeletons. Check the Spirit cost for the number you summon."
     ]}
  end

  def describe(:frostbolt_blast, _, first, second) do
    {"Cast on a projectile",
     ["Fire #{first}, then cast #{second} on the moving projectile for a larger Cold blast before it reaches terrain."]}
  end

  def describe(:sacrificed_skeleton, props, first, second) do
    {"Supply a corpse without a kill",
     [
       "Reserve #{first} and Sacrifice. Use a living Skeleton in place of a corpse for #{second}. Sacrifice slows revival, so allow time for a replacement.",
       if(props[:blast],
         do: "Check Spirit for your minion count. The explosion is conditional on a living, expendable Skeleton.",
         else: "Check the Spirit cost for your minion count. No Power Charge or empowered Zombie is assumed."
       )
     ]}
  end

  def describe(event, props, first, second) do
    {element, use} =
      case event do
        :cold_infusion ->
          {"Cold", "Let #{first} detonate after its #{seconds(props.expiry_ms)} delay."}

        :lightning_infusion ->
          {"Lightning",
           "Wait for #{first} to expire after #{seconds(props.expiry_ms)} or #{props.hits} bolts fired, whichever comes first."}

        :fire_infusion ->
          {"Fire",
           "Hit the target of #{first} for #{props.threshold}% of its Ailment Threshold within #{seconds(props.duration_ms)} or kill it. Against a lone boss, meet the damage threshold."}
      end

    {"Supply a #{element} Infusion",
     [
       use,
       "Collect the #{element} Infusion and cast #{second} within #{seconds(props[:infusion_ms] || @infusion_ms)}, before another skill spends it. Only that use is assumed to be infused.",
       props[:benefit],
       wall_instruction(props)
     ]}
  end

  defp wall_instruction(%{projectile: name, wall_ms: ms, added_lightning: {low, high}}) do
    "Fire #{name} through the wall within #{seconds(ms)}. Projectiles that pass through gain #{number(low)} to #{number(high)} added Lightning damage before modifiers."
  end

  defp wall_instruction(%{projectile: name}),
    do: "Fire #{name} through the infused wall to gain added Lightning damage."

  defp wall_instruction(_), do: nil

  defp seconds(ms), do: "#{number(ms / 1000)} s"
end
