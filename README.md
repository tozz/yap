# YAP · Yet Another Planner

YAP is an independent Path of Exile 2 build planner built with Phoenix LiveView and PostgreSQL. Choose a class or open **Explore Arc Stormweaver**, plan a route on the passive tree, link gems in **Skills** and plan item targets in **Gear**. Save milestones, write a guide in **Notes** or export a snapshot for the game.

Use a browser window at least 768 pixels wide. If you narrow the window, widen it again to return to your work.

## Planning and saving

- Press `/` to search. Enter returns focus to the tree with the blue match rings intact. To inspect a result, click it or choose it with the arrow keys before pressing Enter. Escape closes the list. **Clear search** restores the whole tree.
- On the tree, use the arrow keys to move and Enter to open details. Arrows prefer a connected passive in that direction and can cross a gap to a nearby socket. Moving never spends points.
- Click a passive on the editable tree to allocate its path or refund it. A route that needs a choice opens the options first. If a refund affects other passives, review the branch before confirming. Shared builds, milestone previews and Explore maps stay read-only.
- Hover a skill, support or passive to read its effects. **Alt-click** (Option-click on Mac) pins the details without activating the control. Alt-click the same target again or press Escape to close. Search results still open details when clicked.
- Choose **STR**, **DEX** or **INT** in the sidebar for new travel nodes. The default starts with the class’s highest base attribute and is remembered per build in this browser. Click an allocated travel node to switch just that node or choose **Refund**. **Review refund** lists dependent nodes. **Ctrl-click** or **Cmd-click** still takes the direct allocation or refund shortcut, including on travel nodes, with branch confirmation.
- In node details, expand an underlined skill name to read its description. Hover or focus a dotted term to read its definition. Click it to find passives that reference that mechanic, including alternate wordings and references in granted skills. **Other choices at this position** lists passives that share a socket.
- Search for a related action such as **Dreamer's Wrath** to find **Herald of the Dreamer**. The tooltip explains how to consume Decay on a living enemy. Select the passive to read the linked terms and expand **Herald of Chayula** for the full skill description. The action comes with the passive and takes no extra socket.
- Some routes cross one or more choice passives. Pick each effect in the preview, then allocate once. Click the socket again to change a choice or refund. For locked passives, follow **Required passives** to inspect what unlocks them.
- Use **Shared** for the common tree or **I**, **II** and, with Manifold Master, **III** for separate weapon paths. Shared paths stay gold. Set I uses pink-red, II uses bright green and III uses violet. Select a set to see its paths and bonuses alongside Shared. The largest branch reserves points once. Each set can spend up to the campaign and converted point limit, within the remaining budget. Keystones and jewel sockets stay shared. Select a set to add its free Weapon Mastery.
- Drag to pan, pinch or scroll to zoom, and use the crosshairs to frame the allocation. The inspector’s **Passive points** button jumps to your class start. **Ascendancy points** frames the illustrated branch in the middle of the tree.
- Inspecting a search result from another ascendancy temporarily shows that branch. Close the details to return to your chosen ascendancy. Disconnected campaign rewards and item sockets appear on the map when a search matches them.
- A Witch can switch between **Lich** and **Abyssal Lich** with points spent. The 13 replacements share the same sockets and paths. Their icons, descriptions, granted skills and bonuses follow the selected form. Undo restores the previous form.
- Every tree starts with the full passive allowance. Both bundled versions give you 99 points from leveling to 100 and 24 from the campaign, for 123 total. Passives can grant additional points. You also have eight ascendancy points.
- Use Cmd/Ctrl + Z to undo and add Shift to redo. Inspecting, searching, panning and zooming leave the build untouched.
- Guest builds use browser storage on the current origin. Clearing site data removes those builds. After signing in, use **My builds → Copy to account** to preserve a local plan in PostgreSQL.
- Signed-in builds are private by default. The server validates each edit and appends a numbered revision. A stale write prompts the player to save a copy. Retrying an identical acknowledged edit creates no duplicate.
- If a save fails, keep the tab open and retry or choose **Save a copy**. Links and browser history ask before leaving an unsaved draft. If you edit while the copy saves, the earlier copy appears in **My builds** and the editor keeps your newer changes.
- If device storage is full, free up space or undo a large edit before choosing **Retry**. YAP checks for newer changes from other tabs before saving your latest draft.
- If LiveView interrupts an edit to reload the page, the same tab can restore the latest unsaved draft from session storage. YAP checks whether the first pending save already reached storage before retrying later edits. When the browser blocks storage, the planner requests a warning before reloading.
- If a connection drops while saving a copy to your account, retry the same copy in that tab. With session storage available, YAP can recognize the original request even after a reload and avoid creating a duplicate.

## Pathfinder and Oracle

**Traveller’s Wisdom** adds three choices below the Pathfinder’s attributes. Each travel node can give 5% increased Damage, 5% increased Armour, Evasion and Energy Shield, or 5% increased Cost Efficiency in place of its attribute. Choose a default for new paths and shortcuts, or open a single allocated node to change it. Refunding the unlock shows which effects would switch to DEX. Confirming keeps those nodes and their paths. Undo restores the original choices.

**Entwined Realities** lets an Oracle spend one point on an eligible passive inside a connected keystone’s circle. Hover a keystone in Shared to preview its range. Solid circles show active areas. Keystones and jewel sockets still need a connected path. An isolated passive can satisfy a prerequisite, but a path can only continue from it once connected. Removing a circle keeps passives that have another circle or a path supporting them.

## Skills

Open **Skills** beside **Passive tree**. Pick a level 1 suggestion for your class or choose **Browse all gems**. Use **Add skill** or `/` to search by name, group, tag or effect. Filter for **Skill** or **Spirit** gems, preview with the arrow keys and press Enter to add a gem. Escape cancels. Switching views preserves the map position.

- A build has room for nine distinct skills. Expand a row to read its description and Spirit cost where available. Move a row with its arrows or remove it with the trash can. Undo restores the whole row.
- Select an empty socket to link a support. **Suggested** appears when the game data recommends at least one compatible support. Select an occupied socket to replace or remove its support. If another link relies on a type it grants, remove the dependent support first.
- Each skill can have five supports, with one per known family. Lineage supports and supports with a Spirit reservation are limited to one copy each across the build. Compatibility follows the published type rules. Check conditional effects in game, especially when only a minion meets a player-only requirement.
- New skills inherit the selected weapon set. Skills that reserve Spirit across every set, such as Blink, always use **All**. Other skills can use **All**, **I**, **II** or combinations with **III** when Manifold Master is allocated. Reassign skills that need a third set before refunding Manifold Master.

The planner shows gem cutting levels and tiers. It does not simulate equipment requirements, total Spirit usage, triggered skills inside Meta gems or damage.

## Gear

Choose a slot and search by item type, base or unique name. Use the arrow keys to browse results and Enter to choose one. **Save target** makes one undoable edit. **Clear target** leaves the slot unplanned.

- Choose **Any Bow** to leave the base open, or choose a specific base such as **Crude Bow**. Rank up to six priorities. Use the arrows to reorder them. The suggestions come from ordinary modifier pools. A broad type combines suggestions from different bases, so check the final combination in game.
- Mark a unique **Essential** if the build depends on it, or **Upgrade** if it improves the build. **Add interim item** suggests what to use while looking for it. Changing a target also lets you keep the earlier choice as the interim item. It never satisfies an essential requirement.
- Armour, jewellery, belt, flasks and charms are shared. Each weapon set has a main and off hand. Manifold Master adds set III. Review the affected targets before refunding it.
- A target is a recommendation. Pair restrictions, exact rolls, sockets and item bonuses are outside the editor. The sidebar continues to show tree bonuses.

