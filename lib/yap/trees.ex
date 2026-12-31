defmodule Yap.Trees do
  @moduledoc "Public, immutable passive trees. Only validated imports appear in the catalog."
  import Ecto.Query
  alias Yap.Repo
  alias Yap.Trees.{Graph, Importer, Native, Snapshot}

  @topic "trees:catalog"
  # First public release, 1.0.0c. Commits arrive newest first.
  @first_release ~U[2026-12-17 03:02:03Z]

  def subscribe, do: Phoenix.PubSub.subscribe(Yap.PubSub, @topic)
  def publish_catalog(event \\ :trees_changed), do: Phoenix.PubSub.broadcast(Yap.PubSub, @topic, event)

  def versions do
    Repo.all(
      from s in Snapshot,
        order_by: [desc: s.published_at, desc: s.revision],
        select: map(s, [:version, :revision, :published_at])
    )
  end

  def asset(revision, field, version \\ "3")

  def asset(revision, :choices, version) do
    case fetch(revision) do
      {:ok, tree} ->
        # Older immutable URLs predate the extra skill descriptions.
        choices =
          case version do
            "3" -> tree.choices
            _ -> Map.delete(tree.choices, "grantTabs")
          end

        JSON.encode!(%{revision: revision, choices: choices})

      :error ->
        nil
    end
  end

  def asset(revision, field, _version) when field in [:graph, :skills] do
    Repo.one(from s in Snapshot, where: s.revision == ^revision, select: field(s, ^field))
  end

  # One read-only graph per opened revision, shared by LiveViews rather than
  # carrying thousands of nodes in each socket. Unknown keys never enter the cache.
  def fetch(revision) when is_binary(revision) and byte_size(revision) == 40 do
    key = planner_key(revision)

    case :persistent_term.get(key, nil) do
      nil ->
        with {:ok, tree} <- snapshot(revision) do
          # Concurrent reads publish identical data. Keep native references
          # separate so a new resource never displaces the shared maps.
          :persistent_term.put(key, Map.put(tree, :graph_key, graph_key(revision)))
          {:ok, :persistent_term.get(key)}
        end

      tree ->
        {:ok, tree}
    end
  end

  def fetch(_), do: :error

  defp planner_key(revision), do: {__MODULE__, :planner, 4, revision}
  defp graph_key(revision), do: {__MODULE__, :graph, 1, revision}

  @doc false
  def clear_cache(revision) do
    :persistent_term.erase(planner_key(revision))
    :persistent_term.erase(graph_key(revision))
  end

  # Never trust a revision alone. Offline inputs and modified trees
  # must not accidentally borrow an index for different socket rules.
  @doc false
  def native_graph(tree, nodes \\ %{})

  # Entwined Realities needs the Elixir rules for buying and bridging
  # isolated sockets. Skip the native profile before preparing its mask.
  def native_graph(%{choices: %{"entwined" => %{"key" => key}}}, nodes) when is_map_key(nodes, key), do: nil

  def native_graph(%{graph_key: key, revision: revision, nodes: nodes, links: links, choices: choices} = tree, _) do
    case :persistent_term.get(planner_key(revision), nil) do
      %{graph_key: ^key, nodes: ^nodes, links: ^links, choices: ^choices} -> Native.fetch(tree)
      _ -> nil
    end
  end

  def native_graph(_, _), do: nil

  @doc "Read a tree for offline review without populating the planner cache."
  def snapshot(revision) do
    case asset(revision, :graph) do
      nil -> :error
      graph -> {:ok, decode!(graph)}
    end
  end

  @doc false
  def decode!(graph), do: graph |> :zlib.gunzip() |> JSON.decode!() |> index()

  defp index(%{"nodes" => nodes, "classes" => classes, "schema" => 2} = graph) do
    %{
      nodes: nodes,
      choices: choices(graph),
      grants: graph["grants"] || %{},
      links: Graph.links(nodes),
      classes: Map.new(classes, &{&1["name"], &1}),
      version: graph["version"],
      revision: graph["revision"],
      limits: graph["limits"]
    }
  end

  defp choices(%{"choices" => choices}), do: choices

  # Both bundled releases predate the optional effects in the importer.
  defp choices(%{"revision" => revision}) do
    file = Application.app_dir(:yap, "priv/trees/#{revision}-choices.json")
    %{"revision" => ^revision, "choices" => choices} = file |> File.read!() |> JSON.decode!()
    choices
  end

  def sync!(opts \\ []) do
    source = Keyword.get(opts, :source, Importer)
    commits = Stream.take_while(source.commits!(), &(DateTime.compare(&1.published_at, @first_release) != :lt))
    known = MapSet.new(versions(), & &1.revision)

    missing =
      if opts[:history] do
        Stream.reject(commits, &MapSet.member?(known, &1.revision))
      else
        Stream.take_while(commits, &(not MapSet.member?(known, &1.revision)))
      end

    {installed, rejected} =
      Enum.reduce(missing, {[], []}, fn meta, {installed, rejected} ->
        case install(source, meta) do
          :installed -> {[meta | installed], rejected}
          :known -> {installed, rejected}
          {:invalid, reason} -> {installed, ["#{meta.revision} — #{reason}" | rejected]}
        end
      end)

    case rejected do
      [] ->
        Enum.reverse(installed)

      failures ->
        raise Importer.InvalidExportError,
              "Imported #{length(installed)} valid revisions. Rejected #{Enum.join(Enum.reverse(failures), ", ")}"
    end
  end

  # Concurrent servers can discover the same SHA. Only the server that
  # inserted a complete snapshot should publish a catalog change.
  defp install(source, meta) do
    snapshot = source.download!(meta)
    fields = Map.take(snapshot, Snapshot.__schema__(:fields))

    case Repo.insert_all(Snapshot, [fields], on_conflict: :nothing, conflict_target: :revision) do
      {1, _} ->
        publish_catalog()
        :installed

      {0, _} ->
        :known
    end
  rescue
    error in Importer.InvalidExportError -> {:invalid, String.slice(error.message, 0, 240)}
  end
end
