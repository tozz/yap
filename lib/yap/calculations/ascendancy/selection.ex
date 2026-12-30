defmodule Yap.Calculations.Ascendancy.Selection do
  @moduledoc """
  Choose a connected group before pricing the ordinary tree. The seed
  contains existing and mandatory purchases. Optional branches can use
  reviewed connectors, never a choice or a new unreviewed notable. All
  states are small (at most eight paid points in the reviewed exports).
  """

  alias Yap.Calculations.{Passives, Routes}
  alias Yap.Calculations.Ascendancy.Effects

  # The minor steps on reviewed paths. Some other steps have drawbacks
  # (for example Unfurled Finger's reduced resistances) or manual choices.
  @connectors %{
    "Shadow1" => ~w(10414 30998 40007 25344 49159 36460 42596 43404 33215),
    "Duelist2" => ~w(55891 60122 60949 62406 19198 15395),
    "Huntress1" => ~w(46071 528 35033 43095),
    "Huntress2" => ~w(26294 37769 21519 45228 62424 62702),
    "Huntress3" => ~w(11776 58149),
    "Ranger1" => ~w(3987 46854),
    "Shadow2" => ~w(36668 1894 60377),
    "Ranger3" => ~w(9798 33736 39292),
    "Mercenary1" => ~w(46522 4245 54892 762 29162),
    "Mercenary2" => ~w(43131 40719 25172 32559 20830),
    "Mercenary3" => ~w(1442 3084 18146),
    "Warrior1" => ~w(35453 38014 13715 56842 51690 29323),
    "Warrior2" => ~w(39365 48682 38769 18585),
    "Warrior3" => ~w(14960 63401 47236),
    "Sorceress1" => ~w(64789 65413),
    "Sorceress2" => ~w(54194 27990 1579 32856),
    "Sorceress3" => ~w(30265 64223),
    "Witch1" => ~w(39470 770),
    "Witch2" => ~w(30117 59342 30071 3165),
    "Witch3" => ~w(62797 8611),
    "Witch3b" => ~w(62797 8611),
    "Druid1" => ~w(56505 25092 15275 39659),
    "Druid2" => ~w(28022 26063 1855 61722),
    "Monk1" => ~w(53280 65228 37604 20437),
    "Monk2" => ~w(44357 57181 25434 17268),
    "Monk3" => ~w(1347 11771 36788 32771 60251 25885)
  }

  def supported?(%{goal: %{kind: :tree, ascendancy: branch}, fit_only: false, limits: limits}) do
    Map.has_key?(@connectors, branch) and limits["ascendancy"] in 1..8
  end

  def supported?(_), do: false

  def entries(tree, request, gear) do
    pool = Map.new(request.asc, &{&1, true})
    {entries, _} = Passives.resolve(tree, gear, tree.classes[request.class], request.goal.ascendancy, pool)
    entries
  end

  # Determine benefits before route search. Do not turn optional
  # preferences into required pins. The keep and refund paths can have
  # different restrictions, for example Resolute Technique.
  def plan(tree, request, input, scenario, entries) do
    if supported?(request) and Yap.Calculations.Character.supported?(input) do
      connectors =
        for key <- @connectors[request.goal.ascendancy],
            entry = entries[key],
            entry.source != nil,
            do: key

      required = request.required
      optional = Map.drop(request.retained || %{}, Map.keys(required))
      # Only manual keystones can change the activation conditions
      # between retained and fresh ordinary paths.
      retained = Map.filter(optional, fn {key, _} -> tree.nodes[key]["isKeystone"] == true end)
      choices = Effects.reviewed(tree, request, input, scenario, entries, required)

      kept =
        if map_size(retained) > 0 do
          Effects.reviewed(tree, request, input, scenario, entries, Map.merge(required, retained))
        else
          choices
        end

      selection = %{connectors: connectors, kept: kept, retained: Map.keys(retained), fresh: choices}
      Map.put(request, :selection, selection)
    else
      request
    end
  end

  def extend(tree, %{selection: selection} = request, nodes) do
    choices = choices(selection, nodes)
    seed = Map.take(nodes, request.asc)
    spent = Yap.Builds.Allocation.set_cost(tree, seed)
    room = request.limits["ascendancy"] - spent

    if room > 0 and map_size(choices) > 0 do
      eligible = MapSet.new(selection.connectors ++ Map.keys(choices))
      selected = search(tree, request, eligible, choices, [seed], seed, room)
      Map.merge(nodes, selected)
    else
      nodes
    end
  end

  def extend(_, _, nodes), do: nodes

  defp choices(selection, nodes) do
    if Enum.any?(selection.retained, &is_map_key(nodes, &1)), do: selection.kept, else: selection.fresh
  end

  defp search(_, _, _, _, _, best, 0), do: best
  defp search(_, _, _, _, [], best, _), do: best

  defp search(tree, request, eligible, choices, current, best, room) do
    next =
      for nodes <- current,
          root <- [request.branch | Map.keys(nodes)],
          key <- tree.links[root] || [],
          key in eligible,
          not is_map_key(nodes, key),
          Routes.unlocked?(tree, nodes, key),
          uniq: true,
          do: Map.put(nodes, key, true)

    winner = Enum.min_by([best | next], &rank(choices, &1))
    search(tree, request, eligible, choices, next, winner, room - 1)
  end

  defp rank(choices, nodes) do
    {-score(choices, nodes), map_size(nodes), Enum.sort(Map.keys(nodes))}
  end

  defp score(choices, nodes) do
    Enum.sum_by(choices, fn {key, benefit} -> if is_map_key(nodes, key), do: benefit.rank, else: 0 end)
  end

  # A temporary Strength purchase can help fit an early weapon. When the
  # completed trees fit equally well, keep the same branch preferences
  # used during generation before breaking ties with ordinary stats.
  def prefer_branches(ranked, %{purpose: :character, selection: selection, target: nil}) do
    Enum.sort_by(
      ranked,
      fn route ->
        nodes = route.tree["allocated"]
        score(choices(selection, nodes), nodes)
      end,
      :desc
    )
  end

  def prefer_branches(ranked, _), do: ranked

  def explain(%{selection: selection}, nodes) do
    selection
    |> choices(nodes)
    |> Map.take(Map.keys(nodes))
    |> Map.values()
    |> Enum.sort_by(&{-&1.rank, &1.key})
  end

  def explain(_, _), do: []
end
