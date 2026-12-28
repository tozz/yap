# Explore · Weapon sets

**Can I switch from clearing a pack to fighting a boss without losing something the build depends on?**

Open an account build and choose **Explore → Weapon sets**. Select the current tree or a milestone, then the set you want to change. The comparison uses private equipment and the snapshot’s sockets, linked supports, passives and grants. An empty hand stays empty even if Gear has a target for it.

1. Choose a job for each set. The first two start on **Clear packs** and **Lone boss**. Manifold Master adds **Set up** for set III. **Build goals** uses the saved Routes priorities alone. **Stay alive** also weights defensive clusters.
2. Choose a skill, permission or combination to **Keep on every set**. Check the names under **Lose** and **Gain** for each direction. A skill can stay socketed but become unavailable. Blink and other global reservations count on each set.
3. Preview a combination, an owned item, a change to a skill’s sets or **Plan shared and set passives**. The preview lists changes to the chosen set and side effects on the others. A required item must work on the selected set. Equipment excluded in Item rules cannot stay equipped on any set.
4. Save a private copy when the requirements are satisfied. This keeps the original build and its notes and promotes the chosen snapshot on the copy. A real swap references the existing item. An unowned Gear target stays hypothetical. Solo self-found players can preview an unowned unique and save the setup after they find it.

Jobs and the protection are working settings for this visit. A change to equipment that removes a grant clears an obsolete protection. Reopening the copy recalculates its active skills from its actual equipment.

Copies of the same item keep their labels across Equipment, Discover, Weapon sets and Combat. A required weapon gets priority among compatible spares. If the proposed weapon would displace an off-hand guide target, review the warning before saving. A compatible interim item stays on the copied guide.

Before saving, choose **Compare combat** to [test the proposed setup](explore-combat.md) against a lone boss or fresh pack targets. A combination that relies on swapping remains conditional. The comparison only credits actions that work on the selected set.

## Find a sequence

The server [checks effect data](../lib/yap/calculations/chains.ex) against the build’s pinned exports. It works back from a payoff to the events it consumes. Attack eligibility depends on the active skill part, the equipped hand and linked supports. The shortlist includes eligible attacks you have socketed. The [character planner](explore-new-character.md) can also build toward these sequences from an empty tree.

### Acolyte of Chayula

