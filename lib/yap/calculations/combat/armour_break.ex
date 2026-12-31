defmodule Yap.Calculations.Combat.ArmourBreak do
  @moduledoc """
  Track Armour Breaker on the current enemy. The causing hit and any
  simultaneous hits see the original armour. A new pack target, expiry
  or a missed payment cannot carry a previous enemy's debuff forward.
  """
  alias Yap.Calculations.{CompanionDamage, Requirements, Viper, WeaponDamage}
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Combat.{Damage, Timeline}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.{Checks, Conversion, SupportStats, UtilitySkills, Values}
  alias Yap.Calculations.Synergies.Hit

  @duration 15_000
  @posture ~w(support_apply_daze_on_armour_break support_daze_break_duration_ms)
  @rage ~w(gain_x_rage_on_melee_hit support_rage_attack_damage_+%_final support_rage_attack_speed_+%_while_not_at_maximum_rage)
  @more "support_increased_armour_break_armour_break_amount_+%_final"
  @distance "support_close_combat_attack_damage_+%_final_from_distance"

  def prepare(%{row: %{key: "SkillGemArmourBreaker"} = row, ctx: ctx, rank: rank}, values) do
    key = ctx.input.weapon_set
    hand = ctx.items["main" <> key]
    types = row.main["active_skill"]["types"]

    # The 1.0.0c tree ships with the 1.0.0 gear export.
    with true <- ctx.patch in ["1.0.0", "1.0.1"],
         true <- Checks.socket?(ctx.gems[row.key], row.effects),
         :armour_break <- UtilitySkills.read(row.key, ctx.gems[row.key], row.effects),
         true <- ~w(Attack Melee Strike Hit Area) -- types == [],
         true <- row.main["active_skill"]["weapon_restrictions"] == ["One Hand Mace", "Two Hand Mace"],
         true <- row.checked.stats["cannot_break_armour"] != 1,
         nil <- Validation.hit_blocker(ctx, row),
         %{type: type} when type in ["One Hand Mace", "Two Hand Mace"] <- hand,
         true <- Requirements.verifiable?(hand),
         false <- missing_rank?(hand),
         false <- Requirements.dual_wielding?(ctx.items, key),
         amount when is_integer(amount) and amount > 0 <- Values.value(row.main, "apply_X_armour_break_on_hit", rank),
         true <- links?(ctx, row) do
      increase = Context.stat(ctx, :armour_break_amount)
      broken = floor(amount * max(0, 100 + increase) / 100 * Context.multiplier(row, @more))
      {source, parts, exposed} = parts(ctx, row, rank, hand, values)
      duration = max(0, round(@duration * (100 + Context.stat(ctx, :armour_break_duration)) / 100))

      %{
        amount: broken,
        duration: duration,
        exposed: exposed,
        armour: values.target_armour,
        source: source,
        parts: parts,
        packs: values.scenario == "packs"
      }
    else
      _ -> nil
    end
  end

  def prepare(_, _), do: nil

  def missing_rank?(%{flags: flags, values: values}) do
    :anchor_on_stun in flags and not is_integer(values[:melee_ranks])
  end

  def missing_rank?(_), do: false

  # The minimum estimate excludes proximity bonuses, Rage gained on
  # hit and speed while below maximum Rage. Only omit conditional gains
  # if this export has no accompanying loss or flat damage change.
  defp links?(ctx, row) do
    Enum.all?(row.checked.links, fn key ->
      gem = ctx.gems[key]

      case ctx.input.scaling[gem["id"]]["effects"] do
        [main] = parts ->
          stats = Values.constants(main)

          extra =
            case {main["id"], Map.to_list(stats)} do
              {id, [{@more, n}]}
              when id in ["SupportArmourDemolisherPlayer", "SupportArmourDemolisherPlayerTwo"] and n > 0 ->
                true

              {id, [{@distance, n}]} when id in ["SupportCloseCombatPlayer", "SupportCloseCombatPlayerTwo"] and n > 0 ->
                true

              {id, _} when id in ~w(SupportRagePlayer SupportRagePlayerTwo SupportRagePlayerThree) ->
                fields = if id == "SupportRagePlayerThree", do: @rage, else: Enum.take(@rage, 2)

                Map.keys(stats) -- fields == [] and map_size(stats) == length(fields) and
                  stats["support_rage_attack_damage_+%_final"] == 0 and Enum.all?(stats, fn {_, n} -> n >= 0 end)

              {"SupportDazedBreakPlayer", _} ->
                Map.keys(stats) -- @posture == [] and map_size(stats) == length(@posture)

              _ ->
                false
            end

          SupportStats.provider?(key, gem, parts) and
            (SupportStats.separate_from_hit?(parts) or
               (extra and SupportStats.constant_effect?(parts, [@more, @distance | @rage ++ @posture])))

        _ ->
          false
      end
    end)
  end

  defp parts(ctx, row, rank, hand, values) do
    project = ctx[:project_weapon] == true or values[:project_weapon] == true

    with false <- (values[:hit_left] || 0) > 0,
         false <- Damage.extra_conversion?(ctx) or Damage.uncertain?(ctx),
         nil <- Conversion.weapon(row.main),
         level when is_integer(level) <- Viper.damage_multiplier(row.main, rank),
         {source, ranges} <- ranges(ctx, hand, project) do
      {ctx, scopes} =
        if hand.type == "Two Hand Mace" do
          bonus = Context.stat(ctx, :two_handed_damage) + Context.stat(ctx, :two_handed_melee_damage)
          {update_in(ctx.totals, &Map.update(&1, :attack_damage, bonus, fn n -> n + bonus end)), []}
        else
          {ctx, [:one_handed_damage, :one_handed_melee_damage]}
        end

      average = WeaponDamage.attack_base(ranges, ctx.totals, nil)

      scopes = [:melee_damage, :area_damage, :attack_area_damage | scopes]
      amounts = Damage.scale_attack(average, ctx, row, values, level, scopes)
      physical = Damage.mitigate(Map.take(amounts, ["physical"]), ctx, %{values | target_armour: 0})
      other = Damage.mitigate(Map.delete(amounts, "physical"), ctx, values)
      bonus = Context.stat(ctx, :damage_fully_broken)

      exposed =
        if values.target_armour > 0 and bonus != 0 do
          trial = update_in(ctx.totals, &Map.update(&1, :generic_damage, bonus, fn n -> n + bonus end))

          Damage.scale_attack(average, trial, row, values, level, scopes)
          |> Damage.mitigate(ctx, %{values | target_armour: 0})
        end

      {source, {physical, other}, exposed}
    else
      _ -> {:unknown, nil, nil}
    end
  end

  defp ranges(ctx, hand, true) do
    if projected = CompanionDamage.project(ctx.input.gear, hand.id, 100) do
      {:base, Map.new(projected.added, fn {key, {a, b}} -> {key, %{"min" => round(a), "max" => round(b)}} end)}
    end
  end

  defp ranges(_, hand, false) do
    if map_size(hand.damage) > 0 and Hit.consistent?(hand, hand.damage), do: {:weapon, hand.damage}
  end

  def hit(%{exposed: amount}, 0) when is_number(amount), do: amount
  def hit(%{parts: {physical, other}}, armour), do: other + Damage.after_armour(physical, armour, 0.75)

  def timeline(nil, _), do: []
  def timeline(%{armour: 0}, _), do: []
  def timeline(%{amount: 0}, _), do: []
  def timeline(%{duration: 0}, _), do: []

  def timeline(model, strikes) do
    span = if model.packs, do: Timeline.bucket(), else: Timeline.window()

    for %{kind: :attack, at: time, target: target} <- strikes, reduce: [] do
      windows ->
        armour = at(windows, time, model.armour)

        if armour > 0 do
          expiry = min((target + 1) * span, time + model.duration)
          [{time, expiry, max(0, armour - model.amount)} | windows]
        else
          windows
        end
    end
  end

  def at(windows, time, default) do
    Enum.find_value(windows, default, fn {start, finish, armour} ->
      if time > start and time <= finish, do: armour
    end)
  end
end