The first milestone shows starting gear. Later previews compare with the preceding milestone. The editable build compares with the last milestone you added or applied with **Use milestone**. For example, going back to Act 4 keeps items first added at 48 points out of the comparison. Clearing a helmet that Act 4 already had still shows **Cleared**. If you delete the comparison milestone, YAP uses its predecessor.

**New**, **Changed** and **Cleared** include changes to priority order, importance and interim items. Select a changed slot to see its previous target, or use **Changes only** to hide unchanged slots. If titles repeat, use the milestone number to identify the comparison.

## Milestones

**Add milestone** saves the current tree, Ascendancy, choices, weapon sets, skills, linked supports and gear targets. Keep editing the same build. The title starts with the spent passive count, such as **33 points**. Choose the pencil to name it **Act 2**, or the trash can to delete it. Use the up and down arrows to move a milestone with its notes. The guide supports up to 100 milestones in any order, including ones with fewer points after a respec.

Open **Milestones** and choose a title to preview that snapshot across the tree, Skills, Gear and Notes. The numbers match the order in Notes and Export, even when titles repeat. Use the arrows to compare snapshots. **Back to build** returns to the latest editable build, including the previous map view and selected weapon set.

- **Use milestone** applies the saved tree, skills and gear to the current build. It keeps the overview and all milestones.
- **Replace** updates one milestone with the current build’s tree, skills and gear. Check **Before** and **After**, then choose **Replace milestone**. The title, position, instructions and all other milestones stay intact. If the milestone already matches, Replace is disabled.

Either change takes one **Undo** to reverse.

## Notes

Open **Notes** beside Gear. Write the build overview and scroll through the milestones in order. Each milestone has its own instructions, even if titles repeat. The overview allows 8,000 characters and each milestone allows 2,000, measured in UTF-16 units.

Typing saves after a short pause or when you leave a field. **Undo** and **Redo** apply to grouped edits. In a text field, keyboard undo uses the browser’s text history. Go **Back to build** to edit while previewing. Deleting a milestone removes its instructions and Undo restores both.

## Sharing a revision

Choose **Share → Create link** after the build saves. In a compact window, open **More → Share**. The dialog identifies the spent points, milestone count, revision and tree. The link only appears after YAP stores the snapshot. Use **Copy link** or select the field and copy it manually.

Device builds are saved in the browser. Gear lookups send search terms, slot and item references to YAP. The full plan is sent when you share a snapshot or copy the build to your account. For account builds, the server publishes the acknowledged revision it has on file. The link includes the saved name, class, allocations, weapon sets, skills, supports, gear targets and milestones. It omits private drafts, previous revisions, account information and the original build ID.

**Include notes** starts unchecked. Select it to share the overview and all milestone instructions. Device builds omit private notes before upload. The server also removes excluded notes before storing a link.

Anyone with the link can explore the snapshot and **Save a copy**. Copies include the current tree, all milestones and any shared notes, even from a preview. Guests save on their device. Signed-in players save to their own account. Sharing the same revision with the same content returns the same link. Sharing with and without notes gives two independent links. Later edits leave both unchanged. Links have no expiry or revocation controls.

## Native game export

Choose **Export build** beside Share or under More on a small screen. Select the current build or a single named milestone, then choose **Download .build**. When you open Export build during a preview, that milestone is selected. Export works locally for saved device builds, account builds and read-only links. It never publishes a link or changes the build.

**Gear hints** shows the recommendations that will appear on inventory slots. The file includes every target in the chosen snapshot, even with **Changes only** active. It keeps priority order, Essential or Upgrade labels and interim items. A snapshot with only Gear can also be exported. A YAP link retains the full guide and artwork.

