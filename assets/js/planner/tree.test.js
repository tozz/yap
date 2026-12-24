import assert from "node:assert/strict";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { gunzipSync } from "node:zlib";
import { nodeAt } from "./ascendancies.js";
import { parseEffect } from "./effects.js";
import { History } from "./history.js";
import { illustrationPath, medallionBounds, medallionRadius, rimWidth, rosettePath } from "./medallion.js";
import { radius } from "./renderer.js";
import { totals } from "./stats.js";
import { applyRoute, branchScale, compare, exampleBuild, findNodes, makeTree, points, preview, validPlan, visibleTree } from "./tree.js";

const directory = new URL("../../../priv/trees/", import.meta.url);
const exportsByVersion = new Map();
for (const file of readdirSync(directory).filter((name) => name.endsWith(".json.gz"))) {
  const snapshot = JSON.parse(gunzipSync(readFileSync(new URL(file, directory))));
  exportsByVersion.set(snapshot.version, snapshot);
}

const first = exportsByVersion.get("1.0.0c");
const latest = exportsByVersion.get("1.0.1");
const tree = makeTree(latest, "Sorceress");

test("local definitions cover every linked term in each bundled patch, including granted skills", () => {
  const glossary = JSON.parse(readFileSync(new URL("../static/glossary/en.json", directory)));
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Sorceress", glossary);
    const ids = new Set(Array.from(JSON.stringify(graph).matchAll(/\[([a-zA-Z][\w-]*)(?:\||\])/g), (match) => match[1]));
    for (const id of ids) {
      const [term, description] = t.definitions[id] ?? [];
      assert.ok(term && description, `${graph.version} · ${id}`);
      assert.ok(t.references.get(id)?.size, `Missing search target for ${graph.version} · ${id}`);
      assert.doesNotMatch(description, /[<>{}[\]]|:$/);
    }
    assert.equal(ids.size, 308);
    assert.match(t.definitions.Stealth[1], /detection range/);
    assert.match(t.definitions.Shade[1], /clones/);
    const [, souls] = t.definitions.LichSkeletalBuff;
    assert.equal(souls.split("\n").length, 9);
    assert.match(souls, /Clerics · 15% increased maximum Energy Shield/);
    assert.match(souls, /Reavers · 20% increased Impale/);
  }
});

test("the labels, skill descriptions and linked mechanics come from the selected snapshot", () => {
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Sorceress");
    assert.ok(t.references.get("EnergyShield").size > 10);
    for (const node of t.nodes.values()) {
      for (const effect of node.effects) {
        assert.doesNotMatch(effect.text, /[<>{}[\]]/);
        if (effect.skill) assert.ok(t.grants[effect.skill].description);
      }
    }
    const [blood] = findNodes(t, "bloodstalker");
    assert.equal(blood.name, "First Blood");
    assert.deepEqual(blood.stats, ["Grants Skill: Bloodstalker"]);
    assert.match(t.grants.Bloodstalker.description, /\[Stealth\]/);
    assert.ok(t.references.get("Stealth").has(blood));
    assert.ok(findNodes(t, "Stealth").includes(blood));
    assert.ok(t.references.get("AoESkill").has(blood));
    assert.ok([...t.references.get("HighMana")].some((node) => node.name === "Pyromantic Pact"));
    assert.deepEqual(findNodes(t, "<underline>"), []);
  }
});

test("game terms keep their display text and stable reference IDs", () => {
  const effect = parseEffect("Recover [EnergyShield|Energy Shield] on [Hit].");
  assert.equal(effect.text, "Recover Energy Shield on Hit.");
  assert.equal(effect.parts[1].id, "EnergyShield");
  assert.equal(effect.parts[3].id, "Hit");
  assert.equal(parseEffect("Grants Skill: <underline>{Queen's Procession}").skill, "Queen's Procession");
});

