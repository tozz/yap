import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { gunzipSync } from "node:zlib";
import { gameFile } from "./game_file.js";
import { gemLabel } from "./gem_picker.js";
import { latestGems, loadGems, makeCatalogue, searchGems, setName, socketIssue } from "./gems.js";
import { snapshot, withSnapshot } from "./milestones.js";
import { persistedPlan, readBuild, writeLocal } from "./saves.js";
import { compare, makeTree, preview, validPlan } from "./tree.js";

const dir = new URL("../../../priv/", import.meta.url);

function releases(folder) {
  const files = readdirSync(new URL(folder, dir)).filter((file) => file.endsWith(".json.gz"));
  return files.map((file) => JSON.parse(gunzipSync(readFileSync(new URL(`${folder}/${file}`, dir)))));
}

const data = releases("gems");
const graphs = releases("trees");
for (const graph of graphs) graph.choices = JSON.parse(readFileSync(new URL(`trees/${graph.revision}-choices.json`, dir))).choices;
const dataset = { gems: JSON.stringify(Object.fromEntries(data.map((gem) => [gem.patch, gem.revision]))) };

function attach(graph, character = "Sorceress") {
  const tree = makeTree(graph, character);
  const revision = latestGems(dataset, tree.version);
  tree.catalogue = makeCatalogue(
    data.find((release) => release.revision === revision),
    revision,
    tree.version,
  );
  return tree;
}
const old = attach(graphs.find((g) => g.version === "1.0.0c"));
const current = graphs.find((g) => g.version === "1.0.1");
const tree = attach(current);
const { gems } = tree.catalogue;
const spark = "SkillGemSpark";
const arc = "SkillGemArc";
const ice = "SkillGemHeraldOfIce";
const rapid = "SupportGemArcaneTempo";
const speed = "SupportGemAcceleration";
const lineage = "SupportGemRakiatasFlow";
const row = (id, supports = [], set = "all") => ({ id, set, supports });
const base = (t) => ({
  allocated: {},
  ascendancy: null,
  class: t.character.name,
  id: "local",
  name: "Storm",
  revision: t.revision,
  sequence: 1,
  version: t.version,
});
const draft = (skills, t = tree) => ({ ...base(t), gem_revision: t.catalogue.revision, skills });
const step = (skills, title = "Act 2") => ({ allocated: {}, ascendancy: null, title, ...(skills ? { skills } : {}) });

test("gem selection binds to the matching immutable release and never falls forward", async (t) => {
  assert.notEqual(tree.catalogue.revision, old.catalogue.revision);
  assert.equal(latestGems(dataset, "1.0.0c"), old.catalogue.revision);
  assert.equal(latestGems(dataset, "1.0.10"), undefined);
  assert.equal(latestGems(dataset, "1.0.0 Preview"), undefined);
  assert.ok(!old.catalogue.gems.has("SupportGemToxicResidue"));
  assert.equal(gems.get("SupportGemToxicResidue").name, "Toxic Residue");
  for (const { catalogue } of [old, tree]) {
    for (const key of [spark, ice, speed, lineage]) {
      assert.equal(catalogue.gems.get(key).icon, `/gems/${catalogue.revision}/icons/${key}.webp`);
    }
  }
  const latest = data.find((entry) => entry.patch === "1.0.1");
  const download = t.mock.method(globalThis, "fetch", async () => ({ json: async () => latest, ok: true }));
  await assert.rejects(loadGems(tree, "../bad"), /Missing gem revision/);
  assert.equal(download.mock.callCount(), 0);
  await assert.rejects(loadGems(old, old.catalogue.revision), /mismatch/);
  await assert.rejects(loadGems(old, tree.catalogue.revision), /mismatch/);
  assert.equal((await loadGems(tree, tree.catalogue.revision)).gems.size, 869);
  assert.equal(download.mock.calls.at(-1).arguments[1].credentials, "omit");
  assert.throws(() => makeCatalogue({ ...latest, gems: {} }, latest.revision, tree.version), /Missing gems/);
});

