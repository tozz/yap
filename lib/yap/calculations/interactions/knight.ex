defmodule Yap.Calculations.Interactions.Knight do
  @moduledoc false

  alias Yap.Calculations.Interactions.{Glory, Resources}
  alias Yap.Calculations.Mechanics
  alias Yap.Calculations.Mechanics.{Checks, CombatStats, Parameters, Values}
  import Yap.Calculations.Interactions.Context

  @squire "SquireCompanionPlayer"
  @link "HolyflameLinkPlayer"

  def applies?(ctx), do: source(ctx, @squire) || source(ctx, @link) || enthusiast?(ctx) || Glory.applies?(ctx)
  def kills?(ctx), do: Glory.applies?(ctx) && Glory.kills?(ctx)

  def fields(ctx) do
    used =
      if source(ctx, @squire) && ctx.scenario != :opening do
        initial = if match?({:ok, _}, ctx.squire), do: 1, else: 0
        [field(:used, "Different skills the Squire used in 8 s", initial, 0..8)]
      else
        []
      end

    linked =
      if source(ctx, @link) && ctx.scenario != :opening do
        [
          Resources.life_field(ctx),
          field(:link_rank, "Holyflame Link rank on helmet", 1, 1..20),
          field(:linked, "Seconds linked to one ally", 30, 0..30)
        ]
      else
        []
      end

    used ++ Enum.reject(linked, &is_nil/1) ++ Glory.fields(ctx)
  end

  def evaluate(ctx, values) do
    [squire(ctx, values), link(ctx, values), gems(ctx) | Glory.evaluate(ctx, values)]
    |> Enum.reject(&is_nil/1)
  end

  defp squire(ctx, values) do
    if summon = source(ctx, @squire) do
      with true <- squire_socket?(ctx),
           %{recent_damage_percent: bonus, levels_below_player: below} <- Parameters.read(summon),
           base when is_integer(base) <- Values.ranked(summon, :base_attributes, ctx.rank),
           true <- ctx.level > 1 do
        used = Map.get(values, :used, 0)
        shared = if stat(ctx, :companion_strength) == 1, do: ctx.attributes.str, else: 0
        attrs = %{"strength" => base + shared, "dexterity" => base, "intelligence" => base}
        {socket, attrs} = socket(ctx.squire, attrs)

        result(
          :squire,
          "Level #{ctx.level - below} Squire",
          "#{bonus * used}% more companion damage from recent skills",
          [
            "Each different skill the Squire uses within 8 s adds #{bonus}% more damage. Repeating a skill gives no additional credit.",
            socket,
            "Before the Squire’s own equipment, #{attrs["strength"]} Strength, #{attrs["dexterity"]} Dexterity and #{attrs["intelligence"]} Intelligence at summon rank #{ctx.rank}.",
            if(shared > 0,
              do: "Sturdy Ally contributes #{shared} of your Strength. Verify the player’s attribute rolls."
            ),
            if(not Mechanics.companions_allowed?(ctx.report, ctx.cost.companions),
              do: "Check permission to keep this many different companions active together."
            ),
            "Only the Squire’s actions count. Equip its weapon separately and check the requirements before counting any uses."
          ],
          %{used: used, more: bonus * used, level: ctx.level - below, shared: shared, attributes: attrs}
        )
      else
        _ -> unavailable(:squire, "Summon Squire", "Check the summon level and socket requirements.")
      end
    end
  end

  defp squire_socket?(ctx) do
    Enum.any?(ctx.input.granted_skills, &Checks.squire?(ctx.input.scaling[&1]["effects"]))
  end

  defp socket({:ok, target}, attrs) do
    boosted = Enum.reduce(target.attributes, attrs, fn key, acc -> Map.update!(acc, key, &(&1 + target.bonus)) end)
    names = Enum.map_join(target.attributes, " and ", &String.capitalize/1)

    {"If socketed, #{target.name} adds #{target.bonus} #{names}. It requires #{target.minimum} of each at rank #{target.tier}.",
     boosted}
  end

  defp socket({:error, {:squire_level, skill, level}}, attrs),
    do: {"#{skill} requires the player to reach level #{level}. Its socket contributes nothing yet.", attrs}

  defp socket(_, attrs), do: {"No Squire socket has been verified for this set.", attrs}

  defp link(ctx, values) do
    if effect = source(ctx, @link) do
      rank = Map.get(values, :link_rank, 1)
      active = Map.get(values, :linked, 0)
      life = Resources.life(ctx, values)
      recipient = if squire_socket?(ctx) and not is_nil(source(ctx, @squire)), do: "Squire", else: "ally"

      with true <- Checks.link?(effect),
           %{player_life_percent: percent} <- Parameters.read(effect),
           {low, high} when is_integer(low) and low > 0 and is_integer(high) <- Values.range(effect, :linked_fire, rank),
           taken when is_integer(taken) <- Values.ranked(effect, :minion_damage_taken_percent, rank),
           {%{} = cast, %{} = rate} <- Resources.granted_payment(ctx, effect, rank, values),
           :ok <- Resources.payable(ctx, cast),
           cost = Map.new(rate, fn {pool, amount} -> {pool, amount * active / 60} end),
           :ok <- Resources.payable(ctx, cost) do
        life_bonus = div(life * percent, 100)

        summary =
          if active == 0 do
            "No active link · no transfer"
          else
            "+#{low + life_bonus}–#{high + life_bonus} Fire to the linked #{recipient}’s attacks for #{active} s"
          end

        result(
          :holyflame,
          "Holyflame Link",
          summary,
          [
            "The Hallowed Monarch grants the link. At rank #{rank}, its base is #{low}–#{high}. #{percent}% of #{life} player Life adds #{life_bonus} while linked.",
            if(cast.life > 0 or cast.mana > 0, do: "The initial cast costs #{Resources.describe(cast)}."),
            "Allow #{Resources.describe(cost)} over the linked period before recovery. The player gains no added Fire. Linked minions take #{abs(taken)}% less damage while linked.",
            if(cost.life >= life, do: "This much Life requires recovery to maintain the link."),
            if(not has?(ctx, :fixed_life) and ctx.report.ratings.status.life != :known,
              do: "Your current Life estimate is incomplete. Check your displayed maximum Life."
            ),
            "Assumes one living ally in range. No rare monster modifiers are included."
          ],
          %{
            seconds: active,
            cast: cast,
            life: life,
            base: {low, high},
            per_hit: if(active > 0, do: life_bonus, else: 0),
            player: 0,
            mana: cost.mana,
            life_cost: cost.life,
            recipient: recipient
          }
        )
      else
        {:error, reason} -> unavailable(:holyflame, "Holyflame Link", reason)
        _ -> unavailable(:holyflame, "Holyflame Link", "Check the granted skill and its rank on this helmet.")
      end
    end
  end

  defp enthusiast?(ctx), do: CombatStats.matches?(ctx.stats, :enthusiast)

  defp gems(ctx) do
    if enthusiast?(ctx) do
      counts = ctx.sockets |> Enum.filter(&(&1["kind"] == "support")) |> Enum.frequencies_by(& &1["color"])

      activated =
        for {color, name} <- [{"r", "maximum Life"}, {"b", "maximum Mana"}, {"g", "movement speed"}],
            Map.get(counts, color, 0) >= 10,
            do: name

      summary =
        case activated do
          [] -> "No colour has reached 10 supports"
          names -> "5% increased " <> Enum.join(names, ", ")
        end

      result(
        :gems,
        "Gem Enthusiast",
        summary,
        [
          "Socketed player supports across sets · #{counts["r"] || 0} red, #{counts["b"] || 0} blue, #{counts["g"] || 0} green.",
          "These conditional bonuses are shown separately from the character ratings."
        ],
        %{colors: counts, activated: activated}
      )
    end
  end
end
