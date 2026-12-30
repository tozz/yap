# From first skills to a finished build

## Preview a guide

- **New build** — choose **My builds → Plan a character**, find directions, select one and open **Plan progression**. Pick a private build name and the milestones to include. Saving creates the destination and the selected stages together. A direction that still needs a drop in Solo self-found stays preview-only.
- **Existing build** — open **Explore → Progression** and choose the current tree or a saved milestone as the destination. Select stages, edit their titles and choose the insertion point. **Undo** reverses the batch. Your equipped items, destination and earlier notes stay intact.

Open a stage to see what to buy, which links to use, what to look for on gear and how to play. Inspect the map by weapon set. Skipping a stage updates the comparison against the last included stage or the actual preceding milestone. Check **Next in order** when there is already a milestone after the insertion point. Switching the destination does not reorder the build.

Each saved stage is an ordinary milestone. Edit it in the planner, including its Notes. Levels are suggestions in the guide. You can call a stage “Act 2” or “Before the bow” and spend points freely.

While Explore stays open, each destination remembers your selected stage, weapon set, titles, checkboxes and insertion point. When comparing directions for a new character, each direction keeps its own draft. If another build updates the same stash just as you save or undo, YAP can ask you to retry. Check the refreshed preview first. Changes to the build, equipment or item rules can invalidate a preview.

## How suggestions work

The server uses the saved tree, gem and gear catalogues. It works back from the target and then grows connected allocations forward. Required passives, granted skills, Ascendancy effects and your goal weights influence which paths open first. Each step must fit its own allowance, including weapon specialisation. Earlier purchases usually carry forward.

| Typical stage | Approximate level | Campaign points | Ascendancy points | Supports per skill | Support tier up to |
| --- | ---: | ---: | ---: | ---: | ---: |
| First skills | 12 | 0 | 0 | 1 | 2 |
| First Ascendancy | 36 | 6 | 2 | 2 | 3 |
| Before the final gear | 68 | 16 | 4 | 3 | 4 |

Lower destination levels and smaller allowances reduce these estimates. Empty, duplicate or unnecessary stages can disappear. Adjust the guide for actual quests, trials, sockets and drops.

When planning a new character, each stage picks its own support group within the available tiers and your **Supports per skill** limit. A different combination can win when another socket opens or the build gains a new trigger. For example, the Twister parry route uses Frenzied Riposte to generate a charge at one socket and adds Lunar Bombardment at two. Earlier stages check which actions work without the final gear and Ascendancy. If a third companion has to wait for Sylvan’s Effigy, the planner picks supports again for the attack and the two available companions.

When you generate stages from a saved build, the planner works from your chosen links. It can use a lower tier of the same family and checks combinations together, including when one support makes another legal. Both workflows skip Lineage supports in interim stages.

Earlier gear priorities assume no unique drops or private rolls. The planner checks weapons and skill conditions per active set. Spirit totals can include variable costs, especially Tame Beast. Check actual reservation in game. Missing skills, excluded gear and over-budget destinations are flagged where relevant. A tree with no main skill may only produce a passive path.

Check the play instructions before replacing an early attack. For example, a Combo skill may need a separate Strike, Frenzied Riposte needs a source of Parry, and Snap can target a Frostbolt on the same set. A skill that needs a corpse or stored fuel may keep an earlier opener. When the first support cannot work yet, YAP tries the other links you chose.

## Four examples

- **Poison Assassin** — start with physical damage for Viper Strike. Keep a mixed dagger for a comparison with Plaguefinger. Lethal Venom changes how you reapply poison.
- **Spirit Walker** — Trusted Kinship can bridge the wait for Sylvan’s Effigy. A temporary route must add a second usable companion type and cost at most eight extra purchases. Check the refunds on the destination and allow for Spirit before adding another type.
- **Monk** — Herald of the Dreamer can unlock Herald of Chayula. The dagger path checks for an Impale source before suggesting Blade Vortex. A tree with the grant alone gets suggested skills for the earlier stages and keeps the original destination.
- **Flame of Hope Deadeye** — start with a bow and a usable attack such as Lightning Arrow. Review the change to Ice Shot and the final bow before switching.