Choose **Herald of the Dreamer** or start from an existing Acolyte. **Whirling Blades** offers a dagger path to [Dreamer’s Wrath](https://poe2db.tw/us/Herald_of_Chayula). The passive grants the Herald and its active follow-up. Land non-Herald attack hits on the same living enemy. Consume its Decay before the kill. The explosion cannot replenish the Decay it just consumed. Count only attacks that land. Shade retaliation and a conditional leap to a corpse cannot supply a reliable opening hit on a lone boss.

Try changing the attack. **Ethereal Knives** needs its normal form outside Stealth. **Shadow Assault** and **Shadow Extraction** distinguish player hits from Shade hits. **Oil Barrage** uses a talisman. Carrying Decay between sets remains unverified.

**Impale → Blade Vortex → Dreamer's Wrath** adds Whirling Blades and Blade Vortex on one set. Try [a short channel after the first throw](explore-combat.md#add-blade-vortex) and compare the extra contacts with the time they cost.

### The Flame of Hope

Require **The Flame of Hope** and **Ice Shot** on a Ranger. The bow grants [Blazing Vortex](https://poe2db.tw/us/Blazing_Vortex) and restricts damage to fire. Shoot into the vortex and check which projectiles actually connect. The first three interceptions can produce copies. Returning projectiles cannot be copied. An arrow, thrown spear or loaded bolt in another set is an experiment only. YAP leaves vortex persistence across that swap unverified.

Deadeye can connect [Mirage Deadeye](https://poe2db.tw/us/Mirage_Deadeye). Protecting the grant requires a player projectile to trigger it on every set. The Mirage has a separate socket for its own attack and cannot consume charges. The character planner leaves Projectile Proximity Specialisation to you. Choose its distance variant explicitly to open the path to Endless Munitions.

### Spirit Walker

Start with The Natural Order, Easy Going, Trusted Kinship, Wolf Pack in both sets and Tame Beast in set I. Fit Sylvan’s Effigy in one hand in set I. Compare dropping Trusted Kinship, keeping it, and using a spare Yriel’s Fostering. Check both sets after each change.

| Question | What to check |
| --- | --- |
| Can I keep two types in both sets? | Trusted Kinship is shared. A wearable body armour affects both sets. The sceptre grants its permission only in a set that equips it. |
| Can I keep a third type? | Two permissions for two types still allow two. The Effigy permits different types. The Natural Order still caps unique tamed beasts at one. |
| Can I pay for them? | Wolf Pack lists 60 base Spirit. Tame Beast has no fixed amount in this export. Check the captured beast, support reservations, equipment Spirit and both sides of Kinship’s efficiency change. Leave final affordability unresolved until those inputs are known. |
| What happens on a swap? | The Effigy grants Discipline and Azmerian Wolf. Even without a companion gem, the wolf can guide branch planning and appear in Combat on the set that equips the sceptre. Persistence and resummoning after a swap remain unverified. |
| Could a mount help? | Rhoa Mount lists 100 base Spirit. Its description requires a Bow or Spear to ride. The unmounted companion is a separate state. A generic weapon check cannot establish rideability. |

One reproducible decision is in [the comparison tests](../test/yap/explore/comparison_test.exs). At level 62 with zero campaign points and pins on The Natural Order and Easy Going, a DEX travel choice can become INT. The Effigy then meets its 12 INT requirement. Refunding Trusted Kinship cuts the shared route from 24 to 23 points but leaves the other set without its second type. Keeping the keystone preserves the permission and its reservation trade-off. An owned Yriel’s Fostering can cover both sets at 23 points in that example.

### Poison Assassin

Begin with a dagger set using Viper Strike. Give the first set the job of clearing packs and use the second against an isolated target. Hold the tree and all shared equipment constant for the first check.

- **Herald of Plague** lists 30 base Spirit. It spreads poison on killing a poisoned enemy and can Hinder nearby enemies. A lone target without adds supplies no nearby victims for the spread. Treat the effect as conditional utility. The reviewed example has `base_deal_no_damage = 1`.
- **Deadly Herald** adds 20 base Spirit and modifies damage dealt by the supported skill. It passes the link checks for Herald of Plague. A legal link alone gives no evidence that it improves the poison being spread. Show the reservation and withhold a damage recommendation.
- **Splinter of Lorrata** supplies Necrotic Poison with the spear. Switching the dagger to the spear can disable Viper Strike. Compare the bare swap with keeping Viper Strike on the dagger set. The separate option preserves the skill’s existing supports.
- **Lethal Venom** changes the behavior of ordinary poison across sets. It conflicts with repeated ordinary poisons. A second pair of weapons cannot bypass that restriction. Use Routes to compare a tree that refunds it.

## How points and safeguards work

[Branch planning](../lib/yap/explore/weapon_sets/specialize.ex) compares shared purchases with split branches. New shared pins count towards **Points to plan**. The total is the shared passive spend plus the largest paid weapon branch. Ascendancy points have a separate allowance. Existing weapon branches stay in place. On a full tree the search can try refunding up to six unpinned shared endpoints. It protects attribute choices, grants and required sockets. A newly pinned keystone can rule out a goal before the server prices the remaining paths.

The search is bounded. An unsuccessful search can miss a valid combination. A guide item cannot hide an excluded hand or satisfy an owned requirement. Previewing a change never equips it. The server verifies the owner, build and equipment versions, goals and selected proposal again inside the save transaction.

The [set tests](../test/yap/explore/weapon_sets_test.exs), [character tests](../test/yap/explore/chain_plan_test.exs) and [LiveView checks](../test/yap_web/live/set_planner_test.exs) cover both reviewed releases, one to three active weapon branches, linked skills, Spirit, grants, ownership and stale previews.
