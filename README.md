# Yap

This is an intentionally small Phoenix and LiveView starting point with a reusable CSS foundation, production releases, and a local PostgreSQL service. Development builds include a component gallery at [`localhost:4001/dev/ui`](http://localhost:4001/dev/ui).

The UI lab previews every component family with palette and light/dark selectors. It includes working project filters and pagination, dialogs, dropdowns, tooltips, switches, flash messages, and a page-loading demo. Form submissions only update the preview for the current visit.

## CSS naming model

Application structure and component internals follow deliberately different naming rules:

- Global page structure uses an `.app` root and qualified selectors such as `.app-header`, `.app-navigation`, and `.app-main`.
- Reusable components provide their own scope. Element selectors inside `@layer elements` stay short, such as `.metric-card > .label` and `.metric-card > .value`.
- Generic selectors such as `.body`, `.nav`, `.header`, and `.content` must never represent application structure or page layout.
- All component colors come from semantic tokens in `assets/css/variables/colors.css`.

The application shell lives in `assets/css/app.css`. Component styles live under `assets/css/components/` and follow the cascade-layer conventions documented in `AGENTS.md`.

## Color palettes

`assets/css/variables/palettes/` contains the four palettes, imported through `variables.css` in the `variables` layer. `default.css` supplies the default colors. Each palette uses the supplied OKLCH values and a consistent naming convention: `--color-blue-50` is the lightest blue and `--color-blue-950` the darkest. These shade numbers identify steps, not exact lightness values.

To select another palette, set `data-palette` on the document root, for example `<html lang="en" data-palette="bright">`. Available values are `default`, `bright`, `rudimentary`, and `shoelace`. Removing the attribute restores the default palette. Apply it to `<html>` because the semantic aliases resolve there, not on descendants.

Palette selection is independent of `data-theme="light"` or `data-theme="dark"`; without a theme override, the OS preference applies. Components continue to use semantic roles such as `--color-primary`, `--color-success`, and `--color-surface`. Change their palette mappings in `variables/colors.css`; shared sizing and typography live in `variables/defaults.css`.

## Development

To start your Phoenix server:

- Start PostgreSQL with `docker compose up -d postgres`.
- Run `mix setup` to install dependencies and prepare the database.
- Start the Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`.

Now you can visit [`localhost:4001`](http://localhost:4001) from your browser.

Running `mix precommit` compiles with warnings as errors, formats the project, runs the test suite, and checks the frontend sources.

Ready to run in production? Please [check our deployment guides](https://hexdocs.pm/phoenix/deployment.html).

## Learn more

- Official website: https://www.phoenixframework.org/
- Guides: https://hexdocs.pm/phoenix/overview.html
- Docs: https://hexdocs.pm/phoenix
- Forum: https://elixirforum.com/c/phoenix-forum
- Source: https://github.com/phoenixframework/phoenix
