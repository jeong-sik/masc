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
| `looks/index.css` | Theme chooser, illustrated presets, artwork and motion |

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
Keep the illustrations free of status and text. Dashboard themes and the
Lanes scene picker have independent catalogues and preferences. Display
faces for the dashboard are registered in [looks/fonts.css](src/styles/looks/fonts.css).
Each theme can use the files in `src/assets/fonts/` even when another theme
is removed.

## Adding a picture

To change the interface colours around an existing picture, [create a palette](#palette-files).
To ship a new illustration with the dashboard, follow the path used by
[Still landscape](src/styles/looks/quiet/).

1. Add the ID and both display names to [picture-names.ts](src/lib/picture-names.ts).
   The dashboard lists its pictures in that order. Reference the shared
   name in [appearance-names.ts](src/lib/appearance-names.ts) and supply the
   search terms and light or dark scheme. Lanes has its own catalogue.
2. Import the theme stylesheet in [looks/index.css](src/styles/looks/index.css).
   Bind the artwork to the selected theme, the picker sample and
   `data-illustration`. The panorama is three times as wide as it is tall
   and fills the sample and phone header. The vignette fits below the desktop
   navigation. Keep entrance effects in [motion.css](src/styles/looks/motion.css)
   so the samples and selected theme both respect reduced motion.
3. Style the chat preview and conversation in
   [keeper-chat-pictures.css](src/workspaces/keepers/keeper-chat-pictures.css).
   Map the picture to a bookmark topic in [chat-topics.ts](src/workspaces/keepers/chat-topics.ts).
   [Workspace chats](src/workspaces/keepers/chat-landmarks.ts) and
   [personal chats](src/workspaces/keepers/personal-chat-landmarks.ts)
   find their own destinations in the records they display.

## Palette files

Open **Theme → My palettes → Create palette**. **Download JSON** saves a
palette that another browser can import. **Download schema** gives your
editor a JSON Schema with the available bases and two examples. Associate
the schema with your files in the editor settings. Adding a `$schema` field
to the palette itself makes the import fail.

[Palette v1](docs/themes.md#팔레트-제작-규격-v1) uses the
[same definitions for the schema and import](src/lib/palette-format.ts).
Import also checks contrast against both the background and the panel.
The preview and the installed theme share [the same colour mapping](src/styles/looks/palettes.css).
Only saving or importing makes a palette available to other views.

Local palettes are stored under a separate key per ID.
Tabs share the files and selection through the browser’s storage events.
An unrelated preference edit never writes a palette file.
A saved `palette:<id>` selects its base and maps five validated colours to
the existing surface, foreground, accent and action tokens. Its id never
selects a route, stylesheet or plug-in. Removing a palette leaves its base
installed. Only a built-in preset can supply illustrations and motion.

## Styling a plug-in

Theme sheets supply design tokens and style the shell and shared controls.
Keep feature selectors, route names and plug-in imports out of them. A new
view can use `.ap-card`, `.ap-card-title` and `.btn-primary` directly. A custom
element can use the same inherited variables inside its shadow root.

```css
:host {
  color: var(--fg-1);
  background-color: var(--bg-1);
  background-image: var(--look-panel, none);
  box-shadow: var(--look-shadow, none);
}
h2 { font-family: var(--look-heading, inherit); }
a { color: var(--brass-1); }
button { background: var(--cta-bg); color: var(--cta-fg); }
button:hover { background: var(--cta-bg-hover); }
button:focus-visible { outline: 2px solid var(--focus); }
```

For a full header background, use `var(--look-banner, var(--bg-2))` when
the centre is clear or `var(--look-watermark, var(--bg-1))` behind text.
Keep the fallbacks for colour-only themes and high contrast. A separate
iframe document owns its styles. A plug-in can mount after a theme change
and unmount without registering a theme or changing user preferences.

If a component draws pixels on a canvas, read the colours again and redraw
when the theme changes. The [dashboard chart](src/components/primitives/uplot-chart.ts)
uses [useThemeRevision](src/lib/use-theme-revision.ts) for this.

A sandboxed HTML artifact can opt in to shared surfaces with
`<html data-masc-foundation="on" data-masc-surfaces>`. The spelling
`"theme"` remains equivalent to `"on"`. Use `.masc-card` for a panel and
`.masc-action` for an action. The preview copies the computed button and
focus colours, panel gradient and shadow into the existing foundation layer.
It keeps the sandbox and never copies an image URL. Author styles take priority.
A shared link uses the reader’s light or dark colours without a dashboard
texture. The six optional properties stay undefined there, so authored
CSS fallbacks still work. Use `data-masc-foundation="off"` to keep the
document independent.

## Browser check

Run `gh workflow run linux-x64-probe.yml --ref <branch> -f target=dashboard-looks`
on a ref containing the probe. Each manual run builds that ref and launches
one browser with local fixtures. Add `-f dashboard_journeys='design design-flow'`
to walk only the screens that you changed. [The browser scenario](e2e/theme-gallery.mjs)
lists the names, and the job shows the ones it was given. Without names it walks
all of them and opens every page in every theme, which a change to a theme, the
shared styles or the shell needs. Chromium is the default. Add
`-f dashboard_browser=firefox` or `-f dashboard_browser=webkit` on Ubuntu.
Use `-f dashboard_browser=webkit-macos` for the same WebKit scenarios on
a GitHub-hosted macOS 15 runner. The WebKit build in Playwright 1.61.1
exits on macOS 26 when the Patchbay course or approval panel opens another
tab. Check both journeys before moving the probe to a newer image.
Chromium and WebKit run headless. Each WebKit job has 60 minutes for the
full route sweep. The others have 30 minutes.
On Ubuntu the probe gives Firefox a virtual display with software rendering
for WebGL 2. Firefox uses a touch viewport for the phone layout. Playwright's
[WebKit build](https://playwright.dev/docs/browsers#webkit) runs on both hosts.
Check Safari and physical devices separately. All three engines check print
layout. Only Chromium also writes a PDF.

The score toolbar test checks which control receives a hit after the music
font loads. On the phone it changes the note value at 320px, restores it
and selects a bar's notes after returning to 390px. The separate Studio
playback check requires a running browser audio clock. A working virtual
display alone does not establish that the clock advances. If playback
stays in the loading state, check the audio context and worklet separately
from the saved themes and route results. The job still fails in that case.

All three engines reload the saved picture with increased system contrast
and again without it. For live changes, Chromium and WebKit switch contrast
alone. In Playwright Firefox 151 the contrast override updated a new media
query but left a mounted one unchanged. When both overrides arrive together,
[the Firefox handler](https://github.com/microsoft/playwright/blob/v1.61.1/browser_patches/firefox/juggler/protocol/PageHandler.js#L270-L275)
sets the colour scheme first. The Firefox run applies contrast, checks the
new query, then changes the colour scheme. All engines require a native
contrast event on the original query before the UI checks continue.

Chromium uploads the desktop and phone captures under `dashboard-looks-<commit>`.
The other runs append `-firefox`, `-webkit` or `-webkit-macos`. Each archive includes
the engine, platform and architecture in `browser.json` and the choices in `desktop-saved.json` and
`phone-saved.json`. The picker has to restore the chosen option and the
rendered colours after reloading without a theme in the URL.
The six colour choices have matching Lanes captures such as
`phone-saved-dark.png`. System follows the simulated light preference
and must match explicit light. The other palettes must remain distinct.
Dark and light high-contrast captures use the colours in the design source.
The extension reports (`desktop-extension.json` and `phone-extension.json`)
compare the rendered panel, title font and button colours inside a late
shadow root with those of a shared card for every built-in choice.
Each route starts at Lanes with fresh storage. The test follows the same
element through every picture and returns to the default theme. The first
routes vary the order so that each viewport covers every directed pair of
pictures, including switches to and from the default. Remaining routes use
picker order. Each visit still selects each picture once. The report records
the starting preset in `initial`, the observed choices in `themes`, element
identity in `retained` and the restored card colours in `returned`.
Screenshots illustrate the run. Interaction,
image loading, computed contrast and selection persistence are checked in
[the browser scenario](e2e/theme-gallery.mjs). The route tour also opens
an installed example add-on, the Patchbay and an opted-in HTML document.
Each viewport's `routes/<size>/coverage.json` lists the measured colours,
hit targets, capture theme, visible alerts and HTTP errors for each view.
The profile scenario round-trips the example file and rejects a low-contrast
palette before testing reload, high contrast, cancellation and removal.
It compares a palette made in the picker with the same file imported on
the account page, a late-mounted shadow root, the browser Add-on and an
opted-in HTML preview. The downloads are included in each viewport's route
folder. It also imports two files in separate tabs, edits the UI scale in the other
tab, reloads and reads the rendered colours of the Patchbay and receipts
under `dark` and `light` palettes. The light example uses #595959 on white
to exercise secondary text near the 7:1 limit.

For a focused run against the Vite development server, run
`agent-check -- pnpm exec tsx e2e/theme-gallery.mjs --journeys 'design design-flow'`
from `dashboard/` on the shared Mac. Append `--browser firefox` or
`--browser webkit` to select an installed engine. The scenario starts and stops
both local servers itself.
