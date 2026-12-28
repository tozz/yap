defmodule Yap.Explore.SynergiesTest do
  use Yap.DataCase, async: true
  alias Yap.{Builds, Explore, Gems, Trees}
  alias Yap.Builds.Plan
  import Yap.ExploreFixtures
  import Yap.UsersFixtures

  @spear "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSpears/FourSpear1"
  @shield "base:Metadata/Items/Armours/Shields/FourShieldDex1"

  defp versions, do: Enum.filter(Trees.versions(), &(&1.version in ["1.0.0c", "1.0.1"]))

  defp huntress(rev, rows \\ []) do
    {:ok, tree} = Trees.fetch(rev)
    plan = Plan.new(tree, "Huntress", false)

    case rows do
      [] -> plan
      rows -> Map.merge(plan, %{"skills" => rows, "gem_revision" => Gems.latest()[Gems.patch(tree.version)]})
    end
  end

  defp equip(ws, scope, slot, item) do
    {:ok, equipped} = Explore.change(scope, ws, {:save, nil, item, slot, :current, "1"})
    equipped
  end

  defp choices(ws, scope, topic, scenario \\ :packs, set \\ "1", at \\ :current) do
    assert {:ok, options} = Explore.synergies(scope, ws, at, set, topic, scenario)
    Map.new(options, &{&1.id, &1})
  end

  defp issue?(choice, text), do: Enum.any?(choice.issues, fn {_, reason} -> reason =~ text end)
  defp supports(choice, skill), do: Enum.find(choice.rows, &(&1["id"] == skill))["supports"]

  test "a spear Huntress gets the simple, fire and ranged paths on both patches, with a different boss link" do
    for v <- versions() do
      scope = user_scope_fixture()
      ws = workspace(scope, huntress(v.revision)) |> equip(scope, "main1", item(@spear))
      options = choices(ws, scope, nil)
      assert options.close.status == :compatible
      assert options.ranged.status == :compatible
      assert %{status: :conditional, buttons: 3, cost: %{base: 30}, fallback: :close} = fire = options.fire

      assert Enum.map(fire.preview, & &1.id) ==
               ~w(SkillGemCombatFrenzy SkillGemWhirlingSlash SkillGemExplosiveSpear SkillGemTwister)

      assert supports(fire, "SkillGemWhirlingSlash") == ["SupportGemPin"]
      assert supports(fire, "SkillGemExplosiveSpear") == ["SupportGemPerpetualCharge"]
      assert supports(fire, "SkillGemTwister") == ~w(SupportGemScattershotTwo SupportGemCatalysingElements)
      assert issue?(fire, "threshold")
      boss = choices(ws, scope, :twister, :boss)
      assert supports(boss.close, "SkillGemTwister") == ["SupportGemPersistence"]
      assert boss.riposte.status == :blocked
      assert issue?(boss.riposte, "buckler")
      assert {:error, :invalid} = Explore.copy_skills(scope, ws, boss.riposte, "No")
      assert {:ok, id} = Explore.copy_skills(scope, ws, fire, "Fire Twister")
      assert {:ok, copied} = Explore.open(scope, id)
      assert copied.plan["gem_revision"] == fire.revision
      assert copied.plan["skills"] == fire.rows
      assert copied.slots == ws.slots
      assert copied.items == ws.items
      assert Builds.load(scope, ws.plan["id"])["skills"] == nil
      assert choices(copied, scope, :twister).fire.added == 0
      assert choices(copied, scope, :twister).fire.sockets == 0
      shield = equip(copied, scope, "off1", item(@shield))
      assert choices(shield, scope, :twister).riposte.status == :conditional
    end
  end

  test "legal links alone cannot prove events, damage or charge consumption" do
    for v <- versions(),
        {skill, support, reason} <- [
          {"SkillGemExplosiveSpear", "SupportGemInhibitor", "Inhibitor"},
          {"SkillGemTwister", "SupportGemBrutalityThree", "Pure Brutality"},
          {"SkillGemTwister", "SupportGemEmbitter", "Embitter"}
        ] do
      scope = user_scope_fixture()
      plan = huntress(v.revision, [%{"id" => skill, "set" => "1", "supports" => [support]}])
      ws = workspace(scope, plan) |> equip(scope, "main1", item(@spear))
      options = choices(ws, scope, :twister)
      assert options.fire.status == :blocked
      assert issue?(options.fire, reason)
      assert options.close.status == :compatible
    end
  end

  test "only physical hits can supply the reviewed Pin and a different charge cannot prime Moonbeams" do
    row = %{
      "id" => "SkillGemTwister",
      "set" => "all",
      "supports" => ~w(SupportGemEnduringImpact SupportGemLunarBombardment SupportGemBrutalityTwo)
    }

    scope = user_scope_fixture()
    plan = huntress(shadow()["revision"], [row])
    spear = Map.put(item(@spear), "damage", %{"fire" => %{"min" => 5, "max" => 80}})
    ws = workspace(scope, plan) |> equip(scope, "main1", spear)
    choices = choices(ws, scope, :twister)
    assert issue?(choices.close, "Endurance")
    assert choices.fire.status == :blocked
    assert issue?(choices.fire, "no displayed physical")
    assert issue?(choices.fire, "50% less elemental")
    assert choices(ws, scope, :twister, :packs, "2").close.status == :conditional
  end

  test "Poison Assassin keeps a usable opening, and never relies on an add against a lone boss" do
    for v <- versions() do
      scope = user_scope_fixture()

      ws =
        workspace(scope, assassin(v.revision))
        |> equip(scope, "main1", measured_dagger(physical: {20, 40}, fire: {40, 60}))
        |> equip(scope, "gloves", item("unique:97"))

      options = choices(ws, scope, nil)
      assert options.opening.status == :compatible
      assert issue?(options.opening, "Plaguefinger")
      assert issue?(options.opening, "elemental damage can contribute")
      assert options.spread.status == :conditional
      assert options.stack.status == :compatible
      assert supports(options.stack, "SkillGemViperStrike") == ~w(SupportGemDeadlyPoisonTwo SupportGemComorbidity)
      boss = choices(ws, scope, :viper, :boss)
      assert boss.spread.status == :blocked
      assert boss.spread.fallback == :opening
      assert issue?(boss.spread, "no adds")
      assert boss.bite.status == :conditional
      assert {:ok, id} = Explore.copy_skills(scope, ws, options.stack, "Stack poisons")
      assert Builds.load(scope, id)["skills"] == options.stack.rows
    end

    scope = user_scope_fixture()
    ws = workspace(scope, shadow()) |> equip(scope, "main1", item(dagger()))
    options = choices(ws, scope, :viper)
    assert options.opening.status == :compatible
    assert options.stack.status == :blocked
    assert issue?(options.stack, "Lethal Venom")
  end

  test "Spirit Walker reserves the actual set, keeps a two-type fallback and checks permission separately" do
    for v <- versions() do
      scope = user_scope_fixture()
      walker = spirit_walker(v.revision) |> put_in(["allocated", "1140"], "int")
      ws = workspace(scope, walker)
      opts = choices(ws, scope, nil)
      assert opts.pair.status == :conditional
      assert issue?(opts.pair, "Natural Order")
      assert opts.trio.status == :blocked
      assert opts.trio.fallback == :pair
      assert opts.trio.cost.base == 160
      assert opts.trio.cost.unknown == ["Tame Beast"]
      assert opts.pair.cost.base == 60
      assert supports(opts.pair, "SkillGemWolfPack") == ["SupportGemFeedingFrenzy"]
      assert supports(choices(ws, scope, :companions, :boss).pair, "SkillGemWolfPack") == ["SupportGemMeatShield"]
      {:ok, excluded} = Explore.availability(scope, ws, {:exclude, "unique:443"})
      assert choices(excluded, scope, :companions).pair.status == :conditional
      assert issue?(choices(excluded, scope, :companions).trio, "rules exclude")
      assert {:error, :stale} = Explore.copy_skills(scope, ws, opts.pair, "Stale")
      {:ok, allowed} = Explore.availability(scope, excluded, {:allow, "unique:443"})
      {:ok, ssf} = Explore.availability(scope, allowed, {:mode, :ssf})
      assert issue?(choices(ssf, scope, :companions).trio, "missing drop")
      equipped = equip(ssf, scope, "main1", item("unique:443", %{"all" => 12, "spirit" => 153}))
      trio = choices(equipped, scope, :companions).trio
      assert trio.status == :conditional
      assert issue?(trio, "Sylvan")
      assert choices(equipped, scope, :companions, :packs, "2").trio.status == :blocked
      assert {:ok, id} = Explore.copy_skills(scope, equipped, trio, "Three types")
      assert Builds.load(scope, id)["skills"] == trio.rows
    end
  end

  test "a milestone copy preserves the guide and keeps existing links without modifying the source" do
    scope = user_scope_fixture()
    plan = huntress(shadow()["revision"], [%{"id" => "SkillGemWhirlwindLance", "set" => "1", "supports" => []}])

    milestone = %{
      "allocated" => %{},
      "title" => "Act 1",
      "notes" => "Before the switch",
      "ascendancy" => nil,
      "skills" => [%{"id" => "SkillGemTwister", "set" => "2", "supports" => ["SupportGemScattershot"]}]
    }

    plan = Map.merge(plan, %{"milestones" => [milestone], "notes" => "Private guide"})
    ws = workspace(scope, plan)
    choice = choices(ws, scope, :twister, :packs, "1", 0).close
    assert choice.status == :conditional
    assert issue?(choice, "Skipped Multishot II")
    assert {:ok, id} = Explore.copy_skills(scope, ws, choice, "Start")
    copy = Builds.load(scope, id)
    assert copy["notes"] == "Private guide"
    assert copy["milestones"] == [milestone]
    assert [%{"set" => "all", "supports" => ["SupportGemScattershot"]}, %{"set" => "1"}] = copy["skills"]
    assert Builds.load(scope, plan["id"])["skills"] == plan["skills"]
    assert {:error, :stale} = Explore.copy_skills(scope, ws, choice, "Duplicate")
  end

  test "reject a different owner, stale collection, invalid request or altered proposal" do
    scope = user_scope_fixture()
    other = user_scope_fixture()
    ws = workspace(scope, shadow([]))
    assert {:error, :unavailable} = Explore.synergies(other, ws, :current, "1", nil, :packs)
    assert {:error, :invalid} = Explore.synergies(scope, ws, :current, "3", nil, :packs)
    assert {:error, :invalid} = Explore.synergies(scope, ws, 100, "1", nil, :packs)
    assert {:error, :invalid} = Explore.synergies(scope, ws, :current, "1", :unknown, :packs)
    assert {:error, :invalid} = Explore.synergies(scope, ws, :current, "1", nil, :unknown)
    stack = choices(ws, scope, :viper).stack
    assert {:error, :unavailable} = Explore.copy_skills(other, ws, stack, "Foreign")
    assert {:error, :stale} = Explore.copy_skills(scope, ws, %{stack | rows: []}, "Tampered")
    assert {:error, :invalid} = Explore.copy_skills(scope, ws, stack, "")
    equipped = equip(ws, scope, "main1", item(@spear))
    assert {:error, :stale} = Explore.copy_skills(scope, ws, stack, "Stale")
    assert choices(equipped, scope, :viper).opening.status == :blocked
  end

  test "variable reservations are unknown on their own active sets only" do
    for v <- versions() do
      scope = user_scope_fixture()
      plan = huntress(v.revision, [%{"id" => "SkillGemSkeletalSniper", "set" => "1", "supports" => []}])
      ws = workspace(scope, plan)
      fire = choices(ws, scope, :twister).fire
      assert fire.cost.base == 30
      assert fire.cost.unknown == ["Skeletal Sniper"]
      assert choices(ws, scope, :twister, :packs, "2").fire.cost.unknown == []
    end
  end

  test "life reservation avoids a false Spirit cost and requires a separate check" do
    plan = shadow(~w(11604 13411 14793 16387 17088 24647 31765 44343 51741 52980 55276 56045 5702 57821))
    scope = user_scope_fixture()
    herald = %{"id" => "SkillGemHeraldOfPlague", "set" => "1", "supports" => ["SupportGemAtzirisCommunion"]}
    ws = workspace(scope, update_in(plan["skills"], &[herald | &1])) |> equip(scope, "main1", item(dagger()))
    spread = choices(ws, scope, :viper).spread
    assert spread.status == :conditional
    assert spread.cost.base == 0
    assert issue?(spread, "Life")
    assert choices(ws, scope, :viper, :packs, "2").spread.cost.life == ["Herald of Plague"]
    unlinked = workspace(scope, Map.put(plan, "id", Ecto.UUID.generate()))
    assert choices(unlinked, scope, :viper).spread.status == :blocked
  end

  test "skill restrictions on active spears, charge consumption and Combo are checked on both patches" do
    for v <- versions() do
      scope = user_scope_fixture()

      rows = [
        %{"id" => "SkillGemWhirlwindLance", "set" => "all", "supports" => ["SupportGemInhibitor"]},
        %{"id" => "SkillGemWhirlingSlash", "set" => "all", "supports" => ["SupportGemComboFinisher"]}
      ]

      ws = workspace(scope, huntress(v.revision, rows)) |> equip(scope, "main1", item("unique:337"))
      assert choices(ws, scope, :twister).close.status == :blocked
      assert issue?(choices(ws, scope, :twister).close, "Tyranny")
      other = choices(ws, scope, :twister, :packs, "2")
      assert issue?(other.close, "6 Combo")
      assert issue?(other.ranged, "Charge Inhibitor")
      refute issue?(other.ranged, "Tyranny")
    end
  end

  test "physical gains on the actual skill and all-hit Pin weapons are valid alternatives" do
    for v <- versions() do
      scope = user_scope_fixture()
      row = %{"id" => "SkillGemWhirlingSlash", "set" => "1", "supports" => ["SupportGemBrutalityTwo"]}
      ws = workspace(scope, huntress(v.revision, [row]))
      damage = %{"fire" => %{"min" => 5, "max" => 50}}
      equipped = equip(ws, scope, "main1", Map.put(item(@spear), "damage", damage))
      assert choices(equipped, scope, :twister).fire.status == :conditional

      {:ok, chain} =
        Explore.change(
          scope,
          equipped,
          {:save, nil, Map.put(item("unique:338"), "damage", damage), "main2", :current, "2"}
        )

      chain =
        equip(
          chain,
          scope,
          "boots",
          item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 40, "str" => 4})
        )

      fire = choices(chain, scope, :twister, :packs, "2").fire
      assert fire.status == :conditional
      assert issue?(fire, "Chainsting")
    end
  end

  test "weapon advice considers both weapons and respects exclusions" do
    scope = user_scope_fixture()
    ws = workspace(scope, shadow([])) |> equip(scope, "main1", measured_dagger(fire: {20, 50}))
    {:ok, ws} = Explore.availability(scope, ws, {:exclude, "unique:97"})
    single = choices(ws, scope, :viper).opening
    assert single.status == :conditional
    refute issue?(single, "Plaguefinger")
    dual = equip(ws, scope, "off1", measured_dagger(physical: {20, 40}))
    assert choices(dual, scope, :viper).opening.status == :compatible
  end

  test "warn about shared additions on other sets even when the chosen set is usable" do
    scope = user_scope_fixture()
    plan = huntress(shadow()["revision"], [%{"id" => "SkillGemTwister", "set" => "all", "supports" => []}])
    ws = workspace(scope, plan) |> equip(scope, "main1", item(@spear)) |> equip(scope, "off1", item(@shield))
    riposte = choices(ws, scope, :twister).riposte
    assert riposte.status == :conditional
    assert issue?(riposte, "Set II")
  end

  test "row capacity explains the precise shortfall, with a simpler alternative where possible" do
    scope = user_scope_fixture()

    ids =
      ~w(SkillGemFrostbolt SkillGemIceNova SkillGemContagion SkillGemEssenceDrain SkillGemTornado SkillGemSkeletalSniper SkillGemViperStrike)

    rows = for id <- ids, do: %{"id" => id, "set" => "2", "supports" => []}
    ws = workspace(scope, huntress(shadow()["revision"], rows))
    options = choices(ws, scope, :twister)
    assert options.close.status == :conditional
    assert options.fire.status == :blocked
    assert issue?(options.fire, "Free 2 rows")
    assert options.fire.fallback == :close
  end

  test "a first setup gets a gem catalogue independently of a newer Gear sync" do
    alias Yap.{Gear, Repo}
    scope = user_scope_fixture()
    plan = huntress(shadow()["revision"])
    previous = Gear.latest()["1.0.1"]
    copy = Repo.get!(Gear.Snapshot, previous)
    {:ok, data} = Gear.fetch(previous)
    gear = :crypto.strong_rand_bytes(32) |> Base.encode16(case: :lower)
    repoe = :crypto.strong_rand_bytes(20) |> Base.encode16(case: :lower)
    blob = Map.merge(data, %{"revision" => gear, "repoe_revision" => repoe}) |> JSON.encode!() |> :zlib.gzip()
    Repo.insert!(%{copy | revision: gear, repoe_revision: repoe, catalogue: blob}, log: false)
    target = %{"ring1" => %{"item" => ring(), "stats" => []}}
    ws = workspace(scope, Map.merge(plan, %{"gear_revision" => gear, "gear" => target}))
    assert ws.revision == gear
    assert :error = Gems.fetch(repoe)
    fire = choices(ws, scope, :twister).fire
    assert fire.revision == Gems.latest()["1.0.1"]
    assert {:ok, id} = Explore.copy_skills(scope, ws, fire, "Separate revisions")
    copy = Builds.load(scope, id)
    assert copy["gem_revision"] == fire.revision
    assert copy["gear_revision"] == gear
  end

  @bow "base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow1"
  @crossbow "base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1"
  @staff "base:Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1"
  @sword "base:Metadata/Items/Weapons/OneHandWeapons/OneHandSwords/FourOneHandSword1"
  @mace "base:Metadata/Items/Weapons/OneHandWeapons/OneHandMaces/FourOneHandMace1"
  @talisman "base:Metadata/Items/Weapons/TwoHandWeapons/Talismans/Talisman1"

  test "an off-class weapon set enables a sequence and only its actual producers can start it" do
    for v <- versions(),
        {topic, weapon, combo, fallback, expected} <- [
          {:lightning_arrow, @bow, :rod, :arrow, "within chaining range"},
          {:fragmentation, @crossbow, :shatter, :shot, "Freeze threshold"},
          {:shockwave_totem, @mace, :eruption, :slams, "fresh Jagged Ground"},
          {:volcano, @talisman, :magma, :channel, "bounce"},
          {:falling_thunder, @staff, :power, :slam, "fresh Shock"},
          {:charged_slash, @sword, :ready, :slash, "both count as Ready Stance"}
        ] do
      scope = user_scope_fixture()
      ws = workspace(scope, huntress(v.revision)) |> equip(scope, "main1", item(weapon))
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, item(@spear), "main2", :current, "2"})
      options = choices(ws, scope, topic)
      assert options[combo].status == :conditional, inspect(options[combo].issues)
      assert issue?(options[combo], expected)
      assert options[combo].fallback == fallback
      assert options[fallback].status == :compatible
      assert choices(ws, scope, topic, :packs, "2")[combo].status == :blocked
      assert {:ok, id} = Explore.copy_skills(scope, ws, options[combo], "Other class")
      assert Builds.load(scope, id)["skills"] == options[combo].rows
    end
  end

  test "a qualifying kill requires other enemies and a producer, while the basic hit still works" do
    for v <- versions() do
      scope = user_scope_fixture()
      ws = workspace(scope, huntress(v.revision)) |> equip(scope, "main1", item(@bow))
      options = choices(ws, scope, :lightning_arrow)
      assert options.thunder.status == :conditional
      assert options.thunder.cost.base > 0
      assert issue?(options.thunder, "Shock")
      boss = choices(ws, scope, :lightning_arrow, :boss)
      assert boss.thunder.status == :blocked
      assert boss.thunder.fallback == :rod
      assert issue?(boss.thunder, "no adds")
      assert boss.rod.status == :conditional
      chaos = choices(ws, scope, :essence_drain)
      assert chaos.contagion.status == :conditional
      assert supports(chaos.contagion, "SkillGemEssenceDrain") == ["SupportGemPersistence"]
      lone = choices(ws, scope, :essence_drain, :boss)
      assert lone.contagion.status == :blocked
      assert lone.contagion.fallback == :drain
      assert lone.drain.status == :compatible
      assert supports(lone.drain, "SkillGemEssenceDrain") == ["SupportGemSwiftAffliction"]
    end
  end

  test "Plaguefinger blocks the source of Shock or Freeze, leaving position and direct attacks alone" do
    for v <- versions(),
        {weapon, topic, chain, alternative} <- [
          {@bow, :lightning_arrow, :thunder, :rod},
          {@crossbow, :fragmentation, :shatter, :shot},
          {@staff, :falling_thunder, :power, :slam}
        ] do
      scope = user_scope_fixture()
      ws = workspace(scope, huntress(v.revision)) |> equip(scope, "main1", item(weapon))
      ws = equip(ws, scope, "gloves", item("unique:97"))
      options = choices(ws, scope, topic)
      assert options[chain].status == :blocked
      assert issue?(options[chain], "Plaguefinger")
      assert options[alternative].status != :blocked
      assert options[chain].fallback == alternative
      assert {:error, _} = Explore.copy_skills(scope, ws, options[chain], "Blocked")
      nova = choices(ws, scope, :ice_nova)
      assert nova.frostbolt.status == :conditional
      assert nova.frostbolt.fallback == :nova
      assert issue?(nova.frostbolt, "in flight")
      refute issue?(nova.frostbolt, "Plaguefinger")
    end
  end

  test "the existing supports on each producer and consumer are respected on both revisions" do
    for v <- versions(),
        {weapon, gem, link, topic, combo, issue} <- [
          {@bow, "LightningArrow", "ElementalFocus", :lightning_arrow, :thunder, "inflicting Shock"},
          {@crossbow, "PermafrostBolts", "ElementalFocus", :fragmentation, :shatter, "inflicting Freeze"},
          {@staff, "TempestFlurry", "ElementalFocus", :falling_thunder, :power, "inflicting Shock"},
          {@staff, "FallingThunder", "Inhibitor", :falling_thunder, :power, "Charge Inhibitor"},
          {@talisman, "RollingMagma", "BrutalityThree", :volcano, :magma, "Pure Brutality"},
          {@sword, "ChargedSlash", "BrutalityThree", :charged_slash, :ready, "Pure Brutality"}
        ] do
      scope = user_scope_fixture()
      row = %{"id" => "SkillGem" <> gem, "supports" => ["SupportGem" <> link], "set" => "1"}
      ws = workspace(scope, huntress(v.revision, [row])) |> equip(scope, "main1", item(weapon))
      option = choices(ws, scope, topic)[combo]
      assert option.status == :blocked
      assert issue?(option, issue), inspect({gem, option.issues})
      assert row["supports"] -- supports(option, row["id"]) == []
    end
  end

  test "a legal melee or projectile link can remove just the damage the chosen setup needs" do
    for v <- versions(),
        {weapon, skill, topic, variant, simple} <- [
          {@staff, "SkillGemFallingThunder", :falling_thunder, :power, :slam},
          {@sword, "SkillGemChargedSlash", :charged_slash, :ready, :slash}
        ],
        {support, blocked, other} <- [
          {"SupportGemPursuit", variant, simple},
          {"SupportGemRetreatThree", simple, variant}
        ] do
      scope = user_scope_fixture()
      row = %{"id" => skill, "supports" => [support], "set" => "1"}
      ws = workspace(scope, huntress(v.revision, [row])) |> equip(scope, "main1", item(weapon))
      options = choices(ws, scope, topic)
      assert options[blocked].status == :blocked
      assert issue?(options[blocked], "damage")
      assert options[other].status != :blocked
      refute options[other].fallback == blocked
    end
  end

  test "Astral Projection changes Ice Nova's origin when aimed away from Frostbolt" do
    for v <- versions() do
      scope = user_scope_fixture()
      row = %{"id" => "SkillGemIceNova", "supports" => ["SupportGemAstralProjection"], "set" => "1"}
      ws = workspace(scope, huntress(v.revision, [row]))
      options = choices(ws, scope, :ice_nova)
      assert options.nova.status == :blocked
      assert issue?(options.nova, "Astral Projection")
      assert issue?(options.frostbolt, "target location")
      refute issue?(options.frostbolt, "your position")
      refute options.frostbolt.fallback
    end
  end

  test "Rapid-use and movement requirements survive an existing link" do
    for {gem, support, expected} <- [
          {"SkillGemTempestFlurry", "SupportGemHourglass", "Hourglass"},
          {"SkillGemFallingThunder", "SupportGemMeginordsPride", "30 Glory"},
          {"SkillGemSiphoningStrike", "SupportGemHitAndRun", "move"}
        ] do
      scope = user_scope_fixture()
      row = %{"id" => gem, "set" => "1", "supports" => [support]}
      ws = workspace(scope, huntress(shadow()["revision"], [row])) |> equip(scope, "main1", item(@staff))
      option = choices(ws, scope, :falling_thunder).power
      assert issue?(option, expected), inspect({gem, option.issues})

      if support == "SupportGemHourglass" do
        assert option.status == :blocked
      end
    end
  end

  test "The Three Dragons changes which damage can trigger Shock and Freeze" do
    for v <- versions(),
        {weapon, topic, id, expected} <- [
          {@staff, :falling_thunder, :power, "fire damage"},
          {@crossbow, :fragmentation, :shatter, "lightning damage"}
        ] do
      scope = user_scope_fixture()

      ws =
        workspace(scope, huntress(v.revision))
        |> equip(scope, "main1", item(weapon, %{"dex" => 40, "int" => 40}))
        |> equip(scope, "helmet", item("unique:76"))

      option = choices(ws, scope, topic)[id]
      assert issue?(option, "Three Dragons")
      assert issue?(option, expected), inspect(option.issues)
    end
  end

  test "existing ground and ammunition supports affect the order of play" do
    for v <- versions() do
      scope = user_scope_fixture()
      ground = %{"id" => "SkillGemEarthquake", "set" => "1", "supports" => ["SupportGemDomainTwo"]}
      ws = workspace(scope, huntress(v.revision, [ground])) |> equip(scope, "main1", item(@mace))
      totems = choices(ws, scope, :shockwave_totem)
      assert totems.eruption.status == :blocked
      assert issue?(totems.eruption, "Persistent Ground")
      assert totems.slams.status == :compatible
      ammo = %{"id" => "SkillGemFragmentationRounds", "set" => "1", "supports" => ["SupportGemCombatReload"]}
      bolts = workspace(scope, huntress(v.revision, [ammo])) |> equip(scope, "main1", item(@crossbow))
      options = choices(bolts, scope, :fragmentation)
      assert issue?(options.shatter, "Dodge Roll")
      assert issue?(options.shot, "Dodge Roll")
      refute "SupportGemNimbleReload" in supports(options.shot, "SkillGemFragmentationRounds")
    end
  end

  test "known weapon damage and The Three Dragons must supply the actual triggering element" do
    for v <- versions(),
        {weapon, topic, id, first, shifted} <- [
          {@staff, :falling_thunder, :power, "lightning", "fire"},
          {@crossbow, :fragmentation, :shatter, "cold", "lightning"}
        ] do
      scope = user_scope_fixture()

      weapon_with = fn type ->
        item(weapon, %{"dex" => 40, "int" => 40})
        |> Map.put("damage", %{type => %{"min" => 5, "max" => 80}})
      end

      ws = workspace(scope, huntress(v.revision)) |> equip(scope, "main1", weapon_with.(shifted))
      assert choices(ws, scope, topic)[id].status == :blocked
      with_helmet = equip(ws, scope, "helmet", item("unique:76"))
      assert choices(with_helmet, scope, topic)[id].status == :conditional
      no_source = equip(with_helmet, scope, "main1", weapon_with.(first))
      assert choices(no_source, scope, topic)[id].status == :blocked
      without_stats = equip(no_source, scope, "main1", item(weapon))
      option = choices(without_stats, scope, topic)[id]
      assert issue?(option, "inactive")
      refute issue?(option, "With The Three Dragons")
    end
  end

  test "a low-life link cannot promise poison on an untouched enemy" do
    scope = user_scope_fixture()
    row = %{"id" => "SkillGemViperStrike", "set" => "1", "supports" => ["SupportGemEinharsBeastrite"]}

    ws =
      workspace(scope, huntress(shadow()["revision"], [row]))
      |> equip(scope, "main1", measured_dagger(physical: {20, 50}))

    opening = choices(ws, scope, :viper).opening
    assert opening.status == :conditional
    assert issue?(opening, "Low Life")
  end

  test "a linked alternative can supply Shock or Freeze without the element selected by The Three Dragons" do
    for v <- versions(),
        {weapon, topic, variant, skill, link, type} <- [
          {@bow, :lightning_arrow, :thunder, "LightningArrow", "EshsRadiance", "chaos"},
          {@crossbow, :fragmentation, :shatter, "PermafrostBolts", "TulsStillness", "chaos"},
          {@crossbow, :fragmentation, :shatter, "PermafrostBolts", "OlrothsHubris", "Ward"}
        ] do
      scope = user_scope_fixture()
      row = %{"id" => "SkillGem" <> skill, "set" => "1", "supports" => ["SupportGem" <> link]}

      base =
        item(weapon, %{"dex" => 40, "int" => 40}) |> Map.put("damage", %{"physical" => %{"min" => 20, "max" => 50}})

      ws =
        workspace(scope, huntress(v.revision, [row]))
        |> equip(scope, "main1", base)
        |> equip(scope, "helmet", item("unique:76"))

      option = choices(ws, scope, topic)[variant]
      assert option.status == :conditional, inspect({skill, option.issues})
      assert issue?(option, type)
      refute issue?(option, "With The Three Dragons")
      prohibited = equip(ws, scope, "gloves", item("unique:97"))
      assert choices(prohibited, scope, topic)[variant].status == :blocked
    end
  end

  test "an active unique bow or the correct Warband supplies its own way to Shock" do
    for v <- versions() do
      scope = user_scope_fixture()
      {:ok, tree} = Trees.fetch(v.revision)

      plan =
        Map.merge(Plan.new(tree, "Duelist", false), %{
          "ascendancy" => "Duelist1",
          "allocated" => %{"42459" => true, "635" => "20051", "9029" => true}
        })

      ws = workspace(scope, plan) |> equip(scope, "main1", item(@bow))
      option = choices(ws, scope, :lightning_arrow).thunder
      assert option.status == :conditional
      assert issue?(option, "Electrocute")
      refute "SupportGemConduction" in supports(option, "SkillGemLightningArrow")

      ws =
        workspace(scope, huntress(v.revision))
        |> equip(scope, "ring1", item(ring(), %{"dex" => 190, "int" => 50}))
        |> equip(scope, "helmet", item("unique:76"))

      for {id, source} <- [{"unique:441", "Periphery"}, {"unique:345", "Voltaxic Rift"}], reduce: ws do
        current ->
          worn = equip(current, scope, "main1", item(id))
          option = choices(worn, scope, :lightning_arrow).thunder
          assert option.status == :conditional
          assert issue?(option, source), inspect(option.issues)

          if id == "unique:345" do
            refute "SupportGemPrimalArmament" in supports(option, "SkillGemLightningRod")
          end

          refute issue?(option, "inactive")
          refute issue?(option, "With The Three Dragons")
          worn
      end
    end
  end

  test "copying skills preserves active pins for another unlocked branch on current and milestone trees" do
    for at <- [:current, 0] do
      scope = user_scope_fixture()
      plan = shadow([])
      milestone = plan |> Map.take(~w(ascendancy allocated skills)) |> Map.put("title", "Start")
      {:ok, tree} = Trees.fetch(plan["revision"])
      ws = workspace(scope, Map.put(plan, "milestones", [milestone]))
      goal = %Yap.Calculations.Objective{ascendancy: "Shadow2", pins: %{"10364" => true}}
      {:ok, ws} = Explore.save_goal(scope, ws, at, goal)
      assert {original, false} = Explore.Goals.restore(tree, "Shadow", Explore.snapshot(ws, at), ws.goals)
      stack = choices(ws, scope, :viper, :packs, "1", at).stack
      assert {:ok, id} = Explore.copy_skills(scope, ws, stack, "Keep pins")
      assert {:ok, copy} = Explore.open(scope, id)
      assert {^original, false} = Explore.Goals.restore(tree, "Shadow", copy.plan, copy.goals)
    end
  end

  test "Improve skips an assignment-only change and identifies the next genuine addition" do
    scope = user_scope_fixture()

    rows = [
      %{"id" => "SkillGemTwister", "set" => "1", "supports" => ["SupportGemScattershotTwo"]},
      %{"id" => "SkillGemWhirlingSlash", "set" => "2", "supports" => []}
    ]

    ws = workspace(scope, huntress(shadow()["revision"], rows)) |> equip(scope, "main1", item(@spear))

    assert %{selected: :ranged, additions: ["Whirlwind Lance"]} =
             Explore.skill_suggestion(scope, ws, :current, "1", :packs)
  end

  test "Improve considers other active topics if the first one cannot use this set" do
    scope = user_scope_fixture()
    rows = for skill <- ~w(SkillGemViperStrike SkillGemTwister), do: %{"id" => skill, "set" => "1", "supports" => []}
    ws = workspace(scope, huntress(shadow()["revision"], rows)) |> equip(scope, "main1", item(@spear))
    assert %{topic: :twister, selected: :close} = Explore.skill_suggestion(scope, ws, :current, "1", :packs)
  end

  test "Chainsting can supply Pin with no spare Whirling Slash socket" do
    scope = user_scope_fixture()
    supports = ~w(SupportGemMartialTempo SupportGemRage SupportGemCadence SupportGemMaim SupportGemPunchThrough)
    row = %{"id" => "SkillGemWhirlingSlash", "set" => "1", "supports" => supports}

    ws =
      workspace(scope, huntress(shadow()["revision"], [row]))
      |> equip(scope, "ring1", item(ring(), %{"dex" => 75, "str" => 40}))
      |> equip(scope, "main1", item("unique:338"))

    fire = choices(ws, scope, :twister).fire
    assert fire.status == :conditional
    assert issue?(fire, "Chainsting")
    assert supports(fire, row["id"]) == supports
    assert {:ok, _} = Explore.copy_skills(scope, ws, fire, "Chainsting")
  end

  test "a saved character needs Eclipse's minimum level to use the sequence" do
    scope = user_scope_fixture()
    ws = workspace(scope, Yap.ExploreFixtures.shadow([]))
    {:ok, ws} = Explore.change(scope, ws, {:level, 51})
    low = choices(ws, scope, :blades)
    assert low.eclipse.status == :blocked
    assert issue?(low.eclipse, "Eclipse requires character level 52")
    {:ok, ws} = Explore.change(scope, ws, {:level, 52})
    refute issue?(choices(ws, scope, :blades).eclipse, "Eclipse requires character level 52")
  end

  test "an active Dark Fortune keeps the nine-row bar intact when checking Eclipse" do
    scope = user_scope_fixture()

    ids =
      ~w(WhirlingBlades Eclipse ViperStrike Shroud VipersBite TemporalChains Enfeeble ElementalWeakness Vulnerability)

    rows = for skill <- ids, do: %{"id" => "SkillGem" <> skill, "set" => "all", "supports" => []}
    plan = Map.put(shadow(~w(10414 19530 30998 63282)), "skills", rows)
    ws = workspace(scope, plan) |> equip(scope, "main1", item(dagger()))
    p = choices(ws, scope, :blades).eclipse
    assert p.status == :conditional
    assert p.cost.base == 0
    assert Enum.map(p.rows, & &1["id"]) == Enum.map(rows, & &1["id"])
    assert issue?(p, "Dark Fortune")
  end
end