test("distinct sockets have space for both rims and search highlights in dense clusters", () => {
  for (const graph of exportsByVersion.values()) {
    const { sockets } = makeTree(graph, "Sorceress");
    const sorted = sockets.toSorted((a, b) => a.x - b.x);
    for (const [index, a] of sorted.entries()) {
      for (let j = index + 1; j < sorted.length && sorted[j].x - a.x < 300; j++) {
        const b = sorted[j];
        if (a.ascendancyId && b.ascendancyId && a.ascendancyId !== b.ascendancyId) continue;
        const gap = Math.hypot(a.x - b.x, a.y - b.y) - radius(a, 1) - radius(b, 1);
        assert.ok(gap > 8, `${graph.version} · ${a.name} and ${b.name}`);
      }
    }
  }
});

test("Grenade Damage only links to its two neighbours, even when the export links it to itself", () => {
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Mercenary");
    assert.deepEqual(
      t.nodes
        .get("35653")
        .links.map((node) => node.key)
        .sort(),
      ["3717", "65468"],
    );
    assert.ok(t.edges.every(({ from, to }) => from !== to));
  }
});

test("all six class mounts connect the exact two starter sockets without adding a route between them", () => {
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Witch");
    assert.equal(t.gates.length, 6);
    for (const gate of t.gates) {
      const { center, radius } = gate.ring;
      const distance = Math.hypot(gate.x, gate.y);
      assert.ok(Math.abs(Math.sin(gate.startAngle) * distance - gate.x) < 1e-6);
      assert.ok(Math.abs(-Math.cos(gate.startAngle) * distance - gate.y) < 1e-6);
      const edges = t.edges.filter((edge) => edge.from === gate || edge.to === gate);
      assert.equal(edges.length, 2);
      assert.equal(gate.links.length, 2);
      for (const [axis, extent] of Object.entries(medallionBounds)) {
        const coordinate = center[axis === "x" ? 0 : 1];
        assert.ok(Math.abs(coordinate) + radius + 29 <= extent);
        assert.ok(gate.links.every((node) => Math.abs(node[axis]) + 59 <= extent));
      }
      assert.ok(gate.links.every((node) => node.isStarter));
      assert.ok(!gate.links[0].links.includes(gate.links[1]));
      for (const node of [gate, ...gate.links]) {
        assert.ok(Math.abs(Math.hypot(node.x - center[0], node.y - center[1]) - radius) < 1e-6);
      }
      for (const edge of edges) {
        assert.deepEqual(edge.center, center);
        assert.ok(Math.abs(edge.radius - radius) < 1e-6);
      }
    }
  }
  assert.ok(existsSync(new URL("../static/images/yap/clasp.webp", directory)));
});

test("every starting ring has local art and shared starts take the selected class's emblem", () => {
  for (const graph of exportsByVersion.values()) {
    const art = new Set();
    for (const character of graph.classes) {
      const { gates, nodes } = makeTree(graph, character.name);
      assert.equal(nodes.get(character.start).startClass, character.name);
      assert.equal(new Set(gates.map((gate) => gate.startClass)).size, gates.length);
      for (const gate of gates) {
        assert.ok(graph.classes.some((c) => c.start === gate.key && c.name === gate.startClass));
      }
      const file = rosettePath(character.name);
      assert.ok(existsSync(new URL(`../../../priv/static${file}`, import.meta.url)), file);
      art.add(file);
    }
    assert.equal(art.size, graph.classes.length);
  }
});

