defmodule Yap.Explore.CharacterPlan.Style do
  @moduledoc """
  Player constraints on the main skill and set I. The server matches the
  actual skill part and main hand. Extra setup skills can have a different
  role. Damage is a preference, subject to explicit weights and restrictions.
  """
  alias Yap.Calculations.{Progression, SkillRole}
  alias Yap.Gems.Scaling

  @styles [
    {"Melee", "melee"},
    {"Ranged attacks", "ranged"},
    {"Area attacks", "area"},
    {"Spellcasting", "caster"},
    {"Minions and companions", "summons"},
    {"Totems", "totems"},
    {"Traps", "traps"},
    {"Hybrid", "hybrid"}
  ]
  @weapons [
    {"Dagger", "dagger", ["Dagger"]},
    {"Sword", "sword", ["One Hand Sword", "Two Hand Sword"]},
    {"Mace", "mace", ["One Hand Mace", "Two Hand Mace"]},
    {"Quarterstaff", "quarterstaff", ["Warstaff"]},
    {"Spear", "spear", ["Spear"]},
    {"Talisman", "talisman", ["Talisman"]},
    {"Bow", "bow", ["Bow"]},
    {"Crossbow", "crossbow", ["Crossbow"]},
    {"Wand", "wand", ["Wand"]},
    {"Staff", "staff", ["Staff"]},
    {"Sceptre", "sceptre", ["Sceptre"]},
    {"Trap tool", "traps", ["TrapTool"]}
  ]
  @families %{
    "melee" => ~w(dagger sword mace quarterstaff spear talisman),
    "ranged" => ~w(bow crossbow spear dagger talisman mace),
    "area" => ~w(dagger sword mace quarterstaff talisman spear bow crossbow),
    "caster" => ~w(wand staff sceptre dagger talisman),
    "summons" => ~w(sceptre wand staff spear bow sword),
    "totems" => ~w(mace crossbow spear quarterstaff wand staff),
    "traps" => ~w(traps),
    "hybrid" => ~w(dagger spear talisman bow crossbow sword mace quarterstaff wand staff sceptre)
  }
  @forms [{"Werewolf", "wolf"}, {"Bear", "bear"}, {"Wyvern", "wyvern"}]
  @damage [
    {"Physical", "physical", :physical_damage},
    {"Fire", "fire", :fire_damage},
    {"Cold", "cold", :cold_damage},
    {"Lightning", "lightning", :lightning_damage},
    {"Chaos", "chaos", :chaos_damage},
    {"Poison", "poison", :poison}
  ]

  def styles, do: @styles
  def damage, do: for({name, key, _} <- @damage, do: {name, key})

  def weapons(style) do
    for id <- Map.get(@families, style, []), {name, ^id, _} <- [List.keyfind(@weapons, id, 1)], do: {name, id}
  end

  def forms("talisman", "ranged"), do: [{"Wyvern", "wyvern"}]
  def forms("talisman", "caster"), do: [{"Wyvern", "wyvern"}, {"Bear", "bear"}]
  def forms("talisman", _), do: @forms
  def forms(_, _), do: []

  def types(nil), do: []
  def types(id), do: elem(List.keyfind(@weapons, id, 1), 2)

  def summary(d) do
    for {menu, key} <- [{@styles, d.style}, {@weapons, d.weapon}, {@forms, d.form}, {@damage, d.damage}],
        entry = List.keyfind(menu, key, 1) do
      elem(entry, 0)
    end
    |> Enum.join(" · ")
  end

  def ready(%{ascendancy: asc}) when asc in [nil, ""], do: {:error, :ascendancy}
  def ready(%{style: nil}), do: {:error, :style}
  def ready(d), do: validate(d)

  def validate(d) do
    cond do
      not optional?(@styles, d.style) -> {:error, :style}
      not optional?(weapons(d.style), d.weapon) -> {:error, :weapon_choice}
      not optional?(forms(d.weapon, d.style), d.form) -> {:error, :form_choice}
      not optional?(@damage, d.damage) -> {:error, :priority}
      true -> :ok
    end
  end

  defp optional?(entries, value), do: is_nil(value) or List.keymember?(entries, value, 1)

  # A browser submits the previous dependent fields along with a changed
  # select. Reset only a stale value that no longer exists in the new list.
  def change(d, fields) do
    style = field(fields, "style", d.style)
    weapon = field(fields, "weapon", d.weapon)
    form = field(fields, "form", d.form)
    damage = field(fields, "damage", d.damage)

    weapon =
      if style != d.style and weapon == d.weapon and not optional?(weapons(style), weapon) do
        nil
      else
        weapon
      end

    form =
      if (style != d.style or weapon != d.weapon) and form == d.form and not optional?(forms(weapon, style), form) do
        nil
      else
        form
      end

    %{d | style: style, weapon: weapon, form: form, damage: damage}
  end

  defp field(fields, name, default) do
    case Map.get(fields, name, default) do
      "" -> nil
      value -> value
    end
  end

  # Only keep the small, versioned search index. Raw scaling tables never
  # enter a LiveView or an account draft.
  def index(%{draft: d, gems: gems}) do
    key = {__MODULE__, Yap.Calculations.Rules.version(), d.gem_revision}

    case :persistent_term.get(key, nil) do
      nil ->
        active =
          for {id, gem} <- gems,
              gem["kind"] in ["skill", "spirit"],
              Yap.Calculations.Mechanics.Release.socket?(d.gem_revision, gem),
              do: {id, gem}

        rows = Scaling.reviewed(d.gem_revision, Enum.map(active, fn {_, g} -> g["id"] end))

        index =
          for {id, g} <- active, effects = rows[g["id"]]["effects"], into: %{} do
            skill = primary(effects)
            style = role(g, effects)

            {id,
             %{
               style: style,
               area: area_attack?(style, skill, effects),
               types: skill["weapon_restrictions"] || [],
               form: shape(g),
               minimum: Progression.required(g)
             }}
          end

        if active != [] and map_size(index) == length(active), do: :persistent_term.put(key, index)
        index

      index ->
        index
    end
  end

  def primary(effects) do
    effect = Enum.find(effects, &(&1["active_skill"]["is_manually_casted"] == true)) || List.first(effects)
    effect["active_skill"]
  end

  defp shape(g) do
    tags = g["tags"]

    cond do
      "Werewolf" in tags -> "wolf"
      "Bear" in tags -> "bear"
      "Wyvern" in tags -> "wyvern"
      true -> nil
    end
  end

  defp role(gem, effects) do
    case SkillRole.role(gem, effects) do
      :totem ->
        "totems"

      :minion ->
        if "Travel" in (primary(effects)["types"] || []), do: nil, else: "summons"

      :companion ->
        "summons"

      :damage ->
        delivery(gem["tags"] ++ (primary(effects)["types"] || []))

      _ ->
        nil
    end
  end

  defp delivery(tags) do
    cond do
      "Trap" in tags -> "traps"
      "Minion" in tags or "Companion" in tags -> "summons"
      "Spell" in tags -> "caster"
      "Melee" in tags -> "melee"
      Enum.any?(~w(Projectile CrossbowAmmoSkill RangedAttack Ammunition Grenade), &(&1 in tags)) -> "ranged"
      "Attack" in tags and "Area" in tags -> "area"
      true -> nil
    end
  end

  # Keep the original delivery method for hybrid and ranged searches.
  # Ammunition exposes the area on its payload, not the loading action.
  defp area_attack?(style, %{"is_manually_casted" => true, "types" => types}, effects)
       when style in ~w(melee ranged area) do
    "Attack" in types and
      ("Area" in types or
         ("CrossbowAmmoSkill" in types and
            Enum.any?(effects, fn part ->
              payload = part["active_skill"]["types"] || []
              Enum.all?(~w(CrossbowSkill Attack Area), &(&1 in payload))
            end)))
  end

  defp area_attack?(_, _, _), do: false

  def accepts?("area", %{area: area}), do: area
  def accepts?(style, %{style: style}), do: true
  def accepts?(_, _), do: false

  def matches?(%{draft: %{style: nil}}, _), do: true

  def matches?(ctx, dir) do
    d = ctx.draft
    index = index(ctx)
    keys = Enum.uniq(dir.skills ++ d.skills)
    skills = Enum.map(keys, &index[&1])
    roles = for %{style: role} <- skills, role, uniq: true, do: role
    lead = lead(dir, roles)
    forms = for %{form: form} <- skills, form, uniq: true, do: form

    d.ascendancy == dir.branch and
      (is_nil(d.form) or forms == [d.form]) and
      case d.style do
        "area" ->
          case Enum.find(skills, &(&1 && &1.style)) do
            nil -> lead == "area"
            first -> lead in ~w(melee ranged area) and accepts?("area", first)
          end

        "hybrid" ->
          length(roles) > 1 or dir[:grant] != nil or dir[:chain] != nil or
            dir[:sequence] in [{:charged_slash, :ready}, {:cross_slash, :predator}]

        _ ->
          d.style == lead
      end
  end

  defp lead(%{discovery: %{effect: :self_cast_curse}}, _), do: "caster"
  defp lead(%{mechanic: key}, _) when key in [:two, :three], do: "summons"
  defp lead(%{sequence: {:flame_wall, _}}, _), do: "ranged"
  defp lead(%{grant: %{effect: "SquireCompanionPlayer"}}, _), do: "summons"
  defp lead(%{grant: grant}, []), do: delivery(grant.types)
  defp lead(_, roles), do: List.first(roles)

  # A sequence can ask for a shield or a second weapon. Pre-filter only
  # the simple main-hand restrictions here. Hands checks the whole pair.
  def possible?(%{draft: %{weapon: nil}}, _), do: true

  def possible?(ctx, dir) do
    index = index(ctx)

    Enum.all?(dir.skills ++ ctx.draft.skills, fn key ->
      case index[key] do
        nil ->
          false

        skill ->
          not Enum.any?(skill.types, &(Yap.Gear.Equipment.slot(Yap.Gear.Equipment.family(&1)) == "weapon")) or
            fits_weapon?(skill, ctx.draft)
      end
    end)
  end

  def fits_weapon?(_, %{weapon: nil}), do: true
  def fits_weapon?(%{types: []}, _), do: true
  def fits_weapon?(%{types: allowed}, d), do: Enum.any?(types(d.weapon), &(&1 in allowed))
  def fits_weapon?(_, _), do: false

  def prefers?(%{damage: nil}, _, _), do: false

  def prefers?(d, gems, dir) do
    {tag, _, goal} = List.keyfind(@damage, d.damage, 1)

    Map.get(dir.weights, goal, 0) > 0 or
      Enum.any?(dir.skills, &(tag in (gems[&1]["tags"] || [])))
  end

  def weights(%{damage: nil}, weights, _), do: weights

  def weights(d, weights, effects) do
    {_, _, key} = List.keyfind(@damage, d.damage, 1)

    if Map.has_key?(Yap.Calculations.Rules.blockers(effects), key) do
      weights
    else
      Map.update(weights, key, 8, &max(8, &1))
    end
  end
end
