defmodule Yap.Calculations.Target do
  @moduledoc """
  A single calculated objective for a particular weapon set. Marginal
  changes guide the bounded path search. Only the measured result of a
  fully fitted tree can decide the final ordering.
  """

  alias Yap.Calculations.{Character, Passives, Report, Requirements, Rules, Viper}

  @derive {Inspect, only: [:key]}
  defstruct [:key, :base, :model, :effects, :groups, scaled: []]

  @poison [:viper_opening, :viper_limit]

  def selection(:weighted, _), do: nil
  def selection(key, set), do: {key, set}

  # A build's current report can reject a dagger that a route could
  # enable. Only flag missing inputs or an impossible level here.
  def missing(%{primary: key, level: level}, check, status, gem_level) when key in @poison do
    level = level || check.equipment.level
    main = check.equipment.items["main" <> check.weapon_set]

    cond do
      status in [:skill, :scaling] -> status
      not match?(%{type: "Dagger"}, main) -> :weapon
      is_integer(main.requirements.level) and main.requirements.level > level -> :weapon_level
      not Requirements.verifiable?(main) -> :unverified
      is_nil(gem_level) -> :level
      main.damage == %{} -> :main
      true -> offhand_input(put_in(check.equipment.level, level))
    end
  end

  def missing(_, _, _, _), do: nil

  defp offhand_input(check) do
    slot = "off" <> check.weapon_set

    if reason = Viper.offhand_issue(check.equipment.items[slot]) do
      {_, active, _} = Requirements.activate(check, check.passives)
      if is_map_key(active, slot), do: reason
    end
  end

  # Include fixed weapon-set purchases once. Shared purchases are added
  # below from the candidate itself, never carried over from a discarded
  # tree or counted twice when the player starts over.
  def prepare(input, tree, request) do
    key = request.goal.primary
    fixed = request.state["sets"][input.weapon_set] || %{}
    nodes = Map.merge(fixed, request.required)
    class = tree.classes[request.class]
    {entries, _} = Passives.resolve(tree, input.gear, class, request.goal.ascendancy, nodes)
    input = %{input | passives: entries, ascendancy: request.goal.ascendancy}
    effects = Map.new(entries, fn {id, entry} -> {id, Rules.contributions(entry, input)} end)
    required = total(effects, nodes, %{})
    items = potential_items(input, required, key)

    {scaled, other} = Enum.split_with(Map.values(items), &Rules.scalable?/1)

    base =
      Enum.reduce(other, total(effects, fixed, %{}), fn item, acc ->
        Rules.add(acc, Rules.item(item, required))
      end)

    with {:ok, model} <- model(input, key, items, required) do
      {:ok, %__MODULE__{key: key, base: base, model: model, scaled: scaled}}
    end
  end

  # A blocked off-hand dagger is optional. Price paths using the main hand
  # when we cannot model that dagger yet. If a candidate does equip it,
  # the fitted report must still verify both weapons and both ranges.
  defp potential_items(input, required, key) do
    items = Requirements.potential(input, required)
    slot = "off" <> input.weapon_set

    if key in @poison && Viper.offhand_issue(items[slot]) do
      {_, active, _} = Requirements.activate(input, required)

      if is_map_key(active, slot) do
        items
      else
        Map.delete(items, slot)
      end
    else
      items
    end
  end

  defp model(input, key, items, required) when key in @poison do
    Report.viper_model(input, items, required)
  end

  defp model(input, _, items, _) do
    if Character.supported?(input) do
      {:ok, {input.equipment.level, input.attributes, items}}
    else
      {:error, :ratings}
    end
  end

  def index(nil, _), do: nil

  def index(%{key: key} = target, effects) when key in @poison do
    groups =
      Enum.group_by(
        effects,
        fn {_, bonuses} ->
          Map.merge(Viper.rate_effects(bonuses), Map.take(bonuses, [:jewellery_effect]))
        end,
        &elem(&1, 0)
      )

    %{target | effects: effects, groups: Map.delete(groups, %{})}
  end

  def index(target, effects) do
    groups = Enum.group_by(effects, &elem(&1, 1), &elem(&1, 0))
    %{target | effects: effects, groups: groups}
  end

  # Equal effects on different sockets share one evaluation. Recompute
  # these differences during the spread trial so that taking a poison
  # cluster can change the relative value of hit damage and magnitude.
  def prices(nil, _), do: %{}

  def prices(target, nodes) do
    stats = total(target.effects, nodes, target.base)
    base = value(target, stats)

    for {bonuses, keys} <- target.groups,
        change = round((value(target, Rules.add(stats, bonuses)) - base) * 10_000),
        change != 0,
        key <- keys,
        into: %{},
        do: {key, change}
  end

  def estimate(target, nodes), do: value(target, total(target.effects, nodes, target.base))

  # Gaining a damage type can make a whole group of previously irrelevant
  # modifiers useful. Only consider gains that help this particular hit.
  def damage_source?(%{key: key, effects: effects}, socket) when key in @poison,
    do: Viper.gains_damage?(Map.get(effects, socket, %{}))

  def damage_source?(_, _), do: false

  # For shortlisted trees, isolate one shared socket's stats at a time
  # with the actual equipment held fixed. This is a sensitivity check,
  # never a claim that the socket can be refunded independently.
  def contributions(input, report, key, nodes) do
    active = Map.drop(input.equipment.items, Map.keys(report.blocked))
    {:ok, model} = model(input, key, active, report.totals)
    scaled = Enum.filter(Map.values(active), &Rules.scalable?/1)
    target = %__MODULE__{key: key, model: model, scaled: scaled}
    base = Enum.reduce(scaled, report.totals, fn item, acc -> subtract(acc, Rules.item(item, report.totals)) end)
    amount = value(target, base)

    for {socket, _} <- nodes,
        bonuses = Rules.contributions(input.passives[socket], input),
        map_size(bonuses) > 0,
        remaining = subtract(base, bonuses),
        gain = amount - value(target, remaining),
        gain > 0.000001,
        into: %{},
        do: {socket, gain}
  end

  defp subtract(stats, bonuses) do
    for {key, amount} <- bonuses, reduce: stats do
      acc ->
        case Map.get(acc, key) do
          nil -> acc
          ^amount -> Map.delete(acc, key)
          n -> Map.put(acc, key, n - amount)
        end
    end
  end

  defp total(effects, nodes, base) do
    Enum.reduce(nodes, base, fn {key, _}, acc -> Rules.add(acc, Map.get(effects, key, %{})) end)
  end

  # Resolve the equipment recipient after adding this candidate's
  # passive modifiers. Each scaled piece reads the same pre-item totals.
  defp value(%{scaled: [_ | _] = items} = target, stats) do
    value(%{target | scaled: []}, Rules.add_scaled(items, stats))
  end

  defp value(%{key: key, model: model}, stats) when key in @poison do
    if is_map_key(stats, :no_damage_over_time) or is_map_key(stats, :only_fire) do
      0
    else
      model |> Viper.evaluate(stats) |> rate(key)
    end
  end

  defp value(%{key: key, model: {level, attributes, items}}, stats) do
    Character.ratings(level, attributes, stats, items)[key]
  end

  defp rate(viper, :viper_opening), do: viper.average.opening
  defp rate(viper, :viper_limit), do: viper.average.at_limit

  # Combat is measured on the entire projected setup after fitting.
  def compare({:combat, _}, _, _, _), do: nil

  def compare({key, set}, set, previous, proposed) do
    %{key: key, set: set, before: measure(previous, key), after: measure(proposed, key)}
  end

  def compare(_, _, _, _), do: nil

  @doc "Read a measured result without changing which goal drives the route search."
  def measure(nil, _), do: %{status: :absent, value: nil}
  def measure(_, :combat), do: %{status: :combat_missing, value: nil}

  def measure(%{viper: viper} = report, key) when key in @poison do
    case viper do
      nil ->
        %{status: :skill, value: nil}

      %{status: :calculated} ->
        amount = rate(viper, key)
        missing = get_in(report, [:coverage, :dependencies, key]) != nil

        status =
          cond do
            :hands in viper.uncertain or (key == :viper_limit and :limit in viper.uncertain) -> :provisional
            missing -> :partial
            amount <= 0 -> :damage
            viper.unverified > 0 -> :partial
            true -> :known
          end

        %{
          status: status,
          value: amount,
          partial: missing or viper.unverified > 0,
          missing_equipment: missing,
          unverified_supports: viper.unverified > 0,
          limit: viper.limit,
          provisional_limit: :limit in viper.uncertain,
          lethal: viper.lethal,
          dual: length(viper.hands) > 1,
          elements: Viper.elements(viper),
          all_damage: viper.all_damage,
          duration: viper.duration
        }

      %{status: reason} ->
        %{status: reason, value: nil}
    end
  end

  def measure(%{ratings: nil}, _), do: %{status: :ratings, value: nil}

  def measure(%{ratings: %{life_sources: %{fixed: true}, status: %{life: :known}}}, :life),
    do: %{status: :fixed, value: 1}

  def measure(%{ratings: ratings}, key) do
    case {ratings.status[key], ratings[key]} do
      {:partial, 0} -> %{status: :base, value: 0, partial: true}
      {:known, 0} -> %{status: :base, value: 0}
      {status, value} -> %{status: status, value: value}
    end
  end

  def result(%{target: {_, set}, changes: changes}) do
    case changes[set] do
      %{target: target} -> target
      _ -> nil
    end
  end

  def result(_), do: nil

  def issue(route) do
    case result(route) do
      %{after: %{status: status}} when status in [:known, :partial] -> nil
      %{after: %{status: reason}} -> reason
      nil -> :set
    end
  end

  def score(route) do
    case result(route) do
      %{after: %{value: amount}} when is_number(amount) -> amount
      %{key: :combat} -> -1_000_000
      _ -> 0
    end
  end
end
