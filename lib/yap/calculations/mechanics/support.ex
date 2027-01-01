defmodule Yap.Calculations.Mechanics.Support do
  @moduledoc """
  Verified modifiers of a linked skill. Pricing a supported attack requires
  a complete reviewed set. Other links may have a checked cost or blocker
  alongside a bonus we can describe but cannot price.
  """
  alias Yap.Calculations.Mechanics.{Checks, SupportStats, Values}

  @attacks %{
    "SupportEmbitterPlayer" =>
      {"SupportGemEmbitter", "Embitter", 100, %{"all_damage_gained_as_cold_instead" => {:gain_as_cold, 1}}},
    "SupportDeadlyPoisonPlayer" =>
      {"SupportGemDeadlyPoison", "Deadly Poison I", 100,
       %{
         "support_deadly_poison_hit_damage_+%_final" => {:hit, -25},
         "support_deadly_poison_poison_effect_+%_final" => {:more, 75}
       }},
    "SupportDeadlyPoisonPlayerTwo" =>
      {"SupportGemDeadlyPoisonTwo", "Deadly Poison II", 100,
       %{
         "support_deadly_poison_hit_damage_+%_final" => {:hit, -30},
         "support_deadly_poison_poison_effect_+%_final" => {:more, 100}
       }},
    "SupportEscalatingPoisonPlayer" =>
      {"SupportGemComorbidity", "Escalating Poison", 100,
       %{
         "number_of_additional_poison_stacks" => {:extra, 1},
         "support_multi_poison_poison_duration_+%_final" => {:duration, -20}
       }},
    "SupportElementalArmamentPlayer" =>
      {"SupportGemPrimalArmament", "Elemental Armament I", 120,
       %{"support_attack_skills_elemental_damage_+%_final" => {:elemental, 20}}},
    "SupportElementalArmamentPlayerTwo" =>
      {"SupportGemPrimalArmamentTwo", "Elemental Armament II", 120,
       %{"support_attack_skills_elemental_damage_+%_final" => {:elemental, 25}}},
    "SupportHeftPlayer" =>
      {"SupportGemHeft", "Heft", 120, %{"support_heft_maximum_physical_damage_+%_final" => {:max_phys, 30}}},
    "SupportSwiftAfflictionPlayer" =>
      {"SupportGemSwiftAffliction", "Swift Affliction I", 100,
       %{
         "support_rapid_decay_damage_over_time_+%_final" => {:non_ailment, 30},
         "support_swift_affliction_damaging_ailment_effect_+%_final" => {:more, 30},
         "support_swift_affliction_skill_effect_and_damaging_ailment_duration_+%_final" => {:duration, -20}
       }},
    "SupportSwiftAfflictionPlayerTwo" =>
      {"SupportGemSwiftAfflictionTwo", "Swift Affliction II", 100,
       %{
         "support_rapid_decay_damage_over_time_+%_final" => {:non_ailment, 30},
         "support_swift_affliction_damaging_ailment_effect_+%_final" => {:more, 30},
         "support_swift_affliction_skill_effect_and_damaging_ailment_duration_+%_final" => {:duration, -10}
       }},
    "SupportSwiftAfflictionPlayerThree" =>
      {"SupportGemSwiftAfflictionThree", "Acute Affliction", 100,
       %{
         "support_swift_affliction_non_ailment_damage_over_time_+%_final_if_duration_below_1_second" =>
           {:non_ailment, 50},
         "support_swift_affliction_skill_effect_and_damaging_ailment_duration_+%_final" => {:duration, -30}
       }},
    "SupportBrutalityPlayer" =>
      {"SupportGemBrutality", "Brutality I", 120,
       %{
         "non_skill_base_all_damage_%_to_gain_as_physical" => {:extra_physical, 25},
         "support_steel_infusion_elemental_damage_+%_final" => {:elemental, -50}
       }},
    "SupportBrutalityPlayerTwo" =>
      {"SupportGemBrutalityTwo", "Brutality II", 120,
       %{
         "non_skill_base_all_damage_%_to_gain_as_physical" => {:extra_physical, 30},
         "support_steel_infusion_elemental_damage_+%_final" => {:elemental, -50}
       }}
  }

  @cost "support_inspiration_cost_+%_final"
  @transfer "base_skill_cost_life_instead_of_mana_%"
  @efficiency "base_mana_cost_efficiency_+%"
  @links %{
    "SupportEfficiencyPlayer" => {"SupportGemInspiration", "Efficiency I", 100, %{@cost => {:cost_percent, -30}}},
    "SupportEfficiencyPlayerTwo" =>
      {"SupportGemInspirationTwo", "Efficiency II", 100, %{@cost => {:cost_percent, -40}}},
    "SupportBloodMagicPlayer" =>
      {"SupportGemLifetap", "Lifetap", 100,
       %{
         "blood_magic_skill_life_cost_+%_final" => {:life_cost_percent, 0},
         @transfer => {:mana_to_life_percent, 100}
       }},
    "SupportAtaluiBloodlettingPlayer" =>
      {"SupportGemAtaluiBloodletting", "Atalui's Bloodletting", 100,
       %{
         "blood_magic_skill_life_cost_+%_final" => {:life_cost_percent, 0},
         @transfer => {:mana_to_life_percent, 100},
         "gain_%_of_damage_as_physical_per_20_life_cost_up_to_40_%" => {:physical_per_life, 2}
       }},
    "SupportZenithPlayerTwo" =>
      {"SupportGemZenithTwo", "Zenith II", 100,
       %{
         @efficiency => {:mana_efficiency, 25},
         "support_spell_damage_+%_final_while_above_90%_maximum_mana" => {:high_mana_spell_damage, 30}
       }},
    "SupportControlledDestructionPlayer" =>
      {"SupportGemControlledDestruction", "Controlled Destruction", 100,
       %{
         "global_cannot_crit" => {:no_critical_hits, 1},
         "support_controlled_destruction_spell_damage_+%_final" => {:spell_damage_percent, 30}
       }},
    "SupportBrutalityPlayerThree" =>
      {"SupportGemBrutalityThree", "Pure Brutality", 120,
       %{
         "support_brutality_physical_damage_+%_final" => {:physical_damage_percent, 30},
         "deal_no_elemental_damage" => {:no_elemental_damage, 1},
         "base_deal_no_chaos_damage" => {:no_chaos_damage, 1}
       }}
  }
  @rules Map.merge(@attacks, @links)
  @keys for {_, {key, _, _, _}} <- @rules, do: key

  @physical ~w(SupportGemHeft SupportGemBrutalityTwo SupportGemBrutality)
  @poison ~w(SupportGemDeadlyPoisonTwo SupportGemDeadlyPoison SupportGemComorbidity SupportGemSwiftAfflictionTwo SupportGemSwiftAffliction)
  @elemental ~w(SupportGemPrimalArmamentTwo SupportGemPrimalArmament)
  @cost_links ~w(SupportGemInspirationTwo SupportGemInspiration)
  @break_links ~w(SupportGemDemolisherTwo SupportGemDemolisher)
  def combat_links("SkillGemViperStrike"), do: @poison ++ @physical ++ @elemental ++ @cost_links
  def combat_links("SkillGemArmourBreaker"), do: @break_links ++ @cost_links

  def combat_links("SkillGem" <> name) when name in ~w(WhirlingBlades EtherealKnives IceShot LightningArrow),
    do: @physical ++ @cost_links

  def combat_links(_), do: []
  # Minion intervals are entered before modifiers. This permits testing
  # attack speed on the minion even when the player measured a final time.
  # Leave links affecting minion survival and conditional hits untouched.
  def ally_links do
    ~w(SupportGemMartialTempoTwo SupportGemMartialTempo SupportGemBrutalityTwo SupportGemBrutality) ++ @elemental
  end

  def combat_candidates,
    do: Enum.uniq(@poison ++ @physical ++ @elemental ++ @cost_links ++ @break_links ++ ally_links())

  # Replacing two supports can disguise a wasted socket. Lethal Venom
  # blocks the extra ordinary poison but leaves the duration penalty.
  # Exclude it from suggestions, never from a player's existing links.
  def conflicts(%{lethal: n}) when is_number(n) and n > 0, do: ["SupportGemComorbidity"]
  def conflicts(_), do: []

  def keys, do: @keys

  # A verified support matches the entire primary set, including checked
  # zero values that do not produce a separate modifier.
  def inputs(%{category: :support, effect: id}) when is_map_key(@rules, id) do
    {_, _, _, fields} = @rules[id]
    Map.keys(fields)
  end

  def inputs(_), do: []

  def poison_modifiers(%{hit: hit, more: more}), do: %{hit_damage_percent: hit, poison_effect_percent: more}
  def poison_modifiers(%{extra: extra, duration: duration}), do: %{extra_stacks: extra, duration_percent: duration}

  def socket(key, %{"id" => id, "kind" => "support", "name" => name} = gem, scaling) when key in @keys do
    with true <- id in ["Metadata/Items/Gems/" <> key, "Metadata/Items/Gem/" <> key],
         [main] = effects <- scaling[id]["effects"],
         true <- Checks.socket?(gem, effects),
         {^key, ^name, _, _} <- @rules[main["id"]] do
      verify(main)
    else
      _ -> nil
    end
  end

  def socket(_, _, _), do: nil

  def attack(%{"id" => id} = main) when is_map_key(@attacks, id), do: verify(main)
  def attack(_), do: nil

  defp verify(%{"id" => id, "stat_sets" => [set]} = main) do
    with {_, name, cost, fields} <- @rules[id],
         true <- Checks.support_types?(main),
         true <- main["static"]["cost_multiplier"] == cost,
         true <- length(set["static"]["stats"] || []) == map_size(fields),
         constants = Values.constants(main),
         true <- Enum.all?(fields, fn {key, {_, value}} -> constants[key] == value end) do
      for {_, {stat, value}} <- fields, into: %{id: id, name: name}, do: {stat, value}
    else
      _ -> nil
    end
  end

  defp verify(_), do: nil

  # Other links still have the ordinary exported cost multiplier. Only
  # the primary support can change the linked skill's payment.
  @payments for {id, {_, _, _, stats}} <- @links,
                Enum.any?([@cost, @transfer, @efficiency], &is_map_key(stats, &1)),
                do: id

  def payment(links) do
    modifiers = for link <- links, payment_effect?(link), do: verify(link)

    cond do
      nil in modifiers ->
        {:error, "A linked support changed. Check how this skill pays its cost."}

      Enum.any?(links, &SupportStats.pool_loss?/1) ->
        {:error, "A linked support causes resource loss on use. Remaining Life, Mana and Energy Shield are unknown."}

      true ->
        payment(links, modifiers)
    end
  end

  # A renamed primary can still contain a Mana-to-Life transfer. Treat
  # unknown payment terms as unpriced rather than silently paying Mana.
  defp payment_effect?(%{"id" => id}) when id in @payments, do: true

  defp payment_effect?(link) do
    Enum.any?(Values.primary(link)["static"]["stats"] || [], &(&1["id"] in [@transfer, @cost, @efficiency]))
  end

  defp payment(links, modifiers) do
    base = max(0, 100 + sum(modifiers, :cost_percent)) / 100
    factor = Enum.reduce(links, base, fn link, f -> f * (SupportStats.cost_multiplier(link) || 100) / 100 end)

    %{
      factor: factor,
      transfer: sum(modifiers, :mana_to_life_percent),
      mana_efficiency: sum(modifiers, :mana_efficiency)
    }
  end

  defp sum(modifiers, key), do: Enum.sum_by(modifiers, &Map.get(&1, key, 0))
end