Private equipment stays in the player's stash. The server regenerates the proposed stages when saving and rejects stale inputs. A private item copy never becomes part of a shared milestone.

## Check a transition

1. In **Explore → Equipment**, enter your character level and equip the copies you are wearing. For Viper Strike, enter its gem level and the damage ranges displayed on your dagger. Add alternatives to **My stash** as spares.
2. Open **Progression → Check transition**. With no milestones, this checks a gear change on the current build. With milestones, choose **From**, **To** and a destination weapon set. Pick the same snapshot twice to isolate items. Starting from a milestone initially selects the following milestone or the current build.
3. Check the recommendation, then compare the starting setup, destination with your current equipment, each proposed item alone and the pair together. Expand the point totals to see the exact changes. Identical passives with the same effect share a count. Hover for details or Alt-click to pin them.
4. Read the other weapon sets before changing anything. When Spirit is required, enter **Total Spirit** and **Total reserved** after modifiers for each affected set. Use the actual cost of your beast and linked supports. A known gear bonus is only part of the total. These readings belong to this preview and clear when its inputs change.

**Review equipment** and **Review weapon sets** open the destination. Return through **Progression → Check transition** to revisit the same pair. You decide which items to equip and which milestone to use. The check itself saves nothing.

### When to switch

For the example level 90 Assassin with rank 15 Viper Strike, compare the proposed glove and dagger swap on the same tree.

| Setup | Opening poison per second |
| --- | ---: |
| Physical dagger, 30–60 physical | 1,249.52 |
| Same dagger with Plaguefinger | 1,249.52 |
| Mixed dagger, 20–40 physical and 30–60 fire | 925.57 |
| Mixed dagger with Plaguefinger | 1,745.36 |

Keep the physical dagger until both pieces are available. The pair improves the first poison by **39.68%** with zero refunds in this example. Sustained damage depends on timing, duration and stacking. If a spare already improves the hit, YAP can suggest that swap now and show a stronger pair for later. Missing damage data, uncertain supports or an unusually high gem rank need verification.

When comparing different milestones, the percentage is measured against **Starting setup**. Compare the item rows with **Destination with current gear** to isolate the equipment change. A stronger pair can still leave you with a weaker first poison if you also lose a support or passive. If the effects of a replaced item are unverified, YAP leaves the percentage out and asks you to review the trade-off.

- **Spirit Walker** can need an Intelligence item alongside Sylvan’s Effigy. The sceptre cannot satisfy its own requirements. Permission for more companion types and enough Spirit to summon them are separate checks. For example, 170 reserved with 153 available leaves a shortfall of 17 on that set.
- **Monk** needs a working Herald source and a compatible attack. For the Blade Vortex combination, check the Impale source and extraction on the same set. A working sequence alone cannot predict a boss burst or how many Decay stacks will be available.
- **Flame of Hope Deadeye** needs the bow and a projectile attack Blazing Vortex can copy. Check the granted skill rank and actual overlap in [Combat](explore-combat.md) before judging damage.

### Scope and limits

Both snapshots use your current equipment level, item rules and the build’s point allowances. Milestone titles do not set a character level. The check counts purchases to refund, including reassignments, and excludes free nodes and automatic overrides. It does not estimate gold cost. Check any guide-only slot such as a charm in game.

The server checks the destination's selected set and re-evaluates all open sets. It considers one or two moves at a time, shortlisting up to six placements for the defining item and twelve supporting alternatives. It can miss combinations in a large stash or a change that requires three items. Essential targets and required items stay binding. Excluded items are unavailable. A missing reviewed unique can be shown with fixed effects only, including as a future drop in Solo self-found.

The comparison can move an item between hands, switch two worn items or use a spare to enable something already equipped. Each physical copy can fill only one slot on a given set. A confirmed level, weapon or attribute conflict blocks a switch. Unverified requirements need a manual check and cannot establish that an item’s bonuses will apply.

Save a pasted copy in **My stash** in another tab to refresh an open check against the same stash. A changed build, season or set of item rules can require reloading. The check uses the saved game data and only shows measured opening poison where the calculation is supported. For other mechanics it reports whether the combination can work and what still needs checking.
