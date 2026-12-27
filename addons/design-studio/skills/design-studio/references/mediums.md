# What changes with the medium

`frames` takes a width (`390`), a fixed size (`1080x1350`), or a named preset (`slide`, `og`, `poster`, `card`, `a4`, `email`), optionally followed by `dark`. A size that the brief names comes before those below.
A page of fixed size fills it exactly: give its outermost element that width and height, and write sizes as single
values, since nothing has to grow. Its foundation needs no `screen`. A3 is `1123x1587`.
A width alone has the height of a screen, 844px below 700 and 900 from there. `100vh` is that height, and a page that
is longer is drawn whole.

| Medium | Frames | What decides |
|---|---|---|
| Web page | `390` `1440`; the narrowest of `screen` is measured too | The phone first. The wide screen is another arrangement, not more air |
| Screen to work with | `390` `1440`, `1440 dark` if used at night | How much is seen without scrolling, and how fast a wrong row is found |
| Picture for a link | `og` (`1200x630`) | Read at a width of 300px: a title from 72px, nothing small. Services crop it to 2:1, so what matters stays 60px from the sides and 75px from top and bottom |
| Poster, card | `poster` (`1080x1350`), `card` (`1080x1080`), `1080x1920` | Two distances. From across the street one thing, and right after it what that is, unless the name says so. From an arm's length when and where. Little in between |
| Slide | `slide` (`1920x1080`) | Read from the back of a room: title from 72px, words from 28px, notes from 20px, 72px of margin |
| A4 sheet | `a4` (`794x1123`) | Words from 12px (9pt). Colours are those of a screen; a print shop has to turn them into ink |
| Mail | `email` (`600`) | Tables and old styles; drawn here at 600px, though nothing checks how a mail program shows it |

**Screens to work with.** Start from what the person does all day, not from numbers about the work: a row of large
totals above a table is only right when somebody acts on the totals. Dense is kind here. Rows of 28 to 40px, digits
aligned, thin lines instead of boxes, the thing to change visibly a field. Say what is wrong where it is wrong, in words
or in a mark, not in colour alone. Then draw what the first page does not show, as a page of its own: the longest name, no rows at
all, a row that is wrong, the field that somebody is typing in.

**Charts.** Only from numbers that you were given. The title says the finding in a sentence. Begin with everything
grey and colour what is to be seen. Write the name at the line or the bar instead of in a legend. Bars start at 0. Up to
five colours. Risks as 「10명 중 3명」. Made-up rows carry 「예시 데이터」 on the picture.

**Slides.** The title is a claim in one sentence, and the slide shows its proof: a chart, a picture, a comparison. The
title stands at the same place on every slide of a kind. The source stands at the foot. A talk is one draft: each slide is
a page in an element of its own, such as `<section data-page="cover">`, and `slide` is the only frame. They number
themselves: `counter-reset: n var(--page-number) m var(--page-count)` on an element that stands outside of them, and
`content: counter(n) " / " counter(m)` in its `::before`.

**Motion.** It explains why something has changed: 100 to 200ms for a control, 300 to 400ms for something large, coming in with
`curve(0, 0, 0, 1)` and leaving faster with `curve(0.3, 0, 1, 1)`. A drawing shows the page
once everything has ended that ends, and what never ends at one instant, so it cannot show what is missing before
something has moved. Turn it off under `@media (prefers-reduced-motion: reduce)`, and what moves for longer than five seconds needs a way
to stop it.

**Icons.** One set with one thickness of line, and only where a sign is found faster than its word.

**Mail** needs tables and old styles. It can be drawn here, but nothing checks how a mail program shows it.
