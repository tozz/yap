defmodule Yap.Calculations.Chains.Validation do
  @moduledoc """
  Recheck a discovered sequence against the actual, active skill parts.
  The set that creates a vortex may differ from the one firing into it.
  Carry-over is a separate, unverified condition in that case.
  """
  alias Yap.Calculations.{Chains, Character, SkillRole}
  alias Yap.Calculations.Synergies.{Checks, Links}
  alias Yap.Calculations.Interactions.Context

  def check(kind, source, target, key) do
    with {:ok, proof} <- source(kind, source),
         %{} = row <- Enum.find_value(target.skills, fn {_, row} -> if row.key == key, do: row end),
         %{} = attack <- Chains.attack(kind, row.main, proof, row.effects),
         :ok <- skill(target, row),
         :ok <- allowed(kind, source, target, row),
         {:ok, steps} <- Chains.resolve(kind, Map.put(attack, :name, row.name)) do
      {:ok,
       %{
         kind: kind,
         key: key,
         name: row.name,
         steps: steps,
         condition: attack.condition,
         repeated: attack.repeated,
         proof: proof,
         cross?: source.input.weapon_set != target.input.weapon_set
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, "This attack has no verified way to supply the required effect on this set."}
    end
  end

  def source(kind, ctx) do
    id = Chains.provider(kind)
    rank = if kind == :vortex, do: 1, else: ctx.rank
    proof = Chains.evidence(kind, ctx.input.scaling, rank)

    cond do
      not Character.supported?(ctx.input) ->
        {:error, "The skill rules need checking on this export."}

      kind == :decay and not Chains.identify(ctx.input) ->
        {:error, "Allocate Herald of the Dreamer on an Acolyte of Chayula."}

      kind == :vortex and
          not Enum.any?(ctx.items, fn {_, item} -> id in item.grants and item.unique and item.reviewed end) ->
        {:error, "Equip a usable The Flame of Hope on the setup set."}

      is_nil(proof) ->
        {:error, "The granted skill or its effects have changed on this export."}

      not Map.has_key?(ctx.sources, proof.effect["id"]) ->
        {:error, "Equip a compatible weapon to activate the granted skill."}

      kind == :vortex and Context.has?(ctx, :no_projectile_attacks) ->
        {:error, "Projectile attacks are disabled on the setup set."}

      kind == :decay and Context.has?(ctx, :only_fire) ->
        {:error, "Avatar of Fire prevents the Herald’s chaos explosion from dealing damage."}

      ctx.report.blockers[:generic_damage] ->
        {:error, hd(ctx.report.blockers.generic_damage)}

      true ->
        {:ok, proof}
    end
  end

  def skill(ctx, row) do
    restrictions = Checks.weapon_restrictions(ctx.input, ctx.report, [row.checked])
    socket = Enum.find(ctx.rows, &(&1["id"] == row.key))

    cond do
      Enum.any?([row.key | row.checked.links], &(ctx.gems[&1]["id"] in ctx.report.coverage.missing)) ->
        {:error, "Missing effect data for the skill or a support."}

      row.reason ->
        {:error, row.reason}

      ctx.report.blockers[:reservation] && socket && Links.reserves_spirit?(socket, ctx.gems, ctx.input) ->
        {:error, "This skill cannot reserve Spirit on this set."}

      restrictions != [] ->
        {:error, elem(hd(restrictions), 1)}

      row.checked.weapon not in [:unrestricted, :matched] ->
        {:error, "Check the equipped weapon."}

      true ->
        :ok
    end
  end

  # A separate Herald explosion does not inherit the attack's links.
  # A copied projectile still has to be capable of doing damage itself.
  def hit_blocker(ctx, row) do
    if Context.has?(ctx, :only_fire) and
         (Context.has?(ctx, :no_elemental_damage) or row.checked.stats["deal_no_elemental_damage"] == 1) do
      "The attack cannot deal elemental damage and Avatar of Fire prevents non-fire damage."
    end
  end

  defp allowed(kind, source, target, row) do
    stats = row.checked.stats
    gem = target.gems[row.key]

    cond do
      kind == :decay and source.input.weapon_set != target.input.weapon_set ->
        {:error, "Apply and consume Decay on the same set. Carrying it across a swap is unverified."}

      kind == :decay and stats["cannot_inflict_decay"] == 1 ->
        {:error, "This link prevents Decay."}

      not SkillRole.independent_attack?(
        row.effects,
        target.items["main" <> target.input.weapon_set],
        target.totals,
        stats
      ) ->
        {:error, "This skill needs an independent player hit."}

      not match?(%{"kind" => "skill"}, gem) or SkillRole.role(gem, row.effects) != :damage ->
        {:error, "Use a direct player attack."}

      stats["base_deal_no_damage"] == 1 or stats["supported_skill_is_triggered"] == 1 ->
        {:error, "A linked support prevents this direct attack."}

      target.report.blockers[:generic_damage] ->
        {:error, hd(target.report.blockers.generic_damage)}

      reason = kind == :vortex && hit_blocker(target, row) ->
        {:error, reason}

      kind == :vortex and match?(%{type: "Bow"}, target.items["main" <> target.input.weapon_set]) and
          not Context.damaging?(target, row) ->
        {:error, "The bow and linked supports leave the copied shot without a damage type."}

      true ->
        :ok
    end
  end
end
