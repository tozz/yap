defmodule Yap.Explore.AvailabilityTest do
  use Yap.DataCase, async: false
  alias Yap.{Builds, Explore, Gear, Trees}
  alias Yap.Calculations.{Objective, Target}
  alias Yap.Explore.{Availability, ExclusionList, Trial}
  alias Yap.Gear.Picker
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  @gloves "unique:97"
  @effigy "unique:443"
  @settings %{primary: :viper_opening, equipment: :upgrades, refunds: 0, minimum_life: nil}

  test "an excluded third-set target no longer needs Manifold on a copy or new milestone", %{scope: scope} do
    {:ok, tree} = Trees.fetch(shadow()["revision"])

    plan =
      Yap.Builds.Plan.new(tree, "Duelist", false)
      |> Map.merge(%{
        "ascendancy" => "Duelist1",
        "allocated" => %{"34463" => true, "50042" => true},
        "gear_revision" => Gear.latest()["1.0.1"],
        "gear" => %{"main3" => %{"item" => dagger(), "stats" => []}}
      })

    ws = workspace(scope, plan)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, dagger()})
    goal = %Objective{ascendancy: "Duelist1", pins: %{"34463" => true}, excluded: MapSet.new(["50042"])}
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    refute route.tree["allocated"]["50042"]
    assert {:error, :incompatible} = Explore.confirm_route(scope, ws, route, :replace)
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Two sets"})
    refute Builds.load(scope, id)["gear"]
    {:ok, ws} = Explore.open(scope, plan["id"])
    {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:ok, {with_step, _}} = Explore.apply_route(scope, ws, route, {:milestone, "Early", 0})
    refute hd(with_step.plan["milestones"])["gear"]
    assert with_step.plan["gear"] == plan["gear"]
  end

  setup do
    %{scope: user_scope_fixture()}
  end

  defp poison(scope) do
    ws = workspace(scope, poison_assassin())
    {:ok, ws} = Explore.change(scope, ws, {:level, 90})
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    main = measured_dagger(physical: {30, 60})
    mixed = measured_dagger(physical: {20, 40}, fire: {30, 60})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, main, "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, mixed, "main1", :current, "1"})
    ws
  end

  test "an exclusion removes the Plaguefinger pair for both a drop and every owned copy", %{scope: scope} do
    ws = poison(scope)
    assert {:ok, %{options: [%{kind: :upgrade}]}} = Explore.improve(scope, ws, :current, "1", @settings)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @gloves})
    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", @settings)

    assert {:ok, %{items: [], excluded: [%{role: :plaguefinger}]}} =
             Explore.discover(scope, ws, :current, "1", :all_hits)

    assert {:error, :invalid} = Explore.compare_item(scope, ws, :current, "1", :all_hits, :plaguefinger, "1-gloves")
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@gloves), "gloves", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@gloves), "gloves", :current, "1"})
    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", @settings)
    {:ok, allowed} = Explore.availability(scope, ws, {:allow, @gloves})
    assert allowed.items == ws.items and allowed.slots == ws.slots

    assert {:ok, %{options: [%{kind: :equipment, route: pair}]}} =
             Explore.improve(scope, allowed, :current, "1", @settings)

    assert_in_delta Target.score(pair), 1745.36, 0.01
    {:ok, changed} = Explore.availability(scope, allowed, {:exclude, @gloves})
    assert {:error, :stale} = Explore.confirm_route(scope, allowed, pair, :copy)
    assert {:error, :stale} = Explore.apply_route(scope, changed, pair, {:copy, "Outdated"})
    assert {:error, :stale} = Explore.availability(scope, allowed, {:mode, :ssf})
  end

  test "a required unique must be present on the selected set and survive saving", %{scope: scope} do
    ws = poison(scope)
    {:ok, ws} = Explore.availability(scope, ws, {:require, @gloves})
    assert {:error, :item_conflict} = Explore.availability(scope, ws, {:exclude, @gloves})
    assert {:error, :item_slots} = Explore.availability(scope, ws, {:require, "unique:83"})

    assert {:error, :required_item} =
             Explore.routes(scope, ws, :current, %Objective{ascendancy: "Shadow1", pins: %{"10364" => true}})

    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", %{@settings | equipment: :owned})
    {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@gloves), "gloves", :current, "1"})
    assert {:ok, %{options: [%{route: pair}]}} = Explore.improve(scope, ws, :current, "1", @settings)
    assert {:ok, id} = Explore.apply_route(scope, ws, pair, {:copy, "Pair"})
    assert {:ok, copy} = Explore.open(scope, id)
    assert copy.availability == ws.availability
    assert copy.items[copy.slots["gloves"]]["item"] == @gloves
    refute Map.has_key?(Builds.load(scope, id), "availability")
  end

  test "a hypothetical requirement can be compared but cannot satisfy an equipped item on save", %{scope: scope} do
    ws = workspace(scope)
    {:ok, ws} = Explore.availability(scope, ws, {:require, @gloves})
    {:ok, result} = Explore.compare_item(scope, ws, :current, "1", :all_hits, :plaguefinger, "1-gloves")
    [option | _] = result.rows.with_item.options
    assert option.works?
    refute option.route.trial.copy?
    assert {:error, :required_item} = Explore.confirm_route(scope, ws, option.route, :copy)
    assert {:error, :invalid} = Explore.apply_route(scope, ws, option.route, {:copy, "Missing"})
  end

  test "a preview can use a future required item but the saved equipment must be usable now", %{scope: scope} do
    ws = workspace(scope)
    {:ok, ws} = Explore.change(scope, ws, {:level, 20})
    gloves = Map.put(item(@gloves), "required_level", 80)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, gloves, "gloves", :current, "1"})
    {:ok, ws} = Explore.availability(scope, ws, {:require, @gloves})
    goal = %Objective{ascendancy: "Shadow1", level: 90, pins: %{"10364" => true}}
    {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:error, :required_item} = Explore.confirm_route(scope, ws, route, :copy)

    for action <- [{:copy, "Too early"}, :replace, {:milestone, "Early", 0}] do
      assert {:error, :required_item} = Explore.apply_route(scope, ws, route, action)
    end
  end

  test "worn exclusions stay in reports but cannot subsidize passive or hand recommendations", %{scope: scope} do
    ws = poison(scope)
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@gloves), "gloves", :current, "1"})
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @gloves})
    assert {:ok, report} = Explore.report(scope, ws, :current, "1")
    assert report.coverage.items["gloves"]
    assert {:error, :excluded_item} = Explore.routes(scope, ws, :current, %Objective{})
    assert {:ok, %{options: []}} = Explore.improve(scope, ws, :current, "1", %{@settings | refunds: 1})
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, dagger()})

    assert {:ok, %{singles: 0, pairs: 0, options: []}} =
             Explore.improve(scope, ws, :current, "1", %{@settings | equipment: :owned})

    assert map_size(ws.slots) == 2
  end

  test "Spirit Walker prefers a legal hand over an empty one or a conflicting guide target", %{scope: scope} do
    plan =
      Map.merge(spirit_walker(), %{
        "gear_revision" => Gear.latest()["1.0.1"],
        "gear" => %{"main1" => %{"item" => @effigy, "importance" => "essential"}}
      })

    for {plan, rule, slot} <- [{spirit_walker(), :exclude, "main1"}, {plan, :require, "off1"}] do
      ws = workspace(scope, plan)
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main1", :current, "1"})
      {:ok, ws} = Explore.change(scope, ws, {:spare, nil, item(@effigy), "main1", :current, "1"})
      {:ok, ws} = Explore.availability(scope, ws, {rule, dagger()})
      {:ok, discovery} = Explore.discover(scope, ws, :current, "1", :three)
      [%{selected: selected}] = discovery.items
      assert selected.slot == slot
      assert {:ok, comparison} = Explore.compare_item(scope, ws, :current, "1", :three, :effigy, selected.value)
      assert Enum.any?(comparison.rows.with_item.options, & &1.route.trial.copy?)
    end
  end

  test "Spirit Walker keeps Kinship without advertising an excluded third type", %{scope: scope} do
    ws = workspace(scope, spirit_walker())
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @effigy})
    assert {:ok, %{items: [], current: %{status: :missing}}} = Explore.discover(scope, ws, :current, "1", :three)
    assert {:ok, %{current: %{active: [:kinship]}}} = Explore.discover(scope, ws, :current, "2", :two)
    assert {:error, :invalid} = Explore.compare_item(scope, ws, :current, "1", :three, :effigy, "1-main1")
    assert {:ok, ws} = Explore.availability(scope, ws, {:allow, @effigy})
    assert {:ok, ws} = Explore.availability(scope, ws, {:mode, :ssf})
    assert {:ok, comparison} = Explore.compare_item(scope, ws, :current, "1", :two, :effigy, "1-main1")
    assert [option | _] = comparison.rows.with_item.options
    assert option.drop_only
    refute option.route.trial.copy? or option.route.trial.replace?
    assert {:error, :drop_only} = Explore.confirm_route(scope, ws, option.route, :copy)
    assert {:error, :invalid} = Explore.apply_route(scope, ws, option.route, {:copy, "Not owned"})
    assert hd(comparison.rows.without_item.options).works?

    {:ok, ws} =
      Explore.change(scope, ws, {:spare, nil, item(@effigy, %{"all" => 12, "spirit" => 153}), "main1", :current, "1"})

    assert {:ok, next} = Explore.compare_item(scope, ws, :current, "1", :three, :effigy, "1-main1")
    assert hd(next.rows.with_item.options).route.trial.copy?
  end

  test "private lists are additive snapshots and independent from route settings", %{scope: scope} do
    ws = workspace(scope)
    other = user_scope_fixture()
    assert {:error, :unavailable} = Explore.availability(other, ws, {:exclude, @gloves})
    assert {:error, :invalid} = Explore.availability(scope, ws, {:exclude, "type:Gloves"})
    assert {:error, :invalid} = Explore.availability(scope, ws, {:exclude, "unique:99999"})
    {:ok, picker} = Picker.fetch(ws.plan["version"], ws.revision)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @gloves})
    {:ok, id} = ExclusionList.save(scope, picker, ws.availability, "  League start  ")
    assert {:error, :duplicate_list} = ExclusionList.save(scope, picker, ws.availability, "LEAGUE START")
    assert [%{name: "League start", count: 1}] = ExclusionList.list(scope)
    assert [] == ExclusionList.list(other)
    assert {:error, :missing_list} = ExclusionList.delete(other, id)
    assert {:error, :missing_list} = ExclusionList.fetch(other, id)
    assert {:error, :missing_list} = Availability.change(other, picker, %Availability{}, {:apply, id})
    second = workspace(scope, spirit_walker())
    {:ok, second} = Explore.availability(scope, second, {:exclude, @effigy})
    {:ok, second} = Explore.availability(scope, second, {:apply, id})
    assert second.availability.excluded == MapSet.new([@effigy, @gloves])
    {:ok, second} = Explore.availability(scope, second, {:allow, @gloves})
    {:ok, second} = Explore.availability(scope, second, {:require, @gloves})
    assert {:error, {:list_conflict, ["Plaguefinger"]}} = Explore.availability(scope, second, {:apply, id})
    :ok = ExclusionList.delete(scope, id)
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    goal = %Objective{ascendancy: "Shadow1", pins: %{"10364" => true}}
    {:ok, ws} = Explore.change_goals(scope, ws, :current, {:save, "First", goal})
    [key] = Map.keys(Explore.Goals.named(ws.goals))
    {:ok, ws} = Explore.availability(scope, ws, {:mode, :ssf})
    {:ok, ws} = Explore.save_goal(scope, ws, :current, goal, :reset)
    {:ok, ws} = Explore.change_goals(scope, ws, :current, {:load, key})
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    assert ws.availability.mode == :ssf
    assert ws.availability.excluded == MapSet.new([@gloves])
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 1
  end

  test "a later unique cannot silently disappear from a mixed list on an earlier tree", %{scope: scope} do
    ws = workspace(scope)
    {:ok, picker} = Picker.fetch(ws.plan["version"], ws.revision)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @gloves})
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:517"})
    {:ok, list} = ExclusionList.save(scope, picker, ws.availability, "Trade restrictions")
    {:ok, earlier} = Picker.fetch("1.0.0c", Gear.latest()["1.0.0"])

    assert {:error, {:unmatched, ["Caged Mammoth"]}} =
             Availability.change(scope, earlier, %Availability{}, {:apply, list})

    rules = Availability.restore(earlier, ws.goals.data["availability"])
    assert rules.unresolved == ["Caged Mammoth"]
    assert {:error, :unmatched} = Availability.ready(rules)
    assert {:ok, resolved} = Availability.change(scope, earlier, rules, :drop_unmatched)
    assert resolved.excluded == MapSet.new([@gloves])
  end

  test "lists follow exact unique identities across both supported exports", %{scope: scope} do
    ws = workspace(scope)
    {:ok, picker} = Picker.fetch(ws.plan["version"], ws.revision)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @effigy})
    {:ok, list} = ExclusionList.save(scope, picker, ws.availability, "Unavailable")

    for version <- Trees.versions() do
      {:ok, tree} = Trees.fetch(version.revision)
      rev = Gear.latest()[Yap.GameData.patch(tree.version)]
      {:ok, target} = Picker.fetch(tree.version, rev)
      {:ok, applied} = Availability.change(scope, target, %Availability{}, {:apply, list})
      [id] = Enum.to_list(applied.excluded)
      assert target.items[id].summary.name == picker.items[@effigy].summary.name

      if rev != ws.revision do
        ambiguous = %{target | variants: Map.new(target.variants, fn {k, v} -> {k, v ++ v} end)}
        assert {:error, {:unmatched, [_]}} = Availability.change(scope, ambiguous, %Availability{}, {:apply, list})
        rules = Availability.restore(ambiguous, ws.goals.data["availability"])
        assert {:error, :unmatched} = Availability.ready(rules)
        assert {:ok, %Availability{unresolved: []}} = Availability.change(scope, ambiguous, rules, :drop_unmatched)
      end
    end
  end

  test "new copies clean both interim and primary targets while preserving the original guide", %{scope: scope} do
    plan = shadow()
    target = %{"item" => @gloves, "importance" => "upgrade", "interim" => %{"item" => "unique:83"}}
    step = %{"title" => "Early", "allocated" => %{}, "ascendancy" => nil, "gear" => %{"gloves" => target}}
    plan = Map.merge(plan, %{"gear_revision" => Gear.latest()["1.0.1"], "gear" => step["gear"], "milestones" => [step]})
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, @gloves})
    goal = %Objective{ascendancy: "Shadow1", pins: %{"10364" => true}}
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:ok, id} = Explore.apply_route(scope, ws, route, {:copy, "Filtered"})
    copy = Builds.load(scope, id)
    assert copy["gear"]["gloves"] == %{"item" => "unique:83", "importance" => "upgrade"}
    assert hd(copy["milestones"])["gear"] == copy["gear"]
    assert Builds.load(scope, plan["id"])["gear"] == step["gear"]
    {:ok, ws} = Explore.open(scope, plan["id"])
    assert {:ok, %{routes: [route | _]}} = Explore.routes(scope, ws, :current, goal)
    assert {:ok, {with_step, undo}} = Explore.apply_route(scope, ws, route, {:milestone, "Later", 1})
    assert [^step, added] = with_step.plan["milestones"]
    assert added["gear"] == copy["gear"]
    assert with_step.plan["gear"] == step["gear"]
    assert {:ok, restored} = Explore.undo_route(scope, with_step, undo)
    assert restored.plan["milestones"] == [step]
    empty = Trial.remove_excluded(plan, MapSet.new([@gloves, "unique:83"]))
    refute Map.has_key?(empty, "gear_revision")
    refute hd(empty["milestones"])["gear"]
  end
end
