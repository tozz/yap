# What can Explore discover from a class and Ascendancy?

The benchmark asks whether YAP can find a playable interaction and explain what makes it work. A candidate earns credit for an observed or conditional effect in a legal plan. A matching name, eight spent points or a similar looking tree is insufficient.

The four comparisons come from the [Mobalytics featured builds](https://mobalytics.gg/poe-2/builds) as seen on 29 December 2026. Keep these cases stable when the page rotates. The authors illustrate design choices. Other solutions are possible, and these checks establish neither optimality nor damage or survival parity.

## Reproduce the comparison

Run `mix test test/yap/explore/featured_builds_test.exs` with the bundled game data. For lower-level checks, run `mix test test/yap/calculations/mechanics_index_test.exs test/yap/calculations/mechanics_coverage_test.exs test/yap/explore/character_mechanics_test.exs`.

The index tests compare discovery with combat for every selectable spell across 64 combinations of damage restrictions and conversions on each export. This checks consistency between the two systems. Some combinations cannot be equipped together, and agreement alone does not establish in-game damage.

1. Open a fresh draft for each class. Set its Ascendancy. Use the same level 90, 24 campaign points, eight Ascendancy points, empty stash and trade availability in every run. Do not select any play style, focus, weapon, gem, item, passive or priority.
2. Run [the server comparison](../test/yap/explore/featured_builds_test.exs) separately for packs and a boss without adds, on both 1.0.0c and 1.0.1. All results are generated before checking for the expected effects. There are no guide downloads or imported layouts. A qualifying result may be one of several choices.
3. Check what happens before granting access to locked skills. Repeat the Ritualist run with the Ritual unlock confirmed as a separate experiment. Check the recipient, links, activation, points and Ascendancy reasons on one complete candidate. Save and reopen that same plan.
4. For a player-facing check, use **My builds → Plan a character**. Pick the play style in the table and leave the other preferences blank. The interface still requires a play style. Open **Why these passives?** and **Combat check**. Use **Adjust assumptions** to distinguish a steady source from a conditional one.

## Results and gaps

These are the initial results on 1.0.1. The 30-second examples use the planner’s default assumptions. The comparison measures whether a direction exists, independent of its position in the list. Before this change, none of the eight class and encounter combinations met all their interaction checks. Several pieces already worked in isolation, including the Squire’s attack and Whirling Blades from Stealth.

| Reference and play style | What YAP found | What remains uncertain |
| --- | --- | --- |
| [Doom Toads Blood Mage](https://mobalytics.gg/poe-2/builds/deadrabbit-doom-toads-bloodmage) · Spellcasting | A self-cast curse creates Witchtoad ground and also has a removal trigger. Windscream removes the delay. The spell hits can benefit from Sunder the Flesh and Vitality Siphon. | YAP chose Despair. The guide uses Elemental Weakness with mana scaling. Each leap needs to land, and recasting alone cannot guarantee a removal. The search has yet to assemble and sustain the guide’s Archmage, Mana Remnants and Mind Over Matter setup. |
| [Whirling Blades Assassin](https://mobalytics.gg/poe-2/builds/whirling-blades-assassin-endgame-build) · Ranged attacks | A dagger attack with Pin, a source of Darkness, Stealth from Shroud, and Eclipse. A dagger with at least +5 maximum Darkness brings the first activation to 15 s in packs and 23 s against the boss. Eclipse lasts 5.8 s and 5.7 s respectively during the 30 s check. | The guide aims for sustained Eclipse through Remnant pickups. Remnants of Kalguur and Explosive Transmutation have scaling records but no selectable gem rows in these exports. They remain a hypothetical check. Never credit those pickups to the generated character. |
| [Gloomswarm Ritualist](https://mobalytics.gg/poe-2/builds/gloomswarm-ritualist) · Area attacks | The planner identifies the missing unlock. With access confirmed, Queen’s Procession and Gloomform produce 20 possible self-hit triggers in six seconds of contact, with zero incoming enemy hits. | On 1.0.1 each hit in this example is 79–118 Physical before mitigation. Explosions still depend on whether a mitigated self-hit qualifies. Heavy Stun can interrupt the sequence. |
| [Whirling Assault Squire](https://mobalytics.gg/poe-2/builds/ruetoo-whirling-assault-squire-knight) · Minions and companions | Esteemed Mentor grants the Squire. Its own Quarterstaff attack benefits from Sturdy Ally and a maintained Holyflame Link from The Hallowed Monarch. The player gets no added Fire from that link. | Whirling Assault was already a supported Squire choice. The test checks the new link, recipient and Strength transfer. It does not model a companion loadout swap, continuous contact or all boss buffs. |

All four qualifying directions used eight Ascendancy points in both encounters on both exports. The Ritualist result requires the explicit unlock. Saving a direction records item targets. It never gives the account an item. Exclude Windscream to test the slower curse activation, or exclude Gloomform to remove the sprint interaction.

## How the server checks a mechanic

The rules are written by hand and checked against the installed export. The planner can combine sources when their effects fit together. Turning a connection into a proposed build also needs code that can place its skills and items, set priorities and check the resulting encounter. The first four comparisons helped choose which effects to support, so a pass measures those capabilities. An unseen build would be a separate test of how well they generalize.

- [Facts](../lib/yap/calculations/mechanics/facts.ex) describes individual sources. Effects have an owner, inputs, outputs, consumed events, modifiers, blockers and conditions. Source checks use resolved passive overrides, exact item profiles, public socket eligibility and private effect data from the pinned export. A triggered hit and a manually cast spell can serve different purposes.
- [Index](../lib/yap/calculations/mechanics/index.ex) works backwards from an event and returns the providers in play order. It also enumerates interactions involving a given source type, checks for conflicts and finds additional sources that fit. Tests reconstruct Pounce and Cross Slash from two independent records. Removing Predator’s Mark breaks the connection even with both labels intact. Spell hits need positive base damage on the primary part. The index checks conversion and damage restrictions together, including interactions that would change the result of a single restriction.
- [Discovery](../lib/yap/explore/character_plan/discovery.ex) offers interactions for which the planner has a way to check a fitted result. It can attach a support only to a compatible row. Items, level, point costs, equipment requirements and player choices still apply. With a blank focus, choosing the Squire’s attack or requiring a skill grant still allows suggestions for compatible equipment. A dagger with no physical hit can keep the Darkness interaction without the optional Pin support. The planner checks for impossible Life costs on manual skills and repeats the encounter check during refinement and before saving. Existing skill sequences and manually chosen targets stay available.
- [Combat checks](explore-interactions.md) use the fitted set and explicit assumptions. A potential hit, an actual kill and a collected pickup are separate events. Conditional effects stay conditional. Ascendancy explanations and notes identify the steps the player must take.

## Reviewing an export

The background refresh and `mix yap.trees.sync` review the installed game data independently of artwork downloads. The background refresh checks the initial inventory and changed revisions. An incomplete release stays pending until the tree, gem, private scaling and gear data are available. The server keeps the last complete revision for a same-patch comparison while it waits for missing public or private rows, the unique item supplement, or matching gem and gear data. A failed review is retried and other releases can still be checked.

```sh
mix yap.mechanics.coverage
mix yap.mechanics.coverage --version 1.0.0c
mix yap.mechanics.coverage --json --details
```

The standalone report compares the requested tree and its latest compatible catalogues with the preceding complete installed tree. If a previous catalogue is damaged or incomplete, the comparison falls back to the nearest earlier readable, complete export. JSON includes revisions and changed source identities. Add `--details` to include entries that are unchanged. Raw scaling, account information and builds stay out of the report.

| Status | Meaning |
| --- | --- |
| Indexed | At least one capability has evidence for this export. Other parts of the same source may still be unknown. |
| Reviewed | An existing rule checks a specific property outside the interaction index. |
| Numeric | At least one numerical passive contribution can be evaluated. |
| Unmapped | The report found no matching rule in the checked layers. |
| Missing | An expected record, private effect or matching base is absent. |
| Drift | Evidence for an existing rule changed. Recheck the relevant effect before trusting it. |
| Unverified | This patch needs validation. Source changes can still be compared independently. |

A moved unique retains its identity through its game and visual identifiers. Missing expected sources appear in the review list separately from installed totals. Count the groups separately. Internal grants include effects that cannot be socketed. Class overrides replace existing sockets. The base item check covers daggers because their implicit modifiers can change when Eclipse activates. The totals are an inventory of sources and cannot be added up into a percentage of game mechanics simulated.

## Initial coverage on 1.0.1

The first comparison with 1.0.0c found 33 added sources, 144 changed sources and one removal. All previously checked rules passed their evidence checks. These counts give future reviews a starting point.

| Source | Indexed | Reviewed outside the index | Numeric only | Missing | Unmapped | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Active and Spirit skills | 59 | 16 | 0 | 0 | 216 | 291 |
| Support gems | 11 | 15 | 0 | 0 | 552 | 578 |
| Ascendancy nodes | 18 | 81 | 160 | 0 | 222 | 481 |
| Passive nodes | 11 | 0 | 1,789 | 0 | 2,637 | 4,437 |
| Class overrides | 0 | 1 | 177 | 0 | 58 | 236 |
| Unique items | 18 | 23 | 0 | 57 | 420 | 518 |
| Dagger bases | 0 | 2 | 0 | 0 | 24 | 26 |
| Internal grants | 10 | 0 | 0 | 0 | 615 | 625 |

The 57 missing unique items have no verified base match in this export. The importer found multiple possible matches for 39 and no match for 18. The planner leaves them unresolved.

Each row counts a source once, even if it supplies several effects. For example, an indexed support may still have an unmodeled modifier. A source outside the index may still have a working tooltip or a numerical contribution in another calculation.
