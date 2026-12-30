# Explore solver benchmark

This experiment measures how many character proposals YAP can fit when Rust takes over the busiest parts of passive tree planning. It runs in a separate test VM. Building, running or deploying YAP does not require Rust. The application never loads this library.

## Results on 1.0.1

The test machine was an Apple M3 Pro with 12 cores, Elixir 1.20.5, OTP 29, Rust 1.101.0 and Rustler 0.39.0 in release mode. YAP had four normal schedulers and four dirty CPU schedulers. This approximates the server’s worker pool. It does not impose a four-core hardware limit.

### How many build proposals can YAP compare?

**Start with path ranking and connectivity.** Moving those two operations into Rust let YAP compare 5,325 proposals against 2,570 in Elixir, or 2.07 times as many. Adding repeated purchases in Rust brought the total to 5,794 against 2,579, or 2.25 times as many. The smaller change keeps the cluster selection rules in one place.

Each column with an arrow shows a separate Elixir run followed by its Rustler counterpart. Both searches had the same three-minute limit per character. They could finish early when all proposals had been considered. Each Rustler run reproduced the complete Elixir shortlist at the same proposal count before going further.

| Character | Available | Elixir → two operations | Elixir → three operations | Final versions per run |
| --- | ---: | ---: | ---: | ---: |
| Titan | 1,978 | 648 → 1,595 | 651 → 1,755 | 16 |
| Blood Mage | 231 | 231 → 231 | 231 → 231 | 16 |
| Assassin | 810 | 547 → 810 | 549 → 810 | 16 |
| Ritualist | 1,907 | 504 → 1,354 | 505 → 1,561 | 13 |
| Knight | 6,458 | 640 → 1,335 | 643 → 1,437 | 14 |
| Total compared | 11,384 | 2,570 → 5,325 | 2,579 → 5,794 | 75 |

Of those proposals, 2,408 → 5,071 and 2,417 → 5,529 respectively produced a fitted plan. Each Rustler run saved and reopened all 75 retained versions with the Elixir validator. No worker failed.

The full prototype finished Blood Mage in 35.35 s against 88.30 s in Elixir and completed Assassin in 91.28 s. The remaining pools still hit the deadline. The Knight search covered only 22% of its pool even with all three operations in Rust, so putting promising combinations early remains important.

### Five minutes on one character

The Monk has fewer available proposals. Both engines finish all 383, keep 16 directions, then use the remaining time to challenge those trees. In each pair, the Rustler run reproduced the complete Elixir result at the same refinement count. It then ran until the five-minute deadline.

| Rust operations | Elixir trees checked | Rustler trees checked | Elixir result matched after | Accepted improvements |
| --- | ---: | ---: | ---: | ---: |
| Path ranking and connectivity | 5,402 | 12,103 | 138.25 s | 54 → 66 |
| Both plus batched purchases | 5,198 | 12,595 | 129.21 s | 54 → 66 |

Each row has its own Elixir baseline. A check evaluates a fitted alternative tree. The same direction can improve several times. An accepted change raises YAP’s score and passes the planner’s checks. It does not quantify an in-game damage or survivability gain. All 16 final plans from the smaller port also passed the Elixir save and reopen checks.

### Same work

The full Monk survey checked and fitted all 383 proposals and kept the same 16 plans in the same order. Four alternating pairs took **125.08 s in Elixir and 49.50 s with all three Rust operations** at the median. That is 3.06 versus 7.74 proposals per second. The ranges were 124.74–125.23 s and 48.93–49.79 s.

One additional run with `ERL_FLAGS="+S 4:4 +SDcpu 1:1"` allowed only one dirty CPU scheduler to execute native calls. The same 383 proposals took 124.49 s and 51.91 s respectively. The normal worker pool stayed at three. Repeat on the deployment hardware before choosing a production limit.

For the shorter comparisons, the table gives median elapsed seconds over four alternating pairs per character. Each first shortlist contains six plans. The deeper search adds three rounds of tree refinement. All fixed comparisons matched. Ratios use unrounded times.

| Character and style | First · Elixir | First · Rustler | Speedup | Deep · Elixir | Deep · Rustler | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Monk · Melee | 3.10 | 1.58 | 1.96× | 6.59 | 3.11 | 2.12× |
| Titan · Area attacks | 3.37 | 1.50 | 2.24× | 6.96 | 3.22 | 2.16× |
| Blood Mage · Spells | 2.77 | 1.15 | 2.42× | 6.23 | 2.63 | 2.37× |
| Assassin · Ranged attacks | 5.52 | 2.14 | 2.57× | 9.54 | 4.15 | 2.30× |
| Ritualist · Area attacks | 3.54 | 1.65 | 2.14× | 7.59 | 3.68 | 2.06× |
| Knight · Summons | 3.71 | 1.72 | 2.16× | 8.07 | 3.92 | 2.06× |
| Sum of medians | 22.01 | 9.74 | 2.26× | 44.98 | 20.70 | 2.17× |

The sum of median CPU times fell from 36.83 to 13.47 seconds on the first shortlists and from 73.73 to 29.59 seconds on the deeper searches.

### Which parts matter?

An Elixir call profile of the first Monk shortlist found 7.3 million iterations in the branch walk. Repeated path ranking and connectivity checks were good candidates for a smaller native implementation. Ten warm runs of each variant gave these medians. Original ran before instrumentation. The other five rotated in order.

| First Monk shortlist | Elapsed | CPU |
| --- | ---: | ---: |
| Original YAP | 3.189 s | 5.221 s |
| Elixir through benchmark wrapper | 3.185 s | 5.225 s |
| Rust path ranking | 1.840 s | 2.813 s |
| Rust path ranking and connectivity | 1.571 s | 2.192 s |
| Rust path ranking and batched purchases | 1.764 s | 2.664 s |
| All three operations | 1.497 s | 2.069 s |

