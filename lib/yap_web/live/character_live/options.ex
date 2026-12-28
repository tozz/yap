defmodule YapWeb.CharacterLive.Options do
  @moduledoc false

  alias Yap.Calculations.{Grants, Objective}
  alias Yap.Explore.CharacterPlan.Draft
  alias YapWeb.ExploreLive.{ItemRules, Passives, Results}
  alias YapWeb.GameTips

  @limit 6
  @slots ~w(main1 off1 helmet body gloves boots amulet ring1 ring2 belt)
  @external_resource Path.expand("../../../../assets/js/hooks/goal_synonyms.json", __DIR__)
  @synonyms @external_resource |> File.read!() |> JSON.decode!()

  def passive_context(%{tree: tree, draft: d}) do
    Passives.context(tree, d.class, %{"allocated" => %{}}, Draft.objective(d))
  end

  def grant_option(ctx, grant) do
    passives = passive_context(%{ctx | draft: %{ctx.draft | ascendancy: grant.branch}})
    node = Passives.describe(passives, grant.key, ctx.draft.pins[grant.key])
    GameTips.option(grant.name, Grants.target(grant), node.tip)
  end

  def matches(ctx, "passive", query, page) do
    {nodes, more} = Passives.find(passive_context(ctx), query, @limit, @limit * page)
    {Enum.map(nodes, &passive/1), more}
  end

  def matches(ctx, "skill", query, page) do
    query = query |> String.trim() |> String.downcase() |> String.replace("’", "'")

    direct = Map.get(ctx, :grants, [])

    grants =
      for grant <- direct ++ Grants.variants(ctx, direct),
          query != "",
          match = match_grant(ctx, grant, query),
          do: match

    for {id, gem} <- ctx.gems,
        query != "",
        Draft.skill?(ctx.gems, id),
        String.contains?(String.downcase(gem["name"]), query) do
      skill(gem, id)
    end
    |> Enum.concat(grants)
    |> Enum.sort_by(&{not String.starts_with?(String.downcase(&1.label), query), &1.label, &1.id})
    |> limit(page)
  end

  def matches(ctx, "goal", query, page) do
    query = String.downcase(String.trim(query))
    words = words(query)

    for {key, label, _} <- Objective.available_priorities(ctx.draft.ascendancy),
        key != :refunds,
        query == "" or matches_goal?(String.downcase(label), words) do
      %{label: label, id: to_string(key), detail: nil, options: []}
    end
    |> limit(page)
  end

  defp match_grant(ctx, grant, query) do
    label = grant[:label] || grant.name
    shared = Enum.any?([grant.name, label, grant.provider], &String.contains?(String.downcase(&1), query))

    matches =
      for {button, skill} <- grant_choices(ctx, grant, label),
          names = Enum.map(Passives.tabs(ctx.tree, label, skill), & &1.name),
          shared or Enum.any?(names, &String.contains?(String.downcase(&1), query)),
          do: {button, names}

    if matches != [] do
      options = for {button, _} <- matches, button, do: button
      names = Enum.flat_map(matches, &elem(&1, 1))
      [_ | related] = Enum.uniq_by([grant.name, label | names], &String.downcase/1)
      pinned = ctx.draft.pins[grant.key]
      passives = passive_context(%{ctx | draft: %{ctx.draft | ascendancy: grant.branch}})

      choice =
        case options do
          [{_, value}] -> value
          _ -> pinned
        end

      node = Passives.describe(passives, grant.key, choice)

      %{
        label: grant.name,
        tip: node.tip,
        option_tips: node.option_tips,
        id: Grants.target(grant),
        detail: Enum.join(["#{grant.ascendancy} · Requires #{grant.provider}" | related], " · "),
        options: options,
        other_choice: pinned && options != [] && not List.keymember?(options, pinned, 1)
      }
    end
  end

  defp grant_choices(_, %{choice: choice, skill: skill}, _), do: [{{"Require", choice}, skill}]

  # A shared provider can grant a skill with a different follow-up on
  # each choice. A search for the follow-up should offer only its choice.
  defp grant_choices(ctx, grant, label) do
    case ctx.tree.choices["options"][grant.key] do
      nil ->
        [{nil, nil}]

      choices ->
        passives = passive_context(%{ctx | draft: %{ctx.draft | ascendancy: grant.branch}})
        buttons = Passives.describe(passives, grant.key).options
        Enum.zip_with(buttons, choices, fn button, choice -> {button, choice["grants"][label]} end)
    end
  end

  defp words(label), do: String.split(label, ~r/[^a-z0-9]+/, trim: true)

  defp matches_goal?(_, []), do: false

  defp matches_goal?(label, parts) do
    terms =
      if label in ["fire resistance", "cold resistance", "lightning resistance"] and
           Enum.any?(parts, &String.starts_with?(&1, "res")) do
        ["elemental" | words(label)]
      else
        words(label)
      end

    Enum.all?(parts, fn part ->
      Enum.any?(terms, &String.starts_with?(&1, part)) or
        (Map.has_key?(@synonyms, part) and String.contains?(label, @synonyms[part]))
    end)
  end

  defp limit(entries, page), do: {Enum.slice(entries, page * @limit, @limit), length(entries) > (page + 1) * @limit}

  defp passive(node) do
    detail = node.choice || Enum.join(node.stats, " · ")

    %{
      id: node.key,
      label: node.name,
      detail: "#{detail} · ##{node.key}",
      options: node.options,
      tip: node.tip,
      option_tips: node.option_tips
    }
  end

  defp skill(gem, id) do
    %{id: id, label: gem["name"], detail: Enum.join(gem["tags"], " · "), options: [], tip: GameTips.gem(gem)}
  end

  defp tips(ctx, choice) do
    passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)

    branches =
      for node <- choice.branches, into: %{} do
        {node.key, Passives.describe(passives, node.key, choice.plan["allocated"][node.key]).tip}
      end

    revision = ctx.draft.gem_revision
    references = Passives.references(passives, "1", revision)

    references =
      case choice.direction do
        %{chain: :vortex} -> GameTips.with_grant(references, revision, "Blazing Vortex", "Bow")
        _ -> references
      end

    case choice.squire do
      nil -> {branches, references}
      squire -> {branches, Map.put(references, squire.name, GameTips.gem(revision, squire.attack))}
    end
  end

  def selections(%{draft: draft} = ctx) do
    passives = passive_context(ctx)
    skills = for key <- draft.skills, do: skill(ctx.gems[key], key)
    pins = for {id, choice} <- Enum.sort(draft.pins), do: passive(Passives.describe(passives, id, choice))
    {skills, pins}
  end

  def weights(weights) do
    for {key, value} <- Enum.sort_by(weights, fn {key, value} -> {-value, key} end) do
      %{id: to_string(key), label: Objective.priority_label(key), value: value}
    end
  end

  def branch(branches, id), do: Map.get(branches, id, "No Ascendancy")

  def remaining(budget) do
    case budget.ascendancy_limit - budget.ascendancy do
      1 -> "1 Ascendancy point left."
      count -> "#{count} Ascendancy points left."
    end
  end

  def open_points(%{budget: budget}) when budget.ascendancy_limit - budget.ascendancy == 1 do
    "Keep it for the next branch or choose a nearby passive in the editor."
  end

  def open_points(%{plan: plan}) do
    nodes = plan["allocated"]

    case plan["ascendancy"] do
      "Witch2" when not is_map_key(nodes, "8415") ->
        "Sanguimancy unlocks this branch for free and adds a base life cost to skills. Pin it to plan with that cost."

      "Duelist1" when not is_map_key(nodes, "635") ->
        "Choose a Warband skill under Lessons in War before planning its branch."

      "Ranger1" when not is_map_key(nodes, "42416") ->
        "Choose a Projectile Proximity Specialisation to open the path to Endless Munitions."

      "Duelist2" when not is_map_key(nodes, "52121") ->
        "Choose a Lead the Crusade variant to specialise your Glory skills."

      "Shadow1" when not is_map_key(nodes, "11312") ->
        "Into the Shadows needs a Stealth variant. Search for the skill to choose one."

      _ ->
        "Pin another passive or choose how to spend them in the editor."
    end
  end

  def directions(ctx, choices) do
    for {choice, index} <- Enum.with_index(choices) do
      dir = choice.direction
      uniques = for {_, "unique:" <> _ = key} <- Enum.sort(choice.equipment.ids), do: ctx.picker.items[key].summary.name
      {branch_tips, references} = tips(ctx, choice)

      %{
        index: index,
        title: dir.title,
        branch: dir.branch,
        optional: choice.optional,
        uniques: uniques,
        branch_tips: branch_tips,
        references: references
      }
    end
  end

  def skills(ctx, choice) do
    for row <- choice.plan["skills"] || [] do
      %{
        skill: skill(ctx.gems[row["id"]], row["id"]),
        required: row["id"] in ctx.draft.skills,
        supports: for(id <- row["supports"], do: skill(ctx.gems[id], id))
      }
    end
  end

  def targets(%{picker: picker, draft: draft}, choice) do
    for slot <- @slots, target = choice.plan["gear"][slot] do
      item = picker.items[target["item"]]
      interim = target["interim"]

      %{
        slot: slot,
        label: Results.slot_name(slot),
        item: item.summary,
        unique: String.starts_with?(target["item"], "unique:"),
        exact: Map.has_key?(choice.equipment.ids, slot),
        owned: Map.has_key?(choice.equipment.copies, slot),
        required: target["item"] in draft.availability.required,
        stats: for(key <- target["stats"] || [], do: item.stats[key]),
        interim: interim && picker.items[interim["item"]].summary.name
      }
    end
  end

  def allocated(ctx, choice) do
    passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)

    choice.plan["allocated"]
    |> Enum.map(fn {key, value} -> Passives.describe(passives, key, value) end)
    |> Enum.sort_by(&{&1.type, &1.name, &1.key})
  end

  def counts(skills, pins, weights) do
    [{skills, "skill", "skills"}, {pins, "passive", "passives"}, {weights, "priority", "priorities"}]
    |> Enum.reject(fn {entries, _, _} -> entries == [] end)
    |> Enum.map_join(" · ", fn {entries, one, many} ->
      "#{length(entries)} #{if length(entries) == 1, do: one, else: many}"
    end)
  end

  def preview(choice, inspected, index, focus) do
    JSON.encode!(%{
      plan: Map.take(choice.plan, ~w(allocated sets ascendancy)),
      set: "1",
      added: [],
      removed: [],
      previous: [],
      required: Map.keys(choice.goal.pins),
      excluded: MapSet.to_list(choice.goal.excluded),
      selected: inspected && inspected.socket,
      focus: focus,
      route: index
    })
  end

  def message({:excluded, name}), do: "#{name} is excluded. Allow it in Item rules or change your mechanic."
  def message({:level, name, level}), do: "#{name} needs level #{level}. Raise the target level or choose another item."
  def message({:passive_limit, cost}), do: "Path needs #{cost.passive} shared points. You have #{cost.limit}."

  def message({:ascendancy_limit, cost}),
    do: "Path needs #{cost.ascendancy} Ascendancy points. You have #{cost.ascendancy_limit}."

  def message(:database), do: "Couldn’t reach your account. Please try saving again."
  def message(:inventory), do: "Couldn’t load your collection. Try planning again or turn off matching items."
  def message({:mechanic, _, [reason | _]}), do: reason

  def message({:mechanic, key, []}),
    do: "No verified source for #{Yap.Calculations.Mechanics.label(key)}. Change the mechanic."

  def message({:choice_before, node, target}), do: "Choose an effect for #{node} before requiring #{target}."
  def message({:unreachable, _}), do: "Couldn’t connect the required passives. Remove one and try again."
  def message(:third_companion), do: "This adds a third companion type. Choose three types or remove a companion."
  def message({:payload, name}), do: "#{name} needs a socketed skill. This planner currently links supports only."
  def message({:blocked, reason}), do: reason
  def message(:no_spirit), do: "This setup removes Spirit. Check required passives and items."

  def message(:poison_conflict),
    do: "Lethal Venom prevents ordinary poison stacking. Remove the pin or change the mechanic."

  def message(:allowance), do: "Check the target level, campaign points and Ascendancy points."
  def message(:class), do: "Choose a class in this tree."
  def message(:ascendancy), do: "Choose an Ascendancy for this class."
  def message(:socket), do: "A required passive isn’t available. Check the Ascendancy or remove the passive."
  def message(:choice), do: "Choose a valid effect for this passive."
  def message(:limit), do: "There’s no room for all the required passives and mechanic sources. Remove a pin."
  def message(:priority), do: "Check that the goal fits this Ascendancy and its weight is between 1 and 10."
  def message(:skills), do: "Choose up to three compatible skills and check their support restrictions."
  def message(:skill_data), do: "Weapon requirements are missing for this skill in this export. Try a different skill."
  def message(:source), do: "A mechanic source is missing in this export. Change the mechanic."
  def message(:grant), do: "Choose an available skill for this Ascendancy."

  def message(:ritual),
    do: "Queen’s Procession requires the endgame Ritual unlock. Confirm the unlock or change the target."

  def message({:skill_level, skill, level}),
    do: "#{skill} requires level #{level}. Raise the target level or choose an earlier skill."

  def message({:squire_level, skill, level}),
    do:
      "Your Squire can use #{skill} when you reach level #{level}. Choose an earlier attack or raise the target level."

  def message(:synergy), do: "Choose an available skill sequence and encounter."

  def message(reason) when reason in [:weapon, :hands],
    do: "Couldn’t fit the skills and required items on set I. Check weapon types and occupied slots."

  def message(:equipment), do: "Couldn’t meet the equipment requirements. Adjust the target level or item rules."
  def message(:unverified_item), do: "This item has unverified requirements. Remove it from required items."
  def message(:busy), do: "Another search is running. Please try again in a moment."
  def message(:timeout), do: "The search reached its time limit. Try fewer pins."
  def message(:stale), do: "The preview or your equipment changed. Generate fresh directions before saving."
  def message(:name), do: "Enter a build name between 1 and 60 characters."
  def message(:catalogue), do: "The selected game data is unavailable. Try a different tree version."
  def message(:interrupted), do: "The search was interrupted. Try generating again."

  def message(reason) when reason in [:unmatched, :excluded_item, :required_item, :drop_only],
    do: ItemRules.message(reason)

  def message(_), do: "Couldn’t find a valid tree. Check required skills, passives and item rules."
end
