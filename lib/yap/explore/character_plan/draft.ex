defmodule Yap.Explore.CharacterPlan.Draft do
  @moduledoc """
  Private, unsaved constraints for one new character. Hold revision keys,
  never a whole catalogue or a copy of the account inventory in a LiveView.
  """
  alias Yap.{GameData, Gear, Gems, Trees}
  alias Yap.Calculations.{Equipment, Mechanics, Objective, Passives, Rules}
  alias Yap.Calculations.Synergies.{Hit, Recipes}
  alias Yap.Explore.{Availability, Collection}
  alias Yap.Gear.Picker
  alias Yap.Users.Scope

  @derive {Inspect, only: [:version, :class]}
  defstruct [
    :owner,
    :class,
    :ascendancy,
    :revision,
    :version,
    :gear_revision,
    :gem_revision,
    :mechanic,
    :synergy,
    :level,
    :campaign,
    :ascendancy_points,
    availability: %Availability{},
    scenario: :packs,
    use_owned: false,
    skills: [],
    pins: %{},
    weights: %{}
  ]

  def open(scope, class, revision \\ nil)

  def open(%Scope{user: %{id: owner}}, class, revision) when is_binary(owner) and is_binary(class) do
    revision = revision || List.first(Trees.versions())[:revision]

    with {:ok, tree} <- Trees.fetch(revision),
         true <- is_map_key(tree.classes, class),
         patch = GameData.patch(tree.version),
         gear when is_binary(gear) <- Gear.latest()[patch],
         gems when is_binary(gems) <- Gems.latest()[patch],
         {:ok, _} <- Picker.fetch(tree.version, gear),
         {:ok, %{"patch" => ^patch}} <- Gems.fetch(gems) do
      {:ok,
       %__MODULE__{
         owner: owner,
         class: class,
         revision: tree.revision,
         version: tree.version,
         gear_revision: gear,
         gem_revision: gems,
         level: min(90, tree.limits["level"]),
         campaign: tree.limits["quests"],
         ascendancy_points: tree.limits["ascendancy"]
       }}
    else
      _ -> {:error, :catalogue}
    end
  end

  def open(_, _, _), do: {:error, :unavailable}

  def load(%Scope{user: %{id: owner}}, %__MODULE__{owner: owner} = draft) when is_binary(owner) do
    with {:ok, tree} <- Trees.fetch(draft.revision),
         true <- tree.version == draft.version,
         patch = GameData.patch(tree.version),
         {:ok, %{"patch" => ^patch, "gems" => gems}} <- Gems.fetch(draft.gem_revision),
         {:ok, gear} <- Gear.fetch(draft.gear_revision),
         {:ok, picker} <- Picker.fetch(tree.version, draft.gear_revision) do
      {:ok, %{draft: draft, tree: tree, picker: picker, gear: gear, gems: gems}}
    else
      _ -> {:error, :catalogue}
    end
  end

  def load(_, _), do: {:error, :unavailable}

  def inventory(scope, draft, opts \\ []) do
    Collection.load(scope, %{"gear_revision" => draft.gear_revision}, opts)
  end

  def change(scope, draft, action) do
    with {:ok, ctx} <- load(scope, draft),
         {:ok, next} <- edit(scope, ctx, action),
         :ok <- validate(%{ctx | draft: next}) do
      {:ok, next}
    end
  end

  def validate(%{draft: d, tree: tree, gems: gems, picker: picker}) do
    goal = objective(d)
    supported = Enum.map(Objective.available_priorities(d.ascendancy), &elem(&1, 0)) -- [:refunds]

    cond do
      not Map.has_key?(tree.classes, d.class) ->
        {:error, :class}

      d.synergy != nil and (d.mechanic != nil or not List.keymember?(Recipes.topics(), d.synergy, 0)) ->
        {:error, :synergy}

      not List.keymember?(Recipes.scenarios(), d.scenario, 0) ->
        {:error, :synergy}

      d.mechanic != nil and not List.keymember?(Mechanics.outcomes(), d.mechanic, 0) ->
        {:error, :mechanic}

      not (is_integer(d.level) and is_integer(d.campaign) and is_integer(d.ascendancy_points)) ->
        {:error, :allowance}

      not is_boolean(d.use_owned) or d.availability.mode not in [:ssf, :trade] ->
        {:error, :invalid}

      not MapSet.disjoint?(d.availability.excluded, d.availability.required) ->
        {:error, :item_conflict}

      Enum.any?(d.availability.required, &(Availability.requirement(picker, &1) != :ok)) ->
        {:error, :unverified_item}

      not is_list(d.skills) or length(d.skills) > 3 or d.skills != Enum.uniq(d.skills) ->
        {:error, :skills}

      not Enum.all?(d.skills, &skill?(gems, &1)) ->
        {:error, :skills}

      not Objective.valid_weights?(d.weights) or Map.keys(d.weights) -- supported != [] ->
        {:error, :priority}

      true ->
        Objective.validate(tree, d.class, %{"allocated" => %{}}, goal)
    end
  end

  def objective(d) do
    %Objective{
      kind: :tree,
      ascendancy: d.ascendancy,
      level: d.level,
      campaign: d.campaign,
      ascendancy_points: d.ascendancy_points,
      weights: d.weights,
      pins: d.pins
    }
  end

  def skill?(gems, key), do: is_binary(key) and gems[key]["kind"] in ["skill", "spirit"]

  def target(%{synergy: nil, mechanic: mechanic}), do: to_string(mechanic)
  def target(%{synergy: topic}), do: "skill:" <> to_string(topic)

  defp parse("skill:" <> key) do
    case Recipes.parse(key) do
      nil -> :error
      topic -> {:ok, nil, topic}
    end
  end

  defp parse(""), do: {:ok, nil, nil}

  defp parse(key) do
    case Mechanics.parse(key) do
      nil -> :error
      mechanic -> {:ok, mechanic, nil}
    end
  end

  defp pinned(ctx, goal) do
    character = ctx.tree.classes[ctx.draft.class]
    {entries, _} = Passives.resolve(ctx.tree, ctx.gear, character, goal.ascendancy, goal.pins)
    {totals, _, _} = Rules.passives(%{passives: entries, gear: ctx.gear, class: ctx.draft.class})
    {totals, entries}
  end

  def pin_effects(ctx, goal) do
    {totals, _} = pinned(ctx, goal)
    totals
  end

  def effects(ctx, goal) do
    {totals, entries} = pinned(ctx, goal)

    for id <- ctx.draft.availability.required,
        {:ok, item} <- [Equipment.describe(ctx.gear, id)],
        flag <- item.flags,
        into: Map.put(totals, :storm_lord, Hit.storm_lord?(entries)),
        do: {flag, 1}
  end

  defp edit(scope, %{draft: draft, picker: picker}, {:rule, action}) do
    with {:ok, rules} <- Availability.change(scope, picker, draft.availability, action) do
      {:ok, %{draft | availability: rules}}
    end
  end

  defp edit(_, %{draft: draft}, {:settings, fields}) when is_map(fields) do
    class = Map.get(fields, "class", draft.class)
    branch = if class == draft.class, do: Map.get(fields, "ascendancy", draft.ascendancy)
    target = Map.get(fields, "mechanic", target(draft))
    scenario = Map.get(fields, "scenario", to_string(draft.scenario))
    owned = Map.get(fields, "use_owned", to_string(draft.use_owned))

    with true <- owned in ["true", "false"],
         {:ok, mechanic, synergy} <- parse(target),
         {encounter, _} <- Enum.find(Recipes.scenarios(), fn {id, _} -> to_string(id) == scenario end) do
      {:ok,
       %{
         draft
         | class: class,
           ascendancy: if(branch == "", do: nil, else: branch),
           mechanic: mechanic,
           synergy: synergy,
           scenario: encounter,
           use_owned: owned == "true",
           level: number(fields, "level", draft.level),
           campaign: number(fields, "campaign", draft.campaign),
           ascendancy_points: number(fields, "ascendancy_points", draft.ascendancy_points)
       }}
    else
      _ -> {:error, :invalid}
    end
  end

  defp edit(_, %{draft: d}, {:skill, id}), do: {:ok, %{d | skills: Enum.uniq(d.skills ++ [id])}}
  defp edit(_, %{draft: d}, {:remove_skill, id}), do: {:ok, %{d | skills: List.delete(d.skills, id)}}
  defp edit(_, %{draft: d}, {:pin, id, choice}), do: {:ok, %{d | pins: Map.put(d.pins, id, choice)}}
  defp edit(_, %{draft: d}, {:unpin, id}), do: {:ok, %{d | pins: Map.delete(d.pins, id)}}

  defp edit(_, %{draft: d}, {:weight, id, n}) do
    key = Enum.find_value(Objective.priorities(), fn {key, _, _} -> if to_string(key) == id, do: key end)

    if key && n in 0..10 do
      weights = if n == 0, do: Map.delete(d.weights, key), else: Map.put(d.weights, key, n)
      {:ok, %{d | weights: weights}}
    else
      {:error, :priority}
    end
  end

  defp edit(_, _, _), do: {:error, :invalid}

  defp number(fields, key, default) do
    case Map.fetch(fields, key) do
      :error ->
        default

      {:ok, text} when is_binary(text) and byte_size(text) in 1..3 ->
        case Integer.parse(text) do
          {n, ""} -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end
end
