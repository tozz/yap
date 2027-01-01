# MIX_ENV=test mix run --no-start bench/explore_discovery.exs [tree version]
# A fresh account for each search. No class, item, skill or guide list.
unless Mix.env() == :test, do: Mix.raise("Run the discovery benchmark with MIX_ENV=test.")

defmodule ExploreDiscovery do
  alias Ecto.Adapters.SQL.Sandbox
  alias Yap.{Explore, Repo, Trees, UsersFixtures}
  alias Yap.Calculations.Mechanics.Catalogue
  alias Yap.Calculations.Rules
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.{Candidates, Draft}

  def run(version) do
    {:ok, _} = Application.ensure_all_started(:yap)
    Logger.configure(level: :warning)
    :ok = Sandbox.mode(Repo, :manual)
    owner = Sandbox.start_owner!(Repo, shared: true, ownership_timeout: :infinity)

    try do
      pin =
        Enum.find(Catalogue.pins(), &(is_nil(version) or &1.version == version)) ||
          Mix.raise("No matching installed tree.")

      benchmark(pin)
    after
      Sandbox.stop_owner(owner)
    end
  end

  defp benchmark(pin) do
    {:ok, tree} = Trees.fetch(pin.tree)
    %{pending: [], records: records} = Catalogue.load(pin)

    shortlists =
      for {class, character} <- Enum.sort(tree.classes),
          branch <- character["ascendancies"] || [],
          scenario <- [:packs, :boss] do
        IO.puts(:stderr, "#{pin.version} · #{class} · #{branch["name"]} · #{scenario}")
        search(pin, class, branch["id"], scenario)
      end

    results = Enum.flat_map(shortlists, & &1.choices)
    primary = Enum.filter(results, & &1.primary)
    counts = results |> Enum.flat_map(& &1.uniques) |> Enum.frequencies()
    primary_counts = primary |> Enum.flat_map(& &1.uniques) |> Enum.frequencies()
    combinations = for %{uniques: [_, _ | _] = ids} <- results, do: ids

    uniques =
      for {{:unique, key}, row} <- records do
        {game_id, visual_id} = row.identity

        %{
          key: key,
          name: row.name,
          game_id: game_id,
          visual_id: visual_id,
          capabilities: row.capabilities,
          primary_plans: Map.get(primary_counts, key, 0),
          plans: Map.get(counts, key, 0)
        }
      end

    %{
      pin: pin,
      rules: Rules.version(),
      totals: %{
        searches: length(shortlists),
        plans: length(results),
        primary_plans: length(primary),
        primary_with_unique: Enum.count(primary, &(&1.uniques != [])),
        with_unique: Enum.count(results, &(&1.uniques != [])),
        multiple_uniques: length(combinations),
        distinct_combinations: length(Enum.uniq(combinations)),
        catalogued: length(uniques),
        recognized: Enum.count(uniques, &(:recognize in &1.capabilities)),
        recommendable: Enum.count(uniques, &(:recommend in &1.capabilities)),
        combat: Enum.count(uniques, &(:combat in &1.capabilities)),
        seen: map_size(counts)
      },
      uniques: Enum.sort_by(uniques, &{-&1.plans, &1.name, &1.key}),
      shortlists: shortlists
    }
  end

  defp search(pin, class, ascendancy, scenario) do
    scope = UsersFixtures.user_scope_fixture()
    {:ok, draft} = Draft.open(scope, class, pin.tree)

    if draft.gear_revision != pin.gear or draft.gem_revision != pin.gems do
      Mix.raise("The planner and coverage report selected different catalogues.")
    end

    draft = %{draft | ascendancy: ascendancy, scenario: scenario}
    {:ok, result} = CharacterPlan.generate(scope, draft)

    # The first result for each family heads the group. Further
    # variations appear under Compare versions.
    {choices, _} =
      Enum.map_reduce(result.choices, MapSet.new(), fn choice, seen ->
        family = Candidates.family(choice.direction)
        row = reopen(scope, draft, choice)
        {Map.put(row, :primary, not MapSet.member?(seen, family)), MapSet.put(seen, family)}
      end)

    %{class: class, ascendancy: ascendancy, scenario: scenario, level: draft.level, choices: choices}
  end

  defp reopen(scope, draft, choice) do
    {:ok, id} = CharacterPlan.save(scope, draft, choice, "Discovery benchmark")
    {:ok, saved} = Explore.open(scope, id)

    for key <- ~w(class ascendancy allocated sets skills gear) do
      if saved.plan[key] != choice.plan[key], do: Mix.raise("Reopening changed #{key} for #{choice.direction.title}.")
    end

    if saved.plan["ascendancy"] != draft.ascendancy or choice.budget.ascendancy != draft.ascendancy_points do
      Mix.raise("Check the Ascendancy allocation for #{choice.direction.title}.")
    end

    expected = for {slot, "unique:" <> _ = key} <- choice.equipment.ids, into: %{}, do: {slot, key}
    targets = for {slot, %{"item" => "unique:" <> _ = key}} <- saved.plan["gear"], into: %{}, do: {slot, key}

    if expected != targets or saved.items != %{} or saved.slots != %{} do
      Mix.raise("Check the saved gear targets and stash for #{choice.direction.title}.")
    end

    items = targets |> Map.values() |> Enum.uniq() |> Enum.sort()
    verified = for branch <- choice.branches, branch.verified, do: branch.key
    %{title: choice.direction.title, uniques: items, verified_branches: Enum.sort(verified)}
  end
end

version =
  case System.argv() do
    [] -> nil
    [version] -> version
    _ -> Mix.raise("Pass one tree version or omit it to use the latest.")
  end

IO.puts(JSON.encode!(ExploreDiscovery.run(version)))
