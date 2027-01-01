defmodule Yap.Explore.CharacterPlan.Style do
  @moduledoc """
  Player constraints on the main skill and set I. The server matches the
  actual skill part and main hand. Extra setup skills can have a different
  role. Damage is a preference, subject to explicit weights and restrictions.
  """
  alias Yap.Calculations.Mechanics.{SkillHit, SkillPool}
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
    "summons" => ~w(sceptre wand staff spear bow sword mace dagger),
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
    # A partial catalogue (for example during a validation pass) must
    # neither inherit nor publish skills under the complete revision.
    case Yap.Gems.fetch(d.gem_revision) do
      {:ok, %{"gems" => ^gems}} ->
        key = {__MODULE__, Yap.Calculations.Rules.version(), d.gem_revision}
        :persistent_term.get(key, nil) || build(d.gem_revision, gems, key)

      _ ->
        build(d.gem_revision, gems, nil)
    end
  end

  defp build(revision, gems, key) do
    active =
      for {id, gem} <- gems,
          gem["kind"] in ["skill", "spirit"],
          Yap.Calculations.Mechanics.Release.socket?(revision, gem),
          do: {id, gem}

    rows = Scaling.reviewed(revision, Enum.map(active, fn {_, g} -> g["id"] end))
    index = for {id, g} <- active, descriptor = SkillPool.read(id, g, rows[g["id"]]), into: %{}, do: {id, descriptor}

    if key != nil and active != [] and map_size(index) == length(active), do: :persistent_term.put(key, index)
    index
  end

  defdelegate primary(effects), to: SkillPool
  def mounted?(types), do: "Bow" in types or "UsableWhileMounted" in types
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
  defp lead(%{pair: %{event: :shield_wave}}, _), do: "melee"
  defp lead(%{mechanic: key}, _) when key in [:two, :three], do: "summons"
  defp lead(%{sequence: {:flame_wall, _}}, _), do: "ranged"
  defp lead(%{grant: %{effect: "SquireCompanionPlayer"}}, _), do: "summons"
  defp lead(%{grant: grant}, []), do: SkillPool.delivery(grant.types)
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

  def prefers?(d, _, %{copy: %{source: {:unique, _}}} = dir) when not is_map_key(dir, :swap),
    do: d.damage == "fire"

  def prefers?(d, gems, dir) do
    {tag, _, goal} = List.keyfind(@damage, d.damage, 1)

    Map.get(dir.weights, goal, 0) > 0 or
      Enum.any?(dir.skills, &(tag in (gems[&1]["tags"] || [])))
  end

  # A timed release does not establish that it consumed Freeze. Its
  # Cold tag includes a conditional explosion. Follow the ordinary hit on
  # the shooting set before global conversions and explicit player goals.
  def inferred_weights(ctx, dir, effects, %{cold_damage: value} = weights) do
    cold = for id <- dir.skills, "Cold" in (ctx.gems[id]["tags"] || []), do: id

    with [id] <- cold,
         %{hit: {:attack, nil, _} = hit, tags: tags} <- index(ctx)[id],
         true <- "PerfectTiming" in tags and "SkillConsumesFreeze" in tags do
      set = if dir[:placements][id] == "2", do: "2", else: "1"
      active = get_in(ctx, [:by_set, set]) || effects
      damage = SkillHit.damage(hit, Map.take(active, [:weapon_damage]))

      for {_, type, goal} <- @damage, type in damage, reduce: Map.delete(weights, :cold_damage) do
        acc -> Map.update(acc, goal, value, &max(&1, value))
      end
    else
      _ -> weights
    end
  end

  def inferred_weights(_, _, _, weights), do: weights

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