test("each playable ascendancy has local art and its own centred, undistorted branch", () => {
  const art = new Set();
  const insideRim = medallionRadius - rimWidth / 2;
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Sorceress");
    const main = visibleTree(t, null);
    assert.ok(main.sockets.every((n) => !n.ascendancyId));
    assert.ok(main.edges.every((edge) => !edge.from.ascendancyId && !edge.to.ascendancyId));
    for (const asc of t.ascendancies.values()) {
      const file = illustrationPath(asc);
      assert.ok(existsSync(new URL(`../../../priv/static${file}`, import.meta.url)), asc.name);
      art.add(file);
      const layer = visibleTree(t, asc.id);
      const sockets = layer.sockets.filter((n) => n.ascendancyId);
      assert.deepEqual(
        sockets.map((n) => n.key),
        t.sockets.filter((n) => n.ascendancyId === (asc.base ?? asc.id)).map((n) => n.key),
      );
      const start = nodeAt(t, asc.start, asc.id);
      assert.equal(start.name, asc.name);
      assert.ok(Math.abs(Math.hypot(start.x, start.y) - 1332 * branchScale) < 0.001);
      for (const n of sockets) {
        const gap = insideRim - Math.hypot(n.x, n.y) - radius(n, 1);
        assert.ok(gap > 120, `${graph.version} · ${asc.name} · ${n.name} touches the rim`);
        const raw = graph.nodes[n.key];
        assert.ok(Math.abs(n.x - start.x - (raw.x - graph.nodes[asc.start].x) * branchScale) < 0.001);
        assert.ok(Math.abs(n.y - start.y - (raw.y - graph.nodes[asc.start].y) * branchScale) < 0.001);
      }
      for (const { from, to, center } of layer.edges) {
        if (!from.ascendancyId) continue;
        assert.equal(from.ascendancyId, asc.id);
        assert.equal(to.ascendancyId, asc.id);
        if (graph.nodes[from.key].arcs[to.key]) {
          const a = graph.nodes[from.key];
          const [x, y] = a.arcs[to.key];
          assert.ok(Math.abs(center[0] - from.x - (x - a.x) * branchScale) < 0.001);
          assert.ok(Math.abs(center[1] - from.y - (y - a.y) * branchScale) < 0.001);
        }
      }
    }
  }
  assert.equal(art.size, 27);
});

test("mastery records stay out of the paint list, searches and allocation paths", () => {
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Sorceress");
    const areas = Array.from(t.nodes.values()).filter((node) => node.isMastery);
    if (graph === latest) assert.equal(areas.length, 437);
    assert.ok(areas.every((area) => area.links.length === 0));
    assert.ok(t.sockets.every((node) => !node.isMastery));
    assert.ok(t.edges.every(({ from, to }) => !from.isMastery && !to.isMastery));
    assert.ok(findNodes(t, "mastery").every((node) => !node.isMastery));
  }
  assert.match(preview(tree, blank(tree), "31292").reason, /artwork/);
});

test("each bundled graph includes centred ring arcs and intentional straight chords", () => {
  const expected = { "1.0.0c": 3000, "1.0.1": 3013 };
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Sorceress");
    let curves = 0;
    for (const { from, to, center } of t.edges) {
      if (!center) continue;
      const [x, y] = center;
      const error = Math.abs(Math.hypot(from.x - x, from.y - y) - Math.hypot(to.x - x, to.y - y));
      assert.ok(error < 0.15, `${graph.version} · ${from.key} to ${to.key} is off the circle`);
      if (graph.nodes[from.key].arcs[to.key]) curves++;
    }
    if (expected[graph.version]) assert.equal(curves, expected[graph.version]);
  }
  // The two circles next to Brutal, the connector, and an intentional chord.
  assert.deepEqual(tree.nodes.get("45363").arcs["58528"], [-3724.22, 1390.39]);
  assert.deepEqual(tree.nodes.get("6839").arcs["39581"], [-2393.09, 1033.71]);
  assert.deepEqual(tree.nodes.get("58528").arcs["5710"], [-3146.17, 369.725]);
  assert.equal(tree.nodes.get("483").arcs["12601"], undefined);
  assert.equal(tree.nodes.get("43164").arcs["5710"], undefined);
  assert.deepEqual(latest.nodes["45363"].arcs["58528"], [-3724.22, 1390.39]);
});

