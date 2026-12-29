# Which skills work together?

Pick a skill to improve and an encounter. YAP shows a short sequence, the support links that make a difference, what each step depends on, and alternatives if it fails. The same [reviewed effects](../lib/yap/calculations/synergies/evidence.ex) drive Discover and Plan a character on the bundled 1.0.0c and 1.0.1 trees.

## A Huntress who likes Twister

**Start with a spear and two buttons.** Make a Whirlwind with [Whirling Slash](https://poe2db.tw/us/Whirling_Slash). Stay inside it. Use [Twister](https://poe2db.tw/us/Twister) so the projectile touches the Whirlwind before it collapses. Contact consumes the Whirlwind and creates extra twisters. Overlapping another [Whirlwind](https://poe2db.tw/us/Whirlwinds) builds stages. For a ranged setup, [Whirlwind Lance](https://poe2db.tw/us/Whirlwind_Lance) creates the Whirlwind where it lands. Walking into that one collapses it.

**Add fire when a Frenzy Charge is available.** Spend it with [Explosive Spear](https://poe2db.tw/us/Explosive_Spear) to make Ignited Ground. Place the Whirlwind over that area or send Twister across it. Without a charge, keep the two-skill sequence. Whirlwind Lance can also spend a Frenzy Charge. A plan with one charge has to choose which action gets it.

**Make the charge source explicit.** Combat Frenzy reserves 30 base Spirit in both bundled catalogues. Pin on Whirling Slash lets physical hits build Pin in place of Stun. Chainsting lets all hit damage from the spear build Pin, so the planner skips the extra support. A Pin can grant a charge when [Combat Frenzy](https://poe2db.tw/us/Combat_Frenzy) is ready. You still need enough damage to reach the enemy’s threshold. The interval varies with gem level. The Prisoner’s Manacles prevent Pin.

Choose **Plan a character → Huntress → Amazon → Ranged attacks → Spear**. Open **Skills, mechanics, passives & priorities**. Search **Mechanic or combo** for **Twister**. Pick an encounter and select **Find build directions → Ignited Ground**. Expand **How to play** for all four skills and the order to use them. Save a private build to keep the steps in Notes. You can also require the three active skills in any order. The planner supplies Combat Frenzy. Check your actual Spirit budget, timing, ground position and charge generation in game.

### Why the names matter

[Tornado](https://poe2db.tw/us/Tornado) is a separate spell that can pick up an elemental ground effect. [Lundara’s Gale](https://poe2db.tw/us/Lundaras_Gale) can link to Tornado and fire spell projectiles of its own. Its triggered effect lacks the spear skill’s Whirlwind consumption flag. [Tornado Shot](https://poe2db.tw/us/Tornado_Shot) needs a bow. Only the spear Twister has the reviewed consumption evidence in this comparison.

### What changes with supports?

| Choice | What the player should see |
| --- | --- |
| [Multishot II](https://poe2db.tw/us/Multishot_II) on Twister | Two extra projectiles, 25% less damage and 20% less skill speed in the bundled data. Twisters fired together share a one-second hit limit per target. Extra coverage does not justify multiplying boss damage by projectile count. |
| Prolonged Duration I on Twister | 30% more duration on that skill. The Whirlwind and Ignited Ground have their own timing. The extra time only helps if a target stays in reach. |
| [Catalysing Elements](https://poe2db.tw/us/Catalysing_Elements) | Trigger a discharge when an allied elemental surface empowers the supported skill. Require evidence for that event. A weapon with added fire alone cannot establish it. |
| [Brutality II](https://poe2db.tw/us/Brutality_II) | The physical gain comes with 50% less elemental damage. Show that trade-off on the fire variation. |
| Perpetual Charge on Explosive Spear | Can conserve a charge that already exists. The player still needs a source for the first one. |

**After a parry** needs an equipped buckler or targe that actually grants Parry. [Frenzied Riposte](https://poe2db.tw/us/Frenzied_Riposte) consumes the Parried debuff on hit to grant a Frenzy Charge. On Twister that can prime [Lunar Bombardment](https://poe2db.tw/us/Lunar_Bombardment) for your next attack. [Enduring Impact I](https://poe2db.tw/us/Enduring_Impact_I) can make a legal link with Lunar Bombardment, but grants an Endurance Charge. That charge cannot trigger the Moonbeams.

## What the planner can verify today

I used both bundled [gem catalogues and scaling files](../priv/gems) with [YAP’s link validator](../lib/yap/builds/skills.ex). The live reference links above help identify each mechanic. The measurements below use the local exports.

| Tree | Gem revision | Skill + Spirit rows | Supports | Accepted single links | Catalogue suggestions rejected on their own |
| --- | --- | ---: | ---: | ---: | ---: |
| 1.0.0c | `0b5ccbb3` (1.0.0) | 231 + 60 | 576 | 49,479 of 167,616 | 169 of 3,868 |
| 1.0.1 | `a81cb433` | 231 + 60 | 578 | 49,523 of 168,198 | 169 of 3,869 |

Run `mix run --no-start scripts/skill_links.exs` to [repeat the count](../scripts/skill_links.exs) offline. Supply another gem key, such as `SkillGemViperStrike`, to inspect its pairs. The survey uses one row, all sets and an empty allocation. It counts unordered pairs once, without item or level assumptions.

- On each export Twister accepts 227 individual supports and 25,570 pairs. **56 accepted pairs contain a support that fails on its own.** Building pairs only from accepted singles loses these combinations. Conversely, 137 pairs of individually accepted supports fail together. Viper Strike shows the same pattern with 141 pairs enabled and 169 blocked. Validate the whole proposed row and then the whole loadout.
- In both scaling files `TwisterPlayer` has `twister_consumes_wind_storm`, 80% more damage per Whirlwind stage, 50% gained as the matching element, and `twister_hit_interval_ms = 1000`. We still need to know how many projectiles connect, how many stages they use and how long the target remains in reach. They cannot establish sustained damage.
- For a recognised interaction, [Directions](../lib/yap/explore/character_plan/directions.ex) uses the intended main skill to set priorities. It keeps required picks in the build. Reviews use one weapon set at a time. A support on a shared row can affect other sets, which need a separate check.
- On both exports I saved and reloaded a four-row build with Whirling Slash + Pin, Combat Frenzy, Explosive Spear + Perpetual Charge, and Twister + Prolonged Duration I + Multishot II + Catalysing Elements. Set I passed the server's hand checks with the proposed spear. This exercises the save format and compatibility rules. Damage ranking and in-game reliability remain untested.

## Using a saved build

**Discover → Skill synergies** checks your saved build or milestone against the selected weapon set. Compare the number of buttons, changed sockets, base reservation and combat conditions for **Packs** and **Boss without adds**. A blocked option explains what is missing. **Preview changes** shows exactly which gems, supports and set assignments will change. **Save private copy** preserves the original build and inventory.

The initial skill follows your weapon set until you choose a skill or sequence yourself. A brief connection loss preserves that choice and the encounter. Reopen **Preview changes** after reconnecting to confirm the latest result. Reloading the page starts a fresh selection.

**Improve** checks the starting equipment and active skills on your selected set. It starts with **Packs**. Choose **Review skill sequence** to open that option in Discover, where you can switch to **Boss without adds**. Return to Improve to see a suggestion for that encounter. The suggestion stays separate from equipment comparisons and calculated damage estimates.

The server [works backwards from each outcome](../lib/yap/calculations/synergies/sequence.ex) to the events it needs. It spends a charge or ailment once, checks that the first use is possible and rejects cycles. It [validates links together](../lib/yap/calculations/synergies/links.ex) and [checks restrictions](../lib/yap/calculations/synergies/checks.ex) on the resulting loadout. An unreviewed patch, missing effect or changed required constant cannot establish the interaction. Optional supports with missing evidence are left out.

[Plan a character](explore-new-character.md) uses the same checks after fitting equipment and generating a tree. It filters out on-kill variants against a lone boss. It keeps encounter-specific guidance for each result. A legal plan can still depend on a successful parry, reaching a threshold, positioning, reservation or obtaining a gem of the right tier.

## Reviewed starting points

All ten starting classes have a suggested interaction. Search **Mechanic or combo** by skill, effect or unique. You can try any group on another compatible class. Generic suggestions outside these groups still rely on gem tags, valid links and catalogue recommendations.

**Physical Assassin** can use Shroud before [Whirling Blades](https://poe2db.tw/us/Whirling_Blades) or build toward [Eclipse](https://poe2db.tw/us/Eclipse). The second sequence can use [Dark Fortune](https://poe2db.tw/us/Dark_Fortune) when the usual [Grim Bargain](https://poe2db.tw/us/Grim_Bargain) setup would lack Spirit or critical hits. Inspect the [combat check](explore-interactions.md) to see how quickly the chosen setup can start.

**Poison Assassin** checks how ordinary stacks, conversion, timing and damage eligibility interact. Plaguefinger allows elemental hit damage to contribute to poison and prevents inflicting elemental ailments. A different skill that needs to inflict Shock or Freeze loses that option too. Hourglass and Expanse can delay the next Viper Strike past the first poison’s expiry. If you also use Second Wind, stock both uses before the first hit.

**Spirit Walker** checks type permissions separately from reservation. With Sylvan’s Effigy excluded, try Wolf Pack with a Rhoa or a captured Beast. Check the Beast’s actual Spirit cost after capture.

Alongside those two groups and Huntress with Twister, the following combinations have [trigger checks](../lib/yap/calculations/synergies/triggers.ex) and simpler alternatives. The reference links describe the skills. YAP evaluates the build against its own pinned game data.

| Starting point | Sequence | Important failure case |
| --- | --- | --- |
| Ranger | Place [Lightning Rod](https://poe2db.tw/us/Lightning_Rod), then use [Lightning Arrow](https://poe2db.tw/us/Lightning_Arrow) to chain to it. | The beam must reach the rod. Count [Herald of Thunder](https://poe2db.tw/us/Herald_of_Thunder) separately because it needs a qualifying kill on a Shocked enemy. |
| Mercenary | Freeze with [Permafrost Bolts](https://poe2db.tw/us/Permafrost_Bolts), then use [Fragmentation Rounds](https://poe2db.tw/us/Fragmentation_Rounds). | If the target never freezes, the freeze explosion is unavailable. Consuming Freeze removes the condition for the next shot. |
| Witch and Shadow | Apply [Contagion](https://poe2db.tw/us/Contagion) and [Essence Drain](https://poe2db.tw/us/Essence_Drain) to the same enemy. Compare poison spread from Viper Strike. | Spreading needs a death and nearby targets. Keep the poison target cap separate from ordinary chaos debuff spread. |
| Sorceress | Cast [Ice Nova](https://poe2db.tw/us/Ice_Nova) near a travelling Frostbolt. | Check where the nova originates. A missed projectile changes the area it covers. |
| Warrior | Place Jagged Ground with Earthquake and hit it with [Shockwave Totem](https://poe2db.tw/us/Shockwave_Totem). | The totem cannot create the ground it erupts. |
| Druid | Hit an active Volcano with [Rolling Magma](https://poe2db.tw/us/Rolling_Magma). | This projectile triggers an eruption through an explicit exception. Check form and weapon access. |
| Werewolf | Use Pounce to mark the target, then Cross Slash. | The target must still carry the Mark when both gouges hit. |
| Bear or quarterstaff | Hit Volcano with Furious Slam or Falling Thunder. | The slam must overlap the active Volcano. |
| Totems | Inflict the Essence Drain debuff, then use Dark Effigy. | The target needs an active chaos damage over time debuff. |
| Projectile attacks | Send Ethereal Knives, Lightning Arrow or Permafrost Bolts through Flame Wall. | The projectile must cross the wall and be able to deal fire damage. |
| Monk | Consume Shock with [Siphoning Strike](https://poe2db.tw/us/Siphoning_Strike), then spend the Power Charge on [Falling Thunder](https://poe2db.tw/us/Falling_Thunder). | The two skills alone leave the initial Shock unresolved. |
| Duelist | Hold [Bloodied Blade](https://poe2db.tw/us/Bloodied_Blade) into Ready Stance and use [Charged Slash](https://poe2db.tw/us/Charged_Slash). | Attacking before the stance starts gives a frontal slash. Blood and Sand both count as Ready Stance. |

## When a trigger changes

The [damage checks](../lib/yap/calculations/synergies/hit.ex) look at the hit that needs to inflict the ailment. Start with **Monk → Falling Thunder**. The first step needs Tempest Flurry to Shock the enemy. With The Three Dragons equipped, look for fire damage on the quarterstaff. A different source can also work. For example, [Shaper of Storms](https://poe2db.tw/us/Shaper_of_Storms) lets other damage types contribute to Shock. [Esh’s Radiance](https://poe2db.tw/us/Eshs_Radiance) can use chaos damage for Shock, and [Tul’s Stillness](https://poe2db.tw/us/Tuls_Stillness) can use it for Freeze. Check that the linked hit actually deals that damage.

The charge must reach the player. Conduit redirects it to allies and Resonance changes its type. If either prevents the sequence, try the uncharged slam. A support that prevents the relevant damage can also rule out just one version of an attack.

For [damage conversion](https://poe2db.tw/us/Damage_Conversion), the hit checks apply the skill’s conversion before equipment conversions. The latter act on the same input. A ring that converts cold to lightning and another that converts lightning to cold cannot generate lightning from fire. When the export lacks an item’s requirements, YAP warns if its activation could change the result. These checks identify possible damage sources. They cannot establish the magnitude of an ailment or how often it will land.

With [Avatar of Fire](https://poe2db.tw/us/Avatar_of_Fire), Lightning Arrow can still trigger Lightning Rod. The converted hit deals fire damage, so the Herald sequence needs a way for that hit to Shock. The Three Dragons provides one. Pure Brutality on the damaging skill prevents the remaining fire damage. The planner also checks whether an item granting Avatar of Fire is active before ruling out a sequence.

Some equipment and passive choices require a change in play. A Trarthan Cannon cannot fire ammunition, so choose a different crossbow for Fragmentation Rounds. With **Cannons, Ready!**, place Shockwave Totem and then fire an attack projectile on that weapon set. Lightning Arrow works, as do the shots from Permafrost Bolts and Fragmentation Rounds. Loading the crossbow alone will not trigger the slam.

Run `mix test test/yap/calculations/synergies_test.exs test/yap/calculations/synergy_conditions_test.exs test/yap/explore/synergies_test.exs test/yap/explore/character_sequences_test.exs test/yap_web/live/synergies_test.exs` for evidence, ordering, support conflicts, weapon sets and save checks. [Weapon sets](explore-weapon-sets.md) checks what is available after switching. [Combat](explore-combat.md) measures supported rotations on each set. Automatic milestone progression and continuous combat across swaps remain future work.
