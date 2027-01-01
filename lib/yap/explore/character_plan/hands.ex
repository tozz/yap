defmodule Yap.Explore.CharacterPlan.Hands do
  @moduledoc """
  Construct compatible set I pairs before routing. Pinned passive effects
  can enable a pairing. The final equipped report rechecks the full tree.
  """
  alias Yap.Calculations.{Equipment, Requirements}
  alias Yap.Calculations.Interactions.Darkness
  alias Yap.Calculations.Mechanics.{Quivers, Release}
  alias Yap.Calculations.Synergies.{Evidence, Hit}
  alias Yap.Explore.CharacterPlan.{Draft, Style}
  alias Yap.Explore.SkillConditions
  alias Yap.Gems.Scaling

  def prepare(ctx, setup) do
    ids = Enum.map(setup.skills, &ctx.gems[&1["id"]]["id"])
    scaling = Scaling.reviewed(ctx.draft.gem_revision, ids)

    # Match the manually cast effect used in Report. A secondary effect
    # supplied by a support cannot establish compatibility for its host.
    skills =
      for id <- ids do
        Style.primary(scaling[id]["effects"] || [])
      end

    granted = for grant <- setup.grants, do: %{"weapon_restrictions" => grant.weapons, "types" => grant.types}
    skills = skills ++ granted

    if Enum.all?(skills, &is_list(&1["weapon_restrictions"])) do
      restrictions = Enum.flat_map(skills, & &1["weapon_restrictions"]) |> Enum.uniq()

      caster =
        case setup.skills do
          [first | _] -> if "Minion" in ctx.gems[first["id"]]["tags"], do: "Sceptre", else: "Wand"
          [] -> if Enum.any?(granted, &("Minion" in &1["types"])), do: "Sceptre", else: "Wand"
        end

      types =
        cond do
          restrictions == [] and Enum.any?(setup.skills, &(&1["id"] == "SkillGemRhoaMount")) -> ~w(Spear Bow)
          restrictions == [] and Enum.any?(granted, &("Attack" in &1["types"])) -> ["Spear", "Dagger"]
          restrictions == [] -> [caster]
          Enum.any?(restrictions, &main?(&1)) -> Enum.filter(restrictions, &main?(&1))
          true -> ["One Hand Mace"]
        end

      parry = setup.direction[:sequence] == {:twister, :riposte} or SkillConditions.parry?(setup.skills)

      off =
        cond do
          parry -> Evidence.parry_shields()
          setup.direction.mechanic == :two -> ["Sceptre" | restrictions]
          true -> restrictions
        end

      passives = Draft.pin_effects(ctx, setup.goal)
      sources = sources(setup.direction, setup.effects)
      ammo = Enum.any?(skills, &("CrossbowAmmoSkill" in (&1["types"] || [])))
      selected = Style.types(ctx.draft.weapon)
      effects = get_in(setup.direction, [:discovery, :outputs]) || []
      main = bases(ctx, if(selected == [], do: types, else: selected), "main1", sources, ammo, effects)
      offhand = bases(ctx, Enum.uniq(off), "off1", [], false, [])

      {:ok,
       %{
         main: main,
         selected: selected,
         offhand: offhand,
         skills: skills,
         sources: sources,
         passives: passives,
         parry: parry,
         companion: setup.direction.mechanic == :two
       }}
    else
      {:error, :skill_data}
    end
  end

  defp sources(%{grant: %{effect: "QueensProcessionReservationPlayer"}}, _), do: ["physical"]
  defp sources(%{sequence: {:blades, _}}, _), do: ["physical"]
  defp sources(%{discovery: %{effect: :extra_knives}}, _), do: ["physical"]

  defp sources(%{sequence: {:viper, _}} = direction, effects) do
    if direction.mechanic == :all_hits or effects[:all_hit_damage] == 1 do
      ~w(fire cold lightning)
    else
      ~w(physical chaos)
    end
  end

  defp sources(%{sequence: {_, id}}, effects), do: Hit.preferred(id, effects)
  defp sources(_, _), do: []

  defp main?(type), do: Yap.Gear.Equipment.slot(Yap.Gear.Equipment.family(type)) == "weapon"

  # A first-pass suggestion may rely only on a required weapon. For
  # discovery, also consider the owned bases the fitter can actually
  # choose for this weapon family, preserving distinct damage mixes.
  def damage_profiles(ctx, family \\ nil) do
    owned = Map.get(ctx, :owned, %{})

    alternatives =
      if family && map_size(owned) > 0 do
        bases(ctx, Style.types(family), "main1", [], false, [])
      else
        []
      end

    for id <- Enum.concat(ctx.draft.availability.required, alternatives),
        {_, raw} <- Map.get(owned, id, []),
        is_map(raw["damage"]),
        uniq: true,
        do: Hit.present(raw["damage"])
  end

  def complete(slots, ctx, %{passives: %{hollow_palm: 1}} = weapons) do
    if not Map.has_key?(slots, "main1") and not Map.has_key?(slots, "off1") and fits?(slots, ctx, weapons) do
      [slots]
    else
      []
    end
  end

  def complete(slots, ctx, weapons) do
    primary = if slots["main1"], do: [slots["main1"]], else: weapons.main

    # Try one legal pairing per main hand before checking more shields.
    # A usable weapon already in the stash can be of any compatible type.
    primary
    |> Enum.sort_by(&is_nil(ctx.owned[&1]))
    |> Enum.flat_map(fn id ->
      slots
      |> Map.put("main1", id)
      |> complete_offhand(ctx, weapons)
      |> Enum.filter(&fits?(&1, ctx, weapons))
      |> Enum.with_index()
    end)
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end

  defp complete_offhand(%{"off1" => _} = slots, _, _), do: [slots]

  defp complete_offhand(slots, ctx, weapons) do
    cond do
      ctx.picker.items[slots["main1"]].class == "Bow" ->
        # A player can keep the same quiver when comparing bows. Only
        # require it when the bow's effect depends on a recipient.
        required = scaled_quiver?(slots, ctx)
        pairs = for id <- quivers(ctx, required), do: Map.put(slots, "off1", id)
        if required, do: pairs, else: pairs ++ [slots]

      weapons.companion and fits?(slots, ctx, weapons) ->
        sceptres = Enum.filter(weapons.offhand, &(ctx.picker.items[&1].class == "Sceptre"))
        Enum.map(sceptres, &Map.put(slots, "off1", &1)) ++ [slots]

      fits?(slots, ctx, weapons) ->
        [slots]

      true ->
        Enum.map(weapons.offhand, &Map.put(slots, "off1", &1))
    end
  end

  defp scaled_quiver?(%{"main1" => "unique:" <> _ = id}, ctx) do
    match?({:ok, %{planning: %{role: :quiver_bonuses}}}, Equipment.describe(ctx.gear, id))
  end

  defp scaled_quiver?(_, _), do: false

  defp quivers(ctx, required) do
    excluded = ctx.draft.availability.excluded

    owned =
      for {"base:Metadata/Items/Quivers/" <> _ = id, copies} <- ctx.owned,
          id not in excluded,
          {:ok, %{quiver: %{}} = description} <- [Equipment.describe(ctx.gear, id)],
          copies != [] do
        best =
          copies
          |> Enum.map(fn {_, raw} ->
            damage = Enum.sum_by(raw["damage"] || %{}, fn {_, range} -> range["min"] + range["max"] end)

            {Quivers.preference(description, raw), damage, raw["rolls"]["attack_speed"] || 0,
             raw["rolls"]["bow_skill_damage"] || 0}
          end)
          |> Enum.max()

        {best, id}
      end
      |> Enum.sort_by(&elem(&1, 1))
      |> Enum.sort_by(&elem(&1, 0), :desc)
      |> Enum.map(&elem(&1, 1))

    if required do
      targets =
        for {level, id} <- Enum.sort(Quivers.targets(ctx.gear)),
            level <= ctx.draft.level,
            id not in excluded,
            not is_map_key(ctx.owned, id),
            do: id

      owned ++ targets
    else
      owned
    end
  end

  # Consider all owned bases, a mid-progression one and a low-attribute
  # alternative per type. Search only bases available by the target level.
  defp bases(ctx, types, slot, sources, ammo, effects) do
    d = ctx.draft
    target = max(1, div(d.level, 2))

    by_type =
      for {key, %{"item_class" => type, "requirements" => %{"level" => level}} = base} <- ctx.gear["bases"],
          type in types,
          Release.weapon?(ctx.gear, key),
          not ammo or Evidence.allows_ammo?(base["implicits"] || []),
          id = "base:" <> key,
          id not in d.availability.excluded,
          not String.starts_with?(base["name"], "Runeforged "),
          level <= d.level and base["drop_level"] <= d.level,
          entry = Equipment.catalogue_item(ctx.picker, id),
          slot in entry.slots do
        {type, id, level}
      end
      |> Enum.group_by(&elem(&1, 0))

    Enum.flat_map(types, fn type ->
      case by_type[type] do
        nil ->
          []

        entries ->
          {_, regular, _} = Enum.min_by(entries, fn {_, id, level} -> {abs(target - level), level, id} end)
          {_, simple, _} = Enum.min_by(entries, fn {_, id, level} -> {level, id} end)

          owned =
            for {_, id, _} <- entries, copies = ctx.owned[id] do
              rank = Enum.max(for {_, item} <- copies, do: Hit.rank(item["damage"] || %{}, sources))
              {-rank, id}
            end
            |> Enum.sort()
            |> Enum.map(&elem(&1, 1))

          bonus = if :extra_knives in effects and type == "Dagger", do: darkness_base(ctx.gear, entries)
          Enum.uniq(owned ++ List.wrap(bonus) ++ [regular, simple])
      end
    end)
  end

  # Only the guaranteed low end of a verified implicit can improve
  # the proposed weapon. Keep simpler bases for attribute shortfalls.
  defp darkness_base(gear, entries) do
    options =
      for {_, "base:" <> key = id, level} <- entries,
          {low, _} <- Darkness.dagger_bonus(gear, gear["bases"][key]["implicits"] || []) do
        {-low, level, id}
      end

    case Enum.min(options, fn -> nil end) do
      {_, _, id} -> id
      nil -> nil
    end
  end

  defp fits?(slots, ctx, weapons) do
    hands =
      for {slot, id} <- Map.take(slots, ["main1", "off1", "gloves"]), into: %{} do
        {:ok, item} = Equipment.describe(ctx.gear, id)
        {slot, Map.put(item, :slot, slot)}
      end

    permissions = Requirements.potential_effects(hands, weapons.passives)

    (weapons.selected == [] or (match?(%{type: _}, hands["main1"]) and hands["main1"].type in weapons.selected)) and
      (not weapons.parry or Evidence.grants_parry?(hands["off1"])) and
      is_nil(Requirements.hand_conflict(hands, "1", permissions)) and
      Enum.all?(weapons.skills, fn skill ->
        {status, _} = Requirements.weapon(skill, hands, "1", weapons.passives)
        status in [:matched, :unrestricted]
      end)
  end
end
