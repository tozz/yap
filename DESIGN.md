---
name: YAP · Yet Another Planner
description: A dark, illustrated passive tree planner for Path of Exile 2.
colors:
  primary: "oklch(84.4% 0.092 86)"
  primary-hover: "oklch(90% 0.09 86)"
  on-primary: "oklch(20% 0.02 74)"
  path-allocated: "oklch(83% 0.124 77)"
  path-preview: "oklch(89% 0.047 210)"
  node-selected: "oklch(90% 0.08 211)"
  focus-border: "oklch(78% 0.143 68)"
  node-rim: "oklch(63% 0.046 78)"
  map-ground: "oklch(16% 0.007 258)"
  header: "oklch(19% 0.007 258)"
  control: "oklch(17% 0.005 248)"
  surface-overlay: "oklch(17% 0.005 248)"
  text: "oklch(97% 0.021 94)"
  text-muted: "oklch(77% 0.012 90)"
  danger: "oklch(76.801% 0.13322 20.052)"
  on-danger: "oklch(19.016% 0.06394 13.71)"
typography:
  display:
    fontFamily: "Spectral, Georgia, serif"
    fontSize: "3.75rem"
    fontWeight: 400
    lineHeight: 1.25
    letterSpacing: "0.01em"
  headline:
    fontFamily: "Spectral, Georgia, serif"
    fontSize: "2.75rem"
    fontWeight: 600
    lineHeight: 1.17
    letterSpacing: "-0.025em"
  build-title:
    fontFamily: "Spectral, Georgia, serif"
    fontSize: "2rem"
    fontWeight: 600
    lineHeight: 1.16
    letterSpacing: "-0.025em"
  node-title:
    fontFamily: "Spectral, Georgia, serif"
    fontSize: "1.5rem"
    fontWeight: 600
    lineHeight: 1.2
    letterSpacing: "-0.025em"
  body:
    fontFamily: '"Source Sans 3", system-ui, sans-serif'
    fontSize: "1rem"
    fontWeight: 400
    lineHeight: 1.5
  control:
    fontFamily: '"Source Sans 3", system-ui, sans-serif'
    fontSize: "1rem"
    fontWeight: 600
    lineHeight: "1.5rem"
rounded:
  control: "0.375rem"
  panel: "0.5rem"
  full: "9999px"
spacing:
  base: "0.25rem"
  map-inset: "1.25rem"
components:
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "{colors.on-primary}"
    rounded: "{rounded.control}"
    typography: "{typography.control}"
  button-primary-hover:
    backgroundColor: "{colors.primary-hover}"
  button:
    backgroundColor: "{colors.control}"
    textColor: "{colors.text}"
    rounded: "{rounded.control}"
    typography: "{typography.control}"
  button-soft:
    backgroundColor: "{colors.surface-overlay}"
    textColor: "{colors.text}"
    rounded: "{rounded.control}"
  button-danger:
    backgroundColor: "{colors.danger}"
    textColor: "{colors.on-danger}"
    rounded: "{rounded.control}"
  button-ghost:
    textColor: "{colors.text}"
    rounded: "{rounded.control}"
  tree-search:
    backgroundColor: "{colors.surface-overlay}"
    textColor: "{colors.text}"
    rounded: "{rounded.control}"
  planner-navigation:
    backgroundColor: "{colors.header}"
    height: "3.75rem"
  node-details:
    backgroundColor: "{colors.surface-overlay}"
    rounded: "{rounded.panel}"
    padding: "1rem 1.125rem"
  passive-map:
    backgroundColor: "{colors.map-ground}"
---

# YAP · Yet Another Planner

## Overview

**The passive tree**

The class picker pairs original painted portraits with a compact roster. The same portrait identifies the build in the inspector, the library and the centre of the tree. Choosing an ascendancy shows the same character in a new scene. Place the nodes over the painting with a clear margin inside the bronze rim. Six clasps mark the class starts. Align each bronze emblem with its clasp so its top points away from the centre of the tree. Shared starts show the selected class’s emblem. A glowing diamond marks the start of the displayed ascendancy.

The map uses a plain charcoal background. Leave the space inside passive clusters clear. Fine lines follow the circles of the tree and connect groups. At overview zoom, unspent nodes keep their muted gold and the allocated route stays bright. The selected route and its point cost stay together so the player can judge a change before spending points.