The two graph operations captured 96% of the possible elapsed time saving in this test. Batching repeated purchases saved a further 74 ms but duplicates the rules for choosing clusters. Keeping those rules in Elixir would simplify changes between patches.

### Correctness checks

The `check` run matched all 32 ordered results across eight characters, two encounters and both 1.0.0c and 1.0.1. Including the initial warm-up checks, 1,028,334 native calls agreed with their Elixir equivalents and 302,501 calls used the fallback. Calls include repeated inputs. These tests establish agreement on the exercised cases. They cannot establish game accuracy or predict how strong an untested build will be.

## Reproduce the comparison

The [timing samples](measurements.csv) include the 190 measured runs behind the tables. `pair` identifies the requested Rust variant, `mode` identifies the implementation used for that row, and `dirty` counts dirty CPU schedulers. Blank cells indicate an unrecorded or inapplicable metric. The first fixed surveys predate the CPU counter. In the first five-minute pair the driver compared ordered results in memory. The later graph-only run additionally checked saving and reopening.

Use an idle machine with YAP’s test dependencies and PostgreSQL, plus a Rust toolchain compatible with the [Rustler crate](https://docs.rs/rustler/0.39.0/rustler/). Run from the YAP root. Pick an unused test partition. The command below uses four BEAM schedulers. This setting does not restrict the machine to four physical cores.

```sh
export MIX_ENV=test MIX_TEST_PARTITION=_explore_bench ERL_FLAGS="+S 4:4"
mix ecto.create
mix ecto.migrate
cargo build --manifest-path bench/explore_rustler/Cargo.toml --release --locked
mix run bench/explore_rustler/run.exs quick 4 1.0.1
mix run bench/explore_rustler/run.exs check 1 1.0.1
mix run bench/explore_rustler/run.exs check 1 1.0.0c
```

The test account and its inventory live in a rolled-back SQL sandbox transaction. Use one command at a time. Each prints a JSON line prefixed with `Sample` per timed run. Arguments are the workload, repetitions and installed game version. An optional fourth argument selects `branches`, `graph`, `batch` or `native` (default). The `parts` task always tests all four. For example, `mix run bench/explore_rustler/run.exs budget 1 1.0.1 graph` runs the five-minute comparison using only path ranking and connectivity in Rust.

| Workload | What it measures |
| --- | --- |
| `quick` | First shortlist for six characters. Includes candidate discovery, tree generation, equipment, skills, supports, Ascendancy selection and combat checks. |
| `deep` | Same searches plus three rounds of alternative tree generation and re-evaluation. |
| `parts` | First Monk shortlist in the original app, then five variants in rotating order. Use a multiple of five repetitions to balance the order. |
| `survey` | Full parallel Monk candidate comparison. Stops at the last comparison, before refinement. Fails if the pool times out. |
| `wide` | The four featured cases and Titan with YAP’s three-minute limit for comparing proposals. Running workers finish before the survey closes. |
| `budget` | Five minutes per implementation on the Monk, including refinement. Stops on the first update after the deadline. |
| `check` | Check individual calls and whole results for packs and a lone boss. Includes two extra cases with Entwined Realities and Traveller’s Wisdom. Repeat with each installed export. |

For `wide` and `budget`, Elixir runs first. The second search must produce an identical shortlist at the same proposal or refinement count before it can continue. Its final shortlist must pass Elixir’s save checks and reopen with the same tree, weapon sets, skills, gear and notes. All of these writes roll back. Allow up to half an hour for one `wide` pair across all five characters and ten minutes for one `budget` pair, plus warm-up.

## How it works

The four featured cases, Titan and the melee Monk use the same [reference play styles](../../docs/explore-mechanics.md) as the planner checks. Each starts at level 90 with 24 campaign points, eight Ascendancy points, room for five supports, Trade and an empty stash. Only the Ritualist has the Ritual unlock confirmed. No gear, skills or paths from guides enter the search.

[The driver](run.exs) first generates a result with the original YAP modules. [The bridge](bridge.exs) then compiles three instrumented function bodies in memory. It checks the original result again, compares individual native calls during warm-up, and compares whole ordered results for each fixed workload. A generated build UUID is ignored and progress changes are associated with their position in the shortlist. The entire plan, combat results, gear, support order, tree, progress counts and warnings must agree. Worker errors and mismatches fail the experiment.

- **Original** runs before instrumentation. **Elixir** executes the same function bodies through the bridge.
- **Branches** uses [Rustler](src/lib.rs) for the ranked paths in `Branches.options/5`. It keeps the best benefit at equal depth and uses the same binary socket order for ties.
- **Graph** adds connectivity checks for ordinary allocations to **Branches**.
- **Batch** adds repeated fixed-weight purchases in `Completion.grow/7` to **Branches**, including pairs sharing travel nodes. Dynamic priorities are repriced in Elixir.
- **Native** combines all three operations. Gated connectivity, extra starts and radius purchases still use YAP’s allocation rules. Entwined Realities uses the original branch walk.

The graph is prepared once per tree revision. Short-lived workers build their own masks and scores from the current profile. Times include that work, term conversions, task scheduling and the [dirty CPU calls](https://docs.rs/rustler/0.39.0/rustler/attr.nif.html). Each search uses a fresh process and shared, warm game data. The parallel survey keeps the planner’s limit of three workers.

Compilation, graph preparation, warm-up, rendering and saving are outside the timer. Fixed workloads compare results after timing. The two time-limited workloads include the cost of one comparison in the second search. `us` measures wall time in microseconds, `cpu_ms` is the change in the VM’s runtime counter, and `matched_us` records when the second search reached the first result.
