# Design Studio

Keepers draw web pages, cards and slides here and change them. A page is
ordinary HTML and CSS. Each version of it is a numbered draft, such as
`slow-bread/4`, that never changes: an edit makes a new number. Every draft is
drawn in a Chromium on this machine and measured, and the Keeper reads what is
broken and what its edit did to the rest of the page.

## Install in a workspace

masc brings the worker (`masc-addon-worker design-studio`) and the program that
draws. That program needs two things on the machine that runs masc:

- Node.js 22 or newer on the `PATH` of masc.
- A Chromium. It takes the newest one that Playwright has put on the machine,
  or else an installed Chrome or Chromium. It never downloads one.

Without Chromium, drafts are still kept and the answer says what is missing.
Without the engine or Node.js, `design_draw` can keep a page without foundation
text. Calls that need the engine, including `design_edit` and `design_draw`
with foundation text, return an error before saving. Saved drafts can be drawn
when somebody looks at them after the missing component is available.

Put [this declaration](../../docs/examples/lane-addons/design-studio.toml) into
`.masc/config/lane-addons/`, or paste it into **Lanes → Add-ons**. Install the
package once: two installations with the same tools are both left out of what
Keepers can call. `arguments` can hold two options, each with a whole path:

| Option | What it names |
| --- | --- |
| `--folder` | A folder of this machine with the pictures that pages use. Register the same folder as a shared folder and give it to the Keepers that draw. They put files there with `keeper_artifact_transfer`. |
| `--browser` | The Chromium to draw with, when it should not be the one that is found. |

A masc that you build yourself has the program that draws when
`scripts/build-design-studio.sh` ran before `dune build`.
`scripts/install-local-build.sh` runs it, and goes on without it, with a
warning, where Node.js 22.18 or pnpm is missing.

## What a Keeper calls

| Tool | What it does |
| --- | --- |
| `design_read` | Without arguments it says how to write a page and lists the designs that the Keeper may enter. It also reads a design, a draft, or one element of a draft (`slow-bread/4#e12`). |
| `design_draw` | Keeps a page as a new draft, draws it, and answers with what is broken and one picture. |
| `design_edit` | Makes a new draft out of an old one: by exact edits of the page, by lines of its foundation, or with the colours, letters or sizes of another draft. It answers with what changed, what followed from that, what nobody asked for, and what stayed. |
| `design_look` | Shows a draft, an element of it, or up to six drafts beside each other. |

By default, only the Keeper that created a design can read or change it.

The same call from the same Keeper makes one draft, however often it comes, so
a call whose answer was lost can be sent again. A refused call has kept nothing.

`design_read` brings a short guide on how to write a page. The Skill
[design-studio](skills/design-studio/SKILL.md) comes with the package and goes
further: how to find a direction in the subject, what gives a page its form, the
language of a foundation line by line, Korean type, and what is different about a
card, a poster, a slide or a screen to work with.

## What it takes and what it sends

A page is drawn without scripts and without a network, in a Chromium that keeps
its sandbox and gets none of masc's environment variables. One drawing may take
60 seconds of processor time, 300 seconds by the clock and 3,000 MB.

The only things that go out are names of fonts: `design_draw` and `design_edit`
fetch the fonts of a page from Google Fonts when they are not here yet. Reading
and looking never fetch anything.

masc hands one call at a time to an installation, so a call waits ten seconds at
most for the program that draws. A drawing that takes longer goes on after the
answer, and `design_look` shows it later.

## Where it is kept

Everything lies in the state folder of the installation.

| Name | What it holds |
| --- | --- |
| `design-1.sqlite3` | Designs and drafts, and what came of drawing them. |
| `kept` | The texts and pictures of the drafts, each under its SHA-256. |
| `names` | The last number that was given out for each design. Keep it: with it a number never means two drafts. |
| `drawn`, `fonts` | Pictures of the drafts, and fonts that were fetched. Both can be deleted while masc is stopped. They are made and fetched again. |

The lane `design/drafts` has a row for each of the newest hundred drafts, and
the output `drafts` rings once for each new one. A row names the draft and
its creator. The creator can read the draft with `design_read`. Receiving
the signal does not grant another Keeper access to the draft.
