defmodule Yap.Calculations.Mechanics.ItemEffects do
  @moduledoc """
  Identify individual lines on matched items. A range is a possible roll,
  never a measured value or permission to recommend the item. Grants need
  an exact provider, a skill ID and the trigger which actually fires it.
  """
  alias Yap.Calculations.Mechanics.{Checks, Extraction, Facts, ItemModifiers, Knowledge, Release, Values}
  alias Yap.Calculations.Profiles

  @rolls %{
    "+@ to maximum Life" => {:life, :add},
    "+@ to maximum Mana" => {:mana, :add},
    "+@ to maximum Energy Shield" => {:energy_shield, :add},
    "+@ to Strength" => {:strength, :add},
    "+@ to Dexterity" => {:dexterity, :add},
    "+@ to Intelligence" => {:intelligence, :add},
    "+@ to all Attributes" => {:all_attributes, :add},
    "+@% to Fire Resistance" => {:fire_resistance, :add},
    "+@% to Cold Resistance" => {:cold_resistance, :add},
    "+@% to Lightning Resistance" => {:lightning_resistance, :add},
    "+@% to Chaos Resistance" => {:chaos_resistance, :add},
    "+@% to all Elemental Resistances" => {:elemental_resistances, :add},
    "+@ to Maximum Rage" => {:maximum_rage, :add},
    "+@ to Stun Threshold" => {:stun_threshold, :add},
    "@% increased Cast Speed" => {:cast_speed, :increase},
    "@% increased Movement Speed" => {:movement_speed, :increase},
    "@% increased Mana Regeneration Rate" => {:mana_regeneration, :increase},
    "@ Life Regeneration per second" => {:life_per_second, :regenerate},
    "@% increased chance to Shock" => {:shock_chance, :increase},
    "@% increased Glory generation" => {:glory_generation, :increase},
    "@% increased Spell Damage" => {:spell_damage, :increase},
    "@% more Spell Damage" => {:spell_damage, :multiply}
  }

  # These observations stay independent of Profiles, which checks every
  # line and requirement before a unique can enter a loadout calculation.
  @triggers %{
    "Corpsewade" =>
      {"FourUniqueBootsStr2", "Armours/Boots/FourBootsStr2", "Decompose",
       "Metadata/Items/Gems/SkillGemCorpsewadeCorpseCloud", "CorpsewadeCorpseCloudPlayer",
       "Trigger Decompose every 1.2 metres travelled", :distance_travelled, [:corpse], [:gas_cloud],
       ~w(TargetsDestructibleCorpses CreatesGasCloud)},
    "Earthbound" =>
      {"FourUniqueStaff3", "Weapons/TwoHandWeapons/Staves/FourStaff3", "Spark",
       "Metadata/Items/Gem/SkillGemUniqueEarthboundTriggeredSpark", "UniqueEarthboundTriggeredSparkPlayer",
       "Trigger Spark Skill on killing a Shocked Enemy", :kill, [:shocked_enemy], [:lightning_projectile],
       ~w(Lightning Projectile)},
    "Dusk Vigil" =>
      {"FourUniqueStaff1", "Weapons/TwoHandWeapons/Staves/FourStaff1", "Ember Fusillade",
       "Metadata/Items/Gem/SkillGemUniqueDuskVigilTriggeredBlazingCluster",
       "UniqueDuskVigilTriggeredBlazingClusterPlayer", "Trigger Ember Fusillade Skill on casting a Spell", :spell_cast,
       [], [:fire_projectile], ~w(Fire Projectile)}
  }

  def names(scaling) do
    entries =
      for {id, %{"effects" => parts}} when is_list(parts) <- scaling,
          %{"active_skill" => %{"display_name" => name}} when is_binary(name) <- parts,
          uniq: true,
          do: {name, id}

    Enum.group_by(entries, &elem(&1, 0), &elem(&1, 1))
  end

  def inspect_lines(id, item, gear, scaling, candidates, grants, role) do
    lines = item["effects"] || []
    {trigger, confirmed} = trigger(id, item, scaling)

    linked =
      for grant <- grants,
          grant.category == :grant,
          do: get_in(scaling, [grant.origin, "effects", Access.at(0), "active_skill", "display_name"])

    {implicit, provided} = implicit_grant(id, item, gear, scaling, linked)
    remaining = outside(item, gear, lines) -- (confirmed ++ provided)

    # A name match can only narrow the review queue. In particular a
    # socketed skill and an item trigger often have identical descriptions.
    {observations, pending, untraced} =
      Enum.reduce(remaining, {[], [], []}, fn line, {observations, pending, untraced} = acc ->
        case line do
          "Grants Skill: " <> grant ->
            name = String.replace_prefix(grant, "Level (1-20) ", "")

            if name in linked do
              acc
            else
              {observations, [grant_status(candidates[name]) | pending], untraced}
            end

          _ ->
            case read(id, item, gear, line) do
              nil ->
                if line in (role[:lines] || []) do
                  acc
                else
                  {observations, [:item_line | pending], [line | untraced]}
                end

              fact ->
                {[fact | observations], pending, untraced}
            end
        end
      end)

    triggered = if is_struct(trigger, Facts), do: [trigger], else: []

    %{
      effects: observations ++ triggered ++ implicit,
      pending: pending,
      untraced: Enum.reverse(untraced),
      drift: trigger == :drift
    }
  end

  # A unique may replace its base skill or grant a second, unrelated
  # skill. Count only the line backed by the base's explicit provider ID.
  # Keep this observation separate from active loadout grants in Profiles.
  defp implicit_grant(
         id,
         %{"status" => "matched", "implicit_count" => n, "effects" => lines} = item,
         gear,
         scaling,
         linked
       )
       when is_integer(n) and n > 0 and is_list(lines) and n <= length(lines) do
    with true <- Release.checked?(gear) and Release.item?(gear, item),
         [origin] when is_binary(origin) <- gear["bases"][item["base"]]["skills_granted"],
         %{"effects" => [%{} = main | _] = effects} <- scaling[origin],
         %{"display_name" => name, "weapon_restrictions" => []} when is_binary(name) and name != "" <-
           main["active_skill"],
         false <- name in linked,
         line = "Grants Skill: Level (1-20) " <> name,
         true <- line in Enum.take(lines, n) and Enum.count(lines, &(&1 == line)) == 1,
         true <- Checks.socket_primary?(origin, main["id"]),
         [%Facts{} = grant] <- Extraction.item_grants(id, item["name"], [origin], scaling),
         true <- Enum.all?(effects, &full_range?/1) do
      {[%{grant | conditions: [:equipped, :base_implicit]}], [line]}
    else
      _ -> {[], []}
    end
  end

  defp implicit_grant(_, _, _, _, _), do: {[], []}

  defp full_range?(effect) do
    Enum.all?([effect | effect["stat_sets"]], fn part ->
      Enum.all?(1..20, &Map.has_key?(part["per_level"], Integer.to_string(&1)))
    end)
  end

  defp outside(item, gear, lines) do
    if ItemModifiers.bind(item, gear), do: [], else: profile_lines(item, gear, lines)
  end

  defp profile_lines(item, gear, lines) do
    case Profiles.fetch(item, gear) do
      {:ok, _, _, rest} ->
        rest

      _ ->
        case Profiles.restriction(item, gear) do
          {_, rest} -> rest
          nil -> if Profiles.cold_dagger?(item, gear), do: lines -- Profiles.cold_lines(), else: lines
        end
    end
  end

  defp grant_status(nil), do: :missing_grant
  defp grant_status([_]), do: :unbound_grant
  defp grant_status(_), do: :ambiguous_grant

  defp trigger(
         id,
         %{"game_id" => game, "visual_id" => visual, "base" => "Metadata/Items/" <> base, "effects" => lines} = item,
         scaling
       )
       when is_map_key(@triggers, game) and is_list(lines) do
    with {^visual, ^base, name, origin, effect, line, event, needs, outputs, required} <- @triggers[game],
         grant = "Grants Skill: Level (1-20) " <> name,
         true <- Enum.filter(lines, &String.starts_with?(&1, "Trigger ")) == [line],
         true <- Enum.count(lines, &(&1 == grant)) == 1,
         %{effect: ^effect, name: ^name, types: types, main: main} <- Knowledge.grant(origin, scaling[origin]),
         true <- trigger_stat?(event, main),
         true <- (~w(Triggered InbuiltTrigger) ++ required) -- types == [] do
      fact = %Facts{
        source: id,
        name: item["name"],
        effect: effect,
        origin: origin,
        category: :trigger,
        subject: :active_skill,
        operation: :grant,
        requires: if(event == :distance_travelled, do: [], else: needs),
        consumes: if(event == :distance_travelled, do: [:corpse], else: []),
        conditions: [:equipped, event | needs],
        triggers: [event],
        produces: outputs,
        modifies: if(event == :distance_travelled, do: %{distance_cm: 120}, else: %{})
      }

      {fact, [grant, line]}
    else
      _ -> {:drift, []}
    end
  end

  defp trigger(_, _, _), do: {nil, []}

  @trigger_stats %{
    distance_travelled: {"trigger_on_X_units_travelled", 12},
    spell_cast: {"triggered_on_spell_cast_%", 100},
    kill: {"triggered_on_killing_shocked_enemy_%_with_enemy_location_as_origin", 100}
  }

  defp trigger_stat?(event, main) do
    {key, amount} = Map.fetch!(@trigger_stats, event)
    Values.constant?(main, key, amount)
  end

  def inputs(%Facts{category: :trigger, operation: :grant, triggers: [event]}) when is_map_key(@trigger_stats, event),
    do: [elem(@trigger_stats[event], 0)]

  def inputs(_), do: []

  # The same wording can raise a piece of armour's local defence. Do
  # not promote it to a player stat without a matching jewellery base.
  defp global?(:energy_shield, item, gear) do
    item["item_class"] in ~w(Ring Amulet Belt) and
      item["item_class"] == gear["bases"][item["base"]]["item_class"]
  end

  defp global?(_, _, _), do: true

  defp read(id, item, gear, line) do
    with {pattern, amount} <- amount(line),
         {subject, op, conditions, triggers} <- rule(pattern),
         true <- global?(subject, item, gear) do
      %Facts{
        source: id,
        name: item["name"],
        effect: item["game_id"],
        category: :observation,
        subject: subject,
        operation: op,
        conditions: [:equipped | conditions],
        triggers: triggers,
        modifies: %{subject => amount}
      }
    else
      _ -> nil
    end
  end

  defp rule("Gain @ Rage when Hit by an Enemy"), do: {:rage, :gain, [:enemy_hit_received], [:enemy_hit_received]}

  defp rule("Gain @ Rage when Critically Hit by an Enemy"),
    do: {:rage, :gain, [:enemy_critical_hit_received], [:enemy_critical_hit_received]}

  defp rule("Gain @ Rage per second while Sprinting"), do: {:rage_per_second, :gain, [:sprinting], []}

  defp rule("Gain a Power Charge every @ seconds while Sprinting"),
    do: {:power_charge_interval_seconds, :gain, [:sprinting], []}

  defp rule("Aftershocks of Slam skills have @% chance to create Jagged Ground"),
    do: {:jagged_ground, :chance, [:slam_aftershock], [:slam_aftershock]}

  defp rule("@% Surpassing chance for Slam Skills you use yourself to cause an Aftershock"),
    do: {:aftershock, :surpassing_chance, [:own_slam], [:own_slam]}

  defp rule("Melee Skills have @% reduced Detonation Time"), do: {:detonation_time, :reduce, [:melee], []}

  defp rule(pattern) do
    case @rolls[pattern] do
      {subject, op} -> {subject, op, [], []}
      nil -> nil
    end
  end

  # Match one unsigned integer or one inclusive range. Never reinterpret
  # decimals, a second amount, a negative line, or trailing conditions.
  defp amount(line) do
    case Regex.run(~r/\A([^0-9@()]*)(?:\((\d+)-(\d+)\)|(\d+))([^0-9@()]*)\z/, line) do
      [_, prefix, "", "", n, suffix] ->
        {prefix <> "@" <> suffix, String.to_integer(n)}

      [_, prefix, low, high, "", suffix] ->
        a = String.to_integer(low)
        b = String.to_integer(high)
        if a <= b, do: {prefix <> "@" <> suffix, {a, b}}

      _ ->
        nil
    end
  end
end
