defmodule Yap.Calculations.MechanicsValidationTest do
  # The refresh tests own their synthetic revision IDs. The end-to-end
  # Titan check also needs the foreground route lock.
  use Yap.DataCase, async: true, group: :foreground_routes

  alias Yap.{Calculations, Explore, Gear, Gems, Repo, Trees}
  alias Yap.Builds.Plan
  alias Yap.Calculations.{Character, Grants, Objective, Passives, Rules}
  alias Yap.Calculations.Mechanics.{Catalogue, Coverage, Index, Knowledge, Release, Sources, Validation}
  alias Yap.Explore.CharacterPlan
  alias Yap.Explore.CharacterPlan.{Directions, Discovery, Draft}
  alias Yap.Gems.Scaling
  import Yap.ExploreFixtures, only: [item: 1, item: 2, ring: 0, workspace: 2]
  import Yap.UsersFixtures

  import Yap.MechanicsFixtures, only: [baseline: 0, baseline: 1, sample: 0]

  defp candidate({pin, tree, gems, gear, scaling}, patch \\ "1.0.2") do
    pin = %{
      pin
      | tree: String.duplicate("d3", 20),
        gems: String.duplicate("b3", 20),
        grants: String.duplicate("b3", 20),
        gear: String.duplicate("c3", 32),
        version: patch,
        patch: patch
    }

    tree = %{tree | revision: pin.tree, version: pin.version}

    gear =
      Map.merge(gear, %{
        "patch" => pin.patch,
        "version" => pin.version,
        "repoe_revision" => pin.gems,
        "revision" => pin.gear
      })

    {pin, tree, gems, gear, scaling}
  end

  defp build({p, t, g, i, s}), do: Catalogue.scan(p, t, g, i, s)

  test "a changed interception grant cannot be hidden by Tornado Shot, and a timing change stays local" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    field = "Metadata/Items/Gem/SkillGemBlazingVortex"

    absent = Map.delete(scaling, field)
    lost = Catalogue.scan(%{pin | scaling: map_size(absent)}, tree, gems, gear, absent)

    for key <- [:copied_beam, :copied_cone, :timed_copy, :cloud_blast] do
      assert lost.checks[key] == %{boss: :missing, packs: :missing}
    end

    assert lost.checks.sandblast == %{boss: :connected, packs: :connected}
    assert Knowledge.effects(lost.knowledge, {:unique, "unique:470"}) == []

    assert Enum.any?(
             Knowledge.effects(lost.knowledge, {:skill, "SkillGemTornadoShot"}),
             &(:interception in &1.produces)
           )

    changed =
      put_in(
        scaling,
        [
          gems["SkillGemSnipe"]["id"],
          "effects",
          Access.at(0),
          "stat_sets",
          Access.at(0),
          "static",
          "stats",
          Access.filter(&(&1["id"] == "perfect_strike_timing_window_base_ms")),
          "value"
        ],
        250
      )

    timed = Catalogue.scan(pin, tree, gems, gear, changed)
    assert timed.checks.timed_copy == %{boss: :missing, packs: :missing}
    assert timed.records[{:skill, "SkillGemSnipe"}].validation == :review
    for {_, check} <- Map.delete(timed.checks, :timed_copy), do: assert(check == %{boss: :connected, packs: :connected})
  end

  test "an instant payment cannot inherit a channel's timed release or four-stage payoff" do
    {_, _, gems, _, scaling} = sample()

    for key <- ~w(SkillGemSnipe SkillGemDetonatingArrow) do
      gem = gems[key]
      id = gem["id"]
      [main | rest] = scaling[id]["effects"]
      assert Yap.Calculations.Mechanics.Projectiles.channel(main)

      types = List.delete(main["active_skill"]["types"], "Channel")
      gem = put_in(gem, ["parts", Access.at(0), "types"], types)
      main = put_in(main, ["active_skill", "types"], types)

      main =
        update_in(
          main["per_level"],
          &Map.new(&1, fn {rank, row} ->
            {rank, Map.put(row, "costs", %{"Mana" => 10})}
          end)
        )

      changed = put_in(scaling, [id, "effects"], [main | rest])
      assert Yap.Calculations.Mechanics.Checks.socket?(gem, [main | rest])
      refute Yap.Calculations.Mechanics.Projectiles.channel(main)
      assert Yap.Calculations.Mechanics.Projectiles.outcomes(key, gem, changed) == []
      actions = Yap.Calculations.Mechanics.Pairings.actions(gem, [main | rest], :lead)
      refute actions.uses[:gas_cloud]
    end
  end

  test "a changed Avatar of Fire suspends dependent items without blocking the independent socket" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    tree = put_in(tree.nodes["18684"]["stats"], ["Deal no Fire Damage"])
    gear = put_in(gear["passives"]["18684"]["stats"]["keystone_avatar_of_fire"], 0)
    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert result.records[{:passive, "18684"}].validation == :review

    for key <- ["unique:470", "unique:255"] do
      assert result.records[{:unique, key}].validation == :dependency
      assert Knowledge.effects(result.knowledge, {:unique, key}) == []
    end

    assert result.checks.copied_cone == %{packs: :missing, boss: :missing}
    index = Index.new(Knowledge.interactions(result.knowledge))
    assert [[tornado, _]] = Index.paths(index, :copied_cone)
    assert tornado.source == {:skill, "SkillGemTornadoShot"}
  end

  test "the Frenzy cycle has combat evidence for the relevant passives and checks exact skill bindings" do
    {_, _, gems, _, scaling} = sample()
    scan = baseline()

    for id <- [{:passive, "21156"}, {:passive, "21537"}, {:passive, "55995"}, {:ascendancy, "46444"}] do
      assert :combat in scan.records[id].capabilities
    end

    for key <- ~w(SkillGemEngage SkillGemEviscerate SkillGemSandScour) do
      gem = gems[key]
      data = scaling[gem["id"]]
      assert Yap.Calculations.Mechanics.Frenzy.action(key, gem, data)
      unrelated = Map.put(gem, "id", "Metadata/Items/Gems/SkillGemUnrelated")
      refute Yap.Calculations.Mechanics.Frenzy.action("SkillGemUnrelated", unrelated, data)
      refute Yap.Calculations.Mechanics.Checks.socket_primary?(gem["id"], "UnrelatedPlayer")
    end
  end

  test "coverage traces the passives and supports used by the bow and Glory clocks" do
    records = baseline().records

    for key <- ~w(8423 30896 38535 31172 42036 25520 33979) do
      assert :combat in records[{:passive, key}].capabilities, key
    end

    for key <- ~w(39640 9029) do
      assert :combat in records[{:ascendancy, key}].capabilities, key
    end

    assert records[{:ascendancy, "39640"}].untraced == ["all_damage_can_chill"]
    assert records[{:ascendancy, "9029"}].untraced == ["base_lightning_damage_can_electrocute"]
    assert :combat in records[{:support, "SupportGemRigwaldsFerocity"}].capabilities
    assert records[{:support, "SupportGemMartialTempo"}].untraced == []
  end

  test "the Sand Disk needs both its selected grant and its private trigger" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    skill = "Metadata/Items/Gems/SkillGemAscendancySandOfTheSlums"
    changed = update_in(tree.choices["options"]["30726"], &Enum.reject(&1, fn opt -> opt["key"] == "52303" end))

    scaling2 =
      put_in(
        scaling,
        [
          skill,
          "effects",
          Access.at(0),
          "stat_sets",
          Access.at(0),
          "static",
          "stats",
          Access.filter(&(&1["id"] == "weaponmaster_trigger_sand_disk_on_heavy_stun_%_chance")),
          "value"
        ],
        80
      )

    for {t, data} <- [{changed, scaling}, {tree, scaling2}] do
      scan = Catalogue.scan(pin, t, gems, gear, data)
      assert scan.checks.sandblast == %{boss: :missing, packs: :missing}
      assert Knowledge.effects(scan.knowledge, {:ascendancy, "30726"}) == []
      assert Knowledge.effects(scan.knowledge, {:internal, skill}) == []
      assert scan.checks.copied_cone == %{boss: :connected, packs: :connected}

      assert Enum.any?(
               Knowledge.effects(scan.knowledge, {:skill, "SkillGemSandblast"}),
               &(:attached_disk in &1.produces)
             )
    end
  end

  test "the quarterstaff rotation needs the same secondary hits for release and replay" do
    {pin, tree, gems, gear, scaling} = candidate(sample())

    edits = [
      {"SkillGemTempestFlurry", 1, "supplementary_stat_container_attack_speed_+%_final"},
      {"SkillGemSiphoningStrike", 1, "active_skill_base_physical_damage_%_to_convert_to_lightning"},
      {"SkillGemFallingThunder", 1, "is_area_damage"}
    ]

    changed =
      Enum.reduce(edits, scaling, fn {key, index, field}, acc ->
        effects = Knowledge.effects(baseline().knowledge, {:skill, key})
        assert Enum.any?(effects, &(&1.category == :encounter and :combat in &1.capabilities)), key

        pending = baseline().records[{:skill, key}].untraced
        refute "active_skill_base_physical_damage_%_to_convert_to_lightning" in pending
        refute "supplementary_stat_container_attack_speed_+%_final" in pending
        refute "lightning_strike_damage_+%_final_when_charged" in pending
        refute "lightning_strike_damage_+%_final_per_power_charge" in pending
        if key == "SkillGemFallingThunder", do: assert("always_pierce" in pending)

        if key != "SkillGemSiphoningStrike" do
          assert Enum.any?(effects, &(&1.category == :conversion and :calculate in &1.capabilities))
        end

        path = [gems[key]["id"], "effects", Access.at(0), "stat_sets", Access.at(index), "static", "stats"]
        update_in(acc, path, &Enum.reject(&1, fn stat -> stat["id"] == field end))
      end)

    records = build({pin, tree, gems, gear, changed}).records

    for {key, _, _} <- edits do
      assert records[{:skill, key}].status == :drift
      assert records[{:skill, key}].capabilities == []
    end
  end

  test "a changed Lich curse rule cannot drive a recommendation or extend combat duration" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    id = {:ascendancy, "59"}
    good = build({pin, tree, gems, gear, scaling}).records[id]
    assert :recommend in good.capabilities and :combat in good.capabilities
    assert good.untraced == []

    for {t, g} <- [
          {put_in(tree.nodes["59"]["stats"], ["Curses expire sooner"]), gear},
          {tree, put_in(gear["passives"]["59"]["stats"]["number_of_additional_curses_allowed"], 2)}
        ] do
      changed = build({pin, t, gems, g, scaling})
      refute :recommend in changed.records[id].capabilities
      refute :combat in changed.records[id].capabilities
    end
  end

  test "a held Frostbolt cannot provide recommendation or combat evidence for Snap" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    changed = update_in(gems["SkillGemFrostbolt"]["recommended"], &tl/1)
    result = build({pin, tree, changed, gear, scaling})
    assert result.records[{:skill, "SkillGemFrostbolt"}].status == :unverified
    snap = {:skill, "SkillGemColdSnap"}

    refute Enum.any?(
             Knowledge.effects(result.knowledge, snap),
             &(&1.category == :partnership and &1.subject == :frostbolt_blast)
           )

    report = Coverage.compare(result, nil, recommendations: true)
    roles = fn key -> Enum.find(report.recommendations, &(&1.key == key)).roles end
    refute :frostbolt_blast in roles.("SkillGemColdSnap")
    assert :lingering_arrow in roles.("SkillGemMagneticSalvo")
  end

  test "Ascendancy variants and supplemental purchases retain only reviewed recommendation evidence" do
    {pin, tree, gems, gear, scaling} = sample()
    base = baseline(pin)

    for key <- ~w(30726 34566 57008 52121 42416) do
      effects = Knowledge.effects(base.knowledge, {:ascendancy, key})
      assert Enum.any?(effects, &(&1.operation == :choose and :recommend in &1.capabilities)), key
    end

    for key <- ~w(51690 62406 34463) do
      row = base.records[{:ascendancy, key}]
      effects = Knowledge.effects(base.knowledge, {:ascendancy, key})
      assert Enum.any?(effects, &(&1.category == :ascendancy_bonus and &1.capabilities == [:recognize, :recommend]))
      assert row.untraced == []
    end

    karui = base.records[{:ascendancy, "49874"}]
    assert karui.inputs.traced == karui.inputs.total and karui.inputs.total == 3
    refute :recommend in karui.capabilities

    held_child = put_in(tree.nodes["49874"]["stats"], ["A new drawback"])
    held = build(candidate({pin, held_child, gems, gear, scaling}))
    refute :recommend in held.records[{:ascendancy, "34566"}].capabilities

    changed =
      update_in(tree.choices["options"]["52121"], fn options ->
        Enum.map(options, fn
          %{"key" => "996"} = option -> Map.put(option, "stats", ["Unknown"])
          option -> option
        end)
      end)

    changed = put_in(changed.nodes["62406"]["stats"], ["A new drawback"])
    changed = put_in(changed.nodes["1718"]["stats"], ["Change to a sibling"])
    changed = build(candidate({pin, changed, gems, gear, scaling}))
    assert :recommend in changed.records[{:ascendancy, "34566"}].capabilities
    assert changed.records[{:ascendancy, "52121"}].status == :drift

    for key <- ~w(52121 62406) do
      refute :recommend in changed.records[{:ascendancy, key}].capabilities
    end
  end

  test "a verified stat is credited only to the part and provider that consumed it" do
    base = baseline()

    assert base.records[{:skill, "SkillGemArchmage"}].untraced == []
    assert base.records[{:skill, "SkillGemGrimBargain"}].untraced == []

    assert Enum.any?(Knowledge.effects(base.knowledge, {:skill, "SkillGemToxicDomain"}), fn effect ->
             effect.subject == :toxic_pustule and effect.triggers == [:projectile_attack_hit] and
               :inside_toxic_bloom in effect.conditions and effect.capabilities == [:recognize]
           end)

    for key <- ~w(ImpendingDoom ImpendingDoomTwo DoedresUndoing FeedingFrenzy MeatShield) do
      assert base.records[{:support, "SupportGem" <> key}].untraced == [], key
    end

    assert base.records[{:support, "SupportGemPin"}].untraced == ["support_pin_spell_pinned_art_variation"]

    assert base.records[{:internal, "Metadata/Items/Gems/SkillGemSirensScales"}].untraced == [
             "skill_cold_damage_taken_+"
           ]

    refute "head_hunt_%_life_to_remove_on_self_stab" in base.records[
             {:internal, "Metadata/Items/Gem/SkillGemAscendancyRitualSacrifice"}
           ].untraced

    refute "base_skill_effect_duration" in base.records[{:skill, "SkillGemDespair"}].untraced
    refute "curse_delay_duration_ms" in base.records[{:skill, "SkillGemDespair"}].untraced

    for id <- ~w(26383 16204 23416 56162 59540 59372) do
      assert base.records[{:ascendancy, id}].untraced == [], id
    end

    assert base.records[{:ascendancy, "62523"}].untraced == ["enemies_in_presence_have_exposure"]

    assert base.records[{:ascendancy, "27667"}].untraced ==
             ["ascendancy_whispers_of_the_flesh_cursed_enemies_have_at_least_life_reserved_%"]
  end

  test "similar item lines and spectral timers retain their actual scope" do
    base = baseline()

    for key <- ~w(unique:55 unique:18 unique:135) do
      refute Enum.any?(Knowledge.effects(base.knowledge, {:unique, key}), &(&1.subject == :energy_shield))
      assert base.records[{:unique, key}].inputs.pending.item_line > 0
    end

    assert Enum.any?(Knowledge.effects(base.knowledge, {:unique, "unique:148"}), &(&1.subject == :energy_shield))

    for {key, delay} <- [{"SpectralVolley", 3000}, {"SpectralTwinshot", 350}, {"SpectralStaggershot", 2000}] do
      facts = Knowledge.effects(base.knowledge, {:support, "SupportGem" <> key})

      assert %{modifies: %{inactivity_ms: ^delay}, capabilities: [:recognize]} =
               Enum.find(facts, &(&1.subject == :inactivity_ms and :no_new_spectral_projectile in &1.conditions))
    end
  end

  test "lost effects preserve distinct part numbers without exposing their private IDs" do
    base = baseline()
    id = {:skill, "SkillGemPerforate"}
    removed = %{base | records: Map.delete(base.records, id)}
    assert [%{key: "SkillGemPerforate", lost_effects: lost}] = Coverage.compare(removed, base).regressions
    areas = Enum.filter(lost, &(&1[:subject] == :area_damage))
    assert length(areas) == 6
    assert Enum.uniq_by(areas, & &1.part) == areas
    assert Enum.all?(areas, &(&1.lost == [:recognize]))
    refute Jason.encode!(lost) =~ "PerforatePlayer"

    removed = %{base | records: Map.delete(base.records, {:unique, "unique:151"})}
    assert [%{key: "unique:151", lost_effects: lines}] = Coverage.compare(removed, base).regressions
    assert length(lines) == 2
    assert Enum.all?(lines, &(&1.lost == [:recognize] and &1.part == 1))
  end

  test "all stat observations stay scoped and partial records remain in the queue" do
    {p, tree, gems, gear, scaling} = sample()
    base = baseline(p)
    report = Coverage.compare(base, nil, queue: true, details: true)
    assert report.inputs.passive.partial > 0
    assert report.inputs.support.partial > 0
    assert report.inputs.unique.pending.ambiguous_grant > 0

    for key <- Yap.Calculations.Mechanics.Support.keys() do
      assert base.records[{:support, key}].untraced == [], key
      refute Enum.any?(report.queue, &(&1.kind == :support and &1.key == key)), key
    end

    for row <- report.records do
      assert length(row.effects) == length(Knowledge.effects(base.knowledge, {row.kind, row.key}))
      assert Enum.all?(row.effects, &is_integer(&1.part))
    end

    assert Enum.any?(report.families, &(&1.kind == :skill and &1.count > 1))
    assert Enum.all?(report.families, &(&1.kind != :internal))

    for {_, count} <- report.inputs do
      assert count.total == count.traced + Enum.sum(Map.values(count.pending))
    end

    for {kind, key, trigger} <- [
          {:unique, "unique:100", :distance_travelled},
          {:unique, "unique:212", :kill},
          {:unique, "unique:210", :spell_cast}
        ] do
      facts = Knowledge.effects(base.knowledge, {kind, key})
      assert %{triggers: [^trigger], capabilities: [:recognize]} = Enum.find(facts, &(&1.category == :trigger))
    end

    # Earthbound identifies its own Lightning Bolt through its staff
    # base. Choir of the Storm has the same line and no such provider.
    assert Enum.any?(report.queue, &(&1.key == "unique:256" and &1.partial and &1.pending[:ambiguous_grant] == 1))
    refute Enum.any?(report.queue, &(&1.key == "unique:212"))

    assert [%{effect: "LightningBoltPlayer", capabilities: [:recognize]}] =
             Enum.filter(Knowledge.effects(base.knowledge, {:unique, "unique:212"}), &(&1.category == :grant))

    assert [%{effect: "UniqueEarthboundTriggeredSparkPlayer", requires: [:shocked_enemy]}] =
             Enum.filter(Knowledge.effects(base.knowledge, {:unique, "unique:212"}), &(&1.category == :trigger))

    refute Enum.any?(Knowledge.effects(base.knowledge, {:skill, "SkillGemSpark"}), &(:kill in &1.triggers))

    assert Enum.any?(
             Knowledge.effects(base.knowledge, {:support, "SupportGemToxicResidue"}),
             &(&1.subject == :poison_coating and &1.triggers == [:projectile_crossing])
           )

    rage = for {id, facts} <- base.knowledge.effects, f <- facts, f.subject == :rage and elem(id, 0) == :passive, do: f
    assert Enum.any?(rage, &(&1.triggers == [:enemy_hit_received]))
    assert Enum.any?(rage, &(&1.triggers == [:melee_hit]))
    for f <- rage, do: assert(f.capabilities == [:recognize])

    altered =
      put_in(
        scaling,
        ["Metadata/Items/Gems/SkillGemCorpsewadeCorpseCloud"],
        scaling["Metadata/Items/Gems/SkillGemCorpseCloud"]
      )

    scan = Catalogue.scan(p, tree, gems, gear, altered)
    assert scan.records[{:unique, "unique:100"}].status == :drift
    assert Knowledge.effects(scan.knowledge, {:unique, "unique:100"}) == []
  end

  test "checking incoming gear can flag a changed item before gems arrive without authorizing the release" do
    {pin, _, _, gear, _} = candidate(sample())

    catalogue = %{
      patch: pin.patch,
      revision: pin.gear,
      bases: gear["bases"],
      uniques: gear["uniques"],
      unique_modifiers: gear["unique_modifiers"],
      passives: gear["passives"],
      mods: gear["mods"]
    }

    assert Validation.changed_profiles(catalogue) == []

    assert Validation.changed_profiles(Map.delete(catalogue, :unique_modifiers)) ==
             ["Ancestral Arbalest", "Ming's Heart", "Widowhail"]

    assert Validation.changed_profiles(%{catalogue | uniques: Map.delete(gear["uniques"], "510")}) == [
             "The Hallowed Monarch"
           ]

    assert Validation.changed_profiles(%{catalogue | mods: Map.delete(gear["mods"], "SwordImplicitBaseParryDuration1")}) ==
             ["Greentusk"]

    refute Character.supported?(%{gear: gear})
    refute Character.supported?(%{gear: %{"patch" => "1.0.1"}})
    refute Index.compile({pin.tree, pin.gems, pin.gear}, "1.0.1", %{}, %{}, [], %{}).knowledge.approved
    refute Release.reviewed_gems?(pin.gems, pin.patch)
  end

  test "a hidden passive cannot satisfy another class's discovery check" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    replacement = Map.merge(tree.nodes["58170"], %{"skill" => 88_001, "id" => "ReplacedAlly"})
    tree = put_in(tree.classes["Duelist"]["overrides"]["8791"], replacement)
    snapshot = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert snapshot.records[{:override, "Duelist/8791"}].capabilities == []
    assert snapshot.checks.squire == %{packs: :missing, boss: :missing}
    assert snapshot.checks.titan == %{packs: :connected, boss: :connected}
    missing = %{tree | classes: Map.delete(tree.classes, "Warrior")}

    assert Yap.Calculations.Mechanics.Checkpoints.run(missing, snapshot.knowledge).titan ==
             %{packs: :missing, boss: :missing}
  end

  test "withholding a private requirement also withholds the link that uses it" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    parry = "Metadata/Items/Gem/SkillGemParry"
    scaling = put_in(scaling, [parry, "effects", Access.at(0), "active_skill", "description"], "After a kill")
    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert result.records[{:internal, parry}].validation == :review
    assert result.records[{:support, "SupportGemRetort"}].capabilities == []
    assert gems["SupportGemRetort"]["id"] in result.review.skills
    assert Knowledge.effects(result.knowledge, {:support, "SupportGemRetort"}) == []
  end

  test "a new main-hand damage range cannot inherit companion evidence from an unchanged item description" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    base = gear["uniques"]["335"]["base"]
    gear = update_in(gear["bases"][base]["properties"]["physical_damage_max"], &(&1 + 1))
    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert Enum.any?(result.validation.held, &(&1.key == "unique:335"))
    assert Knowledge.effects(result.knowledge, {:unique, "unique:335"}) == []
    assert Knowledge.effects(result.knowledge, {:unique, "unique:77"}) != []
    assert result.checks.companions == %{packs: :connected, boss: :connected}
    reviewed = Map.put(gear, :review, result.review)
    refute Calculations.CompanionDamage.project(reviewed, "base:" <> base, 60)
    assert Calculations.CompanionDamage.project(reviewed, "base:" <> gear["uniques"]["334"]["base"], 60)

    assert Enum.any?(
             Knowledge.effects(result.knowledge, {:unique, "unique:334"}),
             &match?(%{damage: %{ranges: %{"physical" => _}}}, &1)
           )
  end

  test "Greentusk's extra second needs the fixed implicit even when the displayed range stays the same" do
    for p <- Yap.MechanicsFixtures.pins() do
      {:ok, gear} = Gear.fetch(p.gear)
      item = gear["uniques"]["466"]
      effects = Knowledge.effects(baseline(p).knowledge, {:unique, "unique:466"})
      assert Enum.any?(effects, &match?(%{modifies: %{parried_duration_ms: 1000}}, &1))
      assert Enum.any?(effects, &(:engage_parry in &1.produces))
      assert %{conditions: [:equipped, :off_hand]} = Enum.find(effects, &(&1.subject == :offhand_engage))

      base = item["base"]
      [_, duration] = gear["bases"][base]["implicits"]
      widened = put_in(gear, ["mods", duration, "stats", Access.at(0), "max"], 2000)
      missing = put_in(gear, ["bases", base, "implicits"], [])

      for edited <- [widened, missing] do
        assert :unreviewed = Calculations.Profiles.fetch(item, edited)
      end
    end
  end

  test "a changed grant on the base suspends only the affected item" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    base = gear["uniques"]["208"]["base"]
    changed = put_in(gear, ["bases", base, "skills_granted"], [])
    result = Catalogue.scan(pin, tree, gems, changed, scaling)
    assert base in result.review.weapons
    assert Knowledge.effects(result.knowledge, {:unique, "unique:208"}) == []
    assert Enum.any?(Knowledge.effects(result.knowledge, {:unique, "unique:491"}), &(&1.effect == "TransiencePlayer"))
    report = Coverage.compare(result, nil, queue: true)
    assert %{partial: false, recommend: false} = Enum.find(report.queue, &(&1.kind == :weapon and &1.key == base))
  end

  test "a shared internal skill keeps only grants from providers that passed the patch review" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    ice = {:internal, "Metadata/Items/Gem/SkillGemHeartOfIce"}

    providers = fn scan ->
      for %{category: :grant, name: name} <- Knowledge.effects(scan.knowledge, ice), do: name
    end

    assert Enum.sort(providers.(baseline())) == ["Death's Hand", "The Whispering Ice"]
    changed = update_in(gear, ["uniques", "372", "effects"], &(&1 ++ ["New condition"]))
    result = Catalogue.scan(pin, tree, gems, changed, scaling)
    assert result.records[{:unique, "unique:372"}].status == :unverified
    assert result.records[{:unique, "unique:483"}].status == :recognized
    assert providers.(result) == ["Death's Hand"]
    assert result.records[ice].capabilities == [:recognize]

    both = update_in(changed, ["uniques", "483", "effects"], &(&1 ++ ["New condition"]))
    suspended = Catalogue.scan(pin, tree, gems, both, scaling)
    assert suspended.records[ice].status == :unverified
    assert Knowledge.effects(suspended.knowledge, ice) == []
  end

  test "a changed weapon implicit suspends both the base and the unique derived from it" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    base = gear["uniques"]["194"]["base"]
    [mod] = gear["bases"][base]["implicits"]
    changed = update_in(gear, ["mods", mod, "stats", Access.at(0), "max"], &(&1 + 1))
    result = Catalogue.scan(pin, tree, gems, changed, scaling)
    reviewed = Map.put(changed, :review, result.review)
    assert base in result.review.weapons
    refute Calculations.CompanionDamage.project(reviewed, "unique:194", 60)
    refute Release.item?(reviewed, changed["uniques"]["194"])
    assert Knowledge.effects(result.knowledge, {:unique, "unique:194"}) == []
    assert Calculations.CompanionDamage.project(reviewed, "unique:335", 60)

    on_exit(fn -> forget_pair(pin) end)
    Release.publish(result)
    cached = Release.for_items(changed)
    refute Release.weapon?(cached, base)
    refute Release.weapon?(cached, "unique:194")
    assert Release.weapon?(cached, "unique:335")
    assert {:ok, item} = Calculations.Equipment.describe(cached, "base:" <> base)
    refute Calculations.Requirements.verifiable?(item)
    assert {:ok, item} = Calculations.Equipment.describe(changed, "base:" <> base)
    refute Calculations.Requirements.verifiable?(item)
    assert {:ok, allowed} = Calculations.Equipment.describe(changed, "base:" <> gear["uniques"]["335"]["base"])
    assert Calculations.Requirements.verifiable?(allowed)
  end

  test "optional passives priced by replay advertise recommendation evidence" do
    snapshot = baseline()

    for key <- ~w(4536 9444 26863 31888) do
      assert :recommend in snapshot.records[{:passive, key}].capabilities
    end
  end

  test "an owned weapon cannot escape review by losing its martial tag" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    base = gear["uniques"]["335"]["base"]
    untagged = update_in(gear["bases"][base]["tags"], &List.delete(&1, "weapon"))
    changed = put_in(untagged["bases"]["new_weapon"], untagged["bases"][base])
    result = Catalogue.scan(pin, tree, gems, changed, scaling)
    reviewed = Map.put(changed, :review, result.review)

    for key <- [base, "new_weapon"] do
      assert key in result.review.weapons
      refute Calculations.Mechanics.Release.weapon?(reviewed, key)
    end
  end

  test "an item granting a held or removed Giant's Blood cannot independently authorize the pairing" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    on_exit(fn -> forget_pair(pin) end)

    for changed <- [
          put_in(tree.nodes["32349"]["stats"], ["You cannot wield two-handed weapons."]),
          update_in(tree.nodes, &Map.delete(&1, "32349"))
        ] do
      result = Catalogue.scan(pin, changed, gems, gear, scaling)
      assert result.checks.companions == %{packs: :missing, boss: :missing}
      assert result.records[{:unique, "unique:77"}].validation == :dependency
      assert Knowledge.effects(result.knowledge, {:unique, "unique:77"}) == []
      Release.publish(result)
      assert Release.item?(Release.for_items(gear), gear["uniques"]["77"])
      refute Release.item?(Map.put(gear, :review, result.review), gear["uniques"]["77"])
      assert {:ok, item} = Calculations.Equipment.describe(Map.put(gear, :review, result.review), "unique:77")
      refute :giants_blood in item.flags
      refute :ignore_main_strength in item.flags
    end
  end

  test "a held Ascendancy prerequisite cannot leave the transfer enabled" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    changed = put_in(tree.nodes["62743"]["stats"], ["A different grant"])
    result = Catalogue.scan(pin, changed, gems, gear, scaling)
    assert result.records[{:ascendancy, "765"}].validation == :dependency
    assert result.checks.companions == %{packs: :missing, boss: :missing}
  end

  test "Marks and Armour Breaker keep their own activation conditions" do
    for {key, condition} <- [{"SkillGemSnipersMark", :marked_target}, {"SkillGemArmourBreaker", :hit}] do
      effects = Knowledge.effects(baseline().knowledge, {:skill, key})
      assert fact = Enum.find(effects, &(&1.subject == :utility))
      assert condition in fact.conditions
      refute :curse_delay in fact.conditions
    end
  end

  test "a held glove permission breaks the combined companion check even with Giant's Blood on the tree" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    gear = put_in(gear["uniques"]["77"]["effects"], [])
    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert Knowledge.effects(result.knowledge, {:unique, "unique:77"}) == []
    assert Knowledge.effects(result.knowledge, {:passive, "32349"}) != []
    assert result.checks.companions == %{packs: :missing, boss: :missing}

    for {name, checks} <- result.checks,
        name != :companions,
        do: assert(checks == %{packs: :connected, boss: :connected})
  end

  test "changes to weapon timing hold the dagger record and queue ordinary weapons exactly once" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    dagger = "Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger10"
    staff = "Metadata/Items/Weapons/TwoHandWeapons/Staves/FourQuarterstaff1"

    changed =
      Enum.reduce([dagger, staff], gear, fn id, data ->
        update_in(data["bases"][id]["properties"]["attack_time"], &(&1 + 1))
      end)

    result = Catalogue.scan(pin, tree, gems, changed, scaling)
    review = Coverage.compare(result, nil, queue: true)
    assert Enum.count(review.queue, &(&1.kind == :weapon and &1.key == staff and &1.pending == %{unverified: 1})) == 1
    assert result.records[{:dagger, dagger}].capabilities == []
    assert [%{kind: :dagger, pending: %{unverified: _}}] = Enum.filter(review.queue, &(&1.key == dagger))
  end

  test "a changed dagger with no implicit still needs review" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    key = "Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger3"
    assert (gear["bases"][key]["implicits"] || []) == []
    gear = put_in(gear["bases"][key]["requirements"]["dexterity"], 999)
    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert key in result.review.daggers
    refute Calculations.CompanionDamage.project(Map.put(gear, :review, result.review), "base:" <> key, 60)
    report = Coverage.compare(result, nil, queue: true)
    assert Enum.any?(report.queue, &(&1.kind == :dagger and &1.key == key and &1.pending != %{}))
  end

  test "a fresh patch is checked without a release-name exception and retains the actual revisions" do
    data = sample()
    original = baseline(elem(data, 0))

    for version <- ~w(1.0.1 1.0.2 1.1.0) do
      {pin, _, _, _, _} = next = candidate(data, version)
      fresh = build(next)
      assert fresh.validation.held == []
      assert fresh.validation.status == :validated
      assert fresh.validation.rules == Rules.version()

      assert Enum.sort(Map.keys(fresh.checks)) ==
               ~w(assassin blood_mage cloud_blast companions copied_beam copied_cone frenzy_disks frenzy_strikes ritualist sandblast squire timed_copy titan)a

      for {_, checks} <- fresh.checks, do: assert(checks == %{packs: :connected, boss: :connected})
      assert fresh.knowledge.patch == version
      assert fresh.knowledge.revision == {pin.tree, pin.gems, pin.gear}
      assert fresh.knowledge.effects == original.knowledge.effects
      assert Coverage.compare(fresh, original).changes == []
    end
  end

  test "rechecks signed amounts and payment ranks but refuses a changed condition, unit, trigger, or linked grant" do
    data = sample()
    prior = baseline(elem(data, 0))
    {pin, tree, gems, gear, scaling} = candidate(data)
    gear = put_in(gear["passives"]["58170"]["stats"]["spell_damage_+%"], 14)
    tree = put_in(tree.nodes["58170"]["stats"], ["14% increased [Spell] Damage"])
    # A branch preference verified against a particular amount is a second
    # consumer. Its failed check wins over a reusable numerical formula.
    gear = put_in(gear["passives"]["42596"]["stats"]["base_poison_effect_+%"], 13)
    tree = put_in(tree.nodes["42596"]["stats"], ["13% increased [BuffMagnitude|Magnitude] of [Poison] you inflict"])
    tree = put_in(tree.nodes["37876"]["stats"], ["10% increased [Spell] Damage while on Low Mana"])
    spark = gems["SkillGemSpark"]["id"]
    scaling = put_in(scaling, [spark, "effects", Access.at(0), "per_level", "1", "costs", "Mana"], 7)
    link = "Metadata/Items/Gem/SkillGemHolyflameLink"

    scaling =
      put_in(scaling, [link, "effects", Access.at(0), "active_skill", "description"], "Affects the player instead")

    scaling =
      put_in(scaling, [gems["SkillGemFireball"]["id"], "effects", Access.at(0), "per_level", "1", "costs"], %{
        "Life" => 5
      })

    gems = put_in(gems["SkillGemShroud"]["description"], "Only applies after a kill")
    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    report = Coverage.compare(result, prior)
    assert report.validation.status == :partial
    assert report.checks.assassin == %{packs: :missing, boss: :missing}
    assert report.checks.squire == %{packs: :missing, boss: :missing}
    assert report.checks.titan == %{packs: :connected, boss: :connected}
    assert {:ok, decision} = Map.fetch(result.records, {:passive, "58170"})
    assert decision.validation == :recalculate
    assert Enum.any?(Knowledge.effects(result.knowledge, {:passive, "58170"}), &(&1.modifies[:spell_damage] == 14))
    assert result.records[{:skill, "SkillGemSpark"}].validation == :recalculate
    assert result.records[{:ascendancy, "42596"}].validation == :review
    assert Enum.any?(Knowledge.effects(result.knowledge, {:skill, "SkillGemSpark"}, 1), &(&1.costs[:mana] == 7))

    for id <- [
          {:ascendancy, "42596"},
          {:skill, "SkillGemShroud"},
          {:skill, "SkillGemFireball"},
          {:internal, link},
          {:unique, "unique:510"},
          {:passive, "37876"}
        ] do
      assert result.records[id].status in [:unverified, :drift]
      assert Knowledge.effects(result.knowledge, id) == []
      assert result.records[id].capabilities == []
    end

    refute Enum.any?(report.changes, &(&1.key == "SkillGemEclipse"))
    refute report.validation_required
    assert Coverage.summary(report) =~ "held"
    assert result.records[{:skill, "SkillGemEclipse"}].status == :indexed
    assert result.review.approved
    gear = Map.put(gear, :review, result.review)
    held = Passives.effect("37876", tree.nodes["37876"], gear)
    assert held.source == nil
    assert Rules.contributions_with_coverage(held, %{gear: gear}) == {%{}, true}
    assert :unreviewed == Yap.Calculations.Profiles.fetch(gear["uniques"]["510"], gear)
  end

  test "another unchanged release cannot restore a hold, including a changed choice, implicit or ground support" do
    data = sample()
    base = baseline(elem(data, 0))
    {pin, tree, gems, gear, scaling} = candidate(data)
    wisdom = tree.choices["wisdom"]["key"]
    tree = put_in(tree.choices["wisdom"]["effects"]["damage"], "Only with a bow")
    mod = "DaggerImplicitMaximumDarkness1"
    gear = put_in(gear, ["mods", mod, "stats", Access.at(0), "max"], 12)
    gear = update_in(gear["uniques"], &Map.delete(&1, "333"))
    bridge = "SupportGemJaggedGroundTwo"
    gems = put_in(gems[bridge]["description"], "Creates patches on kill")
    previous = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert previous.validation.status == :partial
    assert [%{key: "unique:333"}] = previous.validation.removed
    assert previous.checks.titan == %{packs: :missing, boss: :missing}
    for {name, checks} <- previous.checks, name != :titan, do: assert(checks == base.checks[name])
    assert previous.records[{:support, bridge}].validation == :review
    assert previous.records[{:ascendancy, wisdom}].validation == :review
    reviewed = Map.put(gear, :review, previous.review)

    {entries, _} =
      Passives.resolve(tree, reviewed, tree.classes["Ranger"], "Ranger3", %{wisdom => true, "21746" => "efficiency"})

    assert entries[wisdom].withheld
    assert entries["21746"].choice.source == nil
    assert MapSet.size(previous.review.daggers) == 2

    for {id, %{"item_class" => "Dagger"} = dagger} <- gear["bases"] do
      assert Release.dagger?(reviewed, id) == mod not in dagger["implicits"]
    end

    next = candidate({pin, tree, gems, gear, scaling}, "1.0.3") |> build()
    report = Coverage.compare(next, previous)
    assert report.changes == []
    assert report.validation.held == previous.validation.held
    assert report.validation.removed == previous.validation.removed
    refute Coverage.summary(report) =~ "no failed rules"
    assert Knowledge.effects(next.knowledge, {:support, bridge}) == []
  end

  test "erasing a stat line cannot reactivate a private bonus or changed grant choices" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    tree = put_in(tree.nodes["58170"]["stats"], [])
    tree = put_in(tree.nodes["21746"]["stats"], [])
    gear = put_in(gear["passives"]["21746"]["stats"], %{})
    tree = put_in(tree.nodes["33979"]["stats"], ["A new way to use Charges"])

    tree =
      put_in(
        tree.choices["options"]["11312"],
        Enum.map(tree.choices["options"]["11312"], &Map.put(&1, "stats", ["Only after a kill"]))
      )

    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    gear = Map.put(gear, :review, result.review)
    {entries, _} = Passives.resolve(tree, gear, tree.classes["Shadow"], "Shadow1", %{"58170" => true})
    assert Rules.contributions(entries["58170"], %{gear: gear}) == %{}
    {travel, _} = Passives.resolve(tree, gear, tree.classes["Shadow"], "Shadow1", %{"21746" => "str"})
    assert travel["21746"].withheld and is_nil(travel["21746"].choice)
    ctx = %{tree: tree, gear: gear, draft: %{class: "Shadow", ascendancy: "Shadow1"}}
    refute Enum.any?(Grants.variants(ctx, []), &(&1.key == "11312"))
    assert result.records[{:ascendancy, "11312"}].validation == :review
    {entries, _} = Passives.resolve(tree, gear, tree.classes["Shadow"], "Shadow1", %{"33979" => true})
    assert entries["33979"].withheld
    assert Yap.Calculations.Synergies.Triggers.charge(%{input: %{passives: entries}}, :power) == []
  end

  test "a changed prerequisite blocks its dependent even if the second passive stayed the same" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    tree = put_in(tree.nodes["62523"]["stats"], ["Requires a bow"])
    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert result.records[{:ascendancy, "62523"}].validation == :review
    assert result.records[{:ascendancy, "28745"}].validation == :dependency
    assert Knowledge.effects(result.knowledge, {:ascendancy, "28745"}) == []
  end

  test "a malformed stage description suspends one path and preserves the other checks" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    attack = "SkillGemSuperchargedSlam"

    scaling =
      put_in(scaling, [gems[attack]["id"], "effects", Access.at(0), "stat_sets", Access.at(0), "static", "stat_text"], [
        "unsupported"
      ])

    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert result.records[{:skill, attack}].validation == :review
    assert result.checks.titan == %{packs: :missing, boss: :missing}
    for {name, checks} <- result.checks, name != :titan, do: assert(checks == %{packs: :connected, boss: :connected})
  end

  test "the review queue accounts for distinct grant parts, unpriced choices, known lines and primary conversions" do
    result = baseline()

    for key <- ["18158", "60287"] do
      assert result.records[{:ascendancy, key}].inputs.pending.choice == 3
    end

    assert result.records[{:unique, "unique:471"}].inputs == %{total: 6, traced: 2, pending: %{item_line: 4}}

    for {key, type} <- [{"SkillGemLightningArrow", "lightning"}, {"SkillGemIceShot", "cold"}] do
      assert Enum.count(
               result.records[{:skill, key}].untraced,
               &(&1 == "active_skill_base_physical_damage_%_to_convert_to_" <> type)
             ) == 1
    end

    assert result.records[{:skill, "SkillGemColdSnap"}].inputs.pending[:skill_part] == nil
  end

  test "a hidden glossary change and a suspended Parry item cannot carry their previous claims" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    tree = put_in(tree.nodes["58170"]["stats"], ["10% increased [Minion|Spell] Damage"])
    gear = update_in(gear["uniques"]["323"]["effects"], &["Cannot use Parry" | &1])
    result = Catalogue.scan(pin, tree, gems, gear, scaling)
    held = Map.put(gear, :review, result.review)
    assert {:ok, desc} = Yap.Calculations.Equipment.describe(held, "unique:323")
    refute Yap.Calculations.Synergies.Evidence.grants_parry?(desc)
    assert result.records[{:passive, "58170"}].validation == :review
  end

  test "a trigger needs the specific rule on its granted effect" do
    {pin, tree, gems, gear, scaling} = sample()

    targets = [
      {"100", "Metadata/Items/Gems/SkillGemCorpsewadeCorpseCloud", "trigger_on_X_units_travelled"},
      {"212", "Metadata/Items/Gem/SkillGemUniqueEarthboundTriggeredSpark",
       "triggered_on_killing_shocked_enemy_%_with_enemy_location_as_origin"},
      {"210", "Metadata/Items/Gem/SkillGemUniqueDuskVigilTriggeredBlazingCluster", "triggered_on_spell_cast_%"}
    ]

    base = baseline(pin)

    for {_, origin, stat} <- targets do
      # Only the primary grant is bound. A repeated stat on a secondary
      # part still needs its own review.
      occurrences =
        for part <- scaling[origin]["effects"],
            set <- part["stat_sets"],
            %{"id" => ^stat} <- set["static"]["stats"] || [],
            do: stat

      pending = base.records[{:internal, origin}].untraced
      assert Enum.count(pending, &(&1 == stat)) == length(occurrences) - 1
    end

    scaling =
      Enum.reduce(targets, scaling, fn {_, origin, stat}, data ->
        update_in(data, [origin, "effects", Access.at(0), "stat_sets", Access.all(), "static", "stats"], fn stats ->
          Enum.reject(stats, &(&1["id"] == stat))
        end)
      end)

    result = Catalogue.scan(pin, tree, gems, gear, scaling)

    for {key, _, _} <- targets do
      id = {:unique, "unique:" <> key}
      assert result.records[id].status == :drift
      assert Knowledge.effects(result.knowledge, id) == []
    end
  end

  test "while either catalogue is still arriving a new character can use the previous pair" do
    {pin, tree, _, gear, _} = sample()
    scope = user_scope_fixture()
    empty = Yap.ExploreFixtures.workspace(scope, Plan.new(tree, "Huntress", false))
    newer_id = String.duplicate("ab", 20)
    staged_gear = String.duplicate("ac", 32)
    repoe = String.duplicate("ae", 20)
    later = ~U[2030-06-01 01:00:00Z]
    original = Repo.get!(Gems.Snapshot, pin.gems)
    picker = original.catalogue |> :zlib.gunzip() |> JSON.decode!() |> Map.put("revision", newer_id)
    Repo.insert!(%{original | revision: newer_id, published_at: later, catalogue: encode(picker)}, log: false)

    on_exit(fn ->
      :persistent_term.erase({Gems, newer_id})
      :persistent_term.erase({Gear, staged_gear})
      :persistent_term.erase({Gear.Picker, staged_gear})
    end)

    assert Gems.latest()[pin.patch] == newer_id
    assert {:ok, [_ | _] = rows} = Yap.Explore.synergies(scope, empty, :current, "1", :twister, :packs)
    assert Enum.all?(rows, &(&1.revision == pin.gems))
    assert {:ok, first} = Draft.open(scope, "Shadow", tree.revision)
    assert {first.gem_revision, first.gear_revision} == {pin.gems, pin.gear}
    old = Repo.get!(Gear.Snapshot, pin.gear)
    equipment = Map.merge(gear, %{"revision" => staged_gear, "repoe_revision" => repoe})

    Repo.insert!(
      %{old | revision: staged_gear, repoe_revision: repoe, published_at: later, catalogue: encode(equipment)},
      log: false
    )

    assert Gear.latest()[pin.patch] == staged_gear
    assert {:ok, second} = Draft.open(scope, "Shadow", tree.revision)
    assert {second.gem_revision, second.gear_revision} == {pin.gems, pin.gear}
    plan = %{"id" => Ecto.UUID.generate(), "version" => tree.version, "gem_revision" => pin.gems}
    assert Yap.Explore.Collection.revision_for(scope, Ecto.UUID.generate(), plan) == pin.gear
    assert {:ok, _} = Draft.load(scope, second)
  end

  @link "Metadata/Items/Gem/SkillGemHolyflameLink"

  defp same_patch do
    {base, tree, _, _, _} = data = sample()
    {pin, _, gems, gear, scaling} = candidate(data, base.patch)
    pin = %{pin | tree: base.tree}
    install_pair(pin, gems, gear, ~U[2030-06-01 01:00:00Z])

    on_exit(fn ->
      :persistent_term.erase({Release, Rules.version(), base.patch, base.tree, pin.gems, base.gear})
      :persistent_term.erase({Release, Rules.version(), base.patch, base.tree, base.gems, pin.gear})
    end)

    {base, pin, tree, scaling}
  end

  defp with_gear(tree, revision) do
    Plan.new(tree, "Sorceress", false)
    |> Map.merge(%{"gear_revision" => revision, "gear" => %{"ring1" => %{"item" => ring(), "stats" => []}}})
  end

  defp changed_link(scaling) do
    put_in(scaling, [@link, "effects", Access.at(0), "active_skill", "description"], "Affects the player instead")
  end

  test "a first visit waits for complete scaling before selecting a new gear and gem pair" do
    {base, pin, tree, scaling} = same_patch()
    scope = user_scope_fixture()
    assert hd(Gear.pairs(base.patch)) == {pin.gear, pin.gems}
    assert workspace(scope, Plan.new(tree, "Sorceress", false)).revision == base.gear
    Scaling.install!(pin.gems, scaling)
    assert workspace(scope, Plan.new(tree, "Sorceress", false)).revision == pin.gear
  end

  test "independently pinned gear and sockets retain both reviews on a cold server in either order" do
    {base, pin, tree, scaling} = same_patch()
    scope = user_scope_fixture()

    older = with_gear(tree, base.gear)
    skills = [%{"id" => "SkillGemSpark", "set" => "all", "supports" => []}]
    newer_gems = workspace(scope, Map.merge(older, %{"gem_revision" => pin.gems, "skills" => skills}))
    assert {:error, :invalid} = Calculations.prepare_saved(newer_gems, :current, "1")
    Scaling.install!(pin.gems, changed_link(scaling))

    newer_gear =
      workspace(scope, Map.merge(with_gear(tree, pin.gear), %{"gem_revision" => base.gems, "skills" => skills}))

    for ws <- [newer_gems, newer_gear] do
      forget_pair(pin)
      assert {:ok, input} = Calculations.prepare_saved(ws, :current, "1")
      assert input.gear_revision == ws.revision
      assert input.scaling_revision == ws.plan["gem_revision"]
      assert Release.bound?(input.gear, base.tree, input.scaling_revision)
      assert [%{id: spark}] = input.skills
      assert input.scaling[spark]
      assert {:ok, swap} = Calculations.with_equipment(input, %{level: 100, items: %{"helmet" => item("unique:510")}})
      refute swap.equipment.items["helmet"].reviewed
      refute swap.scaling[@link]
    end

    # A mixed pair cannot change decisions for either original catalogue.
    rolls = %{"all" => 10, "elemental_resistances" => 11}
    action = {:save, nil, item("unique:510", rolls), "helmet", :current, "1"}
    assert {:ok, saved} = Explore.change(scope, newer_gems, action)
    instance = saved.slots["helmet"]
    assert {:ok, input} = Calculations.prepare_saved(saved, :current, "1")
    assert input.equipment.items["helmet"].values == %{}
    assert {:ok, updated} = Explore.change(scope, saved, {:level, 95})
    assert {:ok, reopened} = Explore.open(scope, updated.plan["id"])
    assert %{"rolls" => %{}, measured: ^rolls, excluded: ^rolls} = reopened.items[instance]
    original_ws = workspace(scope, Map.put(older, "id", Ecto.UUID.generate()))
    assert original_ws.items[instance]["rolls"] == rolls
    refute Map.has_key?(original_ws.items[instance], :measured)

    assert {:ok, original} = Release.fetch(tree, base.gear, base.gems)
    assert {:ok, latest} = Release.fetch(tree, pin.gear, pin.gems)
    assert Release.item?(original, original["uniques"]["510"])
    refute Release.item?(latest, latest["uniques"]["510"])
  end

  test "equivalent gear uses the same checked grant for direct and hypothetical equipment" do
    {_, pin, tree, scaling} = same_patch()
    Scaling.install!(pin.gems, Map.take(scaling, [@link]))
    gear = %{level: 100, items: %{"helmet" => item("unique:510")}}
    plan = with_gear(tree, pin.gear)
    assert {:ok, direct} = Calculations.prepare(plan, pin.gear, equipment: gear)
    assert direct.scaling[@link]
    assert {:ok, empty} = Calculations.prepare(plan, pin.gear)
    assert {:ok, swap} = Calculations.with_equipment(empty, gear)
    assert swap.scaling[@link] == direct.scaling[@link]
  end

  test "withholding a unique preserves its saved measurements without applying invalid fields" do
    {_, pin, tree, scaling} = same_patch()
    scope = user_scope_fixture()
    ws = workspace(scope, with_gear(tree, pin.gear))
    rolls = %{"all" => 10, "elemental_resistances" => 11}
    assert {:ok, saved} = Explore.change(scope, ws, {:save, nil, item("unique:510", rolls), "helmet", :current, "1"})
    Scaling.install!(pin.gems, changed_link(scaling))
    assert {:ok, checked} = Release.fetch(tree, pin.gear, pin.gems)
    refute Release.item?(checked, checked["uniques"]["510"])
    assert {:ok, reopened} = Explore.open(scope, saved.plan["id"])
    id = reopened.slots["helmet"]
    assert %{"rolls" => %{}, measured: ^rolls, excluded: ^rolls} = reopened.items[id]
    assert {:ok, input} = Calculations.prepare_saved(reopened, :current, "1")
    assert input.equipment.items["helmet"].values == %{}
    assert {:ok, updated} = Explore.change(scope, reopened, {:level, 95})
    assert updated.items[id].measured == rolls
  end

  test "a compatible refresh can change packaging without changing a build's pinned sockets" do
    {pin, tree, _, gear, _} = sample()

    later =
      Map.merge(gear, %{
        "version" => "1.0.1.3",
        "revision" => String.duplicate("af", 32),
        "repoe_revision" => String.duplicate("ba", 20)
      })

    assert {:ok, reviewed} = Release.bind(tree, later, pin.gems)
    assert Release.bound?(reviewed, pin.tree, pin.gems)
    assert :error = Release.bind(tree, later, later["repoe_revision"])
    assert :error = Release.bind(tree, put_in(later["passives"]["58170"]["stats"]["spell_damage_+%"], 80), pin.gems)
  end

  test "a broken foundation, a split revision or an unrecognized major release cannot enable the rules" do
    data = sample()
    {pin, tree, gems, gear, scaling} = candidate(data)

    for {p, t, g, i, s} <- [
          {%{pin | grants: pin.tree}, tree, gems, gear, scaling},
          {pin, %{tree | version: "1.0.1"}, gems, gear, scaling},
          {pin, put_in(tree.limits["level"], 800), gems, gear, scaling},
          candidate(data, "2.0.1")
        ] do
      assert %{validation_required: true, knowledge: %{effects: effects}} = Catalogue.scan(p, t, g, i, s)
      assert effects == %{}
    end
  end

  defp changed_allocation do
    {base, _, _, _, _} = data = sample()
    {p, t, g, i, s} = candidate(data)
    graph = Trees.asset(base.tree, :graph) |> :zlib.gunzip() |> JSON.decode!()
    graph = Map.merge(graph, %{"revision" => p.tree, "version" => p.version, "choices" => t.choices})
    graph = put_in(graph["nodes"]["50042"]["stats"], ["A different weapon set rule"])
    graph = put_in(graph["choices"]["entwined"]["radius"], 126_000)
    graph = put_in(graph["nodes"]["34463"]["grantedPassivePoints"], 15)
    graph = put_in(graph["nodes"]["21984"]["isFree"], true)
    graph = update_in(graph["nodes"]["51618"], &Map.delete(&1, "unlockConstraint"))
    graph = put_in(graph["nodes"]["5571"]["stats"], ["Walk the Paths Not Taken only at level 100"])
    at = ~U[2030-07-26 01:00:00Z]
    install_tree(p, graph, at)
    install_pair(p, g, i, at)
    Scaling.install!(p.gems, s)
    {:ok, tree} = Trees.fetch(p.tree)
    {:ok, checked} = Release.fetch(tree, p.gear, p.gems)
    for key <- ~w(32905 50042 34463), do: refute(Release.passive?(checked, key, tree.nodes[key]["skill"]))
    {tree, user_scope_fixture()}
  end

  test "empty sockets becoming free and removed restrictions cannot silently enable shorter routes" do
    {tree, scope} = changed_allocation()
    ws = workspace(scope, Plan.new(tree, "Shadow", false))

    for key <- ["21984", "51618"] do
      goal = %Objective{ascendancy: "Shadow1", pins: %{key => true}}
      assert {:error, :incompatible} = Explore.Routing.search(ws, :current, goal, :routes)
    end

    druid = workspace(scope, Plan.new(tree, "Druid", false))
    goal = %Objective{ascendancy: "Druid1", pins: %{"5571" => true}}
    assert {:error, :incompatible} = Explore.Routing.search(druid, :current, goal, :routes)
  end

  test "a held radius cannot shorten a route even without weights or an item to fit" do
    {tree, scope} = changed_allocation()
    ws = workspace(scope, Plan.new(tree, "Druid", false))
    goal = %Objective{ascendancy: "Druid1", pins: %{"32905" => true, "49547" => true, "21748" => true}}
    assert {:error, :incompatible} = Explore.Routing.search(ws, :current, goal, :routes)

    assert {:ok, %{routes: [_ | _]}} =
             Explore.Routing.search(ws, :current, %{goal | pins: Map.delete(goal.pins, "32905")}, :routes)
  end

  test "a changed point grant and a changed third set cannot enable calculations" do
    {tree, scope} = changed_allocation()
    build = Plan.new(tree, "Duelist", false)
    plan = Map.merge(build, %{"allocated" => %{"34463" => true}, "ascendancy" => "Duelist1"})
    assert {:error, :invalid} = Calculations.prepare_saved(workspace(scope, plan), :current, "1")

    sets = %{"1" => %{"8478" => true}, "3" => %{"59915" => true, "32805" => true}}

    plan =
      Map.merge(plan, %{
        "id" => Ecto.UUID.generate(),
        "sets" => sets,
        "allocated" => %{"34463" => true, "50042" => true}
      })

    ws = workspace(scope, plan)
    assert {:error, :invalid} = Calculations.prepare_saved(ws, :current, "3")
    assert Explore.sets(ws, :current) == ~w(1 2)
  end

  test "synchronization publishes a validated pin to actual character calculations and withholds changed providers" do
    {p, t, g, i, s} = candidate(sample())
    base = Enum.find(Catalogue.pins(), &(&1.version == "1.0.1"))
    g = put_in(g["SkillGemShroud"]["description"], "Only after a kill")
    g = put_in(g["SupportGemAcceleration"]["description"], "Only after a kill")
    at = ~U[2026-12-29 12:00:00Z]
    graph = Trees.asset(base.tree, :graph) |> :zlib.gunzip() |> JSON.decode!()
    graph = Map.merge(graph, %{"revision" => p.tree, "version" => p.version, "choices" => t.choices})

    install_tree(p, graph, at)
    install_pair(p, g, i, at)

    assert :error = Release.fetch(t, p.gear, p.gems)
    Scaling.install!(p.gems, s)

    log =
      ExUnit.CaptureLog.capture_log([level: :warning], fn ->
        assert {:ok, _} = Coverage.after_sync([base])
      end)

    assert log =~ "SkillGemShroud"
    assert log =~ "SupportGemAcceleration"
    assert log =~ "missing interactions"
    assert {:ok, tree} = Trees.fetch(p.tree)
    assert {:ok, gear} = Release.fetch(tree, p.gear, p.gems)
    assert Character.supported?(%{gear: gear})
    refute Character.supported?(%{gear: Map.put(gear, "patch", "1.0.3")})
    assert Map.has_key?(Scaling.fetch(p.gems, [g["SkillGemShroud"]["id"]]), g["SkillGemShroud"]["id"])
    assert Scaling.reviewed(p.gems, [g["SkillGemShroud"]["id"]]) == %{}
    draft = Plan.new(tree, "Shadow", false)
    assert {:ok, input} = Calculations.prepare(draft, p.gear, equipment: %{level: 90, items: %{}})
    assert %{ratings: ratings, revisions: %{tree: revision}} = Calculations.evaluate(input)
    assert revision == p.tree and is_map(ratings)
    scope = user_scope_fixture()
    assert {:ok, start} = Draft.open(scope, "Shadow", p.tree)
    assert {:ok, ctx} = Draft.load(scope, %{start | ascendancy: "Shadow1"})
    idx = Index.load(ctx)
    assert idx.facts[{:skill, "SkillGemShroud"}] == nil
    assert idx.facts[{:skill, "SkillGemEclipse"}]
    assert Index.load(put_in(ctx.gear.review.tree, base.tree)).facts == %{}
    assert Index.load(put_in(ctx.gear.review.gems, base.gems)).facts == %{}
    assert Index.load(%{ctx | gear: Map.delete(gear, :review)}).facts == %{}
    refute Enum.any?(Discovery.suggestions(Map.put(ctx, :grants, [])), &("SkillGemShroud" in &1.skills))
    assert {:ok, caster} = Draft.open(scope, "Sorceress", p.tree)
    assert {:ok, caster} = Draft.load(scope, %{caster | ascendancy: "Sorceress1"})
    assert {:ok, spells} = Calculations.prepare(Plan.new(tree, caster.draft.class, false), p.gear)
    sources = Sources.load(tree, %{spells | scaling_revision: p.gems, ascendancy: caster.draft.ascendancy})

    caster =
      Map.merge(caster, %{grants: Grants.options(caster), owned: %{}, sources: sources, index: Index.load(caster)})

    assert spark = Enum.find(Directions.candidates(caster), &(&1.skills == ["SkillGemSpark"]))
    assert {:ok, setup} = Directions.setup(caster, spark)
    assert [%{"supports" => links}] = setup.skills
    refute "SupportGemAcceleration" in links
    assert "SupportGemArcaneSurge" in links
    :persistent_term.erase({Release, Rules.version(), p.patch, p.tree, p.gems, p.gear})
    :persistent_term.erase({Release, :skills, Rules.version(), p.gems})
    assert {:ok, rebound} = Release.fetch(tree, p.gear, p.gems)
    assert rebound.review == gear.review
    assert Scaling.reviewed(p.gems, [g["SkillGemShroud"]["id"]]) == %{}

    # A hold on another build must not disable an unrelated, safe direction.
    assert {:ok, warrior} = Draft.open(scope, "Warrior", p.tree)
    warrior = %{warrior | ascendancy: "Warrior1", scenario: :boss}
    assert {:ok, result} = CharacterPlan.generate(scope, warrior)

    assert option =
             Enum.find(result.choices, fn c ->
               c.encounter && Enum.any?(c.encounter.results, &(&1.key == :ground_eruption and &1.facts.opportunity))
             end)

    assert {:ok, id} = CharacterPlan.save(scope, option.draft, option, "Titan after a refresh")
    assert {:ok, saved} = Yap.Explore.open(scope, id)
    assert {saved.plan["revision"], saved.plan["gem_revision"], saved.revision} == {p.tree, p.gems, p.gear}
  end

  defp install_tree(p, graph, at) do
    Repo.insert!(%Trees.Snapshot{
      revision: p.tree,
      version: p.version,
      published_at: at,
      graph: encode(graph),
      skills: <<1>>
    })

    on_exit(fn -> Trees.clear_cache(p.tree) end)
  end

  defp install_pair(p, g, i, at) do
    Repo.insert!(%Gems.Snapshot{
      revision: p.gems,
      version: p.version,
      patch: p.patch,
      published_at: at,
      catalogue: encode(%{"revision" => p.gems, "gems" => g, "patch" => p.patch})
    })

    Repo.insert!(%Gear.Snapshot{
      revision: p.gear,
      version: p.version,
      patch: p.patch,
      repoe_revision: p.gems,
      pob_revision: p.supplement,
      pob_published_at: at,
      published_at: at,
      format: 1,
      image_sources: encode(%{}),
      catalogue: encode(i)
    })

    on_exit(fn ->
      forget_pair(p)
      :persistent_term.erase({Gear, p.gear})
      :persistent_term.erase({Gear.Picker, p.gear})
      :persistent_term.erase({Yap.Explore.CharacterPlan.Style, Rules.version(), p.gems})
      :persistent_term.erase({Gems, p.gems})
      :persistent_term.erase({Scaling, :descriptions, p.gems})
    end)
  end

  defp forget_pair(p) do
    :persistent_term.erase({Release, Rules.version(), p.patch, p.tree, p.gems, p.gear})
    :persistent_term.erase({Release, :skills, Rules.version(), p.gems})
    :persistent_term.erase({Release, :items, Rules.version(), p.gear})
  end

  defp encode(data), do: data |> JSON.encode!() |> :zlib.gzip()

  test "a changed keystone price withdraws the crossbow's permission but preserves independent measurements" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    tree = update_in(tree.nodes["45202"]["stats"], fn [s] -> [String.replace(s, "75", "80")] end)
    scan = Catalogue.scan(pin, tree, gems, gear, scaling)
    assert scan.records[{:passive, "45202"}].validation == :review
    assert scan.records[{:unique, "unique:476"}].validation == :dependency
    assert Knowledge.effects(scan.knowledge, {:unique, "unique:476"}) == []
    assert Knowledge.effects(scan.knowledge, {:unique, "unique:214"}) != []

    # The gem revision has not changed. The new tree can still
    # withdraw the item for one build without erasing its stash rolls.
    at = ~U[2030-07-01 01:00:00Z]
    graph = Trees.asset(baseline().pin.tree, :graph) |> :zlib.gunzip() |> JSON.decode!()

    graph =
      Map.merge(graph, %{
        "revision" => pin.tree,
        "version" => pin.version,
        "nodes" => tree.nodes,
        "choices" => tree.choices
      })

    install_tree(pin, graph, at)
    install_pair(pin, gems, gear, at)
    Scaling.install!(pin.gems, scaling)
    Release.publish(scan)

    raw = item("unique:476", %{"totem_life" => 40, "spirit" => 35})
    collection = %Yap.Explore.Collection{gear_revision: pin.gear, items: %{"crossbow" => raw}}
    assert {:ok, _} = Yap.Calculations.Equipment.validate(gear, raw)
    blank = Plan.new(tree, "Mercenary", false)
    gem = %{"id" => "SkillGemArtilleryBallista", "set" => "all", "supports" => []}

    for plan <- [Map.merge(blank, %{"gem_revision" => pin.gems, "skills" => [gem]}), blank] do
      assert {:ok, _} = Plan.validate(tree, plan)
      shown = Yap.Explore.Collection.items_for_plan(collection, plan)["crossbow"]
      assert shown.excluded["totem_life"] == 40
      assert shown.measured == raw["rolls"]
      assert {:ok, input} = Calculations.prepare(plan, pin.gear, equipment: %{level: 90, items: %{"main1" => shown}})
      refute Calculations.evaluate(input).totals[:ancestral_bond]
    end

    scope = user_scope_fixture()
    ws = workspace(scope, blank)
    assert ws.revision == pin.gear
    assert {:ok, saved} = Explore.change(scope, ws, {:save, nil, raw, "main1", :current, "1"})
    id = saved.slots["main1"]
    assert saved.items[id].excluded["totem_life"] == 40
    rename = {:save, id, Map.put(raw, "label", "Kept"), "main1", :current, "1"}
    assert {:ok, [_]} = Explore.preview(scope, saved, rename)
    assert {:ok, renamed} = Explore.change(scope, saved, rename)
    assert renamed.items[id].excluded["totem_life"] == 40
    assert Explore.Collection.load(scope, renamed.plan).items[id]["rolls"] == raw["rolls"]
  end

  test "a Ballista needs its own manual placement skill and totem attack, with paid capacity" do
    {_, _, gems, _, scaling} = sample()

    for id <- ["SkillGemArtilleryBallista", "SkillGemRipwireBallista"] do
      source = {:skill, id}
      facts = Knowledge.effects(baseline().knowledge, source)
      assert [placement] = Enum.filter(facts, &(:ballista_placement in &1.produces))
      assert :combat in placement.capabilities
      assert placement.modifies.totem_limit == 1
      assert placement.timing.duration_ms == 12_000
      assert "base_skill_summons_ballista_totems" in placement.input_keys
      assert Enum.any?(facts, &(&1.owner == :totem and "skill_used_by_totem" in &1.input_keys))

      [main, shot] = scaling[gems[id]["id"]]["effects"]
      refute Yap.Calculations.Mechanics.Totems.ballista?([main])

      refute Yap.Calculations.Mechanics.Totems.ballista?([
               main,
               put_in(shot["active_skill"]["is_manually_casted"], true)
             ])
    end
  end

  test "changes to a glossary target behind identical item text suspend only the affected item" do
    {pin, tree, gems, gear, scaling} = candidate(sample(), "1.0.1")
    changed = put_in(gear["mods"]["RingImplicitChaosResistance1"]["text"], "+(7-13)% to [Minion|Chaos Resistance]")
    scan = Catalogue.scan(pin, tree, gems, changed, scaling)
    assert {:unique, "unique:169"} in Enum.map(scan.validation.held, &{&1.kind, &1.key})
    assert Knowledge.effects(scan.knowledge, {:unique, "unique:169"}) == []
    assert Knowledge.effects(scan.knowledge, {:unique, "unique:214"}) != []
    assert Enum.any?(Coverage.compare(scan, baseline()).changes, &(&1.kind == :unique and &1.key == "unique:169"))
  end

  test "one totem life increase yields one signed modifier even on an Ascendancy" do
    for source <- [{:passive, "60938"}, {:ascendancy, "39365"}] do
      facts = Knowledge.effects(baseline().knowledge, source)

      assert [%{modifies: %{totem_life: amount}}] =
               Enum.filter(facts, &(&1.operation == :increase and "totem_life_+%" in &1.input_keys))

      assert amount > 0
    end
  end

  test "a staggered gear refresh compares the evidence consumed by reviewed bindings" do
    {pin, tree, _, gear, _} = sample()
    alias Yap.Gear.ModifierGroups

    explicit =
      for {_, [group]} <- ModifierGroups.reviewed(), id <- group["ids"], into: %{} do
        {id, Map.merge(Map.take(group, ~w(stats text)), %{"generation_type" => "unique", "domain" => "item"})}
      end

    groups = ModifierGroups.for_items(gear["bases"], gear["uniques"], Map.merge(gear["mods"], explicit))
    assert map_size(groups) > map_size(ModifierGroups.reviewed())

    refresh =
      Map.merge(gear, %{
        "revision" => String.duplicate("fe", 32),
        "repoe_revision" => String.duplicate("fa", 20),
        "format" => 2,
        "unique_modifiers" => groups
      })

    assert {:ok, reviewed} = Release.bind(tree, refresh, pin.gems)
    assert Release.bound?(reviewed, pin.tree, pin.gems)

    for line <- Map.keys(ModifierGroups.reviewed()) do
      missing = update_in(refresh["unique_modifiers"], &Map.delete(&1, line))
      assert :error = Release.bind(tree, missing, pin.gems)
    end

    refute Release.checked?(refresh)
    assert :error = Release.bind(tree, Map.put(refresh, "format", 999), pin.gems)
  end

  test "a quiver's reviewed affix pool participates in release validation" do
    {pin, tree, gems, gear, scaling} = candidate(sample())
    key = "Metadata/Items/Quivers/FourQuiver1"
    pool = gear["bases"][key]["pool"]
    changed = put_in(gear["pools"][pool]["conditional"], gear["pools"][pool]["suffix"])
    result = Catalogue.scan(pin, tree, gems, changed, scaling)
    assert key in result.review.weapons

    assert {:ok, %{quiver: nil}} =
             Calculations.Equipment.describe(Map.put(changed, :review, result.review), "base:" <> key)

    assert Enum.any?(Coverage.compare(result, nil, queue: true).queue, &(&1.kind == :weapon and &1.key == key))
    assert Knowledge.effects(result.knowledge, {:unique, "unique:214"}) != []
  end

  test "a changed minimum level appears in the patch delta even when the item text is untouched" do
    {pin, tree, gems, gear, scaling} = candidate(sample(), "1.0.1")
    key = gear["uniques"]["169"]["base"]
    changed = update_in(gear["bases"][key]["drop_level"], &(&1 + 1))
    scan = Catalogue.scan(pin, tree, gems, changed, scaling)
    assert Enum.any?(scan.validation.held, &(&1.kind == :unique and &1.key == "unique:169"))
    assert Enum.any?(Coverage.compare(scan, baseline()).changes, &(&1.kind == :unique and &1.key == "unique:169"))
  end
end
