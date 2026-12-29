# What can Explore discover from a class and Ascendancy?

The benchmark asks whether YAP can find a playable interaction and explain what makes it work. A candidate earns credit for an observed or conditional effect in a legal plan. A matching name, eight spent points or a similar looking tree is insufficient.

The four comparisons come from the [Mobalytics featured builds](https://mobalytics.gg/poe-2/builds) as seen on 29 December 2026. Keep these cases stable when the page rotates. The authors illustrate design choices. Other solutions are possible, and these checks establish neither optimality nor damage or survival parity.

## Reproduce the comparison

Run `mix test test/yap/explore/featured_builds_test.exs` with the bundled game data. For lower-level checks, run `mix test test/yap/calculations/mechanics_index_test.exs test/yap/calculations/mechanics_knowledge_test.exs test/yap/calculations/mechanics_coverage_test.exs test/yap/calculations/mechanics_evidence_test.exs test/yap/explore/character_mechanics_test.exs`.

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

## What each effect can do

[Knowledge](../lib/yap/calculations/mechanics/knowledge.ex) keeps the tree, gem scaling and gear revisions together. A [fact](../lib/yap/calculations/mechanics/facts.ex) describes one effect of one provider. Its owner is the recipient. The active source, trigger, required or consumed events, outputs, blockers, conditions, amounts, damage types, costs and timing stay separate. Missing fields are unknown. A grant on an Ascendancy, a socket and an item can have similar names and different rules.

The planner loads the relevant providers for the selected class and branch. The [full inventory](../lib/yap/calculations/mechanics/catalogue.ex) also checks the remaining sockets, class overrides, internal grants, dagger bases and unique items offline. Only checked interactions enter the event search. An internal grant needs the exact provider, a travel choice needs an allocation and an item roll needs a measured value.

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
```

The standalone report compares the requested tree and its latest compatible catalogues with the preceding complete installed tree. If a previous catalogue is damaged or incomplete, the comparison falls back to the nearest earlier readable, complete export. JSON includes revisions and changed source identities. Use `--json --details` to see each effect’s owner, conditions, inputs, outputs, blockers, conversion endpoints and capabilities. The comparison tracks changes to point conversions, third weapon set access, allocation radius and branch unlocks. A replacement grant counts as a lost effect even when the new skill has the same uses. A regression lists lost capabilities on the whole source under `lost` and on individual effects under `lost_effects`. For example, a socket that loses its recharge bonus can still have a combat check for Armour. Raw scaling, account information and builds stay out of the report.

Use `--gaps` to see the 20 most common repeated stat IDs on unmapped nodes and primary supports. Each group counts distinct sources in one category. Add `--json` for the whole list and example keys. These IDs help prioritize the next review. A repeated ID still needs a verified meaning before use.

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
| Unverified | This patch needs validation. Source changes can still be compared independently. |

A moved unique retains its identity through its game and visual identifiers. Missing expected sources appear in the review list separately from installed totals. Count the groups separately. Internal grants include effects that cannot be socketed. Class overrides replace existing sockets. The base item check covers daggers because their implicit modifiers can change when Eclipse activates. The totals are an inventory of sources and cannot be added up into a percentage of game mechanics simulated.

## Coverage on 1.0.1

The comparison with 1.0.0c found 33 added sources, 147 changes and one removal. All reviewed data checks passed. One effect lost coverage. Potent Incantation (19125) traded its 5% Cast Speed penalty for 25% increased Mana Cost Efficiency while on Low Mana. It still has a calculated Spell Damage bonus. The conditional efficiency bonus is recognized and carries no price. The report flags the lost cast speed calculation even though the passive remains numeric.

| Source | Recognize | Calculate | Recommend | Combat | Unmapped | Missing | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Active and Spirit skills | 127 | 27 | 85 | 27 | 164 | 0 | 291 |
| Support gems | 154 | 62 | 112 | 64 | 424 | 0 | 578 |
| Ascendancy nodes | 323 | 202 | 218 | 49 | 158 | 0 | 481 |
| Passive nodes | 2,649 | 2,230 | 2,043 | 265 | 1,788 | 0 | 4,437 |
| Class overrides | 179 | 176 | 177 | 0 | 57 | 0 | 236 |
| Unique items | 41 | 41 | 7 | 7 | 420 | 57 | 518 |
| Dagger bases | 2 | 2 | 0 | 2 | 24 | 0 | 26 |
| Internal grants | 73 | 13 | 0 | 13 | 552 | 0 | 625 |
| **All sources** | **3,548** | **2,753** | **2,642** | **427** | **3,587** | **57** | **7,192** |

The earlier inventory had 2,637 unmapped passive sockets. [Extraction](../lib/yap/calculations/mechanics/extraction.ex) now identifies a further 849. These comprise 305 attribute choices, 405 observations and 139 sources used by encounter checks. The 20 most common previously unmapped non-travel stat identifiers touched 448 distinct sockets. All 448 now have an identified effect. Of these, 70 contribute to an encounter check and 378 have observations only. [Recurring](../lib/yap/calculations/mechanics/recurring.ex) checks the signed amount against the displayed line as well as the structured stat ID. These observations carry no automatic score.

The 57 missing unique items have no verified base match in this export. The importer found multiple possible matches for 39 and no match for 18. The planner leaves them unresolved.

Each row counts a source once, even if it supplies several effects. For example, an indexed support may still have an unmodeled modifier. A source outside the index may still have a working tooltip or a numerical contribution in another calculation.
