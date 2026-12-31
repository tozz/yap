This is a web application written in Elixir using the Phoenix web framework.

## Project guidelines

- Use `mix precommit` alias when you are done with all changes and fix any pending issues
- Use the already included and available `:req` (`Req`) library for HTTP requests, **avoid** `:httpoison`, `:tesla`, and `:httpc`. Req is included by default and is the preferred HTTP client for Phoenix apps
- Use LiveView for UI, v1.2.
- YAP supports browser viewports **768 CSS pixels and wider**, including exactly 768px. Below that width, show only the shared notice in `Layouts.app`. Keep the CSS cutoff in `assets/css/app.css` aligned with `assets/js/components/workspace.js`. Do not add phone layouts, duplicate phone controls or device detection. Preserve touch, short windows and compact panels inside supported viewports.
- CSS is to be "bleeding edge", we have no need for backwards compatibility.
- Pair rounded UI corners with `corner-shape: var(--control-corner-shape)` in the rule that owns the shape. Children that inherit `border-radius` must also inherit `corner-shape`. Keep true circles (spinners, progress rings, status dots, and explicitly circular variants) and progress/loading bars at `corner-shape: round`. Progress tracks and their indicators always have fully rounded ends; radius-only variants can use their component root's existing shape.
- Add components freely, following the existing style in `assets/css/`, especially around layers. See the [CSS component conventions](#css-component-conventions) below. **Utilities are different — the bar is high.** See [What belongs in a utility](#what-belongs-in-a-utility).
- In `assets/css/variables/colors.css` you will find semantic tokens for colors, **Always** use those. You are **forbidden** from using direct colors. If a token is missing or doesn't fit what's being implemented, create new tokens and use those! (The sibling `variables/defaults.css` holds non-color variables — spacing, fonts, breakpoints, containers, and control sizing; this project does **not** use Tailwind.) See [Color tokens](#color-tokens) for the naming scheme.
- We **always** use `oklch` for colors.
- **Always** use explicit imports from javascript libraries to help with tree shaking in the build step.
- We manage npm packages with `pnpm`, **never** use `npm`.

### Explore validation

Keep the [four featured mechanics and the independent Titan and Spirit Walker discoveries](docs/explore-mechanics.md) as the standing character planning benchmark. Run `mix test test/yap/explore/featured_builds_test.exs` for changes to mechanical rules or generation. Start with only class and Ascendancy, then compare the results for packs and a lone boss. Record any unlock, equipment, resource or timing assumptions separately. The guide authors' choices are comparison points. Never feed their paths, priorities, gear or sockets to the generator as templates. Verify the Titan interaction breaks when its support is missing. For the Spirit Walker, exclude each enabling item separately and check the remaining alternatives and their requirements. Keep the Monk and other specific examples as regression tests.

Run `mix test test/yap/calculations/mechanics_validation_test.exs` and inspect `mix yap.mechanics.coverage --queue` when changing the readers or release checks. Keep calculation and discovery eligibility tied to reviewed evidence. A successful interaction check during sync only verifies prerequisites. It cannot replace generating and reopening the full builds.

### Elixir conditionals

- Match on the value that distinguishes cases. Use function clauses for distinct inputs and `case` for a value or result within a function.
- Use a block `if … do … else … end` for predicates, especially in validation, queries, and calculations. Reserve `if condition, do: a, else: b` for a short local choice between simple values, such as a step of `-1` or `1`. If it wraps across lines, use a block.
- In HEEx, use `:if` to show an element and a block to choose between sections. When several attributes depend on the same condition, group them on the element for each case. Reuse an existing function clause or calculation when it already handles the alternative.

### Verifying visual and client-side work

Check affected layouts at 768px and a representative desktop width. Skip phone design, screenshots and browser matrices below 768px. Only changes to the boundary itself need a check at 767px and across a resize back to 768px. This policy applies to design tools and delegated reviews as well.

A headless browser is **not** a reliable instrument in this repo. Two failure modes have produced confidently wrong conclusions:

- LiveView's WebSocket frequently does not finish connecting under `--virtual-time-budget`, so **`phx-hook` callbacks never run**. Anything hook-driven looks broken when it is fine.
- CSS animations do not advance without rendered frames — an animation's `currentTime` stays `0` while timers advance, so `finished` promises never settle.

Static markup, computed styles and `getAnimations()` *listings* are trustworthy headless. Hook behaviour and animation completion are not: verify those by reading the source, by unit-testing the logic in Node against a stubbed DOM, or by asking a human to click.

### Phoenix v1.8 guidelines

- **Always** begin your LiveView templates with `<Layouts.app flash={@flash} ...>` which wraps all inner content, and pass `current_scope` so the navigation renders the signed-in state
- `Layouts.app/1` owns the entire application shell — skip link, `.app` frame, `.app-header`, `.app-navigation`, `.app-main`. `root.html.heex` holds **only** the document skeleton (`<head>` and `<body>{@inner_content}</body>`). Keep it that way: chrome placed in the root layout is unconditional, so no page could ever render without it. A page opts out of the shell by not calling `Layouts.app/1`; add a sibling layout component (e.g. `Layouts.bare/1`) rather than putting conditionals in the root layout
- The `MyAppWeb.Layouts` module is aliased in the `my_app_web.ex` file, so you can use it without needing to alias it again
- Anytime you run into errors with no `current_scope` assign:
  - You failed to follow the Authenticated Routes guidelines, or you failed to pass `current_scope` to `<Layouts.app>`
  - **Always** fix the `current_scope` error by moving your routes to the proper `live_session` and ensure you pass `current_scope` as needed
- Phoenix v1.8 moved the `<.flash_group>` component to the `Layouts` module. You are **forbidden** from calling `<.flash_group>` outside of the `layouts.ex` module
- Icons live in `assets/css/components/icons.css`: an `.icon` base class plus one variant class per icon (e.g. `.fa-light-chevron-down`) whose `--mask-image` points to an SVG under `assets/icons/fontawesome/<style>/<name>.svg`. To add an icon, place the SVG file there and add a matching variant class to `icons.css` — any FontAwesome icon may be added this way. Render icons as plain spans, e.g. `<span class="icon fa-light-chevron-down" />`; there is no `<.icon>` component.
- **Always** use the imported `<.input>` component for form inputs from `core_components.ex`, it's imported in LiveViews by default. It derives an `id` from the input `name` when none is given, and wires `aria-describedby` to its own description and error elements — so do not hand-roll inputs, you will lose that.
- Wrap form submission buttons and related actions in `<div class="form-actions">`. It adds spacing above the action group beyond the form's stack gap and lets adjacent buttons wrap. Use `.btn.block` for full-width actions. Controls embedded in a field, such as the search clear button, remain part of that field's component.
- `<.dialog>` has a three-state `open` attribute and the state you choose is a contract with the JS hook:
  - `open={@assign}` — **server-driven**. Renders `data-open="true"|"false"`. An `on_close` is **required**; without it the closing user action never reaches the server, the assign stays `true`, and the dialog can never be reopened (the component raises to stop you shipping that).
  - `open` omitted — **client-driven**, toggled with `show_dialog/1` and `close_dialog/1`. No `data-open` is rendered, which is what tells the hook to leave the dialog alone across patches.
  - `:if={@assign}` controls whether the element *exists*, never whether it is open. Use it together with `open` only when the contents must be rebuilt on each open.

### What belongs in a utility

This is a specific site, not a component library. We are not rebuilding Tailwind — an earlier pass drifted into exactly that and grew 409 utility classes of which 15 were ever used outside the demo page. The rest were speculative, and each one was a live collision risk with a component variant.

A utility must be **structural**: it says where something sits on the page, not what it looks like or how it behaves.

| belongs in a utility | belongs in a component |
| --- | --- |
| margin, padding, gap | surfaces, borders, radius, shadows |
| flex and grid containers, alignment | colours of any kind |
| `.container`, `.stack`, `.cluster` | visibility, opacity, cursor, pointer-events |
| content width (`max-w-*`, `min-w-0`) | sizing of design elements (icons, avatars) |
| the type scale overrides (`.h1`–`.h6`) | everything else |

There is no `.hidden`, `.rounded-lg`, `.bg-surface` or `.shadow`, and there should not be. A `.card` already knows it has a surface, a radius and a shadow; if a thing needs those, it is a component. If you reach for a utility that does not exist, the answer is almost always a component, not a new utility.

`.sr-only` is an explicit accessibility exception: it preserves an accessible name while visually hiding text. `utilities/text.css` contains only the `.h1`–`.h6` heading-size overrides. Typography, truncation, and separators otherwise belong to the component or page that owns their meaning.

Before adding one, it must pass both: **would it be used on unrelated pages**, and **is it structural rather than decorative**. Otherwise put it in the component that needs it.

#### State belongs in CSS, not in assigns

Do not toggle a class from the server to express a visual state — it costs a re-render for something the browser already knows. Describe it in CSS instead:

- Native state: `:checked`, `:disabled`, `:open`, `:popover-open`, `:only-child`, `:has()`. `.switch` reads `:has(input:checked)`; `.empty-state` reads `:only-child`.
- ARIA the markup needs anyway: `[aria-selected="true"]`, `[aria-pressed="true"]`, `[aria-current]`. `.tabs` and `.btn-group` work this way.
- In-flight states: LiveView adds `phx-click-loading`, `phx-submit-loading` and `phx-change-loading` **on the client** for the duration of an event. `.btn` styles itself from those, so a loading button needs no assign at all.

Reach for a server-set class only when the state genuinely lives on the server and has no client-side signal.

### CSS component conventions

The CSS architecture combines **cascade layers** with **CSS scoping**. Layers define which category of rule wins; `@scope` contains component selectors and keeps sub-element specificity low. Together they allow concise, unprefixed names for component parts without giving up predictable overrides.

#### Application shells and page structure are not components

Short, unprefixed element names only belong inside a component scope. Application shells and other global structural CSS do not have that protection, so their structural parts must carry a shared, descriptive namespace.

Use `.app` as the default application shell root and `app-` for its structural parts:

```css
@layer base {
  .app { /* whole application frame */ }
  .app-header { /* persistent header */ }
  .app-navigation { /* global navigation */ }
  .app-main { /* route content */ }
}
```

```heex
<div class="app">
  <header class="app-header">
    <nav class="app-navigation">...</nav>
  </header>
  <main class="app-main">...</main>
</div>
```

This markup lives in `Layouts.app/1`, **not** in `root.html.heex` — see the Phoenix v1.8 guidelines above for why. The CSS lives in `assets/css/app.css`.

`.app` is a grid (`grid-template-rows: auto 1fr`) so the header sizes to content and `.app-main` takes the rest. For a LiveView the shell is rendered inside LiveView's own container element; that works because `base.css` gives `[data-phx-session] { display: contents }`, so `.app` is still a child of `<body>`. If you ever remove that rule the shell's grid silently breaks.

The shell root `.app` is intentionally concise because it establishes the namespace. Do **not** use generic global selectors such as `.body`, `.content`, `.header`, `.nav`, `.main`, `.footer`, or `.sidebar` for its parts; use `.app-body`, `.app-content`, `.app-header`, `.app-navigation`, `.app-main`, `.app-footer`, or `.app-sidebar`. If a project introduces a separate shell, give that shell its own equally explicit namespace. These structural rules belong in a dedicated file such as `assets/css/app.css`, not in the components directory.

This does not change the component rule below. Within `.profile-card`, for example, `.header` is correct because the component root supplies the scope. The boundary is whether the selector describes a reusable, self-contained component part or globally significant page structure.

#### Color tokens

Color definitions have two levels and the boundary is strict:

- **Raw palettes** in `variables/palettes/*.css` (`--color-blue-500`, `--color-gray-200`, …) — use the supplied OKLCH values, with steps from 50 (lightest) to 950 (darkest). Steps are ordinal, not exact lightness values. `default.css` supplies the default; select an alternative with `data-palette` on `<html>`, where the semantic aliases resolve. Palette entries are referenced **only** by the semantic tokens. Never use one in a component.
- **Semantic tokens** in `variables/colors.css` — what components reference. They map the selected palette to roles in both light and dark schemes.

Semantic names follow three rules:

| pattern | meaning | example |
| --- | --- | --- |
| `--color-<role>` | the solid fill | `--color-primary` |
| `--color-on-<role>` | content resting **on** that fill | `--color-on-primary` |
| `--color-<role>-soft…` | the tinted, low-emphasis treatment: `-soft` is its background, `-soft-border` its edge, `-text` the ink on it | `--color-danger-soft`, `--color-danger-soft-border`, `--color-danger-text` |

Anything ending in `-hover` is the same token under pointer hover. Component-specific tokens (`--color-tooltip-surface`, `--color-avatar-ring`) are named for the component that owns them and point at a semantic token, so a component can be retuned in one place.

Note `--color-background` is the page canvas; `--color-surface*` is the elevation scale for panels (`-sunken`, `(base)`, `-raised`, `-overlay`). Do not use `-surface` to mean "a tinted role background" — that is what `-soft` is for.

When adding a role, populate the whole set. A half-populated role (a fill with no `on-`, or a `-soft` with no `-soft-border`) makes the scheme unguessable, which is worse than an unused token.

#### Layer hierarchy

`layer-definitions.css` (the first import in `main.css`) declares the global order:

```css
@layer preflight, variables, base, components, utilities;
@layer components {
  @layer defaults, elements, variants, modifiers, states;
}
@layer utilities {
  @layer defaults, variants, modifiers;
}
```

The five sub-layers within `components` have specific roles:

- **`defaults`** — the component root's base styles. Target the root with `:scope` here.
- **`elements`** — styles for sub-elements *that live inside the component*. Bare selectors are contained by the component's `@scope` without inheriting the root selector's specificity.
- **`variants`** — alternative looks that change the component's overall character (`.btn.primary`, `.btn.soft`, `.table.compact`, `.dialog-panel.sm`).
- **`modifiers`** — minor orthogonal adjustments (`.icon.sm`, `.icon.fill`).
- **`states`** — `:hover`, `:focus-visible`, `:disabled`, `.active`, etc.

Put rules in the right sub-layer. A `:hover` rule sitting in `defaults` still *works*, but it now outranks nothing and is outranked by anything in `states`, so the next person's override silently loses.

Two consequences of the layer order that are easy to get wrong:

**Later layers beat earlier ones regardless of specificity.** `utilities` beats `components`, which beats `base`. So a `*` rule in `base` cannot override a `.btn` rule in `components` — that is not a specificity question. Keep behavior that belongs to one component inside that component's appropriate sub-layer; for example, the skeleton's `prefers-reduced-motion` rule lives in `components/skeletons.css` under its `states` layer.

**A component variant must never reuse the name of a standalone utility.** A standalone utility (`.flex`, `.grid`, `.w-full`) needs no companion class, so it matches an element that carries the name for any reason — including because a component variant put it there. For example, a `.switch.flex` variant would also activate the standalone `.flex` utility. Use a component-specific variant name or a scoped modifier such as `.switch.between`.

This applies only to **standalone** utilities. Scoped modifiers are safe to reuse, because they require their own root: `.cluster.between` and `.switch.between` can never collide, since no element carries both `cluster` and `switch`. Reusing that vocabulary is good — it is the standalone names that must stay unique.

Note this is a *same-element* collision, so a child combinator does nothing for it. It is a different problem from the descendant leak described under the naming rule below, and needs a different fix.

#### Every component root establishes an `@scope`

Component files keep `@layer components` as their outer architectural boundary. Each independent component inside it establishes a scope, and its root declarations explicitly target `:scope`:

```css
@layer components {
  @scope (.profile-card) {
    @layer defaults {
      :scope { /* the .profile-card root */ }
    }

    @layer elements {
      > .header { /* component part, specificity 0-1-0 */ }
      > .footer { /* component part, specificity 0-1-0 */ }
    }

    @layer variants {
      :scope.compact { /* the .profile-card.compact root */ }
    }

    @layer states {
      :scope:hover { /* root state */ }
    }
  }
}
```

Follow these rules:

- Use `@scope (.component)` for every standalone component root inside `@layer components`. Intentionally global native form-control defaults are an exception; keep their element and state rules in the appropriate sublayers.
- Put the root's base declarations in `@layer defaults` under a `:scope` rule.
- Use `:scope.variant`, `:scope.modifier`, and `:scope:pseudo-class` for rules that target the component root.
- Use `&` only for ordinary CSS nesting *inside an existing style rule*. At the top level of an `@scope`, write `:scope` explicitly.
- Keep the global layer order. Scope proximity does not replace layer precedence.
- A scope root may be an ID when the component contract genuinely uses one, as `@scope (#page-loading-bar)` does.

The selector in an `@scope` prelude does **not** add specificity to contained bare selectors. Directly inside a scope, `.title` and `> .title` both have specificity `0-1-0`; explicit `:scope > .title` has `0-2-0`. Combinators add no specificity. Ordinary nesting inside a style rule retains that rule's specificity, so nesting `.title` inside `:scope { ... }` is different from placing it directly in `@layer elements`.

#### Naming rule: sub-elements inside `@layer elements` are SHORT and UNPREFIXED

When you write a sub-element rule inside a component's `@layer elements` block, its selector is contained by the component's `@scope`. **Do not** repeat the component name in the sub-element class.

The canonical reference is `components/phoenix-flash.css`:

```css
@layer components {
  @scope (.phoenix-flash) {
    @layer defaults {
      :scope { /* ... */ }
    }

    @layer elements {
      .close { /* specificity 0-1-0, contained by .phoenix-flash */ }
      .content { /* same */ }
      .title { /* same */ }
      .message { /* same */ }
    }
  }
}
```

Use short, semantic part names such as `.header`, `.title`, `.label`, `.actions`, and `.track`. Reuse ordinary part names across component scopes; do not repeat the component name in every part.

#### Choose selectors by ownership

Within a component scope, use the **shortest selector that identifies the intended part**. Prefer a bare part selector when wrappers should be transparent. Use `>` when direct parentage is required by layout, native structure, sibling behavior, or a concrete nested-component boundary.

- Do not reproduce the full DOM path merely because the current markup has those ancestors. `.reassurance > .icon` can express the relevant relationship without `> .panel > .body` in front of it.
- Keep direct relationships for grid/flex items, joined button siblings, and leading icons that must not style icons inside action components.
- Generic names deserve inspection, not an automatic child combinator. Preserve a boundary when nested content actually uses the same name. Unique leaf parts usually need no ancestry.
- When a path grows beyond two relationships, review whether its prefix is redundant or a smaller component boundary would clarify ownership. This is a review prompt, not a hard limit or a reason to invent components.
- Use `@scope (.component) to (.nested-boundary)` only for a real, stable lower boundary. Do not maintain speculative lists of component classes.

A descendant after a child selector still reaches arbitrary depth: `> .header .title` can match a title inside a nested component in that header. `@scope` does **not** isolate entire components. The cascade resolves each property separately: scope proximity breaks ties after layer precedence and specificity, and an inner rule does not reset properties supplied only by an outer rule.

A local part or variant must not reuse a **standalone component root or utility name** unless it intentionally composes that abstraction. A loading-message paragraph should be `.status`, not `.progress`, because `.progress` starts a progress-bar component even inside another scope. This is a same-element collision; `>` cannot prevent it. Reusing ordinary scoped part names such as `.title` remains encouraged.

Before simplifying a selector, inspect its markup and nested components. Verify intended targets and non-targets, wrapper tolerance where promised, and relevant states and responsive layouts. Do not introduce speculative wrapper support.

##### ✅ Correct

```css
@layer components {
  @scope (.profile-card) {
    @layer defaults {
      :scope { /* ... */ }
    }

    @layer elements {
      > .header { /* contained, unprefixed component part */ }
      > .actions { /* same */ }
      > .footer { /* same */ }
      .name { /* a component-specific descendant */ }
      .email { /* same */ }
    }
  }
}
```

```heex
<article class="profile-card">
  <header class="header">...</header>
  <div class="actions">...</div>
  <footer class="footer">...</footer>
</article>
```

##### ❌ Wrong — never prefix sub-element classes

```css
@layer components {
  @scope (.profile-card) {
    @layer elements {
      .profile-card-header { /* redundant inside the profile-card scope */ }
      .profile-card-actions { /* same */ }
      .profile-card-footer { /* same */ }
    }
  }
}
```

```heex
<header class="profile-card-header">...</header>   <!-- noisy, repeats the parent -->
```

This is bad because:
- The scoped selector is longer than necessary.
- The HEEx repeats the component name on every sub-element.
- Renaming the root later requires renaming every child class too.
- It defeats the purpose of both the scope and the `elements` layer.

#### Override patterns inside `@layer elements`

Because element selectors are contained by `@scope`, you can override **global** component classes such as `.btn` or `.icon` for that context without inventing new names. From `components/buttons.css`:

```css
@scope (.btn) {
  @layer elements {
    .icon {
      --icon-width: 20px;
      --icon-height: 20px;
    }
  }
}
```

The HEEx stays clean — the icon just uses its normal classes:

```heex
<span class={["icon", @icon_name]} />
```

#### Variants and modifiers DO sit on the component root

The unprefixed rule applies **only** to component parts inside `@layer elements`. Alternative looks live in `@layer variants` and explicitly combine `:scope` with the root's additional class:

```css
@scope (.btn) {
  @layer variants {
    :scope.sm { /* .btn.sm */ }
    :scope.primary { /* .btn.primary */ }
    :scope.soft { /* .btn.soft */ }
    :scope.link { /* .btn.link */ }
  }
}
```

Variants are applied on the **same element** as the component class (`class="btn primary sm"`), not as separate child elements.

#### Multi-component files

When a file contains multiple independently meaningful components (like `components/tables.css` containing `.table-container` and `.table`), each gets its own `@scope` block inside `@layer components`. Their DOM roots may be nested; independent styling responsibilities, not sibling placement, determine the boundaries.

For a component that has many distinct sub-components, prefer splitting into a folder under `assets/css/components/` — one file per component is easier to read than one large file.

#### JS selectors and the unprefixed rule

JS hooks usually have `this.el` pointing at the component root. Use scoped queries instead of relying on globally unique class names:

```js
// ✅ Correct — query within the component
this.el.querySelectorAll(".option")
e.target.closest(".option")

// ❌ Avoid — promotes prefixing as a workaround
this.el.querySelectorAll(".dropdown-option")
```

If you need to target an element across scopes (e.g. document-level lookups), use a unique DOM `id`, not a prefixed class.

#### When prefixing IS acceptable

There are narrow cases where prefixing is the right call. Use sparingly:

1. **CSS custom properties** scoped to a component (`--icon-width`, `--flash-translate`). These are variables, not selectors, and the prefix prevents collisions when the property cascades to children.
2. **Independent components that share a namespace**, such as the `.dialog`/`.dialog-panel`/`.dialog-header` family. These roots can be DOM descendants. The dialog enters the top layer; its panel remains a descendant, not a separate top-layer element. Prefer a local part when it has no independent component responsibility.
3. **Global utility classes** that intentionally aren't scoped (`.mt-4`, `.min-w-0`). These live in `@layer utilities`, not in components.

#### Overlays, and why hidden is not the same as gone

An absolutely positioned element that is merely invisible — `opacity: 0`, `visibility: hidden` — **still contributes to the scrollable overflow of every ancestor scroll container**. A tooltip attached to the last cell of a `.table-container` added phantom horizontal scroll: the table itself fitted, but the container scrolled into a strip of blank background because the hidden bubble stuck out past the edge.

Hide overlays with `display: none` and transition it discretely, which removes them from layout entirely while keeping the animation:

```css
.tooltip::after {
  display: none;
  opacity: 0;
  transition:
    opacity 0.15s ease-out,
    display 0.15s ease-out allow-discrete;
}

.tooltip:hover::after {
  display: block;
  opacity: 1;

  @starting-style { opacity: 0; }
}
```

Better still for anything that must escape a scroll container or a `overflow: hidden` ancestor: put it in the **top layer** with the `popover` attribute plus CSS anchor positioning, as `components/dropdown.css` does. The browser handles light-dismiss, Escape and stacking, and nothing can clip it.

Related: `overflow-x: auto` forces `overflow-y` to compute to `auto` as well, so an element with only a horizontal scrollbar is a scroll container on **both** axes. That is why `position: sticky` on a `thead` does nothing unless the container also has a bounded height.

#### When in doubt

Open `components/buttons.css` or `components/phoenix-flash.css` for examples of the layer and ownership guidelines above. If you find yourself writing `.foo-bar-baz` inside `@scope (.foo)`, stop and rename the part to `.baz` (or `.bar-baz` if it is genuinely a multi-word concept).

### CSS components are not Phoenix function components

A reusable CSS class does **not** imply that it should have a corresponding Phoenix function component. CSS classes such as `.btn`, `.badge`, and `.icon` are already the abstraction. Prefer writing concise, semantic HEEx directly:

```heex
<button class="btn primary" disabled={@disabled}>Save</button>
<span class="badge success">Active</span>
<span class="icon fa-light-check" aria-hidden="true" />
```

Do **not** create thin function components that merely rename a native element, forward global attributes, or convert arguments into CSS classes:

```heex
<.button variant="primary" disabled={@disabled}>Save</.button>
<.badge variant="success">Active</.badge>
<.icon name="check" />
```

For the same reason, do not build a generic Phoenix UI-component API merely to expose CSS variants through attributes such as `variant`, `size`, or `tone`. Apply those variants directly as classes at the call site. This also keeps the underlying HTML element and its semantics visible; for example, a link styled as a button should remain `<.link class="btn primary">`, while an action should remain `<button class="btn primary">`.

Create or use a Phoenix function component only when it provides meaningful encapsulation, such as:

- non-trivial, repeated markup involving multiple coordinated elements
- isolated rendering behavior or application-specific logic
- form integration, validation, and error rendering
- a substantial accessibility contract that is easy to implement incorrectly
- coordinated slots or other structure that is materially clearer at the call site

Components such as `<.input>` and the flash components are appropriate because they encapsulate meaningful behavior and non-trivial markup. Simple buttons, badges, labels, and icons generally are not.

Before creating a function component, apply this test:

> If the component call is not materially clearer or shorter than the semantic HTML with its CSS classes, and it does not centralize meaningful behavior, do not create it.

<!-- The sections below are vendored Phoenix/Elixir usage rules, locally adjusted for this
     project (no Tailwind here — examples use this project's component/utility classes).
     Re-syncing from upstream will overwrite those adjustments. -->
<!-- phoenix-gen-auth-start -->
## Authentication

- **Always** handle authentication flow at the router level with proper redirects
- **Always** be mindful of where to place routes. `phx.gen.auth` creates multiple router plugs and `live_session` scopes:
  - A plug `:fetch_current_scope_for_user` that is included in the default browser pipeline
  - A plug `:require_authenticated_user` that redirects to the log in page when the user is not authenticated
  - A `live_session :current_user` scope - for routes that need the current user but don't require authentication, similar to `:fetch_current_scope_for_user`
  - A `live_session :require_authenticated_user` scope - for routes that require authentication, similar to the plug with the same name
  - In both cases, a `@current_scope` is assigned to the Plug connection and LiveView socket
  - A plug `redirect_if_user_is_authenticated` that redirects to a default path in case the user is authenticated - useful for a registration page that should only be shown to unauthenticated users
- **Always let the user know in which router scopes, `live_session`, and pipeline you are placing the route, AND SAY WHY**
- `phx.gen.auth` assigns the `current_scope` assign - it **does not assign a `current_user` assign**
- Always pass the assign `current_scope` to context modules as first argument. When performing queries, use `current_scope.user` to filter the query results
- To derive/access `current_user` in templates, **always use the `@current_scope.user`**, never use **`@current_user`** in templates or LiveViews
- **Never** duplicate `live_session` names. A `live_session :current_user` can only be defined __once__ in the router, so all routes for the `live_session :current_user`  must be grouped in a single block
- Anytime you hit `current_scope` errors or the logged in session isn't displaying the right content, **always double check the router and ensure you are using the correct plug and `live_session` as described below**

### Routes that require authentication

LiveViews that require login should **always be placed inside the __existing__ `live_session :require_authenticated_user` block**:

    scope "/", AppWeb do
      pipe_through [:browser, :require_authenticated_user]

      live_session :require_authenticated_user,
        on_mount: [{YapWeb.UserAuth, :require_authenticated}] do
        # phx.gen.auth generated routes
        live "/users/settings", UserLive.Settings, :edit
        # our own routes that require logged in user
        live "/", MyLiveThatRequiresAuth, :index
      end
    end

Controller routes must be placed in a scope that sets the `:require_authenticated_user` plug:

    scope "/", AppWeb do
      pipe_through [:browser, :require_authenticated_user]

      get "/users/settings/confirm-email/:token", UserSessionController, :confirm_email
      get "/", MyControllerThatRequiresAuth, :index
    end

### Routes that work with or without authentication

LiveViews that can work with or without authentication, **always use the __existing__ `:current_user` scope**, ie:

    scope "/", MyAppWeb do
      pipe_through [:browser]

      live_session :current_user,
        on_mount: [{YapWeb.UserAuth, :mount_current_scope}] do
        # our own routes that work with or without authentication
        live "/", PublicLive
      end
    end

Controllers automatically have the `current_scope` available if they use the `:browser` pipeline.

<!-- phoenix-gen-auth-end -->

<!-- usage-rules-start -->

<!-- phoenix:elixir-start -->
## Elixir guidelines

- Elixir lists **do not support index based access via the access syntax**

  **Never do this (invalid)**:

      i = 0
      mylist = ["blue", "green"]
      mylist[i]

  Instead, **always** use `Enum.at`, pattern matching, or `List` for index based list access, ie:

      i = 0
      mylist = ["blue", "green"]
      Enum.at(mylist, i)

- Elixir variables are immutable, but can be rebound, so for block expressions like `if`, `case`, `cond`, etc
  you *must* bind the result of the expression to a variable if you want to use it and you CANNOT rebind the result inside the expression, ie:

      # INVALID: we are rebinding inside the `if` and the result never gets assigned
      if connected?(socket) do
        socket = assign(socket, :val, val)
      end

      # VALID: we rebind the result of the `if` to a new variable
      socket =
        if connected?(socket) do
          assign(socket, :val, val)
        end

- **Never** nest multiple modules in the same file as it can cause cyclic dependencies and compilation errors
- **Never** use map access syntax (`changeset[:field]`) on structs as they do not implement the Access behaviour by default. For regular structs, you **must** access the fields directly, such as `my_struct.field` or use higher level APIs that are available on the struct if they exist, `Ecto.Changeset.get_field/2` for changesets
- Elixir's standard library has everything necessary for date and time manipulation. Familiarize yourself with the common `Time`, `Date`, `DateTime`, and `Calendar` interfaces by accessing their documentation as necessary. **Never** install additional dependencies unless asked or for date/time parsing (which you can use the `date_time_parser` package)
- Don't use `String.to_atom/1` on user input (memory leak risk)
- Predicate function names should not start with `is_` and should end in a question mark. Names like `is_thing` should be reserved for guards
- Elixir's builtin OTP primitives like `DynamicSupervisor` and `Registry`, require names in the child spec, such as `{DynamicSupervisor, name: MyApp.MyDynamicSup}`, then you can use `DynamicSupervisor.start_child(MyApp.MyDynamicSup, child_spec)`
- Use `Task.async_stream(collection, callback, options)` for concurrent enumeration with back-pressure. The majority of times you will want to pass `timeout: :infinity` as option

## Mix guidelines

- Read the docs and options before using tasks (by using `mix help task_name`)
- To debug test failures, run tests in a specific file with `mix test test/my_test.exs` or run all previously failed tests with `mix test --failed`
- `mix deps.clean --all` is **almost never needed**. **Avoid** using it unless you have good reason

## Test guidelines

- **Always use `start_supervised!/1`** to start processes in tests as it guarantees cleanup between tests
- **Avoid** `Process.sleep/1` and `Process.alive?/1` in tests
  - Instead of sleeping to wait for a process to finish, **always** use `Process.monitor/1` and assert on the DOWN message:

      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

   - Instead of sleeping to synchronize before the next call, **always** use `_ = :sys.get_state/1` to ensure the process has handled prior messages
<!-- phoenix:elixir-end -->

<!-- phoenix:phoenix-start -->
## Phoenix guidelines

- Remember Phoenix router `scope` blocks include an optional alias which is prefixed for all routes within the scope. **Always** be mindful of this when creating routes within a scope to avoid duplicate module prefixes.

- You **never** need to create your own `alias` for route definitions! The `scope` provides the alias, ie:

      scope "/admin", AppWeb.Admin do
        pipe_through :browser

        live "/users", UserLive, :index
      end

  the UserLive route would point to the `AppWeb.Admin.UserLive` module

- `Phoenix.View` no longer is needed or included with Phoenix, don't use it
<!-- phoenix:phoenix-end -->

<!-- phoenix:ecto-start -->
## Ecto Guidelines

- **Always** preload Ecto associations in queries when they'll be accessed in templates, ie a message that needs to reference the `message.user.email`
- Remember `import Ecto.Query` and other supporting modules when you write `seeds.exs`
- `Ecto.Schema` fields always use the `:string` type, even for `:text` columns, ie: `field :name, :string`
- `Ecto.Changeset.validate_number/2` **DOES NOT SUPPORT the `:allow_nil` option**. By default, Ecto validations only run if a change for the given field exists and the change value is not nil, so such an option is never needed
- You **must** use `Ecto.Changeset.get_field(changeset, :field)` to access changeset fields
- Fields which are set programmatically, such as `user_id`, must not be listed in `cast` calls or similar for security purposes. Instead they must be explicitly set when creating the struct
- **Always** invoke `mix ecto.gen.migration migration_name_using_underscores` when generating migration files, so the correct timestamp and conventions are applied
<!-- phoenix:ecto-end -->

<!-- phoenix:html-start -->
## Phoenix HTML guidelines

- Phoenix templates **always** use `~H` or .html.heex files (known as HEEx), **never** use `~E`
- **Always** use the imported `Phoenix.Component.form/1` and `Phoenix.Component.inputs_for/1` function to build forms. **Never** use `Phoenix.HTML.form_for` or `Phoenix.HTML.inputs_for` as they are outdated
- When building forms **always** use the already imported `Phoenix.Component.to_form/2` (`assign(socket, form: to_form(...))` and `<.form for={@form} id="msg-form">`), then access those forms in the template via `@form[:field]`
- **Always** add unique DOM IDs to key elements (like forms, buttons, etc) when writing templates, these IDs can later be used in tests (`<.form for={@form} id="product-form">`)
- For "app wide" template imports, you can import/alias into the `my_app_web.ex`'s `html_helpers` block, so they will be available to all LiveViews, LiveComponent's, and all modules that do `use MyAppWeb, :html` (replace "my_app" by the actual app name)

- **HEEx renders a literal `true` as a bare attribute and drops the attribute entirely for `false`.** That is correct for real boolean attributes (`disabled`, `checked`) and **wrong for every `aria-*` attribute**, which need the literal strings `"true"`/`"false"`. This has caused silent bugs twice: the rule never matches, and a bare `aria-selected` is mapped to *false* by assistive tech — the opposite of what was intended.

      <%!-- WRONG: renders `aria-selected`, matches nothing, announces false --%>
      <button aria-selected={@tab == id}>

      <%!-- RIGHT --%>
      <button aria-selected={to_string(@tab == id)}>

  The same applies to `aria-pressed`, `aria-expanded`, `aria-invalid` and friends. Use `{@cond && "true"}` when the attribute should be absent rather than `"false"`. When a CSS rule keys off one of these, write it as `[aria-pressed="true"]` and never as a bare `[aria-pressed]` presence check, so a `"false"` value cannot match.

- Elixir supports `if/else` but **does NOT support `if/else if` or `if/elsif`**. **Never use `else if` or `elseif` in Elixir**, **always** use `cond` or `case` for multiple conditionals.

  **Never do this (invalid)**:

      <%= if condition do %>
        ...
      <% else if other_condition %>
        ...
      <% end %>

  Instead **always** do this:

      <%= cond do %>
        <% condition -> %>
          ...
        <% condition2 -> %>
          ...
        <% true -> %>
          ...
      <% end %>

- HEEx require special tag annotation if you want to insert literal curly's like `{` or `}`. If you want to show a textual code snippet on the page in a `<pre>` or `<code>` block you *must* annotate the parent tag with `phx-no-curly-interpolation`:

      <code phx-no-curly-interpolation>
        let obj = {key: "val"}
      </code>

  Within `phx-no-curly-interpolation` annotated tags, you can use `{` and `}` without escaping them, and dynamic Elixir expressions can still be used with `<%= ... %>` syntax

- Use a normal string for HEEx class attributes when every class is static, including when there are multiple classes. This keeps the attribute static in the compiled template:

      <a class="btn primary sm">Text</a>

- Use HEEx class list `[...]` syntax **only** when at least one class is dynamic or conditional:

      <a class={[
        "btn",
        @some_flag && "sm",
        if(@other_condition, do: "primary", else: "soft"),
        ...
      ]}>Text</a>

  Static base classes may remain in a list that is required by a dynamic entry. Always wrap `if` calls inside `{...}` expressions with parens, like done above (`if(@other_condition, do: "...", else: "...")`).

  Never use a list when all its entries are static:

      <a class={["btn", "primary", "sm"]}>Text</a>

  Also never use this, since it's invalid (note the missing `[` and `]`):

      <a class={
        "btn",
        @some_flag && "sm"
      }> ...
      => Raises compile syntax error on invalid HEEx attr syntax

- **Never** use `<% Enum.each %>` or non-for comprehensions for generating template content, instead **always** use `<%= for item <- @collection do %>`
- HEEx HTML comments use `<%!-- comment --%>`. **Always** use the HEEx HTML comment syntax for template comments (`<%!-- comment --%>`)
- HEEx allows interpolation via `{...}` and `<%= ... %>`, but the `<%= %>` **only** works within tag bodies. **Always** use the `{...}` syntax for interpolation within tag attributes, and for interpolation of values within tag bodies. **Always** interpolate block constructs (if, cond, case, for) within tag bodies using `<%= ... %>`.

  **Always** do this:

      <div id={@id}>
        {@my_assign}
        <%= if @some_block_condition do %>
          {@another_assign}
        <% end %>
      </div>

  and **Never** do this – the program will terminate with a syntax error:

      <%!-- THIS IS INVALID NEVER EVER DO THIS --%>
      <div id="<%= @invalid_interpolation %>">
        {if @invalid_block_construct do}
        {end}
      </div>
<!-- phoenix:html-end -->

<!-- phoenix:liveview-start -->
## Phoenix LiveView guidelines

- **Never** use the deprecated `live_redirect` and `live_patch` functions, instead **always** use the `<.link navigate={href}>` and  `<.link patch={href}>` in templates, and `push_navigate` and `push_patch` functions LiveViews
- **Avoid LiveComponent's** unless you have a strong, specific need for them
- LiveViews should be named like `AppWeb.WeatherLive`, with a `Live` suffix. When you go to add LiveView routes to the router, the default `:browser` scope is **already aliased** with the `AppWeb` module, so you can just do `live "/weather", WeatherLive`

### LiveView streams

- **Always** use LiveView streams for collections instead of assigning regular lists, to avoid memory ballooning and runtime termination, with the following operations:
  - basic append of N items - `stream(socket, :messages, [new_msg])`
  - resetting stream with new items - `stream(socket, :messages, [new_msg], reset: true)` (e.g. for filtering items)
  - prepend to stream - `stream(socket, :messages, [new_msg], at: 0)` (`at: -1` is the default and appends)
  - deleting items - `stream_delete(socket, :messages, msg)`

- When using the `stream/3` interfaces in the LiveView, the LiveView template must 1) always set `phx-update="stream"` on the parent element, with a DOM id on the parent element like `id="messages"` and 2) consume the `@streams.stream_name` collection and use the id as the DOM id for each child. For a call like `stream(socket, :messages, [new_msg])` in the LiveView, the template would be:

      <div id="messages" phx-update="stream">
        <div :for={{id, msg} <- @streams.messages} id={id}>
          {msg.text}
        </div>
      </div>

- LiveView streams are *not* enumerable, so you cannot use `Enum.filter/2` or `Enum.reject/2` on them. Instead, if you want to filter, prune, or refresh a list of items on the UI, you **must refetch the data and re-stream the entire stream collection, passing reset: true**:

      def handle_event("filter", %{"filter" => filter}, socket) do
        # re-fetch the messages based on the filter
        messages = list_messages(filter)

        {:noreply,
         socket
         |> assign(:messages_empty?, messages == [])
         # reset the stream with the new messages
         |> stream(:messages, messages, reset: true)}
      end

- LiveView streams *do not support counting or empty states*. If you need to display a count, you must track it using a separate assign. For empty states, style an element to show only when it is the sole child of the stream container (this project has no Tailwind `only:` variant — use an `:only-child` rule):

      <div id="tasks" phx-update="stream">
        <div class="empty-state">No tasks yet</div>
        <div :for={{id, task} <- @streams.tasks} id={id}>
          {task.name}
        </div>
      </div>

  with CSS like `.empty-state { display: none; &:only-child { display: block; } }`. The above only works if the empty state is the only HTML block alongside the stream for-comprehension.

- When updating an assign that should change content inside any streamed item(s), you MUST re-stream the items
  along with the updated assign:

      def handle_event("edit_message", %{"message_id" => message_id}, socket) do
        message = Chat.get_message!(message_id)
        edit_form = to_form(Chat.change_message(message, %{content: message.content}))

        # re-insert message so @editing_message_id toggle logic takes effect for that stream item
        {:noreply,
         socket
         |> stream_insert(:messages, message)
         |> assign(:editing_message_id, String.to_integer(message_id))
         |> assign(:edit_form, edit_form)}
      end

  And in the template:

      <div id="messages" phx-update="stream">
        <div :for={{id, message} <- @streams.messages} id={id} class="flex group">
          {message.username}
          <%= if @editing_message_id == message.id do %>
            <%!-- Edit mode --%>
            <.form for={@edit_form} id={"edit-form-#{message.id}"} phx-submit="save_edit">
              ...
            </.form>
          <% end %>
        </div>
      </div>

- **Never** use the deprecated `phx-update="append"` or `phx-update="prepend"` for collections

### LiveView JavaScript interop

- Remember anytime you use `phx-hook="MyHook"` and that JS hook manages its own DOM, you **must** also set the `phx-update="ignore"` attribute
- **Always** provide an unique DOM id alongside `phx-hook` otherwise a compiler error will be raised

LiveView hooks come in two flavors, 1) colocated js hooks for "inline" scripts defined inside HEEx,
and 2) external `phx-hook` annotations where JavaScript object literals are defined and passed to the `LiveSocket` constructor.

