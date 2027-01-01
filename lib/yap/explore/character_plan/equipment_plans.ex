defmodule Yap.Explore.CharacterPlan.EquipmentPlans do
  @moduledoc """
  Generate hypotheses before solving the tree. Re-run each condition
  against the fitted set. Explicit requirements and exclusions always
  apply, and a proposal must never supply an unmeasured equipment roll.
  """
  alias Yap.Calculations.{Equipment, Interactions, Requirements, SkillRole}
  alias Yap.Calculations.Combat.{Reservations, Roster}
  alias Yap.Calculations.Interactions.{Assassin, Ballistas, Context, Pairings}
  alias Yap.Calculations.Mechanics.{Encounters, EquipmentRoles, SkillHit, SkillPool, Totems}
  alias Yap.Calculations.Synergies.{Hit, Links}
  alias Yap.Explore.CharacterPlan.{Partnerships, Style}

  @priorities %{
    quiver_bonuses: %{quiver_effect: 10, projectile_damage: 6},
    extra_chaos: %{chaos_damage: 8},
    ballista_placement: %{totem_damage: 10, totem_life: 5, reservation: 4},
    armour_elements: %{armour_percent: 8},
    rage_armour: %{armour_percent: 7, attack_speed: 6},
    rage_threshold: %{stun_threshold: 7, attack_speed: 6},
    critical_impale: %{physical_damage: 8, critical_damage: 7},
    physical_pin: %{physical_damage: 8, attack_speed: 6},
    attack_bleed: %{bleed: 9, bleed_duration: 5, physical_damage: 7},
    weapon_freeze: %{attack_damage: 8, attack_speed: 6},
    weapon_electrocute: %{attack_damage: 8, lightning_damage: 7},
    extra_elements: %{elemental_attack: 10, elemental_damage: 8, attack_speed: 5},
    projectile_split: %{projectile_damage: 9, projectile_speed: 4},
    ranged_accuracy: %{projectile_damage: 9, attack_speed: 6},
    ambush_poison: %{poison: 10, opening: 9},
    attack_attributes: %{elemental_attack: 7, lightning_damage: 7, attack_speed: 7},
    chill_fire: %{cold_damage: 8, chill: 8, elemental_damage: 7},
    tailwind: %{critical_damage: 7, skill_speed: 5},
    presence_hits: %{hit_unique: 8, hit_rare_unique: 7},
    spell_weakness: %{spell_damage: 9, critical_damage: 7, cast_speed: 6},
    presence_weakness: %{critical_damage: 7},
    undead_efficiency: %{minion_damage: 10, reservation: 6},
    shock_ground: %{movement_speed: 5},
    spirit_spell: %{spell_damage: 9, cast_speed: 6},
    elemental_poison: %{poison: 10, duration: 5, elemental_damage: 7}
  }
  @physical [:physical_pin, :critical_impale, :attack_bleed, :ambush_poison]
  @critical [:critical_impale, :presence_weakness, :spell_weakness, :tailwind]
  @ailments [:chill_fire, :weapon_freeze, :weapon_electrocute, :shock_ground]
  @elemental [:extra_elements, :chill_fire, :attack_attributes, :weapon_electrocute, :elemental_poison]
  @elements [:cold, :fire, :lightning]

  def catalogue(ctx) do
    d = ctx.draft
    gloves = ctx.sources.items[:plaguefinger]

    for {key, item} <- Enum.sort(ctx.gear["uniques"]),
        id = "unique:" <> key,
        id not in d.availability.excluded,
        evidence =
          if(gloves && gloves.key == id,
            do: %{role: :elemental_poison, lines: []},
            else: EquipmentRoles.read(item, ctx.gear)
          ),
        %{slots: [_ | _] = slots} <- [Equipment.catalogue_item(ctx.picker, id)],
        {:ok, description} <- [Equipment.describe(ctx.gear, id)],
        Requirements.verifiable?(description) and description.requirements.level <= d.level,
        do: %{
          id: id,
          name: item["name"],
          type: description.type,
          slots: slots,
          role: evidence.role,
          lines: evidence.lines
        }
  end

  def expand(%{draft: %{grant: nil, synergy: nil}} = ctx, candidates) do
    pool = Style.index(ctx)
    items = Map.get_lazy(ctx, :equipment_plans, fn -> catalogue(ctx) end)
    required = ctx.draft.availability.required

    variants =
      for dir <- candidates,
          is_nil(dir[:chain]) and is_nil(dir[:copy]) and is_nil(dir[:glory]) and is_nil(dir[:grant]),
          dir.skills != [],
          item <- items,
          dir.mechanic == nil or item.role == :extra_chaos,
          host = host(ctx.draft, dir, pool, item),
          option <- propose(ctx.draft, dir, item, host, items) do
        option
      end

    # A specific required piece should be explained when possible.
    {requested, other} = Enum.split_with(variants, &Enum.any?(ids(&1), fn id -> id in required end))
    requested ++ candidates ++ other
  end

  def expand(_, candidates), do: candidates

  # A producer and a consumer may use different weapons. Try a piece
  # on its first compatible action and remember which set must prove it.
  defp host(d, dir, pool, item) do
    actions = if dir[:pair], do: dir.skills, else: [hd(dir.skills)]

    Enum.find(actions, fn key ->
      skill = pool[key]

      skill && weapon?(d, skill, item) &&
        (matches?(item.role, skill, d, dir) or
           (item.role == :elemental_poison and item.id in d.availability.required and elemental?(skill) and
              skill.role == :damage))
    end)
  end

  defp weapon?(d, skill, item) do
    cond do
      "main1" in item.slots ->
        item.type in skill.types and (is_nil(d.weapon) or item.type in Style.types(d.weapon))

      "off1" in item.slots ->
        d.weapon in [nil, "wand", "sceptre", "dagger"]

      true ->
        true
    end
  end

  defp matches?(role, skill, d, dir) do
    tags = skill.tags
    attack = "Attack" in tags and "Hit" in tags and skill.role == :damage

    spell =
      "Spell" in tags and "Hit" in tags and skill.role == :damage and SkillRole.spell_damage?(skill.spell, %{}, %{})

    melee = attack and "Melee" in tags
    ranged = attack and skill.style == "ranged"

    critical =
      d.weights[:critical_damage] != nil or d.weights[:critical_unique] != nil or dir.weights[:critical_damage] != nil

    case role do
      :quiver_bonuses ->
        ranged and "Bow" in skill.types

      :extra_chaos ->
        (attack or spell) and
          (d.damage == "chaos" or poison?(d, dir) or "Chaos" in tags or
             Map.has_key?(d.weights, :chaos_damage) or Map.has_key?(dir.weights, :chaos_damage))

      :ballista_placement ->
        skill.ballista

      :armour_elements ->
        melee or Map.has_key?(d.weights, :armour_percent)

      rage when rage in [:rage_armour, :rage_threshold] ->
        melee

      :attack_bleed ->
        attack and physical?(skill)

      :physical_pin ->
        attack and physical?(skill)

      :critical_impale ->
        attack and physical?(skill) and critical

      :ambush_poison ->
        attack and physical?(skill) and "DoesNotBreakStealth" not in tags and
          (d.ascendancy == "Shadow1" or stealth_skill?(d, dir))

      weapon when weapon in [:weapon_freeze, :weapon_electrocute] ->
        melee

      :projectile_split ->
        ranged and d.scenario == :packs and "Projectile" in tags

      :ranged_accuracy ->
        ranged

      :extra_elements ->
        ranged

      :attack_attributes ->
        attack and ("Lightning" in tags or d.damage == "lightning")

      :tailwind ->
        (attack or spell) and critical

      :chill_fire ->
        (spell or attack) and "Cold" in tags

      :presence_hits ->
        (attack or spell) and d.scenario == :boss

      :spell_weakness ->
        spell

      :presence_weakness ->
        (attack or spell) and critical

      :undead_efficiency ->
        "CreatesUndeadMinion" in tags and "HasReservation" in tags

      :shock_ground ->
        (attack or spell) and "Lightning" in tags and d.damage == "lightning"

      :spirit_spell ->
        spell and length(dir.skills) > 1

      :elemental_poison ->
        (attack or spell) and elemental?(skill) and poison?(d, dir)
    end
  end

  defp physical?(skill), do: skill.conversion == nil or skill.conversion.percent < 100

  defp elemental?(skill) do
    case skill.spell do
      nil -> skill.conversion[:to] in @elements
      sources -> SkillRole.spell_damage?(sources, %{}, %{}, :elemental)
    end
  end

  defp poison?(draft, dir) do
    draft.damage == "poison" or Map.has_key?(draft.weights, :poison) or Map.has_key?(dir.weights, :poison)
  end

  defp propose(d, dir, item, host, items) do
    extra =
      if item.role == :extra_elements do
        Enum.find(items, &(&1.role == :elemental_poison and (poison?(d, dir) or &1.id in d.availability.required)))
      end

    choices = if extra, do: [[item, extra], [item]], else: [[item]]

    for picked <- choices do
      set = Partnerships.weapon_set(dir, host)
      names = Enum.map_join(picked, " + ", &name(&1, dir, set))
      notes = Enum.map_join(picked, " ", &explain(&1, host))
      weights = priorities(dir.weights, picked)
      dir = specialize(dir, set, picked)

      %{dir | title: dir.title <> " · " <> names, weights: weights, switch: dir.switch <> " " <> notes}
      |> Map.put(:equipment_plan, %{host: host, set: set, targets: picked})
      |> require_setup(item.role, d)
    end
  end

  defp name(item, %{swap: _}, set) do
    if hand?(item) do
      item.name <> if(set == "1", do: " (Set I)", else: " (Set II)")
    else
      item.name
    end
  end

  defp name(item, _, _), do: item.name
  defp hand?(item), do: "main1" in item.slots or "off1" in item.slots

  defp priorities(weights, picked) do
    Enum.reduce(picked, weights, &Map.merge(&2, @priorities[&1.role], fn _, a, b -> max(a, b) end))
  end

  defp specialize(%{swap: _} = dir, set, picked), do: update_in(dir.swap[set], &priorities(&1, picked))
  defp specialize(dir, _, _), do: dir

  # Include the source of Stealth in the branch search so the remaining
  # points can benefit the Poison this attack would now inflict.
  defp stealth_skill?(d, dir), do: Enum.any?(dir.skills ++ d.skills, &(&1 in ~w(SkillGemShroud SkillGemEclipse)))

  defp require_setup(dir, :ambush_poison, %{ascendancy: "Shadow1", pins: pins} = d) do
    if stealth_skill?(d, dir) or Map.has_key?(pins, "11312") or Map.has_key?(pins, "19530") do
      dir
    else
      Map.put(dir, :enabler, "19530")
    end
  end

  defp require_setup(dir, _, _), do: dir

  @poison_attacks ~w(SkillGemViperStrike SkillGemPoisonBurstArrow)

  defp explain(%{name: name, role: :elemental_poison}, _) do
    "#{name} lets elemental hit damage contribute to poison and gives a chance to poison. You cannot inflict elemental ailments. No guaranteed application or damage increase is assumed."
  end

  defp explain(%{name: name, role: role, lines: lines}, host) do
    condition =
      case role do
        :quiver_bonuses ->
          "Equip a quiver. Add the bow’s bonus to passive increases once. Compare both bows with the same quiver and their own weapon damage."

        :extra_chaos when host in @poison_attacks ->
          "With an elemental-only hit, equip #{name} before relying on its extra chaos to poison. Enter the ring’s rolls to compare the gain with the lost Life and defences."

        :extra_chaos ->
          "Compare the extra chaos on hits with the lost Life and defences. Enter the ring’s rolls to price the gain."

        :ballista_placement ->
          "Ancestral Bond doubles the limit once. Each totem reserves #{Totems.price()} base Spirit before efficiency. Check how many fit after other skills reserve Spirit."

        :armour_elements ->
          "Prioritize Armour on the rest of the gear."

        :weapon_freeze ->
          "Build Freeze with the weapon before relying on Culling Strike."

        :extra_elements ->
          "Use the bow’s Physical damage as the source. Gains do not convert the hit."

        :chill_fire ->
          "Chill the target first. The gain depends on its actual Chill magnitude."

        :presence_hits ->
          "Time in Presence is conditional. The maximum is not an opening bonus."

        :spell_weakness ->
          "Use a spell that can critically hit. Apply the debuff before subsequent hits."

        :spirit_spell ->
          "Check your actual Spirit total. No amount is assumed."

        :attack_attributes ->
          "Check actual Dexterity and Intelligence after equipping the gloves."

        :ambush_poison ->
          "Enter Stealth first. Only hits from an attack that breaks Stealth apply this Poison."

        :physical_pin ->
          "Build Pin with Physical hits. The threshold depends on the enemy."

        :undead_efficiency ->
          "Check the reservation on the actual gem. The reduction has not been deducted."

        _ ->
          "Check actual uptime and rolls before relying on the effect."
      end

    "#{name} · " <> Enum.join(lines, ". ") <> ". " <> condition
  end

  def ids(%{equipment_plan: plan}), do: Enum.map(plan.targets, & &1.id)
  def ids(%{copy: %{source: {:unique, id}}}), do: [id]
  def ids(%{glory: %{charge: %{item: id}}}), do: [id]
  def ids(dir), do: Yap.Explore.CharacterPlan.CompanionArms.ids(dir)

  # Only suggested hand items can change on a swap. Shared pieces and
  # explicit player requirements are checked on both sets.
  def items_for(%{key_items: ids, direction: %{equipment_plan: plan}}, set) when plan.set != set do
    hands = for item <- plan.targets, hand?(item), do: item.id
    Enum.reduce(hands, ids, &MapSet.delete(&2, &1))
  end

  def items_for(%{key_items: ids, direction: %{copy: %{source: {:unique, id}}}}, "2"), do: MapSet.delete(ids, id)

  def items_for(setup, _set), do: setup.key_items

  def notes(%{equipment_plan: plan}), do: Enum.map(plan.targets, &explain(&1, plan.host))
  def notes(_), do: []

  def effects(_ctx, %{copy: %{source: {:unique, _}}} = dir, current) when not is_map_key(dir, :swap),
    do: Map.put(current, :only_fire, 1)

  def effects(ctx, dir, current) do
    flags =
      if :elemental_poison in roles(dir) do
        Map.merge(current, %{all_hit_damage: 1, no_elemental_ailments: 1})
      else
        current
      end

    # A reviewed positive range can make a poison opener possible.
    # Fit its supports and curse without adding any damage to the report.
    if poison_gain(ctx, dir), do: Map.put(flags, :planned_gain, :extra_chaos), else: flags
  end

  # Required gear participates even on a route proposed independently
  # of the item. Keep the same explanation when that is the only source.
  def required_notes(ctx, dir) do
    case poison_gain(ctx, dir) do
      %{id: id} = item ->
        if id in ids(dir), do: [], else: [explain(item, hd(dir.skills))]

      nil ->
        []
    end
  end

  defp poison_gain(ctx, %{skills: [key | _]} = dir) when key in @poison_attacks do
    targets = dir[:equipment_plan][:targets] || []

    Enum.find(targets, &(&1.role == :extra_chaos)) ||
      Enum.find(ctx[:equipment_plans] || [], fn item ->
        item.role == :extra_chaos and item.id in ctx.draft.availability.required
      end)
  end

  defp poison_gain(_, _), do: nil

  defp roles(%{equipment_plan: plan}), do: Enum.map(plan.targets, & &1.role)
  defp roles(_), do: []

  # A forced conversion is already fixed before choosing supports or
  # spending points. Apply the same exclusion as the fitted set once.
  def permitted(%{swap: _}, _), do: :ok

  def permitted(dir, %{only_fire: n}) when n > 0 do
    if Enum.any?(roles(dir), &needs_non_fire?/1), do: {:error, :equipment}, else: :ok
  end

  def permitted(_, _), do: :ok

  defp needs_non_fire?(role), do: role in @physical or role in [:chill_fire, :extra_chaos]

  def verify(%{direction: dir, skills: rows} = setup, input, report, gems, draft) do
    plan = if dir[:equipment_plan][:set] == input.weapon_set, do: dir[:equipment_plan]
    totems = Enum.any?(Links.active(rows, input.weapon_set), &("Totem" in (gems[&1["id"]]["tags"] || [])))

    if plan || totems do
      ctx = Context.build(input, report, rows, gems, scenario: draft.scenario, squire: setup[:squire][:attack])

      with {:ok, placements, attack} <- placements(ctx, draft, totems),
           :ok <- verify_plan(dir, plan, Map.put(ctx, :placements, placements)) do
        # The directing attack belongs to this weapon set. Reuse its
        # payment check when writing instructions for the player.
        {:ok, attack}
      end
    else
      {:ok, nil}
    end
  end

  # A required item or a passive can introduce a reservation without
  # an item proposal. Check the actual set even on a fallback direction.
  defp placements(_, _, false), do: {:ok, %{}, nil}

  defp placements(ctx, draft, true) do
    values = Map.new(Ballistas.fields(ctx), &{&1.key, Map.get(draft, &1.key) || &1.default})
    ballistas = Enum.filter(Context.ordered_skills(ctx), &Totems.ballista?(&1.effects))

    case ballistas do
      [] ->
        with :ok <- minimum_reservation(ctx, values, draft),
             {:ok, attack} <- Ballistas.director(ctx, values) do
          {:ok, %{}, attack}
        else
          {:error, reason} -> {:error, {:blocked, reason}}
        end

      rows ->
        verify_ballistas(rows, ctx, values, draft)
    end
  end

  defp verify_ballistas(rows, ctx, values, draft) do
    Enum.reduce_while(rows, {:ok, %{}, nil}, fn row, {:ok, verified, _} ->
      case Ballistas.assess(ctx, row, values) do
        {:ok, %{placed: 0}} ->
          {:halt, {:error, {:blocked, "Not enough Spirit to place #{row.name}."}}}

        {:ok, facts} ->
          multiple = facts.limit > 1 and (facts.placed >= 2 or is_nil(draft.spirit))
          {:cont, {:ok, Map.put(verified, row.key, %{multiple: multiple}), facts.directed_by}}

        {:error, reason} ->
          {:halt, {:error, {:blocked, reason}}}
      end
    end)
  end

  # Other totems still need one paid slot even when their full
  # rotation and final number of active totems are uncertain.
  defp minimum_reservation(ctx, values, draft) do
    if Context.has?(ctx, :ancestral_bond) do
      budget = Reservations.assess(ctx, values, Roster.active(ctx))

      cond do
        Context.has?(ctx, :no_spirit) ->
          {:error, "Ancestral Bond requires Spirit for each totem."}

        nil in Reservations.unpriced_totems(ctx, ctx.cost.unknown) ->
          {:error, "Check the reservation efficiency for totems."}

        budget.missing > 0 and is_integer(draft.spirit) ->
          {:error, budget.issue}

        true ->
          :ok
      end
    else
      :ok
    end
  end

  defp verify_plan(_, nil, _), do: :ok

  defp verify_plan(dir, plan, %{input: input, gems: gems} = ctx) do
    with row when not is_nil(row) <- Enum.find(Context.ordered_skills(ctx), &(&1.key == plan.host)),
         :ok <- Pairings.usable(ctx, row),
         skill when not is_nil(skill) <-
           SkillPool.read(plan.host, gems[plan.host], input.scaling[gems[plan.host]["id"]]),
         true <- Enum.all?(plan.targets, &active?(ctx, &1)),
         true <- Enum.all?(roles(dir), &valid?(&1, ctx, row, skill, dir)) do
      :ok
    else
      false -> {:error, :equipment}
      _ -> {:error, :source}
    end
  end

  defp active?(ctx, target) do
    Enum.any?(ctx.items, fn {slot, item} ->
      item.id == target.id and slot in target.slots and
        case target.role do
          :elemental_poison -> :all_hit_damage in item.flags and :no_elemental_ailments in item.flags
          role -> item[:planning][:role] == role
        end
    end)
  end

  defp valid?(role, ctx, row, skill, dir) do
    stats = row.checked.stats
    totals = ctx.totals
    active = fn key -> Context.has?(ctx, key) end
    weapon = ctx.items["main" <> ctx.input.weapon_set]
    weapon_ranges = Hit.ranges(weapon)
    original = Enum.find(ctx.input.skills, &(Path.basename(&1.id) == row.key))

    hit =
      if skill.spell do
        SkillRole.spell_hit?(row.key, row.effects, stats, totals)
      else
        Pairings.attack(ctx, row) == :ok
      end

    cond do
      role == :ballista_placement ->
        ctx.placements[row.key][:multiple] == true

      role == :armour_elements ->
        true

      role == :undead_efficiency ->
        # A Skeleton has a variable reservation. A different socket's
        # fixed Spirit cost cannot validate this particular minion.
        host = Enum.find(ctx.rows, &(&1["id"] == row.key))
        not active.(:no_spirit) and not is_nil(host) and Links.reserves_spirit?(host, ctx.gems, ctx.input)

      not hit ->
        false

      role in @critical and (active.(:no_critical_hits) or stats["global_cannot_crit"] == 1) ->
        false

      role in @critical and not is_nil(skill.spell) and
          not Enum.any?(row.main["stat_sets"], &(&1["id"] == row.main["id"] and (&1["static"]["crit_chance"] || 0) > 0)) ->
        false

      role in @ailments and
          (active.(:no_elemental_ailments) or stats["cannot_inflict_elemental_ailments"] == 1) ->
        false

      role in @elemental and
          (active.(:no_elemental_damage) or stats["deal_no_elemental_damage"] == 1 or
             (role != :elemental_poison and active.(:elemental_to_chaos))) ->
        false

      needs_non_fire?(role) and active.(:only_fire) ->
        false

      role in @physical and
          (stats["deal_no_physical_damage"] == 1 or not Hit.physical_attack?(ctx.input, original, stats, totals)) ->
        false

      role == :quiver_bonuses ->
        match?(%{type: "Quiver"}, ctx.items["off" <> ctx.input.weapon_set])

      role == :extra_chaos ->
        stats["base_deal_no_chaos_damage"] != 1 and stats["all_damage_gained_as_cold_instead"] != 1 and
          not row.checked.no_chaos and
          is_nil(ctx.report.blockers[:chaos_damage])

      role == :extra_elements and weapon_ranges != %{} and not Hit.positive?(weapon_ranges, "physical") ->
        false

      role == :chill_fire ->
        stats["active_skill_never_freeze_shock_ignite"] != 1 and
          Enum.all?(Context.fitted_hits(ctx, row), fn {_, types} -> "cold" in types end)

      role == :physical_pin and stats["cannot_pin"] == 1 ->
        false

      role == :attack_bleed and stats["cannot_cause_bleeding"] == 1 ->
        false

      role in [:weapon_freeze, :weapon_electrocute, :physical_pin] and active.(:no_immobilise) ->
        false

      role == :ambush_poison ->
        SkillRole.permits_poison?(row.main, stats, totals) and
          "DoesNotBreakStealth" not in skill.tags and stealth?(ctx)

      role == :attack_bleed ->
        not active.(:no_damage_over_time)

      role == :spirit_spell ->
        not active.(:no_spirit)

      role == :elemental_poison ->
        SkillRole.permits_poison?(row.main, stats, totals) and not is_map_key(ctx.report.blockers, :poison) and
          ((:extra_elements in roles(dir) and is_nil(skill.spell)) or
             Enum.all?(Context.fitted_hits(ctx, row), fn {_, types} -> SkillHit.elemental?(types) end))

      true ->
        true
    end
  end

  defp stealth?(ctx) do
    not is_nil(Assassin.stealth(ctx)) or Encounters.shadows?(ctx.sources["IntoTheShadowsPlayer"]) or eclipse?(ctx)
  end

  # A socketed Eclipse cannot supply an Ambush until the character
  # charges 100 Glory and has Darkness left to sustain it.
  defp eclipse?(%{skills: %{"EclipsePlayer" => row}} = ctx) do
    with :ok <- Pairings.usable(ctx, row),
         %{results: results} <- Interactions.project(ctx.input, ctx.report, ctx.rows, ctx.gems, scenario: ctx.scenario) do
      Enum.any?(results, &match?(%{key: :eclipse, facts: %{uses: uses, uptime: time}} when uses > 0 and time > 0, &1))
    else
      _ -> false
    end
  end

  defp eclipse?(_), do: false
end
