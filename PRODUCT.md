# YAP · Yet Another Planner

<!-- impeccable:product-schema 1 -->

## Platform

Web, for browser windows at least 768 CSS pixels wide. Smaller windows show a single notice asking the player to widen the window or use a larger screen. Preserve work across resizing.

## Users

Path of Exile 2 players comparing routes through the passive tree, building from a class start or exploring an example.

## Product purpose

Let players see an entire path and its cost before committing points. Preserve the playable context of each saved plan when GGG revises the tree.

## Capabilities and constraints

My stash is a private inventory for signed-in players, available without a build. Show owned copies across Gear versions with artwork, recorded values, missing measurements and the builds and weapon sets using each one. Let players search the catalogue or paste an item for review. Editing a shared copy changes it everywhere. Duplicating creates a spare. Require confirmation before releasing or deleting equipment.

The active stash supplies new account builds. Existing builds keep their stash across season changes. Let players view and reactivate archives, transfer a season to Standard or wipe its equipment. Default to keeping an archive. Show the affected builds and assignments before confirming. Recheck the preview under lock, require the stash name for wipes and preserve exact Gear versions, guide content, private preferences and shares.

Explore is private to the owner of a saved account build. Players record real items once per compatible Gear version, mark spares, and equip them separately on each build. They can preview a swap across weapon sets at any milestone. Show known effects, missing requirements, and interactions separately. Treat missing values as unknown. Keep owned items and calculation logic out of public guides, downloads, and browser storage.

Explore starts from the active snapshot. Players can generate a complete tree for a target level or connect required passives. They set priorities, exclude passives and save named goals privately on each build. Use travel choices to meet equipment requirements across weapon sets while preserving the preferred attribute where possible. Compare additions, refunds, Ascendancy decisions and known effects on each set. Explain the trade-offs and limits of the search. After previewing a tree, players can save a private copy, insert a milestone anywhere in the guide or confirm replacement of the current tree.

Explore’s Improve view answers “With my current build and the items I own, what should I change to improve damage or life?” Compare keeping the build unchanged with affordable passive changes, single item swaps and pairs at the same level. Let the player cap refunds and set a minimum life for every weapon set. Show the effect of each change in isolation, the combined gain, losses and missing inputs. Recommend a change only when the server can verify the improvement. Equipment changes require a private copy. Keep suggestions requiring one new unique separate and preview-only.

Item rules belong to a private build. Players can require exact items on the selected set or exclude every copy of a unique or base, including owned copies. Keep actual equipment visible and explain any conflict. Solo self-found players can preview an unowned unique as an optional drop. A saved list adds exclusions to another build without linking the two. Ask players to review item identities that cannot be matched across exports.

Signed-in players can also plan a character without owning any gear. For generated directions, ask for a class, Ascendancy and play style. Honor the player’s chosen weapon and shapeshift form. Let them set a preferred damage type, encounter, level and item rules. Offer a single searchable place for optional skill sequences, mechanics, required skills, passives and priorities. Show the real allocation, linked supports, Gear targets and what still needs checking. Matching real items are opt-in. Save a chosen direction as a new private build. Keep the draft and inventory out of shared guides.

Let a player leave a character search running and return through My builds. Show the first verified tree as soon as it is ready, keep it inspectable as better routes emerge and explain the trade-offs in passive bonuses. Report actual progress. Let the player finish early or cancel without saving a build.

Guests keep plans on their device. Signed-in players can keep private revisions in PostgreSQL. The planner supports choice passives, conditional unlocks and separate weapon sets. Players build with the full passive allowance. They can search skill and Spirit gems, link supports and assign skills to weapon sets. Gear lets them choose an item per slot, rank desired stats and suggest an interim item. Named milestones capture passives, skills and gear together. Players can preview any milestone and restore it in one undoable edit.

Notes combines a build overview and milestone instructions in one scrolling guide. Authors can replace a milestone’s tree, skills and gear after a short comparison. Its title, position and instructions stay intact. Undo restores the previous snapshot.

Players can share a read-only snapshot pinned to its saved revision, game tree, gem and gear data. Recipients can explore all milestones and save an independent copy. Players can download a local game file with inventory guidance for one saved snapshot after reviewing any limitations. Notes are private by default. Share can include the full guide. Game downloads can include the overview and the selected milestone’s instructions. Only expose implemented actions.

Discover starts with the mechanic a player wants on a snapshot and weapon set. Show the sources and trade-offs, what the build already permits and which requirements are blocked or unverified. Keep hypothetical trials separate from owned equipment and pins separate from allocated passives.

In Weapon sets, let players assign jobs, protect one ability across all sets and review changes to skills, item grants, reservations and shared or specialised passives. Explain the cost of switching. Require a private copy for changes spanning multiple parts of a build. Keep unverified persistence and unowned targets explicit.

In Combat, compare two setups against the same target, level and incoming hits. Let players change assumptions before committing to a route or equipment proposal. Separate the damage of player attacks, triggered effects and allies. Show the cost of setup and the limits of each estimate. Keep observations private and out of shared builds.

In Discover, Skill synergies shows how to play a combination against packs or a boss without adds. Show the sequence, how each support helps, what might stop it and a simpler fallback. Preview additive socket changes and save them in a private copy without editing the original. Improve can point to a relevant skill option for that snapshot and weapon set. Keep these options separate from measured gains.

In Plan a character, let players build around a skill sequence on any compatible class. Keep personally required skills separate from suggested skills. Include the order of play, conditions and linked supports in the preview and the guide.

Let players compare their current tree, a direct swap and replans with and without the chosen item under the same goals and allowances. Show what an owned alternative could achieve. A private copy may include a Gear target and references to existing items. Replacing the current tree requires confirmation, preserves the equipment and guide, and supports Undo.

## Accessibility

Support keyboard and touch, searchable node names and effects, connected neighbours, explicit actions and reduced motion. Indicate focus through subtle backgrounds and border highlights. Keep navigation independent of editing.
