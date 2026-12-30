# Testing an interaction in Explore

The [featured comparisons](explore-mechanics.md) show how to read an encounter result against a reference build. They keep conditional triggers, resource costs and missing effects visible.

To compare two setups over the same period, use [Explore → Combat](explore-combat.md). The checks below explain individual interactions and their requirements.

Open **Combat check** on a generated direction or under **Explore → Equipment** on a saved build. Expand a result to see the conditions behind it. The check appears when the selected skills, items or passives have a supported interaction. Discover also shows a read-only check for supported skill proposals.

**First action** starts from full available Life and Mana, ready cooldowns and no resources earned during combat. **Packs** and **Boss without adds** start the same way and run for 30 seconds. Packs assumes normal enemies. The boss stays in range and gives no kills. A spell burst uses a shorter window inside each example.

Use **Adjust assumptions** to change one thing at a time. Values such as attack rate, maximum Mana and pickup delay are examples you can replace with observations. When you switch encounters, YAP remembers your inputs for this setup. Only the fields shown in each encounter affect its results. **Reset assumptions** clears the inputs for all three encounters. If you edit equipment or the build in another tab, reload Explore or generate a fresh direction before comparing again. Saving a direction retains its Gear targets. Only owned copies are equipped in the private workspace.

## Titan and Jagged Ground

1. Plan **Warrior → Titan → Area attacks** or **Melee** with the remaining preferences blank. Find the direction that places Shockwave Totem, then channels Supercharged Slam with Tectonic Ground. The support belongs on the player's attack. The totem needs a patch to use.
2. In **Combat check**, adjust the totem’s age when channelling starts, channel time, wait for the first patch and time until a totem slam lands on it. The default wait adds the exported release animation to the Aftershock delay. Replace that estimate if you observe a different interval. The check assumes a stored stage, a living totem and a target inside the patch.
3. Delay the hit until the patch expires or start with an older totem. Either can close the opportunity. Compare the placement and linked channel costs with your starting pools. The check uses full pools and no recovery. It counts at most one possible eruption. Earthbreaker can add an Aftershock by chance. The check relies only on the staged release.
4. Compare the ordinary mace with **Hrimnor’s Hymn**. The unique adds one Aftershock to a slam you use yourself. It does not change the totem or guarantee a second hit. Exclude it, or use solo self-found without owning it, and the ordinary setup remains available.
5. Mountain Splitter applies on every third eligible slam and excludes slams that create fissures. Crushing Impacts needs a hit that can Heavy Stun. Linking Brink or Pin to the only attack removes that justification. Another eligible hit can restore it.

## Physical and poison Assassin

