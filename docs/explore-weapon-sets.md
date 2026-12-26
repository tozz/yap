# Explore · Planning with weapon sets

## The first decision

**Can I switch from clearing a pack to fighting a boss without losing something the build depends on?**

Start with a report on a saved build and let the player choose what needs to survive a swap. A player might require two companions in both sets, allow a third only while wielding a sceptre, or reserve poison spread for clearing. Let each set inherit the existing build goals until the player gives it a job. Avoid a second weight editor.

This is a proposal for the next stage. Discover currently evaluates the selected snapshot, checks all available sets and can compare a reviewed item against passive or owned alternatives. It leaves weapon branches and skill links under the author’s control.

## Two builds to use as checks

The examples use the pinned 1.0.1 tree, gem, scaling and Gear exports in YAP. Recheck game identities, numbers and conditions on every revision before recommending a combination.

### Spirit Walker

Start with The Natural Order, Easy Going, Trusted Kinship, Wolf Pack in both sets and Tame Beast in set I. Fit Sylvan’s Effigy in one hand in set I. Compare dropping Trusted Kinship, keeping it, and using a spare Yriel’s Fostering. Check both sets after each change.

| Question | What the report should distinguish |
| --- | --- |
| Can I keep two types in both sets? | Trusted Kinship is shared. A wearable body armour affects both sets. The sceptre grants its permission only in a set that equips it. |
| Can I keep a third type? | Two permissions for two types still allow two. The Effigy permits different types. The Natural Order still caps unique tamed beasts at one. |
| Can I pay for them? | Wolf Pack lists 60 base Spirit. Tame Beast has no fixed amount in this export. Check the captured beast, support reservations, equipment Spirit and both sides of Kinship’s efficiency change. Leave final affordability unresolved until those inputs are known. |
| What happens on a swap? | The Effigy lists Discipline and Azmerian Wolf. Track each grant and its source. Verify actual persistence and resummoning behavior separately before making any uptime claim. |
| Could a mount help? | Rhoa Mount lists 100 base Spirit. Its description requires a Bow or Spear to ride. The unmounted companion is a separate state. A generic weapon check cannot establish rideability. |

One reproducible decision is in [the comparison tests](../test/yap/explore/comparison_test.exs). At level 62 with zero campaign points and pins on The Natural Order and Easy Going, a DEX travel choice can become INT. The Effigy then meets its 12 INT requirement. Refunding Trusted Kinship cuts the shared route from 24 to 23 points but leaves the other set without its second type. Keeping the keystone preserves the permission and its reservation trade-off. An owned Yriel’s Fostering can cover both sets at 23 points in that example.

### Poison Assassin

Begin with a dagger set using Viper Strike. Give the first set the job of clearing packs and use the second against an isolated target. Hold the tree and all shared equipment constant for the first check.

- **Herald of Plague** lists 30 base Spirit. It spreads poison on killing a poisoned enemy and can Hinder nearby enemies. A lone target without adds supplies no nearby victims for the spread. Treat the effect as conditional utility. The reviewed example has `base_deal_no_damage = 1`.
- **Deadly Herald** adds 20 base Spirit and modifies damage dealt by the supported skill. It passes the link checks for Herald of Plague. A legal link alone gives no evidence that it improves the poison being spread. Show the reservation and withhold a damage recommendation.
- **Splinter of Lorrata** supplies Necrotic Poison with the spear. Switching the dagger to the spear can disable Viper Strike. Try assigning the spear and a compatible skill to a separate set before proposing a change to the shared tree.
- **Lethal Venom** changes the behavior of ordinary poison across sets. It conflicts with repeated ordinary poisons. A second pair of weapons cannot bypass that restriction. Show a separate stacking alternative only if the player allows a refund.

## Implementation order

1. **Explain the existing sets.** Resolve one immutable build revision and snapshot on the server. Use [the existing preparation step](../lib/yap/calculations.ex) per available set. Show the equipped hands, active passives, usable skills, missing requirements, verified item grants and base reservations side by side. Give each difference its source. Flag a dependency that disappears going from I to II as well as II to I. Include III when Manifold Master is allocated.
2. **Check a proposed swap.** Keep separate records for the active set and the transition between sets. Track skills marked `ReserveInAllSets`, persistent effects, their source and equipment-provided resources. In this export Blink, Convalescence, Eternal Rage, Ravenous Swarm and Sacrifice reserve in all sets. Count their reservation once in each active budget. Unknown costs, roll values or persistence rules must remain explicit. Gate recommendations that depend on those facts.
3. **Suggest one change at a time.** Try a different hand, an owned spare, a legal reassignment of a skill or support, then a short set-specific branch. Compare each against keeping the current setup, including the cost of displaced skills. Check supports against the actual affected skill part and ask what event makes the effect useful. Keep proposed skills and items as previews until the author accepts them.
4. **Plan the shared tree and branches together.** Require the player’s pinned sockets and protected capabilities first. Search for shared paths useful across jobs, then specialize the remaining set points. Recheck each whole candidate across every set and each requested transition. Use [Allocation](../lib/yap/builds/allocation.ex) for point conversions, legal starts, mastery limits and the largest paid weapon branch. A node, item bonus or support from an inactive set cannot subsidize another set.
5. **Compare and explain.** Report which requirements survive both ways, what is gained in each job, the points and reservations spent, and which claims are conditional. Compare against the same budgets without the proposed item. Offer a private copy for changes spanning skills or Gear. Keep tree replacement explicitly tree-only. An optional language model can later describe verified alternatives using server result IDs.

## Acceptance checks

- The Spirit Walker can require two companions across all sets. A cheaper tree that fails the requirement is shown as a trade-off and cannot win that objective. An unknown Spirit cost cannot pass an affordability check.
- The Assassin’s pack-clearing score can recognize a kill event. A no-add boss scenario never receives that bonus. A legal support with no verified benefit cannot outrank a cheaper alternative on link compatibility alone.
- A [three-set fixture](../test/yap/explore/comparison_test.exs) keeps Manifold Master, set masteries, Herald of Plague in I and III, Blink in all sets and Viper Strike in III. Swapping the third hand changes only the relevant weapon checks. Removing the third set requires an explicit decision about dependent skills and Gear.
- Preserve the existing owner and revision checks. Use a single bounded search across all candidate combinations and the existing two-worker limit. Cache identical immutable inputs within a job. On the four-core host, measure response time, peak memory, cancellation and LiveView responsiveness alongside data sync before raising the search budget.
