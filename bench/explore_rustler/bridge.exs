# Loaded only by run.exs in its disposable Mix VM. No application module
# references Rustler and no compiled YAP file is written or replaced on disk.
unless Mix.env() == :test and Application.fetch_env!(:yap, Yap.Repo)[:pool] == Ecto.Adapters.SQL.Sandbox do
  raise "Run this benchmark under MIX_ENV=test with the SQL sandbox"
end

defmodule ExploreBench.Native do
  @on_load :load
  def load do
    path = Path.expand("target/release/libyap_explore_bench", __DIR__)

    if match?({:unix, :darwin}, :os.type()) do
      File.cp!(path <> ".dylib", path <> ".so")
    end

    :erlang.load_nif(String.to_charlist(path), 0)
  end

  def graph(_rows), do: :erlang.nif_error(:nif_not_loaded)
  def allowed(_graph, _keys), do: :erlang.nif_error(:nif_not_loaded)
  def profile(_allowed, _scores), do: :erlang.nif_error(:nif_not_loaded)
  def reachable(_graph, _roots, _nodes), do: :erlang.nif_error(:nif_not_loaded)
  def branches(_profile, _roots, _nodes, _limit), do: :erlang.nif_error(:nif_not_loaded)
  def grow(_profile, _roots, _nodes, _bounds), do: :erlang.nif_error(:nif_not_loaded)
end

defmodule ExploreBench.Bridge do
  alias ExploreBench.Native
  alias Yap.Calculations.Routes

  def install(tree) do
    :ets.new(__MODULE__, [:named_table, :public, :set, write_concurrency: true])
    mode(:elixir)
    {us, graph} = :timer.tc(fn -> prepare(tree) end)
    true = is_reference(graph)
    IO.puts("Graph prep #{us} us for #{map_size(tree.nodes)} nodes on #{tree.version}")
    :persistent_term.put({__MODULE__, tree.revision}, graph)

    previous = Code.compiler_options(ignore_module_conflict: true)

    try do
      wrap("lib/yap/calculations/branches.ex", :options, 5)
      wrap("lib/yap/calculations/completion.ex", :grow, 7)
      wrap("lib/yap/builds/allocation.ex", :reachable, 4)
    after
      Code.compiler_options(previous)
    end
  end

  # Keep the original clauses (including base cases) in place. Wrap just
  # the unguarded recursive case, so every native result can be checked
  # against this exact checkout with identical runtime inputs.
  defp wrap(path, name, arity) do
    ast = Code.string_to_quoted!(File.read!(path), file: path)

    {instrumented, 1} =
      Macro.prewalk(ast, 0, fn
        {kind, meta, [{^name, _, args} = head, [do: body]]} = node, n
        when kind in [:def, :defp] and length(args) == arity ->
          if Enum.all?(args, &match?({_, _, nil}, &1)) do
            code =
              quote do
                case ExploreBench.Bridge.unquote(name)(unquote_splicing(args)) do
                  {:native, answer} ->
                    answer

                  action ->
                    original = unquote(body)
                    ExploreBench.Bridge.compare(unquote(name), action, original)
                end
              end

            {{kind, meta, [head, [do: code]]}, n + 1}
          else
            {node, n}
          end

        node, n ->
          {node, n}
      end)

    Code.compile_quoted(instrumented, path)
  end

  defp prepare(tree) do
    keys = Enum.sort(Map.keys(tree.nodes))

    for key <- keys do
      gate = tree.nodes[key]["unlockConstraint"]

      needs =
        for node <- gate["nodes"] || [] do
          id = to_string(node)

          case tree.choices["owners"][id] do
            nil -> {id, nil}
            owner -> {owner, id}
          end
        end

      starts = Enum.any?(tree.choices["options"][key] || [], & &1["start"])
      special = not is_nil(gate) or starts or key == tree.choices["entwined"]["key"]
      {key, tree.links[key] || [], needs, special}
    end
    |> Native.graph()
  end

  def mode(mode) do
    :persistent_term.put(__MODULE__, mode)
  end

  defp mode, do: :persistent_term.get(__MODULE__)
  defp graph(tree), do: :persistent_term.get({__MODULE__, tree.revision})

  # One immutable entry per worker. Rebuild whenever the eligible set
  # or the weights change, including during cuts and spread trials.
  defp cached(name, key, build) do
    cache = {__MODULE__, name}

    case Process.get(cache) do
      {^key, value} ->
        value

      _ ->
        value = build.()
        Process.put(cache, {key, value})
        value
    end
  end

  defp native(tree, profile) do
    g = graph(tree)

    allowed =
      cached(:allowed, {g, profile.available}, fn ->
        Native.allowed(g, MapSet.to_list(profile.available))
      end)

    if allowed do
      cached(:profile, {allowed, profile.scores}, fn -> Native.profile(allowed, profile.scores) end)
    end
  end

  def reachable(tree, roots, nodes, _asc) do
    if mode() in [:graph, :native, :verify] do
      answer = Native.reachable(graph(tree), roots, nodes)
      result(:reachable, answer && MapSet.new(answer))
    end
  end

  defp ordinary(tree, profile, nodes) do
    unless is_map_key(nodes, tree.choices["entwined"]["key"]) do
      native(tree, profile)
    end
  end

  def options(tree, request, profile, nodes, limit) do
    if mode() != :elixir do
      p = ordinary(tree, profile, nodes)
      rows = p && Native.branches(p, request.roots, nodes, limit)

      result(
        :options,
        rows &&
          Enum.map(rows, fn {score, path} ->
            %{key: hd(path), cost: length(path), score: score, path: path}
          end)
      )
    end
  end

  def grow(tree, request, profile, nodes, room, style, bounds) do
    if mode() in [:batch, :native, :verify] and style in [:short, :clusters] and room > 0 do
      limits =
        case style do
          :clusters -> {room, 2 * bounds.depth, bounds.shortlist}
          :short -> {room, bounds.depth, 0}
        end

      p = ordinary(tree, profile, nodes)
      path = p && Native.grow(p, request.roots, nodes, limits)
      result(:grow, path && {Routes.purchases(tree, request, nodes, path), room - length(path)})
    end
  end

  defp result(name, value) do
    case mode() do
      :verify ->
        key = {name, if(is_nil(value), do: :fallback, else: :checked)}
        :ets.update_counter(__MODULE__, key, 1, {key, 0})
        if value, do: {:verify, value}

      _ ->
        if value, do: {:native, value}
    end
  end

  def compare(_, nil, original), do: original
  def compare(_, {:verify, same}, same), do: same

  def compare(name, {:verify, native}, original) do
    # Worker errors may be collected as failed proposals. Keep the first
    # discrepancy outside the worker too, so no disagreement can be hidden.
    :ets.insert_new(__MODULE__, {:mismatch, name, native, original})
    original
  end

  def audit! do
    case :ets.lookup(__MODULE__, :mismatch) do
      [] ->
        for operation <- [:options, :grow, :reachable] do
          unless :ets.member(__MODULE__, {operation, :checked}) do
            raise "No native #{operation} calls checked"
          end
        end

        IO.inspect(Enum.sort(:ets.tab2list(__MODULE__)), label: "Verification calls")

      [diff] ->
        raise "Native mismatch #{inspect(diff, limit: 20)}"
    end
  end
end
