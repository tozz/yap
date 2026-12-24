defmodule Mix.Tasks.Yap.Trees.Sync do
  use Mix.Task
  @shortdoc "Fetch and validate new PoE 2 exports"
  @moduledoc """
  Fetch the latest GGG export and any missed revisions since last sync.
  Use --history to fill gaps in the supported exports back to 1.0.0c.
  Existing snapshots are never modified.
  """
  @requirements ["app.start"]

  @impl true
  def run(args) do
    {opts, []} = OptionParser.parse!(args, strict: [history: :boolean])
    trees = Yap.Trees.sync!(opts)
    Mix.shell().info("Imported #{length(trees)} tree revisions")
  end
end
