defmodule Yap.ExploreFixtures do
  alias Yap.{Builds, Explore, Gems, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.Objective

  @tree "1a72b08b75823aae3110523a81f164a99511e7e7"
  @path ~w(10364 17248 22050 24165 25557 30555 32984 33387 33755 39105 41029 4203 42596 4328 46034 49046 53960 55342 8569)
  @dagger "base:Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger1"
  @ring "base:Metadata/Items/Rings/FourRingLake2"

  def dagger, do: @dagger

  # The same initial survey and verification as the supervised character
  # search. Stop before refinement when testing the choices it produces.
  # This path is independent of the foreground route generation lock.
  def initial_search(scope, draft) do
    Yap.Explore.CharacterPlan.search(scope, draft, :latest, 0, fn _, _ -> :ok end)
  end

  def another_catalogue(ws, offset) do
    alias Yap.{Gear, Repo}
    original = Repo.get!(Gear.Snapshot, ws.revision)
    {:ok, data} = Gear.fetch(ws.revision)
    revision = Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)
    blob = Map.put(data, "revision", revision) |> JSON.encode!() |> :zlib.gzip()

    Repo.insert!(
      %{original | revision: revision, catalogue: blob, published_at: DateTime.add(original.published_at, offset)},
      log: false
    )

    ExUnit.Callbacks.on_exit(fn ->
      :persistent_term.erase({Gear, revision})
      :persistent_term.erase({Gear.Picker, revision})
    end)

    revision
  end

  # Simulate the window between a committed profile change and delivery of
  # the PubSub message. The pending browser action must still revalidate.
  def change_level_without_notification(scope, ws, level) do
    collection = Explore.Collection.load(scope, ws.plan)
    id = ws.plan["id"]
    profile = collection.loadouts[id] || %{"slots" => ws.slots}
    profile = Map.merge(profile, %{"level" => level, "sequence" => ws.plan["sequence"]})
    Explore.Collection.store(scope, put_in(collection.loadouts[id], profile))
  end

  def measured_dagger(ranges) do
    damage = for {type, {low, high}} <- ranges, into: %{}, do: {to_string(type), %{"min" => low, "max" => high}}
    Map.put(item(@dagger), "damage", damage)
  end

  def assassin(revision) do
    {:ok, tree} = Trees.fetch(revision)

    Map.merge(Plan.new(tree, "Shadow", false), %{
      "ascendancy" => "Shadow1",
      "gem_revision" => Gems.latest()[Gems.patch(tree.version)],
      "skills" => shadow([])["skills"]
    })
  end

  def ring, do: @ring
  def item(id, rolls \\ %{}), do: %{"item" => id, "rolls" => rolls}

  # 24 ordinary points including Trusted Kinship next to Easy Going,
  # plus two Spirit Walker points ending in The Natural Order.
  def spirit_walker(revision \\ @tree) do
    {:ok, tree} = Trees.fetch(revision)

    travel =
      Map.new(~w(1140 11825 15507 21280 2582 27500 27705 28050 34015 35901 48116 48401 54984 61312 63888), &{&1, "dex"})

    nodes = Map.new(~w(10315 13828 27048 28475 31129 39495 39887 41861 45228 47375 63618), &{&1, true})

    Plan.new(tree, "Huntress", false)
    |> Map.merge(%{
      "ascendancy" => "Huntress2",
      "allocated" => Map.merge(nodes, travel),
      "gem_revision" => Gems.latest()[Gems.patch(tree.version)],
      "skills" => [
        %{"id" => "SkillGemWolfPack", "set" => "all", "supports" => []},
        %{"id" => "SkillGemTameBeast", "set" => "1", "supports" => []}
      ]
    })
  end

  def shadow(keys \\ @path) do
    {:ok, tree} = Trees.fetch(@tree)
    nodes = Map.new(keys, fn key -> {key, if(tree.nodes[key]["isGenericAttribute"], do: "dex", else: true)} end)

    Plan.new(tree, "Shadow", false)
    |> Map.merge(%{
      "ascendancy" => "Shadow1",
      "allocated" => nodes,
      "gem_revision" => Gems.latest()["1.0.1"],
      "skills" => [%{"id" => "SkillGemViperStrike", "set" => "all", "supports" => ["SupportGemDeadlyPoisonTwo"]}]
    })
  end

  # Level 90 Assassin. Two independent links through a loop mean that
  # refunding both can disconnect otherwise unrelated parts of the tree.
  def poison_assassin do
    plan = shadow(~w(
      1420 1599 1990 2408 2500 3597 3640 4083 4743 5048 5655 6030 6078 7054 7294 7576 8560 10364 10733
      11604 12174 12237 12253 12925 13799 14262 14267 14658 14882 15671 16387 17088 17101 17372 17724
      18055 18864 20916 21746 22517 23374 24958 25055 25362 26598 27513 27910 28272 28976 29458 29517
      31273 31286 32183 32701 32896 33463 33866 34015 35173 35644 35696 35985 36479 36576 36778 36931
      37026 37250 37691 38025 38676 39307 39881 40462 41017 41580 41877 42118 42596 42750 42857 42959
      43677 44360 44553 45012 45193 45304 46782 47009 49220 49485 49996 51741 52695 53595 53698 53938
      54984 56045 56761 57230 58915 59644 60138 61119 61196 62438 63431 64325 64462 64667 65009
    ))

    put_in(plan, ["skills", Access.at(0), "supports"], [])
  end

  # Resolve the reference by game identity, rather than assuming a socket
  # number or translated passive name belongs to the same skill next patch.
  def poison_goal(tree, state, style) when style in [:lethal, :stacking] do
    branch = Objective.branch(tree.classes["Shadow"], "Shadow1")
    ids = Map.new(tree.nodes, fn {key, node} -> {node["id"], key} end)
    lethal = ids["AscendancyShadow1Notable3"]

    {targets, avoid} =
      case style do
        :lethal -> {[lethal, ids["shadow_poison2_"], ids["poison18"]], []}
        :stacking -> {[ids["AscendancyShadow1Small3"], ids["poison18"], ids["poison30"]], [lethal]}
      end

    if branch["name"] == "Assassin" and not Enum.member?(targets ++ avoid, nil) do
      goal = %Objective{ascendancy: branch["id"], pins: Map.new(targets, &{&1, true}), excluded: MapSet.new(avoid)}
      if Objective.validate(tree, "Shadow", state, goal) == :ok, do: goal
    end
  end

  # Entwined Realities and a connected Scarred Faith keystone. The extra
  # ordinary purchases can use its radius without a physical path.
  def entwined(extra \\ []) do
    travel = Map.new(~w(28002 32194 37629 45923 48305 52319 55933), &{&1, "int"})
    passives = Map.new(~w(5571 11335 32905 47190 49547 50084) ++ extra, &{&1, true})
    %{"ascendancy" => "Druid1", "allocated" => Map.merge(travel, passives)}
  end

  def duelist_milestone do
    %{
      "title" => "Masteries",
      "ascendancy" => "Duelist1",
      "allocated" => %{"34463" => true, "50042" => true},
      "sets" => %{"1" => %{"8478" => true}, "3" => %{"59915" => true, "32805" => true}},
      "skills" => [
        %{"id" => "SkillGemHeraldOfPlague", "supports" => ["SupportGemDeadlyHeralds"], "set" => "13"},
        %{"id" => "SkillGemViperStrike", "supports" => [], "set" => "3"},
        %{"id" => "SkillGemBlink", "supports" => [], "set" => "all"}
      ]
    }
  end

  def workspace(scope, plan \\ shadow()) do
    {:ok, 1} = Builds.save(scope, plan)
    {:ok, ws} = Explore.open(scope, plan["id"])
    ws
  end
end
