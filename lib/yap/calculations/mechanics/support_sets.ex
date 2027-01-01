defmodule Yap.Calculations.Mechanics.SupportSets do
  @moduledoc """
  Choose a complete group for each host on the actual skill bar. Preserve
  required links. A new allowance starts a new search, so neither the
  previous socket count nor the order of hints commits an earlier pick.
  """
  alias Yap.Builds.Skills
  alias Yap.Calculations.Mechanics.{SkillHit, Starters, SupportPool}
  alias Yap.Calculations.Synergies.Evidence
  alias Yap.Gems.Scaling

  @defaults %{
    effects: %{},
    limit: 5,
    tier: 5,
    boss: false,
    trade: false,
    critical: false,
    exclude: [],
    prefer: %{},
    required: %{},
    elemental: false,
    all_hits: false,
    stacks: false
  }

  @charge_sources %{
    "SkillGemSiphoningStrike" => {"SkillGemTempestFlurry", []},
    "SkillGemCombatFrenzy" => {"SkillGemWhirlingSlash", ["SupportGemPin"]}
  }
  @spenders %{"SkillGemFallingThunder" => "SkillGemSiphoningStrike", "SkillGemExplosiveSpear" => "SkillGemCombatFrenzy"}

  # Exercise the actual group selector. Test each exact-count support,
  # earlier tiers, and a critical spell that cannot use Mana. A held
  # socket cannot supply either half of a recommendation.
  def options(tree, gems, scaling, skills, held) do
    active =
      for {id, gem} <- gems,
          gem["kind"] == "support",
          {:support, id} not in held,
          link = SupportPool.read(id, gem, scaling[gem["id"]]["effects"]),
          into: %{},
          do: {id, link}

    hosts =
      for {key, skill} <- skills,
          {:skill, key} not in held,
          skill.reason == :lead or skill.utility != nil,
          do: key

    summon = hosts |> Enum.filter(&Starters.summons_minion?(gems[&1])) |> Enum.min(fn -> nil end)
    opts = Map.merge(@defaults, %{active: active, trade: true})

    trials = [
      opts,
      %{opts | boss: true, critical: true},
      %{opts | effects: %{no_elemental_damage: 1}},
      %{opts | effects: %{only_fire: 1}},
      %{opts | effects: %{elemental_to_chaos: 1}},
      %{opts | effects: %{weapon_damage: ["chaos"]}},
      %{opts | effects: %{weapon_damage: ["fire"]}},
      %{opts | effects: %{weapon_damage: ["cold"]}},
      %{opts | effects: %{weapon_damage: ["lightning"]}},
      %{opts | tier: 1, effects: %{no_mana: 1}},
      %{opts | tier: 2},
      %{opts | tier: 3},
      %{opts | tier: 4},
      %{opts | limit: 1},
      %{opts | limit: 2},
      %{opts | limit: 3},
      %{opts | limit: 4}
    ]

    ordinary =
      for key <- hosts,
          row = %{"id" => key, "set" => "all", "supports" => []},
          trial <- trials(row, opts, trials, summon, gems),
          do: trial

    # Exercise both sides of each charge sequence. The producer's
    # supports and the spender's supports are separate recommendations.
    charge =
      for {key, {partner, links}} <- @charge_sources,
          lead <- [key | for({consumer, ^key} <- @spenders, do: consumer)],
          group = Enum.uniq([lead, key, partner]),
          Enum.all?(group, &({:skill, &1} not in held)),
          Enum.all?(links, &({:support, &1} not in held)),
          Enum.all?(group ++ links, &Evidence.matches?(&1, gems[&1], scaling)),
          tier <- [1, 5] do
        rows = for id <- group, do: %{"id" => id, "set" => "all", "supports" => []}

        {rows, %{opts | tier: tier, required: %{partner => links}}}
      end

    for {rows, trial} <- ordinary ++ charge,
        {:ok, [chosen | _]} <- [choose(tree, gems, scaling, rows, trial)],
        id <- chosen["supports"],
        into: MapSet.new(),
        do: id
  end

  defp trials(row, opts, trials, summon, gems) do
    solo = Enum.map(trials, &{[row], &1})
    recommended = gems[row["id"]]["recommended"] || []

    if summon && row["id"] != summon && Enum.any?(recommended, &("Minion Pact" in (gems[&1]["families"] || []))) do
      [{[row, %{row | "id" => summon}], opts} | solo]
    else
      solo
    end
  end

  def fit(ctx, rows, opts \\ %{}) do
    opts = Map.merge(@defaults, opts)

    ids =
      for row <- rows,
          key <- [row["id"] | keys(ctx.gems, row, opts)],
          gem = ctx.gems[key],
          uniq: true,
          do: gem["id"]

    scaling = Scaling.reviewed(ctx.draft.gem_revision, ids)

    with {:ok, initial} <- choose(ctx.tree, ctx.gems, scaling, rows, opts) do
      cond do
        opts[:alternatives] -> alternatives(ctx, scaling, rows, opts, initial)
        opts[:selected] -> select(ctx, scaling, rows, opts, initial)
        true -> {:ok, initial}
      end
    end
  end

  # Compare full groups, including substitutions in a five-link skill.
  # Keep the existing fit for every unaffected row. A reservation, family
  # restriction or trigger can involve sockets on different skills.
  defp alternatives(ctx, scaling, rows, opts, initial) do
    choices =
      for {row, index} <- Enum.with_index(rows),
          alternatives = groups_for(ctx, scaling, rows, index, opts, initial),
          alternatives != [],
          into: %{},
          do: {row["id"], alternatives}

    {:ok, choices}
  end

  # Verify the exact groups again on save. A bare list of otherwise legal
  # support IDs is insufficient evidence of their role in this build.
  defp select(ctx, scaling, rows, %{selected: selected} = opts, initial) when is_map(selected) do
    chosen =
      for {row, index} <- Enum.with_index(rows),
          key = row["id"],
          Map.has_key?(selected, key),
          selected[key] in groups_for(ctx, scaling, rows, index, opts, initial),
          into: %{},
          do: {key, selected[key]}

    proposed =
      for row <- initial do
        %{row | "supports" => Map.get(chosen, row["id"], row["supports"])}
      end

    if chosen == selected and map_size(selected) > 0 and valid?(ctx.tree, ctx.gems, proposed, opts) do
      {:ok, proposed}
    else
      {:error, :skills}
    end
  end

  defp select(_, _, _, _, _), do: {:error, :skills}

  defp groups_for(ctx, scaling, rows, index, opts, initial) do
    row = Enum.at(rows, index)
    opts = for_row(opts, row)
    current = Enum.at(initial, index)["supports"]
    required = Map.get(opts.required, row["id"], [])
    size = length(current) - length(required)

    if size > 0 do
      mandatory = for r <- rows, do: %{r | "supports" => Map.get(opts.required, r["id"], [])}
      effects = Map.get(opts[:by_set] || %{}, row["set"], opts.effects)
      stacks = (opts.stacks or row["id"] == "SkillGemViperStrike") and effects[:lethal] != 1
      host = profile(ctx.gems, scaling, mandatory, row, index, %{opts | stacks: stacks})
      cost = required_cost(required, ctx.gems, scaling)

      ranked =
        pool(ctx.tree, ctx.gems, scaling, row, required, host, opts)
        |> groups(size, [], 0, cost, length(current) == opts.limit, [])
        |> Enum.sort()

      # Try high utility, cheap, and different effects even when many
      # combinations of the same top families dominate the ranking.
      diverse =
        for {_, _, group} = entry <- ranked, key <- group, key not in current, do: {key, entry}

      broad = diverse |> Enum.uniq_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))
      cheap = Enum.sort_by(ranked, fn {score, cost, _} -> {cost, score} end)

      (Enum.take(cheap, 3) ++ broad ++ ranked)
      |> Stream.uniq()
      |> Stream.map(fn {_, _, ids} -> required ++ ids end)
      |> Stream.reject(&(Enum.sort(&1) == Enum.sort(current)))
      |> Stream.filter(fn links ->
        updated = put_in(initial, [Access.at(index), "supports"], links)
        valid?(ctx.tree, ctx.gems, updated, opts)
      end)
      |> Enum.take(12)
    else
      []
    end
  end

  defp keys(gems, row, opts) do
    opts = for_row(opts, row)
    preferences = row["supports"] ++ Map.get(opts.prefer, row["id"], []) ++ Map.get(opts.required, row["id"], [])
    options = SupportPool.keys(gems[row["id"]], preferences, opts.limit)

    if (opts[:selected] || opts[:alternatives]) && row["id"] == "SkillGemViperStrike" do
      Enum.uniq(["SupportGemComorbidity" | options])
    else
      options
    end
  end

  defp for_row(%{limits: limits} = opts, %{"id" => key}) when is_map_key(limits, key) do
    required = length(Map.get(opts.required, key, []))
    %{opts | limit: min(opts.limit, max(required, limits[key]))}
  end

  defp for_row(opts, _), do: opts

  defp choose(tree, gems, scaling, rows, opts) do
    mandatory = for r <- rows, do: %{r | "supports" => Map.get(opts.required, r["id"], [])}

    cond do
      Enum.any?(mandatory, &(length(&1["supports"]) > opts.limit)) ->
        {:error, :support_limit}

      not valid?(tree, gems, mandatory, opts) ->
        {:error, :skills}

      opts[:minimal] == true ->
        {:ok, mandatory}

      true ->
        result =
          Enum.reduce(Enum.with_index(rows), mandatory, fn {row, index}, current ->
            opts = for_row(opts, row)
            # A preference can lose its socket when we try another count.
            # Only a mandatory link can guarantee a trigger on another row.
            host = profile(gems, scaling, mandatory, row, index, opts)
            required = Enum.at(current, index)["supports"]
            bound = opts.limit - length(required)
            candidates = pool(tree, gems, scaling, row, required, host, opts)

            group =
              best(candidates, required, bound, required_cost(required, gems, scaling), fn links ->
                updated = put_in(current, [Access.at(index), "supports"], links)
                valid?(tree, gems, updated, opts)
              end)

            put_in(current, [Access.at(index), "supports"], group)
          end)

        {:ok, result}
    end
  end

  defp valid?(tree, gems, rows, opts) do
    Skills.valid?(tree, gems, %{"allocated" => Map.get(opts, :allocated, %{}), "skills" => rows})
  end

  defp profile(gems, scaling, rows, row, index, opts) do
    host = gems[row["id"]]
    effects = Map.get(opts[:by_set] || %{}, row["set"], opts.effects)

    present = Enum.filter(rows, &together?(row["set"], &1["set"]))
    summon = Enum.any?(present, &(row["id"] != &1["id"] and Starters.summons_minion?(gems[&1["id"]])))
    sources = Map.new(present, &{&1["id"], &1["supports"]})

    viper = row["id"] in ~w(SkillGemViperStrike SkillGemPoisonBurstArrow)
    preferred = Map.get(opts.prefer, row["id"], [])

    primary = SkillHit.read(scaling[host["id"]]["effects"])

    poison =
      SkillHit.poison?(primary, effects, opts.all_hits) and
        (viper or
           (opts.all_hits and
              Enum.any?(row["supports"] ++ preferred, &(&1 in ~w(SupportGemDeadlyPoison SupportGemDeadlyPoisonTwo)))))

    pin = "SupportGemPin" in sources[row["id"]] or effects[:all_hits_pin] == 1

    flags = %{
      tier: opts.tier,
      lead: index == 0,
      critical: opts.critical,
      boss: opts.boss,
      limit: opts.limit,
      trade: opts.trade,
      exclude: opts.exclude,
      summon: summon,
      rapid: Map.get(opts, :rapid, false),
      charges: charges?(row["id"], sources, effects, gems, scaling),
      protect_minions: Enum.any?(row["supports"] ++ preferred, &("Meat Shield" in (gems[&1]["families"] || []))),
      poison: poison,
      pin: pin,
      elemental: opts.elemental and index == 0,
      all_hits: opts.all_hits,
      stacks: poison and ((opts.stacks and viper) or (opts.all_hits and not viper))
    }

    SupportPool.host(host, primary, effects, flags)
  end

  # Neither reviewed pair can spend the charge after it is redirected.
  defp charges?(_, _, %{charge_redirect: kind}, _, _) when kind in [:resonance, :conduit], do: false

  defp charges?(id, sources, effects, gems, scaling) do
    key = Map.get(@spenders, id, id)

    with {partner, needed} <- @charge_sources[key],
         links = if(effects[:all_hits_pin] == 1, do: List.delete(needed, "SupportGemPin"), else: needed),
         true <- is_map_key(sources, partner) and is_map_key(sources, key),
         true <- Enum.all?(Enum.uniq([id, key, partner | links]), &Evidence.matches?(&1, gems[&1], scaling)) do
      case key do
        "SkillGemSiphoningStrike" ->
          trigger = SkillHit.read(scaling[gems[partner]["id"]]["effects"])
          SkillHit.shock?(trigger, SkillHit.damage(trigger, effects), effects)

        "SkillGemCombatFrenzy" ->
          trigger = SkillHit.read(scaling[gems[partner]["id"]]["effects"])
          hit = SkillHit.damage(trigger, effects)
          can_pin = if effects[:all_hits_pin] == 1, do: hit != [], else: "physical" in hit
          can_pin and links -- sources[partner] == [] and Map.get(effects, :no_immobilise, 0) <= 0
      end
    else
      _ -> false
    end
  end

  defp together?("all", set), do: set == "all"
  defp together?(_, "all"), do: true
  defp together?(a, b), do: String.contains?(b, a)

  defp lookup(%{active: active}, key, _, _), do: active[key]
  defp lookup(_, key, gem, scaling), do: SupportPool.read(key, gem, scaling[gem["id"]]["effects"])

  # Distinct gem families can still ask the player to do opposite
  # things. Only the automatic suggestions share these exclusions.
  defp purpose(family) when family in ["Close Combat", "Longshot"], do: :distance
  defp purpose(family) when family in ["Concentrated Area", "Increased Area of Effect"], do: :area
  defp purpose(family) when family in ["Meat Shield", "Feeding Frenzy"], do: :minion_risk
  defp purpose(family), do: family

  defp pool(tree, gems, scaling, row, required, host, opts) do
    preferred = row["supports"] ++ Map.get(opts.prefer, row["id"], [])
    families = Enum.flat_map(preferred, &(gems[&1]["families"] || []))
    taken = for id <- required, family <- gems[id]["families"], do: purpose(family)

    for key <- keys(gems, row, opts),
        key not in required,
        gem = gems[key],
        link = lookup(opts, key, gem, scaling),
        score = SupportPool.grade(host, link, gem, key in preferred),
        roles = Enum.map(link.families, &purpose/1),
        not Enum.any?(roles, &(&1 in taken)),
        valid?(tree, gems, [%{row | "supports" => required ++ [key]}], opts) do
      # Recipe suggestions have an explicit role in the planned steps.
      # Catalogue recommendations of the same family may have better tiers.
      priority = if key in preferred or Enum.any?(link.families, &(&1 in families)), do: 90, else: 0
      efficiency = Map.get(link.stats, "support_inspiration_cost_+%_final", 0)

      %{
        id: key,
        score: score + priority,
        cost: div(link.cost * (100 + efficiency), 100),
        families: roles,
        exact: link.lineage
      }
    end
    |> Enum.sort_by(&{-&1.score, &1.cost, &1.id})
    |> Enum.uniq_by(fn
      %{families: []} = item -> item.id
      item -> {item.families, item.cost}
    end)
    |> Enum.take(12)
  end

  defp required_cost(required, gems, scaling) do
    effects = for id <- required, [main | _] <- [scaling[gems[id]["id"]]["effects"]], do: main

    case Yap.Calculations.Mechanics.Support.payment(effects) do
      %{factor: factor} -> 100 * factor
      _ -> 100
    end
  end

  # Compare whole groups. Prefer distinct, useful effects and discount
  # combinations that compound the skill cost. Efficiency can displace an
  # earlier recommendation when another expensive link becomes available.
  # These priorities are heuristics, never a promise of sustainable casts.
  defp best(_, required, 0, _, _), do: required
  defp best([], required, _, _, _), do: required

  defp best(pool, required, limit, cost, valid?) do
    max_count = min(length(pool), limit)

    Enum.find_value(max_count..1//-1, required, fn size ->
      pool
      |> groups(size, [], 0, cost, size == limit, [])
      |> Enum.sort()
      |> Enum.find_value(fn {_, _, ids} ->
        links = required ++ ids
        if valid?.(links), do: links
      end)
    end)
  end

  defp groups(_, 0, chosen, score, cost, _, acc) do
    cost = round(cost)
    utility = score - div(max(cost - 135, 0), 2)
    [{-utility, cost, Enum.reverse(Enum.map(chosen, & &1.id))} | acc]
  end

  defp groups(pool, left, _, _, _, _, acc) when length(pool) < left, do: acc

  defp groups([head | tail], left, chosen, score, cost, full, acc) do
    acc =
      if (not head.exact or full) and
           Enum.all?(chosen, fn entry ->
             not Enum.any?(head.families, &(&1 in entry.families))
           end) do
        groups(tail, left - 1, [head | chosen], score + head.score, cost * head.cost / 100, full, acc)
      else
        acc
      end

    groups(tail, left, chosen, score, cost, full, acc)
  end
end
