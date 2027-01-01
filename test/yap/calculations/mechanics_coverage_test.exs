defmodule Yap.Calculations.MechanicsCoverageTest do
  use Yap.DataCase, async: true
  alias Yap.Calculations.Mechanics.{Catalogue, Coverage, ItemStats}
  alias Yap.Calculations.Synergies.Recipes
  alias Yap.{Gear, Gems, Trees}

  import Yap.MechanicsFixtures

  test "a missing sequence step needs a verified substitute" do
    missing = MapSet.new(~w(SkillGemGrimBargain SupportGemPin SkillGemLightningSpear))
    available = MapSet.difference(Recipes.suggested_keys(), missing)
    ordinary = Recipes.suggested_keys(available)
    refute "SkillGemEclipse" in ordinary
    refute "SkillGemCombatFrenzy" in ordinary
    refute "SupportGemLightningInfusion" in ordinary

    alternatives = Recipes.suggested_keys(available, %{fortune: true, all_hits_pin: 1})
    assert "SkillGemEclipse" in alternatives
    assert "SkillGemCombatFrenzy" in alternatives
    assert MapSet.disjoint?(missing, alternatives)
  end

  test "sequence recommendations require every skill and mandatory link, but allow other recipes and optional links" do
    {pin, tree, gems, gear, scaling} = sample()
    revision = String.duplicate("b4", 20)
    pin = %{pin | gems: revision, grants: revision, gear: String.duplicate("c4", 32)}
    gear = Map.merge(gear, %{"repoe_revision" => revision, "revision" => pin.gear})

    gems =
      for key <- ~w(SkillGemLightningRod SupportGemRetort SupportGemPerpetualCharge), reduce: gems do
        acc -> update_in(acc, [key, "name"], &(&1 <> " II"))
      end

    scan = Catalogue.scan(pin, tree, gems, gear, scaling)
    report = Coverage.compare(scan, nil, recommendations: true)
    find = fn key -> Enum.find(report.recommendations, &(&1.key == key)) end
    assert scan.records[{:skill, "SkillGemLightningRod"}].validation == :review
    assert scan.records[{:support, "SupportGemRetort"}].validation == :review
    assert scan.records[{:support, "SupportGemPerpetualCharge"}].validation == :review

    for {kind, key} <- [skill: "SkillGemHeraldOfThunder", support: "SupportGemLunarBombardment"] do
      assert find.(key).roles == []
      assert find.(key).reason
      refute :recommend in scan.records[{kind, key}].capabilities
      refute Enum.any?(Map.get(scan.knowledge.effects, {kind, key}, []), &(:recommend in &1.capabilities))
    end

    # Lightning Arrow has a solo recipe. Fire Twister only suggests Perpetual Charge.
    assert :sequence in find.("SkillGemLightningArrow").roles
    assert :starter in find.("SkillGemLightningArrow").roles
    assert :sequence in find.("SkillGemCombatFrenzy").roles
    assert :sequence in find.("SupportGemCatalysingElements").roles
  end

  test "every installed gem, unique and passive has a planning role or a reason, including held sources" do
    current = baseline(pin())
    report = Coverage.compare(current, nil, recommendations: true)

    assert Enum.frequencies_by(report.recommendations, & &1.kind) ==
             %{skill: 291, support: 578, unique: 518, passive: 4437, ascendancy: 481, override: 236}

    keys = for row <- report.recommendations, do: {row.kind, row.key}
    assert length(Enum.uniq(keys)) == length(keys)

    for row <- report.recommendations do
      source = current.records[{row.kind, row.key}]
      assert row.roles != [] == :recommend in source.capabilities
      assert is_nil(row.reason) == (row.roles != [])
    end

    find = fn key -> Enum.find(report.recommendations, &(&1.key == key)) end
    assert :stun_disk in find.("30726").roles
    assert :physical_damage in find.("40904").roles
    assert find.("40904").pending == %{stat: 2}
    assert find.("30726").pending == %{}
    assert Enum.any?(report.recommendations, &(&1.kind == :ascendancy and &1.reason == :selected_option))
    assert Enum.any?(report.recommendations, &(&1.kind == :passive and &1.reason == :unavailable_socket))
    assert Enum.any?(report.recommendations, &(&1.kind == :ascendancy and &1.reason == :unverified_modifiers))
    assert :starter in find.("SkillGemEscapeShot").roles
    assert find.("SkillGemSpellTotem").reason == :payload_required
    assert find.("SkillGemDuplicity").reason == :incoming_hit
    assert :lightning_infusion in find.("SkillGemFireball").roles
    refute :lightning_infusion in find.("SkillGemBallLightning").roles
    assert :fire_infusion in find.("SkillGemBallLightning").roles
    assert :lingering_arrow in find.("SkillGemMagneticSalvo").roles
    assert :sacrificed_skeleton in find.("SkillGemSacrifice").roles
    assert :shield_wave in find.("SkillGemFortifyingCry").roles
    assert :shield_wave in find.("SkillGemShieldCharge").roles
    refute :starter in find.("SkillGemShieldCharge").roles
    refute :shield_wave in find.("SkillGemResonatingShield").roles
    assert :frostbolt_blast in find.("SkillGemColdSnap").roles
    assert :sacrificed_skeleton in find.("SkillGemDetonateDead").roles
    assert :reviving_skeleton in find.("SkillGemSkeletalCleric").roles
    refute :starter in find.("SkillGemRagingSpirits").roles
    assert Enum.count(report.recommendations, &(&1.reason == :ambiguous_base)) == 39
    refute JSON.encode!(report.recommendations) =~ "Metadata/"
    suspended = Yap.Calculations.Mechanics.Validation.unverified(current)
    held = Coverage.compare(suspended, nil, recommendations: true)
    assert Enum.all?(held.recommendations, &(&1.reason == :unverified and &1.roles == []))
  end

  test "a matched implicit grant identifies its private effect without enabling the item or its other skills" do
    for p <- pins() do
      scan = baseline(p)

      grants = fn key ->
        scan.knowledge.effects
        |> Map.get({:unique, key}, [])
        |> Enum.filter(&(&1.category == :grant))
      end

      assert [%{effect: "ManaDrainPlayer", capabilities: [:recognize]} = grant] = grants.("unique:208")
      assert grant.origin == "Metadata/Items/Gem/SkillGemManaDrain"
      assert :base_implicit in grant.conditions
      lifesp = scan.records[grant.source]
      assert lifesp.name == "Lifesprig"
      refute Map.has_key?(lifesp.inputs.pending, :unbound_grant)
      refute :recommend in lifesp.capabilities
      refute :combat in lifesp.capabilities

      assert [%{effect: "TransiencePlayer"}] = grants.("unique:491")
      assert scan.records[{:unique, "unique:491"}].inputs.pending.unbound_grant == 1
      assert [] = grants.("unique:503")
      assert [] = grants.("unique:467")
      assert length(grants.("unique:443")) == 2
    end
  end

  test "an implicit grant needs a single provider, a matching implicit line and intact ranks" do
    {_, _, _, gear, scaling} = sample()
    item = gear["uniques"]["208"]
    path = ["bases", item["base"], "skills_granted"]
    [origin] = get_in(gear, path)
    names = Yap.Calculations.Mechanics.ItemEffects.names(scaling)

    read = fn item, gear, scaling ->
      Yap.Calculations.Mechanics.ItemEffects.inspect_lines(
        {:unique, "unique:208"},
        item,
        gear,
        scaling,
        names,
        [],
        nil
      )
    end

    assert Enum.any?(read.(item, gear, scaling).effects, &(&1.category == :grant))
    incomplete = update_in(scaling, [origin, "effects", Access.at(0), "per_level"], &Map.delete(&1, "19"))
    renamed = put_in(scaling, [origin, "effects", Access.at(0), "active_skill", "display_name"], "Drain")

    for {provider, items, skills} <- [
          {item, put_in(gear, path, []), scaling},
          {item, put_in(gear, path, [origin, origin]), scaling},
          {%{item | "implicit_count" => 0}, gear, scaling},
          {%{item | "status" => "ambiguous"}, gear, scaling},
          {%{item | "effects" => item["effects"] ++ [hd(item["effects"])]}, gear, scaling},
          {item, gear, renamed},
          {item, gear, incomplete}
        ] do
      result = read.(provider, items, skills)
      refute Enum.any?(result.effects, &(&1.category == :grant))
      assert :unbound_grant in result.pending
    end
  end

  test "an implicit grant requires every rank on secondary skill parts and their stat sets" do
    {_, _, _, gear, scaling} = sample()
    alias Yap.Calculations.Mechanics.ItemEffects
    names = ItemEffects.names(scaling)

    for id <- ~w(468 439) do
      item = gear["uniques"][id]
      [origin] = gear["bases"][item["base"]]["skills_granted"]

      read = fn data ->
        ItemEffects.inspect_lines({:unique, "unique:" <> id}, item, gear, data, names, [], nil)
      end

      assert Enum.any?(read.(scaling).effects, &(&1.category == :grant))

      for part <- [[], ["stat_sets", Access.at(0)]] do
        levels = [origin, "effects", Access.at(1)] ++ part ++ ["per_level"]
        incomplete = update_in(scaling, levels, &Map.delete(&1, "19"))
        result = read.(incomplete)
        refute Enum.any?(result.effects, &(&1.category == :grant))
        assert :unbound_grant in result.pending
      end
    end
  end

  test "reviewed unique roles trace their enabling lines while the rest stay in the review queue" do
    for p <- pins() do
      scan = baseline(p)
      bow = scan.records[{:unique, "unique:216"}]
      assert bow.name == "Splinterheart"
      assert %{total: 4, traced: 1, pending: %{item_line: 3}} = bow.inputs
      assert :recommend in bow.capabilities and :combat not in bow.capabilities

      assert bow.untraced == [
               "(120-160)% increased Physical Damage",
               "+(50-70) to Accuracy Rating",
               "(20-30)% increased Projectile Speed"
             ]

      report = Coverage.compare(scan, nil, queue: true)

      family =
        Enum.find(
          report.families,
          &(&1.kind == :unique and &1.item_class == "Bow" and &1.stat == "@% increased Physical Damage")
        )

      assert family.count > 1
      assert family.recommend > 0
      assert "unique:216" in family.samples
      refute Enum.any?(report.families, &String.contains?(&1.stat, "Metadata/"))

      for kind <- [:passive, :ascendancy, :unique, :skill, :support] do
        pending = Enum.filter(report.queue, &(&1.kind == kind and &1.recommend))
        assert pending != []
        assert report.inputs[kind].recommended_pending == length(pending)
        assert Enum.all?(pending, &(:recommend in scan.records[{kind, &1.key}].capabilities))
      end
    end
  end

  test "the item audit keeps original modifier positions without changing planning evidence" do
    for p <- pins() do
      scan = baseline(p)
      {:ok, gear} = Gear.fetch(p.gear)
      # Use only the bundled modifiers. The full remote table is optional.
      audit = ItemStats.audit(scan.records, gear, gear["mods"], scaling(p))
      by_key = Map.new(audit.items, &{&1.key, &1.lines})
      assert [%{position: 1, candidates: [%{modifiers: ["CrossbowImplicitBoltSpeed1"]}]} | _] = by_key["unique:219"]

      # The base lists both lines in reverse order. A ring's single-line
      # bonus cannot establish the implicit modifier on this bow.
      windripper = Enum.find(by_key["unique:469"], &(&1.position == 2))
      assert windripper.text == "+20% to Maximum Quality" and windripper.state == :unmatched
      refute Map.has_key?(by_key, "unique:216")

      for {key, lines} <- by_key do
        item = scan.records[{:unique, key}]
        assert item.inputs.pending.item_line == length(lines)
        refute :recommend in item.capabilities
      end

      refute Map.has_key?(Coverage.compare(scan, nil, queue: true), :item_stats)
    end
  end

  test "installed exports expose coverage without exporting the calculation inputs" do
    current = baseline(pin())
    previous = baseline(pin("1.0.0c"))
    assert current.pending == []
    assert previous.pending == []

    for snapshot <- [previous, current] do
      assert [
               %{
                 subject: :life_recoup,
                 triggers: [:hit_damage_taken],
                 conditions: [:hit_damage_taken],
                 timing: %{duration_ms: 8_000},
                 modifies: %{life_recoup: 4},
                 capabilities: [:recognize]
               }
             ] =
               snapshot.knowledge.effects[{:passive, "23822"}]
    end

    assert current.records[{:override, "Druid/12462"}].status == :numeric
    assert current.records[{:unique, "unique:97"}].status == :indexed
    assert current.records[{:ascendancy, "38813"}].status == :indexed
    assert current.records[{:internal, "Metadata/Items/Gems/SkillGemExplosiveTransmutation"}].status == :unmapped
    refute Map.has_key?(current.records, {:skill, "SkillGemExplosiveTransmutation"})

    report = Coverage.compare(current, previous, details: true)
    assert report.drift == []
    # Potent Incantation lost its cast speed penalty. The new, conditional
    # low-mana bonus is recognized but cannot be priced on every cast.
    {cost, traps} = Enum.split_with(report.regressions, &(&1.key == "19125"))

    assert [
             %{
               key: "19125",
               before: :numeric,
               after: :numeric,
               lost: [],
               lost_effects: [%{category: :modifier, subject: :cast_speed, lost: [:recognize, :calculate]}]
             }
           ] =
             cost

    {changed, traps} = Enum.split_with(traps, &(&1.kind == :skill))
    # The cone was replaced by projectiles. Their 4s duration and freeze
    # restriction belong to the new part, not the original explosion.
    assert [%{key: "SkillGemConcussiveTrap", lost: [], lost_effects: lost}] = changed
    assert Enum.any?(lost, &(&1[:subject] == :duration_ms))
    assert Enum.any?(lost, &(&1[:prevents] == [:freeze]))
    current_part = Enum.find(report.records, &(&1.key == "SkillGemConcussiveTrap"))
    assert Enum.any?(current_part.effects, &(&1[:subject] == :projectiles))
    assert Enum.map(traps, & &1.key) == ~w(33964 64295)

    for trap <- traps do
      assert [%{subject: :cooldown_recovery, conditions: [:throw_trap], lost: [:recognize]}] = trap.lost_effects

      assert [%{subject: :detonation_time, conditions: [:traps]}] =
               Enum.find(report.records, &(&1.kind == :passive and &1.key == trap.key)).effects
    end

    socket = Enum.find(report.records, &(&1.kind == :passive and &1.key == "19125"))

    assert Enum.any?(
             socket.effects,
             &match?(%{subject: :mana_cost_efficiency, conditions: [:low_mana], capabilities: [:recognize]}, &1)
           )

    assert Enum.any?(report.changes, &(&1.key == "38813" and &1.change == :changed))
    assert report.counts.support.unmapped > 0
    assert report.counts.support.total == 578
    assert current.records[{:support, "SupportOlrothsConviction"}].status == :unmapped
    assert report.counts.passive.numeric > 0
    refute Map.has_key?(report, :gaps)
    json = JSON.encode!(report)

    for private <- ~w(stat_sets per_level digest head_hunt_%_life_to_remove_on_self_stab) do
      refute json =~ private
    end

    assert JSON.decode!(json)["pin"]["version"] == "1.0.1"
  end

  test "an incomplete refresh never reports a removal, the subsequent backfill does trigger a review" do
    current = pin()
    previous = pin("1.0.0c")
    pending = %{current | gear: nil, scaling: 0}
    assert [] == Coverage.comparisons([current, previous], [current, previous])
    assert [{^pending, ^previous}] = Coverage.comparisons([pending, previous], [previous])
    assert %{pending: [:gear, :scaling], changes: [], regressions: []} = Coverage.review(pending, previous)
    assert [{^current, ^previous}] = Coverage.comparisons([current, previous], [pending, previous])
    same_patch = %{current | gems: String.duplicate("a", 40)}
    assert [{^same_patch, ^current}] = Coverage.comparisons([same_patch, previous], [current, previous])
    assert Coverage.after_sync([current, previous]) == {:ok, Catalogue.pins()}
  end

  test "a changed grant, curse trigger, item profile and absent private gem are detected, artwork is ignored" do
    current = pin()
    {:ok, tree} = Trees.fetch(current.tree)
    {:ok, gear} = Gear.fetch(current.gear)
    {:ok, %{"gems" => gems}} = Gems.fetch(current.gems)
    original = baseline(current)

    gear = put_in(gear, ["uniques", "97", "effects"], [])
    scaling = scaling(current)
    id = gems["SupportGemImpendingDoomTwo"]["id"]
    link = "Metadata/Items/Gem/SkillGemHolyflameLink"

    scaling =
      scaling
      |> Map.delete(gems["SkillGemEclipse"]["id"])
      |> update_in([id, "effects"], &Enum.take(&1, 1))
      |> update_in([link, "effects", Access.at(0), "stat_sets"], fn _ -> [] end)

    gems = put_in(gems, ["SkillGemWolfPounce", "icon"], "new art")
    after_sync = Catalogue.scan(current, tree, gems, gear, scaling)
    report = Coverage.compare(after_sync, original)

    assert after_sync.records[{:support, "SupportGemImpendingDoomTwo"}].status == :drift
    assert after_sync.records[{:skill, "SkillGemEclipse"}].status == :missing
    assert after_sync.records[{:unique, "unique:97"}].status == :drift
    assert after_sync.records[{:unique, "unique:510"}].status == :drift
    assert Enum.any?(report.regressions, &(&1.key == "unique:510"))
    refute Enum.any?(report.changes, &(&1.key == "SkillGemWolfPounce"))
    assert Coverage.summary(report) =~ "to review"
  end

  test "a removed source and an independent newly added source remain visible" do
    id = {:skill, "prior"}
    row = %{key: "prior", kind: :skill, status: :indexed, name: "Prior"}
    old = %{pin: %{}, pending: [], records: %{id => row}}
    new = put_in(old.records, %{{:support, "new"} => %{row | kind: :support, key: "new", status: :unmapped}})
    result = Coverage.compare(new, old)
    assert [%{key: "prior", change: :removed}] = result.regressions
    assert Enum.any?(result.changes, &(&1.key == "new" and &1.change == :added))
  end

  test "the first scan flags vanished reviewed identities and verifies item restrictions independently" do
    current = pin()
    {:ok, tree} = Trees.fetch(current.tree)
    {:ok, gear} = Gear.fetch(current.gear)
    {:ok, %{"gems" => gems}} = Gems.fetch(current.gems)
    gear = update_in(gear, ["uniques"], &Map.delete(&1, "38"))
    gear = put_in(gear, ["uniques", "307", "effects"], [])
    gems = Map.delete(gems, "SkillGemShroud")
    tree = %{tree | nodes: Map.delete(tree.nodes, "8415")}
    checked = Catalogue.scan(current, tree, gems, gear, scaling(current))
    report = Coverage.compare(checked)
    assert report.changes == []
    assert Enum.any?(report.drift, &(&1.name == "Gloomform"))
    assert Enum.any?(report.drift, &(&1.key == "unique:307"))
    assert Enum.any?(report.drift, &(&1.key == "8415" and &1.kind == :ascendancy))
    assert Enum.any?(report.drift, &(&1.key == "SkillGemShroud" and &1.status == :missing))
    assert Coverage.summary(report) =~ "to review"
    refute Coverage.summary(report) =~ "no failed rules"
  end

  test "item eligibility is tied to the complete modifiers, requirements, base and patch approval" do
    alias Yap.Calculations.Mechanics.EquipmentRoles
    {_, _, _, gear, _} = sample()
    bow = gear["uniques"]["344"]
    assert %{role: :extra_elements} = EquipmentRoles.read(bow, gear)
    renamed = %{bow | "name" => "Reprinted bow", "game_id" => "New bow", "effects" => Enum.reverse(bow["effects"])}
    assert %{role: :extra_elements} = EquipmentRoles.read(renamed, gear)

    for line <- [
          "Cannot deal Elemental Damage",
          "-20% to Cold Resistance",
          "+(20-5) to Dexterity",
          "+@ to Dexterity",
          "0% increased Attack Speed",
          "Adds 4 to 7 Physical Damage while Bleeding"
        ] do
      refute EquipmentRoles.read(%{bow | "effects" => [line | bow["effects"]]}, gear)
    end

    refute EquipmentRoles.read(%{bow | "status" => "ambiguous"}, gear)
    refute EquipmentRoles.read(%{bow | "base" => gear["uniques"]["1"]["base"]}, gear)
    refute EquipmentRoles.read(bow, put_in(gear, ["bases", bow["base"], "requirements"], nil))
    refute EquipmentRoles.read(bow, Map.put(gear, "revision", "unknown"))

    review = %{
      patch: gear["patch"],
      gear: gear["revision"],
      approved: true,
      items: MapSet.new([{bow["game_id"], bow["visual_id"]}])
    }

    refute EquipmentRoles.read(bow, Map.put(gear, :review, review))
  end

  test "changing an infusion stat removes the interaction without losing ordinary spell classification" do
    {pin, tree, gems, gear, scaling} = sample()
    id = gems["SkillGemArc"]["id"]
    path = [id, "effects", Access.at(0), "stat_sets", Access.at(0), "static", "stats"]

    altered =
      update_in(
        scaling,
        path,
        &Enum.reject(&1, fn stat -> stat["id"] == "active_skill_consumes_a_lightning_infusion" end)
      )

    result = Catalogue.scan(pin, tree, gems, gear, altered)
    key = {:skill, "SkillGemArc"}
    assert :starter in result.records[key].selection.roles
    refute :lightning_infusion in result.records[key].selection.roles
    assert :lightning_infusion in result.records[{:skill, "SkillGemFirestorm"}].selection.roles
  end

  test "an inventory number can move between releases, even when reused for another unique" do
    {p, tree, gems, gear, scaling} = sample()
    base = baseline(p)
    {item, items} = Map.pop!(gear["uniques"], "38")

    for next <- [Map.put(items, "900", item), Map.merge(items, %{"38" => items["510"], "510" => item})] do
      current = Catalogue.scan(p, tree, gems, Map.put(gear, "uniques", next), scaling)
      assert Coverage.compare(current, base).changes == []
    end

    removed = Catalogue.scan(p, tree, Map.delete(gems, "SkillGemShroud"), Map.put(gear, "uniques", items), scaling)
    report = Coverage.compare(removed, base, details: true)
    assert report.counts.unique.total == map_size(items)
    assert report.counts.skill.total == Coverage.compare(base).counts.skill.total - 1
    assert Enum.any?(report.changes, &(&1.key == "SkillGemShroud" and &1.change == :removed))
    assert Enum.any?(report.regressions, &(&1.name == "Gloomform" and &1.change == :removed))
    refute Enum.any?(report.records, &(&1.name == "Gloomform"))
    assert Enum.any?(report.drift, &(&1.name == "Gloomform"))
    assert Enum.any?(report.drift, &(&1.key == "SkillGemShroud"))
  end

  test "an unreviewed patch requires validation without fabricating source edits" do
    {p, tree, gems, gear, scaling} = sample()
    base = baseline(p)
    next = %{p | patch: "1.0.2", version: "1.0.2"}
    gear = Map.put(gear, "patch", next.patch)
    current = Catalogue.scan(next, tree, gems, gear, scaling)
    report = Coverage.compare(current, base)
    assert report.changes == []
    assert report.validation_required
    assert report.regressions == []
    assert current.knowledge.effects == %{}
    for {_, counts} <- report.capabilities, do: assert(Enum.all?(counts, fn {_, count} -> count == 0 end))
    assert current.records[{:skill, "SkillGemShroud"}].status == :unverified
    assert current.records[{:unique, "unique:38"}].status == :unverified
    assert Coverage.summary(report) =~ "validation"
    refute Coverage.summary(report) =~ "no failed rules"
    changed = put_in(gems, ["SkillGemShroud", "description"], "Changed")
    compared = Coverage.compare(Catalogue.scan(next, tree, changed, gear, scaling), base)
    assert [%{key: "SkillGemShroud", change: :changed}] = compared.changes
  end

  test "a changed branch substitution or linked weapon rule invalidates only its own evidence" do
    {p, tree, gems, gear, scaling} = sample()
    node = tree.nodes["8415"]

    tree =
      update_in(tree.classes["Witch"]["ascendancies"], fn owners ->
        Enum.map(owners, fn
          %{"id" => "Witch2"} = branch -> Map.put(branch, "overrides", %{"8415" => node})
          branch -> branch
        end)
      end)

    original = Catalogue.scan(p, tree, gems, gear, scaling)
    assert original.records[{:override, "Witch2/8415"}].status == :indexed

    tree =
      update_in(tree.classes["Witch"]["ascendancies"], fn owners ->
        Enum.map(owners, fn
          %{"id" => "Witch2"} = branch -> put_in(branch, ["overrides", "8415", "id"], "new")
          branch -> branch
        end)
      end)

    key = "SkillGemWhirlingAssault"

    scaling =
      put_in(scaling, [gems[key]["id"], "effects", Access.at(0), "active_skill", "weapon_restrictions"], ["Dagger"])

    scaling =
      put_in(
        scaling,
        [gems["SkillGemEclipse"]["id"], "effects", Access.at(0), "active_skill", "description"],
        "Build [Glory] by gaining [Darkness]."
      )

    gems = put_in(gems, ["SkillGemEclipse", "description"], "Build Glory by gaining Darkness.")
    tree = put_in(tree.nodes["63282"]["stats"], ["Regenerate 4 [Darkness] per second"])
    modified = Catalogue.scan(p, tree, gems, gear, scaling)
    assert modified.records[{:ascendancy, "8415"}].status == :indexed
    report = Coverage.compare(modified, original)

    for id <- ["Witch2/8415", "63282", "SkillGemEclipse", key] do
      assert Enum.any?(report.drift, &(&1.key == id and &1.status == :drift)), id
      assert Enum.any?(report.regressions, &(&1.key == id)), id
    end
  end

  test "an incomplete private catalogue, core-only gear and split data pins are pending" do
    p = pin()

    for {incomplete, key} <- [
          {%{p | scaling: 1}, :scaling},
          {Map.put(p, :supplement, nil), :uniques},
          {Map.put(p, :grants, String.duplicate("b", 40)), :grant_revision}
        ] do
      report = Coverage.review(incomplete, pin("1.0.0c"))
      assert key in report.pending
      assert report.changes == []
      assert report.regressions == []
    end
  end

  test "after a partial scaling backfill use the preceding complete export as baseline" do
    a = pin()
    b = pin("1.0.0c")
    # This revision has gained rows. Reading it can never recover the
    # incomplete snapshot that was recorded before the repair.
    partial = %{a | scaling: 1}
    assert [{^a, ^b}] = Coverage.comparisons([a, b], [partial, b])
    assert [%{change: _} | _] = Coverage.review(a, b).changes
  end

  test "a backfilled same-patch tree is inspected against its own predecessor" do
    a = pin()
    b = %{a | tree: String.duplicate("b", 40), version: "1.0.1a"}
    c = pin("1.0.0c")
    assert [{^b, ^c}] = Coverage.comparisons([a, b, c], [a, c])
    assert [{^a, ^b}] = Coverage.comparisons([a, b, c], [b, c])
    assert [{^a, ^b}, {^b, ^c}, {^c, nil}] = Coverage.comparisons([a, b, c], [a, b, c], all: true)
  end

  test "a corrupt predecessor does not prevent reviewing or retaining a healthy release" do
    import ExUnit.CaptureLog

    a = pin()
    b = pin("1.0.0c")

    Repo.insert!(%Trees.Snapshot{
      revision: String.duplicate("d", 40),
      version: "1.0.0d",
      published_at: ~U[2026-12-17 13:00:00Z],
      graph: :zlib.gzip("{}"),
      skills: :zlib.gzip("{}")
    })

    pins = Catalogue.pins()

    capture_log(fn ->
      assert %{previous: ^b, changes: [_ | _]} = Coverage.review(a, Coverage.previous(pins, a))
      assert {:error, retained} = Coverage.refresh(pins, pins, [all: true], &Coverage.review/2)
      assert a in retained and b in retained
      assert [{%{version: "1.0.0d"}, ^b}] = Coverage.comparisons(pins, retained)
    end)
  end

  test "a bad revision cannot hide the next review, lose its last good comparison or leak private evidence" do
    import ExUnit.CaptureLog
    # Deliberately fail one release in a simulated sync.
    a = pin()
    b = pin("1.0.0c")
    old = %{a | gear: String.duplicate("d", 64)}

    runner = fn current, prior ->
      send(self(), {:inspected, current.version})
      if current == a, do: raise("private stat_sets per_level")
      Coverage.compare(%{pin: current, pending: [], records: %{}}, prior)
    end

    log =
      capture_log(fn ->
        assert {:error, [^old, ^b]} = Coverage.refresh([a, b], [old], [], runner)
        assert {:error, [^b]} = Coverage.refresh([a, b], [a, b], [all: true], runner)
      end)

    assert_received {:inspected, "1.0.1"}
    assert_received {:inspected, "1.0.0c"}
    assert log =~ "RuntimeError"
    refute log =~ "private stat_sets"
    assert [{^a, ^old}] = Coverage.comparisons([a, b], [old, b])
    assert [{^a, ^b}] = Coverage.comparisons([a, b], [b])
  end

  test "a staggered release retains the last complete pin for the same tree until the other layer arrives" do
    baseline = pin()
    pending = %{baseline | gems: String.duplicate("c", 40)}
    complete = %{pending | gear: String.duplicate("f", 64), grants: pending.gems}

    runner = fn current, prior ->
      send(self(), {:pair, current, prior})
      Coverage.compare(%{pin: current, pending: Catalogue.missing(current), records: %{}})
    end

    assert {:ok, keep} = Coverage.refresh([pending], [baseline], [], runner)
    assert_received {:pair, ^pending, ^baseline}
    assert {:ok, [^complete]} = Coverage.refresh([complete], keep, [], runner)
    assert_received {:pair, ^complete, ^baseline}
    assert Coverage.comparisons([complete], [complete]) == []
  end

  test "an Ascendancy review checks the same stats, grants and substitutions as the planner" do
    {p, tree, gems, gear, scaling} = sample()
    base = baseline(p)

    for key <- ~w(19530 12799 7040 37046 62804) do
      assert base.records[{:ascendancy, key}].status == :reviewed, key
    end

    assert base.records[{:override, "Witch3b/23352"}].status == :reviewed

    gear =
      put_in(gear, ["passives", "12799", "stats", "ascendancy_assassin_damage_vs_rare_and_unique_enemies_+%_final"], 30)

    id = gear["passives"]["7040"]["granted_skill"]
    scaling = put_in(scaling, [id, "effects", Access.at(0), "id"], "UnrelatedGrant")
    edited = Catalogue.scan(p, tree, gems, gear, scaling)
    difference = Coverage.compare(edited, base)

    for key <- ~w(12799 7040) do
      assert edited.records[{:ascendancy, key}].status == :drift
      assert Enum.any?(difference.regressions, &(&1.key == key))
    end

    refute Coverage.summary(difference) =~ "no failed rules"
  end

  test "mechanical changes to node availability and point cost are detected independently of their artwork" do
    {p, tree, gems, gear, scaling} = sample()
    base = baseline(p)

    tree =
      tree
      |> put_in([:nodes, "8415", "isFree"], false)
      |> put_in([:nodes, "52006", "ascendancyId"], "Duelist1")
      |> put_in([:nodes, "38813", "isNotable"], false)
      |> put_in([:nodes, "63282", "sprite"], [12, 12, 12, 12])

    diff = Coverage.compare(Catalogue.scan(p, tree, gems, gear, scaling), base)
    for key <- ~w(8415 52006 38813), do: assert(Enum.any?(diff.changes, &(&1.key == key)))
    for key <- ~w(52006 38813), do: assert(Enum.any?(diff.drift, &(&1.key == key)))
    refute Enum.any?(diff.changes, &(&1.key == "63282"))
  end

  test "the dagger's physical damage restriction and maximum Darkness implicits are checked" do
    {p, tree, gems, gear, scaling} = sample()
    base = baseline(p)
    dagger = "Metadata/Items/Weapons/OneHandWeapons/Daggers/FourDagger10"
    assert base.records[{:unique, "unique:471"}].status == :reviewed
    assert base.records[{:dagger, dagger}].status == :reviewed

    gear =
      gear
      |> put_in(["uniques", "471", "effects"], [])
      |> put_in(["mods", "DaggerImplicitMaximumDarkness1", "stats"], [])

    diff = Coverage.compare(Catalogue.scan(p, tree, gems, gear, scaling), base)

    for key <- ["unique:471", dagger, dagger <> "Endgame"] do
      assert Enum.any?(diff.changes, &(&1.key == key)), key
      assert Enum.any?(diff.regressions, &(&1.key == key)), key
    end

    gone = update_in(gear, ["uniques"], &Map.delete(&1, "471"))
    report = Coverage.compare(Catalogue.scan(p, tree, gems, gone, scaling))
    assert Enum.any?(report.drift, &(&1.name == "Winter's Bite" and &1.status == :missing))
  end

  test "a missing alternate Ascendancy never overwrites the review of its base socket" do
    {p, tree, gems, gear, scaling} = sample()

    tree =
      update_in(tree.classes["Witch"]["ascendancies"], fn branches ->
        Enum.reject(branches, &(&1["id"] == "Witch3b"))
      end)

    scanned = Catalogue.scan(p, tree, gems, gear, scaling)
    assert scanned.records[{:ascendancy, "23352"}].status == :reviewed
    assert Enum.any?(scanned.missing, &(&1.kind == :override and &1.key == "Witch3b/23352"))
  end

  test "a failed initial inventory lookup leaves the first full check pending" do
    before = Catalogue.pins()
    repo = Repo.put_dynamic_repo(:offline)

    try do
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, nil} = Coverage.after_sync(before, all: true)
        assert {:error, nil} = Coverage.after_sync(before)
      end)
    after
      Repo.put_dynamic_repo(repo)
    end
  end

  test "the loss of a capability matters even when an indexed source and its raw data stay the same" do
    source = {:skill, "A"}
    row = %{key: "A", kind: :skill, name: "Skill", status: :indexed, capabilities: [:recognize, :calculate, :combat]}
    prior = %{pin: pin(), records: %{source => row}, pending: []}
    edited = put_in(prior, [:records, source, :capabilities], [:recognize, :combat])
    report = Coverage.compare(edited, prior)
    assert report.changes == []
    assert [%{key: "A", before: :indexed, after: :indexed, lost: [:calculate]}] = report.regressions
    assert report.capabilities.skill == %{recognize: 1, calculate: 0, recommend: 0, combat: 1}
    assert Coverage.summary(report) =~ "1 to review"
  end

  test "the gap list ranks repeated stats by unmapped sources and keeps supports separate" do
    rows =
      for {kind, key, status} <- [
            {:passive, "1", :unmapped},
            {:passive, "2", :unmapped},
            {:passive, "3", :numeric},
            {:passive, "4", :drift},
            {:support, "5", :unmapped},
            {:support, "6", :unmapped},
            {:support, "7", :unmapped},
            {:support, "8", :unmapped}
          ],
          into: %{} do
        {{kind, key}, %{key: key, kind: kind, name: "Name", status: status, gaps: ["x", "x", key]}}
      end

    report = Coverage.compare(%{pin: pin(), records: rows, pending: []}, nil, gaps: true)

    assert report.gaps == [
             %{kind: :support, stat: "x", count: 4, samples: ~w(5 6 7)},
             %{kind: :passive, stat: "x", count: 2, samples: ~w(1 2)}
           ]
  end

  test "the same effect ID on an unrelated internal skill gives it no provider" do
    {pin, tree, gems, gear, scaling} = sample()
    link = "Metadata/Items/Gem/SkillGemHolyflameLink"
    copy = "Metadata/Items/Gem/SkillGemUnrelated"
    data = Map.put(scaling, copy, Map.fetch!(scaling, link))
    checked = Catalogue.scan(pin, tree, gems, gear, data)
    assert checked.records[{:internal, link}].status == :indexed
    assert checked.records[{:internal, copy}].status == :unmapped
    assert checked.records[{:internal, copy}].capabilities == []
  end

  test "losing one effect matters even when another effect still provides every use" do
    {pin, tree, gems, gear, scaling} = sample()
    prior = baseline(pin)

    revised = update_in(gear, ["passives", "10824", "stats"], &Map.delete(&1, "energy_shield_delay_-%"))
    link = gems["SupportGemSecondWind"]["id"]

    changed =
      update_in(scaling, [link, "effects", Access.at(0), "stat_sets", Access.at(0), "static", "stats"], fn stats ->
        Enum.reject(stats, &(&1["id"] == "support_double_number_of_cooldown_uses"))
      end)

    current = Catalogue.scan(pin, tree, gems, revised, changed)
    report = Coverage.compare(current, prior)

    for {kind, key, subject} <- [
          {:passive, "10824", :es_recharge_start},
          {:support, "SupportGemSecondWind", :double_uses}
        ] do
      id = {kind, key}
      assert prior.records[id].capabilities == current.records[id].capabilities
      assert prior.records[id].status == current.records[id].status

      assert %{lost: [], lost_effects: [%{subject: ^subject, lost: [:recognize, :calculate, :combat]}]} =
               Enum.find(report.regressions, &(&1.key == key))
    end

    json = JSON.encode!(report)
    refute json =~ "energy_shield_delay_-%"
    refute json =~ "support_double_number_of_cooldown_uses"
  end

  test "changes include starter order, allocation eligibility and newly conditional modifiers" do
    {pin, tree, gems, gear, scaling} = sample()
    base = baseline(pin)
    reorder = update_in(gems, ["SkillGemArc", "recommended"], &Enum.reverse/1)
    gear = put_in(gear, ["passives", "5936", "stats"], %{"elemental_damage_with_attack_skills_+%" => 10})

    edited =
      tree
      |> put_in([Access.key!(:nodes), "5936", "stats"], [
        "10% increased [ElementalDamage|Elemental Damage] with [Attack] Skills"
      ])
      |> put_in([Access.key!(:nodes), "62523", "isBlighted"], true)
      |> update_in([Access.key!(:choices), "placeholders"], &["42226" | &1])

    current = Catalogue.scan(pin, edited, reorder, gear, scaling)
    result = Coverage.compare(current, base)

    for key <- ~w(SkillGemArc 62523 42226 5936) do
      assert Enum.any?(result.changes, &(&1.key == key)), key
    end

    blocked = current.records[{:ascendancy, "62523"}]
    refute blocked.status in [:reviewed, :indexed, :numeric]
    assert blocked.capabilities == []
    assert Enum.any?(Coverage.compare(current).drift, &(&1.key == "62523"))
    assert [:recognize] == current.records[{:passive, "42226"}].capabilities

    assert %{lost_effects: [%{category: :modifier, subject: :elemental_damage}]} =
             Enum.find(result.regressions, &(&1.key == "5936"))

    reversed = Coverage.compare(base, current)

    assert %{lost_effects: [%{conditions: [:attacks]}]} =
             Enum.find(reversed.regressions, &(&1.key == "5936"))
  end

  test "a source must be available to a branch that actually uses it" do
    {pin, tree, gems, gear, scaling} = sample()
    locked = put_in(tree.nodes["52006"]["unlockConstraint"], %{"nodes" => [], "ascendancy" => "Duelist1"})
    refute Yap.Calculations.Objective.available?(locked, "52006", "Duelist2", "Duelist2")
    # An alternate branch uses its own overrides and the base branch's point pool.
    locked = put_in(locked.nodes["23352"]["unlockConstraint"], %{"nodes" => [], "ascendancy" => "Witch3"})
    locked = put_in(locked.nodes["34566"]["unlockConstraint"], %{"nodes" => [], "ascendancy" => "Duelist2"})
    report = Catalogue.scan(pin, locked, gems, gear, scaling)

    for child <- ~w(49874 37 1718) do
      refute :calculate in report.records[{:ascendancy, child}].capabilities
    end

    for id <- [{:ascendancy, "52006"}, {:override, "Witch3b/23352"}] do
      assert report.records[id].status == :drift
      assert report.records[id].capabilities == []
    end

    refute report.records[{:ascendancy, "23352"}].status == :drift

    alternate = put_in(locked.nodes["23352"]["unlockConstraint"]["ascendancy"], "Witch3b")
    report = Catalogue.scan(pin, alternate, gems, gear, scaling)
    assert report.records[{:override, "Witch3b/23352"}].status == :reviewed
    refute :recommend in report.records[{:ascendancy, "23352"}].capabilities
  end

  test "changes in point conversions, third set access and allocation radius are tracked on their sources" do
    {pin, tree, gems, gear, scaling} = sample()
    old = baseline(pin)

    choices =
      tree.choices
      |> put_in(["conversions", "50042"], 66)
      |> Map.put("manifold", "8272")
      |> put_in(["entwined", "radius"], 10)

    current = Catalogue.scan(pin, %{tree | choices: choices}, gems, gear, scaling)

    assert Enum.sort(Enum.map(Coverage.compare(current, old).changes, & &1.key)) == ~w(32905 50042 8272)
  end

  test "replacing a grant or changing a conversion destination loses the old effect without disclosing raw values" do
    {pin, tree, gems, gear, scaling} = sample()
    old = baseline(pin)
    first = gear["passives"]["10561"]["granted_skill"]
    second = gear["passives"]["45602"]["granted_skill"]

    grants =
      gear
      |> put_in(["passives", "10561", "granted_skill"], second)
      |> put_in(["passives", "45602", "granted_skill"], first)

    id = gems["SkillGemEscapeShot"]["id"]
    path = [id, "effects", Access.at(0), "stat_sets", Access.at(0), "static", "stats"]

    changed =
      update_in(scaling, path, fn stats ->
        Enum.map(stats, fn
          %{"id" => "active_skill_base_physical_damage_%_to_convert_to_cold"} = stat ->
            %{stat | "id" => "active_skill_base_physical_damage_%_to_convert_to_fire"}

          stat ->
            stat
        end)
      end)

    current = Catalogue.scan(pin, tree, gems, grants, changed)
    report = Coverage.compare(current, old, details: true)

    for key <- ~w(10561 45602) do
      assert %{lost_effects: [%{category: :grant, subject: :active_skill}]} =
               Enum.find(report.regressions, &(&1.key == key))
    end

    assert %{lost_effects: [%{conversion: %{from: :physical, to: :cold, scope: :primary_hit}}]} =
             Enum.find(report.regressions, &(&1.key == "SkillGemEscapeShot"))

    row = Enum.find(report.records, &(&1.key == "SkillGemEscapeShot"))
    assert [%{conversion: conversion}] = Enum.filter(row.effects, &Map.has_key?(&1, :conversion))

    assert [%{subject: :starter, capabilities: [:recognize, :recommend]}] =
             Enum.filter(row.effects, &(&1.category == :socket))

    # Escape Shot can earn Glory from attacks. ProjectileSpeed and
    # ProjectileNumber do not let it trigger Toxic Pustule.
    assert [%{subject: :war_banner, operation: :supply}] =
             Enum.filter(row.effects, &(&1.category == :partnership))

    for other <- row.effects, other.category not in [:socket, :partnership], not Map.has_key?(other, :conversion) do
      assert other.category == :observation
      assert other.capabilities == [:recognize]
    end

    assert conversion == %{from: :physical, to: :fire, scope: :primary_hit}

    for lost <- report.regressions do
      refute JSON.encode!(lost) =~ "Metadata/"
    end
  end

  test "a provider cannot retain credit when its grant cannot be activated" do
    {pin, tree, gems, gear, scaling} = sample()
    path = [gear["passives"]["52006"]["granted_skill"], "effects", Access.at(0), "active_skill"]
    changed = update_in(scaling, path, &Map.delete(&1, "weapon_restrictions"))
    inventory = Catalogue.scan(pin, tree, gems, gear, changed)
    assert %{status: :drift, capabilities: []} = inventory.records[{:ascendancy, "52006"}]
    assert Enum.any?(Coverage.compare(inventory).drift, &(&1.key == "52006"))
  end
end
