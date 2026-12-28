defmodule Yap.Gear.Picker do
  @moduledoc """
  Public, display-only projections of equipment. Keep the catalogue and its
  numeric data on the server. A picker page contains names and artwork. Only
  selected targets need descriptions and their allowed priority labels.
  """
  alias Yap.{GameData, Gear, Gems}
  alias Yap.Gear.Equipment
  import Yap.GameData, only: [plain: 1]

  @page_size 30
  @hands ~w(main1 main2 main3)
  @offhands ~w(off1 off2 off3)
  @names %{
    "CrestShield" => "Crest Shield",
    "TowerShield" => "Tower Shield",
    "Warstaff" => "Quarterstaff",
    "TrapTool" => "Trap",
    "LifeFlask" => "Life Flask",
    "ManaFlask" => "Mana Flask",
    "UtilityFlask" => "Charm",
    "Focii" => "Focus"
  }

  def fetch(version, revision) do
    with {:ok, catalogue} <- Gear.fetch(revision),
         true <- GameData.patch(version) == catalogue["patch"] do
      key = {__MODULE__, revision}
      # A catalogue is immutable, but the display index may change during
      # a hot code reload. Replace the stale projection in the same slot.
      code = __MODULE__.module_info(:md5)

      case :persistent_term.get(key, nil) do
        {^code, picker} ->
          {:ok, picker}

        _ ->
          :persistent_term.put(key, {code, index(catalogue)})
          {_, picker} = :persistent_term.get(key)
          {:ok, picker}
      end
    else
      _ -> :error
    end
  end

  @doc "Disambiguate same-name bases by their granted skills in private equipment views."
  def inventory(version, revision, gem_revision \\ nil) do
    with {:ok, picker} <- fetch(version, revision) do
      # Some bases share their name, art and level. Keep the immutable Gear
      # index independent of the gem snapshot used for these display names.
      gems = gem_revision || picker.repoe_revision
      ids = picker.variant_skills |> Map.values() |> Enum.concat() |> Enum.uniq()
      skills = if gems, do: Gems.Scaling.fetch(gems, ids), else: %{}

      items =
        for {id, grants} <- picker.variant_skills,
            item = picker.items[id],
            names = Enum.map(grants, &Gems.Scaling.skill_name(skills[&1])),
            Enum.all?(names, &is_binary/1),
            into: picker.items do
          label = Enum.join(names, ", ")
          summary = item.summary
          detail = subtitle([summary.detail, label])
          variant = subtitle([summary.variant, label])

          descriptions =
            for {name, skill} <- Enum.zip(names, grants),
                effect <- skills[skill]["effects"],
                %{"display_name" => ^name, "description" => text} <- [effect["active_skill"]],
                is_binary(text) and text != "",
                into: %{},
                do: {name, GameData.plain(text)}

          summary = Map.merge(summary, %{detail: detail, variant: variant, granted_skills: descriptions})
          {id, %{item | summary: summary, search: search_text(item, label)}}
        end

      {:ok, %{picker | items: items}}
    end
  end

  def search(picker, params, allowed \\ nil)

  def search(picker, %{"slot" => slot, "query" => query, "kind" => kind, "offset" => offset}, allowed)
      when is_binary(query) and byte_size(query) <= 320 and kind in ~w(all rare unique) and
             is_integer(offset) and offset >= 0 do
    words = search_terms(query)
    phrase = Enum.join(words, " ")

    results =
      for {id, item} <- picker.items,
          if(allowed, do: allowed.(item, slot), else: slot in item.slots),
          kind == "all" or kind == "unique" == unique?(id),
          matches?(item.search, words) do
        item
      end

    page =
      results
      |> Enum.sort_by(&rank(&1, phrase))
      |> Enum.slice(offset, @page_size)
      |> Enum.map(& &1.summary)

    %{items: page, total: length(results)}
  end

  def search(_, _, _), do: %{error: :invalid}

  @doc "Use the same catalogue fields and word matching for a privately named item."
  def search_terms(text), do: text |> normalize() |> String.split()
  def search_text(item, label), do: item.search <> " " <> normalize(label)
  def matches?(search, words), do: Enum.all?(words, &String.contains?(search, &1))

  # Enter chooses the first result. Exact names come before a unique
  # whose base matches, even when the unique sorts earlier alphabetically.
  defp rank(item, ""), do: item.order

  defp rank(%{order: {_, name, _} = order}, phrase) do
    score =
      cond do
        name == phrase -> 0
        name == "any " <> phrase -> 1
        String.starts_with?(name, phrase) -> 2
        String.contains?(name, phrase) -> 3
        true -> 4
      end

    {score, order}
  end

  defp normalize(text) do
    text
    |> String.downcase()
    |> String.normalize(:nfd)
    |> String.replace(~r/[\p{M}'’]/u, "")
  end

  def details(picker, %{"items" => ids} = params) when is_list(ids) and length(ids) in 1..64 do
    with true <- Enum.all?(ids, &(is_binary(&1) and byte_size(&1) <= 512)),
         {:ok, source} <- source(params["from"], picker) do
      items =
        Map.new(ids, fn id ->
          item = resolve(id, source, picker)
          {id, display_details(item, picker.repoe_revision)}
        end)

      %{revision: picker.revision, version: picker.version, items: items}
    else
      _ -> %{error: :invalid}
    end
  end

  def details(_, _), do: %{error: :invalid}

  def effect_tips(item, gems) do
    grants =
      for "Grants Skill: " <> grant <- item.effects,
          name = String.replace(grant, ~r/^Level (?:\(\d+-\d+\)|\d+) /, ""),
          name != "",
          text = Gems.Scaling.grant_description(gems, name, item.class) || trigger_text(item.effects, name),
          uniq: true do
        {name, name <> "\n" <> text}
      end

    for line <- item.effects,
        {name, tip} <- grants,
        String.contains?(line, name),
        Regex.match?(~r/(?<!\w)#{Regex.escape(name)}(?!\w)/u, line),
        reduce: %{} do
      tips -> Map.update(tips, line, tip, &(&1 <> "\n\n" <> tip))
    end
  end

  # Some triggered skills (Mountain's Wake) have no description. Use the
  # item's own cost and matching gain lines, without inferring any effects.
  defp trigger_text(effects, name) do
    trigger = ~r/^Consume \d+ (.+) to Trigger #{Regex.escape(name)}(?!\w)/u

    with line when is_binary(line) <- Enum.find(effects, &Regex.match?(trigger, &1)),
         [_, resource] <- Regex.run(trigger, line) do
      gain = ~r/^Gain \d+ #{Regex.escape(resource)}(?!\w)/u
      gains = Enum.filter(effects, &Regex.match?(gain, &1))
      Enum.join(gains ++ [line], "\n")
    end
  end

  defp display_details(nil, _), do: nil

  defp display_details(item, gems) do
    details = Map.merge(item.summary, %{stats: item.stats, slots: item.slots, effects: item.effects})
    tips = effect_tips(item, gems)
    details = if tips == %{}, do: details, else: Map.put(details, :effect_tips, tips)

    case item.unique_name do
      nil -> details
      name -> Map.put(details, :unique_name, name)
    end
  end

  defp source(nil, _), do: {:ok, nil}
  defp source(revision, %{revision: revision}), do: {:ok, nil}
  defp source(revision, _), do: Gear.fetch(revision)

  @doc "Resolve an exact item across exports only when both sides identify one variant."
  def equivalent(picker, %{revision: same}, id) when picker.revision == same, do: picker.items[id]

  def equivalent(picker, previous, "unique:" <> key = id) do
    with {:ok, catalogue} <- Gear.fetch(previous.revision),
         %{} = item <- catalogue["uniques"][key],
         [^id] <- previous.variants[identity(item)] do
      resolve(id, catalogue, picker)
    else
      _ -> nil
    end
  end

  def equivalent(picker, previous, "base:" <> _ = id) do
    if Map.has_key?(previous.items, id), do: picker.items[id]
  end

  def equivalent(_, _, _), do: nil

  # The numeric row index of a unique may move across exports. Never
  # substitute another variant, even when it shares the same name.
  defp resolve("unique:" <> key, %{"uniques" => uniques}, picker) do
    with %{} = item <- uniques[key],
         [id] <- Map.get(picker.variants, identity(item), []) do
      picker.items[id]
    else
      _ -> nil
    end
  end

  defp resolve(id, _, picker), do: picker.items[id]

  defp identity(item), do: {item["game_id"], item["visual_id"]}

  defp index(catalogue) do
    bases = catalogue["bases"]
    uniques = catalogue["uniques"]
    revision = catalogue["revision"]
    classes = Enum.group_by(bases, fn {_, base} -> base["item_class"] end)
    base_variants = variant_labels(bases)
    unique_variants = variant_labels(uniques)
    word_counts = Enum.frequencies_by(uniques, fn {_, item} -> item["game_id"] end)

    pools =
      bases
      |> Enum.uniq_by(fn {_, base} -> base["pool"] end)
      |> Map.new(fn {id, base} -> {base["pool"], priorities(catalogue, id)} end)

    types =
      for {class, entries} <- classes,
          {_, sample} = Enum.min_by(entries, fn {id, item} -> {item["drop_level"], id} end),
          slots = slots(class, sample),
          slots != [] do
        stats =
          entries
          |> Enum.uniq_by(fn {_, base} -> base["pool"] end)
          |> Enum.reduce(%{}, fn {_, base}, all -> Map.merge(all, pools[base["pool"]]) end)

        item = summary("type:" <> class, "Any " <> label(class), "Any base", icon(revision, sample))
        entry(item, class, slots, stat_labels(stats), [])
      end

    labels = Map.new(pools, fn {pool, stats} -> {pool, stat_labels(stats)} end)

    exact =
      for {id, base} <- bases, class = base["item_class"], slots = slots(class, base), slots != [] do
        level = get_in(base, ["requirements", "level"])
        detail = subtitle([label(class), level_label(level), base_variants[id]])

        effects =
          for mod <- base["implicits"],
              text = catalogue["mods"][mod]["text"],
              is_binary(text) and text != "",
              do: plain(text)

        item = summary("base:" <> id, base["name"], detail, icon(revision, base), base_variants[id])
        entry(item, class, slots, labels[base["pool"]], effects)
      end

    # A missing base is expected for unmatched or ambiguous uniques.
    # Bind it in the generator so nil doesn't filter out the record.
    unique =
      for {id, item} <- uniques,
          base <- [bases[item["base"]]],
          class = unique_class(base, item),
          slots = slots(class, base),
          slots != [] do
        detail =
          subtitle([
            (base && base["name"]) || label(class),
            level_label(max(item["required_level"] || 0, base["requirements"]["level"] || 0)),
            unique_variants[id],
            if(is_nil(base), do: "Unverified base")
          ])

        effects = Enum.map(item["effects"] || [], &plain/1)
        unique = summary("unique:" <> id, item["name"], detail, icon(revision, item), unique_variants[id])

        # RePoE's id comes from Words.Text. The displayed Words.Text2
        # can change independently. A shared key can't identify a variant.
        word = item["game_id"]
        unique_name = if word_counts[word] == 1, do: word
        entry(unique, class, slots, %{}, effects, unique_name)
      end

    variants = Enum.group_by(uniques, fn {_, item} -> identity(item) end, fn {id, _} -> "unique:" <> id end)
    items = Map.new(types ++ exact ++ unique)

    variant_skills =
      for id <- Map.keys(base_variants),
          key = "base:" <> id,
          Map.has_key?(items, key),
          [_ | _] = grants <- [bases[id]["skills_granted"]],
          into: %{},
          do: {key, grants}

    %{
      revision: revision,
      version: catalogue["version"],
      repoe_revision: catalogue["repoe_revision"],
      items: items,
      variants: variants,
      variant_skills: variant_skills
    }
  end

  defp summary(id, name, detail, icon, variant \\ nil) do
    summary = %{id: id, name: name, detail: detail, icon: icon}
    if variant, do: Map.put(summary, :variant, variant), else: summary
  end

  defp entry(%{id: id, name: name, detail: detail} = summary, class, slots, stats, effects, unique_name \\ nil) do
    order = {not String.starts_with?(id, "type:"), normalize(name), id}

    {id,
     %{
       order: order,
       search: normalize(name <> " " <> detail <> " " <> label(class)),
       class: class,
       summary: summary,
       unique_name: unique_name,
       stats: stats,
       effects: effects,
       slots: slots
     }}
  end

  defp unique?("unique:" <> _), do: true
  defp unique?(_), do: false

  defp icon(revision, item) do
    key = Base.url_encode64(item["art"], padding: false)
    "/gear/#{revision}/icons/#{key}.webp"
  end

  defp label(class), do: Map.get(@names, class, class)
  defp subtitle(parts), do: parts |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  defp level_label(value) when is_integer(value) and value > 0, do: "Level #{value}"
  defp level_label(_), do: nil

  defp variant_labels(items) do
    names = Enum.group_by(items, fn {_, item} -> item["name"] end, &elem(&1, 0))

    for {_, [_, _ | _] = ids} <- names,
        sorted = Enum.sort_by(ids, &{items[&1]["visual_id"], &1}),
        {id, n} <- Enum.with_index(sorted, 1),
        into: %{} do
      {id, "Variant #{n}"}
    end
  end

  # When a unique has no verified base, retain its family. Only narrow the
  # search class where the export explicitly identifies the subtype.
  defp unique_class(%{"item_class" => class}, _), do: class
  defp unique_class(nil, %{"item_class" => "Flask", "visual_id" => "FourUniqueLifeFlask" <> _}), do: "LifeFlask"
  defp unique_class(nil, %{"item_class" => "Flask", "visual_id" => "FourUniqueManaFlask" <> _}), do: "ManaFlask"

  defp unique_class(nil, %{"item_class" => class, "visual_id" => visual, "art" => art})
       when class in ~w(Sword Mace Axe) do
    Enum.find_value(["One", "Two"], class, fn hands ->
      if String.starts_with?(visual, "FourUnique#{hands}Hand#{class}") and
           String.contains?(art, "/#{hands}HandWeapons/#{hands}Hand#{class}s/") do
        "#{hands} Hand #{class}"
      end
    end)
  end

  defp unique_class(nil, item), do: item["item_class"]

  # These are independent guide targets. Some placements need a passive
  # (e.g. Giant's Blood). Explore verifies actual pairings against the tree.
  defp slots("LifeFlask", _), do: ["life"]
  defp slots("ManaFlask", _), do: ["mana"]

  defp slots(class, base) when is_map(base) and class in ["Two Hand Mace", "Two Hand Sword", "Two Hand Axe"],
    do: @hands ++ @offhands

  defp slots(class, base) do
    case Equipment.slot(Equipment.family(class)) do
      "weapon" ->
        if class in ~w(Sceptre Wand Spear Claw Dagger Flail) or String.starts_with?(class, "One Hand ") or
             (base != nil and "onehand" in base["tags"]) do
          @hands ++ @offhands
        else
          @hands
        end

      "offhand" ->
        @offhands

      "ring" ->
        ~w(ring1 ring2)

      "charm" ->
        ~w(charm1 charm2 charm3)

      slot when slot in ~w(jewel flask) ->
        []

      slot ->
        [slot]
    end
  end

  defp priorities(catalogue, id) do
    {:ok, entries} = Gear.ordinary_modifiers(catalogue, id)

    entries
    |> Enum.uniq_by(fn {_, mod} -> mod["type"] end)
    |> Map.new(fn {_, mod} -> {mod["type"], {priority(mod["text"]), mod["generation_type"]}} end)
  end

  defp stat_labels(stats) do
    counts = Enum.frequencies_by(stats, fn {_, {label, _}} -> label end)

    Map.new(stats, fn {type, {label, kind}} ->
      if counts[label] > 1 and kind in ~w(prefix suffix) do
        {type, "#{label} (#{kind})"}
      else
        {type, label}
      end
    end)
  end

  # Show the stat shared by all tiers, without suggesting a particular roll.
  defp priority(text) do
    text
    |> plain()
    |> String.replace(~r/[+-]?(?:\([-\d.]+\)|\d+(?:\.\d+)?)%?/, "#")
    |> String.replace(~r/^Adds # to # /im, "Added ")
    |> String.replace("# to # added", "added")
    |> String.replace("have # to ", "have ")
    |> String.replace("# of ", "a portion of ")
    |> String.replace(~r/^# (?:to )?/im, "")
    |> String.replace("\n", " + ")
    |> String.replace("# ", "")
    |> String.replace_prefix("a portion of ", "")
    |> String.replace(~r/^[a-z]/, &String.upcase/1)
  end
end
