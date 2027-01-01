defmodule Yap.Explore.CharacterSearchTest do
  use Yap.DataCase, async: false

  alias Yap.{Builds, Trees}
  alias Yap.Calculations.{Fight, Priorities}
  alias Yap.Explore.{CharacterPlan, Routing}
  alias Yap.Explore.CharacterPlan.{Candidates, Draft, Loadout}
  import Yap.UsersFixtures

  test "a Titan can replace a high-weight detour with a verified gain at the requested level" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Warrior")
    assert {:error, :mana} = Draft.change(scope, d, {:settings, %{"mana" => "0"}})
    assert {:error, :mana} = Draft.change(scope, d, {:settings, %{"recovery" => "-1"}})

    {:ok, d} =
      Draft.change(
        scope,
        d,
        {:settings, %{"ascendancy" => "Warrior1", "style" => "melee", "mana" => "1000", "recovery" => "20"}}
      )

    d = %{d | synergy: :falling_thunder}

    publish = fn p, result ->
      if p.stage != :comparing do
        Process.put(:progress, p)
        if p.checked == 0, do: Process.put(:initial, result.choices)
      end
    end

    assert {:ok, result} = CharacterPlan.search(scope, d, :latest, 4, publish)
    assert best = Enum.find(result.choices, &(&1.direction[:sequence] == {:falling_thunder, :power}))
    id = best.plan["id"]
    first = Enum.find(Process.get(:initial), &(&1.plan["id"] == id))
    assert best.plan["skills"] == first.plan["skills"]
    assert best.equipment == first.equipment
    assert best.budget.passive == first.budget.passive and best.budget.passive == 113
    assert best.budget.ascendancy == 8
    assert Fight.preserves?(first.encounter, best.encounter)
    initial = first.encounter.fight
    chosen = best.encounter.fight
    assert chosen.normal.sustained > initial.normal.sustained
    assert chosen.normal.minimum_life >= initial.normal.minimum_life
    assert chosen.normal.count >= initial.normal.count
    assert chosen.normal.basis == :base
    assert chosen.conservative.count == 0
    assert Enum.all?(initial.defences, fn {stat, n} -> chosen.defences[stat] >= n end)
    assert %{kind: :changed, before: a, after: b, points: n} = Process.get(:progress).exchanges[id]
    original = first.plan["allocated"]
    chosen_nodes = best.plan["allocated"]
    assert n == Yap.Calculations.Respec.cost(original, chosen_nodes)
    switched = for {k, v} <- original, chosen_nodes[k], chosen_nodes[k] != v, do: k
    assert Process.get(:progress).exchanges[id].reassigned == length(switched)
    assert n > 0 and a.travel <= n and b.travel <= n
    assert a.damage == initial.normal.sustained and b.damage == chosen.normal.sustained
    assert {:ok, %{fight: ^chosen}} = CharacterPlan.encounter(scope, best, %{"scenario" => "packs"})
    assert {:ok, next} = CharacterPlan.encounter(scope, best, %{"scenario" => "packs", "recovery" => "150"})
    assert next.fight.normal.waits < chosen.normal.waits
    assert {:ok, comparison} = CharacterPlan.combat(scope, best, %{})
    assert comparison.scenario == "packs"
    assert comparison.right.skill == "Falling Thunder"
    assert comparison.right.accountable and comparison.right.output.charged > 0
    assert comparison.left.output.charged == 0
    assert Enum.find(comparison.fields, &(&1.key == :regen)).value == 20
    assert {:ok, ^id} = CharacterPlan.save(scope, d, best, "Thunder")
    assert Builds.load(scope, id)["allocated"] == best.plan["allocated"]
  end

  test "an Oracle needs the physical bridge before buying beyond the Entwined radius" do
    alias Yap.Calculations.{Branches, ClusterBudget, Objective, Routes}
    state = Yap.ExploreFixtures.entwined()
    revision = Enum.find(Trees.versions(), &(&1.version == "1.0.1")).revision
    {:ok, tree} = Trees.fetch(revision)
    {:ok, gear} = Yap.Gear.fetch(Yap.Gear.latest()[Yap.GameData.patch(tree.version)])
    goal = %Objective{ascendancy: "Druid1", kind: :tree, weights: %{accuracy_percent: 5, attack_damage: 5}}
    {:ok, request} = Routes.prepare(tree, "Druid", state, goal)
    profile = Branches.prepare(tree, request, Priorities.prepare(tree, gear, request))

    for room <- 4..12 do
      nodes = ClusterBudget.extend(tree, request, profile, state["allocated"], room)
      assert {:ok, _} = Routes.finish(tree, request, :complete, nodes)
      assert map_size(nodes) <= map_size(state["allocated"]) + room
    end
  end

  test "each saved improvement beats the first tree with the same gear, skills, branch and priorities" do
    scope = user_scope_fixture()
    revision = Enum.find(Trees.versions(), &(&1.version == "1.0.1")).revision

    for {class, fields} <- [
          {"Druid", %{ascendancy: "Druid2", style: "melee", weapon: "talisman", form: "wolf", damage: "cold"}},
          {"Druid", %{ascendancy: "Druid1", style: "caster", weapon: "talisman", form: "wyvern", damage: "fire"}},
          {"Shadow", %{ascendancy: "Shadow1", style: "melee", weapon: "dagger", damage: "poison", mechanic: :all_hits}},
          {"Monk",
           %{
             ascendancy: "Monk3",
             style: "hybrid",
             weapon: "dagger",
             skills: ~w(SkillGemWhirlingBlades SkillGemBladeVortex),
             pins: Map.new(~w(24475 32771 34817 59759), &{&1, true})
           }}
        ] do
      {:ok, base} = Draft.open(scope, class, revision)
      draft = Map.merge(%{base | scenario: :boss}, fields)
      {:ok, ctx} = Draft.load(scope, draft)
      ctx = Map.put(ctx, :inventory, Draft.preview_inventory(scope, draft))
      version = Draft.version(draft, ctx.inventory)
      parent = self()
      key = make_ref()

      report = fn progress, results ->
        if progress.stage == :refining do
          send(parent, {key, progress, results})
        end
      end

      {:ok, result} = CharacterPlan.search(scope, draft, version, 3, report)
      assert_receive {^key, %{improved: 0}, %{choices: initial}}
      assert initial != []
      {progress, last} = latest(key)
      assert progress.failures == 0
      assert progress.checked > 0
      assert result == last
      assert progress.changes != %{} or draft.ascendancy == "Druid1"

      for {first, best} <- refinements(initial, result.choices) do
        assert first.equipment == best.equipment
        assert first.goal == best.goal
        assert best.plan["skills"] == first.plan["skills"]
        assert Map.take(best.plan["allocated"], Map.keys(draft.pins)) == draft.pins
        assert best.budget.passive <= best.budget.limit
        assert best.budget.ascendancy == first.budget.ascendancy
        assert best.plan["ascendancy"] == draft.ascendancy
        assert best.warnings -- first.warnings == []

        template = first.plan |> Map.drop(~w(notes)) |> Map.put("allocated", %{})
        ws = Loadout.workspace(ctx, template, first.equipment)
        {:ok, before} = Routing.refinement(ws, ctx.tree, first.goal, first.plan["allocated"])
        {:ok, after_search} = Routing.refinement(ws, ctx.tree, best.goal, best.plan["allocated"])
        initial_score = elem(Priorities.rank(before.profile, before.best), 0)
        final_score = elem(Priorities.rank(before.profile, after_search.best), 0)

        for pass <- [55, 59] do
          trial = Routing.challenge(before, pass)
          assert trial.failures == 0
          assert trial.attempts == 3
          assert trial.checked > 0
          assert trial.checked >= length(trial.routes)

          for route <- trial.routes do
            assert elem(Priorities.rank(before.profile, route), 0) < initial_score
            assert route.tree["ascendancy"] == draft.ascendancy
            assert route.budget.passive <= route.budget.limit
            assert Map.take(route.tree["allocated"], Map.keys(draft.pins)) == draft.pins
            assert ascendancy_purchases(ctx, route.tree) == ascendancy_purchases(ctx, first.plan)
          end
        end

        if best == first do
          assert final_score == initial_score
          refute Map.has_key?(progress.changes, best.plan["id"])
        else
          case progress.exchanges[best.plan["id"]] do
            %{kind: :changed} ->
              assert Fight.preserves?(first.encounter, best.encounter)
              assert Fight.quality(best.encounter) > Fight.quality(first.encounter) or final_score < initial_score

              assert Enum.all?(first.encounter.fight.defences, fn {key, amount} ->
                       best.encounter.fight.defences[key] >= amount
                     end)

            _ ->
              assert final_score < initial_score
          end

          assert progress.changes[best.plan["id"]] == Routing.priority_changes(before, after_search.best)
          assert progress.changes[best.plan["id"]] != []
        end
      end

      choice = hd(result.choices)
      {:ok, id} = CharacterPlan.save(scope, draft, choice, "Checked #{class}")
      assert Builds.load(scope, id)["allocated"] == choice.plan["allocated"]
    end
  end

  # A stronger version may take the lead within its family. Track the
  # original preview by ID even when its position in the list changes.
  defp refinements(initial, final) do
    family = &Candidates.family(&1.direction)
    assert Enum.map(initial, family) == Enum.map(final, family)
    by_id = Map.new(initial, &{&1.plan["id"], &1})
    assert map_size(by_id) == length(initial)
    assert final == Enum.uniq_by(final, & &1.plan["id"])

    for best <- final do
      first = Map.fetch!(by_id, best.plan["id"])
      assert first.direction == best.direction
      assert Fight.preserves?(first.encounter, best.encounter)
      {first, best}
    end
  end

  defp ascendancy_purchases(ctx, plan) do
    Map.filter(plan["allocated"], fn {key, _} -> not is_nil(ctx.tree.nodes[key]["ascendancyId"]) end)
  end

  defp latest(key, latest \\ nil) do
    receive do
      {^key, progress, result} -> latest(key, {progress, result})
    after
      0 -> latest
    end
  end

  test "a search with a different collection version cannot publish even an initial tree" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")
    draft = %{d | ascendancy: "Druid2", style: "melee"}
    assert {:error, :stale} = CharacterPlan.search(scope, draft, {"old", nil}, 1, fn _, _ -> flunk() end)
  end

  test "only weapon set I can earn passive bonuses in character generation and refinement" do
    scope = user_scope_fixture()
    {:ok, base} = Draft.open(scope, "Sorceress")
    {:ok, d} = Draft.change(scope, base, {:rule, {:require, "unique:498"}})

    d = %{
      d
      | ascendancy: "Sorceress1",
        style: "caster",
        level: 80,
        ascendancy_points: 0,
        pins: %{"33292" => true},
        skills: ["SkillGemBonestorm"],
        weights: %{lightning_damage: 10}
    }

    {:ok, %{choices: [first | _]}} = CharacterPlan.plan(scope, d)
    assert first.equipment.ids["main1"] == "unique:498"
    {:ok, ctx} = Draft.load(scope, d)
    ctx = Map.put(ctx, :inventory, Draft.preview_inventory(scope, d))
    template = first.plan |> Map.drop(~w(notes)) |> Map.put("allocated", %{})
    ws = Loadout.workspace(ctx, template, first.equipment)
    {:ok, search} = Routing.refinement(ws, ctx.tree, first.goal, first.plan["allocated"])
    assert search.best.changes["1"].blockers[:lightning_damage]
    refute search.best.changes["2"].blockers[:lightning_damage]
    refute search.baseline[:lightning_damage]
    assert search.profile.weapon_set == "1"
    assert first.goal.weights.lightning_damage == 10

    # Give the search room to improve even if the level 80 tree is already optimal.
    {:ok, next} = Routing.refinement(ws, ctx.tree, %{first.goal | level: 81}, first.plan["allocated"])
    assert %{routes: [_ | _] = routes} = Routing.challenge(next, 0)

    for route <- [search.best | routes] do
      assert route.tree["allocated"]["33292"]
      refute Priorities.totals(search.profile, route)[:lightning_damage]
      assert %{lightning_damage: amount} = Priorities.totals(%{search.profile | weapon_set: "2"}, route)
      assert is_number(amount) and amount > 0
    end
  end

  test "publish an SSF tree before computing a separate alternative" do
    scope = user_scope_fixture()
    {:ok, draft} = Draft.open(scope, "Shadow")

    draft = %{
      draft
      | ascendancy: "Shadow1",
        style: "melee",
        weapon: "dagger",
        mechanic: :all_hits,
        availability: %{draft.availability | mode: :ssf}
    }

    parent = self()

    report = fn progress, result ->
      if result.choices != [], do: send(parent, {:available, progress.stage, result.fallback != nil})
    end

    {:ok, %{fallback: fallback}} = CharacterPlan.search(scope, draft, :latest, 0, report)
    assert fallback
    refute_received {:available, :comparing, false}
    assert_receive {:available, :alternative, false}
    assert_receive {:available, :comparing, true}
  end

  test "only one of two simultaneous saves can consume a search, even on different directions" do
    alias Yap.Explore.CharacterPlan.Searches
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")
    d = %{d | ascendancy: "Druid2", style: "melee", weapon: "talisman", form: "wolf", damage: "cold"}
    version = Draft.version(d, Draft.preview_inventory(scope, d))
    {:ok, job} = Searches.start(scope, d, version)
    {:ok, %{result: %{choices: [first, second | _]}}} = Searches.follow(scope, job.id, self())
    refute first.optional or second.optional
    assert {:error, :name} = Searches.save(scope, job.id, first, "")
    parent = self()
    supervisor = start_supervised!(Task.Supervisor)

    saves =
      for choice <- [first, second] do
        Task.Supervisor.async(supervisor, fn ->
          send(parent, {:ready, self()})

          receive do
            :save -> Searches.save(scope, job.id, choice, "One build")
          end
        end)
      end

    for %{pid: pid} <- saves, do: assert_receive({:ready, ^pid}, 1_000)
    for task <- saves, do: send(task.pid, :save)
    results = Task.await_many(saves)
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.any?(results, &(&1 in [{:error, :saving}, {:error, :stale}]))
    assert length(Builds.list(scope)) == 1
    assert Searches.latest(scope) == nil
  end

  test "an exhausted local search can still replace a cluster on a short Oracle tree" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")

    draft = %{
      d
      | ascendancy: "Druid1",
        style: "summons",
        skills: ["SkillGemTameBeast"],
        weights: %{armour_percent: 5},
        level: 36,
        campaign: 8,
        ascendancy_points: 2
    }

    key = make_ref()

    report = fn progress, results ->
      if progress.stage == :clusters, do: send(self(), {key, progress, results})
    end

    assert {:ok, %{choices: choices}} = CharacterPlan.search(scope, draft, :latest, 56, report)
    assert_received {^key, before, %{choices: initial}}
    {progress, %{choices: ^choices}} = latest(key)
    # A swap that scores better by giving up Life, Armour or Energy
    # Shield is no longer an improvement. Check every retained version.
    pairs = refinements(initial, choices)
    assert {first, best} = Enum.find(pairs, fn {a, b} -> a.plan["allocated"] != b.plan["allocated"] end)
    assert Enum.any?(best.plan["skills"], &(&1["id"] == "SkillGemTameBeast"))
    assert best.goal.weights.armour_percent == 5
    assert progress.improved > before.improved
    assert progress.failures == 0
    assert first.goal == best.goal
    assert first.plan["allocated"] != best.plan["allocated"]
    assert best.budget.passive <= 43
    assert best.budget.ascendancy == first.budget.ascendancy
  end

  defp waiting_search do
    alias Yap.Explore.CharacterPlan.{Search, Searches}
    parent = self()

    run = fn _, _, version, publish ->
      send(parent, {:launched, self(), version})

      receive do
        :checkpoint ->
          result = %{choices: [:test], fallback: nil, issues: []}
          publish.(%Search{stage: :refining}, result)
          {:ok, result}
      end
    end

    start_supervised!({Searches, name: nil, run: run})
  end

  defp change_stash(scope, draft) do
    {:ok, %{catalogues: catalogues}} = Yap.Stash.open(scope)
    pin = Enum.find(catalogues, &(&1.revision == draft.gear_revision))
    assert {:ok, _} = Yap.Stash.change(scope, pin, {:save, nil, Yap.ExploreFixtures.item(Yap.ExploreFixtures.dagger())})
  end

  test "a detached search can be replaced immediately after a season changes even before its next checkpoint" do
    alias Yap.Explore.CharacterPlan.Searches
    alias Yap.Stash.{Rollover, Season}
    server = waiting_search()
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")
    draft = %{d | ascendancy: "Druid2", style: "melee", use_owned: false}
    version = Draft.version(draft, Draft.preview_inventory(scope, draft))
    assert {:ok, old} = Searches.start(scope, draft, version, server)
    assert_receive {:launched, pid, ^version}, 1_000
    change_stash(scope, draft)
    assert {:error, :running} = Searches.start(scope, %{draft | level: 60}, version, server)

    {:ok, change} = Rollover.preview(scope, Season.active(scope), {:start, "Spring", :archive})
    {:ok, _} = Rollover.confirm(scope, change)
    current = Draft.version(draft, Draft.preview_inventory(scope, draft))
    assert {:ok, next} = Searches.start(scope, draft, current, server)
    refute old.id == next.id
    assert {:error, :unavailable} = Searches.get(scope, old.id, server)
    send(pid, :checkpoint)
    assert_receive {:launched, next_pid, ^current}, 1_000
    send(next_pid, :checkpoint)
    assert {:ok, %{status: :ready}} = Searches.follow(scope, next.id, self(), server)
  end

  test "a stash edit stops detached work that uses owned gear before publishing another tree" do
    alias Yap.Explore.CharacterPlan.Searches
    server = waiting_search()
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")
    draft = %{d | ascendancy: "Druid1", style: "caster", use_owned: true}
    version = Draft.version(draft, Draft.preview_inventory(scope, draft))
    assert {:ok, old} = Searches.start(scope, draft, version, server)
    assert_receive {:launched, pid, ^version}, 1_000
    change_stash(scope, draft)
    send(pid, :checkpoint)
    assert {:ok, %{status: :failed, result: nil, reason: :stale}} = Searches.follow(scope, old.id, self(), server)
  end

  test "a rechecked Life total does not veto an otherwise better Blood Mage route" do
    scope = user_scope_fixture()
    {:ok, base} = Draft.open(scope, "Witch")
    draft = %{base | ascendancy: "Witch2", style: "caster", weapon: "wand", skills: ["SkillGemBoneCage"], level: 35}
    key = make_ref()

    report = fn progress, results ->
      if progress.stage == :refining and progress.attempts == 0, do: send(self(), {key, results.choices})
    end

    assert {:ok, result} = CharacterPlan.search(scope, draft, :latest, 8, report)
    assert_receive {^key, initial}
    assert {first, best} = Enum.find(refinements(initial, result.choices), fn {a, b} -> a.payments != b.payments end)
    assert best.encounter.fight.defences.life > first.encounter.fight.defences.life
    assert first.warnings -- first.payments == best.warnings -- best.payments
    assert best.plan["notes"] =~ hd(best.payments)
    assert {:ok, _} = CharacterPlan.save(scope, draft, best, "Refined Blood Mage")
  end

  test "deep searches reconnect a Duelist's automatic Formative Years choice" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Duelist")
    draft = %{d | ascendancy: "Duelist1", style: "ranged", weapon: "bow", skills: ["SkillGemLightningRod"]}
    {:ok, ctx} = Draft.load(scope, draft)
    ctx = Map.put(ctx, :inventory, Draft.preview_inventory(scope, draft))
    assert {:ok, %{choices: choices}} = CharacterPlan.plan(scope, draft)
    # Keep the Lightning Rod lead for these two improvement rounds. A
    # Lightning Arrow build can now use a rod as its secondary action.
    assert first = Enum.find(choices, &(hd(&1.direction.skills) == "SkillGemLightningRod"))
    assert option = first.plan["allocated"]["30726"]
    refute first.goal.pins["30726"]
    ws = Loadout.workspace(ctx, Map.put(first.plan, "allocated", %{}), first.equipment)
    # Both deep rounds need room to return a strictly better connected tree.
    goal = %{first.goal | level: first.goal.level + 4}
    assert {:ok, search} = Routing.refinement(ws, ctx.tree, goal, first.plan["allocated"])

    for round <- [55, 59] do
      trial = Routing.challenge(search, round)
      assert trial.checked > 0
      assert trial.failures == 0
      assert [_ | _] = trial.routes
      assert Enum.all?(trial.routes, &(&1.tree["allocated"]["30726"] == option))
    end
  end

  test "a fully pinned level two tree has no movable points to refine" do
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")

    draft = %{
      d
      | ascendancy: "Druid1",
        style: "caster",
        weapon: "wand",
        skills: ["SkillGemSpark"],
        level: 2,
        campaign: 0,
        ascendancy_points: 0,
        pins: %{"13855" => true}
    }

    key = make_ref()
    report = fn progress, results -> send(self(), {key, progress, results}) end
    assert {:ok, %{choices: [best]}} = CharacterPlan.search(scope, draft, :latest, 60, report)
    {progress, %{choices: [^best]}} = latest(key)
    assert best.budget.passive == 1
    assert progress.attempts == 0
    assert progress.checked == 0
  end

  test "a full queue leaves an obsolete result available to resume as a draft" do
    alias Yap.Explore.CharacterPlan.Searches
    server = waiting_search()
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")
    draft = %{d | ascendancy: "Druid1", style: "caster", use_owned: true}
    version = Draft.version(draft, Draft.preview_inventory(scope, draft))
    assert {:ok, old} = Searches.start(scope, draft, version, server)
    assert_receive {:launched, pid, ^version}, 1_000
    send(pid, :checkpoint)
    assert {:ok, %{status: :ready}} = Searches.follow(scope, old.id, self(), server)
    change_stash(scope, draft)

    for i <- 1..9 do
      other = user_scope_fixture()
      assert {:ok, job} = Searches.start(other, %{draft | owner: other.user.id}, i, server)
      assert job.status == if(i == 1, do: :running, else: :queued)
    end

    next = Draft.version(draft, Draft.preview_inventory(scope, draft))
    assert {:error, :busy} = Searches.start(scope, %{draft | level: 50}, next, server)
    assert {:ok, %{draft: ^draft}} = Searches.get(scope, old.id, server)
    assert %{status: :stale} = Searches.latest(scope, server)
  end

  test "a replacement for a stale queued search keeps its place and wakes the old listener" do
    alias Yap.Explore.CharacterPlan.Searches
    server = waiting_search()
    scope = user_scope_fixture()
    {:ok, d} = Draft.open(scope, "Druid")
    draft = %{d | ascendancy: "Druid1", style: "caster", use_owned: true}
    first = user_scope_fixture()
    third = user_scope_fixture()
    active = %{draft | owner: first.user.id}
    following = %{draft | owner: third.user.id}
    first_version = Draft.version(active, Draft.preview_inventory(first, active))
    third_version = Draft.version(following, Draft.preview_inventory(third, following))
    old_version = Draft.version(draft, Draft.preview_inventory(scope, draft))

    {:ok, _} = Searches.start(first, active, first_version, server)
    assert_receive {:launched, pid, ^first_version}, 1_000
    {:ok, old} = Searches.start(scope, draft, old_version, server)
    {:ok, _} = Searches.start(third, following, third_version, server)
    listener = self()
    supervisor = start_supervised!(Task.Supervisor)
    waiter = Task.Supervisor.async(supervisor, fn -> Searches.follow(scope, old.id, listener, server) end)
    assert_receive {:search_progress, _, %{status: :queued}}, 1_000

    change_stash(scope, draft)
    version = Draft.version(draft, Draft.preview_inventory(scope, draft))
    assert {:ok, %{status: :queued, id: id}} = Searches.start(scope, draft, version, server)
    assert {:error, :unavailable} = Task.await(waiter)
    send(pid, :checkpoint)
    assert_receive {:launched, next_pid, ^version}, 1_000
    send(next_pid, :checkpoint)
    assert_receive {:launched, last_pid, ^third_version}, 1_000
    send(last_pid, :checkpoint)
    assert {:ok, %{status: :ready}} = Searches.follow(scope, id, self(), server)
  end
end