1. Plan **Shadow → Assassin → Whirling Blades**. Compare **From Stealth** with **Charge Eclipse**. [Shroud and other Stealth sources](https://poe2db.tw/us/Stealth) allow an ambush. The knife count is a ceiling. Positioning determines how many actually hit.
2. Open [Eclipse](https://poe2db.tw/us/Eclipse) and set the interval between critical hits to zero. This removes the conditional generation from [Grim Bargain](https://poe2db.tw/us/Grim_Bargain). Check whether [Dark Fortune](https://poe2db.tw/us/Dark_Fortune) or a known pickup still supplies Darkness. The reserved skill and the passive can also work together.
3. Change the interval between ambushes. Conceal adds Darkness only when Shroud is ready. More frequent ambushes need another source of Stealth or a reset. Spending Darkness makes room to gain more. YAP counts gains that fit in the pool and shows the alternative first-use time when counting overflow would change the result. The actual overflow rule still needs an in-game check. The [simulation](../lib/yap/calculations/interactions/darkness.ex) uses tenths of a second, assumes the cast can be paid and omits the cast animation. Time active within the example can be shorter than a full activation.
4. Switch to **Boss without adds**. A [Bloodstalker](https://poe2db.tw/us/Bloodstalker) kill can no longer fund recovery. A hit-triggered Stealth effect depends on actually taking a hit.
5. Try **Viper Strike** with a dagger. Enter the base gem level in Equipment. The server adds verified support levels using the actual number of links. Compare two stab rates. The [timing check](../lib/yap/calculations/interactions/poison.ex) counts individual eligible hands, stored uses, cooldowns, overlap and expiry against a single surviving enemy. With Lethal Venom, rapid stabs can be blocked while the ordinary poison lasts. Expected [Necrotic Poison](https://poe2db.tw/us/Necrotic_Poison) applications describe an average across attempts. Enter the displayed weapon ranges in Equipment to establish damage eligibility. Plaguefinger can make elemental hits eligible. It adds no elemental damage of its own.

On Whirling Blades you can also try [Remnants of Kalguur](https://poe2db.tw/us/Remnants_of_Kalguur) with [Explosive Transmutation](https://poe2db.tw/us/Explosive_Transmutation). The installed exports contain scaling data but no verified selectable source for this pair. The comparison shows its extra Spirit, pickups and Ward cost in isolation. It grants no skills or damage to the character.

## Knight and Squire

Choose **Duelist → Knight → Summon Squire**. The [Squire](https://poe2db.tw/us/Summon_Squire) has its own level, attribute budget, weapon needs and recent skill count. Set **Different skills the Squire used in 8 s** to zero and keep the player attacking. Then reverse the experiment. Repeated uses of the same companion attack count once. Equipment on the companion and the ability to keep it alive still need checking in game.

- [War Banner](https://poe2db.tw/us/War_Banner) and Liberator’s Chariot each have their own [Glory](https://poe2db.tw/us/Glory). The check tracks Glory decay and places a Banner when ready. After expiry, the next placement needs both enough Glory and an available use. It reports the first Chariot charge separately.
- [Honourbound](https://poe2db.tw/us/Honourbound) uses actual spend events from the one source named in its result. A nearby boss can also supply [Valour](https://poe2db.tw/us/Valour). Only the player’s Strikes launch waves. A Strike that requires setup can be part of a requested build, but the check excludes it from the repeatable Strike rate.
- With The Hallowed Monarch, adjust the player’s Life, helmet skill rank and link time. [Holyflame Link](https://poe2db.tw/us/Holyflame_Link) assigns added damage to the linked ally. The player supplies the cost.

## Counterexamples

| Experiment | Check |
| --- | --- |
| Link a curse to [Impending Doom](https://poe2db.tw/us/Impending_Doom), then try [Imminent Doom](https://poe2db.tw/us/Imminent_Doom) instead. | The first needs a cursed enemy to die. The other needs a curse to end. Try a lone boss with zero confirmed removals. [Doedre’s Undoing](https://poe2db.tw/us/Doedres_Undoing) separately limits areas and toads. |
| Try a delayed curse with [Windscream](https://poe2db.tw/us/Windscream) or [Focused Curse](https://poe2db.tw/us/Focused_Curse). | Check the activation time and whether you can pay for the first cast. The alternative support is suggested only when the whole row remains legal. |
| Combine [Archmage](https://poe2db.tw/us/Archmage) and [Mind Over Matter](https://poe2db.tw/us/Mind_Over_Matter). | The [spell check](../lib/yap/calculations/interactions/resources.ex) pays one spell’s burst, takes a hit after mitigation and Energy Shield, then applies two seconds of Mana recovery. Life costs must leave the character alive. Harmony Within compares the pools remaining after the burst. Delayed pickups cannot pay for the first cast. |
| Raise the time to reach a Remnant or lower the percentage collected. | A spawn alone gives no recovery. Only pickups in the window count. Ally-only effects stay with the recipient. Fractional counts are expectations. |
| Confirm the Ritual unlock for [Queen’s Procession](https://poe2db.tw/us/Queens_Procession) and try Gloomform and Nightscale. | Sprint with and without enemies in reach. Separate possible self-hits from enemy hits and from [Shadow Illusion](https://poe2db.tw/us/Shadow_Illusion) triggers. Test Siren’s Scales with its Mana drain. A fully absorbed hit and the eventual explosion still need in-game verification. |

## Scope of the numbers

The [server](../lib/yap/calculations/interactions.ex) checks the selected snapshot, set, usable equipment, skill links and pinned scaling for 1.0.0c and 1.0.1. The default gem rank follows the target level. Reviewed support bonuses and an explicitly entered Viper Strike rank are accounted for separately. Known base reservations are stated. Extra Spirit, Life reservation, unreviewed rolls and missing activation conditions can require manual checks.

Each result tests the named interaction. Resolve competing casts, shared resource use, enemy mitigation, positioning and exposure to incoming damage before treating those examples as a rotation. They contribute no extra score to calculated objectives. The [regression tests](../test/yap/calculations/interactions_test.exs) exercise the event boundaries and both pinned versions.
