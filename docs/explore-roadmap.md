# Explore roadmap

**Resume at step 46.** Step 45 is complete in `5d84da4` (rules version 20). Steps 46–48 are proposals. Start with 46 alone, review it with multiple agents, reproduce the findings and fix confirmed issues before moving on.

The goal is to discover playable builds from the player's choices and the game data. For each suggestion, YAP should explain what makes the combination work, what it costs and what changes if a key item, passive or skill is unavailable.

## Starting point

Step 45 gave item and passive effects a [shared model](explore-mechanics.md#shared-modifiers-in-practice). Keep three examples as regression checks. Widowhail needs a useful quiver. Ming’s Heart trades defences for extra Chaos damage. Ancestral Arbalest changes how many Ballistas the character can place. Placement capacity alone tells us nothing about sustained damage.

| Bundled 1.0.1 benchmark | Baseline |
| --- | ---: |
| Uniques with a recognized effect | 352 of 518 |
| Uniques eligible for recommendations | 39 of 518 |
| Distinct uniques in the 324 shortlisted plans | 16 |
| Ascendancy nodes with a combat check | 67 of 481 |
| Ascendancies receiving a proposal from interaction chain discovery | 5 of 27 |

These are different measures. Other parts of planning can already use more Ascendancies. Track where a proposal drops out and why. There is no quota for unique items in a build. See the [coverage definitions](explore-mechanics.md#what-each-effect-can-do) and [discovery benchmark](explore-mechanics.md#which-uniques-reach-the-first-results).

## 46 · Let Ascendancies and passives generate build ideas

**First experiment.** Repeat the ranged bow search for Infiltrator, Deadeye and Gemling Legionnaire. They previously received the same 345 initial proposals in the same order. Ranking could move a proposal up, but it could never recover a missing interaction.

1. **Trace the search before changing it.** Record what each Ascendancy contributes before ranking, what reaches fitting, what fails and what survives in the shortlist. Keep the inputs and search budget identical between runs.
2. **Start from reachable effects.** Inspect the selected Ascendancy, ordinary notables, keystones, class overrides and choices. Include prerequisites, travel costs, penalties and competing point allocations. Preserve the player's style, weapon, pins and exclusions.
3. **Follow effects in both directions.** For example, Leave No Trace rewards detonations. Look for something that can be detonated and a compatible Detonator. From those skills, look for supports, items and passives that change the outcome. Track the actor, target, weapon set, timing and shared resources. Try alternative providers when an item is unavailable.
4. **Prove the contribution.** Fit a legal character and replay it with one effect disabled. Then compare a legal alternative spending the same points elsewhere. Record what stops working, how much the result changes and which assumptions matter. A qualifying detonation can establish that a bonus applies even when damage is unknown.

**Done when** a search can surface a previously missing interaction through a reviewed Ascendancy or passive effect, explain its contribution and lose that benefit when the prerequisite disappears. Demonstrate the change before ranking. Check all three bow Ascendancies, allow genuine overlap and report gaps across all 27. Keep full legal Ascendancy spending in the standard benchmark.

Start in [Discovery](../lib/yap/explore/character_plan/discovery.ex) and [Directions](../lib/yap/explore/character_plan/directions.ex). Trace [effect paths](../lib/yap/calculations/mechanics/index.ex), [planning eligibility](../lib/yap/calculations/mechanics/uses.ex) and [projectile combinations](../lib/yap/explore/character_plan/projectiles.ex) through to [combat replay](../lib/yap/calculations/fight.ex). The [existing comparisons](explore-mechanics.md#what-did-the-ascendancy-and-ordinary-passives-contribute) show where timing alone cannot distinguish two choices.

## 47 · Expand mechanical knowledge with each patch

The [modifier audit](explore-mechanics.md#which-unique-effects-can-we-investigate-together) found 212 excluded uniques with candidate mappings for every outstanding line and no unresolved grants. In the wider inventory, 121 items share identifiers with calculation or combat rules. These groups can overlap. A candidate mapping still needs proof.

- Extend the [existing patch checks](explore-mechanics.md#what-runs-automatically) to group changed and unknown effects across items, skills, supports, passives and Ascendancies. Prioritize rules that unlock several interactions or could invalidate an existing recommendation.
- Reuse a calculation only after checking recipient, units, stacking, activation, restrictions, penalties and whether a displayed value already includes the bonus. Keep evidence tied to the exact export and preserve older builds.
- Generate positive and negative examples for each proposed rule. An optional server-side OpenAI research assistant could suggest interpretations and tests. Keep approval, calculations and ranking in reviewed, deterministic server code.

**Done when** a patch change identifies the affected builds and rules, holds uncertain effects for review and leaves unrelated verified effects usable. Demonstrate a newly supported family across both exports and show that a changed condition blocks the wrong recommendation. Report how many effects advanced from recognition to a fitted, replayable build.

## 48 · Search for unconventional builds

Use the verified mechanics to explore combinations that look weak in isolation. For example, one item might remove a weapon restriction, a second effect could transfer weapon damage to companions and an Ascendancy could improve the recipient. Use [Zoo Huntress](explore-mechanics.md#main-hand-damage-for-companions) to evaluate the result after generation. Keep guide choices out of the search.

Try multi-item combinations and setups that build an effect on one weapon set and spend it on another. Verify that the effect survives the swap and both sets can pay their costs. Keep background searches responsive on four cores and show progress. Compare damage, survivability, practicality and mechanical novelty separately. Label missing measurements and conditional outcomes.

**Done when** Explore independently finds a useful combination, shows why its pieces work together and offers a meaningful alternative or explains the loss when a key piece is excluded. Compare against a simpler build on the same budget.

## Validation and handoff

On a new machine, follow [Development](../README.md#development). Confirm the checkout contains `5d84da4`. Start with the [four standing comparisons](explore-mechanics.md#results-and-gaps) for Blood Mage, Assassin, Ritualist and Knight. Keep the independent Titan test with and without its enabling support, Spirit Walker and the existing Monk regressions.

Run the internal benchmark with class and Ascendancy alone, then separately test the player-facing style and weapon choices. Compare packs and a lone boss on both exports. Record unlocks, gear, rolls, resources and timing separately. Save and reopen the fitted results, check the tree, skills and gear, and verify that hypothetical items stay out of the stash. Guides are comparisons only.

```sh
mix test test/yap/explore/featured_builds_test.exs
mix test test/yap/calculations/mechanics_validation_test.exs
mix yap.mechanics.coverage --queue
MIX_ENV=test ERL_FLAGS="+S 4:4" mix run --no-start bench/explore_discovery.exs 1.0.0c > /tmp/yap-discovery-1.0.0c.json
MIX_ENV=test ERL_FLAGS="+S 4:4" mix run --no-start bench/explore_discovery.exs 1.0.1 > /tmp/yap-discovery-1.0.1.json
mix precommit
```

Keep the benchmark output from before and after each step. Update [the mechanics report](explore-mechanics.md) with the measured gains, remaining gaps and any changes in assumptions.
