defmodule Yap.Calculations.Chains do
  @moduledoc """
  Discover producers of a requested effect from the pinned skill catalogue.
  An attack can participate without being a named build or recipe. Check the
  grant, attack part, weapon and target separately. A projectile count is
  never a count of successful hits.
  """
  alias Yap.Calculations.{Progression, SkillRole}
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.Values
  alias Yap.Calculations.Synergies.{Evidence, Sequence}
  alias Yap.Gems.Scaling

  @herald "Metadata/Items/Gem/SkillGemHeraldOfChayula"
  @vortex "Metadata/Items/Gem/SkillGemBlazingVortex"
  @non_player ~w(Herald Triggered Minion Totem SummonsTotem UsedByProxy UsedByDemonShade HasUsageCondition Meta TargetsDestructibleCorpses)
  @apply "skill_grants_apply_X_decay_on_hit_with_non_herald_attacks"
  @consume "skill_deal_X_chaos_damage_per_decay_consumed"

  def provider(:decay), do: @herald
  def provider(:vortex), do: @vortex

  def identify(%{
        ascendancy: "Monk3",
        passives: %{"34817" => %{id: "AscendancyMonk3Notable9", source: %{"granted_skill" => @herald}}},
        granted_skills: skills
      }),
      do: @herald in skills

  def identify(_), do: false

  def evidence(:decay, scaling, rank) do
    with %{"effects" => [%{"id" => "HeraldOfChayulaPlayer"} = buff, %{"id" => "HeraldOfChayulaActivePlayer"} = burst]} <-
           scaling[@herald],
         true <- burst["active_skill"]["is_manually_casted"] == true,
         text when is_binary(text) <- burst["active_skill"]["description"],
         true <- String.contains?(text, "living target"),
         true <- Values.free_at_rank?(burst, rank),
         amount when is_integer(amount) and amount > 0 <- Context.value(buff, @apply, rank),
         %{} = explosion <- part(buff, "HeraldOfChayulaExplosionPlayer"),
         1 <- Context.value(explosion, @consume),
         1 <- Context.value(explosion, "cannot_inflict_decay"),
         600 <- burst["static"]["attack_time"],
         20 <- Context.value(burst, "herald_of_chayula_active_maximum_proliferation_depth") do
      %{effect: buff, action: burst, per_hit: amount, cast_ms: 600, rank: rank}
    else
      _ -> nil
    end
  end

  def evidence(:vortex, scaling, rank) do
    with %{"effects" => [%{"id" => "BlazingVortexPlayer"} = shot]} <- scaling[@vortex],
         true <- shot["active_skill"]["is_manually_casted"] == true,
         true <- shot["active_skill"]["weapon_restrictions"] == ["Bow"],
         true <- intercepts?(shot),
         true <- String.contains?(shot["active_skill"]["description"], "can be copied by other Vortices"),
         8 <- Context.value(shot, "base_number_of_tornado_shots_allowed"),
         7 <- Context.value(shot, "number_of_additional_projectiles"),
         %{} = nova <- part(shot, "BlazingVortexNovaPlayer"),
         true <- Values.single_charge?(shot, rank, 8000),
         mana when is_integer(mana) and mana > 0 <- Values.single_cost(shot, rank),
         60 <- Context.value(nova, "tornado_shot_projectile_range"),
         500 <- Context.value(shot, "active_skill_fire_tornado_cooldown_ms"),
         15000 <- Context.value(nova, "base_skill_effect_duration"),
         3 <- Context.value(nova, "tornado_shot_number_of_hits_allowed"),
         copies when copies in 1..20 <- Context.value(nova, "base_number_of_projectiles", rank),
         modifier when modifier in -100..0 <- Context.value(nova, "tornado_shot_projectile_damage_+%_final", rank) do
      %{
        effect: shot,
        maximum: 8,
        copies: copies,
        duration: 15,
        cooldown: 8,
        limit: 3,
        modifier: modifier,
        rank: rank,
        range_m: 6,
        interval_ms: 500
      }
    else
      _ -> nil
    end
  end

  def intercepts?(shot) do
    text = shot["active_skill"]["description"] || ""
    types = shot["active_skill"]["types"] || []

    Enum.all?(~w(Attack Duration ObjectDurability Bow), &(&1 in types)) and
      String.contains?(text, "a ring of copied [Projectile|Projectiles]") and
      String.contains?(text, "[Return|Returning]") and String.contains?(text, "cannot be copied")
  end

  # Isolate a secondary stat table. A similarly named stat on the primary
  # attack or at a different rank must never be substituted.
  def part(effect, id) do
    if Enum.any?(effect["stat_sets"] || [], &(&1["id"] == id)), do: %{effect | "id" => id}
  end

  def discover(kind, gems, revision, level, preferred \\ [], weapons \\ []) do
    pool =
      for {key, %{"kind" => "skill"} = gem} <- gems,
          candidate?(kind, gem, weapons) or key in preferred,
          Progression.required(gem) <= level,
          do: {key, gem}

    # Mirage's grant and separate socket are verified on the equipped set.
    ids = Enum.map(pool, fn {_, gem} -> gem["id"] end)
    lookup = if kind in [:mirage, :mirage_socket], do: ids, else: [provider(kind) | ids]
    scaling = Scaling.reviewed(revision, lookup)

    proof =
      case kind do
        mode when mode in [:mirage, :mirage_socket] -> nil
        :decay -> evidence(:decay, scaling, Progression.rank(level))
        :vortex -> evidence(:vortex, scaling, 1)
      end

    if kind in [:mirage, :mirage_socket] or proof != nil do
      matches(kind, pool, scaling, preferred, weapons, proof)
    else
      []
    end
  end

  defp matches(kind, pool, scaling, preferred, weapons, proof) do
    for(
      {key, gem} <- pool,
      [effect | _] = effects <- [scaling[gem["id"]]["effects"]],
      SkillRole.role(gem, effects) == :damage,
      attack = attack(kind, effect, proof, effects),
      weapons == [] or Enum.any?(weapons, &(&1 in attack.weapons)),
      attack.repeated or kind != :decay or key in preferred or weapons != [],
      do: Map.merge(attack, %{key: key, name: gem["name"], effect: effect["id"], proof: proof})
    )
    |> Enum.sort_by(&{&1.key not in preferred, not &1.repeated, &1.priority, &1.key})
  end

  # With a required weapon even a single hit can be the best legal way to build Decay.
  defp candidate?(:decay, gem, []), do: repeated_text?(gem["description"]) or strikes(gem["description"]) > 1
  defp candidate?(:decay, gem, _), do: "Attack" in gem["tags"]
  defp candidate?(_, gem, _), do: "Projectile" in gem["tags"] and "Attack" in gem["tags"]

  defp repeated_text?(text) do
    Regex.match?(~r/multiple[^.]*same target|hitting targets around you twice|strike rapidly three times/i, text || "")
  end

  # Count only the initial attack. The stuck spearhead and the conditional
  # gore explosion are separate effects with their own triggers.
  defp strikes("Perform a series of six rapid stabs." <> _), do: 6
  defp strikes("Whirl forward and perform two slashing Strikes." <> _), do: 2
  defp strikes(_), do: 1

  def strikes(effect, dual, rank) do
    base = strikes(Yap.GameData.plain(effect["active_skill"]["description"] || ""))

    if dual and base > 1 do
      # Some skills store the entire constant list with each rank.
      primary = Enum.find(effect["stat_sets"] || [], &(&1["id"] == effect["id"]))
      stats = primary["static"]["stats"] || primary["per_level"][to_string(rank)]["stats"] || []
      extra = %{"id" => "display_hits_X_additional_times_while_dual_wielding", "type" => "constant", "value" => 1}
      if extra in stats, do: base + 1, else: base
    else
      base
    end
  end

  def repeated?(effect) do
    text = Yap.GameData.plain(effect["active_skill"]["description"] || "")
    repeated_text?(text) or strikes(text) > 1
  end

  def attack(
        kind,
        %{
          "active_skill" => %{"types" => types, "weapon_restrictions" => weapons, "is_manually_casted" => true} = active
        } = effect,
        proof,
        effects
      )
      when is_list(types) and is_list(weapons) do
    cond do
      not player_hit?(effect) ->
        nil

      kind == :decay and not SkillRole.ready_attack?(effect, nil) ->
        nil

      # The loader does no damage. Its separate fired part has to supply
      # the actual player projectile, including the weapon restriction.
      "CrossbowAmmoSkill" in types ->
        with true <- "Crossbow" in weapons,
             true <- Evidence.projectile_attack?(effects, :player),
             %{} = bolt <- Enum.find(effects, &bolt?/1) do
          match_bolt(kind, bolt, proof)
        else
          _ -> nil
        end

      Context.constant?(effect, "base_deal_no_damage", 1) ->
        nil

      true ->
        match_attack(kind, active, effect, proof)
    end
  end

  def attack(_, _, _, _), do: nil

  def player_hit?(%{"active_skill" => %{"types" => types}, "id" => id}) when is_list(types) do
    "Attack" in types and "Hit" in types and id not in ["DuplicityPlayer", "BladeVortexPlayer"] and
      not Enum.any?(@non_player, &(&1 in types))
  end

  def player_hit?(_), do: false

  defp bolt?(effect) do
    types = effect["active_skill"]["types"] || []

    "Crossbow" in (effect["active_skill"]["weapon_restrictions"] || []) and
      Enum.all?(~w(Attack Projectile ProjectilesFromUser Hit CrossbowSkill), &(&1 in types)) and
      not Enum.any?(["ProjectileNoCollision" | @non_player], &(&1 in types)) and
      not Context.constant?(effect, "base_deal_no_damage", 1)
  end

  defp match_bolt(:vortex, _, _),
    do: projectile(["Crossbow"], 4, "Load the crossbow, then fire a bolt into the vortex.")

  defp match_bolt(kind, bolt, proof) do
    if attack = match_attack(kind, bolt["active_skill"], bolt, proof) do
      %{attack | condition: "Load the crossbow, then fire. Reload timing is not included in Combat."}
    end
  end

  defp match_attack(:decay, active, effect, proof) do
    accepted = proof.effect["active_skill"]["weapon_restrictions"] || []
    weapons = Enum.filter(active["weapon_restrictions"], &(&1 in accepted))

    if weapons != [] and not Context.constant?(effect, "cannot_inflict_decay", 1) do
      spectral =
        Enum.any?(
          effect["stat_sets"] || [],
          &Context.constant?(%{effect | "id" => &1["id"]}, "impales_are_spectral", 1)
        )

      repeated = repeated?(effect)

      condition =
        cond do
          spectral ->
            "Use the normal attack outside Stealth. Spectral knives cannot hit."

          "CreatesShades" in active["types"] ->
            "Use the normal attack outside Stealth. Count only your own hits, excluding the Shade."

          true ->
            nil
        end

      priority =
        cond do
          spectral or strikes(effect, false, nil) > 1 -> 1
          "CreatesShades" in active["types"] -> 2
          "Shapeshift" in active["types"] -> 3
          "Bow" in weapons -> arrow_priority(effect)
          true -> 0
        end

      %{weapons: weapons, repeated: repeated, condition: condition, priority: priority}
    end
  end

  # The player must launch a projectile. The separate socket uses
  # Mirage Deadeye's own restrictions, which also allow attacks such
  # as Twister that do not originate a projectile from the player.
  defp match_attack(kind, active, effect, _) when kind in [:mirage, :mirage_socket] do
    types = active["types"]
    weapons = Enum.filter(active["weapon_restrictions"], &(&1 in ~w(Bow Spear Crossbow)))

    if weapons != [] and "Projectile" in types and (kind == :mirage_socket or "ProjectilesFromUser" in types) do
      priority =
        cond do
          "ProjectilesFromUser" not in types -> 6
          "Bow" in weapons -> arrow_priority(effect)
          "DetonatesAfterTime" in types -> 5
          "Spear" in weapons -> 3
          true -> 4
        end

      %{weapons: weapons, priority: priority, repeated: false, condition: nil}
    end
  end

  defp match_attack(:vortex, active, effect, _) do
    types = active["types"]

    arrow =
      "Bow" in types and "Bow" in active["weapon_restrictions"] and
        Context.constant?(effect, "skill_can_fire_arrows", 1)

    spear =
      "Spear" in active["weapon_restrictions"] and
        Regex.match?(~r/^(throw|hurl)\b/i, active["description"] || "")

    if "Projectile" in types and "ProjectilesFromUser" in types and (arrow or spear) and
         not Enum.any?(~w(RequiresAmmo Meta ProjectileNoCollision), &(&1 in types)) do
      projectile(
        if(arrow, do: ["Bow"], else: ["Spear"]),
        if(arrow, do: arrow_priority(effect), else: 3),
        "Aim the outgoing projectile into the vortex."
      )
    end
  end

  defp arrow_priority(%{"id" => "IceShotPlayer"}), do: 0
  defp arrow_priority(%{"id" => "LightningArrowPlayer"}), do: 1
  defp arrow_priority(_), do: 2

  defp projectile(weapons, priority, instruction) do
    %{
      weapons: weapons,
      repeated: false,
      condition: instruction <> " Returning projectiles cannot be copied.",
      priority: priority
    }
  end

  def resolve(kind, attack, opts \\ []) do
    {outcome, steps} = graph(kind, attack)
    available = Keyword.get(opts, :available, [:alive, :hit, :outgoing])
    Sequence.resolve(%{outcome: outcome, steps: steps}, available)
  end

  defp graph(:decay, attack) do
    {:explosion,
     [
       Sequence.step(
         "Dreamer's Wrath",
         :explosion,
         "Consume the stored Decay on the living target. Rebuild it before the next burst.",
         needs: [:herald, :alive],
         spends: [:decay]
       ),
       Sequence.step(
         attack.name,
         :decay,
         "Land non-Herald attack hits on the same enemy. Each successful hit adds Decay.",
         needs: [:herald, :hit]
       ),
       Sequence.step(
         "Herald of Chayula",
         :herald,
         "Activate the skill granted by Herald of the Dreamer with a compatible martial weapon."
       )
     ]}
  end

  defp graph(:vortex, attack) do
    {:copies,
     [
       Sequence.step(
         attack.name,
         :copies,
         "Fire into the vortex. Only the first three interceptions per vortex produce copies.",
         needs: [:outgoing],
         spends: [:interception]
       ),
       Sequence.step(
         "Blazing Vortex",
         :interception,
         "Use The Flame of Hope to place a vortex. It lasts up to 15 seconds or three interceptions."
       )
     ]}
  end
end
