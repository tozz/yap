defmodule Yap.Calculations.Rules do
  @moduledoc """
  Reviewed passive contributions. Only source IDs whose meaning is understood
  enter a total. A new, conditional or differently scoped stat never falls
  through to a similarly spelled additive stat.
  """

  alias Yap.Calculations.Mechanics.{Modifiers, Passive, SmallPassives}
  alias Yap.Calculations.PassiveText

  import Yap.Calculations.Mechanics.Release, only: [checked: 1]
  @version 20
  # A converted stat cannot be counted towards its original goal. We
  # retain its source in the report without pricing the conversion.
  @poison_damage ~w(poison opening duration slowed_duration faster extra_poison double_poison poison_chance opening_chance final_poison_duration reapply)a
  @bleeding [:bleed, :bleed_duration]
  @ignite [:ignite, :ignite_duration]
  @personal_damage ~w(generic_damage attack_damage spell_damage melee_damage projectile_damage area_damage
                      attack_area_damage dagger_damage one_handed_damage one_handed_melee_damage dual_attack_damage
                      hit_unique hit_rare_unique critical_damage critical_unique)a
  # A gain is restricted by the damage it adds, regardless of its source.
  @cold_lightning_gains ~w(extra_cold elemental_as_cold lightning_as_cold extra_lightning elemental_as_lightning
                           physical_as_lightning cold_as_lightning)a
  @non_fire_gains @cold_lightning_gains ++ ~w(extra_physical extra_chaos physical_as_chaos attack_as_chaos)a
  @elemental_gains @cold_lightning_gains ++ ~w(extra_fire elemental_as_fire physical_as_fire)a
  @restrictions [
    {:fixed_life, [:life, :life_percent, :life_regen, :chaos],
     "Chaos Inoculation fixes maximum Life at 1 and grants immunity to chaos damage."},
    {:leech_only, [:life_regen], "Vaal Pact prevents life recovery from regeneration."},
    {:no_life_regen, [:life_regen], "Titanrot Cataphract removes life regeneration."},
    {:no_shield, [:shield, :shield_percent], "Mask of the Stitched Demon prevents having Energy Shield."},
    {:no_block, [:block_chance], "Saffell’s Frame prevents blocking."},
    {:no_elemental_resistances, [:fire, :cold, :lightning], "Veil of the Night removes elemental resistances."},
    {:no_chaos_resistance, [:chaos], "Glimpse of Chaos sets chaos resistance to zero."},
    {:no_lightning_resistance, [:lightning], "The Leviathan removes lightning resistance."},
    {:no_critical_bonus, [:critical_damage, :critical_unique], "Ungil’s Harmony removes the critical damage bonus."},
    {:fixed_critical_bonus, [:critical_damage, :critical_unique],
     "Maligaro’s Virtuosity fixes Critical Damage Bonus at 250%."},
    {:no_movement_modifiers, [:movement_speed],
     "Queen of the Forest ignores other movement speed modifiers except sprinting."},
    {:no_critical_hits, [:critical_damage, :critical_unique], "Resolute Technique prevents critical hits."},
    {:no_damage_over_time, @poison_damage ++ @bleeding ++ @ignite,
     "Withering Disintegration prevents damage over time, including poison."},
    {:only_fire,
     [:physical_damage, :cold_damage, :lightning_damage, :chaos_damage, :cold_penetration, :lightning_penetration] ++
       @non_fire_gains ++ @poison_damage,
     "Avatar of Fire prevents physical damage and all other non-fire damage, including poison."},
    {:no_elemental_damage,
     [
       :elemental_damage,
       :elemental_attack,
       :fire_damage,
       :lightning_damage,
       :cold_damage,
       :elemental_penetration,
       :fire_penetration,
       :lightning_penetration,
       :cold_penetration
     ] ++ @elemental_gains, "Your weapon prevents elemental damage."},
    {:no_elemental_ailments, [:shock, :chill | @ignite], "With Plaguefinger, you cannot inflict elemental ailments."},
    {:no_spirit, [:reservation, :herald_efficiency, :companion_efficiency],
     "Spirit reservation efficiency cannot help without Spirit."},
    {:no_mana, [:mana, :mana_percent, :mana_regen], "Blood Magic removes Mana."},
    {:evasion_to_armour, [:evasion, :evasion_percent],
     "Iron Reflexes converts base Evasion to Armour before percentage modifiers."},
    {:shield_to_mana, [:shield, :shield_percent],
     "Eldritch Battery converts Energy Shield to Mana. The conversion is not calculated."}
  ]
  @flags Enum.map(@restrictions, &elem(&1, 0))

  def restriction?(key), do: key in @flags or key in [:chaos_ignite, :fire_bleed]

  def blockers(totals) do
    for {flag, keys, reason} <- @restrictions, Map.get(totals, flag, 0) > 0, reduce: %{} do
      acc ->
        {keys, message} = restriction(flag, totals, keys, reason)
        Enum.reduce(keys, acc, &Map.update(&2, &1, [message], fn messages -> [message | messages] end))
    end
  end

  # Ordinary Ignite deals fire damage. A conversion can preserve its use
  # even on a weapon that prevents elemental damage. Plaguefinger's
  # prohibition on inflicting the ailment itself remains independent.
  defp restriction(:no_elemental_damage, totals, keys, _) do
    name = if is_map_key(totals, :necrotic_weapon), do: "Splinter of Lorrata", else: "Screamcatcher"

    keys = if is_map_key(totals, :fire_bleed), do: keys ++ @bleeding, else: keys

    cond do
      is_map_key(totals, :only_fire) ->
        {keys ++ @personal_damage ++ @ignite, "Together, #{name} and Avatar of Fire prevent all your damage."}

      is_map_key(totals, :chaos_ignite) or is_map_key(totals, :fire_spell_chaos) ->
        {keys, "#{name} prevents elemental damage."}

      true ->
        {keys ++ @ignite, "#{name} prevents elemental damage, including ordinary Ignite damage."}
    end
  end

  defp restriction(:only_fire, totals, keys, reason) do
    keys = if is_map_key(totals, :fire_bleed), do: keys, else: keys ++ @bleeding

    if is_map_key(totals, :chaos_ignite) do
      {keys ++ @ignite, reason <> " Blackflame makes Ignite deal chaos damage."}
    else
      {keys, reason}
    end
  end

  # Chaos Inoculation leaves one life. Round the incoming shield before
  # applying percentage bonuses, just as Character.ratings/3 does.
  defp restriction(:shield_to_mana, %{fixed_life: 1, life_to_shield: value}, keys, _) when round(value / 100) == 0 do
    {keys,
     "Eldritch Battery converts native energy shield to mana. With Chaos Inoculation, life conversion rounds to zero."}
  end

  defp restriction(:shield_to_mana, %{life_to_shield: value}, _, _) when value > 0 do
    {[:shield], "Eldritch Battery converts native energy shield to mana before life converts to energy shield."}
  end

  defp restriction(_, _, keys, reason), do: {keys, reason}

  def warnings(blockers) do
    blockers |> Map.values() |> List.flatten() |> Enum.uniq() |> Enum.sort()
  end

  def version, do: @version

  # Optional Ascendancy purchases need complete, positive numeric coverage.
  # Pins and existing purchases may still have partially modelled effects.
  def verified_bonuses(%{choice: nil, attributes: attrs, source: %{"stats" => raw}} = entry, input)
      when map_size(raw) > 0 and map_size(attrs) == 0 do
    with true <- entry.id == entry.source["id"],
         true <- input.gear["passives"][to_string(entry.hash)] == entry.source,
         {values, false} <- read(entry, input),
         true <- Enum.all?(values, fn {_, value} -> value > 0 end),
         true <- PassiveText.ascendancy?(entry, Modifiers.mapping()) do
      values
    else
      _ -> %{}
    end
  end

  def verified_bonuses(_, _), do: %{}

  def contributions(entry, input) do
    {values, _} = read(entry, input)

    case entry.choice do
      nil ->
        values

      choice ->
        {extra, _} = read(choice, input)
        add(values, extra)
    end
  end

  def passives(input) do
    for {socket, entry} <- Enum.sort(input.passives),
        effect <- [entry, entry.choice],
        effect != nil,
        reduce: {%{}, [], []} do
      {sums, unknown, effects} ->
        {contributions, partial?} = read(effect, input)
        problems = if partial?, do: [socket | unknown], else: unknown
        source = %{type: :passive, key: socket, name: effect[:name] || entry.name, id: effect.id}
        {add(sums, contributions), problems, evidence(effects, source, contributions)}
    end
  end

  defdelegate evidence(effects, source, values), to: Modifiers

  @doc "Separate the verified contributions of a single source from any unknown remainder."
  def contributions_with_coverage(entry, input), do: read(entry, input)

  @wisdom %{
    "damage" => {"5% increased Damage", %{generic_damage: 5}},
    "defences" =>
      {"5% increased [Armour], [Evasion] and [EnergyShield|Energy Shield]",
       %{armour_percent: 5, evasion_percent: 5, shield_percent: 5}},
    "efficiency" => {"5% increased Cost [Efficiency]", %{cost_efficiency: 5}}
  }

  def wisdom_options(options, gear) when checked(gear) do
    if options == Map.new(@wisdom, fn {key, {text, _}} -> {key, text} end) do
      Map.new(@wisdom, fn {key, {_, bonus}} -> {key, bonus} end)
    end
  end

  def wisdom_options(_, _), do: nil

  defp read(%{small: true} = entry, input) do
    {values, partial?} = read(Map.delete(entry, :small), input)

    if SmallPassives.active?(input) do
      scaled =
        Map.new(values, fn {stat, n} ->
          {stat, if(restriction?(stat), do: n, else: SmallPassives.amount(n))}
        end)

      {scaled, partial?}
    else
      {values, partial?}
    end
  end

  defp read(%{withheld: true}, _), do: {%{}, true}

  defp read(%{source: %{attribute: key, amount: amount}}, _) do
    {Map.fetch!(%{"str" => %{str: amount}, "dex" => %{dex: amount}, "int" => %{int: amount}}, key), false}
  end

  defp read(%{id: key, source: %{wisdom: effect}}, %{class: "Ranger", gear: gear}) when checked(gear) do
    case @wisdom[key] do
      {^effect, bonus} -> {bonus, false}
      _ -> {%{}, true}
    end
  end

  defp read(%{source: %{"stats" => raw} = source} = entry, %{gear: gear}) when checked(gear) do
    # Embrace the Night also grants Nightguard. Only the Spirit restriction
    # is covered by this calculation.
    incomplete =
      source["granted_skill"] != nil or is_map_key(raw, "keystone_darkness") or
        is_map_key(raw, "keystone_fire_spells_become_chaos_spells") or
        is_map_key(raw, "minions_get_amulet_stats_instead_of_you")

    {values, partial?} =
      for {id, value} <- raw, reduce: {%{}, incomplete} do
        {sums, partial?} ->
          case Modifiers.keys(id) do
            keys when is_list(keys) and is_integer(value) ->
              {add(sums, Map.new(keys, &{&1, value})), partial?}

            _ ->
              {sums, true}
          end
      end

    # A reviewed restriction does not imply full keystone coverage.
    values = PassiveText.supplement(entry, values)
    reviewed = Passive.checked(entry, values)
    {reviewed, reviewed != values or partial? or Enum.any?(@flags, &is_map_key(values, &1))}
  end

  defp read(%{source: nil, text: text, attributes: attributes} = entry, %{
         class: class,
         gear: gear
       })
       when checked(gear) do
    bonuses = PassiveText.class_bonuses(class, entry)
    # Keep the existing coverage guarantee for the fully reviewed single
    # attack line. Other replacements establish individual bonuses only.
    partial? = not (Map.has_key?(bonuses, :attack_damage) and length(text) == 1)
    {Map.merge(attributes, expand_bonuses(bonuses)), partial?}
  end

  defp read(_, _), do: {%{}, true}

  defp expand_bonuses(%{armour_evasion: n} = bonuses) do
    bonuses |> Map.delete(:armour_evasion) |> add(%{armour_percent: n, evasion_percent: n})
  end

  defp expand_bonuses(%{damaging_duration: n} = bonuses) do
    bonuses |> Map.delete(:damaging_duration) |> add(%{duration: n, bleed_duration: n, ignite_duration: n})
  end

  defp expand_bonuses(bonuses), do: bonuses

  def add(left, right) do
    Map.merge(left, right, fn _key, a, b -> a + b end)
  end

  # Apply the same exclusions to entered rolls, missing rolls and built-in
  # effects. An ignored blank must not make another source uncertain.
  def transformed?("gloves", %{hand_wraps: 1}), do: true
  def transformed?("amulet", %{minion_amulet: 1}), do: true
  def transformed?(_, _), do: false

  def applies?(_, :spirit, %{no_item_spirit: 1}), do: false
  def applies?(_, :spirit, %{no_spirit: n}) when n > 0, do: false
  def applies?(item, :offhand_engage, _), do: item.slot in ~w(off1 off2 off3)
  def applies?(item, _, totals), do: not transformed?(item.slot, totals)

  def scalable?(item), do: item.type in ~w(Quiver Ring Amulet Focus)

  def add_scaled(items, totals) do
    Enum.reduce(items, totals, fn item, acc -> add(acc, item(item, totals)) end)
  end

  def item_factor(item, passives) do
    cond do
      item.type == "Focus" -> 100 + Map.get(passives, :focus_effect, 0)
      item.type == "Quiver" -> 100 + Map.get(passives, :quiver_effect, 0)
      item.type in ~w(Ring Amulet) -> 100 + Map.get(passives, :jewellery_effect, 0)
      item.type == "Wand" and passives[:arcane_archery] == 1 -> 50
      true -> 100
    end
  end

  def item(item, passives) do
    factor = item_factor(item, passives)

    values =
      for {key, amount} <- Map.merge(item.values, Map.get(item, :fixed, %{})),
          applies?(item, key, passives),
          into: %{} do
        {key, div(amount * factor, 100)}
      end

    flags = for key <- item.flags, applies?(item, key, passives), into: %{}, do: Modifiers.item_flag(key)
    # A keystone granted by both the tree and an item applies only once.
    flags = Map.drop(flags, for(key <- [:giants_blood, :ancestral_bond], passives[key] == 1, do: key))

    values =
      case Map.pop(add(values, flags), :elemental_resistances) do
        {nil, rest} -> rest
        {n, rest} -> add(rest, %{fire: n, cold: n, lightning: n})
      end

    if item[:slot] == "body" do
      # A Smith's connected notables grant flat Armour on their own.
      # The item bonuses require this body to pass the normal checks.
      for {rule, key} <- [body_fire: :fire, body_life_percent: :life_percent, body_strength_percent: :str_percent],
          amount = passives[rule],
          reduce: values do
        acc -> Map.update(acc, key, amount, &(&1 + amount))
      end
    else
      values
    end
  end

  @attribute_factors %{str: :str_percent, dex: :dex_percent, int: :int_percent}

  def attributes(base, totals) do
    for key <- Map.keys(@attribute_factors), into: %{} do
      {raw, scale} = attribute(base, totals, key)
      {key, div(raw * scale, 10_000)}
    end
  end

  # Branches buy flat attributes. Invert the effective requirement before
  # subtracting the raw total so the existing fractional gain is preserved.
  def flat_shortfall(base, totals, key, required) do
    {raw, scale} = attribute(base, totals, key)
    Integer.ceil_div(required * 10_000, scale) - raw
  end

  defp attribute(base, totals, key) do
    raw = base[Atom.to_string(key)] + Map.get(totals, key, 0) + Map.get(totals, :all, 0)
    increased = 100 + Map.get(totals, @attribute_factors[key], 0)
    final = 100 + Map.get(totals, :final_attributes, 0)
    {raw, increased * final}
  end
end
