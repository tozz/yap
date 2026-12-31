# Planning a new character

A player can plan a character with an empty collection. **Plan a character** is available to signed-in players in My builds and in the class picker. The picker carries the selected tree version into the draft. My builds starts on the newest installed tree. The server pins compatible gem and gear catalogues when the page opens.

The active stash supplies new characters. When you opt in to matching items, the planner reads only that stash and the draft’s exact Gear version. Switching the active stash invalidates a preview, even if both stashes are empty. Generate fresh directions before saving. To check a previous season’s items, open **My stash**, select the archive and use **Manage → Make active**.

## From idea to private build

1. Choose your class, Ascendancy and play style. Set a weapon family and, for talismans, a form if you have one in mind. The planner respects those choices. Preferred damage helps rank suggestions and set tree weights. It cannot grant an element or a mechanic. Choose **Packs** or **Boss without adds**. The target defaults to level 90 with all campaign and Ascendancy points. Set smaller allowances to explore an earlier point in the game.
2. Open **Skills, mechanics, passives & priorities**. Search **Mechanic or combo** by skill, effect or unique name to choose a focus. You can also require up to three skills and eight passives, or weight a priority from 1 to 10. A weight overrides the suggested value for that goal. The planner can suggest additional skills and links.
3. **Find build directions** searches for a few complete trees. Inspect a node on the map or in the allocated list. Look for an essential unique, its level, the interim target and any missing inputs. Compare proposals by switching directions.
4. **Exclude and replan** applies a private item rule. A required mechanic stays required until the player changes it. If an exclusion makes a request impossible, the planner explains why and can offer a different mechanic.
5. **Save as new build** creates a private build with the chosen tree, skill links, Gear targets and overview notes. Only real opted-in item references can be equipped. The draft itself is temporary. Named exclusion lists can be saved independently.

## During the search

The first trees appear as soon as they pass the character checks. Inspecting a passive, opening the allocated list or switching weapon sets keeps that version available while YAP tries other routes. The tree can still improve. **Passive bonuses vs. first tree** shows gains and losses for that direction’s priorities. Actual damage still depends on skills, equipment and the encounter.