test("name, effects, families, accents, Spirit and suggested supports use the selected catalogue", () => {
  const active = [...gems.values()].filter((gem) => gem.parts);
  const links = [...gems.values()].filter((gem) => gem.kind === "support");
  assert.equal(searchGems(active, "", "skill").length, 231);
  assert.equal(searchGems(active, "", "spirit").length, 60);
  assert.equal(searchGems(links, "", "lineage").length, 90);
  assert.equal(searchGems(active, "  herald cold  ", "spirit")[0].key, ice);
  assert.equal(searchGems(active, "spark lightning", "all")[0].key, spark);
  assert.equal(searchGems(links, "morrigan’s insight", "lineage")[0].name, "Mórrigan's Insight");
  assert.ok(searchGems(links, "projectile speed", "all").some((gem) => gem.key === speed));
  assert.deepEqual(
    searchGems(links, "", "recommended", [rapid, speed]).map((gem) => gem.key),
    [speed, rapid],
  );
  assert.match(gemLabel(gems.get(ice)), /Spirit · Level 4 · 30 Spirit/);
  assert.match(gemLabel(gems.get("SkillGemSkeletalSniper")), /varies by level/);
  assert.equal(gemLabel(gems.get(lineage)), "Lineage support");
  assert.equal(setName("13"), "Sets I and III");
});

test("support grants are order-independent and cannot satisfy their own requirements", () => {
  const grants = "SupportGemInnervate";
  const depends = "SupportGemPersistence";
  for (const t of [old, tree]) {
    const valid = (...links) => validPlan(t, draft([row(arc, links)], t));
    assert.ok(!valid(depends));
    assert.ok(valid(grants, depends));
    assert.ok(valid(depends, grants));
    assert.ok(valid("SupportGemUnleash"));
    assert.ok(valid("SupportGemHourglass"));
    assert.ok(!valid("SupportGemUnleash", "SupportGemHourglass"));
    assert.ok(!valid("SupportGemHourglass", "SupportGemUnleash"));
    assert.ok(!valid(rapid, "SupportGemArcaneTempoTwo"));
    assert.ok(valid(rapid, speed, "SupportGemHourglass", grants, depends));
    assert.ok(!valid(rapid, speed, "SupportGemHourglass", grants, depends, lineage));
    const sniper = "SkillGemSkeletalSniper";
    for (const link of ["SupportGemVampirism", "SupportGemSilasHunger"]) {
      assert.ok(!validPlan(t, draft([row("SkillGemUnearth", [link])], t)));
      assert.ok(!validPlan(t, draft([row("SkillGemRaiseZombie", [link])], t)));
      assert.ok(validPlan(t, draft([row("SkillGemFlickerStrike", [link])], t)));
    }
    assert.ok(validPlan(t, draft([row(sniper, ["SupportGemMartialTempo"])], t)));
    for (const link of ["SupportGemFrozenSpite", "SupportGemVarashtasBlessing"]) assert.ok(!validPlan(t, draft([row(sniper, [link])], t)));
  }
  assert.match(socketIssue(gems.get(arc), [{ ...gems.get(depends), adds: ["Duration"] }]), /cannot support/);
  assert.match(socketIssue(gems.get(spark), [gems.get(rapid), gems.get(rapid)]), /already linked/);
});

test("limits, exclusive supports and role mismatches also apply to milestones", () => {
  const valid = [row(arc, [rapid, lineage]), row(spark, [rapid]), row(ice, ["SupportGemClarity"])];
  const plan = draft(valid);
  assert.ok(validPlan(tree, { ...plan, milestones: [step(valid), step()] }));
  assert.ok(!validPlan(tree, { ...plan, gem_revision: old.catalogue.revision }));
  assert.ok(!validPlan(tree, { ...base(tree), skills: valid }));
  assert.ok(!validPlan(tree, { ...base(tree), milestones: [step(valid)] }));
  assert.ok(!validPlan(tree, { ...base(tree), gem_revision: tree.catalogue.revision }));
  const ten = [...gems.values()]
    .filter((g) => g.parts)
    .slice(0, 10)
    .map((g) => row(g.key));
  assert.ok(validPlan(tree, draft(ten.slice(0, 9))));
  for (const invalid of [
    [],
    false,
    null,
    {},
    [null],
    ten,
    [row(arc), row(arc)],
    [row(rapid)],
    [row(arc, [spark])],
    [row(arc, ["bad"])],
    [row(arc, [{}])],
    [row(spark, [rapid, rapid])],
    [{ ...row(arc), tier: 1 }],
    [row(spark, [], "12")],
    [row(arc, [lineage]), row(spark, [lineage])],
    [row(ice, ["SupportGemClarity"]), row("SkillGemHeraldOfThunder", ["SupportGemClarity"])],
  ]) {
    assert.equal(validPlan(tree, draft(invalid)), false);
    assert.equal(validPlan(tree, { ...plan, milestones: [{ ...step(), skills: invalid }] }), false);
  }
});