#### Inline colocated js hooks

**Never** write raw embedded `<script>` tags in heex as they are incompatible with LiveView.
Instead, **always use a colocated js hook script tag (`:type={Phoenix.LiveView.ColocatedHook}`)
when writing scripts inside the template**:

    <input type="text" name="user[phone_number]" id="user-phone-number" phx-hook=".PhoneNumber" />
    <script :type={Phoenix.LiveView.ColocatedHook} name=".PhoneNumber">
      export default {
        mounted() {
          this.el.addEventListener("input", e => {
            let match = this.el.value.replace(/\D/g, "").match(/^(\d{3})(\d{3})(\d{4})$/)
            if(match) {
              this.el.value = `${match[1]}-${match[2]}-${match[3]}`
            }
          })
        }
      }
    </script>

- colocated hooks are automatically integrated into the app.js bundle
- colocated hooks names **MUST ALWAYS** start with a `.` prefix, i.e. `.PhoneNumber`

#### External phx-hook

External JS hooks (`<div id="myhook" phx-hook="MyHook">`) must be placed in `assets/js/` and passed to the
LiveSocket constructor:

    const MyHook = {
      mounted() { ... }
    }
    let liveSocket = new LiveSocket("/live", Socket, {
      hooks: { MyHook }
    });

#### Pushing events between client and server

