defmodule Mix.Tasks.Yap.Trees.Sync do
  use Mix.Task
  @shortdoc "Fetch and validate new PoE 2 exports"
  @moduledoc """
  Fetch the latest GGG export and any missed revisions since last sync.
  Use --history to fill gaps in the supported exports back to 1.0.0c.
  Also check for gem and gear releases and missing artwork for all installed patches.
  Published data and pictures are never replaced.
  """
  @requirements ["app.start"]

  @impl true
  def run(args) do
    {opts, []} = OptionParser.parse!(args, strict: [history: :boolean])

    results = [
      sync("tree", fn -> Yap.Trees.sync!(opts) end),
      sync("gem", &Yap.Gems.sync!/0),
      sync("gem scaling", &Yap.Gems.Scaling.sync!/0),
      sync("gear", &Yap.Gear.sync!/0),
      sync("gem artwork", &Yap.Gems.Icons.sync!/0),
      sync("gear artwork", &Yap.Gear.Artwork.sync!/0)
    ]

    if :error in results, do: Mix.raise("One or more imports failed. Previously installed revisions remain available.")
  end

  defp sync(label, import_data) do
    records = import_data.()
    Mix.shell().info("Imported #{length(records)} #{label} revisions")
  rescue
    error ->
      Mix.shell().error("#{label} refresh failed. #{Exception.message(error)}")
      :error
  end
end
