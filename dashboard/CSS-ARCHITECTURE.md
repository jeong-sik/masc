# Dashboard CSS architecture

The dashboard entry point, [src/main.ts](src/main.ts), imports these sheets in
order.

| Stylesheet | Responsibility |
|---|---|
| `tokens.generated.css` | Generated design tokens and base theme values |
| `base.css` | Document defaults |
| `primitives.css` | Shared controls and primitives |
| `shell.css` | App shell and navigation |
| `server-boot.css` | Top-bar pill and gate card shown while the server starts |
| `charts.css` | Charts and metric displays |
| `chat.css` | Conversation and composer |
| `surfaces.css` | Workspace styles |
| `user-prefs.css` | Palette presets, accents and preference-driven presentation |
| `looks/index.css` | Theme chooser and the five illustrated presets, including their artwork and motion |

Edit [design-system/tokens/source.ts](design-system/tokens/source.ts) to change
generated tokens. Run `pnpm tokens:build` from `dashboard/` to regenerate them.

[User preferences](src/lib/user-prefs.ts) resolve the chosen preset and contrast
and set the document attributes and custom properties consumed by the stylesheets.
The [theme picker](docs/themes.md), Appearance panel, command palette and shell shortcuts update the same
preferences in `masc:user-prefs:v1`. The system preset follows
`prefers-color-scheme`. On startup, `?theme=`, `?contrast=`, and `?lang=` accept the values
listed in the [theme catalogue](src/lib/appearance-names.ts) and the preferences module.
They override the corresponding saved value.

The paper-sepia preset uses the light base theme (`data-theme="light"`) and
the palette override in `user-prefs.css`
(`data-theme-preset="paper-sepia"`).

The picture presets use the same light or dark base. The root also carries
`data-dashboard-look` while artwork can be shown. High contrast and forced
colors remove that attribute without changing the stored choice. Each
`styles/looks/<id>/theme.css` gives existing design tokens new values.
Its private gradients, shadows and heading typeface are used by the common
surface rules. Keep the two SVGs free of status and text. They decorate
the page without loading a Lanes renderer. The Lanes view is a separate
preference, `lanesLook`.

## Browser check

Run `gh workflow run linux-x64-probe.yml --ref <branch> -f target=dashboard-looks`
on a ref containing the probe. It builds that ref, launches Chromium with
fixture responses, and uploads the desktop and phone captures under
`dashboard-looks-<commit>`. Screenshots illustrate the run. Interaction,
image loading, computed contrast and selection persistence are checked in
[the browser scenario](e2e/theme-gallery.mjs).

For a focused run against the Vite development server, run
`agent-check -- pnpm exec tsx e2e/theme-gallery.mjs` from `dashboard/` on the
shared Mac. The scenario starts and stops both local servers itself.
