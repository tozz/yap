defmodule YapWeb.GameTips do
  @moduledoc """
  Display text for the planner's shared hover and Alt-click inspection.
  Only send the description of a displayed reference. Skill calculations,
  internal game IDs and the rest of the catalogue stay out of the markup.
  """
  use Phoenix.Component
  alias Yap.{Gear, Gems}

  def lines(parts) do
    parts |> List.flatten() |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq() |> Enum.join("\n")
  end

  # A build without sockets can still have a skill suggestion. Match the
  # exact gear snapshot used by Calculations.prepare/3 in that case.
  def revision(%{plan: %{"gem_revision" => revision}}) when is_binary(revision), do: revision

  def revision(%{revision: revision}) do
    case Gear.fetch(revision) do
      {:ok, gear} -> gear["repoe_revision"]
      :error -> nil
    end
  end

  def gem(%{"name" => name} = gem) do
    kind =
      case gem do
        %{"lineage" => true} -> "Lineage support"
        %{"kind" => "support"} -> "Support · Tier #{gem["level"]}"
        %{"kind" => "spirit"} -> "Spirit · Level #{gem["level"]}"
        _ -> "Skill · Level #{gem["level"]}"
      end

    cost =
      case gem["spirit"] do
        "variable" -> " · Spirit varies by level"
        amount when is_integer(amount) and amount > 0 -> " · #{amount} Spirit"
        _ -> ""
      end

    lines([name, kind <> cost, Enum.join(gem["tags"], " · "), gem["description"]])
  end

  # The public catalogue is cached by immutable revision. Some reports
  # carry display names only. Never guess between same-name variants.
  def gem(revision, key) when is_binary(key) do
    with {:ok, %{"gems" => gems}} <- Gems.fetch(revision),
         %{} = entry <- gems[Path.basename(key)] || named(gems, key) do
      gem(entry)
    else
      _ -> nil
    end
  end

  def gem(_, _), do: nil

  def with_gems(tips, revision, keys) do
    case Gems.fetch(revision) do
      {:ok, %{"gems" => gems}} ->
        for key <- Enum.uniq(keys), entry = gems[key], into: tips do
          {entry["name"], gem(entry)}
        end

      _ ->
        tips
    end
  end

  def with_grant(tips, revision, name, class) do
    case Gems.Scaling.grant_description(revision, String.replace(name, "’", "'"), class) do
      nil -> tips
      text -> Map.put(tips, name, lines([name, text]))
    end
  end

  def option(label, value, tip), do: [key: label, value: value, data: [game_tip: tip]]

  def gem_options(revision, options) do
    for {label, key} <- options, do: option(label, key, gem(revision, key))
  end

  def item(%{granted_skills: skills}, text) do
    inline(text, Map.new(skills, fn {name, description} -> {name, lines([name, description])} end))
  end

  def item(_, text), do: text

  def linked(revision, rows) do
    case Gems.fetch(revision) do
      {:ok, %{"gems" => gems}} ->
        for row <- rows, key <- [row["id"] | row["supports"]], entry = gems[key], do: {entry["name"], gem(entry)}

      :error ->
        []
    end
  end

  # Reports sometimes mention several effects in the same sentence. Only
  # link complete, unambiguous names supplied by the displayed build. This
  # runs on planner copy, never on a player's notes or item labels.
  def inline(nil, _), do: nil

  def inline(text, tips) do
    names = for {name, tip} <- tips, tip && name != "" && String.contains?(text, name), do: name

    case names do
      [] ->
        text

      names ->
        alternatives = names |> Enum.sort_by(&byte_size/1, :desc) |> Enum.map_join("|", &Regex.escape/1)
        pattern = ~r/(?<!\w)(?:#{alternatives})(?!\w)/u

        pattern
        |> Regex.split(text, include_captures: true, trim: true)
        |> Enum.map(&fragment(&1, tips[&1]))
    end
  end

  # Join safe spans and ordinary text without introducing template whitespace
  # before punctuation. Phoenix escapes each plain text fragment on output.
  defp fragment(text, nil), do: text

  defp fragment(text, tip) do
    assigns = %{text: text, tip: tip}
    Phoenix.HTML.html_escape(~H|<span data-game-tip={@tip}>{@text}</span>|)
  end

  defp named(gems, name) do
    case for({_, %{"name" => ^name} = entry} <- gems, do: entry) do
      [one] -> one
      _ -> nil
    end
  end

  attr :names, :list, required: true
  attr :revision, :string, required: true
  attr :separator, :string, default: " · "
  attr :extra, :map, default: %{}

  def names(assigns) do
    entries = for name <- assigns.names, do: {name, assigns.extra[name] || gem(assigns.revision, name)}
    assigns = assign(assigns, :entries, entries)
    ~H|{labels(@entries, @separator)}|
  end

  def labels(entries, separator \\ ", ") do
    Enum.map_intersperse(entries, separator, fn {name, tip} -> fragment(name, tip) end)
  end
end
