defmodule Yap.Explore.ChainPlanTest do
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.Builds
  alias Yap.Calculations.Chains
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.Draft
  import Yap.UsersFixtures
  import Yap.MechanicsFixtures, only: [versions: 0]

  setup do
    %{scope: user_scope_fixture()}
  end

  test "start at the Monk payoff and find the producers from the pinned export", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Monk", v.revision)
      {:ok, d} = Draft.change(scope, d, {:settings, %{"mechanic" => "grant:Monk3:34817"}})
      d = %{d | scenario: :boss}
      assert {:ok, %{choices: choices, issues: issues}} = CharacterPlan.generate(scope, d)
      assert choices != [], inspect(issues)
      first = hd(choices)
      assert first.sequence.topic == :decay
      assert first.plan["allocated"]["34817"]
      assert first.plan["allocated"]["34567"]
      assert first.equipment.ids["main1"] =~ "Dagger"
      assert Enum.map(first.plan["skills"], & &1["id"]) == ~w(SkillGemWhirlingBlades)
      assert Enum.map(first.sequence.steps, & &1.name) == ["Herald of Chayula", "Whirling Blades", "Dreamer's Wrath"]
      assert first.plan["notes"] =~ "living"
      assert {:ok, test} = CharacterPlan.combat(scope, first, %{"contacts" => "3"})
      assert test.right.output.bursts > 0
      assert test.right.output.first_burst == 2100
      assert {:ok, id} = CharacterPlan.save(scope, d, first, "Living target")
      assert Builds.load(scope, id)["notes"] == first.plan["notes"]
    end
  end

  test "start from a required bow and an attack rather than copying a character", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Ranger", v.revision)
      {:ok, d} = Draft.change(scope, d, {:rule, {:require, "unique:470"}})
      d = %{d | skills: ["SkillGemIceShot"], ascendancy: "Ranger1"}
      assert {:ok, %{choices: choices, issues: issues}} = CharacterPlan.generate(scope, d)
      assert choices != [], inspect(issues)
      first = hd(choices)
      assert first.equipment.ids["main1"] == "unique:470"
      assert first.sequence.topic == :vortex
      assert first.plan["notes"] =~ "Blazing Vortex"
      assert {:ok, replay} = CharacterPlan.combat(scope, first, %{})
      assert replay.right.output.first_copy == first.encounter.fight.normal.first_ms
      assert replay.right.output.attacks == first.encounter.fight.normal.attacks
      mirage = Enum.find(choices, &Map.has_key?(&1.plan["allocated"], "5817"))
      assert mirage, inspect(issues)
      assert mirage.plan["notes"] =~ "separately in Mirage Deadeye"
      assert length(mirage.plan["skills"]) == 1
      assert {:ok, test} = CharacterPlan.combat(scope, mirage, %{"hit_left" => "150", "copies" => "2"})
      assert test.right.output.copies > 0
      assert test.right.output.copies == test.right.output.interceptions
      assert test.right.output.allies != []
      assert test.right.output.total < test.left.output.total
      assert {:ok, single} = CharacterPlan.combat(scope, mirage, %{"hit_left" => "150", "copies" => "1"})
      assert single.right.output.total == test.right.output.total
      assert {:ok, _} = CharacterPlan.save(scope, d, first, "Vortex")
    end
  end

  test "neither a kill nor a return supplies the event" do
    attack = %{name: "Attack"}
    refute match?({:ok, _}, Chains.resolve(:decay, attack, available: [:hit, :kill]))
    refute match?({:ok, _}, Chains.resolve(:vortex, attack, available: [:return]))
  end

  test "a two-point Herald and a committed Deadeye distance choice use the right allowance", %{scope: scope} do
    {:ok, monk} = Draft.open(scope, "Monk", hd(versions()).revision)
    {:ok, monk} = Draft.change(scope, monk, {:settings, %{"mechanic" => "grant:Monk3:34817"}})
    assert {:ok, %{choices: [first | _]}} = CharacterPlan.generate(scope, %{monk | ascendancy_points: 2})
    assert first.budget.ascendancy == 2
    assert first.sequence.topic == :decay

    {:ok, ranger} = Draft.open(scope, "Ranger", hd(versions()).revision)
    {:ok, ranger} = Draft.change(scope, ranger, {:rule, {:require, "unique:470"}})
    fixed = %{ranger | skills: ["SkillGemIceShot"], ascendancy: "Ranger1", pins: %{"42416" => "59542", "5817" => true}}
    assert {:ok, %{choices: [first | _]}} = CharacterPlan.generate(scope, fixed)
    assert first.sequence.topic == :vortex
    assert first.budget.ascendancy == 8
    assert first.plan["allocated"]["42416"] == "59542"
    assert first.plan["allocated"]["12033"]
  end

  test "a utility cannot displace the attack supplying a required payoff", %{scope: scope} do
    for {class, target, attack} <- [
          {"Monk", "grant:Monk3:34817", "SkillGemWhirlingBlades"},
          {"Ranger", "grant:Ranger1:5817", "SkillGemIceShot"}
        ] do
      {:ok, d} = Draft.open(scope, class, hd(versions()).revision)
      {:ok, d} = Draft.change(scope, d, {:settings, %{"mechanic" => target}})

      {:ok, d} =
        if class == "Ranger" do
          Draft.change(scope, d, {:rule, {:require, "unique:470"}})
        else
          {:ok, d}
        end

      {:ok, d} = Draft.change(scope, d, {:skill, "SkillGemBlink"})
      assert {:ok, %{choices: [first | _]}} = CharacterPlan.generate(scope, d)
      assert first.sequence.id == attack
      if class == "Monk", do: refute(first.plan["allocated"]["31116"])
      assert Enum.map(first.plan["skills"], & &1["id"]) == [attack, "SkillGemBlink"]
    end
  end

  test "both releases distinguish player hits from conditional, proxy and ammunition parts" do
    for v <- versions() do
      revision = Yap.Gems.latest()[Yap.Gems.patch(v.version)]
      {:ok, %{"gems" => gems}} = Yap.Gems.fetch(revision)
      decay = Chains.discover(:decay, gems, revision, 100, ~w(SkillGemDuplicity SkillGemWyvernDevour))

      for key <- ~w(SkillGemShadowAssault SkillGemShadowExtraction) do
        assert Enum.any?(decay, &(&1.key == key and &1.repeated and &1.condition =~ "Shade"))
      end

      refute Enum.any?(decay, &(&1.key in ~w(SkillGemDuplicity SkillGemWyvernDevour)))
      vortex = Chains.discover(:vortex, gems, revision, 100)
      assert Enum.any?(vortex, &(&1.key == "SkillGemPermafrostBolts" and &1.weapons == ["Crossbow"]))
      assert Enum.any?(vortex, &(&1.key == "SkillGemExplosiveSpear" and &1.weapons == ["Spear"]))
    end
  end

  test "a required fire bow takes priority over an inferred chaos payoff", %{scope: scope} do
    {:ok, monk} = Draft.open(scope, "Monk", hd(versions()).revision)
    {:ok, monk} = Draft.change(scope, monk, {:rule, {:require, "unique:470"}})
    draft = %{monk | skills: ["SkillGemIceShot"], ascendancy: "Monk3"}
    assert {:ok, %{choices: [first | _]}} = CharacterPlan.generate(scope, draft)
    assert first.sequence.topic == :vortex
    refute first.plan["allocated"]["34817"]
  end

  test "a pinned or selected Mirage gets a bow, a player trigger and a separate payload without Flame", %{scope: scope} do
    for v <- versions() do
      {:ok, ranger} = Draft.open(scope, "Ranger", v.revision)
      {:ok, ranger} = Draft.change(scope, ranger, {:rule, {:exclude, "unique:470"}})
      {:ok, selected} = Draft.change(scope, ranger, {:settings, %{"mechanic" => "grant:Ranger1:5817"}})
      {:ok, fixed} = Draft.change(scope, ranger, {:settings, %{"ascendancy" => "Ranger1"}})
      {:ok, fixed} = Draft.change(scope, fixed, {:pin, "5817", true})

      for {draft, required} <- [{fixed, []}, {selected, ~w(SkillGemBlink SkillGemLightningArrow)}] do
        assert {:ok, %{choices: [first | _]}} = CharacterPlan.generate(scope, %{draft | skills: required})
        assert first.plan["allocated"]["5817"]
        assert first.equipment.ids["main1"] =~ "Bow"
        assert first.sequence.topic == :mirage
        assert first.plan["notes"] =~ "separately in Mirage Deadeye"
        refute first.plan["notes"] =~ "Vortex"

        if required == [] do
          assert Enum.map(first.plan["skills"], & &1["id"]) ==
                   ~w(SkillGemIceShot SkillGemElementalWeakness SkillGemWindDancer)
        else
          assert Enum.sort(Enum.map(first.plan["skills"], & &1["id"])) == required
        end

        assert {:ok, report} = CharacterPlan.combat(scope, first, %{"clone" => "100"})
        assert Enum.any?(report.fields, &(&1.key == :clone))
        assert report.right.output.allies != []
      end
    end
  end

  test "pinning Mirage respects a spear or crossbow and reuses the requested player trigger", %{scope: scope} do
    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Ranger", v.revision)
      {:ok, d} = Draft.change(scope, d, {:settings, %{"mechanic" => "grant:Ranger1:5817"}})
      {:ok, d} = Draft.change(scope, d, {:rule, {:exclude, "unique:470"}})

      for {weapon, key} <- [
            {"OneHandWeapons/OneHandSpears/FourSpear1", "SkillGemLightningSpear"},
            {"TwoHandWeapons/Crossbows/FourCrossbow1", "SkillGemPermafrostBolts"}
          ] do
        hand = "base:Metadata/Items/Weapons/" <> weapon
        {:ok, fixed} = Draft.change(scope, d, {:rule, {:require, hand}})
        assert {:ok, %{choices: [first | _]}} = CharacterPlan.generate(scope, %{fixed | skills: [key]})
        assert first.sequence.id == key
        assert first.equipment.ids["main1"] == hand
        assert first.plan["notes"] =~ "separately in Mirage Deadeye"
        assert [%{"id" => ^key}] = first.plan["skills"]
        refute first.plan["notes"] =~ "with a bow"
        assert Enum.any?(first.encounter.results, &(&1.key == :mirage and &1.facts.status == :conditional))
      end
    end
  end

  test "a required bow is considered before limiting the Herald attack shortlist", %{scope: scope} do
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"

    for v <- versions() do
      {:ok, d} = Draft.open(scope, "Monk", v.revision)
      {:ok, d} = Draft.change(scope, d, {:settings, %{"ascendancy" => "Monk3"}})
      {:ok, d} = Draft.change(scope, d, {:pin, "34817", true})
      {:ok, d} = Draft.change(scope, d, {:rule, {:require, bow}})
      assert {:ok, %{choices: [first | _]}} = CharacterPlan.generate(scope, d)
      assert first.equipment.ids["main1"] == bow
      assert first.sequence.topic == :decay
      assert first.plan["allocated"]["34817"]
      assert {:ok, report} = CharacterPlan.combat(scope, first, %{"hit_left" => "150"})
      assert report.right.output.bursts > 0
    end
  end

  test "a generated attack with a fuse stays selected until the user chooses a different attack", %{scope: scope} do
    for v <- versions(), {class, asc, grant} <- [{"Ranger", "Ranger1", "5817"}, {"Monk", "Monk3", "34817"}] do
      {:ok, d} = Draft.open(scope, class, v.revision)
      {:ok, d} = Draft.change(scope, d, {:settings, %{"ascendancy" => asc}})
      {:ok, d} = Draft.change(scope, d, {:pin, grant, true})

      {:ok, d} =
        Draft.change(
          scope,
          d,
          {:rule, {:require, "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1"}}
        )

      skills = ~w(SkillGemExplosiveSpear SkillGemRapidAssault)
      {:ok, result} = CharacterPlan.generate(scope, %{d | skills: skills})
      plan = Enum.find(result.choices, &(&1.sequence.id == "SkillGemExplosiveSpear"))
      assert plan
      assert {:ok, report} = CharacterPlan.combat(scope, plan, %{"clone" => "100", "hit_left" => "200"})
      refute report.right.skill
      refute report.right.output.total
      refute report.right.accountable
      assert Enum.any?(report.right.issues, &(&1 =~ "Explosive Spear" and &1 =~ "fuse"))
      assert [%{value: "SkillGemExplosiveSpear", options: options}] = report.choices
      assert {"Rapid Assault", "SkillGemRapidAssault"} in options

      assert {:ok, alternate} =
               CharacterPlan.combat(scope, plan, %{"attack" => "SkillGemRapidAssault", "hit_left" => "200"})

      assert alternate.right.skill == "Rapid Assault"
      assert alternate.right.output.total > 0
    end
  end
end
