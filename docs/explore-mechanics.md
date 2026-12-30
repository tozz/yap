# What can Explore discover from a class and Ascendancy?

The benchmark asks whether YAP can find a playable interaction and explain what makes it work. A candidate earns credit for an observed or conditional effect in a legal plan. A matching name, eight spent points or a similar looking tree is insufficient.

The four comparisons come from the [Mobalytics featured builds](https://mobalytics.gg/poe-2/builds) as seen on 29 December 2026. Keep these cases stable when the page rotates. The authors illustrate design choices. Other solutions are possible, and these checks establish neither optimality nor damage or survival parity.

## Reproduce the comparison

Run `mix test test/yap/explore/featured_builds_test.exs` with the bundled game data. This generates the four comparisons and a fifth, independent Titan case. For lower-level checks, run `mix test test/yap/calculations/mechanics*_test.exs test/yap/calculations/interactions_test.exs test/yap/explore/character_mechanics_test.exs`.

The index tests check the runtime effects of all 27 Ascendancies against the full inventory on each export, including class and Ascendancy substitutions. They also compare discovery with combat for every selectable spell across 64 combinations of damage restrictions and conversions on each export. This checks consistency between the two systems. Some combinations cannot be equipped together, and agreement alone does not establish in-game damage.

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

## Independent discovery benchmark

The fifth case starts with **Warrior → Titan**. It tests whether Explore can assemble three complementary roles when the Ascendancy improves an interaction that already works. The guide comparisons supply none of the skills, equipment or priorities. The [role checks](../lib/yap/calculations/mechanics/slams.ex) read the attack and its support separately. The [index](../lib/yap/calculations/mechanics/index.ex) finds a path from the player's Aftershock to a support that leaves ground to a totem that consumes it.

On both exports, against packs and a lone boss, the generated player linked **Tectonic Ground** to **Supercharged Slam**. **Shockwave Totem** occupied its own socket. The planner spent all eight Ascendancy points, reaching Earthbreaker, Ancestral Empowerment, Crushing Impacts and Mountain Splitter. It could pay for placement and a staged release and found time for one possible eruption. [Change the assumptions](explore-interactions.md#titan-and-jagged-ground) to see the timing and resource limits. A stage, contact with the patch and a living totem are assumptions. The result gives no credit for random extra Aftershocks or repeated hits.

The same search also found **Hrimnor’s Hymn**. The weapon adds an Aftershock to the player's own slam. The second direction preserves the ordinary mace option for comparison. The weapon's level, damage rolls and contact with a target matter before treating it as an upgrade. Neither direction works without the ground-producing link. The test saves and reopens both.

The player-facing **Area attacks** choice includes qualifying melee attacks and ranged payloads. An area effect on a triggered follow-up alone cannot establish the opening attack. For example, Toxic Domain needs a separate projectile hit. The planner compares reviewed Ascendancy branches after equipment fit, before ordinary passive weights. A missing prerequisite can still leave Ascendancy points unspent.

Automatic searches [refine the first four directions that fit](../lib/yap/explore/character_plan/search.ex). More refinement time alone cannot find an item or branch that never entered those directions. On 1.0.1, the Titan example exposes three distinct gaps.

- **Hulking Form** increases the effect of small passives by 50%. Comparing its four-point path with Mountain Splitter requires recalculating eligible small passives, including rounding and any changes to equipment requirements. The planner currently leaves it unpriced.
- **Caged Mammoth** gives Slam Aftershocks a 10–20% chance to create Jagged Ground. YAP recognizes that chance. It cannot yet estimate how often a fresh patch will be available for the totem. Removing Tectonic Ground must still break the benchmark’s reliable link.
- **Tidebreaker** grants Anchor Drop on a Heavy Stun against a rare or unique enemy. The export includes a two-second cooldown and a 1.5-second fall time. A recommendation needs a verified connection between the weapon and the trigger, a qualifying stun and a target still in range when the hit lands.

The [index tests](../test/yap/calculations/mechanics_index_test.exs) change the identifiers of the attack and support, remove each provider in turn and block each intermediate event. The [combat checks](../test/yap/calculations/interactions_test.exs) also test wrong weapons, links, short channels, unaffordable payments and expiry. This is a regression test for combining reviewed roles. The solver still needs a way to fit and evaluate each new kind of interaction.

## What each effect can do

[Knowledge](../lib/yap/calculations/mechanics/knowledge.ex) keeps the tree, gem scaling and gear revisions together. A [fact](../lib/yap/calculations/mechanics/facts.ex) describes one effect of one provider. Its owner is the recipient. The active source, trigger, required or consumed events, outputs, blockers, conditions, amounts, damage types, costs and timing stay separate. Missing fields are unknown. A grant on an Ascendancy, a socket and an item can have similar names and different rules.

The planner loads the relevant providers for the selected class and branch. The [full inventory](../lib/yap/calculations/mechanics/catalogue.ex) also checks the remaining sockets, class overrides, internal grants, dagger bases and unique items offline. Only checked interactions enter the event search. An internal grant needs the exact provider, a travel choice needs an allocation and an item roll needs a measured value.

[Socket effects](../lib/yap/calculations/mechanics/socket_effects.ex) keep restrictions, triggers, timing, area and other observations on their own skill parts. [Item effects](../lib/yap/calculations/mechanics/item_effects.ex) distinguish possible rolls from measured values and check the exact item, granted part and trigger. Earthbound can trigger its own Spark from killing a Shocked enemy. A player casting Spark does not inherit that trigger. Ambiguous grants stay in the review queue. These observations cannot earn a score on their own.

Each effect lists its [supported uses](../lib/yap/calculations/mechanics/uses.ex). A source has a use when at least one of its effects has that use. The columns overlap.

| Use | Question answered | Example |
| --- | --- | --- |
| Recognize | Can we identify a specific effect and its scope? | Lunar Assault converts part of the primary Physical hit to Cold. This says nothing about a secondary hit. |
| Calculate | Can a calculation use a verified quantity or restriction? | The burst check can charge Archmage’s extra Mana at the equipped rank. Its Lightning damage still needs a damage model. |
| Recommend | Can a planner or skill suggestion choose this effect, or can it affect a route through weights, equipment requirements or a calculated goal? | The Necrotic Poison direction can require Lethal Venom. Pricing one bonus alone would not justify spending Ascendancy points on it. |
| Combat | Can an encounter check test a consequence under explicit assumptions? | The Ritualist can count possible self-hits during contact. A qualifying explosion is still conditional. |

[Values](../lib/yap/calculations/mechanics/values.ex) resolves one named part and rank. [Parameters](../lib/yap/calculations/mechanics/parameters.ex) checks common quantities for discovery and encounters. [Support](../lib/yap/calculations/mechanics/support.ex) checks linked modifiers separately from the active skill. [Conversion](../lib/yap/calculations/mechanics/conversion.ex) keeps inherent hit conversions distinct from global ones. [Modifiers](../lib/yap/calculations/mechanics/modifiers.ex) describes the scope of character bonuses and [CombatStats](../lib/yap/calculations/mechanics/combat_stats.ex) identifies passives used in specific encounters.

[Starters](../lib/yap/calculations/mechanics/starters.ex) runs the same two-link picker used for new characters. The inventory tries ordinary and critical builds with and without a summon. It checks each supported restriction separately to find alternatives that the picker can actually fit. For example, Blood Magic rules out Zenith and Withering Disintegration rules out Swift Affliction. Minion Pact needs a minion. The inventory does not enumerate every combination of restrictions. A support further down a suggested list earns no credit for simply being listed. A socket choice alone carries only Recognize and Recommend.

[SupportStats](../lib/yap/calculations/mechanics/support_stats.ex) and [Encounters](../lib/yap/calculations/mechanics/encounters.ex) describe the specific part that a combat check can use. Atziri’s Impatience can shorten the cooldown of a supported skill. It also removes resources on use. YAP recognizes that loss and withholds a remaining-pool estimate until the loss can be modeled. A single Mana cost cannot stand in for both the initial payment and an ongoing channel. A missing payment row cannot establish that an action is free.

Three examples illustrate how these boundaries affect calculated results.

- [Viper Strike](../lib/yap/calculations/viper.ex) applies verified equipment conversions to the original weapon ranges before scaling the destination damage. Original Sin can turn a Lightning hit into Chaos that contributes to poison. Extra damage gained in the same step does not feed that conversion. Competing destinations for the same damage stay unpriced.
- [Blazing Vortex](../lib/yap/calculations/chains.ex) carries the placement cost and timer. Its copies scale the intercepted projectile independently of the placement hit. Mirage Deadeye needs a separate compatible socket. Herald of Chayula adds Decay on eligible attack hits and Dreamer’s Wrath consumes it on a living target.
- [Attack timing](../lib/yap/calculations/interactions/timing.ex) uses the linked rank. Charges, cooldowns and support modifiers can change when a skill becomes available again. A linked skill above rank 20 can use its own exported multiplier.

The server can inspect the primary support and its triggered spell at rank 19 in IEx.

```elixir
alias Yap.Calculations.Mechanics.{Catalogue, Knowledge}
pin = Enum.find(Catalogue.pins(), &(&1.version == "1.0.1"))
%{pending: [], knowledge: knowledge} = Catalogue.load(pin)
Knowledge.effects(knowledge, {:support, "SupportGemImpendingDoomTwo"}, 19)
|> Enum.map(&Map.take(&1, [:category, :triggers, :timing, :damage, :capabilities]))
```

Only the trigger has the Chaos damage range. A missing rank cannot inherit a neighbouring rank. The range describes the spell before combat adjustments. Trigger counts alone cannot determine its final DPS.

## How the server checks a mechanic

Rules give a meaning to each reviewed stat family. The server extracts matching effects automatically from the installed export. The planner can combine sources when their effects fit together. Turning a connection into a proposed build also needs code that can place its skills and items, set priorities and check the resulting encounter. The first four comparisons helped choose which effects to support, so a pass measures those capabilities. An unseen build would be a separate test of how well they generalize.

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
mix yap.mechanics.coverage --gaps
mix yap.mechanics.coverage --queue
mix yap.mechanics.coverage --json --details --queue
```

### What runs automatically

1. [Validation](../lib/yap/calculations/mechanics/validation.ex) checks the exact tree, gems, scaling, equipment and supplement. The server checks compatible 1.x exports against the bundled 1.0.1 reference, using 1.0.0c for its own patch family. The reference stays fixed even if the same unreviewed change appears in several releases. A new major version or a change to class base attributes or point limits requires a separate review.
2. The readers run again on the incoming records. Unchanged evidence can keep its existing uses. [Numeric changes](../lib/yap/calculations/mechanics/fingerprint.ex) can qualify for recalculation only in narrow cases, such as a single signed passive amount that agrees with its wording or a positive rank cost in the same pool. Changes to a condition, trigger, recipient, unit, rank set or link need review. Additions and affected dependencies are held. Removed providers are listed separately.
3. [Five interaction checks](../lib/yap/calculations/mechanics/checkpoints.ex) look for the surviving prerequisites against packs and a lone boss. They test graph connectivity. The separate character benchmark also fits gear and sockets, spends points, checks combat and reopens the saved results. It runs in the test suite, outside the sync job.
4. The server keeps a [decision for each set of revisions](../lib/yap/calculations/mechanics/release.ex) and rules version. A partial release can use unaffected rules. Held data remains visible in raw exports for editing and inspection. On a cold start an older complete set of revisions can be checked again on demand.
5. When gems and gear arrive separately, a fresh draft uses the latest complete compatible pair. Existing builds keep their selected revisions. When a build combines two reviewed revisions within one patch, YAP rechecks grants against its actual sockets and keeps restrictions from the equipment review. Excluded measurements remain in the stash. A staggered gear refresh can still use unchanged equipment with the bundled tree. A socketless comparison across revisions requires identical private grant rows.
6. Point costs, extra points, radius connections, weapon set access and both sides of branch unlocks are checked against the reference. A changed rule can invalidate a route even if the socket has no visible stat. Recheck the affected path before accepting a new rule.

Run `mix test test/yap/calculations/mechanics_validation_test.exs` to exercise synthetic same-patch replacements, future patches, incomplete releases, missing sources and automatic rechecks. Inspect `validation.held`, `validation.removed`, `drift` and `checks` in the JSON report. Reproduce the affected interaction before widening a rule. The release decision uses the fixed reference. The following change report answers a separate question about what changed since the preceding export.

The standalone report compares the requested tree and its latest compatible catalogues with the preceding complete installed tree. If a previous catalogue is damaged or incomplete, the comparison falls back to the nearest earlier readable, complete export. JSON includes revisions and changed source identities. Use `--json --details` to see each effect’s owner, conditions, inputs, outputs, blockers, conversion endpoints and capabilities. The comparison tracks changes to point conversions, third weapon set access, allocation radius and branch unlocks. A replacement grant counts as a lost effect even when the new skill has the same uses. A regression lists lost capabilities on the whole source under `lost` and on individual effects under `lost_effects`. For example, a socket that loses its recharge bonus can still have a combat check for Armour. Raw scaling, account information and builds stay out of the report.

Use `--gaps` to see the 20 most common repeated stat IDs on unmapped nodes and primary supports. Each group counts distinct sources in one category. Add `--json` for the whole list and example keys. These IDs help prioritize the next review. A repeated ID still needs a verified meaning before use.

Use `--queue` for repeated outstanding inputs across both unmapped and partially covered sources. The JSON adds individual entries under `queue` and repeated stat IDs under `families`. The [inventory](../lib/yap/calculations/mechanics/inventory.ex) counts a stat once per set across ranks, plus skill parts, passive inputs, item lines and dagger implicits. Missing or held sources keep a review entry even when their data is absent. A traced input means a reader could identify that input. It says nothing about whether a particular build benefits from it.

| Status | Meaning |
| --- | --- |
| Indexed | A checked interaction can supply or constrain an event. Other parts of the same source may still be unknown. |
| Reviewed | An existing rule checks a specific property outside the interaction index. |
| Numeric | At least one numerical passive contribution can be evaluated. |
| Choice | A parent socket offers alternatives, such as a travel attribute or a Traditions of Combat option. An option selected through its parent cannot be recommended independently. |
| Recognized | An observed effect has evidence but no applicable calculation, recommendation or interaction rule. |
| Unmapped | The report found no matching rule in the checked layers. |
| Missing | An expected record, private effect or matching base is absent. |
| Drift | Evidence for an existing rule changed. Recheck the relevant effect before trusting it. |
| Unverified | This source or patch needs validation. Source changes can still be compared independently. |

A moved unique retains its identity through its game and visual identifiers. Missing expected sources appear in the review list separately from installed totals. Count the groups separately. Internal grants include effects that cannot be socketed. Class overrides replace existing sockets. The base item check covers daggers because their implicit modifiers can change when Eclipse activates. The totals are an inventory of sources and cannot be added up into a percentage of game mechanics simulated.

## Coverage on 1.0.1

The comparison with 1.0.0c found 33 added sources, 147 changes and one removal. The readers reported no drift on the bundled data. Four sources lost an effect. Potent Incantation (19125) traded a Cast Speed penalty for conditional Mana Cost Efficiency. Two trap nodes (33964 and 64295) changed from Cooldown Recovery to reduced detonation time. Concussive Trap replaced a fire effect. These losses appear even when the source still has other uses.

| Source | Recognize | Calculate | Recommend | Combat | Unmapped | Missing | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Active and Spirit skills | 282 | 29 | 85 | 29 | 9 | 0 | 291 |
| Support gems | 287 | 66 | 112 | 68 | 291 | 0 | 578 |
| Ascendancy nodes | 348 | 203 | 219 | 50 | 133 | 0 | 481 |
| Passive nodes | 3,206 | 2,238 | 2,043 | 273 | 1,231 | 0 | 4,437 |
| Class overrides | 179 | 176 | 177 | 0 | 57 | 0 | 236 |
| Unique items | 340 | 42 | 8 | 8 | 121 | 57 | 518 |
| Dagger bases | 2 | 2 | 0 | 2 | 24 | 0 | 26 |
| Internal grants | 76 | 13 | 0 | 13 | 549 | 0 | 625 |
| **All sources** | **4,720** | **2,769** | **2,644** | **443** | **2,415** | **57** | **7,192** |

Compared with the previous readers on the same export, YAP recognizes at least one effect on 1,172 additional sources. Most of the gain comes from observations. The input review traces 9,074 of 26,305 inputs and still finds outstanding work on 1,636 sources with at least one identified effect.

The number of unmapped passive sockets dropped from 1,788 to 1,231. [Extraction](../lib/yap/calculations/mechanics/extraction.ex) separates the bonuses on each socket. [Recurring](../lib/yap/calculations/mechanics/recurring.ex) checks the signed amount against the displayed line as well as the structured stat ID. These observations carry no automatic score.

The 57 missing unique items have no verified base match in this export. The importer found multiple possible matches for 39 and no match for 18. The planner leaves them unresolved.

Each row counts a source once, even if it supplies several effects. For example, an indexed support may still have an unmodeled modifier. A source outside the index may still have a working tooltip or a numerical contribution in another calculation.