When YAP can price an attack, open **Compare passive paths** to see how a branch pays for its travel. Check the first three seconds, the 30-second average, time spent waiting for Mana and known defences. For example, a [Falling Thunder Titan](explore-mechanics.md#comparing-passive-branches) can get more charged hits by reducing costs, even if the opening hits become weaker. To plan around a different Mana supply, change **Combat resources** in the draft and search again.

**Combat resources** also accepts available Spirit, the displayed cost of a captured beast and enemy armour. An empty Spirit field uses the planner’s estimate. Enter 0 to model no available Spirit. A beast cost of 0 means you still need to check the price. With an unknown cost, YAP can explain the setup but cannot use its damage to choose a winner.

The search revisits whole builds. If you have different copies of a weapon, the planner can try them before choosing the first damage clusters. It then tests other support groups, items and connected Ascendancy branches and revisits the tree with promising combinations. Even when pins leave no room to move a passive, the search can still compare supports and equipment. Check **What improved this build?** to see how the first build and selected result performed in four 30-second replays. The report lists only the changed sockets, purchases and items. A result without a verified gain keeps its existing setup.

If a proposed curse consumes too much Mana to start the fight, YAP first tries cheaper supports. If the curse still prevents every attack, YAP can try the same build without that optional opener. The comparison explains the change and reports how many attacks became possible. Required skills stay in the plan.

For a new Poison Assassin, an eligible target dagger can supply its unmodified Physical range and base attack interval. The estimate uses the minimum attack speed roll on target equipment and excludes conditional Ambush armour breaks. These assumptions stay in the preview. Owned gear uses your actual entries. Check the displayed ranges and attack time in Combat once the character has the weapon.

Under **Compare versions**, choose another version and open **Changes from…** to see how it differs from the first. When allies contribute, **Damage subtotal** includes the sources measured on both versions. **Player damage** isolates your contribution. A change to an option on the same Ascendancy node shows both choices.

Two versions can wear the same required unique. For example, **Standard** can keep the original tree priorities while the **Blackbraid** version gives Armour more weight.

- **Use results so far** stops the calculation and opens the verified results. Review the build before deciding whether to save. An SSF direction that needs an unowned drop stays preview-only.
- **Cancel search** discards the results and keeps the draft open. **Change plan** returns to editing after the search finishes.
- Leave the page and return from **My builds** or reload the search URL. The latest search belongs to your account. Finished results stay in server memory for 30 minutes or until you save, discard them, start another search or restart the server. An unsaved search never appears in shared guides.

The search uses your original tree version and checks the active stash again on return and before saving. Changing seasons invalidates a search even if you have closed the page. Item edits affect searches that use your collection. **Resume draft** restores your choices so you can generate a fresh tree. A dropped connection can recover the current page’s last accepted draft for up to 24 hours, even if a newer tree has since arrived.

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

Owned copies must meet the target level. When three companion types or all hit damage for poison are out of reach, the planner can offer two types or ordinary poison stacks. You can inspect the first tree while YAP checks the alternative against your required items, skills and pins. Once the check finishes, **Use results so far** opens the results. Choosing the alternative starts its own search, which you can reopen from **My builds**.

## Choosing a main skill and an Ascendancy

Require skills in any order. If you require both a companion and an attack, your play style tells YAP which one should lead. When a buff, movement skill or curse sets up an attack, the attack drives the tree. Independent damage skills can give separate directions. A sequence keeps its producers together. Choose **Mechanic or combo** to fix the focus. For a hybrid, combine different kinds of skills or use a skill with a supporting Ascendancy effect. Use **Area attacks** for attacks like Blade Vortex or Flame Breath that lack the Melee and Projectile tags.

- **Warrior → Titan → Area attacks** with **Toxic Domain** as the only required skill lets you explore what triggers Toxic Pustule. Leave the weapon open. Compare a bow or crossbow follow-up, then use **Compare versions** to inspect alternative gear. Open **Why these passives?** to see how Hulking Form affects small passives.
- **Mercenary → Tactician → Ranged attacks** with **Gas Arrow** and **Explosive Shot** can use a bow for setup and a crossbow for detonation. Switch between **Set I · Setup** and **Set II · Follow-up** to inspect their separate passives. Check the [timing assumptions](explore-mechanics.md#two-weapons-two-jobs) before relying on the cloud surviving a swap.
- **Druid → Shaman → Melee → Talisman → Werewolf** with Cold can lead with Lunar Assault. Compare Pounce marking an enemy before Cross Slash. Check the explanation for Apocalypse to see how to build Glory.
- **Druid → Oracle → Spellcasting** with Fire can channel Volcano alone with a wand or use a talisman to trigger eruptions with Rolling Magma as a Wyvern or Furious Slam as a Bear. Align Fate requires a compatible spell. Channelling Volcano by itself does not qualify.
- **Shadow → Assassin → Melee → Dagger** with Poison gives you a place to try **Plaguefinger**. Search for the item under **Mechanic or combo** to require all hit damage for poison.
- **Shadow → Assassin → Ranged attacks → Dagger** with a focus on **Whirling Blades** offers a dagger attack from Shroud and a later alternative with Grim Bargain and Eclipse. Choose **Boss without adds** to rule out kill rewards. Whirling Blades fires projectiles. Switch to Melee for Viper Strike.
- **Duelist → Knight → Minions and companions → Summon Squire** requires Esteemed Mentor. Select the Squire’s attack or let the planner suggest one for its level. The Squire is one level below its owner. Its own weapon and attributes determine which gems it can use. See the [official Squire fixes](https://pathofexile2.com/community/post/24252). The companion target goes into Notes and the private loadout. Its weapon never occupies a player slot. Companion gear and final attribute sufficiency still need checking in game.
- On **Monk → Acolyte of Chayula → Hybrid → Dagger**, search for **Dreamer’s Wrath** to find **Herald of the Dreamer**. Try Whirling Blades with Blade Vortex, build Decay and consume it on a living enemy. Requiring a utility such as Blink keeps the suggested attack. If you require a bow instead, the planner looks for compatible attacks before narrowing the list.
- On a Deadeye, require **The Flame of Hope** and **Ice Shot**. Compare firing into Blazing Vortex yourself with adding **Mirage Deadeye**. Choose a Projectile Proximity Specialisation to unlock Endless Munitions. See [Weapon sets](explore-weapon-sets.md) for the swap checks.
- You can also pin **Mirage Deadeye** by itself. Try requiring a spear and Lightning Spear, or a crossbow and Permafrost Bolts. Check Notes for a second attack to socket in the Mirage. Combat keeps the Mirage’s observed damage separate and flags attacks whose timing it cannot estimate.
- On **Shadow → Infiltrator**, searching for **Ice Fragments** lets you pin the specific option that grants it. A skill described only by a passive choice stays out of **Mechanic or combo** until its scaling is available.
- Search for **Into the Shadows** in Skills to choose the Stealth variant. The provider becomes a required passive. **Queen’s Procession** additionally requires confirmation of its endgame Ritual unlock. When YAP suggests the swarm for an area build, it also looks for an early attack you can use before the unlock and between sprints.

When an Ascendancy skill needs a way to trigger it, the planner can compare up to four working directions. For example, **Elemental Storm** needs one spell hit that can both crit and deal elemental damage. A physical crit on another spell won’t help a Fireball linked to Controlled Destruction. Check the first step of a boss encounter too. Detonate Dead alone needs a corpse, while a Frostbolt gives Snap a target.

[Grants](../lib/yap/calculations/grants.ex) resolves each provider after class and Ascendancy overrides. A grant can be a target even if a full rotation has yet to be verified. Such a target describes the provider and flags the remaining checks. The planner never places a granted skill in a player gem socket.

[Ascendancy selection](../lib/yap/calculations/ascendancy/selection.ex) uses a separate allowance. **Plan a character** and **Complete tree** aim to spend all eight points, or the smaller number you chose. **Connect pins** buys the requested path. The planner compares connected branches, including branches behind free entrances and reviewed choices. It honours your pins and exclusions. A grant of an extra ordinary passive point can fund the last node on a required path.

You can pin up to eight passives. Your choices take priority when saving goals. For example, with seven pins a Knight can keep the Squire grant as the eighth target and leave the optional Strength transfer out. If you already pinned eight, the grant can still appear on the saved tree.

The planner prioritises the character’s interactions or your chosen tree goals. It can spend remaining points on a conditional benefit. Open **Why these passives?** to see the required trigger. If none of the selected notables has a confirmed effect for this setup, the heading reads **Unconfirmed effects**. Conditional effects add no assumed damage. With empty hands the planner can consider the intended skill. Once you choose a weapon, recommendations check its compatibility at the target level. The combat check requires a usable weapon for weapon-specific skills.

You may see points left if an explicit restriction, unavailable choice or an unverified effect prevents a safe path. For example, with Chaos Inoculation pinned, the planner cannot assume you can pay Sanguimancy’s Life costs. A measured objective also protects equipment requirements and its calculated result.

### Comparing a weapon with its prerequisites

Try **Huntress → Spirit Walker → Minions and companions**, level 90. Leave the weapon, skill and item choices blank. In **Compare versions**, compare the three-companion route using Treefingers with the one using Giant’s Blood on the tree. Open **Companion attacks** to see how much the main hand adds per attack, the Strength it needs and when a Mark helps. The comparison shows how spending points on Strength changes Life. Both routes still need enough Spirit for the actual beast.

Exclude the main weapon to try a different one. Exclude the sceptre to try fewer companion types. In self-found mode, unowned uniques are possible upgrades. Turn on owned items and enter the ranges displayed on your weapon to use your own rolls. Unowned targets use a plain base or a reviewed minimum roll without quality. An owned weapon with missing damage has no measured gain. The [worked comparison](explore-mechanics.md#main-hand-damage-for-companions) explains what the numbers include.

### Checking a direction

Leave the focus and required skills blank to let the server look for [interactions with the chosen Ascendancy](explore-mechanics.md). For example, a **Huntress → Ritualist → Area attacks** search can identify a sprint trigger. Leave **Plan with the endgame Ritual unlock** unchecked until you intend to plan for that unlock. If the required item is excluded, the interaction is omitted.

Open [Combat check](explore-interactions.md) to test supported interactions before saving. Changing the example leaves the generated tree alone. To generate a tree with different priorities, change **Encounter** in the planner and search again.

The preview uses proposed gear and any matching owned copies you included. Saving keeps proposed pieces as Gear targets. Only owned copies enter the private equipment slots. **Explore → Equipment** checks those actual slots, so a saved character may still need a weapon or a unique to reproduce the preview.

## Current coverage

[CharacterPlan](../lib/yap/explore/character_plan.ex) searches and validates on the server. [Directions](../lib/yap/explore/character_plan/directions.ex) supplies starting skills and priorities for the installed classes. The equipment shortlist is bounded. The search does not rank different skill combinations by theoretical damage or claim an optimal solution.

[Searches](../lib/yap/explore/character_plan/searches.ex) runs one background search at a time on a single server with up to three calculation workers. It queues up to eight other accounts and leaves the foreground route search available. LiveView follows account-specific PubSub notifications. Each search can run for up to five minutes after it starts. A direction stops sooner if it runs out of alternatives or goes 240 passes without a verified improvement.

For each direction the solver tries different branches, then compares sets of clusters sharing travel. Short trees can move straight to cluster comparisons once the local options run out. The [cluster calculation](../lib/yap/calculations/cluster_budget.ex) finds the highest-scoring combination among the paths under consideration. Other paths through the passive tree can still be better. Periodically YAP keeps a sample of valuable nodes, adds new destinations and rebuilds the connections from the class start. This lets several clusters change together.

Each replacement keeps the skills, equipment and Ascendancy purchases and must pass the character checks again. Ordinarily it must improve the weighted priorities. For a supported attack on one set, a better replay can outweigh a lower score on automatically suggested priorities. It must preserve the weighted score of your explicit choices, the passive point spend and the measured defences. When a spell costs Life, YAP protects the lowest Life reached during the fight even if the spell’s damage is unknown. The tree check counter includes repeat evaluations in different passes.

- **Poison Assassin** can stack ordinary poison, plan around Plaguefinger and elemental hits, or convert to Necrotic Poison. Conversion is conditional. Plaguefinger changes damage eligibility. It does not add elemental damage to a weapon.
- **Spirit Walker** can plan two types with Trusted Kinship or three with Sylvan’s Effigy. Type permission is distinct from reservation and from the number of creatures summoned. Tame Beast can have an unknown cost. An optional Ascendancy purchase must give way to a requested path.
- **Screamcatcher** blocks elemental damage. The planner suggests physical spells in place of its default elemental spells. Pinning Blackflame Covenant keeps the fire spell options that convert fire damage to chaos. If you request an elemental spell directly, the preview explains the restriction and keeps your choice.
- [Reviewed skill sequences](explore-skill-synergies.md) work across classes. Choosing **Twister** offers close, ranged, fire and parry setups. Each includes the skills that produce the required effects. Open **How to play** for the order, cost and conditions. The instructions are saved in Notes.
- Other starting directions use skill tags, catalogue recommendations and verified weapon and support compatibility. They do not prove a rotation, uptime, damage or access to every gem tier. Skills needing another active skill socketed inside them are outside the editor's skill model.
- A single-set plan uses Set I. [Two-set plans](explore-mechanics.md#two-weapons-two-jobs) assign each skill to its working weapon set and keep separate passive branches where appropriate. The server checks supported hand rules, attributes and level requirements. Generic slot priorities provide no assumed numerical bonuses.
- Saving rechecks the proposal against its pinned data and any selected private inventory. The private equipment loadout, goals and rules are written in the same transaction. Source builds and real equipment records are unchanged.

## Skills and supports

Set **Supports per skill** from one to five. This is the most you want on each skill in the finished build. Each row shows the role of the skill, its weapon set where relevant and how many sockets it uses. You can still add or change links in Skills after saving.

For example, try **Monk → Acolyte of Chayula → Melee** without a focus. A compatible attack can build Decay with Herald of Chayula. The planner can add that interaction to an attack that already has a setup of its own. Look for the provider in Ascendancy and the activation and payoff in **How to play**. Herald of the Dreamer grants the ability, so you don't have to find a separate gem for it.

Compare Bloodied Blade at three and four supports in Trade. Uhtred’s Augury grants extra levels with exactly two other supports. The fourth socket can replace it along with adding a new effect. The planner skips these exact-count Lineage gems in solo self-found mode and in earlier milestones.

Ordinary supports can change too. Against packs on 1.0.1, Siege Ballista with three supports favours Magnified Area II. With four, the combination of Prolonged Duration II and Hardy Totems II can replace that area bonus and give the totem more time and Life.

Choosing a weapon can change both the curse and the supports. For example, a dagger with only fire damage needs a way to make that damage count toward poison before YAP will choose poison supports. An effect such as Plaguefinger can make that possible. A support that favours fire at the expense of cold or lightning also needs a suitable damage mix.

Required links come first. The planner checks the other sockets for useful effects on that skill, including how the group changes its cost. A curse or a persistent buff can have fewer useful options than an attack. YAP skips optional supports that reserve extra Spirit and leaves sockets open when it cannot justify another link. Check your actual unlocks, gem attributes, Spirit and ability to sustain the cost in game. The comparison covers only the sources described in [Damage by source](explore-combat.md).

## Plan progression

Choose **Plan progression** on a direction to preview early skills, interim gear and passive purchases before saving. Keep any combination of the suggested stages as [editable milestones](explore-progression.md). You can also add them later in Explore. The direction remains your build’s editable destination.
