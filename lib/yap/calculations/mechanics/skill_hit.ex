defmodule Yap.Calculations.Mechanics.SkillHit do
  @moduledoc """
  Damage a planned hit can supply before choosing optional supports.
  Use the same primary cast or ammunition shot for curses, damage links
  and ailment sources. No optional support can prove its own prerequisite.
  """
  alias Yap.Calculations.Mechanics.{Conversion, Values}
  alias Yap.Calculations.{Requirements, SkillRole}
  alias Yap.Calculations.Synergies.Hit

  @elements ~w(fire cold lightning)
  @fields for type <- ["physical", "chaos" | @elements], into: %{}, do: {"spell_minimum_base_#{type}_damage", type}

  def read([_ | _] = parts) do
    with %{"active_skill" => %{"types" => types}} = main when is_list(types) <- Hit.part(parts),
         true <- "Hit" in types,
         stats = Values.constants(main),
         false <- stats["base_deal_no_damage"] == 1 do
      cond do
        "Attack" in types -> {:attack, Conversion.primary(main), stats}
        "Spell" in types -> {:spell, SkillRole.spell_sources(main, :hit), stats}
        true -> nil
      end
    else
      _ -> nil
    end
  end

  def read(_), do: nil

  def linked(parts, stats) do
    with {kind, conversion, base} <- read(parts) do
      {kind, conversion, Map.merge(base, stats)}
    end
  end

  # Include only the checked links on this skill and the hands in use.
  # An unmeasured hand is a gear target. It does not prove a chaos roll.
  def fitted(input, row, stats, totals) do
    fitted_effects(input, input.scaling[row.id]["effects"], stats, totals)
  end

  # Some skills pay for a non-damaging action that creates a separate
  # attack. Its stat set owns the conversion and choice of weapon hands.
  def fitted_effects(input, effects, stats, totals) do
    with {_, _, _} = skill <- linked(effects, stats) do
      main = input.equipment.items["main" <> input.weapon_set]
      off = input.equipment.items["off" <> input.weapon_set]

      separate =
        match?(%{type: "Dagger"}, main) or
          Values.constant?(
            hd(effects),
            "display_skill_hits_with_both_weapons_when_dual_wielding",
            1
          )

      hands =
        if separate and Requirements.dual_wielding?(input.equipment.items, input.weapon_set) do
          [main, off]
        else
          [main]
        end

      for hand <- hands,
          types = Hit.present(Hit.ranges(hand)),
          flags = if(types == [], do: totals, else: Map.put(totals, :weapon_damage, types)),
          type <- damage(skill, flags),
          stats["base_deal_no_chaos_damage"] != 1 or type != "chaos",
          stats["deal_no_elemental_damage"] != 1 or type not in @elements,
          uniq: true,
          do: type
    else
      _ -> []
    end
  end

  def damage(nil, _), do: []

  def damage({:attack, conversion, stats}, effects) do
    weapon = effects[:weapon_damage] || weapon_base(effects)

    base =
      if conversion && "physical" in weapon do
        retained = if conversion.percent == 100, do: List.delete(weapon, "physical"), else: weapon
        Enum.uniq([Atom.to_string(conversion.to) | retained])
      else
        weapon
      end

    final(base, stats, effects)
  end

  def damage({:spell, {tags, fields}, stats}, effects) do
    base = for key <- fields, type = @fields[key], do: type
    flags = Map.delete(effects, :attack_as_chaos)

    # Blackflame changes the spell itself. A fire-only restriction
    # cannot recover a fire cast from the converted chaos damage.
    if "Fire" in tags and effects[:fire_spell_chaos] == 1 and "fire" in base do
      rest = final(List.delete(base, "fire"), stats, flags)
      if Map.get(effects, :only_fire, 0) > 0, do: rest, else: Enum.uniq(["chaos" | rest])
    else
      final(base, stats, flags)
    end
  end

  # An unmeasured ordinary weapon is a physical base target. The two
  # reviewed elemental weapons explicitly remove that base.
  defp weapon_base(%{sentry: 1}), do: ["fire"]
  defp weapon_base(%{skysliver: 1}), do: ["lightning"]
  defp weapon_base(_), do: ["physical"]

  defp final(base, stats, effects) do
    base
    |> Hit.converted_hit(effects, stats)
    |> Enum.reject(fn type ->
      (type != "fire" and Map.get(effects, :only_fire, 0) > 0) or
        (type in @elements and Map.get(effects, :no_elemental_damage, 0) > 0) or
        (type == "chaos" and stats["base_deal_no_chaos_damage"] == 1)
    end)
  end

  def elemental?(types), do: Enum.any?(types, &(&1 in @elements))

  def poison?(hit, effects, all_hits) do
    types = damage(hit, effects)

    Map.get(effects, :only_fire, 0) <= 0 and Map.get(effects, :no_damage_over_time, 0) <= 0 and
      (Enum.any?(types, &(&1 in ["physical", "chaos"])) or (all_hits and types != []))
  end

  def shock?(nil, _, _), do: false

  def shock?({_, _, stats}, types, effects) do
    direct = if effects[:three_dragons] == 1, do: "fire", else: "lightning"
    eligible = if effects[:storm_lord] == true, do: List.delete(types, "lightning"), else: types

    effects[:no_elemental_ailments] != 1 and stats["never_shock"] != 1 and
      (direct in eligible or (effects[:all_damage_can_shock] == true and eligible != []) or
         (effects[:elemental_shock] == 1 and elemental?(eligible)) or
         ((effects[:voltaxic] == 1 or stats["chaos_damage_can_shock"] == 1) and "chaos" in eligible))
  end

  def freeze?(types, effects) do
    source = if effects[:three_dragons] == 1, do: "lightning", else: "cold"
    effects[:no_elemental_ailments] != 1 and effects[:no_immobilise] != 1 and source in types
  end

  def ignite?(types, effects) do
    source = if effects[:three_dragons] == 1, do: "cold", else: "fire"
    effects[:no_elemental_ailments] != 1 and effects[:no_damage_over_time] != 1 and source in types
  end
end
