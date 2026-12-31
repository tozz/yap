defmodule Yap.Explore.CombatTest do
  use Yap.DataCase, async: false

  alias Yap.{Builds, Explore, Trees}
  alias Yap.Builds.Plan
  alias Yap.Explore.{CharacterPlan, Routing}
  alias Yap.Explore.CharacterPlan.Draft
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  @dagger {:chain, :decay, "SkillGemWhirlingBlades", "1", "1"}
  @bow {:chain, :vortex, "SkillGemIceShot", "1", "1"}

  setup do
    {:ok, tree} = Trees.fetch(shadow()["revision"])
    %{scope: user_scope_fixture(), tree: tree}
  end

  defp monk(ctx) do
    plan = Plan.new(ctx.tree, "Monk", false)

    workspace(
      ctx.scope,
      Map.merge(plan, %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true})
      })
    )
  end

  defp preview(scope, ws, action) do
    assert {:ok, proposal} = Explore.preview_sets(scope, ws, :current, %{}, action)
    proposal
  end

  defp compare(scope, ws, source, params \\ %{}) do
    assert {:ok, result} = Explore.combat(scope, ws, :current, "1", source, params)
    result
  end

  test "a Monk with only the Ascendancy can estimate a burst before acquiring a dagger", ctx do
    ws = monk(ctx)
    s = ctx.scope
    source = preview(s, ws, @dagger)
    result = compare(s, ws, source, %{"contacts" => "4"})
    assert result.mode == :rotation
    refute result.left.output.total
    refute result.right.output.measured
    assert result.right.output.first_burst == 2100
    assert result.right.output.attacks == 43
    assert result.right.output.bursts == 14
    assert_in_delta result.right.output.opening, 4 * 3 * 108 * 1.11, 0.0001
    assert_in_delta result.right.output.total, result.right.output.opening * 14, 0.0001
    assert hd(result.notes) =~ "296.17"
    assert result.summary =~ "Partial"
    assert result.right.defence.resistances == %{"chaos" => 14}
    assert_in_delta result.right.defence.taken, 600 * (0.8 + 0.2 * 0.86), 0.001
    assert result.right.defence.lethal == 6000

    # A hypothetical weapon never turns up in the account's inventory or skills.
    changed = compare(s, ws, source, %{"against" => "change"})
    refute changed.left.skill
    assert changed.right.skill == "Whirling Blades"
    {:ok, fresh} = Explore.open(s, ws.plan["id"])
    assert fresh.slots == %{} and fresh.items == %{}
    refute Builds.load(s, ws.plan["id"])["skills"]
    refute Map.has_key?(changed.right, :ctx)
  end

  test "completed hits, not projectiles fired, determine Decay and the better rotation", ctx do
    ws = monk(ctx)
    p = preview(ctx.scope, ws, @dagger)
    run = fn params -> compare(ctx.scope, ws, p, params) end
    zero = run.(%{"contacts" => "0", "hit_left" => "123"})
    assert zero.right.output.bursts == 0
    assert zero.right.output.total == 0
    fastest = run.(%{"contacts" => "50", "hit_left" => "123"})
    assert fastest.right.contacts == 20
    assert fastest.left.contacts == 20
    assert fastest.right.output.sustain > fastest.left.output.sustain
    expensive = run.(%{"contacts" => "4", "hit_left" => "300"})
    assert expensive.left.output.sustain > expensive.right.output.sustain
    assert expensive.right.output.contacts == 172
    assert expensive.right.output.direct == 300 * 172
    assert length(expensive.right.output.buckets) == 10
    assert Enum.sum(expensive.right.output.buckets) == expensive.right.output.total
    fresh = run.(%{"scenario" => "packs", "cycle" => "7"})
    assert fresh.right.output.bursts == 0
    late = run.(%{"start" => "2"})
    assert late.right.output.first_burst == 4100
    assert late.right.output.opening == 0
    delayed = run.(%{"resources" => "limited"})
    assert delayed.right.timeline.cost_wait == 14_800
    assert delayed.right.output.bursts == 7
    unable = run.(%{"resources" => "limited", "mana" => "70"})
    assert unable.right.output.actions == 0
    assert unable.right.timeline.stopped =~ "Mana"
  end

  test "rank and target distance bound connected vortex copies, without counting the original twice", ctx do
    ws = workspace(ctx.scope, Map.put(Plan.new(ctx.tree, "Ranger", false), "ascendancy", "Ranger1"))
    bow = measured_dagger(physical: {100, 100}, fire: {200, 200}) |> Map.put("item", "unique:470")
    {:ok, ws} = Explore.change(ctx.scope, ws, {:spare, nil, bow, "main1", :current, "1"})
    p = preview(ctx.scope, ws, @bow)
    run = fn params -> compare(ctx.scope, ws, p, params) end
    missed = run.(%{"copies" => "0"})
    raw = (200 + 0.75 * 100) * 3.44 * 1.1
    assert_in_delta missed.left.output.direct, raw * 60, 0.001
    assert missed.right.output.attacks == 55
    assert missed.right.output.setup == 4
    assert missed.right.output.interceptions == 12
    assert_in_delta missed.right.output.direct, raw * 43, 0.001
    assert missed.right.output.copied == 0
    close = run.(%{"copies" => "12", "distance" => "6", "vortex" => "20"})
    assert close.right.output.copies == 84
    assert close.right.output.first_copy == 1100
    assert_in_delta close.right.output.copied, raw * 84 * 0.87, 0.001
    assert close.right.output.total > close.left.output.total
    far = run.(%{"distance" => "7"})
    assert far.right.output.total == missed.right.output.total
    assert Enum.any?(far.right.issues, &(&1 =~ "6 m"))
    reset = run.(%{"copies" => "9"})
    assert reset.right.output.copies == 36
    assert reset.right.output.allies == []
    clone = preview(ctx.scope, ws, {:mirage, "SkillGemIceShot", "1"})
    x = compare(ctx.scope, ws, clone, %{"against" => "rotation", "clone" => "120"})
    assert [%{seconds: 15.0, total: 1800.0, triggers: 3}] = x.right.output.allies
    assert x.left.output.allies == []
    unpriced = compare(ctx.scope, ws, clone, %{"against" => "rotation"})
    assert unpriced.right.output.total == x.right.output.total
    refute hd(unpriced.right.output.allies).total
  end

  test "Viper Strike reuses measured pre-mitigation eligibility, controls expiry and separates Plaguefinger", %{
    scope: s
  } do
    ws = workspace(s)

    {:ok, ws} =
      Explore.change(s, ws, {:save, nil, measured_dagger(physical: {20, 50}, fire: {200, 300}), "main1", :current, "1"})

    missing = compare(s, ws, :equipped)
    refute missing.right.output.total
    assert Enum.any?(missing.right.issues, &(&1 =~ "Viper Strike rank"))
    {:ok, ws} = Explore.change(s, ws, {:viper_level, 15})
    plain = compare(s, ws, :equipped)
    {:ok, ws} = Explore.change(s, ws, {:save, nil, item("unique:97"), "gloves", :current, "1"})
    all = compare(s, ws, :equipped)
    assert all.left.output.attacks == 7
    assert all.left.output.poison.blocked == 0
    assert all.left.timeline.pause > 20_000
    assert all.left.timeline.cooldown_wait == 0
    assert all.left.output.ordinary > all.right.output.ordinary
    assert all.right.output.direct == plain.right.output.direct
    assert all.right.output.ordinary > plain.right.output.ordinary
    assert %{eligible: 1, limit: 1, peak: 1, blocked: 53, expected: 3.0} = all.right.output.poison
    fire = compare(s, ws, :equipped, %{"target_elemental" => "75"})
    assert fire.right.output.direct < all.right.output.direct
    assert fire.right.output.ordinary == all.right.output.ordinary
    chaos = compare(s, ws, :equipped, %{"target_chaos" => "50"})
    assert_in_delta chaos.right.output.ordinary, all.right.output.ordinary / 2, 0.001
    swap = compare(s, ws, :equipped, %{"against" => "2"})
    assert swap.left.output.total == all.right.output.total
    refute swap.right.output.total
    assert swap.right.issues |> hd() =~ "equipped weapon"
  end

  test "Spirit Walker and Squire allow an observed party rate without changing the player total", ctx do
    s = ctx.scope
    ws = workspace(s, spirit_walker())
    team = compare(s, ws, :equipped, %{"ally" => "120", "uptime" => "15"})
    assert team.left.output.allies == []
    assert [%{total: 1800, label: "Wolf Pack, Tame Beast"}] = team.right.output.allies
    refute team.right.output.total
    assert Enum.any?(team.right.issues, &(&1 =~ "variable reservation"))
    sets = compare(s, ws, :equipped, %{"against" => "2", "ally" => "120"})
    assert [%{total: nil, label: "Wolf Pack"}] = sets.right.output.allies
    {:ok, d} = Draft.open(s, "Duelist", ctx.tree.revision)
    {:ok, d} = Draft.change(s, d, {:settings, %{"mechanic" => "grant:Duelist2:52006"}})
    {:ok, %{choices: [knight]}} = CharacterPlan.generate(s, d)
    assert {:ok, result} = CharacterPlan.combat(s, knight, %{"ally" => "50", "uptime" => "10"})
    assert [%{total: 500, label: "Squire · Whirling Assault"}] = result.right.output.allies
    assert {:error, :unavailable} = CharacterPlan.combat(user_scope_fixture(), knight, %{})
  end

  test "only owner-visible active sets and current server proposals can be tested", ctx do
    ws = monk(ctx)
    s = ctx.scope
    p = preview(s, ws, @dagger)
    run = fn who, source, params -> Explore.combat(who, ws, :current, "1", source, params) end
    assert {:error, :unavailable} = run.(nil, p, %{})
    assert {:error, :unavailable} = run.(user_scope_fixture(), :equipped, %{})
    assert {:error, :invalid} = run.(s, :equipped, %{"against" => "3"})
    assert {:error, :stale} = run.(s, %{p | steps: []}, %{})
    assert {:error, :unavailable} = run.(s, %Routing{source: nil, at: :current}, %{})
    assert {:error, {:field, "Player attack"}} = run.(s, p, %{"attack" => "SkillGemIceShot"})

    for field <- ~w(contacts attack_ms cycle type goal scenario resources herald mana) do
      assert {:error, {:field, _}} = run.(s, p, %{field => ["23"]})
    end

    assert {:error, {:field, _}} = run.(s, p, %{"contacts" => "51"})
    assert {:error, {:field, _}} = run.(s, p, %{"hit" => "1.25"})
    assert {:ok, _} = run.(s, p, %{"copies" => "9", "other_ms" => "1"})
    assert {:ok, _} = Explore.change(s, ws, {:level, 99})
    assert {:error, :stale} = run.(s, p, %{})
  end

  test "a specific proposal leads with its own attack and accepts a deliberate alternative", ctx do
    s = ctx.scope

    plan =
      Map.merge(Plan.new(ctx.tree, "Monk", false), %{
        "ascendancy" => "Monk3",
        "allocated" => Map.new(~w(24475 32771 34817 59759), &{&1, true}),
        "gem_revision" => shadow()["gem_revision"],
        "skills" => [%{"id" => "SkillGemEtherealKnives", "supports" => [], "set" => "1"}]
      })

    ws = workspace(s, plan)
    {:ok, ws} = Explore.change(s, ws, {:save, nil, measured_dagger(physical: {25, 100}), "main1", :current, "1"})
    p = preview(s, ws, @dagger)
    assert compare(s, ws, p).right.skill == "Whirling Blades"
    changed = compare(s, ws, p, %{"against" => "change"})
    assert changed.left.skill == "Ethereal Knives"
    assert changed.right.skill == "Whirling Blades"
    measured = compare(s, ws, p, %{"against" => "change", "contacts" => "2", "other_contacts" => "5"})
    assert measured.left.output.contacts == measured.left.output.attacks * 2
    assert measured.right.output.contacts == measured.right.output.attacks * 5
    assert measured.right.output.detonated > measured.left.output.detonated
    assert compare(s, ws, p, %{"attack" => "SkillGemEtherealKnives"}).right.skill == "Ethereal Knives"
  end

  test "a generated Assassin with a measured dagger has a labelled rank estimate for Viper Strike", ctx do
    s = ctx.scope
    ws = workspace(s)

    {:ok, _} =
      Explore.change(
        s,
        ws,
        {:spare, nil, measured_dagger(physical: {25, 100}, fire: {100, 200}), "main1", :current, "1"}
      )

    {:ok, draft} = Draft.open(s, "Shadow", ws.plan["revision"])

    {:ok, %{choices: [p]}} =
      CharacterPlan.generate(s, %{draft | ascendancy: "Shadow1", use_owned: true, mechanic: :all_hits})

    assert {:ok, result} = CharacterPlan.combat(s, p, %{})
    assert result.right.skill == "Viper Strike"
    assert is_number(result.right.output.total)
    assert Enum.any?(result.right.issues, &(&1 =~ "Assumed Viper Strike rank"))
    assert {:ok, %{viper_level: nil}} = Explore.open(s, ws.plan["id"])
  end

  test "only an equipped Effigy can add the Azmerian Wolf to ally observations", %{scope: scope} do
    plan = put_in(spirit_walker(), ["allocated", "1140"], "int")

    for base <- [Map.drop(plan, ~w(skills gem_revision)), plan] do
      ws = workspace(scope, Map.put(base, "id", Ecto.UUID.generate()))
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:443"), "main1", :current, "1"})
      report = compare(scope, ws, :equipped, %{"against" => "2", "ally" => "100", "uptime" => "10"})
      assert [%{label: label, total: 1000}] = report.left.output.allies
      assert label =~ "Azmerian Wolf"
      refute Enum.any?(report.right.output.allies, &(&1.label =~ "Azmerian Wolf"))

      if base["skills"] do
        assert label =~ "Wolf Pack"
      else
        assert {:ok, both} =
                 Explore.combat(scope, ws, :current, "2", :equipped, %{
                   "against" => "1",
                   "other_ally" => "150",
                   "ally" => "111",
                   "uptime" => "10"
                 })

        assert both.left.output.allies == []
        assert [%{total: 1500}] = both.right.output.allies
      end

      assert {:ok, %{sets: [first | _]}} = Explore.weapon_sets(scope, ws, :current, %{})
      assert Enum.any?(first.grants, &(&1.name == "Command: Azmerian Wolf"))
      refute Enum.any?(first.grants, &(&1.name == "Sylvan's Effigy"))
    end
  end
end
