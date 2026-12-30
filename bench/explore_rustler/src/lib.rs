//! Isolated timing experiment for the ordinary passive tree. All calls are made
//! by the benchmark VM. Eligibility, reviewed effects and the final character
//! checks stay in YAP. An unsupported input returns nil for the Elixir path.
use rustler::{types::map::MapIterator, Encoder, Env, Resource, ResourceArc, Term};
use std::collections::HashMap;

type Id = usize;
type InputNode = (String, Vec<String>, Vec<(String, Option<String>)>, bool);

struct Graph {
    // IDs follow binary socket order. "10" precedes "2" on the BEAM.
    names: Vec<String>,
    ids: HashMap<String, Id>,
    links: Vec<Vec<Id>>,
    gates: Vec<Vec<(Id, Option<String>)>>,
    special: Vec<bool>,
}

#[rustler::resource_impl]
impl Resource for Graph {}

struct Allowed {
    graph: ResourceArc<Graph>,
    flags: Vec<bool>,
}

#[rustler::resource_impl]
impl Resource for Allowed {}

struct Profile {
    allowed: ResourceArc<Allowed>,
    scores: Vec<i64>,
}

#[rustler::resource_impl]
impl Resource for Profile {}

#[rustler::nif(schedule = "DirtyCpu")]
fn graph(rows: Vec<InputNode>) -> Option<ResourceArc<Graph>> {
    let names: Vec<_> = rows.iter().map(|r| r.0.clone()).collect();
    if !names.windows(2).all(|p| p[0] < p[1]) {
        return None;
    }
    let ids: HashMap<_, _> = names
        .iter()
        .cloned()
        .enumerate()
        .map(|(i, k)| (k, i))
        .collect();
    let mut links = vec![];
    let mut gates = vec![];
    let mut special = vec![];
    for (_, edges, needs, flag) in rows {
        links.push(
            edges
                .iter()
                .map(|k| ids.get(k).copied())
                .collect::<Option<_>>()?,
        );
        gates.push(
            needs
                .into_iter()
                .map(|(k, choice)| Some((*ids.get(&k)?, choice)))
                .collect::<Option<_>>()?,
        );
        special.push(flag);
    }
    Some(ResourceArc::new(Graph {
        names,
        ids,
        links,
        gates,
        special,
    }))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn allowed(graph: ResourceArc<Graph>, keys: Vec<&str>) -> Option<ResourceArc<Allowed>> {
    let mut flags = vec![false; graph.names.len()];
    for k in keys {
        flags[*graph.ids.get(k)?] = true;
    }
    Some(ResourceArc::new(Allowed { graph, flags }))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn profile(allowed: ResourceArc<Allowed>, weights: MapIterator) -> Option<ResourceArc<Profile>> {
    let graph = &allowed.graph;
    let mut scores = vec![0; graph.names.len()];
    for (key, value) in weights {
        let n = value.decode::<i64>().ok()?;
        // Even a simple path spanning every socket must fit in i64.
        if n.unsigned_abs() > i64::MAX as u64 / graph.names.len().max(1) as u64 {
            return None;
        }
        scores[*graph.ids.get(key.decode::<&str>().ok()?)?] = n;
    }
    Some(ResourceArc::new(Profile { allowed, scores }))
}

struct State<'a> {
    roots: Vec<Id>,
    paid: Vec<bool>,
    choices: HashMap<Id, &'a str>,
}

impl Graph {
    fn state<'a>(
        &self,
        roots: Vec<&str>,
        nodes: MapIterator<'a>,
        plain: bool,
    ) -> Option<State<'a>> {
        let mut paid = vec![false; self.names.len()];
        let mut choices = HashMap::new();
        for (key, value) in nodes {
            let id = *self.ids.get(key.decode::<&str>().ok()?)?;
            if plain && self.special[id] {
                return None;
            }
            paid[id] = true;
            if !plain {
                if let Ok(choice) = value.decode::<&str>() {
                    choices.insert(id, choice);
                }
            }
        }
        let roots = roots
            .iter()
            .map(|&k| self.ids.get(k).copied())
            .collect::<Option<_>>()?;
        Some(State {
            roots,
            paid,
            choices,
        })
    }

    fn connected(&self, state: &State, seen: &mut [usize]) -> Vec<Id> {
        let mut stack = Vec::new();
        for &root in &state.roots {
            if seen[root] != 0 {
                seen[root] = 0;
                stack.push(root);
            }
        }
        let mut i = 0;
        while i < stack.len() {
            for &next in &self.links[stack[i]] {
                if state.paid[next] && seen[next] != 0 {
                    seen[next] = 0;
                    stack.push(next);
                }
            }
            i += 1;
        }
        stack
    }

    fn unlocked(&self, id: Id, state: &State) -> bool {
        self.gates[id].iter().all(|(key, value)| match value {
            Some(v) => state.choices.get(key).copied() == Some(v.as_str()),
            None => state.paid[*key],
        })
    }

    fn keys<'a>(&self, env: Env<'a>, ids: Vec<Id>) -> Vec<Term<'a>> {
        ids.into_iter()
            .map(|id| self.names[id].encode(env))
            .collect()
    }
}

