//! Operations on an immutable passive tree. All IDs, masks and scores are
//! local to their graph. An unsupported input returns nil to use the original
//! Elixir traversal, never a partial set of paths or connected purchases.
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
    radius: Option<Id>,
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
fn graph(rows: Vec<InputNode>, radius: Option<&str>) -> Option<ResourceArc<Graph>> {
    let mut rows = rows;
    rows.sort_unstable_by(|a, b| a.0.cmp(&b.0));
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
    let radius = match radius {
        Some(key) => Some(*ids.get(key)?),
        None => None,
    };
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
        radius,
    }))
}

// A constant-time type check. Native resources from a previous library
// load are opaque to this one. Decode again at each boundary in case
// the library changed between lookup and use.
#[rustler::nif]
fn current(graph: Term) -> bool {
    graph.decode::<ResourceArc<Graph>>().is_ok()
}

#[rustler::nif(schedule = "DirtyCpu")]
fn allowed(graph: Term, keys: Vec<Term>) -> Option<ResourceArc<Allowed>> {
    let graph = graph.decode::<ResourceArc<Graph>>().ok()?;
    let mut flags = vec![false; graph.names.len()];
    for k in keys {
        flags[*graph.ids.get(k.decode::<&str>().ok()?)?] = true;
    }
    Some(ResourceArc::new(Allowed { graph, flags }))
}

#[rustler::nif(schedule = "DirtyCpu")]
fn profile(allowed: Term, weights: MapIterator) -> Option<ResourceArc<Profile>> {
    let allowed = allowed.decode::<ResourceArc<Allowed>>().ok()?;
    let graph = &allowed.graph;
    let mut scores = vec![0; graph.names.len()];
    for (key, value) in weights {
        let n = value.decode::<i64>().ok()?;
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
        roots: Vec<Term>,
        nodes: MapIterator<'a>,
        plain: bool,
    ) -> Option<State<'a>> {
        let mut paid = vec![false; self.names.len()];
        let mut choices = HashMap::new();
        for (key, value) in nodes {
            let id = *self.ids.get(key.decode::<&str>().ok()?)?;
            if self.radius == Some(id) || (plain && self.special[id]) {
                return None;
            }
            paid[id] = true;
            if !plain {
                if let Ok(choice) = value.decode::<&str>() {
                    choices.insert(id, choice);
                }
            }
        }
        let mut starts = Vec::with_capacity(roots.len());
        for key in roots {
            let id = *self.ids.get(key.decode::<&str>().ok()?)?;
            if self.radius == Some(id) {
                return None;
            }
            starts.push(id);
        }
        Some(State {
            roots: starts,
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
    graph: Term,
    roots: Vec<Term>,
    nodes: MapIterator<'a>,
) -> Option<Vec<Term<'a>>> {
    let graph = graph.decode::<ResourceArc<Graph>>().ok()?;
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
    fn options(&self, state: &State, limit: usize) -> Option<Vec<Branch>> {
        let graph = &self.allowed.graph;
        let size = graph.names.len();
        let mut depth = vec![usize::MAX; size];
        let mut gain = vec![0i64; size];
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
                    let sum = gain[from].checked_add(self.scores[id])?;
                    // Elixir ranks by a floating-point ratio, then exact gain.
                    // Defer to it when converting the dividend could lose bits.
                    if sum.unsigned_abs() > (1 << f64::MANTISSA_DIGITS) {
                        return None;
                    }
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
        Some(found)
    }
}

type Output<'a> = (i64, Vec<Term<'a>>);

#[rustler::nif(schedule = "DirtyCpu")]
fn branches<'a>(
    env: Env<'a>,
    profile: Term,
    roots: Vec<Term>,
    nodes: MapIterator<'a>,
    limit: Term,
) -> Option<Vec<Output<'a>>> {
    let profile = profile.decode::<ResourceArc<Profile>>().ok()?;
    let graph = &profile.allowed.graph;
    let state = graph.state(roots, nodes, false)?;
    let options = profile.options(&state, limit.decode::<usize>().ok()?)?;
    Some(
        options
            .into_iter()
            .map(|b| (b.score, graph.keys(env, b.path)))
            .collect(),
    )
}

rustler::init!("Elixir.Yap.Trees.Native.NIF");
