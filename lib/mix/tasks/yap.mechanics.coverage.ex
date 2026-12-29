defmodule Mix.Tasks.Yap.Mechanics.Coverage do
  use Mix.Task
  alias Yap.Calculations.Mechanics.{Catalogue, Coverage}

  @shortdoc "Report server-side mechanical coverage and changes between installed exports"
  @moduledoc """
  Compare the latest installed export with the preceding complete export.
  Use --version 1.0.0c to inspect a particular tree and its latest matching
  catalogues. Use --json to list changes, or --json --details to list every
  source. The report never includes raw scaling, account data or builds.
  """
  @requirements ["app.start"]

  @impl true
  def run(args) do
    {opts, []} = OptionParser.parse!(args, strict: [version: :string, json: :boolean, details: :boolean])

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
      Mix.shell().info("  #{kind} · #{line}")
    end

    Mix.shell().info("Use --json --details for source identities. An indexed source can still have unmodelled effects.")
  end
end
