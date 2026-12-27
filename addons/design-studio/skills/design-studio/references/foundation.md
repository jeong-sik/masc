# The foundation, line by line

A foundation holds the decisions of a design, one a line. The page uses them by name. Another
foundation with the same names fits under the same page, which is why a person can take the
colours of one draft and the letters of another.

```
foundation october-clay "a potter's shop, open one weekend a month"
screen = 390px..1440px
colour
  paper       = oklch(0.96 0.004 174) | dark: oklch(0.2 0.01 50)   because the clay is white
  ink         = over(paper, #1b1916, #f4efe6)
  ink.soft    = mix(ink, paper, 35%)
  glaze       = clear(oklch(0.46 0.13 262), paper, 4.5)            because the pots carry one cobalt line
type
  title.face  = "Gowun Batang", serif
  text.face   = "IBM Plex Sans KR", sans-serif
  text.lead   = 1.6
scale
  text.size   = 16px..18px
  title.size  = text.size * (2.6..4)                               because the pot is seen first
space
  gap         = 12px
  gap.section = gap * 5
  measure     = 30em
shape
  rule.width  = 1px
motion
  quick       = 120ms
keep contrast(ink.soft, paper) >= 4.5
keep area(glaze) <= 4%                                             because cobalt was dear
```

## Lines

- The first line is `foundation name "what it is for"`. A line that begins with `//` is a comment.
  Indents and extra spaces mean nothing.
- `name = value` stands under its heading: `colour`, `type`, `scale`, `space`, `shape` or `motion`.
  Another design takes whole headings, so the sizes of words stand under `scale` and their faces,
  weights and line heights under `type`. Only `screen` stands above the headings.
- A name is made of small letters, digits and hyphens, with dots between its parts. `title.size` is
  `var(--title-size)` in the page. A name may be used before the line that decides it.
- Under `type`, fonts are listed as in CSS, and need no quotes: `Pretendard, Noto Sans KR, sans-serif`. One
  word in small letters that stands alone is the name of a line, as in `text.face = title.face`.
- `| dark: value` is the value on a dark screen, drawn with the frame `1440 dark`. A value that is
  made of names which change in the dark changes with them, as `ink` and `glaze` do above.
- `because` ends the line and holds the reason.

## Values

| Written | What it is |
|---|---|
| `16px` `0.02em` `120ms` `35%` `12deg` `1.6` | A number with its unit, or with none. There is no rem, vw or ch |
| `16px..18px` | A length that changes linearly with screen width. A changing value must resolve to px. With `text.size` in px, `text.size * (1.3..1.1)` works. The engine rejects `1.3..1.1` on its own |
| `text.size * (2.6..4)` | Sums with `+ - * /`. The brackets are needed because `..` binds last. In a product one side is a plain number; what is added has one unit |
| `#2d54a0` `oklch(0.46 0.13 262)` `oklch(0.2 0 0 / 60%)` | A colour, optionally with an alpha channel |
| `mix(ink, paper, 35%)` | Ink, moved 35% of the way to paper |
| `alpha(ink, 8%)` | Ink that lets 92% through |
| `over(ground, a, b)` | The colour with better contrast on the ground, which must be opaque |
| `clear(colour, ground, 4.5)` | Lighten or darken the colour just enough to reach the given contrast. The ground must be opaque |
| `"Gowun Batang", serif` | Families in the order of choice, the generic one without quotes. Any family of Google Fonts, and Pretendard (also JP and Std), SUIT, SUITE, Wanted Sans, D2Coding and Spoqa Han Sans Neo |
| `curve(0.2, 0, 0, 1)` | An easing |
| `shadow(0, 2px, 12px, alpha(ink, 12%))` | Across, down, blur, colour |
| `own("Noto Sans KR", sans-serif)` | Families that are drawn as large as they are by themselves. Only for the fonts of a product that is there already |

Faces are levelled: at one size the letters of every family come out equally high, so a face that
is drawn small needs no larger number. `font-weight` picks the nearest weight that the family has.

A product draws its fonts as they are, so what is read from one has them in `own( )`: 16px are as
large in the drawing as they are there. Leave it so, and write a new design without it. A font has
one size in a page, so one line with `own( )` counts for its fonts wherever they stand.

## Promises

`keep measure <= bound`, `>=`, `=`, or `in low..high`. A promise is measured in every drawing, at every
frame, and again after every edit. There is one promise about a thing.

