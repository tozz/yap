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
  sources and group repeated untraced stat IDs across those sources.
  Add --recommendations to show planning roles or the first blocking
  reason for every installed active skill, support and unique item.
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
        "    inputs traced #{inputs.traced}/#{inputs.total} · #{inputs.partial} partially traced sources"
      )
    end

    if report.pending == [] do
      for row <- Map.get(report, :recommendations, []) do
        decision = row.reason || Enum.join(row.roles, ", ")
        Mix.shell().info("  #{row.kind} · #{row.name} (#{row.key}) · #{decision}")
      end

      for held <- Enum.take(Map.get(report.validation, :held, []), 12) do
        Mix.shell().info("  Held · #{held.kind} · #{held.name} (#{held.key}) · #{held.validation}")
      end

      Mix.shell().info("Each capability counts a source once. An effect can have several capabilities.")
      Mix.shell().info("Use --json --details for individual effects or --gaps for repeated unrecognized stats.")

      for family <- Enum.take(Map.get(report, :families, []), 12) do
        Mix.shell().info("  Untraced · #{family.kind} · #{family.stat} · #{family.count} sources")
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
