defmodule Yap.MilestoneTest do
  use Yap.DataCase, async: true

  alias Yap.{Builds, Trees}
  alias Yap.Builds.Plan
  import Yap.UsersFixtures

  setup do
    {:ok, tree} = Trees.fetch(hd(Trees.versions()).revision)
    entry = %{"ascendancy" => nil, "title" => "1 point", "allocated" => %{"13828" => true}}

    second = %{
      "title" => "Act 2",
      "ascendancy" => "Ranger1",
      "allocated" => %{"61461" => true, "42416" => "59542"},
      "sets" => %{"1" => %{"56651" => true}}
    }

    plan = Plan.new(tree, "Ranger", false) |> Map.put("milestones", [entry, second])
    %{tree: tree, entry: entry, second: second, plan: plan}
  end

  test "a revision saves named snapshots in order and its retry cannot erase them", %{
    plan: plan,
    entry: entry,
    second: second
  } do
    owner = user_scope_fixture()
    assert {:ok, 1} = Builds.save(owner, plan)
    assert {:ok, 1} = Builds.save(owner, plan)
    assert {:error, :conflict} = Builds.save(owner, Map.delete(plan, "milestones"))
    loaded = Builds.load(owner, plan["id"])
    assert loaded["milestones"] == [entry, second]
    assert [%{milestones: 2}] = Builds.list(owner)
    refute Map.has_key?(loaded, "level")
    refute Map.has_key?(loaded, "quests")
    assert {:ok, 2} = Builds.save(owner, %{loaded | "milestones" => [second]})
    assert Builds.load(owner, plan["id"])["milestones"] == [second]
    assert Repo.get_by!(Yap.Builds.Revision, build_id: plan["id"], sequence: 1).plan["milestones"] == [entry, second]
  end

  test "overview and milestone notes match browser text limits and are part of the saved revision", %{
    tree: tree,
    plan: plan,
    entry: a
  } do
    owner = user_scope_fixture()
    overview = String.duplicate("🌟", 4_000)
    instructions = String.duplicate("界", 2_000)
    first = Map.put(a, "notes", instructions)
    second = Map.put(a, "notes", "Line one\n<Line two>")
    draft = Map.merge(plan, %{"notes" => overview, "milestones" => [first, second]})
    assert {:ok, 1} = Builds.save(owner, draft)
    assert {:ok, 1} = Builds.save(owner, draft)
    assert {:error, :conflict} = Builds.save(owner, %{draft | "notes" => "different"})
    assert %{"notes" => ^overview, "milestones" => [^first, ^second]} = Builds.load(owner, draft["id"])

    for bad <- [nil, 1, [], %{}, <<255>>, "bad\0text", overview <> "a"] do
      assert {:error, :invalid} = Plan.validate(tree, %{draft | "notes" => bad})
      assert {:error, :invalid} = Plan.validate(tree, %{draft | "milestones" => [%{first | "notes" => bad}]})
    end

    for bad <- [instructions <> "x", String.duplicate("🌟", 1_001)] do
      assert {:error, :invalid} = Plan.validate(tree, %{draft | "milestones" => [%{first | "notes" => bad}]})
    end
  end

  test "a respec, a repeated title or fewer points than a previous snapshot can be recorded", %{
    tree: tree,
    plan: plan,
    entry: a,
    second: b
  } do
    entries = [b, a, %{b | "title" => a["title"]}]
    assert {:ok, %{"milestones" => ^entries}} = Plan.validate(tree, %{plan | "milestones" => entries})
    assert {:ok, _} = Plan.validate(tree, %{plan | "milestones" => List.duplicate(a, 100)})
    assert {:ok, _} = Plan.validate(tree, %{plan | "milestones" => [%{a | "title" => String.duplicate("🌟", 60)}]})
  end

  test "each snapshot requires a title and a legal independent tree without private metadata", %{
    tree: tree,
    entry: a,
    second: b,
    plan: plan
  } do
    for invalid <- [
          false,
          nil,
          %{},
          [nil],
          List.duplicate(a, 101),
          [Map.delete(a, "title")],
          [%{a | "title" => ""}],
          [%{a | "title" => " \t"}],
          [%{a | "title" => "\u180E"}],
          [%{a | "title" => 12}],
          [%{a | "title" => "wrong\0name"}],
          [%{a | "title" => <<0xFF>>}],
          [%{a | "title" => String.duplicate("🌟", 61)}],
          [Map.put(a, "level", 20)],
          [%{b | "ascendancy" => "Witch3"}],
          [put_in(b, ["allocated", "42416"], true)],
          [%{a | "allocated" => %{"1755" => true}}],
          [Map.put(a, "name", "private")],
          [Map.put(a, "class", "Witch")],
          [Map.put(a, "milestones", [a])]
        ] do
      assert {:error, :invalid} = Plan.validate(tree, %{plan | "milestones" => invalid})
    end

    assert {:ok, _} = Plan.validate(tree, %{plan | "milestones" => []})
  end
end
