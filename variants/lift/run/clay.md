---
version: alpha
name: Clay cups
description: An invented potter who sells cups from the kiln, twice a year.
colors:
  paper: "#f6f1e7"
  ink: "#231f1a"
  ink-soft: "#5f574c"
  glaze: "#2d5a52"
  ember: "#b5482a"
  edge: "{colors.ink}"
  on-dark:
    paper: "#1b1814"
typography:
  title:
    fontFamily: Newsreader, Georgia, serif
    fontSize: clamp(2rem, 1.4rem + 2.6vw, 3.75rem)
    fontWeight: 500
    lineHeight: 1.08
    letterSpacing: -0.015em
  text:
    fontFamily: Libre Franklin, sans-serif
    fontSize: 17px
    fontWeight: 400
    lineHeight: 1.6
  note:
    fontFamily: "{typography.text.fontFamily}"
    fontSize: 14px
    lineHeight: 1.45
rounded:
  none: 0
  cup: 14px
spacing:
  step: 8px
  gap: 24px
  section: 88px
motion:
  pour: 240ms
components:
  button:
    backgroundColor: "{colors.glaze}"
    textColor: "{colors.paper}"
    rounded: "{rounded.cup}"
---

# Clay cups

## Colors

The page is the shelf in the potter's window: pale wood, dark letters, one glaze.

- **Glaze** (`{colors.glaze}`): what can be pressed, and nothing else.
- **Ember** (`{colors.ember}`): one mark a page, where the kiln is open.
- **Ash** (`#c9beac`): the lines between the cups.

| Token | Value | Use |
|---|---|---|
| `{colors.paper}` | #f6f1e7 | the shelf |
| `{colors.ink}` | #231f1a | words |
| `{colors.ink-soft}` | #5f574c | what stands under a cup, such as its height |

## Typography

- Titles are set in `{typography.title.fontFamily}` because its thin strokes look like a rim.
- Text never goes below `{typography.note.fontSize}`.

## Layout

- Cups stand `{spacing.gap}` apart, and a shelf has `{spacing.section}` above it.

## Elevation

- A cup casts one shadow: `0 10px 24px rgba(35, 31, 26, 0.14)`.
- The shelf itself is lit by a gradient from `#f6f1e7` to `#e9dfcd`.

## Do's and Don'ts

- Do let a cup be larger than its words.
- Don't put a second glaze on a page.
