# What can Explore discover from a class and Ascendancy?

The benchmark asks whether YAP can find a playable interaction and explain what makes it work. A candidate earns credit for an observed or conditional effect in a legal plan. A matching name, eight spent points or a similar looking tree is insufficient.

The four comparisons come from the [Mobalytics featured builds](https://mobalytics.gg/poe-2/builds) as seen on 29 December 2026. Keep these cases stable when the page rotates. The authors illustrate design choices. Other solutions are possible, and these checks establish neither optimality nor damage or survival parity.

## Reproduce the comparison

Run `mix test test/yap/explore/featured_builds_test.exs` with the bundled game data. This generates the four comparisons and two independent cases for Titan and Spirit Walker. For lower-level checks, run `mix test test/yap/calculations/mechanics*_test.exs test/yap/calculations/*interactions_test.exs test/yap/explore/character_mechanics_test.exs`.

The index tests check the runtime effects of all 27 Ascendancies against the full inventory on each export, including class and Ascendancy substitutions. They also compare discovery with combat for every selectable spell across 64 combinations of damage restrictions and conversions on each export. This checks consistency between the two systems. Some combinations cannot be equipped together, and agreement alone does not establish in-game damage.

1. Open a fresh draft for each class. Set its Ascendancy. Use the same level 90, 24 campaign points, eight Ascendancy points, empty stash and trade availability in every run. Do not select any play style, focus, weapon, gem, item, passive or priority.
2. Run [the server comparison](../test/yap/explore/featured_builds_test.exs) separately for packs and a boss without adds, on both 1.0.0c and 1.0.1. All results are generated before checking for the expected effects. There are no guide downloads or imported layouts. A qualifying result may be one of several choices.
3. Check what happens before granting access to locked skills. Repeat the Ritualist run with the Ritual unlock confirmed as a separate experiment. Check the four leading directions for distinct skills, Ascendancy investment and a version without a required unique. Save and reopen every retained version. Inspect the recipient, links, activation and encounter assumptions on the qualifying builds.
4. For a player-facing check, use **My builds → Plan a character**. Pick the play style in the table and leave the other preferences blank. The interface still requires a play style. Open **Why these passives?** and **Combat check**. Use **Adjust assumptions** to distinguish a steady source from a conditional one.

## Results and gaps

The 30-second examples on 1.0.1 use the planner’s default assumptions. The comparison measures whether a direction exists, independent of its position in the list. A focused combat test can establish what an interaction does. The class-only run must also discover a working combination on its own.

| Reference and play style | What YAP found | What remains uncertain |
| --- | --- | --- |
| [Doom Toads Blood Mage](https://mobalytics.gg/poe-2/builds/deadrabbit-doom-toads-bloodmage) · Spellcasting | A self-cast curse creates Witchtoad ground and also has a removal trigger. Windscream removes the delay. The spell hits can benefit from Sunder the Flesh and Vitality Siphon. | YAP chose Despair. The guide uses Elemental Weakness with mana scaling. Each leap needs to land, and recasting alone cannot guarantee a removal. The search has yet to assemble and sustain the guide’s Archmage, Mana Remnants and Mind Over Matter setup. |
| [Whirling Blades Assassin](https://mobalytics.gg/poe-2/builds/whirling-blades-assassin-endgame-build) · Ranged attacks | A dagger attack with Pin, a source of Darkness, Stealth from Shroud, and Eclipse. With at least +5 maximum Darkness on the dagger, the individual check reaches the requirement at 15 s in packs and 23 s against a boss. Including the opening curse and cast times, Eclipse activates at 15.5 s and 23.5 s respectively. In both runs it stays active for 5.8 s and four volleys finish before it expires. | The guide aims for sustained Eclipse through Remnant pickups. Remnants of Kalguur and Explosive Transmutation have scaling records but no selectable gem rows in these exports. They remain a hypothetical check. Never credit those pickups to the generated character. |
| [Gloomswarm Ritualist](https://mobalytics.gg/poe-2/builds/gloomswarm-ritualist) · Area attacks | The planner identifies the missing unlock. With access confirmed, Queen’s Procession and Gloomform produce 20 possible self-hit triggers in six seconds of contact, with zero incoming enemy hits. | On 1.0.1 each hit in this example is 79–118 Physical before mitigation. Explosions still depend on whether a mitigated self-hit qualifies. Heavy Stun can interrupt the sequence. |
| [Whirling Assault Squire](https://mobalytics.gg/poe-2/builds/ruetoo-whirling-assault-squire-knight) · Minions and companions | Esteemed Mentor grants the Squire. Its own Quarterstaff attack benefits from Sturdy Ally and a maintained Holyflame Link from The Hallowed Monarch. The player gets no added Fire from that link. | Whirling Assault was already a supported Squire choice. The test checks the new link, recipient and Strength transfer. It does not model a companion loadout swap, continuous contact or all boss buffs. |

All four qualifying directions used eight Ascendancy points in both encounters on both exports. The Ritualist result requires the explicit unlock. Saving a direction records item targets. It never gives the account an item. Exclude Windscream to test the slower curse activation, or exclude Gloomform to remove the sprint interaction.

## Checking the generated sequence

Open **Combat check** on a proposed character. The 30-second result uses the proposed equipment, including items marked as targets. Change the encounter or adjust an assumption to replay the same plan. Both weapon sets share these edits. Choosing another version restores its search assumptions. **First action** shows what is available before setup. Estimates in **Individual interactions** each start from full pools. Their activations can come earlier than in the shared sequence.

The [server replay](../lib/yap/calculations/fight.ex) runs the same sockets, equipment and tree against packs and a lone boss. It repeats each run with a harder condition displayed beside the result. The opening curse, when recommended, costs time and resources once. It grants no assumed damage bonus. The [clock](../lib/yap/calculations/fight/clock.ex) deducts upfront costs when the action starts and charges ongoing costs over time. It records contact at completion. Stored uses recharge in series. A channel starts recharging at release. The wait totals include time spent waiting for a charge or recovery at the end of the window, even if the next action cannot finish. Recovery continues during casts, channels, link upkeep and weapon swaps. The player must have at least one Life left after costs. Incoming hits, leech and healing pickups are excluded. Survival and kills require separate checks.

The defaults use 500 ms per action, 1,000 Mana, 20 Mana recovered per second before modifiers, no Life regeneration and the build's estimated Life. The Spirit allowance is an editable assumption shared by all simultaneous reservations. A weapon change takes 500 ms by default. Allow for both swaps in a repeating sequence, use the smaller pools and slower recovery common to both sets, and check that the effect persists across the swap. Include projectile travel and reloads in the action time. A delayed impact must still arrive before the patch, totem, fuse or wall expires.

These examples use the first matching direction in the level 90 boss search on 1.0.1. The outcomes count opportunities. A totem still needs to connect, and a Witchtoad still needs to land.

| Generated interaction | With the default assumptions | Under harder conditions |
| --- | --- | --- |
| Titan | After Vulnerability, totem placement and channelling, the first opportunity to erupt comes at 4.25 s. Eight fresh patches can erupt in 30 s. | A 4.5 s delay misses every four-second patch. |
| Assassin | Eclipse activates at 23.5 s. Four volleys finish during its 5.8 s window. | Without ambushes, Eclipse never activates. Only packs can supply Glory from kills. |
| Blood Mage | Five Despair casts spend 1,125 Life and 1,125 Mana. Three possible Doom Blasts and 20 potential Witchtoad spawns fit before the next cast would be lethal. | With no confirmed curse removals, all 20 spawns remain possible but no Doom Blast is credited. |
| Ritualist | With the Ritual unlock confirmed, six seconds of contact produce 20 self-hits before mitigation. | Two seconds of contact produce six self-hits. Both runs assume uninterrupted sprinting. |
| Knight | After Elemental Weakness and Holyflame Link, the Squire can benefit for 29 s while the player pays for their own attacks. | Outside link range the Squire gains no Fire. The player never receives that bonus. |

If Siren’s Scales runs out of Mana, the Ritualist continues sprinting. Later self-hits deal their full Physical amount before armour. If Holyflame Link ends, the Knight can finish an attack in progress and keep attacking with the remaining pools and charges.

Version comparisons use the original search assumptions. Only versions with the same interaction, actors, priorities, availability and Ascendancy coverage can trade places on this evidence. First favour versions that still work under the harder conditions. Compare measured damage or the same kind of opportunity within that group. A better passive score must preserve performance in both encounters. An extra Doom Blast cannot cost Witchtoad spawns. A longer link must retain the Fire per ally hit and the player’s attacks. Missing damage, uncertain reservations and sequences with only a payment check cannot decide a winner.

For a supported attack with measured weapon ranges, compare the first three seconds and the average over thirty seconds. Generated Viper Strike previews estimate gem rank from character level and include verified support bonuses. Saving a preview leaves the player's measured gem rank unset. For supported bow and dagger attacks the default is 500 ms before character speed bonuses. If a speed roll is missing, the preview can still show timing and costs. Enter the measured time after speed modifiers to compare damage. An opening curse uses its own cast time. Blazing Vortex takes 600 ms to place by default, independently of the time per shot. The preview assumes rank 1, a distance of 2 m and one copy per interception. Check your bow’s actual rank in Combat. Dreamer's Wrath uses the exported 600 ms cast time. Use the detailed combat comparison to enter Blade Vortex channel costs. The generator withholds incomplete damage totals.

For interactions with verified actions but unknown trigger timing, the replay shows which manual actions the player can afford. For example, with Raging Spirits and Fireball it accounts for the reservation and Fireball casts. It makes no prediction about how many minions hit the enemy.

### Comparing whole builds

The [server search](../lib/yap/explore/character_plan/refit.ex) checks duplicate owned copies before the first passive exchange. Exhausting the passive paths still leaves scheduled comparisons of skills and gear, even with a fully pinned tree. Later passes can try other providers, support groups, complementary skills, full-depth Ascendancy alternatives and pairs of changes. A different weapon can require a new path and different supports. A pair can enter the comparison even if neither change would have won alone. Each trial must keep the original direction, required purchases, availability, spending and any verified grants. Weapon swaps have to keep the separate scores for both sets and pass the handoff check again.

A proposal must improve a measured result without lowering the performance of any of the four replays. Check both packs and a lone boss, each under normal and harder conditions. Keep the same known damage sources and any working opening curse. Its cast can cost Mana even when the enemy resistance change remains unpriced. If the opening fails in all four runs, try cheaper sockets first. The planner can omit an optional curse only if it never cast. Compare completed actions after a repair, since an ally-only subtotal can hide an unpaid player attack. Keep the same ally measurements and unpriced effects. A restored Holyflame Link must reach a Squire hit in each normal replay, and the player must pay for any planned attacks in all four. A link can end before the Squire’s first hit even if the player already attacked. Extending it can establish a first Fire contribution while the Squire’s base hit remains unknown. Falling Thunder must land charged slams normally and can land uncharged slams when Shock fails. The [comparison](../lib/yap/calculations/fight/delivery.ex) keeps unmeasured hits out of the totals and distinguishes an ordinary attack from a trigger or time in link range. Protect the explicit priorities, measured defences and minimum Life while the search revisits the tree. Rebuild the proposed setup from the pinned exports again before saving.

To isolate a support change, hold the final tree, equipment and resources constant and restore one socket group at a time. Here is a controlled five-pass test on the 1.0.1 Poison Assassin. It uses Viper Strike, Plaguefinger, a projected unmodified dagger, level 90, five support sockets per skill, 1,000 Mana, 20 Mana/s, 240 Spirit and 1,800 enemy armour. The figures are 30-second subtotals rounded to whole damage. They exclude the resistance benefit of Despair. The price of a passive uses the Mana and time remaining after the opener. A saved combat goal uses the winning attack cadence from the rotation search.

| Changed support groups | Attacks against packs | Wait for recovery | Packs | Lone boss |
| --- | ---: | ---: | ---: | ---: |
| Neither | 24 | 18.75 s | 25,648 | 42,308 |
| Despair | 28 | 16.90 s | 30,774 | 44,101 |
| Viper Strike | 51 | 6.60 s | 49,114 | 73,601 |
| Both | 59 | 3.07 s | 54,999 | 79,290 |

Compare each row across the two builds. The harder replay adds 250 ms between Viper Strikes. With the original supports the player still pays for 24 attacks, but the pack subtotal rises from 25,648 to 28,607. Spreading out the hits changes how long each poison deals damage before a stronger stack or a fresh target replaces it. With both support changes, the delay cuts the attack count from 59 to 42 and the subtotal drops to 48,849.

On that tree, Viper Strike exchanged Elemental Armament II and Chaos Mastery for Escalating Poison and Efficiency II. Despair exchanged Magnified Area II for Efficiency II. The in-app comparison starts with the original tree as well as the original sockets, so its first column includes the cost of the old passive path.

For a separate [Zoo Huntress check](../test/yap/explore/character_refit_test.exs), fund 240 Spirit including a 50-Spirit beast and keep Armour Breaker. Compare transferred damage and the player attack against 1,800 armour. Unentered base hits remain unknown. For Knight, verify that the Squire retains Holyflame Link, that the opening curse remains in the sequence and that separation still removes the Fire bonus. A cheaper player attack by itself cannot justify dropping the curse.

### Comparing passive branches

Start with Warrior → Titan, Melee, level 90. Leave the other preferences blank for discovery. To repeat the comparison quickly, focus on Falling Thunder and compare the Power Charge and uncharged versions separately. Under **Combat resources**, vary available Mana and recovery. Both are player estimates held fixed across the tree comparisons. The recovery input includes regeneration from the player's expected gear and passives, before Mind over Matter.

The background search prices damage after conversion and existing increases. It also looks for whole branches that can buy another attack through speed or cheaper payments. These prices only select candidates. Refit travel attributes and equipment, check the same spend, skills, player priorities and defences, then replay each complete candidate against packs and a lone boss under both conditions. A distant cluster must justify its connectors at the requested level. **Compare passive paths** shows the exchanged points, the travel among them, the opening three seconds and the full 30-second average. A gain in sustained damage may cost opening damage. The search is bounded and cannot prove a global optimum.

The [Falling Thunder replay](../lib/yap/calculations/combat/thunder.ex) uses the equipped quarterstaff's displayed damage or, for an unowned catalogue target, its unmodified base including fixed Lightning damage. It pays for four consecutive uses of Tempest Flurry, including the triple strike and the final strike. Assume the final hit Shocks for eight seconds if its damage types allow Shock. Siphoning Strike must hit the same enemy while Shock is live for its shockwave and Power Charge. A charge can follow the player into the next pack. Its base duration is 15 seconds. The harder case assumes no Shock.

Falling Thunder counts one charged projectile or the uncharged cone. Quarterstaff speed and two-handed damage apply across the sequence. One with the Storm increases the number of charges counted for damage. Well of Power recovers Mana on an actual spend. Missing the setup payment after taking a hit also loses that recovery. The estimate excludes overlapping projectiles, critical hits, Rage, distance bonuses, random charge effects and enemy mitigation. An opening curse costs time and resources. Its damage benefit is excluded.

Here is a controlled comparison on a level 90 Hulking Form Titan in 1.0.1. Keep the same skill links, 1,000 Mana and a plain Reaching Quarterstaff (34–70 physical, 741 ms). Exchange the last eight points on the northern arm, including the connectors. Refit travel attributes for each branch. The results are average player damage per second over 30 seconds against fresh pack targets, with the Shock assumption above.

| Eight points spent on | 20 Mana/s | 150 Mana/s | Life from known sources |
| --- | ---: | ---: | ---: |
| Five Lightning damage passives and travel | 1,518 | 4,522 | 1,462 |
| Conservative Casting and cost efficiency | 2,040 | 4,137 | 1,484 |
| Mass Hysteria and attack speed | 1,407 | 6,255 | 1,440 |

At 20 Mana/s the efficiency branch pays for three charged slams instead of two. At 150 Mana/s all three paths run without a recovery delay. The speed path then delivers ten charged slams, but gives up 22 Life compared with the Lightning branch. The automatic search protects measured defences, so a damage gain alone cannot justify that swap.

Two fresh five-minute searches each compared 830 combinations and then refined their own starting trees. Both leading charged versions used 113 passive points and eight Ascendancy points. At 20 Mana/s the planner found Conservative Casting and cut recovery waits from 24.0 to 8.6 seconds. Average damage rose from 787 to 2,338 per second, while opening damage fell from 8,972 to 5,240. At 150 Mana/s it kept Mass Hysteria, eliminated recovery waits and raised the average from 5,373 to 5,860 per second. These examples compare complete trees. Which branches the search reaches within five minutes can vary.

For **Improve my build**, equip a measured quarterstaff, select Falling Thunder in Combat, enter the weapon interval before character and skill speed, choose **Limit spending**, then save the combat goal. The attack comparison can try repeating uncharged slams as well as running the full rotation. It excludes the opening curse. A missing owned range, unknown speed roll or unsupported damage link withholds the damage ranking. Changing the quarterstaff requires a new measurement.

## Independent discovery benchmarks

### Which uniques reach the first results?

Run the [discovery benchmark](../bench/explore_discovery.exs) against a prepared test database. Omit the version to use the latest installed tree. This check is separate from the normal test suite and the server’s patch validation.

```sh
MIX_ENV=test mix compile
MIX_ENV=test ERL_FLAGS="+S 4:4" mix run --no-compile --no-start bench/explore_discovery.exs 1.0.1 > /tmp/yap-discovery-1.0.1.json
```

The benchmark calls the internal generator with just class and Ascendancy. It creates a fresh character for packs and another for a lone boss. It keeps the default level and allowances, with no items, goals, skills, weapon preferences or pins. Each result must spend its Ascendancy budget, save, reopen with the same tree, skill rows and equipment targets and leave the stash empty. The SQL sandbox rolls everything back.

Progress goes to standard error. The JSON includes the exact catalogue revisions, rule version, each shortlist and per-item counts. Match items between reports using a unique pair of game and visual IDs. Inventory numbers can move between exports.

The 54 searches on the bundled 1.0.1 export returned six plans each. The first result for each family is primary. Further results in that family appear under **Compare versions**.

| Level 90 result | Plans | With a unique | Distinct unique items |
| --- | ---: | ---: | ---: |
| Primary | 216 | 14 | 7 |
| Alternative | 108 | 63 | 13 |
| All | 324 | 77 | 16 |

Each item counts once per plan, even when it appears in more than one slot. Four items appeared in both groups. A plan returned in both encounters counts twice. Only four results used multiple distinct uniques. Those four contained just two combinations, both on Spirit Walker. Each paired Sylvan’s Effigy with The Hammer of Faith. One added Treefingers.

With rule version 20, Warbringer gained Siege and Artillery Ballista with Ancestral Arbalest against both packs and a lone boss. These are conditional plans. Each started with 60 Spirit, enough for one Ballista and 16 short of a second. Smith of Kitava gained a Viper Strike alternative with Ming’s Heart in each encounter. Widowhail did not reach these shortlists. In a separate level 90 Deadeye search with **Ranged + Bow**, 42 of 345 proposals included it. The first appeared tenth in the order of trials. Adding a measured Widowhail and quiver to the stash and enabling owned items moved it to first. Setting the quiver bonus weight to 10 also moved it to first with an empty stash. This measures discovery priority. Damage still depends on the equipped pair.

The 1.0.0c benchmark had the same item distribution. Caged Mammoth was newly eligible on 1.0.1 but did not reach these shortlists. The live planner also needs a play style and can keep searching in the background. A five-minute search, a specified weapon or a required interaction can surface other items.

In a separate inspection before fitting, the initial [directions](../lib/yap/explore/character_plan/directions.ex) included 36 of the 39 uniques with a recommendation role. Wake of Destruction needs a Lightning preference. Snakebite and Yriel’s Fostering have roles in other comparisons. Some proposals are incompatible with the final skills or equipment. The goal is to find useful interactions and compare alternatives, so the benchmark has no minimum number of uniques per build.

### Four bow interactions and Sandblast

Run `mix test test/yap/explore/projectile_plan_test.exs test/yap/explore/glory_plan_test.exs` for generation, equipment changes and saved snapshots. The [projectile](../test/yap/calculations/effect_test.exs) and [Glory](../test/yap/calculations/glory_test.exs) tests cover the combat clock. The [bow](../test/yap/calculations/projectile_interactions_test.exs) and [sword](../test/yap/calculations/glory_interactions_test.exs) tests check how skill parts, equipment and passives interact. The five guides below describe interactions to look for **after** generation. No guide data goes into a search.

With rule version 18 and only class and Ascendancy specified, the six-choice searches across both exports and both encounters returned 96 plans. All 96 saved, reopened and spent eight Ascendancy points. Deadeye found all four bow interactions with Tornado Shot. Master at Arms found a sword opener for two Glory skills and unlocked Sand of the Dunes. Infiltrator found Gas Grenade with Explosive Grenade and Cluster Grenade with Explosive Shot. Both pairs used Expert Planning and Leave No Trace. Gemling Legionnaire included Lightning Arrow with a Herald against packs and needed a bow preference to surface Snipe.

I then supplied just **Ranged + Bow** or **Melee + Sword** on 1.0.1. All 48 plans saved and reopened with eight Ascendancy points. All three bow classes found all four interactions. The Infiltrator search tried a cloud and Detonator early and put Gas Arrow with Detonating Arrow and Tornado Shot first. Both gas variants could use Leave No Trace. The four remaining Infiltrator options still lacked a verified major Ascendancy benefit. Which class scales these interactions best remains open.

Of those two groups, 52 of 96 and 41 of 48 plans had a projectile, follow-up or Glory replay. After reopening, I equipped the proposed items in memory and selected the same action and optional opener. Both encounters reproduced the preview in all 186 comparisons, including the more conservative assumptions. The stash stayed empty.

I let each level 90 search run for five minutes on four Erlang schedulers, starting with packs. All 58 shortlisted plans saved and reopened with eight Ascendancy points. **Compare versions** offered each bow interaction three ways on each of the three characters. Tornado Shot used a socket, Blazing Vortex used The Flame of Hope, and a third version switched to a second bow before attacking. All 12 swap versions produced a copied outcome against packs and a lone boss. Losing the vortex on swap removed those outcomes. Direct shots could still reach a rod or create a cloud.

In the same run, a Master at Arms used Charged Slash and Sand of the Dunes. With five fresh normal enemies per attack, the first Sandblast started at 11.5 s. Against a single boss it started at 6.5 s. The boss supplied more Glory per eligible hit while the pack offered more contacts for Charged Bolts. This example assumes a hit every 500 ms when free to attack, a Shock each time and a Heavy Stun every fifth hit. Both replays spent 12.3 of 30 seconds waiting for resources. The intervals and triggered bolts are opportunities for damage.

| Comparison | What to check in the generated alternative | What stays conditional |
| --- | --- | --- |
| [Gas Arrow Infiltrator](https://mobalytics.gg/poe-2/builds/gas-arrow-shadow) | A copied Gas Arrow can leave a cloud for a fully charged Detonating Arrow. | The replay pays for the Detonator. Ignited ground from Flamewalker does not establish an automatic explosion. |
| [Lightning Arrow Deadeye](https://mobalytics.gg/poe-2/builds/lightning-arrow-farmer-fubgun) | Plant rods near the target and let beams reach the rods. Remove the contacts to lose the bursts. | Positioning and the number of rods reached are observations. |
| [Snipe Gemling](https://mobalytics.gg/poe-2/builds/instant-snipe-machine-gun-ds-lily) | Fire through a field after channelling. Compare ordinary releases to confirmed Perfect Timing. | The replay does not infer a tap-to-release breakpoint from quality or weapon speed. |
| [Ice Shot Deadeye](https://mobalytics.gg/poe-2/builds/flame-of-hope-deadeye) | Place Blazing Vortex, switch bows and send Ice Shot through the field. Count the shards released behind the target. | The field must survive the swap. Shards still need something to hit. |
| [Sandblast Master at Arms](https://mobalytics.gg/poe-2/builds/sandblast-master-at-arms) | Charged Slash can fund Sandblast and Shock and Awe. Separately, an off-hand Greentusk can enable Engage and a Frenzy spender. | Shock, Heavy Stun and repeated contact need confirmation. These results do not prove a three-set buff snapshot. |

Use [Combat check](explore-interactions.md#projectile-fields) to inspect those assumptions. These versions have timing and resource evidence. A paid shot, a possible trigger and a measured damage contribution answer different questions.

#### What did the Ascendancy and ordinary passives contribute?

Leave No Trace (52001) grants 20% more damage to a skill detonated by a Detonator. YAP checks for distinct compatible skills and a completed, paid detonation on the same set. The Infiltrator grenade combinations above completed three or four such actions in 30 seconds. This confirms a use for the notable under those assumptions. The timing check leaves the damage amount, the other stat on this node and the effect across a weapon swap unpriced.

I took the level 90 sword result above and changed only two choices after generation. Formative Years granted either Sand of the Dunes or Blood of the Arena. A single ordinary point went to either Prolonged Assault (19442) or a reachable Accuracy node (43923). All four allocations passed build validation, spent the same 114 ordinary points and eight Ascendancy points, and met the same equipment requirements on both exports.

I kept the same skills, links and equipment, opened with Elemental Weakness, and used 1,000 Mana with 20 Mana recovered per second. The attack and enemy assumptions are the ones above. These are counts over 30 seconds. Each pair shows packs first and a lone boss second.

| Formative Years | Ordinary point | Sandblast intervals | Possible bolt triggers |
| --- | --- | ---: | ---: |
| Blood of the Arena | Accuracy | 104 / 104 | 51 / 17 |
| Blood of the Arena | Prolonged Assault | 118 / 118 | 57 / 19 |
| Sand of the Dunes | Accuracy | 123 / 156 | 51 / 17 |
| Sand of the Dunes | Prolonged Assault | 123 / 156 | 57 / 19 |

With Heavy Stuns disabled, the last two rows matched the first two. With regular Heavy Stuns, Sand of the Dunes already kept the disc active through the end of the example. Prolonged Assault still extended Shock and Awe. A score based on disc intervals alone would miss that benefit. Accuracy, the hit damage bonus on Prolonged Assault and the potential value of Life leech need separate checks.

In the six Deadeye bow plans, switching the distance choice on Projectile Proximity Specialisation left the counts unchanged in both encounters. A test of that choice needs damage at known distances. More hits cannot stand in for harder hits.

### Aftershocks and Jagged Ground

The fifth case starts with **Warrior → Titan**. It tests whether Explore can assemble three complementary roles when the Ascendancy improves an interaction that already works. The guide comparisons supply none of the skills, equipment or priorities. The [role checks](../lib/yap/calculations/mechanics/slams.ex) read the attack and its support separately. The [index](../lib/yap/calculations/mechanics/index.ex) finds a path from the player's Aftershock to a support that leaves ground to a totem that consumes it.

On both exports, against packs and a lone boss, the generated player linked **Tectonic Ground** to **Supercharged Slam**. **Shockwave Totem** occupied its own socket. The planner spent all eight Ascendancy points, reaching Earthbreaker, Ancestral Empowerment, Crushing Impacts and Mountain Splitter. The individual check verifies the cost of placing the totem and releasing one staged slam. The [30-second check](#checking-the-generated-sequence) also pays for later casts and replaces the totem when it expires. [Change the assumptions](explore-interactions.md#titan-and-jagged-ground) to see the timing and resource limits. A stage, contact with the patch and a living totem are assumptions. The result gives no credit for random extra Aftershocks or repeated hits.

The same search also found **Hrimnor’s Hymn**. The weapon adds an Aftershock to the player's own slam. The second direction preserves the ordinary mace option for comparison. The weapon's level, damage rolls and contact with a target matter before treating it as an upgrade. Neither direction works without the ground-producing link. The test saves and reopens both.

The player-facing **Area attacks** choice includes qualifying melee attacks and ranged payloads. An area effect on a triggered follow-up alone cannot establish the opening attack. For example, Toxic Domain needs a separate projectile hit. The planner compares reviewed Ascendancy branches after equipment fit, before ordinary passive weights. If a particular trigger is missing, the planner can spend the points on other branches.

The [enabler tests](../test/yap/explore/character_enablers_test.exs) compare changes to the setup before routing. The three Titan examples have different requirements.

- **Hulking Form** costs four points including its prerequisites. The server fits another tree using the increased effect on eligible small passives. Each checked signed modifier is multiplied by 1.5 and truncated towards zero before addition. Travel attributes, Ascendancy nodes, notables, keystones and flags get no increase. A recommendation must improve at least one selected priority on the finished tree.
- **Caged Mammoth** gives Slam Aftershocks a 10–20% chance to create Jagged Ground. A different support can occupy the freed socket. Removing Tectonic Ground still breaks the reliable link. The chance version assumes a patch actually formed. It remains separate from the reliable event in the index, the result and the timing check. The gloves can work alongside Hrimnor’s Hymn or Tidebreaker. The weapon and gloves must each be present in their own slot. Neither weapon guarantees a patch.
- **Tidebreaker** grants Anchor Drop on a Heavy Stun against a rare or unique enemy. The player supplies the first stun and interval. The projection checks the two-second base cooldown and 1.5-second fall time. It assumes zero stuns by default and gives no damage credit for a delayed impact.

For Blood Mage, the candidate with Sanguimancy checks the paid path beyond the free unlock. A one-point allowance can buy just the first minor passive. The plan reports the Life payment for each manual skill and rejects an unaffordable cast. The calculation assumes full Life before each use. Recovery, Leech and collection of Remnants are separate conditions. For Assassin the planner can combine a bow granting extra elemental damage with Plaguefinger and a projectile trigger for Toxic Domain. The hit still needs a successful Poison roll. An increase to elemental hit damage is a separate consideration from a direct bonus to Poison.

The [action reader](../lib/yap/calculations/mechanics/pairings.ex) describes what each skill can supply and consume. [Pairing checks](../lib/yap/calculations/interactions/pairings.ex) run again with the actual weapons, sockets and restrictions. For example, an Infusion needs the right element and time to collect it. A grenade and the cloud it leaves have different windows. The cloud supplies its own explosion. None of these opportunities implies sustained uptime or a damage estimate.

An infused Flame Wall needs three actions. Let Orb of Storms expire, collect the Infusion and cast Flame Wall, then fire a projectile through it. The check reads the wall’s duration and added Lightning range at the fitted rank. Remove the projectile and the planner drops this interaction. A cast can require more Mana or Life than the player can spend. Costs include the shot when using a crossbow, even if loading the ammunition is free. These checks allow recovery between actions and do not guarantee that the whole sequence fits the available time.

The [index tests](../test/yap/calculations/mechanics_index_test.exs) change the identifiers of the attack and support, remove each provider in turn and block each intermediate event. The [combat checks](../test/yap/calculations/interactions_test.exs) also test wrong weapons, links, short channels, unaffordable payments and expiry. This is a regression test for combining reviewed roles. The solver still needs a way to fit and evaluate each new kind of interaction.

### Main-hand damage for companions

The sixth case starts with **Huntress → Spirit Walker**. Compare the result with [imortilize’s Zoo Companion Huntress](https://mobalytics.gg/poe-2/builds/zoo-companion-huntress-imortilize). The generator receives no guide items, skills or paths. It joins permissions, weapons and effects from the current revision. First it fits the items and skills, then it verifies the actual companion types and Ascendancy branches. The final tree has to make the equipment usable in the active set.

In both encounters on both exports, the planner found **The Mórrigan’s Balance**, **Sylvan’s Effigy**, **Treefingers** and **The Hammer of Faith**. All eight Ascendancy points have a use. A minimum-roll Hammer without quality turns a 104–156 Giant Maul into a 416–624 weapon. At 60% transfer that adds **249.6–374.4 physical damage** to a companion attack with 100% effectiveness. The average is 312. The [range calculation](../lib/yap/calculations/companion_damage.ex) keeps the weapon's local modifiers separate from the player's bonuses. An owned weapon uses only its displayed ranges, including any elemental damage. A missing measurement stays unknown.

The level 90 searches on 1.0.1 kept two ways to get the same 312 average. Treefingers freed points for other goals and the build reached 1,113 Life from known sources. Taking Giant’s Blood on the tree required 324 Strength to wield the Hammer, which brought the build to 1,423 Life. The second version also frees the glove slot. Both versions need a separate Spirit check.

| Change | What to check |
| --- | --- |
| Exclude Treefingers | Giant’s Blood on the tree allows the pairing. The Hammer now needs 324 Strength. With the gloves the main hand needs zero and the gloves still need 16. Both paths halve the Life gained from Strength. |
| Exclude the Hammer | Tidebreaker gives a lower projected average of 111.6. A player can also choose a compatible one-handed weapon and keep the off hand. |
| Exclude the Effigy | Use two different types with Trusted Kinship. With no required off hand a two-handed weapon can use both hands. The Effigy’s conditional Mark bonus disappears. |
| Empty self-found stash | A plain Giant Maul can contribute 62.4–93.6 physical. Unowned uniques stay out of the playable equipment. |
| Change weapon sets | Recheck the hands, prerequisites and displayed ranges on the new set. Shared gloves can grant the permission in both sets. Weapon damage stays on its own set. |

Armour Breaker can lower enemy Armour for physical hits. Sylvan’s Effigy increases damage against targets you Mark by 50–100% depending on its roll. Neither effect enters the flat range. The transfer describes added damage per attack. The separate [combat estimate](explore-combat.md#damage-by-source) uses editable intervals, added damage effectiveness, time in contact and target defences to show a subtotal. Mark time starts at zero. Capturing the beast and reserving enough Spirit for every type are still required.

The combat check repeats the player’s attack. Tame Beast represents a capture. The guide lists base reservations. The combat estimate applies verified efficiency to the active sockets and accepts the captured beast’s displayed final reservation. If verified sources such as an owned sceptre supply more Spirit than the planning allowance, the check starts at that amount. A swap uses the lower amount across the sets. Set your actual total in **Adjust assumptions → Available Spirit**. When choosing between copies of Sylvan’s Effigy, the planner checks Spirit from the rest of the equipment first. If several copies cover the known cost and the setup includes a Mark, the stronger Mark roll takes priority.

Run `mix test test/yap/calculations/companion_damage_test.exs test/yap/explore/companion_arms_test.exs` for the item and attribute checks. The patch check needs the paired permission and a reviewed two-handed weapon. A different working weapon can keep that check connected when a specific item changes.

## How directions compete

Start with the player’s class, Ascendancy, style and constraints. The [skill inventory](../lib/yap/calculations/mechanics/skill_pool.ex) supplies legal starting actions and roles. Join actions that can supply and consume the same event. Try supports, equipment and enablers before fitting a passive tree. For example, an attack can earn Glory for War Banner while a summoned ally benefits from the banner. Both reservations have to fit. The player still needs to earn the Glory and fight within the banner’s area.

A required skill can need another action. [Partner selection](../lib/yap/explore/character_plan/partnerships.ex) adds missing steps from the installed export and checks the resulting sockets on each active set. For example, asking for Skeletal Cleric and Raging Spirits can add both a reviving Skeleton for the Cleric and a Fire Spell for the Spirits. A required utility like Blink stays in the build while the search looks for damage skills. The player can also choose a weapon for the Knight’s Squire independently.

When several steps are missing, the planner first tries to open with a skill that supplies one of them. Add **Toxic Domain** to that Cleric and Spirits example. With **Area attacks**, a projectile attack can trigger Toxic Pustule and serve as the opener. With **Melee**, the search may need a separate opener that shares a weapon with the projectile attack. Each weapon swap gets its own check for missing steps. Removing an optional link like Pin must preserve the providers for all three required skills.

Try **Hybrid** with a bow, Toxic Domain, Skeletal Cleric and Despair. If the player also requires Elemental Storm or Align Fate, a bow attack and a Skeleton leave one role unfilled. The planner can add a separate damaging spell and checks the actual links on its weapon set. Despair cannot supply the hit for Elemental Storm.

A Knight fighting alongside companions can use a player Strike for Honourbound and Oathsworn. The Squire’s own attack cannot satisfy this requirement. With a Rhoa and a spear, compare a mounted throw with a melee Strike that requires dismounting. A bow or a required piece of equipment changes which player actions are available. An explicitly chosen attack stays in the build. The planner can spend the remaining points on a different branch without crediting a missing Strike.

The [encounter checks](../test/yap/calculations/interactions_test.exs) distinguish a target from a trigger. Snap can use a Frostbolt. Sacrifice can provide a living reviving Skeleton for Detonate Dead on a boss with no adds. A Shield Wall segment must shatter and hit to trigger Shield Wave. Resonating Shield cannot be empowered by Warcries. A linked restriction that prevents a minion from dealing damage disqualifies it as an attacking beneficiary of War Banner. Variable reservation costs still need a check against the intended minion count.

An attack that first needs a corpse, a Cullable target or an incoming hit cannot supply opening Glory unassisted. The player must also be able to pay for the first release. At rank 20, Supercharged Slam costs 3,203 Mana per minute and requires a one-second channel. With no modifiers or recovery, 53 Mana falls short and 54 is sufficient. Paying Life instead still requires surviving the payment. Spending Life cannot fuel Incinerate on a tree with no Mana.

The [search](../lib/yap/explore/character_plan/search.ex) checks different lead skills first. The first pass tries for four directions and two further versions. In the background, up to three workers keep checking combinations for up to three minutes of the five-minute search. They publish verified results along the way. A slow fit can reduce the time left for refinement. The count shows how many proposals the search checked. A proposal may try several hand layouts or fail a prerequisite before generating a tree.

[Ranking](../lib/yap/explore/character_plan/candidates.ex) considers the requested skills and equipment, verified interactions, useful Ascendancy branches and dependence on drops. Open searches retain up to four directions with up to four versions each. When a chosen focus needs extra skills, the same time budget applies and each requested sequence can keep up to four versions. Use **Compare versions** to inspect changes to skills, supports, items, tree priorities, passive allocations and Ascendancy choices. The remaining search time goes to improving each tree against its own priorities. Scores for unrelated skills cannot predict which deals more damage. A shortlist can leave combinations unchecked.

[Ascendancy selection](../lib/yap/calculations/ascendancy/selection.ex) compares connected purchases through the full allowance, normally eight points. The player’s chosen limit is independent of ordinary passive points. A free entrance, a choice with no immediate payoff or a first step with no useful stat can lead to a valuable branch. Required options stay fixed. For a character, the planner prioritises active interactions. In **Complete tree**, the requested goals take priority. It tests a separate path for a passive point grant because the extra ordinary point can outweigh a direct bonus. A saved option or a triggered benefit must still work with the fitted weapon, equipment and skills on that set. Unconfirmed triggers are explained separately.

The [allowance tests](../test/yap/calculations/ascendancy_test.exs) cover every limit from zero to eight on all 27 Ascendancies in both exports. They also check that the fired crossbow shot determines whether a projectile modifier applies. Explosive Shot qualifies for both projectile count and projectile hit bonuses. Hailstorm Rounds qualifies for count alone. Siege Cascade has a fixed count and does not qualify for either bonus.

Deadeye gains Tailwind on skill use. Placing a trap or totem can trigger it before a hit. A reservation alone cannot keep granting stacks. Stormweaver’s Constant Gale supplies Arcane Surge even without a damaging spell. A character using Blood Magic can still benefit from cast speed but has no Mana pool to regenerate.

A Lich and an Abyssal Lich share Incessant Cacophony. A direct curse can last until removed, even on a lone boss. The area created by a ground support has its own duration. Against a lone boss the planner gives no credit for the explosions on the way to this passive. Against packs, the ordinary and alternate branches check their own damage types.

A restriction can change which branches are useful. With Embrace the Night, a grant such as Summon Infernal Hound remains available if the export shows no base Spirit cost at any rank. Check reservation from added supports separately. With Avatar of Fire, the planner can take Rupture the Flesh to reach Curse Area without assigning a value to the explosion. A pin that rules out the entire branch is different. Chaos Inoculation leaves one Life and the only Blood Mage entrance makes skills cost Life. The planner explains that conflict and respects the pin.

When priorities are comparable, different ways to use the same skills take precedence over minor equipment changes. In solo self-found mode, the planner looks for playable options first and separates plans that need a drop. Selecting a result while the search runs keeps it available even if it leaves the shortlist. A refined tree with the same build ID replaces the preview. The [completed search](../lib/yap/explore/character_plan/job.ex) preserves its final choices for saving.

### Skill and support checks

Run `mix test test/yap/explore/character_composition_test.exs` for the targeted checks. The Monk case uses a fresh melee Acolyte of Chayula on each export. It tests packs and a lone boss, with no chosen skill or passive. It checks which notables have an active use, verifies the granted steps and reopens every leading direction. The four featured builds, Titan and Spirit Walker remain the independent checks above.

[Composition](../lib/yap/explore/character_plan/composition.ex) keeps the required actions and can add a compatible Ascendancy grant, a curse, a defensive reservation and a complementary buff. The grant must have a usable action on the right set. For example, an attack can supply Decay for Dreamer’s Wrath even when the attack has its own sequence. A Mirage needs a compatible payload. The planner tries a smaller set of optional skills if an addition breaks a requirement. Requested skills and mandatory links stay fixed.

[Utility selection](../lib/yap/explore/character_plan/utility.ex) budgets up to 30 base Spirit before level 26 and 60 from then on for a setup with added reservations. These are planning allowances. An unknown reservation leaves no room for an automatic buff. The character still needs to unlock the skills and cover the actual costs. When the planner knows the weapon rolls, it checks damage after conversion on the chosen set. Plaguefinger can justify targeting elemental rolls on a future dagger. A purely physical dagger still needs a source of elemental damage before Elemental Armament can help.

With Spirit on Auto, a required setup can exceed the allowance. For a blocked attack, rotation, follow-up, Glory or projectile sequence on one weapon set, the planner tests whether covering the shortfall would allow the actions. It leaves the original shortfall and stopped replay visible. An explicit limit stays fixed. The reservation check counts at least one living Skeleton per usable summon, including Frost Mages, Storm Mages and Clerics. Additional caster counts and damage still need checking. Umbral Well turns Skeletons into buffs, so they cannot supply a living ally, revival or sacrifice.

On 1.0.1, a five-minute melee Monk run compared 383 proposals and retained 16 versions. Each used all eight Ascendancy points and linked five supports to its main attack. All 16 used Herald of the Dreamer, Archon of Chayula, Waking Dream and Lucid Dreaming. They each had four to six socketed skills. The link choices and equipment survived saving and reopening. The combat check still needs the actual attack rate, contact count and Decay assumptions to compare burst damage.

For a separate progression check we reopened 66 guides, including all 198 interim stages. We tried the five reference cases with the play styles above, a ranged Deadeye, and the melee Monk at each support allowance from one to five. Each stage kept its exact skill rows and stayed within its socket and tier limits.

We also checked 216 checkpoints from 72 generated plans on 1.0.1. The twelve class and style combinations included the Ritualist with Ritual unlocked and the three-companion Spirit Walker. Every checkpoint had a usable lead with one support at level 12, two at 36 and three at 68. The Ritualist could attack before unlocking the swarm. Waiting for the third companion left the other skills linked.

For the 1.0.0c boss check, we paired levels 20, 36, 62, 80 and 100 with one through five supports and zero, two, four, six and eight Ascendancy points. Across the five reference cases, Spirit Walker, Acolyte of Chayula and Oracle, all 240 reopened plans respected both limits. These are final targets in Trade, so the player may still need to obtain the higher tiers. The earlier checkpoints have their own tier restrictions.

The 1.0.1 first pass also covered all 216 combinations of 27 Ascendancies and eight play styles against packs. Each draft used level 90, 24 campaign points, eight Ascendancy points, five supports per skill, trade and an empty stash. We kept the default unlocks and left other choices blank. We saved and reopened 1,250 plans and requested both encounter checks for each active weapon set, including nine swaps.

- All 1,250 plans spent eight points and used five supports on their first skill. Of these, 1,249 had at least two skill rows. The remaining plan used a single channelled Volcano. All 20,337 selected support links across 5,111 skill rows had recommendation evidence for this export.
- 1,097 plans had at least two confirmed notables, 94 had one and 59 had none. The six combinations listed below still lacked a confirmed notable in every plan.
- These checks cover saved choices and support compatibility. They cannot establish damage, resource sustain or how a conditional effect performs in game.

### Ascendancy checks

The following Ascendancy and five-minute search measurements predate automatic skill composition.

We tried all 27 Ascendancies in all eight play styles without required skills, gear or pins. Each run covered 216 combinations. We saved and reopened every first-pass plan, compared skills, gear and both trees, then checked packs and a lone boss on each weapon set.

| Tree | Starting encounter | Plans reopened | Spent 8/8 | Confirmed at least one notable | Plans with unique targets | Separate weapon trees |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 1.0.0c | Lone boss | 1,250 | 1,250 | 1,181 | 162 | 11 |
| 1.0.1 | Lone boss | 1,250 | 1,250 | 1,181 | 162 | 11 |
| 1.0.1 | Packs | 1,250 | 1,250 | 1,182 | 133 | 9 |

In all three runs, six combinations lacked a confirmed notable effect in every plan. These were traps on Assassin, Amazon, Spirit Walker, Witchhunter and Invoker, and totems on Infiltrator. A character can place a trap without delivering the hit that follows. The check keeps those triggers separate. The planner flags unconfirmed effects even when it spends 8/8.

For **Complete tree**, the check used a fresh level 20 character, zero campaign points and allowances of one through eight. On each export it tried four sets of weights on every Ascendancy.

- Attack damage 8 and maximum life 5
- Faster poison 9, spell damage 8 and elemental damage 5
- Attack speed 4 and Evasion 4
- Projectile damage 8, poison magnitude 8 and Armour 5

On each export all 864 searches spent the selected allowance. For each offered bonus or notable, the check pinned the choice on the original draft and regenerated. All 544 choices per export survived the new search. The [Duelist regression](../test/yap/calculations/completion_test.exs) covers a bonus behind Formative Years. Pin the prerequisite variant or save it on the source tree to make that bonus available.

A separate check started with a blank tree, no equipment or skills, and a Life priority. It tried 12 keystones individually and in every pair on both exports. The set included Unwavering Stance, Embrace the Night, Avatar of Fire, Iron Reflexes, Vaal Pact, Necromantic Talisman, Resolute Technique, Mind Over Matter, Blood Magic, Chaos Inoculation, Eldritch Battery and Withering Disintegration.

All 4,212 allocations passed the tree rules. Of those, 4,188 spent eight points. Each of the remaining 24 pinned Chaos Inoculation on Blood Mage, either alone or alongside another pin.

### Five-minute searches on 1.0.1

YAP uses [Rustler](../native/yap_graph/src/lib.rs) to rank optional paths and check ordinary purchase connectivity. The server shares an immutable graph for each tree revision. Each search worker can reuse its last eligibility mask and scores. Elixir still prices bonuses, selects clusters, makes purchases and validates the build. It also handles gated connectivity, extra starts and Entwined Realities. The [solver benchmark](../bench/explore_rustler/README.md) compares ordered results with the Elixir walks before measuring how much additional work fits in the same time.

For a separate check of the player-facing search, run **Plan a character** with the styles below, packs, level 90, 24 campaign points, eight Ascendancy points, trade and an empty stash. Leave skills, weapons, item rules, pins and weights blank. Confirm the Ritual unlock only for Ritualist. Let the search finish before inspecting the versions.

These are observations from one run with four schedulers. The time limit makes the number of comparisons sensitive to machine load. The tests above check the interactions independently of these counts.

| Ascendancy | Style | Combinations checked | Versions reopened | Spent 8 points | Weapon swaps |
| --- | --- | ---: | ---: | ---: | ---: |
| Titan | Area attacks | 666 of 1,978 | 16 | 16 | 0 |
| Blood Mage | Spellcasting | 231 of 231 | 16 | 16 | 2 |
| Assassin | Ranged attacks | 650 of 810 | 16 | 16 | 0 |
| Ritualist | Area attacks | 554 of 1,907 | 13 | 13 | 0 |
| Knight | Minions and companions | 582 of 6,458 | 14 | 14 | 0 |

All 75 versions retained their passives, weapon sets, skills, gear targets, names and notes after saving. Of these, 38 used at least one unique target. No targets appeared in the empty stash. The Knight spent all eight points even when the player used a spell. In four versions with Ember Fusillade, Glorious Entrance remained conditional. The character had no player attack to supplement passive Glory gain. The 30-second check showed 70 of the 100 Glory needed for Liberator’s Chariot.

Blood Mage found Orb of Storms followed by Ember Fusillade, and Frost Bomb followed by Ice Nova with Heatshiver. Assassin found Whirling Blades with Eclipse, and Toxic Domain followed by Armour Piercing Rounds. Each preview was checked for packs and a lone boss on every available set.

An earlier Assassin search kept a Flash Grenade and Explosive Shot swap. It fell outside the final four directions in this run. Requiring these two skills on either export returned both a single-set version and a split with 102 shared points and 11 points on each alternate branch. The swap had an 850 ms window before allowing for the switch, aiming and travel. Check that timing in game.

A second Titan check required **Toxic Domain** alone. The search compared all 574 combinations it proposed, fitted 526 and kept four versions each for Cluster Grenade, Detonating Arrow, Electrocuting Arrow and Explosive Grenade. Each attack had one version with no unique requirement and three with an item target. Both grenade families included a Plaguefinger variant. All 16 versions reopened with 113 ordinary points and eight Ascendancy points. They reached Hulking Form through Colossal Capacity and also took Mysterious Lineage and Crushing Impacts.

This setup still needs a projectile hit while the player stands in Toxic Bloom. A unique version is a way to use that item. The comparison does not establish that it deals more damage. The search limit applies to the options YAP can assemble from its current rules.

### Background checks for whole builds on 1.0.1

Use the normal five-minute limit with four schedulers and an empty stash. Start at level 90 with 24 campaign points and eight Ascendancy points. Use trade, packs, 1,000 Mana, 20 Mana/s, 240 Spirit, a 50-Spirit beast and 1,800 enemy armour. Choose summons for the first two characters and melee with a Poison preference for the last. Leave the weapon, skills, sockets, passives, items and weights to the search.

| Ascendancy | Initial combinations checked | Versions reopened | Comparable versions | Versions improved by changing the setup |
| --- | ---: | ---: | ---: | ---: |
| Spirit Walker | 1,718 of 3,243 | 13 | 5 | 4 |
| Knight | 1,926 of 6,506 | 14 | 1 | 1 |
| Assassin | 463 of 463 | 16 | 6 | 6 |

These figures describe one run. The server returned the first preview within a second for each character. It used the remaining time to test more combinations and improve the finalists. All 43 versions spent eight Ascendancy points and filled the lead skill’s five sockets. Reopening kept the passives, weapon sets, skills, gear targets and notes intact. The planned items stayed out of the stash.

A comparable version needs consistent evidence against packs and a lone boss under both ordinary and harder conditions. Damage can still be partial.

For Spirit Walker, YAP found the three-companion setup with The Hammer of Faith. It counted transferred damage while leaving the companions’ unknown base hits out. The Treefingers and Giant’s Blood versions use different reservation bonuses. Confirm the beast’s final cost on each tree before comparing the two.

The Knight used The Hallowed Monarch. Of 143 proposals for this setup, 102 reached a comparable replay. The winning changes raised the Squire’s measured Fire contribution from 2,794 to 3,170 over 30 seconds. The player paid for 32 attacks, up from 23. When the Squire stayed out of link range, the Fire bonus disappeared and its own base damage remained unknown.

The Assassin found Lethal Venom, ordinary stacking and Plaguefinger independently. Six versions improved when the planner changed the setup. The Necrotic Poison comparison includes the hit and ordinary poison only. It cannot say which poison type does the most damage overall.

### Two weapons, two jobs

The [swap tests](../test/yap/explore/character_candidates_test.exs) require each action to work with just its active weapons and passives. Each branch has to serve its own priorities better than the opposite branch. Both sets share the main tree and the larger branch counts against the remaining allowance. Refinement reserves those points and rejects a gain on one set that would make the other worse.

For a reproducible example on 1.0.1 choose **Mercenary → Tactician**, ranged attacks, Gas Arrow and Explosive Shot. Leave the weapon choice open. One level 90 preview used 94 shared points and 19 points for each weapon set. The bow set gained 111% skill effect duration from its branch. The crossbow set gained 120% projectile damage from its own branch. Only Set I affects the cloud window. Set II’s hit can detonate the cloud, but its projectile bonus earns no credit for the cloud explosion.

This is conditional. The export does not establish that the cloud will survive switching weapons. The displayed time is an upper bound for the handoff with the listed base delays. Switching, aiming, reloading and projectile travel can consume the window. An active reservation or a secondary trigger such as Toxic Pustule cannot be assumed to remain available on a different set. Check the sequence in game before relying on it.

Gas Grenade and Explosive Shot can use the same weapon type. Detonating a live grenade and detonating a formed cloud are separate proposals. Planned Fuse removes automatic detonation and its timer, so it cannot justify a timed swap. For [Elemental Infusions](https://poe2db.tw/Elemental_Infusions), the planner starts with 20 seconds after pickup and uses the smaller duration bonus across the two sets. The time before pickup and the time available to consume the Infusion are separate.

An extra skill must fit its weapon and its supporting actions. For example, with Orb of Storms on Set I and Ember Fusillade on Set II, reserve Raging Spirits alongside the Fire Spell on Set II. A reservation that the export requires on both sets stays on both. When the campaign allowance is zero, a split must earn its points from a verified Ascendancy conversion. The planner will leave the sets together if it cannot justify both branches.

## What each effect can do

[Knowledge](../lib/yap/calculations/mechanics/knowledge.ex) keeps the tree, gem scaling and gear revisions together. A [fact](../lib/yap/calculations/mechanics/facts.ex) describes one effect of one provider. Its owner is the recipient. The active source, trigger, required or consumed events, outputs, blockers, conditions, amounts, damage types, costs and timing stay separate. Missing fields are unknown. A grant on an Ascendancy, a socket and an item can have similar names and different rules.

The planner loads the relevant providers for the selected class and branch. The [full inventory](../lib/yap/calculations/mechanics/catalogue.ex) also checks the remaining sockets, class overrides, internal grants, dagger bases and unique items offline. Only checked interactions enter the event search. An internal grant needs the exact provider, a travel choice needs an allocation and an item roll needs a measured value.

[Socket effects](../lib/yap/calculations/mechanics/socket_effects.ex) keep restrictions, triggers, timing, area and other observations on their own skill parts. [Item effects](../lib/yap/calculations/mechanics/item_effects.ex) distinguish possible rolls from measured values and check the exact item, granted part and trigger. Earthbound can trigger its own Spark from killing a Shocked enemy. A player casting Spark does not inherit that trigger. Ambiguous grants stay in the review queue. These observations cannot earn a score on their own.

An implicit skill on a unique can be identified automatically when its matched base grants a single skill, the item has exactly one matching implicit line and its private skill parts cover the stated ranks. This connects 23 additional items to skills on 1.0.1. For example, The Sands of Time inherits Transience. Its separate Suspend in Time grant still needs evidence. An item can replace its base skill, so the base alone cannot establish the link. If a patch changes a provider, its grants need rechecking even on a wand or sceptre with no attack time. A different, unchanged provider can still supply the same skill.

Each effect lists its [supported uses](../lib/yap/calculations/mechanics/uses.ex). A source has a use when at least one of its effects has that use. The columns overlap.

| Use | Question answered | Example |
| --- | --- | --- |
| Recognize | Can we identify a specific effect and its scope? | Lunar Assault converts part of the primary Physical hit to Cold. This says nothing about a secondary hit. |
| Calculate | Can a calculation use a verified quantity or restriction? | The burst check can charge Archmage’s extra Mana at the equipped rank. Its Lightning damage still needs a damage model. |
| Recommend | Can a planner or skill suggestion choose this effect, or can it affect a route through weights, equipment requirements or a calculated goal? | The Necrotic Poison direction can require Lethal Venom. Pricing one bonus alone would not justify spending Ascendancy points on it. |
| Combat | Can an encounter check test a consequence under explicit assumptions? | The Ritualist can count possible self-hits during contact. A qualifying explosion is still conditional. |

[Values](../lib/yap/calculations/mechanics/values.ex) resolves one named part and rank. [Parameters](../lib/yap/calculations/mechanics/parameters.ex) checks common quantities for discovery and encounters. [Support](../lib/yap/calculations/mechanics/support.ex) checks linked modifiers separately from the active skill. [Conversion](../lib/yap/calculations/mechanics/conversion.ex) keeps inherent hit conversions distinct from global ones. [Modifiers](../lib/yap/calculations/mechanics/modifiers.ex) describes the scope of character bonuses and [CombatStats](../lib/yap/calculations/mechanics/combat_stats.ex) identifies passives used in specific encounters.

[Starters](../lib/yap/calculations/mechanics/starters.ex) and the [support selector](../lib/yap/calculations/mechanics/support_sets.ex) run the same checks for the catalogue and new characters. The inventory exercises one through five sockets, support tiers, critical hits, summons, charge sources and spenders, and several damage restrictions. The trials sample combinations. A name on an export’s list of suggested gems earns no automatic recommendation.

For each host, the server reserves the links that make a required interaction work. It checks [candidate effects](../lib/yap/calculations/mechanics/support_pool.ex) against the active skill, encounter, equipment and restrictions. It tries groups from up to twelve candidates, preferring a fuller group and accounting for compounded costs. It validates the result against the whole skill bar. A new allowance starts a fresh comparison. A three-support group with Uhtred’s Augury must change when a fourth link displaces its exact-count bonus. Secondary skills can leave sockets open.

These priorities cannot establish sustained damage or resource recovery. The catalogue counts a selectable socket under Recognize and Recommend. Calculate and Combat each require separate evidence.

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

Run `mix yap.mechanics.coverage --recommendations --json` for the decision on each skill, support, unique, ordinary passive, Ascendancy node and class override. The `recommendations` array lists the source, verified roles and any reason for withholding it. A role means the server can propose the source in some context. It still checks the player's constraints, prerequisites, equipment and actual interaction before offering a result. A unique with an unresolved base or unbound grant stays in the inventory until the mapping is verified. For the [equipment roles](../lib/yap/calculations/mechanics/equipment_roles.ex), the server checks every modifier and the base. A positive unmeasured roll never buys requirements.

The background refresh and `mix yap.trees.sync` review the installed game data independently of artwork downloads. The background refresh checks the initial inventory and changed revisions. An incomplete release stays pending until the tree, gem, private scaling and gear data are available. The server keeps the last complete revision for a same-patch comparison while it waits for missing public or private rows, the unique item supplement, or matching gem and gear data. A failed review is retried and other releases can still be checked.

```sh
mix yap.mechanics.coverage
mix yap.mechanics.coverage --version 1.0.0c
mix yap.mechanics.coverage --json --details
mix yap.mechanics.coverage --gaps
mix yap.mechanics.coverage --queue
mix yap.mechanics.coverage --item-stats --version 1.0.1
mix yap.mechanics.coverage --json --details --queue --recommendations
```

### What runs automatically

1. [Validation](../lib/yap/calculations/mechanics/validation.ex) checks the exact tree, gems, scaling, equipment and supplement. The server checks compatible 1.x exports against the bundled 1.0.1 reference, using 1.0.0c for its own patch family. The reference stays fixed even if the same unreviewed change appears in several releases. A new major version or a change to class base attributes or point limits requires a separate review.
2. The readers run again on the incoming records. Unchanged evidence can keep its existing uses. [Numeric changes](../lib/yap/calculations/mechanics/fingerprint.ex) can qualify for recalculation only in narrow cases, such as a single signed passive amount that agrees with its wording or a positive rank cost in the same pool. Changes to a condition, trigger, recipient, unit, rank set or link need review. Additions and affected dependencies are held. Removed providers are listed separately.
3. [Thirteen interaction checks](../lib/yap/calculations/mechanics/checkpoints.ex) look for the surviving prerequisites against packs and a lone boss. Each copied outcome needs both a surviving skill path and a surviving item path. The sword checks cover the two Glory pools with the optional Ascendancy disc, plus separate Frenzy consumers. These checks test graph connectivity. The separate character benchmark also fits gear and sockets, spends points, checks combat and reopens the saved results. It runs in the test suite, outside the sync job.
4. The server keeps a [decision for each set of revisions](../lib/yap/calculations/mechanics/release.ex) and rules version. A partial release can use unaffected rules. Held data remains visible in raw exports for editing and inspection. On a cold start an older complete set of revisions can be checked again on demand.
5. When gems and gear arrive separately, a fresh draft uses the latest complete compatible pair. Existing builds keep their selected revisions. When a build combines two reviewed revisions within one patch, YAP rechecks grants against its actual sockets and keeps restrictions from the equipment review. Excluded measurements remain in the stash. A staggered gear refresh can still use unchanged equipment with the bundled tree. A socketless comparison across revisions requires identical private grant rows.
6. Point costs, extra points, radius connections, weapon set access and both sides of branch unlocks are checked against the reference. A changed rule can invalidate a route even if the socket has no visible stat. Recheck the affected path before accepting a new rule.

Run `mix test test/yap/calculations/mechanics_validation_test.exs` to exercise synthetic same-patch replacements, future patches, incomplete releases, missing sources and automatic rechecks. Inspect `validation.held`, `validation.removed`, `drift` and `checks` in the JSON report. Reproduce the affected interaction before widening a rule. The release decision uses the fixed reference. The following change report answers a separate question about what changed since the preceding export.

The standalone report compares the requested tree and its latest compatible catalogues with the preceding complete installed tree. If a previous catalogue is damaged or incomplete, the comparison falls back to the nearest earlier readable, complete export. JSON includes revisions and changed source identities. Use `--json --details` to see each effect’s owner, conditions, inputs, outputs, blockers, conversion endpoints and capabilities. The comparison tracks changes to point conversions, third weapon set access, allocation radius and branch unlocks. A replacement grant counts as a lost effect even when the new skill has the same uses. A regression lists lost capabilities on the whole source under `lost` and on individual effects under `lost_effects`. For example, a socket that loses its recharge bonus can still have a combat check for Armour. Raw scaling, account information and builds stay out of the report.

Use `--gaps` to see the 20 most common repeated stat IDs on unmapped nodes and primary supports. Each group counts distinct sources in one category. Add `--json` for the whole list and example keys. These IDs help prioritize the next review. A repeated ID still needs a verified meaning before use.

Use `--queue` to include partially covered sources. The JSON lists outstanding inputs under `queue`. Under `families` it groups repeated stat IDs by source kind and unresolved item lines by equipment class and wording. Roll amounts can differ. The report counts distinct sources in each group and shows how many can already influence planning. On 1.0.1 there are 158 repeated patterns for unique item modifiers. A repeated pattern is a candidate for a reader. Its effects still need verification.

Use `--recommendations` to see roles or a first blocking reason for each skill, support, unique, passive, Ascendancy node and class override. A role can coexist with unresolved inputs. For example, the planner can use the Physical Damage bonus on Vastiri Storm (40904) but the two modifiers to Sand Disk area and travel remain unpriced. Inspect `inputs.<kind>.recommended_pending` to find how many sources of each kind are in that position.

The [inventory](../lib/yap/calculations/mechanics/inventory.ex) counts a stat once per set across ranks, plus skill parts, passive inputs, item lines and dagger implicits. Missing or held sources keep a review entry even when their data is absent. A traced input means a reader could identify that input. It says nothing about whether a particular build benefits from it.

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

A moved unique retains its identity through its game and visual identifiers. Missing expected sources appear in the review list separately from installed totals. Count the groups separately. Internal grants include effects that cannot be socketed. Class overrides replace existing sockets. The inventory includes dagger bases because their implicit modifiers can change when Eclipse activates. The patch review also compares the requirements, tags, properties and implicit modifiers of weapon bases before allowing damage projections. A change holds the affected uniques and puts the base in the review queue once, under its dagger record or as a separate weapon. A change to Giant’s Blood suspends the glove permission too. The totals are an inventory of sources and cannot be added up into a percentage of game mechanics simulated.

## Coverage on 1.0.1

The comparison with 1.0.0c found 33 added sources, 149 changes and one removal. The readers reported no drift on the bundled data. Four sources lost an effect. Potent Incantation (19125) traded a Cast Speed penalty for conditional Mana Cost Efficiency. Two trap nodes (33964 and 64295) changed from Cooldown Recovery to reduced detonation time. Concussive Trap replaced a fire effect. These losses appear even when the source still has other uses.

| Source | Recognize | Calculate | Recommend | Combat | Unmapped | Missing | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Active and Spirit skills | 284 | 52 | 197 | 167 | 7 | 0 | 291 |
| Support gems | 297 | 94 | 118 | 96 | 281 | 0 | 578 |
| Ascendancy nodes | 409 | 221 | 333 | 67 | 72 | 0 | 481 |
| Passive nodes | 3,262 | 2,369 | 2,117 | 443 | 1,175 | 0 | 4,437 |
| Class overrides | 185 | 178 | 182 | 2 | 51 | 0 | 236 |
| Unique items | 352 | 51 | 39 | 14 | 109 | 57 | 518 |
| Dagger bases | 2 | 2 | 0 | 2 | 24 | 0 | 26 |
| Internal grants | 98 | 16 | 0 | 16 | 527 | 0 | 625 |
| **All sources** | **4,889** | **2,983** | **2,986** | **807** | **2,246** | **57** | **7,192** |

The input review traces 9,581 of 26,305 inputs. Of 1,646 partially covered sources, 772 can influence a recommendation. These include 264 ordinary passives, 36 Ascendancy nodes and 35 unique items. Some outstanding inputs affect display only. Others can change the outcome of a fight.

Of the 197 skills with at least one recommendation role, 159 can lead a build independently. The first obstacle for 294 uniques is an unverified modifier. Another 107 have unbound grants, 19 have ambiguous grants and two lack a planning rule. Another 57 have unresolved bases.

The [general equipment reader](../lib/yap/calculations/mechanics/equipment_roles.ex) accounts for 24 of the 39 uniques with recommendation roles. Three use the shared modifiers described below. The other 21 use exact combinations of lines after removing familiar bonuses and checking for implicit modifiers. Of the 422 excluded items with known bases, 195 have bases with implicits. None of those 422 contain one of the 21 complete patterns, even when allowing other lines and other item classes. The planner needs to learn what the other effects do and when to look for them.

The distinction also matters on the tree. Among sources flagged for a missing planning rule, 192 of 933 ordinary passives and seven of 42 Ascendancy nodes already have a use in combat calculations. The planner can measure an effect on an allocated path and still lack a way to seek it out.

At level 90 on 1.0.1, 64 uniques passed the basic [slot and requirement checks](../lib/yap/explore/character_plan/loadout.ex) for a requested item. The 39 with recommendation roles are a subset of those 64. The actual character still needs to meet the requirements, equip compatible weapons and use the proposed effect. Thirteen of the 39 have a rule that can participate in a combat check. Nightscale has a combat check for Siren’s Scales with Queen’s Procession but no recommendation role.

The previous selector counted 163 supports as recommendable on this same export. The current count of 118 reflects stricter effect checks and the groups that won the catalogue trials. It counts distinct gems across the export. A single skill can use more supports even when this count falls. The manual Skills editor still accepts legal links outside the automatic suggestions.

[Extraction](../lib/yap/calculations/mechanics/extraction.ex) separates the bonuses on each socket. [Recurring](../lib/yap/calculations/mechanics/recurring.ex) checks the signed amount against the displayed line as well as the structured stat ID. These observations carry no automatic score.

The 57 missing unique items have no verified base match in this export. The importer found multiple possible matches for 39 and no match for 18. The planner leaves them unresolved.

Each row counts a source once, even if it supplies several effects. For example, an indexed support may still have an unmodeled modifier. A source outside the index may still have a working tooltip or a numerical contribution in another calculation.

### Which unique effects can we investigate together?

Run `mix yap.mechanics.coverage --item-stats --version 1.0.1` for the summary. Add `--json` for matching modifier IDs, signed roll bounds, line positions and shared stat IDs. This optional server-side audit downloads [RePoE](https://repoe-fork.github.io/poe2/)'s `data/mods.json` for the selected export and its comparison export, if available. Each request uses the revision pinned by its installed gear catalogue and verifies the file identity. The normal coverage report and patch checks stay offline.

The [audit](../lib/yap/calculations/mechanics/item_stats.ex) starts with matched uniques that have no recommendation role. It compares unresolved modifier lines with complete descriptions, preserving roll ranges, signs, conditions and consecutive lines. An implicit modifier must belong to the actual base. For example, Windripper’s base lists the two lines of its built-in modifier in the opposite order. The audit leaves both unresolved even though a ring modifier has identical wording on one line.

| Export | Lines checked | One modifier ID | Several IDs with identical stats and ranges | Conflicting matches | No match |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1.0.0c | 1,711 | 1,134 | 429 | 40 | 108 |
| 1.0.1 | 1,712 | 1,135 | 429 | 40 | 108 |

On 1.0.1, 418 of the 422 excluded uniques with known bases have at least one line with a single candidate stat group. On 304 items, every outstanding modifier line has such a candidate. Of those, 92 still have unresolved skill grants. That leaves 212 items to investigate first. A multi-line modifier contributes one entry per unresolved line. Each entry keeps the whole span. Grants and missing bases have separate reviews. An exact match does not establish that the game assigned this modifier to the item.

The `item_stats.shared` list counts each source once per shared identifier. Of the 418 uniques with at least one candidate, 262 share 211 identifiers with ordinary passives, Ascendancy nodes, skills or supports. For example, `maximum_life_+%` appears on six candidate items, twelve passives and eight Ascendancy nodes. The same check found 209 identifiers on 260 uniques in 1.0.0c. Check the recipient, units, stacking, activation conditions and penalties before reusing a rule. The audit never adds an effect, changes a score or approves a recommendation.

The two useful ways to order this work overlap.

- **Reach across items.** For the 212 items, `item_stats.recurring` lists the 66 of 529 candidate stat IDs that occur on more than one item. They reach 180 items on both exports. Only 16 have recurring IDs for **every** outstanding modifier, listed in `item_stats.recurring_review`. The other 196 need at least one ID unique to that item in this group. For example, 17 items have a local Armour and Evasion increase, 17 a local Energy Shield increase and 13 a local attack speed modifier. Eleven raise attack speed. Brynhand’s Mark and Hoghunt reduce it. A weapon's displayed damage or speed may already include local modifiers. Check for double counting before using this evidence in a fight.
- **Reuse across sources.** In the wider set of 418 items on 1.0.1, 97 share 50 IDs with [character totals](../lib/yap/calculations/mechanics/modifiers.ex). Another 17 IDs have [encounter rules](../lib/yap/calculations/mechanics/combat_stats.ex) only. Together these cover 67 IDs on 121 items, up from 66 IDs on 120 items in 1.0.0c. Whisper of the Brotherhood is the only remaining item with mappings for every outstanding modifier and no unresolved grant. Its key appears in `item_stats.passive_review` on both exports. This checks outstanding lines only. Other effects already recognized on the same item may still need a calculation.

The audit lists keys for character totals under `shared[].passive_keys`. The `combat_mapping` field identifies the recipient, operation and condition of an encounter rule. Some IDs have both. These describe the passive stat in isolation. The source can impose further requirements such as the active weapon set.

### Which modifier matches changed between patches?

The optional `item_stats.comparison` pairs items by game and visual identity. A reused inventory number cannot match a different variant. Duplicate identities and items only present in one review count as unpaired. The JSON shows both versions of changed lines and whether the source itself changed.

Across 420 paired items, 13 source fingerprints changed and four items had different line matches. Two appeared in both groups. Of the 212 with complete candidate matches and no grant gaps, 208 had the same fingerprint and line matches on both exports. These are potential savings in manual review. Their dependencies and interactions still need checking on every patch.

- Alpha’s Howl still reads “Packleader”. In the matching modifier, `can_have_unlimited_pack_companions` gave way to a display placeholder. Relying on visible wording alone would miss this change. Check the grant and the actual companion limit separately.
- Hateforge had an additional possible modifier ID with the same stats. An extra match alone establishes no change in gameplay.
- Cradle of Blood gained a second line about frequency of use. Winter’s Bite added a per-enemy restriction. Their underlying stat IDs stayed the same.

Among the uniques already eligible for recommendations on both exports, Gloomform and The Flame of Hope also changed fingerprints. The items and bases stayed the same. Their granted skills changed. Shadow Illusion had a different list of secondary stats and Blazing Vortex had a new description. Recheck the relevant action before deciding whether a change affects the calculation.

### Shared modifiers in practice

The [importer](../lib/yap/gear/importer.ex) now retains [modifier groups](../lib/yap/gear/modifier_groups.ex) from the exact RePoE revision alongside each new server-side gear snapshot. The three older, immutable RePoE revisions use a small extract verified against their original source files. A format change alone leaves the existing gear and stash pins intact. Unknown revisions cannot borrow those extracts.

[ItemModifiers](../lib/yap/calculations/mechanics/item_modifiers.ex) verifies the item variant, base, requirements, whole set of lines, modifier IDs, signed bounds and hidden stats. The same [stat operations](../lib/yap/calculations/mechanics/modifiers.ex) describe contributions from items and the tree. Tagged wording and grants matter, even when two descriptions look alike. If a checked group changes, the planner withholds the affected rule and preserves the player's measurements. A matched line by itself earns no recommendation.

The [planner](../lib/yap/explore/character_plan/equipment_plans.ex) looks for an action or recipient that can use those operations. It checks the equipped set, skills, restrictions and costs again after fitting the tree. A guide may propose a target with unknown rolls. A combat comparison uses measured values for variable bonuses and applies fixed penalties even when the gain is unknown.

- **Widowhail.** Add the bow's 200% increase and Wrapped Quiver's 20% before scaling each [quiver bonus](../lib/yap/calculations/mechanics/quivers.ex). A quiver with 20 Dexterity then supplies 64. Switching to an ordinary bow with the same passive yields 24. Removing the quiver yields none. Ice Shot and Lightning Arrow use the entered attack ranges. Observed hits already include these bonuses.
- **Ming’s Heart.** In a level 100 Assassin comparison, adding a ring with a 35% gain raised the opening Viper Strike poison from 59.68 to 80.56 damage per second. Life fell from 1,230 to 984. The test used a 25–100 physical dagger, a level 20 gem, no allocated passives or supports, zero target Armour and zero Chaos resistance. The ring also applies 20% reduced maximum Life and 30% reduced global Armour, Evasion and Energy Shield. These reductions combine with other increases and reductions. Jewellery effect scales both sides of the trade. A restriction on Chaos damage or a support that redirects gains can change the outcome.
- **Ancestral Arbalest.** The crossbow and the passive supply [one Ancestral Bond](../lib/yap/calculations/mechanics/totems.ex). Both together still double the limit once. With the crossbow's 100% reservation efficiency alone, each placement reserves 38 Spirit after rounding up from 37.5. If another skill reserves 30, the second Ballista fits at 106 total Spirit and misses at 105. The per-10-Spirit weapon bonus uses total Spirit. The [placement check](../lib/yap/calculations/interactions/ballistas.ex) uses the remaining pool after other reservations. It checks Siege and Artillery Ballista separately, starting from an empty field. Overabundance can increase the limit at a duration cost. Cannons, Ready! also requires a payable player projectile attack. The placement count gives no sustained hit rate or DPS estimate.

The planner refits a skill’s supports and curse to the selected equipment copy. A Lightning Arrow plan can switch from Elemental Weakness to Despair when an owned Ming’s Heart supplies a measured chaos gain. A blank roll leaves the amount unknown. For a fire-only weapon, a Ming’s Heart target can justify Despair and poison supports for Viper Strike or Poisonburst Arrow. The guide explains when to equip the ring. Poison timing stays conditional and no damage from an unknown roll enters the comparison. Excluding the ring removes those alternatives unless the build has another way to poison. Embitter redirects gains to cold. With Plaguefinger that cold hit can still contribute to poison.

The [reservation check](../lib/yap/calculations/combat/reservations.ex) prices a captured beast at the entered cost once. When the character can place either type of Ballista, the fight budgets for the more expensive alternative. For a totem with an unknown headcount, the planner checks the cost of one, including applicable reservation efficiency, and flags the remaining uncertainty. A skill directed by Cannons, Ready! needs a shot on the same set. The shot must fit in the available Mana and unreserved Life after recovery.

The bundled tree waives the Charge requirement for placement. The [public Ancestral Bond description](https://poe2db.tw/us/Ancestral_Bond) also mentions costs. For these exports YAP keeps the gem's placement cost as an explicit assumption. With automatic Spirit, a proposal can show one placement and the shortfall for a second. With a specified budget a recommendation for multiple placements must fund at least two.

#### When does Widowhail beat another bow?

The [Lightning Arrow comparison](../test/yap/calculations/combat_offence_test.exs) holds the target, skill, attack interval and quiver constant within each row. A Rider Bow deals 36–61 physical damage. Widowhail deals 6–9 and triples the quiver's added damage with a 200% roll. At 15–26 added damage, both bows reach 51–87 before skill conversion.

| Physical damage added by the quiver | Rider Bow | Widowhail |
| --- | ---: | ---: |
| 1–3 | 4,545 | 1,215 |
| 15–26 | 6,210 | 6,210 |
| 20–35 | 6,840 | 8,100 |

The columns show total direct damage over 36 contacts in 30 seconds. The level 100 character has enough Dexterity for both bows, no allocated passives or supports and an 833 ms attack interval. The target has zero Armour. No secondary beams are counted.

Run the [modifier](../test/yap/calculations/shared_modifiers_test.exs), [placement](../test/yap/calculations/totem_placement_test.exs) and [planning](../test/yap/explore/character_enablers_test.exs) tests to check partial measurements, held releases, support restrictions, exclusions and saved copies.

## Next step for discovery

See the [Explore roadmap](explore-roadmap.md) for the proposed sequence, acceptance checks and handoff instructions.

The three bow Ascendancies received the same 345 proposals in the same order before ranking and fitting on each export. A checked Ascendancy effect can change which ones get tried first, as Leave No Trace did. It cannot surface an interaction missing from those proposals.

I also ran [chain discovery](../lib/yap/explore/character_plan/discovery.ex) with only class and Ascendancy specified for all 27 Ascendancies on 1.0.1. For both packs and a lone boss, 12 had an Ascendancy node in a chain before final eligibility checks. Only five received a suggestion from this part of the planner. The chains collectively touched nine uniques, four ordinary passives and 19 Ascendancy nodes. Other parts of planning can use more. Spending eight points checks legality. To measure how much a choice matters, compare what the character can do with and without its effects.

1. **Start from the chosen Ascendancy and the reachable passive tree.** Include ordinary notables, keystones, class overrides, choices and costs to reach them. Look for an action the character could gain, change or lose. For example, an effect that rewards spending charges should prompt a search for a compatible producer and spender. A penalty can rule out a combination even if its bonus looks attractive.
2. **Follow effects in both directions.** Join the producer, consumer and payoff across skills, supports, passives and equipment. Track who acts, which target is affected, the active weapon set, the timing and which resources are shared. Keep alternatives that do the same thing through different sources. An unavailable unique may have a substitute.
3. **Prove the contribution.** Fit a legal character and run the same encounters while disabling one effect at a time. Then compare a legal alternative spending the same points elsewhere. Record what stops working, how much the result changes, and what the alternative costs. Count kills only when enemies can die. A change in the number of possible triggers establishes no damage gain by itself.
4. **Review rules by family on each patch.** Start with outstanding inputs that could change an existing recommendation. Companion presence is one example. Ten ordinary passives have an unresolved defence bonus under this condition and nine of those are already eligible for other reasons. Test both a present and an absent companion. Check actor, distance, uptime and the precise stats before using that bonus. A wording classifier could propose a rule and examples for review. Only checked server rules should price the effect.
5. **Keep the benchmarks independent.** For each patch record which interactions appear with only class and Ascendancy, then with a play style and weapon. Retain the comparisons above and add unseen combinations discovered from the export. For each new interaction remove a prerequisite, save and reopen the fitted result, and replay both encounters. Keep the guide authors’ selections out of candidate generation.
