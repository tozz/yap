defmodule Yap.Calculations.Objective do
  @moduledoc """
  Editable constraints for a shared passive route. A pin identifies a socket
  in this tree revision, including its selected effect when applicable.
  """
  alias Yap.Builds.Allocation

  defstruct kind: :route,
            origin: :current,
            ascendancy: nil,
            ascendancy_points: nil,
            pins: %{},
            excluded: MapSet.new(),
            travel: "dex",
            level: nil,
            campaign: nil,
            primary: :weighted,
            weights: %{}

  @goals [
    weighted: "Weighted goals",
    combat: "Saved combat goal",
    life: "Maximum life",
    armour: "Armour",
    evasion: "Evasion",
    shield: "Energy shield",
    viper_opening: "Viper Strike · opening poison",
    viper_limit: "Viper Strike · poison at limit"
  ]
  @primaries Keyword.keys(@goals)

  def primary_options, do: for({key, label} <- @goals, do: {label, key})
  def primary_label(key), do: Keyword.fetch!(@goals, key)
  def primary(value), do: Enum.find(@primaries, &(Atom.to_string(&1) == value))

  # Spare new attributes can add life. Preserve the player's saved
  # preference for the other goals and let equipment take precedence.
  def travel(%{primary: :life}), do: "str"
  def travel(goal), do: goal.travel

  # Each goal has one measurable unit. The last column is a comparison
  # scale for ranking different bonuses. These are preferences, never
  # conversion rates between damage and survival.
  @groups [
    {"Damage types",
     [
       {:generic_damage, "Generic damage", 10},
       {:physical_damage, "Physical damage", 10},
       {:elemental_damage, "Elemental damage", 10},
       {:fire_damage, "Fire damage", 10},
       {:cold_damage, "Cold damage", 10},
       {:lightning_damage, "Lightning damage", 10},
       {:chaos_damage, "Chaos damage", 10},
       {:decay, "Decay inflicted", 15}
     ]},
    {"Attacks and spells",
     [
       {:attack_damage, "Attack damage", 10},
       {:spell_damage, "Spell damage", 10},
       {:melee_damage, "Melee damage", 10},
       {:projectile_damage, "Projectile damage", 10},
       {:quiver_effect, "Equipped quiver bonuses", 10},
       {:elemental_attack, "Elemental damage with attacks", 12},
       {:accuracy_percent, "Accuracy rating", 10},
       {:critical_damage, "Critical damage bonus", 15},
       {:critical_unique, "Crit bonus vs. uniques", 20},
       {:hit_rare_unique, "Hit damage vs. rares and uniques", 20},
       {:hit_unique, "Hit damage vs. uniques", 20}
     ]},
    {"Resistance penetration",
     [
       {:elemental_penetration, "Elemental penetration", 5},
       {:fire_penetration, "Fire penetration", 6},
       {:cold_penetration, "Cold penetration", 6},
       {:lightning_penetration, "Lightning penetration", 6}
     ]},
    {"Speed and skills",
     [
       {:attack_speed, "Attack speed", 3},
       {:cast_speed, "Cast speed", 3},
       {:skill_speed, "Skill speed", 3},
       {:movement_speed, "Movement speed", 3},
       {:projectile_speed, "Projectile speed", 10},
       {:cooldown, "Cooldown recovery rate", 6},
       {:area_of_effect, "Area of effect", 6},
       {:skill_duration, "Skill effect duration", 10}
     ]},
    {"Life and defences",
     [
       {:life_percent, "Maximum life", 3},
       {:life_regen, "Life regeneration rate", 10},
       {:shield_percent, "Energy shield", 12},
       {:evasion_percent, "Evasion", 12},
       {:armour_percent, "Armour", 12},
       {:block_chance, "Block chance", 5},
       {:stun_threshold, "Stun threshold", 12},
       {:ailment_threshold, "Elemental ailment threshold", 12}
     ]},
    {"Resistances",
     [
       {:fire, "Fire resistance", 5},
       {:cold, "Cold resistance", 5},
       {:lightning, "Lightning resistance", 5},
       {:chaos, "Chaos resistance", 5}
     ]},
    {"Mana and Spirit",
     [
       {:mana_percent, "Maximum mana", 3},
       {:mana_regen, "Mana regeneration rate", 10},
       {:reservation, "Spirit reservation efficiency", 3},
       {:companion_efficiency, "Companion reservation efficiency", 6},
       {:herald_efficiency, "Herald reservation efficiency", 6}
     ]},
    {"Ailments",
     [
       {:poison, "Poison magnitude", 10},
       {:opening, "Extra poison magnitude vs. unpoisoned", 30},
       {:duration, "Poison duration", 10},
       {:faster, "Faster poison", 5},
       {:bleed, "Bleeding magnitude", 10},
       {:bleed_duration, "Bleeding duration", 10},
       {:ignite, "Ignite magnitude", 10},
       {:ignite_duration, "Ignite duration", 10},
       {:shock, "Shock magnitude", 10},
       {:chill, "Chill magnitude", 10}
     ]},
    {"Minions, companions and totems",
     [
       {:minion_damage, "Minion damage", 10},
       {:minion_life, "Minion maximum life", 10},
       {:companion_damage, "Companion damage", 12},
       {:companion_life, "Companion maximum life", 12},
       {:totem_damage, "Totem damage", 15},
       {:totem_life, "Totem life", 15}
     ]},
    {"Current build", [{:refunds, "Fewer refunds", 1}]}
  ]
  @priorities Enum.flat_map(@groups, &elem(&1, 1))
  @keys Enum.map(@priorities, &elem(&1, 0))

  def priorities, do: @priorities
  def priorities(goal), do: for(key <- @keys, is_map_key(goal.weights, key), do: key)
  def priority_label(key), do: elem(List.keyfind(@priorities, key, 0), 1)

  # Only Assassin has the reviewed modifier for hits against uniques.
  def priority_groups("Shadow1"), do: @groups
  def priority_groups(_), do: for({name, group} <- @groups, do: {name, List.keydelete(group, :hit_unique, 0)})

  def available_priorities(ascendancy), do: Enum.flat_map(priority_groups(ascendancy), &elem(&1, 1))

  def valid_weights?(weights) when is_map(weights) and map_size(weights) <= length(@keys) do
    Enum.all?(weights, fn {key, value} -> key in @keys and value in 1..10 end)
  end

  def valid_weights?(_), do: false

  def ready(%{kind: :route, pins: pins}) when map_size(pins) == 0, do: {:error, :empty}

  def ready(%{kind: :tree, primary: primary}) when primary in @primaries and primary != :weighted, do: :ok

  def ready(%{kind: :tree, weights: weights}) do
    if Map.delete(weights, :refunds) == %{} do
      {:error, :no_goals}
    else
      :ok
    end
  end

  def ready(_), do: :ok

  # Only Explore narrows the allowance. The saved plan has no level and
  # always validates with the complete limits of its immutable export.
  def allowance(tree, goal) do
    limits = tree.limits

    asc =
      case goal do
        %{kind: :tree, ascendancy: nil} -> 0
        %{kind: :tree, ascendancy_points: n} when is_integer(n) -> n
        _ -> limits["ascendancy"]
      end

    %{
      limits
      | "level" => goal.level || limits["level"],
        "quests" => goal.campaign || limits["quests"],
        "ascendancy" => asc
    }
  end

  @max_pins 8
  @max_exclusions 16

  def limits, do: %{pins: @max_pins, excluded: @max_exclusions}

  def with_defaults(goal, tree, level) do
    %{
      goal
      | level: goal.level || level,
        campaign: goal.campaign || tree.limits["quests"],
        ascendancy_points: goal.ascendancy_points || tree.limits["ascendancy"]
    }
  end

  def new(tree, class, state) do
    {attribute, _} = Enum.min_by(tree.classes[class]["base"], fn {key, amount} -> {-amount, key} end)
    %__MODULE__{ascendancy: state["ascendancy"], travel: attribute}
  end

  def branch(character, id), do: Enum.find(character["ascendancies"], &(&1["id"] == id))

  def locked?(tree, state) do
    Enum.any?(state["allocated"], fn {key, _} -> not is_nil(tree.nodes[key]["ascendancyId"]) end)
  end

  defp targets(goal), do: Map.keys(goal.pins) ++ MapSet.to_list(goal.excluded)

  def constrained?(tree, goal) do
    Enum.any?(targets(goal), fn key ->
      node = tree.nodes[key]
      node["ascendancyId"] || node["unlockConstraint"]["ascendancy"]
    end)
  end

  def set_conflict?(state, goal), do: Enum.any?(targets(goal), &set_node?(state, &1))

  def validate(tree, class, state, goal, purpose \\ :routes)

  def validate(tree, class, state, %__MODULE__{pins: pins, excluded: %MapSet{} = excluded} = goal, purpose)
      when is_map(pins) and goal.travel in ~w(str dex int) and goal.kind in [:route, :tree] do
    branch = branch(tree.classes[class], goal.ascendancy)
    pool = branch["base"] || branch["id"]
    keys = targets(goal)

    cond do
      goal.origin not in [:current, :class] or (goal.kind == :route and goal.origin != :current) ->
        {:error, :origin}

      not (is_nil(goal.level) or goal.level in 1..tree.limits["level"]) or
        not (is_nil(goal.ascendancy_points) or goal.ascendancy_points in 0..tree.limits["ascendancy"]) or
          not (is_nil(goal.campaign) or goal.campaign in 0..tree.limits["quests"]) ->
        {:error, :allowance}

      goal.primary not in @primaries or not valid_weights?(goal.weights) ->
        {:error, :priority}

      above_limit?(purpose, map_size(pins), MapSet.size(excluded)) ->
        {:error, :limit}

      goal.ascendancy != nil and is_nil(branch) ->
        {:error, :ascendancy}

      state["ascendancy"] != goal.ascendancy and locked?(tree, state) ->
        {:error, :ascendancy}

      Enum.any?(pins, fn {key, _} -> MapSet.member?(excluded, key) end) ->
        {:error, :conflict}

      Enum.any?(keys, &(not available?(tree, &1, pool, goal.ascendancy))) ->
        {:error, :socket}

      Enum.any?(pins, fn {key, value} -> not choice?(tree, key, value) end) ->
        {:error, :choice}

      true ->
        :ok
    end
  end

  def validate(_, _, _, _, _), do: {:error, :invalid}

  # Draft validation has already bounded the player's pins. A character
  # can also require a grant, its entrance, a mechanic and a transfer.
  defp above_limit?(:character, pins, excluded), do: pins > @max_pins + 4 or excluded > @max_exclusions

  # Saved goals have already passed the player limits. A server-generated
  # experiment may also require one source and avoid its verified blockers.
  defp above_limit?(purpose, pins, excluded) when purpose in [:fit, :equipment],
    do: pins > @max_pins + 1 or excluded > @max_exclusions + 4

  defp above_limit?(_, pins, excluded), do: pins > @max_pins or excluded > @max_exclusions

  def available?(tree, key, pool, asc) do
    Allocation.eligible?(tree, key, pool, :shared) and tree.nodes[key]["unlockConstraint"]["ascendancy"] in [nil, asc]
  end

  def set_node?(state, key), do: Enum.any?(state["sets"] || %{}, fn {_, nodes} -> Map.has_key?(nodes, key) end)

  defp choice?(tree, key, value) do
    case tree.choices["options"][key] do
      nil -> value == true
      options -> Enum.any?(options, &(&1["key"] == value))
    end
  end
end