test("a Warband socket paints once and retains every searchable choice and connection", () => {
  const socket = tree.nodes.get("36093");
  assert.equal(socket.name, "Warband: Mastery");
  assert.deepEqual(
    tree.sockets.filter((n) => socket.variants.includes(n)),
    [socket],
  );
  assert.equal(socket.variants.length, 4);
  for (const n of socket.variants) {
    assert.ok(findNodes(tree, n.name).includes(n));
    assert.ok(n.links.includes(tree.nodes.get("635")));
  }
});

function blank(graph) {
  return {
    allocated: {},
    ascendancy: null,
    class: graph.character.name,
    level: 90,
    name: "Spark",
    quests: 24,
    revision: graph.revision,
    version: graph.version,
  };
}

test("all bundled classes have legal starting routes, complete connections and their own overrides", () => {
  assert.equal(latest.classes.length, 10);
  assert.equal(tree.nodes.size, 5459);
  assert.ok(tree.edges.some((edge) => edge.center));
  for (const data of exportsByVersion.values()) {
    for (const c of data.classes) {
      const t = makeTree(data, c.name);
      const plan = blank(t);
      const start = t.nodes.get(c.start);
      // The released Druid data also lists overrides for absent positions.
      // Only real sockets can carry a replacement or be found by a search.
      assert.equal(t.nodes.size, Object.keys(data.nodes).length);
      for (const [key, override] of Object.entries(c.overrides)) {
        if (data.nodes[key]) assert.equal(t.nodes.get(key).id, override.id);
        else assert.equal(t.nodes.has(key), false);
      }
      assert.ok(start.links.length);
      assert.ok(start.links.some((n) => preview(t, plan, n.key).cost === 1));
      assert.ok(validPlan(t, plan));
      for (const a of c.ascendancies) {
        assert.ok(t.nodes.get(a.start).isAscendancyStart);
        assert.ok(validPlan(t, { ...plan, ascendancy: a.id }));
      }
      assert.equal(new Set(Array.from(t.nodes.values(), (n) => n.id)).size, t.nodes.size);
    }
  }
  assert.equal(tree.nodes.get("4739").name, "Spell Damage");
  assert.equal(makeTree(latest, "Witch").nodes.get("4739").name, "Spell and Minion Damage");
  assert.throws(() => makeTree(first, "Unknown"), /unavailable/);
});

test("three point preview, grouped allocation and cascading refund are reversible edits", () => {
  const plan = { ...blank(tree), level: 4, quests: 0 };
  const history = new History(plan);
  const route = preview(tree, plan, "1755");
  assert.deepEqual(route.ids, ["4739", "18845", "1755"]);
  assert.equal(route.cost, 3);
  assert.equal(route.limit, 3);
  assert.equal(points(tree, plan).passive, 0);
  const tooSmall = { ...plan, level: 3 };
  const blocked = preview(tree, tooSmall, "1755");
  assert.match(blocked.reason, /Only 2 available/);
  assert.equal(applyRoute(tree, tooSmall, blocked, "int"), tooSmall);
  const committed = applyRoute(tree, plan, route, "int");
  history.commit(committed);
  assert.ok(validPlan(tree, committed));
  assert.equal(points(tree, committed).passive, 3);
  const effects = totals(tree, committed);
  assert.ok(effects.entries[0].value > 8);
  assert.ok(history.step(false));
  assert.equal(history.current, plan);
  assert.deepEqual(totals(tree, history.current).entries, []);
  assert.ok(history.step(true));
  assert.deepEqual(totals(tree, history.current), effects);
  const refund = preview(tree, history.current, "4739");
  assert.equal(refund.refund, true);
  assert.deepEqual(new Set(refund.ids), new Set(route.ids));
  assert.equal(points(tree, committed).passive, 3);
  history.commit(applyRoute(tree, committed, refund));
  assert.deepEqual(history.current, plan);
  history.step(false);
  assert.equal(history.current, committed);
  history.commit({ ...committed, name: "Different edit" });
  assert.equal(history.step(true), false);
});