Use LiveView's `push_event/3` when you need to push events/data to the client for a phx-hook to handle.
**Always** return or rebind the socket on `push_event/3` when pushing events:

    # re-bind socket so we maintain event state to be pushed
    socket = push_event(socket, "my_event", %{...})

    # or return the modified socket directly:
    def handle_event("some_event", _, socket) do
      {:noreply, push_event(socket, "my_event", %{...})}
    end

Pushed events can then be picked up in a JS hook with `this.handleEvent`:

    mounted() {
      this.handleEvent("my_event", data => console.log("from server:", data));
    }

Clients can also push an event to the server and receive a reply with `this.pushEvent`:

    mounted() {
      this.el.addEventListener("click", e => {
        this.pushEvent("my_event", { one: 1 }, reply => console.log("got reply from server:", reply));
      })
    }

Where the server handled it via:

    def handle_event("my_event", %{"one" => 1}, socket) do
      {:reply, %{two: 2}, socket}
    end

### LiveView tests

- `Phoenix.LiveViewTest` module and `LazyHTML` (included) for making your assertions
- Form tests are driven by `Phoenix.LiveViewTest`'s `render_submit/2` and `render_change/2` functions
- Come up with a step-by-step test plan that splits major test cases into small, isolated files. You may start with simpler tests that verify content exists, gradually add interaction tests
- **Always reference the key element IDs you added in the LiveView templates in your tests** for `Phoenix.LiveViewTest` functions like `element/2`, `has_element/2`, selectors, etc
- **Never** test against raw HTML, **always** use `element/2`, `has_element/2`, and similar: `assert has_element?(view, "#my-form")`
- Instead of relying on testing text content, which can change, favor testing for the presence of key elements
- Focus on testing outcomes rather than implementation details
- Be aware that `Phoenix.Component` functions like `<.form>` might produce different HTML than expected. Test against the output HTML structure, not your mental model of what you expect it to be
- When facing test failures with element selectors, add debug statements to print the actual HTML, but use `LazyHTML` selectors to limit the output, ie:

      html = render(view)
      document = LazyHTML.from_fragment(html)
      matches = LazyHTML.query(document, "your-complex-selector")
      IO.inspect(matches, label: "Matches")

  Use `LazyHTML.query/2`, not `filter/2`. `filter/2` only matches the top-level
  nodes of the fragment, so it silently returns zero results for any descendant
  selector — it looks like a failing assertion rather than a wrong API call.

