defmodule Yap.Calculations.CharacterTest do
  use Yap.DataCase, async: true

  alias Yap.{Builds, Calculations, Explore, Gear, Trees}
  alias Yap.Calculations.{Character, Difference, Equipment, Objective, Report, Target, Viper, WeaponDamage}
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  defp report(plan, items, opts \\ []) do
    {level, opts} = Keyword.pop(opts, :level, 60)
    defaults = [equipment: %{level: level, items: items}, viper_level: 1]
    revision = Gear.latest()[Yap.GameData.patch(plan["version"])]
    assert {:ok, input} = Calculations.prepare(plan, revision, Keyword.merge(defaults, opts))
    Calculations.evaluate(input)
  end

  defp mixed, do: measured_dagger(physical: {80, 120}, fire: {40, 120}, chaos: {10, 30})
  defp supports(keys), do: put_in(shadow([]), ["skills", Access.at(0), "supports"], keys)

  test "pasted properties are bounded and never add affixes or guess the order of combined ranges" do
    text = """
    Item Class: Daggers
    Rarity: Rare
    Splinter Fang
    --------
    Physical Damage: 80-120 (augmented)
    Fire Damage: 40-120
    Chaos Damage: 10–30 (augmented)
    --------
    Adds 10 to 30 Chaos Damage
    """

    assert WeaponDamage.parse(String.replace(text, "\n", "\r\n")) == {:ok, mixed()["damage"]}
    assert WeaponDamage.parse(text <> "Elemental Damage: 10-18, 30-45") == :ambiguous
    assert WeaponDamage.parse(text <> "Elemental  Damage : 10-18, 30-45") == :ambiguous

    for suffix <- ["Fire Damage: 3-4", "Cold Damage: 3-2", "Cold Damage: 3-x", "Cold Damage: 1-999999"] do
      assert WeaponDamage.parse(text <> suffix) == :error
    end

    for bad <- [nil, %{}, <<255>>, "Adds 3 to 4 Physical Damage", String.duplicate(text, 100)] do
      assert WeaponDamage.parse(bad) == :error
    end

    {:ok, gear} = Gear.fetch(Gear.latest()["1.0.1"])

    for damage <- [
          %{"fire" => %{"min" => "1", "max" => ""}},
          %{"fire" => %{"min" => -1, "max" => 1}},
          %{"min" => 3},
          %{"other" => %{"min" => 1, "max" => 3}},
          [],
          nil
        ] do
      assert :error = Equipment.validate(gear, Map.put(mixed(), "damage", damage))
    end

    assert :error = Equipment.validate(gear, Map.put(mixed(), "item", ring()))
    assert :error = Equipment.validate(gear, item(dagger(), %{"shield" => 500}))
  end

  test "the pinned stab, triggered attack and Deadly Poison II scale eligible damage once on each export" do
    for tree <- Trees.versions(), tree.version in ["1.0.0c", "1.0.1"] do
      plan = assassin(tree.revision)
      plain = report(plan, %{"main1" => mixed()})
      assert %{status: :calculated, duration: 4.0, limit: 1, hands: [hand]} = plain.viper
      assert_in_delta hand.stab.by_type["fire"], 80 * 0.6 * 0.7, 0.00001
      assert_in_delta hand.stab.total, 84, 0.00001
      assert_in_delta hand.stab.eligible, 50.4, 0.00001
      assert_in_delta hand.stab.opening, 120 * 0.60 * 0.7 * 0.2 * 2.2 * 2, 0.00001
      assert_in_delta hand.burst.opening, 120 * 0.18 * 0.7 * 0.2 * 3 * 2, 0.00001
      assert hand.stab.opening == hand.stab.repeat
      gloved = report(plan, %{"main1" => mixed(), "gloves" => item("unique:97")})
      assert gloved.viper.all_damage
      assert [next] = gloved.viper.hands
      assert_in_delta next.stab.opening, 200 * 0.6 * 0.7 * 0.2 * 2.2 * 2, 0.00001
      assert next.stab.total == hand.stab.total
      assert next.stab.total == next.stab.eligible
      assert next.stab.by_type == hand.stab.by_type
      assert report(plan, %{"main1" => mixed(), "gloves" => item("unique:97")}, level: 1).viper == plain.viper
      diff = Difference.between(plain, gloved)
      assert diff.calculated[{:main, :stab, :opening}] == {hand.stab.opening, next.stab.opening}
      assert Difference.between(Difference.snapshot(plain), Difference.snapshot(gloved)) == diff
      assert [high] = report(plan, %{"main1" => mixed()}, viper_level: 20).viper.hands
      assert_in_delta high.stab.opening, 120 * 2.17 * 0.7 * 0.2 * 2.2 * 2, 0.00001
    end
  end

  test "missing inputs and forbidden chaos are distinct from a measured zero" do
    assert report(shadow([]), %{}).viper.status == :weapon
    assert report(shadow([]), %{"main1" => item(dagger())}).viper.status == :main
    assert report(shadow([]), %{"main1" => mixed(), "off1" => item(dagger())}).viper.status == :off
    assert report(shadow([]), %{"main1" => mixed()}, viper_level: nil).viper.status == :level
    assert report(supports(["SupportGemBrutalityThree"]), %{"main1" => mixed()}).viper.status == :blocked
    assert [zero] = report(shadow([]), %{"main1" => measured_dagger(cold: {80, 80})}).viper.hands
    assert zero.stab.total > 0
    assert zero.stab.opening == 0
    assert %{viper: nil} = report(spirit_walker(), %{})
  end

  test "dual wielding hits independently and Lethal Venom blocks ordinary stacks without erasing costs" do
    items = %{
      "main1" => mixed(),
      "off1" => measured_dagger(physical: {60, 60}),
      "gloves" => item("unique:83"),
      "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 40})
    }

    assert %{hands: [main, off], limit: 3, burst_limit: 2} = report(shadow([]), items).viper
    assert_in_delta main.stab.opening, 120 * 0.6 * 0.7 * 0.7 * 0.2 * 2.2 * 2, 0.00001
    assert_in_delta main.stab.opening, 2 * off.stab.opening, 0.00001
    assert_in_delta main.burst.opening, 120 * 0.18 * 0.7 * 0.2 * 3 * 2, 0.00001
    assert %{lethal: true, limit: 1, reapply: 50, blocked_stacks: 2} = lethal = report(shadow(), items).viper
    # Three 8% minors and Instilled Venom (15%), then 30% faster.
    assert_in_delta lethal.duration, 4 * 1.39 / 1.3, 0.00001
    assert %{limit: 4, duration: 3.2} = report(supports(["SupportGemComorbidity"]), items).viper
  end

  test "all twenty damage rows include the implicit level seven multiplier on both exports" do
    for tree <- Trees.versions(), tree.version in ["1.0.0c", "1.0.1"] do
      plan = assassin(tree.revision) |> put_in(["skills", Access.at(0), "supports"], [])
      expected = [60, 66, 73, 79, 86, 93, 100, 106, 112, 119, 125, 133, 141, 150, 159, 169, 180, 191, 204, 217]

      for {n, level} <- Enum.with_index(expected, 1) do
        items = %{"main1" => measured_dagger(physical: {100, 100})}
        assert [hand] = report(plan, items, viper_level: level).viper.hands
        assert_in_delta hand.stab.eligible, n, 0.00001
        assert hand.burst.eligible > 0
      end
    end

    assert Viper.damage_multiplier(%{"id" => "ViperStrikePlayer", "stat_sets" => []}, 7) == nil
  end

  test "missing scaling never masquerades as an unset level or a working burst" do
    weapon = Map.put(mixed(), "rolls", Map.new(~w(str dex int life spirit fire cold lightning chaos), &{&1, 0}))

    {:ok, input} =
      Calculations.prepare(shadow([]), Gear.latest()["1.0.1"],
        equipment: %{level: 100, items: %{"main1" => weapon}},
        viper_level: 1
      )

    [skill] = input.skills
    refute Yap.Calculations.Report.incomplete?(Calculations.evaluate(input))
    missing = update_in(input.scaling[skill.id]["effects"], &Enum.take(&1, 1))
    partial = Calculations.evaluate(missing)
    assert Yap.Calculations.Report.incomplete?(partial)
    refute Map.has_key?(Difference.snapshot(partial).calculated, :burst_limit)

    changed =
      update_in(
        input.scaling,
        [skill.id, "effects", Access.at(0), "stat_sets", Access.at(0), "per_level"],
        &Map.delete(&1, "1")
      )

    assert Calculations.evaluate(%{input | scaling: changed}).viper.status == :scaling
  end

  test "a selected Viper Strike without a matching stab record is not a missing skill" do
    for version <- Trees.versions() do
      {:ok, input} =
        Calculations.prepare(assassin(version.revision), Gear.latest()[Yap.GameData.patch(version.version)],
          equipment: %{level: 65, items: %{"main1" => mixed()}},
          viper_level: 15
        )

      [skill] = input.skills
      no_stab = update_in(input.scaling, [skill.id, "effects"], &Enum.drop(&1, 1))
      goal = %Objective{level: 65, primary: :viper_opening}

      for scaling <- [Map.delete(input.scaling, skill.id), no_stab] do
        missing = %{input | scaling: scaling}
        report = Calculations.evaluate(missing)
        assert %{status: :scaling} = report.viper
        assert Report.incomplete?(report)
        assert Target.missing(goal, report.requirements, report.viper.status, 15) == :scaling
        assert {:error, :scaling} = Report.viper_model(missing, input.equipment.items, %{})
      end
    end
  end

  test "uncertain item dependencies and missing local ratings follow their derived estimates into comparisons" do
    items = %{"main1" => mixed(), "ring1" => item(ring(), %{"dex" => 40})}
    old = report(shadow([]), items)
    next = report(shadow([]), Map.put(items, "gloves", item("unique:83")))
    assert next.viper.provisional
    assert %{status: :known, provisional_limit: true} = Target.measure(next, :viper_opening)
    assert Target.measure(next, :viper_limit).status == :provisional
    assert Difference.between(old, next).calculated.limit == {1, {2, :provisional}}
    refute Map.has_key?(Difference.between(old, next).calculated, {:main, :stab, :opening})
    assert next.ratings.status.evasion == :partial
    assert next.ratings.status.shield == :known

    gear = %{"ring1" => item(ring(), %{"int" => 5})}
    before = report(spirit_walker(), gear, level: 65)
    after_item = report(spirit_walker(), Map.put(gear, "main1", item("unique:443", %{"all" => 12})), level: 65)
    assert before.ratings.status.life == :partial
    assert after_item.ratings.status.life == :provisional
    assert Difference.between(before, after_item).calculated.life == {{810, :partial}, {834, :provisional}}
    assert Difference.between(old, report(shadow([]), %{"main1" => item(dagger())})).viper_issue == :main
  end

  test "missing rolls and unverified supports remain partial even when no known value contributes" do
    gloves = report(shadow([]), %{"gloves" => item("unique:97")})
    assert %{status: :base, value: 0, partial: true} = Target.measure(gloves, :shield)

    plan = supports(["SupportGemChaosInfusion"])
    poison = report(plan, %{"main1" => measured_dagger(fire: {20, 35})})
    assert %{status: :damage, value: amount, partial: true} = Target.measure(poison, :viper_opening)
    assert amount == 0
  end

  test "a provisional conversion to zero keeps its warning on a calculated target" do
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"shield" => 20})
    gear = %{"boots" => boots, "ring1" => item(ring(), %{"int" => 14})}

    for version <- Trees.versions() do
      plan = assassin(version.revision)
      current = report(plan, gear)
      proposed = report(plan, Map.put(gear, "helmet", item("unique:57")))

      assert Difference.between(current, proposed).calculated.shield == {20, {0, :provisional}}
      result = Target.compare({:shield, "1"}, "1", current, proposed)
      assert result.after == %{status: :provisional, value: 0}
    end
  end

  test "life-derived shield survives Eldritch Battery and a confirmed blocker outranks an unverified off hand" do
    for tree <- Trees.versions(), tree.version in ["1.0.0c", "1.0.1"] do
      {:ok, tree} = Trees.fetch(tree.revision)
      plan = assassin(tree.revision)

      route = fn keys ->
        goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", pins: Map.new(keys, &{&1, true})}
        {:ok, req} = Yap.Calculations.Routes.prepare(tree, "Shadow", plan, goal)
        {:ok, output} = Yap.Calculations.Routes.generate(tree, req, :fresh)
        Map.merge(plan, output.tree)
      end

      body = item("unique:18", %{"shield" => 109, "chaos" => 32})
      result = report(route.(~w(57513 44299)), %{"body" => body})
      assert %{life: 450, shield: 465} = result.ratings
      assert report(route.(~w(57513 44299)), %{"body" => body}, level: 61).ratings.shield == 473
      assert report(route.(~w(57513 44299 56349)), %{"body" => body}).ratings.shield == 0
      refute Map.has_key?(result.blockers, :shield_percent)
      assert Map.has_key?(result.blockers, :shield)
      items = %{"main1" => mixed(), "off1" => item("unique:471")}
      assert report(route.(~w(59451)), items).viper.status == :blocked
      converted = report(route.(~w(28492)), %{"gloves" => item("unique:97", %{"evasion" => 16})})
      assert converted.metrics.evasion.status == :converted
      assert converted.ratings.evasion == 0
      assert converted.ratings.armour >= 23
      lethal = report(route.(~w(22050 42959)), %{"main1" => mixed()})
      assert lethal.viper.lethal
      assert [hand] = lethal.viper.hands
      assert hand.stab.opening > hand.stab.repeat
      assert Difference.snapshot(lethal).calculated[{:main, :stab, :necrotic_only}] == hand.stab.repeat
    end
  end

  test "equal gains stay tied through dual wielding, support multipliers and stacked poisons" do
    plan = supports(~w(SupportGemHeft SupportGemDeadlyPoison SupportGemSwiftAffliction))
    weapon = measured_dagger(physical: {325, 440})

    for items <- [%{"main1" => weapon}, %{"main1" => weapon, "off1" => mixed()}] do
      {:ok, input} =
        Calculations.prepare(plan, Gear.latest()["1.0.1"], equipment: %{level: 65, items: items}, viper_level: 15)

      {:ok, model} = Viper.prepare(hd(Calculations.evaluate(input).skills), input.equipment.items, "1", :available)
      stats = %{extra_poison: 5, faster: 25, attack_damage: 100, poison: 100}
      attack = Viper.evaluate(model, %{stats | attack_damage: 110})
      poison = Viper.evaluate(model, %{stats | poison: 110})
      assert attack.average == poison.average
      assert attack.average.opening > 0
      assert_in_delta attack.average.at_limit, attack.average.opening * attack.limit, 1.0e-8
    end
  end

  test "scoped changes affect the correct part and extra chaos uses the unscaled original weapon" do
    plain = report(supports([]), %{"main1" => mixed()})

    {:ok, input} =
      Calculations.prepare(supports([]), Gear.latest()["1.0.1"], equipment: %{level: 60, items: %{"main1" => mixed()}})

    {:ok, model} = Viper.prepare(hd(plain.skills), input.equipment.items, "1", :available)

    base =
      Viper.evaluate(model, %{melee_damage: 100, poison: 20, opening: 50, extra_chaos: 10, faster: 20, duration: 50})

    assert_in_delta base.duration, 5, 0.00001
    assert [hand] = base.hands
    assert_in_delta hand.stab.eligible, (120 + 20) * 2 * 0.6, 0.00001
    assert_in_delta hand.burst.eligible, (120 + 20) * 0.18, 0.00001
    assert_in_delta hand.stab.opening, hand.stab.eligible * 0.2 * 2.2 * 1.7 * 1.2, 0.00001
    assert_in_delta hand.stab.repeat, hand.stab.eligible * 0.2 * 2.2 * 1.2 * 1.2, 0.00001
    assert [element] = Viper.evaluate(model, %{elemental_attack: 50, fire_damage: 50, fire_penetration: 100}).hands
    assert_in_delta element.stab.eligible, 120 * 0.6, 0.00001
    assert_in_delta element.stab.total, (120 + 160) * 0.6, 0.00001
    assert [gloves] = Viper.evaluate(model, %{elemental_damage: 100, all_hit_damage: 1}).hands
    assert_in_delta gloves.stab.eligible, element.stab.total, 0.00001
    assert [blocked] = Viper.evaluate(model, %{no_elemental_damage: 1, all_hit_damage: 1}).hands
    assert_in_delta blocked.stab.eligible, element.stab.eligible, 0.00001
  end

  test "fractional conversions round exact half points up after global modifiers" do
    base = %{"str" => 6, "dex" => 0, "int" => 0}

    modifiers = %{
      armour: 57,
      evasion: 88,
      evasion_as_armour: 8,
      armour_percent: 150,
      life_to_shield: 5,
      life_percent: 25
    }

    # Both (57 + 95 × 8%) × 2.5 and 136 × 95% × 1.25 give exactly 161.5.
    assert %{armour: 162, life: 162, shield: 7} = Character.ratings(9, base, modifiers)
  end

  test "life and displayed equipment ratings use level and attribute bonuses, then conversions and global modifiers" do
    base = %{"str" => 10, "dex" => 0, "int" => 0}
    assert %{life: 48, evasion: 7} = Character.ratings(1, base, %{})
    stats = %{str: 10, str_percent: 50, life: 24, life_percent: 30, final_life: 15}
    assert Character.ratings(50, base, stats).life == round(700 * 1.3 * 1.15)
    assert Character.ratings(50, base, Map.put(stats, :giants_blood, 1)).life_sources.strength == 30
    assert Character.ratings(50, base, Map.put(stats, :double_attribute_bonus, 1)).life_sources.strength == 120

    changed =
      Map.merge(stats, %{
        life_to_shield: 10,
        shield: 30,
        shield_percent: 20,
        evasion_to_armour: 1,
        evasion: 93,
        evasion_percent: 100,
        armour: 200,
        armour_percent: 50
      })

    assert %{life: 942, armour: 450, evasion: 0, shield: 120} = Character.ratings(50, base, changed)
    assert %{life: 1, shield: 36} = Character.ratings(50, base, Map.put(changed, :fixed_life, 1))
    assert Character.ratings(50, base, Map.put(changed, :no_shield, 1)).shield == 0
    assert Character.ratings(50, base, Map.put(changed, :shield_to_mana, 1)).shield == 84
    assert Character.ratings(50, base, %{shield: 300, shield_to_mana: 1}).shield == 0
    report = report(shadow([]), %{"body" => item("unique:18", %{"shield" => 128})}, level: 10)
    assert %{life: 98, shield: 181, life_sources: %{transferred: 52.5}} = report.ratings
    assert report(shadow([]), %{"body" => item("unique:18")}, level: 11).ratings.life == 105
  end

  test "a Spirit Walker's equipment, attributes and defences stay independent of Viper on each set" do
    for tree <- Trees.versions(), tree.version in ["1.0.0c", "1.0.1"] do
      plan = spirit_walker(tree.revision)

      gear = %{
        "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"int" => 5, "shield" => 20, "life" => 40})
      }

      before = report(plan, gear, level: 62)
      after_item = report(plan, Map.put(gear, "main1", item("unique:443", %{"all" => 12, "spirit" => 153})), level: 62)
      assert is_nil(after_item.viper)
      assert after_item.totals.distinct_companions == 1
      assert after_item.totals.spirit == 153
      assert after_item.ratings.life - before.ratings.life == 24
      assert after_item.ratings.shield >= 20
      assert after_item.ratings.life_sources.flat == 40
      set2 = report(plan, gear, level: 62, weapon_set: "2")
      assert is_nil(set2.viper)
      assert set2.ratings == before.ratings
      refute set2.totals[:distinct_companions]
    end
  end

  test "a reviewed conversion keeps the item's generic rolls usable in saved loadouts" do
    scope = user_scope_fixture()
    initial = workspace(scope, shadow([]))
    body = item("unique:18", %{"life" => 0, "chaos" => 28, "shield" => 132})
    {:ok, _} = Explore.change(scope, initial, {:save, nil, body, "body", :current, "1"})
    assert {:ok, loaded} = Explore.open(scope, initial.plan["id"])
    assert {:ok, report} = Explore.report(scope, loaded, :current, "1")
    assert report.totals.life_to_shield == 35
    assert report.totals.chaos == 28
    assert report.metrics.chaos.status == :provisional
  end

  test "ranges persist privately with the item and affect only its own set and eligible levels" do
    scope = user_scope_fixture()
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 1})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, mixed(), "main1", :current, "1"})
    {:ok, stored} = Explore.open(scope, ws.plan["id"])
    assert stored.items[stored.slots["main1"]]["damage"] == mixed()["damage"]
    assert {:ok, %{viper: %{status: :calculated}}} = Explore.report(scope, stored, :current, "1")
    assert {:ok, %{viper: %{status: :weapon}}} = Explore.report(scope, stored, :current, "2")
    refute Map.has_key?(Builds.load(scope, ws.plan["id"]), "damage")
    assert {:error, :unavailable} = Explore.report(user_scope_fixture(), stored, :current, "1")
  end

  test "active ring conversions precede Viper hit scaling and ordinary poison eligibility" do
    for tree <- Trees.versions(), tree.version in ~w(1.0.0c 1.0.1) do
      plan = put_in(assassin(tree.revision), ["skills", Access.at(0), "supports"], [])
      main = measured_dagger(lightning: {100, 100})
      equipped = %{"main1" => main, "ring1" => item("unique:171")}
      poison = report(plan, equipped, level: 100)
      assert poison.totals.elemental_to_chaos == 1
      assert [%{stab: %{by_type: %{"chaos" => 60.0}} = stab, burst: burst}] = poison.viper.hands
      assert stab.eligible == stab.total
      assert burst.eligible == burst.total
      assert_in_delta burst.opening, 18 * 0.2 * 3, 0.00001
      assert %{value: opening} = Target.measure(poison, :viper_opening)
      assert_in_delta opening, 60 * 0.2 * 2.2, 0.00001
      assert Viper.elements(poison.viper) == []

      cold = report(plan, %{equipped | "ring1" => item("unique:168")}, level: 100)
      assert [%{stab: %{by_type: %{"cold" => 60.0}} = hit}] = cold.viper.hands
      assert hit.eligible == 0

      # The ring's requirements are incomplete in this export.
      assert Target.measure(report(plan, equipped, level: 1), :viper_opening).status == :provisional

      swapped =
        report(
          plan,
          %{
            "main1" => measured_dagger(cold: {40, 40}, lightning: {80, 80}),
            "ring1" => item("unique:165"),
            "ring2" => item("unique:168")
          },
          level: 100
        )

      assert [%{stab: %{by_type: %{"cold" => 48.0, "lightning" => 24.0}}}] = swapped.viper.hands
      competing = report(plan, Map.put(equipped, "ring2", item("unique:168")), level: 100)
      refute competing.viper.status == :calculated
      assert Target.measure(competing, :viper_opening).value == nil
    end
  end
end