test("ascendancy costs, root restrictions, class choice and travel attributes", () => {
  const plan = blank(tree);
  assert.match(preview(tree, plan, "49759").reason, /ascendancy/);
  assert.match(preview(tree, plan, tree.character.start).reason, /Starting/);
  assert.match(preview(tree, plan, "7753").reason, /campaign/);
  assert.match(preview(tree, plan, "11184").reason, /anointment/);
  const storm = { ...plan, ascendancy: "Sorceress1" };
  const route = preview(tree, storm, "49759");
  assert.equal(route.limit, 8);
  const asc = applyRoute(tree, storm, route);
  assert.deepEqual(points(tree, asc), { ascendancy: 1, ascLimit: 8, available: 113, passive: 0 });
  assert.equal(validPlan(tree, { ...asc, ascendancy: null }), false);
  const travel = applyRoute(tree, asc, preview(tree, asc, "22419"), "dex");
  assert.equal(totals(tree, travel).attributes.dex, tree.character.base.dex + 5);
  assert.equal(validPlan(tree, travel), true);
  for (const allocated of [{ 22419: "dex" }, { 4739: true, 22419: true }, { 999999: true }]) {
    assert.equal(validPlan(tree, { ...plan, allocated }), false);
  }
  assert.equal(validPlan(tree, { ...travel, revision: first.revision }), false);
});

test("search includes effects, with identities ranked above effects, and has no side effects", () => {
  assert.equal(findNodes(tree, " PURE power ")[0].key, "28975");
  assert.ok(findNodes(tree, "more maximum lightning damage").some((n) => n.key === "28975"));
  assert.equal(findNodes(tree, "spell damage")[0].name, "Spell Damage");
  assert.deepEqual(findNodes(tree, "-a-missing-passive-"), []);
  assert.deepEqual(findNodes(tree, "  "), []);
});

test("additive, conditional and multiplicative effects retain their semantics", () => {
  const data = {
    character: { base: {} },
    nodes: new Map([
      [
        "1",
        {
          stats: [
            "3% increased Spell Damage",
            "15% increased Spell Damage",
            "10% more Spell Damage",
            "10% more Spell Damage",
            "15% increased Spell Damage while on Full Life",
            "15% increased Spell Damage while on Full Life",
          ],
        },
      ],
    ]),
  };
  const { entries } = totals(data, { allocated: { 1: true } });
  assert.equal(entries[0].amount, "+18%");
  assert.equal(entries.filter((e) => e.name.startsWith("10% more")).length, 2);
  assert.equal(entries.filter((e) => e.name.includes("while on Full Life")).length, 2);
});

test("flat all-attribute grants count once even when the export omits the numeric fields", () => {
  for (const graph of exportsByVersion.values()) {
    const monk = makeTree(graph, "Monk");
    const plan = { ...blank(monk), ascendancy: "Monk1" };
    const allocated = applyRoute(monk, plan, preview(monk, plan, "20437"));
    assert.ok(validPlan(monk, allocated));
    assert.deepEqual(totals(monk, allocated).attributes, { dex: 16, int: 16, str: 12 });
    assert.deepEqual(totals(monk, { allocated: { 364: true } }).attributes, { dex: 14, int: 14, str: 10 });
  }
  const conditional = { stats: ["+10 to all Attributes while on Full Life", "5% increased Attributes", "20% less Attributes"] };
  const synthetic = { character: tree.character, nodes: new Map([["1", conditional]]) };
  assert.deepEqual(totals(synthetic, { allocated: { 1: true } }).attributes, tree.character.base);
});

