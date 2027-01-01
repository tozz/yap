defmodule Yap.Calculations.Mechanics.Quivers do
  @moduledoc """
  Checked quiver bases have no inherent attribute requirement. A crafted
  copy can require a higher level. Wait for its displayed requirement,
  and let Requirements check the bow before activating the quiver.
  """
  alias Yap.Calculations.Mechanics.{Modifiers, Release}
  alias Yap.Calculations.Rules

  @bases %{
    "FourQuiver1" => {1, "QuiverImplicitPhysicalDamage1"},
    "FourQuiver2" => {8, "QuiverImplicitFireDamage1"},
    "FourQuiver3" => {16, "QuiverImplicitLifeGainPerTarget1"},
    "FourQuiver4" => {24, "QuiverImplicitIncreasedAccuracy1"},
    "FourQuiver5" => {33, "QuiverImplicitStunThresholdReduction1"},
    "FourQuiver6" => {39, "QuiverImplicitPoisonMagnitude1"},
    "FourQuiver7" => {44, "QuiverImplicitChanceToMaim1"},
    "FourQuiver8" => {51, "QuiverImplicitIncreasedAttackSpeed1"},
    "FourQuiver9" => {54, "QuiverImplicitArrowAdditionalPierce1"},
    "FourQuiver10" => {58, "QuiverImplicitArrowSpeed1"},
    "FourQuiver11" => {61, "QuiverImplicitCriticalStrikeChance1"}
  }

  # Total bonuses may also include explicit affixes. A lower total than
  # the base's mandatory implicit cannot confirm its contribution.
  @labels [
    attack_speed: "Attack speed (%)",
    poison: "Poison magnitude (%)",
    accuracy_percent: "Accuracy rating (%)",
    bow_skill_damage: "Damage with bow skills (%)",
    projectile_speed: "Projectile speed (%)"
  ]
  @rolls %{
    "QuiverImplicitIncreasedAttackSpeed1" => {"attack_speed_+%", 7, 10, "increased [Attack] Speed"},
    "QuiverImplicitPoisonMagnitude1" =>
      {"base_poison_effect_+%", 15, 25, "increased [BuffMagnitude|Magnitude] of [Poison] you inflict"},
    "QuiverImplicitIncreasedAccuracy1" => {"accuracy_rating_+%", 20, 30, "increased [Accuracy] Rating"}
  }
  @ranges %{
    "QuiverImplicitPhysicalDamage1" => {"physical", 1, 3, "Adds 1 to 3 [Physical|Physical] Damage to [Attack|Attacks]"},
    "QuiverImplicitFireDamage1" => {"fire", 3, 5, "Adds 3 to 5 [Fire] damage to [Attack|Attacks]"}
  }
  @affixes [
    {"suffix", "IncreasedAttackSpeed", "attack_speed_+%", "increased [Attack] Speed"},
    {"prefix", "DamageWithWeaponTypeSkill", "damage_+%_with_bow_skills", "increased Damage with Bow Skills"},
    {"prefix", "ProjectileSpeed", "base_projectile_speed_+%", "increased [Projectile] Speed"}
  ]

  def labels, do: @labels

  @doc "Rank measured copies consistently across bases and within each base."
  def preference(description, raw) do
    ranges = raw["damage"] || %{}

    complete =
      damage_status(description, ranges) == :ok and
        Enum.all?(description[:quiver][:fields] || [], fn {stat, _, _} ->
          is_integer(raw["rolls"][Atom.to_string(stat)])
        end)

    {is_integer(raw["required_level"]), complete, measured_bonus?(raw)}
  end

  def measured_bonus?(raw) do
    Enum.any?(raw["damage"] || %{}, fn {_, range} -> range["max"] > 0 end) or
      Enum.any?(@labels, fn {key, _} -> Map.get(raw["rolls"], Atom.to_string(key), 0) > 0 end)
  end

  # Keep the release check on the same eligible rows as the reader.
  # An affix becoming conditional withdraws its unconditional evidence.
  def affix_evidence(%{"item_class" => "Quiver"} = base, gear) do
    pool = gear["pools"][base["pool"]]

    for {kind, group, raw, text} <- @affixes,
        id <- eligible(pool, kind),
        mod = gear["mods"][id],
        affix?(mod, kind, group, raw, text),
        into: %{},
        do: {id, mod}
  end

  def affix_evidence(_, _), do: nil

  defp eligible(pool, kind), do: (pool[kind] || []) -- (pool["conditional"] || [])

  # Verify the recipient and the complete effect in this base's ordinary
  # affix pool. Only the implicit is mandatory. A total from the player
  # may include both the implicit and an explicit roll of the same kind.
  defp optional(pool, fields, gear) do
    for {kind, group, raw, text} <- @affixes,
        [stat] <- [Modifiers.keys(raw)],
        not List.keymember?(fields, stat, 0),
        Enum.any?(eligible(pool, kind), &affix?(gear["mods"][&1], kind, group, raw, text)) do
      {stat, Keyword.fetch!(@labels, stat), 0..999}
    end
  end

  defp affix?(
         %{
           "generation_type" => kind,
           "groups" => [group],
           "stats" => [%{"id" => raw, "min" => lo, "max" => hi}]
         } = mod,
         kind,
         group,
         raw,
         text
       )
       when is_integer(lo) and is_integer(hi) and lo > 0 and hi >= lo do
    verified?(mod, kind, "(#{lo}-#{hi})% #{text}", [%{"id" => raw, "min" => lo, "max" => hi}])
  end

  defp affix?(_, _, _, _, _), do: false

  defp verified?(
         %{"domain" => "item", "generation_type" => kind, "text" => text, "stats" => stats} = mod,
         kind,
         text,
         stats
       ),
       do: Yap.Gear.ModifierGroups.plain_modifier?(mod)

  defp verified?(_, _, _, _), do: false

  defp read_implicit(id, mod) when is_map_key(@rolls, id) do
    {key, low, high, text} = @rolls[id]
    expected = [%{"id" => key, "min" => low, "max" => high}]

    with true <- verified?(mod, "unique", "(#{low}-#{high})% #{text}", expected),
         [stat] <- Modifiers.keys(key) do
      {[{stat, Keyword.fetch!(@labels, stat), low..999}], nil}
    end
  end

  defp read_implicit(id, mod) when is_map_key(@ranges, id) do
    {type, lo, hi, text} = @ranges[id]

    expected = [
      %{"id" => "attack_minimum_added_#{type}_damage", "min" => lo, "max" => lo},
      %{"id" => "attack_maximum_added_#{type}_damage", "min" => hi, "max" => hi}
    ]

    if verified?(mod, "unique", text, expected) do
      {[], %{type => %{"min" => lo, "max" => hi}}}
    end
  end

  defp read_implicit(_, _), do: {[], nil}

  def read(
        "Metadata/Items/Quivers/" <> id = key,
        %{
          "item_class" => "Quiver",
          "requirements" => nil,
          "drop_level" => level,
          "implicits" => [implicit],
          "skills_granted" => nil,
          "grants_buff" => nil
        } = base,
        gear
      ) do
    with true <- @bases[id] == {level, implicit} and Release.checked?(gear) and not Release.held_base?(gear, key),
         {fields, damage} <- read_implicit(implicit, gear["mods"][implicit]) do
      %{level: level, fields: fields, optional: optional(gear["pools"][base["pool"]], fields, gear), damage: damage}
    else
      _ -> nil
    end
  end

  def read(_, _, _), do: nil

  # A bare base target can promise its own implicit, without guessing
  # any affixes or filling a blank on a player's copy.
  def target(gear, "base:Metadata/Items/Quivers/" <> _ = id) do
    "base:" <> key = id
    base = gear["bases"][key]

    with %{level: level, damage: damage} <- read(key, base, gear) do
      raw = %{"item" => id, "required_level" => level, "rolls" => %{}}
      if damage, do: Map.put(raw, "damage", damage), else: raw
    end
  end

  def target(_, _), do: nil

  def targets(gear) do
    for {base, {level, _}} <- @bases,
        id = "base:Metadata/Items/Quivers/" <> base,
        target(gear, id)["damage"],
        do: {level, id}
  end

  # The off-hand value is an attack bonus. Keep the bow's own displayed
  # range intact for effects which inspect only the weapon.
  def attack(%{type: "Bow", damage: ranges}, %{type: "Quiver"} = quiver, stats) do
    Map.merge(ranges, added(quiver, stats), fn _, base, bonus ->
      %{"min" => base["min"] + bonus["min"], "max" => base["max"] + bonus["max"]}
    end)
  end

  def attack(weapon, _, _), do: weapon.damage

  def added(%{damage: ranges} = quiver, stats) do
    factor = Rules.item_factor(quiver, stats)

    for {type, %{"min" => low, "max" => high}} <- ranges, into: %{} do
      {type, %{"min" => div(low * factor, 100), "max" => div(high * factor, 100)}}
    end
  end

  def uncertain?(ctx) do
    off = "off" <> ctx.input.weapon_set

    case ctx.input.equipment.items[off] do
      %{type: "Quiver"} = quiver ->
        off in ctx.report.coverage.conditional or
          (not is_map_key(ctx.report.blocked, off) and
             (not is_map_key(ctx.items, off) or ctx.report.metrics[:quiver_effect][:status] in [:unknown, :partial] or
                missing_range?(quiver)))

      _ ->
        false
    end
  end

  defp missing_range?(quiver), do: damage_status(quiver, quiver.damage) != :ok

  def damage_status(%{quiver: %{damage: base}}, ranges) when is_map(base) do
    [{type, required}] = Map.to_list(base)

    case ranges[type] do
      nil ->
        :missing

      %{"min" => lo, "max" => hi} ->
        if lo >= required["min"] and hi >= required["max"] do
          :ok
        else
          floor = "#{required["min"]}–#{required["max"]} #{type}"
          {:invalid, type, "Include the quiver’s base #{floor} damage or leave both values blank."}
        end
    end
  end

  def damage_status(_, _), do: :ok
end
