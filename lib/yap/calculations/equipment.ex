defmodule Yap.Calculations.Equipment do
  @moduledoc """
  Private equipment input. A reference identifies a concrete base or unique in
  the build's Gear snapshot. Player values are totals from the item, including
  implicits, never a guess at which modifiers a planned base might receive.
  """

  alias Yap.Calculations.WeaponDamage
  alias Yap.Calculations.Mechanics.{EquipmentRoles, ItemModifiers, Quivers, Release}
  alias Yap.Gear.Picker

  @shared ~w(helmet body gloves boots amulet ring1 ring2 belt)
  @hands ~w(main1 off1 main2 off2 main3 off3)
  @slots @shared ++ @hands
  @defences [
    {"armour", :armour, "Armour"},
    {"evasion", :evasion, "Evasion rating"},
    {"energy_shield", :shield, "Energy shield"}
  ]

  # Measured contributions only. Nothing here asserts that an item is
  # craftable or that all the affixes of a rare have been entered.
  @bonuses [
    {:str, "Strength", 0..999},
    {:dex, "Dexterity", 0..999},
    {:int, "Intelligence", 0..999},
    {:life, "Maximum life", 0..9999},
    {:spirit, "Spirit", 0..999},
    {:fire, "Fire resistance (%)", -200..200},
    {:cold, "Cold resistance (%)", -200..200},
    {:lightning, "Lightning resistance (%)", -200..200},
    {:chaos, "Chaos resistance (%)", -200..200}
  ]

  def slots(set) when set in ~w(1 2 3), do: ["main" <> set, "off" <> set | @shared]
  def slots(_), do: []

  # A measured roll or grant moves with the private copy, including a
  # legal hand swap. Anonymous targets only have their original slot.
  def source(equipment, slot) do
    case get_in(equipment, [:instances, slot]) do
      instance when is_binary(instance) -> instance
      kind -> {slot, kind}
    end
  end

  # A physical item can be shared across sets but never worn twice in
  # the same set. Include stored hands even if a milestone hides set III.
  def distinct?(loadout) do
    Enum.all?(~w(1 2 3), fn branch ->
      ids = loadout |> Map.take(slots(branch)) |> Map.values()
      Enum.uniq(ids) == ids
    end)
  end

  def catalogue_item(picker, id) when is_binary(id) and byte_size(id) <= 512 do
    with true <- String.starts_with?(id, ["base:", "unique:"]),
         %{} = item <- picker.items[id] do
      %{item | slots: usable_slots(item)}
    else
      _ -> nil
    end
  end

  def catalogue_item(_, _), do: nil

  def search(version, revision, slot, query, offset, gem_revision \\ nil)

  def search(version, revision, slot, query, offset, gem_revision) when slot in @slots do
    with {:ok, picker} <- Picker.inventory(version, revision, gem_revision) do
      Picker.search(picker, %{"slot" => slot, "query" => query, "kind" => "all", "offset" => offset}, &allowed?/2)
    end
  end

  def search(_, _, _, _, _, _), do: :error

  defp allowed?(%{summary: %{id: "type:" <> _}}, _), do: false
  defp allowed?(item, slot), do: slot in usable_slots(item)

  # Inventory can hold an unverified base too. Check the pairing and
  # Giant's Blood on the chosen tree before treating it as active.
  defp usable_slots(%{class: class}) when class in ["Two Hand Mace", "Two Hand Sword", "Two Hand Axe"], do: @hands
  defp usable_slots(%{class: class}) when class in ~w(Spear Flail), do: ~w(main1 main2 main3)
  defp usable_slots(item), do: item.slots

  def describe(gear, "base:" <> key) do
    case gear["bases"][key] do
      nil ->
        :error

      base ->
        gear = Release.for_items(gear)
        quiver = Quivers.read(key, base, gear)

        {:ok,
         %{
           name: base["name"],
           withheld: Release.held_base?(gear, key),
           type: base["item_class"],
           tags: base["tags"],
           implicits: base["implicits"] || [],
           defences: defences(base),
           weapon: weapon?(base),
           requirements: if(quiver, do: %{level: nil, str: 0, dex: 0, int: 0}, else: requirements(base, nil)),
           quiver: quiver,
           bonuses: @bonuses ++ (quiver[:fields] || []),
           grants: base["skills_granted"] || [],
           effects: [],
           outside: [],
           flags: [],
           unique: false
         }}
    end
  end

  def describe(gear, "unique:" <> key) do
    case gear["uniques"][key] do
      nil ->
        :error

      item ->
        base = gear["bases"][item["base"]]
        gear = Release.for_items(gear)
        binding = ItemModifiers.bind(item, gear)
        {bonuses, flags, outside, reviewed} = unique_rules(binding, item, gear)
        role = if binding || (not reviewed and flags == []), do: EquipmentRoles.read(item, gear)

        {:ok,
         %{
           name: item["name"],
           planning: role,
           type: base["item_class"] || item["item_class"],
           tags: base["tags"] || [],
           implicits: base["implicits"] || [],
           defences: defences(base),
           weapon: weapon?(base),
           requirements: if(binding, do: binding.requirements, else: unique_requirements(base, item, flags)),
           fixed: if(binding, do: binding.fixed, else: %{}),
           bonuses: bonuses,
           grants: if(reviewed, do: Yap.Calculations.Profiles.grants(item), else: []),
           effects: if(Release.item?(gear, item), do: item["effects"] || [], else: []),
           outside: outside,
           flags: flags,
           cold_dagger: Yap.Calculations.Profiles.cold_dagger?(item, gear),
           reviewed: reviewed,
           unique: true
         }}
    end
  end

  def describe(_, _), do: :error

  @doc "A bare catalogue target uses the base requirement. A crafted copy can require a higher level."
  def describe_target(gear, id) do
    case describe(gear, id) do
      {:ok, %{quiver: %{level: level}} = description} ->
        {:ok, put_in(description.requirements.level, level)}

      other ->
        other
    end
  end

  defp defences(base) do
    for {property, key, label} <- @defences, base["properties"][property], do: {key, label, 0..99_999}
  end

  defp weapon?(base), do: is_integer(base["properties"]["attack_time"])

  def bonuses(%{quiver: %{optional: extra}, bonuses: fields}), do: Enum.uniq(fields ++ extra)
  def bonuses(item), do: item.bonuses
  def fields(item), do: bonuses(item) ++ item.defences

  @doc "All searchable measurement labels, including fields specific to reviewed uniques."
  def measurement_labels do
    bonuses = for {key, label, _} <- @bonuses, do: {key, label}
    defences = for {_, key, label} <- @defences, do: {key, label}

    Enum.uniq(
      bonuses ++
        defences ++ Yap.Calculations.Profiles.measurement_labels() ++ ItemModifiers.labels() ++ Quivers.labels()
    )
  end

  defp unique_requirements(base, item, flags) do
    requirements = requirements(base, item["required_level"])

    # The Prisoner's Manacles double their base attribute requirements.
    if item["game_id"] == "The Prisoner's Manacles" and :no_immobilise in flags and is_map_key(requirements, :str) do
      %{requirements | str: requirements.str * 2, dex: requirements.dex * 2, int: requirements.int * 2}
    else
      requirements
    end
  end

  defp requirements(base, level) do
    case base["requirements"] do
      %{"level" => lvl, "strength" => str, "dexterity" => dex, "intelligence" => int} ->
        %{level: max(lvl, level || 0), str: str, dex: dex, int: int}

      _ ->
        %{level: level}
    end
  end

  defp unique_rules(%{fields: fields, flags: flags}, _, _), do: {fields, flags, [], true}

  defp unique_rules(nil, item, gear) do
    case Yap.Calculations.Profiles.fetch(item, gear) do
      {:ok, fields, flags, outside} ->
        {fields, flags, outside, true}

      :unreviewed ->
        case Yap.Calculations.Profiles.restriction(item, gear) do
          {flag, remaining} -> {@bonuses, [flag], remaining, false}
          nil -> {@bonuses, [], item["effects"] || [], false}
        end
    end
  end

  @doc "Recover the original copy before storing it or checking it against another review."
  def stored(%{measured: rolls, excluded: excluded} = item) do
    item
    |> Map.drop([:measured, :excluded])
    |> Map.put("rolls", rolls)
    |> Map.merge(Map.take(excluded, ~w(required_level damage)))
  end

  def stored(item), do: item

  @doc """
  Interpret stored measurements against the currently reviewed item
  profile. A new review can introduce or withdraw grouped values and
  change their bounds. Keep other measurements out of calculations and available
  to the owner until they actually edit this item.
  """
  def measured(gear, %{measured: _, excluded: _} = item), do: measured(gear, stored(item))

  def measured(gear, %{"item" => id, "rolls" => rolls} = item) when is_map(rolls) do
    with {:ok, profile} <- describe(gear, id) do
      checked = profile |> measured_rolls(item, rolls) |> measured_damage(profile, rolls)

      case level(item["required_level"], minimum_level(profile)) do
        {:ok, _} ->
          checked

        :error ->
          checked |> Map.put("required_level", nil) |> exclude(rolls, "required_level", item["required_level"])
      end
    else
      _ -> item
    end
  end

  def measured(_, item), do: item

  defp measured_damage(%{"damage" => ranges} = item, profile, rolls) do
    with {:ok, damage} <- WeaponDamage.validate(ranges),
         false <- accepts_damage?(profile, damage) do
      item |> Map.delete("damage") |> exclude(rolls, "damage", ranges)
    else
      _ -> item
    end
  end

  defp measured_damage(item, _, _), do: item

  defp exclude(item, rolls, key, value) do
    Map.merge(item, %{measured: rolls, excluded: Map.put(item[:excluded] || %{}, key, value)})
  end

  defp measured_rolls(_, item, rolls) when map_size(rolls) == 0, do: item

  defp measured_rolls(profile, item, rolls) do
    if values(fields(profile), rolls) == :error do
      limits = Map.new(fields(profile), fn {stat, _, range} -> {Atom.to_string(stat), range} end)

      grouped =
        rolls
        |> combine(limits, "all", ~w(str dex int))
        |> combine(limits, "elemental_resistances", ~w(fire cold lightning))

      {known, ignored} =
        Map.split_with(grouped, fn {key, amount} ->
          is_integer(amount) and Map.has_key?(limits, key) and amount in limits[key]
        end)

      Map.merge(item, %{"rolls" => known, measured: rolls, excluded: ignored})
    else
      item
    end
  end

  defp combine(rolls, limits, target, keys) do
    ordered = Enum.map(keys, &Map.get(rolls, &1))

    with false <- Map.has_key?(rolls, target),
         %Range{} = allowed <- limits[target],
         [n] when is_integer(n) <- Enum.uniq(ordered),
         true <- n in allowed do
      rolls |> Map.drop(keys) |> Map.put(target, n)
    else
      _ -> rolls
    end
  end

  def validate(gear, %{"item" => id, "rolls" => rolls} = item) when is_map(rolls) do
    name = Map.get(item, "label", "")

    with true <-
           is_binary(name) and byte_size(name) <= 160 and String.valid?(name) and not String.contains?(name, <<0>>),
         true <- String.length(name) <= 40,
         {:ok, description} <- describe(gear, id),
         {:ok, values} <- values(fields(description), rolls),
         {:ok, damage} <- WeaponDamage.validate(Map.get(item, "damage", %{})),
         true <- accepts_damage?(description, damage),
         {:ok, level} <- level(item["required_level"], minimum_level(description)) do
      entry = %{"item" => id, "rolls" => values, "label" => String.trim(name), "required_level" => level}
      {:ok, if(damage == %{}, do: entry, else: Map.put(entry, "damage", damage))}
    else
      _ -> :error
    end
  end

  def validate(_, _), do: :error

  defp accepts_damage?(description, damage) do
    (description.weapon or not is_nil(description[:quiver]) or damage == %{}) and
      Quivers.damage_status(description, damage) in [:ok, :missing]
  end

  defp minimum_level(profile), do: profile[:quiver][:level] || profile.requirements.level

  defp level(nil, _), do: {:ok, nil}
  defp level("", _), do: {:ok, nil}

  defp level(text, base) do
    case number(text) do
      value when value in 1..100 and (is_nil(base) or value >= base) -> {:ok, value}
      _ -> :error
    end
  end

  defp values(bonuses, rolls) do
    allowed = Map.new(bonuses, fn {key, _, range} -> {Atom.to_string(key), range} end)

    Enum.reduce_while(rolls, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      case {allowed[key], number(value)} do
        {nil, _} ->
          {:halt, :error}

        {_, :blank} ->
          {:cont, {:ok, acc}}

        {range, n} when is_integer(n) ->
          if n in range do
            {:cont, {:ok, Map.put(acc, key, n)}}
          else
            {:halt, :error}
          end

        _ ->
          {:halt, :error}
      end
    end)
  end

  defp number(""), do: :blank
  defp number(n) when is_integer(n), do: n

  defp number(text) when is_binary(text) and byte_size(text) <= 6 do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> :error
    end
  end

  defp number(_), do: :error

  # The private level can exceed the base level, and on a crafted
  # quiver it supplies the otherwise unknown requirement.
  def copy_level(item, raw) do
    requirements = %{item.requirements | level: raw["required_level"] || item.requirements.level}
    Map.merge(item, %{requirements: requirements, invalid_level: not is_nil(raw[:excluded]["required_level"])})
  end

  def resolve(_, _, _, nil), do: {:ok, %{level: 100, items: %{}}}

  def resolve(gear, version, set, %{level: level, items: items} = selection)
      when level in 1..100 and is_map(items) and map_size(items) <= 10 do
    with {:ok, picker} <- Picker.fetch(version, gear["revision"]) do
      # Keep private copy identity separate from measured item values.
      # Two otherwise identical items can grant different skill ranks.
      loadout = Map.merge(%{level: level, items: %{}}, Map.take(selection, [:instances]))

      Enum.reduce_while(items, {:ok, loadout}, fn {slot, raw}, {:ok, acc} ->
        with true <- slot in slots(set),
             {:ok, %{"item" => id, "rolls" => rolls, "required_level" => level} = entry} <- validate(gear, raw),
             %{slots: permitted, class: class} <- catalogue_item(picker, id),
             true <- slot in permitted,
             {:ok, item} <- describe(gear, id) do
          bonuses = for {key, _, _} <- fields(item), value = rolls[Atom.to_string(key)], into: %{}, do: {key, value}
          optional = for {key, _, _} = field <- item[:quiver][:optional] || [], is_map_key(bonuses, key), do: field
          item = copy_level(item, Map.put(raw, "required_level", level))

          equipped =
            Map.merge(item, %{
              slot: slot,
              type: class,
              values: bonuses,
              bonuses: item.bonuses ++ optional,
              damage: Map.get(entry, "damage", %{}),
              id: id
            })

          {:cont, {:ok, put_in(acc, [:items, slot], equipped)}}
        else
          _ -> {:halt, :error}
        end
      end)
    end
  end

  def resolve(_, _, _, _), do: :error
end