| Measure | What is measured |
|---|---|
| `contrast(A, B)` | The contrast of A on the ground B, from 1 to 21. B must be opaque in both light and dark modes |
| `area(A)` | The percentage of the picture painted in A. What a photograph shows does not count. A must be opaque in both light and dark modes |
| `hues` | Families of hue that are seen; greys and photographs do not count |
| `faces` `weights` | Different families, and weights, in which words are set |
| `lead` | The line height of running text, as a multiple of its size |
| `sizes` | Different sizes of words |
| `smallest` | The smallest words, in px |
| `line` | Characters in a line of running text |
| `edges` | Left edges from which nine lines in ten start |
| `boxes` | Things that look like a box: a shadow, three borders, or a fill with round corners |
| `nest` | How many such boxes lie inside each other |
| `touch` | The shorter side of the smallest thing to press or to type into, in px, on a phone, which is a frame less than 700 wide. A link in a sentence does not count, and a box to tick counts together with its label |
| `screens` | The height of the page, in screens |
| `radius` | The roundest corner in px; circles do not count |
| `shadows` | Things with a shadow |
| `motion` | The longest transition or animation, in ms |

`contrast` compares two decisions. Where the ground is a gradient or a pattern, give the place that reads worst a
name of its own and promise against that one.

`touch` asks how large each thing is, however much room there is around it. The kind `touch` in `data-meant` is
about something else, words at the side of their box.

`keep line in 24..36`, `keep motion <= 300ms`, `keep sizes <= 5`. When the drawing has nothing to measure,
such as `line` on a page without running text, the report says so and the promise is neither kept nor broken.
A promise that cannot be read, or whose colours are not decided in the foundation, is measured nowhere. The page
is drawn all the same, and the report says under `to fix` what is wrong with that line.

## Names that designs share

Use these for what they mean, and your page can wear the foundation of any other design. Decide only
those that you use, and add a name of your own when a decision fits none of them.

| Heading | Names |
|---|---|
| colour | `paper` the ground, `paper.alt` the ground of a part that stands apart, `ink` words, `ink.soft` lesser words, `rule` lines, `accent` the colour that calls, `accent.ink` words on it |
| type | `title.face` `text.face`, `title.weight` `head.weight` `text.weight`, `title.lead` `text.lead` line heights, `title.track` letter spacing in em |
| scale | `title.size` `head.size` `lead.size` `text.size` `note.size`, from the largest words to the smallest |
| space | `edge` the margin of the page, `gap.tight` inside a group, `gap` between things of a group, `gap.wide` between groups, `gap.section` between sections, `measure` the width of running text |
| shape | `radius` boxes, `radius.control` buttons and fields, `rule.width` lines |
| motion | `quick` `slow` in ms, `ease` a curve |

`paper`, `ink`, `text.face`, `text.size`, `text.weight`, `text.lead` and `text.track` are put on the page itself, so the
page needs no rule for them. Every other name holds only where the page uses it. A title without
`font-family: var(--title-face)` keeps its letters when the page wears another foundation.

## Drawn without a page

A foundation can be drawn before there is a page: leave `page` out of `design_draw`, or let `design_import` read one
off CSS, design tokens, a Tailwind theme or a `DESIGN.md`. The drawing shows what the lines decide, in use. Draw one
when the decisions themselves are asked for, such as the look that five pages will share. For a single page, begin
with the page: its skeleton comes before its colours.

- A colour takes the share that its promise gives it (`keep area(glaze) <= 4%`), and its `because` is written on it.
  A colour with neither stands among the others, as large as they are. When nothing stands out in the drawing,
  say in the lines what stands out.
- It has no words but yours: what the foundation says of itself, and its reasons. Write them in the language of
  the page, so that its letters are seen.
- Lines that lie on each other at the lead you decided are moved apart there, and a note names that lead. On a
  page they would lie on each other.
- Change it by its lines. Its elements belong to nobody and cannot be edited.
- Promises about a page, such as `sizes` or `line`, are measured once there is one.
- It is not the beginning of a page. It is arranged by what was decided, and a page by what a reader came for.

## Changing lines

`design_edit` takes a `foundation` text with only the lines that change.

```
title.size = text.size * (3..4.6)
shape
  radius = 2px
drop keep sizes
drop glaze.pale
```

A name that is there gets its new value in its old place. A new name stands under its heading.
`drop` takes a line out. `take: {"colour": "october-clay/2"}` brings every line under a heading from another draft, along with what those lines need. Your own promises stay and are measured again.

If `design_draw` saves a draft without drawing it because a name cannot be read, needs one that is not
there, or stands in a cycle, use `design_edit` on the saved draft and send the corrections.

If `design_edit` rejects a call, it saves none of that call's changes. Fix the reported
problem and resend the full edit, including any other foundation lines, `page`, and
`take` changes you still want.
