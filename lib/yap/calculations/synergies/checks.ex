defmodule Yap.Calculations.Synergies.Checks do
  @moduledoc """
  Check the event chain against one *resulting* loadout. Requirements,
  source permissions, execution conditions and reservation are separate.
  No damage or uptime estimate is inferred from a legal socket.
  """
  alias Yap.Calculations.{Mechanics, Report, Viper}
  alias Yap.Calculations.Mechanics.Values
  alias Yap.Calculations.Synergies.{Evidence, Hit, Sequence, Triggers}

  def linked_skill(input, row, skill \\ %{}) do
    supports =
      for id <- row.supports,
          %{"effects" => [%{"is_support" => true} = effect | _]} <- [input.scaling[id]],
          do: effect

    Map.merge(skill, %{
      links: Enum.map(row.supports, &Path.basename/1),
      stats: stats(supports),
      timer: Triggers.timer(supports, input.passives)
    })
  end

  def linked_skills(input, report) do
    Map.new(Enum.zip(input.skills, report.skills), fn {row, skill} ->
      {Path.basename(row.id), linked_skill(input, row, skill)}
    end)
  end

  def evaluate(recipe, situation, input, report, cost, totem_director \\ nil) do
    skills = linked_skills(input, report)

    ctx = %{
      input: input,
      report: report,
      skills: skills,
      cost: cost,
      situation: situation,
      recipe: recipe,
      totem_director: totem_director
    }

    effects = available(ctx)

    {steps, graph} =
      case Sequence.resolve(recipe, effects) do
        {:ok, ordered} -> {ordered, []}
        {:error, problem} -> {recipe.steps, [{:blocked, why(problem)}]}
      end

    issues =
      graph ++
        equipment(ctx, steps) ++
        reservation(ctx) ++
        companions(ctx) ++
        Enum.flat_map(recipe.checks, &check(&1, ctx)) ++
        Enum.flat_map(steps, fn step ->
          skill = skills[step.skill]
          prerequisites(skill) ++ links(step.skill, skill, ctx)
        end)

    {steps, Enum.uniq(issues)}
  end

  defp available(ctx) do
    events = if ctx.situation == :packs, do: [:kill_near_pack], else: []
    off = "off" <> ctx.input.weapon_set

    if Evidence.grants_parry?(ctx.input.equipment.items[off]) and
         not Map.has_key?(ctx.report.blocked, off) and off not in Report.unverified_slots(ctx.report) do
      [:parried | events]
    else
      events
    end
  end

  defp why({:missing, :kill_near_pack}), do: "This needs a kill near other enemies. A lone boss provides no adds."
  defp why({:missing, :parried}), do: "Equip a usable buckler or targe that grants Parry first."
  defp why(_), do: "An earlier step needs an effect that is unavailable or already spent."

  defp equipment(ctx, steps) do
    %{input: input, report: report} = ctx
    main = input.equipment.items["main" <> input.weapon_set]

    hands =
      if report.hand_conflict do
        [{:blocked, "Resolve the hand conflict in Equipment first."}]
      else
        []
      end

    required = for step <- steps, do: ctx.skills[step.skill]

    missing =
      for row <- input.skills,
          Enum.any?(required, &(&1.id == row.id)),
          Enum.any?([row.id | row.supports], &(&1 in report.coverage.missing)) do
        {:blocked, "Missing effect data for #{row.name} or a linked support. Its restrictions are unverified."}
      end

    personal =
      Enum.any?(required, fn skill ->
        types = types(input, skill)
        "Minion" not in types and Enum.any?(~w(Attack Spell SummonsTotem), &(&1 in types))
      end)

    damage =
      cond do
        personal && report.blockers[:generic_damage] ->
          [{:blocked, hd(report.blockers.generic_damage)}]

        personal && report.goal_warnings[:generic_damage] ->
          [
            {:conditional,
             "If both Avatar of Fire and the restriction on elemental damage are active, you cannot deal damage."}
          ]

        true ->
          []
      end

    weapons =
      for skill <- required, skill.weapon in [:unknown, :missing] do
        case skill.weapon do
          :unknown ->
            {:conditional, "Check the equipped weapons for #{skill.name}. The combination is unverified."}

          :missing ->
            message = "#{skill.name} needs #{Enum.join(skill.requires, " or ")} on this weapon set."
            if main, do: {:blocked, message}, else: {:conditional, message}
        end
      end

    unmet =
      for {slot, reasons} <- Enum.sort(report.blocked) do
        {:conditional, "#{input.equipment.items[slot].name} is inactive. #{Enum.join(reasons, " ")}"}
      end

    missing ++ hands ++ damage ++ weapons ++ unmet ++ weapon_restrictions(input, report, required)
  end

  defp types(input, skill) do
    case input.scaling[skill.id]["effects"] do
      [effect | _] -> effect["active_skill"]["types"] || []
      _ -> []
    end
  end

  def weapon_restrictions(input, report, skills) do
    main = input.equipment.items["main" <> input.weapon_set]

    cond do
      main && not Evidence.allows_ammo?(main.implicits) && Enum.any?(skills, &("CrossbowAmmoSkill" in types(input, &1))) ->
        [{:blocked, "#{main.name} cannot load or fire Ammunition. Use a different crossbow."}]

      report.totals[:no_projectile_attacks] == 1 ->
        projectiles(input, report, skills)

      true ->
        []
    end
  end

  defp projectiles(input, report, skills) do
    uses_projectiles = Enum.any?(skills, &Evidence.projectile_attack?(input.scaling[&1.id]["effects"], :any))

    if uses_projectiles do
      if Report.provisional?(report, :no_projectile_attacks) do
        [{:conditional, "If active, Tyranny’s Grip prevents projectile attacks on this set."}]
      else
        [{:blocked, "Tyranny’s Grip prevents projectile attacks on this set."}]
      end
    else
      []
    end
  end

  defp reservation(%{cost: cost} = ctx) do
    life =
      for name <- cost.life,
          do: {:conditional, "Atziri’s Communion makes #{name} reserve Life. Check that you can afford it."}

    life ++ spirit(ctx)
  end

  defp spirit(%{cost: %{base: 0, unknown: []}}), do: []

  defp spirit(%{cost: cost, report: report}) do
    cond do
      report.blockers[:reservation] ->
        [{:blocked, "This setup reserves Spirit, but this set has no Spirit."}]

      report.goal_warnings[:reservation] ->
        [{:conditional, "Unverified equipment may remove the Spirit this setup needs."}]

      cost.unknown != [] ->
        [{:conditional, "Check remaining Spirit in game. Reservation is unknown for #{Enum.join(cost.unknown, ", ")}."}]

      true ->
        [{:conditional, "Check remaining Spirit in game. Base costs exclude reservation modifiers."}]
    end
  end

  defp companions(%{cost: %{companions: companions}}) when length(companions) <= 1, do: []

  defp companions(%{cost: cost, report: report}) do
    amount = length(cost.companions)

    case Mechanics.companion_limit(report) do
      :distinct ->
        [{:note, "Sylvan’s Effigy allows one of each companion type. Check each skill’s reservation."}]

      :two when amount <= 2 ->
        [{:note, "This set allows two different companion types. Two such permissions do not stack."}]

      _ when amount == 2 ->
        [{:blocked, "This set needs permission for two different types. Check Two different companions in Discover."}]

      _ ->
        [{:blocked, "Three types need an active Sylvan’s Effigy. Two-type permissions cannot be combined."}]
    end
  end

  defp check(:fortune, ctx) do
    case ctx.input.passives["63282"] do
      %{source: %{"stats" => %{"base_darkness_regeneration_per_minute" => 180}}} ->
        [
          {:conditional,
           "Dark Fortune regenerates 3 Darkness per second. Eclipse can charge without critical hits or a reservation."}
        ]

      _ ->
        [{:blocked, "This alternative needs Dark Fortune on your Assassin."}]
    end
  end

  defp check(:darkness, ctx) do
    cond do
      ctx.report.totals[:no_critical_hits] == 1 ->
        [{:blocked, "Grim Bargain needs critical hits to generate Darkness. Remove the restriction or use Shroud."}]

      match?(%{source: %{"stats" => %{"base_darkness_regeneration_per_minute" => 180}}}, ctx.input.passives["63282"]) ->
        [{:conditional, "Critical hits activate Grim Bargain’s regeneration. Dark Fortune also works between attacks."}]

      true ->
        [
          {:conditional,
           "Keep landing critical hits to sustain Grim Bargain. Check generation against Eclipse’s accelerating drain."}
        ]
    end
  end

  defp check(:pin, ctx) do
    if ctx.report.totals[:no_immobilise] == 1 do
      Triggers.immobilisation(ctx.report, "Pin") ++ pin_source(ctx)
    else
      pin_source(ctx)
    end
  end

  defp check(:spend_frenzy, ctx) do
    if flag?(ctx, "SkillGemExplosiveSpear", "cannot_consume_power_frenzy_endurance_charges") do
      [{:blocked, "Charge Inhibitor stops Explosive Spear spending the Frenzy Charge."}]
    else
      Triggers.charge(ctx, :frenzy)
    end
  end

  defp check(:fire, ctx) do
    stats = ctx.skills["SkillGemTwister"].stats

    cond do
      ctx.report.blockers[:fire_damage] ->
        [{:blocked, hd(ctx.report.blockers.fire_damage)}]

      stats["deal_no_elemental_damage"] == 1 ->
        [{:blocked, "Pure Brutality prevents Twister from dealing fire damage."}]

      stats["all_damage_gained_as_cold_instead"] == 1 ->
        [{:blocked, "Embitter changes the fire gain into extra cold damage."}]

      stats["support_steel_infusion_elemental_damage_+%_final"] == -50 ->
        [{:note, "Brutality gives Twister 50% less elemental damage, including this fire gain."}]

      true ->
        []
    end
  end

  defp check(:parry, ctx) do
    Triggers.charge(ctx, :frenzy) ++
      moonbeam(ctx) ++
      [{:conditional, "Parry before Twister hits. A missed parry gives no charge."}]
  end

  defp check(:poison, ctx) do
    %{report: report} = ctx
    skill = ctx.skills["SkillGemViperStrike"]

    cond do
      report.blockers[:poison] -> [{:blocked, hd(report.blockers.poison)}]
      skill.no_chaos -> [{:blocked, "Pure Brutality prevents Viper Strike from dealing poison damage."}]
      report.poison.status == :provisional -> [{:conditional, "An unverified item may prevent poison damage."}]
      true -> poison_source(ctx)
    end
  end

  defp check(:ordinary, %{report: report}) do
    if report.totals[:necrotic_weapon] == 1 do
      [{:blocked, "This sequence needs ordinary poison before conversion or stacking."}]
    else
      []
    end
  end

  defp check(:stack, %{input: input, report: report, skills: skills}) do
    skill = skills["SkillGemViperStrike"]
    cooldown = Triggers.recharge(skill, report.totals)

    cond do
      report.poison.repeat_blocked ->
        [{:blocked, "Lethal Venom prevents another ordinary poison until the first expires."}]

      report.poison.dual_daggers and Hit.poison_hands(input, report, skill) == [:eligible, :eligible] ->
        [{:note, "Both daggers can apply poison on the first stab. Their hits are separate."}]

      cooldown ->
        poison_timing(skill, report.totals, cooldown)

      report.poison.dual_daggers ->
        [{:note, "Dual daggers add capacity to the initial hit only."}]

      true ->
        []
    end
  end

  defp check(:bite, ctx) do
    if ctx.skills["SkillGemVipersBite"].no_chaos do
      [{:blocked, "Pure Brutality prevents Viper’s Bite from dealing chaos damage."}]
    else
      [{:conditional, "Convert before the poison expires. The serpent also needs a heavily poisoned target."}]
    end
  end

  defp check(:kill, %{situation: :packs, recipe: %{id: :thunder}}),
    do: [{:conditional, "Kill a Shocked enemy with an attack hit before expecting bolts from the Herald."}]

  defp check(:kill, %{situation: :packs}),
    do: [{:conditional, "Spreading requires a qualifying kill and nearby enemies."}]

  defp check(:kill, _), do: []

  defp check(:capture, %{report: report}) do
    if report.totals[:unique_beast] == 1 do
      [{:note, "The Natural Order also allows a unique Beast. Only one unique tamed Beast can be summoned."}]
    else
      [{:conditional, "Capture the Beast before combat. The empty gem cannot summon it."}]
    end
  end

  defp check(trigger, ctx), do: Triggers.check(trigger, ctx)

  defp pin_source(ctx) do
    cond do
      flag?(ctx, "SkillGemWhirlingSlash", "cannot_pin") ->
        [{:blocked, "A support prevents Whirling Slash from applying Pin."}]

      ctx.report.totals[:all_hits_pin] == 1 ->
        [{:conditional, "Chainsting lets all hit damage build Pin. You still need to reach the enemy’s threshold."}]

      not flag?(ctx, "SkillGemWhirlingSlash", "support_pin_physical_damage_can_pin") ->
        [{:blocked, "Whirling Slash needs the Pin support or an active Chainsting."}]

      ctx.report.blockers[:physical_damage] ->
        [{:blocked, "Avatar of Fire prevents the physical damage needed to Pin with Whirling Slash."}]

      ctx.report.goal_warnings[:physical_damage] && not Hit.missing?(ctx, "SkillGemWhirlingSlash", "physical") ->
        [{:conditional, "If Avatar of Fire is active, Whirling Slash cannot deal the physical damage needed to Pin."}]

      Map.get(ctx.skills["SkillGemWhirlingSlash"].stats, "added_physical_damage_%_ward_cost", 0) > 0 ->
        [
          {:conditional,
           "Olroth’s Hubris can add physical damage for Pin. Check the Runic Ward cost and Pin threshold."}
        ]

      Hit.missing?(ctx, "SkillGemWhirlingSlash", "physical") ->
        [
          {:blocked,
           "The spear has no displayed physical damage. Supply a physical hit for Pin or choose a simpler sequence."}
        ]

      true ->
        [
          {:conditional,
           "Pin needs enough physical damage to reach the enemy’s threshold while Combat Frenzy is ready."}
        ]
    end
  end

  defp poison_timing(skill, totals, %{support: support, seconds: seconds, stored: stored}) do
    cond do
      stored > 1 ->
        source = if skill.stats["support_double_number_of_cooldown_uses"] == 1, do: "Second Wind", else: "cooldown"

        [
          {:conditional,
           "Stock #{stored} #{source} uses before attacking. Repeat Viper Strike before the first poison expires."}
        ]

      Viper.duration(skill.supports, totals) <= seconds ->
        [{:blocked, "With #{support}, Viper Strike’s cooldown outlasts the poison. Remove it to repeat in time."}]

      true ->
        [{:conditional, "Repeat Viper Strike as soon as the #{support} cooldown ends, before the poison expires."}]
    end
  end

  defp moonbeam(ctx) do
    totals = ctx.report.totals
    weapon = ctx.input.equipment.items["main" <> ctx.input.weapon_set]

    cond do
      not is_map_key(totals, :no_elemental_damage) ->
        []

      Map.get(totals, :elemental_to_chaos, 0) > 0 and not is_map_key(ctx.report.blockers, :chaos_damage) ->
        [
          {:conditional,
           "If active, Original Sin can turn Moonbeam’s cold damage into chaos. Check the ring’s requirements."}
        ]

      ctx.report.goal_warnings[:cold_damage] && not is_map_key(ctx.report.blockers, :cold_damage) ->
        [{:conditional, "If active, the weapon prevents Moonbeam’s cold damage. Check the remaining chaos damage."}]

      (weapon && positive?(weapon.damage, "chaos")) || totals[:extra_chaos] || totals[:attack_as_chaos] ->
        [{:conditional, "Moonbeam converts physical damage to cold. Check its remaining chaos damage."}]

      true ->
        [{:blocked, "Moonbeam converts all physical damage to cold. This weapon prevents elemental damage."}]
    end
  end

  defp poison_source(%{report: report, input: input} = ctx) do
    ranges =
      for {slot, %{type: "Dagger"} = item} <- input.equipment.items,
          not Map.has_key?(report.blocked, slot),
          do: Hit.ranges(item)

    elemental = Enum.any?(ranges, &elemental?/1)
    ordinary = Enum.any?(ranges, &(positive?(&1, "physical") or positive?(&1, "chaos")))

    gained =
      not flag?(ctx, "SkillGemViperStrike", "all_damage_gained_as_cold_instead") and
        (gains_physical?(ctx, "SkillGemViperStrike") or
           Map.get(ctx.skills["SkillGemViperStrike"].stats, "non_skill_base_all_damage_%_to_gain_as_chaos", 0) > 0 or
           Enum.any?([:extra_chaos, :attack_as_chaos], &(Map.get(report.totals, &1, 0) > 0)))

    cond do
      Map.get(report.totals, :all_hit_damage, 0) > 0 and "gloves" not in Report.unverified_slots(report) ->
        extra =
          if elemental do
            "Your displayed elemental damage can contribute."
          else
            "It adds no elemental damage by itself."
          end

        [{:note, "Plaguefinger lets all hit damage contribute to poison and prevents elemental ailments. #{extra}"}]

      elemental and not ordinary and not gained and report.totals[:elemental_to_chaos] == 1 ->
        [{:conditional, "If Original Sin is active, its converted chaos damage can contribute to poison."}]

      elemental and not ordinary and not gained ->
        [
          {:conditional,
           "The known damage is entirely elemental. Verify a source of physical or chaos damage for poison."}
        ]

      true ->
        []
    end
  end

  defp gains_physical?(ctx, key) do
    stats = ctx.skills[key].stats

    stats["all_damage_gained_as_cold_instead"] != 1 and
      (Map.get(ctx.report.totals, :extra_physical, 0) > 0 or
         Map.get(stats, "non_skill_base_all_damage_%_to_gain_as_physical", 0) > 0)
  end

  defp elemental?(damage), do: Enum.any?(~w(fire cold lightning), &positive?(damage, &1))
  defp positive?(damage, type), do: Hit.positive?(damage, type)

  defp prerequisites(skill) do
    for {key, amount} <- Enum.sort(skill.stats),
        is_integer(amount),
        amount > 0,
        message = prerequisite(key, amount, skill.name),
        do: {:conditional, message}
  end

  defp prerequisite("support_combo_finisher_required_number_of_combo_stacks", amount, name),
    do: "Build #{amount} Combo before using #{name}. Rebuild it before repeating the attack."

  defp prerequisite("active_skill_requires_X_glory", amount, name),
    do: "Build #{amount} Glory before using #{name}."

  defp prerequisite("skill_unusable_until_moved_X_distance", _, name),
    do: "After using #{name}, move far enough to make it available again."

  defp prerequisite("active_skill_cannot_manually_reload", _, name),
    do: "Use a Dodge Roll to reload #{name}. Manual reloading is disabled."

  defp prerequisite("can_only_damage_low_life_enemies", _, name),
    do: "Einhar’s Beastrite limits #{name} to enemies on Low Life. Use another attack to get them there first."

  defp prerequisite(_, _, _), do: nil

  defp links("SkillGemWhirlwindLance", skill, _) do
    if skill.stats["cannot_consume_power_frenzy_endurance_charges"] == 1 do
      [{:note, "Charge Inhibitor prevents Whirlwind Lance from spending a charge for the extra stage."}]
    else
      [{:note, "Whirlwind Lance spends a Frenzy Charge if available. Save it for Explosive Spear if you need fire."}]
    end
  end

  defp links("SkillGemTwister", skill, ctx) do
    [
      {"SupportGemLunarBombardment" in skill.links and "SupportGemRetort" not in skill.links,
       "Lunar Bombardment has no verified Frenzy source on Twister. Enduring Impact generates Endurance instead."},
      {"SupportGemRetort" in skill.links and :parry not in ctx.recipe.checks,
       "Frenzied Riposte needs a Parried target. This sequence does not supply Parried."},
      {"SupportGemCatalysingElements" in skill.links and :fire not in ctx.recipe.checks,
       "Catalysing Elements still needs an allied elemental surface. This sequence supplies none."},
      {"SupportGemScattershotTwo" in skill.links and ctx.situation == :boss,
       "Multishot II costs damage and speed. Simultaneous twisters share the hit limit against this boss."}
    ]
    |> notes()
  end

  defp links("SkillGemViperStrike", skill, ctx) do
    notes([
      {"SupportGemComorbidity" in skill.links and ctx.report.poison.repeat_blocked,
       "Lethal Venom blocks Escalating Poison’s extra stack. Its duration penalty still applies."}
    ])
  end

  defp links("SkillGemHeraldOfPlague", skill, _) do
    notes([
      {"SupportGemDeadlyHeralds" in skill.links, "Deadly Heralds cannot scale a separate hit from Herald of Plague."}
    ])
  end

  defp links(key, skill, _) when key in ~w(SkillGemWolfPack SkillGemTameBeast SkillGemRhoaMount) do
    if skill.stats["minions_deal_no_damage"] == 1 do
      [{:blocked, "Brutus’ Brain prevents #{skill.name} companions from dealing damage."}]
    else
      []
    end
  end

  defp links(_, _, _), do: []
  defp notes(items), do: for({true, message} <- items, do: {:note, message})

  defp flag?(ctx, key, stat), do: ctx.skills[key].stats[stat] == 1

  # Only the primary support effect modifies the linked player skill.
  # A separate triggered effect has its own damage restrictions.
  defp stats(supports) do
    Enum.reduce(supports, %{}, fn effect, stats -> Map.merge(stats, Values.constants(effect)) end)
  end
end