### Testing function components

Components are tested by rendering them directly and querying the result, not
by matching HTML strings:

    defp render(fun, assigns), do: fun |> render_component(assigns) |> LazyHTML.from_fragment()
    defp attr(doc, sel, name), do: doc |> LazyHTML.query(sel) |> LazyHTML.attribute(name) |> List.first()

    assert attr(doc, "select", "aria-invalid") == "true"

`test/yap_web/components/core_components_test.exs` is the reference. It
concentrates on the contracts that break *silently* — the component still
renders, so nothing raises, but the output stopped meaning what it should:
ARIA values that no longer match their selectors, an `aria-describedby` that
points at an element that does not exist, the dialog's three-state `open`.

When a test is written to lock in a fix, verify it actually fails without the
fix. Reintroduce the bug, watch the test go red, then restore. A regression
test that passes against the broken code is worse than no test, because it
reads as coverage.

### Form handling

#### Creating a form from params

If you want to create a form based on `handle_event` params:

    def handle_event("submitted", params, socket) do
      {:noreply, assign(socket, form: to_form(params))}
    end

When you pass a map to `to_form/1`, it assumes said map contains the form params, which are expected to have string keys.

You can also specify a name to nest the params:

    def handle_event("submitted", %{"user" => user_params}, socket) do
      {:noreply, assign(socket, form: to_form(user_params, as: :user))}
    end