**Key Characteristics**

- Painted class portraits and a stone mural confined to the class picker.
- Dashed ice previews and solid gold allocations.
- Persistent totals on wide screens and controls along the map edges.

## Colors

The planner uses the dark roles in [colors.css](assets/css/variables/colors.css) under `:root:has(.app.yap)`. The OKLCH values above describe this theme. Use the semantic custom properties in CSS and read the same properties in the [canvas renderer](assets/js/planner/renderer.js).

### Primary

Champagne marks actions, selected classes and spent points. Pair `--color-primary` with `--color-on-primary` for filled buttons. The warmer `--color-path-allocated` surrounds a pale `--color-path-core`.

### Secondary

Ice identifies previews, the selected socket and stat values. Use subtle tints and warm border highlights for focused controls. Ruby, jade and azure gems accompany STR, DEX and INT. Use the danger role for errors and branch refund confirmation.

### Neutral

Charcoal separates the map, header, inspector and overlays. Use warm ivory for names and muted ash for explanatory text.

**The Route Rule.** Draw proposed links with a 6px dash and a 5px gap. Draw allocated links as continuous lines with a bright core. Shared allocations stay gold. Pair weapon set numerals with matching paths, socket rims and overview dots. Use rose for I, bright green for II and violet for III.

## Typography

Both families are [served locally](assets/css/fonts.css). Spectral sets class, build and node names. Source Sans 3 carries actions, effects and numbers. Tabular figures keep totals aligned as points change.

Let long build and node names wrap.

## Layout

Design and verify YAP at 768 CSS pixels and wider. Below that width the shared shell shows only a request to widen the window. Keep compact layouts for narrow panes and short windows on supported screens.

- The [shell](assets/css/app.css) reserves a sticky header and gives the workspace the remaining dynamic viewport height. Respect safe area insets at the edges.
- The character planner, Explore, My builds and My stash share a 120rem workspace. Skills and Gear reserve space for the inspector within that width. Notes keeps a reading column and the passive map fills the viewport.
- [Account screens](assets/css/components/planner/account.css) share the planner header and painted class artwork. Keep the form in a compact column with email link and password as alternative login methods.
- The [picker](assets/css/components/planner/selection.css) keeps a two-column roster up to 32rem wide. Below 68rem it tightens the choices.
- The [inspector](assets/css/components/planner/inspector.css) spans `clamp(20rem, 22.25vw, 24rem)`. Below 75rem it opens as a drawer. Map insets step down to 1rem there.
- [Node details](assets/js/planner/details.js) open beside the socket, leaving the incoming link visible. Use a bottom sheet when the map is under 768px wide or 390px tall.

## Elevation & Depth

Thin borders separate inspector sections and frame map controls. The node panel uses a brass rim. As the map zooms out, narrow the gold path and soften the glow around allocated paths and sockets. Dialogs use the stronger shared shadow (`0 6px 50px var(--color-shadow-strong)`).

## Shapes

Pair control and panel radii with `corner-shape: var(--control-corner-shape)`. Children inheriting a radius also inherit the corner shape. Keep circular sockets and both ends of progress tracks and fills round.

## Components

Keep shell structure in `@layer base`. Give each planner component its own `@scope` inside `@layer components`. Put the root in `defaults`, short part selectors in `elements` and interaction feedback in `states`.

