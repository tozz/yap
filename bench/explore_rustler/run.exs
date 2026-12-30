Code.require_file("bridge.exs", __DIR__)

defmodule ExploreBench do
  alias Ecto.Adapters.SQL.Sandbox
  alias ExploreBench.Bridge
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft

  @variants [:branches, :graph, :batch, :native]
  @cases [
    {"Monk", "Monk3", "melee"},
    {"Warrior", "Warrior1", "area"},
    {"Witch", "Witch2", "caster"},
    {"Shadow", "Shadow1", "ranged"},
    {"Huntress", "Huntress3", "area"},
    {"Duelist", "Duelist2", "summons"}
  ]

  def main(args) do
    task = Enum.at(args, 0, "quick")

    default_runs =
      case task do
        "parts" -> "5"
        task when task in ["budget", "wide", "check"] -> "1"
        _ -> "4"
      end

    repeats = String.to_integer(Enum.at(args, 1, default_runs))
    version = Enum.at(args, 2, "1.0.1")

    requested = Enum.at(args, 3, "native")
    variant = Enum.find(@variants, &(Atom.to_string(&1) == requested))
    max_args = if task == "parts", do: 3, else: 4

    unless task in ~w(quick deep parts survey budget wide check) and repeats > 0 and variant != nil and
             length(args) <= max_args do
      raise "See benchmark README"
    end

    export = Enum.find(Yap.Trees.versions(), &(&1.version == version)) || raise "Unknown tree version #{version}"
    {:ok, tree} = Yap.Trees.fetch(export.revision)

    IO.puts(
      "OTP #{System.otp_release()}, Elixir #{System.version()}, #{System.schedulers_online()} schedulers, #{:erlang.system_info(:dirty_cpu_schedulers_online)} dirty CPU"
    )

    :ok = Sandbox.mode(Yap.Repo, :manual)
    owner = Sandbox.start_owner!(Yap.Repo, shared: true, ownership_timeout: :infinity)

    try do
      scope = Yap.UsersFixtures.user_scope_fixture()

      cases =
        case task do
          "check" -> @cases ++ [{"Druid", "Druid1", "caster"}, {"Ranger", "Ranger3", "ranged"}]
          "wide" -> tl(@cases)
          task when task in ["survey", "parts", "budget"] -> Enum.take(@cases, 1)
          _ -> @cases
        end

      drafts =
        for {class, asc, style} <- cases do
          {:ok, d} = Draft.open(scope, class, tree.revision)
          # Exercise the untouched Elixir rules for radius purchases,
          # additional starts and non-attribute travel in check only.
          pins =
            case asc do
              "Druid1" -> %{"32905" => true}
              "Ranger3" -> %{"16433" => "12795", "46454" => true}
              _ -> %{}
            end

          %{d | ascendancy: asc, style: style, pins: pins, ritual_unlocked: asc == "Huntress3"}
        end

      # Check the result before wrapping anything. In the parts comparison
      # also time warm runs to see whether wrapping distorts the baseline.
      first = hd(drafts)
      cold = measure(scope, first, 0)

      if task == "parts" do
        for i <- 1..repeats do
          original = measure(scope, first, 0)
          match!(cold, original)
          report(task, first, :original, i, original)
        end
      end

      Bridge.install(tree)
      Bridge.mode(:verify)
      match!(cold, measure(scope, first, 0))
      IO.puts("Original first page #{cold.us} us (cold)")
      for draft <- drafts, do: benchmark(scope, draft, task, repeats, variant)
      Bridge.audit!()
    after
      Sandbox.stop_owner(owner)
    end
  end

  defp benchmark(scope, draft, "check", repeats, variant) do
    for i <- 1..repeats, scenario <- [:packs, :boss] do
      current = %{draft | scenario: scenario}
      Bridge.mode(:verify)
      reference = measure(scope, current, 2)
      Bridge.mode(variant)
      match!(reference, measure(scope, current, 2))
      IO.puts("Verified #{draft.ascendancy} #{scenario} (#{i})")
    end
  end

  # Same time budget, different amount of work. Compare the entire
  # shortlist when the second run reaches the first run's last check.
  defp benchmark(scope, draft, task, repeats, variant) when task in ["budget", "wide"] do
    Bridge.mode(:verify)
    measure(scope, draft, 0)
    Bridge.audit!()

    for i <- 1..repeats do
      Bridge.mode(:elixir)
      base = measure(scope, draft, {task, nil})
      report(task, draft, :elixir, i, base)
      Bridge.mode(variant)
      test = measure(scope, draft, {task, base})

      unless test.matched_us do
        raise "Baseline checkpoint not reached"
      end

      report(task, draft, variant, i, test)
      Bridge.mode(:elixir)
      reopen(scope, draft, test.choices)
    end
  end

  defp benchmark(scope, draft, task, repeats, variant) do
    rounds =
      case task do
        "deep" -> 3
        "survey" -> :infinity
        _ -> 0
      end

    modes =
      case task do
        "parts" -> [:elixir | @variants]
        _ -> [:elixir, variant]
      end

    # Warm the catalogue and independently check every overridden call.
    # An exhaustive survey is compared as a complete result, because
    # tracing each call could put it over the three-minute survey budget.
    Bridge.mode(:verify)
    warm_rounds = if task == "survey", do: 0, else: rounds
    warm = measure(scope, draft, warm_rounds)
    Bridge.audit!()
    expected = if task != "survey", do: warm
    trials = for i <- 1..repeats, mode <- rotate(modes, i - 1), do: {i, mode}

    Enum.reduce(trials, expected, fn {i, mode}, previous ->
      Bridge.mode(mode)
      data = measure(scope, draft, rounds)

      if previous do
        match!(previous, data)
      end

      report(task, draft, mode, i, data)
      previous || data
    end)
  end

  # Rebuild the native shortlist with the Elixir validator, then read
  # every saved plan from the disposable sandbox. This is outside timing.
  defp reopen(scope, draft, choices) do
    for choice <- choices do
      {:ok, id} = CharacterPlan.save(scope, draft, choice, choice.plan["name"])
      {:ok, workspace} = Yap.Explore.open(scope, id)
      # Explore deliberately omits guide text from its working state.
      saved = Yap.Builds.load(scope, id)

      for key <- ~w(ascendancy allocated sets skills gear name notes) do
        unless saved[key] == choice.plan[key] do
          raise "Saving changed #{key} for #{choice.direction.title}"
        end
      end

      unless workspace.level == draft.level and workspace.slots == choice.equipment.copies do
        raise "Reopening changed equipment for #{choice.direction.title}"
      end
    end

    IO.puts("Reopened #{length(choices)} #{draft.ascendancy} plans")
  end

  defp rotate(modes, n) do
    {left, right} = Enum.split(modes, rem(n, length(modes)))
    right ++ left
  end

  # Each search has a fresh process. Warm global release indexes survive,
  # while per-worker Rust resources and gem caches do not cross trials.
  defp measure(scope, draft, rounds) do
    Task.async(fn ->
      {before_ms, _} = :erlang.statistics(:runtime)
      {us, result} = :timer.tc(fn -> search(scope, draft, rounds) end)
      {after_ms, _} = :erlang.statistics(:runtime)
      p = Process.get(:progress)

      if result.choices == [] or p.failures > 0 do
        raise "Empty result or failed worker for #{draft.ascendancy} #{draft.scenario}: #{inspect(p)}"
      end

      Map.merge(snapshot(p, result), %{
        choices: result.choices,
        us: us,
        cpu_ms: after_ms - before_ms,
        matched_us: Process.get(:matched_us)
      })
    end)
    |> Task.await(:infinity)
  end

  # Only generated build UUIDs vary. Check the entire ordered outcomes,
  # including the proposed goals, links, notes, choices and combat data.
  defp snapshot(p, result) do
    choices = Enum.map(result.choices, fn c -> %{c | plan: Map.delete(c.plan, "id")} end)
    changes = for c <- result.choices, do: p.changes[c.plan["id"]]
    %{result: %{result | choices: choices}, progress: %{p | changes: changes}}
  end

  defp search(scope, draft, {task, target}) do
    start = System.monotonic_time(:microsecond)
    field = if task == "wide", do: :compared, else: :attempts

    publish = fn p, result ->
      elapsed = System.monotonic_time(:microsecond) - start
      previous = Process.put(:progress, p)

      if target && is_nil(Process.get(:matched_us)) && Map.fetch!(p, field) == Map.fetch!(target.progress, field) do
        match!(target, snapshot(p, result))
        Process.put(:matched_us, elapsed)
      end

      # Search publishes once per comparison and repeats the final count
      # at the survey boundary. Let its own three-minute deadline drain
      # any work in flight, then stop before the first refinement.
      case task do
        "wide" when p.stage != :comparing ->
          raise "Missed the survey boundary"

        "wide" when p.compared == p.candidates or (previous != nil and previous.compared == p.compared) ->
          throw({:stop, result})

        "budget" when elapsed >= 300_000_000 ->
          throw({:stop, result})

        _ ->
          :ok
      end
    end

    {:ok, result} = CharacterPlan.search(scope, draft, :latest, :infinity, publish)
    result
  catch
    {:stop, result} -> result
  end

  defp search(scope, draft, rounds) do
    publish = fn p, result ->
      Process.put(:progress, p)
      # Finish on the last comparison, before the time-dependent
      # refinement phase. Never compare a truncated pool with a full one.
      if rounds == :infinity do
        cond do
          p.stage != :comparing -> raise "Did not finish the full survey"
          p.compared == p.candidates -> throw({:survey, result})
          true -> :ok
        end
      end
    end

    {:ok, result} = CharacterPlan.search(scope, draft, :latest, rounds, publish)

    if rounds == :infinity do
      raise "Incomplete survey"
    end

    result
  catch
    {:survey, result} -> result
  end

  defp match!(expected, actual) do
    unless expected.result === actual.result and expected.progress === actual.progress do
      raise "Search mismatch on #{inspect(actual.progress)}"
    end
  end

  defp report(task, draft, mode, i, data) do
    counters = Map.take(data.progress, [:candidates, :compared, :fitted, :attempts, :checked, :improved, :failures])

    fields = %{
      run: i,
      task: task,
      version: draft.version,
      branch: draft.ascendancy,
      scenario: draft.scenario,
      mode: mode,
      us: data.us,
      cpu_ms: data.cpu_ms,
      matched_us: data.matched_us,
      retained: length(data.result.choices)
    }

    IO.puts("Sample " <> JSON.encode!(Map.merge(fields, counters)))
  end
end

ExploreBench.main(System.argv())