#### Creating a form from changesets

When using changesets, the underlying data, form params, and errors are retrieved from it. The `:as` option is automatically computed too. E.g. if you have a user schema:

    defmodule MyApp.Users.User do
      use Ecto.Schema
      ...
    end

And then you create a changeset that you pass to `to_form`:

    %MyApp.Users.User{}
    |> Ecto.Changeset.change()
    |> to_form()

Once the form is submitted, the params will be available under `%{"user" => user_params}`.

In the template, the form assign can be passed to the `<.form>` function component:

    <.form for={@form} id="todo-form" phx-change="validate" phx-submit="save">
      <.input field={@form[:field]} type="text" />
    </.form>

Always give the form an explicit, unique DOM ID, like `id="todo-form"`.

#### Avoiding form errors

**Always** use a form assigned via `to_form/2` in the LiveView, and the `<.input>` component in the template. In the template **always access forms this**:

    <%!-- ALWAYS do this (valid) --%>
    <.form for={@form} id="my-form">
      <.input field={@form[:field]} type="text" />
    </.form>

And **never** do this:

    <%!-- NEVER do this (invalid) --%>
    <.form for={@changeset} id="my-form">
      <.input field={@changeset[:field]} type="text" />
    </.form>

- You are FORBIDDEN from accessing the changeset in the template as it will cause errors
- **Never** use `<.form let={f} ...>` in the template, instead **always use `<.form for={@form} ...>`**, then drive all form references from the form assign as in `@form[:field]`. The UI should **always** be driven by a `to_form/2` assigned in the LiveView module that is derived from a changeset
<!-- phoenix:liveview-end -->

<!-- usage-rules-end -->
