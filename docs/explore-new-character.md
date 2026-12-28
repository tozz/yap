# Planning a new character

A player can start with one class and an empty collection. **Plan a character** is available to signed-in players in My builds and in the class picker. The picker carries the selected tree version into the draft. My builds starts on the newest installed tree. The server pins compatible gem and gear catalogues when the page opens.

The active stash supplies new characters. When you opt in to matching items, the planner reads only that stash and the draft’s exact Gear version. Switching the active stash invalidates a preview, even if both stashes are empty. Generate fresh directions before saving. To check a previous season’s items, open **My stash**, select the archive and use **Manage → Make active**.

## From idea to private build

1. Choose a class. Optionally select an Ascendancy and use **Build around** to choose a mechanic, a skill sequence or a granted skill. Choose **Packs** or **Boss without adds**. The target defaults to level 90 with all campaign and Ascendancy points. Set smaller allowances to explore an earlier point in the game.
2. Require skills or passives, or weight a priority from 1 to 10. A weight overrides the suggested value for that goal. The planner can suggest additional skills and links.
3. **Find build directions** searches for a few complete trees. Inspect a node on the map or in the allocated list. Look for an essential unique, its level, the interim target and any missing inputs. Compare proposals by switching directions.
4. **Exclude and replan** applies a private item rule. A required mechanic stays required until the player changes it. If an exclusion makes a request impossible, the planner explains why and can offer a different mechanic.
5. **Save as new build** creates a private build with the chosen tree, skill links, Gear targets and overview notes. Only real opted-in item references can be equipped. The draft itself is temporary. Named exclusion lists can be saved independently.

If the connection drops, the same page can recover the last accepted settings, required skills, pins, weights and rules for up to 24 hours. Generate directions again before saving. Reloading or leaving the page starts a fresh draft.

## Item rules

Rules apply to new characters and the existing Explore workspace. Each build has its own rules. A reusable exclusion list copies a set of exclusions into the destination. Deleting the list leaves applied rules intact. If any entry conflicts with a required item or lacks an exact match in the destination catalogue, the entire list stays unapplied.

Excluding an equipped item keeps the original build intact. Use **Unequip** in Item rules to remove it from that build, even if its weapon set is no longer visible. When copying a guide, an eligible interim target can take the place of an excluded target.

| Rule | Effect |
| --- | --- |
| Available | A catalogue item may appear as a target. Price and trade supply are unknown. |
| Owned | A real copy may supply its actual rolls. New characters read the collection only when the player opts in. |
| Excluded | Prevent every copy of that exact item from entering a suggestion, even if owned. Existing equipment stays visible on its source build. |
| Required | A supported exact item must fit the active set. A guide may aim for an unowned item in Trade. Changing actual equipment still needs a real copy. |
| Solo self-found | A direction relying on an unowned unique is a preview only. Include a matching owned copy or choose an alternative to save. Ordinary bases remain targets. |

Owned copies must meet the target level. When three companion types or all hit damage for poison are out of reach, the planner can offer two types or ordinary poison stacks. It checks the alternative against the required items, skills and pins before offering a switch. The player chooses whether to change the mechanic.

## Choosing a main skill and an Ascendancy

Require skills in any order. When a buff, movement skill or curse sets up an attack, the attack drives the tree. Independent damage skills can give separate directions. A sequence keeps its producers together. **Build around** fixes the focus when you already know which skill should lead.

