defmodule Yap.Explore.CharacterPlan.Draft do
  @moduledoc """
  Private, unsaved constraints for one new character. Hold revision keys,
  never a whole catalogue or a copy of the account inventory in a LiveView.
  """
  alias Yap.{GameData, Gems, Trees}
  alias Yap.Calculations.{Equipment, Grants, Mechanics, Objective, Passives, Rules, Squire}
  alias Yap.Calculations.Synergies.{Hit, Recipes, Triggers}
  alias Yap.Explore.{Availability, Collection}
  alias Yap.Explore.CharacterPlan.Style
  alias Yap.Gear.Picker
  alias Yap.Users.Scope
  alias Yap.Stash.Season

  @derive {Inspect, only: [:version, :class]}
  defstruct [
    :owner,
    :class,
    :ascendancy,
    :style,
    :weapon,
    :form,
    :damage,
    :revision,
    :version,
    :gear_revision,
    :gem_revision,
    :mechanic,
    :synergy,
    :grant,
    :squire_skill,
    :level,
    :campaign,
    :ascendancy_points,
    :spirit,
    beast_spirit: 0,
    target_armour: 0,
    support_limit: 5,
    mana: 1000,
    recovery: 20,
    availability: %Availability{},
    scenario: :packs,
    use_owned: false,
    ritual_unlocked: false,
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
         {gear, gems} <- Mechanics.Release.available_pair(tree),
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
         {:ok, gear} <- Yap.Calculations.Mechanics.Release.fetch(tree, draft.gear_revision, draft.gem_revision),
         {:ok, picker} <- Picker.fetch(tree.version, draft.gear_revision) do
      {:ok, %{draft: draft, tree: tree, picker: picker, gear: gear, gems: gems}}
    else
      _ -> {:error, :catalogue}
    end
  end

  def load(_, _), do: {:error, :unavailable}

  def inventory(scope, draft, opts \\ [])

  def inventory(%Scope{user: %{id: owner}} = scope, %__MODULE__{owner: owner} = draft, opts) when is_binary(owner) do
    with %Collection{} = collection <- Collection.load(scope, %{"gear_revision" => draft.gear_revision}, opts) do
      plan = %{"revision" => draft.revision, "gem_revision" => draft.gem_revision}
      %{collection | items: Collection.items_for_plan(collection, plan)}
    end
  end

  def inventory(_, _, _), do: nil

  # Even a direction that ignores owned items will create its build in the
  # previewed stash. Changing seasons invalidates that decision. Unrelated
  # item edits need only invalidate previews that actually use those items.
  def preview_inventory(scope, %{use_owned: false}) do
    stash = Season.active(scope)
    %Collection{stash: stash, stash_id: stash.id, version: nil}
  end

  def preview_inventory(scope, draft), do: inventory(scope, draft)

  def version(draft, inventory), do: {inventory.stash_id, if(draft.use_owned, do: inventory.version)}

  def change(scope, draft, action) do
    with {:ok, ctx} <- load(scope, draft),
         {:ok, next} <- edit(scope, ctx, action),
         :ok <- validate(%{ctx | draft: next}) do
      {:ok, next}
    end
  end

  def validate(ctx) do
    with :ok <- Style.validate(ctx.draft), do: validate_choices(ctx)
  end

  defp validate_choices(%{draft: d, tree: tree, gems: gems, picker: picker} = ctx) do
    goal = objective(d)
    supported = Enum.map(Objective.available_priorities(d.ascendancy), &elem(&1, 0)) -- [:refunds]

    cond do
      not Map.has_key?(tree.classes, d.class) ->
        {:error, :class}

      not is_boolean(d.ritual_unlocked) or not Squire.valid?(d.squire_skill) ->
        {:error, :invalid}

      d.grant != nil and (d.synergy != nil or d.mechanic != nil or not valid_grant?(ctx)) ->
        {:error, :grant}

      d.synergy != nil and (d.mechanic != nil or not List.keymember?(Recipes.topics(), d.synergy, 0)) ->
        {:error, :synergy}

      not List.keymember?(Recipes.scenarios(), d.scenario, 0) ->
        {:error, :synergy}

      d.mechanic != nil and not List.keymember?(Mechanics.outcomes(), d.mechanic, 0) ->
        {:error, :mechanic}

      not (is_integer(d.level) and is_integer(d.campaign) and is_integer(d.ascendancy_points)) ->
        {:error, :allowance}

      d.support_limit not in 1..5 ->
        {:error, :support_limit}

      d.mana not in 1..999_999 or d.recovery not in 0..99_999 ->
        {:error, :mana}

      (d.spirit != nil and d.spirit not in 0..9999) or d.beast_spirit not in 0..9999 or
          d.target_armour not in 0..1_000_000 ->
        {:error, :conditions}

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

      map_size(d.pins) > Objective.limits().pins ->
        {:error, :limit}

      true ->
        Objective.validate(tree, d.class, %{"allocated" => %{}}, goal, :character)
    end
  end

  def objective(d) do
    pins = if d.grant, do: Map.put_new(d.pins, d.grant, true), else: d.pins

    pins =
      if d.style != nil and d.ascendancy == "Duelist2" and d.squire_skill != nil do
        Map.put_new(pins, "52006", true)
      else
        pins
      end

    %Objective{
      kind: :tree,
      ascendancy: d.ascendancy,
      level: d.level,
      campaign: d.campaign,
      ascendancy_points: d.ascendancy_points,
      weights: d.weights,
      pins: pins
    }
  end

  def skill?(gems, key), do: is_binary(key) and gems[key]["kind"] in ["skill", "spirit"]

  defp valid_grant?(%{draft: d} = ctx) do
    is_binary(d.ascendancy) and is_binary(d.grant) and
      Enum.any?(Grants.options(ctx), &(&1.key == d.grant and &1.branch == d.ascendancy))
  end

  def target(%{grant: key, ascendancy: branch}) when not is_nil(key), do: "grant:#{branch}:#{key}"
  def target(%{synergy: nil, mechanic: mechanic}), do: to_string(mechanic)
  def target(%{synergy: topic}), do: "skill:" <> to_string(topic)

  defp resolve_target("grant:" <> value, branch) do
    case String.split(value, ":", parts: 2) do
      [asc, key] when branch in [nil, "", asc] -> {:ok, nil, nil, key, asc}
      _ -> :error
    end
  end

  defp resolve_target(value, branch) do
    with {:ok, mechanic, synergy} <- parse(value) do
      {:ok, mechanic, synergy, nil, if(branch == "", do: nil, else: branch)}
    end
  end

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

    {totals, _, _} =
      Rules.passives(%{passives: entries, gear: ctx.gear, class: ctx.draft.class, ascendancy: goal.ascendancy})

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
        into:
          Map.merge(totals, %{
            charge_redirect: Triggers.charge_redirect(entries),
            storm_lord: Hit.storm_lord?(entries),
            all_damage_can_shock: Hit.all_damage_can_shock?(entries)
          }),
        do: {flag, 1}
  end

  defp edit(scope, %{draft: draft, picker: picker}, {:rule, action}) do
    with {:ok, rules} <- Availability.change(scope, picker, draft.availability, action) do
      {:ok, %{draft | availability: rules}}
    end
  end

  defp edit(_, %{draft: %{ascendancy: nil}}, {:focus, "grant:" <> _}), do: {:error, :ascendancy}

  defp edit(scope, ctx, {:focus, value}) when is_binary(value) do
    edit(scope, ctx, {:settings, %{"mechanic" => value}})
  end

  defp edit(_, %{draft: draft}, {:settings, fields}) when is_map(fields) do
    draft = Style.change(draft, fields)
    class = Map.get(fields, "class", draft.class)
    branch = if class == draft.class, do: Map.get(fields, "ascendancy", draft.ascendancy)
    value = Map.get(fields, "mechanic", target(draft))
    changed = class != draft.class or (branch || "") != (draft.ascendancy || "")
    value = if changed and draft.grant != nil and value == target(draft), do: "", else: value
    ritual = Map.get(fields, "ritual_unlocked", to_string(draft.ritual_unlocked))
    squire = Map.get(fields, "squire_skill", draft.squire_skill)
    scenario = Map.get(fields, "scenario", to_string(draft.scenario))
    owned = Map.get(fields, "use_owned", to_string(draft.use_owned))

    with true <- owned in ["true", "false"] and ritual in ["true", "false"],
         {:ok, mechanic, synergy, grant, asc} <- resolve_target(value, branch),
         {encounter, _} <- Enum.find(Recipes.scenarios(), fn {id, _} -> to_string(id) == scenario end) do
      {:ok,
       %{
         draft
         | class: class,
           ascendancy: asc,
           grant: grant,
           squire_skill:
             if asc == "Duelist2" and squire != "" and
                  (value in ["", "grant:Duelist2:52006"] or is_map_key(draft.pins, "52006")) do
               squire
             end,
           ritual_unlocked: asc == "Huntress3" and ritual == "true",
           mechanic: mechanic,
           synergy: synergy,
           scenario: encounter,
           use_owned: owned == "true",
           support_limit: number(fields, "support_limit", draft.support_limit),
           mana: number(fields, "mana", draft.mana),
           recovery: number(fields, "recovery", draft.recovery),
           spirit: if(fields["spirit"] == "", do: nil, else: number(fields, "spirit", draft.spirit)),
           beast_spirit: number(fields, "beast_spirit", draft.beast_spirit),
           target_armour: number(fields, "target_armour", draft.target_armour),
           level: number(fields, "level", draft.level),
           campaign: number(fields, "campaign", draft.campaign),
           ascendancy_points: number(fields, "ascendancy_points", draft.ascendancy_points)
       }}
    else
      _ -> {:error, :invalid}
    end
  end

  defp edit(scope, ctx, {:skill, "grant:" <> _ = target}), do: edit(scope, ctx, {:grant, target, true})

  defp edit(_, %{draft: d} = ctx, {:grant, "grant:" <> _ = target, choice}) do
    direct = Grants.options(ctx)

    provider =
      Enum.find(direct, &(Grants.target(&1) == target)) ||
        Enum.find(Grants.variants(ctx, direct), &(Grants.target(&1) == target and &1.choice == choice))

    case provider do
      nil -> {:error, :grant}
      grant when not is_nil(d.ascendancy) and d.ascendancy != grant.branch -> {:error, :ascendancy}
      grant -> {:ok, %{d | ascendancy: grant.branch, pins: Map.put_new(d.pins, grant.key, choice)}}
    end
  end

  defp edit(_, %{draft: d}, {:skill, id}), do: {:ok, %{d | skills: Enum.uniq(d.skills ++ [id])}}
  defp edit(_, %{draft: d}, {:remove_skill, id}), do: {:ok, %{d | skills: List.delete(d.skills, id)}}
  defp edit(_, %{draft: d}, {:pin, id, choice}), do: {:ok, %{d | pins: Map.put(d.pins, id, choice)}}

  defp edit(_, %{draft: d, tree: tree}, {:unpin, id}) do
    # A focus can require its provider on its own. Only a variant loses
    # its identity when the player removes the choice on that passive.
    grant = if id == d.grant and is_map_key(tree.choices["options"], id), do: nil, else: d.grant
    {:ok, %{d | pins: Map.delete(d.pins, id), grant: grant}}
  end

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

  def resources(draft, params \\ %{}) do
    for(
      key <- [:mana, :recovery, :spirit, :beast_spirit, :target_armour],
      value = Map.get(draft, key),
      into: %{},
      do: {to_string(key), to_string(value)}
    )
    |> Map.merge(params)
  end

  defp number(fields, key, default) do
    case Map.fetch(fields, key) do
      :error ->
        default

      {:ok, text} when is_binary(text) and byte_size(text) in 1..7 ->
        case Integer.parse(text) do
          {n, ""} -> n
          _ -> :invalid
        end

      _ ->
        :invalid
    end
  end
end
