defmodule Yap.Calculations.Report do
  @moduledoc """
  Known contributions and dependencies for one weapon set. No DPS, effective
  life, crafting validity or unconditional uptime is inferred from this report.
  """
  alias Yap.Calculations.{Requirements, Rules}

  def evaluate(input) do
    {passives, partial, evidence} = Rules.passives(input)
    {totals, active, blocked, provisional} = Requirements.equip(input, passives)

    totals = spirit(totals)
    verified = Map.drop(active, provisional)
    skills = Enum.map(input.skills, &skill(&1, input, active, totals, verified))
    main = verified["main" <> input.weapon_set]
    off = verified["off" <> input.weapon_set]
    dual = match?(%{type: "Dagger"}, main) and match?(%{type: "Dagger"}, off)
    extra = Map.get(totals, :extra_poison, 0)
    lethal = totals[:lethal] == 1

    effects =
      for {slot, item} <- Enum.sort(active), reduce: evidence do
        acc ->
          source = %{type: :item, key: slot, id: item.id, name: item.name}
          Rules.evidence(acc, source, Rules.item(item, passives))
      end

    gaps = item_gaps(active, provisional, passives)
    metrics = metrics(totals, effects, gaps)

    %{
      rules: Rules.version(),
      set: input.weapon_set,
      attributes: Rules.attributes(input.attributes, totals),
      totals: totals,
      effects: effects,
      metrics: metrics,
      blocked: blocked,
      shortfalls: Requirements.shortfalls(input, totals, blocked),
      skills: skills,
      interactions: interactions(totals, skills, dual),
      coverage: %{
        passives: partial |> Enum.uniq() |> Enum.sort(),
        items: gaps,
        grants: length(input.granted_skills),
        missing: for({:skill, id} <- input.unresolved, do: id)
      },
      poison: %{
        extra: extra,
        blocked_extra: if(lethal, do: extra, else: 0),
        opening_bonus: Map.get(totals, :poison, 0) + Map.get(totals, :opening, 0),
        repeat_bonus: Map.get(totals, :poison, 0),
        repeat_blocked: lethal
      }
    }
  end

  defp spirit(%{no_spirit: 1} = totals) do
    totals |> Map.delete(:spirit_percent) |> Map.put(:spirit, 0)
  end

  defp spirit(%{spirit: flat} = totals) do
    factor = 100 + Map.get(totals, :spirit_percent, 0)
    divisor = if totals[:lord_of_wilds] == 1, do: 200, else: 100
    %{totals | spirit: div(flat * factor, divisor)}
  end

  defp spirit(totals), do: totals

  def incomplete?(%{coverage: coverage, skills: skills}) do
    coverage.passives != [] or coverage.missing != [] or coverage.grants > 0 or
      Enum.any?(skills, &(&1.other_supports > 0 or &1.weapon == :unknown)) or
      Enum.any?(coverage.items, fn {_, gap} ->
        gap.unknown_requirements or gap.missing != [] or gap.outside != [] or (gap.unique and not gap.reviewed)
      end)
  end

  # A value is the sum of known contributions, not a projected character
  # total. Track missing rolls per stat, including those with no known value.
  defp metrics(totals, effects, gaps) do
    blocked = Rules.blockers(totals)
    missing = for {slot, gap} <- gaps, key <- gap.unknown, do: {key, slot}
    sources = Enum.group_by(effects, & &1.stat)

    for key <- Enum.uniq(Map.keys(totals) ++ Enum.map(missing, &elem(&1, 0))), into: %{} do
      entries = sources_for(sources, key)
      unknown = for {^key, slot} <- missing, do: slot

      status =
        cond do
          not is_map_key(totals, key) -> :unknown
          is_map_key(blocked, key) -> :blocked
          Enum.any?(entries, &(&1.source.type == :item and gaps[&1.source.key].unknown_requirements)) -> :provisional
          unknown != [] -> :partial
          key == :extra_poison and totals[:lethal] == 1 -> :blocked
          Enum.any?(entries, &(&1.condition != :always)) -> :conditional
          true -> :verified
        end

      {key, %{value: totals[key], status: status, sources: entries, unknown: unknown}}
    end
  end

  defp sources_for(%{no_spirit: entries}, :spirit), do: entries

  defp sources_for(sources, :spirit) do
    Enum.flat_map([:spirit, :spirit_percent, :lord_of_wilds], &Map.get(sources, &1, []))
  end

  defp sources_for(sources, key), do: Map.get(sources, key, [])

  defp item_gaps(active, provisional, passives) do
    for {slot, item} <- active, into: %{} do
      missing =
        for {key, label, _} <- item.bonuses,
            Rules.applies?(item, key, passives),
            not Map.has_key?(item.values, key),
            do: {key, label}

      {unknown, labels} = Enum.unzip(missing)

      {slot,
       %{
         unknown_requirements: slot in provisional,
         transformed: slot == "gloves" and passives[:hand_wraps] == 1,
         missing: labels,
         unknown: unknown,
         outside: item.outside,
         unique: item.unique,
         reviewed: item.flags != []
       }}
    end
  end

  # Travel can compare competing weapon choices without preparing skill
  # damage, support or interaction reports for each possible assignment.
  def missing_weapons(input, active, totals, verified) do
    Enum.count(input.skills, fn row ->
      {_, _, weapon, _} = check_weapon(row, input, active, totals, verified)
      weapon == :missing
    end)
  end

  defp check_weapon(row, input, active, totals, verified) do
    effects = get_in(input.scaling, [row.id, "effects"]) || []
    primary = Enum.find(effects, &(&1["active_skill"]["is_manually_casted"] == true)) || List.first(effects)
    {status, restrictions} = Requirements.weapon(primary["active_skill"], active, input.weapon_set, totals)
    # A provisional quiver cannot invalidate a verified bow. Only mark a
    # requirement uncertain when it actually depends on a provisional item.
    weapon =
      case Requirements.weapon(primary["active_skill"], verified, input.weapon_set, totals) do
        {^status, _} -> status
        _ -> :unknown
      end

    {effects, primary, weapon, restrictions}
  end

  defp skill(row, input, active, totals, verified) do
    {effects, primary, weapon, restrictions} = check_weapon(row, input, active, totals, verified)
    supports = Enum.flat_map(row.supports, fn key -> input.scaling[key]["effects"] || [] end)
    viper = primary["id"] == "ViperStrikePlayer" and input.gear["patch"] in ["1.0.0", "1.0.1"]

    parts =
      for effect <- effects, viper, effect["id"] in ~w(ViperStrikePlayer TriggeredViperStrikeNovaPlayer) do
        values = constants(effect)

        %{
          id: effect["id"],
          name: effect["active_skill"]["display_name"],
          triggered: effect != primary,
          poison: values["global_poison_on_hit"] == 1,
          more: values["active_skill_poison_effect_+%_final"],
          separate: values["display_skill_hits_with_both_weapons_when_dual_wielding"] == 1,
          dual_hit: values["active_skill_damage_+%_final_while_dual_wielding"],
          dual: values["number_of_additional_poison_stacks_while_dual_wielding"]
        }
      end

    linked =
      for effect <- supports,
          viper,
          effect["id"] == "SupportDeadlyPoisonPlayerTwo",
          values = constants(effect),
          more = values["support_deadly_poison_poison_effect_+%_final"],
          hit = values["support_deadly_poison_hit_damage_+%_final"] do
        %{id: effect["id"], name: "Deadly Poison II", more: more, hit: hit}
      end

    %{
      id: row.id,
      name: row.name,
      weapon: weapon,
      requires: restrictions || [],
      parts: parts,
      supports: linked,
      level: if(viper, do: viper_values(primary, input.viper_level)),
      other_supports: length(row.supports) - length(linked)
    }
  end

  defp viper_values(_, nil), do: nil

  defp viper_values(primary, level) do
    key = to_string(level)
    stat = "viper_strike_on_first_hit_from_stealth_empower_the_next_X_melee_attacks_to_trigger_poison_nova"

    with %{} = set <- Enum.find(primary["stat_sets"], &(&1["id"] == primary["id"])),
         fields when is_list(fields) <- set["static"]["stats"],
         index when is_integer(index) <- Enum.find_index(fields, &(&1["id"] == stat)),
         rows when is_list(rows) <- set["per_level"][key]["stats"],
         %{"value" => attacks} when is_integer(attacks) <- Enum.at(rows, index),
         mana when is_integer(mana) <- primary["per_level"][key]["costs"]["Mana"] do
      %{level: level, base_mana: mana, empowered: attacks}
    else
      _ -> nil
    end
  end

  defp constants(%{"id" => id, "stat_sets" => sets}) do
    for %{"id" => ^id, "static" => %{"stats" => stats}} <- sets,
        is_list(stats),
        %{"id" => key, "type" => type, "value" => value} <- stats,
        type in ~w(constant implicit) and is_integer(value),
        into: %{},
        do: {key, value}
  end

  defp constants(_), do: %{}

  defp interactions(totals, skills, dual) do
    lethal = totals[:lethal] == 1

    viper =
      Enum.any?(skills, &(&1.weapon == :matched and Enum.any?(&1.parts, fn p -> p.poison and not p.triggered end)))

    dual_bonus =
      dual and
        Enum.any?(skills, fn skill ->
          skill.weapon == :matched and Enum.any?(skill.parts, &(is_integer(&1.dual) and &1.dual > 0))
        end)

    penalty =
      Enum.find_value(skills, fn skill ->
        Enum.find_value(skill.parts, fn p ->
          if dual and skill.weapon == :matched and not p.triggered and p.separate and is_integer(p.dual_hit) and
               p.dual_hit < 0 do
            abs(p.dual_hit)
          end
        end)
      end)

    extra = Map.get(totals, :extra_poison, 0)

    [
      {is_integer(penalty),
       "Each dagger hits separately on Viper Strike’s initial stab, with #{penalty}% less damage."},
      {totals[:hand_wraps] == 1, "Way of the Stonefist changes glove modifiers. Original glove bonuses are excluded."},
      {totals[:no_spirit] == 1, "Embrace the Night sets Spirit to zero. Nightguard is not calculated."},
      {totals[:no_spirit] != 1 and totals[:no_item_spirit] == 1,
       "Lead me through Grace excludes Spirit on equipment. Spirit from body armour defences is unverified."},
      {totals[:no_spirit] != 1 and totals[:lord_of_wilds] == 1, "Lord of the Wilds halves Spirit."},
      {lethal, "Lethal Venom blocks another ordinary poison until the current one expires."},
      {lethal and extra > 0, "Extra ordinary poison capacity is blocked. Any reductions to magnitude still apply."},
      {lethal and dual_bonus,
       "Dual wielding adds capacity to Viper Strike, but Lethal Venom still prevents a second ordinary poison."},
      {not lethal and dual_bonus, "Dual wielding adds poison capacity to Viper Strike’s initial hit."},
      {is_map_key(totals, :opening), "The bonus against unpoisoned targets applies only while no poison is present."},
      {lethal and Map.get(totals, :duration, 0) > 0,
       "Longer ordinary poisons delay the chance to reapply as Necrotic Poison."},
      {viper and Map.get(totals, :poison_chance, 0) > 0,
       "Viper Strike already poisons on hit. Extra chance cannot improve that guarantee."},
      {totals[:all_hit_damage] == 1,
       "Plaguefinger lets all hit damage contribute to poison magnitude. You cannot inflict elemental ailments."},
      {is_map_key(totals, :necrotic_weapon),
       "Poisons from Splinter of Lorrata are Necrotic. The spear prevents elemental damage."},
      {totals[:distinct_companions] == 1,
       "Sylvan’s Effigy allows one companion of each type. Spirit and skill costs still apply."},
      {is_map_key(totals, :two_companions) and not is_map_key(totals, :distinct_companions),
       "Two different companion types are allowed. Check reservation costs before dropping a source."}
    ]
    |> Enum.flat_map(fn {enabled, message} -> if enabled, do: [message], else: [] end)
    |> Enum.concat(Rules.warnings(Rules.blockers(totals)))
  end
end
