defmodule Yap.Calculations.MechanicsSupportTest do
  use Yap.DataCase, async: true
  alias Yap.Builds.Skills
  alias Yap.Calculations.Mechanics.{Catalogue, Checks, Facts, Index}
  alias Yap.Calculations.SkillRole
  alias Yap.Calculations.Synergies.Evidence
  alias Yap.{Gear, Gems, Trees}

  defp export(version) do
    pin = Enum.find(Catalogue.pins(), &(&1.version == version))
    {:ok, tree} = Trees.fetch(pin.tree)
    {:ok, %{"gems" => gems}} = Gems.fetch(pin.gems)
    {pin, tree, gems, Gems.Scaling.snapshot(pin.gems)}
  end

  defp change(gems, data, key, public, private, types) do
    id = gems[key]["id"]
    gem = put_in(gems, [key, public], types)
    scaling = put_in(data, [id, "effects", Access.at(0), "support_gem", private], types)
    {gem, scaling}
  end

  defp input(tree, gems, data, rows) do
    plan = for {key, links} <- rows, do: %{"id" => key, "set" => "1", "supports" => links}
    assert Skills.valid?(tree, gems, %{"allocated" => %{}, "skills" => plan})

    skills =
      for {key, links} <- rows do
        %{id: gems[key]["id"], supports: Enum.map(links, &gems[&1]["id"])}
      end

    %{skills: skills, scaling: data, passives: %{}, equipment: %{items: %{}}, weapon_set: "1"}
  end

  test "a coherent change to support eligibility invalidates both the graph and reviewed sequences" do
    for version <- ~w(1.0.0c 1.0.1) do
      {_, _, gems, data} = export(version)
      indexed = Facts.gem_keys()
      reviewed = Evidence.keys()

      for "SupportGem" <> _ = key <- Enum.uniq(indexed ++ reviewed) do
        original = gems[key]
        id = original["id"]
        assert Checks.socket?(original, data[id]["effects"]), key
        refute Checks.socket?(Map.update!(original, "ignore_minions", &(not &1)), data[id]["effects"]), key
        refute Checks.socket?(Map.update!(original, "lineage", &(not &1)), data[id]["effects"]), key
        refute Checks.socket?(Map.put(original, "spirit", 20), data[id]["effects"]), key

        for {public, private} <- [
              {"allowed", "allowed_types"},
              {"excluded", "excluded_types"},
              {"adds", "added_types"},
              {"minions", "added_minion_types"}
            ] do
          {edited, replaced} = change(gems, data, key, public, private, ["Aura"])
          refute Checks.socket?(edited[key], replaced[id]["effects"]), key

          if key in indexed do
            refute Facts.gem(key, edited, replaced), key
          end

          if key in reviewed do
            refute Evidence.matches?(key, edited[key], replaced), key
          end
        end
      end
    end
  end

  test "a changed curse or Assassin socket loses just its own evidence even when the import agrees" do
    {pin, tree, gems, data} = export("1.0.1")
    {:ok, gear} = Gear.fetch(pin.gear)

    links = [
      {"SkillGemDespair", "SupportGemDoedresUndoing", "AppliesCurse"},
      {"SkillGemDespair", "SupportGemImpendingDoomTwo", "AppliesCurse"},
      {"SkillGemWhirlingBlades", "SupportGemPin", "Attack"},
      {"SkillGemShroud", "SupportGemConceal", "Attack"},
      {"SkillGemEclipse", "SupportGemGloriousCarnage", "Spell"}
    ]

    {updated, changed} =
      Enum.reduce(links, {gems, data}, fn {host, key, type}, {all, private} ->
        row = %{"id" => host, "set" => "1", "supports" => [key]}
        plan = %{"allocated" => %{}, "skills" => [row]}
        assert Skills.valid?(tree, all, plan)
        {edited, replaced} = change(all, private, key, "excluded", "excluded_types", [type])
        refute Skills.valid?(tree, edited, plan)
        {edited, replaced}
      end)

    index = Index.compile(nil, pin.patch, updated, %{}, [], changed)
    report = Catalogue.scan(pin, tree, updated, gear, changed)

    for {_, key, _} <- links do
      assert {:support, key} in index.changed
      assert report.records[{:support, key}].status == :drift
    end

    refute Checks.pin?(hd(changed[gems["SupportGemPin"]["id"]]["effects"]))
    [main | _] = effects = changed[gems["SupportGemDoedresUndoing"]["id"]]["effects"]
    refute Checks.support?(main, Map.new(effects, &{&1["id"], &1}))
    assert Index.sources(index, :witchtoad) == []
    assert Index.sources(index, :faster_curse) != []
    assert Index.sources(index, :spell_hit) != []
    assert report.records[{:skill, "SkillGemSpark"}].status == :indexed
  end

  test "a host cannot lose its required hit or acquire an excluded curse type" do
    {_, _, gems, data} = export("1.0.1")

    for {key, transform} <- [
          {"SkillGemViperStrike", &List.delete(&1, "Hit")},
          {"SkillGemDespair", &["Aura" | &1]}
        ] do
      changed = update_in(gems, [key, "parts", Access.at(0), "types"], transform)
      effects = [gems[key]["id"], "effects", Access.at(0), "active_skill", "types"]
      assert Facts.gem(key, gems, data)
      refute Facts.gem(key, changed, update_in(data, effects, transform))
    end
  end

  test "Pin support needs a physical player hit on its own spell, independent of the weapon" do
    for version <- ~w(1.0.0c 1.0.1) do
      {_, tree, gems, data} = export(version)
      pin = ["SupportGemPin"]

      for host <- ~w(SkillGemBonestorm SkillGemEntangle SkillGemThrashingVines) do
        cast = input(tree, gems, data, [{host, pin}])
        assert SkillRole.pin?(cast, %{})
        assert SkillRole.pin?(cast, %{no_projectile_attacks: 1, no_elemental_damage: 1})
        refute SkillRole.pin?(cast, %{only_fire: 1})
        refute SkillRole.pin?(cast, %{no_immobilise: 1})
        refute SkillRole.pin?(input(tree, gems, data, [{host, []}]), %{all_hits_pin: 1})

        for conflict <- ~w(SupportGemBoneShrapnel SupportGemDerange) do
          refute SkillRole.pin?(input(tree, gems, data, [{host, pin ++ [conflict]}]), %{})
        end
      end

      separate = input(tree, gems, data, [{"SkillGemBonestorm", []}, {"SkillGemSpark", pin}])
      refute SkillRole.pin?(separate, %{all_hits_pin: 1})
      refute SkillRole.pin?(input(tree, gems, data, [{"SkillGemRipwireBallista", []}]), %{})
    end
  end

  test "Bone Cage can Pin with all damage while its own hit survives" do
    for version <- ~w(1.0.0c 1.0.1) do
      {_, tree, gems, data} = export(version)
      cast = input(tree, gems, data, [{"SkillGemBoneCage", []}])
      assert SkillRole.pin?(cast, %{})
      assert SkillRole.pin?(cast, %{only_fire: 1})
      refute SkillRole.pin?(cast, %{only_fire: 1, no_elemental_damage: 1})
      refute SkillRole.pin?(cast, %{no_immobilise: 1})
      refute SkillRole.pin?(input(tree, gems, data, [{"SkillGemBoneCage", ["SupportGemBoneShrapnel"]}]), %{})
    end
  end

  test "a secondary explosion cannot stand in for a missing opening hit" do
    {_, _, gems, data} = export("1.0.1")
    id = gems["SkillGemBonestorm"]["id"]
    [main | _] = effects = data[id]["effects"]
    assert SkillRole.physical_spell_hit?(id, effects, %{}, %{})
    refute SkillRole.physical_spell_hit?(id, effects, %{"supported_skill_is_triggered" => 1}, %{})
    refute SkillRole.physical_spell_hit?(id, effects, %{"base_deal_no_damage" => 1}, %{})
    refute SkillRole.physical_spell_hit?(id, effects, %{"active_skill_requires_X_glory" => 10}, %{})

    [_, explosion] = main["stat_sets"]
    changed = put_in(effects, [Access.at(0), "stat_sets"], [explosion])
    refute SkillRole.physical_spell_hit?(id, changed, %{}, %{})

    high = [Access.at(0), "stat_sets", Access.at(0), "per_level", "1", "stats", Access.at(1), "value"]
    refute SkillRole.physical_spell_hit?(id, put_in(effects, high, 0), %{}, %{})
  end
end
