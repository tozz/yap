defmodule YapWeb.ExploreLiveTest do
  use YapWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Yap.ExploreFixtures
  import Yap.UsersFixtures
  alias Yap.{Builds, Explore}

  setup do
    scope = user_scope_fixture()
    ws = workspace(scope)
    %{scope: scope, ws: ws, path: ~p"/builds/#{ws.plan["id"]}/explore"}
  end

  test "the account session protects both route and navigation", %{conn: conn, path: path, scope: scope, ws: ws} do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, path)
    assert {:error, {:redirect, %{to: "/builds"}}} = live(log_in_user(conn, user_fixture()), path)
    {:ok, guest, _} = live(conn, ~p"/builds/#{ws.plan["id"]}")
    refute has_element?(guest, "#view-explore")
    owner = log_in_user(conn, scope.user)
    {:ok, editor, _} = live(owner, ~p"/builds/#{ws.plan["id"]}")
    assert has_element?(editor, "#view-explore[data-path='#{path}']")
    {:ok, token} = Builds.share(scope, ws.plan["id"], 1)
    {:ok, share, _} = live(owner, ~p"/s/#{token}")
    refute has_element?(share, "#view-explore")
    refute has_element?(share, "#equipment-view")
  end

  test "weapon comparisons show measured companion ranges and a missing roll stays unknown" do
    alias YapWeb.ExploreLive.{Estimates, Results}

    assert Results.roll_summary(%{"marked_companion_damage" => 84}) ==
             "84% increased companion damage against targets you Mark"

    changes = %{
      {:companion, "physical"} => {{:range, 249.6, 374.4}, nil},
      companion_average: {312.0, :unmeasured}
    }

    assert Estimates.changes(changes) == [
             {"Companion attacks · average added damage", "312", "Unmeasured"},
             {"Companion attacks · added physical", "249.6–374.4", "Unmeasured"}
           ]
  end

  test "weapon check follows private item changes and slots on the same saved build", %{
    conn: conn,
    scope: scope,
    path: path,
    ws: ws
  } do
    {:ok, view, _} = live(log_in_user(conn, scope.user), path)
    assert has_element?(view, "#requirement-0 .warning", "Dagger")
    assert has_element?(view, "#bonus-reapply")
    assert has_element?(view, "#bonus-faster")
    assert has_element?(view, "#interactions")
    assert has_element?(view, "#effect-coverage")
    view |> element("#equip-main1") |> render_click()
    assert has_element?(view, "#equipment-picker[data-open=true]")
    view |> form("#find-equipment", query: "Glass Shank") |> render_change()
    view |> element("#equipment-results .pick[phx-value-id='#{dagger()}']") |> render_click()
    assert has_element?(view, "#roll-life")
    view |> form("#owned-item", equipment: %{label: "My dagger", rolls: %{life: "27"}}) |> render_submit()
    assert has_element?(view, "#equip-main1", "My dagger")
    assert has_element?(view, "#bonus-life dd", "+27")
    refute has_element?(view, "#requirement-0 .warning")
    refute has_element?(view, "#equipment-picker")
    view |> element("#explore-set-2") |> render_click()
    assert has_element?(view, "#equip-main2")
    refute has_element?(view, "#bonus-life")
    view |> element("#explore-set-1") |> render_click()
    view |> element("#equip-main1") |> render_click()
    view |> element("#inventory button[phx-click=edit]") |> render_click()
    assert has_element?(view, "#roll-life[value='27']")
    view |> form("#owned-item", equipment: %{rolls: %{life: "34"}}) |> render_submit()
    assert has_element?(view, "#bonus-life dd", "+34")
    view |> element("#equip-main1") |> render_click()
    view |> element("#unequip") |> render_click()
    assert has_element?(view, "#requirement-0 .warning")
    view |> element("#equip-main1") |> render_click()
    view |> element("#inventory button[phx-click=remove]") |> render_click()
    view |> element("#delete-owned") |> render_click()
    assert {:ok, %{items: items}} = Explore.open(scope, ws.plan["id"])
    assert items == %{}
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 1
  end

  test "paste fills editable damage properties, previews privately and preserves explicit manual corrections",
       %{conn: conn, path: path, scope: scope, ws: ws} do
    {:ok, view, _} = live(log_in_user(conn, scope.user), path)
    assert has_element?(view, "#estimate-life", "1230")
    assert has_element?(view, "#viper-result", "usable dagger")
    view |> form("#character-level", level: "65") |> render_submit()
    assert has_element?(view, "#estimate-life", "810")
    view |> form("#viper-level", level: "20") |> render_submit()
    view |> element("#equip-main1") |> render_click()
    view |> form("#find-equipment", query: "Glass Shank") |> render_change()
    view |> element("#equipment-results .pick[phx-value-id='#{dagger()}']") |> render_click()

    view
    |> form("#owned-item", equipment: %{damage: %{physical: %{min: "5"}}, label: "Twin fang", rolls: %{life: "27"}})
    |> render_change()

    assert has_element?(view, "#equipment-picker [role=alert]", "minimum first")

    view
    |> form("#read-weapon", equipment: %{text: "Physical Damage: 45-99\nElemental Damage: 3-17"})
    |> render_submit()

    assert has_element?(view, "#weapon-paste [role=alert]", "groups elemental damage")
    refute has_element?(view, "#damage-physical-min[value='45']")

    text = "Private name\nPhysical Damage: 45-99 (augmented)\nFire Damage: 3-17"
    view |> form("#read-weapon", equipment: %{text: text}) |> render_submit()
    assert has_element?(view, "#weapon-paste [role=status]", "Ranges filled")
    assert has_element?(view, "#damage-physical-min[value='45']")
    assert has_element?(view, "#damage-fire-max[value='17']")
    assert has_element?(view, "#roll-life[value='27']")
    assert has_element?(view, "#equipment-preview", "opening poison/s")
    assert {:ok, %{items: items}} = Explore.open(scope, ws.plan["id"])
    assert items == %{}
    view |> form("#owned-item", equipment: %{damage: %{physical: %{min: "102"}}}) |> render_submit()
    assert has_element?(view, "#equipment-picker [role=alert]", "minimum first")
    assert has_element?(view, "#damage-physical-min[value='102']")
    view |> form("#owned-item", equipment: %{damage: %{physical: %{min: "45", max: "101"}}}) |> render_submit()
    refute has_element?(view, "#equipment-picker")
    assert has_element?(view, "#viper-main", "Initial stab")
    assert has_element?(view, "#hit-breakdown", "Hit only")
    assert has_element?(view, "#viper-result", "16 s Necrotic Poison")
    assert has_element?(view, "#estimate-life", "837")
    assert {:ok, saved} = Explore.open(scope, ws.plan["id"])
    saved_item = saved.items[saved.slots["main1"]]
    assert saved_item["damage"]["physical"] == %{"min" => 45, "max" => 101}
    assert saved_item["label"] == "Twin fang"
    refute Map.has_key?(saved_item, "text")
    view |> element("#explore-set-2") |> render_click()
    refute has_element?(view, "#viper-main")
    assert has_element?(view, "#estimate-life", "810")
  end

  test "a shared glove displays measured defences and changes poison eligibility only on applicable weapons",
       %{conn: conn, path: path, scope: scope, ws: ws} do
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, _} = Explore.change(scope, ws, {:save, nil, measured_dagger(fire: {20, 40}), "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), path)
    assert has_element?(view, "#viper-result .warning", "No damage from the verified effects")
    view |> element("#equip-gloves") |> render_click()
    view |> form("#find-equipment", query: "Plaguefinger") |> render_change()
    view |> element("#equipment-results .pick[phx-value-id='unique:97']") |> render_click()
    refute has_element?(view, "#weapon-ranges")
    view |> form("#owned-item", equipment: %{rolls: %{evasion: "15", shield: "11"}}) |> render_change()
    assert has_element?(view, "#equipment-preview", "opening poison/s")
    assert has_element?(view, "#equipment-preview", "Energy shield")
    view |> form("#owned-item") |> render_submit()
    assert has_element?(view, "#viper-result", "Plaguefinger includes elemental")
    assert has_element?(view, "#combat-check", "Viper Strike uses rank 15")
    refute has_element?(view, "#combat-check", "Base gem rank 20")
    refute has_element?(view, "#hit-breakdown", "Hit only")
    assert has_element?(view, "#estimate-shield", "11")
  end

  test "an unmeasured Ming's Heart leaves poison damage partial until its gain is entered", %{
    conn: conn,
    path: path,
    scope: scope,
    ws: ws
  } do
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 15})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, measured_dagger(fire: {20, 40}), "main1", :current, "1"})
    {:ok, _} = Explore.change(scope, ws, {:save, nil, item("unique:169"), "ring1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), path)

    assert has_element?(view, "#viper-result .warning", "Missing item rolls")
    assert has_element?(view, "#viper-main dd", "0 · partial")
    refute has_element?(view, "#viper-result .warning", "No damage from the verified effects")

    view |> element("#equip-ring1") |> render_click()
    view |> element("#inventory button[phx-click=edit]") |> render_click()
    view |> form("#owned-item", equipment: %{rolls: %{extra_chaos: "35"}}) |> render_submit()
    refute has_element?(view, "#viper-result .warning", "Missing item rolls")
    refute has_element?(view, "#viper-main dd", "partial")
    assert has_element?(view, "#hit-breakdown dt", "Chaos")
  end

  test "blocked support capacity is explicit while the duration cost still applies", %{conn: conn, scope: scope} do
    plan = put_in(shadow(), ["skills", Access.at(0), "supports"], ["SupportGemComorbidity"])
    ws = workspace(scope, plan)
    {:ok, ws} = Explore.change(scope, ws, {:viper_level, 7})
    {:ok, _} = Explore.change(scope, ws, {:save, nil, measured_dagger(physical: {40, 100}), "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{plan["id"]}/explore")
    assert has_element?(view, "#requirement-0", "blocked by Lethal Venom")
    assert has_element?(view, "#requirement-0 [data-game-tip^='Lethal Venom']", "Lethal Venom")
    assert has_element?(view, "#requirement-0 strong[data-game-tip^='Viper Strike']", "Viper Strike")
    assert has_element?(view, "#requirement-0 [data-game-tip*='Explodes in an area']", "Virulent Burst")
    assert has_element?(view, "#requirement-0 [data-game-tip*='Support']", "Escalating Poison")
    assert has_element?(view, "#requirement-0", "20% less poison duration")
    assert has_element?(view, "#viper-result", "3.42 s")
    view |> element("#equip-main1") |> render_click()
    view |> form("#find-equipment", query: "Glass Shank") |> render_change()
    view |> element("#equipment-results .pick[phx-value-id='#{dagger()}']") |> render_click()
    assert has_element?(view, "#equipment-preview", "Enter the damage ranges")
  end

  test "snapshot and level are separate from guide allocation", %{conn: conn, scope: scope} do
    milestone = %{"allocated" => %{}, "title" => "Act 2", "ascendancy" => nil}
    ws = workspace(scope, Map.put(shadow(), "milestones", [milestone]))
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?milestone=0&set=3")
    assert has_element?(view, "#explore-set-1[aria-pressed=true]")
    refute has_element?(view, "#bonus-faster")
    view |> form("#explore-snapshot", at: "current") |> render_change()
    assert has_element?(view, "#bonus-faster")
    view |> form("#character-level", level: "24") |> render_submit()
    assert has_element?(view, "#equipment-level[value='24']")
    assert {:ok, %{level: 24}} = Explore.open(scope, ws.plan["id"])
    assert Builds.load(scope, ws.plan["id"])["allocated"] == ws.plan["allocated"]
  end

  test "the active snapshot, weapon set and workspace survive reloading the acknowledged link", %{
    conn: conn,
    scope: scope
  } do
    milestone = %{"allocated" => %{}, "title" => "Act 2", "ascendancy" => nil}
    ws = workspace(scope, Map.put(shadow(), "milestones", [milestone]))
    conn = log_in_user(conn, scope.user)
    {:ok, view, _} = live(conn, ~p"/builds/#{ws.plan["id"]}/explore?sequence=1&milestone=0&set=1")
    view |> form("#explore-snapshot", at: "current") |> render_change()
    refute assert_patch(view) =~ "milestone"
    view |> element("#explore-set-2") |> render_click()
    assert assert_patch(view) =~ "set=2"
    view |> element("#show-routes") |> render_click()
    path = assert_patch(view)
    assert URI.decode_query(URI.parse(path).query) == %{"sequence" => "1", "set" => "2", "view" => "routes"}

    {:ok, fresh, _} = live(conn, path)
    assert has_element?(fresh, "#active-snapshot option[value='current'][selected]")
    assert has_element?(fresh, "#explore-set-2[aria-pressed=true]")
    assert has_element?(fresh, "#route-map")
    fresh |> form("#explore-snapshot", at: "0") |> render_change()
    assert assert_patch(fresh) =~ "milestone=0"
    fresh |> element("#show-equipment") |> render_click()
    {:ok, again, _} = live(conn, assert_patch(fresh))
    assert has_element?(again, "#active-snapshot option[value='0'][selected]")
    assert has_element?(again, "#equipment-view")
    assert has_element?(again, "#explore-set-2[aria-pressed=true]")
  end

  test "uppercase build IDs retain revision checks without redirecting to themselves", %{
    conn: conn,
    scope: scope,
    ws: ws
  } do
    conn = log_in_user(conn, scope.user)
    id = String.upcase(ws.plan["id"])
    {:ok, view, _} = live(conn, ~p"/builds/#{id}/explore?sequence=1&set=2")
    assert has_element?(view, "#explore-set-2[aria-pressed=true]")
    {:ok, stale, _} = live(conn, ~p"/builds/#{id}/explore?sequence=0")
    assert has_element?(stale, "#explore-stale")
  end

  test "equipping an item puts selected goals above attribute changes", %{conn: conn, scope: scope, ws: ws, path: path} do
    goal = %Yap.Calculations.Objective{ascendancy: "Shadow1", kind: :tree, weights: %{fire: 8}}
    {:ok, _} = Explore.save_goal(scope, ws, :current, goal)
    {:ok, view, _} = live(log_in_user(conn, scope.user), path)
    view |> element("#equip-main1") |> render_click()
    view |> form("#find-equipment", query: "Glass Shank") |> render_change()
    view |> element("#equipment-results .pick[phx-value-id='#{dagger()}']") |> render_click()

    view
    |> element("#owned-item")
    |> render_change(%{
      "equipment" => %{
        "label" => "",
        "rolls" => %{"dex" => "19", "fire" => "22"}
      }
    })

    assert has_element?(view, "#equipment-preview dl div:first-child dt", "Fire resistance")
    assert has_element?(view, "#equipment-preview dl", "DEX")
  end

  test "preview, spare items and gem values stay private", %{conn: conn, scope: scope, ws: ws, path: path} do
    {:ok, view, _} = live(log_in_user(conn, scope.user), path)
    view |> element("#equip-main1") |> render_click()
    view |> form("#find-equipment", query: "Glass Shank") |> render_change()
    view |> element("#equipment-results .pick[phx-value-id='#{dagger()}']") |> render_click()

    view
    |> element("#owned-item")
    |> render_change(%{
      "equipment" => %{
        "label" => "",
        "rolls" => %{"dex" => "19", "_unused_life" => "", "life" => ""}
      }
    })

    refute has_element?(view, "#equipment-picker p[role=alert]")
    assert has_element?(view, "#equipment-preview", "Weapon type matches")
    assert has_element?(view, "#equipment-preview", "90")
    assert {:ok, ^ws} = Explore.open(scope, ws.plan["id"])
    view |> form("#owned-item") |> put_submitter("#save-spare") |> render_submit()
    refute has_element?(view, "#equip-main1 strong")
    assert {:ok, updated} = Explore.open(scope, ws.plan["id"])
    assert map_size(updated.items) == 1 and updated.slots == %{}
    view |> form("#viper-level", level: "20") |> render_submit()
    assert has_element?(view, "#requirement-0", "40 base Mana")
    assert has_element?(view, "#requirement-0", "5 attacks")
    view |> form("#viper-level", level: "1") |> render_submit()
    assert has_element?(view, "#requirement-0", "5 base Mana")
    assert has_element?(view, "#requirement-0", "3 attacks")
    view |> form("#viper-level", level: "") |> render_submit()
    refute has_element?(view, "#requirement-0", "base Mana")
    assert Builds.load(scope, ws.plan["id"])["sequence"] == 1
  end

  test "a lost third weapon set can be released without editing the guide", %{conn: conn, scope: scope} do
    base = Yap.Builds.Plan.new(elem(Yap.Trees.fetch(shadow()["revision"]), 1), "Duelist", false)
    plan = Map.merge(base, %{"allocated" => %{"34463" => true, "50042" => true}, "ascendancy" => "Duelist1"})
    ws = workspace(scope, plan)
    assert {:ok, updated} = Explore.change(scope, ws, {:save, nil, item(dagger()), "main3", :current, "3"})
    key = updated.slots["main3"]
    assert {:ok, 2} = Builds.save(scope, %{base | "sequence" => 1})
    assert {:ok, latest} = Explore.open(scope, plan["id"])
    assert latest.slots == %{"main3" => key}
    assert Explore.sets(latest, :current) == ["1", "2"]
    assert {:error, :equipped} = Explore.change(scope, latest, {:delete, key})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{plan["id"]}/explore")
    refute has_element?(view, "#explore-set-3")
    view |> element("#equip-main1") |> render_click()
    assert has_element?(view, "#owned-#{key}")
    refute has_element?(view, "#unequip")
    view |> element("#owned-#{key} button[phx-click=remove]") |> render_click()
    view |> element("#release-owned") |> render_click()
    assert {:ok, released} = Explore.open(scope, plan["id"])
    assert released.slots == %{}
    assert released.items[key]
    assert {:ok, _} = Explore.change(scope, released, {:delete, key})
  end

  test "stale positional milestone links cannot target a different snapshot", %{conn: conn, scope: scope} do
    step = %{"allocated" => %{}, "title" => "Later", "ascendancy" => nil}
    ws = workspace(scope, Map.put(shadow(), "milestones", [step]))
    assert {:ok, 2} = Builds.save(scope, %{ws.plan | "name" => "A later save"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?sequence=1&milestone=0")
    assert has_element?(view, "#explore-stale")
    assert has_element?(view, "#active-snapshot[disabled]")
    assert has_element?(view, "#explore-set-2[disabled]")
    assert has_element?(view, "#equipment-level[disabled]")
    render_hook(view, "open-slot", %{"slot" => "main1"})
    refute has_element?(view, "#equipment-picker")
    render_hook(view, "level", %{"level" => "12"})
    assert {:ok, %{level: 100}} = Explore.open(scope, ws.plan["id"])
  end

  test "an owned spare shows a comparison before equipping it", %{conn: conn, scope: scope, ws: ws, path: path} do
    assert {:ok, next} =
             Explore.change(
               scope,
               ws,
               {:spare, nil, item("unique:97", %{"attack_speed" => 5, "poison_chance" => 25}), "gloves", :current, "1"}
             )

    {:ok, view, _} = live(log_in_user(conn, scope.user), path)
    view |> element("#equip-gloves") |> render_click()
    view |> element("#inventory .owned .pick") |> render_click()
    assert has_element?(view, "#equipment-preview", "Plaguefinger")
    assert has_element?(view, "#equipment-preview", "unverified")
    assert has_element?(view, "#owned-item .effects small", "Not calculated in item totals")
    assert {:ok, ^next} = Explore.open(scope, ws.plan["id"])
    view |> form("#owned-item") |> render_submit()
    assert has_element?(view, "#equip-gloves", "Plaguefinger")
    assert has_element?(view, "#effect-coverage .gap", "outside item totals")
  end

  test "collection search matches the catalogue and combines class, roll and nickname", %{
    conn: conn,
    scope: scope,
    ws: ws,
    path: path
  } do
    raw = Map.put(item(dagger(), %{"life" => 17}), "label", "King’s blade")
    {:ok, saved} = Explore.change(scope, ws, {:save, nil, raw, "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), path)
    view |> element("#equip-main1") |> render_click()

    for query <- ["dagger", "shank glass", "kings 17 DAGGER"] do
      view |> form("#find-equipment", query: query) |> render_change()
      assert has_element?(view, "#owned-#{saved.slots["main1"]} #unequip")
    end

    view |> form("#find-equipment", query: "shank 91") |> render_change()
    refute has_element?(view, "#unequip")
  end

  test "identically named unique variants are identified through removal", %{
    conn: conn,
    scope: scope,
    ws: ws,
    path: path
  } do
    {:ok, saved} = Explore.change(scope, ws, {:save, nil, item("unique:403"), "ring1", :current, "1"})
    {:ok, _} = Explore.change(scope, saved, {:spare, nil, item("unique:391"), "ring1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), path)
    assert has_element?(view, "#equip-ring1", "Variant")
    view |> element("#equip-ring1") |> render_click()
    assert has_element?(view, "#owned-#{saved.slots["ring1"]}", "Variant")
    assert has_element?(view, "#inventory button[phx-click=remove][aria-label*=Variant]")
    view |> element("#inventory button[phx-click=remove]") |> render_click()
    assert has_element?(view, "#equipment-picker p", "Variant")
  end

  test "a saved swap links the receiving skills and shows their Spirit cost on the setup set", %{
    conn: conn,
    scope: scope
  } do
    rows =
      for key <- ~w(SkillGemGasArrow SkillGemDetonatingArrow SkillGemSkeletalFrostMage),
          do: %{"id" => key, "supports" => [], "set" => "2"}

    ws = workspace(scope, %{shadow([]) | "skills" => rows})
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100, "int" => 170})
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Bows/FourBow4")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:470"), "main1", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, bow, "main2", :current, "2"})

    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?set=1")
    assert has_element?(view, "#fight-heading", "Set II → Gas Arrow → Detonating Arrow")
    assert has_element?(view, "#fight-normal", "9 from copies · 3 from direct shots")
    assert has_element?(view, "#fight-stress", "0 from copies · 12 from direct shots")
    assert has_element?(view, "#estimate-life", "1230 · partial")
    refute has_element?(view, "#combat-open_curse")

    for skill <- ["Blazing Vortex", "Gas Arrow", "Detonating Arrow"] do
      assert has_element?(view, "#fight-heading [data-game-tip^='#{skill}']", skill)
    end

    assert has_element?(view, "#fight-costs", "known reservations is 39 Spirit")
    view |> form("#combat-inputs-packs-0", spirit: "38") |> render_change()
    assert has_element?(view, "#fight-normal", "39 Spirit")
  end

  test "a saved grenade offers both timings and keeps the selected follow-up on a boss", %{conn: conn, scope: scope} do
    rows = for key <- ~w(SkillGemGasGrenade SkillGemExplosiveShot), do: %{"id" => key, "supports" => [], "set" => "1"}
    ws = workspace(scope, %{shadow([]) | "skills" => rows})
    bow = item("base:Metadata/Items/Weapons/TwoHandWeapons/Crossbows/FourCrossbow1")
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, bow, "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?set=1")

    refute has_element?(view, "#fight-replay")
    assert has_element?(view, "#combat-follow_up option[value='0'][selected]")
    assert has_element?(view, "#combat-follow_up option[value='1']", "Gas cloud")
    assert has_element?(view, "#combat-follow_up option[value='2']", "Live grenade")
    view |> form("#combat-inputs-packs-0", follow_up: "1") |> render_change()
    assert has_element?(view, "#fight-replay", "within 6 s of the cloud")
    view |> form("#combat-inputs-packs-0", follow_up: "2") |> render_change()
    assert has_element?(view, "#fight-replay", "within 2 s of the live grenade")
    view |> element("#combat-boss") |> render_click()
    assert has_element?(view, "#combat-follow_up option[value='2'][selected]")
    assert has_element?(view, "#fight-replay", "within 2 s of the live grenade")
    view |> element("#combat-reset") |> render_click()
    refute has_element?(view, "#fight-replay")
    assert has_element?(view, "#combat-follow_up option[value='0'][selected]")
  end

  test "a saved field can price one optional opening curse on the active set", %{conn: conn, scope: scope} do
    rows =
      for {id, set} <- [{"SkillGemIceShot", "1"}, {"SkillGemElementalWeakness", "1"}, {"SkillGemVulnerability", "2"}],
          do: %{"id" => id, "supports" => [], "set" => set}

    ws = workspace(scope, %{shadow([]) | "skills" => rows})
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"dex" => 100})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, boots, "boots", :current, "1"})
    {:ok, ws} = Explore.change(scope, ws, {:save, nil, item("unique:470"), "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore?set=1")

    assert has_element?(view, "#combat-open_curse option[value='0'][selected]")
    refute has_element?(view, "#fight-replay p", "Open with")
    view |> form("#combat-inputs-packs-0", open_curse: "1") |> render_change()
    assert has_element?(view, "#fight-replay p [data-game-tip^='Elemental Weakness']", "Elemental Weakness")
    refute has_element?(view, "#fight-replay p", "Vulnerability")
    view |> form("#combat-inputs-packs-0", open_curse: "0") |> render_change()
    refute has_element?(view, "#fight-replay p", "Open with")
  end

  test "combat inputs are private and scoped to the current equipment and set", ctx do
    {:ok, ws} = Explore.change(ctx.scope, ctx.ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    owner = log_in_user(ctx.conn, ctx.scope.user)
    {:ok, view, _} = live(owner, ctx.path)
    assert has_element?(view, "#check-poison", "ordinary poison")
    refute has_element?(view, "#combat-check", "uses the proposed gear")
    view |> form("#combat-inputs-packs-0", stabs: "0") |> render_change()
    assert has_element?(view, "#check-poison", "0 of 1")
    view |> element("#combat-opening") |> render_click()
    assert has_element?(view, "#check-poison", "first stab")
    view |> element("#explore-set-2") |> render_click()
    assert has_element?(view, "#check-poison", "Check the equipped weapon")
    assert has_element?(view, "#combat-packs[aria-pressed=true]")
    assert {:ok, ^ws} = Explore.open(ctx.scope, ws.plan["id"])
    {:ok, token} = Builds.share(ctx.scope, ws.plan["id"], 1)
    {:ok, share, _} = live(owner, ~p"/s/#{token}")
    refute has_element?(share, "#combat-check")
  end

  test "a saved unique stays editable when the item profile verifies grouped or narrower rolls", ctx do
    alias Yap.Explore.Collection

    %{ws: ws, scope: scope} = ctx
    helmet = Ecto.UUID.generate()
    body = Ecto.UUID.generate()
    original = %{"str" => 12, "dex" => 12, "int" => 12, "fire" => 11, "cold" => 11, "lightning" => 11, "life" => 999}
    chest = item("base:Metadata/Items/Armours/BodyArmours/FourBodyInt1", %{"str" => 80, "int" => 80})
    items = %{helmet => item("unique:510", original), body => chest}
    slots = %{"helmet" => helmet, "body" => body}
    base = Collection.load(scope, ws.plan)
    loadouts = %{ws.plan["id"] => %{"slots" => slots, "level" => 90, "sequence" => 1}}
    assert {:ok, _} = Collection.store(scope, %{base | items: items, loadouts: loadouts})
    assert {:ok, saved} = Explore.open(scope, ws.plan["id"])
    assert saved.items[helmet]["rolls"] == %{"all" => 12, "elemental_resistances" => 11}
    assert saved.items[helmet].excluded == %{"life" => 999}
    assert {:ok, report} = Explore.report(scope, saved, :current, "1")
    assert report.totals.all == 12 and report.totals.fire == 11 and report.totals.cold == 11
    refute Map.get(report.totals, :life, 0) >= 999
    assert {:ok, changed} = Explore.change(scope, saved, {:level, 91})
    assert {:ok, ^changed} = Explore.open(scope, ws.plan["id"])
    assert {:error, :invalid} = Explore.change(scope, changed, {:save, helmet, items[helmet], "helmet", :current, "1"})
    {:ok, view, _} = live(log_in_user(ctx.conn, scope.user), ctx.path)
    view |> element("#equip-helmet") |> render_click()
    assert has_element?(view, "#owned-#{helmet}", "Check saved rolls")
    view |> element("#owned-#{helmet} button[phx-click=edit]") |> render_click()
    assert has_element?(view, "#roll-all[value='12']")
    assert has_element?(view, "#excluded-measurements", "999 life")
    view |> form("#owned-item") |> render_submit()
    assert {:ok, edited} = Explore.open(scope, ws.plan["id"])
    assert edited.items[helmet]["rolls"] == saved.items[helmet]["rolls"]
    refute Map.has_key?(edited.items[helmet], :excluded)
  end

  test "an equipment change in a second tab immediately refreshes the combat check", ctx do
    {:ok, saved} = Explore.change(ctx.scope, ctx.ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ctx.path)
    assert has_element?(view, "#check-poison", "ordinary poison")
    assert {:ok, _} = Explore.change(ctx.scope, saved, {:unequip, "main1"})
    refute has_element?(view, "#equip-main1 strong")
    assert has_element?(view, "#check-poison", "Check the equipped weapon")
    view |> element("#combat-boss") |> render_click()
    refute has_element?(view, "#check-poison", "ordinary poison")
    assert {:error, :stale} = Explore.encounter(ctx.scope, saved, :current, "1", %{})
  end

  test "switching sets after a missed inventory notification never brings back an unequipped weapon", ctx do
    {:ok, saved} = Explore.change(ctx.scope, ctx.ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ctx.path <> "?set=2")
    inventory = Explore.Collection.load(ctx.scope, saved.plan)
    edited = put_in(inventory.loadouts[saved.plan["id"]]["slots"], %{})
    {:ok, _} = Explore.Collection.store(ctx.scope, edited)
    view |> element("#explore-set-1") |> render_click()
    refute has_element?(view, "#check-poison", "ordinary poison")
    refute has_element?(view, "#equip-main1", "Glass Shank")
    assert has_element?(view, "#explore-stale")
    assert {:error, :stale} = Explore.character(ctx.scope, saved, :current, "1")
  end

  test "combat still rejects an outdated version if a notification is missed", ctx do
    {:ok, saved} = Explore.change(ctx.scope, ctx.ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ctx.path)
    assert has_element?(view, "#check-poison", "ordinary poison")
    inventory = Explore.Collection.load(ctx.scope, saved.plan)
    edited = put_in(inventory.loadouts[saved.plan["id"]]["slots"], %{})
    {:ok, _} = Explore.Collection.store(ctx.scope, edited)
    view |> element("#combat-boss") |> render_click()
    assert has_element?(view, "#combat-check [role=alert]", "Reload")
    refute has_element?(view, "#check-poison")
    assert {:error, :stale} = Explore.encounter(ctx.scope, saved, :current, "1", %{})
  end

  test "a newer saved tree also invalidates the combat check", ctx do
    assert {:ok, _} = Builds.save(ctx.scope, Map.put(ctx.ws.plan, "name", "Changed elsewhere"))
    assert {:error, :stale} = Explore.encounter(ctx.scope, ctx.ws, :current, "1", %{})
  end

  test "late input cannot undo a reset or edit another encounter", ctx do
    {:ok, _} = Explore.change(ctx.scope, ctx.ws, {:save, nil, item(dagger()), "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(ctx.conn, ctx.scope.user), ctx.path)
    old = "#combat-inputs-packs-0"
    view |> form(old, stabs: "9") |> render_change()
    assert has_element?(view, "#combat-stabs[value='9']")
    view |> element("#combat-opening") |> render_click()
    refute has_element?(view, "#combat-stabs")
    view |> element("#combat-packs") |> render_click()
    assert has_element?(view, "#combat-stabs[value='9']")
    view |> element("#combat-reset") |> render_click()
    assert has_element?(view, "#combat-stabs[value='2']")
    view |> element("#combat-inputs-packs-1") |> render_change(%{"generation" => "2", "stabs" => "9"})
    assert has_element?(view, "#combat-stabs[value='2']")
    view |> element("#combat-boss") |> render_click()
    view |> element("#combat-inputs-boss-1") |> render_change(%{"generation" => "3", "stabs" => "9"})
    assert has_element?(view, "#combat-stabs[value='2']")
  end

  test "the editor starts from the stash rolls when the current build has held the keystone", %{scope: s, ws: ws} do
    raw = item("unique:476", %{"totem_life" => 40, "spirit" => 35})
    {:ok, saved} = Explore.change(s, ws, {:save, nil, raw, "main1", :current, "1"})
    id = saved.slots["main1"]
    {:ok, picker} = Yap.Gear.Picker.inventory(ws.plan["version"], ws.revision, ws.plan["gem_revision"])

    entry = %{
      id: id,
      item: picker.items["unique:476"].summary,
      data: Map.merge(saved.items[id], %{"rolls" => %{}, measured: raw["rolls"], excluded: raw["rolls"]})
    }

    form =
      render_component(YapWeb.EquipmentEditor,
        id: "equipment-editor",
        entry: entry,
        current_scope: s,
        workspace: saved,
        revision: saved.revision,
        at: :current,
        set: "1",
        slot: "main1",
        weights: %{},
        stash: nil,
        back: Phoenix.LiveView.JS.push("back"),
        submit_label: "Save and equip"
      )
      |> LazyHTML.from_fragment()

    assert LazyHTML.attribute(LazyHTML.query(form, "#roll-totem_life"), "value") == ["40"]
    assert LazyHTML.attribute(LazyHTML.query(form, "#roll-spirit"), "value") == ["35"]
    refute LazyHTML.query(form, "#excluded-measurements") |> Enum.any?()
  end

  test "equipment previews show only the quiver's added range, with scaling uncertainty", ctx do
    for {roll, text} <- [{%{"quiver_effect" => 200}, "60–90"}, {%{}, "20–30 partial"}] do
      scope = user_scope_fixture()
      ws = workspace(scope)
      bow = Map.put(item("unique:214", roll), "damage", %{"physical" => %{"min" => 6, "max" => 9}})

      quiver = %{
        "item" => "base:Metadata/Items/Quivers/FourQuiver1",
        "rolls" => %{},
        "required_level" => 1,
        "damage" => %{"physical" => %{"min" => 1, "max" => 3}}
      }

      {:ok, ws} = Explore.change(scope, ws, {:save, nil, bow, "main1", :current, "1"})
      {:ok, ws} = Explore.change(scope, ws, {:save, nil, quiver, "off1", :current, "1"})

      {:ok, view, _} = live(log_in_user(ctx.conn, scope.user), ~p"/builds/#{ws.plan["id"]}/explore")
      view |> element("#equip-off1") |> render_click()
      view |> element("#inventory button[phx-click=edit]") |> render_click()
      view |> form("#owned-item", equipment: %{damage: %{physical: %{min: "20", max: "30"}}}) |> render_change()
      assert has_element?(view, "#equipment-preview dt", "Quiver · added physical")
      assert has_element?(view, "#equipment-preview dd", text)
    end
  end

  test "equipment previews include a changed pair of physical rolls per 10 Spirit", %{
    scope: s,
    ws: ws,
    path: path,
    conn: conn
  } do
    boots = item("base:Metadata/Items/Armours/Boots/FourBootsInt1", %{"str" => 120, "dex" => 120})
    {:ok, ws} = Explore.change(s, ws, {:save, nil, boots, "boots", :current, "1"})
    bow = item("unique:476", %{"physical_min_per_spirit" => 1, "physical_max_per_spirit" => 3, "spirit" => 40})
    {:ok, _} = Explore.change(s, ws, {:save, nil, bow, "main1", :current, "1"})
    {:ok, view, _} = live(log_in_user(conn, s.user), path)
    view |> element("#equip-main1") |> render_click()
    view |> element("#inventory button[phx-click=edit]") |> render_click()

    view
    |> form("#owned-item", equipment: %{rolls: %{physical_min_per_spirit: "2", physical_max_per_spirit: "4"}})
    |> render_change()

    assert has_element?(view, "#equipment-preview dt", "Minimum physical damage per 10 Spirit")
    assert has_element?(view, "#equipment-preview dt", "Maximum physical damage per 10 Spirit")
  end
end
