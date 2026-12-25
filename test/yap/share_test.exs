defmodule Yap.ShareTest do
  use Yap.DataCase, async: true

  alias Yap.{Builds, Trees}
  alias Yap.Builds.{Plan, Share}
  import Yap.UsersFixtures

  setup do
    {:ok, tree} = Trees.fetch(List.last(Trees.versions()).revision)

    entry = %{
      "title" => "Act 2",
      "ascendancy" => "Ranger1",
      "allocated" => %{"61461" => true, "42416" => "59542"},
      "sets" => %{"1" => %{"56651" => true}}
    }

    plan = Plan.new(tree, "Ranger", false) |> Map.put("milestones", [entry])
    %{plan: plan, id: plan["id"], tree: tree}
  end

  test "an account link is pinned to one acknowledged revision and one exact export", %{plan: plan, id: id, tree: tree} do
    owner = user_scope_fixture()
    visitor = user_scope_fixture()
    assert {:ok, 1} = Builds.save(owner, plan)
    assert {:error, :invalid} = Builds.share(nil, id, 1)
    assert {:error, :conflict} = Builds.share(visitor, id, 1)
    assert {:error, :conflict} = Builds.share(owner, id, 2)
    assert {:ok, token} = Builds.share(owner, id, 1)
    assert {:ok, ^token} = Builds.share(owner, id, 1)
    assert Repo.aggregate(Share, :count) == 1
    assert token =~ ~r/\A[A-Za-z0-9_-]{32}\z/

    first = Builds.shared(nil, token)
    assert first["id"] == "share-" <> token
    assert first["version"] == tree.version
    assert first["revision"] == tree.revision
    assert first["milestones"] == plan["milestones"]
    assert first["sequence"] == 1
    refute JSON.encode!(first) =~ id
    refute JSON.encode!(first) =~ owner.user.id
    refute Builds.load(visitor, id)
    assert {:error, :invalid} = Builds.save(visitor, first)

    assert {:ok, 2} = Builds.save(owner, %{plan | "name" => "More changes", "sequence" => 1, "milestones" => []})
    assert {:error, :conflict} = Builds.share(owner, id, 1)
    assert {:ok, another} = Builds.share(owner, id, 2)
    refute another == token
    assert Builds.shared(visitor, another)["name"] == "More changes"
    assert Builds.shared(visitor, token) == first
    assert Builds.shared(nil, token) == first
  end

  test "account and device shares omit notes before fingerprinting and storing unless explicitly included", %{
    id: id,
    plan: plan
  } do
    owner = user_scope_fixture()
    [original] = plan["milestones"]
    annotated = Map.put(original, "notes", "Link this after the trial.")
    draft = Map.merge(plan, %{"notes" => "My overview", "milestones" => [annotated, original]})
    assert {:ok, 1} = Builds.save(owner, draft)
    local = %{draft | "sequence" => 1}
    assert {:ok, bare} = Builds.share(owner, id, 1)
    assert {:ok, guided} = Builds.share(owner, id, 1, true)
    assert {:ok, ^bare} = Builds.share(owner, id, 1, false)
    assert {:ok, ^guided} = Builds.share(owner, id, 1, true)
    assert {:ok, device} = Builds.share_device(nil, id, local)
    assert {:ok, ^device} = Builds.share_device(nil, id, Plan.without_notes(local))
    assert {:ok, guided_device} = Builds.share_device(nil, id, local, true)
    assert {:error, :invalid} = Builds.share_device(nil, id, local, "true")
    assert {:ok, 2} = Builds.save(owner, %{local | "notes" => "Later", "milestones" => []})
    assert Repo.aggregate(Share, :count) == 4

    for token <- [bare, device] do
      stored = Repo.get_by!(Share, token: token).plan
      refute Map.has_key?(stored, "notes")
      assert stored["milestones"] == [original, original]
      assert Builds.shared(nil, token)["milestones"] == stored["milestones"]
    end

    for token <- [guided, guided_device] do
      assert %{"notes" => "My overview", "milestones" => [^annotated, ^original]} = Builds.shared(nil, token)
    end
  end

  test "device snapshots omit private fields and cannot claim a different patch name", %{
    plan: draft,
    id: id,
    tree: tree
  } do
    input =
      Map.merge(draft, %{
        "sequence" => 7,
        "updatedAt" => 2,
        "version" => "made up",
        "draft" => %{"notes" => "secret"},
        "example" => true,
        "owner" => "another account"
      })

    assert {:ok, token} = Builds.share_device(nil, id, input)
    assert {:ok, ^token} = Builds.share_device(user_scope_fixture(), id, Map.drop(input, ["owner", "draft"]))
    result = Builds.shared(nil, token)
    assert result["version"] == tree.version
    assert result["sequence"] == 7
    assert result["milestones"] == draft["milestones"]
    assert Map.take(result, ~w(owner updatedAt example draft)) == %{}
    refute Repo.get(Builds.Build, id)
    assert {:ok, changed} = Builds.share_device(nil, id, %{input | "name" => "Independent device"})
    refute changed == token
    assert Builds.shared(nil, token) == result
  end

  test "malformed and unsupported links or device plans reveal and persist nothing", %{plan: draft, id: id} do
    plan = %{draft | "sequence" => 1}
    assert {:error, :invalid} = Builds.share_device(nil, Ecto.UUID.generate(), plan)
    assert {:error, :invalid} = Builds.share_device(nil, "bad", %{plan | "id" => "bad"})

    for bad <- [
          nil,
          %{},
          draft,
          %{plan | "sequence" => 2_147_483_648},
          %{plan | "sequence" => 1.0},
          %{plan | "revision" => String.duplicate("a", 40)},
          %{plan | "allocated" => %{"123" => "invalid"}},
          %{plan | "milestones" => [Map.put(hd(plan["milestones"]), "private", "hidden")]}
        ] do
      assert {:error, :invalid} = Builds.share_device(nil, id, bad)
    end

    for bad <- [nil, "", "not-a-link", id, String.duplicate("!", 32), String.duplicate("A", 32)] do
      refute Builds.shared(nil, bad)
    end

    assert Repo.aggregate(Share, :count) == 0
  end
end
