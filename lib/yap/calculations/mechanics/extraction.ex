defmodule Yap.Calculations.Mechanics.Extraction do
  @moduledoc """
  Turn confirmed properties of individual sources into effects. Reuse
  the narrow projections used during search and combat. An observed
  stat, a selectable bonus, a grant and a scored modifier are distinct.
  """
  alias Yap.Calculations.{Ascendancy, Branches, Passives, Profiles, Rules}
  alias Yap.Calculations.Ascendancy.{Bonuses, Variants}
  alias Yap.Calculations.Mechanics.{CombatStats, Facts, Knowledge, Modifiers, Recurring, Uses}

  def passive(id, node, socket, input, scaling) do
    {values, _} = Rules.contributions_with_coverage(node, input)
    stats = node.source["stats"] || %{}
    # A numeric modifier can be priced once allocated even when it is
    # not safe to buy the whole node for a single weighted benefit.
    eligible =
      cond do
        values == %{} -> %{}
        socket["ascendancyId"] -> Ascendancy.minor_bonuses(input.tree, input.key, Map.put(node, :choice, nil), input)
        Branches.optional?(input.tree, input.key) -> values
        true -> %{}
      end

    measured = for {stat, value} <- values, do: modifier(id, node, stat, value, is_map_key(eligible, stat))

    {observed, gaps, drift} =
      Enum.reduce(stats, {[], [], false}, fn {key, amount}, {effects, missing, drift} ->
        cond do
          CombatStats.known?(key) and is_integer(amount) ->
            optional = is_nil(socket["ascendancyId"]) and Branches.optional?(input.tree, input.key)
            {[CombatStats.effect(id, node, key, amount, optional) | effects], missing, drift}

          Recurring.known?(key) ->
            case Recurring.effect(id, node, key, amount) do
              nil -> {effects, [key | missing], true}
              fact -> {[fact | effects], missing, drift}
            end

          key == "display_travellers_wisdom_extra_attribute_options" ->
            case wisdom(id, node, socket, amount, input) do
              nil -> {effects, [key | missing], true}
              fact -> {[fact | effects], missing, drift}
            end

          key == "display_passive_attribute_text" ->
            case travel(id, node, socket, amount) do
              nil -> {effects, [key | missing], true}
              travel -> {[travel | effects], missing, drift}
            end

          Modifiers.keys(key) != nil and is_integer(amount) ->
            {effects, missing, drift}

          true ->
            {effects, [key | missing], drift or CombatStats.known?(key)}
        end
      end)

    options = input.tree.choices["options"][input.key] || []
    children = for %{"child" => true, "key" => key} <- options, do: key

    choice =
      if socket["isMultipleChoice"] == true and children != [] do
        %Facts{
          source: id,
          name: node.name,
          effect: node.id,
          category: :choice,
          operation: :choose,
          subject: :passive_option,
          modifies: %{one_of: children}
        }
      end

    grants = grant(id, node, socket, scaling)

    options =
      case id do
        {:ascendancy, key} -> Variants.reviewed(input.tree, input.gear, key)
        _ -> nil
      end

    purchases = purchases(id, node, socket, input, options)

    %{
      effects: measured ++ observed ++ grants ++ List.wrap(choice) ++ purchases,
      gaps: gaps,
      drift: drift or options == :drift or CombatStats.drift?(stats),
      numeric: measured != []
    }
  end

  # A reviewed optional purchase is recommendation evidence. Its
  # contribution to a calculated stat is decided independently above.
  defp purchases(id, node, %{"ascendancyId" => branch}, input, options) when is_binary(branch) do
    cond do
      is_list(options) ->
        [
          %Facts{
            source: id,
            name: node.name,
            effect: node.id,
            category: :choice,
            subject: :ascendancy,
            operation: :choose,
            modifies: %{one_of: options},
            conditions: [:selected_option],
            input_keys: Map.keys(node.source["stats"]),
            capabilities: [:recognize, :recommend]
          }
        ]

      Variants.child?(node) ->
        [
          %Facts{
            source: id,
            name: node.name,
            effect: node.id,
            category: :ascendancy_bonus,
            subject: :ascendancy,
            operation: :option,
            input_keys: Map.keys(node.source["stats"])
          }
        ]

      Bonuses.evidence(input.tree, input.key, Map.put(node, :choice, nil)) ->
        [
          %Facts{
            source: id,
            name: node.name,
            effect: node.id,
            category: :ascendancy_bonus,
            subject: :ascendancy,
            operation: :allocate,
            conditions: [:remaining_points],
            input_keys: Map.keys(node.source["stats"]),
            capabilities: [:recognize, :recommend]
          }
        ]

      true ->
        []
    end
  end

  defp purchases(_, _, _, _, _), do: []

  defp modifier(id, node, stat, value, eligible) do
    {subject, operation, condition} = Modifiers.scope(stat)

    %Facts{
      source: id,
      name: node.name,
      effect: node.id,
      category: :modifier,
      owner: Modifiers.owner(stat),
      subject: subject,
      operation: operation,
      modifies: %{stat => value},
      prevents: Modifiers.prevents(stat),
      damage: Modifiers.damage(stat, value),
      conditions: if(condition == :always, do: [], else: [condition]),
      capabilities: Uses.modifier(stat, value, eligible)
    }
  end

  # The display marker is 2 on attributes1 and 1 on the other sockets.
  # Both exports give a single choice. Its magnitude belongs to the tree.
  defp travel(id, node, %{"isGenericAttribute" => true}, marker) when marker in [1, 2] do
    amount = Passives.travel_amount()

    if node.text == ["+#{amount} to any [Attributes|Attribute]"] do
      %Facts{
        source: id,
        name: node.name,
        effect: node.id,
        category: :choice,
        operation: :choose,
        subject: :attribute,
        conditions: [:select_attribute],
        modifies: %{one_of: [:str, :dex, :int], amount: amount},
        capabilities: [:recognize, :calculate, :recommend]
      }
    end
  end

  defp travel(_, _, _, _), do: nil

  defp wisdom({:ascendancy, key} = source, node, %{"ascendancyId" => "Ranger3"}, 1, input) do
    with %{"key" => ^key, "effects" => options} when is_map(options) <- input.tree.choices["wisdom"],
         %{} = bonuses <- Rules.wisdom_options(options, input.gear) do
      %Facts{
        source: source,
        name: node.name,
        effect: node.id,
        category: :choice,
        operation: :choose,
        subject: :travel_bonus,
        conditions: [:allocated_notable, :instead_of_attribute],
        modifies: %{one_of: bonuses},
        capabilities: [:recognize, :calculate]
      }
    else
      _ -> nil
    end
  end

  defp wisdom(_, _, _, _, _), do: nil

  defp grant(source, %{source: %{"granted_skill" => id}} = node, %{"isNotable" => true}, scaling) when is_binary(id) do
    List.wrap(grant_effect(source, node.name, id, scaling, :allocated_notable))
  end

  defp grant(_, _, _, _), do: []

  def item_grants(source, name, origins, scaling) do
    for origin <- origins do
      grant_effect(source, name, origin, scaling, :equipped)
    end
  end

  defp grant_effect(source, name, origin, scaling, condition) do
    if grant = Knowledge.grant(origin, scaling[origin]) do
      %Facts{
        source: source,
        name: name,
        effect: grant.effect,
        origin: origin,
        category: :grant,
        conditions: [condition],
        operation: :grant,
        subject: :active_skill,
        modifies: %{weapons: grant.weapons, types: grant.types}
      }
    end
  end

  def notable(source, node, needs) do
    %Facts{
      source: source,
      name: node.name,
      effect: node.id,
      category: :notable,
      subject: :ascendancy,
      conditions: needs,
      capabilities: [:recognize, :recommend]
    }
  end

  def pairs(_, _, _, []), do: []

  def pairs(source, gem, %{"effects" => [main | _]}, roles) do
    for {role, event} <- roles do
      %Facts{
        source: source,
        name: gem["name"],
        effect: main["id"],
        origin: gem["id"],
        category: :partnership,
        operation: role,
        subject: event,
        conditions: [:legal_socket, :compatible_style, :weapon_requirements, :second_action],
        capabilities: [:recognize, :recommend, :combat]
      }
    end
  end

  def socket(source, gem, [main | _], role) do
    squire? = role == :squire_attack

    %Facts{
      source: source,
      name: gem["name"],
      effect: main["id"],
      origin: gem["id"],
      owner: if(squire?, do: :squire, else: :player),
      category: if(squire?, do: :squire_attack, else: :socket),
      operation: :suggest,
      subject: role,
      conditions: socket_conditions(role, gem, main),
      capabilities: [:recognize, :recommend]
    }
  end

  defp socket_conditions(:utility, _, %{"id" => "ArmourBreakerPlayer"}),
    do: [:legal_socket, :manual_cast, :weapon_requirements, :hit]

  defp socket_conditions(:utility, gem, %{"active_skill" => %{"types" => types}}) do
    if "Mark" in types do
      [:legal_socket, :manual_cast, :marked_target]
    else
      socket_conditions(:utility, gem)
    end
  end

  defp socket_conditions(role, gem, _), do: socket_conditions(role, gem)

  defp socket_conditions(:squire_attack, _), do: [:own_weapon, :own_socket]
  defp socket_conditions(:starter, _), do: [:legal_socket, :compatible_style, :weapon_requirements]
  defp socket_conditions(:utility, %{"kind" => "spirit"}), do: [:legal_socket, :compatible_skill, :spirit]
  defp socket_conditions(:utility, _), do: [:legal_socket, :manual_cast, :curse_delay]

  defp socket_conditions(:automatic_link, gem) do
    active =
      cond do
        "Minion Pact" in gem["families"] -> [:minion_present]
        "Charge Profusion" in gem["families"] -> [:charge_source]
        "Heightened Charges" in gem["families"] -> [:charge_source]
        gem["lineage"] -> [:exact_support_count, :trade]
        true -> []
      end

    [:legal_socket, :linked_skill | active]
  end

  defp socket_conditions(_, _), do: [:legal_socket]

  def dagger(source, name, bonuses) do
    for range <- bonuses do
      %Facts{
        source: source,
        name: name,
        effect: elem(source, 1),
        category: :implicit,
        subject: :darkness_capacity,
        operation: :add,
        modifies: %{maximum_darkness: range},
        conditions: [:active_dagger, :measured_roll],
        capabilities: [:recognize, :calculate, :combat]
      }
    end
  end

  def unique(source, item, gear) do
    node = %{id: item["game_id"], name: item["name"]}

    case Profiles.fetch(item, gear) do
      {:ok, fields, flags, _} ->
        rolls =
          for {stat, _, low..high//1} <- fields do
            fact = modifier(source, node, stat, {low, high}, false)
            %{fact | conditions: [:measured_roll, :equipped | fact.conditions], capabilities: [:recognize, :calculate]}
          end

        rolls ++ Enum.map(flags, &flag(source, node, &1))

      :unreviewed ->
        cond do
          restriction = Profiles.restriction(item, gear) ->
            [flag(source, node, elem(restriction, 0))]

          Profiles.cold_dagger?(item, gear) ->
            [
              %Facts{
                source: source,
                name: node.name,
                effect: node.id,
                category: :weapon,
                subject: :weapon_damage,
                operation: :replace,
                damage: %{types: [:cold]},
                prevents: [:physical_hit],
                conditions: [:equipped, :this_weapon],
                capabilities: [:recognize, :calculate]
              }
            ]

          true ->
            []
        end
    end
  end

  defp flag(source, node, flag) do
    {stat, value} = Modifiers.item_flag(flag)
    fact = modifier(source, node, stat, value, false)
    %{fact | conditions: [:equipped | fact.conditions], capabilities: [:recognize, :calculate]}
  end
end
