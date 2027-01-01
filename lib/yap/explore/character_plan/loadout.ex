defmodule Yap.Explore.CharacterPlan.Loadout do
  @moduledoc """
  Fit required items and the weapons for each action. Real copies and catalogue
  targets stay separate. Generic stat priorities are guide instructions,
  never numerical bonuses used to solve requirements.
  """
  alias Yap.Calculations.{
    CompanionDamage,
    Equipment,
    Mechanics,
    Progression,
    Report,
    Requirements,
    Rules,
    SkillRole,
    WeaponDamage
  }

  alias Yap.Explore.Availability
  alias Yap.Calculations.Synergies.{Checks, Hit, Links}
  alias Yap.Explore.CharacterPlan.{EquipmentPlans, Hands, Utility}

  @copy_limit 8

  @hands ~w(main1 off1)

  def options(ctx, %{direction: %{swap: _}} = setup) do
    with {:ok, first} <- layouts(ctx, active(setup, "1")),
         {:ok, second} <- layouts(ctx, active(setup, "2"), "2") do
      # Both sets must satisfy explicit requirements. A weapon can stay
      # equipped across sets, but cannot occupy two slots in one set.
      pairs =
        for left <- first,
            right <- second,
            Map.drop(left.ids, @hands) == Map.drop(right.ids, @hands),
            Map.drop(left.copies, @hands) == Map.drop(right.copies, @hands),
            copies = combine(left.copies, right.copies),
            Equipment.distinct?(copies) do
          ids = combine(left.ids, right.ids)
          targets = combine(left.targets, right.targets)
          drops = for {slot, "unique:" <> _ = id} <- ids, not is_map_key(copies, slot), do: id
          %{ids: ids, targets: targets, copies: copies, drops: Enum.sort(drops)}
        end

      # Each set has already limited retries. Both copies in a pair may
      # need a particular damage roll. Try the stash before a purchase,
      # preserving the hand preferences within each group.
      options = pairs |> Enum.uniq() |> Enum.sort_by(&map_size(&1.copies), :desc)

      if options == [], do: {:error, :hands}, else: {:ok, options}
    end
  end

  def options(ctx, setup), do: layouts(ctx, setup)

  defp active(setup, set) do
    %{setup | skills: Links.active(setup.skills, set), key_items: EquipmentPlans.items_for(setup, set)}
  end

  defp combine(left, right) do
    for {slot, value} <- Map.take(right, @hands), into: left do
      {String.replace_suffix(slot, "1", "2"), value}
    end
  end

  defp layouts(ctx, setup, set \\ "1") do
    rules = ctx.draft.availability
    required = Enum.sort(MapSet.union(rules.required, setup.key_items))

    with :ok <- allowed(ctx, required),
         {:ok, weapons} <- Hands.prepare(ctx, setup) do
      slots = Equipment.slots("1")
      setup = Map.put(setup, :sources, weapons.sources)

      placements =
        for id <- required do
          entry = Equipment.catalogue_item(ctx.picker, id)
          options = Enum.filter(slots, &(&1 in entry.slots and &1 in ctx.picker.items[id].slots))

          cond do
            setup.direction[:armament][:weapon] == id -> {id, Enum.filter(options, &(&1 == "main1"))}
            setup.direction[:glory][:charge][:item] == id -> {id, Enum.filter(options, &(&1 == "off1"))}
            true -> {id, options}
          end
        end

      bases =
        placements
        |> place(%{})
        |> Enum.flat_map(&Hands.complete(&1, ctx, weapons))
        |> Enum.uniq()

      weapons =
        weapons
        |> Map.put(:damage_types, damage_types(setup))
        |> Map.put(:reservations, fn -> reservations(ctx, setup, set) end)

      expand = fn slots ->
        for copies <- copies(ctx, slots, weapons), do: equipment(ctx, slots, copies, setup)
      end

      # One attempt per base plus a separate allowance for other rolls.
      layouts = alternatives(bases, expand, length(bases) + @copy_limit - 1)
      layouts = Enum.sort_by(layouts, &map_size(&1.copies), :desc)

      if layouts == [], do: {:error, :hands}, else: {:ok, layouts}
    end
  end

  defp allowed(ctx, ids) do
    Enum.reduce_while(ids, :ok, fn id, _ ->
      {:ok, item} = Equipment.describe_target(ctx.gear, id)

      cond do
        id in ctx.draft.availability.excluded -> {:halt, {:error, {:excluded, item.name}}}
        not Requirements.verifiable?(item) -> {:halt, {:error, :unverified_item}}
        item.requirements.level > ctx.draft.level -> {:halt, {:error, {:level, item.name, item.requirements.level}}}
        true -> {:cont, :ok}
      end
    end)
  end

  defp place([], slots), do: [slots]

  defp place([{id, options} | rest], slots) do
    for slot <- options, not is_map_key(slots, slot), layout <- place(rest, Map.put(slots, slot, id)), do: layout
  end

  # Consider each compatible hand layout before retrying other copies.
  # The limit bounds the stash combinations at every slot, not the
  # number of different weapons a skill can use.
  defp alternatives(options, expand, limit \\ @copy_limit) do
    options
    |> Enum.flat_map(fn option -> Enum.with_index(expand.(option)) end)
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.take(limit)
    |> Enum.map(&elem(&1, 0))
  end

  defp copies(ctx, slots, weapons) do
    # Rank competing sceptres with all the other copies in place. A
    # piece of armour or jewellery can fund the remaining reservation.
    ordered = Enum.sort_by(slots, fn {slot, _} -> {slot == "off1", slot} end)

    for {slot, id} <- ordered, options = ctx.owned[id], reduce: [%{}] do
      choices ->
        alternatives(choices, fn copies ->
          preference = copy_preference(ctx, slot, id, weapons, slots, copies)
          used = Map.values(copies)
          sources = if slot in ["main1", "off1"], do: weapons.sources, else: []
          source_rank = fn {_, item} -> Hit.rank(item["damage"] || %{}, sources) end

          available =
            options
            |> Enum.reject(fn {instance, _} -> instance in used end)
            |> Enum.sort_by(&{preference.(&1), equivalent_roll(&1, slot, weapons), benefits(&1)}, :desc)
            |> Enum.uniq_by(fn {_, item} ->
              # The draft already filters by level, lowest first. Identical
              # eligible copies must not exhaust the replay allowance.
              {item["damage"], item["rolls"]}
            end)

          case available do
            [] ->
              [copies]

            [{instance, _}] ->
              [Map.put(copies, slot, instance)]

            _ ->
              needs = shortfalls(ctx, slots, copies, slot, weapons.passives)

              ranked =
                Enum.sort_by(available, &{preference.(&1), source_rank.(&1), rank(&1, needs)}, :desc)

              for {instance, _} <- shortlist(ranked), do: Map.put(copies, slot, instance)
          end
        end)
    end
  end

  # Only break ties between copies of the same item after matching
  # requirements and weapon damage. Keep the benefits separate. One
  # point of resistance cannot be priced as a point of extra damage.
  defp benefits({_, %{"item" => "base:Metadata/Items/Quivers/" <> _} = item}) do
    for {stat, _} <- Mechanics.Quivers.labels(), do: measured(item, Atom.to_string(stat))
  end

  defp benefits({_, item}) do
    for key <- ~w(quiver_effect extra_chaos spirit physical_min_per_spirit physical_max_per_spirit totem_life chaos),
        do: measured(item, key)
  end

  defp measured(item, key) do
    value = item["rolls"][key]
    {is_integer(value), value}
  end

  # Keep the best-ranked copy of each damage mix and attribute profile
  # ahead of small variations on the same rolls.
  defp shortlist(ranked) when length(ranked) <= @copy_limit, do: ranked

  defp shortlist(ranked) do
    first =
      Enum.uniq_by(ranked, fn {_, item} = copy ->
        grants = for {key, amount} <- attributes(copy), amount > 0, do: key
        {Hit.present(item["damage"] || %{}), grants}
      end)

    Enum.take(Enum.uniq(first ++ ranked), @copy_limit)
  end

  # Favour a required type and rolls that make the set wearable. Keep
  # distinct damage ranges for the later encounter comparison.
  defp damage_types(%{skills: [%{"id" => "SkillGemViperStrike"} | _]} = setup) do
    if setup.direction.mechanic == :all_hits or setup.effects[:all_hit_damage] == 1 do
      :all
    else
      ~w(physical chaos)
    end
  end

  defp damage_types(_), do: :all

  # Break ties before collapsing copies, keeping attribute fit first
  # across distinct groups. Extra Spirit on shared gear can free up a
  # stronger Mark roll on the sceptre selected last.
  defp equivalent_roll({_, item}, slot, %{passives: %{companion_weapon_damage: _} = passives})
       when slot not in @hands do
    if Rules.applies?(%{slot: slot}, :spirit, passives) do
      item["rolls"]["spirit"] || 0
    else
      0
    end
  end

  defp equivalent_roll({_, item}, _slot, %{damage_types: types}) do
    for {type, range} <- item["damage"] || %{}, types == :all or type in types, reduce: 0 do
      acc -> acc + range["min"] + range["max"]
    end
  end

  defp copy_preference(ctx, "main1", id, %{passives: %{companion_weapon_damage: percent}}, _, _) do
    {:ok, item} = Equipment.describe(ctx.gear, id)
    weapon = Map.put(item, :id, id)

    fn {_, raw} ->
      CompanionDamage.average(CompanionDamage.displayed(weapon, raw["damage"] || %{}, percent))
    end
  end

  defp copy_preference(ctx, "off1", id, %{passives: %{companion_weapon_damage: _} = passives} = weapons, slots, copies) do
    case ctx.owned[id] do
      [_, _ | _] ->
        {needed, marked} = weapons.reservations.()
        allowance = Utility.budget(ctx.draft)
        raw = %{level: ctx.draft.level, items: items(ctx, Map.delete(slots, "off1"), copies)}
        {:ok, other} = Equipment.resolve(ctx.gear, ctx.draft.version, "1", raw)

        totals =
          Enum.reduce(other.items, passives, fn {_, item}, totals ->
            Rules.add(totals, Rules.item(item, passives))
          end)

        usable = Rules.applies?(%{slot: "off1"}, :spirit, totals)

        fn {_, raw} ->
          rolls = raw["rolls"]
          spirit = if usable, do: rolls["spirit"] || 0, else: 0
          available = Report.known_spirit(Rules.add(totals, %{spirit: spirit}))
          mark = if marked, do: rolls["marked_companion_damage"] || 0, else: 0
          {min(needed, max(allowance, available)), mark, spirit}
        end

      _ ->
        fn _ -> 0 end
    end
  end

  defp copy_preference(ctx, "off1", "base:Metadata/Items/Quivers/" <> _ = id, _, _, _) do
    {:ok, description} = Equipment.describe(ctx.gear, id)
    fn {_, raw} -> Mechanics.Quivers.preference(description, raw) end
  end

  # Blank speed can prevent an entire replay. Prefer an entered value
  # when choosing a starting copy, without treating a blank as zero.
  defp copy_preference(_, _, _, _, _, _) do
    fn {_, raw} -> Enum.count(~w(attack_speed skill_speed), &is_integer(raw["rolls"][&1])) end
  end

  # Rank competing sceptres before collapsing equivalent copies. Meet
  # known reservations first, then prefer a useful conditional roll.
  # The fitted tree still has to recheck the complete set in Fight.
  defp reservations(ctx, setup, set) do
    granted = Enum.map(setup.grants, & &1.id)
    gems = for row <- setup.skills, key <- [row["id"] | row["supports"]], do: ctx.gems[key]
    ids = granted ++ Enum.map(gems, & &1["id"])
    scaling = Yap.Gems.Scaling.reviewed(ctx.draft.gem_revision, Enum.uniq(ids))
    input = %{weapon_set: set, passives: %{}, scaling: scaling, granted_skills: granted}
    cost = Links.cost(setup.skills, ctx.gems, input)
    {cost.base, Enum.any?(setup.skills, &("Mark" in ctx.gems[&1["id"]]["tags"]))}
  end

  # When many hand layouts compete for the same shortlist, try the
  # copy that helps other items activate before one with higher raw rolls.
  # The final tree still has to meet every requirement independently.
  defp shortfalls(ctx, slots, copies, slot, passives) do
    raw = %{level: ctx.draft.level, items: items(ctx, slots, copies)}
    {:ok, equipment} = Equipment.resolve(ctx.gear, ctx.draft.version, "1", raw)
    input = %{weapon_set: "1", attributes: ctx.tree.classes[ctx.draft.class]["base"], equipment: equipment}
    result = Requirements.fit(input, passives)

    input
    |> Requirements.shortfalls(%{result | issues: Map.delete(result.issues, slot)})
    |> Enum.reduce(%{}, fn gaps, acc -> Map.merge(acc, gaps, fn _, x, y -> max(x, y) end) end)
  end

  defp attributes({_, %{"rolls" => rolls}}) do
    all = Map.get(rolls, "all", 0)
    for key <- [:str, :dex, :int], do: {key, all + Map.get(rolls, Atom.to_string(key), 0)}
  end

  defp rank(copy, needs) do
    attrs = attributes(copy)
    useful = Enum.sum_by(attrs, fn {key, n} -> min(n, Map.get(needs, key, 0)) end)
    {useful, Enum.sum_by(attrs, &elem(&1, 1))}
  end

  defp equipment(ctx, slots, copies, setup) do
    drops = for {slot, "unique:" <> _ = id} <- slots, not Map.has_key?(copies, slot), do: id
    targets = guide(ctx, slots, setup)
    %{ids: slots, copies: copies, targets: targets, drops: Enum.sort(drops)}
  end

  defp items(ctx, slots, copies) do
    for {slot, id} <- slots, into: %{} do
      raw =
        ctx.inventory.items[copies[slot]] || Yap.Calculations.Mechanics.Quivers.target(ctx.gear, id) ||
          %{"item" => id, "rolls" => %{}}

      {slot, raw}
    end
  end

  # Give the first curse suggestion a real damage source when all the
  # copies of the required weapon agree. Refit against the chosen hands
  # below even when the player owns several different rolls.
  def required_damage(ctx) do
    case Hands.damage_profiles(ctx) do
      [types] when types != [] -> types
      _ -> nil
    end
  end

  # A measured gain can change the curse or support group. Refit
  # against the selected copies only, keeping unmeasured targets blank.
  def damage_effects(ctx, equipment, set, flags) do
    flags = Map.put(flags, :weapon_damage, weapon_damage(ctx, equipment, set))

    copies =
      for slot <- Equipment.slots(set),
          key = equipment.copies[slot],
          raw = ctx.inventory.items[key],
          Enum.any?(WeaponDamage.gain_stats(), &is_integer(raw["rolls"][Atom.to_string(&1)])),
          into: %{},
          do: {slot, raw}

    with true <- map_size(copies) > 0,
         {:ok, selected} <-
           Equipment.resolve(ctx.gear, ctx.draft.version, set, %{level: ctx.draft.level, items: copies}) do
      Enum.reduce(selected.items, flags, fn {_, item}, totals ->
        gains = Rules.item(item, flags) |> Map.take(WeaponDamage.gain_stats())
        Rules.add(totals, gains)
      end)
    else
      _ -> flags
    end
  end

  def weapon_damage(ctx, equipment, set) do
    hands = items(ctx, Map.take(equipment.ids, ["main" <> set, "off" <> set]), equipment.copies)
    main = hands["main" <> set]
    off = hands["off" <> set]

    types =
      case off do
        %{"item" => "base:Metadata/Items/Quivers/" <> _ = id} ->
          {:ok, bow} = Equipment.describe_target(ctx.gear, main["item"])
          {:ok, quiver} = Equipment.describe_target(ctx.gear, id)
          bow = Map.put(bow, :damage, main["damage"] || %{})
          quiver = Map.put(quiver, :damage, off["damage"] || %{})
          Hit.present(Hit.attack_ranges(bow, quiver, %{}))

        _ ->
          for raw <- [main, off],
              is_map(raw["damage"]),
              {:ok, hand} <- [Equipment.describe(ctx.gear, raw["item"])],
              type <- Hit.present(Hit.ranges(Map.put(hand, :damage, raw["damage"]))),
              uniq: true,
              do: type
      end

    if types != [], do: types
  end

  def workspace(ctx, plan, equipment) do
    items = items(ctx, equipment.ids, equipment.copies)

    %Yap.Explore{
      owner: ctx.draft.owner,
      stash: ctx.inventory.stash,
      plan: plan,
      revision: ctx.draft.gear_revision,
      version: ctx.inventory.version,
      level: ctx.draft.level,
      # Use the same estimate as the detailed combat comparison. It
      # belongs to this generated preview, never to the saved equipment.
      viper_level: Progression.rank(ctx.draft.level),
      availability: ctx.draft.availability,
      slots: Map.new(items, fn {slot, _} -> {slot, slot} end),
      items: items
    }
  end

  # A legal link or a weighted bonus alone cannot prove that the primary
  # skill still works. Reject only contradictions the report can verify.
  def skill_constraints(catalogue, skills, report, cost) do
    ids = Enum.flat_map(skills, &[&1["id"] | &1["supports"]])
    gems = Enum.map(ids, &catalogue[&1])
    uses_spirit = cost.base > 0 or cost.unknown != []

    personal =
      Enum.any?(
        gems,
        &(&1["kind"] == "skill" and "Minion" not in &1["tags"] and
            ("Attack" in &1["tags"] or "Spell" in &1["tags"]))
      )

    poison =
      Enum.any?(
        ids,
        &(&1 in ~w(SkillGemViperStrike SkillGemPoisonBurstArrow SkillGemVipersBite SkillGemPlagueBearer SkillGemPoisonTrap))
      )

    cond do
      not Mechanics.companions_allowed?(report, cost.companions) ->
        {:error,
         {:blocked, "This tree needs permission to use #{length(cost.companions)} different companions together."}}

      uses_spirit and Map.get(report.totals, :no_spirit, 0) > 0 ->
        {:error, :no_spirit}

      personal && report.blockers[:generic_damage] ->
        {:error, {:blocked, hd(report.blockers.generic_damage)}}

      poison && report.blockers[:poison] ->
        {:error, {:blocked, hd(report.blockers.poison)}}

      true ->
        damage_over_time(catalogue, skills, report.totals)
    end
  end

  # A pinned damage prohibition is already fixed before routing. Use
  # the same lead/secondary test on the final set, including its gear.
  def damage_over_time(catalogue, skills, %{no_damage_over_time: n}) when n > 0,
    do: check_damage_over_time(Enum.map(skills, &catalogue[&1["id"]]), :all)

  def damage_over_time(catalogue, skills, %{only_fire: n}) when n > 0,
    do: check_damage_over_time(Enum.map(skills, &catalogue[&1["id"]]), :chaos)

  def damage_over_time(_, _, _), do: {:ok, []}

  # A mixed spell can still hit, and a secondary skill can supply
  # utility. Adding a buff doesn't turn a blocked lead into a damage source.
  defp check_damage_over_time(skills, kind) do
    names =
      for skill <- skills,
          "Minion" not in skill["tags"],
          kind == :all or "Chaos" in skill["tags"],
          Enum.any?(skill["parts"], &("DamageOverTime" in &1["types"])),
          do: skill["name"]

    source = if kind == :all, do: "Withering Disintegration", else: "Avatar of Fire"
    message = "#{source} prevents damage over time from #{Enum.join(names, ", ")}."

    case {skills, names} do
      {_, []} ->
        {:ok, []}

      {[%{"name" => name, "parts" => parts} | _], _} ->
        if name in names and
             Enum.all?(parts, &("DegenOnlySpellDamage" in &1["types"] and "GeneratesCharges" not in &1["types"])) do
          {:error, {:blocked, message}}
        else
          {:ok, [message]}
        end

      _ ->
        {:ok, [message]}
    end
  end

  def usable(ws, input, report) do
    cond do
      report.hand_conflict != nil ->
        {:error, :hands}

      report.blocked != %{} ->
        {:error, :equipment}

      Enum.any?(report.coverage.items, fn {_, item} -> item.transformed or item.unknown_requirements end) ->
        {:error, :equipment}

      Enum.any?(report.skills, &(&1.weapon not in [:matched, :unrestricted])) ->
        {:error, :weapon}

      Yap.Calculations.Passives.withheld?(input.passives) ->
        {:error, :incompatible}

      report.coverage.missing != [] ->
        {:error, :skill_data}

      true ->
        restrictions = Checks.weapon_restrictions(input, report, report.skills)

        case List.keyfind(restrictions, :blocked, 0) do
          {:blocked, reason} -> {:error, {:blocked, reason}}
          nil -> Availability.check(ws, ws.slots, input.weapon_set, report)
        end
    end
  end

  @priority_effects %{
    "IncreasedLife" => :life,
    "FireResistance" => :fire,
    "ColdResistance" => :cold,
    "LightningResistance" => :lightning,
    "ChaosResistance" => :chaos,
    "MovementVelocity" => :movement_speed
  }

  def adjust(gear, input, report, picker) do
    priorities = %{
      totals: report.totals,
      blockers: report.blockers,
      spell_crit: SkillRole.critical_spell?(input, report.totals, :any)
    }

    for {slot, target} <- gear, into: %{} do
      {slot, adjust_target(target, slot, priorities, picker)}
    end
  end

  defp adjust_target(%{"interim" => interim} = target, slot, report, picker) do
    %{target | "interim" => adjust_target(interim, slot, report, picker)}
  end

  defp adjust_target(%{"stats" => stats} = target, slot, report, picker) do
    totals = report.totals
    allowed = picker.items[target["item"]].stats

    stats =
      if slot == "body" and Map.has_key?(totals, :normal_body_only) do
        []
      else
        stats
        |> Enum.flat_map(&priorities(&1, report))
        |> Enum.filter(&Map.has_key?(allowed, &1))
        |> Enum.uniq()
        |> Enum.take(max(4, length(stats)))
      end

    %{target | "stats" => stats}
  end

  defp adjust_target(target, _, _, _), do: target

  defp priorities("IncreasedLife", %{blockers: %{life: _} = blocked}) when not is_map_key(blocked, :shield) do
    ~w(LocalEnergyShield EnergyShield)
  end

  defp priorities(stat, %{totals: totals})
       when stat in ~w(BaseSpirit LocalIncreasedSpiritPercent) and
              (is_map_key(totals, :no_spirit) or is_map_key(totals, :no_item_spirit)),
       do: []

  defp priorities("SpellCriticalStrikeChance", %{spell_crit: false}), do: ~w(IncreasedMana ManaRegeneration)

  defp priorities(stat, report) do
    if Map.has_key?(report.blockers, @priority_effects[stat]), do: [], else: [stat]
  end

  @core %{
    "helmet" => "Helmet",
    "body" => "Body Armour",
    "gloves" => "Gloves",
    "boots" => "Boots",
    "ring1" => "Ring",
    "ring2" => "Ring",
    "belt" => "Belt",
    "amulet" => "Amulet"
  }

  defp guide(ctx, slots, setup) do
    generic = Map.new(@core, fn {slot, type} -> {slot, "type:" <> type} end)

    attacks =
      for row <- setup.skills,
          [part | _] <- [ctx.gems[row["id"]]["parts"]],
          "Attack" in part["types"],
          do: part["types"]

    shield = match?([_ | _], attacks) and Enum.all?(attacks, &("ShieldSkill" in &1 and "NonWeaponAttack" in &1))
    setup = Map.put(setup, :shield_attack, shield)

    for {slot, id} <- Map.merge(generic, slots), entry = ctx.picker.items[id], into: %{} do
      target =
        if String.starts_with?(id, "unique:") do
          unique = %{"item" => id, "importance" => "essential"}
          interim = "type:" <> entry.class

          dependent =
            if slot == "gloves" do
              {:ok, gloves} = Equipment.describe(ctx.gear, id)
              :giants_blood in gloves.flags
            end

          if !dependent && ctx.picker.items[interim] && slot in ctx.picker.items[interim].slots do
            Map.put(unique, "interim", ordinary(ctx, setup, slot, interim))
          else
            unique
          end
        else
          ordinary(ctx, setup, slot, id)
        end

      {slot, target}
    end
  end

  defp ordinary(ctx, setup, slot, id) do
    entry = ctx.picker.items[id]

    key =
      if is_map_key(setup.effects, :only_fire) and entry.class not in ["Wand", "Sceptre"] do
        :only_fire
      else
        setup.direction.mechanic || setup.direction[:sequence]
      end

    preferences = Enum.uniq(source_stats(slot, setup.sources) ++ preferred_stats(ctx, setup, slot, entry.class, key))
    stats = preferences |> Enum.filter(&Map.has_key?(entry.stats, &1)) |> Enum.take(4)
    %{"item" => id, "stats" => stats}
  end

  # Shield Wave and its trigger scale with the shield's Armour.
  # Local weapon damage does not contribute to these attacks.
  defp preferred_stats(_, %{shield_attack: true}, "main1", _, _) do
    ~w(GlobalIncreaseMeleeSkillGemLevel WarcriesExertAnAdditionalAttack Strength LocalAttributeRequirements)
  end

  defp preferred_stats(_, %{shield_attack: true}, "off1", _, _) do
    ~w(LocalPhysicalDamageReductionRating LocalPhysicalDamageReductionRatingPercent
       LocalBaseArmourAndEvasionRating LocalArmourAndEvasion LocalBaseArmourAndEnergyShield
       LocalArmourAndEnergyShield IncreasedLife ColdResistance FireResistance LightningResistance)
  end

  defp preferred_stats(_, %{direction: %{armament: _}}, "main1", _, _) do
    ~w(LocalPhysicalDamage LocalPhysicalDamagePercent LocalLightningDamage LocalColdDamage)
  end

  defp preferred_stats(ctx, setup, "main1", type, key) do
    players = for row <- setup.skills, do: ctx.gems[row["id"]]["tags"]
    # The direction puts the main skill first. A setup skill such as
    # Pounce, or a companion alongside an attack, must not take its place.
    lead = List.first(players, [])
    summons = "Minion" in lead or "Companion" in lead
    caster = "Spell" in lead and not Enum.any?(players, &("Attack" in &1))

    cond do
      type == "TrapTool" ->
        ~w(GlobalIncreaseTrapSkillGemLevelWeapon TrapCooldownRecoveryWeapon TrapGlobalLimit LocalPhysicalDamage)

      type in ~w(Wand Staff) and not summons ->
        casting = type <> "MoreSpellDamage"
        generic = ~w(GlobalIncreaseSpellSkillGemLevelWeapon IncreasedCastSpeed)

        if match?({topic, _} when topic in [:dark_effigy, :essence_drain], key) do
          [casting | generic] ++ ~w(IncreasedMana ManaRegeneration)
        else
          [casting | generic] ++ ~w(SpellCriticalStrikeChance IncreasedMana)
        end

      summons and type == "Sceptre" ->
        stats("main1", type, key)

      summons and type in ~w(Staff Wand) ->
        ~w(GlobalIncreaseMinionSpellSkillGemLevelWeapon IncreasedMana Intelligence ManaRegeneration LocalAttributeRequirements)

      caster ->
        ~w(LocalIncreasedSpiritPercent Intelligence IncreasedMana ManaRegeneration LocalAttributeRequirements)

      true ->
        stats("main1", type, key)
    end
  end

  defp preferred_stats(ctx, setup, "off1", "Quiver", key) do
    tags =
      case setup.skills do
        [lead | _] -> ctx.gems[lead["id"]]["tags"]
        [] -> []
      end

    element =
      cond do
        key == :only_fire -> ["FireDamage"]
        "Lightning" in tags -> ["LightningDamage"]
        "Cold" in tags -> ["ColdDamage"]
        "Fire" in tags -> ["FireDamage"]
        true -> []
      end

    element ++ ~w(PhysicalDamage IncreasedAttackSpeed DamageWithBowSkills Dexterity)
  end

  defp preferred_stats(_, _, slot, type, key), do: stats(slot, type, key)

  # With The Three Dragons the usual physical conversion no longer
  # supplies the ailment. Ask for the missing element on the weapon.
  defp source_stats("main1", ["fire" | _]), do: ["LocalFireDamage"]
  defp source_stats("main1", ["lightning" | _]), do: ["LocalLightningDamage"]
  defp source_stats(_, _), do: []

  defp stats(_, "Sceptre", _),
    do:
      ~w(LocalIncreasedSpiritPercent AlliesInPresenceAllDamage GlobalIncreaseMinionSpellSkillGemLevelWeapon MinionLife)

  defp stats(_, "Wand", _),
    do: ~w(WandMoreSpellDamage GlobalIncreaseSpellSkillGemLevelWeapon IncreasedCastSpeed SpellCriticalStrikeChance)

  defp stats("main1", _, :all_hits),
    do: ~w(LocalFireDamage LocalLightningDamage LocalColdDamage LocalIncreasedAttackSpeed)

  defp stats("main1", _, :only_fire),
    do: ~w(LocalFireDamage LocalPhysicalDamage LocalIncreasedAttackSpeed IncreasedWeaponElementalDamagePercent)

  defp stats("main1", "Spear", {:twister, :fire}),
    do:
      ~w(LocalPhysicalDamage LocalPhysicalDamagePercent LocalIncreasedAttackSpeed IncreasedWeaponElementalDamagePercent)

  defp stats("main1", "Crossbow", {:fragmentation, :shatter}),
    do: ~w(LocalColdDamage LocalPhysicalDamage IncreasedWeaponElementalDamagePercent LocalIncreasedAttackSpeed)

  defp stats("main1", _, {topic, _}) when topic in [:lightning_arrow, :falling_thunder, :charged_slash],
    do: ~w(LocalLightningDamage LocalPhysicalDamage LocalIncreasedAttackSpeed IncreasedWeaponElementalDamagePercent)

  defp stats("main1", "Talisman", {:volcano, :magma}),
    do: ~w(LocalFireDamage LocalPhysicalDamage LocalIncreasedAttackSpeed IncreasedWeaponElementalDamagePercent)

  defp stats("main1", "Spear", key) when key in [:two, :three],
    do: ~w(LocalLightningDamage LocalPhysicalDamage LocalIncreasedAttackSpeed IncreasedWeaponElementalDamagePercent)

  defp stats("main1", "Dagger", key) when key in [:stack, :necrotic],
    do: ~w(LocalPhysicalDamage LocalPhysicalDamagePercent LocalIncreasedAttackSpeed DamagingAilmentEffect)

  defp stats("main1", _, _),
    do: ~w(LocalPhysicalDamage LocalPhysicalDamagePercent LocalIncreasedAttackSpeed)

  defp stats("boots", _, _), do: ~w(MovementVelocity IncreasedLife LightningResistance ColdResistance)
  defp stats("body", _, _), do: ~w(IncreasedLife BaseSpirit FireResistance ChaosResistance)
  defp stats("amulet", _, _), do: ~w(BaseSpirit IncreasedLife Dexterity Intelligence)
  defp stats("ring1", _, :all_hits), do: ~w(FireDamage ColdDamage LightningDamage IncreasedLife)
  defp stats("ring1", _, _), do: ~w(IncreasedLife FireResistance LightningResistance)
  defp stats("ring2", _, _), do: ~w(IncreasedLife ColdResistance ChaosResistance)
  defp stats(_, _, _), do: ~w(IncreasedLife ColdResistance FireResistance LightningResistance)
end