test("game files preserve gem order, original metadata paths, tips and the selected milestone", () => {
  const now = [row(spark, [speed, rapid], "2"), row(ice, ["SupportGemClarity"])];
  const prior = [row(arc, [lineage])];
  const plan = { ...draft(now), milestones: [step(prior), step()] };
  const report = gameFile(tree, plan);
  assert.deepEqual(report.file, {
    name: "Storm",
    passives: [],
    skills: [
      {
        additional_text: "Use with Set II.",
        id: "Metadata/Items/Gems/SkillGemSpark",
        support_skills: ["Metadata/Items/Gems/SupportGemAcceleration", "Metadata/Items/Gems/SupportGemArcaneTempo"],
      },
      { id: "Metadata/Items/Gems/SkillGemHeraldOfIce", support_skills: [gems.get("SupportGemClarity").id] },
    ],
  });
  assert.match(report.summary, /2 skills/);
  const earlier = gameFile(tree, plan, 0);
  assert.equal(earlier.file.skills[0].id, gems.get(arc).id);
  assert.deepEqual(earlier.file.skills[0].support_skills, ["Metadata/Items/Gem/SupportGemRakiatasFlow"]);
  assert.match(earlier.file.skills[0].additional_text, /Lineage/);
  assert.equal(gameFile(tree, plan, 1).file, undefined);
  assert.deepEqual(snapshot(withSnapshot(plan, plan.milestones[0])).skills, prior);
  assert.equal(withSnapshot(plan, plan.milestones[1]).skills, undefined);
  assert.equal(gameFile(tree, { ...plan, skills: [row("SkillGemCastOnCritical")] }).file, undefined);
  assert.ok(gameFile(tree, { ...plan, skills: [row("SkillGemCastOnCritical")] }, 0).file);
});

test("all-set reservations apply to the build, milestones, upgrades and exported tips", () => {
  for (const t of [old, tree]) {
    for (const name of ["Blink", "EternalRage", "Convalescence", "RavenousSwarm", "Sacrifice"]) {
      const key = `SkillGem${name}`;
      const saved = draft([row(key)], t);
      assert.equal(gameFile(t, saved).file.skills[0].additional_text, undefined);
      const restricted = [row(key, [], "1")];
      assert.equal(validPlan(t, draft(restricted, t)), false);
      assert.equal(validPlan(t, { ...saved, milestones: [step(restricted)] }), false);
      assert.equal(gameFile(t, draft(restricted, t)).file, undefined);
    }
  }
  const target = attach(structuredClone(current));
  target.catalogue.gems.get(spark).parts = [{ minions: [], types: ["ReserveInAllSets"] }];
  const change = compare(old, draft([row(spark, [], "2")], old), target);
  assert.equal(change.valid, false);
  assert.match(change.changes.join(" "), /Spark now requires all weapon sets/);
});

test("third-set assignments require Manifold Master and prevent accidental refunds or lossy export", () => {
  const duelist = attach(current, "Duelist");
  for (const set of ["3", "13", "23", "12"]) {
    const plan = { ...draft([row(spark, [], set)], duelist), allocated: { 34463: true, 50042: true }, ascendancy: "Duelist1" };
    assert.ok(validPlan(duelist, plan));
    assert.equal(validPlan(duelist, { ...plan, allocated: {} }), false);
    assert.match(preview(duelist, plan, "50042").reason, /In Skills, switch Spark/);
    const report = gameFile(duelist, plan);
    if (set.includes("3")) assert.match(report.errors[0], /set III/);
    else assert.equal(report.file.skills[0].additional_text, "Use with Sets I and II.");
  }
});

