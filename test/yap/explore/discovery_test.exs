defmodule Yap.Explore.DiscoveryTest do
  use Yap.DataCase, async: true, group: :foreground_routes
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Builds, Calculations, Explore, Gear, Trees}
  alias Yap.Calculations.Mechanics
  alias Yap.Calculations.Mechanics.Sources

  setup do
    %{scope: user_scope_fixture()}
  end

  defp find(scope, ws, goal, set \\ "1", at \\ :current) do
    assert {:ok, result} = Explore.discover(scope, ws, at, set, goal)
    result
  end

  defp equip(scope, ws, item, slot, kind \\ :save) do
    assert {:ok, ws} = Explore.change(scope, ws, {kind, nil, item, slot, :current, "1"})
    ws
  end

  test "a second two-type source does not buy a third companion on either export", %{scope: scope} do
    for tree <- Yap.MechanicsFixtures.versions() do
      ws = workspace(scope, spirit_walker(tree.revision))
      two = find(scope, ws, :two)
      assert two.current.status == :allowed
      assert two.current.names == ["Trusted Kinship"]
      assert Enum.any?(two.current.notes, &String.contains?(&1, "one unique tamed beast"))
      assert Enum.any?(two.current.notes, &String.contains?(&1, "25%"))
      assert Enum.any?(two.current.notes, &String.contains?(&1, "20% less"))
      assert two.missing == []
      assert [%{name: "Wolf Pack", spirit: 60}, %{name: "Tame Beast", spirit: nil}] = two.current.resources.sockets
      assert [%{name: "Wolf Pack"}] = find(scope, ws, :two, "2").current.resources.sockets
      assert Enum.map(two.items, & &1.name) == ["Yriel's Fostering", "Sylvan's Effigy"]

      ws = equip(scope, ws, item("unique:283"), "body")
      both = find(scope, ws, :two)
      assert both.current.active == [:kinship, :fostering]
      assert both.current.resources.spirit.status == :unknown
      three = find(scope, ws, :three)
      assert three.current.status == :missing
      assert [%{role: :effigy, trial: trial}] = three.items
      assert Enum.any?(trial.issues, &String.contains?(&1, "12 INT"))
    end
  end

  test "a guide target never supplies the capability, even when Essential", %{scope: scope} do
    plan =
      Map.merge(spirit_walker(), %{
        "gear_revision" => Gear.latest()["1.0.1"],
        "gear" => %{"main1" => %{"item" => "unique:443", "importance" => "essential"}}
      })

    ws = workspace(scope, plan)
    assert [%{target: "essential", selected: %{instance: nil}}] = find(scope, ws, :three).items
    ws = equip(scope, ws, item("unique:443", %{"all" => 12, "spirit" => 153}), "main1", :spare)
    assert [%{selected: %{instance: id, equipped: false}}] = find(scope, ws, :three).items
    assert is_binary(id)
    assert {:ok, wearing} = Explore.change(scope, ws, {:equip, id, "main1", :current, "1"})
    assert find(scope, wearing, :three).current.status == :missing
    assert {:ok, wearing} = Explore.change(scope, wearing, {:level, 61})
    with_ring = equip(scope, wearing, item(ring(), %{"int" => 5}), "ring1")
    assert find(scope, with_ring, :three).current.status == :missing
    assert {:ok, uncertain} = Explore.change(scope, with_ring, {:level, 62})
    assert %{status: :provisional, active: []} = find(scope, uncertain, :three).current
    ready = equip(scope, uncertain, item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"int" => 5}), "boots")

    assert %{status: :allowed, active: [:effigy], resources: %{spirit: %{value: 153}}} =
             find(scope, ready, :three).current

    assert find(scope, ready, :three, "2").current.status == :missing
    assert {:ok, ^ready} = Explore.open(scope, plan["id"])
    assert Builds.load(scope, plan["id"])["gear"] == plan["gear"]
  end

  test "The Natural Order and Easy Going alone cannot grant two companions", %{scope: scope} do
    plan = update_in(spirit_walker()["allocated"], &Map.delete(&1, "41861"))
    ws = workspace(scope, plan)
    assert find(scope, ws, :two).current.status == :missing
    assert [%{availability: :available}] = find(scope, ws, :two).passives
    assert {:error, :unavailable} = Explore.discover(user_scope_fixture(), ws, :current, "1")
    assert {:error, :unavailable} = Explore.discover(nil, ws, :current, "1")
    assert {:error, :invalid} = Explore.discover(scope, ws, :current, "3")
    assert {:error, :invalid} = Explore.discover(scope, ws, 0, "1")
    assert {:error, :invalid} = Explore.discover(scope, ws, :current, "1", :invented)
  end

  test "changed profiles and keystone descriptions withdraw the reviewed option", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    changed = put_in(input.gear["uniques"]["443"]["effects"], ["Companions deal more damage"])
    tree = put_in(tree.nodes["41861"]["stats"], ["You can only have one companion"])
    tree = put_in(tree.nodes["22050"]["stats"], ["Reapply ordinary poison on expiry"])
    cat = Sources.load(tree, changed)
    refute cat.items[:effigy]
    refute cat.passives[:kinship]
    refute cat.passives[:lethal]
    assert cat.pending == ["Sylvan's Effigy"]
    changed = put_in(changed.gear["uniques"]["9"]["effects"], [])
    assert Sources.load(tree, changed).pending == ["Kaom's Heart", "Sylvan's Effigy"]
  end

  test "withdrawn passives lose their permissions and restrictions in every report", %{scope: scope} do
    for {plan, key, role, outcome, effect} <- [
          {spirit_walker(), "41861", :kinship, :two, :two_companions},
          {spirit_walker(), "39887", :tame, :two, :unique_beast},
          {shadow(), "22050", :lethal, :stack, :lethal}
        ] do
      ws = workspace(scope, plan)
      {:ok, tree} = Trees.fetch(plan["revision"])
      {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
      assert Calculations.evaluate(input).totals[effect] == 1
      tree = put_in(tree.nodes[key]["stats"], ["Changed effect"])
      changed = put_in(input.passives[key].text, ["Changed effect"])
      sources = Sources.load(tree, changed)
      result = Calculations.evaluate(changed)
      refute sources.passives[role]
      assert key in result.coverage.passives
      refute result.totals[effect]
      refute role in Mechanics.evaluate(outcome, sources, changed, result).active
      refute Enum.any?(result.interactions, &String.contains?(&1, input.passives[key].name))
      refute result.poison.repeat_blocked

      if role == :kinship do
        refute Mechanics.companion_limit(result)
      end
    end
  end

  test "a known passive does not verify a new unrelated mechanic", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
    changed = put_in(input.passives["41861"].source["stats"]["number_of_additional_poison_stacks"], 1)
    result = Calculations.evaluate(changed)
    assert result.totals.two_companions == 1
    refute result.metrics[:extra_poison]
    assert "41861" in result.coverage.passives
  end

  test "a partial item restriction cannot certify rolls or make zero Spirit uncertain", %{scope: scope} do
    boots = "base:Metadata/Items/Armours/Boots/FourBootsInt1"
    ws = workspace(scope, spirit_walker())
    ws = equip(scope, ws, item(boots, %{"str" => 116}), "boots")
    ws = equip(scope, ws, item("unique:9", %{"int" => 5}), "body")
    ws = equip(scope, ws, item("unique:443", %{"spirit" => 145}), "main1")
    assert %{status: :provisional, active: []} = find(scope, ws, :three).current
    assert {:ok, report} = Explore.report(scope, ws, :current, "1")
    refute report.coverage.items["body"].reviewed
    assert report.coverage.items["main1"].unknown_requirements
    assert %{value: 0, status: :verified, unknown: []} = report.metrics.spirit
    refute Enum.any?(report.effects, &(&1.stat == :spirit))
    ws = equip(scope, ws, item(boots, %{"str" => 116, "int" => 5}), "boots")
    assert %{status: :allowed, resources: %{spirit: %{value: 0, status: :verified}}} = find(scope, ws, :three).current
    assert Enum.any?(find(scope, ws, :three).current.notes, &String.contains?(&1, "no Spirit"))
  end

  test "same-limit and distinct-type sources do not contradict each other", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    ws = equip(scope, ws, item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"int" => 5}), "boots")
    ws = equip(scope, ws, item("unique:443"), "main1")
    ws = equip(scope, ws, item("unique:283"), "body")
    two = find(scope, ws, :two)
    assert two.current.active == [:kinship, :fostering, :effigy]
    refute Enum.any?(two.current.notes, &String.contains?(&1, "only two"))
    assert find(scope, ws, :three).current.status == :allowed
  end

  test "the guide hand is preferred and a shared swap reports the other set breaking", %{scope: scope} do
    plan =
      Map.merge(spirit_walker(), %{
        "gear_revision" => Gear.latest()["1.0.1"],
        "gear" => %{"off1" => %{"item" => "unique:443", "importance" => "essential"}}
      })

    ws = workspace(scope, plan)
    assert [%{target: "essential", selected: %{slot: "off1"}}] = find(scope, ws, :three).items
    ws = equip(scope, ws, item("base:Metadata/Items/Armours/BodyArmours/FourBodyDex1", %{"int" => 5}), "body")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "main2", :current, "2"})
    assert find(scope, ws, :three, "2").current.status == :allowed
    trial = find(scope, ws, :two).items |> Enum.find(&(&1.role == :fostering)) |> Map.fetch!(:trial)
    assert [%{set: "2", blocked: %{"main2" => [message]}}] = trial.affected
    assert message =~ "12 INT"
  end

  test "minion-only, Necrotic-only and non-chaos supports cannot prove player stacking", %{scope: scope} do
    for {skill, extra} <- [
          {"SkillGemWolfPack", []},
          {"SkillGemPlagueBearer", []},
          {"SkillGemViperStrike", ["SupportGemBrutalityThree"]}
        ] do
      plan =
        Map.put(shadow([]), "skills", [
          %{"id" => skill, "set" => "all", "supports" => ["SupportGemComorbidity" | extra]}
        ])

      ws = workspace(scope, plan)
      ws = equip(scope, ws, item(dagger()), "main1")
      ws = equip(scope, ws, item(dagger()), "off1")
      assert %{active: [], status: status} = find(scope, ws, :stack).current
      assert status in [:missing, :provisional]
    end
  end

  test "a secondary burst restriction does not cancel the original Viper Strike", %{scope: scope} do
    plan =
      put_in(shadow([]), ["skills", Access.at(0), "supports"], ["SupportGemComorbidity", "SupportGemBurstingPlague"])

    ws = workspace(scope, plan)
    assert Enum.all?(find(scope, ws, :two).items, &(&1.trial.weapons == []))
    ws = equip(scope, ws, item(dagger()), "main1")
    assert %{active: [:escalating], status: :allowed} = find(scope, ws, :stack).current
  end

  test "Avatar of Fire also blocks the poison-specific bonuses shown in Equipment", %{scope: scope} do
    ws = workspace(scope, shadow([]))
    ws = equip(scope, ws, item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100}), "boots")
    ws = equip(scope, ws, item("unique:470"), "main1")
    ws = equip(scope, ws, item("unique:83", %{"poison_chance" => 24}), "gloves")
    assert find(scope, ws, :stack).current.status == :blocked
    assert {:ok, report} = Explore.report(scope, ws, :current, "1")
    assert report.metrics.poison_chance.status == :blocked
    assert report.metrics.extra_poison.status == :blocked
  end

  test "an uncertain dagger stays provisional in either hand", %{scope: scope} do
    for [main, off] <- [[dagger(), "unique:471"], ["unique:471", dagger()]] do
      ws = workspace(scope, shadow([]))
      ws = equip(scope, ws, item(main), "main1")
      ws = equip(scope, ws, item(off), "off1")
      assert %{status: :provisional, states: %{viper: :provisional}} = find(scope, ws, :stack).current
    end
  end

  test "Splinter retains its downside without promising poison through a global restriction", %{scope: scope} do
    for passive <- [nil, "59451", "18684"] do
      ws = workspace(scope, shadow([]))

      ws =
        if passive do
          goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", pins: %{passive => true}}
          {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
          workspace(scope, Map.merge(shadow([]), route.tree))
        else
          equip(scope, ws, item("unique:255"), "amulet")
        end

      ws = equip(scope, ws, item("unique:336"), "main1")
      current = find(scope, ws, :necrotic).current
      assert current.status == if(passive, do: :blocked, else: :provisional)
      refute Enum.any?(current.notes, &String.contains?(&1, "always poisons"))
      assert Enum.any?(current.notes, &String.contains?(&1, "no elemental damage"))
    end
  end

  test "known poison restrictions take precedence over provisional ones", %{scope: scope} do
    ws = workspace(scope, shadow())
    ws = equip(scope, ws, item("unique:255"), "amulet")
    ws = equip(scope, ws, item("unique:83", %{"poison_chance" => 24}), "gloves")
    assert {:ok, report} = Explore.report(scope, ws, :current, "1")
    assert report.metrics.extra_poison.status == :blocked
    assert report.metrics.poison_chance.status == :provisional
  end

  test "only a verified source of Avatar of Fire rules out poison damage", %{scope: scope} do
    ws = workspace(scope, shadow())
    ws = equip(scope, ws, item("unique:255"), "amulet")
    ws = equip(scope, ws, item(dagger()), "main1")
    ws = equip(scope, ws, item("unique:97", %{"poison_chance" => 24}), "gloves")
    assert find(scope, ws, :all_hits).current.status == :provisional
    assert {:ok, report} = Explore.report(scope, ws, :current, "1")
    assert report.metrics.duration.status == :provisional
    refute Enum.any?(report.interactions, &String.contains?(&1, "Avatar of Fire prevents"))
    refute Enum.any?(report.interactions, &String.contains?(&1, "already poisons"))
    assert Enum.any?(report.interactions, &String.contains?(&1, "may grant Avatar of Fire"))

    ws = equip(scope, ws, item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100}), "boots")
    ws = equip(scope, ws, item("unique:470"), "main1")
    assert find(scope, ws, :all_hits).current.status == :blocked
    assert {:ok, report} = Explore.report(scope, ws, :current, "1")
    assert report.metrics.duration.status == :blocked
  end

  test "Lethal Venom blocks stacking, even when a support, two daggers and Snakebite all add capacity", %{scope: scope} do
    plan = put_in(shadow(), ["skills", Access.at(0), "supports"], ["SupportGemComorbidity"])
    ws = workspace(scope, plan)
    ws = equip(scope, ws, item(dagger()), "main1")
    ws = equip(scope, ws, item(dagger()), "off1")
    ws = equip(scope, ws, item("unique:83"), "gloves")
    stacking = find(scope, ws, :stack)
    assert stacking.current.status == :blocked
    assert stacking.current.active == [:snakebite, :viper, :escalating]
    assert stacking.missing == []
    assert Enum.any?(stacking.current.notes, &String.contains?(&1, "20% less duration"))
    assert [%{role: :snakebite}] = stacking.items
    assert Enum.count(stacking.passives, &(&1.availability == :available)) == 2

    necrotic = find(scope, ws, :necrotic)
    assert necrotic.current.status == :conditional
    assert necrotic.current.active == [:lethal]
    assert Enum.any?(necrotic.current.notes, &String.contains?(&1, "50%"))
    assert [%{trial: %{weapons: [%{name: "Viper Strike", weapon: :missing}]}}] = necrotic.items
    assert Enum.map(necrotic.skills, & &1.name) == ["Viper's Bite", "Pestilent Volley"]
    assert Enum.map(necrotic.related, & &1.name) == ["Gas Arrow", "Gas Grenade", "Plague Bearer"]
  end

  test "local and conditional effects do not leak across skills, sets or snapshots", %{scope: scope} do
    skill = %{"id" => "SkillGemVipersBite", "set" => "2", "supports" => []}

    plan =
      Map.put(shadow([]), "milestones", [
        %{"title" => "Test", "ascendancy" => "Shadow1", "allocated" => %{}, "skills" => [skill]}
      ])

    ws = workspace(scope, plan)
    ws = equip(scope, ws, item("unique:336"), "main1")
    assert %{status: :conditional, active: [:splinter]} = find(scope, ws, :necrotic).current
    assert %{status: :missing, states: %{bite: :weapon}} = find(scope, ws, :necrotic, "2", 0).current
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main2", :current, "2"})
    assert %{status: :conditional, active: [:bite]} = find(scope, ws, :necrotic, "2", 0).current
    assert %{status: :missing} = find(scope, ws, :necrotic, "2").current
    assert %{status: :missing, states: %{viper: :dual}} = find(scope, ws, :stack, "2").current
    ws = equip(scope, ws, item("unique:97"), "gloves")
    assert %{status: :allowed, active: [:plaguefinger]} = find(scope, ws, :all_hits).current
    assert Enum.any?(find(scope, ws, :all_hits).current.notes, &String.contains?(&1, "elemental ailments"))
  end
end
