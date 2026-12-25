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
      %{name: c["name"], start: c["start"], ascendancies: Enum.map(c["ascendancies"], &%{id: &1["id"]})}
    end

  nodes = Map.take(data["nodes"], Map.keys(tree["nodes"]))

  same_nodes? = Enum.all?(nodes, fn {key, node} -> node["id"] == tree["nodes"][key]["id"] end)

  unless map_size(nodes) == map_size(tree["nodes"]) and same_nodes? do
    raise "Wrong export for #{revision}"
  end

  choices = Yap.Trees.Choices.extract!(nodes, roster)
  File.write!("priv/trees/#{revision}-choices.json", :json.format(%{"revision" => revision, "choices" => choices}))
end
