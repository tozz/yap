defmodule Yap.Explore.ComparisonTest do
  use Yap.DataCase, async: false
  alias Yap.{Builds, Explore, Gear, Trees}
  alias Yap.Calculations.{Objective, Target}
  alias Yap.Explore.Routing
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  setup do
    %{scope: user_scope_fixture()}
  end

  defp walker(scope, plan \\ spirit_walker(), overrides \\ %{}) do
    ws = workspace(scope, plan)
    goal = %Objective{ascendancy: "Huntress2", level: 62, campaign: 0, pins: %{"39887" => true, "10315" => true}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, Map.merge(goal, overrides))
    ws
  end

  defp compare(scope, ws, outcome, role, choice, at \\ :current, set \\ "1") do
    assert {:ok, data} = Explore.compare_item(scope, ws, at, set, outcome, role, choice)
    data.rows
  end

  defp best(row), do: hd(row.options)

  test "an omitted guide source warns when its interim cannot pair with the other hand", %{scope: scope} do
    bow = %{"item" => "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1", "stats" => []}
    shield = %{"item" => "type:CrestShield", "stats" => []}
    target = %{"item" => "unique:443", "importance" => "essential", "interim" => bow}
    gear = %{"main1" => target, "off1" => shield}
    plan = Map.merge(spirit_walker(), %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => gear})
    ws = walker(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:283"), "body", :current, "1"})
    rows = compare(scope, ws, :two, :effigy, "1-main1")
    assert Enum.any?(rows.without_item.options, &(&1.verdict.active == [:kinship]))
    assert Enum.any?(rows.without_item.options, &(&1.verdict.active == [:fostering]))

    for option <- rows.without_item.options do
      assert option.route.trial.guide_warning =~ "both hands"
    end

    refute best(rows.with_item).route.trial.guide_warning
    {:ok, id} = Explore.apply_route(scope, ws, best(rows.without_item).route, {:copy, "Alternative"})
    saved = Builds.load(scope, id)["gear"]
    assert saved["main1"] == bow
    assert saved["off1"] == shield
  end

  test "an excluded primary that promotes the trial item is moved only once", %{scope: scope} do
    interim = %{"item" => "unique:443"}
    target = %{"item" => dagger(), "stats" => [], "interim" => interim}
    plan = Map.merge(spirit_walker(), %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => %{"main1" => target}})
    ws = walker(scope, plan)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, dagger()})
    trial = best(compare(scope, ws, :two, :effigy, "1-off1").with_item).route
    assert {:ok, id} = Explore.apply_route(scope, ws, trial, {:copy, "One sceptre"})
    assert Builds.load(scope, id)["gear"] == %{"off1" => %{"item" => "unique:443", "importance" => "essential"}}
    assert trial.trial.move_from.slot == "main1"
    assert Builds.load(scope, plan["id"])["gear"] == plan["gear"]
  end

  test "Discover warns about the surviving hand after an excluded primary is removed", %{scope: scope} do
    bow = "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"

    for {excluded, kept, conflict} <- [{dagger(), bow, true}, {bow, dagger(), false}] do
      target = %{"item" => excluded, "stats" => [], "interim" => %{"item" => kept, "stats" => []}}
      plan = Map.merge(spirit_walker(), %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => %{"main1" => target}})
      ws = walker(scope, plan)
      {:ok, ws} = Explore.availability(scope, ws, {:exclude, excluded})
      proposal = best(compare(scope, ws, :two, :effigy, "1-off1").with_item).route
      assert is_binary(proposal.trial.guide_warning) == conflict
      assert {:ok, id} = Explore.apply_route(scope, ws, proposal, {:copy, "Review gear"})
      assert Builds.load(scope, id)["gear"]["main1"]["item"] == kept
    end
  end

  test "only Complete tree applies its saved Ascendancy cap, even with no weights", %{scope: scope} do
    for weights <- [%{}, %{life_percent: 5}] do
      ws = walker(scope, spirit_walker(), %{kind: :tree, ascendancy_points: 0, weights: weights})
      rows = compare(scope, ws, :two, :effigy, "1-main1")

      assert best(rows.current).over?
      assert best(rows.direct).route.budget.ascendancy_limit == 0
      assert {:ascendancy_limit, %{ascendancy_limit: 0}} = rows.with_item.error
      assert {:ascendancy_limit, _} = rows.without_item.error
    end
  end

  test "a Blood Mage item comparison uses the same free entrance and allowance as Complete tree", %{scope: scope} do
    ws = workspace(scope, %{shadow([]) | "class" => "Witch", "ascendancy" => "Witch2"})

    goal = %Objective{
      ascendancy: "Witch2",
      level: 50,
      campaign: 0,
      weights: %{life_percent: 8},
      kind: :tree,
      ascendancy_points: 8
    }

    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {:ok, %{routes: [preview | _]}} = Explore.routes(scope, ws, :current, goal)
    assert preview.budget.ascendancy == 8

    rows = compare(scope, ws, :all_hits, :plaguefinger, "1-gloves")
    assert best(rows.direct).route.budget.ascendancy == 0

    for side <- [rows.with_item, rows.without_item] do
      route = best(side).route
      assert route.budget.ascendancy == preview.budget.ascendancy
      assert route.tree["allocated"]["8415"]
    end
  end

  test "both sides can compare the mechanic when no weighted bonus is reachable", %{scope: scope} do
    ws = workspace(scope, shadow([]))
    goal = %Objective{ascendancy: "Shadow1", level: 3, campaign: 0, weights: %{life_percent: 8}, kind: :tree}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    assert {:error, :no_bonuses} = Explore.routes(scope, ws, :current, goal)

    rows = compare(scope, ws, :necrotic, :splinter, "1-main1")
    assert best(rows.direct).works?
    assert [%{works?: true, verdict: %{active: [:splinter]}} | _] = rows.with_item.options
    # The spear supplies Necrotic Poison, but Viper Strike needs a
    # dagger. Fill the separate Ascendancy allowance without spending
    # passive points on the unusable attack or buying Lethal Venom.
    item_route = best(rows.with_item).route
    assert item_route.changes["1"].missing_weapons == ["Viper Strike"]
    assert item_route.budget.passive == 0
    assert item_route.budget.ascendancy == 8
    refute item_route.tree["allocated"]["22050"]
    assert best(rows.without_item).verdict.active == [:lethal]
    assert best(rows.with_item).route.insights.benefits == best(rows.without_item).route.insights.benefits
  end

  test "a temporary passive is considered even when all eight player pins are occupied", %{scope: scope} do
    plan = Map.update!(spirit_walker(), "allocated", &Map.delete(&1, "41861"))
    pins = Map.take(plan["allocated"], ~w(10315 13828 27048 28475 31129 39495 39887 45228))
    ws = walker(scope, plan, %{pins: pins})
    control = best(compare(scope, ws, :two, :effigy, "1-main1").without_item)
    assert control.works?
    assert control.route.delta.added == ["41861"]
    assert Map.take(control.route.tree["allocated"], Map.keys(pins)) == pins
    assert {:ok, ^ws} = Explore.open(scope, plan["id"])

    assert {:error, :limit} =
             Explore.save_goal(scope, ws, :current, %{control.goal | pins: Map.put(pins, "41861", true)})
  end

  test "a poison guarantee requires a usable Viper Strike that can deal chaos damage", %{scope: scope} do
    for supports <- [[], ["SupportGemBrutalityThree"]] do
      plan = put_in(shadow(), ["skills", Access.at(0), "supports"], supports)
      ws = workspace(scope, plan)
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})

      {:ok, ws} =
        Explore.change(scope, ws, {:spare, nil, item("unique:83", %{"poison_chance" => 22}), "gloves", :current, "1"})

      gains = best(compare(scope, ws, :stack, :snakebite, "1-gloves").direct).route.changes["1"].gained
      assert Enum.any?(gains, &String.contains?(&1, "already poisons")) == (supports == [])
    end
  end

  test "a provisional ring cannot hide an affordable verified requirement", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(ring(), %{"int" => 5}), "ring1", :current, "1"})
    rows = compare(scope, ws, :three, :effigy, "1-main1")
    direct = best(rows.direct)
    assert direct.source == :provisional
    assert direct.verdict.status == :provisional
    fitted = best(rows.with_item)
    assert fitted.source == :active
    assert fitted.route.travel_changes == %{int: 1}
    refute Enum.any?(direct.route.changes["1"].gained, &String.contains?(&1, "Effigy allows"))
    refute Enum.any?(direct.route.changes["1"].gained, &String.contains?(&1, "Azmerian Wolf"))
    assert Enum.any?(fitted.route.changes["1"].gained, &String.contains?(&1, "Effigy allows"))
    assert Enum.any?(fitted.route.changes["1"].gained, &String.contains?(&1, "Azmerian Wolf"))
  end

  test "a higher armour score cannot displace an independently wearable Yriel’s Fostering", %{scope: scope} do
    plan = %{spirit_walker() | "class" => "Warrior", "ascendancy" => nil, "allocated" => %{}}
    ws = workspace(scope, plan)

    goal = %Objective{
      kind: :tree,
      level: 54,
      campaign: 0,
      travel: "str",
      weights: %{armour_percent: 8},
      excluded: MapSet.new(["41861"])
    }

    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    mace = item("base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace5")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, mace, "main1", :current, "1"})
    assert best(compare(scope, ws, :two, :fostering, "1-body").with_item).works?
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(ring(), %{"dex" => 90}), "ring1", :current, "1"})
    treatment = best(compare(scope, ws, :two, :fostering, "1-body").with_item)
    assert treatment.works?
    assert treatment.source == :active
    assert treatment.route.changes["1"].blocked == %{}
    refute treatment.sets["1"].report.coverage.items["body"].unknown_requirements
    assert treatment.route.budget.passive <= 53
  end

  test "an unusable first spare cannot conceal a wearable one", %{scope: scope} do
    ws = walker(scope, spirit_walker(), %{excluded: MapSet.new(["41861"])})

    ws =
      for {label, level} <- [{"A high", 80}, {"B ready", 54}], reduce: ws do
        ws ->
          coat = Map.merge(item("unique:283"), %{"label" => label, "required_level" => level})
          {:ok, next} = Explore.change(scope, ws, {:spare, nil, coat, "body", :current, "1"})
          next
      end

    plan = best(compare(scope, ws, :two, :effigy, "1-main1").without_item)
    assert plan.works?
    assert plan.route.trial.equip.label == "B ready"
  end

  test "an over-level worn item cannot hide a wearable spare unless explicitly selected", %{scope: scope} do
    ws = walker(scope, spirit_walker(), %{excluded: MapSet.new(["41861"])})
    high = Map.put(item("unique:283"), "required_level", 80)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, high, "body", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:283"), "body", :current, "1"})
    rows = compare(scope, ws, :two, :effigy, "1-main1")
    assert best(rows.without_item).works?
    assert best(rows.without_item).route.trial.equip.instance != ws.slots["body"]

    {:ok, chosen} = Explore.compare_item(scope, ws, :current, "1", :two, :effigy, "1-main1", %{fostering: "1-body"})
    refute Enum.any?(chosen.rows.without_item.options, & &1.works?)
  end

  test "a free off hand next to a bow does not hide a compatible alternative", %{scope: scope} do
    ws = walker(scope, spirit_walker(), %{excluded: MapSet.new(["41861"])})
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, bow, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:443"), "main1", :current, "1"})
    {:ok, data} = Explore.discover(scope, ws, :current, "1", :two)
    assert Enum.find(data.items, &(&1.role == :effigy)).selected.slot == "main1"
    control = best(compare(scope, ws, :two, :fostering, "1-body").without_item)
    assert control.works?
    assert control.route.trial.equip.slot == "main1"

    {:ok, chosen} = Explore.compare_item(scope, ws, :current, "1", :two, :fostering, "1-body", %{effigy: "1-off1"})
    refute Enum.any?(chosen.rows.without_item.options, & &1.works?)
  end

  test "an incompatible pair of sceptres cannot be saved as a working combination", %{scope: scope} do
    ws = walker(scope)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "off1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:443"), "main1", :current, "1"})
    plan = best(compare(scope, ws, :three, :effigy, "2-main1").with_item)
    assert plan.route.changes["1"].blocked["off1"] == ["Only one sceptre can be equipped."]
    refute plan.works?
    assert {:error, :invalid} = Explore.apply_route(scope, ws, plan.route, {:copy, "Two sceptres"})
  end

  test "an off-hand alternative needs a verifiable main weapon at the comparison level", %{scope: scope} do
    for {main, preferred} <- [
          {Map.put(item(dagger()), "required_level", 82), "main1"},
          {item("unique:471"), "main1"},
          {item(dagger()), "off1"}
        ] do
      ws = walker(scope, spirit_walker(), %{excluded: MapSet.new(["41861"])})
      {:ok, ws} = Explore.change(scope, ws, {:level, 95})
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, main, "main1", :current, "1"})
      {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item("unique:443"), "main1", :current, "1"})
      control = best(compare(scope, ws, :two, :fostering, "1-body").without_item)
      assert control.works?
      assert control.route.trial.equip.slot == preferred
    end
  end

  test "unused Connect pins weights do not rebuild an unpinned snapshot from scratch", %{scope: scope} do
    ws = walker(scope, spirit_walker(), %{pins: %{}, weights: %{attack_damage: 9}})
    rows = compare(scope, ws, :three, :effigy, "1-main1")
    assert best(rows.with_item).works?
    assert best(rows.with_item).route.delta.refunded -- ["41861"] == []
    assert best(rows.without_item).route.delta.refunded -- ["41861"] == []
  end

  test "an Effigy can free a point, at the cost of the other set and reservation efficiency", %{scope: scope} do
    for tree <- Yap.MechanicsFixtures.versions() do
      ws = walker(scope, spirit_walker(tree.revision))
      rows = compare(scope, ws, :two, :effigy, "1-main1")
      current = best(rows.current)
      direct = best(rows.direct)
      with_item = best(rows.with_item)
      without = best(rows.without_item)

      assert current.route.budget.passive == 24
      assert current.verdict.active == [:kinship]
      assert current.works?
      assert direct.route.tree == current.route.tree
      assert direct.source == :blocked
      refute direct.works?
      assert direct.verdict.active == [:kinship]
      assert direct.route.changes["1"].blocked["main1"] != nil

      assert with_item.works?
      assert with_item.route.budget.passive == 23
      assert with_item.route.budget.ascendancy == 2
      assert with_item.route.travel_changes == %{int: 1}
      assert with_item.route.delta.refunded == ["41861"]
      assert with_item.route.changes["1"].blocked == %{}
      assert with_item.verdict.active == [:effigy]
      assert with_item.sets["2"].verdict.status == :missing
      assert with_item.losses == [{"2", :second}]
      assert [_, retained] = rows.with_item.options
      assert retained.verdict.active == [:kinship, :effigy]
      assert retained.sets["2"].verdict.status == :allowed
      assert retained.losses == []
      assert retained.route.budget.passive == 24

      assert without.works?
      assert without.route.budget.passive == 24
      assert without.verdict.active == [:kinship]
      assert without.route.tree == current.route.tree

      for row <- Map.values(rows), option <- row.options do
        assert option.route.level == 62
        assert option.route.budget.limit == 61
        assert option.route.tree["allocated"]["39887"]
        assert option.route.tree["allocated"]["10315"]
      end

      assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    end
  end

  test "an owned alternative uses its own roll without editing the collection", %{scope: scope} do
    ws = walker(scope)
    coat = Map.put(item("unique:283", %{"spirit" => 25}), "label", "A spare coat")
    assert {:ok, ws} = Explore.change(scope, ws, {:spare, nil, coat, "body", :current, "1"})
    rows = compare(scope, ws, :two, :effigy, "1-off1")
    owned = best(rows.without_item)
    assert owned.route.budget.passive == 23
    assert owned.verdict.active == [:fostering]
    assert owned.verdict.resources.spirit.value == 25
    assert Enum.any?(rows.without_item.options, &(&1.verdict.active == [:kinship]))
    assert {:ok, id} = Explore.apply_route(scope, ws, owned.route, {:copy, "With my coat"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.items == ws.items
    assert copy.items[copy.slots["body"]] == Map.put(coat, "required_level", nil)
    assert copy.plan["gear"] == %{"body" => %{"item" => "unique:283", "importance" => "essential"}}
    assert {:ok, original} = Explore.open(scope, ws.plan["id"])
    assert original.slots == %{}
    assert original.plan == ws.plan
    assert {:ok, token} = Builds.share(scope, id, 1)
    refute inspect(Builds.shared(nil, token)) =~ "A spare coat"
  end

  test "a hypothetical copy stores one guide target, never a fake instance", %{scope: scope} do
    base = %{"item" => dagger(), "stats" => []}
    target = %{"item" => "unique:443", "importance" => "upgrade", "interim" => base}

    plan =
      Map.merge(spirit_walker(), %{
        "notes" => "My guide",
        "gear_revision" => Gear.latest()["1.0.1"],
        "gear" => %{"main1" => target},
        "milestones" => [%{"title" => "Later", "allocated" => %{}, "ascendancy" => nil, "notes" => "Keep me"}]
      })

    ws = walker(scope, plan)
    proposal = best(compare(scope, ws, :three, :effigy, "1-main1").with_item).route
    assert {:error, :invalid} = Explore.apply_route(scope, ws, proposal, {:milestone, "No", 0})
    assert {:ok, id} = Explore.apply_route(scope, ws, proposal, {:copy, "A new pack"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.items == %{}
    assert copy.slots == %{}
    assert copy.plan["gear"] == plan["gear"]
    assert copy.plan["skills"] == plan["skills"]
    assert copy.goals.data == ws.goals.data
    assert copy.plan["allocated"] == proposal.tree["allocated"]
    assert Builds.load(scope, id)["notes"] == "My guide"
    assert Builds.load(scope, id)["milestones"] == plan["milestones"]
    assert {:error, :stale} = Explore.apply_route(scope, ws, proposal, :replace)
  end

  test "replace rechecks the actual loadout, changes only the tree, and undoes exactly", %{scope: scope} do
    ws = walker(scope)
    rows = compare(scope, ws, :three, :effigy, "1-main1")
    candidate = best(rows.with_item)
    assert candidate.works?
    assert best(rows.without_item).verdict.status == :missing
    refute best(rows.without_item).works?
    assert {:error, :invalid} = Explore.apply_route(scope, ws, best(rows.current).route, :replace)
    assert {:ok, proposal} = Explore.replacement(scope, ws, candidate.route)
    assert proposal.trial.applied["1"].status == :missing
    assert proposal.trial.applied["2"].status == :missing
    refute proposal.changes == candidate.route.changes
    assert {:ok, {changed, undo}} = Explore.apply_route(scope, ws, proposal, :replace)
    refute changed.plan["gear"]
    assert changed.slots == ws.slots
    assert changed.items == ws.items
    assert changed.goals == ws.goals
    assert changed.plan["allocated"] == candidate.route.tree["allocated"]
    assert {:ok, reverted} = Explore.undo_route(scope, changed, undo)
    assert Routing.current_tree(reverted.plan) == Routing.current_tree(ws.plan)
  end

  test "no passive bypasses the item's required level or a saved pin", %{scope: scope} do
    pins = %{"39887" => true, "10315" => true, "41861" => true}
    ws = walker(scope, spirit_walker(), %{level: 61, pins: pins})
    rows = compare(scope, ws, :three, :effigy, "1-main1")
    candidate = best(rows.with_item)
    assert candidate.source == :blocked
    assert candidate.kinship
    refute candidate.works?
    assert {:error, :invalid} = Explore.apply_route(scope, ws, candidate.route, {:copy, "No"})
    assert length(rows.with_item.options) == 1
    assert Enum.all?(Map.values(rows), &(best(&1).route.level == 61))
  end

  test "an empty starting tree fits an item without a prior Routes setup", %{scope: scope} do
    ws = workspace(scope, %{spirit_walker() | "allocated" => %{}})
    rows = compare(scope, ws, :three, :effigy, "1-main1")
    plan = best(rows.with_item)
    assert plan.works?
    assert plan.route.budget.passive > 0
    assert plan.route.budget.passive < 10
    assert plan.route.changes["1"].blocked == %{}
    assert best(rows.without_item).route.budget.passive == 0
  end

  test "without a worn item removes it from the tested set only, and the guide promotes its interim", %{scope: scope} do
    base = %{"item" => dagger(), "stats" => []}
    target = %{"item" => "unique:443", "importance" => "essential", "interim" => base}
    gear = %{"main1" => target, "main2" => target}
    plan = Map.merge(spirit_walker(), %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => gear})
    ws = walker(scope, plan)
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "main1", :current, "1"})
    assert {:ok, ws} = Explore.change(scope, ws, {:equip, ws.slots["main1"], "main2", :current, "2"})
    rows = compare(scope, ws, :two, :effigy, "1-main1")
    assert best(rows.direct).route.changes == best(rows.current).route.changes
    assert best(rows.with_item).sets["2"].source == :none
    control = best(rows.without_item)
    assert control.verdict.active == [:kinship]
    refute "main1" in control.route.changes["1"].unblocked
    refute Enum.any?(control.route.changes["1"].lost, &String.contains?(&1, "Discipline"))
    assert Enum.any?(control.route.changes["2"].gained, &String.contains?(&1, "Discipline"))
    assert control.sets["2"].verdict.active == [:kinship, :effigy]
    assert {:ok, id} = Explore.apply_route(scope, ws, control.route, {:copy, "Without"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.slots == Map.take(ws.slots, ["main2"])
    assert copy.plan["gear"] == %{gear | "main1" => base}
  end

  test "an active item grant is lost only in the hand being cleared", %{scope: scope} do
    ws = walker(scope, put_in(spirit_walker(), ["allocated", "1140"], "int"))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:equip, ws.slots["main1"], "main2", :current, "2"})

    rows = compare(scope, ws, :two, :effigy, "1-main1")
    changes = best(rows.without_item).route.changes
    assert Enum.any?(changes["1"].lost, &String.contains?(&1, "Discipline"))
    refute Enum.any?(changes["2"].lost, &String.contains?(&1, "Discipline"))
  end

  test "Assassin can remove an unpinned Lethal Venom for stacking and compare passive drawbacks", %{scope: scope} do
    ws = workspace(scope)
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    rows = compare(scope, ws, :stack, :snakebite, "1-gloves")
    assert best(rows.direct).verdict.status == :blocked
    assert best(rows.direct).source == :active
    fitted = best(rows.with_item)
    assert fitted.works?
    assert fitted.route.delta.refunded == ["22050"]
    assert fitted.verdict.active == [:snakebite]
    control = best(rows.without_item)
    assert control.works?
    assert control.route.budget.passive > fitted.route.budget.passive
    assert Enum.any?(control.verdict.notes, &String.contains?(&1, "20%"))
    assert Enum.any?(rows.without_item.options, &(:building in &1.verdict.active))
    assert Enum.any?(rows.without_item.options, &(:stacking in &1.verdict.active))
    refute Enum.any?(rows.without_item.options, &(:toxicity in &1.verdict.active))

    {:ok, tree} = Trees.fetch(ws.plan["revision"])
    goal = poison_goal(tree, ws.plan, :lethal)
    assert {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    pinned = compare(scope, ws, :stack, :snakebite, "1-gloves")

    for row <- [pinned.with_item, pinned.without_item], choice <- row.options do
      assert choice.route.tree["allocated"]["22050"]
      assert choice.verdict.status == :blocked
      refute choice.works?
    end
  end

  test "guide hand warnings use the guide's own gloves independently of private equipment", %{scope: scope} do
    mace = %{"item" => "unique:335", "importance" => "essential"}
    gloves = %{"item" => "unique:77", "importance" => "essential"}
    plan = Map.merge(spirit_walker(), %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => %{"main1" => mace}})

    planned = walker(scope, put_in(plan, ["gear", "gloves"], gloves))
    rows = compare(scope, planned, :three, :effigy, "1-off1")
    refute best(rows.direct).route.trial.guide_warning

    private = plan |> Map.put("id", Ecto.UUID.generate()) |> put_in(["allocated", "1140"], "str")
    ws = walker(scope, put_in(private, ["allocated", "11825"], "str"))
    assert {:ok, equipped} = Explore.change(scope, ws, {:save, nil, item("unique:77"), "gloves", :current, "1"})
    rows = compare(scope, equipped, :three, :effigy, "1-off1")
    assert best(rows.direct).route.trial.guide_warning =~ "Giant’s Blood"
  end

  test "Gear pairing warnings follow the proposed tree when it adds Giant’s Blood", %{scope: scope} do
    mace = %{"item" => "type:Two Hand Mace", "stats" => []}
    plan = Map.merge(spirit_walker(), %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => %{"main1" => mace}})
    ws = walker(scope, plan, %{pins: %{"32349" => true}, level: 100, campaign: 24})
    rows = compare(scope, ws, :three, :effigy, "1-off1")
    assert best(rows.direct).route.trial.guide_warning =~ "Giant’s Blood"
    replanned = best(rows.with_item)
    assert replanned.works?
    assert replanned.route.tree["allocated"]["32349"]
    assert is_nil(replanned.route.trial.guide_warning)
    assert {:ok, id} = Explore.apply_route(scope, ws, replanned.route, {:copy, "Sceptre and mace"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.plan["gear"]["main1"] == mace
    assert copy.plan["gear"]["off1"]["item"] == "unique:443"
  end

  test "an unverified off-hand source leaves a second companion uncertain on the other set", %{scope: scope} do
    ws = walker(scope)
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"int" => 5})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:471"), "main2", :current, "2"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "off2", :current, "2"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:283"), "body", :current, "1"})
    control = compare(scope, ws, :two, :fostering, "1-body").without_item
    alt = Enum.find(control.options, &(not &1.kinship and &1.works?))
    assert alt.sets["2"].verdict.status == :provisional
    assert alt.losses == [{"2", :uncertain_second}]
  end

  test "Pathfinder shows the increased poison limit alongside its duration penalty", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    plan = Map.put(Yap.Builds.Plan.new(tree, "Ranger", false), "ascendancy", "Ranger3")
    ws = workspace(scope, plan)
    rows = compare(scope, ws, :stack, :snakebite, "1-gloves")
    alternative = Enum.find(rows.without_item.options, &(:toxicity in &1.verdict.active))
    assert alternative.works?
    assert Enum.any?(alternative.verdict.notes, &String.contains?(&1, "doubles your poison limit"))
    assert Enum.any?(alternative.route.changes["1"].gained, &String.contains?(&1, "doubles your poison limit"))
    assert {_, {-50, _}} = alternative.route.changes["1"].metrics.final_poison_duration
  end

  test "Assassin's alternative for Necrotic Poison keeps the dagger without crediting the spear", %{scope: scope} do
    ws = workspace(scope, shadow([]))
    assert {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    rows = compare(scope, ws, :necrotic, :splinter, "1-main1")
    spear = best(rows.with_item)
    alternative = best(rows.without_item)
    assert spear.verdict.status == :conditional
    assert spear.verdict.active == [:splinter]
    assert Enum.any?(spear.route.changes["1"].gained, &String.contains?(&1, "Spear Throw"))
    assert spear.route.changes["1"].missing_weapons == ["Viper Strike"]
    assert alternative.verdict.status == :conditional
    assert alternative.verdict.active == [:lethal]
    assert alternative.route.changes["1"].missing_weapons == []
    assert alternative.route.budget.ascendancy == 2
    assert alternative.route.budget.passive == 0
  end

  test "Plaguefinger changes a calculated replan but a hypothetical copy cannot equip it", %{scope: scope} do
    ws = workspace(scope, shadow([]))
    weapon = measured_dagger(physical: {8, 12}, fire: {180, 230})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_limit, level: 65, campaign: 24}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    rows = compare(scope, ws, :all_hits, :plaguefinger, "1-gloves")
    current = best(rows.current).route
    direct = best(rows.direct).route
    proposed = best(rows.with_item).route
    alternative = best(rows.without_item).route
    assert Target.result(current).after.value == Target.result(proposed).before.value
    assert Target.score(direct) > Target.score(current)
    assert Target.score(proposed) > Target.score(direct)
    assert Target.score(proposed) > Target.score(alternative)
    assert Target.result(proposed).after.all_damage
    refute Target.result(alternative).after.all_damage
    refute alternative.tree == proposed.tree
    assert {:ok, copy} = Explore.confirm_route(scope, ws, proposed, :copy)
    refute Target.result(copy).after.all_damage
    assert Target.score(copy) < Target.score(proposed)
    assert {:ok, saved} = Explore.open(scope, ws.plan["id"])
    assert saved.slots == ws.slots
  end

  test "the gloved replan checks a stronger physical tree found without the gloves", %{scope: scope} do
    plan = put_in(shadow([]), ["skills", Access.at(0), "supports"], [])
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    weapon = measured_dagger(physical: {30, 60})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})

    start = %Objective{ascendancy: "Shadow1", kind: :tree, level: 91, campaign: 24, weights: %{poison: 5, faster: 5}}
    {:ok, %{routes: [weighted | _]}} = Routing.run(ws, :current, start)
    {:ok, {ws, _}} = Explore.apply_route(scope, ws, weighted, :replace)
    goal = %{start | primary: :viper_limit, weights: %{}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    rows = compare(scope, ws, :all_hits, :plaguefinger, "1-gloves")
    armed = best(rows.with_item).route
    plain = best(rows.without_item).route
    assert Target.result(armed).after.all_damage
    refute Target.result(plain).after.all_damage
    assert Target.score(armed) >= Target.score(plain)
    assert Target.score(plain) > 3_084
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
  end

  test "Connect pins with no destinations keeps existing purchases for a calculated comparison", %{scope: scope} do
    ws = workspace(scope, shadow())
    weapon = measured_dagger(physical: {12, 30}, fire: {100, 200})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", kind: :route, primary: :viper_limit, level: 65, campaign: 24}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    rows = compare(scope, ws, :all_hits, :plaguefinger, "1-gloves")

    for row <- [rows.with_item, rows.without_item] do
      assert best(row).route.delta.refunded == []
      assert best(row).route.delta.totals.added <= 8
      assert Target.score(best(row).route) > 0
    end
  end

  test "Discover respects the Connect pins detour budget even when Extend scores higher", %{scope: scope} do
    weapon = measured_dagger(physical: {12, 30}, fire: {100, 200})
    ws = workspace(scope, shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, weapon, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    goal = %Objective{ascendancy: "Shadow1", kind: :tree, primary: :viper_limit, level: 65, campaign: 24}
    {:ok, %{routes: [full | _]}} = Routing.run(ws, :current, goal)
    {:ok, {ws, _}} = Explore.apply_route(scope, ws, full, :replace)
    goal = %{goal | kind: :route, pins: %{"10364" => true}}
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    {:ok, %{routes: [preferred | _]}} = Routing.run(ws, :current, goal)
    assert preferred.budget.passive <= 9
    assert Target.score(full) > Target.score(preferred)
    rows = compare(scope, ws, :all_hits, :plaguefinger, "1-gloves")
    assert best(rows.with_item).route.tree == preferred.tree
    assert best(rows.without_item).route.budget.passive <= 9
  end

  test "complete replans share the same weighted goals and allowances", %{scope: scope} do
    ws = workspace(scope)
    {:ok, tree} = Trees.fetch(ws.plan["revision"])

    goal = %{
      poison_goal(tree, ws.plan, :lethal)
      | kind: :tree,
        weights: %{poison: 8, life_percent: 5},
        level: 58,
        campaign: 0,
        ascendancy_points: 4
    }

    assert {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    rows = compare(scope, ws, :all_hits, :plaguefinger, "1-gloves")
    assert best(rows.with_item).works?
    refute best(rows.without_item).works?

    for row <- [rows.with_item, rows.without_item] do
      choice = best(row)
      assert choice.route.budget.limit == 57
      assert choice.route.budget.ascendancy_limit == 4
      assert choice.route.budget.passive > 30
      assert choice.route.insights.benefits != []
      assert choice.goal == goal
      assert Map.take(choice.route.tree["allocated"], Map.keys(goal.pins)) == goal.pins
    end

    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
  end

  test "invalid choices, absent sets, another owner and stale goals cannot run or apply a comparison", %{scope: scope} do
    ws = walker(scope)
    run = fn user, set, choice -> Explore.compare_item(user, ws, :current, set, :two, :effigy, choice) end
    assert {:error, :invalid} = run.(scope, "1", "3-gloves")
    assert {:error, :invalid} = run.(scope, "3", "1-main3")
    assert {:error, :unavailable} = run.(user_scope_fixture(), "1", "1-main1")
    assert {:ok, data} = run.(scope, "1", "1-main1")
    proposal = best(data.rows.with_item).route
    assert {:ok, revised} = Explore.save_goal(scope, ws, :current, %{data.goal | level: 65})
    assert {:error, :stale} = run.(scope, "1", "1-main1")
    assert {:error, :stale} = Explore.apply_route(scope, revised, proposal, {:copy, "outdated"})
  end

  test "a glove trial can refund Way of the Stonefist unless it is required", %{scope: scope} do
    monk = %{
      shadow([])
      | "class" => "Monk",
        "ascendancy" => "Monk1",
        "allocated" => %{"52295" => true, "39595" => true}
    }

    ws = workspace(scope, monk)
    rows = compare(scope, ws, :all_hits, :plaguefinger, "1-gloves")
    assert best(rows.direct).source == :transformed
    assert best(rows.with_item).works?
    assert best(rows.with_item).route.delta.refunded == ["39595"]
    goal = %Objective{ascendancy: "Monk1", pins: %{"39595" => true}}
    assert {:ok, ws} = Explore.save_goal(scope, ws, :current, goal)
    pinned = compare(scope, ws, :all_hits, :plaguefinger, "1-gloves")
    refute best(pinned.with_item).works?
    assert best(pinned.with_item).source == :transformed
  end

  test "set III from a milestone preserves each set, its mastery and the linked skills on a copy", %{scope: scope} do
    base = %{shadow([]) | "class" => "Duelist", "ascendancy" => nil}

    step = duelist_milestone()

    ws = workspace(scope, Map.put(base, "milestones", [step]))
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main3", 0, "3"})
    rows = compare(scope, ws, :necrotic, :splinter, "1-main3", 0, "3")
    spear = best(rows.with_item)
    assert spear.verdict.active == [:splinter]
    assert spear.sets["1"].verdict.status == :missing
    assert spear.sets["2"].verdict.status == :missing
    assert spear.route.tree["sets"] == step["sets"]
    assert spear.route.changes["3"].missing_weapons == ["Viper Strike"]

    assert Enum.map(spear.sets["3"].verdict.resources.sockets, &{&1.name, &1.spirit}) ==
             [{"Herald of Plague", 30}, {"Deadly Herald", 20}, {"Blink", 60}]

    assert Enum.map(spear.sets["2"].verdict.resources.sockets, & &1.name) == ["Blink"]
    assert {:ok, id} = Explore.apply_route(scope, ws, spear.route, {:copy, "Weapon III"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.plan["gear"]["main3"]["item"] == "unique:336"
    assert copy.plan["sets"] == step["sets"]
    assert copy.plan["skills"] == step["skills"]
    assert copy.slots == ws.slots
    assert copy.items == ws.items
  end
end