- **Shadow → Assassin → Whirling Blades** offers a dagger attack from Shroud and a later alternative with Grim Bargain and Eclipse. Choose **Boss without adds** to rule out kill rewards. Require both Whirling Blades and Viper Strike with an automatic focus to compare physical and poison directions.
- **Duelist → Knight → Summon Squire** requires Esteemed Mentor. Select the Squire’s attack or let the planner suggest one for its level. The Squire is one level below its owner. Its own weapon and attributes determine which gems it can use. See the [official Squire fixes](https://pathofexile2.com/community/post/24252). The companion target goes into Notes and the private loadout. Its weapon never occupies a player slot. Companion gear and final attribute sufficiency still need checking in game.
- On a Monk, search Skills for **Dreamer’s Wrath** to find **Herald of the Dreamer**. Try Whirling Blades, build Decay and consume it on a living enemy. Requiring a utility such as Blink keeps the suggested attack. If you require a bow instead, the planner looks for compatible attacks before narrowing the list.
- On a Deadeye, require **The Flame of Hope** and **Ice Shot**. Compare firing into Blazing Vortex yourself with adding **Mirage Deadeye**. Choose a Projectile Proximity Specialisation to unlock Endless Munitions. See [Weapon sets](explore-weapon-sets.md) for the swap checks.
- You can also pin **Mirage Deadeye** by itself. Try requiring a spear and Lightning Spear, or a crossbow and Permafrost Bolts. Check Notes for a second attack to socket in the Mirage. Combat keeps the Mirage’s observed damage separate and flags attacks whose timing it cannot estimate.
- On a Shadow, searching for **Ice Fragments** lets you pin the specific option that grants it. A skill described only by a passive choice stays out of **Build around** until its scaling is available.
- Search for **Into the Shadows** in Skills to choose the Stealth variant. The provider becomes a required passive. **Queen’s Procession** additionally requires confirmation of its endgame Ritual unlock. A target level or a point allowance alone cannot establish that unlock.

[Grants](../lib/yap/calculations/grants.ex) resolves each provider after class and Ascendancy overrides. A grant can be a target even if a full rotation has yet to be verified. Such a target describes the provider and flags the remaining checks. The planner never places a granted skill in a player gem socket.

[Ascendancy selection](../lib/yap/calculations/ascendancy/selection.ex) checks which connected combinations can help the character. It considers the equipped weapon set, required purchases, restrictions and encounter before filling the regular tree. With empty weapon slots, planning can use the intended skill. Once you choose a weapon, recommendations check its compatibility at the target level. The combat check requires a usable weapon for weapon-specific skills. Measured objectives reserve points for attributes and other verified gains. Manual variants, transformative choices and unsupported effects can leave points open. Branch preferences affect which paths are considered. They do not add an artificial damage bonus to a calculation.

### Checking a direction

Open [Combat check](explore-interactions.md) to test supported interactions before saving. Changing the example leaves the generated tree alone. To generate a tree with different priorities, change **Encounter** in the planner and search again.

The preview uses proposed gear and any matching owned copies you included. Saving keeps proposed pieces as Gear targets. Only owned copies enter the private equipment slots. **Explore → Equipment** checks those actual slots, so a saved character may still need a weapon or a unique to reproduce the preview.

## Current coverage

[CharacterPlan](../lib/yap/explore/character_plan.ex) searches and validates on the server. [Directions](../lib/yap/explore/character_plan/directions.ex) supplies starting skills and priorities for the installed classes. The search uses the shared CPU limit and a bounded equipment shortlist. It does not rank these directions by theoretical damage or claim an optimal solution.

- **Poison Assassin** can stack ordinary poison, plan around Plaguefinger and elemental hits, or convert to Necrotic Poison. Conversion is conditional. Plaguefinger changes damage eligibility. It does not add elemental damage to a weapon.
- **Spirit Walker** can plan two types with Trusted Kinship or three with Sylvan’s Effigy. Type permission is distinct from reservation and from the number of creatures summoned. Tame Beast can have an unknown cost. An optional Ascendancy purchase must give way to a requested path.
- **Screamcatcher** blocks elemental damage. The planner suggests physical spells in place of its default elemental spells. Pinning Blackflame Covenant keeps the fire spell options that convert fire damage to chaos. If you request an elemental spell directly, the preview explains the restriction and keeps your choice.
- [Reviewed skill sequences](explore-skill-synergies.md) work across classes. Choosing **Twister** offers close, ranged, fire and parry setups. Each includes the skills that produce the required effects. Open **How to play** for the order, cost and conditions. The instructions are saved in Notes.
- Other starting directions use skill tags, catalogue recommendations and verified weapon and support compatibility. They do not prove a rotation, uptime, damage or access to every gem tier. Skills needing another active skill socketed inside them are outside the editor's skill model.
- The target uses weapon set I. The server checks supported hand rules, attributes and level requirements. Some Ascendancy points can remain available when no reviewed bonuses justify spending them. Generic slot priorities are guidance and provide no assumed numerical bonuses.
- Saving rechecks the proposal against its pinned data and any selected private inventory. The private equipment loadout, goals and rules are written in the same transaction. Source builds and real equipment records are unchanged.

## Later progression work

Today the saved build contains one editable target. Automatic milestone generation is deferred. A future guide should offer a start without a required unique, an explicit switch condition and a target setup. Each transition should show the cost, skill and item changes, and a fallback if a key item never drops. Check [weapon and skill dependencies](explore-weapon-sets.md) on every set before presenting a working rotation.