- **Class choices** pair a portrait with a name and affinities. A pressed choice gains a champagne edge, tint and checkmark. The example build stays a secondary action.
- **Skills** shares the inspector, history and milestone bar with Passive tree. Use one row per skill with expandable details, weapon set buttons and five linked sockets. Show the same gem artwork in sockets, search results and previews. Keep the attribute colour on the support rim and use initials only when the image fails. The [gem picker](assets/css/components/planner/gem-picker.css) pairs search and filters with a list and a description of the selected gem.
- **Gear** groups targets by slot and weapon set. Show the item, its most important stats and any interim choice. Compare a milestone with its predecessor. Keep Changes only local to the list.
- **My stash** places the selected copy beside a searchable inventory. Keep artwork, measured values and usage visible in the list. Use the inspector for missing measurements, catalogue effects and links to the builds and weapon sets using that copy.
- **Season changes** show the named source, destination and item count. Expand a build to inspect affected slots before confirming. Reserve the danger treatment and typed name for a permanent wipe.
- **Explore routes** keeps the tree beside the controls on desktop and above them in compact windows. Lead with Complete tree and remember the player’s mode per build. Group the target level and allowances above the goal weights. Show a row for each chosen goal. Keep the remaining choices in one searchable list with verified bonuses on the selected set first. Keep the search action visible while the player edits. Offer named sets beside the heading. Each result shows its point cost, additions, refunds, Ascendancy purchases, travel choices adjusted for equipment and known bonuses. Lead each comparison with changes to the player’s highest priorities. Let players inspect a notable’s effects before requiring it. Group Save a copy and Replace current tree together. Keep Save as milestone secondary so authors can insert an earlier tree without changing the finished one.
- **Discover** places the outcome picker beside the current verdict, with a single selector on narrow screens. Show reviewed equipment with its existing catalogue art, ownership and slot. Keep blockers beside the decision they affect. Separate permissions from reservation costs and explain affected sets before a player changes their build.
- **Compare trees** keeps four scenarios in a single strip, wrapping to two columns in compact windows. Put the point difference and any loss on another set beside the choice. Keep the two replans independently selectable and reuse the passive map for inspection. Show the real equipment outcome before saving a private copy or replacing the current tree.
- **Milestones** share a compact bottom bar with the point count. Add captures the tree, skills and gear together. Show snapshots in guide order with inline move, rename and delete buttons. During preview, use ice for the selected title and keep Back to build separate from Use milestone.
- **Sharing** uses a header action on desktop and the More menu in compact windows. Show the build name, spent points, milestone count, revision and patch before creating a link. Leave the URL selectable after success. On a shared tree show Read-only, replace Share with Save a copy and keep milestone browsing available.
- **Export build** is the gold action beside Share and moves into More on narrow screens. Confirm the saved revision, pinned data versions and one snapshot. Number milestones in guide order so duplicate titles remain distinct. Show blockers and warnings above the expandable choices and Gear hints. Keep Notes opt-in and enable Download .build only for a complete file.
- **Buttons** use the shared [button styles](assets/css/components/buttons.css). Primary actions brighten on hover. Neutral squares hold map tools. Give each icon button an accessible name. Disabled buttons dim to 60% opacity.
- **Search** accepts names and effects. Enter focuses the tree unless an arrow key has selected a result. A continuous ice-blue ring marks each match while the other sockets and paths dim.
- **Map scale** keeps the tree and the central ascendancy in frame at the widest view. At small scales, socket artwork and rims become a single dot. Use a softer gold for idle dots and preserve the brightness of allocations and highlights. Hide the inscription when it becomes too small to read.
- **Attribute totals** in the inspector double as buttons for choosing the travel attribute. Mark the pressed button with a gold border and tint. The class picker shows the same stats as read-only values.
- **Effect text** uses a solid underline for expandable granted skills and a dotted underline for terms that find related passives. Hover and keyboard focus show a concise definition. Clicking a term starts a search.
- **Skill and passive tooltips** use the version, class, weapon set and choice on display. Alt-click pins the description without activating the underlying control. A second Alt-click or Escape dismisses it. Keep skill and support names independently inspectable.
- **Node details** show effects, cost and the resulting total, then close after allocation or refund. A click on the editable canvas spends or refunds points. An allocated travel node offers its attribute choices and a separate Refund action. Ctrl-click and Cmd-click keep the direct shortcut. Always list dependent nodes before confirming a branch refund. Read-only maps and search results open details without editing the build.
- **Point meters** show passive points as a continuous track and ascendancy points as segments. Show the full allowance for the pinned tree and keep the numeric totals visible beside each label.

## Do's and Don'ts

### Do

- **Do** use a single socket highlight for keyboard and pointer navigation. Keep ordinary controls free of extra outlines.
- **Do** use the planner’s feedback and panel durations, which fall to zero with reduced motion.

### Don't

- **Don't** spend points when a player pans, searches or opens node details.
- **Don't** reference raw palette entries from a component or the canvas renderer.
