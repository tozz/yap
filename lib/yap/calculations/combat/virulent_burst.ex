defmodule Yap.Calculations.Combat.VirulentBurst do
  @moduledoc """
  Optional, observed Viper Strike triggers. A dash on first contact with
  each target and the attacks following one opening ambush may overlap.
  Trigger once per attack and only after both stab hits have landed.
  """
  alias Yap.Calculations.Combat.Damage
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.{Checks, Values}

  @duration "base_osm_duration"
  @empower "viper_strike_on_first_hit_from_stealth_empower_the_next_X_melee_attacks_to_trigger_poison_nova"

  def fields(%{mechanic: :viper, ctx: ctx, row: row}) do
    with %{status: :calculated, provisional: false, hands: hands, burst_limit: n} when is_integer(n) <- ctx.report.viper,
         [%{"id" => "ViperStrikePlayer"} = main, %{"id" => "TriggeredViperStrikeNovaPlayer"} = nova] <- row.effects,
         true <- Checks.socket?(ctx.gems[row.key], row.effects),
         true <- Values.constant?(nova, "secondary_skill_triggered_by_primary_skill_of_gem", 1),
         true <- ~w(Attack Hit Triggered InbuiltTrigger) -- nova["active_skill"]["types"] == [],
         true <- Values.constant?(main, "melee_conditional_step_distance", 10),
         true <- Values.constant?(main, "base_melee_dash_range", 68),
         [_, %{"id" => "ViperStrikeStealthPlayer"}] <- main["stat_sets"],
         duration when is_integer(duration) and duration > 0 <- Values.value(main, @duration),
         ^duration <- Values.constants(main, "ViperStrikeStealthPlayer")[@duration],
         true <- Enum.all?(hands, &is_map(&1.burst)),
         rank when is_integer(rank) <- ctx.viper_rank,
         true <- Values.free_at_rank?(nova, rank),
         nil <- Values.cooldown(nova, rank),
         count when count in 1..20 <- Values.value(main, @empower, rank) do
      [
        Context.field(:dash_burst, "Dash to each new target (1 for yes)", 0, 0..1),
        Context.field(
          :empowered,
          "Empowered attacks within #{Context.number(duration / 1000)} s of the opening ambush (0–#{count})",
          0,
          0..count
        )
      ] ++
        if(length(hands) == 2, do: [Context.field(:burst_hand, "Burst dagger (1 main, 2 off hand)", 1, 1..2)], else: [])
    else
      _ -> []
    end
  end

  def fields(_), do: []

  def attach(poison, attack, values) do
    dash = values[:dash_burst] == 1
    count = Map.get(values, :empowered, 0)
    hand = Map.get(values, :burst_hand, 1)

    with true <- dash or count > 0,
         [_, %{max: max} | _] <- fields(attack),
         %{burst: hit} when is_map(hit) <- Enum.at(poison.hands, hand - 1) do
      trigger = %{
        dash: dash,
        remaining: min(count, max),
        duration: Values.value(attack.row.main, @duration),
        hit: hit,
        amount: Damage.mitigate(hit.by_type, attack.ctx, values)
      }

      Map.put(poison, :trigger, trigger)
    else
      _ -> poison
    end
  end
end
