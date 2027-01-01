defmodule Yap.Calculations.Synergies.Hit do
  @moduledoc """
  Identify possible sources of damage on the hit that must trigger an
  effect. These are presence checks. They don't estimate hit size or
  assume an ailment reaches its threshold.
  """
  alias Yap.Calculations.{Report, WeaponDamage}
  alias Yap.Calculations.Mechanics.{CombatStats, Quivers, Values}

  @elements ~w(fire cold lightning)
  @goals %{"fire" => :fire_damage, "cold" => :cold_damage, "lightning" => :lightning_damage}
  @conversions Yap.Calculations.Mechanics.Conversion.destinations()

  def sources(:fire, _), do: ~w(physical)
  def sources(:shatter, true), do: ~w(lightning)
  def sources(:shatter, false), do: ~w(cold physical)
  def sources(id, true) when id in [:power, :thunder], do: ~w(fire)
  def sources(id, false) when id in [:power, :thunder], do: ~w(lightning physical)
  def sources(_, _), do: []

  # Consider a pinned gain while ranking real weapons, before routing
  # has the opportunity to add any other sources. Keep the primary
  # element first for the Gear target.
  def preferred(id, %{only_fire: n}) when n > 0 and id in [:power, :thunder] do
    ["fire" | WeaponDamage.types() -- ["fire"]]
  end

  def preferred(id, effects) when id in [:power, :thunder, :shatter] do
    [type | _] = direct = sources(id, effects[:three_dragons] == 1)
    skill = if id == :shatter, do: "SkillGemPermafrostBolts", else: "SkillGemLightningArrow"

    extra =
      for input <- WeaponDamage.types() -- direct,
          type in gains(intrinsic(skill, [input]), effects, %{}),
          do: input

    direct ++ extra
  end

  def preferred(:fire, %{all_hits_pin: 1}), do: []
  def preferred(:fire, _), do: ["physical"]
  def preferred(_, _), do: []

  # A weapon with unentered ranges is still a usable target. Prioritise
  # confirmed sources, then unknown ranges, then known missing sources.
  def rank(_, []), do: 1
  def rank(ranges, _) when map_size(ranges) == 0, do: 1
  def rank(ranges, types), do: if(Enum.any?(types, &positive?(ranges, &1)), do: 2, else: 0)

  def ranges(nil), do: %{}

  def ranges(item) do
    case fixed_element(item) do
      nil -> item.damage
      type -> elemental(item, type)
    end
  end

  # A quiver adds to a bow attack. It cannot change the weapon's own
  # displayed range or prove that an unmeasured bow lacks base damage.
  def attack_ranges(%{type: "Bow", damage: damage} = weapon, %{type: "Quiver"} = quiver, totals) do
    if Yap.Calculations.Requirements.verifiable?(quiver) do
      ranges = Quivers.attack(weapon, quiver, totals)
      # For planning, an unmeasured bow can still supply its base
      # physical hit. This marker cannot be used to price the attack.
      if damage == %{} and ranges != %{}, do: Map.put_new(ranges, "physical", :present), else: ranges
    else
      ranges(weapon)
    end
  end

  def attack_ranges(weapon, _, _), do: ranges(weapon)

  def fixed_element(%{cold_dagger: true}), do: "cold"

  def fixed_element(%{flags: flags}) do
    cond do
      :sentry in flags -> "fire"
      :skysliver in flags -> "lightning"
      true -> nil
    end
  end

  # Type evidence can come from the weapon itself. A displayed range
  # used for damage must also agree with that weapon's restrictions.
  def consistent?(item, ranges) do
    case fixed_element(item) do
      nil -> true
      type -> positive?(ranges, type) and not positive?(ranges, "physical")
    end
  end

  defp elemental(item, type), do: item.damage |> Map.delete("physical") |> Map.put(type, :present)
  def positive?(damage, key), do: damage[key] == :present or match?(%{"max" => n} when n > 0, damage[key])

  # Ammunition loads manually but the paired shot owns the hit,
  # projectile tags and conversion. Do not borrow a triggered payload.
  def part([primary | others]) do
    active = primary["active_skill"]

    if "CrossbowAmmoSkill" in (active["types"] || []) do
      shots =
        for effect <- others,
            types = effect["active_skill"]["types"] || [],
            "CrossbowSkill" in types,
            "Crossbow" in (effect["active_skill"]["weapon_restrictions"] || []),
            "Attack" in types and "Hit" in types,
            not Enum.any?(~w(Triggered Minion UsedByProxy UsedByDemonShade), &(&1 in types)),
            not Values.constant?(effect, "base_deal_no_damage", 1),
            do: effect

      case shots do
        [shot] -> shot
        _ -> nil
      end
    else
      primary
    end
  end

  # A physical tag is neither necessary nor sufficient. Check an actual
  # weapon on this set, including the second dagger. Unmeasured bases are
  # possible targets. A measured weapon can also gain Physical damage.
  def physical_attack?(_, _, _, %{only_fire: n}) when n > 0, do: false

  def physical_attack?(input, %{"stat_sets" => _} = main, stats, totals) do
    physical_weapon?(input, main, stats, totals)
  end

  def physical_attack?(input, row, stats, totals) do
    case part(input.scaling[row.id]["effects"]) do
      nil -> false
      main -> physical_weapon?(input, main, stats, totals)
    end
  end

  defp physical_weapon?(input, main, stats, totals) do
    hand = input.equipment.items["main" <> input.weapon_set]
    off = input.equipment.items["off" <> input.weapon_set]
    weapons = if match?(%{type: "Dagger"}, hand) and match?(%{type: "Dagger"}, off), do: [hand, off], else: [hand]

    converted =
      for %{"id" => key} = set <- main["stat_sets"] || [],
          key == main["id"],
          %{"id" => "active_skill_base_physical_damage_%_to_convert_to_" <> _, "value" => amount} <-
            set["static"]["stats"] || [],
          is_integer(amount),
          reduce: 0 do
        acc -> acc + amount
      end

    Enum.any?(weapons, fn weapon ->
      measured = attack_ranges(weapon, off, totals)
      types = if measured == %{}, do: WeaponDamage.types(), else: present(measured)

      (converted < 100 and ("physical" in types or Map.get(stats, "added_physical_damage_%_ward_cost", 0) > 0)) or
        "physical" in gains(types, totals, stats)
    end)
  end

  def storm_lord?(passives) do
    Enum.any?(passives, fn {_, node} -> CombatStats.matches?(node.source["stats"], :storm_lord) end)
  end

  def all_damage_can_shock?(passives) do
    Enum.any?(passives, fn {_, node} -> node.source["stats"][CombatStats.key(:all_damage_can_shock)] == 1 end)
  end

  def damage_goal(type), do: Map.fetch!(@goals, type)
  def missing?(ctx, key, type), do: type not in types(ctx, key, ctx.report.totals)
  def fire_only?(report), do: :only_fire in report.confirmed_restrictions

  # Compare the same hit before and after jewellery whose activation
  # cannot be verified. A provisional item can neither certify a source
  # nor rule it out. Never chain equipment conversions through each other.
  def conversion(ctx, key, type, name) do
    provisional =
      for slot <- Report.unverified_slots(ctx.report),
          item = ctx.input.equipment.items[slot],
          flag <- item.flags,
          Map.get(ctx.report.totals, flag, 0) > 0,
          affects?(flag, type, ctx.report),
          uniq: true,
          do: {flag, item.name}

    case provisional do
      [] ->
        nil

      entries ->
        without = Map.drop(ctx.report.totals, Enum.map(entries, &elem(&1, 0)))
        plain = type in types(ctx, key, without)
        converted = type in types(ctx, key, ctx.report.totals)
        names = Enum.map_join(entries, " and ", &elem(&1, 1))

        cond do
          length(entries) > 1 and (plain or converted) ->
            "Check how #{names} split the hit. Verify that #{type} damage remains for #{name}."

          plain and not converted ->
            "If active, #{names} removes the #{type} damage needed for #{name}. Check for another source."

          converted and not plain ->
            "#{names} supplies the #{type} damage needed for #{name} only while it is active."

          true ->
            nil
        end
    end
  end

  defp affects?(:only_fire, "fire", report), do: not fire_only?(report)

  defp affects?(flag, type, _) do
    Enum.any?(@conversions, fn {key, from, to} -> key == flag and (type in from or type == to) end)
  end

  # An alternative source can change which damage type must be present.
  # It cannot override a prohibition on inflicting the ailment itself.
  def alternative(ctx, key, :shock) do
    skill = ctx.skills[key]
    totals = ctx.report.totals
    damage = types(ctx, key, totals)

    cond do
      all_damage_can_shock?(ctx.input.passives) and damage != [] ->
        {:conditional, "Shaper of Storms lets all hit damage contribute to Shock chance."}

      totals[:elemental_shock] == 1 and Enum.any?(damage, &(&1 in @elements)) ->
        {:conditional, "Periphery lets all elemental hit damage contribute to Shock chance."}

      totals[:voltaxic] == 1 and "chaos" in damage ->
        {:conditional,
         "Voltaxic Rift lets chaos damage contribute to Shock chance. Check the damage remaining after conversion."}

      skill.stats["chaos_damage_can_shock"] == 1 and "chaos" in damage ->
        {:conditional,
         "Chaos damage from #{skill.name} can also contribute to Shock. Check how much chaos damage the hit deals."}

      storm_lord?(ctx.input.passives) ->
        storm_lord(ctx, key, damage)

      true ->
        nil
    end
  end

  def alternative(ctx, key, :freeze) do
    skill = ctx.skills[key]
    damage = types(ctx, key, ctx.report.totals)

    cond do
      skill.stats["chaos_damage_can_freeze"] == 1 and "chaos" in damage ->
        {:conditional,
         "Chaos damage from #{skill.name} can also build Freeze. Check how much chaos damage the hit deals."}

      skill.stats["physical_damage_can_freeze"] == 1 and "physical" in damage ->
        {:conditional,
         "Physical damage can also build Freeze. Check that you can pay the Runic Ward cost for #{skill.name}."}

      true ->
        nil
    end
  end

  defp storm_lord(ctx, key, damage) do
    totals = ctx.report.totals
    change = conversion(ctx, key, "lightning", "Electrocution")

    cond do
      "lightning" not in damage and is_nil(change) ->
        nil

      totals[:no_immobilise] == 1 and totals[:three_dragons] == 1 and "fire" in damage ->
        nil

      totals[:no_immobilise] == 1 and not Report.provisional?(ctx.report, :no_immobilise) ->
        {:blocked,
         "The Prisoner’s Manacles prevent Electrocution. The Storm Lord prevents direct Shock from lightning."}

      true ->
        warning = if totals[:no_immobilise] == 1, do: "Check that The Prisoner’s Manacles are inactive."

        instruction =
          "The Storm Lord prevents lightning damage from causing Shock directly. Electrocute the target to Shock it."

        {:conditional, [instruction, change, warning] |> Enum.reject(&is_nil/1) |> Enum.join(" ")}
    end
  end

  # The stab can hit once per dagger. Presence is independent of skill
  # rank and includes links that the numerical damage model may omit.
  def poison_hands(input, report, skill, verified \\ nil) do
    verified = verified || reliable_effects(input, report)

    # These are presence flags only. Compare the possible hit types
    # without using an assumed roll in a damage estimate. A redirected
    # gain or a damage prohibition can make the missing value irrelevant.
    possible =
      for stat <- WeaponDamage.gain_stats(),
          report.metrics[stat][:status] in [:unknown, :partial],
          into: report.totals,
          do: {stat, 1}

    for side <- ["main", "off"],
        slot = side <> input.weapon_set,
        %{type: "Dagger"} = weapon <- [input.equipment.items[slot]],
        not Map.has_key?(report.blocked, slot) do
      measured = ranges(weapon)
      known = poison_source?(measured, skill, verified, report.blockers)

      cond do
        measured == %{} -> :unknown
        known != poison_source?(measured, skill, report.totals, report.blockers) -> :unknown
        known -> :eligible
        possible != report.totals and poison_source?(measured, skill, possible, report.blockers) -> :unknown
        true -> :ineligible
      end
    end
  end

  defp reliable_effects(input, report) do
    provisional =
      for slot <- Report.unverified_slots(report), item = input.equipment.items[slot], flag <- item.flags, do: flag

    Map.drop(report.totals, provisional)
  end

  defp poison_source?(measured, skill, totals, blockers) do
    types = types(measured, "SkillGemViperStrike", skill, totals, blockers)

    Enum.any?(types, &(&1 in ["physical", "chaos"])) or
      (types != [] and Map.get(totals, :all_hit_damage, 0) > 0)
  end

  defp types(ctx, key, totals) do
    weapon = ctx.input.equipment.items["main" <> ctx.input.weapon_set]
    off = "off" <> ctx.input.weapon_set

    quiver =
      if off not in Report.unverified_slots(ctx.report) and not Map.has_key?(ctx.report.blocked, off),
        do: ctx.input.equipment.items[off]

    types(attack_ranges(weapon, quiver, totals), key, ctx.skills[key], totals, ctx.report.blockers)
  end

  defp types(measured, key, skill, totals, blockers) do
    base = if measured == %{}, do: WeaponDamage.types(), else: present(measured)

    added =
      for type <- ~w(physical cold), Map.get(skill.stats, "added_#{type}_damage_%_ward_cost", 0) > 0, do: type

    base = intrinsic(key, Enum.uniq(base ++ added))

    base
    |> converted_hit(totals, skill.stats)
    |> Enum.reject(fn
      "chaos" ->
        skill.no_chaos or not is_nil(blockers[:chaos_damage])

      "physical" ->
        not is_nil(blockers[:physical_damage])

      type ->
        skill.stats["deal_no_elemental_damage"] == 1 or not is_nil(blockers[@goals[type]])
    end)
  end

  def present(ranges), do: Enum.filter(WeaponDamage.types(), &positive?(ranges, &1))

  # Gain-as-extra uses the input to global conversions. Its result
  # cannot be fed back through a second round of conversion.
  def converted_hit(base, totals, stats, spell_tags \\ []) do
    # Blackflame converts the fire part of a Fire spell. Avatar of Fire
    # cannot convert it back, but it still supplies the original gain.
    converted =
      if "Fire" in spell_tags and totals[:fire_spell_chaos] == 1 and "fire" in base do
        ["chaos" | convert(List.delete(base, "fire"), totals)]
      else
        convert(base, totals)
      end

    Enum.uniq(converted ++ gains(base, totals, stats))
  end

  # Lightning Arrow and Permafrost Bolts convert 80%. Tempest Flurry's
  # first three hits retain physical damage even though its finisher
  # converts 100%. Any of the four hits may be the source of Shock.
  defp intrinsic(key, base) do
    if "physical" in base do
      case key do
        "SkillGemPermafrostBolts" -> Enum.uniq(["cold" | base])
        id when id in ~w(SkillGemLightningArrow SkillGemTempestFlurry) -> Enum.uniq(["lightning" | base])
        _ -> base
      end
    else
      base
    end
  end

  @doc "Apply competing hit conversions once, before gains and damage prohibitions."
  def convert(types, totals) do
    # Avatar of Fire converts part of the original hit alongside other
    # conversions. Its separate prohibition is applied only when confirmed.
    fire = if types != [] and Map.get(totals, :only_fire, 0) > 0, do: ["fire"], else: []

    fire ++
      Enum.flat_map(types, fn type ->
        case for({flag, from, to} <- @conversions, Map.get(totals, flag, 0) > 0, type in from, do: to) do
          [] -> [type]
          destinations -> destinations
        end
      end)
  end

  defp gains(base, totals, stats) do
    for {type, rules} <- WeaponDamage.gains(),
        base != [],
        Enum.any?(rules, fn {from, stat} ->
          source?(base, from) and (Map.get(totals, stat, 0) > 0 or totals[:planned_gain] == stat)
        end) or
          Enum.any?(["all" | base], fn from ->
            Map.get(stats, "non_skill_base_#{from}_damage_%_to_gain_as_#{type}", 0) > 0
          end) do
      if stats["all_damage_gained_as_cold_instead"] == 1, do: "cold", else: type
    end
  end

  defp source?(_, :all), do: true
  defp source?(base, :elements), do: Enum.any?(base, &(&1 in @elements))
  defp source?(base, type), do: Atom.to_string(type) in base
end
