# elixir -r lib/yap/trees/graph.ex -r lib/yap/trees/choices.ex scripts/choices.exs PATH
# PATH contains <revision>-data.json from each corresponding GGG export.
# Keep the already published passives.json URLs byte-for-byte immutable.
[directory] = System.argv()

for file <- Path.wildcard("priv/trees/*.json.gz") do
  tree = file |> File.read!() |> :zlib.gunzip() |> JSON.decode!()
  revision = tree["revision"]
  data = directory |> Path.join("#{revision}-data.json") |> File.read!() |> JSON.decode!()

  roster =
    for c <- tree["classes"] do
      ascendancies = for a <- c["ascendancies"], do: %{id: a["id"], overrides: a["overrides"] || %{}}
      %{name: c["name"], start: c["start"], overrides: c["overrides"], ascendancies: ascendancies}
    end

  nodes = Map.take(data["nodes"], Map.keys(tree["nodes"]))

  # Rules such as Entwined Realities can change without a new passive ID.
  same_nodes? =
    Enum.all?(nodes, fn {key, node} ->
      frozen = tree["nodes"][key]
      node["id"] == frozen["id"] and node["stats"] == frozen["stats"]
    end)

  unless map_size(nodes) == map_size(tree["nodes"]) and same_nodes? do
    raise "Wrong export for #{revision}"
  end

  choices = Yap.Trees.Choices.extract!(nodes, roster, Yap.Trees.Choices.overrides(data))
  File.write!("priv/trees/#{revision}-choices.json", :json.format(%{"revision" => revision, "choices" => choices}))
end
