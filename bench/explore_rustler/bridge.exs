# Instrument only the disposable benchmark VM. Leave both implementations
# on disk and the production application's dispatch completely untouched.
unless Mix.env() == :test and Application.fetch_env!(:yap, Yap.Repo)[:pool] == Ecto.Adapters.SQL.Sandbox do
  raise "Run this benchmark under MIX_ENV=test with the SQL sandbox"
end

defmodule ExploreBench.Bridge do
  def install(tree) do
    true = is_reference(Yap.Trees.native_graph(tree))
    :ets.new(__MODULE__, [:named_table, :public, :set, write_concurrency: true])
    mode(:elixir)
    previous = Code.compiler_options(ignore_module_conflict: true)

    try do
      wrap("lib/yap/calculations/branches.ex", :options)
      wrap("lib/yap/builds/allocation.ex", :reachable)
    after
      Code.compiler_options(previous)
    end
  end

  def mode(mode), do: :persistent_term.put(__MODULE__, mode)
  def mode, do: :persistent_term.get(__MODULE__)

  # Match exactly one native call and its existing fallback. Reuse those
  # expressions so a benchmark cannot drift into testing a second port.
  defp wrap(path, name) do
    ast = Code.string_to_quoted!(File.read!(path), file: path)

    {instrumented, 1} =
      Macro.prewalk(ast, 0, fn
        {:def, meta, [{^name, _, _} = head, [do: {:||, _, [native, original]} = both]]}, n ->
          isolated = if name == :options, do: :branches, else: :connectivity

          code =
            quote do
              try do
                case ExploreBench.Bridge.mode() do
                  :verify -> ExploreBench.Bridge.compare(unquote(name), unquote(native), unquote(original))
                  mode when mode in [:graph, unquote(isolated)] -> unquote(both)
                  _ -> unquote(original)
                end
              catch
                kind, reason ->
                  :ets.insert_new(ExploreBench.Bridge, {:failure, unquote(name), kind, reason})
                  :erlang.raise(kind, reason, __STACKTRACE__)
              end
            end

          {{:def, meta, [head, [do: code]]}, n + 1}

        node, n ->
          {node, n}
      end)

    Code.compile_quoted(instrumented, path)
  end

  def compare(name, native, original) do
    key = {name, if(is_nil(native), do: :fallback, else: :checked)}
    :ets.update_counter(__MODULE__, key, 1, {key, 0})

    # A worker may turn an exception into a rejected proposal. Keep the
    # first discrepancy outside the worker so it always fails the run.
    if not is_nil(native) and native !== original do
      :ets.insert_new(__MODULE__, {:mismatch, name, native, original})
    end

    original
  end

  def audit! do
    case :ets.lookup(__MODULE__, :mismatch) ++ :ets.lookup(__MODULE__, :failure) do
      [] ->
        for operation <- [:options, :reachable] do
          unless :ets.member(__MODULE__, {operation, :checked}) do
            raise "No native #{operation} calls checked"
          end
        end

        IO.inspect(Enum.sort(:ets.tab2list(__MODULE__)), label: "Verification calls")

      errors ->
        raise "Graph verification failed #{inspect(errors, limit: 20)}"
    end
  end
end
