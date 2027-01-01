defmodule Yap.Calculations.Mechanics.SupportStats do
  @moduledoc """
  Primary support stats used by the rank, timing and encounter readers.
  These effects can be measured in isolation. They never qualify a
  whole support for weapon damage or select a legal host by themselves.
  """

  alias Yap.Calculations.Mechanics.{Checks, Facts, Values}

  @levels [
    rank: {"supported_active_skill_gem_level_+", :active_skill},
    physical_rank: {"supported_physical_skill_gem_level_+", :physical_skill},
    lightning_rank: {"supported_lightning_skill_gem_level_+", :lightning_skill},
    fire_rank: {"supported_fire_skill_gem_level_+", :fire_skill},
    cold_rank: {"supported_cold_skill_gem_level_+", :cold_skill},
    chaos_rank: {"supported_chaos_skill_gem_level_+", :chaos_skill},
    minion_rank: {"supported_minion_skill_gem_level_+", :minion_skill}
  ]
  @alone [
    solo_rank: {"supported_active_skill_gem_level_+_if_no_other_supports", :only_support},
    pair_rank: {"supported_active_skill_gem_level_+_if_one_other_support", :one_other_support},
    trio_rank: {"supported_active_skill_gem_level_+_if_two_other_supports", :two_other_supports}
  ]
  @ranks for {field, {id, condition}} <- @levels ++ @alone, into: %{}, do: {field, {id, :add, condition}}
  @stats Map.merge(@ranks, %{
           attack_speed: {"attack_speed_+%", :increase, :attack},
           attack_speed_one: {"support_rigwald_attack_speed_+%_in_weapon_set_one", :increase, :weapon_set_one},
           attack_speed_two: {"support_rigwald_attack_speed_+%_in_weapon_set_two", :increase, :weapon_set_two},
           scattershot_speed: {"support_scattershot_skill_speed_+%_final", :multiply, :projectiles},
           melee_speed: {"support_melee_physical_damage_attack_speed_+%_final", :multiply, :melee_attack},
           extra_uses: {"added_cooldown_count_if_not_instant", :add, :non_instant_cooldown},
           double_uses: {"support_double_number_of_cooldown_uses", :double, :cooldown},
           recovery: {"support_cooldown_reduction_cooldown_recovery_+%", :increase, :cooldown},
           cooldown_speed: {"base_cooldown_speed_+%", :increase, :cooldown},
           recovery_final: {"base_cooldown_speed_+%_final", :multiply, :cooldown},
           added_projectiles: {"number_of_additional_projectiles", :add, :projectiles},
           collision_distance: {"enemies_within_x_units_avoid_your_projectiles", :set, :projectile_collision},
           durability: {"support_number_of_additional_uses_before_expiry", :add, :object_durability},
           totem_duration: {"totem_duration_+%", :increase, :totem},
           ground_duration: {"ground_effect_duration_+%", :increase, :ground_effect},
           persistent_ground: {"ground_effects_cannot_trigger", :prevent, :ground_trigger},
           detonation_time: {"skill_detonation_time_+%", :increase, :detonation},
           short_fuse: {"support_fast_forward_detonation_time_+%_final", :multiply, :detonation},
           detonator_only: {"grenade_only_detonate_from_detonators", :prevent, :automatic_detonation},
           manual_reload: {"active_skill_cannot_manually_reload", :prevent, :manual_reload},
           dodge_reload: {"crossbow_load_x_bolts_on_dodge", :add, :dodge_roll},
           minion_immunity: {"minions_cannot_be_damaged", :prevent, :damage_taken},
           harmless_minions: {"minions_deal_no_damage", :prevent, :damage_dealt},
           feeding_frenzy: {"feeding_frenzy_minion_damage_+%_final", :multiply, :minion_hit},
           meat_shield: {"support_meat_shield_minion_damage_+%_final", :multiply, :minion_hit},
           longer: {"support_more_duration_skill_effect_duration_+%_final", :multiply, :skill_duration},
           shorter: {"support_reduced_duration_skill_effect_duration_+%_final", :multiply, :skill_duration},
           limit_duration: {"support_limit_skill_effect_duration_+%_final", :multiply, :skill_duration},
           agony_duration: {"support_chaotic_assassination_skill_effect_duration_+%_final", :multiply, :skill_duration},
           extra_limit: {"base_limit_+", :add, :skill_limit},
           totem_life: {"support_totem_life_+%_final", :multiply, :totem},
           single_totem: {"number_of_totems_allowed_is_1", :set, :totem_limit},
           ritual_delay: {"support_ritual_curse_curse_delay_+%_final", :multiply, :curse_delay},
           glory_cost: {"support_glory_required_+%_final", :multiply, :glory_required},
           remnant_effect: {"remnant_effect_+%", :increase, :remnant_pickup},
           remnant_delay_ms: {"remnant_delay_X_ms", :add, :create_remnant},
           extra_remnant: {"chance_%_to_create_additional_remnant", :chance, :create_remnant},
           remnant_to_allies: {"remnants_affect_allies_in_presence_instead", :transfer, :remnant_pickup}
         })

  @by_id for {field, {id, op, condition}} <- @stats, into: %{}, do: {id, {field, op, condition}}

  @loss "lose_%_of_life_es_and_mana_when_skill_is_used"

  def pool_loss?(%{"id" => "SupportAtzirisImpatiencePlayer"}), do: true
  def pool_loss?(link), do: Enum.any?(Values.primary(link)["static"]["stats"] || [], &(&1["id"] == @loss))

  def key(field), do: elem(Map.fetch!(@stats, field), 0)

  # A few supports (including Perpetual Charge) export this per rank.
  # The planner does not know which rank the player has, so budget for
  # the highest published cost instead of assuming a free multiplier.
  def cost_multiplier(effect) do
    base = effect["static"]["cost_multiplier"]

    for {_, %{"cost_multiplier" => cost}} <- effect["per_level"] || %{},
        is_integer(cost),
        reduce: if(is_integer(base), do: base) do
      nil -> cost
      previous -> max(previous, cost)
    end
  end

  def inputs(%Facts{category: :support_stat, subject: :pool_loss}), do: [@loss]
  def inputs(%Facts{category: :support_stat, subject: field}) when is_map_key(@stats, field), do: [key(field)]
  def inputs(_), do: []

  def levels(links) do
    extra =
      case length(links) do
        n when n in 1..3 -> [Enum.at(@alone, n - 1)]
        _ -> []
      end

    for link <- links, {_, {id, _}} <- extra ++ @levels, reduce: 0 do
      level -> level + (Values.value(link, id) || 0)
    end
  end

  # With a fixed number of landed hits at the player's attack interval,
  # rank and payment are already accounted for elsewhere. Only a whole
  # support with one known stat and no secondary effect can be ignored
  # when applying the remaining links to each hit.
  @rank_stats for {_, {id, _, _}} <- @ranks, do: id
  @separate_stats @rank_stats ++ ~w(attack_speed_+% base_skill_area_of_effect_+% support_inspiration_cost_+%_final)
  def separate_from_hit?([
        %{
          "is_support" => true,
          "support_gem" => socket,
          "stat_sets" => [%{"id" => id, "static" => %{"stats" => [stat]}} = set],
          "id" => id,
          "static" => %{"cost_multiplier" => cost} = static
        } = effect
      ])
      when is_integer(cost) and cost > 0 and map_size(static) == 1 and is_map(socket) do
    Map.drop(set["static"], ~w(stats stat_text tooltip_order)) == %{} and
      stat["type"] == "constant" and stat["id"] in @separate_stats and is_integer(stat["value"]) and
      (socket["added_types"] || []) == [] and (socket["added_minion_types"] || []) == [] and
      Enum.all?([effect, set], fn part -> Enum.all?(part["per_level"] || %{}, fn {_, rank} -> rank == %{} end) end)
  end

  def separate_from_hit?(_), do: false

  # Encounter readers that price an entire support need every stat on
  # its single primary and cannot ignore secondary effects or rank changes.
  def constant_effect?([%{"id" => id, "stat_sets" => [%{"id" => id} = set]} = main], accepted) do
    stats = Values.constants(main)

    map_size(stats) > 0 and length(set["static"]["stats"]) == map_size(stats) and
      Map.keys(stats) -- accepted == [] and
      main["support_gem"]["added_types"] in [nil, []] and
      main["support_gem"]["added_minion_types"] in [nil, []] and
      Enum.all?(main["per_level"], fn {_, rank} -> Map.delete(rank, "cost_multiplier") == %{} end) and
      Enum.all?(set["per_level"], fn {_, rank} -> rank == %{} end)
  end

  def constant_effect?(_, _), do: false

  def timer(%{"static" => %{"cooldown" => ms, "stored_uses" => stock}} = effect)
      when is_integer(ms) and ms > 0 and is_integer(stock) and stock > 0 do
    if "Cooldown" in (effect["support_gem"]["added_types"] || []) do
      %{cooldown_ms: ms, stored_uses: stock}
    end
  end

  def timer(_), do: nil

  def provider?(
        key,
        %{"id" => id, "kind" => "support"} = gem,
        [%{"is_support" => true, "support_gem" => link} = main | _] = parts
      )
      when is_map(link) do
    id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key] and
      Checks.distinct?(parts) and Checks.reservation?(gem, main) and compatible?(gem, link)
  end

  def provider?(_, _, _), do: false

  def effects({:support, key} = source, %{"id" => id} = gem, [main | _] = parts) do
    if provider?(key, gem, parts) do
      base = %Facts{
        source: source,
        origin: id,
        effect: main["id"],
        name: gem["name"],
        category: :support_stat,
        capabilities: [:recognize, :calculate, :combat]
      }

      stats = Values.constants(main)

      fields =
        for {stat, n} <- stats,
            {field, op, condition} <- [@by_id[stat]],
            applicable?(field, op, n, gem) do
          %{
            base
            | subject: field,
              operation: op,
              conditions: [:linked_skill, condition],
              owner: owner(field),
              modifies: %{field => n}
          }
        end

      # A loss on use is distinct from a skill cost. The timer can
      # still be measured while the post-use pools remain unknown.
      fields =
        case stats[@loss] do
          n when is_integer(n) and n in 1..100 ->
            loss = %{
              base
              | subject: :pool_loss,
                operation: :lose,
                conditions: [:linked_skill],
                triggers: [:skill_use],
                capabilities: [:recognize],
                modifies: %{maximum_life_percent: n, maximum_mana_percent: n, maximum_shield_percent: n}
            }

            [loss | fields]

          _ ->
            fields
        end

      case timer(main) do
        nil ->
          fields

        timing ->
          [%{base | subject: :cooldown, operation: :grant, conditions: [:linked_skill], timing: timing} | fields]
      end
    else
      []
    end
  end

  def effects(_, _, _), do: []

  # Agreement between the socket and the exported support alone cannot
  # prove that a changed restriction still permits the player's object.
  defp applicable?(:durability, _, n, gem) do
    n > 0 and gem["allowed"] == ["ObjectDurability"] and gem["excluded"] == [] and
      gem["ignore_minions"] == true and gem["adds"] == [] and gem["minions"] == []
  end

  defp applicable?(_, op, n, _), do: n != 0 and (op not in [:double, :transfer, :prevent] or n == 1)

  defp owner(field) when field in [:totem_life, :single_totem, :totem_duration], do: :totem
  defp owner(:remnant_to_allies), do: :allies
  defp owner(field) when field in [:minion_immunity, :harmless_minions, :feeding_frenzy, :meat_shield], do: :minion
  defp owner(_), do: :player

  defp compatible?(gem, link) do
    gem["allowed"] == (link["allowed_types"] || []) and
      gem["excluded"] == (link["excluded_types"] || []) and
      gem["adds"] == (link["added_types"] || []) and
      gem["minions"] == (link["added_minion_types"] || [])
  end
end
