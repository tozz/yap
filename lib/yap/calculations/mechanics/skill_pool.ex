defmodule Yap.Calculations.Mechanics.SkillPool do
  @moduledoc """
  Classify every socket in a revision by what the player can use first.
  A secondary hit is not evidence that a buff can start its own trigger.
  The same decision feeds discovery, the player's style filter and the audit.
  """
  alias Yap.Calculations.{Progression, SkillRole}
  alias Yap.Calculations.Mechanics.{Checks, Conversion, Knowledge, Pairings, SkillHit, UtilitySkills}

  # The editor links supports only. A payload spell, attack or curse
  # cannot be represented by placing it in a second independent row.
  @payload_required ~w(SkillGemSpellTotem SkillGemAncestralWarriorTotem SkillGemReapersInvocation
    SkillGemCastOnElementalAilment SkillGemCastOnMinionDeath SkillGemCastOnDodge
    SkillGemMirageArcher SkillGemElementalInvocation SkillGemCastOnCritical SkillGemFeralInvocation
    SkillGemWeaverTrap SkillGemMortarCannon SkillGemBarrierInvocation SkillGemBlasphemy)

  def needs_payload?(key), do: key in @payload_required

  # Some actions are selectable without supplying their target. Their
  # secondary hit or minion is not an independent damage source.
  @setup %{
    "SkillGemSkeletalCleric" => :allied_skeleton,
    "SkillGemRaiseZombie" => :corpse_or_power_charge,
    "SkillGemMagneticSalvo" => :lingering_bolts,
    "SkillGemDarkEffigy" => :chaos_debuff,
    "SkillGemFortifyingCry" => :shield_attack,
    "SkillGemRagingSpirits" => :fire_spell
  }

  def read(
        key,
        %{"id" => id, "kind" => kind, "parts" => [%{"types" => types} | _]} = gem,
        %{"effects" => [_ | _] = effects} = record
      )
      when kind in ["skill", "spirit"] and is_list(types) do
    if id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key] and
         Knowledge.valid?(record) and Checks.socket?(gem, effects) do
      skill = primary(effects)
      style = role(gem, effects)
      condition = @setup[key] || SkillRole.first_use(id, types)
      role = SkillRole.role(gem, effects)

      reason =
        cond do
          needs_payload?(key) -> :payload_required
          condition != nil -> condition
          role in [:utility, :setup] -> role
          style == nil -> :no_independent_action
          is_nil(Progression.required(gem)) -> :unknown_level
          true -> :lead
        end

      main = hd(effects)

      %{
        style: style,
        role: role,
        ballista: Yap.Calculations.Mechanics.Totems.ballista?(effects),
        player_projectile: Yap.Calculations.Synergies.Evidence.projectile_attack?(effects, :player),
        utility: UtilitySkills.read(key, gem, effects),
        reason: reason,
        actions: Pairings.actions(gem, effects, reason),
        area: area_attack?(style, skill, effects),
        hit: SkillHit.read(effects),
        tags: types,
        conversion: Conversion.primary(main),
        spell: if("Spell" in types, do: SkillRole.spell_sources(main, :hit)),
        types: skill["weapon_restrictions"] || [],
        form: shape(gem),
        minimum: Progression.required(gem)
      }
    end
  end

  def read(_, _, _), do: nil

  def primary(effects) do
    effect = Enum.find(effects, &(&1["active_skill"]["is_manually_casted"] == true)) || List.first(effects)
    effect["active_skill"]
  end

  defp shape(g) do
    tags = g["tags"]

    cond do
      "Werewolf" in tags -> "wolf"
      "Bear" in tags -> "bear"
      "Wyvern" in tags -> "wyvern"
      true -> nil
    end
  end

  defp role(gem, effects) do
    case SkillRole.role(gem, effects) do
      :totem ->
        "totems"

      :minion ->
        if "Travel" in (primary(effects)["types"] || []), do: nil, else: "summons"

      :companion ->
        "summons"

      :damage ->
        delivery(gem["tags"] ++ (primary(effects)["types"] || []))

      _ ->
        nil
    end
  end

  def delivery(tags) do
    cond do
      "Trap" in tags -> "traps"
      "Minion" in tags or "Companion" in tags -> "summons"
      "Spell" in tags -> "caster"
      "Melee" in tags -> "melee"
      Enum.any?(~w(Projectile CrossbowAmmoSkill RangedAttack Ammunition Grenade), &(&1 in tags)) -> "ranged"
      "Attack" in tags and "Area" in tags -> "area"
      true -> nil
    end
  end

  # Keep the original delivery method for hybrid and ranged searches.
  # Ammunition exposes the area on its payload, not the loading action.
  defp area_attack?(style, %{"is_manually_casted" => true, "types" => types}, effects)
       when style in ~w(melee ranged area) do
    "Attack" in types and
      ("Area" in types or
         ("CrossbowAmmoSkill" in types and
            Enum.any?(effects, fn part ->
              payload = part["active_skill"]["types"] || []
              Enum.all?(~w(CrossbowSkill Attack Area), &(&1 in payload))
            end)))
  end

  defp area_attack?(_, _, _), do: false
end
