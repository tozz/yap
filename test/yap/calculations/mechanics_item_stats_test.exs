defmodule Yap.Calculations.Mechanics.ItemStatsTest do
  use ExUnit.Case, async: true

  alias Yap.Calculations.Mechanics.ItemStats

  defp mod(text, stat, low \\ 5, high \\ 10) do
    %{
      "domain" => "item",
      "generation_type" => "unique",
      "text" => text,
      "stats" => [%{"id" => stat, "min" => low, "max" => high}]
    }
  end

  defp audit(lines, count, mods, opts \\ []) do
    item = %{"base" => "bow", "status" => "matched", "effects" => lines, "implicit_count" => count}
    stat = opts[:passive] || "shared"

    gear = %{
      "bases" => %{"bow" => %{"implicits" => ["BowBase"]}, "ring" => %{"implicits" => ["RingBase"]}},
      "uniques" => Map.new(1..6, &{to_string(&1), item}),
      "passives" => %{"a" => %{"stats" => %{stat => 1}}, "b" => %{"stats" => %{stat => 2}}}
    }

    entries = [
      {:unique, :recognized, [:recognize]},
      {:unique, :unmapped, []},
      {:unique, :unverified, []},
      {:unique, :missing, []},
      {:unique, :drift, []},
      {:unique, :reviewed, [:recognize, :recommend]},
      {:skill, :recognized, [:recognize]}
    ]

    records =
      for {{kind, status, capabilities}, i} <- Enum.with_index(entries, 1), into: %{} do
        key = "unique:#{i}"
        untraced = if i == 2, do: opts[:second] || [], else: opts[:pending] || lines

        {{kind, key},
         %{
           name: "Bow",
           key: key,
           kind: kind,
           status: status,
           item_class: opts[:class] || "Bow",
           capabilities: capabilities,
           inputs: %{pending: Map.put(opts[:grants] || %{}, :item_line, length(untraced))},
           untraced: untraced
         }}
      end

    stats = %{"static" => %{"stats" => [%{"id" => opts[:skill_stat] || "shared"}, %{"id" => "ambiguous"}]}}
    scaling = %{"active" => %{"effects" => [Map.put(stats, "stat_sets", [stats])]}}

    records =
      records
      |> Map.put({:passive, "a"}, %{status: :numeric})
      |> Map.put({:ascendancy, "b"}, %{status: :unmapped})
      |> Map.put({:skill, "s"}, %{status: :recognized, binding: {:skill, "active"}})
      |> Map.put({:support, "g"}, %{status: :unverified, binding: {:skill, "active"}})

    ItemStats.audit(records, gear, mods, scaling)
  end

  test "a shared stat is counted once per source and competing interpretations are excluded" do
    mods = %{
      "A" => mod("First", "shared"),
      "B" => mod("Second", "ambiguous"),
      "C" => mod("Second", "something_else")
    }

    audit = audit(["First", "First", "Second"], 0, mods)
    assert audit.summary.shared_items == 1
    assert [group] = audit.shared
    assert group.stat == "shared"
    assert group.items == 1
    assert group.sources == %{passive: 1, ascendancy: 1, skill: 1}
    assert group.item_keys == ["unique:1"]
    assert group.source_keys == %{passive: ["a"], ascendancy: ["b"], skill: ["s"]}
    assert audit.summary.all_lines_matched == 0
    assert audit.summary.without_grant_gaps == 0
  end

  test "a match on every modifier still leaves skill grants to check separately" do
    mods = %{"A" => mod("First", "shared"), "B" => mod("Second", "other")}
    matches = audit(["First", "Second"], 0, mods)
    assert matches.summary.all_lines_matched == 1
    assert matches.summary.without_grant_gaps == 1
    assert [%{pending_grants: 0}] = matches.items

    gaps = %{missing_grant: 1, ambiguous_grant: 1, unbound_grant: 2}
    blocked = audit(["First", "Second"], 0, mods, grants: gaps)
    assert blocked.summary.all_lines_matched == 1
    assert blocked.summary.without_grant_gaps == 0
    assert [%{pending_grants: 4}] = blocked.items
  end

  test "a hidden stat or signed bound can change under the same words and source fingerprint" do
    before = audit(["Packleader"], 0, %{"Pack" => mod("Packleader", "more_companions", 1, 1)})
    source = %{identity: {"game", "variant"}, digest: <<0, 255>>}
    rows = %{{:unique, "unique:1"} => source}

    for changed <- [mod("Packleader", "dummy", 1, 1), mod("Packleader", "more_companions", -1, -1)] do
      current = audit(["Packleader"], 0, %{"Pack" => changed})
      comparison = ItemStats.compare({current, rows}, {before, rows})
      assert comparison.compared == 1
      assert [%{source_changed: false, key: "unique:1", lines: [line]}] = comparison.changes
      assert line.previous.text == line.current.text
      assert line.previous.candidates != line.current.candidates
      refute JSON.encode!(comparison) =~ "variant"
    end
  end

  test "compare the same variant across keys and leave collisions and reused inventory numbers unpaired" do
    previous = audit(["First"], 0, %{"A" => mod("First", "attack")})
    current = update_in(previous.items, fn [i] -> [%{i | key: "unique:7"}] end)
    source = %{identity: {"game", "one"}, digest: "old"}
    rows = %{{:unique, "unique:1"} => source}
    same = %{{:unique, "unique:7"} => source}
    assert %{compared: 1, changes: []} = ItemStats.compare({current, same}, {previous, rows})

    changed = put_in(same[{:unique, "unique:7"}].digest, "new")

    assert %{changes: [%{previous_key: "unique:1", key: "unique:7", source_changed: true, lines: []}]} =
             ItemStats.compare({current, changed}, {previous, rows})

    for unsafe <- [Map.merge(same, rows), put_in(rows[{:unique, "unique:1"}].identity, {"game", "two"})] do
      assert %{compared: 0, current_unpaired: 1, previous_unpaired: 1, changes: []} =
               ItemStats.compare({previous, unsafe}, {previous, rows})
    end
  end

  test "includes combat-only passive conditions without mistaking a skill match for a tree source" do
    stat = "totem_only_uses_skill_when_owner_attacks"
    mods = %{"Crossbow" => mod("Totems require projectile attacks", stat, 1, 1)}
    tree = audit(["Totems require projectile attacks"], 0, mods, passive: stat)
    assert [group] = tree.shared
    assert group.passive_keys == []

    assert group.combat_mapping == %{
             field: :directed_totem,
             operation: :require,
             condition: :attack_projectile,
             owner: :player
           }

    assert tree.summary.combat_only_stats == 1
    assert tree.summary.mapped_items == 1
    assert tree.passive_review == ["unique:1"]

    skill = audit(["Totems require projectile attacks"], 0, mods, skill_stat: stat)
    assert [%{sources: %{skill: 1}, combat_mapping: nil}] = skill.shared
    assert skill.passive_review == []
  end

  test "a stat used in totals and encounters counts once and keeps both interpretations" do
    stat = "base_fire_damage_resistance_%"
    report = audit(["Fire"], 0, %{"F" => mod("Fire", stat)}, passive: stat)

    assert [%{passive_keys: [:fire], combat_mapping: %{field: :fire_resistance, condition: :fire_damage}}] =
             report.shared

    assert report.summary.mapped_stats == 1
    assert report.summary.combat_only_stats == 0
  end

  test "prioritises a passive mapping only when the full candidate stat group and all grants are accounted for" do
    stat = "quiver_mod_effect_+%"
    mod = mod("First", stat)
    review = audit(["First", "First"], 0, %{"A" => mod}, passive: stat)
    assert [%{stat: ^stat, passive_keys: [:quiver_effect]}] = review.shared
    assert review.summary.mapped_stats == 1
    assert review.summary.mapped_items == 1
    assert review.passive_review == ["unique:1"]

    hidden = Map.update!(mod, "stats", &(&1 ++ [%{"id" => "hidden_penalty", "min" => -1, "max" => -1}]))
    partial = audit(["First"], 0, %{"A" => hidden}, passive: stat)
    assert partial.summary.mapped_items == 1
    assert partial.passive_review == []
    assert [%{lines: [%{candidates: [%{rolls: [_, penalty]}]}]}] = partial.items
    assert penalty == %{"id" => "hidden_penalty", "min" => -1, "max" => -1}
    assert audit(["First", "Missing"], 0, %{"A" => mod}, passive: stat).passive_review == []
    assert audit(["First"], 0, %{"A" => mod}, passive: stat, grants: %{missing_grant: 1}).passive_review == []
    assert audit(["First"], 0, %{"A" => mod}).passive_review == []
  end

  test "repeated item stats count distinct items with complete matches, including stats absent from the tree" do
    mods = %{"A" => mod("First", "local_defence"), "B" => mod("Second", "shared")}
    lines = ["First", "First", "Second"]
    result = audit(lines, 0, mods, second: ["First"])
    assert result.summary.distinct_stats == 2
    assert result.summary.recurring_items == 2
    assert [%{stat: "local_defence", item_keys: ["unique:1", "unique:2"]}] = result.recurring
    assert result.recurring_review == ["unique:2"]
    assert audit(["First", "Second"], 0, mods, second: ["First", "Second"]).recurring_review == ["unique:1", "unique:2"]
    assert [%{stat: "shared"}] = result.shared
    assert audit(lines, 0, mods).recurring == []
    assert audit(lines ++ ["Unknown"], 0, mods, second: ["First"]).recurring == []
    assert audit(lines, 0, mods, second: ["First"], grants: %{unbound_grant: 1}).recurring == []
  end

  test "matches the complete stat group, roll and condition and keeps every candidate ID" do
    attack = "(5-10)% increased Attack Speed"
    text = "(5-10)% increased [Attack|Attack] speed"
    global = mod(text, "attack_speed_+%")

    mods = %{
      "B" => global,
      "A" => global,
      "Other" => mod(text <> " while moving", "attack_speed_while_moving"),
      "Local" => mod(text, "local_attack_speed_+%"),
      "Craft" => %{global | "generation_type" => "prefix"},
      "Monster" => %{global | "domain" => "monster"}
    }

    result = audit([attack, "(6-10)% increased Attack Speed", attack <> " while moving"], nil, mods)

    assert %{excluded: 2, with_candidates: 1, total: 3, ambiguous: 1, unmatched: 1, single: 1, same_stats: 0} =
             result.summary

    assert [%{key: "unique:1", lines: [conflict, changed, conditional]}] = result.items
    assert conflict.state == :ambiguous
    assert [%{modifiers: ["A", "B"]}, %{modifiers: ["Local"]}] = conflict.candidates
    assert changed.candidates == []
    assert [%{stats: ["attack_speed_while_moving"]}] = conditional.candidates

    identical = Map.take(mods, ["A", "B"])
    assert audit([attack], 0, identical).summary.same_stats == 1
    assert audit([attack], 0, Map.put(identical, "C", mod(text, "attack_speed_+%", 5, 11))).summary.ambiguous == 1
  end

  test "honours explicit base IDs, the implicit boundary, full multi-line text and repeated positions" do
    lines = ["Gain 5", "Gain 10", "Gain 5", "Gain 10", "Gain 10"]

    mods = %{
      "RingBase" => mod("Gain 5", "ring"),
      "BowBase" => mod("Gain 5\nGain 10", "bow"),
      "WrongSide" => mod("Gain 10\nGain 5", "wrong"),
      "Two" => mod("Gain 5\nGain 10", "multi"),
      "Other" => %{mod("Gain 10", "flask") | "domain" => "flask"}
    }

    audit = audit(lines, 2, mods, pending: ["Gain 5", "Gain 5", "Gain 10", "Gain 10"])
    assert [%{lines: [a, b, c, d]}] = audit.items
    assert [a.position, b.position, c.position, d.position] == [1, 3, 4, 5]
    assert [%{first: 1, length: 2, modifiers: ["BowBase"]}] = a.candidates
    assert b.candidates == c.candidates
    assert [%{first: 3, length: 2, modifiers: ["Two"]}] = b.candidates
    assert d.state == :unmatched
    assert audit(["Gain 5"], 1, mods).summary.unmatched == 1

    for class <- ~w(LifeFlask ManaFlask UtilityFlask) do
      assert audit(["Gain 10"], 0, mods, class: class).summary.single == 1
    end
  end
end
