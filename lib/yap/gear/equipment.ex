defmodule Yap.Gear.Equipment do
  @moduledoc """
  RePoE's base classes are more specific than the unique-item families.
  Slots describe where to look for an item. Equipping two items together,
  dual wielding and character-specific exceptions are separate rules.
  """

  @families %{
    "Mace" => ["One Hand Mace", "Two Hand Mace"],
    "Sword" => ["One Hand Sword", "Two Hand Sword"],
    "Axe" => ["One Hand Axe", "Two Hand Axe"],
    "Shield" => ~w(TowerShield Targe CrestShield Buckler),
    "Focii" => ["Focus"],
    "Flask" => ~w(LifeFlask ManaFlask),
    "Charm" => ["UtilityFlask"]
  }
  @family for {family, classes} <- @families, class <- classes, into: %{}, do: {class, family}
  @weapons ~w(Mace Sword Axe Spear Claw Dagger Warstaff Flail Wand Staff Bow Crossbow Sceptre TrapTool Talisman)
  @slots %{
    "Body Armour" => "body",
    "Helmet" => "helmet",
    "Gloves" => "gloves",
    "Boots" => "boots",
    "Amulet" => "amulet",
    "Ring" => "ring",
    "Belt" => "belt",
    "Jewel" => "jewel",
    "Flask" => "flask",
    "Charm" => "charm",
    "Shield" => "offhand",
    "Quiver" => "offhand",
    "Focii" => "offhand"
  }

  def family(class), do: Map.get(@family, class, class)
  def slot(family) when family in @weapons, do: "weapon"
  def slot(family), do: @slots[family]

  def bases!(items, classes) do
    bases =
      for {id, item} <- items, equipment?(item), into: %{} do
        check!(Regex.match?(~r/\AMetadata\/[Ii]tems\/(?:\w+\/)*\w+\z/, id), "Invalid equipment ID")
        check!(integer?(item["drop_level"]) and is_map(item["properties"]), "Invalid base #{id}")
        check!(strings?(item["tags"]) and strings?(item["implicits"]), "Invalid base tags or implicits #{id}")
        check!(strings?(item["skills_granted"] || []), "Invalid skill grants #{id}")
        check!(requirements?(item["requirements"]), "Invalid requirements #{id}")

        base =
          item
          |> Map.take(~w(domain drop_level implicits tags requirements grants_buff skills_granted))
          |> Map.merge(identity!(item))
          |> Map.put("properties", Map.reject(item["properties"], fn {_, value} -> is_nil(value) end))

        {id, base}
      end

    types =
      for class <- Enum.uniq_by(Map.values(bases), & &1["item_class"]), into: %{} do
        key = class["item_class"]
        %{"name" => label} = Map.fetch!(classes, key)
        check!(label?(label), "Invalid equipment class #{key}")
        family = family(key)
        {key, %{"name" => label, "family" => family, "slot" => slot(family)}}
      end

    {bases, types}
  end

  defp equipment?(%{"release_state" => "released", "domain" => domain, "item_class" => class} = item)
       when domain in ~w(item flask misc) do
    slot(family(class)) != nil and not String.starts_with?(item["name"], ["[DNT", "Coming Soon", "Random "])
  end

  defp equipment?(_), do: false

  def identity!(item) do
    %{
      "name" => name,
      "item_class" => class,
      "inventory_width" => w,
      "inventory_height" => h,
      "visual_identity" => %{"id" => visual, "dds_file" => path}
    } = item

    check!(label?(name) and label?(visual) and w in 1..2 and h in 1..4, "Invalid item identity")

    check!(
      is_binary(path) and Regex.match?(~r/\AArt\/2DItems\/(?:[\w -]+\/)*[\w -]+\.dds\z/, path),
      "Invalid item artwork for #{name}"
    )

    %{
      "name" => name,
      "item_class" => class,
      "inventory_width" => w,
      "inventory_height" => h,
      "visual_id" => visual,
      "art" => String.replace_suffix(path, ".dds", ".webp")
    }
  end

  defp requirements?(nil), do: true

  defp requirements?(values) do
    is_map(values) and Enum.all?(~w(level dexterity intelligence strength), &integer?(values[&1]))
  end

  defp integer?(value), do: is_integer(value) and value >= 0
  defp strings?(values), do: is_list(values) and Enum.all?(values, &label?/1)
  defp label?(value), do: is_binary(value) and String.trim(value) != ""
  defp check!(true, _), do: :ok
  defp check!(false, reason), do: raise(ArgumentError, reason)
end
