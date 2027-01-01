defmodule Yap.Calculations.SharedModifiersTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear, Trees}
  alias Yap.Calculations.{Equipment, Passives, Report}
  alias Yap.Calculations.Mechanics.Knowledge
  alias Yap.Gear.ModifierGroups
  alias Yap.Stash.Paste
  import Yap.ExploreFixtures
  import Yap.MechanicsFixtures, only: [pins: 0, baseline: 1]

  @quiver "base:Metadata/Items/Quivers/FourQuiver1"
  @bow "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
  @widow "unique:214"
  @ming "unique:169"
  @arbalest "unique:476"

  defp prepare(items, level \\ 90, set \\ "1") do
    {:ok, input} =
      Calculations.prepare(shadow([]), Gear.latest()["1.0.1"],
        equipment: %{level: level, items: items},
        weapon_set: set
      )

    input
  end

  defp with_passives(input, nodes, class \\ "Shadow", branch \\ nil) do
    {:ok, tree} = Trees.fetch(input.tree_revision)
    {entries, []} = Passives.resolve(tree, input.gear, tree.classes[class], branch, Map.new(nodes, &{&1, true}))
    %{input | passives: entries, class: class, ascendancy: branch}
  end

  test "a shared modifier requires agreeing complete stat groups, including hidden fields" do
    stat = %{"id" => "quiver_mod_effect_+%", "min" => 150, "max" => 250}
    line = "(150-250)% increased bonuses gained from Equipped [Quiver]"
    mod = %{"domain" => "item", "generation_type" => "unique", "stats" => [stat], "text" => line}
    plain = String.downcase(Yap.GameData.plain(line))

    assert ModifierGroups.compile(%{}, %{"B" => mod, "A" => mod})[plain] ==
             [%{"ids" => ~w(A B), "stats" => [stat], "text" => line}]

    for conflict <- [
          put_in(mod["stats"], [%{stat | "min" => -1}]),
          put_in(mod["stats"], [stat, %{"id" => "other", "min" => 1, "max" => 1}]),
          Map.put(mod, "grants_effects", ["secret"]),
          Map.merge(mod, %{"stats" => [], "grants_effects" => ["secret"]}),
          Map.put(mod, "adds_tags", ["melee"]),
          Map.put(mod, "text", "Another line\n" <> line),
          Map.put(mod, "text", "Another line\n\n" <> line),
          Map.put(mod, "text", String.replace(line, "[Quiver]", "[Other|Quiver]"))
        ] do
      refute match?(
               [%{"stats" => [^stat]}],
               ModifierGroups.compile(%{}, %{"A" => mod, "B" => conflict})[plain]
             )
    end

    bases = %{"base" => %{"implicits" => ["A"]}}
    refute ModifierGroups.compile(bases, %{"A" => mod})[plain]

    mods = %{"UniqueQuiverModifierEffect1" => mod}

    assert ModifierGroups.for_items(%{}, %{"bow" => %{"effects" => [Yap.GameData.plain(line)]}}, mods) ==
             Map.take(ModifierGroups.reviewed(), [plain])
  end

  test "reviewed bindings carry signed ranges and costs on both exports and hold the whole source on drift" do
    for pin <- pins() do
      {:ok, gear} = Gear.fetch(pin.gear)
      scan = baseline(pin)

      for {id, level, fields} <- [
            {@widow, 1, [quiver_effect: 150..250]},
            {@ming, 20, [chaos: 7..13, extra_chaos: 30..40]},
            {@arbalest, 50,
             [spirit: 30..50, totem_life: 25..50, physical_min_per_spirit: 1..2, physical_max_per_spirit: 3..4]}
          ] do
        assert {:ok, %{reviewed: true} = item} = Equipment.describe(gear, id)
        assert item.requirements.level == level
        assert for({stat, _, range} <- item.bonuses, do: {stat, range}) == fields
        assert scan.records[{:unique, id}].inputs.pending == %{}
        assert :calculate in scan.records[{:unique, id}].capabilities
        assert [%{} | _] = Knowledge.effects(scan.knowledge, {:unique, id})
        "unique:" <> key = id
        base = gear["uniques"][key]["base"]

        for changed <- [
              put_in(gear["uniques"][key]["visual_id"], "Other"),
              put_in(gear["uniques"][key]["implicit_count"], 5),
              update_in(gear["uniques"][key]["effects"], &tl/1),
              update_in(gear["uniques"][key]["effects"], &(&1 ++ ["Cannot deal Damage"])),
              put_in(gear["bases"][base]["skills_granted"], ["Other"]),
              put_in(gear["bases"][base]["drop_level"], 5),
              put_in(gear["unique_modifiers"], %{})
            ] do
          assert {:ok, %{reviewed: false, planning: nil}} = Equipment.describe(changed, id)
        end
      end

      for id <- ~w(RingImplicitChaosResistance1 CrossbowImplicitAdditionalPierce1) do
        broken = update_in(gear["mods"][id]["stats"], &(&1 ++ [%{"id" => "unknown"}]))
        key = if String.starts_with?(id, "Ring"), do: @ming, else: @arbalest
        assert {:ok, %{reviewed: false}} = Equipment.describe(broken, key)
      end

      line = "(150-250)% increased bonuses gained from equipped quiver"

      retagged =
        update_in(gear["unique_modifiers"][line], fn [group] ->
          [Map.update!(group, "text", &String.replace(&1, "[Quiver]", "[Other|Quiver]"))]
        end)

      assert {:ok, %{reviewed: false}} = Equipment.describe(retagged, @widow)

      facts = Knowledge.effects(scan.knowledge, {:unique, @ming})
      assert Enum.any?(facts, &(&1.modifies == %{life_percent: -20} and &1.input_keys == ["maximum_life_+%"]))
      assert Enum.any?(facts, &(&1.modifies == %{extra_chaos: {30, 40}} and :measured_roll in &1.conditions))
      assert Enum.count(facts, &(&1.input_keys == ["global_armour_evasion_energy_shield_+%"])) == 3
    end
  end

  test "Widowhail and allocated bonuses scale the quiver once on the selected set" do
    bow = item(@widow, %{"quiver_effect" => 200})
    quiver = Map.put(item(@quiver, %{"dex" => 20, "life" => 10, "fire" => -10}), "required_level", 5)

    for set <- ~w(1 2) do
      items = %{("main" <> set) => bow, ("off" <> set) => quiver}
      input = prepare(items, 90, set) |> with_passives(["30132"])
      report = Report.evaluate(input)
      assert report.totals.quiver_effect == 220
      assert report.totals.dex == 64
      assert report.totals.life == 32
      assert report.totals.fire == -32
      assert report.metrics.dex.status == :verified
      assert [%{value: 64}] = report.metrics.dex.sources
      assert report.coverage.items["off" <> set].unknown_requirements == false
      assert Report.evaluate(prepare(%{("main" <> set) => bow}, 90, set)).totals[:dex] == nil

      assert Report.evaluate(prepare(Map.put(items, "main" <> set, item(@bow)), 90, set) |> with_passives(["30132"])).totals.dex ==
               24

      assert Report.evaluate(prepare(%{("off" <> set) => quiver}, 90, set)).blocked["off" <> set]
      assert Report.evaluate(prepare(items, 4, set)).totals[:dex] == nil
    end

    for n <- [149, 251],
        do: assert(:error == Equipment.validate(prepare(%{}).gear, item(@widow, %{"quiver_effect" => n})))

    blank = prepare(%{"main1" => item(@widow), "off1" => quiver}) |> Report.evaluate()
    assert blank.totals.dex == 20
    assert blank.metrics.dex.status == :partial
    assert blank.ratings.status.life == :partial
    assert {"main1", "Equipped quiver bonuses (%)"} in Yap.Calculations.Character.missing_inputs(blank, :life)
    assert blank.coverage.items["main1"].missing != []
  end

  test "Ming’s Heart pays fixed Life and global defence costs even with no measured gain" do
    empty = Report.evaluate(prepare(%{}))
    blank = Report.evaluate(prepare(%{"ring1" => item(@ming)}))
    assert blank.totals.life_percent == -20
    for stat <- [:armour_percent, :evasion_percent, :shield_percent], do: assert(blank.totals[stat] == -30)
    assert blank.ratings.life == round(empty.ratings.life * 0.8)
    assert blank.metrics.extra_chaos.status == :unknown
    assert blank.metrics.life_percent.status == :verified
    assert blank.ratings.status.life == :known

    ring = item(@ming, %{"extra_chaos" => 40, "chaos" => 12})
    assert Report.evaluate(prepare(%{"ring1" => ring}, 19)).blocked["ring1"] == ["Level 20 required."]
    input = prepare(%{"ring1" => ring, "ring2" => ring}) |> with_passives(["7068"], "Huntress", "Huntress3")
    result = Report.evaluate(input)
    assert result.totals.extra_chaos == 100
    assert result.totals.chaos == 30
    assert result.totals.life_percent == -50
    assert result.totals.armour_percent == -74
    assert Enum.map(result.metrics.armour_percent.sources, & &1.value) == [-37, -37]
    assert Report.evaluate(with_passives(input, ["18684"])).metrics.extra_chaos.status == :blocked
    for n <- [29, 41], do: assert(:error == Equipment.validate(input.gear, item(@ming, %{"extra_chaos" => n})))
  end

  test "English item copies supply measured rolls only, including paired per-Spirit rolls" do
    pin = %{patch: "1.0.1", revision: Gear.latest()["1.0.1"]}

    for {name, lines, rolls} <- [
          {"Widowhail", "217(150-250)% increased bonuses gained from Equipped Quiver", %{"quiver_effect" => 217}},
          {"Ming's Heart",
           "+9% to Chaos Resistance (implicit)\nGain 31(30-40)% of Damage as Extra Chaos Damage\n20% reduced maximum Life",
           %{"chaos" => 9, "extra_chaos" => 31}},
          {"Ancestral Arbalest",
           "103% increased Physical Damage\n+43 to Spirit\n28% increased Totem Life\nHits with this weapon have 2(1-2) to 3(3-4) Added Physical Damage per 10 Spirit",
           %{"spirit" => 43, "totem_life" => 28, "physical_min_per_spirit" => 2, "physical_max_per_spirit" => 3}},
          {"Ming's Heart", "Gain 35% of Damage as Extra Chaos Damage while moving", %{}}
        ] do
      assert {:ok, %{data: data}} = Paste.read(pin, "Rarity: Unique\n#{name}\n--------\n#{lines}\n")
      assert data["rolls"] == rolls
    end
  end

  test "route prices and the final character agree on both sources of quiver scaling" do
    alias Yap.Calculations.{Objective, Routes, Target}
    bow = item(@widow, %{"quiver_effect" => 200})
    quiver = Map.put(item(@quiver, %{"life" => 50}), "required_level", 1)
    input = prepare(%{"main1" => bow, "off1" => quiver})
    {:ok, tree} = Trees.fetch(input.tree_revision)
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :life, level: 90, campaign: 24}
    assert {:ok, request} = Routes.prepare(tree, "Shadow", shadow([]), goal)
    assert Yap.Calculations.Priorities.prepare(tree, input.gear, request, "1").modifiers["30132"] == 1
    assert {:ok, basis} = Target.prepare(input, tree, request)
    target = Target.index(basis, %{"30132" => %{quiver_effect: 20}})
    assert Target.estimate(target, %{}) == Report.evaluate(input).ratings.life
    assert Target.estimate(target, %{"30132" => true}) == Report.evaluate(with_passives(input, ["30132"])).ratings.life
    assert Target.prices(target, %{}) == %{"30132" => 100_000}
  end

  test "a bow's unknown percentage can unlock other equipment through a known quiver attribute" do
    # Other possible blank attributes must not be needed to fund the gloves.
    quiver = Map.put(item(@quiver, %{"str" => 20, "dex" => 0, "int" => 0}), "required_level", 1)
    items = %{"main1" => item(@widow), "off1" => quiver, "gloves" => item("unique:97")}
    input = prepare(items)
    input = put_in(input.equipment.items["gloves"].requirements, %{level: 1, str: 60, dex: 0, int: 0})
    report = Report.evaluate(input)
    assert report.blocked["gloves"]
    assert "gloves" in report.coverage.conditional
    refute report.totals[:all_hit_damage]

    assert Report.evaluate(put_in(input.equipment.items["main1"].values[:quiver_effect], 200)).totals.all_hit_damage ==
             1
  end

  test "an old recorded level below a newly verified minimum cannot invalidate the whole character" do
    gear = prepare(%{}).gear

    for {slot, id} <- [{"off1", "base:Metadata/Items/Quivers/FourQuiver3"}, {"ring1", @ming}] do
      wrong = Map.put(item(id), "required_level", 1)
      assert :error = Equipment.validate(gear, wrong)
      stored = Equipment.measured(gear, wrong)
      input = prepare(%{"main1" => item(@widow, %{"quiver_effect" => 200}), slot => stored})
      result = Report.evaluate(input)
      assert result.totals.quiver_effect == 200
      refute result.totals[:life_percent]
      assert result.blocked[slot] != nil
      assert stored.excluded["required_level"] == 1
    end
  end

  test "an unknown copy level cannot override the quiver's known base level" do
    items = %{
      "main1" => item(@widow, %{"quiver_effect" => 200}),
      "off1" => item("base:Metadata/Items/Quivers/FourQuiver8", %{"dex" => 20})
    }

    before = prepare(items, 10)
    assert Report.evaluate(before).blocked["off1"] == ["Level 51 required."]
    refute Yap.Calculations.Requirements.potential(before, %{})["off1"]
    after_floor = prepare(items, 60)
    report = Report.evaluate(after_floor)
    assert report.totals.dex == 60
    assert report.coverage.items["off1"].unknown_requirements
    assert Yap.Calculations.Requirements.potential(after_floor, %{})["off1"]
  end

  test "an unrelated stash edit preserves the original measurements on a suspended copy" do
    alias Yap.Explore.Collection
    scope = Yap.UsersFixtures.user_scope_fixture()
    ws = workspace(scope)
    initial = Collection.load(scope, ws.plan)
    original = Map.put(item(@ming, %{"life" => 40, "chaos" => 8}), "required_level", 1)
    id = Ecto.UUID.generate()
    assert {:ok, _} = Collection.store(scope, %{initial | items: %{id => original}})
    checked = Collection.load(scope, ws.plan)
    assert checked.items[id].excluded == %{"required_level" => 1, "life" => 40}
    assert checked.items[id]["rolls"] == %{"chaos" => 8}
    assert {:ok, _, items} = Collection.put_item(checked.items, checked.gear_revision, nil, item(@widow))
    assert {:ok, _} = Collection.store(scope, %{checked | items: items})
    assert Collection.load(scope, ws.plan).items[id] == checked.items[id]
  end

  test "Primed and Toxic quivers preserve their inherent bonuses on paste and reject a lower total" do
    pin = %{patch: "1.0.1", revision: Gear.latest()["1.0.1"]}
    gear = prepare(%{}).gear

    for {base, level, field, low, desc} <- [
          {"Primed Quiver", 51, "attack_speed", 7, "increased Attack Speed"},
          {"Toxic Quiver", 39, "poison", 15, "increased Magnitude of Poison you inflict"}
        ] do
      text = "Rarity: Normal\n#{base}\n--------\nRequirements:\nLevel: #{level}\n--------\n#{low}% #{desc} (implicit)\n"
      assert {:ok, %{data: data, item: item}} = Paste.read(pin, text)
      assert data["rolls"] == %{field => low}
      assert :error = Equipment.validate(gear, %{"item" => item.id, "rolls" => %{field => low - 1}})
    end
  end

  test "quiver damage must cover its inherent ranges and the stash identifies incomplete measurements" do
    alias Yap.{Explore.Collection, Stash}
    gear = prepare(%{}).gear
    pin = %{patch: "1.0.1", revision: Gear.latest()["1.0.1"]}

    text = """
    Rarity: Normal
    Broadhead Quiver
    --------
    Adds 1 to 2 Physical Damage to Attacks (implicit)
    Adds 2 to 7 Fire Damage to Attacks
    """

    assert {:ok, %{data: data, notice: notice}} = Paste.read(pin, text)
    assert notice =~ "1–3 physical"
    assert data["damage"] == %{"fire" => %{"min" => 2, "max" => 7}}

    instances =
      for {index, type, lo, hi} <- [{1, "physical", 1, 3}, {2, "fire", 3, 5}], into: %{} do
        base = "base:Metadata/Items/Quivers/FourQuiver#{index}"
        quiver = item(base) |> Map.put("required_level", 50)

        for {a, b} <- [{0, 0}, {lo - 1, hi}, {lo, hi - 1}] do
          assert :error = Equipment.validate(gear, Map.put(quiver, "damage", %{type => %{"min" => a, "max" => b}}))
        end

        for {a, b} <- [{lo, hi}, {lo + 1, hi + 3}] do
          assert {:ok, _} = Equipment.validate(gear, Map.put(quiver, "damage", %{type => %{"min" => a, "max" => b}}))
        end

        raw = Map.put(quiver, "damage", %{"cold" => %{"min" => 12, "max" => 14}})
        assert {:ok, _} = Equipment.validate(gear, raw)
        {Ecto.UUID.generate(), raw}
      end

    s = Yap.UsersFixtures.user_scope_fixture()
    initial = Collection.load(s, workspace(s).plan)

    toxic =
      Map.put(item("base:Metadata/Items/Quivers/FourQuiver6", %{"poison" => 15, "fire" => 20}), "required_level", 45)

    assert {:ok, _} = Collection.store(s, %{initial | items: Map.put(instances, Ecto.UUID.generate(), toxic)})
    assert {:ok, %{rows: rows}} = Stash.open(s)
    assert length(rows) == 3
    assert [^toxic] = for(row <- Stash.filter(rows, %{Stash.filters() | "query" => "15% poison"}), do: row.data)
    assert [] == Stash.filter(rows, %{Stash.filters() | "query" => "20% poison"})
    assert 2 == Enum.count(rows, fn row -> "Added attack damage" in row.missing end)
  end

  test "explicit speed on an ordinary quiver also scales once and a bare target needs no speed roll" do
    pin = %{patch: "1.0.1", revision: Gear.latest()["1.0.1"]}

    text =
      "Rarity: Rare\nWind Cloud\nBroadhead Quiver\n--------\nRequires: Level 22\n--------\nAdds 1 to 3 Physical Damage to Attacks (implicit)\n10% increased Attack Speed\n"

    assert {:ok, %{data: data}} = Paste.read(pin, text)
    assert data["rolls"]["attack_speed"] == 10
    bow = item(@widow, %{"quiver_effect" => 200})
    checked = Report.evaluate(prepare(%{"main1" => bow, "off1" => Map.put(data, "item", @quiver)}))
    assert checked.totals.attack_speed == 30
    target = Yap.Calculations.Mechanics.Quivers.target(prepare(%{}).gear, @quiver)
    report = Report.evaluate(prepare(%{"main1" => bow, "off1" => target}))
    refute :attack_speed in report.coverage.items["off1"].unknown
  end

  test "an ordinary quiver supplies only verified implicit and explicit modifiers" do
    pin = %{patch: "1.0.1", revision: Gear.latest()["1.0.1"]}
    quiver = "base:Metadata/Items/Quivers/FourQuiver4"

    raw = """
    Rarity: Rare
    Ghost Arrow
    Two-Point Quiver
    --------
    Requires: Level 48
    --------
    22(20-30)% increased Accuracy Rating (implicit)
    25% increased Damage with Bow Skills
    19% increased Projectile Speed
    20% increased Damage with Bow Skills while moving
    """

    assert {:ok, %{data: data}} = Paste.read(pin, raw)
    assert data["rolls"] == %{"accuracy_percent" => 22, "bow_skill_damage" => 25, "projectile_speed" => 19}

    input = prepare(%{"main1" => item(@widow, %{"quiver_effect" => 200}), "off1" => Map.put(data, "item", quiver)})
    assert %{accuracy_percent: 66, bow_skill_damage: 75, projectile_speed: 57} = Report.evaluate(input).totals
    fields = Equipment.fields(input.equipment.items["off1"])
    assert Enum.uniq(fields) == fields
  end

  test "a changed or conditional quiver effect cannot sneak past the base check" do
    alias Yap.Calculations.Mechanics.Quivers
    gear = prepare(%{}).gear
    base = String.replace_prefix(@quiver, "base:", "")
    implicit = "QuiverImplicitPhysicalDamage1"

    for gear <- [
          update_in(gear["mods"][implicit]["stats"], fn stats ->
            Enum.map(stats, &Map.update!(&1, "id", fn k -> String.trim_trailing(k, "_damage") end))
          end),
          update_in(gear["mods"][implicit]["text"], &(&1 <> " while moving")),
          update_in(gear["mods"][implicit]["stats"], &(&1 ++ [%{"id" => "unknown"}]))
        ] do
      refute Quivers.target(gear, @quiver)
      assert {:ok, %{quiver: nil}} = Equipment.describe(gear, @quiver)
    end

    pool = gear["bases"][base]["pool"]
    suffixes = gear["pools"][pool]["suffix"]
    changed = put_in(gear["pools"][pool]["conditional"], suffixes)
    assert {:ok, description} = Equipment.describe(changed, @quiver)
    refute List.keyfind(Equipment.fields(description), :attack_speed, 0)
  end

  test "a held quiver keeps measurements in storage without breaking the equipped set" do
    alias Yap.Explore.Collection

    gear = prepare(%{}).gear
    base = String.replace_prefix(@quiver, "base:", "")
    review = %{patch: gear["patch"], gear: gear["revision"], approved: true, weapons: MapSet.new([base])}
    held = Map.put(gear, :review, review)
    damage = %{"physical" => %{"min" => 1, "max" => 3}}
    quiver = Map.merge(item(@quiver, %{"attack_speed" => 12, "dex" => 5}), %{"required_level" => 1, "damage" => damage})

    assert {:ok, _} = Equipment.validate(gear, quiver)
    assert :error = Equipment.validate(held, quiver)
    checked = Equipment.measured(held, quiver)
    assert {:ok, loadout} = Equipment.resolve(held, "1.0.1", "1", %{level: 90, items: %{"off1" => checked}})
    assert loadout.items["off1"].damage == %{}
    assert checked["rolls"] == %{"dex" => 5}
    assert checked.excluded == %{"damage" => damage, "attack_speed" => 12}
    assert YapWeb.ExploreLive.Results.roll_summary(checked.excluded) =~ "1–3 physical"
    assert Equipment.measured(held, checked) == checked
    assert Collection.editable(gear, checked) == quiver
  end

  test "Embitter redirects gains on linked hits independently of the host skill" do
    for pin <- pins() do
      effects = Knowledge.effects(baseline(pin).knowledge, {:support, "SupportGemEmbitter"})
      assert %{conditions: [:linked_hit]} = Enum.find(effects, &(&1.subject == :gain_as_cold))
    end
  end
end
