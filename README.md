# YAP · Yet Another Planner

YAP is an independent Path of Exile 2 passive tree planner built with Phoenix LiveView and PostgreSQL. Choose a class or open **Explore Arc Stormweaver**, search by name or effect, and inspect the cost of a route before selecting **Allocate path**. Refund previews show disconnected nodes. One undo restores an entire branch.

## Planning and saving

- Press `/` to search. Enter returns focus to the tree with the blue match rings intact. To inspect a result, click it or choose it with the arrow keys before pressing Enter. Escape closes the list. **Clear search** restores the whole tree.
- On the tree, use the arrow keys to move and Enter to open details. Arrows prefer a connected passive in that direction and can cross a gap to a nearby socket. Moving never spends points.
- **Ctrl-click** or **Cmd-click** a passive to allocate its path or refund it immediately. Both shortcuts and the details panel ask for confirmation before removing dependent nodes.
- Click **STR**, **DEX** or **INT** in the sidebar to choose the attribute for new travel nodes. A gold outline marks your choice. You can also change this default in a path preview. It starts with the class’s highest base attribute and is remembered per build in this browser. Editing an allocated travel node affects only that node.
- In node details, expand an underlined skill name to read its description. Hover or focus a dotted term to read its definition. Click it to find passives that reference that mechanic, including alternate wordings and references in granted skills. **Other choices at this position** lists passives that share a socket.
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

## Milestones

**Add milestone** saves a snapshot of the current tree, including its ascendancy, choices and weapon sets. Keep allocating on the same build. The title starts with the spent passive count, such as **33 points**. Choose the pencil to name it **Act 2**, or the trash can to delete it. You can save up to 100 milestones in creation order, including ones with fewer points after a respec.

Open **Milestones** and choose a title to preview that tree. Repeated titles show their position in the list. Use the arrows to compare snapshots. **Back to build** returns to the latest editable tree, including the previous map view and selected weapon set. **Use this tree** replaces the current allocation and keeps the build name and all milestones. Each change takes one undo step. Restoring a matching tree keeps your redo history.

## Sharing a revision

Choose **Share → Create link** after the build saves. On a phone, open **More → Share**. The dialog identifies the spent points, milestone count, revision and tree. The link only appears after YAP stores the snapshot. Use **Copy link** or select the field and copy it manually.

Device builds stay on your device until you ask YAP to upload a snapshot or copy the build to your account. For account builds, the server publishes the acknowledged revision it has on file. The link includes the saved name, class, allocations, weapon sets and milestones. It omits private drafts, previous revisions, account information and the original build ID.

Anyone with the link can explore the snapshot and **Save a copy**. Copies always include the current tree and all milestones, even from a preview. Guests save on their device. Signed-in players save to their own account. Reusing the same saved revision returns the same link. Later edits leave that link unchanged. Links have no expiry or revocation controls.

## Tree history

YAP starts with **1.0.0c**, the first non-preview release in the [official export repository](https://github.com/grindinggear/poe2-skilltree-export). A build pins a **commit SHA**. Multiple commits can share a patch name. Each snapshot contains a single graph with the positions, paths, class and ascendancy overrides, effects and granted skills in `passives.json`, along with its matching `skills.webp` icon sheet.

The original two exports have a matching `choices.json` with alternative effects, extra starts, weapon set rules and keystone radii. [The extraction script](scripts/choices.exs) rebuilds them from the corresponding official source files. Newly synced exports contain these fields in the graph.

YAP derives the Oracle radius from the wording in each export. Applying the [tree distance multiplier](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/blob/dev/src/Data/Misc.lua#L34) to [Path of Building’s base radii](https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2/blob/dev/src/Modules/Data.lua#L656-L673) gives 966 tree units for Medium in 1.0.0c and 1,260 for Very Large in 1.0.1. The 1.0.1 `keystonesInRadius` records still stop at Medium and omit overlapping keystones. The wider boundary is calculated and has yet to be verified in the game client.

1. The planner migration loads **1.0.0c** and **1.0.1** from [priv/trees](priv/trees) without network access.
2. On startup and every six hours, Phoenix checks upstream in the background. It imports missing revisions newest first and stops at 1.0.0c. Set `YAP_REFRESH_TREES=false` to disable these checks.
3. Run `mix yap.trees.sync` to fetch new commits now. Add `--history` to fill gaps in the supported history. The importer skips malformed exports and missing files, installs the other valid revisions, then reports each rejected commit. A network outage stops the run. Installed snapshots stay available in either case.
4. New builds default to the latest validated export. Players can choose an earlier release. Existing builds reopen on the stored SHA. A missing snapshot offers a retry and never substitutes another tree.
5. **Preview upgrade** compares stable passive IDs across releases and reports removed, renamed and changed passives, including changes to granted skill descriptions and tags. Optional reconnection checks Shared and each weapon set for the current build and its milestones. It adds only the proposed, affordable nodes. **Create updated copy** writes a new build ID. The original remains editable.

Hover definitions are short English summaries of [RePoE’s PoE 2 keywords](https://github.com/repoe-fork/poe2). The planner loads [the local glossary](priv/static/glossary/en.json) alongside the graph. [The generator](scripts/glossary.exs) matches tree releases to separate RePoE revisions, preserves changed definitions for older patches and supplies the missing description for Fists of Stone. To update the glossary, add the new mapping at the top of the list and run `mix run scripts/glossary.exs` after syncing tree history. Unmapped releases use the most recent bundled definitions for known terms. Missing definitions leave linked searches available.

Back up tree snapshots, builds, revisions and `build_shares` together. Guest browser storage holds allocations and the pinned SHA, so even local plans depend on the server retaining old graphs. Each public tree URL includes its SHA. Never replace the content served for an existing revision.

## Current scope

The planner includes the main passive tree and all 27 playable ascendancies. Multiple-choice passives, special unlocks and weapon sets are included. Item-specific anointments, item sockets and campaign reward effects are references only. Attribute totals include base values, flat bonuses and travel choices. The bonus list combines compatible additive lines and keeps conditional and multiplicative effects separate. It does not simulate final damage. Native game-file export, skills, gear and notes remain future work.

## Development

- Start PostgreSQL with `docker compose up -d postgres`.
- Run `mix setup` with Elixir, Node and pnpm installed. For an existing checkout, run `mix ecto.migrate` and restart the Phoenix server to load the tree refresher.
- Start the app with `mix phx.server` or `iex -S mix phx.server` and open [YAP](http://localhost:4001).
- Run `mix precommit` for compilation, formatting, ExUnit, Biome and the JavaScript tests. The tests use frozen snapshots and do not call GitHub.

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
