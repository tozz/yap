defmodule Yap.Calculations.Combat.Attack do
  @moduledoc """
  Identify the actions the player can actually take on one set. The
  separate socket in Mirage Deadeye is an experiment, never a player row.
  """
  alias Yap.Calculations.{Chains, Grants, Mechanics, SkillRole}
  alias Yap.Calculations.Chains.{Mirage, Orbit, Validation}
  alias Yap.Calculations.Combat.{Roster, Thunder}
  alias Yap.Calculations.Interactions.{Context, Resources, Timing}

  # Retain an unsupported proposal in the selector. A different attack
  # is a separate experiment that needs an explicit choice.
  def options(ctx, "idle"), do: [{"No player attack", "idle"} | options(ctx, nil)]

  def options(ctx, preferred) do
    ctx
    |> Context.ordered_skills()
    |> Enum.flat_map(fn row ->
      cond do
        playable?(ctx, row) ->
          [{row.name, row.key}]

        row.key == preferred and SkillRole.role(ctx.gems[row.key], row.effects) == :damage ->
          [{"#{row.name} · unavailable", row.key}]

        true ->
          []
      end
    end)
  end

  defp playable?(ctx, row) do
    independent?(ctx, row) and Validation.skill(ctx, row) == :ok
  end

  defp independent?(ctx, row) do
    hand = ctx.items["main" <> ctx.input.weapon_set]

    is_nil(ctx.report.blockers[:generic_damage]) and
      Chains.player_hit?(row.main) and
      SkillRole.independent_attack?(row.effects, hand, ctx.totals, row.checked.stats) and
      SkillRole.role(ctx.gems[row.key], row.effects) == :damage and
      row.checked.stats["base_deal_no_damage"] != 1 and
      row.checked.stats["supported_skill_is_triggered"] != 1 and
      not Enum.any?(~w(CrossbowAmmoSkill DetonatesAfterTime), &(&1 in row.main["active_skill"]["types"]))
  end

  def select(ctx, key) do
    selected = Enum.find(Context.ordered_skills(ctx), &(&1.key == key))
    row = if selected && playable?(ctx, selected), do: selected

    chain =
      if row do
        Enum.find_value([:decay, :vortex], fn kind ->
          case Validation.check(kind, ctx, ctx, key) do
            {:ok, chain} -> chain
            _ -> nil
          end
        end)
      end

    thunder = if is_nil(chain), do: Thunder.check(ctx, row)

    mode =
      cond do
        is_nil(row) -> :none
        chain -> chain.kind
        thunder -> thunder.kind
        row.main["id"] == "ViperStrikePlayer" -> :viper
        true -> :direct
      end

    mirage = if row, do: Mirage.target(ctx, key)
    roster = Roster.active(ctx)
    {allies, missing} = allies(ctx)
    minions = for actor <- roster, not actor.companion, do: actor.name

    {blades, reason} =
      if mode == :decay and key == Orbit.producer() and is_map(ctx.skills["BladeVortexPlayer"]) do
        case Orbit.check(ctx) do
          {:ok, proof} -> {proof, nil}
          {:error, reason} -> {nil, reason}
        end
      else
        {nil, nil}
      end

    %{
      ctx: ctx,
      row: row,
      mechanic: mode,
      thunder: thunder,
      blades: blades,
      blade_issue: reason,
      repeat?: not is_nil(row) and Chains.repeated?(row.main),
      condition: chain && chain.condition,
      mirage: mirage,
      allies: allies ++ minions,
      roster: roster,
      missing: missing,
      missing_attack: is_binary(key) and key != "idle" and is_nil(row),
      unavailable: if(is_nil(row) and key != "idle", do: reason(ctx, selected))
    }
  end

  defp reason(ctx, nil) do
    Enum.find_value(Context.ordered_skills(ctx), fn row ->
      if SkillRole.role(ctx.gems[row.key], row.effects) == :damage do
        restriction(ctx, row)
      end
    end) || List.first(ctx.report.blockers[:generic_damage] || []) ||
      "No repeatable player attack on this set. Check the skills and equipped weapon in Weapon sets."
  end

  defp reason(ctx, selected) do
    restriction(ctx, selected) || List.first(ctx.report.blockers[:generic_damage] || []) ||
      "#{selected.name} cannot be used as a repeatable player attack."
  end

  defp restriction(ctx, row) do
    case Validation.skill(ctx, row) do
      {:error, reason} ->
        "#{row.name} · #{reason}"

      :ok ->
        types = row.main["active_skill"]["types"]

        cond do
          row.key == Orbit.consumer() -> "Use Whirling Blades to supply Impales before channelling Blade Vortex."
          "CrossbowAmmoSkill" in types -> "#{row.name} uses ammunition. Combat excludes attacks with reload timing."
          "DetonatesAfterTime" in types -> "#{row.name} has a fuse. Delayed hits are excluded."
          true -> nil
        end
    end
  end

  defp allies(ctx) do
    keys = ctx.cost.companions
    names = Enum.map(keys, &ally(ctx, &1))

    cond do
      not Mechanics.companions_allowed?(ctx.report, keys) ->
        {[], "These companions cannot be active together on this set."}

      nil in names ->
        {[], "Check each companion’s reservation, skill and active set before including their damage."}

      true ->
        {names, nil}
    end
  end

  defp ally(ctx, "SquireCompanionPlayer" = id) do
    if available?(ctx, id) do
      case ctx.squire do
        {:ok, skill} -> "Squire · #{skill.name}"
        {:error, _} -> nil
        _ -> "Squire"
      end
    end
  end

  defp ally(ctx, id) do
    case Context.source(ctx, id) do
      nil ->
        Enum.find_value(ctx.skills, fn {_, row} ->
          if row.key == id and Validation.skill(ctx, row) == :ok, do: row.name
        end)

      source ->
        if available?(ctx, id), do: source["active_skill"]["display_name"]
    end
  end

  defp available?(ctx, id) do
    source = Context.source(ctx, id)
    not is_nil(source) and (is_nil(ctx.report.blockers[:reservation]) or not Grants.reserves_spirit?(source))
  end

  def configure(%{ctx: ctx, row: row} = attack, values, mode) do
    rank =
      case row do
        nil -> nil
        %{main: %{"id" => "ViperStrikePlayer"}} -> ctx.viper_rank || row.rank
        _ -> row.rank
      end

    cooldown = if row, do: Timing.recharge(ctx, row)
    cost = if row, do: cost(ctx, row, row.main, rank)

    proof =
      case attack.mechanic do
        :decay -> Chains.evidence(:decay, ctx.input.scaling, values.herald)
        :vortex -> Chains.evidence(:vortex, ctx.input.scaling, values.vortex)
        :thunder -> attack.thunder
        _ -> nil
      end

    setup =
      case {attack.mechanic, proof} do
        {:decay, %{}} ->
          %{mana: 0, life: 0}

        {:vortex, %{effect: effect}} ->
          cost(ctx, %{links: []}, effect, values.vortex)

        _ ->
          nil
      end

    duration = if attack[:thunder], do: Thunder.duration(ctx, row, values.attack_ms), else: values[:attack_ms]

    Map.merge(attack, %{
      rank: rank,
      cooldown: cooldown,
      ms: duration,
      cost: cost,
      setup: setup,
      proof: proof,
      use?: mode == :full and is_map(proof),
      mode: mode
    })
  end

  defp cost(ctx, row, effect, rank) do
    with n when is_integer(n) <- Context.mana(effect, rank),
         %{} = paid <- Resources.attack_cost(ctx, row, n) do
      paid
    else
      _ -> nil
    end
  end
end
