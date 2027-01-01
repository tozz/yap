defmodule YapWeb.CharacterLive.Options do
  @moduledoc false

  alias Yap.Calculations.{Grants, Mechanics, Objective}
  alias Yap.Calculations.Synergies.Recipes
  alias Yap.Explore.CharacterPlan.{Candidates, Composition, Directions, Draft, Sequences, Style, Utility}
  alias YapWeb.ExploreLive.{Estimates, FightReport, ItemRules, Passives, Results}
  alias YapWeb.GameTips

  @limit 6
  @slots ~w(main1 off1 main2 off2 helmet body gloves boots amulet ring1 ring2 belt)
  @external_resource Path.expand("../../../../assets/js/hooks/goal_synonyms.json", __DIR__)
  @synonyms @external_resource |> File.read!() |> JSON.decode!()

  def passive_context(%{tree: tree, draft: d}) do
    Passives.context(tree, d.class, %{"allocated" => %{}}, Draft.objective(d))
  end

  def portrait(class, nil), do: "/images/yap/#{String.downcase(class)}.webp"

  def portrait(_, name) do
    slug = name |> String.downcase() |> String.replace(" ", "-")
    "/images/yap/ascendancies/#{slug}.webp"
  end

  def action("goal", _), do: "Add"
  def action("focus", nil), do: "Choose"
  def action("focus", _), do: "Replace"
  def action(_, _), do: "Require"

  def focus(%{draft: %{grant: nil, mechanic: nil, synergy: nil}}), do: nil

  def focus(ctx) do
    id = Draft.target(ctx.draft)
    Enum.find(focuses(ctx), &(&1.id == id))
  end

  def matches(ctx, "focus", query, page) do
    query = normalize(query)
    index = Style.index(ctx)

    ctx
    |> focuses()
    |> Enum.filter(&String.contains?(normalize(&1.label <> " " <> &1.detail <> " " <> &1.search), query))
    |> Enum.sort_by(
      &{relevance(index, ctx.draft, &1), not String.starts_with?(normalize(&1.label), query), &1.label, &1.id}
    )
    |> limit(page)
  end

  def matches(ctx, "passive", query, page) do
    {nodes, more} = Passives.find(passive_context(ctx), query, @limit, @limit * page)
    {Enum.map(nodes, &passive/1), more}
  end

  def matches(ctx, "skill", query, page) do
    query = normalize(query)
    index = if query == "", do: %{}, else: Style.index(ctx)

    direct = Map.get(ctx, :grants, [])

    grants =
      for grant <- direct ++ variants(ctx, direct),
          query != "",
          match = match_grant(ctx, grant, query),
          do: match

    for {id, gem} <- ctx.gems,
        query != "",
        Draft.skill?(ctx.gems, id),
        String.contains?(normalize(gem["name"]), query) do
      skill(gem, id)
    end
    |> Enum.concat(grants)
    |> Enum.sort_by(
      &{not String.starts_with?(normalize(&1.label), query), relevance(index, ctx.draft, &1), &1.label, &1.id}
    )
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

  defp normalize(text), do: text |> String.trim() |> String.downcase() |> String.replace("’", "'")

  defp variants(%{draft: %{ascendancy: nil}}, _), do: []
  defp variants(ctx, direct), do: Grants.variants(ctx, direct)

  defp relevance(_, _, %{id: "grant:" <> _}), do: 0

  defp relevance(index, draft, entry) do
    skill = index[Map.get(entry, :main, entry.id)]

    cond do
      is_nil(skill) -> 2
      skill.minimum > draft.level -> 4
      not Style.fits_weapon?(skill, draft) -> 3
      draft.form && skill.form && draft.form != skill.form -> 3
      draft.style in [nil, "hybrid"] or Style.accepts?(draft.style, skill) -> 1
      true -> 2
    end
  end

  # Look up the actual providers and related skills in the pinned export.
  # A search hit is a request. Generation still has to prove it works.
  defp focuses(%{draft: d} = ctx) do
    catalogue =
      Mechanics.Sources.load(ctx.tree, %{
        gear: ctx.gear,
        class: d.class,
        ascendancy: d.ascendancy,
        scaling_revision: d.gem_revision
      })

    mechanics =
      for {key, label, _} <- Mechanics.outcomes(),
          main = Recipes.main(if key in [:two, :three], do: :companions, else: :viper),
          gem = ctx.gems[main] do
        sources = Mechanics.sources(catalogue, key)
        providers = Enum.map_join(sources, " ", & &1.name)
        detail = Enum.join(["Mechanic", ctx.gems[main]["name"] | for(s <- sources, s.kind == :item, do: s.name)], " · ")

        %{
          label: label,
          id: to_string(key),
          detail: detail,
          options: [],
          search: providers,
          main: main,
          tip: GameTips.gem(gem)
        }
      end

    sequences =
      for {key, label, id} <- Recipes.topics(), gem = ctx.gems[id] do
        {detail, search} = sequence_details(ctx, key, id)

        %{
          label: label,
          id: "skill:#{key}",
          detail: detail,
          options: [],
          search: search,
          main: id,
          tip: GameTips.gem(gem)
        }
      end

    granted =
      for grant <- ctx.grants,
          not is_map_key(ctx.tree.choices["options"], grant.key) or is_map_key(d.pins, grant.key),
          entry = match_grant(ctx, grant, "") do
        Map.merge(entry, %{options: [], other_choice: false, search: ""})
      end

    granted ++ sequences ++ mechanics
  end

  # A sequence is a family of alternatives. Never advertise a producer
  # that the chosen weapon or form rules out, even as a search keyword.
  defp sequence_details(%{draft: d} = ctx, topic, main) do
    index = Style.index(ctx)

    recipes =
      for recipe <- Sequences.options(d, topic),
          skills = Enum.uniq([main | Enum.map(recipe.steps, & &1.skill)]),
          Enum.all?(skills, &Map.has_key?(index, &1)),
          dir = %{
            skills: skills,
            branch: d.ascendancy,
            mechanic: Sequences.mechanic(topic, recipe.id),
            sequence: {topic, recipe.id}
          },
          Style.matches?(ctx, dir) and Style.possible?(ctx, dir) do
        level = Enum.max(for skill <- skills, do: index[skill].minimum || 1)
        {level, recipe.title, skills -- [main]}
      end

    case recipes do
      [] ->
        {"Skill sequence · Check play style, weapon and requirements", ""}

      _ ->
        {minimum, _, _} = Enum.min(recipes)
        ready = Enum.filter(recipes, fn {level, _, _} -> level <= d.level end)
        names = for {_, _, skills} <- ready, skill <- skills, uniq: true, do: ctx.gems[skill]["name"]
        titles = for {_, title, _} <- ready, do: title

        detail =
          case titles do
            [] -> "Requires level #{minimum}"
            [title] -> title
            _ -> "#{length(titles)} combinations"
          end

        {Enum.join(["Skill sequence", detail], " · "), Enum.join(names ++ titles, " ")}
    end
  end

  defp match_grant(ctx, grant, query) do
    label = grant[:label] || grant.name
    shared = Enum.any?([grant.name, label, grant.provider], &String.contains?(normalize(&1), query))

    matches =
      for {button, skill} <- grant_choices(ctx, grant, label),
          names = Enum.map(Passives.tabs(ctx.tree, label, skill), & &1.name),
          shared or Enum.any?(names, &String.contains?(normalize(&1), query)),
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

  defp branch_label(name, nil), do: name
  defp branch_label(name, choice), do: "#{name} · #{choice}"

  defp tips(ctx, choice) do
    passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)

    branches =
      for node <- choice.branches do
        entry = Passives.describe(passives, node.key, choice.plan["allocated"][node.key])
        {node.key, branch_label(node.name, entry.choice), entry.tip}
      end

    revision = ctx.draft.gem_revision
    references = Passives.references(passives, "1", revision)

    references =
      if choice.swap do
        Map.merge(Passives.references(passives, "2", revision), references)
      else
        references
      end

    references =
      case choice.direction do
        %{chain: :vortex} -> GameTips.with_grant(references, revision, "Blazing Vortex", "Bow")
        %{copy: %{source: {:unique, _}}} -> GameTips.with_grant(references, revision, "Blazing Vortex", "Bow")
        _ -> references
      end

    references =
      case choice.squire do
        nil -> references
        squire -> Map.put(references, squire.name, GameTips.gem(revision, squire.attack))
      end

    # Keep both option tooltips in a comparison, even if the passive
    # name is the same on the two trees.
    references = for {_, label, tip} <- branches, into: references, do: {label, tip}
    tips = Map.new(branches, fn {key, _, tip} -> {key, tip} end)
    labels = for {_, label, _} <- branches, do: label
    {tips, labels, references}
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

  def stage(%{status: :queued}), do: "Waiting to start"
  def stage(%{progress: %{stage: :preparing}}), do: "Checking your choices"
  def stage(%{progress: %{stage: :comparing}}), do: "Comparing builds"
  def stage(%{progress: %{stage: :alternative}}), do: "Checking an alternative"
  def stage(%{progress: %{stage: :refitting}}), do: "Testing build changes"
  def stage(%{progress: %{stage: :refining}}), do: "Refining paths"
  def stage(%{progress: %{stage: :clusters}}), do: "Comparing clusters"

  def activity(%{status: :queued}), do: "Another search is running. Yours will start automatically."
  def activity(%{progress: %{stage: :preparing}}), do: "Looking for skills and equipment that fit this character."

  def activity(%{progress: %{stage: :comparing}}),
    do: "Checking skill combinations, gear requirements and passive costs."

  def activity(%{progress: %{stage: :alternative}}),
    do: "Checking whether you can start without this item while keeping your requirements."

  def activity(%{progress: %{stage: :refitting}}),
    do: "Replaying skill, equipment and Ascendancy changes against packs and a lone boss."

  def activity(%{progress: %{stage: :refining}}),
    do: "Trying different routes to valuable passives while keeping your requirements."

  def activity(%{progress: %{stage: :clusters}}),
    do: "Looking for clusters that can share travel points and improve your priorities."

  def passive_changes(%{progress: progress}, choice) do
    case Map.get(progress.changes, choice.plan["id"], []) do
      [] -> nil
      changes -> Results.benefits(changes)
    end
  end

  def passive_changes(_, _), do: nil

  def tested_changes(%{progress: p}, choice) do
    case p.packages[choice.plan["id"]] do
      %{replayed: n} = stats when n > 0 ->
        kinds =
          for {key, label} <- [skills: "skills", supports: "supports", gear: "equipment", ascendancies: "Ascendancy"],
              stats[key] > 0,
              do: label

        count = if n == 1, do: "1 alternative", else: "#{n} alternatives"
        areas = if kinds == [], do: "", else: " · " <> Enum.join(kinds, ", ")
        count <> " replayed" <> areas

      _ ->
        nil
    end
  end

  def tested_changes(_, _), do: nil

  def package(ctx, %{progress: p}, choice, labels) do
    case p.packages[choice.plan["id"]] do
      %{report: report} ->
        passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)

        sides =
          for {label, data} <- [{"First build", report.before}, {"Selected", report.after}] do
            sockets =
              for {key, links} <- data.sockets,
                  do: {skill(ctx.gems[key], key), Enum.map(links, &skill(ctx.gems[&1], &1))}

            branches =
              for {key, value} <- data.branches do
                entry = Passives.describe(passives, key, value)
                %{entry | name: branch_label(entry.name, entry.choice)}
              end

            items =
              for {slot, item, copy} <- data.items do
                status = if copy == :target, do: "target", else: labels[copy] || "owned"
                "#{slot_name(slot, choice.swap)} · #{ctx.picker.items[item].summary.name} (#{status})"
              end

            %{label: label, branches: branches, sockets: sockets, items: items}
          end

        {one, two} = if report.scenario == :boss, do: {"Boss", "Packs"}, else: {"Packs", "Boss"}
        unit = choice.encounter.fight.normal[:unit] || choice.encounter.fight.metric
        names = for target <- [one, two], condition <- ["", " · harder conditions"], do: {target, condition}
        rows = Enum.zip_with([names, report.before.runs, report.after.runs], &run_row(&1, unit))

        extra = [
          # An unpriced replay already shows its count in the main rows.
          if(match?([{:damage, _} | _], report.after.runs), do: {event(unit), report.before.count, report.after.count}),
          if(unit != :attack, do: {"Player attacks", report.before.attacks, report.after.attacks}),
          {"Recovery wait", seconds(report.before.waits), seconds(report.after.waits)}
        ]

        # Counts and waits are from the ordinary replay of the selected encounter.
        rows = rows ++ for {label, a, b} <- extra, a && b && a != b, do: {one <> " · " <> String.downcase(label), a, b}
        %{report: report, sides: sides, rows: rows}

      _ ->
        nil
    end
  end

  def package(_, _, _, _), do: nil

  defp event(:attack), do: "Player attacks"
  defp event(:charged), do: "Charged slams"
  defp event(:burst), do: "Possible bursts"
  defp event(:copy), do: "Possible projectile copies"
  defp event(:copied_hit), do: "Possible hits from copies"
  defp event(:rod_burst), do: "Possible rod bursts"
  defp event(:cloud_blast), do: "Possible cloud explosions"
  defp event(:disc_pulse), do: "Disc intervals"
  defp event(:charged_bolt), do: "Possible bolt triggers"
  defp event(:companions), do: "Ally hits"
  defp event(:linked), do: "Squire links"
  defp event(_), do: "Activations"

  defp run_row([{name, condition}, {:damage, a}, {:damage, b}], _) do
    {name <> " · damage" <> condition, round(a), round(b)}
  end

  defp run_row([{name, condition}, {:actions, n, a}, {:actions, m, b}], unit) do
    label = name <> " · " <> String.downcase(event(unit)) <> condition

    if a > 0 or b > 0 do
      {label, "#{n} · #{seconds(a)}", "#{m} · #{seconds(b)}"}
    else
      {label, n, m}
    end
  end

  defp seconds(ms), do: Estimates.amount(ms / 1000) <> " s"

  def exchange(ctx, %{progress: %{exchanges: exchanges}}, choice) do
    if report = exchanges[choice.plan["id"]] do
      passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)

      for side <- [:before, :after], reduce: report do
        comparison ->
          update_in(comparison, [side, :highlights], fn keys ->
            keys
            |> Stream.map(&Passives.describe(passives, &1, choice.plan["allocated"][&1]))
            |> Stream.uniq_by(& &1.name)
            |> Enum.take(3)
          end)
      end
    end
  end

  def exchange(_, _, _), do: nil

  def measures(a, b) do
    {first, second} = if b.scenario == :boss, do: {"Boss", "Packs"}, else: {"Packs", "Boss"}

    [
      {first <> " damage/s", round(a.damage), round(b.damage)},
      {second <> " damage/s", round(a.other), round(b.other)},
      {"First 3 seconds", round(a.opening), round(b.opening)},
      {event(b.unit), a.count, b.count},
      {"Recovery wait", "#{Float.round(a.waits / 1000, 1)} s", "#{Float.round(b.waits / 1000, 1)} s"},
      {"Travel points in swap", a.travel, b.travel}
    ] ++
      for {key, label} <- [
            life: "Life",
            minimum_life: "Lowest Life after costs",
            armour: "Armour",
            evasion: "Evasion",
            shield: "Energy Shield"
          ],
          b.defences[key] != a.defences[key],
          key != :minimum_life or a.defences.life != a.defences.minimum_life or
            b.defences.life != b.defences.minimum_life do
        {label, a.defences[key], b.defences[key]}
      end
  end

  def duration(ms) when ms < 1000, do: "<1s"
  def duration(ms) when ms < 60_000, do: "#{div(ms, 1000)}s"
  def duration(ms), do: "#{div(ms, 60_000)}m #{rem(div(ms, 1000), 60)}s"

  def search_summary(%{reason: reason, progress: p, elapsed: ms}) do
    status =
      case reason do
        :early -> "Finished early"
        :timeout -> "Time limit reached. Showing the best results so far"
        reason when reason in [:interrupted, :database] -> "Search interrupted. Showing the best results so far"
        nil when p.compared < p.candidates -> "Shortlist ready"
        nil -> "Search complete"
      end

    gain = if p.improved == 1, do: "1 improvement", else: "#{p.improved} improvements"
    failures = if p.failures > 0, do: "Some alternatives couldn’t be checked"

    refits = if p.refits > 0, do: "#{p.refits} build changes tested"

    [status, duration(ms), comparisons(p), refits, if(p.checked > 0 or p.refits > 0, do: gain), failures]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  def comparisons(%{candidates: 0}), do: nil
  def comparisons(%{candidates: 1}), do: nil
  def comparisons(p), do: "#{p.compared} of #{p.candidates} combinations checked"

  def budget(%{budget: b, swap: swap}) do
    spent =
      if swap do
        used = b.passive + max(swap.spent["1"], swap.spent["2"])
        "#{used} / #{b.limit} points · #{b.passive} shared · #{swap.spent["1"]} Set I · #{swap.spent["2"]} Set II"
      else
        "#{b.passive} / #{b.limit} shared"
      end

    "#{spent} · #{b.ascendancy} / #{b.ascendancy_limit} Ascendancy"
  end

  def benefits(swap, set) do
    swap.measures[set].benefits
    |> Enum.reject(fn {_, value} -> value == 0 end)
    |> Enum.sort()
    |> Results.benefits()
  end

  def remaining(budget) do
    case budget.ascendancy_limit - budget.ascendancy do
      1 -> "1 Ascendancy point left."
      count -> "#{count} Ascendancy points left."
    end
  end

  def open_points(%{plan: plan}) do
    nodes = plan["allocated"]

    case plan["ascendancy"] do
      "Witch2" when is_map_key(nodes, "56349") and not is_map_key(nodes, "8415") ->
        "Chaos Inoculation leaves one Life. Sanguimancy would add a Life cost to skills."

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

      "Druid2" when not is_map_key(nodes, "28745") ->
        "Bringer of the Apocalypse needs elemental hits for Glory. Check the hit source before pinning this branch."

      "Druid2" when not is_map_key(nodes, "16204") ->
        "Sacred Flow grants Spirit for empty charm slots. Consider it if you plan to leave slots empty."

      "Druid1" when not is_map_key(nodes, "37782") ->
        "Align Fate needs a damaging spell without a cooldown. A channelled spell cannot trigger it."

      "Druid1" when not is_map_key(nodes, "52374") ->
        "Unnamed Heartwood is useful with a totem. Pin another passive if you have a different setup in mind."

      _ ->
        "No more reviewed paths fit these choices. Check the remaining passives in the editor."
    end
  end

  def directions(ctx, choices) do
    for {choice, index} <- Enum.with_index(choices) do
      dir = choice.direction
      uniques = for {_, "unique:" <> _ = key} <- Enum.sort(choice.equipment.ids), do: ctx.picker.items[key].summary.name
      {branch_tips, branches, references} = tips(ctx, choice)

      %{
        index: index,
        id: choice.plan["id"],
        family: if(Directions.automatic?(ctx.draft), do: Candidates.family(dir), else: Candidates.focused_family(dir)),
        enabler: ctx.tree.nodes[dir[:enabler]]["name"],
        points: choice.budget.ascendancy,
        branches: branches,
        combat: FightReport.comparison(choice.encounter),
        beast_basis: get_in(choice.encounter, [:fight, :reservation, :beast_basis]),
        armament: Map.has_key?(dir, :armament),
        transfer: choice.companion_damage,
        skills: for(row <- choice.plan["skills"] || [], do: ctx.gems[row["id"]]["name"]),
        supports: support_names(choice, ctx.gems),
        swap: not is_nil(choice.swap),
        title: dir.title,
        branch: dir.branch,
        optional: choice.optional,
        uniques: uniques,
        priorities: for(w <- weights(choice.goal.weights), do: "#{w.label} #{w.value}/10"),
        passives: ordinary_passives(ctx.tree, choice.plan),
        branch_tips: branch_tips,
        references: references
      }
    end
  end

  defp support_names(choice, gems) do
    for row <- choice.plan["skills"] || [], key <- row["supports"] do
      host = gems[row["id"]]["name"]
      prefix = if choice.swap, do: skill_set(row["set"]) <> " · ", else: ""
      prefix <> host <> " · " <> gems[key]["name"]
    end
  end

  defp ordinary_passives(tree, plan) do
    for {set, nodes} <- Map.put(plan["sets"] || %{}, :shared, plan["allocated"]),
        {key, value} <- nodes,
        is_nil(tree.nodes[key]["ascendancyId"]),
        into: MapSet.new(),
        do: {set, key, value}
  end

  # Selection uses the original server ID even when a family moves or
  # the player is comparing a version other than its leading result.
  def groups(directions, index) do
    grouped = Enum.group_by(directions, & &1.family)
    selected = Enum.fetch!(directions, index)
    versions = grouped[selected.family]

    headers =
      for first <- Enum.uniq_by(directions, & &1.family) do
        dir = if first.family == selected.family, do: selected, else: first
        Map.put(dir, :count, length(grouped[first.family]))
      end

    versions = labels(versions)
    {headers, versions, differences(versions, selected)}
  end

  defp differences([], _), do: nil
  defp differences([%{id: key} | _], %{id: key}), do: nil

  defp differences([first | _], selected) do
    fields = [
      skills: "Skills",
      supports: "Supports",
      branches: "Ascendancy",
      uniques: "Uniques",
      priorities: "Tree priorities"
    ]

    lines =
      for {key, label} <- fields,
          before = first[key],
          after_change = selected[key],
          adds = after_change -- before,
          drops = before -- after_change,
          adds != [] or drops != [] do
        {label, adds, drops}
      end

    added = MapSet.size(MapSet.difference(selected.passives, first.passives))
    removed = MapSet.size(MapSet.difference(first.passives, selected.passives))

    combat = changes(first[:combat], selected[:combat])
    companions = companion_changes(first[:transfer], selected[:transfer])

    beast_changed =
      not is_nil(first[:beast_basis]) and not is_nil(selected[:beast_basis]) and
        first.beast_basis != selected.beast_basis

    if combat != [] or companions != [] or beast_changed or lines != [] or selected.swap != first.swap or
         first.points != selected.points or added + removed > 0 do
      %{
        title: first.label,
        combat: combat,
        companions: companions,
        beast_changed: beast_changed,
        added: added,
        removed: removed,
        references: Map.merge(first.references, selected.references),
        lines: lines,
        swap_changed: selected.swap != first.swap,
        points: first.points
      }
    end
  end

  defp changes(%{key: key, rows: first}, %{key: key, rows: second}) do
    for {{label, item, old}, {label, item, new}} <- Enum.zip(first, second),
        old != new and not is_nil(old) and not is_nil(new) do
      field =
        case item do
          :subtotal -> "Damage subtotal · "
          :damage -> "Player damage · "
          _ -> ""
        end

      "#{label} · #{field}#{old} → #{new}"
    end
  end

  defp changes(_, _), do: []

  defp average(transfer), do: Estimates.amount(transfer.average)

  def companion_summary(transfer) do
    source = if transfer.source == :displayed, do: "owned", else: "projected"
    "Companion attacks · +#{average(transfer)} average added damage (#{source})"
  end

  def transfer_notes(choice) do
    Yap.Explore.CharacterPlan.CompanionArms.notes(choice.companion_damage)
  end

  defp companion_changes(%{} = left, %{} = right) do
    for {label, first, second} <- [
          {"Average added per attack", average(left), average(right)},
          {"Main-hand Strength required", left.strength, right.strength},
          {"Strength from known sources", left.attributes.str, right.attributes.str},
          {"Life from known sources", left.life, right.life}
        ],
        first != second,
        do: "#{label} · #{first} → #{second}"
  end

  defp companion_changes(_, _), do: []

  defp labels([_]), do: []

  defp labels(versions) do
    parts = fn dir -> String.split(dir.title, " · ") end
    common = Enum.filter(parts.(hd(versions)), fn part -> Enum.all?(versions, &(part in parts.(&1))) end)

    enabler =
      Enum.find_value(versions, fn dir ->
        if dir.enabler in parts.(dir) and dir.enabler not in common, do: dir.enabler
      end)

    split = Enum.any?(versions, & &1.swap)
    shared = Enum.filter(hd(versions).uniques, fn name -> Enum.all?(versions, &(name in &1.uniques)) end)

    for dir <- versions do
      label =
        case parts.(dir) -- common do
          names when dir.armament and is_map(dir.transfer) ->
            access =
              case dir.transfer.access do
                :gloves -> "Treefingers"
                :passive -> "Giant’s Blood on tree"
                :ordinary -> "Without Giant’s Blood"
              end

            shared_access =
              Enum.any?(versions, fn other ->
                other.id != dir.id and other.title == dir.title and other[:transfer][:access] == dir.transfer.access
              end)

            parts = if shared_access, do: [access, hd(dir.skills)], else: [access]
            Enum.join(names ++ parts, " · ")

          [] when not dir.swap and split ->
            "Single set"

          [] when is_nil(dir.enabler) and is_binary(enabler) ->
            if enabler in dir.branches, do: "Standard", else: "Without " <> enabler

          [] when dir.uniques != [] ->
            case dir.uniques -- shared do
              [] -> "Standard"
              names -> Enum.join(names, ", ")
            end

          [] ->
            "No unique needed"

          rest ->
            Enum.join(rest, " · ")
        end

      Map.put(dir, :label, label)
    end
  end

  def skills(ctx, choice) do
    for {row, i} <- Enum.with_index(choice.plan["skills"] || []) do
      {role, reason} = purpose(choice.direction, ctx.gems[row["id"]], row["id"], i)

      %{
        skill: skill(ctx.gems[row["id"]], row["id"]),
        role: role,
        reason: reason,
        set: if(choice.swap, do: skill_set(row["set"])),
        required: row["id"] in ctx.draft.skills,
        supports: for(id <- row["supports"], do: skill(ctx.gems[id], id))
      }
    end
  end

  defp purpose(dir, gem, id, index) do
    cond do
      id in Composition.extra(dir) ->
        {role, reason} = Utility.describe(id)
        name = %{setup: "Setup", payoff: "Follow-up", buff: "Buff", defence: "Defence"}
        {Map.fetch!(name, role), reason}

      dir[:glory][:builder] == id ->
        {"Setup", "Build Glory with this attack."}

      dir[:glory][:charge][:skill] == id ->
        {"Follow-up", "Spend Frenzy Charges from Engage."}

      dir[:glory][:storm] == id ->
        {"Buff", "Spend Glory from Shocks to empower melee hits."}

      dir[:copy][:source] == {:skill, id} ->
        {"Setup", "Place this in the path of your shots."}

      dir[:copy][:payoff] == :copied_beam and id == "SkillGemLightningRod" ->
        {"Setup", "Place rods where the beams can reach them."}

      dir[:copy][:receiver][:payoff] == id ->
        {"Follow-up", "Detonate the clouds before they expire."}

      dir[:pair][:source] == id ->
        {"Setup", nil}

      dir[:pair][:payoff] == id ->
        {"Follow-up", nil}

      "Companion" in gem["tags"] ->
        {"Companion", nil}

      gem["kind"] == "spirit" ->
        {"Persistent skill", nil}

      index == 0 ->
        {"Main skill", nil}

      Enum.any?(gem["parts"], &("AppliesCurse" in &1["types"])) ->
        {"Curse", nil}

      true ->
        {"Secondary skill", nil}
    end
  end

  def composition(choice) do
    rows = choice.plan["skills"] || []
    supports = Enum.sum_by(rows, &length(&1["supports"]))
    notables = Enum.count(choice.branches, & &1.verified)
    skills = if length(rows) == 1, do: "1 skill", else: "#{length(rows)} skills"
    links = if supports == 1, do: "1 support", else: "#{supports} supports"
    picks = if notables == 1, do: "1 verified notable", else: "#{notables} verified notables"

    case rows do
      [] -> "Interaction only · Granted skills · " <> picks
      _ -> Enum.join([skills, links, picks], " · ")
    end
  end

  def socket_price(gem, encounter) do
    entries = get_in(encounter, [:fight, :reservation, :entries]) || []

    case Enum.find(entries, &(&1.name == gem.name)) do
      %{resolved: true, cost: cost} when gem.companion ->
        "#{cost} Spirit as entered"

      %{base: base, cost: cost, incomplete: false} when base == gem.spirit and base != cost ->
        "#{base} base Spirit · #{cost} in this plan"

      _ when is_integer(gem.spirit) ->
        "#{gem.spirit} base Spirit"

      _ ->
        "Check the cost in game"
    end
  end

  def reservation(cost, encounter) do
    placements =
      for %{key: :ballistas, facts: %{reserved: amount} = facts} when amount > 0 <- encounter[:results] || [], do: facts

    {price, unknown} =
      case {get_in(encounter, [:fight, :reservation]), placements} do
        {_, [%{spent: spent} | _]} ->
          # Placing a Ballista requires a settled budget for every other skill.
          {if(spent > 0, do: "#{spent} Spirit for other skills"), []}

        {%{spent: spent, unknown: unknown}, []} ->
          {if(spent > 0, do: "#{spent} Spirit in this plan"), unknown}

        {nil, []} ->
          {if(cost.base > 0, do: "#{cost.base} base Spirit"), cost.unknown}
      end

    parts = [
      price,
      if(placements != [], do: Enum.map_join(placements, " or ", &"#{&1.reserved} Spirit for #{&1.name}")),
      if(unknown != [], do: "Check Spirit for " <> Enum.join(unknown, ", ")),
      if(cost.life != [], do: "Check Life for " <> Enum.join(cost.life, ", "))
    ]

    case Enum.reject(parts, &is_nil/1) do
      [] -> nil
      costs -> Enum.join(costs, " · ")
    end
  end

  defp skill_set("all"), do: "Both sets"
  defp skill_set(set), do: "Set " <> Results.numeral(set)

  def targets(%{picker: picker, draft: draft}, choice) do
    for slot <- @slots, target = choice.plan["gear"][slot] do
      item = picker.items[target["item"]]
      interim = target["interim"]

      %{
        slot: slot,
        label: slot_name(slot, choice.swap),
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

  defp slot_name(slot, %{}) when slot in ~w(main1 main2 off1 off2) do
    Results.slot_name(slot) <> " · Set " <> Results.numeral(String.last(slot))
  end

  defp slot_name(slot, _), do: Results.slot_name(slot)

  def allocated(ctx, choice, set) do
    passives = Passives.context(ctx.tree, ctx.draft.class, choice.plan, choice.goal)

    choice.plan["allocated"]
    |> Map.merge(choice.plan["sets"][set] || %{})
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

  def preview(choice, inspected, index, focus, set) do
    JSON.encode!(%{
      direction: choice.plan["id"],
      plan: Map.take(choice.plan, ~w(allocated sets ascendancy)),
      set: set,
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

  def message(:database), do: "Couldn’t reach your account. Please try again."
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
  def message(:conditions), do: "Use 0–9999 Spirit and 0–1000000 enemy armour."
  def message(:mana), do: "Enter 1–999999 Mana and 0–99999 recovery per second."
  def message(:class), do: "Choose a class in this tree."
  def message(:ascendancy), do: "Choose an Ascendancy for this class."
  def message(:style), do: "Choose a play style before planning."
  def message(:weapon_choice), do: "Choose a weapon that fits your play style."
  def message(:form_choice), do: "Choose a form that fits your weapon and play style."

  def message(:style_conflict),
    do: "No verified setup fits these choices. Try a different weapon, play style or required skill."

  def message(:socket), do: "A required passive isn’t available. Check the Ascendancy or remove the passive."
  def message(:choice), do: "Choose a valid effect for this passive."
  def message(:limit), do: "There’s no room for all the required passives and mechanic sources. Remove a pin."
  def message(:priority), do: "Check that the goal fits this Ascendancy and its weight is between 1 and 10."
  def message(:skills), do: "Choose up to three compatible skills and check their support restrictions."

  def message(:support_limit),
    do: "Choose one to five supports per skill. A required combination may need more sockets."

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
  def message(:specialization), do: "No useful split between the two weapon trees fits this point allowance."
  def message(:unverified_item), do: "This item has unverified requirements. Remove it from required items."
  def message(:running), do: "You already have a search in progress."
  def message(:saving), do: "Another tab is saving this search. Wait for it to finish."
  def message(:discarded), do: "This search has ended or expired. Your choices are still here."
  def message(:expired), do: "This search is no longer available. Start a new search to try again."
  def message(:busy), do: "The search queue is full. Please try again in a moment."
  def message(:timeout), do: "The search reached its time limit. Try fewer pins."
  def message(:stale), do: "The preview or your equipment changed. Generate fresh directions before saving."
  def message(:name), do: "Enter a build name between 1 and 60 characters."
  def message(:catalogue), do: "The selected game data is unavailable. Try a different tree version."
  def message(:interrupted), do: "The search was interrupted. Try generating again."

  def message(reason) when reason in [:unmatched, :excluded_item, :required_item, :drop_only],
    do: ItemRules.message(reason)

  def message(_), do: "Couldn’t find a valid tree. Check required skills, passives and item rules."
end