YAP maps the [inventory IDs](https://github.com/LocalIdentity/poe2-data/blob/main/data/inventories.json) for each hand and ring separately. The [belt row](https://github.com/PraedythXIV/poe2-build-converter/blob/main/ARCHITECTURE.md) uses `Flask1` with `slot_x` 0 for life, 1 for mana and 2–4 for charms. For a unique, the pinned [RePoE ID](https://github.com/repoe-fork/repoe/blob/2eadb162ab0486f3610926c549d9442ab7e53e55/RePoE/parser/poe2/uniques.py) supplies `unique_name`. Renamed items keep their display name in the hint. Shared keys such as Guiding Palm get a text hint with the variant label and a warning in the review. Interim items only appear in the hint. Game-client import remains unverified.

**Include notes** adds the overview to the file’s `description`. For a milestone, it also adds that stage’s instructions. This choice resets when you switch snapshots or reopen Export build and is independent of Share.

The [game's experimental v1 format](https://www.pathofexile.com/developer/docs/game#buildplanner) guides players through a build. Move the file to the game's `BuildPlanner` directory. The file uses the original passive IDs from the pinned export, including when a class replaces the effect. Follow the in-game tips to pick attributes, Traveller’s Wisdom bonuses and other inline effects. Choices with separate child nodes include the child as well. Level ranges are omitted because milestones can have any title.

Shared passives omit `weapon_set`. Sets I and II use 1 and 2, following [existing planner exports](https://github.com/cvenzin/poe2-skilltree/blob/main/docs/weapon-set-support.md). The file includes skill gems and their supports in order. Skill weapon assignments appear as in-game tips because the format has no set field for skills. Lineage gems also get a drop-only reminder.

The inventory has `Weapon3` and `Offhand3` for third-set targets. YAP blocks downloads for Meta gems and set III passive or skill assignments, identifying the affected choices. You can still choose a compatible milestone. Path of Building uses a separate format.

## Tree history

YAP starts with **1.0.0c**, the first non-preview release in the [official export repository](https://github.com/grindinggear/poe2-skilltree-export). A build pins a **commit SHA**. Multiple commits can share a patch name. Each snapshot contains a single graph with the positions, paths, class and ascendancy overrides, effects and granted skills in `passives.json`, along with its matching `skills.webp` icon sheet.

The original two exports have a matching `choices.json` with alternative effects, extra starts, weapon set rules, keystone radii and descriptions from named skill tabs. [The extraction script](scripts/choices.exs) rebuilds them from the corresponding official source files. Newly synced exports contain these fields in the graph. The planner uses tab names and descriptions for inspection and search. It leaves out example gem values that depend on skill level.

YAP derives the Oracle radius from the wording in each export. Applying the [tree distance multiplier](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/blob/dev/src/Data/Misc.lua#L34) to [Path of Building’s base radii](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/blob/dev/src/Modules/Data.lua#L656-L673) gives 966 tree units for Medium in 1.0.0c and 1,260 for Very Large in 1.0.1. The 1.0.1 `keystonesInRadius` records still stop at Medium and omit overlapping keystones. The wider boundary is calculated and has yet to be verified in the game client.

1. The planner migration loads **1.0.0c** and **1.0.1** from [priv/trees](priv/trees) without network access.
2. On startup and every six hours, Phoenix checks upstream in the background. It imports missing revisions newest first and stops at 1.0.0c. Set `YAP_REFRESH_TREES=false` to disable these checks.
3. Run `mix yap.trees.sync` to fetch new commits now. Add `--history` to fill gaps in the supported history. The importer skips malformed exports and missing files, installs the other valid revisions, then reports each rejected commit. A network outage stops the run. Installed snapshots stay available in either case.
4. New builds default to the latest validated export. Players can choose an earlier release. Existing builds reopen on the stored SHA. A missing snapshot offers a retry and never substitutes another tree.
5. **Preview upgrade** compares stable passive IDs across releases and reports removed, renamed and changed passives, including changes to granted skill descriptions and tags. Optional reconnection checks Shared and each weapon set for the current build and its milestones. It adds only the proposed, affordable nodes. **Create updated copy** writes a new build ID. The original remains editable.

Hover definitions are short English summaries of [RePoE’s PoE 2 keywords](https://github.com/repoe-fork/poe2). The planner loads [the local glossary](priv/static/glossary/en.json) alongside the graph. [The generator](scripts/glossary.exs) matches tree releases to separate RePoE revisions, preserves changed definitions for older patches and supplies the missing description for Fists of Stone. To update the glossary, add the new mapping at the top of the list and run `mix run scripts/glossary.exs` after syncing tree history. Unmapped releases use the most recent bundled definitions for known terms. Missing definitions leave linked searches available.

## Gem data and automatic refresh

The migration seeds [two local catalogues](priv/gems) for the bundled patches. [RePoE](https://github.com/repoe-fork/poe2) supplies gem IDs, names, descriptions, tags, recommendations and support requirements. [Path of Building Community](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2) supplies support families and minion exclusions. The importer reads its data files as text. See the [RePoE](priv/static/glossary/LICENSE.txt) and [Path of Building](priv/gems/PATH_OF_BUILDING_LICENSE.txt) notices.

On startup and every six hours, Phoenix checks GGG for trees and RePoE for gem releases matching the first three numbers of each installed patch. Each new gem release imports the matching Path of Building data. The two bundled patches reuse [their pinned support rules](lib/yap/gems/importer.ex) for hotfixes. Later patches look up the matching export. Changes to Path of Building alone do not trigger a new catalogue. If an export is missing or incomplete, Phoenix keeps the last valid data and retries on the next run. A new tree can be used for passives while its first catalogue is pending.

After each check Phoenix fills missing gem artwork, even when the catalogue has not changed. The [icon importer](lib/yap/gems/icon_importer.ex) checks the pinned RePoE file list and reuses unchanged images by their Git blob IDs. For textures missing from that export it looks up the game’s image path on [PoE2DB](https://poe2db.tw/us/Stunforged). Those fallback URLs are unversioned, so YAP reuses the same URL only within a patch and fetches it again for a new patch. Existing assignments stay unchanged.

The importer checks WebP structure and dimensions before saving images. It keeps successful downloads if others fail, then retries missing files on the next run. Open planners retry missing images when the server publishes artwork for their revision, when they reconnect or when you return to Skills.

`YAP_REFRESH_TREES=false` disables the automatic checks for trees, gems, gear and their artwork. `mix yap.trees.sync` runs them all immediately.

The first saved skill pins a catalogue to the build. The build and all its milestones use that revision, even if only one milestone contains skills. The browser reads it from `/gems/:revision`. Upgrade previews compare gems and flag missing or incompatible links before a new copy can be saved.

## Gear and server calculations

The first target pins a Gear revision independently of gems. Current gear and all milestones use that pin until every target is cleared. Upgrade a copy to move to a newer catalogue. Base and type IDs carry over directly. Unique variants must match by game ID and visual identity. A missing item or priority blocks the copy and identifies the affected slot.

The [Gear importer](lib/yap/gear/importer.ex) follows the same startup and six-hour schedule. The [offline seed](priv/gear) covers 1.0.0c and 1.0.1. Each revision combines a RePoE commit, an optional Path of Building item commit and a format version. The importer verifies source files against their Git manifests. It checks for explicitly versioned unique-item exports independently, so late supplements can create a new revision. Unlabelled corrections require a verified source pin. A failed import keeps earlier catalogues available.

- Use `Yap.Gear.latest/0` to pick a revision for a new setup. Pass that exact revision to `Yap.Gear.fetch/1` for every operation on the setup. Use `search/3` and `item/2` for inventory lookups. Keep the kind and ID together. Several distinct uniques have the same name.
- RePoE supplies equipment classes, requirements, base properties, granted skills, implicits, stat ranges and modifier pools. `ordinary_modifiers/2` excludes conditional and special rolls. A listed base or modifier alone cannot establish that an item drops or a particular combination can be crafted.
- PoB supplies current unique-item descriptions, level overrides and implicit counts. The importer reads literal tables as text. It requires an unambiguous family, base and version. Some unique families report a single inventory size across different bases, so matched records use the verified base dimensions. Unmatched and ambiguous records remain available. Treat their effects as unknown.
- `Yap.Gear.Artwork.asset/2` reads a revision and an item's art path. The seed contains 1,153 distinct inventory WebPs. Missing CDN textures return `nil` and retry independently of catalogue updates. A Git blob can be reused across patches. Unversioned CDN assignments are only reused within a patch.

[Yap.Calculations](lib/yap/calculations.ex) prepares a validated tree, milestone, weapon set, passive choices, linked skills and a pinned Gear catalogue. Numeric passives must match the effective game ID and hash after overrides. The bundled RePoE exports include the 13 Abyssal Lich replacements in `ascendancies.json`. Where a class replacement lacks a numeric record, Explore uses the effective tree’s explicit attribute fields and individually reviewed effects. Other effects and description-only choices remain unverified. Raw stat values can include conditions, display flags or skill grants. They cannot be summed as final bonuses.

The gem importer saves per-level values, weapon restrictions and stat conversions separately in `gem_scaling`. The refresher fills installed gem revisions missing their private records. A comparison preloads the selected and passive-granted skills, then runs up to two workers per batch and returns results in candidate order. It uses the build's gem revision or, for a build without sockets, the exact RePoE revision on Gear. Missing skills are reported explicitly.

Keep the catalogue, scaling, formulas, credentials and model calls on the server. Pass only purpose-specific display results to the browser. The calculation input omits build names and notes. The public `/gear/:revision/icons/:file` endpoint serves only versioned WebPs. The planner requests paged results and display details through LiveView. The catalogue itself, calculations and model credentials stay off the client.

Back up `tree_snapshots`, `gem_snapshots`, `gem_scaling`, `gem_icons`, `gem_icon_links`, `gear_snapshots`, `gear_artwork`, `gear_artwork_links`, `equipment_stashes`, `equipment_collections`, `item_exclusion_lists`, builds, revisions and `build_shares` together. Even device builds depend on the server retaining their pinned data. Never replace the content served for an existing revision.

## My stash

Sign in and open **My stash** next to **My builds** or in the planner’s **More** menu. You can record equipment before creating a build. Search by name, nickname, item type, measured bonuses or catalogue effects. Use **+22 life**, **−7% fire** or **level 47** to match a specific value. Filter by slot, type, status or Gear version. A spare has no assignments. **Missing values** finds unrecorded measurements and rolls that need review. Leave unknown bonuses blank and enter zero when you know a bonus is absent.

**Add item** uses the version selected in the filters, the Gear version of the build you came from, or the latest catalogue. Choose a base or unique for a hand, armour or jewellery slot. Same-name bases such as Shrine Sceptre show their granted skill when the export identifies it. You can search for the skill by name.

Copy one item in English from the game. With **My stash** open, press **Ctrl+V** or **⌘V** to review it. You can also paste in **Add item** after choosing a Gear version, or expand **Paste copied item** for a text field. Check the destination season, Gear version and detected values, then choose **Add to stash**. Closing the review discards the draft.

The [reader](lib/yap/stash/paste.ex) checks the base and item class, including known magic prefixes and suffixes. If several variants match, choose one to review the copied values. You can go back and change that choice. It reads supported properties, required level, named damage ranges and flat bonuses, including paired elemental resistances. Review other combined modifiers and grouped elemental damage manually. The crafting item level never supplies the required level. The stash stores only the fields you save.

Selecting a copy shows its measurements, effects and build assignments across weapon sets. Select a build to open its equipment in Explore. **Edit item** updates every assignment to that copy. **Duplicate** creates a separate spare. **Unequip everywhere** asks for confirmation and keeps the item. Only a spare can be removed.

A **Stored assignment** belongs to a previous Gear version or a weapon set the build can no longer use. You can release it without changing the guide. If a third weapon set is available only at a milestone, its link opens that snapshot.

### Seasons

Run `mix ecto.migrate` when upgrading. Existing account builds and equipment start in **Season 1**. Choose **Manage** to rename it. **Standard** is permanent. Viewing another stash leaves the active one unchanged. **Make active** selects the default for new builds. Private build copies, including upgrades and recovery copies, keep their source stash. Explore copies can also carry equipment assignments. Copies of shared or device builds use your active stash.

From the active stash, choose **Manage → Start a new season**, enter a name and review what happens to the previous stash. Expand a build to check each item, nickname, slot, weapon set and Gear version affected.

- **Keep as an archive** is the default. Old builds keep their equipment. Reopen an archive to view or edit it at any time.
- **Transfer to Standard** moves the items and builds together, including spares and older Gear versions. It closes the source stash. Standard keeps each export separate. If the combined total would exceed 300 items for one export, the transfer stops before anything moves.
- **Wipe all items** permanently removes the previous stash’s items and clears equipment assignments across all Gear versions. The builds keep their existing stash and character settings. Enter the exact stash name to confirm.

You can also transfer or wipe a stash separately under **Manage**. Transferring the active stash by itself makes Standard active. Starting a season from Standard always keeps Standard. Changes affect only your private YAP inventory. Game items, guides, milestones, goals, notes, exclusions and published links are unaffected. A Gear catalogue refresh never starts a season.

Open equipment views follow changes made in other tabs. Renaming or archiving a stash preserves an open Explore editor. Changing the items behind a comparison or a character preview can require a refresh before saving.

## Explore a saved build

Sign in, open a saved account build and choose **Explore**. The account route `/builds/:id/explore` checks the owner on mount and again on writes. Explore starts with the selected milestone and weapon set. Private equipment is shared across snapshots of that build so you can check what an earlier character could use. Guide targets, shares, game exports and browser saves never contain the private collection.

Select a slot, search owned items and the pinned catalogue, then enter the actual bonuses including implicits. For Sylvan’s Effigy, enter the Spirit total displayed on the sceptre. Leave unknown rolls blank. Check **If equipped** for changes on each affected set before saving. Keep a spare for later or equip it now. Edits to an item follow it across builds. Each stash can store 300 items per Gear revision. A build follows its guide's Gear pin or its previous equipment pin, then the latest compatible catalogue when neither exists. A stale tab must reload before it can change a collection.

The server checks item levels, attributes, hand conflicts, weapon restrictions and some passive, unique and gem interactions. An item cannot enable itself. Dependencies are evaluated in waves. The [calculation report](lib/yap/calculations/report.ex) marks unverified dependencies as provisional. For example, Smith’s Masterwork excludes unique body armour. A base item stays provisional under that passive because the collection does not record its rarity.

A partial estimate includes only known contributions. If a blank attribute roll could activate another item and change a result, Explore flags that result and identifies the missing roll. For example, Dexterity on a dagger can enable an off-hand weapon that changes the poison estimate. Equipment above your character level cannot activate this way.

### Check what happens during combat

Open **Explore → Combat** to test a 30-second rotation or compare two equipped weapon sets. Choose **Compare combat** on a Weapon sets proposal, a route, an Improve result or a generated character to try it before saving. The [comparison guide](docs/explore-combat.md) starts with Whirling Blades and Dreamer’s Wrath, then covers Blazing Vortex, poison, companions and survival under repeated hits. Missing damage stays unmeasured.

Choose **Find rotations** under **Attack and rotation** to compare timings against a lone boss and fresh packs. **Use timing** opens the sequence in the full comparison. **Save assumptions** remembers your values privately for the equipped setup, stage and weapon set. Changing the character or equipment can invalidate measurements. Resetting the form leaves saved values in place until you save again or choose **Forget**.

Open **Combat check** on a supported plan or in **Explore → Equipment**. Compare **First action**, **Packs** and **Boss without adds**. Use **Adjust assumptions** to try a different attack rate, delay a pickup or remove critical hits. The [combat guide](docs/explore-interactions.md) walks through Whirling Blades, Viper Strike, the Knight and Squire, curses and the Ritualist. Examples use the selected set and stay private. Changing an assumption leaves the build, equipment and route goals untouched.

### Check character and poison estimates

Set **Character level** under **Equipment**. Enter the armour, evasion and energy shield printed at the top of each item, including local modifiers and quality. **How life adds up** breaks down level, Strength, flat bonuses, conversions and percentage modifiers. [Character ratings](lib/yap/calculations/character.ex) use the reviewed [1.0 character constants](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/blob/3efe42db984f3975330d878d5995abb6f4bc3daa/src/Data/Misc.lua#L292-L293) and [conversion order](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/blob/3efe42db984f3975330d878d5995abb6f4bc3daa/src/Modules/CalcDefence.lua#L1334-L1437). Enemy mitigation and effective health are outside these estimates.

Some passives depend on a specific piece. For example, Leather Bound Gauntlets uses the armour on your gloves to grant evasion. Crimson Power uses the energy shield on your body armour to grant life. Enter these local ratings even if your goal is a different stat.

For an Assassin, link **Viper Strike** in Skills, equip a dagger and enter the gem level. Paste English item properties with **Fill damage ranges** or enter the displayed low and high values by type. Check each range before saving. Combined elemental lines without type names need manual entry. Enter all types shown on the weapon. Leaving every type blank means the damage is unknown. Unverified unique daggers cannot establish weapon eligibility. The copied text is discarded.

The [Viper Strike calculation](lib/yap/calculations/viper.ex) separates the [initial stab and Virulent Burst](https://poe2db.tw/us/Viper_Strike) for each hand. **Damage by type** shows what feeds a single [ordinary poison](https://poe2db.tw/us/Poison). Try the same elemental dagger with and without [Plaguefinger](https://poe2db.tw/us/Plaguefinger). A poison on an unpoisoned enemy can differ from one applied while only Necrotic Poison remains. Lethal Venom blocks overlapping ordinary poisons. Capacity, duration and the possible reapplication are shown separately.

These are non-critical, pre-mitigation estimates from the entered weapon, pinned skill data and reviewed effects. Coverage includes Deadly Poison I and II, Swift Affliction I and II, Escalating Poison, Heft, Brutality I and II, and the Pure Brutality restriction. The report flags other supports. It excludes gem quality and requirements, added damage on other items, hit frequency, sustained DPS, reservation costs and crafting.

The [reviewed profiles](lib/yap/calculations/profiles.ex) match exact game identities, bases and effects. Sync logs changes and [validates the installed data](docs/explore-mechanics.md#reviewing-an-export). Run `mix yap.mechanics.coverage --json --details` to see which sources are held for review. Keep earlier contracts when reviewing a new revision. Unreviewed item text never becomes executable rules.

### Improve the selected build

For a [combat comparison](docs/explore-combat.md#use-a-fight-to-compare-upgrades), save the encounter in Combat and choose **Saved combat goal** as your primary goal in Improve or Routes. Explore checks different rotations on each shortlisted setup. Improve can also try one compatible support in a free socket. Save socket and owned item changes on a private copy. Suggestions involving a new unique remain previews.

Open **Explore → Improve** on a saved build or milestone. Choose maximum life, armour, evasion, energy shield, or either Viper Strike poison estimate. Set a limit of 0–10 refunds and, optionally, a minimum life for every weapon set. Changing an existing travel attribute counts as one refund in this search. Set the actual character level in **Equipment**. Complete the relevant item values first, entering zero for a known absent bonus and leaving unknown rolls blank.

You can switch to **Equipment** to fill in missing rolls or review a skill sequence in **Discover** and return to **Improve** with your search settings intact. Settings are separate for each snapshot and weapon set. They reset when you reload, visit Routes or open another Discover topic.

The [local search](lib/yap/calculations/respec.ex) checks nearby branch exchanges at the same shared point spend. It can change travel attributes or take a nearby passive to meet item requirements. It keeps existing Ascendancy purchases, weapon branches, keystones, jewel sockets, special choices and pinned travel attributes. The selected snapshot must already satisfy the saved pins and exclusions in Routes. Weights can break ties. The server checks the resulting equipment, skill weapons, skills granted by passives and equipment, and reviewed mechanics on every set. Companion permissions alone do not verify final Spirit costs.

Choose how much freedom to give the search.

- **Keep equipped** checks passive changes with the equipment already assigned to the build.
- **Try owned items** also checks single swaps and pairs from the private collection. Use zero refunds for equipment alone. Shared slots affect all sets. Hand changes apply to the selected set. Explore can move an item to the other hand or reverse the two hands when both placements are legal. One physical item can belong to two sets but cannot fill both hands of one set.
- **Also try one new unique** adds a separate preview for one unowned, reviewed mechanic source from the pinned export. It can work together with one owned item. No rolls are invented. The hypothetical preview cannot be saved.

The [equipment search](lib/yap/explore/upgrades.ex) checks every eligible single placement. It checks all pairs up to 48 owned placements and samples a spread per slot for larger collections. It keeps candidates for damage types, life minimums, attribute requirements and verified mechanics even when those items are worse alone. It tries nearby passive changes on up to four owned loadouts and two that need a new unique. Two supervised workers share the work. Unsupported unique effects or missing requirements can exclude a swap. Blank values can prevent estimates, and only the selected goal and any requested life minimum must be measurable for a proposal.

For equal results the search favors fewer refunds, fewer item changes and then the saved passive weights. Further ties favor fewer lost or newly uncertain estimates across sets, then more verified life.

Only a measured gain over the unchanged snapshot qualifies. Inspect the individual items, the combined effect, the map and per-set losses before saving. A suggestion to keep the current setup means the bounded search found no verified improvement. Save a private copy from any snapshot to use an owned combination. The copy references the original collection entries and leaves the guide’s Gear targets unchanged. On the current build you can also confirm a passive-only replacement and use **Undo**.

To try the [Poison Assassin example](test/yap/explore/upgrades_test.exs), equip a dagger with 30–60 physical damage and save Plaguefinger and a dagger with 20–40 physical and 30–60 fire damage as spares. Set Viper Strike’s level in Equipment, select **Viper Strike · opening poison** and run **Try owned items** with zero refunds. The comparison shows how a weaker physical hit benefits from the gloves. Raise the refund limit to compare nearby paths with the pair equipped. The same tests check a Spirit Walker who needs Intelligence from another item or a travel change to equip Sylvan’s Effigy.

### Plan a character

Explore can [discover connected mechanics](docs/explore-mechanics.md) from the installed game data. For example, try **Witch → Blood Mage → Spellcasting** with no required skills or items. Compare curse activation and the conditions for the two triggers in **Combat check**. Or try **Warrior → Titan → Area attacks** and [compare two mace setups that let a totem use fresh Jagged Ground](docs/explore-interactions.md#titan-and-jagged-ground).

Run `mix yap.mechanics.coverage` to see which effects Explore can recognize, calculate, recommend or check in combat. Use `--queue` for outstanding work including partially covered sources, `--gaps` for common unknown stats on unmapped sources and `--json --details` for individual effects and changes since the preceding export. Run `mix yap.mechanics.coverage --json --recommendations` to see a planning role or a reason for exclusion for every skill, support and unique in the export. See [the server’s coverage definitions](docs/explore-mechanics.md#what-each-effect-can-do).

Sign in and choose **My builds → Plan a character**, or select a class and tree version in the class picker. Choose an Ascendancy and play style. Pick a weapon and form or let YAP choose. Refine the search with a preferred damage type, encounter, required skills, passives or priorities. Compare versions of each direction. For a weapon swap, inspect the setup and follow-up skills, Gear and passives on their own sets. Check in game that the setup persists through the swap. Save a direction as a new private build, with or without suggested milestones.

Open **Combat check** on a proposed character to [replay the sequence for 30 seconds](docs/explore-mechanics.md#checking-the-generated-sequence). Try **Packs** and **Boss without adds**. Each action spends time and resources, including setup and weapon swaps. Compare the first payoff and how often it repeats under harder conditions. For a Titan, try delaying the totem slam until the ground expires. When YAP can verify only the timing and costs, it leaves damage and version ranking undecided.

**Supports per skill** defaults to five. Try the same direction with three and then four sockets. The planner [reconsiders the whole group](docs/explore-new-character.md#skills-and-supports) each time. The preview shows each skill’s role, its links and the base Spirit reservation.

**Find build directions** runs in the background. Inspect the first verified trees as the search compares other paths and clusters. **Use results so far** ends the search and opens the results for review. **Cancel search** returns to the draft. You can leave and return through **My builds**. The server keeps the latest unsaved search for up to 30 minutes after completion. Restarting the server clears it.

Use **Item rules** in the [character planner](docs/explore-new-character.md) or an existing build’s Explore workspace to exclude unavailable items, require specific pieces and reuse private exclusion lists. **Solo self-found** keeps unowned uniques in optional previews. An exclusion applies even if the collection includes a copy.

Try **Druid → Shaman → Melee → Talisman → Werewolf** with Cold, or **Druid → Oracle → Spellcasting → Talisman → Wyvern** with Fire. For a Poison Assassin choose **Shadow → Assassin → Melee → Dagger**, then search for Plaguefinger under **Mechanic or combo**. For a dagger Monk, try **Acolyte of Chayula → Hybrid → Dagger** against a boss. The [character planner](docs/explore-new-character.md) separates player skills from companion targets and checks the level of each proposed gem.

For a complete example choose **Huntress → Amazon → Ranged attacks → Spear**. Open **Skills, mechanics, passives & priorities** and choose **Mechanic or combo → Twister**. Pick **Packs** or **Boss without adds**, find directions, then select **Ignited Ground**. Expand **How to play** to inspect the four skills, their links and the conditions for the first charge. The planner supplies these skills in addition to your required picks. The numbered instructions are saved to Notes.

The [skill guide](docs/explore-skill-synergies.md) covers reviewed interactions across all ten starting classes. You can try any group with a different class. The encounter affects reviewed sequences and support suggestions. Other directions still use gem tags and catalogue recommendations.

### Plan progression

Choose **Plan progression** on a character direction or open **Explore → Progression** on a saved build. Preview earlier trees, skills, supports, gear priorities and play instructions. Skip a stage to see the revised changes and refunds. Choose titles and where to insert the milestones. The [progression guide](docs/explore-progression.md) explains the planning assumptions and how to keep a build playable while waiting for a unique.

Open **Explore → Progression → Check transition** to compare any two milestones, or keep the same tree to test a change of equipment. See how each item works alone and together, the refunds involved and what happens on other weapon sets. [Check readiness](docs/explore-progression.md#check-a-transition) before switching. Saving an item in **My stash** refreshes an open comparison. The preview leaves your equipment and plan unchanged.

### Discover mechanics

Choose **Explore → Discover** and the outcome you want on a particular snapshot and weapon set. [Reviewed sources](lib/yap/calculations/mechanics/sources.ex) come from that build’s game data. Each equipment suggestion distinguishes an equipped item, an owned copy and a hypothetical item. Choose a copy and hand to inspect the requirements and any new problems across sets. A Gear target can suggest a slot without implying ownership. **Pin in Routes** adds a passive to the working goals.

The default choice favors a worn copy that meets the comparison level and a compatible hand. You can override either choice. A shared item can change what another set can equip. Discover flags new requirements on those sets, including items that now depend on an unverified bonus.

For a Spirit Walker, compare **Two different companions** with **Three different companions**. Trusted Kinship and Yriel’s Fostering grant the same limit. Sylvan’s Effigy allows one of each type. The Natural Order still limits unique tamed beasts to one. The [server checks](lib/yap/calculations/mechanics.ex) distinguish permission, known Spirit and base gem reservations. Final costs and which companions are actually summoned remain unverified.

For a poison Assassin, compare ordinary stacking, all hit damage contributing to poison, and conversion to Necrotic Poison. Lethal Venom blocks ordinary stacking and has a chance to reapply a poison on expiry. Splinter of Lorrata affects the spear’s poisons. Viper Strike needs daggers. Extra capacity on a support is scoped to the supported hit. The first verified case is Escalating Poison linked to Viper Strike. Skills applying Necrotic Poison directly are listed separately.

### Skill synergies

Open **Explore → Discover → Skill synergies** on a saved build. Select a main skill and choose **Packs** or **Boss without adds**. On a Huntress with a spear, try **Twister → Ignited Ground**. The steps show how Combat Frenzy and Pin can supply the charge for Explosive Spear and where to send Twister. **Close range** works without the charge. Viper Strike and Wolf Pack exercise poison and companion rules on the same screen.

The [server](lib/yap/explore/synergies.ex) checks the selected snapshot, weapon set, owned equipment and item rules against [reviewed effects](lib/yap/calculations/synergies/evidence.ex). Compare inputs, socket changes and base reservation. A conditional result still needs a check in game. A blocked setup explains the missing event or conflict. These are play sequences without a sustained damage estimate.

**Preview changes** lists additions and any weapon sets that will share links. **Save private copy** starts from that snapshot and retains the guide and milestones. It omits excluded Gear targets. The original, owned items and saved milestones stay untouched.

On **Improve**, a matching skill on the current weapon set can reveal an extra skill or support to try. **Review skill sequence** opens the exact option in Discover with the same snapshot and weapon set. This suggestion is separate from calculated improvements.

### Compare an item

Select **Compare trees** beside a reviewed item in Discover. [The comparison](lib/yap/explore/comparison.ex) uses the same snapshot, weapon set, level and point allowances in all four views.

| View | What changes |
| --- | --- |
| Starting tree | The selected snapshot with your actual equipment at the comparison level |
| Direct swap | The chosen item and slot, with every passive left in place |
| Replan with item | Adjust the shared tree with the chosen item equipped |
| Replan without | Keep your equipment, removing the tested unique from this set if worn. Try passive alternatives and a relevant spare you own. |

To test **Plaguefinger**, add **Viper Strike** to the selected weapon set in Skills. In **Explore → Equipment**, enter its gem level and the displayed damage ranges for each equipped dagger. Pick **Viper Strike · opening poison** as the primary goal in **Routes**, then choose **Discover → Use all hit damage for poison → Compare trees**.

Compare **Starting tree** with **Direct swap** to isolate the gloves. A physical hit already contributes to poison, so these numbers can match. Then compare the two replans. A passive such as **Bond of the Owl** can add cold damage even with a purely physical dagger. Plaguefinger lets that extra damage contribute to poison. With **Weighted goals**, the same comparison shows opening poison when possible, while the weights still drive the search. Partial estimates omit unverified effects.

Both searches use the saved Routes settings. Each replan uses its own equipment to estimate the selected primary goal. When there are no pins and no tree goal, Explore keeps the existing path where possible and tries travel changes or a branch to meet requirements. A temporary search can try refunding an unpinned conflicting passive or retaining a redundant source for its other effects. It preserves required and excluded sockets and existing weapon branches. The search is bounded. An unsuccessful search can miss a valid combination.

Select a scenario or another path to inspect the tree. **Compare both replans** shows the differences between the two selected alternatives on every set. The map and change list compare the selected scenario with the original snapshot. Reviewed items show which skills they grant or take away. The effects of those skills, including their reservation costs and persistence after a weapon swap, remain unverified.

**Allowed** means the selected set permits that mechanic. Check the equipment warnings beside the replan. For example, Snakebite can allow poison stacking while a bow that grants Avatar of Fire is unusable. Meeting the bow’s Dexterity requirement would activate it and prevent poison damage.

**Save a copy** records the trial item as a Gear target. A real owned copy can be equipped on the new build. A hypothetical item never enters your collection. The without-item copy omits the tested unique in the affected slots and promotes an interim target when available. Moving Sylvan’s Effigy between hands keeps a compatible interim in its old slot. An interim sceptre can move with Effigy to keep the two as alternatives.

**Replace current tree** changes the passives only, with confirmation and Undo. Both save dialogs show the outcome for each weapon set using the items the character will actually wear at the saved level. Expand the passive counts to check individual changes. The original goals stay independent of the temporary search constraints.

### Weapon sets

Open **Explore → Weapon sets**. Give each set a job, choose what to keep on every set and preview the skills, grants and reservations that change when you switch. Try Whirling Blades on an Acolyte of Chayula or Ice Shot with The Flame of Hope. **Plan shared and set passives** uses your saved goals and point limits. Review the proposed changes before saving a private copy. See [the weapon sets guide](docs/explore-weapon-sets.md) for examples and the limits of the search.

### Find a passive route

Choose **Explore → Routes** on a saved build or milestone. New builds open in **Complete tree**. Pick a target level and choose one calculated **Primary goal** or use **Weighted goals** to balance passive bonuses. Switch to **Connect pins** to find paths to specific passives. Select a socket on the map or search by name or effect, then require or exclude it.

**Primary travel nodes** sets the preferred attribute for new +5 choices. Maximum life uses Strength for spare new choices and keeps your saved preference for the other goals. The [travel search](lib/yap/calculations/travel.ex) first tries to meet equipped item requirements on the path itself. It checks each weapon set at the target level, including attributes granted by other wearable items. When two assignments enable the same number of items, it favors weapons your skills need. For example, a Shadow who has enough DEX but needs 5 INT for a Skinning Knife can take one INT choice on the way. The result shows the adjustments.

**Connect pins** keeps the attributes on retained nodes. **Complete tree** can also reassign unpinned shared attributes when new choices alone fall short. Weapon branches and Traveller’s Wisdom effects stay in place by default. Excluding Traveller’s Wisdom converts its special travel choices to the class’s starting attribute on the shared tree and in each weapon set. Existing Ascendancy purchases stay unless excluded.

Explore remembers your latest [goals](lib/yap/explore/goals.ex) privately on each build. This includes the mode, pins, exclusions, travel attribute, allowances, primary goal and weights. Applying a proposal never turns a purchased passive into a pin. When you rebuild a milestone with a different locked Ascendancy, hidden targets stay inactive on the result and remain available on compatible trees. **Reset weights** clears the working weights and keeps the targets.

Use **Goal sets** to save up to 20 named combinations per build. Load a set to work on a copy of its settings. Review and replace the saved set to keep your edits, or delete it without changing your working goals. Goals saved before choosing an Ascendancy can follow the planner’s later choice. A snapshot with an incompatible locked Ascendancy cannot load a conflicting set. Goal edits have their own version and stay out of public guides and game downloads.

The [server search](lib/yap/calculations/routes.ex) accepts up to eight required and sixteen excluded sockets. It tries extending the existing tree, favouring existing purchases, and minimising points from the class start. If an exclusion splits the tree, Extend first tries to reconnect the remaining purchases. [The path search](lib/yap/calculations/paths.ex) compares junctions for two pins and keeps a bounded set of partial trees for larger groups. New keystones and variant choices require explicit goals. The search can miss routes involving special unlocks, radius purchases or unusual weapon connections. An empty result only means no route was found under those constraints. One route search runs per server, with at most two supervised workers. Each proposed build passes the same allocation, skill, Gear and milestone checks as an ordinary save.

Set the **Target level** and **Campaign points** earned for this experiment. They default to the character level saved in Equipment and the tree’s full campaign allowance. The target level applies to both sides of each equipment comparison. The [point pools](lib/yap/builds/allocation.ex) include extra grants, conversions and the largest weapon branch. When the levels differ, the save dialog also checks equipment at your saved character level. Applying a tree leaves that level unchanged.

A [calculated goal](lib/yap/calculations/target.ex) uses the source weapon set and the snapshot’s skills. It ranks the fitted trees at your target level. The search keeps a separate run for the primary goal alone when you add tie-breakers. Only equal calculated outcomes compete on weights after the equipment checks. Switching sets while inspecting a preview keeps its original goal labelled. Edit goals to generate for the other set.

- **Maximum life**, **Armour**, **Evasion** and **Energy shield** use your entered values and reviewed effects. Enter missing rolls to refine partial estimates. If a result depends on an unsupported unique or an item with unknown requirements, Explore marks it provisional and excludes it from ranking. For example, try maximum life on a Spirit Walker with Sylvan’s Effigy and pin any companion passives you want to keep.
- **Viper Strike · opening poison** compares the initial stab against an unpoisoned target. **Viper Strike · poison at limit** compares one opening poison and enough repeats to reach the ordinary cap, assuming they overlap. Both show average damage per second across the equipped daggers. Actual uptime depends on attack frequency and poison duration. The estimates exclude the triggered burst and Necrotic Poison.
- Try a physical dagger, then a fire-heavy dagger with and without Plaguefinger. Elemental attack bonuses can improve the poison estimate when elemental damage contributes. Pin Lethal Venom to cap ordinary poisons at one. **Contributing passives** shows each socket’s gain with gear and other purchases held fixed. Gains can overlap. Refunding a socket can also affect equipment or disconnect other nodes.

Under **Goal weights** or **Tie-breakers**, use **Add a goal** to browse the groups or type a stat. Try **ele dmg**, **ES** or **AoE**. **On this build** suggests up to five verified bonuses from the selected snapshot and weapon set. Pick one with a click, or use the arrow keys and Enter. Goals start at 5. Give each a weight from 1 to 10 or remove it with × or 0. **Fewer refunds** rewards keeping existing purchases. With **Weighted goals** selected, leaving all weights off compares the original paths in **Connect pins**.

YAP scales each [goal](lib/yap/calculations/objective.ex) by a reference amount before weighting it. The percentages in each proposal are known bonuses from shared and Ascendancy passives. Generic damage, elemental damage, fire damage and elemental damage with attacks measure separate modifiers. Poison magnitude includes applicable bonuses to all ailments and damaging ailments. In weighted mode, choosing elemental damage and poison together weights both independently. A calculated goal evaluates their interaction instead.

To improve a current build, equip your actual items in **Equipment** and set your level and campaign points. Keep any essential passives pinned. Choose the bonuses you want and add **Fewer refunds** if you prefer smaller changes. **Effect on your build** compares each set with the starting snapshot and puts changes to the chosen bonuses first. Review any trade-offs before saving. Consider duration, attack frequency and defensive trade-offs before choosing a higher damage estimate.

The [detour search](lib/yap/calculations/detours.ex) tries alternative junctions and lets shorter routes spend spare points under the same ceiling, up to eight points beyond the cheapest starting path. A shortcut found only by tie-breakers can unlock a route but cannot reduce the primary goal’s allowance. In **Discover**, **Connect pins** with no destinations keeps existing purchases unless the mechanic or an exclusion requires a change. A calculated goal can add up to eight points beyond the required path.

Explore also tries nearby attributes that could enable an equipped item. **Nearby notables** shows the extra points and bonuses for extending the selected route. Explore checks the equipment that the extra path would enable before suggesting a notable. Inspect one and require it to replan the targets together. Only purchased effects count. Known restrictions such as Chaos Inoculation remove conflicting bonuses from the ranking.

Select **Complete tree** to plan a level from an empty class, the current tree or a milestone. Choose a primary goal or one or more bonuses. Pins are optional and exclusions stay binding. For a poison Shadow, select **Assassin** and try **Poison magnitude** 8, **Maximum life** 4 and **Evasion** 2. Level 85 with 24 campaign points gives 108 points before grants and weapon sets. Save that set, then try changing the balance. **Rebuild from the class start** frees existing Ascendancy and weapon set purchases for this preview. You can take an entirely different path when planning earlier milestones.

[Complete tree search](lib/yap/calculations/completion.ex) considers the same detours as Connect pins, compares connected clusters, counts shared travel once and tries replacing earlier branches. It checks paths that keep current purchases as well as paths from the class start. Three additional searches from the cheapest starting path look farther for clusters and reconsider more purchases. These compete with the original trees under the same point limits, including when you compare items in Discover.

For calculated goals, Explore also tests up to two rounds of branch exchanges. Each round tries up to four paths within 12 points, including sources of extra damage for Viper Strike. If your existing tree leads, the first round can also try another layout. Discover tests each finalist with the opposite equipment. Every proposal goes through the equipment and point checks again. A verified small Ascendancy passive can help meet item requirements even if the passive itself gives no direct bonus to the primary goal.

The search can use the full allowance to meet equipment requirements. Results favor trees with fewer blocked items and missing weapons, then fewer unverified requirements, then the selected calculated result and finally weighted bonuses. For example, if a tree can keep Kaom’s Heart equipped, Explore will explain why Spirit reservation efficiency cannot help that character. Preview the changes on each weapon set. A bonus that depends on an item with unknown requirements stays provisional. The search can leave spare points when no reviewed gain fits. It is bounded and can miss better combinations.

**Plan a character** and **Complete tree** use a separate Ascendancy allowance. They aim to spend all eight points, or the smaller number you chose. YAP [compares connected branches](lib/yap/calculations/ascendancy/selection.ex) against the skills, weapon sets and goals of each candidate. In **Complete tree**, open **Why these Ascendancy passives?** to see which benefits need a trigger. Pins, exclusions, equipment requirements and calculated priorities can limit the available paths.

**Notables to review** shows choices such as **Lethal Venom**, which changes how ordinary poison stacks. At the point limit, **swap 1** means you can pin the alternative and rerun the search by replacing one optional Ascendancy point. Pin a prerequisite choice first to see the bonuses behind it. **Connect pins** leaves optional purchases to you.

The preview checks the actual equipment and skills on every set, distinguishes new issues from existing ones and explains skipped strategies. The save confirmation checks equipment at your saved level too, when it differs from the preview.

- **Save a copy** creates a private build with the chosen snapshot’s skills and Gear, the full guide, independent working goals and named sets, and its own references to equipped items.
- **Save as milestone** inserts the preview with the source snapshot’s skills and Gear. Give it a title and choose where it belongs. Explore suggests a spot before the first milestone with more shared points. You can save an endgame tree first, then insert **Act 2** ahead of it. The current build stays unchanged.
- **Replace current tree** compares the proposal with the current tree even when you started from a milestone. It keeps the current skills and Gear. You can clear the working weights during confirmation. Named sets stay intact.

Inserting a milestone or replacing the current tree creates a private revision. Undo is available in that Explore session and appends a new revision. All three actions check for newer edits to the build, equipment and goals.

## Current scope

The planner includes the main passive tree and all 27 playable ascendancies. Multiple-choice passives, special unlocks and weapon sets are included. Item-specific anointments, item sockets and campaign reward effects are references only. The existing browser sidebar totals base attributes, flat bonuses and travel choices. Its bonus list combines compatible additive lines and keeps conditional and multiplicative effects separate. Explore evaluates private equipment on the server.

## Development

The [Explore roadmap](docs/explore-roadmap.md) tracks the next steps for Ascendancy-driven discovery, patch coverage and unconventional builds. It includes the current benchmark and instructions for resuming work.

- Install Elixir, Node, pnpm and a Rust toolchain with Cargo, rustfmt and Clippy. The [native graph](native/yap_graph) uses Rustler and requires Rust 1.91 or newer. CI and the [Docker builder](Dockerfile) use Rust 1.101.0. The release includes the compiled library and runs without Rust installed.
- Start PostgreSQL with `docker compose up -d postgres`.
- Run `mix setup`. For an existing checkout, run `mix deps.get` and `mix ecto.migrate`, then restart the Phoenix server. Mix builds the native library automatically.
- Start the app with `mix phx.server` or `iex -S mix phx.server` and open [YAP](http://localhost:4001).
- Run `mix precommit` for Rust formatting and lint checks, compilation, Elixir formatting, ExUnit, Biome and the JavaScript tests. The tests use frozen snapshots and do not call GitHub.

For a quick check of the combat clock and payoffs, run `mix test test/yap/calculations/fight_test.exs`. For the complete character benchmark, run `mix test test/yap/explore/featured_builds_test.exs`. Both are also part of the full suite.

Character tests that share the foreground planner lock run in the `:foreground_routes` group. The `:character_search` group and the style tests run the first pass of the background search independently. [Mechanics fixtures](test/support/fixtures/mechanics_fixtures.ex) share read-only baselines for the bundled patches. Tests that edit a source or simulate a patch refresh run the readers again.

Development builds include a [UI lab](http://localhost:4001/dev/ui) with palette and theme selectors, form controls, dialogs and navigation examples.

## Account email

Development uses the [local mailbox](http://localhost:4001/dev/mailbox). Tests use Swoosh's test adapter. In production, set all three runtime variables to enable registration, email login and email changes through the bundled Resend adapter.

| Variable | Value |
| --- | --- |
| `PHX_HOST` | Public hostname for account links, without a scheme or path |
| `YAP_MAIL_FROM` | Verified sender address, without a display name |
| `RESEND_API_KEY` | API key supplied through the release environment |

With any of these missing, or with the default `example.com` hostname, the release keeps guest builds and password login available and disables email actions.

## Artwork and typography

The ten [class portraits](priv/static/images/yap) and 27 [ascendancy paintings](priv/static/images/yap/ascendancies) follow the character designs in the [official class guide](https://pathofexile2.com/about). The paintings, bronze clasp, [class emblems](priv/static/images/yap/rosettes) and class picker mural were generated for YAP with OpenAI ImageGen and encoded as WebP. Each painting and emblem includes its prompt in the XMP metadata. Only the displayed ascendancy's painting loads. The class portrait fills the circle until its painting is available.

The tree has a plain charcoal background. Inside the central ring the renderer scales each ascendancy's positions, arcs and sockets together to 90% of their exported size, leaving space around the rim without changing builds.

The importer keeps decorative mastery records out of the allocation graph and skips their artwork. It centers the shield in both sizes of the Energy Shield icon by excluding the empty top margin when indexing the sheet. At overview zoom, idle dots use a softer gold so allocated paths stand out.

The importer uses explicit connection centres first. A zero orbit without a centre means a straight line. Otherwise nodes on the same nonzero orbit in the same group follow its circle. Each of the six class starts has a fitted bronze mount. Its emblem and winged clasp face out from the centre of the tree. Shared starts show the selected class’s emblem or the first class listed for that position when inactive. The renderer draws the two outgoing links along the circle through the start and its two neighbouring passives.

The [offline seed](priv/gems/artwork.zip) contains 722 original WebPs covering all skills, Spirit gems and supports in the two bundled catalogues. Its `manifest.json` records each image’s source URL and gem assignments. The browser requests images from `/gems/:revision/icons/:key.webp` as they approach the viewport. Supports use their socket icons. Lineage supports use individual item illustrations because many of their socket icons are blank. A missing image shows initials without affecting the link.

The compass is a local SVG. Planner controls use local Font Awesome Light icons. [Spectral](https://fonts.google.com/specimen/Spectral) and [Source Sans 3](https://fonts.google.com/specimen/Source+Sans+3) are served locally. The font licenses are in `priv/static/fonts`.

YAP is unaffiliated with Grinding Gear Games. Game data and sprite sheets come from GGG. Review the [developer guidelines](https://www.pathofexile.com/developer/docs) and applicable rights before public distribution.

## CSS naming model

Application structure and component internals follow deliberately different naming rules:

- Global page structure uses an `.app` root and qualified selectors such as `.app-header`, `.app-navigation`, and `.app-main`.
- Reusable components provide their own scope. Element selectors inside `@layer elements` stay short, such as `.metric-card > .label` and `.metric-card > .value`.
- Generic selectors such as `.body`, `.nav`, `.header`, and `.content` must never represent application structure or page layout.
- All component colors come from semantic tokens in `assets/css/variables/colors.css`.

The application shell lives in `assets/css/app.css`. Component styles live under `assets/css/components/` and follow the cascade-layer conventions documented in `AGENTS.md`.

## Color palettes

`assets/css/variables/palettes/` contains the four general palettes and the planner's scoped `yap.css` palette. The planner uses a dark scheme with tokens in `variables/colors.css`. Other pages retain their theme and palette selectors.

To select another palette, set `data-palette` on the document root, for example `<html lang="en" data-palette="bright">`. Available values are `default`, `bright`, `rudimentary`, and `shoelace`. Removing the attribute restores the default palette. Apply it to `<html>` because the semantic aliases resolve there, not on descendants.

Palette selection is independent of `data-theme="light"` or `data-theme="dark"`; without a theme override, the OS preference applies. Components continue to use semantic roles such as `--color-primary`, `--color-success`, and `--color-surface`. Change their palette mappings in `variables/colors.css`; shared sizing and typography live in `variables/defaults.css`.

## Learn more

- Official website: https://www.phoenixframework.org/
- Guides: https://hexdocs.pm/phoenix/overview.html
- Docs: https://hexdocs.pm/phoenix
- Forum: https://elixirforum.com/c/phoenix-forum
- Source: https://github.com/phoenixframework/phoenix
