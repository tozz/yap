defmodule Yap.Calculations.MechanicsEvidenceTest do
  use Yap.DataCase, async: true

  alias Yap.Calculations.Combat.Attack
  alias Yap.Calculations.Mechanics.{Catalogue, Checks, Knowledge, Values}
  alias Yap.Gems

  setup do
    pin = Enum.find(Catalogue.pins(), &(&1.version == "1.0.1"))
    {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
    %{pin: pin, gems: gems, scaling: Gems.Scaling.snapshot(pin.gems)}
  end

  defp compile(ctx, scaling) do
    pin = ctx.pin
    Knowledge.compile({pin.tree, pin.gems, pin.gear}, pin.patch, ctx.gems, %{}, [], scaling)
  end

  test "an upfront Mana charge cannot stand in for mixed or channelled payments" do
    for pin <- Catalogue.pins(), pin.version in ~w(1.0.0c 1.0.1) do
      {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
      scaling = Gems.Scaling.snapshot(pin.gems)
      ctx = %{totals: %{}, stats: %{}}

      for {key, extra} <- [
            {"SkillGemOilBarrage", "ManaPerMinute"},
            {"SkillGemWyvernFlameBreath", "RagePerMinute"},
            {"SkillGemWhirlingBlades", nil}
          ] do
        [main | _] = scaling[gems[key]["id"]]["effects"]
        costs = Values.costs(main, 20)
        row = %{rank: 20, main: main, links: [], name: key, checked: %{timer: nil, stats: %{}}}
        attack = Attack.configure(%{ctx: ctx, row: row, mechanic: :simple}, %{attack_ms: 1000}, :full)

        assert is_integer(costs["Mana"])

        if extra do
          assert is_integer(costs[extra])
          assert is_nil(attack.cost)
        else
          assert attack.cost == %{life: 0, mana: costs["Mana"]}
        end
      end
    end
  end

  test "mixed costs also withdraw verified per-rank payment evidence", ctx do
    for origin <- [
          ctx.gems["SkillGemEclipse"]["id"],
          ctx.gems["SkillGemWhirlingBlades"]["id"],
          ctx.gems["SkillGemDespair"]["id"],
          ctx.gems["SkillGemArc"]["id"],
          "Metadata/Items/Gem/SkillGemHolyflameLink",
          "Metadata/Items/Gems/SkillGemAscendancyBloodstalker"
        ] do
      data = ctx.scaling[origin]
      assert Knowledge.valid?(data)

      extra =
        update_in(
          data,
          ["effects", Access.at(0), "per_level", "2"],
          &Map.put(&1, "costs", Map.put(&1["costs"] || %{}, "Life", 5))
        )

      refute Knowledge.valid?(extra), origin
    end
  end

  test "malformed metadata only withdraws its own socket and cannot imply a critical hit", ctx do
    eclipse = ctx.gems["SkillGemEclipse"]["id"]
    undoing = ctx.gems["SupportGemDoedresUndoing"]["id"]
    hit = [undoing, "effects", Access.at(1)]

    for {field, bad} <- [
          {["active_skill", "types"], nil},
          {["active_skill", "types"], [123]},
          {["stat_sets", Access.at(0), "static", "crit_chance"], "bad"}
        ] do
      changed =
        ctx.scaling
        |> put_in([eclipse, "effects", Access.at(0), "active_skill", "description"], [])
        |> put_in(hit ++ field, bad)

      [main | parts] = changed[undoing]["effects"]
      refute Checks.curse_hit?(main, Map.new(parts, &{&1["id"], &1}), :boss, :critical)

      k = compile(ctx, changed)
      assert k.changed == [{:skill, "SkillGemEclipse"}, {:support, "SupportGemDoedresUndoing"}]
      assert Knowledge.effects(k, {:skill, "SkillGemArc"}) != []
    end
  end

  test "a renamed primary cannot borrow another spell's burst model in either direction", ctx do
    for {key, id} <- [
          {"SkillGemArc", "FireballPlayer"},
          {"SkillGemArc", "OtherPlayer"},
          {"SkillGemBonestorm", "ArcPlayer"}
        ] do
      path = [ctx.gems[key]["id"], "effects", Access.at(0)]

      changed =
        ctx.scaling
        |> put_in(path ++ ["id"], id)
        |> put_in(path ++ ["stat_sets", Access.at(0), "id"], id)

      k = compile(ctx, changed)
      assert {:skill, key} in k.changed
      assert Knowledge.effects(k, {:skill, key}) == []
      assert Enum.any?(Knowledge.effects(k, {:skill, "SkillGemFireball"}), &(&1.category == :payment))
    end
  end

  test "a rank cannot contradict a static reservation, even on a support or an unrelated socket", ctx do
    alias Yap.Calculations.Mechanics.SupportStats
    alias Yap.Gems.Scaling

    bargain = ctx.gems["SkillGemGrimBargain"]
    support = ctx.gems["SupportGemPayload"]
    first = ["effects", Access.at(0)]

    changed =
      ctx.scaling
      |> put_in([bargain["id"] | first] ++ ["per_level", "2", "reservations"], %{"spirit" => 190})
      |> put_in([support["id"] | first] ++ ["static", "reservations"], %{"spirit" => 120})

    assert :invalid == Scaling.reservation(get_in(changed, [bargain["id"] | first]))
    refute SupportStats.provider?("SupportGemPayload", support, changed[support["id"]]["effects"])
    assert compile(ctx, changed).changed == [{:skill, "SkillGemGrimBargain"}, {:support, "SupportGemPayload"}]

    for amount <- [-1, "10"] do
      assert :invalid == Scaling.reservation(%{"per_level" => %{"1" => %{"reservations" => %{"spirit" => amount}}}})
    end

    levels = for rank <- 1..3, into: %{}, do: {to_string(rank), %{"reservations" => %{"spirit" => rank}}}
    assert "variable" == Scaling.reservation(%{"per_level" => levels})
  end

  test "an Ascendancy recommendation requires the same verified grant as its effect", ctx do
    {:ok, tree} = Yap.Trees.fetch(ctx.pin.tree)
    {:ok, gear} = Yap.Gear.fetch(ctx.pin.gear)
    grant = fn key -> gear["passives"][key]["granted_skill"] end

    changed =
      ctx.scaling
      |> update_in([grant.("62743"), "effects"], &(&1 ++ [hd(&1)]))
      |> update_in([grant.("34567"), "effects"], &(&1 ++ [hd(&1)]))
      |> put_in([grant.("3605"), "effects", Access.at(0), "active_skill", "types"], nil)
      |> Map.put("wrong-origin", ctx.scaling[grant.("19530")])

    gear = put_in(gear, ["passives", "19530", "granted_skill"], "wrong-origin")
    catalogue = Catalogue.scan(ctx.pin, tree, ctx.gems, gear, changed)

    for key <- ~w(62743 34567 3605 19530) do
      record = catalogue.records[{:ascendancy, key}]
      assert record.status == :drift, key
      refute :recommend in record.capabilities
    end
  end

  test "a utility that changes socket kind is held for review", ctx do
    {:ok, tree} = Yap.Trees.fetch(ctx.pin.tree)
    {:ok, gear} = Yap.Gear.fetch(ctx.pin.gear)
    key = "SkillGemTimeOfNeed"
    previous = ctx.gems[key]["id"]
    support = ctx.gems["SupportGemMartialTempoTwo"]
    gems = Map.put(ctx.gems, key, %{support | "id" => previous})
    scaling = Map.put(ctx.scaling, previous, ctx.scaling[support["id"]])
    catalogue = Catalogue.scan(ctx.pin, tree, gems, gear, scaling)
    assert %{status: :drift, capabilities: uses} = catalogue.records[{:support, key}]
    refute :recommend in uses
    assert :recommend in catalogue.records[{:support, "SupportGemTwofold"}].capabilities
  end

  test "automatic support choices account for blocked ailments and mana on both exports" do
    alias Yap.Calculations.Mechanics.{Starters, SupportSets}

    for pin <- Catalogue.pins(), pin.version in ~w(1.0.0c 1.0.1) do
      {:ok, tree} = Yap.Trees.fetch(pin.tree)
      {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)

      ctx = %{draft: %{gem_revision: pin.gems}, tree: tree, gems: gems}

      at_tier = fn key, effects, tier ->
        row = %{"id" => key, "set" => "all", "supports" => []}
        assert {:ok, [picked]} = SupportSets.fit(ctx, [row], %{effects: effects, tier: tier})
        picked["supports"]
      end

      pick = &at_tier.(&1, &2, 5)

      for {skill, support} <- [
            {"SkillGemLunarAssault", "SupportGemDeepFreeze"},
            {"SkillGemFireTrap", "SupportGemEternalFlame"},
            {"SkillGemPerfectStrike", "SupportGemEternalFlame"},
            {"SkillGemWyvernFlameBreath", "SupportGemWildfire"}
          ] do
        picks = pick.(skill, %{no_elemental_ailments: 1})
        refute support in picks
        refute "SupportGemFieryDeath" in picks
      end

      for {key, effect, families} <- [
            {"SkillGemEssenceDrain", :no_mana, ["Zenith"]},
            {"SkillGemEssenceDrain", :no_damage_over_time, ["Swift Affliction", "Intense Agony"]},
            {"SkillGemPerfectStrike", :no_damage_over_time, ["Eternal Flame", "Searing Flame"]},
            {"SkillGemWyvernFlameBreath", :no_damage_over_time, ["Ignite", "Eternal Flame"]},
            {"SkillGemLunarAssault", :only_fire, ["Embitter", "Frost Nexus", "Biting Frost"]},
            {"SkillGemRake", :only_fire, ["Open Wound", "Gouge", "Deep Cuts"]},
            {"SkillGemViperStrike", :only_fire, ["Bursting Plague", "Corrosion"]},
            {"SkillGemRake", :no_damage_over_time, ["Open Wound", "Deep Cuts"]},
            {"SkillGemLightningArrow", :only_fire, ["Volt"]},
            {"SkillGemFallingThunder", :only_fire, ["Volt"]},
            {"SkillGemIceShot", :only_fire, ["Frozen Spite", "Cold Attunement", "Ice Bite"]},
            {"SkillGemTempestFlurry", :only_fire, ["Shock", "Shock Conduction", "Lightning Attunement"]},
            {"SkillGemTempestFlurry", :no_elemental_ailments, ["Shock", "Shock Conduction"]}
          ] do
        picks = pick.(key, %{effect => 1})
        assert picks != []

        for support <- picks do
          assert Enum.all?(gems[support]["families"], &(&1 not in families)), inspect({key, effect, support})
        end
      end

      refute Starters.unsuitable?(gems["SupportGemGouge"], %{only_fire: 1, fire_bleed: 1})
      refute Starters.unsuitable?(gems["SupportGemConduction"], %{only_fire: 1, three_dragons: 1})
      assert Starters.unsuitable?(gems["SupportGemCoursingCurrent"], %{no_elemental_ailments: 1})
      assert "SupportGemDeepFreeze" in at_tier.("SkillGemLunarAssault", %{}, 2)
      assert "SupportGemEternalFlame" in at_tier.("SkillGemPerfectStrike", %{}, 2)
      assert "SupportGemIgnition" in at_tier.("SkillGemWyvernFlameBreath", %{}, 1)
      refute Starters.unsuitable?(gems["SupportGemWildfire"], %{})
      assert "SupportGemInspiration" in at_tier.("SkillGemSpark", %{no_mana: 1}, 1)
      knowledge = Catalogue.load(pin).knowledge
      effects = Knowledge.effects(knowledge, {:support, "SupportGemInspiration"})
      assert Enum.any?(effects, &(&1.subject == :automatic_link and :recommend in &1.capabilities))
    end
  end

  test "a spell's interaction retains the independently verified damage type", ctx do
    alias Yap.Calculations.Mechanics.Index
    graph = ctx |> compile(ctx.scaling) |> Knowledge.interactions() |> Index.new()

    for {id, type} <- [
          {"SkillGemVolcano", :fire},
          {"SkillGemContagion", :chaos},
          {"SkillGemEssenceDrain", :chaos},
          {"SkillGemFrostbolt", :cold},
          {"SkillGemIceNova", :cold}
        ] do
      effect = graph.facts[{:skill, id}]
      assert effect.damage == %{types: [type], scope: :spell}
      assert :manual_cast in effect.conditions
    end
  end

  test "the grant and its combat check are separate and follow the same rank as the simulator" do
    alias Yap.Calculations.Chains
    alias Yap.Calculations.Chains.Mirage
    alias Yap.Calculations.Mechanics.Facts

    for pin <- Catalogue.pins(), pin.version in ~w(1.0.0c 1.0.1) do
      knowledge = Catalogue.load(pin).knowledge
      scaling = Gems.Scaling.snapshot(pin.gems)

      for {source, origin} <- [
            {{:ascendancy, "34817"}, Chains.provider(:decay)},
            {{:ascendancy, "5817"}, Mirage.provider()},
            {{:unique, "unique:470"}, Chains.provider(:vortex)}
          ] do
        assert Enum.any?(Knowledge.effects(knowledge, source), &(&1.category == :grant and &1.origin == origin))
        internal = Knowledge.effects(knowledge, {:internal, origin})
        assert :combat in Knowledge.capabilities(internal)
        refute :recommend in Knowledge.capabilities(internal)
        assert Enum.all?(internal, &(:active_provider in &1.conditions))
      end

      for rank <- [1, 19, 20] do
        get = fn source, subject ->
          assert %Facts{} = Enum.find(Knowledge.effects(knowledge, source, rank), &(&1.subject == subject))
        end

        decay = Chains.evidence(:decay, scaling, rank)
        vortex = Chains.evidence(:vortex, scaling, rank)
        assert get.({:ascendancy, "34817"}, :decay).modifies.decay_per_hit == decay.per_hit
        wrath = get.({:ascendancy, "34817"}, :dreamers_wrath)
        assert wrath.effect == decay.action["id"]
        assert wrath.consumes == [:decay] and wrath.timing.cast_ms == decay.cast_ms
        assert :living_target in wrath.conditions
        copy = get.({:unique, "unique:470"}, :projectile_copy)
        assert copy.modifies.max_copies == vortex.copies
        assert copy.modifies.damage_percent == vortex.modifier
        refute Map.has_key?(copy.modifies, :attack_damage_percent)
        assert copy.timing.interval_ms == 500
        assert copy.costs.mana == Values.single_cost(vortex.effect, rank)
        assert get.({:ascendancy, "5817"}, :mirage).timing.cooldown_ms == 10_000
      end

      for key <- ["unique:443", "unique:336"] do
        {:ok, gear} = Yap.Gear.fetch(pin.gear)
        {:ok, item} = Yap.Calculations.Equipment.describe(gear, key)

        for origin <- item.grants do
          assert Enum.any?(
                   Knowledge.effects(knowledge, {:unique, key}),
                   &(&1.category == :grant and &1.origin == origin)
                 )

          assert Knowledge.capabilities(Knowledge.effects(knowledge, {:internal, origin})) == [:recognize]
        end
      end
    end
  end

  test "renamed, misbound and missing rank evidence cannot keep a chain recommendation", ctx do
    alias Yap.Calculations.Chains
    alias Yap.Calculations.Chains.Mirage
    {:ok, tree} = Yap.Trees.fetch(ctx.pin.tree)
    {:ok, gear} = Yap.Gear.fetch(ctx.pin.gear)

    bad =
      ctx.scaling
      |> put_in([Chains.provider(:vortex), "effects", Access.at(0), "id"], "Unrelated")
      |> put_in([Mirage.provider(), "effects", Access.at(2), "static", "cooldown"], 500)
      |> update_in([Chains.provider(:decay), "effects", Access.at(0), "stat_sets"], fn sets ->
        Enum.map(sets, &update_in(&1["per_level"], fn levels -> Map.delete(levels, "2") end))
      end)

    catalogue = Catalogue.scan(ctx.pin, tree, ctx.gems, gear, bad)

    for id <- [{:ascendancy, "34817"}, {:ascendancy, "5817"}, {:unique, "unique:470"}] do
      assert catalogue.records[id].status == :drift, inspect(id)
      refute :combat in catalogue.records[id].capabilities
    end

    replaced = put_in(gear, ["passives", "34817", "granted_skill"], Mirage.provider())
    catalogue = Catalogue.scan(ctx.pin, tree, ctx.gems, replaced, ctx.scaling)
    assert catalogue.records[{:ascendancy, "34817"}].status == :drift
  end

  test "a chain needs the exact payment, recharge and trigger at the active rank", ctx do
    alias Yap.Calculations.Chains
    alias Yap.Calculations.Chains.Mirage

    vortex = [Chains.provider(:vortex), "effects", Access.at(0), "per_level"]
    action = [Chains.provider(:decay), "effects", Access.at(1), "per_level"]
    spawn = [Mirage.provider(), "effects", Access.at(2)]

    for {kind, path, value} <- [
          {:vortex, vortex ++ ["2", "cooldown"], 500},
          {:vortex, vortex ++ ["2", "stored_uses"], 3},
          {:vortex, vortex ++ ["2", "costs", "Life"], 5},
          {:vortex, vortex ++ ["2"], %{}},
          {:decay, action ++ ["2", "costs"], "invalid"},
          {:decay, action ++ ["2", "costs"], %{"Life" => 1}}
        ] do
      changed = put_in(ctx.scaling, path, value)
      assert Chains.evidence(kind, changed, 1)
      refute Chains.evidence(kind, changed, 2), inspect(path)
    end

    missing = update_in(ctx.scaling, action, &Map.delete(&1, "2"))
    refute Chains.evidence(:decay, missing, 2)

    for {path, value} <- [
          {spawn ++ ["per_level", "2", "cooldown"], 500},
          {spawn ++ ["per_level", "2", "stored_uses"], 2},
          {[Mirage.provider(), "effects", Access.at(1), "is_support"], false}
        ] do
      refute Mirage.evidence(put_in(ctx.scaling, path, value), 2)
    end

    no_trigger =
      update_in(
        ctx.scaling,
        spawn ++ ["stat_sets", Access.at(0), "static", "stats"],
        &Enum.reject(&1, fn stat -> stat["id"] == "triggered_by_lingering_mirage" end)
      )

    refute Mirage.evidence(no_trigger, 2)
  end

  test "linked attack ranks use their own exported multiplier and socket" do
    for pin <- Catalogue.pins(), pin.version in ~w(1.0.0c 1.0.1) do
      knowledge = Catalogue.load(pin).knowledge

      for {key, amount} <- [{"SkillGemLightningArrow", 262}, {"SkillGemIceShot", 367}] do
        hit = Enum.find(Knowledge.effects(knowledge, {:skill, key}, 21), &(&1.subject == :weapon_hit))
        assert hit.modifies.attack_damage_percent == amount
        assert Checks.socket_primary?(hit.origin, hit.effect)
        refute Checks.socket_primary?("SkillGemSpark", hit.effect)
      end

      refute Checks.socket_primary?("SkillGemLightningArrow", "IceShotPlayer")
      refute Checks.socket_primary?("SkillGemIceShot", "UnrelatedPlayer")
    end
  end

  test "a fixed cooldown cannot hide a rank override, extra charges or an added delay", ctx do
    alias Yap.Calculations.Mechanics.Encounters

    shroud = ctx.gems["SkillGemShroud"]["id"]
    [dash | _] = ctx.scaling[shroud]["effects"]
    assert Checks.verified?("SkillGemShroud", [dash])
    refute Checks.verified?("SkillGemShroud", [put_in(dash, ["per_level", "15", "cooldown"], 500)])

    for {id, check} <- [
          {"IntoTheShadowsPlayer", &Encounters.shadows?/1},
          {"BloodstalkerPlayer", &Encounters.bloodstalker?/1}
        ] do
      {_, origin, _} = Enum.find(Map.values(Checks.encounter_grants()), &(elem(&1, 2) == id))
      [effect | _] = ctx.scaling[origin]["effects"]
      assert check.(effect)
      refute check.(put_in(effect, ["per_level", "2", "cooldown"], 500))
      refute check.(put_in(effect, ["per_level", "2", "stored_uses"], 2))
    end

    [illusion | parts] = ctx.scaling["Metadata/Items/Gem/SkillGemShadowIllusion"]["effects"]
    explosion = Enum.find(parts, &(&1["id"] == "ExplodeShadowIllusionPlayer"))
    assert Checks.illusion?(illusion, explosion)
    refute Checks.illusion?(illusion, put_in(explosion, ["per_level", "3", "cooldown"], 300))
  end

  test "invalid or ambiguous rank tables never replace a verified rank", ctx do
    origin = ctx.gems["SkillGemArc"]["id"]
    data = ctx.scaling[origin]
    first = ["effects", Access.at(0)]
    sets = first ++ ["stat_sets"]

    for invalid <- [
          put_in(data, first ++ ["per_level", "01"], %{"costs" => %{"Mana" => 1}}),
          put_in(data, first ++ ["per_level", "+1"], %{}),
          update_in(data, sets, fn [a | _] = rest -> [a | rest] end),
          put_in(data, sets ++ [Access.at(0), "per_level", "2", "stats"], false)
        ] do
      refute Values.valid?(invalid)
      checked = compile(ctx, Map.put(ctx.scaling, origin, invalid))
      assert {:skill, "SkillGemArc"} in checked.changed
      assert Knowledge.effects(checked, {:skill, "SkillGemArc"}) == []
    end
  end

  test "an active socket or grant cannot become a support and keep its active role", ctx do
    key = "SkillGemLightningArrow"
    id = ctx.gems[key]["id"]
    changed = put_in(ctx.scaling, [id, "effects", Access.at(0), "is_support"], true)
    knowledge = compile(ctx, changed)
    assert {:skill, key} in knowledge.changed
    refute Checks.socket?(ctx.gems[key], changed[id]["effects"])

    {_, origin, _} = Checks.passive_grants()["52006"]
    data = ctx.scaling[origin]
    assert Knowledge.grant(origin, data)

    for broken <- [
          put_in(data, ["effects", Access.at(0), "is_support"], true),
          put_in(data, ["effects", Access.at(0), "active_skill", "types"], [7]),
          put_in(data, ["effects", Access.at(0), "per_level", "01"], %{})
        ] do
      refute Knowledge.grant(origin, broken)
    end
  end
end
