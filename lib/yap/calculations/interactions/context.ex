defmodule Yap.Calculations.Interactions.Context do
  @moduledoc """
  Facts for a single encounter. Only sockets in use and verified providers
  on this set may supply events. Socket-count effects have a separate input.
  """

  alias Yap.Calculations.{Grants, Progression, Requirements, Rules, SkillRole, Squire}
  alias Yap.Calculations.Synergies.{Checks, Links}

  def build(input, report, rows, gems, opts) do
    level = input.equipment.level

    %{active: active, provisional: uncertain, verified_totals: totals} =
      Requirements.assess(input, report.requirements.passives)

    items = Map.drop(active, uncertain)

    sockets =
      for row <- rows, id <- [row["id"] | row["supports"]], gem = gems[id], do: gem

    skills =
      for {row, checked} <- Enum.zip(input.skills, report.skills),
          [%{"id" => id} = main | _] = effects <- [input.scaling[row.id]["effects"]],
          into: %{} do
        key = Path.basename(row.id)
        minimum = row.minimum
        checked = Checks.linked_skill(input, row, checked)

        links = for key <- row.supports, [link | _] <- [input.scaling[key]["effects"]], do: link

        supports =
          for key <- row.supports, effect <- input.scaling[key]["effects"] || [], into: %{}, do: {effect["id"], effect}

        reason =
          cond do
            is_integer(minimum) and minimum > level -> "Requires level #{minimum}."
            checked.weapon not in [:unrestricted, :matched] -> "Check the equipped weapon on this set."
            true -> SkillRole.prerequisite(checked.stats)
          end

        {id,
         %{
           key: key,
           main: main,
           name: row.name,
           rank: Progression.rank(level) + levels(links),
           checked: checked,
           effects: effects,
           links: links,
           supports: supports,
           reason: reason
         }}
      end

    equipment_grants =
      for {_, %{unique: true, reviewed: true} = item} <- items, grant <- item.grants, do: grant

    # A triggered secondary effect inherits its provider's weapon requirement.
    # Check before indexing the effects, including item skills with no socket.
    sources =
      for grant <- input.granted_skills ++ equipment_grants,
          [primary | _] = effects <- [input.scaling[grant]["effects"]],
          {allowed, _} = Requirements.checked_weapon(primary["active_skill"], active, items, input.weapon_set, totals),
          allowed in [:matched, :unrestricted],
          effect <- effects,
          into: %{},
          do: {effect["id"], effect}

    # Socket costs include passive grants. Equipment can add companions only
    # after checking the active set, attributes and provider's weapon.
    cost = Links.cost(rows, gems, input)
    granted = sources |> Map.values() |> Grants.companion_effects() |> Enum.sort()

    stats =
      for {_, entry} <- input.passives,
          %{source: %{"stats" => raw}} when is_map(raw) <- [entry, entry.choice],
          {key, amount} when is_integer(amount) <- raw,
          reduce: %{} do
        acc -> Map.update(acc, key, amount, &(&1 + amount))
      end

    %{
      level: level,
      input: input,
      rows: rows,
      gems: gems,
      rank: Progression.rank(level),
      scenario: Keyword.get(opts, :scenario, :packs),
      patch: input.gear["patch"],
      viper_rank: input.viper_level,
      skills: skills,
      attributes: Rules.attributes(input.attributes, totals),
      sources: sources,
      sockets: sockets,
      totals: totals,
      items: items,
      stats: stats,
      cost: %{cost | companions: Enum.uniq(cost.companions ++ granted)},
      squire: squire(input, gems, Keyword.get(opts, :squire)),
      report: report
    }
  end

  # Character generation places its chosen attack first. Preserve that
  # order for existing builds too, regardless of the effect IDs.
  def ordered_skills(ctx, preferred \\ nil) do
    keys = for row <- ctx.rows, do: row["id"]
    by_key = Map.new(ctx.skills, fn {_, row} -> {row.key, row} end)
    for key <- Enum.uniq([preferred | keys]), row = by_key[key], do: row
  end

  @level_bonuses ~w(supported_active_skill_gem_level_+ supported_physical_skill_gem_level_+
    supported_lightning_skill_gem_level_+ supported_fire_skill_gem_level_+ supported_cold_skill_gem_level_+
    supported_chaos_skill_gem_level_+ supported_minion_skill_gem_level_+)

  defp levels(links) do
    keys =
      case length(links) do
        1 -> ["supported_active_skill_gem_level_+_if_no_other_supports" | @level_bonuses]
        2 -> ["supported_active_skill_gem_level_+_if_one_other_support" | @level_bonuses]
        3 -> ["supported_active_skill_gem_level_+_if_two_other_supports" | @level_bonuses]
        _ -> @level_bonuses
      end

    Enum.sum_by(keys, &support(%{links: links}, &1))
  end

  defp squire(_, _, nil), do: nil

  defp squire(input, gems, selection) do
    with true <- Squire.valid?(selection),
         %{} <- gems[selection],
         id when is_binary(id) <-
           Enum.find(
             input.granted_skills,
             &match?([%{"id" => "SquireCompanionPlayer"} | _], input.scaling[&1]["effects"])
           ) do
      draft = %{level: input.equipment.level, squire_skill: selection, gem_revision: input.scaling_revision}
      Squire.target(%{draft: draft, gems: gems}, %{id: id})
    else
      _ -> nil
    end
  end

  def stat(ctx, name), do: Map.get(ctx.stats, name, 0)
  def has?(ctx, id), do: Map.get(ctx.totals, id, 0) > 0

  # Include effects that could come online if a blank attribute roll
  # satisfies an item requirement. Do not apply those bonuses to totals.
  def conditional_stat?(ctx, key) do
    Enum.any?(get_in(ctx.report, [:coverage, :conditional]) || [], fn slot ->
      item = ctx.input.equipment.items[slot]
      passives = ctx.report.requirements.passives
      values = Rules.item(item, passives)

      Map.get(values, key, 0) != 0 or
        (item.unique and item.reviewed and
           Enum.any?(item.bonuses, fn {stat, _, _} ->
             applies = stat == key or (stat == :elemental_resistances and key in [:fire, :cold, :lightning])
             applies and not Map.has_key?(item.values, stat) and Rules.applies?(item, stat, passives)
           end))
    end)
  end

  def skill(ctx, id), do: get_in(ctx, [:skills, id, :main])
  def source(ctx, id), do: ctx.sources[id]
  def linked(row, id), do: get_in(row, [:supports, id])

  # Only the primary support effect modifies the linked skill. Secondary
  # effects such as Doom Blast have their own costs and timing.
  def support(nil, _), do: 0
  def support(row, key), do: Enum.sum_by(row.links, &(value(&1, key) || 0))

  def multiplier(row, stat), do: max(0, 100 + support(row, stat)) / 100

  def duration(ctx, row, type) do
    increased = max(0, 100 + stat(ctx, "skill_effect_duration_+%") + stat(ctx, type))

    increased / 100 *
      multiplier(row, "support_more_duration_skill_effect_duration_+%_final") *
      multiplier(row, "support_reduced_duration_skill_effect_duration_+%_final") *
      multiplier(row, "support_limit_skill_effect_duration_+%_final") *
      multiplier(row, "support_swift_affliction_skill_effect_and_damaging_ailment_duration_+%_final")
  end

  def glory_cost(row), do: round(100 * multiplier(row, "support_glory_required_+%_final"))

  def glory_bonus(ctx) do
    armour = if ctx.items["body"], do: stat(ctx, "body_armour_grants_glory_generation_+%"), else: 0
    stat(ctx, "glory_generation_+%") + armour
  end

  def kill_glory(ctx, row) do
    stat(ctx, "gain_X_glory_when_an_enemy_is_killed") + support(row, "gain_X_glory_when_an_enemy_is_killed")
  end

  def reserved?(ctx, id) do
    case ctx.skills[id] do
      %{name: name, reason: nil} -> not has?(ctx, :no_spirit) or name in ctx.cost.life
      _ -> false
    end
  end

  def unique?(ctx, name) do
    Enum.any?(ctx.items, fn
      {_, %{unique: true, reviewed: true, name: ^name}} -> true
      _ -> false
    end)
  end

  def constant?(effect, key, expected), do: value(effect, key) == expected

  # Stats in the rank array are positional. Never borrow another effect's
  # stat set or read an adjacent level when a value is missing.
  def value(effect, key, rank \\ nil)

  def value(%{"stat_sets" => sets, "id" => id}, key, rank) when is_list(sets) do
    with %{} = set <- Enum.find(sets, &(&1["id"] == id)),
         stats when is_list(stats) <- set["static"]["stats"],
         index when is_integer(index) <- Enum.find_index(stats, &(&1["id"] == key)) do
      case Enum.at(stats, index) do
        %{"type" => type, "value" => n} when type in ["constant", "implicit"] and is_integer(n) ->
          n

        %{"type" => "additional", "value" => n} when is_integer(n) ->
          # Some banners export a fixed value in the shared stat table.
          # Treat it as fixed only if no rank supplies an override.
          if Enum.all?(set["per_level"] || %{}, fn {_, row} ->
               is_nil((Enum.at(row["stats"] || [], index) || %{})["value"])
             end),
             do: n

        %{"type" => type} when type in ["additional", "float"] and is_integer(rank) ->
          rows = set["per_level"][to_string(rank)]["stats"] || []
          (Enum.at(rows, index) || %{})["value"]

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  def value(_, _, _), do: nil

  def mana(effect, rank), do: effect["per_level"][to_string(rank)]["costs"]["Mana"]

  def field(key, label, default, min..max//1), do: %{key: key, label: label, default: default, min: min, max: max}

  def result(key, title, summary, lines, facts) do
    %{key: key, title: title, summary: summary, lines: Enum.reject(lines, &is_nil/1), facts: facts}
  end

  def unavailable(key, title, reason) do
    result(key, title, reason, [], %{status: :unavailable})
  end

  def number(n) when is_float(n) do
    value = Float.round(n, 2)
    if round(value) == value, do: to_string(round(value)), else: to_string(value)
  end

  def number(n), do: to_string(n)
end
