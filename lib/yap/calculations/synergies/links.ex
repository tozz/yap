defmodule Yap.Calculations.Synergies.Links do
  @moduledoc """
  Build an additive socket preview. Validate required groups together
  before trying optional upgrades. Existing gems, links and weapon sets
  always survive. A proposal that needs a replacement stays blocked.
  """
  alias Yap.Builds.Skills
  alias Yap.Calculations.{Grants, Requirements, Rules}
  alias Yap.Calculations.Synergies.Hit

  # Choose sockets using the active equipment on this set. The final
  # checks still run on the proposed loadout, including existing links.
  def effects(input) do
    {passives, _, _} = Rules.passives(input)
    %{totals: totals, active: items} = Requirements.assess(input, passives)
    main = items["main" <> input.weapon_set]
    off = items["off" <> input.weapon_set]
    ranges = Hit.attack_ranges(main, off, totals)
    other = Enum.any?(~w(fire cold), &Hit.positive?(ranges, &1))

    totals
    |> Map.put(:other_elements, other)
    |> Map.put(:storm_lord, Hit.storm_lord?(input.passives))
  end

  def adapt(steps, effects) do
    for step <- steps do
      links =
        if step.skill == "SkillGemWhirlingSlash" and effects[:all_hits_pin] == 1 do
          List.keydelete(step.links, "SupportGemPin", 0)
        else
          step.links
        end

      suggestions = Enum.reject(step.suggestions, fn {id, _} -> redundant?(id, effects) end)
      %{step | links: links, suggestions: suggestions}
    end
  end

  defp redundant?("SupportGemPrimalArmament", %{only_fire: n}) when n > 0, do: false

  defp redundant?("SupportGemPrimalArmament", effects) do
    effects[:elemental_to_chaos] == 1 or
      (effects[:voltaxic] == 1 and effects[:other_elements] != true and
         Enum.all?([:extra_fire, :extra_cold, :physical_as_fire, :lightning_as_cold], &(Map.get(effects, &1, 0) <= 0)))
  end

  defp redundant?("SupportGemConduction", effects) do
    effects[:storm_lord] == true or
      (effects[:three_dragons] != 1 and effects[:lightning_to_cold] == 1) or
      (effects[:elemental_to_chaos] == 1 and effects[:voltaxic] != 1)
  end

  defp redundant?(_, _), do: false

  def preview(tree, gems, verified, snapshot, set, steps) do
    original = snapshot["skills"] || []
    manifold? = Map.has_key?(snapshot["allocated"], tree.choices["manifold"])
    rows = Enum.reduce(steps, original, &ensure_row(&2, &1, gems, set, manifold?))
    valid? = &Skills.valid?(tree, gems, %{"skills" => &1, "allocated" => snapshot["allocated"]})

    cond do
      Enum.any?(steps, &unverified?(&1, verified)) ->
        {:error, "A required skill or support has no reviewed effect on this patch."}

      length(rows) > 9 ->
        excess = length(rows) - 9
        needed = if excess == 1, do: "one row", else: "#{excess} rows"
        {:error, "This setup needs #{length(rows)} skill rows. Free #{needed} in Skills first. The limit is nine."}

      not valid?.(rows) ->
        {:error,
         "The required links conflict with a socket, support family or exclusive gem. Existing links were kept."}

      true ->
        {rows, skipped} = suggest(steps, rows, valid?, verified, gems)

        preview =
          for step <- steps do
            row = find(rows, step.skill)
            before = find(original, step.skill)

            linked =
              for {id, reason} <- step.links ++ step.suggestions,
                  id in row["supports"],
                  id in verified,
                  into: %{},
                  do: {id, reason}

            %{
              id: step.skill,
              name: gems[step.skill]["name"],
              tier: gems[step.skill]["level"],
              instruction: step.instruction,
              changed?: row != before,
              before: before && before["set"],
              set: row["set"],
              supports:
                for(
                  id <- row["supports"],
                  do: %{
                    id: id,
                    name: gems[id]["name"],
                    reason: linked[id],
                    added?: id not in ((before && before["supports"]) || [])
                  }
                )
            }
          end

        {:ok, %{rows: rows, preview: preview, skipped: skipped}}
    end
  end

  defp unverified?(step, verified) do
    step.skill not in verified or Enum.any?(step.links, fn {key, _} -> key not in verified end)
  end

  defp find(rows, id), do: Enum.find(rows, &(&1["id"] == id))

  @doc "Extend a socket to a new weapon set, preserving its links and reservation scope."
  def assign(rows, key, gems, set, manifold?) do
    ensure_row(rows, %{skill: key, links: []}, gems, set, manifold?)
  end

  defp ensure_row(rows, step, gems, set, manifold?) do
    links = Enum.map(step.links, &elem(&1, 0))

    case find(rows, step.skill) do
      nil ->
        all = Enum.any?(gems[step.skill]["parts"] || [], &("ReserveInAllSets" in &1["types"]))
        new = %{"id" => step.skill, "set" => if(all, do: "all", else: set), "supports" => links}
        rows ++ [new]

      existing ->
        sets = include_set(existing["set"], set, manifold?)
        merge(rows, %{existing | "set" => sets, "supports" => Enum.uniq(existing["supports"] ++ links)})
    end
  end

  defp include_set("all", _, _), do: "all"

  defp include_set(sets, set, manifold?) do
    case (sets <> set) |> String.graphemes() |> Enum.uniq() |> Enum.sort() do
      [_, _, _] -> "all"
      [_, _] when not manifold? -> "all"
      keys -> Enum.join(keys)
    end
  end

  defp merge(rows, row), do: Enum.map(rows, fn r -> if r["id"] == row["id"], do: row, else: r end)

  defp suggest(steps, rows, valid?, verified, gems) do
    suggestions = for step <- steps, {key, _} <- step.suggestions, do: {step.skill, key}

    Enum.reduce(suggestions, {rows, []}, fn {skill, id}, {rows, skipped} ->
      row = find(rows, skill)
      candidate = merge(rows, %{row | "supports" => row["supports"] ++ [id]})

      cond do
        id in row["supports"] ->
          {rows, skipped}

        id not in verified ->
          {rows, skipped ++ ["An optional link for #{gems[skill]["name"]} is unverified on this patch."]}

        id == "SupportGemNimbleReload" and "SupportGemCombatReload" in row["supports"] ->
          {rows,
           skipped ++ ["Skipped Nimble Reload on #{gems[skill]["name"]}. Ratha’s Assault disables manual reloading."]}

        valid?.(candidate) ->
          {candidate, skipped}

        true ->
          {rows,
           skipped ++ ["Skipped #{gems[id]["name"]} on #{gems[skill]["name"]}. Its sockets or other links conflict."]}
      end
    end)
  end

  def active(rows, set), do: Enum.filter(rows, &(&1["set"] == "all" or String.contains?(&1["set"], set)))

  def cost(rows, gems, input, totals \\ nil) do
    skills = active(rows, input.weapon_set)
    cost = socket_cost(skills, gems, input, totals)
    grants = Grants.effects(input)

    cost =
      Enum.reduce(grants, cost, fn grant, cost ->
        case Grants.spirit(grant) do
          :unknown -> %{cost | unknown: [grant["active_skill"]["display_name"] | cost.unknown]}
          amount -> %{cost | base: cost.base + amount}
        end
      end)

    %{cost | companions: Enum.uniq(cost.companions ++ Grants.companion_effects(grants))}
  end

  def reserves_spirit?(row, gems, input, totals \\ nil) do
    cost = socket_cost([row], gems, input, totals)
    cost.base > 0 or cost.unknown != []
  end

  # Call only when Ballistas.assess checks each placement separately.
  # Keep unknown grants, unsupported totems and intrinsic reservations.
  def before_placement(%{unknown: []} = cost, _, _, _), do: cost

  def before_placement(cost, rows, gems, input) do
    priced =
      for row <- active(rows, input.weapon_set),
          gem = gems[row["id"]],
          gem["name"] in cost.unknown,
          "Totem" in gem["tags"],
          not reservation?(gem, input, %{}),
          Yap.Calculations.Mechanics.Totems.ballista?(input.scaling[gem["id"]]["effects"]),
          do: gem["name"]

    %{cost | unknown: cost.unknown -- priced}
  end

  defp socket_cost(skills, gems, input, totals) do
    {life, spirit} =
      Enum.split_with(skills, fn row ->
        Enum.any?(row["supports"], fn key ->
          effect = input.scaling[gems[key]["id"]]
          reserves_life?(effect)
        end)
      end)

    entries = for row <- spirit, id <- [row["id"] | row["supports"]], do: gems[id]
    companions = for row <- skills, "Companion" in gems[row["id"]]["tags"], do: row["id"]

    %{
      base: Enum.sum(for gem <- entries, is_integer(gem["spirit"]), do: gem["spirit"]),
      unknown: for(gem <- entries, not is_integer(gem["spirit"]) and reservation?(gem, input, totals), do: gem["name"]),
      life: for(row <- life, do: gems[row["id"]]["name"]),
      companions: companions
    }
  end

  defp reserves_life?(%{"effects" => [%{"id" => "SupportAtzirisCommunionPlayer"} = effect | _]}) do
    Enum.any?(effect["stat_sets"], fn part ->
      Enum.any?(part["static"]["stats"] || [], fn stat ->
        stat["id"] == "skill_reserves_X_life_permyriad_per_spirit_instead_of_spirit" and stat["value"] == 66
      end)
    end)
  end

  defp reserves_life?(_), do: false

  defp reservation?(%{"spirit" => "variable"}, _, _), do: true
  defp reservation?(%{"kind" => "support"}, _, _), do: false

  defp reservation?(gem, input, totals) do
    gem["kind"] == "spirit" or "Companion" in gem["tags"] or
      Enum.any?(gem["parts"], &("HasReservation" in &1["types"])) or
      ("Totem" in gem["tags"] and bond?(input, totals))
  end

  defp bond?(_, totals) when is_map(totals), do: totals[:ancestral_bond] == 1

  defp bond?(input, nil) do
    Enum.any?(input.passives, fn {_, node} -> Yap.Calculations.Mechanics.Totems.passive?(node) end)
  end
end
