defmodule Yap.Calculations.Interactions.Context do
  @moduledoc """
  Facts for a single encounter. Only sockets in use and verified providers
  on this set may supply events. Socket-count effects have a separate input.
  """

  alias Yap.Calculations.{Grants, Passives, Progression, Requirements, Rules, SkillRole, Squire}
  alias Yap.Calculations.Mechanics.{CombatStats, Knowledge, SkillHit, SmallPassives, SupportStats, Values}
  alias Yap.Calculations.Mechanics.Checks, as: Evidence
  alias Yap.Calculations.Synergies.{Checks, Links}

  def build(input, report, rows, gems, opts) do
    level = input.equipment.level

    %{active: active, provisional: uncertain, verified_totals: totals} =
      Requirements.assess(input, report.requirements.passives)

    items = Map.drop(active, uncertain)
    held_passive = Passives.withheld?(input.passives)

    sockets =
      for row <- rows, id <- [row["id"] | row["supports"]], gem = gems[id], do: gem

    skills =
      for {row, checked} <- Enum.zip(input.skills, report.skills),
          [%{"id" => id, "is_support" => false} = main | _] = effects <- [input.scaling[row.id]["effects"]],
          Evidence.socket_primary?(row.id, id),
          into: %{} do
        key = Path.basename(row.id)
        minimum = row.minimum
        checked = Checks.linked_skill(input, row, checked)

        providers =
          for key <- row.supports, [%{"is_support" => true} | _] = parts <- [input.scaling[key]["effects"]], do: parts

        links = Enum.map(providers, &hd/1)

        # Only the support itself can supply a related trigger. A gem
        # on the very same row is a different provider.
        supports = Map.new(providers, fn [main | _] = parts -> {main["id"], parts} end)

        reason =
          cond do
            length(providers) != length(row.supports) -> "A linked support needs review."
            held_passive -> "An allocated passive needs review. Verify skill costs and activation on this patch."
            is_integer(minimum) and minimum > level -> "Requires level #{minimum}."
            checked.weapon not in [:unrestricted, :matched] -> "Check the equipped weapon on this set."
            true -> SkillRole.prerequisite(checked.stats)
          end

        {id,
         %{
           key: key,
           main: main,
           name: row.name,
           rank: Progression.rank(level) + SupportStats.levels(links) + melee_ranks(main, items),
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
    providers =
      for grant <- input.granted_skills ++ equipment_grants,
          [primary | _] = effects <- [input.scaling[grant]["effects"]],
          Knowledge.grant(grant, input.scaling[grant]),
          {allowed, _} = Requirements.checked_weapon(primary["active_skill"], active, items, input.weapon_set, totals),
          allowed in [:matched, :unrestricted],
          into: %{},
          do: {primary["id"], effects}

    sources = for {_, effects} <- providers, part <- effects, into: %{}, do: {part["id"], part}

    # Socket costs include passive grants. Equipment can add companions only
    # after checking the active set, attributes and provider's weapon.
    cost = Links.cost(rows, gems, input, totals)
    granted = sources |> Map.values() |> Grants.companion_effects() |> Enum.sort()

    amplified = SmallPassives.active?(input)

    stats =
      for {_, entry} <- input.passives,
          %{source: %{"stats" => raw}} = passive when is_map(raw) <- [entry, entry.choice],
          {key, amount} when is_integer(amount) <- raw,
          amount = SmallPassives.combat_stat(passive, amplified, key, amount),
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
      viper_rank: skills["ViperStrikePlayer"][:checked][:level][:level] || input.viper_level,
      skills: skills,
      attributes: Rules.attributes(input.attributes, totals),
      sources: sources,
      providers: providers,
      sockets: sockets,
      totals: totals,
      items: items,
      stats: stats,
      cost: %{cost | companions: Enum.uniq(cost.companions ++ granted)},
      squire: squire(input, gems, Keyword.get(opts, :squire)),
      report: report
    }
  end

  # A blank Tidebreaker roll is tested at the higher (+3) melee cost.
  # Do not use the assumed value to claim a damage improvement.
  defp melee_ranks(main, items) do
    if "Melee" in (main["active_skill"]["types"] || []) do
      Enum.sum_by(items, fn {_, item} ->
        if :anchor_on_stun in item.flags, do: Map.get(item.values, :melee_ranks, 3), else: 0
      end)
    else
      0
    end
  end

  # Character generation places its chosen attack first. Preserve that
  # order for existing builds too, regardless of the effect IDs.
  def ordered_skills(ctx, preferred \\ nil) do
    keys = for row <- ctx.rows, do: row["id"]
    by_key = Map.new(ctx.skills, fn {_, row} -> {row.key, row} end)
    for key <- Enum.uniq([preferred | keys]), row = by_key[key], do: row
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

  def stat(ctx, field) when is_atom(field), do: CombatStats.amount(field, Map.get(ctx.stats, CombatStats.key(field), 0))
  def stat(ctx, name), do: Map.get(ctx.stats, name, 0)
  def has?(ctx, id), do: Map.get(ctx.totals, id, 0) > 0

  def reserves_spirit?(ctx), do: ctx.cost.base > 0 or ctx.cost.unknown != []

  def set_name(ctx), do: %{"1" => "Set I", "2" => "Set II", "3" => "Set III"}[ctx.input.weapon_set]

  def skeleton_buff?(ctx, row) do
    "CreatesSkeletonMinion" in (row[:main]["active_skill"]["types"] || []) and stat(ctx, :skeleton_buffs) == 1
  end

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

  # A provisional weapon cannot supply a missing hit type. A provisional
  # conversion or restriction can still remove one, so check both states.
  def fitted_hits(ctx, row) do
    input = ctx.input
    active = put_in(input.equipment.items, ctx.items)

    for totals <- Enum.uniq([ctx.totals, ctx.report.totals]) do
      {totals, SkillHit.fitted_effects(active, row.effects, row.checked.stats, totals)}
    end
  end

  def damaging?(ctx, row), do: Enum.all?(fitted_hits(ctx, row), fn {_, types} -> types != [] end)

  def source(ctx, id), do: ctx.sources[id]
  def source(ctx, provider, id), do: Enum.find(ctx.providers[provider] || [], &(&1["id"] == id))
  def linked(row, id), do: List.first(row.supports[id] || [])

  # Only the primary support effect modifies the linked skill. Secondary
  # effects such as Doom Blast have their own costs and timing.
  def support(nil, _), do: 0
  def support(row, field) when is_atom(field), do: support(row, SupportStats.key(field))
  def support(row, key), do: Enum.sum_by(row.links, &(value(&1, key) || 0))

  def multiplier(row, stat), do: max(0, 100 + support(row, stat)) / 100

  def duration(ctx, row, type) do
    added =
      case type do
        :totem_duration -> support(row, :totem_duration)
        field when field in [:jagged_ground_duration, :ground_duration] -> support(row, :ground_duration)
        _ -> 0
      end

    specific = if type in [:skill_duration, :ground_duration], do: 0, else: stat(ctx, type)
    increased = max(0, 100 + stat(ctx, :skill_duration) + specific + added)

    increased / 100 *
      multiplier(row, :longer) *
      multiplier(row, :shorter) *
      multiplier(row, :limit_duration) *
      multiplier(row, :agony_duration) *
      multiplier(row, "support_swift_affliction_skill_effect_and_damaging_ailment_duration_+%_final")
  end

  def glory_cost(row), do: round(100 * multiplier(row, :glory_cost))

  def glory_bonus(ctx) do
    armour = if ctx.items["body"], do: stat(ctx, :armour_glory_generation), else: 0
    stat(ctx, :glory_generation) + armour
  end

  def kill_glory(ctx, row) do
    stat(ctx, :glory_per_kill) + support(row, "gain_X_glory_when_an_enemy_is_killed")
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

  defdelegate constant?(effect, key, expected), to: Values
  defdelegate value(effect, key, rank \\ nil), to: Values
  def mana(effect, rank), do: Values.single_cost(effect, rank)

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
