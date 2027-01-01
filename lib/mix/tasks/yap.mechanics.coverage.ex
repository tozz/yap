defmodule Mix.Tasks.Yap.Mechanics.Coverage do
  use Mix.Task
  alias Yap.Calculations.Mechanics.{Catalogue, Coverage, Uses}

  @shortdoc "Report server-side mechanical coverage and changes between installed exports"
  @moduledoc """
  Compare the latest installed export with the preceding complete export.
  Use --version 1.0.0c to inspect a particular tree and its latest matching
  catalogues. Use --json to list changes, or --json --details to list every
  source and the capabilities of its effects. Add --gaps to group repeated
  unrecognized stat IDs on unmapped passives and primary supports.
  Add --queue to include unattributed inputs even on partially checked
  sources. Group repeated stat IDs by source kind and unresolved
  unique modifiers by item class and wording, ignoring roll amounts.
  Add --recommendations to show planning roles or the first blocking
  reason for each skill, support, unique, passive, Ascendancy and
  override. A planning role can coexist with unresolved inputs.
  Use --item-stats to download the pinned RePoE modifier descriptions
  for the selected export and its comparison export, if available.
  This optional review checks unresolved lines on matched uniques
  without a planning role. It never changes eligibility.
  Combine with --json to list matching modifier IDs, signed stat ranges,
  the lines they cover, outstanding grant counts and shared stat IDs.
  The comparison includes candidate changes behind unchanged item text.
  The recurring list groups complete matches by repeated stat ID.
  The recurring_review and passive_review lists identify items with
  no unresolved skill grants whose outstanding modifiers all have
  repeated IDs or existing passive mappings respectively.
  Each shared stat reports passive_keys for character totals and
  combat_mapping for effects that apply in an encounter.
  Use --json --queue for the complete review list. The
  report never includes raw scaling, account data or builds.
  """
  @requirements ["app.start"]

  @impl true
  def run(args) do
    {opts, []} =
      OptionParser.parse!(args,
        strict: [
          version: :string,
          json: :boolean,
          details: :boolean,
          gaps: :boolean,
          queue: :boolean,
          item_stats: :boolean,
          recommendations: :boolean
        ]
      )

    if opts[:json] do
      json(opts)
    else
      summary(report(opts))
    end
  end

  defp report(opts) do
    pins = Catalogue.pins()

    pin =
      Enum.find(pins, &(is_nil(opts[:version]) or &1.version == opts[:version])) ||
        Mix.raise("No matching installed tree.")

    Coverage.review(pin, Coverage.previous(pins, pin), opts)
  end

  # In development Ecto logs queries to stdout. Only quiet this task
  # while producing the JSON stream, leaving other processes untouched.
  defp json(opts) do
    previous = Logger.get_process_level(self())
    Logger.put_process_level(self(), :none)

    try do
      Mix.shell().info(JSON.encode!(report(opts)))
    after
      case previous do
        nil -> Logger.delete_process_level(self())
        level -> Logger.put_process_level(self(), level)
      end
    end
  end

  defp summary(report) do
    Mix.shell().info(Coverage.summary(report))

    for {kind, counts} <- Enum.sort(report.counts) do
      line = counts |> Enum.sort() |> Enum.map_join(", ", fn {name, n} -> "#{name} #{n}" end)
      coverage = Enum.map_join(Uses.all(), ", ", &"#{&1} #{report.capabilities[kind][&1]}")
      Mix.shell().info("  #{kind} · #{line}")
      Mix.shell().info("    #{coverage}")
      inputs = report.inputs[kind]

      Mix.shell().info(
        "    inputs traced #{inputs.traced}/#{inputs.total} · #{inputs.partial} partially traced sources · " <>
          "#{inputs.recommended_pending} recommended sources with gaps"
      )
    end

    if report.pending == [] do
      if stats = report[:item_stats] do
        s = stats.summary

        Mix.shell().info(
          "  Item review · #{s.total} unresolved lines · #{s.single} single modifier · #{s.same_stats} multiple with identical stats · " <>
            "#{s.ambiguous} conflicting · #{s.unmatched} unmatched"
        )

        Mix.shell().info(
          "  #{s.with_candidates} of #{s.excluded} excluded uniques with known bases have a candidate stat group. " <>
            "#{s.all_lines_matched} have one on every unresolved modifier line, including " <>
            "#{s.without_grant_gaps} with no unresolved skill grants."
        )

        Mix.shell().info(
          "  Of #{s.distinct_stats} stat IDs on those #{s.without_grant_gaps} items, #{length(stats.recurring)} repeat " <>
            "across #{s.recurring_items} items. These IDs cover every outstanding modifier on #{length(stats.recurring_review)} items."
        )

        Mix.shell().info(
          "  Across all candidates, #{s.shared_items} uniques share #{length(stats.shared)} stat IDs with skills, supports, passives or Ascendancies."
        )

        Mix.shell().info(
          "  #{s.mapped_stats} of these stat IDs have passive mappings on #{s.mapped_items} candidate items. " <>
            "#{s.combat_only_stats} apply only in encounters. " <>
            "#{length(stats.passive_review)} items have mappings for every unresolved line and no pending grants. " <>
            "Candidates do not establish an item link or authorize a recommendation."
        )

        if comparison = stats[:comparison] do
          sources = Enum.count(comparison.changes, & &1.source_changed)
          candidates = Enum.filter(comparison.changes, &(&1.lines != []))

          Mix.shell().info(
            "  #{comparison.compared} items in both reviews · #{sources} changed sources · " <>
              "#{length(candidates)} items with changed line matches · #{comparison.current_unpaired} unpaired here · " <>
              "#{comparison.previous_unpaired} unpaired previously"
          )

          for item <- candidates, not item.source_changed do
            Mix.shell().info("  Changed modifier candidates on an unchanged source · #{item.name} (#{item.key})")
          end
        end
      end

      for row <- Map.get(report, :recommendations, []) do
        decision = row.reason || Enum.join(row.roles, ", ")
        Mix.shell().info("  #{row.kind} · #{row.name} (#{row.key}) · #{decision}")
      end

      for held <- Enum.take(Map.get(report.validation, :held, []), 12) do
        Mix.shell().info("  Held · #{held.kind} · #{held.name} (#{held.key}) · #{held.validation}")
      end

      Mix.shell().info("Each capability counts a source once. An effect can have several capabilities.")
      Mix.shell().info("Use --json --details for individual effects or --gaps for repeated unrecognized stats.")

      # Show each source kind even when common display stats dominate
      # the raw count. Keep the full sorted inventory in the JSON report.
      families = report |> Map.get(:families, []) |> Enum.group_by(& &1.kind)

      for {kind, rows} <- Enum.sort(families),
          family <- rows |> Enum.sort_by(& &1.recommend, :desc) |> Enum.take(2) do
        scope = if family.item_class, do: "#{family.item_class} · ", else: ""

        Mix.shell().info(
          "  Untraced · #{kind} · #{scope}#{family.stat} · #{family.count} sources · #{family.recommend} used in planning"
        )
      end

      for row <- Enum.take(Map.get(report, :queue, []), 20) do
        issues = Enum.map_join(Enum.sort(row.pending), ", ", fn {reason, n} -> "#{reason} #{n}" end)
        Mix.shell().info("  #{row.kind} · #{row.name} (#{row.key}) · #{issues}")
      end

      for change <- Enum.take(report.regressions, 10), effect <- change.lost_effects do
        name = effect[:subject] || List.first(effect[:produces] || []) || effect.category
        Mix.shell().info("  #{change.name} (#{change.key}) · #{name} · lost #{Enum.join(effect.lost, ", ")}")
      end

      for gap <- Enum.take(Map.get(report, :gaps, []), 20) do
        Mix.shell().info(
          "  #{gap.kind} · #{gap.stat} · #{gap.count} sources · examples #{Enum.join(gap.samples, ", ")}"
        )
      end
    end
  end
end
