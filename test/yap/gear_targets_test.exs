defmodule Yap.GearTargetsTest do
  use Yap.DataCase, async: true
  alias Yap.{Builds, Calculations, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Gear.Picker
  import Yap.UsersFixtures

  @bow "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
  @rare %{"item" => @bow, "stats" => ["LocalIncreasedAttackSpeed"]}
  @unique %{"item" => "unique:214", "importance" => "essential", "interim" => @rare}
  @quiver %{"item" => "type:Quiver", "stats" => ["LightningDamage", "Dexterity"]}
  @ring %{"item" => "type:Ring", "stats" => ["IncreasedLife", "FireResistance"]}
  @gear %{"main1" => @unique, "off1" => @quiver, "ring1" => @ring, "ring2" => @ring}

  setup do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    revision = Gear.latest()["1.0.1"]
    {:ok, picker} = Picker.fetch(tree.version, revision)

    step = %{
      "ascendancy" => nil,
      "allocated" => %{},
      "title" => "Act 2",
      "gear" => %{"main1" => @rare},
      "notes" => "Private"
    }

    plan =
      Map.merge(Plan.new(tree, "Ranger", false), %{"gear_revision" => revision, "gear" => @gear, "milestones" => [step]})

    %{tree: tree, revision: revision, picker: picker, plan: plan}
  end

  test "stat priorities distinguish prefix and suffix versions of the same effect", %{picker: picker} do
    for {id, item} <- picker.items do
      names = Map.values(item.stats)
      assert length(names) == length(Enum.uniq(names)), "duplicate priorities on #{id}"
    end

    ring = picker.items["type:Ring"].stats
    assert ring["ItemFoundRarityIncrease"] == "Increased Rarity of Items found (suffix)"
    assert ring["ItemFoundRarityIncreasePrefix"] == "Increased Rarity of Items found (prefix)"
  end

  test "only pinned targets survive private saves, sharing and copying", %{plan: plan, revision: revision, tree: tree} do
    owner = user_scope_fixture()
    assert {:ok, 1} = Builds.save(owner, plan)
    assert {:ok, 1} = Builds.save(owner, plan)
    saved = Builds.load(owner, plan["id"])
    assert saved["gear"] == @gear
    assert saved["gear_revision"] == revision
    assert {:ok, token} = Builds.share(owner, plan["id"], 1)
    view = Builds.shared(nil, token)
    assert view["gear"] == @gear
    assert hd(view["milestones"])["gear"] == %{"main1" => @rare}
    refute hd(view["milestones"])["notes"]
    assert {:ok, _} = Builds.share_device(nil, saved["id"], saved)
    assert {:ok, _} = Plan.validate(tree, view)
    assert {:ok, 1} = Builds.save(owner, %{view | "id" => Ecto.UUID.generate(), "sequence" => 0})
    assert {:ok, 2} = Builds.save(owner, Map.delete(saved, "gear"))
    assert Builds.load(owner, plan["id"])["gear_revision"] == revision
    assert {:ok, 3} = Builds.save(owner, saved |> Map.drop(~w(gear gear_revision milestones)) |> Map.put("sequence", 2))
    assert {:ok, input} = Calculations.prepare(plan, revision, milestone: 0)
    assert input.gear_revision == revision
    assert input.passives == %{}
  end

  test "pins are required exactly when some state uses equipment", %{plan: plan, tree: tree} do
    assert {:ok, _} = Plan.validate(tree, Map.delete(plan, "gear"))
    assert {:ok, _} = Plan.validate(tree, Map.delete(plan, "milestones"))

    for draft <- [
          Map.drop(plan, ~w(gear milestones)),
          Map.delete(plan, "gear_revision"),
          Map.drop(plan, ~w(gear gear_revision)),
          Map.put(plan, "gear_revision", Gear.latest()["1.0.0"]),
          Map.put(plan, "gear_revision", nil),
          Map.put(plan, "gear_revision", String.duplicate("0", 64)),
          Map.put(plan, "milestones", [%{"title" => "Bad", "gear" => @gear, "gear_revision" => plan["gear_revision"]}])
        ] do
      assert {:error, :invalid} = Plan.validate(tree, draft)
    end
  end

  test "validates primary, interim, slot and exact stat pool for every capture", %{tree: tree, plan: plan} do
    for gear <- [
          nil,
          %{},
          [],
          %{"hand" => @rare},
          %{"off2" => @rare},
          %{"main2" => @quiver},
          %{"ring1" => @unique},
          %{"boots" => %{"item" => "type:Ring", "stats" => []}},
          %{"main1" => %{"item" => "unique:214", "stats" => []}},
          %{"main1" => Map.put(@unique, "notes", "hidden")},
          %{"main1" => Map.put(@unique, "importance", "whatever")},
          %{"main1" => Map.put(@unique, "interim", @quiver)},
          %{"main1" => Map.put(@unique, "interim", %{"item" => "unique:214"})},
          %{"main1" => Map.put(@unique, "interim", @unique)},
          %{"main1" => Map.put(@rare, "stats", ["IncreasedLife"])},
          %{"main1" => Map.put(@rare, "stats", List.duplicate("LocalIncreasedAttackSpeed", 2))},
          %{"main1" => Map.put(@rare, "item", "__proto__")},
          %{"main1" => Map.put(@rare, "stats", "bad")},
          %{"main1" => Map.put(@rare, "interim", @rare)},
          %{"main3" => @rare},
          %{"off3" => @quiver}
        ] do
      assert {:error, :invalid} = Plan.validate(tree, %{plan | "gear" => gear})
      step = Map.put(hd(plan["milestones"]), "gear", gear)
      assert {:error, :invalid} = Plan.validate(tree, %{plan | "milestones" => [step]})
    end
  end

  test "the third set is available only in the states that unlocked it", %{tree: tree, plan: plan} do
    third = %{
      "allocated" => %{"34463" => true, "50042" => true},
      "ascendancy" => "Duelist1",
      "gear" => %{"main3" => @unique, "off3" => @quiver}
    }

    draft = Map.merge(%{plan | "class" => "Duelist"}, third)
    assert {:ok, _} = Plan.validate(tree, draft)
    captured = %{plan | "class" => "Duelist", "milestones" => [Map.put(third, "title", "Later")]}
    assert {:ok, _} = Plan.validate(tree, captured)
    assert {:error, :invalid} = Plan.validate(tree, Map.put(captured, "gear", third["gear"]))
  end

  test "bounded picker results distinguish variants and don't leak calculation inputs", %{picker: picker} do
    params = %{"slot" => "main1", "query" => "", "kind" => "all", "offset" => 0}
    assert %{items: first, total: total} = Picker.search(picker, params)
    assert length(first) == 30
    assert total > 30
    assert Enum.all?(first, &is_binary(&1.icon))
    assert picker.items["type:Bow"].summary.icon == picker.items[@bow].summary.icon
    refute picker.items["type:Bow"].summary.icon == picker.items["type:Quiver"].summary.icon
    assert %{items: next} = Picker.search(picker, %{params | "offset" => 30})
    assert first -- next == first
    assert [%{id: "unique:214", name: "Widowhail"}] = Picker.search(picker, %{params | "query" => " WIDOW "}).items
    assert [] = Picker.search(picker, %{params | "query" => "Widowhail", "slot" => "off2"}).items
    items = Picker.search(picker, %{params | "query" => "Guiding Palm", "kind" => "unique"}).items
    palms = Enum.filter(items, &(&1.name == "Guiding Palm"))
    assert length(Enum.uniq_by(palms, & &1.detail)) == 3
    assert Enum.sort(Enum.map(palms, & &1.variant)) == ["Variant 1", "Variant 2", "Variant 3"]
    assert length(Enum.uniq_by(palms, & &1.icon)) == 3
    assert Enum.all?(palms, &(&1.detail =~ "Unverified base"))
    assert %{error: :invalid} = Picker.details(picker, %{"items" => List.duplicate(@bow, 65)})
    assert %{error: :invalid} = Picker.search(picker, %{params | "offset" => -1})
    source = Gear.latest()["1.0.0"]
    reply = Picker.details(picker, %{"items" => [@bow, "unique:214", "type:Boots", "absent"], "from" => source})
    assert reply.items[@bow].stats["LocalIncreasedAttackSpeed"] =~ "Attack Speed"
    assert reply.items["type:Boots"].stats["MovementVelocity"] =~ "Movement Speed"
    assert reply.items["unique:214"].name == "Widowhail"
    assert reply.items["absent"] == nil

    for key <- ~w(mods pools properties passives tags visual_id repoe_revision required_level) do
      refute JSON.encode!(reply) =~ ~s("#{key}")
    end
  end

  test "item descriptions include only verified grant text from the same version" do
    for {patch, revision} <- Gear.latest() do
      {:ok, picker} = Picker.fetch(patch, revision)
      %{items: items} = Picker.details(picker, %{"items" => ~w(unique:208 unique:323 unique:464 unique:485)})
      effect = "Grants Skill: Level (1-20) Mana Drain"
      assert %{^effect => "Mana Drain\nLeech Mana" <> _} = items["unique:208"].effect_tips
      assert %{"Grants Skill: Parry" => "Parry\nReady your Sword" <> _} = items["unique:464"].effect_tips
      assert %{"Grants Skill: Parry" => "Parry\nReady your Buckler" <> _} = items["unique:323"].effect_tips
      assert %{"100% increased Parry Damage" => "Parry\nReady your Buckler" <> _} = items["unique:323"].effect_tips
      refute Map.has_key?(items["unique:323"].effect_tips, "Parrying applies 10 Stacks of Critical Weakness")

      # This grant has no skill description. The boots themselves explain
      # exactly how to charge and trigger it in each catalogue.
      boots = items["unique:485"]
      tip = boots.effect_tips["Grants Skill: Level (1-20) Mountain's Wake"]
      assert tip =~ "Mountain's Wake\nGain 1 Crushing Pressure"
      assert tip =~ "Consume 1 Crushing Pressure to Trigger Mountain's Wake"
      refute tip =~ "maximum Life"
      assert boots.effect_tips[List.last(boots.effects)] == tip
      refute Map.has_key?(picker.items["unique:208"].summary, :effect_tips)
      refute JSON.encode!(items) =~ "weapon_restrictions"
    end
  end

  test "one-handed unique swords remain available before a base is verified", %{picker: picker} do
    for id <- ["unique:459", "unique:511"] do
      item = picker.items[id]
      assert "off1" in item.slots
      assert item.summary.detail =~ "Unverified base"
    end

    assert picker.items["unique:462"].slots == ~w(main1 main2 main3)
  end

  test "export uses distinct Words keys and leaves shared unique names for text hints" do
    revisions = Gear.latest()

    for patch <- ~w(1.0.0 1.0.1) do
      revision = Map.fetch!(revisions, patch)
      {:ok, pinned} = Picker.fetch(patch, revision)
      keys = ["unique:214", "unique:93", "unique:364", "unique:365", "type:Ring", @bow]
      %{items: items} = Picker.details(pinned, %{"items" => keys})

      assert items["unique:214"].unique_name == "Widowhail"
      assert %{name: "Pledge of Absolution", unique_name: "Aerisvane's Wings"} = items["unique:93"]
      refute Map.has_key?(pinned.items["unique:93"].summary, :unique_name)

      for key <- ["unique:364", "unique:365", "type:Ring", @bow] do
        refute Map.has_key?(items[key], :unique_name)
      end
    end
  end

  test "search includes the item type when a unique has a specific base name", %{picker: picker} do
    params = %{"slot" => "main1", "query" => "One Hand Mace", "kind" => "unique", "offset" => 0}
    assert Enum.any?(Picker.search(picker, params).items, &(&1.name == "Mjölner"))
    assert [] == Picker.search(picker, %{params | "query" => "Two Hand Mace Mjölner"}).items
  end

  test "Enter selects a matching name before a subtitle and tolerates punctuation and accents", %{picker: picker} do
    params = %{"slot" => "ring1", "query" => " GOLD   ring ", "kind" => "all", "offset" => 0}
    assert [%{name: "Gold Ring"} | others] = Picker.search(picker, params).items
    assert Enum.any?(others, &(&1.name == "Andvarius"))
    assert [%{name: "Berek's Grip"} | _] = Picker.search(picker, %{params | "query" => "bereks grip"}).items
    assert [%{name: "Mjölner"} | _] = Picker.search(picker, %{params | "query" => "mjolner", "slot" => "main1"}).items
    assert [%{name: "Ring"}, %{name: "Any Ring"} | _] = Picker.search(picker, %{params | "query" => "ring"}).items
  end

  test "a moved Gear baseline survives account and guide round trips", %{plan: plan, tree: tree} do
    later = Map.put(hd(plan["milestones"]), "title", "Later")
    plan = plan |> Map.update!("milestones", &(&1 ++ [later])) |> Map.put("gear_baseline", 1)
    owner = user_scope_fixture()
    assert {:ok, 1} = Builds.save(owner, plan)
    assert %{"gear_baseline" => 1} = Builds.load(owner, plan["id"])
    assert {:ok, token} = Builds.share(owner, plan["id"], 1)
    assert %{"gear_baseline" => 1} = Builds.shared(nil, token)
    assert {:ok, %{"gear_baseline" => 0}} = Plan.validate(tree, %{plan | "gear_baseline" => 0})

    moved = %{plan | "milestones" => Enum.reverse(plan["milestones"]), "gear_baseline" => 2, "sequence" => 1}
    assert {:ok, 2} = Builds.save(owner, moved)
    assert %{"gear_baseline" => 2} = Builds.load(owner, plan["id"])
    assert {:ok, token} = Builds.share(owner, plan["id"], 2)
    assert %{"gear_baseline" => 2} = Builds.shared(nil, token)

    for bad <- [-1, 3, "1", 1.5, nil] do
      assert {:error, :invalid} = Plan.validate(tree, %{plan | "gear_baseline" => bad})
    end

    for empty <- [Map.delete(plan, "milestones"), %{plan | "milestones" => []}], baseline <- [0, 1] do
      assert {:error, :invalid} = Plan.validate(tree, %{empty | "gear_baseline" => baseline})
    end

    empty =
      plan
      |> Map.drop(~w(gear gear_revision))
      |> Map.update!("milestones", fn steps -> Enum.map(steps, &Map.delete(&1, "gear")) end)

    assert {:ok, %{"gear_baseline" => 1}} = Plan.validate(tree, empty)
  end
end
