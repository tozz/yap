defmodule Yap.StashTest do
  use Yap.DataCase, async: true
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Builds, Explore, Stash}
  alias Yap.Explore.Collection
  alias Yap.Stash.Paste

  setup do
    scope = user_scope_fixture()
    {:ok, %{rows: [], catalogues: catalogues}} = Stash.open(scope)
    %{scope: scope, pin: Enum.find(catalogues, &(&1.patch == "1.0.1")), oldest: List.last(catalogues)}
  end

  test "a standalone spare is visible only to the owner and matching Gear version", %{
    scope: scope,
    pin: pin,
    oldest: old
  } do
    assert {:error, :unavailable} = Stash.open(nil)
    other = user_scope_fixture()
    assert {:error, :unavailable} = Stash.change(other, pin, {:save, nil, item(dagger())})
    assert {:ok, id} = Stash.change(scope, pin, {:save, nil, measured_dagger(fire: {13, 37})})
    assert {:ok, %{rows: []}} = Stash.open(other)
    assert {:ok, old_id} = Stash.change(scope, old, {:save, nil, item(ring())})
    assert {:ok, %{rows: rows}} = Stash.open(scope)
    assert length(rows) == 2
    assert [%{id: ^old_id}] = Stash.filter(rows, %{Stash.filters() | "gear" => old.revision})
    assert [%{id: ^id}] = Stash.filter(rows, %{Stash.filters() | "query" => "fire dagger", "kind" => "base"})
    assert [%{id: ^id}] = Stash.filter(rows, %{Stash.filters() | "slot" => "off1"})
    assert [] == Builds.list(scope)
    ws = workspace(scope)
    assert Map.keys(ws.items) == [id]
    assert ws.slots == %{}
    assert {:ok, updated} = Explore.change(scope, ws, {:equip, id, "main1", :current, "1"})
    assert updated.slots == %{"main1" => id}
  end

  test "editing a copy updates all users of that copy without changing any guide", %{scope: scope} do
    a = workspace(scope)
    {:ok, a} = Explore.change(scope, a, {:save, nil, item(dagger()), "main1", :current, "1"})
    id = a.slots["main1"]
    {:ok, _} = Explore.change(scope, a, {:equip, id, "main2", :current, "2"})
    b = workspace(scope, Map.put(shadow(), "name", "Another"))
    {:ok, b} = Explore.change(scope, b, {:equip, id, "off1", :current, "1"})

    assert {:ok, %{rows: [%{pin: pin, used: used}]}} = Stash.open(scope)
    assert Enum.sort(Enum.map(used, & &1.slot)) == ~w(main1 main2 off1)
    assert {:error, :equipped} = Stash.change(scope, pin, {:delete, id})
    assert {:error, :invalid} = Stash.change(scope, pin, {:save, id, item(ring())})
    assert {:ok, ^id} = Stash.change(scope, pin, {:save, id, item(dagger(), %{"life" => 42})})
    assert {:error, :stale} = Explore.change(scope, b, {:level, 67})

    for plan <- [a.plan, b.plan] do
      {:ok, state} = Explore.open(scope, plan["id"])
      assert state.items[id]["rolls"]["life"] == 42
      assert state.plan == plan
    end

    assert {:error, :stale} = Stash.change(scope, pin, {:release, id})
    {:ok, %{rows: [row]}} = Stash.open(scope)
    assert {:ok, ^id} = Stash.change(scope, row.pin, {:release, id})
    {:ok, %{rows: [spare]}} = Stash.open(scope)
    assert spare.used == []
    assert {:ok, ^id} = Stash.change(scope, spare.pin, {:delete, id})

    for plan <- [a.plan, b.plan] do
      {:ok, state} = Explore.open(scope, plan["id"])
      assert state.items == %{}
      assert state.slots == %{}
      assert state.plan == plan
    end
  end

  test "cannot change an unknown or invalid item or bypass the limit", %{scope: scope, pin: pin} do
    assert {:error, :invalid} = Stash.change(scope, pin, {:save, "not-mine", item(dagger())})
    assert {:error, :invalid} = Stash.change(scope, pin, {:save, nil, item("type:Dagger")})
    assert {:error, :invalid} = Stash.change(scope, pin, {:save, nil, item("unique:97", %{"attack_speed" => 9})})
    {:ok, entry} = Yap.Gear.fetch(pin.revision)
    {:ok, stored} = Yap.Calculations.Equipment.validate(entry, item(dagger()))
    items = Map.new(1..Collection.limit(), fn _ -> {Ecto.UUID.generate(), stored} end)
    original = Collection.load(scope, %{"gear_revision" => pin.revision})
    {:ok, _} = Collection.store(scope, %{original | items: items})
    {:ok, %{rows: [row | _]}} = Stash.open(scope)
    assert {:error, :full} = Stash.change(scope, row.pin, {:save, nil, item(dagger())})
    assert {:ok, _} = Stash.change(scope, row.pin, {:save, row.id, item(dagger(), %{"life" => 0})})
  end

  test "a pasted mace or gloves retain the measured role modifier, including advanced ranges", %{pin: pin} do
    for roll <- ["+2", "+2(2-3)"] do
      text = """
      Item Class: Two Hand Maces
      Rarity: Unique
      Tidebreaker
      Pointed Maul
      --------
      #{roll} to Level of all Melee Skills
      +26 to Intelligence
      """

      assert {:ok, %{item: %{id: "unique:334"}, data: data}} = Paste.read(pin, text)
      assert data["rolls"] == %{"int" => 26, "melee_ranks" => 2}
    end

    for roll <- ["17", "17(10-20)"] do
      text = """
      Item Class: Gloves
      Rarity: Unique
      Caged Mammoth
      Titan Mitts
      --------
      Aftershocks of Slam skills have #{roll}% chance to create Jagged Ground
      """

      assert {:ok, %{item: %{id: "unique:517"}, data: data}} = Paste.read(pin, text)
      assert data["rolls"] == %{"ground_chance" => 17}
    end
  end

  test "a pasted unique uses only the allowed displayed measurements", %{pin: pin, scope: scope} do
    text = """
    Item Class: Gloves
    Rarity: Unique
    Plaguefinger
    Gauze Wraps
    --------
    Quality: +20%
    Evasion Rating: 45 (augmented)
    Energy Shield: 15 (augmented)
    --------
    Requirements:
    Level: 34
    --------
    Item Level: 82
    --------
    40% increased Evasion and Energy Shield
    6% increased Attack Speed
    25% chance to Poison on Hit
    """

    assert {:ok, %{item: %{id: "unique:97"}, data: data}} = Paste.read(pin, text)
    assert data["rolls"] == %{"attack_speed" => 6, "poison_chance" => 25, "evasion" => 45, "shield" => 15}
    assert data["required_level"] == 34
    assert {:ok, _} = Stash.change(scope, pin, {:save, nil, Map.put(data, "item", "unique:97")})
    {:ok, %{rows: [row]}} = Stash.open(scope)
    assert row.missing == []
    assert Stash.filter([row], %{Stash.filters() | "kind" => "unique", "query" => "poison attack speed"}) == [row]
    assert Stash.filter([row], %{Stash.filters() | "status" => "missing"}) == []
    assert {:error, :unknown} = Paste.read(pin, String.replace(text, "Gauze Wraps", "Wrong Base"))
  end

  test "pasted companion equipment preserves the displayed damage and conditional Mark roll", %{pin: pin} do
    sceptre = """
    Item Class: Sceptres
    Rarity: Unique
    Sylvan's Effigy
    Stoic Sceptre
    --------
    Spirit: 159 (augmented)
    --------
    Companions deal 84(50-100)% increased damage to your Marked targets
    +9 to all Attributes
    """

    assert {:ok, %{data: data}} = Paste.read(pin, sceptre)
    assert data["rolls"] == %{"spirit" => 159, "all" => 9, "marked_companion_damage" => 84}

    hammer = """
    Item Class: Two Hand Maces
    Rarity: Unique
    The Hammer of Faith
    Giant Maul
    --------
    Physical Damage: 429-644 (augmented)
    --------
    313% increased Physical Damage
    +10% to all Elemental Resistances
    """

    assert {:ok, %{data: data}} = Paste.read(pin, hammer)
    assert data["damage"] == %{"physical" => %{"min" => 429, "max" => 644}}
    assert data["rolls"] == %{}
  end

  test "magic item names can include the base's prefix and suffix without inferring rolls", %{pin: pin} do
    text = fn name -> "Item Class: Daggers\nRarity: Magic\n#{name}\n--------\nPhysical Damage: 3-17" end

    for name <- ["Glass Shank", "Heavy Glass Shank", "Glass Shank of the Fox", "Amazon’s Glass Shank of the Fox"] do
      assert {:ok, %{item: %{id: id}, data: data}} = Paste.read(pin, text.(name))
      assert id == dagger()
      assert data["rolls"] == %{}
      assert data["damage"] == measured_dagger(physical: {3, 17})["damage"]
    end

    for name <- ["HeavyGlass Shank", "Unknown Glass Shank", "Glass Shank of Unknown", "Gauze Wraps"] do
      assert {:error, :unknown} = Paste.read(pin, text.(name))
    end
  end

  test "pasted properties, modifiers and incomplete elemental ranges are kept separate", %{pin: pin} do
    text = """
    Rarity: Rare
    Knife Edge
    Glass Shank
    --------
    Physical Damage: 51-83 (augmented)
    Chaos Damage: 3-25
    --------
    +10 to Strength (implicit)
    +12 to Strength
    +10 to all Attributes
    +25% to Cold Resistance
    +5% to all Elemental Resistances
    +50 to maximum Life while moving
    Adds 5 to 9 Chaos Damage
    """

    assert {:ok, %{item: %{id: id}, data: data, notice: nil}} = Paste.read(pin, text)
    assert id == dagger()
    assert data["label"] == "Knife Edge"
    assert data["damage"] == measured_dagger(physical: {51, 83}, chaos: {3, 25})["damage"]
    assert data["rolls"] == %{"str" => 32, "dex" => 10, "int" => 10, "fire" => 5, "cold" => 30, "lightning" => 5}
    assert {:ok, %{data: %{"damage" => ranges}, notice: warning}} = Paste.read(pin, text <> "Elemental Damage: 2-4")
    assert ranges == %{}
    assert warning =~ "elemental"
    assert {:error, :format} = Paste.read(pin, text <> text)
    assert {:error, :format} = Paste.read(pin, String.duplicate("x", 8193))
  end

  test "paired resistance rolls stack with individual and all-element rolls on each ring variant", %{pin: pin} do
    for {pair, expected} <- [
          {"Fire and Cold", %{"fire" => 40, "cold" => 20, "lightning" => 6}},
          {"Fire and Lightning", %{"fire" => 40, "cold" => 6, "lightning" => 20}},
          {"Cold and Lightning", %{"fire" => 26, "cold" => 20, "lightning" => 20}}
        ] do
      copy = """
      Item Class: Rings
      Rarity: Rare
      Stone Circle
      Two-Stone Ring
      --------
      +14(12-16)% to #{pair} Resistances (implicit)
      +20(18-22)% to Fire Resistance
      +6% to all Elemental Resistances
      +30% to Fire and Cold Resistances while moving
      """

      assert {:choose, variants} = Paste.read(pin, copy)
      assert length(variants) == 3
      assert Enum.all?(variants, &(&1.data["rolls"] == expected))
    end
  end

  test "a stat value must be measured even when the item name also contains the stat", ctx do
    %{scope: scope, pin: pin} = ctx
    shield = "base:Metadata/Items/Armours/Shields/FourShieldStr13"
    assert {:ok, _} = Stash.change(scope, pin, {:save, nil, item(shield, %{"fire" => -200})})
    assert {:ok, %{rows: [row]}} = Stash.open(scope)
    assert row.item.name =~ "Shield"
    refute Map.has_key?(row.data["rolls"], "shield")
    assert [] == Stash.filter([row], %{Stash.filters() | "query" => "20 shield"})
    assert [row] == Stash.filter([row], %{Stash.filters() | "query" => "shield"})
    assert [row] == Stash.filter([row], %{Stash.filters() | "query" => "-200% to Fire Resistance"})
    assert [] == Stash.filter([row], %{Stash.filters() | "query" => "200% to Fire Resistance"})
  end

  test "an advanced copy uses actual rolled bonuses, named damage and the required level", %{pin: pin} do
    text = """
    Item Class: Crossbows
    Rarity: Rare
    Iron Thunder
    Alloy Crossbow
    --------
    Physical Damage: 46-117 (augmented)
    Lightning Damage: 3-29 (lightning)
    --------
    Requires: Level 54 (unmet), 28 Str, 28 Dex
    --------
    Item Level: 80
    --------
    +26(25-27) to Intelligence
    +3 to Intelligence (implicit)
    +12(10-15)% to Fire Resistance
    """

    assert {:ok, %{data: data, notice: nil}} = Paste.read(pin, text)
    assert data["required_level"] == 54
    assert data["rolls"] == %{"int" => 29, "fire" => 12}
    assert data["damage"] == measured_dagger(physical: {46, 117}, lightning: {3, 29})["damage"]

    assert {:ok, %{data: %{"damage" => damage}, notice: warning}} =
             Paste.read(pin, String.replace(text, "(lightning)", "(fire)"))

    assert damage == %{} and is_binary(warning)
  end

  test "recorded levels, known zeros and unknown requirements are consistent with the filters", %{
    scope: scope,
    pin: pin
  } do
    rolls = Map.new(~w(str dex int fire cold lightning chaos spirit life), &{&1, 0})
    assert {:ok, _} = Stash.change(scope, pin, {:save, nil, item(ring(), rolls)})
    {:ok, %{rows: [row]}} = Stash.open(scope)
    assert row.missing == ["Required level"]
    assert Stash.filter([row], %{Stash.filters() | "status" => "missing"}) == [row]
    assert Stash.filter([row], %{Stash.filters() | "query" => "fire resistance"}) == [row]
    {:ok, _} = Stash.change(scope, row.pin, {:save, nil, Map.put(item(dagger()), "required_level", 82)})
    {:ok, %{rows: rows}} = Stash.open(scope)
    assert [%{data: %{"required_level" => 82}}] = Stash.filter(rows, %{Stash.filters() | "query" => "level 82"})
    assert Stash.filter(rows, %{Stash.filters() | "query" => "level 1"}) == []
  end

  test "conflicting or unverifiable clipboard headers need a manual choice", %{pin: pin} do
    for text <- [
          "Rarity: Rare\nItem Class: Rings\nGlass Shank\n--------",
          "Rarity: Rare\nRarity: Unique\nGlass Shank\n--------",
          "Rarity: Normal\nGauze Wraps\nGlass Shank\n--------",
          "Rarity: Magic\nGauze Wraps\nGlass Shank\n--------",
          "Item Class: Daggers\nRarity: Unique\nMageblood\nGlass Shank\n--------\nPhysical Damage: 15-30",
          "Item Class: Daggers\nRarity: Unique\nPlaguefinger\nGauze Wraps\n--------",
          "Item Class: Rings\nItem Class: Gloves\nRarity: Unique\nPlaguefinger\nGauze Wraps\n--------"
        ] do
      assert {:error, _} = Paste.read(pin, text)
    end
  end

  test "conflicting displayed totals cannot silently replace earlier values", %{pin: pin} do
    for lines <- ["Energy Shield: 40\nEnergy Shield: 8", "Level: 20\nLevel: 5"] do
      assert {:error, _} = Paste.read(pin, "Rarity: Normal\nGauze Wraps\n--------\n" <> lines)
    end
  end

  test "clipboard class distinguishes identically named one and two handed bases", %{pin: pin} do
    body = "Rarity: Rare\nCheck\nEnergy Blade\n--------"
    assert {:choose, variants} = Paste.read(pin, body)
    assert {:ok, %{item: %{id: one}}} = Paste.read(pin, "Item Class: One Hand Swords\n" <> body)
    assert {:ok, %{item: %{id: two}}} = Paste.read(pin, "Item Class: Two Hand Swords\n" <> body)
    refute one == two
    assert Enum.sort(Enum.map(variants, & &1.item.id)) == Enum.sort([one, two])
    assert Enum.all?(variants, &(&1.data["label"] == "Check"))
  end

  test "variant names follow the exact skill snapshot without changing the guide picker", %{pin: pin} do
    alias Yap.{Gear, Gems, Repo}
    alias Yap.Gear.Picker
    id = "base:Metadata/Items/Weapons/OneHandWeapons/Sceptres/FourSceptre6c"
    {:ok, gear} = Gear.fetch(pin.revision)
    old = gear["repoe_revision"]
    snapshot = Repo.get!(Gems.Snapshot, old)
    revision = Base.encode16(:crypto.strong_rand_bytes(20), case: :lower)
    Repo.insert!(%{snapshot | revision: revision, published_at: DateTime.add(snapshot.published_at, 7200)}, log: false)
    {:ok, %{grants: [skill]}} = Yap.Calculations.Equipment.describe(gear, id)
    effects = Gems.Scaling.fetch(old, [skill])
    updated = put_in(effects, [skill, "effects", Access.at(0), "active_skill", "display_name"], "Revised skill")
    Gems.Scaling.install!(revision, updated)

    {:ok, explicit} = Picker.inventory(pin.patch, pin.revision, revision)
    {:ok, original} = Picker.inventory(pin.patch, pin.revision)
    {:ok, guide} = Picker.fetch(pin.patch, pin.revision)
    assert explicit.items[id].summary.variant =~ "Revised skill"
    assert original.items[id].summary.variant =~ "Purity of Lightning"
    refute guide.items[id].summary.variant =~ "Revised skill"
    refute guide.items[id].summary.variant =~ "Purity of Lightning"
  end

  test "search accepts Unicode nicknames and displayed ranges, signs and percentages", %{pin: pin, scope: scope} do
    raw =
      Map.merge(measured_dagger(physical: {36, 93}), %{
        "label" => "Queen’s–Mark",
        "required_level" => 81,
        "rolls" => %{"fire" => -7, "dex" => 0, "life" => 22, "str" => 50}
      })

    {:ok, _} = Stash.change(scope, pin, {:save, nil, raw})
    {:ok, %{rows: [row]}} = Stash.open(scope)

    for query <- [
          "Queen’s",
          "Queen’s–Mark",
          "Queens-Mark",
          "36–93 physical",
          "-7% fire",
          "−7% fire",
          "0 dex",
          "+22 life",
          "strength 50",
          "level 81"
        ] do
      assert [row] == Stash.filter([row], %{Stash.filters() | "query" => query})
    end

    for query <- ["7% fire", "22 str", "level 50", "level 8", "life 2", "50 dexterity"] do
      assert [] == Stash.filter([row], %{Stash.filters() | "query" => query})
    end

    {:ok, _} = Stash.change(scope, row.pin, {:save, nil, Map.put(raw, "label", "Life 2")})
    {:ok, %{rows: rows}} = Stash.open(scope)
    assert [%{data: %{"label" => "Life 2"}}] = Stash.filter(rows, %{Stash.filters() | "query" => "life 2"})
  end
end
