defmodule Yap.Calculations.Report do
  @moduledoc """
  Known contributions and dependencies for one weapon set. No DPS, effective
  life, crafting validity or unconditional uptime is inferred from this report.
  """
  alias Yap.Calculations.Mechanics.{Conversion, Quivers, Support, SupportStats, Values}
  alias Yap.Calculations.{Character, Passives, Requirements, Rules, SkillRole, Viper}

  def toxicity_effect, do: "Overwhelming Toxicity doubles your poison limit. Poisons have 50% less duration."

  def evaluate(input), do: evaluate(input, Rules.passives(input))

  # Item comparisons all start on this exact allocation. Capture only
  # its passive facts and reevaluate the equipment dependencies each time.
  def equipment_evaluator(input) do
    passives = Rules.passives(input)
    fn equipment -> evaluate(%{input | equipment: equipment}, passives) end
  end

  defp evaluate(input, {passives, partial, evidence}) do
    assessment =
      %{totals: totals, active: active, issues: blocked, provisional: provisional, verified_totals: reliable} =
      Requirements.assess(input, passives)

    totals = spirit(totals)
    verified = Map.drop(active, provisional)

    flags = for {flag, _} <- totals, Rules.restriction?(flag), do: flag
    {confirmed, uncertain_flags} = Enum.split_with(flags, &is_map_key(reliable, &1))

    item_limits =
      passives |> Map.merge(Map.take(reliable, [:no_spirit])) |> Map.merge(Map.take(totals, [:quiver_effect]))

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
          Rules.evidence(acc, source, Rules.item(item, item_limits))
      end

    gaps = item_gaps(active, provisional, item_limits) |> scaling_gaps(active, input.weapon_set)
    limits = restrictions(reliable, totals)

    poison = poison_status(limits, input)
    metrics = metrics(totals, effects, gaps, limits)
    ratings = Character.estimates(input, assessment, gaps)
    viper = viper_estimate(skills, input.weapon_set, active, verified, totals, reliable, poison)
    shortfalls = Requirements.shortfalls(input, assessment)
    {conditional, fields, alternatives} = Requirements.possible_unlocks(input, passives, active, shortfalls)
    {ratings, viper, dependencies} = dependent_estimates(input, passives, ratings, viper, fields, alternatives)

    {viper, dependencies} = missing_gain(viper, dependencies, active, limits.blocked)

    %{
      rules: Rules.version(),
      revisions: %{
        tree: Map.get(input, :tree_revision),
        gear: Map.get(input, :gear_revision),
        gems: Map.get(input, :gem_revision),
        scaling: Map.get(input, :scaling_revision)
      },
      ratings: ratings,
      companion_damage: companion_damage(input, main, reliable, evidence),
      quiver_damage: quiver_damage(active["off" <> input.weapon_set], off, totals, metrics),
      viper: viper,
      set: input.weapon_set,
      attributes: Rules.attributes(input.attributes, totals),
      totals: totals,
      effects: effects,
      metrics: metrics,
      blocked: blocked,
      hand_conflict: Requirements.hand_conflict(input.equipment.items, input.weapon_set, totals),
      confirmed_restrictions: confirmed,
      blockers: limits.blocked,
      goal_warnings: goal_warnings(limits),
      requirements: Requirements.snapshot(input, passives),
      shortfalls: shortfalls,
      skills: skills,
      interactions:
        interactions(reliable, skills, dual, passives, poison == :available) ++
          grants(verified, input.scaling) ++ possible_restrictions(uncertain_flags),
      coverage: %{
        passives: partial |> Enum.uniq() |> Enum.sort(),
        items: gaps,
        conditional: conditional,
        dependencies: dependencies,
        grants: length(input.granted_skills) + Enum.sum_by(verified, fn {_, item} -> length(item.grants) end),
        missing: for({:skill, id} <- input.unresolved, do: id)
      },
      poison: %{
        status: poison,
        dual_daggers: dual,
        uncertain_dual:
          not dual and match?(%{type: "Dagger"}, active["main" <> input.weapon_set]) and
            match?(%{type: "Dagger"}, active["off" <> input.weapon_set]),
        extra: extra,
        blocked_extra: if(lethal, do: extra, else: 0),
        opening_bonus: Map.get(totals, :poison, 0) + Map.get(totals, :opening, 0),
        repeat_bonus: Map.get(totals, :poison, 0),
        repeat_blocked: lethal
      }
    }
  end

  defp quiver_damage(%{type: "Quiver", quiver: %{} = base} = item, verified, totals, metrics) do
    status =
      cond do
        is_nil(verified) or metrics[:quiver_effect][:status] == :provisional -> :provisional
        metrics[:quiver_effect][:status] in [:partial, :unknown] -> :partial
        true -> :known
      end

    %{added: Quivers.added(item, totals), required: Map.keys(base.damage || %{}), status: status}
  end

  defp quiver_damage(_, _, _, _), do: nil

  defp companion_damage(input, %{weapon: true} = main, %{companion_weapon_damage: _} = totals, evidence) do
    if Yap.Calculations.Mechanics.Release.weapon?(input.gear, main.id) and not Passives.withheld?(input.passives) do
      with %{} = result <- Yap.Calculations.CompanionDamage.measured(main, totals) do
        providers = for %{stat: :companion_weapon_damage, source: source} <- evidence, uniq: true, do: source.name
        Map.put(result, :providers, providers)
      end
    end
  end

  defp companion_damage(_, _, _, _), do: nil

  # A blank gained-damage roll can affect the damage of either hand.
  # Embitter redirects gains to cold, which ordinary poison cannot use.
  defp missing_gain(%{status: :calculated} = viper, dependencies, items, blocked) do
    fields =
      for {slot, item} <- items,
          {:extra_chaos, label, _} <- item.bonuses,
          not is_map_key(item.values, :extra_chaos),
          do: {slot, label}

    eligible =
      if viper.gain_as_cold == 1 do
        viper.all_damage and not Map.has_key?(blocked, :cold_damage)
      else
        not Map.has_key?(blocked, :extra_chaos)
      end

    if fields != [] and eligible do
      missing = Enum.uniq([:hands | Map.get(viper, :missing_inputs, [])])

      deps =
        Enum.reduce([:viper_opening, :viper_limit], dependencies, fn key, acc ->
          Map.update(acc, key, fields, &(fields ++ &1))
        end)

      {Map.put(viper, :missing_inputs, missing), deps}
    else
      {viper, dependencies}
    end
  end

  defp missing_gain(viper, dependencies, _, _), do: {viper, dependencies}

  # Only mark estimates that can change when a blocked item comes online.
  # Blanks on a different stat need not prevent a measured improvement.
  defp dependent_estimates(_, _, ratings, viper, _, []), do: {ratings, viper, %{}}
  defp dependent_estimates(_, _, nil, viper, _, _), do: {nil, viper, %{}}

  defp dependent_estimates(input, passives, ratings, viper, fields, alternatives) do
    changed =
      for possible <- alternatives,
          missing = item_gaps(possible.active, possible.provisional, passives),
          upper = Character.estimates(input, possible, missing),
          {key, :known} <- ratings.status,
          upper.status[key] != :known or upper[key] != ratings[key],
          uniq: true,
          do: key

    status = Map.merge(ratings.status, Map.new(changed, &{&1, :partial}))
    {viper, poison} = dependent_poison(input, viper, alternatives)
    {%{ratings | status: status}, viper, Map.new(changed ++ poison, &{&1, fields})}
  end

  defp dependent_poison(input, %{status: :calculated} = viper, alternatives) do
    parts =
      for possible <- alternatives,
          upper = viper_estimate(input, possible),
          key <- [:hands, :limit, :burst_limit, :duration],
          upper[key] != viper[key] or key in (upper[:uncertain] || []),
          uniq: true,
          do: key

    goals =
      cond do
        :hands in parts -> [:viper_opening, :viper_limit]
        :limit in parts -> [:viper_limit]
        true -> []
      end

    {Map.put(viper, :missing_inputs, parts), goals}
  end

  defp dependent_poison(_, viper, _), do: {viper, []}

  # Use the same skill rows, support constants and weapon checks when
  # estimating branches. Actual eligibility is checked on the fitted tree.
  def viper_model(input, items, totals) do
    case Enum.find(input.skills, &Viper.skill?/1) do
      nil ->
        {:error, :skill}

      row ->
        details = skill(row, input, items, totals, items)
        Viper.prepare(details, items, input.weapon_set, passive_status(input))
    end
  end

  # A travel choice can verify a dagger or change which hand is active.
  # Reuse the fitted loadout without rebuilding the entire report.
  def viper_estimate(input, assessment) do
    active = assessment.active
    verified = Map.drop(active, assessment.provisional)
    totals = spirit(assessment.totals)
    reliable = assessment.verified_totals
    status = reliable |> restrictions(totals) |> poison_status(input)

    skills =
      for row <- input.skills, Viper.skill?(row), do: skill(row, input, active, totals, verified)

    viper_estimate(skills, input.weapon_set, active, verified, totals, reliable, status)
  end

  defp poison_status(limits, input) do
    cond do
      is_map_key(limits.blocked, :poison) -> :blocked
      is_map_key(limits.possible, :poison) -> :provisional
      true -> passive_status(input)
    end
  end

  # A changed passive can remove a damage type or prevent poison.
  # Ignoring its positive bonuses alone would allow an impossible hit.
  defp passive_status(input) do
    if Passives.withheld?(input.passives), do: :provisional, else: :available
  end

  defp viper_estimate(skills, set, active, verified, totals, reliable, status) do
    off = "off" <> set
    uncertain = match?(%{type: "Dagger"}, active[off]) and not is_map_key(verified, off)
    status = if uncertain and status == :available, do: :provisional, else: status

    case Viper.calculate(skills, active, set, totals, status) do
      %{status: :calculated} = result ->
        confirmed = if totals == reliable, do: result, else: Viper.calculate(skills, verified, set, reliable, status)
        uncertain = for key <- [:hands, :limit, :burst_limit, :duration], result[key] != confirmed[key], do: key
        Map.merge(result, %{provisional: uncertain != [], uncertain: uncertain})

      result ->
        result
    end
  end

  def warnings_at_level(%Requirements{} = check, level) when level in 1..100 do
    input = put_in(check.equipment.level, level)
    result = Requirements.assess(input, input.passives)
    goal_warnings(restrictions(result.verified_totals, result.totals))
  end

  # A provisional conversion can make a goal worth exploring, but it
  # cannot establish that the character will actually get the benefit.
  defp goal_warnings(limits) do
    warnings =
      for key <- Map.keys(limits.possible), not is_map_key(limits.blocked, key), into: limits.blocked do
        {key, [provisional_warning(key)]}
      end

    case limits.ignite do
      nil -> warnings
      :conditional -> ignite_warning(warnings, "Only Ignites inflicted with fire spells can deal damage.")
      :provisional -> ignite_warning(warnings, provisional_warning(:ignite))
    end
  end

  defp ignite_warning(warnings, message) do
    warnings |> Map.put_new(:ignite, [message]) |> Map.put_new(:ignite_duration, [message])
  end

  defp provisional_warning(key) when key in [:ignite, :ignite_duration],
    do: "Ignite damage depends on unverified equipment."

  defp provisional_warning(key) when key in [:bleed, :bleed_duration],
    do: "Bleeding damage depends on unverified equipment."

  defp provisional_warning(_), do: "Unverified equipment may prevent some of these bonuses."

  # A conversion can remove a restriction while another provisional
  # item restores it. Check both extremes with and without the uncertain
  # conversions. They affect different ailments, so four checks suffice.
  defp restrictions(reliable, totals) do
    conversions = totals |> Map.take([:chaos_ignite, :fire_bleed]) |> Map.drop(Map.keys(reliable))

    scenarios =
      if conversions == %{} do
        [reliable, totals]
      else
        [reliable, totals, Map.merge(reliable, conversions), Map.drop(totals, Map.keys(conversions))]
      end

    blockers = Enum.map(scenarios, &Rules.blockers/1)
    common = Enum.reduce(blockers, fn other, confirmed -> Map.take(confirmed, Map.keys(other)) end)
    possible = Enum.reduce(blockers, &Map.merge/2)

    ignite =
      case Enum.uniq(Enum.map(scenarios, &spell_ignite_only?/1)) do
        [true] -> :conditional
        [false] -> nil
        _ -> :provisional
      end

    %{blocked: common, possible: possible, ignite: ignite}
  end

  defp spell_ignite_only?(stats) do
    is_map_key(stats, :no_elemental_damage) and is_map_key(stats, :fire_spell_chaos) and
      not is_map_key(stats, :chaos_ignite)
  end

  @doc "Spirit supplied by active, verified sources, before skill reservations."
  def known_spirit(totals), do: Map.get(spirit(totals), :spirit, 0)

  defp spirit(%{no_spirit: n} = totals) when n > 0 do
    totals |> Map.delete(:spirit_percent) |> Map.put(:spirit, 0)
  end

  defp spirit(%{spirit: flat} = totals) do
    factor = 100 + Map.get(totals, :spirit_percent, 0)
    divisor = if totals[:lord_of_wilds] == 1, do: 200, else: 100
    %{totals | spirit: div(flat * factor, divisor)}
  end

  defp spirit(totals), do: totals

  def provisional?(report, flag), do: report.metrics[flag][:status] == :provisional

  def unverified_slots(report) do
    for({slot, %{unknown_requirements: true, transformed: false}} <- report.coverage.items, do: slot)
    |> Enum.sort()
  end

  def incomplete?(%{coverage: coverage, skills: skills} = report) do
    (not is_nil(report[:viper]) and
       (report.viper.status != :calculated or is_nil(report.viper.burst_limit))) or
      coverage.passives != [] or coverage.missing != [] or coverage.grants > 0 or
      Enum.any?(skills, &(&1.other_supports > 0 or &1.weapon == :unknown)) or
      Enum.any?(coverage.items, fn {_, gap} ->
        gap.unknown_requirements or gap.missing != [] or gap.ratings != [] or gap.outside != [] or
          (gap.unique and not gap.reviewed)
      end)
  end

  # A value is the sum of known contributions, not a projected character
  # total. Track missing rolls per stat, including those with no known value.
  defp metrics(totals, effects, gaps, limits) do
    missing = for {slot, gap} <- gaps, key <- gap.unknown, do: {key, slot}
    sources = Enum.group_by(effects, & &1.stat)

    for key <- Enum.uniq(Map.keys(totals) ++ Enum.map(missing, &elem(&1, 0))), into: %{} do
      entries = sources_for(sources, key)
      unknown = for {^key, slot} <- missing, do: slot

      status =
        cond do
          not is_map_key(totals, key) ->
            :unknown

          key == :evasion and totals[:evasion_to_armour] == 1 ->
            :converted

          is_map_key(limits.blocked, key) ->
            :blocked

          key in [:extra_poison, :double_poison] and totals[:lethal] == 1 ->
            :blocked

          is_map_key(limits.possible, key) or Enum.any?(entries, &uncertain?(&1, gaps)) ->
            :provisional

          unknown != [] ->
            :partial

          key in [:ignite, :ignite_duration] and not is_nil(limits.ignite) ->
            limits.ignite

          Enum.any?(entries, &(&1.condition != :always)) ->
            :conditional

          true ->
            :verified
        end

      {key, %{value: totals[key], status: status, sources: entries, unknown: unknown}}
    end
  end

  defp uncertain?(%{source: %{type: :item, key: slot}, stat: stat}, gaps) do
    gap = gaps[slot]
    gap.unknown_requirements or stat in gap.unverified_rolls
  end

  defp uncertain?(_, _), do: false

  # Carry the exact grant from a checked item into the per-set change list.
  # Its presence says nothing about the skill's level, cost or uptime.
  defp grants(verified, scaling) do
    for {_, item} <- Enum.sort(verified),
        grant <- grant_names(item, scaling),
        do: "#{item.name} grants #{grant}."
  end

  defp grant_names(%{unique: true, reviewed: true} = item, _) do
    for "Grants Skill: " <> grant <- item.effects, do: grant
  end

  defp grant_names(item, scaling) do
    for id <- item.grants, do: Yap.Gems.Scaling.skill_name(scaling[id]) || "an item skill"
  end

  defp possible_restrictions(flags) do
    flags
    |> Enum.sort()
    |> Enum.map(fn
      :only_fire ->
        "An unverified item may grant Avatar of Fire and prevent poison damage."

      :no_elemental_damage ->
        "An unverified item may prevent elemental damage."

      :no_elemental_ailments ->
        "An unverified item may prevent elemental ailments."

      :no_spirit ->
        "An unverified item may set Spirit to zero."

      :chaos_ignite ->
        "An unverified item may make Ignite deal chaos damage."

      :fire_bleed ->
        "Blistering Bond may make Bleeding deal fire damage. Its requirements are unverified."

      flag ->
        [reason] = Rules.warnings(Rules.blockers(%{flag => 1}))
        "Possible restriction from unverified equipment · " <> reason
    end)
  end

  defp sources_for(%{no_spirit: entries}, :spirit), do: entries

  defp sources_for(sources, :spirit) do
    Enum.flat_map([:spirit, :spirit_percent, :lord_of_wilds], &Map.get(sources, &1, []))
  end

  defp sources_for(sources, key), do: Map.get(sources, key, [])

  # A measured quiver still contributes its unscaled bonuses when the
  # multiplier on its bow is unknown. Mark each affected result partial.
  defp scaling_gaps(gaps, active, set) do
    main = "main" <> set
    off = "off" <> set

    with %{unknown: unknown} <- gaps[main],
         true <- :quiver_effect in unknown,
         %{type: "Quiver", values: values} <- active[off] do
      keys = for {key, amount} <- values, amount != 0, do: key
      {_, label, _} = List.keyfind(active[main].bonuses, :quiver_effect, 0)

      update_in(gaps[main], fn gap ->
        %{gap | unknown: Enum.uniq(gap.unknown ++ keys), measurements: gap.measurements ++ Enum.map(keys, &{&1, label})}
      end)
    else
      _ -> gaps
    end
  end

  defp item_gaps(active, provisional, passives) do
    for {slot, item} <- active, into: %{} do
      missing =
        for {key, label, _} <- item.bonuses,
            Rules.applies?(item, key, passives),
            not Map.has_key?(item.values, key),
            do: {key, label}

      {unknown, labels} = Enum.unzip(missing)

      unknown =
        Enum.flat_map(unknown, fn
          :elemental_resistances -> [:fire, :cold, :lightning]
          stat -> [stat]
        end)

      ratings =
        for {key, label, _} <- item.defences,
            Rules.applies?(item, key, passives),
            not Map.has_key?(item.values, key),
            do: {key, label}

      {slot,
       %{
         unknown_requirements: slot in provisional,
         # Requirements.assess/2 retains reviewed fixed effects on partial
         # profiles, but drops entered rolls when verifying equipment.
         unverified_rolls: if(item.unique and not item.reviewed, do: Map.keys(item.values), else: []),
         transformed: Rules.transformed?(slot, passives),
         missing: labels,
         measurements: missing ++ ratings,
         ratings: Keyword.values(ratings),
         unknown: unknown ++ Keyword.keys(ratings),
         outside: item.outside,
         unique: item.unique,
         reviewed: item.unique and item.reviewed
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

    {weapon, restrictions} =
      Requirements.checked_weapon(primary["active_skill"], active, verified, input.weapon_set, totals)

    {effects, primary, weapon, restrictions}
  end

  defp skill(row, input, active, totals, verified) do
    {effects, primary, weapon, restrictions} = check_weapon(row, input, active, totals, verified)
    providers = Enum.map(row.supports, fn key -> input.scaling[key]["effects"] || [] end)
    supports = Enum.concat(providers)
    # A withheld link can carry a damage restriction. Do not construct
    # parts for the skill as though that link had been unsocketed.
    viper =
      primary["id"] == "ViperStrikePlayer" and Character.supported?(input) and SkillRole.links_present?(input, row)

    no_chaos = prevents_chaos?(supports)

    rank =
      if viper and is_integer(input.viper_level) do
        input.viper_level + SupportStats.levels(for [main | _] <- providers, do: main)
      end

    parts =
      for effect <- effects, viper, effect["id"] in ~w(ViperStrikePlayer TriggeredViperStrikeNovaPlayer) do
        values = Values.constants(effect)

        %{
          id: effect["id"],
          name: effect["active_skill"]["display_name"],
          description: effect["active_skill"]["description"],
          triggered: effect != primary,
          multiplier: if(Conversion.weapon(effect) != :changed, do: Viper.damage_multiplier(effect, rank)),
          poison: values["global_poison_on_hit"] == 1,
          more: values["active_skill_poison_effect_+%_final"],
          separate: values["display_skill_hits_with_both_weapons_when_dual_wielding"] == 1,
          dual_hit: values["active_skill_damage_+%_final_while_dual_wielding"],
          dual: values["number_of_additional_poison_stacks_while_dual_wielding"]
        }
      end

    linked =
      for [effect] <- providers,
          viper,
          support = verified_support(effect),
          do: support

    separate = if viper, do: Enum.count(providers, &SupportStats.separate_from_hit?/1), else: 0

    %{
      id: row.id,
      name: row.name,
      weapon: weapon,
      no_chaos: no_chaos,
      requires: restrictions || [],
      parts: parts,
      supports: linked,
      requested_level: if(viper, do: input.viper_level),
      level: if(viper, do: viper_values(primary, rank)),
      other_supports: length(row.supports) - length(linked) - separate
    }
  end

  defp viper_values(_, nil), do: nil

  defp viper_values(primary, level) do
    stat = "viper_strike_on_first_hit_from_stealth_empower_the_next_X_melee_attacks_to_trigger_poison_nova"

    with attacks when is_integer(attacks) <- Values.value(primary, stat, level),
         mana when is_integer(mana) <- Values.single_cost(primary, level) do
      %{level: level, base_mana: mana, empowered: attacks}
    else
      _ -> nil
    end
  end

  # A secondary effect's damage restrictions (such as Plague Burst)
  # must not suppress the poison potential of the primary skill.
  def prevents_chaos?(supports) do
    Enum.any?(supports, fn effect ->
      effect["id"] == "SupportBrutalityPlayerThree" and Values.constants(effect)["base_deal_no_chaos_damage"] == 1
    end)
  end

  @doc false
  defdelegate verified_support(effect), to: Support, as: :attack

  defp interactions(totals, skills, dual, passives, poison?) do
    lethal = totals[:lethal] == 1

    viper =
      poison? and
        Enum.any?(skills, fn skill ->
          not skill.no_chaos and skill.weapon == :matched and
            Enum.any?(skill.parts, fn p -> p.poison and not p.triggered end)
        end)

    dual_bonus =
      poison? and dual and
        Enum.any?(skills, fn skill ->
          not skill.no_chaos and skill.weapon == :matched and
            Enum.any?(skill.parts, &(is_integer(&1.dual) and &1.dual > 0))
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
      {totals[:normal_body_only] == 1,
       "Smith’s Masterwork requires normal body armour. A base alone cannot confirm rarity."},
      {totals[:minion_amulet] == 1, "Necromantic Talisman transfers amulet bonuses to minions."},
      {is_map_key(totals, :chaos_ignite), "Blackflame makes Ignite deal chaos damage."},
      {is_map_key(totals, :fire_bleed), "Blistering Bond makes Bleeding deal fire damage."},
      {totals[:fire_spell_chaos] == 1, "Blackflame Covenant converts Ignite damage for fire spells only."},
      {passives[:no_spirit] == 1, "Embrace the Night sets Spirit to zero. Nightguard is not calculated."},
      {is_map_key(totals, :no_spirit) and passives[:no_spirit] != 1, "Kaom’s Heart sets Spirit to zero."},
      {not is_map_key(totals, :no_spirit) and totals[:no_item_spirit] == 1,
       "Lead me through Grace excludes Spirit on equipment. Spirit from body armour defences is unverified."},
      {not is_map_key(totals, :no_spirit) and totals[:lord_of_wilds] == 1, "Lord of the Wilds halves Spirit."},
      {lethal, "Lethal Venom blocks another ordinary poison until the current one expires."},
      {lethal and extra > 0, "Extra ordinary poison capacity is blocked. Any reductions to magnitude still apply."},
      {lethal and dual_bonus,
       "Dual wielding adds capacity to Viper Strike, but Lethal Venom still prevents a second ordinary poison."},
      {not lethal and dual_bonus, "Dual wielding adds poison capacity to Viper Strike’s initial hit."},
      {poison? and not lethal and totals[:double_poison] == 1, toxicity_effect()},
      {poison? and is_map_key(totals, :opening),
       "The bonus against unpoisoned targets applies only while no poison is present."},
      {poison? and lethal and Map.get(totals, :duration, 0) > 0,
       "Longer ordinary poisons delay the chance to reapply as Necrotic Poison."},
      {viper and Map.get(totals, :poison_chance, 0) > 0,
       "Viper Strike already poisons on hit. Extra chance cannot improve that guarantee."},
      {poison? and totals[:all_hit_damage] == 1,
       "Plaguefinger lets all hit damage contribute to poison magnitude. You cannot inflict elemental ailments."},
      {not poison? and totals[:all_hit_damage] == 1, "With Plaguefinger, you cannot inflict elemental ailments."},
      {poison? and is_map_key(totals, :necrotic_weapon), "Poisons from Splinter of Lorrata are Necrotic."},
      {totals[:distinct_companions] == 1,
       "Sylvan’s Effigy allows one companion of each type. Spirit and skill costs still apply."},
      {passives[:two_companions] == 1, "Trusted Kinship allows two different companion types."},
      {Map.get(totals, :two_companions, 0) > Map.get(passives, :two_companions, 0),
       "Yriel’s Fostering allows two different companion types."}
    ]
    |> Enum.flat_map(fn {enabled, message} -> if enabled, do: [message], else: [] end)
    |> Enum.concat(Rules.warnings(Rules.blockers(Map.drop(totals, [:no_elemental_ailments, :no_spirit]))))
  end
end
