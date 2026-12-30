defmodule Yap.Explore.ProgressionConditionsTest do
  use Yap.DataCase, async: false
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  alias Yap.{Explore, Gear, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.Synergies.Evidence
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    %{scope: user_scope_fixture(), tree: tree}
  end

  defp skill(name), do: %{"id" => "SkillGem" <> name, "set" => "1", "supports" => []}

  defp plan(tree, class, skills) do
    Map.merge(Plan.new(tree, class, false), %{"gem_revision" => shadow()["gem_revision"], "skills" => skills})
  end

  defp equip(scope, ws, slot, id) do
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(id), slot, :current, String.last(slot)})
    ws
  end

  test "a gated support does not remove a working poison link or its later upgrade", %{scope: scope} do
    links = ~w(SupportGemDeadlyPoisonTwo SupportGemComboFinisher)

    for supports <- [links, Enum.reverse(links)] do
      row = %{skill("ViperStrike") | "supports" => supports}
      ws = workspace(scope, Map.put(shadow([]), "skills", [row]))
      assert {:ok, guide} = Explore.progression(scope, ws, :current)

      assert Enum.map(guide.stages, &{&1.level, hd(&1.snapshot["skills"])["supports"]}) == [
               {12, ["SupportGemDeadlyPoison"]},
               {36, ["SupportGemDeadlyPoison"]},
               {68, ["SupportGemDeadlyPoisonTwo"]}
             ]

      assert guide.target["skills"] == [row]
      assert {:ok, _} = Explore.insert_progression(scope, ws, guide, %{0 => "First", 1 => "Second", 2 => "Third"}, 0)
    end
  end

  test "a Spirit reservation cannot replace the opener for a fuel or corpse skill", %{scope: scope, tree: tree} do
    for {consumer, opener, need} <- [
          {"Incinerate", "Spark", "fuel"},
          {"DetonateDead", "Spark", "corpse"},
          {"ProfaneRitual", "Spark", "corpse"},
          {"WyvernDevour", "LunarAssault", "Cullable"}
        ] do
      rows = [skill("GhostDance"), skill(consumer)]
      ws = workspace(scope, plan(tree, "Witch", rows))
      assert {:ok, guide} = Explore.progression(scope, ws, :current)
      final = List.last(guide.stages).snapshot
      assert final["skills"] == [skill(opener) | rows]
      assert final["notes"] =~ need
      assert guide.target["skills"] == rows

      ws = equip(scope, ws, "main1", final["gear"]["main1"]["item"])
      assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
      assert Enum.any?(check.reviews, &String.contains?(&1, need))
    end
  end

  test "Snap can target a Frostbolt and does not inherit Elemental Sundering's pulse", %{scope: scope, tree: tree} do
    rows = [skill("Frostbolt"), skill("ColdSnap")]
    ws = workspace(scope, plan(tree, "Witch", rows))
    assert {:ok, guide} = Explore.progression(scope, ws, :current)
    [first, second | _] = guide.stages
    assert first.snapshot["notes"] =~ "Snap · Target a Frostbolt"
    refute first.snapshot["notes"] =~ "pulse"
    assert second.snapshot["skills"] == rows
    assert second.snapshot["notes"] =~ "Cast Snap on a Frostbolt"
    refute second.snapshot["notes"] =~ "pulse"

    ws = equip(scope, ws, "main1", second.snapshot["gear"]["main1"]["item"])
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert check.reviews == []

    separate = [%{skill("Frostbolt") | "set" => "2"}, skill("ColdSnap")]
    ws = workspace(scope, plan(tree, "Witch", separate))
    assert {:ok, check} = Explore.transition(scope, ws, :current, :current, "1")
    assert Enum.any?(check.reviews, &String.contains?(&1, "Set I · Snap"))

    ws = workspace(scope, plan(tree, "Huntress", [skill("ElementalSundering")]))
    assert {:ok, guide} = Explore.progression(scope, ws, :current)
    assert List.last(guide.stages).snapshot["notes"] =~ "initial pulse deals no damage"
  end

  test "a Monk builds Combo with a usable Strike before Tempest Bell", %{scope: scope, tree: tree} do
    [bell, ice] = Enum.map(~w(TempestBell IceStrike), &skill/1)
    ws = workspace(scope, plan(tree, "Monk", [bell, ice]))
    assert {:ok, guide} = Explore.progression(scope, ws, :current)
    [first, second | _] = guide.stages
    assert first.snapshot["skills"] == [skill("KillingPalm"), bell]
    assert first.snapshot["notes"] =~ "Killing Palm"
    assert first.snapshot["notes"] =~ "Combo"
    assert second.snapshot["skills"] == [ice, bell]
    assert second.snapshot["notes"] =~ "Ice Strike"
    assert guide.target["skills"] == [bell, ice]

    previous = %{"allocated" => %{}, "ascendancy" => nil, "title" => "Before"}

    build =
      plan(tree, "Monk", [bell])
      |> Map.put("milestones", [previous, first.snapshot])
      |> Map.put("gear_revision", guide.gear_revision)

    ws = equip(scope, workspace(scope, build), "main1", first.snapshot["gear"]["main1"]["item"])
    assert {:ok, check} = Explore.transition(scope, ws, 0, :current, "1")
    assert check.status == :review
    assert Enum.any?(check.reviews, &String.contains?(&1, "Combo"))
    assert {:ok, valid} = Explore.transition(scope, ws, 0, 1, "1")
    assert valid.reviews == []
    assert valid.status == :ready
  end

  test "Glory skills cannot be their own opening attack", %{scope: scope, tree: tree} do
    hammer = skill("HammerOfTheGods")
    ws = workspace(scope, plan(tree, "Warrior", [hammer]))
    assert {:ok, guide} = Explore.progression(scope, ws, :current)
    late = List.last(guide.stages).snapshot
    assert [opener, ^hammer] = late["skills"]
    assert opener["id"] == "SkillGemRollingSlam"
    refute late["notes"] =~ "Start with Hammer"
    assert late["notes"] =~ "Glory"
  end

  test "the riposte path keeps a Parry source for Frenzied Riposte and checks it on the active set", %{
    scope: scope,
    tree: tree
  } do
    {:ok, draft} = Draft.open(scope, "Huntress", tree.revision)
    {:ok, draft} = Draft.change(scope, draft, {:settings, %{"mechanic" => "skill:twister", "scenario" => "boss"}})
    assert {:ok, result} = CharacterPlan.generate(scope, draft)
    choice = Enum.find(result.choices, &(&1.sequence.id == :riposte))
    assert {:ok, guide} = CharacterPlan.progression(scope, choice)
    {:ok, gear} = Gear.fetch(guide.gear_revision)

    for %{snapshot: stage, links: limit} <- guide.stages do
      links = hd(stage["skills"])["supports"]
      assert "SupportGemRetort" in links
      assert "SupportGemLunarBombardment" in links == limit >= 2
      assert stage["gear"]["off1"]
      {:ok, shield} = Yap.Calculations.Equipment.describe(gear, stage["gear"]["off1"]["item"])
      assert Evidence.grants_parry?(shield)
      assert stage["notes"] =~ "Parry"
      assert stage["notes"] =~ "Frenzied Riposte"
      assert stage["notes"] =~ "Whirling Slash"
    end

    first = hd(guide.stages).snapshot
    ws = workspace(scope, plan(tree, "Huntress", first["skills"]))
    ws = equip(scope, ws, "main1", first["gear"]["main1"]["item"])
    assert {:ok, blocked} = Explore.transition(scope, ws, :current, :current, "1")
    assert blocked.status == :wait
    assert Enum.any?(blocked.after.blockers, &(&1 =~ "Frenzied Riposte" and &1 =~ "Parry"))
    shield = first["gear"]["off1"]["item"]
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(shield), "off1", :current, "1"})
    assert {:ok, suggested} = Explore.transition(scope, ws, :current, :current, "1")
    assert suggested.after.blockers == []
    assert [%{slot: "off1", item: ^shield}] = suggested.after.swaps
    ws = equip(scope, ws, "off1", shield)
    assert {:ok, valid} = Explore.transition(scope, ws, :current, :current, "1")
    assert valid.after.blockers == []
  end

  test "a newly acquired Queen’s Procession requires checking the Ritual unlock", %{scope: scope, tree: tree} do
    {:ok, draft} = Draft.open(scope, "Huntress", tree.revision)
    {:ok, draft} = Draft.change(scope, draft, {:settings, %{"mechanic" => "grant:Huntress3:38813"}})
    assert {:ok, %{choices: [choice]}} = CharacterPlan.generate(scope, %{draft | ritual_unlocked: true})
    assert {:ok, guide} = CharacterPlan.progression(scope, choice)
    grant = Enum.find(guide.stages, & &1.snapshot["allocated"]["38813"]).snapshot
    assert grant["notes"] =~ "Ritual"

    build =
      Plan.new(tree, "Huntress", false)
      |> Map.put("milestones", [grant])
      |> Map.put("gear_revision", guide.gear_revision)

    ws = workspace(scope, build)
    assert {:ok, check} = Explore.transition(scope, ws, :current, 0, "1")
    assert check.status == :review
    assert Enum.any?(check.reviews, &String.contains?(&1, "Ritual"))
    assert {:ok, unchanged} = Explore.transition(scope, ws, 0, 0, "1")
    refute Enum.any?(unchanged.reviews, &String.contains?(&1, "Ritual"))
  end

  test "a passive weapon grant gets a compatible hand even when a spell would prefer a wand", %{tree: tree} do
    for skills <- [[], ["SkillGemSpark"]] do
      scope = user_scope_fixture()
      {:ok, draft} = Draft.open(scope, "Warrior", tree.revision)
      {:ok, draft} = Draft.change(scope, draft, {:settings, %{"mechanic" => "grant:Warrior3:47184"}})
      assert {:ok, %{choices: [choice | _]}} = CharacterPlan.generate(scope, %{draft | skills: skills})
      assert {:ok, guide} = CharacterPlan.progression(scope, choice)
      {:ok, picker} = Gear.Picker.fetch(tree.version, guide.gear_revision)
      mid = Enum.find(guide.stages, & &1.snapshot["allocated"]["47184"]).snapshot
      assert mid["gear"]["main1"]
      assert picker.items[mid["gear"]["main1"]["item"]].class not in ["Wand", "Bow", "Sceptre"]
      assert mid["notes"] =~ "Manifest Weapon"
      assert Enum.map(mid["skills"] || [], & &1["id"]) == skills
      starter = %{"allocated" => %{}, "title" => "Before", "ascendancy" => nil}
      build = choice.plan |> Map.put("id", Ecto.UUID.generate()) |> Map.put("milestones", [starter])
      ws = equip(scope, workspace(scope, build), "main1", "base:Metadata/Items/Weapons/OneHandWeapons/Wands/FourWand1")
      assert {:ok, check} = Explore.transition(scope, ws, 0, :current, "1")
      assert check.after.swaps == []
      assert check.status == :wait
      assert Enum.any?(check.after.blockers, &String.contains?(&1, "Manifest Weapon"))
      ws = equip(scope, ws, "main2", mid["gear"]["main1"]["item"])
      assert {:ok, checked} = Explore.transition(scope, ws, 0, :current, "1")
      refute Enum.any?(checked.after.blockers, &String.contains?(&1, "Manifest Weapon"))
    end
  end
end
