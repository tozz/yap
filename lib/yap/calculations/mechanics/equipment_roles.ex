defmodule Yap.Calculations.Mechanics.EquipmentRoles do
  @moduledoc """
  Identify an enabling item by its modifiers, not its name or position
  in an export. The whole item must be understood well enough to rule
  out changes to requirements, activation or the promised effect.

  The role permits testing the item as a target. It never credits rolled
  values to the character or equates an opportunity with a DPS gain.
  """
  alias Yap.Calculations.Mechanics.{Facts, ItemModifiers, Release}

  # Exact, positive companion lines do not change who may use a skill
  # or equip another item. Their numerical rolls remain outside this rule.
  @flat ~w(Strength Dexterity Intelligence Spirit Armour) ++
          [
            "maximum Life",
            "maximum Mana",
            "maximum Energy Shield",
            "Evasion Rating",
            "all Attributes",
            "Accuracy Rating",
            "Stun Threshold"
          ]
  @increased [
    "Attack Speed",
    "Physical Damage",
    "Critical Hit Chance",
    "Critical Damage Bonus",
    "Movement Speed",
    "Mana Regeneration Rate",
    "Projectile Speed",
    "Light Radius",
    "Rarity of Items found",
    "Armour",
    "Evasion Rating",
    "Energy Shield",
    "Armour and Evasion",
    "Armour and Energy Shield",
    "Evasion and Energy Shield"
  ]
  @simple for(stat <- @flat, do: "+@ to " <> stat) ++
            for(stat <- @increased, do: "@% increased " <> stat) ++
            for(stat <- ~w(Cold Fire Lightning Chaos), do: "+@% to " <> stat <> " Resistance") ++
            for(
              type <- ~w(Physical Fire Lightning Cold Chaos),
              suffix <- ["", " to Attacks"],
              do: "Adds @ to @ " <> type <> " Damage" <> suffix
            ) ++
            [
              "+@% to Critical Hit Chance",
              "+@% to all Elemental Resistances",
              "@ Life Regeneration per second",
              "@ to @ Physical Thorns damage",
              "@% more Spell Damage",
              "Adds @ to @ Lightning damage to Attacks"
            ]

  # A second mechanical line must be part of the same proof. In
  # particular, a new restriction is never swallowed by partial matching.
  @rules [
    {:armour_elements, ["Body Armour"], ["+@% of Armour also applies to Elemental Damage"], :armour},
    {:rage_armour, ["Helmet"], ["Gain @ Rage on Melee Hit", "Every Rage also grants @% increased Armour"], :melee_hit},
    {:rage_threshold, ["Helmet"], ["Gain @ Rage on Melee Hit", "Every Rage also grants @% increased Stun Threshold"],
     :melee_hit},
    {:critical_impale, ["Gloves"], ["Critical Hits Impale"], :physical_critical_hit},
    {:physical_pin, ["Boots"], ["Physical Damage is Pinning"], :physical_hit},
    {:attack_bleed, ["Warstaff"], ["Inflicts Bleeding on Hit"], :physical_hit},
    {:weapon_freeze, ["One Hand Mace", "Two Hand Mace"],
     ["All Damage from Hits with this Weapon Contributes to Freeze Buildup", "Culling Strike against Frozen Enemies"],
     :weapon_hit},
    {:weapon_electrocute, ["One Hand Mace", "Two Hand Mace"],
     ["All damage with this Weapon causes Electrocution buildup"], :weapon_hit},
    {:extra_elements, ["Bow"], ["Attacks with this Weapon Gain @% of Physical damage as extra damage of each Element"],
     :physical_attack},
    {:projectile_split, ["Bow"], ["Projectiles Split towards +@ targets"], :projectile_hit},
    {:ranged_accuracy, ["Helmet"], ["You have no Accuracy Penalty at Distance"], :ranged_attack},
    {:ambush_poison, ["Helmet"], ["Ambushing Hits inflict Poison"], :ambush},
    {:attack_attributes, ["Gloves"],
     ["@% increased Attack Speed per @ Dexterity", "Adds @ to @ Lightning Damage to Attacks per @ Intelligence"],
     :attack},
    {:chill_fire, ["Helmet"], ["Gain @% of Cold damage as Extra Fire damage per @% Chill Magnitude on enemy"],
     :cold_hit},
    {:tailwind, ["Helmet"], ["Gain Tailwind on Critical Hit, no more than once per second"], :critical_hit},
    {:presence_hits, ["Helmet"],
     [
       "Deal @% increased Damage with Hits to Rare or Unique Enemies for each second they've ever been in your Presence, up to a maximum of @%"
     ], :rare_or_unique},
    {:spell_weakness, ["Focus"], ["Critical Hits with Spells apply @ Stack of Critical Weakness"], :spell_critical_hit},
    {:presence_weakness, ["Helmet"],
     [
       "Enemies in your Presence are Blinded",
       "Every second, inflicts Critical Weakness on enemies in your Presence for @ seconds"
     ], :presence},
    {:undead_efficiency, ["Boots"], ["@% increased Reservation Efficiency of Skills which create Undead Minions"],
     :undead_minion},
    {:shock_ground, ["Boots"], ["Drop Shocked Ground while moving, lasting @ seconds"], :movement},
    {:spirit_spell, ["Focus"], ["@% increased Spell Damage per @ Spirit"], :spirit}
  ]

  @by_pattern for {role, classes, lines, event} <- @rules, into: %{}, do: {Enum.sort(lines), {role, classes, event}}

  def read(%{"status" => "matched", "base" => key, "effects" => [_ | _] = lines} = item, gear) do
    if ItemModifiers.reviewed?(item["game_id"]) do
      with %{effects: operations} <- ItemModifiers.bind(item, gear),
           stats = Map.new(operations, &{&1.stat, &1.value}),
           {role, condition} <- role(stats) do
        %{role: role, condition: condition, lines: lines}
      else
        _ -> nil
      end
    else
      by_pattern(item, key, lines, gear)
    end
  end

  def read(_, _), do: nil

  # Derive a hypothesis from validated operations. Only the fitted
  # loadout can establish a recipient and pay any associated costs.
  defp role(%{quiver_effect: {low, _}}) when low > 0, do: {:quiver_bonuses, :equipped_quiver}
  defp role(%{extra_chaos: {low, _}}) when low > 0, do: {:extra_chaos, :chaos_hit_allowed}

  defp role(%{ancestral_bond: 1, place_ballistas: 1, totem_efficiency: n}) when n > 0,
    do: {:ballista_placement, :ballista_placement}

  defp role(_), do: nil

  defp by_pattern(item, key, lines, gear) do
    base = gear["bases"][key]

    with true <- Release.checked?(gear) and Release.item?(gear, item),
         %{"level" => level, "strength" => str, "dexterity" => dex, "intelligence" => int} <- base["requirements"],
         true <- Enum.all?([level, str, dex, int], &(is_integer(&1) and &1 >= 0)),
         true <- base["implicits"] in [nil, []],
         patterns = Enum.map(lines, &normalize/1),
         false <- nil in patterns,
         remaining = Enum.reject(patterns, &(&1 in @simple)) |> Enum.sort(),
         {role, classes, event} <- @by_pattern[remaining],
         true <- base["item_class"] in classes do
      evidence = for {line, pattern} <- Enum.zip(lines, patterns), pattern in remaining, do: line
      %{role: role, condition: event, lines: evidence}
    else
      _ -> nil
    end
  end

  @amount ~r/\((\d+)-(\d+)\)|(\d+)/
  defp normalize(line) when is_binary(line) do
    if not String.contains?(line, "@") and Enum.all?(Regex.scan(@amount, line), &positive?/1) do
      Regex.replace(@amount, line, "@")
    end
  end

  defp normalize(_), do: nil

  defp positive?([_, "", "", value]), do: String.to_integer(value) > 0

  defp positive?([_, low, high]) do
    first = String.to_integer(low)
    first > 0 and first <= String.to_integer(high)
  end

  def effects(source, item, %{role: role, condition: event}) do
    [
      %Facts{
        source: source,
        name: item["name"],
        effect: item["game_id"],
        category: :item_role,
        subject: role,
        operation: :enable,
        conditions: [:equipped, event],
        capabilities: [:recognize, :recommend]
      }
    ]
  end

  def effects(_, _, _), do: []
end