test("bonus categories distinguish damage taken by the player from harm inflicted on enemies", () => {
  const { entries } = totals(tree, { allocated: { 917: true, 2508: true, 4673: true, 8260: true, 34541: true, 36364: true } });
  const categories = new Map(entries.map(({ name, category }) => [name, category]));
  assert.equal(categories.get("4% of Damage taken Recouped as Life"), "Defence");
  assert.equal(categories.get("Increased Deflection Rating"), "Defence");
  assert.equal(categories.get("Increased Stun Threshold"), "Defence");
  assert.equal(categories.get("Increased Stun Buildup"), "Offence");
  assert.equal(categories.get("Increased Armour Break Duration"), "Offence");
  assert.equal(categories.get("Enemies you Electrocute have 20% increased Damage taken"), "Offence");
});

test("the bonus filter distinguishes incoming effects from the conditions on offensive bonuses", () => {
  for (const graph of exportsByVersion.values()) {
    const data = makeTree(graph, "Sorceress");
    const ids = [372, 3492, 4091, 4981, 8509, 9997, 13482, 13515, 14343, 14777, 15991, 19195, 31925, 34313, 39204, 51868];
    const { entries } = totals(data, { allocated: Object.fromEntries(ids.map((id) => [id, true])) });
    const categories = new Map(entries.map(({ name, category }) => [name, category]));
    for (const effect of [
      "20% of Damage is taken from Mana before Life",
      "5% of Damage from Hits is taken from your nearest Totem's Life before you",
      "Body Armour grants 25% of Physical Damage from Hits taken as Fire Damage",
      "Hits against you have 15% reduced Critical Damage Bonus",
      "Damage of Enemies Hitting you is Unlucky",
      "Increased speed of Recoup Effects",
      "+30% of Armour also applies to Fire Damage",
      "Increased Stun Threshold during Empowered Attacks",
      "Reduced Magnitude of Ignite on you",
      "Reduced effect of Shock on you",
      "Immune to Shock while affected by an Archon Buff",
      "Remove Shock on you when you use a Mana Flask",
      "Damaging Ailments Cannot Be inflicted on you while you already have one",
      "50% increased Armour while Ignited",
      "+2% to Maximum Fire Resistance while Ignited",
    ])
      assert.equal(categories.get(effect), "Defence", effect);
    for (const effect of [
      "50% increased Fire Damage while Ignited",
      "Gain 15% of Damage as Extra Lightning Damage while on Shocked Ground",
      "30% increased Damage per Curse on you",
      "Empowered Attacks have 50% increased Stun Buildup",
      "Increased Magnitude of Damaging Ailments you inflict",
      "Enemies you Curse have -3% to Chaos Resistance",
      "Enemies you Fully Armour Break cannot Regenerate Life",
      "Enemies you Fully Armour Break are Maimed",
    ])
      assert.equal(categories.get(effect), "Offence", effect);
  }
});

function grantChange(before, after) {
  const old = makeTree(before, "Huntress");
  const start = { ...blank(old), ascendancy: "Huntress3" };
  const key = "38813";
  const plan = applyRoute(old, start, preview(old, start, key));
  assert.ok(plan.allocated[key]);
  const { effects } = compare(old, plan, makeTree(after, "Huntress"));
  return effects.find((effect) => effect.name === old.nodes.get(key).name);
}

test("upgrade previews capture skill description and tag changes but ignore tag ordering", () => {
  const queen = grantChange(first, latest);
  assert.match(queen.before[1], /Physical Attack/);
  assert.match(queen.after[1], /Impaling Attack/);
  assert.doesNotMatch(queen.after.join(" "), /[<>[\]{}]/);

  const changed = structuredClone(latest);
  const grant = changed.grants["Queen's Procession"];
  grant.tags = grant.tags.split(", ").reverse().join(", ");
  assert.equal(grantChange(latest, changed), undefined);
  grant.tags += ", [Trigger]";
  assert.match(grantChange(latest, changed).after[1], /Trigger/);
});

