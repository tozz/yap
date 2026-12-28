defmodule Yap.Calculations.CombatDefenceTest do
  use Yap.DataCase, async: true

  alias Yap.{Calculations, Gear, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Combat, Passives}
  alias Yap.Calculations.Interactions.Context
  import Yap.ExploreFixtures

  defp versions, do: Enum.filter(Trees.versions(), &(&1.version in ["1.0.0c", "1.0.1"]))

  defp load(tree, class, asc, nodes, items \\ %{}, extra \\ []) do
    plan =
      Map.merge(Plan.new(tree, class, false), %{
        "ascendancy" => asc,
        "allocated" => Map.new(nodes, &{&1, true})
      })

    revision = Gear.latest()[Yap.GameData.patch(tree.version)]
    {:ok, input} = Calculations.prepare(plan, revision, equipment: %{level: 100, items: items})
    {:ok, %{"gems" => gems}} = Gems.fetch(input.scaling_revision)
    {selected, []} = Passives.resolve(tree, input.gear, tree.classes[class], asc, Map.new(extra, &{&1, true}))
    input = %{input | passives: Map.merge(input.passives, selected)}
    Context.build(input, Calculations.evaluate(input), [], gems, [])
  end

  defp compare(left, right, params \\ %{}) do
    assert {:ok, result} = Combat.compare(left, right, :change, Map.put(params, "goal", "survival"))
    result
  end

  defp chest do
    item("base:Metadata/Items/Armours/BodyArmours/FourBodyStrInt1", %{
      "life" => 0,
      "str" => 0,
      "armour" => 1000,
      "shield" => 100,
      "fire" => 0
    })
  end

  test "passive reservations are independent on each side and round up once, before skill costs" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      base = ~w(7793 18348)
      a = load(tree, "Witch", "Witch1", base)
      will = load(tree, "Witch", "Witch1", base ++ ~w(8854 46644))
      all = load(tree, "Witch", "Witch1", base ++ ~w(8854 46644 19482 36564 46016 24039))

      assert will.report.ratings.life == 1304
      result = compare(a, will)
      assert result.left.defence.max_hit == 1266
      assert result.right.defence.life == 873
      assert result.right.defence.max_hit == 872
      assert result.summary =~ "Current"
      assert compare(will, a).right.defence.life == 1267

      result = compare(will, all)
      assert result.right.defence.life == 13
      assert result.right.defence.shield == 172
      assert result.right.defence.max_hit == 184
      skill = put_in(will.cost.life, ["Test skill"])
      assert compare(a, skill, %{"other_reserved" => "41"}).right.defence.life == 832

      assert {:error, {:field, "Right · reserved Life"}} =
               Combat.compare(a, skill, :change, %{"other_reserved" => "873"})
    end
  end

  test "Titan multiplies only body armour, after generic and slot-specific increases" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      boots = item("base:Metadata/Items/Armours/Boots/FourBootsStr1", %{"armour" => 100, "life" => 0, "str" => 0})
      items = %{"body" => chest(), "boots" => boots}
      a = load(tree, "Warrior", "Warrior1", ["29323"], items)
      b = load(tree, "Warrior", "Warrior1", ~w(29323 24807), items, ["5728"])
      result = compare(a, b)
      assert result.left.defence.armour == 1320
      assert result.right.defence.armour == 2820
      assert result.right.defence.shield == 160
      assert result.right.defence.max_hit > result.left.defence.max_hit
    end
  end

  test "Witchhunter loses Armour and Evasion and the elemental barrier is not scored as a tie" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      a = load(tree, "Mercenary", "Mercenary2", ["61897"], %{"body" => chest()})
      b = load(tree, "Mercenary", "Mercenary2", ~w(61897 38601), %{"body" => chest()})
      result = compare(a, b)
      assert result.left.defence.armour == 1150
      assert result.right.defence.armour == 575
      assert result.right.defence.evasion == 4
      assert result.left.defence.max_hit > result.right.defence.max_hit
      assert compare(a, b, %{"type" => "fire"}).summary =~ "Sorcery Ward"
    end
  end

  test "Smith's Masterwork grants global armour per connected notable but body affixes require a body" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      nodes = ~w(9988 61039 60913)
      bare = load(tree, "Warrior", "Warrior3", nodes)
      assert bare.report.ratings.armour == 400
      assert bare.report.ratings.life_sources.increased == 0
      refute bare.totals[:fire]
      fitted = load(tree, "Warrior", "Warrior3", nodes, %{"body" => chest()})
      assert fitted.report.ratings.life_sources.increased == 15
      assert fitted.report.totals.fire == 75
      assert fitted.report.ratings.status.life == :provisional
      assert compare(bare, fitted, %{"type" => "fire"}).summary =~ "Provisional"
    end
  end

  test "Stay Light doubles effective Armour but caps physical reduction at half" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyStr1", %{"life" => 0, "str" => 0, "armour" => 1000})
      base = ~w(54892 44371 30151)
      left = load(tree, "Mercenary", "Mercenary1", base, %{"body" => body})
      right = load(tree, "Mercenary", "Mercenary1", base ++ ["32637"], %{"body" => body})
      result = compare(left, right, %{"hit" => "100"})
      assert result.right.defence.armour == 1300
      assert result.right.defence.effective["physical"] == 2600
      assert result.right.defence.taken == 50
      assert result.right.defence.max_hit == 1458
      assert result.left.defence.taken < result.right.defence.taken
    end
  end

  test "only the named gear slots receive their local defence increases" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyDex1", %{"evasion" => 1000})
      gloves = item("base:Metadata/Items/Armours/Gloves/FourGlovesDex1", %{"evasion" => 100})
      hands = %{"body" => body, "gloves" => gloves}
      panther = load(tree, "Huntress", "Huntress1", ~w(6109 63254), hands)
      assert panther.report.ratings.evasion == 848
      skin = load(tree, "Huntress", "Huntress1", ~w(6109 63254), hands, ["59720"])
      assert skin.report.ratings.evasion == 1348

      shield = item("base:Metadata/Items/Armours/Shields/FourShieldStr1", %{"armour" => 1000})
      helmet = item("base:Metadata/Items/Armours/Helmets/FourHelmetInt1", %{"shield" => 100})
      items = %{"body" => chest(), "helmet" => helmet, "off1" => shield}
      fitted = load(tree, "Duelist", nil, [], items, ~w(22057 1823))
      assert fitted.report.ratings.armour == 2250
      assert fitted.report.ratings.shield == 270
    end
  end

  test "Sacred Rituals updates the reduction for the shield remaining before each hit" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      body = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"life" => 0, "str" => 0, "shield" => 500})
      nodes = ~w(30265 46091 64223)
      loadout = fn path -> load(tree, "Sorceress", "Sorceress3", path, %{"body" => body}) end
      result = compare(loadout.(nodes), loadout.(nodes ++ ["56857"]), %{"hit" => "100", "interval" => "1"})
      assert result.right.defence.shield == 700
      assert result.right.defence.effective["physical"] == 420
      assert_in_delta result.right.defence.taken, 70.4225, 0.0001
      assert result.right.defence.max_hit == 1971
      assert result.right.defence.survived < floor(1930 / result.right.defence.taken)
    end
  end

  test "Coal Stoker applies only tracked fire bonuses to cold and lightning" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      base = load(tree, "Warrior", "Warrior3", ~w(14960))
      stoker = load(tree, "Warrior", "Warrior3", ~w(14960 57959))

      for kind <- ~w(cold lightning) do
        result = compare(base, stoker, %{"type" => kind, "resist" => "-20"})
        assert result.left.defence.resistances[kind] == -20
        assert result.right.defence.resistances[kind] == -16
      end
    end
  end

  test "Focus and quarterstaff modifiers apply only with the named item active" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      focus = item("base:Metadata/Items/Armours/Focii/FourFocus1", %{"shield" => 150})
      staff = item("base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1")
      nodes = ~w(33112 34316 22057)
      with_focus = load(tree, "Monk", nil, [], %{"off1" => focus, "body" => chest()}, nodes)
      assert with_focus.report.ratings.shield == 310
      assert with_focus.report.ratings.armour == 1000
      penalized = load(tree, "Sorceress", "Sorceress3", ~w(35880 20701), %{"off1" => focus}, ["33112"])
      # 150 base, then half bonuses from Instruments and 40% increased from Focus.
      assert penalized.report.ratings.shield == 105
      with_staff = load(tree, "Monk", nil, [], %{"main1" => staff, "body" => chest()}, nodes)
      assert with_staff.report.ratings.shield == 130
      assert with_staff.report.ratings.armour == 1300
    end
  end

  test "Heavy Armour converts the combined Strength requirements of equipped armour pieces" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)

      items = %{
        "helmet" => item("base:Metadata/Items/Armours/Helmets/FourHelmetStr2", %{"armour" => 80}),
        "gloves" => item("base:Metadata/Items/Armours/Gloves/FourGlovesStr2", %{"armour" => 38}),
        "boots" => item("base:Metadata/Items/Armours/Boots/FourBootsStr2", %{"armour" => 57})
      }

      items = Map.put(items, "body", item("base:Metadata/Items/Armours/BodyArmours/FourBodyStr1", %{"str" => 40}))
      before = load(tree, "Warrior", nil, [], items)
      fitted = load(tree, "Warrior", nil, [], items, ["59589"])
      assert map_size(before.items) == 4
      assert fitted.report.ratings.armour - before.report.ratings.armour == 78
    end
  end

  test "skill Life costs stay with each equipped side and share only in a rotation" do
    for v <- versions() do
      {:ok, tree} = Trees.fetch(v.revision)
      a = load(tree, "Witch", "Witch1", ~w(7793 18348))
      b = load(tree, "Witch", "Witch1", ~w(7793 18348 8854 46644))
      left = put_in(a.cost.life, ["First aura"])
      right = put_in(b.cost.life, ["Second aura"])
      params = %{"reserved" => "101", "other_reserved" => "41"}

      for mode <- [:change, :sets] do
        assert {:ok, result} = Combat.compare(left, right, mode, params)
        assert result.left.defence.life == 1166
        assert result.right.defence.life == 832
        assert result.right.defence.reserved == 472
        assert Enum.any?(result.fields, &(&1.key == :other_reserved and &1.value == 41))
      end

      assert {:ok, rotation} = Combat.compare(left, right, :rotation, params)
      assert rotation.left.defence.life == 772
      assert rotation.right.defence.life == 772
      refute Enum.any?(rotation.fields, &(&1.key == :other_reserved))

      missing = compare(left, right, %{"reserved" => "101"})
      assert missing.right.defence.life == 873
      assert missing.right.defence.provisional =~ "reserved Life"
      assert {:error, {:field, "Left · reserved Life"}} = Combat.compare(left, right, :sets, %{"reserved" => "1267"})
    end
  end
end
