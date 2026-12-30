defmodule Yap.Calculations.Chains.Mirage do
  @moduledoc """
  Mirage Deadeye is an independent socket, not an extra player row.
  Verify both the trigger and the granted support before naming a payload.
  """
  alias Yap.Calculations.Chains
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Mechanics.Values
  alias Yap.Calculations.Synergies.Evidence
  alias Yap.Gems.Scaling

  @id "Metadata/Items/Gem/SkillGemAscendancyMirageDeadeye"

  def provider, do: @id

  def evidence(ctx) do
    with "Ranger1" <- ctx.input.ascendancy,
         %{id: "AscendancyRanger1Notable4", source: %{"granted_skill" => @id}} <- ctx.input.passives["5817"],
         %{} <- ctx.sources["MetaMirageDeadeyePlayer"] do
      evidence(ctx.input.scaling, ctx.rank)
    else
      _ -> nil
    end
  end

  def evidence(scaling, rank) do
    with %{
           "effects" => [
             %{"id" => "MetaMirageDeadeyePlayer", "active_skill" => %{"weapon_restrictions" => ~w(Spear Bow Crossbow)}},
             %{"id" => "SupportMirageDeadeyePlayer", "is_support" => true} = support,
             %{"id" => "MirageDeadeyeSpawnPlayer"} = spawn
           ]
         } <- scaling[@id],
         true <- Values.single_charge?(spawn, rank, 10000),
         1 <- Context.value(spawn, "triggered_by_lingering_mirage"),
         duration when is_integer(duration) and duration > 0 <-
           Context.value(spawn, "base_skill_effect_duration", rank),
         %{
           "allowed_types" => ~w(RangedAttack CrossbowAmmoSkill OR MirageArcherCanUse AND),
           "excluded_types" =>
             ~w(HasUsageCondition Melee Meta Triggered Persistent UsedByProxy SupportedByMirageDeadeye NOT AND),
           "added_types" => ~w(UsedByClone UsedByProxy SupportedByMirageDeadeye)
         } <- support["support_gem"],
         -50 <- Context.value(support, "support_lingering_mirage_damage_+%_final"),
         1 <- Context.value(support, "skill_disabled_unless_cloned"),
         1 <- Context.value(support, "cannot_consume_power_frenzy_endurance_charges") do
      %{duration_ms: duration, cooldown_ms: 10_000, modifier: -50}
    else
      _ -> nil
    end
  end

  def target(ctx, preferred \\ nil) do
    with {%{} = proof, row} <- trigger(ctx, preferred),
         %{} = payload <- payload(ctx) do
      Map.merge(proof, %{attack: payload.name, key: payload.key, trigger: row.name})
    else
      _ -> nil
    end
  end

  # A valid player trigger may exist even when we cannot suggest which
  # projectile to put inside the separate Mirage socket.
  def trigger(ctx, preferred \\ nil) do
    with %{} = proof <- evidence(ctx),
         false <- Context.has?(ctx, :no_projectile_attacks),
         nil <- ctx.report.blockers[:generic_damage],
         %{} = row <- projectile(ctx, preferred) do
      {proof, row}
    else
      _ -> nil
    end
  end

  defp projectile(ctx, preferred) do
    main = ctx.items["main" <> ctx.input.weapon_set]
    ammo? = main != nil and Evidence.allows_ammo?(main.implicits)

    ctx
    |> Context.ordered_skills(preferred)
    |> Enum.find_value(fn row ->
      if preferred in [nil, row.key] and Evidence.projectile_attack?(row.effects, :player, ammo?) and
           Validation.skill(ctx, row) == :ok and
           row.checked.stats["supported_skill_is_triggered"] != 1,
         do: row
    end)
  end

  defp payload(ctx) do
    rows = Enum.map(ctx.rows, & &1["id"])
    hand = ctx.items["main" <> ctx.input.weapon_set]

    with %{type: type} when type in ~w(Bow Spear Crossbow) <- hand do
      candidates = Chains.discover(:mirage_socket, ctx.gems, ctx.input.scaling_revision, ctx.level, [], [type])
      ids = for c <- candidates, do: ctx.gems[c.key]["id"]
      skills = Scaling.reviewed(ctx.input.scaling_revision, ids)

      Enum.find(candidates, fn attack ->
        id = ctx.gems[attack.key]["id"]
        attack.key not in rows and compatible?(skills[id], hand)
      end)
    else
      _ -> nil
    end
  end

  defp compatible?(%{"effects" => [%{"active_skill" => %{"types" => types}} | _]}, hand) do
    ("RangedAttack" in types or ("CrossbowAmmoSkill" in types and Evidence.allows_ammo?(hand.implicits))) and
      "MirageArcherCanUse" in types and
      not Enum.any?(~w(HasUsageCondition Melee Meta Triggered Persistent UsedByProxy), &(&1 in types))
  end

  defp compatible?(_, _), do: false

  def instruction(target) do
    "Socket #{target.attack} separately in Mirage Deadeye. Firing #{target.trigger} can trigger the Mirage. " <>
      "It deals 50% less damage and cannot consume charges. Verify its aim and hits separately."
  end
end
