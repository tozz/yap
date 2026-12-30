defmodule Yap.Calculations.MechanicsKnowledgeTest do
  use Yap.DataCase, async: true

  alias Yap.{Gear, Gems, Trees}
  alias Yap.Calculations.{Passives, Report, Rules}
  alias Yap.Calculations.Mechanics.{Catalogue, Conversion, Coverage, Facts, Knowledge, Support, Uses, Values}

  defp pin(version \\ "1.0.1"), do: Enum.find(Catalogue.pins(), &(&1.version == version))

  defp inputs do
    pin = pin()
    {:ok, tree} = Trees.fetch(pin.tree)
    {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
    {:ok, gear} = Gear.fetch(pin.gear)
    {pin, tree, gems, gear, Gems.Scaling.snapshot(pin.gems)}
  end

  defp effect(knowledge, source, category, rank \\ 1) do
    assert match = Enum.find(Knowledge.effects(knowledge, source, rank), &(&1.category == category))
    match
  end

  test "an effect's uses are independent on both exports and do not grant an item or event" do
    for version <- ~w(1.0.0c 1.0.1) do
      pin = pin(version)
      %{knowledge: knowledge, records: rows} = Catalogue.load(pin)
      assert knowledge.revision == {pin.tree, pin.gems, pin.gear}
      assert knowledge.patch == pin.patch
      assert knowledge.changed == []

      for {id, row} <- rows do
        facts = Knowledge.effects(knowledge, id)
        assert Enum.all?(facts, &match?(%Facts{source: ^id}, &1))

        for f <- facts do
          assert Enum.all?(Map.keys(f.modifies), &is_atom/1), inspect(id)
        end

        assert row.capabilities == Knowledge.capabilities(facts)

        case row.status do
          :recognized -> assert row.capabilities == [:recognize], inspect(id)
          :numeric -> assert :calculate in row.capabilities, inspect(id)
          _ -> :ok
        end

        assert facts == [] == row.status in [:missing, :unmapped], inspect(id)
      end

      # A sort-of-similar effect ID or an internal provider cannot become
      # a player gem. Only usable event sources enter the dependency graph.
      for fact <- Knowledge.interactions(knowledge) do
        assert fact.category == :interaction
        refute elem(fact.source, 0) in [:override, :internal]
      end

      grant = effect(knowledge, {:ascendancy, "11641"}, :grant)
      assert grant.effect == "VirtuousBarrierPlayer"
      assert grant.capabilities == [:recognize]
      assert :allocated_notable in grant.conditions
      assert effect(knowledge, {:internal, grant.origin}, :grant).effect == grant.effect

      link = effect(knowledge, {:unique, "unique:510"}, :interaction)
      assert link.capabilities == Uses.all()
      assert link.owner == :linked_ally
      assert link.conditions == [:maintain_link]
      assert link.costs.mana_per_minute == 174
      refute :recommend in rows[{:internal, link.origin}].capabilities
      assert effect(knowledge, {:skill, "SkillGemWhirlingAssault"}, :squire_attack).owner == :squire

      assert effect(knowledge, {:passive, "58651"}, :modifier).owner == :minion
      assert effect(knowledge, {:passive, "44309"}, :modifier).owner == :companion
      assert effect(knowledge, {:passive, "6544"}, :modifier).damage.gain == %{from: :physical, to: :fire, percent: 12}
    end
  end

  test "a rank projection separates the host, trigger, cooldown, duration, reservation and ongoing costs" do
    knowledge = Catalogue.load(pin()).knowledge
    curse = {:skill, "SkillGemDespair"}
    early = effect(knowledge, curse, :interaction)
    later = effect(knowledge, curse, :interaction, 19)
    assert early.timing == %{base_delay_ms: 1500, duration_ms: 8000}
    assert early.costs.mana == 41
    assert later.timing.duration_ms == 9000
    assert later.costs.mana == 169
    refute Map.has_key?(effect(knowledge, curse, :interaction, 999).costs, :mana)

    socket = {:support, "SupportGemImpendingDoomTwo"}
    primary = effect(knowledge, socket, :interaction)
    trigger = effect(knowledge, socket, :trigger, 19)
    assert primary.effect == "SupportImpendingDoomTwoPlayer"
    assert primary.requires == [:self_cast_curse]
    refute primary.damage[:ranges]
    assert trigger.triggers == [:curse_removed]
    assert trigger.timing.delay_ms == 400
    assert trigger.effect == "DoomBlastPlayerTwo"
    assert trigger.damage.ranges.chaos == {283, 526}
    assert effect(knowledge, socket, :trigger, 1).damage.ranges.chaos == {10, 18}
    assert is_nil(effect(knowledge, socket, :trigger, 999).damage[:ranges])
    refute :calculate in trigger.capabilities

    assert effect(knowledge, {:skill, "SkillGemGrimBargain"}, :interaction).costs.spirit_reserved == 60
    assert effect(knowledge, {:skill, "SkillGemShroud"}, :interaction).timing.cooldown_ms == 9000
    eclipse = effect(knowledge, {:skill, "SkillGemEclipse"}, :interaction, 19)
    assert eclipse.modifies.darkness_drain_per_minute == 444
    assert eclipse.timing.drain_delay_ms == 3000
    assert eclipse.costs == %{glory_required: 100, mana: 107}
    burst = effect(knowledge, {:skill, "SkillGemArc"}, :payment)
    assert burst.capabilities == [:recognize, :calculate, :combat]
    assert burst.damage == %{}
    assert burst.costs.mana > 0
    archmage = {:skill, "SkillGemArchmage"}
    assert effect(knowledge, archmage, :payment, 19).modifies == %{mana_cost_permyriad: 620}
    assert effect(knowledge, archmage, :interaction, 19).capabilities == [:recognize]
    refute :calculate in effect(knowledge, {:skill, "SkillGemArc"}, :interaction).capabilities
  end

  test "a repeated identifier needs its own meaning, scope and corroborating statement" do
    {pin, tree, gems, gear, scaling} = inputs()
    loaded = Catalogue.scan(pin, tree, gems, gear, scaling)
    burn = {:passive, "21409"}
    effect = effect(loaded.knowledge, burn, :observation)
    assert effect.subject == :flammability_magnitude
    assert effect.modifies == %{flammability_magnitude: 20}
    assert effect.capabilities == [:recognize]
    assert effect(loaded.knowledge, {:passive, "10474"}, :observation).conditions == [:attacks]
    assert effect(loaded.knowledge, {:passive, "11066"}, :observation).modifies == %{slow_potency: -8}
    assert effect(loaded.knowledge, {:passive, "14739"}, :combat_stat).subject == :es_recharge_start
    assert :combat in loaded.records[{:passive, "32764"}].capabilities

    # A description is never used to invent a bonus or a goal weight.
    entry = Map.put(Passives.effect("21409", tree.nodes["21409"], gear), :choice, nil)
    assert Rules.contributions(entry, %{gear: gear}) == %{}
    changed = put_in(tree.nodes["21409"]["stats"], ["20% increased chance to Ignite"])
    edited = Catalogue.scan(pin, changed, gems, gear, scaling)
    assert edited.records[burn].status == :drift
    assert Knowledge.effects(edited.knowledge, burn) == []
    assert Enum.any?(Coverage.compare(edited, loaded).regressions, &(&1.key == "21409"))
  end

  test "travel nodes have one pending choice until a selected allocation supplies the value" do
    {pin, tree, gems, gear, scaling} = inputs()
    loaded = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert Enum.count(loaded.records, fn {_, row} -> row.kind == :passive and row.status == :choice end) == 305

    for key <- ["3251", "10100"] do
      assert [choice] = Knowledge.effects(loaded.knowledge, {:passive, key})
      assert choice.category == :choice
      assert choice.modifies == %{one_of: [:str, :dex, :int], amount: 5}
      entry = Passives.effect(key, tree.nodes[key], gear)
      assert Rules.contributions(Map.put(entry, :choice, nil), %{gear: gear}) == %{}
      {picked, []} = Passives.resolve(tree, gear, tree.classes["Shadow"], nil, %{key => "int"})
      assert Rules.contributions(picked[key], %{gear: gear}) == %{int: 5}
    end

    attr = effect(loaded.knowledge, {:override, "Druid/12462"}, :modifier)
    assert attr.source == {:override, "Druid/12462"}
    refute attr in Knowledge.effects(loaded.knowledge, {:passive, "12462"})
  end

  test "support fields share the verified attack and resource readers without pricing unknown side effects" do
    {pin, tree, gems, gear, scaling} = inputs()
    snapshot = Catalogue.scan(pin, tree, gems, gear, scaling)

    links =
      for key <- ~w(SupportGemInspirationTwo SupportGemLifetap) do
        [main] = scaling[gems[key]["id"]]["effects"]
        assert Support.socket(key, gems[key], scaling)
        assert :combat in effect(snapshot.knowledge, {:support, key}, :support).capabilities
        refute Report.verified_support(main)
        main
      end

    assert Support.payment(links) == %{factor: 0.6, transfer: 100, mana_efficiency: 0}

    lifetap = List.last(links)
    changed = put_in(lifetap, ["support_gem", "excluded_types"], [])
    assert {:error, _} = Support.payment([changed])
    renamed = lifetap |> Map.put("id", "Renamed") |> put_in(["stat_sets", Access.at(0), "id"], "Renamed")
    assert {:error, _} = Support.payment([renamed])
    assert {:error, _} = Yap.Calculations.Interactions.Resources.attack_cost(%{}, %{links: [renamed]}, 100)

    acute = Knowledge.effects(snapshot.knowledge, {:support, "SupportGemSwiftAfflictionThree"})
    assert Enum.any?(acute, &(:duration_below_one_second in &1.conditions and &1.capabilities == [:recognize]))

    controlled = Knowledge.effects(snapshot.knowledge, {:support, "SupportGemControlledDestruction"})
    assert Enum.any?(controlled, &(&1.prevents == [:critical_hit] and :combat in &1.capabilities))
    assert Enum.any?(controlled, &(&1.subject == :spell_damage_percent and &1.capabilities == [:recognize]))

    key = "SupportGemBrutalityTwo"
    id = gems[key]["id"]
    [main] = scaling[id]["effects"]
    assert %{extra_physical: 30, elemental: -50} = model = Report.verified_support(main)
    assert Support.socket(key, gems[key], scaling) == model
    assert snapshot.records[{:support, key}].status == :reviewed
    changed = put_in(main, ["support_gem", "allowed_types"], ["Attack"])
    refute Report.verified_support(changed)

    bad = put_in(scaling, [id, "effects"], [changed])
    edited = Catalogue.scan(pin, tree, gems, gear, bad)
    assert edited.records[{:support, key}].status == :drift
    assert Knowledge.effects(edited.knowledge, {:support, key}) == []
    refute Support.socket(key, Map.put(gems[key], "allowed", ["Attack"]), bad)
  end

  test "the exact primary damage conversion does not transfer to another part or create an attack plan" do
    {pin, tree, gems, gear, scaling} = inputs()
    knowledge = Catalogue.scan(pin, tree, gems, gear, scaling).knowledge
    key = "SkillGemLunarAssault"
    observed = effect(knowledge, {:skill, key}, :conversion)
    assert observed.damage.conversion == %{from: :physical, to: :cold, percent: 80, scope: :primary_hit}
    assert observed.capabilities == [:recognize]
    assert :calculate in effect(knowledge, {:skill, "SkillGemLightningArrow"}, :conversion).capabilities
    assert :combat in effect(knowledge, {:skill, "SkillGemIceShot"}, :conversion).capabilities
    assert Enum.count(knowledge.effects, fn {_, fields} -> Enum.any?(fields, &(&1.category == :conversion)) end) == 38

    [main | _] = scaling[gems[key]["id"]]["effects"]
    blank = Map.put(main, "stat_sets", [])
    refute Conversion.primary(blank)
    refute Conversion.socket(key, gems[key], [blank, main])
    changed = update_in(main, ["active_skill", "types"], &["Triggered" | &1])
    refute Conversion.primary(changed)
    bad = update_in(main, ["stat_sets"], &(&1 ++ &1))
    refute Conversion.primary(bad)
  end

  test "fixed or ranked stat readings reject the wrong part, duplicate keys and missing ranks" do
    id = "part"
    stat = %{"id" => "x", "type" => "additional"}
    set = %{"id" => id, "static" => %{"stats" => [stat]}, "per_level" => %{"2" => %{"stats" => [%{"value" => 13}]}}}
    main = %{"id" => id, "stat_sets" => [%{set | "id" => "unrelated"}, set]}
    assert Values.value(main, "x", 2) == 13
    refute Values.value(main, "x", 1)
    refute Values.value(main, "x")
    refute Values.value(%{main | "stat_sets" => [set, set]}, "x", 2)
    duplicate = put_in(set, ["static", "stats"], [stat, stat])
    refute Values.value(%{main | "stat_sets" => [duplicate]}, "x", 2)
    conflicting = put_in(set, ["static", "stats"], [Map.put(stat, "value", 12)])
    refute Values.value(%{main | "stat_sets" => [conflicting]}, "x", 2)

    constant = %{"id" => "x", "type" => "constant", "value" => 77}

    for fields <- [[constant, stat], [stat, constant], [constant, constant]] do
      ambiguous = put_in(set, ["static", "stats"], fields)
      assert Values.constants(%{main | "stat_sets" => [ambiguous]}) == %{}
    end
  end

  test "a measured partial Ascendancy stat does not recommend buying the whole node" do
    %{knowledge: knowledge} = Catalogue.load(pin())

    for key <- ~w(21519 37769 45228 49122) do
      partial = effect(knowledge, {:ascendancy, key}, :modifier)
      assert partial.capabilities == [:recognize, :calculate]
    end

    # Lethal Venom can still be recommended by the mechanic it enables.
    key = {:ascendancy, "22050"}
    assert :recommend in effect(knowledge, key, :interaction).capabilities
    refute :recommend in effect(knowledge, key, :modifier).capabilities
    assert :recommend in effect(knowledge, {:ascendancy, "10072"}, :modifier).capabilities
  end

  test "a global item conversion and a primary-hit conversion describe different stages" do
    knowledge = Catalogue.load(pin()).knowledge
    hit = effect(knowledge, {:skill, "SkillGemLightningArrow"}, :conversion)
    ring = effect(knowledge, {:unique, "unique:168"}, :modifier)
    assert hit.damage.conversion == %{scope: :primary_hit, from: :physical, to: :lightning, percent: 80}
    assert ring.damage.conversion == %{scope: :global_hit, from: [:lightning], to: :cold, percent: 100}
    assert ring.operation == :convert
    assert :equipped in ring.conditions
  end

  test "a grant must have the right primary and unique secondary effects on its own provider" do
    {pin, tree, gems, gear, scaling} = inputs()

    test = [
      {"unique:510", "Metadata/Items/Gem/SkillGemHolyflameLink"},
      {"unique:38", "Metadata/Items/Gem/SkillGemShadowIllusion"},
      {"unique:306", "Metadata/Items/Gems/SkillGemSirensScales"}
    ]

    [other | _] = scaling["Metadata/Items/Gem/SkillGemAscendancyLifeRemnants"]["effects"]

    for change <- [fn parts -> [other | parts] end, fn parts -> parts ++ [List.last(parts)] end] do
      changed = Enum.reduce(test, scaling, fn {_, key}, data -> update_in(data, [key, "effects"], change) end)
      checked = Catalogue.scan(pin, tree, gems, gear, changed)

      for {item, key} <- test do
        assert checked.records[{:unique, item}].status == :drift
        assert Knowledge.effects(checked.knowledge, {:unique, item}) == []
        assert Knowledge.effects(checked.knowledge, {:internal, key}) == []
      end
    end
  end

  test "encounter caps are percentages and unavailable sockets cannot earn planning or combat credit" do
    for version <- ~w(1.0.0c 1.0.1) do
      pin = pin(version)
      {:ok, tree} = Trees.fetch(pin.tree)
      snapshot = Catalogue.load(pin)
      limits = Knowledge.effects(snapshot.knowledge, {:ascendancy, "32637"})

      for stat <- [:physical_reduction_cap, :evade_cap] do
        assert Enum.any?(limits, &(&1.operation == :set and &1.modifies[stat] == 50))
      end

      for {{kind, key}, row} <- snapshot.records, kind in [:ascendancy, :passive] do
        pool = tree.nodes[key]["ascendancyId"]

        unless Yap.Builds.Allocation.eligible?(tree, key, pool, :shared) do
          refute :recommend in row.capabilities, inspect({version, key})

          unless Yap.Builds.Allocation.eligible?(tree, key, pool, :set) do
            refute :combat in row.capabilities, inspect({version, key})
          end
        end
      end
    end
  end

  test "partial stat groups and mismatched public Spirit cannot keep their calculation claims" do
    {pin, tree, gems, gear, scaling} = inputs()

    changed =
      gear
      |> update_in(["passives", "32976", "stats"], &Map.delete(&1, "maximum_life_+%_if_10_red_supports_socketed"))
      |> put_in(["passives", "39210", "stats", "gain_X_valour_per_10_glory_consumed"], 5)
      |> put_in(["passives", "32637", "stats", "double_armour_effect"], 2)
      |> put_in(["passives", "47759", "stats", "keystone_hex_master"], 2)

    edited = put_in(gems, ["SkillGemGrimBargain", "spirit"], 1)
    result = Catalogue.scan(pin, tree, edited, changed, scaling)

    for id <- [
          {:passive, "32976"},
          {:ascendancy, "39210"},
          {:skill, "SkillGemGrimBargain"},
          {:ascendancy, "32637"},
          {:passive, "47759"}
        ] do
      assert result.records[id].status == :drift
      assert Knowledge.effects(result.knowledge, id) == []
    end

    provider = effect(result.knowledge, {:ascendancy, "52006"}, :grant, 19)
    refute Map.has_key?(provider.modifies, :base_attributes)

    assert %{owner: :squire, modifies: %{base_attributes: 114}} =
             effect(result.knowledge, {:ascendancy, "52006"}, :interaction, 19)
  end

  test "a damaged rank only withdraws its own providers, including independent spell casts" do
    {pin, tree, gems, gear, scaling} = inputs()
    arc = gems["SkillGemArc"]["id"]
    eclipse = gems["SkillGemEclipse"]["id"]
    squire = "Metadata/Items/Gems/SkillGemAscendancySquireCompanion"
    link = "Metadata/Items/Gem/SkillGemHolyflameLink"
    first = ["effects", Access.at(0)]
    set = first ++ ["stat_sets", Access.at(0)]
    ranks = set ++ ["per_level"]

    missing =
      scaling
      |> update_in([eclipse | set] ++ ["static", "stats"], fn stats ->
        for stat <- stats do
          if stat["id"] == "eclipse_base_darkness_drain_per_minute", do: Map.put(stat, "id", "changed"), else: stat
        end
      end)
      |> update_in([squire | ranks], &Map.delete(&1, "19"))
      |> update_in([link | ranks], &Map.delete(&1, "2"))

    for {path, bad} <- [
          {first ++ ["per_level", "2", "costs"], [10]},
          {ranks ++ ["2", "stats"], [10, 20]},
          {first ++ ["per_level", "19", "costs"], %{}},
          {first ++ ["active_skill", "types"], 1}
        ] do
      malformed = put_in(missing, [arc | path], bad)
      checked = Catalogue.scan(pin, tree, gems, gear, malformed)

      for id <- [{:skill, "SkillGemEclipse"}, {:skill, "SkillGemArc"}, {:ascendancy, "52006"}, {:unique, "unique:510"}] do
        assert checked.records[id].status == :drift
        assert Knowledge.effects(checked.knowledge, id) == []
      end

      assert effect(checked.knowledge, {:skill, "SkillGemDespair"}, :interaction).costs.mana == 41
    end
  end

  test "an item can convert, forbid, or enable a hit on just one weapon" do
    knowledge = Catalogue.load(pin()).knowledge
    ghost = effect(knowledge, {:unique, "unique:18"}, :modifier)
    assert ghost.operation == :convert
    assert ghost.subject == :life
    assert ghost.modifies == %{life_to_shield: 35}
    assert Rules.item(%{type: "Body Armour", flags: [:ghostwrithe], values: %{}, slot: "body"}, %{}) == ghost.modifies

    restriction = effect(knowledge, {:unique, "unique:337"}, :modifier)
    assert restriction.operation == :prevent
    assert restriction.prevents == [:projectile_attacks]
    pin = effect(knowledge, {:unique, "unique:338"}, :modifier)
    assert pin.operation == :allow_all and pin.subject == :pin_buildup
    assert :this_weapon in pin.conditions
  end

  test "verified skill sequences and measured attack choices confer socket recommendations on both pins" do
    alias Yap.Calculations.Synergies.{Recipes, Sequence}

    for version <- ~w(1.0.0c 1.0.1) do
      knowledge = Catalogue.load(pin(version)).knowledge

      keys =
        for {topic, _, _} <- Recipes.topics(),
            {scenario, _} <- Recipes.scenarios(),
            recipe <- Recipes.list(topic, scenario),
            key <- Sequence.keys(recipe),
            uniq: true,
            do: key

      for key <-
            keys ++
              Support.combat_links("SkillGemViperStrike") ++ ~w(SkillGemLightningSpear SupportGemLightningInfusion) do
        type = if String.starts_with?(key, "Support"), do: :support, else: :skill

        assert Enum.any?(
                 Knowledge.effects(knowledge, {type, key}),
                 &(&1.category == :socket and :recommend in &1.capabilities)
               ),
               key
      end

      refute :recommend in effect(knowledge, {:support, "SupportGemSwiftAffliction"}, :support).capabilities
    end
  end

  test "encounter evidence separates a hit, a banner placement and an allocated grant on each export" do
    for version <- ~w(1.0.0c 1.0.1) do
      knowledge = Catalogue.load(pin(version)).knowledge

      for name <- ~w(DefianceBanner DreadBanner WarBanner) do
        banner = effect(knowledge, {:skill, "SkillGem" <> name}, :encounter)
        assert banner.costs == %{glory_required: 100, spirit_reserved: 30}
        assert banner.timing == %{duration_ms: 10_000}
        assert banner.triggers == [:eligible_attack_hit]
        assert banner.capabilities == [:recognize, :calculate, :combat]
      end

      for {id, subject} <- [
            {"11312", :stealth},
            {"19530", :life_recovery},
            {"39210", :honourbound},
            {"7040", :first_charge}
          ] do
        grant = effect(knowledge, {:ascendancy, id}, :encounter)
        assert grant.subject == subject
        assert :allocated_notable in grant.conditions
        assert :combat in grant.capabilities
        assert :active_provider in effect(knowledge, {:internal, grant.origin}, :encounter).conditions
      end

      knives = effect(knowledge, {:skill, "SkillGemEtherealKnives"}, :encounter, 20)
      assert knives.modifies.attack_damage_percent == 79
      assert :measured_weapon in knives.conditions
      refute :recommend in knives.capabilities
    end
  end

  test "support rank, timing and encounter effects do not promise a full recommendation" do
    for version <- ~w(1.0.0c 1.0.1) do
      knowledge = Catalogue.load(pin(version)).knowledge

      impatience = Knowledge.effects(knowledge, {:support, "SupportGemAtzirisImpatience"})
      assert Enum.any?(impatience, &(&1.subject == :recovery and :combat in &1.capabilities))

      assert Enum.any?(
               impatience,
               &match?(%{subject: :pool_loss, modifies: %{maximum_mana_percent: 25}, capabilities: [:recognize]}, &1)
             )

      for {key, stat} <- [
            {"SecondWind", :double_uses},
            {"PersistenceTwo", :longer},
            {"IntenseAgony", :agony_duration},
            {"BrutusBrain", :minion_immunity},
            {"BrutusBrain", :harmless_minions},
            {"PlannedFuse", :detonator_only},
            {"CombatReload", :manual_reload},
            {"CombatReload", :dodge_reload},
            {"RitualisticCurse", :ritual_delay},
            {"AdditionalRemnantTwo", :extra_remnant},
            {"Interlude", :remnant_effect},
            {"UhtredsExodus", :solo_rank},
            {"Hourglass", :cooldown}
          ] do
        list = Knowledge.effects(knowledge, {:support, "SupportGem" <> key})
        assert f = Enum.find(list, &(&1.category == :support_stat and &1.subject == stat))
        assert :linked_skill in f.conditions
        assert f.capabilities == [:recognize, :calculate, :combat]
        if key == "BrutusBrain", do: assert(f.owner == :minion)

        if stat == :cooldown do
          assert f.timing == %{cooldown_ms: 10_000, stored_uses: 1}
        else
          assert is_integer(f.modifies[stat])
        end
      end
    end
  end

  test "changed rank, grant or secondary banner do not keep the corresponding combat check" do
    {pin, tree, gems, gear, scaling} = inputs()
    banner = gems["SkillGemWarBanner"]["id"]
    knives = gems["SkillGemEtherealKnives"]["id"]
    prey = "Metadata/Items/Gems/SkillGemAscendancyBloodstalker"

    broken =
      scaling
      |> update_in([banner, "effects"], &Enum.take(&1, 1))
      |> update_in([prey, "effects"], &Enum.reverse/1)
      |> update_in(
        [knives, "effects", Access.at(0), "stat_sets", Access.at(0), "per_level", "20"],
        &Map.delete(&1, "damage_multiplier")
      )

    snapshot = Catalogue.scan(pin, tree, gems, gear, broken)

    for id <- [{:skill, "SkillGemWarBanner"}, {:skill, "SkillGemEtherealKnives"}, {:ascendancy, "19530"}] do
      assert snapshot.records[id].status == :drift
      assert Knowledge.effects(snapshot.knowledge, id) == []
    end

    assert :combat in effect(snapshot.knowledge, {:skill, "SkillGemDefianceBanner"}, :encounter).capabilities
  end

  test "a change of socket count or tier only selects supports with published evidence" do
    alias Yap.Calculations.Mechanics.{Starters, SupportSets}

    for version <- ~w(1.0.0c 1.0.1) do
      release = pin(version)
      {:ok, tree} = Trees.fetch(release.tree)
      {:ok, %{"gems" => gems}} = Gems.snapshot(release.gems)
      ctx = %{tree: tree, gems: gems, draft: %{gem_revision: release.gems}}
      catalogue = Catalogue.load(release)
      hosts = Starters.skills(gems, Gems.Scaling.snapshot(release.gems))

      Gems.Scaling.with_cache(fn ->
        for {key, skill} <- hosts,
            skill.reason == :lead or skill.utility != nil,
            count <- 1..5,
            opts <- [%{tier: count, trade: false}, %{tier: 5, trade: true, boss: true}] do
          row = %{"id" => key, "set" => "all", "supports" => []}
          assert {:ok, [result]} = SupportSets.fit(ctx, [row], Map.put(opts, :limit, count))
          assert length(result["supports"]) <= count

          for link <- result["supports"] do
            assert gems[link]["level"] <= opts.tier
            assert opts.trade or not gems[link]["lineage"]
            assert :recommend in catalogue.records[{:support, link}].capabilities, inspect({version, key, link})
          end
        end
      end)
    end
  end

  test "automatic starter and support roles reflect valid picks, including conditional links on both versions" do
    alias Yap.Calculations.Mechanics.{Starters, SupportSets}

    for version <- ~w(1.0.0c 1.0.1) do
      release = pin(version)
      knowledge = Catalogue.load(release).knowledge
      {:ok, %{"gems" => gems}} = Yap.Gems.snapshot(release.gems)
      leads = Starters.skills(gems, Yap.Gems.Scaling.snapshot(release.gems))
      assert map_size(leads) == Enum.count(gems, fn {_, gem} -> gem["kind"] != "support" end)

      for {key, %{reason: :lead}} <- leads do
        assert Enum.any?(
                 Knowledge.effects(knowledge, {:skill, key}),
                 &(&1.category == :socket and &1.subject == :starter and &1.capabilities == [:recognize, :recommend])
               ),
               key
      end

      for key <- ~w(SkillGemSpark SkillGemBonestorm SkillGemBoneCage SkillGemSkeletalSniper) do
        assert :recommend in Knowledge.capabilities(Knowledge.effects(knowledge, {:skill, key}))
      end

      {:ok, tree} = Trees.fetch(release.tree)
      ctx = %{tree: tree, gems: gems, draft: %{gem_revision: release.gems}}
      row = %{"id" => "SkillGemFlickerStrike", "set" => "all", "supports" => []}
      assert {:ok, [host]} = SupportSets.fit(ctx, [row], %{effects: %{weapon_damage: ["chaos"]}})
      assert "SupportGemAncestralCallTwo" in host["supports"]

      for key <- host["supports"] do
        assert :recommend in Knowledge.capabilities(Knowledge.effects(knowledge, {:support, key})), key
      end

      pact = effect(knowledge, {:support, "SupportGemMinionPact"}, :socket)
      assert pact.subject == :automatic_link
      assert :minion_present in pact.conditions
      assert pact.capabilities == [:recognize, :recommend]
    end

    {pin, tree, gems, gear, scaling} = inputs()
    # Unearth still lists Minion Pact, but the action creating the
    # minions cannot supply its own sacrifice.
    edited = put_in(gems, ["SkillGemBonestorm", "recommended"], [])
    current = Catalogue.scan(pin, tree, edited, gear, scaling)
    refute :recommend in current.records[{:support, "SupportGemMinionPact"}].capabilities
  end

  test "an active skill cannot supply an unrelated grant by appearing under another ID or as a secondary" do
    {_, _, _, _, scaling} = inputs()
    prey = "Metadata/Items/Gems/SkillGemAscendancyBloodstalker"
    shadow = "Metadata/Items/Gems/SkillGemAscendancyIntoTheShadows"
    assert Knowledge.grant(prey, scaling[prey]).effect == "BloodstalkerPlayer"
    refute Knowledge.grant(prey, scaling[shadow])
    refute Knowledge.grant("Metadata/Items/Gem/SkillGemUnrelated", scaling[prey])
    copied = update_in(scaling[shadow]["effects"], &(&1 ++ scaling[prey]["effects"]))
    refute Knowledge.grant(shadow, copied[shadow])
  end

  test "options belong to a real parent, and Wisdom prices alternatives only when chosen" do
    for v <- ~w(1.0.0c 1.0.1) do
      pin = pin(v)
      {:ok, tree} = Trees.fetch(pin.tree)
      {:ok, gear} = Gear.fetch(pin.gear)
      knowledge = Catalogue.load(pin).knowledge
      choices = effect(knowledge, {:ascendancy, "34566"}, :choice)
      assert Enum.sort(choices.modifies.one_of) == Enum.sort(~w(49874 37 1718))

      for key <- choices.modifies.one_of do
        child = effect(knowledge, {:ascendancy, key}, :modifier)
        assert :selected_option in child.conditions
        assert child.capabilities == [:recognize, :calculate]
        {entries, []} = Passives.resolve(tree, gear, tree.classes["Duelist"], "Duelist1", %{"34566" => key})
        {actual, _, _} = Rules.passives(%{class: "Duelist", gear: gear, passives: entries})
        assert child.modifies == actual
      end

      bonus = effect(knowledge, {:ascendancy, "46454"}, :choice)
      assert bonus.capabilities == [:recognize, :calculate]
      assert Map.keys(bonus.modifies.one_of) |> Enum.sort() == ~w(damage defences efficiency)

      for {key, amount} <- bonus.modifies.one_of do
        {entries, []} =
          Passives.resolve(tree, gear, tree.classes["Ranger"], "Ranger3", %{"46454" => true, "3251" => key})

        assert Rules.contributions(entries["3251"], %{class: "Ranger", gear: gear}) == amount
      end
    end
  end

  test "an option removed from its parent and a changed Wisdom benefit lose calculation credit" do
    {pin, tree, gems, gear, scaling} = inputs()
    current = Catalogue.scan(pin, tree, gems, gear, scaling)

    changed =
      tree
      |> update_in([Access.key!(:choices), "options", "34566"], &Enum.reject(&1, fn opt -> opt["key"] == "37" end))
      |> put_in([Access.key!(:choices), "wisdom", "effects", "damage"], "10% increased Damage")

    edited = Catalogue.scan(pin, changed, gems, gear, scaling)
    assert edited.records[{:ascendancy, "37"}].capabilities == [:recognize]
    assert edited.records[{:ascendancy, "46454"}].status == :drift
    result = Coverage.compare(edited, current)
    for key <- ~w(34566 37 46454), do: assert(Enum.any?(result.changes, &(&1.key == key)), key)
  end

  test "Winter's Bite can change available damage types without verifying a damage roll" do
    alias Yap.Calculations.Synergies.Hit
    {pin, _, _, gear, _} = inputs()
    key = "unique:471"
    fact = effect(Catalogue.load(pin).knowledge, {:unique, key}, :weapon)
    assert fact.capabilities == [:recognize, :calculate]
    assert fact.subject == :weapon_damage and fact.operation == :replace
    assert fact.conditions == [:equipped, :this_weapon]
    assert fact.damage.types == [:cold]
    {:ok, item} = Yap.Calculations.Equipment.describe(gear, key)
    assert Hit.ranges(Map.put(item, :damage, %{"physical" => %{"max" => 10}})) == %{"cold" => :present}
  end
end
