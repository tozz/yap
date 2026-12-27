# Which skills work together?

**Recommendation** — Let a player pick one skill to improve and a situation, such as clearing packs or fighting a boss without adds. Show a short sequence they can try, what it depends on and a simpler fallback. Use the same evidence to build directions for a new character. This is an investigation and a proposal for Explore.

## A Huntress who likes Twister

**Start with a spear and two buttons.** Make a Whirlwind with [Whirling Slash](https://poe2db.tw/us/Whirling_Slash). Stay inside it. Use [Twister](https://poe2db.tw/us/Twister) so the projectile touches the Whirlwind before it collapses. Contact consumes the Whirlwind and creates extra twisters. Overlapping another [Whirlwind](https://poe2db.tw/us/Whirlwinds) builds stages. For a ranged setup, [Whirlwind Lance](https://poe2db.tw/us/Whirlwind_Lance) creates the Whirlwind where it lands. Walking into that one collapses it.

**Add fire when a Frenzy Charge is available.** Spend it with [Explosive Spear](https://poe2db.tw/us/Explosive_Spear) to make Ignited Ground. Place the Whirlwind over that area or send Twister across it. Without a charge, keep the two-skill sequence. Whirlwind Lance can also spend a Frenzy Charge. A plan with one charge has to choose which action gets it.

**Make the charge source explicit.** One candidate is [Combat Frenzy](https://poe2db.tw/us/Combat_Frenzy) and Pin linked to Whirling Slash. In both bundled catalogues Combat Frenzy reserves 30 base Spirit. Pin lets physical damage build towards a pin and removes stun buildup. A successful pin can generate a charge when Combat Frenzy is ready. This needs enough physical damage to reach the enemy’s threshold. A single hit is no guarantee. The listed interval varies with gem level. Another option is a charge the player already has from a different source.

To try this in YAP today, choose **Plan a character → Huntress**, require **Twister** first, then **Whirling Slash** and **Explosive Spear**. Save the direction and use **Skills** to add Combat Frenzy and change the supports. The three required skills fit the draft. The fourth row fits the saved build. Check the actual Spirit budget, timing, ground position and charge generation in game.

### Why the names matter

[Tornado](https://poe2db.tw/us/Tornado) is a separate spell that can pick up an elemental ground effect. [Lundara’s Gale](https://poe2db.tw/us/Lundaras_Gale) can link to Tornado and fire spell projectiles of its own. Its triggered effect lacks the spear skill’s Whirlwind consumption flag. [Tornado Shot](https://poe2db.tw/us/Tornado_Shot) needs a bow. Only the spear Twister has the reviewed consumption evidence in this comparison. Searching for “tornado” should offer these distinctions.

### What changes with supports?

| Choice | What the player should see |
| --- | --- |
| [Multishot II](https://poe2db.tw/us/Multishot_II) on Twister | Two extra projectiles, 25% less damage and 20% less skill speed in the bundled data. Twisters fired together share a one-second hit limit per target. Extra coverage does not justify multiplying boss damage by projectile count. |
| Prolonged Duration I on Twister | 30% more duration on that skill. The Whirlwind and Ignited Ground have their own timing. The extra time only helps if a target stays in reach. |
| [Catalysing Elements](https://poe2db.tw/us/Catalysing_Elements) | Trigger a discharge when an allied elemental surface empowers the supported skill. Require evidence for that event. A weapon with added fire alone cannot establish it. |
| [Brutality II](https://poe2db.tw/us/Brutality_II) | The physical gain comes with 50% less elemental damage. Show that trade-off on the fire variation. |
| Perpetual Charge on Explosive Spear | Can conserve a charge that already exists. The player still needs a source for the first one. |

A test with [Lunar Bombardment](https://poe2db.tw/us/Lunar_Bombardment) illustrates the key distinction. YAP rejects it on Twister alone. Adding [Frenzied Riposte](https://poe2db.tw/us/Frenzied_Riposte) makes the pair legal and can generate the right charge if a hit consumes Parried. [Enduring Impact I](https://poe2db.tw/us/Enduring_Impact_I) also makes the link legal, but supplies an Endurance Charge. Lunar Bombardment requires the supported skill to generate a Frenzy Charge. That second pairing alone cannot prove the trigger.

## What the planner can verify today

I used both bundled [gem catalogues and scaling files](../priv/gems) with [YAP’s link validator](../lib/yap/builds/skills.ex). The live reference links above help identify each mechanic. The measurements below use the local exports.

| Tree | Gem revision | Skill + Spirit rows | Supports | Accepted single links | Catalogue suggestions rejected on their own |
| --- | --- | ---: | ---: | ---: | ---: |
| 1.0.0c | `0b5ccbb3` (1.0.0) | 231 + 60 | 576 | 49,479 of 167,616 | 169 of 3,868 |
| 1.0.1 | `a81cb433` | 231 + 60 | 578 | 49,523 of 168,198 | 169 of 3,869 |

Run `mix run --no-start scripts/skill_links.exs` to [repeat the count](../scripts/skill_links.exs) offline. Supply another gem key, such as `SkillGemViperStrike`, to inspect its pairs. The survey uses one row, all sets and an empty allocation. It counts unordered pairs once, without item or level assumptions.

- On each export Twister accepts 227 individual supports and 25,570 pairs. **56 accepted pairs contain a support that fails on its own.** Building pairs only from accepted singles loses these combinations. Conversely, 137 pairs of individually accepted supports fail together. Viper Strike shows the same pattern with 141 pairs enabled and 169 blocked. Validate the whole proposed row and then the whole loadout.
- In both scaling files `TwisterPlayer` has `twister_consumes_wind_storm`, 80% more damage per Whirlwind stage, 50% gained as the matching element, and `twister_hit_interval_ms = 1000`. We still need to know how many projectiles connect, how many stages they use and how long the target remains in reach. They cannot establish sustained damage.
- [Directions](../lib/yap/explore/character_plan/directions.ex) currently uses the first qualifying attack or spell as the main skill for a custom combination. Starting with Whirling Slash gave it Rapid Attacks I and Rage I. Reversing the order gave Twister Projectile Acceleration and Prolonged Duration I. Both used the same spear base. Neither proposal checked the interaction.
- On both exports I saved and reloaded a four-row build with Whirling Slash + Pin, Combat Frenzy, Explosive Spear + Perpetual Charge, and Twister + Prolonged Duration I + Multishot II + Catalysing Elements. Set I passed the server's hand checks with the proposed spear. This exercises the save format and compatibility rules. Damage ranking and in-game reliability remain untested.

## What to build first

**Start in Discover.** Choose **Works with Twister**, then **Packs** or **Boss without adds**. Show the shortest working sequence first, followed by one alternative and an optional upgrade. Explain the cost in buttons, sockets, reservation and item changes. If a link is conditional, say what has to happen. If a source is missing, point to the exact missing step and preserve the usable part. In a saved build, show a preview of the affected skill rows before changing anything.

**Use reviewed interactions on the server.** Read the [pinned effect data](../lib/yap/gems/scaling.ex) and identify which skill part produces, modifies, consumes or prevents an effect. Record its owner, target, element, duration, trigger, resource cost, weapon set and evidence. Use the export's stable effect IDs. Shared tags and descriptions can identify candidates for review. A changed or unknown rule should lose its verified status on a new revision.

**Work backwards from the desired effect.** For fire Twister, look for a usable elemental surface, then the charge source needed by the selected producer. Stop at an available source, a missing condition or a cycle. Check that the *first* use works before assuming a repeatable sequence. Spend each charge or stage once. Recheck all sockets, exclusivity, [weapon sets](explore-weapon-sets.md), level, Spirit, actual inventory and item exclusions after changing a dependency. A result can be compatible, conditional or blocked independently of whether it has a numerical estimate.

**Keep the search small.** Index producers by effect and consumers by requirement when reviewing a gem revision. For a request, expand a few relevant sequences, including supports that enable another link. Prefer setups the player can use now and retain distinct alternatives such as fewer buttons or lower Spirit. Send only feasible candidates to the existing bounded tree search. Compare measured gains only where the [calculation](../lib/yap/calculations/report.ex) covers the skill, scenario and inputs. Keep the heavy work in authenticated Explore. An LLM can later propose candidates for review or explain checked results.

## Expanding the target builds

There are two levels of coverage today. Every class has starting directions. The reviewed mechanics concentrate on poison and companions. On both exports I generated, saved and reopened plans at the default allowance for each of the ten classes and each of the 27 fixed Ascendancies. That yielded 81 plans per export with matching trees, skills, Gear and notes, with an empty collection remaining empty. Generic directions still use tags and catalogue recommendations.

**First, prove the Huntress sequence above.** Use Poison Assassin to test a rule that changes damage eligibility and shuts off another interaction. In the bundled revisions Plaguefinger allows elemental hit damage to contribute to poison and prevents inflicting elemental ailments. A proposed source of Shock has to account for that. Use Spirit Walker to test type permissions, unavailable uniques and unknown reservation. Keep the two-companion fallback available if Sylvan’s Effigy is excluded and the player allows two types.

**Next, add the first three rows below.** Each teaches the server one kind of interaction it can reuse. The remaining rows extend that coverage to the other starting classes. These examples passed the planner’s generation and save checks on each export. Their combat conditions still need dedicated tests. The class column gives a starting point for discovery. A compatible build on another class should be able to use the same interaction.

| Starting point | Candidate sequence | Important failure case |
| --- | --- | --- |
| Ranger | Place [Lightning Rod](https://poe2db.tw/us/Lightning_Rod), then use [Lightning Arrow](https://poe2db.tw/us/Lightning_Arrow) to chain to it. | The beam must reach the rod. Count [Herald of Thunder](https://poe2db.tw/us/Herald_of_Thunder) separately because it needs a qualifying kill on a Shocked enemy. |
| Mercenary | Freeze with [Permafrost Bolts](https://poe2db.tw/us/Permafrost_Bolts), then use [Fragmentation Rounds](https://poe2db.tw/us/Fragmentation_Rounds). | If the target never freezes, the freeze explosion is unavailable. Consuming Freeze removes the condition for the next shot. |
| Witch and Shadow | Apply [Contagion](https://poe2db.tw/us/Contagion) and [Essence Drain](https://poe2db.tw/us/Essence_Drain) to the same enemy. Compare poison spread from Viper Strike. | Spreading needs a death and nearby targets. Keep the poison target cap separate from ordinary chaos debuff spread. |
| Sorceress | Cast [Ice Nova](https://poe2db.tw/us/Ice_Nova) near a travelling Frostbolt. | Check where the nova originates. A missed projectile changes the area it covers. |
| Warrior | Place Jagged Ground with Earthquake and hit it with [Shockwave Totem](https://poe2db.tw/us/Shockwave_Totem). | The totem cannot create the ground it erupts. |
| Druid | Hit an active Volcano with [Rolling Magma](https://poe2db.tw/us/Rolling_Magma). | This projectile triggers an eruption through an explicit exception. Check form and weapon access. |
| Monk | Consume Shock with [Siphoning Strike](https://poe2db.tw/us/Siphoning_Strike), then spend the Power Charge on [Falling Thunder](https://poe2db.tw/us/Falling_Thunder). | The two skills alone leave the initial Shock unresolved. |
| Duelist | Hold [Bloodied Blade](https://poe2db.tw/us/Bloodied_Blade) into Ready Stance and use [Charged Slash](https://poe2db.tw/us/Charged_Slash). | Spending a Frenzy Charge or consuming Parried can give Blood Stance instead. |

Before recommending each sequence, test a working example, a missing prerequisite, a conflicting effect and a fallback on both exports. Try it once on a different compatible class. Confirm an item exclusion, a support change or a weapon swap invalidates every affected step. Reuse those results in **Plan a character** and **Improve**. Step 15 can then propose the earliest milestone at which a sequence works and keep an alternative for a missing drop.