test("Arc Stormweaver survives the release upgrade with its original allocations and updated effects", () => {
  const old = makeTree(first, "Sorceress");
  const plan = exampleBuild(old, { ...blank(old), ascendancy: "Sorceress1" });
  const initial = structuredClone(plan);
  assert.ok(validPlan(old, plan));
  const { candidate, changes, effects, detached, repair, valid } = compare(old, plan, tree);
  assert.ok(valid);
  assert.equal(candidate.revision, latest.revision);
  assert.deepEqual(candidate.allocated, plan.allocated);
  assert.deepEqual(points(tree, candidate), { ascendancy: 8, ascLimit: 8, available: 113, passive: 33 });
  assert.deepEqual(changes, []);
  const shaper = effects.find((effect) => effect.name === "Shaper of Storms");
  assert.doesNotMatch(shaper.before.join(" "), /Chill/);
  assert.match(shaper.after.join(" "), /Chill/);
  assert.deepEqual(detached, []);
  assert.equal(repair, null);
  assert.deepEqual(plan, initial);
});

test("an upgrade only reconnects a replaced socket with an explicit, affordable repair", () => {
  const old = makeTree(first, "Sorceress");
  const draft = applyRoute(old, blank(old), preview(old, blank(old), "1755"));
  const changed = structuredClone(latest);
  changed.nodes["18845"].id = "replacement";
  changed.nodes["18845"].name = "New passive";
  changed.nodes["1755"].name = "Renamed passive";
  const altered = makeTree(changed, "Sorceress");
  const { candidate, changes, repair, detached } = compare(old, draft, altered);
  assert.deepEqual(candidate.allocated, { 4739: true });
  assert.ok(changes.some((line) => line.startsWith("Removed")));
  assert.ok(changes.some((line) => line.startsWith("Renamed")));
  assert.deepEqual(detached, ["Renamed passive"]);
  assert.deepEqual(repair.additions, ["New passive"]);
  assert.ok(validPlan(altered, repair.plan));
  assert.deepEqual(repair.plan.allocated, draft.allocated);
  assert.equal(compare(old, { ...draft, level: 3, quests: 0 }, altered).repair, null);
});

test("Abyssal Lich replaces the exported skills in place and preserves its own IDs on upgrade", () => {
  const branch = "Witch3b";
  const old = makeTree(first, "Witch");
  const next = makeTree(latest, "Witch");
  for (const t of [old, next]) {
    const asc = t.ascendancies.get(branch);
    assert.equal(asc.start, t.starts.get("Witch3"));
    assert.equal(Object.keys(asc.overrides).length, 13);
    for (const [key, override] of Object.entries(asc.overrides)) {
      const base = t.nodes.get(key);
      const alt = nodeAt(t, key, branch);
      assert.equal(alt.id, override.id);
      assert.notEqual(alt.id, base.id);
      assert.deepEqual(alt.sprite, override.sprite);
      assert.deepEqual(
        alt.stats,
        override.stats.map((line) => parseEffect(line).text),
      );
      assert.deepEqual([alt.x, alt.y], [base.x, base.y]);
      assert.ok(alt.links.every((other) => other.ascendancyId === branch && other.links.includes(alt)));
    }
    assert.equal(nodeAt(t, "2516", branch).name, "Steward of Kulemak");
    assert.equal(t.nodes.get("2516").name, "Price of Power");
    assert.deepEqual(findNodes(t, "Umbral Well", "Witch3"), []);
    assert.deepEqual(findNodes(t, "Price of Power", branch), []);
    assert.equal(findNodes(t, "Umbral Well", branch)[0].key, "26085");
    assert.ok(findNodes(t, "Umbral Souls", branch, "LichSkeletalBuff").some((n) => n.key === "26085"));
  }
  let draft = { ...blank(old), ascendancy: branch };
  for (const key of ["2516", "26085"]) draft = applyRoute(old, draft, preview(old, draft, key));
  assert.equal(points(old, draft).ascendancy, 4);
  const result = compare(old, draft, next);
  assert.ok(result.valid);
  assert.equal(result.candidate.ascendancy, branch);
  assert.deepEqual(result.candidate.allocated, draft.allocated);
  assert.deepEqual(result.changes, []);
});