test("migration checks compatibility and full gem IDs in builds, milestones and repairs", () => {
  const valid = [row(spark, [speed])];
  const source = { ...base(old), gem_revision: old.catalogue.revision, milestones: [step(valid)] };
  const result = compare(old, source, tree);
  assert.ok(result.valid);
  assert.equal(result.candidate.gem_revision, tree.catalogue.revision);
  assert.equal(source.gem_revision, old.catalogue.revision);
  assert.deepEqual(result.candidate.milestones, source.milestones);
  assert.equal(compare(old, source, { ...tree, catalogue: null }).valid, false);
  const swarm = "SkillGemRavenousSwarm";
  const earlier = draft([row(swarm, ["SupportGemFeedingFrenzy"])], old);
  assert.ok(validPlan(old, earlier));
  const blocked = compare(old, earlier, tree);
  assert.ok(!blocked.valid);
  assert.match(blocked.changes.join(" "), /cannot support/);
  assert.match(compare(old, draft([row(swarm)], old), tree).changes.join(" "), /rules changed.*Ravenous Swarm/);
  const newGraph = structuredClone(current);
  newGraph.nodes["18845"].id = "replacement";
  const target = attach(newGraph);
  const withPath = { ...source, allocated: { 1755: true, 4739: true, 18845: true } };
  assert.ok(compare(old, withPath, target).repair);
  const support = target.catalogue.gems.get(speed);
  support.id = support.id.replace("/Gems/", "/Gem/");
  for (const plan of [draft(valid, old), source, withPath]) {
    const mismatch = compare(old, plan, target);
    const message = mismatch.changes.find((text) => text.endsWith("Unavailable gem · Projectile Acceleration"));
    assert.ok(message);
    assert.equal(mismatch.references.get(message)[0].gem, old.catalogue.gems.get(speed));
    assert.ok(!mismatch.valid);
    assert.equal(mismatch.repair, null);
  }
});

test("reconnecting Manifold Master clears the weapon warning only for the repaired upgrade", () => {
  const before = attach(
    graphs.find((g) => g.version === "1.0.0c"),
    "Duelist",
  );
  const next = structuredClone(current);
  next.nodes["34463"].id = "replacement";
  const after = attach(next, "Duelist");
  const source = { ...draft([row(spark, [], "3")], before), allocated: { 34463: true, 50042: true }, ascendancy: "Duelist1" };
  const result = compare(before, source, after);
  assert.equal(result.valid, false);
  assert.match(result.changes.join(" "), /Unavailable weapon set/);
  assert.ok(result.repair);
  assert.ok(validPlan(after, result.repair.plan));
  assert.doesNotMatch(result.repair.changes.join(" "), /Unavailable weapon set/);
});

test("local saves, interrupted edits and device shares preserve the loadout and reject pin changes", (t) => {
  const storage = {
    getItem(key) {
      return this[key] ?? null;
    },
    setItem(key, value) {
      this[key] = value;
    },
  };
  const draft1 = { ...draft([row(spark, [rapid])]), milestones: [step([row(arc)])], sequence: 0 };
  assert.equal(writeLocal(storage, draft1).sequence, 1);
  assert.deepEqual(writeLocal(storage, { ...draft1, gem_revision: old.catalogue.revision, sequence: 1 }), { error: "conflict" });
  const queued = { ...draft1, skills: [row(arc, [speed])] };
  globalThis.window = {
    localStorage: storage,
    sessionStorage: { getItem: () => JSON.stringify({ account: false, first: draft1, plan: queued }) },
  };
  t.after(() => delete globalThis.window);
  const { pending } = readBuild("interrupted", { id: "local", plan: "null" });
  assert.equal(pending.sequence, 1);
  const shared = persistedPlan(pending, pending.sequence);
  assert.deepEqual(shared.skills, queued.skills);
  assert.deepEqual(shared.milestones, draft1.milestones);
  assert.equal(shared.gem_revision, tree.catalogue.revision);
});
