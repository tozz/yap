defmodule Yap.Calculations.MechanicsIndexTest do
  use Yap.DataCase, async: true

  alias Yap.Calculations.Mechanics.{Facts, Index}
  alias Yap.Explore.CharacterPlan.Draft
  alias Yap.{Gems, Trees}
  import Yap.UsersFixtures

  defp context(class, branch, version \\ "1.0.1") do
    scope = user_scope_fixture()
    tree = Enum.find(Trees.versions(), &(&1.version == version))
    {:ok, d} = Draft.open(scope, class, tree.revision)
    {:ok, ctx} = Draft.load(scope, %{d | ascendancy: branch})
    ctx
  end

  defp paths(index, goal, opts \\ []) do
    for steps <- Index.paths(index, goal, opts), do: Enum.map(steps, & &1.name)
  end

  test "a support bridges a staged player hit and a proxy with no recipe or suggested links" do
    for version <- ~w(1.0.0c 1.0.1) do
      ctx = context("Warrior", "Warrior1", version)
      host = "SkillGemSuperchargedSlam"
      bridge = "SupportGemJaggedGroundTwo"
      totem = "SkillGemShockwaveTotem"
      gems = Map.take(ctx.gems, [host, bridge, totem])
      refute bridge in gems[host]["recommended"]
      refute host in Facts.gem_keys()
      refute bridge in Facts.gem_keys()
      scaling = Gems.Scaling.fetch(ctx.draft.gem_revision, Enum.map(gems, fn {_, gem} -> gem["id"] end))

      read = fn picker, data ->
        Index.compile(nil, ctx.gear["patch"], picker, %{}, [], data)
      end

      index = read.(gems, scaling)
      assert [[a, b, c]] = Index.paths(index, :ground_eruption)
      assert [{:skill, host}, {:support, bridge}, {:skill, totem}] == Enum.map([a, b, c], & &1.source)
      assert a.produces == [:self_slam, :aftershock]
      assert b.triggers == [:aftershock]
      assert c.owner == :totem and c.triggers == [:totem_slam]
      for step <- [a, b, c], do: assert(Index.paths(index, :ground_eruption, excluded: [step.source]) == [])
      assert Index.paths(index, :ground_eruption, blocked: [:aftershock]) == []
      assert Index.paths(index, :ground_eruption, blocked: [:jagged_ground]) == []

      # Use the same evidence under new public keys. This isolates the
      # reader from the patch gate, which holds newly shipped identities.
      {picker, inputs} =
        for {old, new} <- [{host, "SkillGemTest"}, {bridge, "SupportGemTest"}], reduce: {gems, scaling} do
          {picker, inputs} ->
            {gem, picker} = Map.pop!(picker, old)
            id = "Metadata/Items/Gems/" <> new
            {Map.put(picker, new, Map.put(gem, "id", id)), Map.put(inputs, id, inputs[gem["id"]])}
        end

      assert [[%{source: {:skill, "SkillGemTest"}}, %{source: {:support, "SupportGemTest"}}, _]] =
               Index.paths(read.(picker, inputs), :ground_eruption)

      cutoff =
        update_in(
          scaling,
          [gems[host]["id"], "effects", Access.at(0), "stat_sets", Access.at(0), "static", "stat_text"],
          fn lines ->
            Map.new(lines, fn {key, value} -> {key, String.replace(value, "ends 1 second", "ends 9 seconds")} end)
          end
        )

      for changed <- [
            cutoff,
            put_in(scaling, [gems[host]["id"], "effects", Access.at(0), "stat_sets", Access.at(1), "label"], ["Impact"]),
            put_in(scaling, [gems[host]["id"], "effects", Access.at(0), "active_skill", "is_manually_casted"], false),
            put_in(scaling, [gems[bridge]["id"], "effects", Access.at(0), "support_gem", "excluded_types"], []),
            put_in(scaling, [gems[totem]["id"], "effects", Access.at(1), "active_skill", "is_manually_casted"], true)
          ] do
        assert Index.paths(read.(gems, changed), :ground_eruption) == []
      end
    end
  end

  test "discover from the two individual records alone with no recipes or pairing hints" do
    for version <- ~w(1.0.0c 1.0.1) do
      ctx = context("Druid", "Druid2", version)
      gems = Map.take(ctx.gems, ~w(SkillGemWolfPounce SkillGemWolfCrossSlash))
      ids = Enum.map(gems, fn {_, gem} -> gem["id"] end)
      scaling = Gems.Scaling.fetch(ctx.draft.gem_revision, ids)

      read = fn data ->
        gems
        |> Map.keys()
        |> Enum.map(&Facts.gem(&1, gems, data))
        |> Enum.reject(&is_nil/1)
        |> Index.new()
      end

      index = read.(scaling)
      assert [[pounce, slash]] = Index.connections(index, :skill)
      assert pounce.name == "Pounce"
      assert slash.name == "Cross Slash"
      assert :predators_mark in slash.consumes
      assert :both_gouges_hit in slash.conditions
      assert paths(index, :mark_activation) == [["Pounce", "Cross Slash"]]

      # Remove only Predator's Mark, keeping the primary attack and its tooltip.
      id = gems["SkillGemWolfPounce"]["id"]
      edited = update_in(scaling, [id, "effects"], &Enum.take(&1, 1))
      assert paths(read.(edited), :mark_activation) == []
      assert paths(read.(Map.delete(scaling, gems["SkillGemWolfCrossSlash"]["id"])), :mark_activation) == []
    end
  end

  test "the pinned class, patch and providers determine available routes" do
    ctx = context("Shadow", "Shadow1")
    index = Index.load(ctx)
    assert index.revision == {ctx.tree.revision, ctx.draft.gem_revision, ctx.draft.gear_revision}
    assert index.changed == []
    assert paths(index, :eclipse) == [["Dark Fortune", "Eclipse"]]
    assert ["Grim Bargain", "Eclipse"] in paths(index, :eclipse, available: [:critical_hit])

    assert paths(index, :eclipse, excluded: [ascendancy: "63282"], blocked: [:critical_hit], available: [:critical_hit]) ==
             []

    assert paths(index, :linked_fire) == []
    assert ["Pin", "Marked for Death"] in paths(index, :critical_weakness, available: [:physical_hit])
    assert paths(index, :critical_weakness, excluded: [support: "SupportGemPin"]) == [["Bone Cage", "Marked for Death"]]
    assert paths(index, :extra_eruption) == [["Volcano", "Rolling Magma"]]
    assert length(paths(index, :empowered_twister)) == 2

    older = context("Shadow", "Shadow1", "1.0.0c")
    assert Index.load(put_in(ctx.draft.gem_revision, older.draft.gem_revision)).facts == %{}
    assert Index.load(%{ctx | tree: older.tree}).facts == %{}
    assert Index.load(put_in(ctx.draft.revision, older.draft.revision)).facts == %{}
    assert Index.load(%{ctx | gear: older.gear}).facts == %{}
  end

  test "a conditional trigger remains conditional and belongs to the right actor" do
    index = Index.load(context("Duelist", "Duelist2"))
    assert [[%{owner: :squire}, %{owner: :linked_ally} = link]] = Index.paths(index, :linked_fire)
    assert :maintain_link in link.conditions
    assert [[%{owner: :squire}, %{owner: :squire, source: {:passive, _}}]] = Index.paths(index, :companion_strength)
    assert paths(index, :linked_fire, excluded: [link.source]) == []
    refute ["Pin"] in paths(index, :pin_buildup, available: [:ally_attack])
    ritual = Index.load(context("Huntress", "Huntress3"))
    assert [[swarm, illusion]] = Index.paths(ritual, :illusion)
    assert :ritual_unlock in swarm.conditions and :self_hit_qualifies in illusion.conditions
    assert paths(ritual, :linked_fire) == []
    assert paths(ritual, :illusion, excluded: [illusion.source]) == []
  end

  test "blockers apply in both directions and kills never start a boss rotation" do
    index = Index.load(context("Witch", "Witch2"))
    assert paths(index, :spread, scenario: :boss) == []
    assert paths(index, :spread, scenario: :packs) == [["Essence Drain", "Contagion"]]
    assert length(paths(index, :doom_blast, scenario: :packs)) == 10
    assert length(paths(index, :doom_blast, scenario: :boss)) == 5

    hits = Index.paths(index, :spell_leech, scenario: :boss)
    refute Enum.any?(hits, fn steps -> Enum.any?(steps, &(:kill in &1.conditions)) end)
    triggered = Enum.filter(hits, fn steps -> Enum.any?(steps, &(:self_cast_curse in &1.produces)) end)
    assert length(triggered) == 10

    assert Enum.all?(triggered, fn path ->
             Enum.any?(path, &(:toad_lands in &1.conditions or :curse_removed in &1.conditions))
           end)

    assert ["Sanguimancy", "Spark", "Vitality Siphon"] in paths(index, :spell_leech, scenario: :boss)
    assert paths(index, :mana_pickup) == []
    assert paths(index, :mana_pickup, available: [:elemental_ailment]) == [["Mana Remnants"]]

    for goals <- [[:all_damage_poison, :mana_pickup], [:mana_pickup, :all_damage_poison]] do
      assert paths(index, goals, available: [:poison_eligible, :elemental_ailment]) == []
    end

    assert paths(index, :all_damage_poison, available: [:poison_eligible]) == [["Plaguefinger"]]
    assert paths(index, [:all_damage_poison, :fire_only], available: [:poison_eligible]) == []
    assert paths(index, [:fire_only, :all_damage_poison], available: [:poison_eligible]) == []
  end

  test "cycles, mutually exclusive prerequisites and double-spending an activation are rejected" do
    first = %Facts{source: {:skill, "A"}, name: "A", effect: "first", produces: [:a], requires: [:b]}
    second = %Facts{source: {:skill, "B"}, name: "B", effect: "second", produces: [:b], requires: [:a]}
    assert paths(Index.new([first, second]), :a) == []
    one = %{first | requires: [], consumes: [:charge]}
    two = %{second | requires: [], consumes: [:charge]}
    assert paths(Index.new([one, two]), [:a, :b], available: [:charge]) == []
    assert paths(Index.new([%{one | consumes: [:charge, :charge]}]), :a, available: [:charge]) == []
    assert paths(Index.new([%{one | produces: [:a, :b]}]), :a, available: [:charge], blocked: [:b]) == []
    assert paths(Index.new([%{first | requires: []}, second]), [:a, :b]) == [["A", "B"]]
    stops = %{first | requires: [], prevents: [:b]}
    assert paths(Index.new([stops, second]), :b) == []
    assert paths(Index.new([%{one | prevents: [:a]}]), :a, available: [:charge]) == []
    assert Index.extensions(Index.new([%{second | prevents: [:a]}]), [%{first | requires: []}]) == []
  end

  test "a damaging manual spell can feed Align Fate independently of an optional combo" do
    oracle = Index.load(context("Druid", "Druid1"))
    paths = paths(oracle, :aligned_spell)
    assert ["Spark", "Fateful Vision"] in paths
    assert ["Ice Nova", "Fateful Vision"] in paths
    refute Enum.any?(paths, fn path -> Enum.any?(path, &(&1 in ["Volcano", "Despair", "Eclipse", "Doom Blast"])) end)
    assert ["Spark", "Archmage"] in paths(oracle, :extra_lightning)
    assert paths(oracle, :apocalypse) == []
    shaman = Index.load(context("Druid", "Druid2"))
    assert ["Lunar Assault", "Turning of the Seasons", "Bringer of the Apocalypse"] in paths(shaman, :apocalypse)
    assert paths(shaman, :apocalypse, excluded: [ascendancy: "62523"]) == []
    assert paths(shaman, :apocalypse, blocked: [:elemental_hit]) == []
    assert paths(shaman, :aligned_spell) == []
  end

  test "hit eligibility, extra stacks and the damage contribution are distinct" do
    index = Index.load(context("Shadow", "Shadow1"))
    assert ["Viper Strike", "Plaguefinger"] in paths(index, :all_damage_poison)
    assert ["Viper Strike", "Herald of Plague"] in paths(index, :poison_spread)
    assert paths(index, :poison_spread, scenario: :boss) == []
    assert Enum.any?(paths(index, :ordinary_poison_stacks), &("Viper Strike" in &1))
    assert paths(index, [:single_poison, :ordinary_poison_stacks]) == []
    assert paths(index, [:ordinary_poison_stacks, :single_poison]) == []
    assert paths(index, [:fire_only, :poison_hit]) == []
    assert paths(index, [:all_damage_poison, :elemental_ailment], available: [:elemental_ailment]) == []
  end

  test "a source of Glory and a source of Stealth each accept only their own supports" do
    index = Index.load(context("Shadow", "Shadow1"))
    [shroud] = Index.sources(index, :grants_stealth)
    recipients = Index.sources(index, :can_gain_glory)
    assert Enum.sort(Enum.map(recipients, & &1.name)) == ["Eclipse", "Sandblast", "Shock and Awe"]

    names = fn steps, scenario ->
      for %{source: {:support, id}} <- Index.extensions(index, steps, scenario: scenario), do: id
    end

    assert names.([shroud], :boss) == ["SupportGemConceal"]

    for recipient <- recipients do
      assert names.([recipient], :boss) == []
      assert names.([recipient], :packs) == ["SupportGemGloriousCarnage"]
    end

    assert paths(index, :glory_on_kill, scenario: :boss) == []
  end

  test "the existing Discover permissions and item restrictions participate in the same graph" do
    ctx = context("Huntress", "Huntress2")
    index = Index.load(ctx)
    assert index.changed == []
    assert Enum.any?(Index.sources(index, :two_companions), &match?(%{source: {:passive, _}}, &1))

    assert Enum.any?(Index.paths(index, :unique_beast), fn path ->
             Enum.map(path, &elem(&1.source, 0)) == [:skill, :ascendancy]
           end)

    assert length(Index.sources(index, :ordinary_poison_stacks)) >= 4
    assert paths(index, :necrotic_cloud) |> length() == 2
    assert paths(index, :distinct_companions, excluded: [unique: "unique:443"]) == []
    assert paths(index, :distinct_companions) == [["Sylvan's Effigy"]]
    shadow = Index.load(context("Shadow", "Shadow1"))

    for {source, event, inputs} <- [
          {"unique:307", :critical_weakness, [:physical_hit]},
          {"unique:300", :extra_lightning, [:non_channelled_spell]},
          {"unique:255", :poison_spread, []},
          {"unique:9", :wolf_companion, []}
        ] do
      refute paths(shadow, event, available: inputs) == []
      blocked = Index.prevented(shadow, unique: source)
      assert paths(shadow, event, available: inputs, blocked: blocked) == []
    end
  end

  test "resolute technique doubles accuracy and prevents critical payoffs, and a gated spell needs setup" do
    index = Index.load(context("Witch", "Witch2"))
    assert paths(index, :doubled_accuracy) == [["Resolute Technique"]]
    assert paths(index, :cannot_evade) == []
    assert paths(index, [:spell_critical_base, :doubled_accuracy]) == []
    assert paths(index, [:doubled_accuracy, :spell_critical_base]) == []
    leech = paths(index, :spell_leech, scenario: :boss)

    for name <- ["Hexblast", "Lightning Warp", "Living Bomb"] do
      refute ["Sanguimancy", name, "Vitality Siphon"] in leech
    end
  end

  test "item and passive restrictions suppress the same incompatible outcomes" do
    index = Index.load(context("Druid", "Druid2"))

    for source <- [passive: "18684", unique: "unique:255"], target <- [:necrotic_cloud, :necrotic_hit] do
      refute paths(index, target) == []
      assert paths(index, target, blocked: Index.prevented(index, [source])) == []
      assert paths(index, [:fire_only, target]) == []
      assert paths(index, [target, :fire_only]) == []
    end

    for {source, target} <- [
          {{:unique, "unique:336"}, :extra_lightning},
          {{:unique, "unique:9"}, :poison_spread},
          {{:unique, "unique:171"}, :apocalypse},
          {{:passive, "59451"}, :necrotic_cloud}
        ] do
      assert paths(index, target, blocked: Index.prevented(index, [source])) == []
    end
  end

  test "support and grant data agree with the socket and the private part" do
    ctx = context("Huntress", "Huntress2")
    index = Index.load(ctx)

    for result <- [:defensive_minion, :aggressive_minion] do
      assert length(Index.paths(index, result)) == 2

      for [host, support] <- Index.paths(index, result) do
        skills = [%{"id" => elem(host.source, 1), "set" => "1", "supports" => [elem(support.source, 1)]}]
        assert Yap.Builds.Skills.valid?(ctx.tree, ctx.gems, %{"allocated" => %{}, "skills" => skills})
      end
    end

    for {key, part} <- [{"SkillGemWolfPounce", 2}, {"SkillGemWolfCrossSlash", 0}, {"SkillGemWhirlingBlades", 0}] do
      id = ctx.gems[key]["id"]
      scaling = Gems.Scaling.fetch(ctx.draft.gem_revision, [id])
      assert Facts.gem(key, ctx.gems, scaling)
      refute Facts.gem(key, ctx.gems, put_in(scaling, [id, "effects", Access.at(part), "active_skill", "types"], []))
    end

    for key <- ~w(SupportGemDoedresUndoing SupportGemPin) do
      id = ctx.gems[key]["id"]
      scaling = Gems.Scaling.fetch(ctx.draft.gem_revision, [id])
      assert Facts.gem(key, ctx.gems, scaling)
      refute Facts.gem(key, put_in(ctx.gems, [key, "allowed"], ["Spell"]), scaling)
    end
  end

  test "a boss cannot produce critical-or-kill events with critical hits disabled" do
    index = Index.load(context("Witch", "Witch2"))
    opts = [available: [:elemental_ailment], blocked: [:critical_hit]]
    assert paths(index, :mana_pickup, opts ++ [scenario: :packs]) != []
    assert paths(index, :mana_pickup, opts ++ [scenario: :boss]) == []

    for goals <- [[:mana_pickup, :doubled_accuracy], [:doubled_accuracy, :mana_pickup]] do
      assert paths(index, goals, scenario: :boss, available: [:elemental_ailment]) == []
    end
  end

  test "an extension cannot regain an already spent charge" do
    a = %Facts{source: {:skill, "A"}, name: "A", effect: "one", produces: [:a], consumes: [:charge]}
    b = %{a | source: {:skill, "B"}, produces: [:b], requires: [:charge, :a], consumes: []}
    index = Index.new([a, b])
    assert Index.extensions(index, [a], available: [:charge]) == []
    assert Index.extensions(index, [%{a | consumes: []}], available: [:charge]) == [b]
  end

  test "cooldown and channel restrictions are specific to the payoff" do
    index = Index.load(context("Witch", "Witch2"))
    oracle = Index.load(context("Druid", "Druid1"))

    for name <- ["Volcano", "Frost Bomb", "Bonestorm", "Flameblast", "Frost Wall"] do
      assert Enum.any?(paths(index, :spell_leech, scenario: :boss), &(name in &1)), name
      refute Enum.any?(paths(oracle, :aligned_spell), &(name in &1)), name
    end

    assert ["Frost Bomb", "Archmage"] in paths(index, :extra_lightning)
    refute ["Volcano", "Archmage"] in paths(index, :extra_lightning)
  end

  test "a conditional effect and a direct hit can come from the same socket" do
    ctx = context("Witch", "Witch2")

    for key <- ["SkillGemIceNova", "SkillGemFrostbolt"] do
      id = ctx.gems[key]["id"]
      scaling = Gems.Scaling.fetch(ctx.draft.gem_revision, [id])
      cast = Facts.spell(key, ctx.gems[key], scaling)
      interaction = Facts.gem(key, ctx.gems, scaling)
      [event | _] = interaction.produces

      for facts <- [[cast, interaction], [interaction, cast]], goals <- [[event, :spell_hit], [:spell_hit, event]] do
        assert paths(Index.new(facts), goals, available: interaction.requires) == [[interaction.name]]
      end
    end
  end

  test "an independent cast must retain a working damage source under the entire path's restrictions" do
    for v <- ~w(1.0.0c 1.0.1) do
      witch = Index.load(context("Witch", "Witch2", v))
      oracle = Index.load(context("Druid", "Druid1", v))

      for {index, payoff, name, source, effect} <- [
            {witch, :spell_leech, "Spark", {:unique, "unique:498"}, :no_elemental_damage},
            {oracle, :aligned_spell, "Spark", {:unique, "unique:498"}, :no_elemental_damage},
            {oracle, :aligned_spell, "Contagion", {:passive, "59451"}, :no_damage_over_time},
            {oracle, :aligned_spell, "Contagion", {:passive, "18684"}, :fire_only}
          ] do
        assert Enum.any?(paths(index, payoff), &(name in &1))
        refute Enum.any?(paths(index, payoff, blocked: Index.prevented(index, [source])), &(name in &1))

        for goals <- [[payoff, effect], [effect, payoff]] do
          found = paths(index, goals)
          assert found != []
          refute Enum.any?(found, &(name in &1))
        end
      end

      # A hit survives even if its secondary damage over time does not.
      blocked = Index.prevented(witch, passive: "59451")
      assert ["Sanguimancy", "Essence Drain", "Vitality Siphon"] in paths(witch, :spell_leech, blocked: blocked)
      # Original Sin converts elemental damage to chaos. It still hits.
      converted = Index.prevented(witch, unique: "unique:171")
      assert ["Sanguimancy", "Spark", "Vitality Siphon"] in paths(witch, :spell_leech, blocked: converted)
    end
  end

  test "a physical spell can build Pin, and a spell need not Pin to keep dealing damage" do
    for v <- ~w(1.0.0c 1.0.1) do
      index = Index.load(context("Shadow", "Shadow1", v))
      marks = paths(index, :critical_weakness)
      assert ["Entangle", "Pin", "Marked for Death"] in marks
      assert ["Bonestorm", "Pin", "Marked for Death"] in marks
      assert ["Bone Cage", "Marked for Death"] in marks
      refute Enum.any?(marks, &("Spark" in &1))
      fire = Index.prevented(index, passive: "18684")
      assert paths(index, :critical_weakness, blocked: fire) == [["Bone Cage", "Marked for Death"]]
      assert ["Bonestorm"] in paths(index, :spell_hit, blocked: fire)
      assert ["Bone Cage"] in paths(index, :spell_hit, blocked: [:pin_buildup])
      assert paths(index, :critical_weakness, blocked: [:pin_buildup]) == []
    end
  end

  test "a manual spell needs a damage source after all bans and conversions, independent of order" do
    for v <- ~w(1.0.0c 1.0.1) do
      index = Index.load(context("Shadow", "Shadow1", v))
      fire = {:passive, "18684"}
      staff = {:unique, "unique:498"}
      ring = {:unique, "unique:171"}
      blackflame = {:passive, "42680"}

      for banned <- [[fire, staff], [staff, fire]] do
        blocked = Index.prevented(index, banned)
        assert paths(index, :critical_weakness, blocked: blocked) == []
        assert paths(index, :spell_hit, blocked: blocked) == []
      end

      refute ["Fireball"] in paths(index, :spell_hit, blocked: Index.prevented(index, [blackflame, fire]))
      assert ["Spark"] in paths(index, :spell_hit, blocked: Index.prevented(index, [ring, staff]))
      assert ["Fireball"] in paths(index, :spell_hit, blocked: Index.prevented(index, [blackflame, staff]))

      for goals <- [
            [:no_elemental_damage, :spell_hit, :elemental_to_chaos],
            [:spell_hit, :elemental_to_chaos, :no_elemental_damage]
          ] do
        assert Enum.any?(paths(index, goals), &("Spark" in &1))
      end

      for goals <- [
            [:fire_only, :spell_hit, :chaos_spell_conversion],
            [:chaos_spell_conversion, :fire_only, :spell_hit]
          ] do
        refute Enum.any?(paths(index, goals), &("Fireball" in &1))
      end

      cage = index.facts[{:skill, "SkillGemBoneCage"}]
      assert Enum.any?(Index.extensions(index, [cage]), &(:critical_weakness in &1.produces))
      assert Index.extensions(index, [cage], blocked: Index.prevented(index, [fire, staff])) == []
    end
  end

  test "manual spell evidence needs actual damage values on the primary part" do
    alias Yap.Calculations.SkillRole
    ctx = context("Druid", "Druid1")

    for key <- ~w(SkillGemSpark SkillGemEntangle SkillGemBoneCage SkillGemFireball SkillGemContagion) do
      gem = ctx.gems[key]
      id = gem["id"]
      data = Gems.Scaling.fetch(ctx.draft.gem_revision, [id])
      assert Facts.spell(key, gem, data)

      data =
        update_in(data, [id, "effects", Access.at(0), "stat_sets", Access.at(0), "per_level"], fn levels ->
          Map.new(levels, fn {rank, row} -> {rank, Map.delete(row, "stats")} end)
        end)

      refute Facts.spell(key, gem, data), key
      refute SkillRole.spell_hit?(id, data[id]["effects"], %{}, %{}), key
      refute SkillRole.damaging_spell?(%{scaling: data}, %{id: id}, %{timer: nil, stats: %{}}, %{}), key
    end
  end

  test "Flame Wall's Ignite cannot rescue its converted hit under Avatar of Fire" do
    alias Yap.Calculations.SkillRole
    ctx = context("Druid", "Druid1")
    index = Index.load(ctx)
    id = ctx.gems["SkillGemFlameWall"]["id"]
    input = %{scaling: Gems.Scaling.fetch(ctx.draft.gem_revision, [id])}
    allowed = fn totals -> SkillRole.damaging_spell?(input, %{id: id}, %{timer: nil, stats: %{}}, totals) end

    assert allowed.(%{fire_spell_chaos: 1, no_elemental_damage: 1})
    refute allowed.(%{fire_spell_chaos: 1, only_fire: 1})
    blocked = Index.prevented(index, passive: "18684", passive: "42680")
    refute Enum.any?(paths(index, :aligned_spell, blocked: blocked), &("Flame Wall" in &1))
  end

  test "discovery and fitted spell checks agree for every combination of damage rules" do
    alias Yap.Calculations.SkillRole

    # Exercise the effect combinations in isolation. Equipment slots are
    # a separate constraint when fitting an actual character.
    modifiers = [
      no_elemental_damage: {:unique, "unique:498"},
      only_fire: {:passive, "18684"},
      fire_spell_chaos: {:passive, "42680"},
      no_damage_over_time: {:passive, "59451"},
      elemental_to_chaos: {:unique, "unique:171"},
      voltaxic: {:unique, "unique:345"}
    ]

    combinations = Enum.reduce(modifiers, [[]], fn pair, sets -> sets ++ Enum.map(sets, &[pair | &1]) end)

    for version <- ~w(1.0.0c 1.0.1) do
      ctx = context("Druid", "Druid1", version)
      index = Index.load(ctx)
      spells = for key <- Facts.spell_keys(ctx.gems), do: {key, ctx.gems[key]["id"]}
      data = Gems.Scaling.fetch(ctx.draft.gem_revision, Enum.map(spells, &elem(&1, 1)))

      for rules <- combinations do
        totals = Map.new(rules, fn {flag, _} -> {flag, 1} end)
        blocked = Index.prevented(index, Keyword.values(rules))
        hits = manual_casts(index, :spell_hit, blocked)
        fate = manual_casts(index, :fate_spell, blocked)

        for {key, id} <- spells do
          hit? = SkillRole.spell_hit?(id, data[id]["effects"], %{}, totals)
          fate? = SkillRole.damaging_spell?(%{scaling: data}, %{id: id}, %{timer: nil, stats: %{}}, totals)
          assert {key in hits, key in fate} == {hit?, fate?}, inspect({version, key, totals})
        end
      end
    end
  end

  defp manual_casts(index, event, blocked) do
    for [%{source: {:skill, key}, conditions: conditions}] <- Index.paths(index, event, blocked: blocked),
        :manual_cast in conditions,
        into: MapSet.new(),
        do: key
  end

  test "each playable branch uses only evidence in its pinned inventory, including overrides" do
    alias Yap.Calculations.Mechanics.Knowledge

    for pin <- Yap.MechanicsFixtures.pins() do
      {:ok, tree} = Trees.fetch(pin.tree)
      {:ok, gear} = Yap.Gear.fetch(pin.gear)
      {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
      inventory = Yap.MechanicsFixtures.baseline(pin).knowledge

      for {class, character} <- tree.classes, branch <- character["ascendancies"] do
        draft = %{
          class: class,
          revision: pin.tree,
          gem_revision: pin.gems,
          gear_revision: pin.gear,
          version: pin.version,
          ascendancy: branch["id"]
        }

        runtime = Index.load(%{draft: draft, gems: gems, tree: tree, gear: gear})
        assert runtime.revision == inventory.revision
        assert runtime.changed == []
        assert map_size(runtime.facts) > 0

        for {{kind, key} = source, entries} <- runtime.knowledge.effects, fact <- entries do
          id =
            cond do
              kind not in [:ascendancy, :passive] -> source
              branch["overrides"][key] -> {:override, branch["id"] <> "/" <> key}
              character["overrides"][key] -> {:override, class <> "/" <> key}
              true -> source
            end

          assert %{fact | source: id} in Knowledge.effects(inventory, id),
                 inspect({pin.version, branch["id"], id, fact.category})
        end
      end
    end
  end

  test "the runtime knowledge includes each Ballista placement and its separate payload" do
    for version <- ~w(1.0.0c 1.0.1) do
      index = Index.load(context("Mercenary", "Mercenary1", version))

      for gem <- ~w(SkillGemArtilleryBallista SkillGemRipwireBallista) do
        facts = Yap.Calculations.Mechanics.Knowledge.effects(index.knowledge, {:skill, gem})
        assert Enum.any?(facts, &(:ballista_placement in &1.produces))
        assert Enum.any?(facts, &(:ballista_placement in &1.requires and &1.owner == :totem))
      end
    end
  end
end