// Gates, extra starting sockets and radius purchases require the full
// allocation rules. Keep the existing validator for those cases.
#[rustler::nif(schedule = "DirtyCpu")]
fn reachable<'a>(
    env: Env<'a>,
    graph: ResourceArc<Graph>,
    roots: Vec<&str>,
    nodes: MapIterator<'a>,
) -> Option<Vec<Term<'a>>> {
    let state = graph.state(roots, nodes, true)?;
    let mut seen = vec![usize::MAX; graph.names.len()];
    let mut result = graph.connected(&state, &mut seen);
    result.retain(|id| !state.roots.contains(id));
    Some(graph.keys(env, result))
}

struct Branch {
    key: Id,
    score: i64,
    path: Vec<Id>,
}

impl Branch {
    fn rate(&self) -> f64 {
        self.score as f64 / self.path.len() as f64
    }
}

impl Profile {
    // Each wave purchases one point. Equal-distance paths share the same
    // endpoint, so comparing their immediate parents breaks a score tie.
    fn options(&self, state: &State, limit: usize) -> Vec<Branch> {
        let graph = &self.allowed.graph;
        let size = graph.names.len();
        let mut depth = vec![usize::MAX; size];
        let mut gain = vec![0; size];
        let mut parent = vec![0; size];
        let mut front = graph.connected(state, &mut depth);
        let mut found = Vec::new();
        for step in 1..=limit {
            let mut next = Vec::new();
            for &from in &front {
                for &id in &graph.links[from] {
                    if depth[id] < step
                        || state.paid[id]
                        || !self.allowed.flags[id]
                        || !graph.unlocked(id, state)
                    {
                        continue;
                    }
                    let sum = gain[from] + self.scores[id];
                    if depth[id] != step {
                        next.push(id);
                        depth[id] = step;
                    } else if sum < gain[id] || (sum == gain[id] && from >= parent[id]) {
                        continue;
                    }
                    parent[id] = from;
                    gain[id] = sum;
                }
            }
            if next.is_empty() {
                break;
            }
            for &id in &next {
                if gain[id] > 0 && self.scores[id] > 0 {
                    let mut at = id;
                    let mut path = Vec::with_capacity(step);
                    while depth[at] > 0 {
                        path.push(at);
                        at = parent[at];
                    }
                    found.push(Branch {
                        key: id,
                        score: gain[id],
                        path,
                    });
                }
            }
            front = next;
        }
        found.sort_unstable_by(|a, b| {
            b.rate()
                .total_cmp(&a.rate())
                .then(b.score.cmp(&a.score))
                .then(a.key.cmp(&b.key))
        });
        found
    }

    // Match Completion.cluster/4. Two targets may share paid travel
    // sockets. Score their union once and keep the original path order.
    fn cluster(&self, options: &[Branch], room: usize, width: usize) -> Vec<Id> {
        let mut pool: Vec<_> = options.iter().take(2 * width).collect();
        let mut by_score: Vec<_> = options.iter().collect();
        by_score.sort_by_key(|b| -b.score);
        for b in by_score.into_iter().take(width) {
            if !pool.iter().any(|a| a.key == b.key) {
                pool.push(b);
            }
        }
        let mut best = options[0].path.clone();
        let mut gain = options[0].score;
        for left in &pool {
            for right in &pool {
                if left.key >= right.key || left.path.last() != right.path.last() {
                    continue;
                }
                let mut path = left.path.clone();
                path.extend(right.path.iter().filter(|id| !left.path.contains(id)));
                if path.len() > room {
                    continue;
                }
                let score: i64 = path.iter().map(|&id| self.scores[id]).sum();
                let rate = score as f64 / path.len() as f64;
                let old = gain as f64 / best.len() as f64;
                if rate > old || (rate == old && (-score, &path) < (-gain, &best)) {
                    best = path;
                    gain = score;
                }
            }
        }
        best
    }
}

type Output<'a> = (i64, Vec<Term<'a>>);

#[rustler::nif(schedule = "DirtyCpu")]
fn branches<'a>(
    env: Env<'a>,
    profile: ResourceArc<Profile>,
    roots: Vec<&str>,
    nodes: MapIterator<'a>,
    limit: usize,
) -> Option<Vec<Output<'a>>> {
    let graph = &profile.allowed.graph;
    let state = graph.state(roots, nodes, false)?;
    let options = profile.options(&state, limit);
    Some(
        options
            .into_iter()
            .map(|b| (b.score, graph.keys(env, b.path)))
            .collect(),
    )
}

// Batch fixed-weight purchases into one call. Dynamic repricing remains
// in Elixir, where it can take a fresh step with the updated weights.
#[rustler::nif(schedule = "DirtyCpu")]
fn grow<'a>(
    env: Env<'a>,
    profile: ResourceArc<Profile>,
    roots: Vec<&str>,
    nodes: MapIterator<'a>,
    bounds: (usize, usize, usize),
) -> Option<Vec<Term<'a>>> {
    let (mut room, depth, width) = bounds;
    let graph = &profile.allowed.graph;
    let mut state = graph.state(roots, nodes, false)?;
    let mut purchases = Vec::new();
    while room > 0 {
        let mut options = profile.options(&state, room.min(depth));
        if options.is_empty() && room > depth {
            options = profile.options(&state, room);
        }
        if options.is_empty() {
            break;
        }
        let path = if width == 0 {
            options.swap_remove(0).path
        } else {
            profile.cluster(&options, room, width)
        };
        room -= path.len();
        for &id in &path {
            state.paid[id] = true;
        }
        purchases.extend(path);
    }
    Some(graph.keys(env, purchases))
}

rustler::init!("Elixir.ExploreBench.Native");
