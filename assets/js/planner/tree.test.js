import assert from "node:assert/strict";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { gunzipSync } from "node:zlib";
import { nodeAt } from "./ascendancies.js";
import { parseEffect, readEffects } from "./effects.js";
import { gameFile } from "./game_file.js";
import { History } from "./history.js";
import { illustrationPath, medallionBounds, medallionRadius, paintMedallion, paintStart, rimWidth, rosettePath } from "./medallion.js";
import { radius } from "./renderer.js";
import { totals } from "./stats.js";
import { applyRoute, branchScale, compare, exampleBuild, findNodes, makeTree, points, preview, validPlan, visibleTree } from "./tree.js";

const directory = new URL("../../../priv/trees/", import.meta.url);
const exportsByVersion = new Map();
for (const file of readdirSync(directory).filter((name) => name.endsWith(".json.gz"))) {
  const snapshot = JSON.parse(gunzipSync(readFileSync(new URL(file, directory))));
  snapshot.choices = JSON.parse(readFileSync(new URL(`${snapshot.revision}-choices.json`, directory))).choices;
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
    assert.equal(ids.size, 318);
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

test("grant tabs in both releases are searchable without changing passive bonuses or granting unrelated effects", () => {
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Monk");
    const herald = t.nodes.get("34817");
    assert.deepEqual(herald.stats, ["Grants Skill: Herald of Chayula"]);
    assert.deepEqual(
      findNodes(t, "Dreamer’s Wrath").map((node) => node.key),
      [herald.key],
    );
    assert.deepEqual(
      findNodes(t, "on a living target").map((node) => node.key),
      [herald.key],
    );
    const [wrath] = herald.effects[0].tabs;
    assert.equal(wrath.name, "Dreamer's Wrath");
    assert.match(wrath.description.text, /Consume Decay.*living target.*Decayed targets Hit/);
    assert.doesNotMatch(wrath.description.text, /[<>[\]{}]/);
    assert.ok(t.references.get("Slow").has(t.nodes.get("34567")));
    assert.deepEqual(
      t.nodes.get("28745").effects[0].tabs.map((tab) => tab.name),
      ["Hailstorm", "Meteor", "Crash Lightning"],
    );
    const forge = t.nodes.get("15622");
    assert.ok(findNodes(t, "projectiles which explode").includes(forge));
    assert.equal(forge.options.get("53928").effects[0].tabs[0].name, "Ice Fragments");
    assert.ok(!forge.effects.some((effect) => effect.tabs?.length));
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

test("each painted class emblem follows its own clasp and dims during a search", () => {
  const tree = makeTree(latest, "Duelist");
  const active = new Set([tree.character.start]);
  const images = Object.fromEntries(tree.gates.map((gate) => [gate.startClass, { naturalWidth: 40 }]));
  const camera = { height: 600, position: () => ({ x: 400, y: 300 }), scale: 0.1, width: 800 };
  const stack = [];
  const painted = new Map();
  const ctx = {
    angle: 0,
    arc() {},
    beginPath() {},
    clip() {},
    createRadialGradient: () => ({ addColorStop() {} }),
    drawImage(image) {
      painted.set(image, { angle: this.angle, opacity: this.globalAlpha });
    },
    fill() {},
    globalAlpha: 1,
    restore() {
      Object.assign(this, stack.pop());
    },
    rotate(angle) {
      this.angle += angle;
    },
    save() {
      stack.push({ angle: this.angle, globalAlpha: this.globalAlpha });
    },
    scale() {},
    stroke() {},
    translate() {},
  };
  const map = { active, camera, ctx, images, tree };
  paintMedallion(map, {});
  assert.equal(painted.size, tree.gates.length);
  const selected = painted.get(images.Duelist);
  assert.ok(Math.cos(selected.angle) < -0.99);
  const clasp = { naturalHeight: 40, naturalWidth: 80 };
  for (const node of tree.gates) {
    const emblem = painted.get(images[node.startClass]);
    paintStart(ctx, { node, r: 4, x: node.x, y: node.y }, {}, false, clasp);
    assert.equal(emblem.angle, node.startAngle);
    assert.equal(painted.get(clasp).angle, emblem.angle);
    if (!active.has(node.key)) assert.ok(emblem.opacity < selected.opacity);
  }
  painted.clear();
  paintMedallion({ ...map, marks: new Set() }, {});
  assert.ok(painted.get(images.Duelist).opacity < selected.opacity);
  assert.equal(ctx.angle, 0);
  assert.equal(ctx.globalAlpha, 1);
  assert.equal(stack.length, 0);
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
    name: "Spark",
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

test("each bundled tree gives the build and every milestone all 123 points and reserves the largest set once", () => {
  for (const data of exportsByVersion.values()) {
    const t = makeTree(data, "Sorceress");
    const plan = blank(t);
    const pool = [t.nodes.get(t.character.start)];
    const seen = new Set(pool);
    for (const node of pool) {
      for (const n of node.links) {
        if (
          seen.has(n) ||
          n.ascendancyId ||
          n.classStartIndex ||
          n.isMastery ||
          n.isFree ||
          n.isBlighted ||
          n.unlockConstraint ||
          n.options ||
          n.isKeystone ||
          n.isJewelSocket
        )
          continue;
        seen.add(n);
        pool.push(n);
      }
      if (pool.length > 124) break;
    }
    const fill = (n) => Object.fromEntries(pool.slice(1, n + 1).map((node) => [node.key, node.isGenericAttribute ? "int" : true]));
    const all = { ...plan, allocated: fill(123) };
    assert.deepEqual(points(t, all), { ascendancy: 0, ascLimit: 8, available: 123, passive: 123 });
    assert.ok(validPlan(t, all));
    assert.ok(!validPlan(t, { ...all, allocated: fill(124) }));
    const entry = { allocated: all.allocated, ascendancy: null, title: "Before respec" };
    assert.ok(validPlan(t, { ...plan, milestones: [entry] }));
    assert.ok(!validPlan(t, { ...plan, milestones: [{ ...entry, allocated: fill(124) }] }));
    const sets = { 1: fill(24), 2: fill(24) };
    assert.ok(validPlan(t, { ...plan, sets }));
    assert.equal(points(t, { ...plan, sets }).passive, 24);
    assert.ok(!validPlan(t, { ...plan, sets: { ...sets, 1: fill(25) } }));
  }
});

test("three point preview, grouped allocation and cascading refund are reversible edits", () => {
  const plan = blank(tree);
  const history = new History(plan);
  const route = preview(tree, plan, "1755");
  assert.deepEqual(route.ids, ["4739", "18845", "1755"]);
  assert.equal(route.cost, 3);
  assert.equal(route.limit, 123);
  assert.equal(points(tree, plan).passive, 0);
  const limited = { ...tree, limits: { ...tree.limits, level: 3, quests: 0 } };
  const blocked = preview(limited, plan, "1755");
  assert.match(blocked.reason, /Only 2 available/);
  assert.equal(applyRoute(limited, plan, blocked, "int"), plan);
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
  assert.deepEqual(points(tree, asc), { ascendancy: 1, ascLimit: 8, available: 123, passive: 0 });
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
  changed.choices.grantTabs["Queen's Procession"] = [{ description: "Applies [Impale].", name: "Follow-up" }];
  const withTab = grantChange(latest, changed);
  assert.equal(withTab.after.at(-1), "Follow-up · Applies Impale.");
  assert.ok(!withTab.before.includes(withTab.after.at(-1)));
  delete changed.choices.grantTabs["Queen's Procession"];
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
  assert.deepEqual(points(tree, candidate), { ascendancy: 8, ascLimit: 8, available: 123, passive: 33 });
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
  altered.limits = { ...altered.limits, level: 3, quests: 0 };
  assert.equal(compare(old, draft, altered).repair, null);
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

function take(t, plan, key, choices = {}, set = null) {
  const route = preview(t, plan, key, plan.ascendancy, { choices, set });
  assert.equal(route.reason, undefined, route.reason);
  assert.ok(!route.unresolved);
  const updated = applyRoute(t, plan, route, "int");
  assert.notEqual(updated, plan);
  assert.ok(validPlan(t, updated));
  return updated;
}

test("all 45 inline effects and five exclusive children resolve as a single choice per socket in both exports", () => {
  for (const graph of exportsByVersion.values()) {
    let count = 0;
    for (const character of graph.classes) {
      const t = makeTree(graph, character.name);
      for (const [key, options] of Object.entries(graph.choices.options)) {
        const node = t.nodes.get(key);
        if (!t.starts.has(node.ascendancyId)) continue;
        const start = { ...blank(t), ascendancy: node.ascendancyId };
        const route = preview(t, start, key);
        assert.equal(route.unresolved, true);
        assert.equal(applyRoute(t, start, route, "str"), start);
        const picks = Object.fromEntries(route.choices.map((n) => [n.key, n.options.keys().next().value]));
        for (const option of options) {
          const updated = take(t, start, key, { ...picks, [key]: option.key });
          assert.equal(updated.allocated[key], option.key);
          assert.equal(points(t, updated).ascendancy, route.cost);
          const invalid = { ...updated, allocated: { ...updated.allocated, [key]: true } };
          assert.ok(!validPlan(t, invalid));
          const choice = node.options.get(option.key);
          const { passives } = gameFile(t, updated).file;
          if (choice.child) {
            assert.ok(passives.includes(node.passiveId));
            assert.ok(passives.includes(t.nodes.get(choice.key).passiveId));
          } else {
            assert.equal(passives.find((p) => p.id === node.passiveId).additional_text, `Choose ${choice.stats.join(" · ")}`);
          }
          const effects = choice.effects;
          for (const effect of effects) {
            assert.doesNotMatch(effect.text, /[<>{}[\]]/);
            if (effect.description) assert.ok(findNodes(t, effect.skill, start.ascendancy).some((n) => n.key === key));
          }
          count++;
        }
      }
    }
    assert.equal(count, 50);
  }
});

test("a chosen effect is searchable, contributes only its own bonuses and survives upgrade or is explicitly flagged", () => {
  const t = makeTree(first, "Ranger");
  const start = { ...blank(t), ascendancy: "Ranger1" };
  const route = preview(t, start, "12033");
  assert.deepEqual(route.ids, ["61461", "42416", "46854", "12033"]);
  assert.ok(findNodes(t, "scaling down with distance").some((n) => n.key === "42416"));
  const plan = take(t, start, "12033", { 42416: "41875" });
  const names = totals(t, plan)
    .entries.map((row) => row.name)
    .join(" ");
  assert.match(names, /scaling down/);
  assert.doesNotMatch(names, /scaling up/);
  const switched = take(t, plan, "42416", { 42416: "59542" });
  assert.match(
    totals(t, switched)
      .entries.map((row) => row.name)
      .join(" "),
    /scaling up/,
  );
  assert.equal(points(t, switched).ascendancy, 4);
  const next = makeTree(latest, "Ranger");
  assert.deepEqual(compare(t, plan, next).candidate.allocated, plan.allocated);
  const changed = structuredClone(latest);
  changed.choices.options["42416"].pop();
  const review = compare(t, plan, makeTree(changed, "Ranger"));
  assert.match(review.changes[0], /Choice unavailable/);
  assert.ok(review.detached.includes("Endless Munitions"));
  assert.equal(review.repair, null);
  assert.equal(review.valid, true);
});

test("Path Seeker charges once, grants points and an alternate start, then reviews disconnected paths on switching", () => {
  const t = makeTree(latest, "Ranger");
  const start = { ...blank(t), ascendancy: "Ranger3" };
  const plan = take(t, start, "12795");
  assert.deepEqual(plan.allocated, { 12183: true, 16433: "12795" });
  assert.equal(points(t, plan).available, 128);
  assert.equal(preview(t, plan, "4739").cost, 1);
  assert.ok(!validPlan(t, { ...plan, allocated: { ...plan.allocated, 57253: true } }));
  const spell = take(t, plan, "4739");
  const change = preview(t, spell, "57253");
  assert.equal(change.change, true);
  assert.deepEqual(change.ids, ["4739"]);
  assert.equal(change.plan.allocated["16433"], "57253");
  assert.equal(preview(t, change.plan, "3936").cost, 1);
  const refund = preview(t, spell, "12183");
  assert.deepEqual(new Set(refund.ids), new Set(["12183", "16433", "4739"]));
  assert.deepEqual(applyRoute(t, spell, refund), start);
});

test("Traveller's Wisdom replaces the attribute and counts only the chosen effects on both releases", () => {
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Ranger");
    const start = { ...blank(t), ascendancy: "Ranger3" };
    assert.equal(findNodes(t, "Traveller’s Wisdom", start.ascendancy)[0].key, "46454");
    const wisdom = take(t, start, "46454", { 16433: "12795" });
    const path = preview(t, wisdom, "18407");
    assert.equal(path.attributes, 2);
    for (const [value, name, category] of [
      ["damage", "Increased Damage", "Offence"],
      ["defences", "Increased Armour, Evasion and Energy Shield", "Defence"],
      ["efficiency", "Increased Cost Efficiency", "Other"],
    ]) {
      const plan = applyRoute(t, wisdom, path, value);
      assert.ok(validPlan(t, plan));
      const summary = totals(t, plan);
      assert.deepEqual(summary.attributes, t.character.base);
      assert.ok(summary.entries.some((e) => e.name === name && e.amount === "+10%" && e.category === category));
      assert.ok(!summary.entries.some((e) => e.name.includes("can instead grant")));
      const loss = preview(t, plan, "46454");
      assert.deepEqual(loss.ids, ["46454"]);
      assert.equal(loss.reassigned.length, 2);
      assert.ok(validPlan(t, loss.plan));
      assert.equal(totals(t, loss.plan).attributes.dex, t.character.base.dex + 10);
      assert.ok(!validPlan(t, { ...loss.plan, allocated: { ...loss.plan.allocated, 22419: value } }));
    }
    assert.ok(!validPlan(t, applyRoute(t, wisdom, path, "speed")));
  }
});

test("Wisdom effects in different weapon sets survive milestones and upgrades and are reviewed on indirect refunds", () => {
  const t = makeTree(first, "Ranger");
  const start = { ...blank(t), ascendancy: "Ranger3" };
  const wisdom = take(t, start, "46454", { 16433: "12795" });
  const path = take(t, wisdom, "4739");
  const sets = { 1: { 22419: "damage" }, 2: { 22419: "defences" } };
  const plan = { ...path, milestones: [{ allocated: path.allocated, ascendancy: path.ascendancy, sets, title: "Act 3" }], sets };
  assert.ok(validPlan(t, plan));
  assert.ok(totals(t, plan, "1").entries.some((e) => e.name === "Increased Damage" && e.value === 5));
  assert.ok(!totals(t, plan, "2").entries.some((e) => e.name === "Increased Damage"));
  const upgrade = compare(t, plan, makeTree(latest, "Ranger"));
  assert.ok(upgrade.valid);
  assert.deepEqual(upgrade.candidate.sets, sets);
  assert.deepEqual(upgrade.candidate.milestones, plan.milestones);
  const branch = preview(t, plan, "36676");
  assert.ok(branch.ids.includes("46454"));
  assert.deepEqual(branch.plan.sets, { 1: { 22419: "dex" }, 2: { 22419: "dex" } });
  assert.deepEqual(
    branch.reassigned.map((entry) => entry.set),
    ["1", "2"],
  );
  assert.ok(validPlan(t, branch.plan));
  assert.deepEqual(branch.plan.milestones, plan.milestones);
  assert.ok(!validPlan(t, { ...branch.plan, sets }));
});

test("a partial Wisdom repair identifies which equally named milestone keeps each set's effect", () => {
  const t = makeTree(first, "Ranger");
  const ascendancy = "Ranger3";
  const allocated = { 4739: true, 12183: true, 16433: "12795", 36676: true, 46454: true };
  const sets = { 1: { 22419: "damage" }, 2: { 22419: "efficiency" } };
  const entry = { allocated, ascendancy, sets, title: "2 points" };
  const milestones = [entry, { ...entry, allocated: { ...allocated, 9798: true } }];
  const build = { ...blank(t), ascendancy, milestones };
  assert.ok(validPlan(t, build));
  const changed = structuredClone(latest);
  changed.nodes["36676"].id = "ReplacementPassivePoints";
  changed.limits.ascendancy = 4;
  changed.choices.wisdom.effects.efficiency = "8% increased Cost [Efficiency]";
  const { repair } = compare(t, build, makeTree(changed, "Ranger"));
  const [restored, fallback] = repair.plan.milestones;
  assert.deepEqual(restored, entry);
  assert.equal(fallback.title, entry.title);
  assert.equal(fallback.sets[2]["22419"], "dex");
  assert.equal(repair.effects[0].name, "1. 2 points · Set 2 · Attribute");
  assert.deepEqual(repair.remaining, ["2. 2 points · Traveller's Wisdom"]);
  const warnings = repair.changes.filter((line) => line.endsWith("→ DEX"));
  assert.equal(warnings.length, 2);
  assert.ok(warnings.every((line) => line.startsWith("2. 2 points · Set ")));
});

test("Wisdom upgrades compare the retained effect or give a single concrete fallback", () => {
  const t = makeTree(first, "Ranger");
  const wisdom = take(t, { ...blank(t), ascendancy: "Ranger3" }, "46454", { 16433: "12795" });
  const plan = applyRoute(t, wisdom, preview(t, wisdom, "22419"), "efficiency");
  const changed = structuredClone(latest);
  changed.choices.wisdom.effects.efficiency = "8% increased Cost [Efficiency]";
  changed.nodes["36676"].id = "ReplacementPassivePoints";
  const review = compare(t, plan, makeTree(changed, "Ranger"));
  assert.equal(review.candidate.allocated["22419"], "dex");
  assert.deepEqual(review.effects, []);
  assert.equal(review.repair.plan.allocated["22419"], "efficiency");
  assert.deepEqual(review.repair.effects[0].after, ["8% increased Cost Efficiency"]);

  changed.choices.wisdom = null;
  changed.nodes["46454"].id = "ReplacementNotable";
  const lost = compare(t, plan, makeTree(changed, "Ranger"));
  assert.equal(lost.candidate.allocated["22419"], "dex");
  assert.ok(lost.changes.some((line) => line.includes("5% increased Cost Efficiency → DEX")));
  assert.deepEqual(lost.effects, []);

  // An unrelated weapon branch is still repairable after the fallback.
  const sets = { 1: { 1755: true, 18845: true } };
  assert.ok(validPlan(t, { ...plan, sets }));
  changed.nodes["18845"].id = "ReplacementSpellDamage";
  const next = makeTree(changed, "Ranger");
  const { repair } = compare(t, { ...plan, sets }, next);
  assert.ok(repair);
  assert.deepEqual(repair.plan.sets, sets);
  assert.equal(repair.plan.allocated["22419"], "dex");
  assert.ok(repair.changes.some((line) => line.includes("5% increased Cost Efficiency → DEX")));
  assert.ok(validPlan(next, repair.plan));
});

function oracle(t, keystone = "49547") {
  const start = { ...blank(t), ascendancy: "Druid1" };
  return take(t, take(t, start, "32905"), keystone);
}

test("Entwined Realities offers single purchases at the pinned radius, still charging points and enforcing locks", () => {
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Druid");
    const plan = oracle(t);
    const near = preview(t, plan, "13468");
    assert.equal(near.via, "Scarred Faith");
    assert.deepEqual(near.ids, ["13468"]);
    assert.equal(near.cost, 1);
    assert.equal(near.after, near.used + 1);
    assert.equal(preview(t, plan, "41620").cost, graph === latest ? 1 : 5);
    assert.equal(preview(t, plan, "15580").cost, 2);
    assert.match(preview(t, plan, "21251").reason, /anointment/);
    const shared = take(t, plan, "13468");
    const split = take(t, shared, "16940", {}, "2");
    assert.deepEqual(split.sets, { 2: { 16940: true } });
    assert.equal(points(t, split).passive, points(t, plan).passive + 2);
    for (const key of ["32905", "49547", "28002", "5571"]) {
      const loss = preview(t, split, key);
      assert.ok(loss.ids.includes("13468"));
      assert.ok(loss.removed.some((entry) => entry.key === "16940" && entry.set === "2"));
      assert.ok(validPlan(t, loss.plan));
      const allocated = { ...split.allocated };
      delete allocated[key];
      assert.ok(!validPlan(t, { ...split, allocated }));
    }
    const full = { ...t, limits: { ...t.limits, level: 8, quests: 0 } };
    assert.match(preview(full, plan, "13468").reason, /Only 0 available/);
    assert.ok(!validPlan(full, shared));
  }
});

test("radius passives never extend a path until connected, and reconnecting pays only for the gaps", () => {
  const t = makeTree(latest, "Druid");
  const base = oracle(t, "52");
  const detached = applyRoute(t, base, preview(t, base, "32474"), "dex");
  assert.ok(validPlan(t, detached));
  assert.ok(!validPlan(t, { ...detached, allocated: { ...detached.allocated, 29611: "int" } }));
  for (const set of [null, "1"]) {
    const route = preview(t, detached, "29611", "Druid1", { set });
    assert.deepEqual(route.connections, ["32474"]);
    assert.deepEqual(route.ids, ["47931", "29611"]);
    assert.equal(route.cost, 2);
    const extended = applyRoute(t, detached, route, "int");
    assert.ok(validPlan(t, extended));
    assert.equal(extended.allocated["32474"], "dex");
    assert.ok(!extended.sets?.[set]?.["32474"]);
    const loss = preview(t, extended, "32905");
    assert.equal(loss.plan.allocated["32474"], set ? undefined : "dex");
    assert.ok(validPlan(t, loss.plan));
  }
  const kinship = oracle(t, "41861");
  assert.equal(preview(t, kinship, "6230").cost, 5);
});

test("radius allocations can satisfy the three Chalice requirements, independently for each set", () => {
  const t = makeTree(latest, "Druid");
  const base = oracle(t, "25100");
  const two = take(t, take(t, base, "19195"), "4914");
  const all = take(t, two, "56156", {}, "1");
  assert.match(preview(t, all, "60267").reason, /Tempered Chalice/);
  assert.match(preview(t, all, "60267", "Druid1", { set: "2" }).reason, /Tempered Chalice/);
  const cup = take(t, all, "60267", {}, "1");
  assert.deepEqual(cup.sets["1"], { 56156: true, 60267: true });
  assert.deepEqual(preview(t, cup, "19195").ids, ["19195", "60267"]);
  assert.deepEqual(preview(t, cup, "56156", "Druid1", { set: "1" }).ids, ["56156", "60267"]);
});

test("overlapping Oracle circles keep an allocation until the last anchor is lost", () => {
  const t = makeTree(latest, "Druid");
  const both = take(t, oracle(t, "52"), "55048");
  const passives = take(t, both, "2672");
  const firstLoss = preview(t, passives, "52");
  assert.deepEqual(firstLoss.ids, ["52"]);
  assert.ok(firstLoss.plan.allocated["2672"]);
  assert.ok(validPlan(t, firstLoss.plan));
  const secondLoss = preview(t, firstLoss.plan, "55048");
  assert.ok(secondLoss.ids.includes("2672"));
});

test("version comparison preserves in-range Oracle choices and offers repairs only for lost reach", () => {
  const t = makeTree(latest, "Druid");
  const old = makeTree(first, "Druid");
  const both = take(t, take(t, oracle(t), "13468"), "16940", {}, "2");
  const earlier = compare(t, both, old);
  assert.ok(earlier.valid);
  assert.deepEqual(earlier.detached, []);
  const milestone = { allocated: both.allocated, ascendancy: both.ascendancy, sets: both.sets, title: "Oracle" };
  const narrowed = compare(t, { ...take(t, both, "41620"), milestones: [milestone] }, old);
  assert.deepEqual(narrowed.detached, ["Bear's Roar"]);
  assert.equal(narrowed.repair.additions.length, 4);
  assert.ok(validPlan(old, narrowed.repair.plan));
  assert.deepEqual(narrowed.repair.plan.sets, both.sets);
  assert.deepEqual(narrowed.repair.plan.milestones, [milestone]);
  const widened = compare(old, narrowed.candidate, t);
  assert.ok(widened.valid);
  assert.deepEqual(widened.detached, []);
  assert.ok(widened.effects.some((e) => e.name === "Entwined Realities"));
});

test("Warband and Oracle gates require the right effect and collapse on refund", () => {
  const duelist = makeTree(latest, "Duelist");
  const start = { ...blank(duelist), ascendancy: "Duelist1" };
  assert.match(preview(duelist, start, "5252").reason, /Conduit of the Stormy Seas/);
  const unlocked = take(duelist, start, "635", { 635: "20051" });
  assert.ok(preview(duelist, unlocked, "2714").reason);
  const plan = take(duelist, unlocked, "5252");
  const switched = preview(duelist, plan, "635", "Duelist1", { choices: { 635: "19007" } });
  assert.deepEqual(switched.ids, ["5252"]);
  assert.equal(switched.plan.allocated["635"], "19007");
  assert.ok(!validPlan(duelist, { ...plan, allocated: { ...plan.allocated, 635: "19007" } }));
  const oracle = makeTree(latest, "Druid");
  const empty = { ...blank(oracle), ascendancy: "Druid1" };
  assert.match(preview(oracle, empty, "479").reason, /Unseen Path/);
  const seen = take(oracle, take(oracle, empty, "5571"), "479");
  const loss = preview(oracle, seen, "5571");
  assert.ok(loss.ids.includes("479"));
  assert.ok(validPlan(oracle, loss.plan));
});

test("all explicit requirements must be allocated, including for free passives", () => {
  const t = makeTree(latest, "Huntress");
  let plan = { ...blank(t), ascendancy: "Huntress2" };
  for (const key of ["41401", "62743", "46070"]) {
    assert.ok(preview(t, plan, "28254").reason);
    plan = take(t, plan, key);
  }
  const sacred = take(t, plan, "28254");
  assert.equal(points(t, sacred).ascendancy, 6);
  assert.ok(preview(t, sacred, "41401").ids.includes("28254"));
  const base = take(tree, blank(tree), "8827");
  assert.match(preview(tree, base, "22247").reason, /Vial of Blood/);
  const vial = take(tree, take(tree, base, "6475"), "22247");
  assert.ok(preview(tree, vial, "8827").ids.includes("22247"));
});

test("weapon sets reserve the largest branch, never act as shared roots, and lose every dependent on refund", () => {
  const start = blank(tree);
  const limited = { ...tree, limits: { ...tree.limits, level: 2, quests: 2 } };
  let plan = take(tree, start, "4739");
  plan = take(tree, plan, "1755", {}, "1");
  plan = take(tree, plan, "22419", {}, "2");
  assert.equal(points(tree, plan).passive, 3);
  assert.equal(totals(tree, plan, "2").attributes.int, totals(tree, plan).attributes.int + 5);
  assert.ok(preview(limited, plan, "44871").reason);
  assert.ok(validPlan(limited, plan));
  assert.ok(!validPlan({ ...tree, limits: { ...tree.limits, quests: 1 } }, plan));
  assert.ok(!validPlan(tree, { ...start, sets: plan.sets }));
  assert.ok(!validPlan(tree, { ...plan, sets: { 3: { 4739: true } } }));
  const loss = preview(tree, plan, "4739");
  assert.equal(loss.removed.length, 4);
  assert.deepEqual([loss.cost, loss.used, loss.after, loss.limit], [3, 3, 0, 123]);
  assert.deepEqual(loss.plan, start);
  for (const node of [
    Array.from(tree.nodes.values()).find((n) => n.isKeystone),
    Array.from(tree.nodes.values()).find((n) => n.isJewelSocket),
  ])
    assert.match(preview(tree, plan, node.key, null, { set: "1" }).reason, /Shared/);
});

test("native .build files use the original socket IDs and only game fields on both patches", () => {
  for (const graph of exportsByVersion.values()) {
    const t = makeTree(graph, "Sorceress");
    const plan = exampleBuild(t, { ...blank(t), ascendancy: "Sorceress1", id: "private", sequence: 12 });
    const report = gameFile(t, plan);
    assert.deepEqual(report.errors, []);
    assert.equal(report.filename, "Spark.build");
    assert.deepEqual(Object.keys(report.file).sort(), ["ascendancy", "name", "passives"]);
    assert.equal(report.file.passives.length, 41);
    const ids = report.file.passives.map((p) => p.id ?? p);
    assert.deepEqual(
      ids,
      Object.keys(plan.allocated).map((key) => graph.nodes[key].id),
    );
    assert.equal(report.file.passives.filter((p) => p.additional_text?.includes("Intelligence")).length, 18);
    const warrior = makeTree(graph, "Warrior");
    const start = take(warrior, blank(warrior), "3936");
    assert.notEqual(warrior.nodes.get("3936").id, "melee17");
    assert.ok(gameFile(warrior, start).file.passives.includes("melee17"));
    const witch = makeTree(graph, "Witch");
    const alternate = take(witch, { ...blank(witch), ascendancy: "Witch3b" }, "2516");
    const file = gameFile(witch, alternate).file;
    assert.equal(file.ascendancy, "Witch3b");
    assert.ok(file.passives.includes(graph.nodes["2516"].id));
  }
});

test("game files distinguish inline options, child skills, Wisdom and both sets on one socket", () => {
  const t = makeTree(latest, "Ranger");
  const deadeye = take(t, { ...blank(t), ascendancy: "Ranger1" }, "12033", { 42416: "41875" });
  const tip = gameFile(t, deadeye).file.passives.find((p) => p.id === latest.nodes["42416"].id);
  assert.match(tip.additional_text, /scaling down/);
  assert.doesNotMatch(tip.additional_text, /scaling up|\[|<underline>/);
  const path = take(t, { ...blank(t), ascendancy: "Ranger3" }, "46454", { 16433: "12795" });
  const sets = { 1: { 22419: "damage" }, 2: { 22419: "efficiency" } };
  const plan = { ...take(t, path, "4739"), sets };
  const { file } = gameFile(t, plan);
  for (const key of ["16433", "12795"]) assert.ok(file.passives.includes(latest.nodes[key].id));
  const id = latest.nodes["22419"].id;
  assert.deepEqual(
    file.passives.filter((p) => p.id === id),
    [
      { additional_text: "Choose 5% increased Damage", id, weapon_set: 1 },
      { additional_text: "Choose 5% increased Cost Efficiency", id, weapon_set: 2 },
    ],
  );
  const druid = makeTree(latest, "Druid");
  assert.ok(gameFile(druid, take(druid, oracle(druid), "13468")).file.passives.includes(latest.nodes["13468"].id));
});

test("unsupported, missing and invalid allocations never yield a partial game file", () => {
  const t = makeTree(latest, "Duelist");
  const base = take(t, { ...blank(t), ascendancy: "Duelist1" }, "50042");
  const firstSet = take(t, base, "8478", {}, "1");
  assert.ok(gameFile(t, firstSet).file.passives.some((p) => p.weapon_set === 1 && p.additional_text.includes("weapon set 1")));
  const third = take(t, firstSet, "32805", {}, "3");
  const result = gameFile(t, third);
  assert.equal(result.file, undefined);
  assert.match(result.errors.join(" "), /third weapon set.*Weapon Mastery/);
  for (const plan of [blank(t), { ...base, revision: first.revision }, { ...base, allocated: { 9999999: true } }]) {
    assert.ok(gameFile(t, plan).errors.length);
    assert.equal(gameFile(t, plan).file, undefined);
  }
  assert.equal(gameFile(t, firstSet, 2).file, undefined);
  t.nodes.get("50042").passiveId = null;
  assert.match(gameFile(t, firstSet).errors[0], /no game ID/);
});

test("game filenames are local safe suggestions even with a long Unicode title", () => {
  const plan = take(tree, blank(tree), "4739");
  for (const name of ["CON", "😊".repeat(60), '.../a\\b:"*?<>| .', " ... "]) {
    const entry = { allocated: plan.allocated, ascendancy: null, title: name };
    const report = gameFile(tree, { ...plan, milestones: [entry], name }, 0);
    assert.ok(report.filename.endsWith(".build"));
    assert.ok(Buffer.byteLength(report.filename) <= 255);
    assert.doesNotMatch(report.filename, /[\\/:*?"<>|]|^\./);
  }
  for (const name of ["CON", "COM¹", "LPT².example", "aux .act", "CONIN$", "conout$.more"]) {
    assert.equal(gameFile(tree, { ...plan, name }).filename, `YAP - ${name}.build`);
  }
  const reserved = gameFile(tree, { ...plan, name: "AUX?.act" });
  assert.equal(reserved.filename, "YAP - AUX .act.build");
  assert.equal(reserved.file.name, "AUX?.act");
  const build = {
    ...plan,
    milestones: ["One", "Two"].map((title) => ({ allocated: plan.allocated, ascendancy: null, title })),
    name: "😊".repeat(60),
  };
  assert.match(gameFile(tree, build, 0).filename, /1\. One\.build$/);
  assert.match(gameFile(tree, build, 1).filename, /2\. Two\.build$/);
});

test("Manifold Master grants one free mastery per set, a third set and six conversions, Weapon Master converts up to 100", () => {
  const t = makeTree(first, "Duelist");
  const empty = { ...blank(t), ascendancy: "Duelist1" };
  const base = take(t, empty, "50042");
  let plan = take(t, base, "8478", {}, "1");
  assert.equal(points(t, plan).ascendancy, 2);
  assert.equal(points(t, plan).passive, 0);
  assert.match(preview(t, plan, "32805", plan.ascendancy, { set: "1" }).reason, /current mastery/);
  plan = take(t, plan, "32805", {}, "3");
  plan = take(t, plan, "59915", {}, "3");
  assert.equal(preview(t, base, "59915", base.ascendancy, { set: "2" }).limit, 30);
  assert.equal(preview(t, plan, "50042").removed.length, 4);
  assert.deepEqual(compare(t, plan, makeTree(latest, "Duelist")).candidate.sets, plan.sets);
  const merc = makeTree(latest, "Mercenary");
  merc.limits = { ...merc.limits, quests: 0 };
  const conversion = take(merc, { ...blank(merc), ascendancy: "Mercenary2" }, "8272");
  const shared = take(merc, conversion, "59915", {}, "1");
  assert.equal(preview(merc, conversion, "59915", "Mercenary2", { set: "1" }).limit, 99);
  assert.match(preview(merc, shared, "8272").reason, /Refund the extra/);
});

test("notes must be well-formed and within the overview and milestone limits before loading or exporting", () => {
  const tree = makeTree(latest, "Sorceress");
  const entry = { allocated: { 4739: true }, ascendancy: null, notes: "🌟".repeat(1000), title: "Act 1" };
  const build = { ...blank(tree), milestones: [entry], notes: "界".repeat(8000) };
  assert.ok(validPlan(tree, build));
  assert.equal(gameFile(tree, build).file, undefined);
  for (const bad of [null, 1, [], {}, "\ud800", "bad\0text", `${build.notes}x`]) {
    assert.equal(validPlan(tree, { ...build, notes: bad }), false);
    const invalid = { ...build, milestones: [{ ...entry, notes: bad }] };
    assert.equal(validPlan(tree, invalid), false);
    assert.equal(gameFile(tree, invalid, 0, { includeNotes: true }).file, undefined);
  }
  assert.equal(validPlan(tree, { ...build, milestones: [{ ...entry, notes: `${entry.notes}x` }] }), false);
});

test("upgrades can reconnect detached paths independently in each weapon set and milestone", () => {
  const old = makeTree(first, "Sorceress");
  let plan = take(old, blank(old), "4739");
  for (const set of ["1", "2"]) plan = take(old, plan, "1755", {}, set);
  const entry = { allocated: plan.allocated, ascendancy: null, notes: "Use the second set.", sets: { 2: plan.sets[2] }, title: "Act 2" };
  const build = { ...plan, milestones: [entry], notes: "Overview" };
  const changed = structuredClone(latest);
  changed.nodes["18845"].id = "replacement";
  changed.nodes["18845"].name = "New passive";
  const next = makeTree(changed, "Sorceress");
  const { candidate, repair, detached } = compare(old, build, next);
  assert.equal(detached.length, 3);
  assert.equal(candidate.sets, undefined);
  assert.equal(candidate.milestones[0].sets, undefined);
  assert.equal(candidate.notes, build.notes);
  assert.equal(candidate.milestones[0].notes, entry.notes);
  assert.equal(repair.plan.notes, build.notes);
  assert.deepEqual(repair?.additions, ["Set 1 · New passive", "Set 2 · New passive", "1. Act 2 · Set 2 · New passive"]);
  assert.deepEqual(repair.plan.allocated, { 4739: true });
  assert.deepEqual(repair.plan.sets, plan.sets);
  assert.deepEqual(repair.plan.milestones, [entry]);
  assert.ok(validPlan(next, repair.plan));
  assert.equal(points(next, repair.plan).passive, 3);
  next.limits = { ...next.limits, quests: 1 };
  assert.equal(compare(old, build, next).repair, null);
});

test("reconnecting a set skips a locked replacement when another legal route exists", () => {
  const old = makeTree(first, "Duelist");
  const plan = take(old, blank(old), "97", {}, "1");
  assert.deepEqual(plan.sets[1], { 97: true, 59915: true });
  const changed = structuredClone(latest);
  changed.classes.find((c) => c.name === "Duelist").overrides["59915"].id = "replacement";
  changed.nodes["59915"].unlockConstraint = { nodes: [2455] };
  const next = makeTree(changed, "Duelist");
  const { candidate, repair } = compare(old, plan, next);
  assert.equal(candidate.sets, undefined);
  assert.deepEqual(repair?.plan.sets, { 1: { 97: true, 59779: true } });
  assert.ok(validPlan(next, repair.plan));
});

test("milestone upgrades project choices and sets onto the new IDs and identify losses by title", () => {
  const t = makeTree(first, "Ranger");
  const entry = { allocated: { 42416: "41875", 61461: true }, ascendancy: "Ranger1", sets: { 1: { 56651: true } }, title: "Act 2" };
  const plan = { ...blank(t), milestones: [entry] };
  assert.ok(validPlan(t, plan));
  const next = makeTree(latest, "Ranger");
  const result = compare(t, plan, next);
  assert.ok(result.valid);
  assert.deepEqual(result.candidate.milestones, [entry]);
  const change = structuredClone(latest);
  change.nodes["56651"].id = "different-game-id";
  change.choices.options["42416"].pop();
  const review = compare(t, plan, makeTree(change, "Ranger"));
  assert.equal(review.changes.filter((x) => x.startsWith("1. Act 2 · ")).length, 2);
  assert.deepEqual(review.candidate.milestones[0].allocated, { 61461: true });
  assert.equal(review.candidate.milestones[0].sets, undefined);
  assert.deepEqual(plan.milestones, [entry]);
  assert.ok(validPlan(t, { ...plan, milestones: [entry, entry, { ...entry, title: "😀".repeat(60) }] }));
  assert.ok(validPlan(t, { ...plan, milestones: Array(100).fill(entry) }));
  for (const invalid of [
    null,
    [null],
    {},
    Array(101).fill(entry),
    [{ ...entry, title: undefined }],
    [{ ...entry, title: " \t" }],
    [{ ...entry, title: null }],
    [{ ...entry, title: "bad\0" }],
    [{ ...entry, title: "😀".repeat(61) }],
    [{ ...entry, class: "Sorceress" }],
    [{ ...entry, milestones: [] }],
    [{ ...entry, quests: 0 }],
  ]) {
    assert.ok(!validPlan(t, { ...plan, milestones: invalid }));
    assert.ok(!validPlan(t, { ...plan, milestones: invalid }, plan));
  }
});

test("choice instructions are not passive bonuses and permanent effects still count", () => {
  const duelist = makeTree(latest, "Duelist");
  let plan = take(duelist, { ...blank(duelist), ascendancy: "Duelist1" }, "34566", { 30726: "19496", 34566: "37" });
  plan = take(duelist, plan, "635", { 635: "20051" });
  const lines = totals(duelist, plan).entries.map((row) => row.name);
  assert.ok(!lines.some((line) => /^(Select|Choose) /.test(line)));
  assert.ok(lines.includes("Grants Skill: Conduit of the Stormy Seas"));
  assert.ok(lines.includes("Increased Strength"));
  const monk = makeTree(latest, "Monk");
  const lucid = take(monk, { ...blank(monk), ascendancy: "Monk3" }, "52395", { 52395: "26283" });
  assert.ok(totals(monk, lucid).entries.some((row) => row.name.includes("Remnants you create")));
});

test("same-named choices can override or omit an inherited action", () => {
  const choices = { grantTabs: { Skill: [{ description: "Main.", name: "Main action" }] } };
  const labels = (tabs) => {
    const node = { name: "Choice" };
    readEffects(node, ["Grants Skill: <underline>{Skill}"], new Map(), {
      choices,
      grants: { Skill: { description: "Enter Stealth.", tabs } },
    });
    return node.effects[0].tabs.map((tab) => tab.name);
  };
  assert.deepEqual(labels(), ["Main action"]);
  assert.deepEqual(labels([]), []);
  assert.deepEqual(labels([{ description: "Alternate.", name: "Alternate" }]), ["Alternate"]);
});
