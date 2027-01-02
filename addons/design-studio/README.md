# Design Studio

Keepers draw web pages, cards and slides here and change them. A page is
ordinary HTML and CSS. Each version of it is a numbered draft, such as
`slow-bread/4`, that never changes: an edit makes a new number. Every draft is
drawn in a Chromium on this machine and measured, and the Keeper reads what is
broken and what its edit did to the rest of the page.

To set it up and choose a first design, read the Korean guide:
[디자인 스튜디오 사용법](../../docs/guides/design-studio.md).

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
| `--folder` | A folder of this machine out of which Keepers can hand over files, beside those that masc keeps. Register the same folder as a shared folder and give it to the Keepers that draw. |
| `--browser` | The Chromium to draw with, when it should not be the one that is found. |

A masc that you build yourself has the program that draws when
`scripts/build-design-studio.sh` ran before `dune build`.
`scripts/install-local-build.sh` runs it, and goes on without it, with a
warning, where Node.js 22.18 or pnpm is missing.

## What a Keeper calls

| Tool | What it does |
| --- | --- |
| `design_read` | Without arguments it begins with the projects and with the designs in none that the Keeper may enter. Then come the drafts that people chose last and the newest releases, in whichever design, and how to write a page. With `project` it reads one project: the foundations that its designs wear, their parts, and the draft that stands for each design. It also reads a design, a draft, one element of a draft (`slow-bread/4#e12`, or `slow-bread/4#bread-day/e2` for one inside a part), what people were asked about a design and what they answered, or the words that they left at places of its pictures. A release (`slow-bread@1.0.0`) and its files are open to every Keeper. |
| `design_draw` | Keeps a page as a new draft, draws it, and answers with what is broken and one picture. A foundation can come before there is a page: a specimen is drawn then, which shows in use what it decides. |
| `design_edit` | Makes a new draft out of an old one: by exact edits of the page, by lines of its foundation, or with the colours, letters or sizes of another draft or of a release. It answers with what changed, what followed from that, what nobody asked for, and what stayed. |
| `design_look` | Shows a draft, an element of it, or up to six drafts beside each other. It also shows what a drawing at rest does not: an element under the pointer, with the focus or in another state, the page with longer texts or empty lists, several of these beside each other, and how it stands at instants after it has opened. |
| `design_show` | Puts up to five drafts before a person with one question, the one thing that they decide and, if the Keeper says so, why it asks. Or it takes a question back. |
| `design_release` | Packs a draft as files under a version, and answers with the files, what is otherwise since the last version, and what did not come along. |
| `design_import` | Begins with something that was made elsewhere, such as a screen that exists: reads a foundation off it, and keeps it as a draft. It answers with what it found, and with what did not come along. Of a picture it tells the colours to choose from, and makes no draft. |
| `design_project` | Puts designs into a project, or takes them out of theirs. |
| `design_invite` | Lets another Keeper in to a design of the one that calls it. It tells that Keeper nothing: `masc_keeper_delegate` asks it. |
| `design_pin` | Leaves words at an element of a draft, such as `slow-bread/4#e12`, under the name of the Keeper. Keepers read them with `design_read`, and people see them on the board. On a question they show only after its answer. |

Only the Keeper that made a design can read or change it, and those that this
Keeper or the operator lets in. A Keeper that the operator took out comes back
only through the operator. What people were asked, what they answered and what
was released is open to every Keeper. So is which designs are in a project, and
whose they are.

The same call from the same Keeper makes one draft, however often it comes, so
a call whose answer was lost can be sent again. A refused call has kept nothing.

`design_read` brings a short guide on how to write a page. The Skill
[design-studio](skills/design-studio/SKILL.md) comes with the package and goes
further: how to find a direction in the subject, what gives a page its form, the
language of a foundation line by line, Korean type, and what is different about a
card, a poster, a slide or a screen to work with.

## Projects

A project holds designs that belong together, such as the screens of one site. It
is a name that they have, and it is there as long as one of them has it. A design
belongs to one project at most.

A new design that is given the foundation of another one comes into the project
of that one. `project` in `design_draw` or `design_import` names another project,
and `design_project` moves designs that are there already. Nothing is guessed from
the name of a design or from who made it.

To go on from what is there a Keeper has to come into those designs. Whoever the
operator asks on the board for a new design of a project is let in to every design
that is in it by then. Any other Keeper reads whom to ask.

What the designs of a project have in common is written down nowhere. It is read
off the draft that stands for each design: the last one that a person chose, or
the newest that was drawn from it since they were asked. Where nobody chose it is
the newest of all. So the foundation that most of them wear, and the parts, are as
new as the drafts are.

## Files that a Keeper hands over

`design_draw` takes the pictures and fonts of a page, and `design_import` what it
begins with. masc keeps finished downloads, long tool results, what a Keeper
exported from its workspace, and attachments. The Keeper names such a file by its
SHA-256 or its id, and masc hands it over with the call. A file of the shared
folder is named by its path in there.

With one call masc hands over 32 MiB at most for all pictures together, as much for
all fonts, and as much for what is imported. It refuses more before anybody is
asked for an approval. Design Studio reads 20 MiB of one font at most, and 1 MiB of
a page, a style sheet or tokens. It refuses more afterwards.

## What it takes and what it sends

A page is drawn without scripts and without a network, in a Chromium that keeps
its sandbox and gets none of masc's environment variables. One drawing may take
60 seconds of processor time, 300 seconds by the clock and 3,000 MB.

The only things that leave the machine are names of fonts: `design_draw`,
`design_edit`, `design_show`, `design_release` and `design_import` fetch the
fonts of a page from Google Fonts when they are not here yet. Reading and looking
never fetch anything.

A few free families that Google Fonts does not have, such as Pretendard, come
from the repositories of their makers on GitHub. masc knows each file by its
SHA-256 and refuses another one.

A call of a Keeper waits thirty seconds at most for the program that draws, and
one of the board ten. A drawing that takes longer goes on after the answer, and
`design_look` shows it later. Other calls are answered meanwhile. The program
starts when a Keeper reads how to write a page, or when a call first needs it. It
ends, with its Chromium, 15 to 30 minutes after a Keeper last read that or a call
last needed it.

No Keeper has to look at a draft again for the board to show it. A draft there
that has no picture is drawn by itself, the newest first and one at a time, as
after an update of masc that cannot read the old drawings. A Keeper who draws
meanwhile waits for one of them at most.

## What was made elsewhere

A change to a screen that exists begins with its page. It becomes the first
draft, and what is to be otherwise is an edit of it. `design_import` takes the
text itself or a file, and `from` says what it is:

| `from` | What it is |
| --- | --- |
| `page` | A page, HTML with its styles in it, as it stands after its scripts have run. |
| `css` | A style sheet with custom properties. |
| `tokens` | Design tokens as JSON. |
| `tailwind` | A style sheet with a `@theme`, as Tailwind 4 has it. |
| `design.md` | A `DESIGN.md`. |
| `picture` | A photograph or a poster. It comes as a file, and can have more than 1 MiB. |

A Keeper saves a page that runs with a script of the skill, which it sends to the
page through the browser tools of masc. The script puts the page as it stands into
one file, with its styles and pictures. It sends nothing anywhere, and what stands
in fields for passwords stays out.

Its colours, letters and sizes become lines of a foundation. A page comes along,
with these names in the place of its values. It is drawn with them and held
against the original, and a value that came out otherwise is put back. The others
have no page, so their draft holds a foundation alone, which pages of any design
can wear.

A picture does not say what its colours are for, so no draft comes of it. The
answer lists the colours that could be paper, ink and accent, each with a place
where it is seen, and the Keeper writes those that it chooses into a foundation.

No script of a page runs, and nothing that it points to is fetched. What did not
come along is listed with the reason, and stays with the draft (`design_read`
with `"what":"losses"`). So does the original.

## How a person chooses

`design_show` draws the order of the drafts by lot and hands masc a question,
which waits with the other questions for the operator. Above it stands what the
person decides, as the Keeper said: the look, the build, the parts, the words, or
whether a draft is ready to go out. Under it can stand why the Keeper asks, in its
own words. The person takes one of the drafts, says that they are alike or that
none will do, or answers in words. Words alone choose no draft. Where the drafts
differ in colours, letters or sizes, they can say that this was the reason. For
whoever wants none of them the dashboard has a few sentences ready. A touch
writes one into their words, where they can change it.

Nobody else can answer: there is no tool that writes down a choice for somebody.
The first answer stays, with the account of whoever gave it and with the pictures
that they saw. masc sends it to the Keeper that asked, as a message of that
person. A draft that was chosen stands at the top of `design_read` for every
Keeper, with when, for what, why and in which words it was chosen.

masc has no names of people. The board calls a person's own answer 「나」 and shows
the beginning of the account for anybody else's. The account is neither in what a
Keeper reads nor in the files of a release.

Where masc has nobody to ask, the question ends at once. The answers of the
design say so with the reason, and so does the next `design_show`.

A design has one open question. Another one takes its place, and a Keeper that
heard the answer somewhere else takes the question back and says what it heard.

The dashboard reads designs, questions, pictures and the files of releases
through `lane_operator`, which masc lets only the operator call. There the
operator also lets Keepers in to a design, and leaves words at a place of a
picture, about the element that they pick there. The board sends them to the
Keeper that drew the draft as a message of the operator, or with the answer
while a question about that draft waits for one. `design_read` tells them to the
Keepers of the design, each with its element, until the operator takes them away.

## Sharing an interaction

Use `design_flow` to save a named sequence of interactions and step comments for a numbered draft.
Read the revisions with `design_read` and `"what":"flows"`. A Keeper needs access to the design
to read or revise them. A release excludes these records. A JSON file exported separately from
the board includes the comments. See the
[example and every kind of step](skills/design-studio/references/flows.md).

## What goes out

A release, such as `slow-bread@1.0.0`, is one tar that needs nothing of the
studio. It holds the page as it was drawn and as it was written, its
foundation, the same as CSS, as a Tailwind theme and as design tokens, its parts
as components for any page and for React, its pictures, its fonts with their
licences, and the drawings. As long as there is no page, the specimen of its
foundation goes out instead. `DESIGN.md` in it says how to build with it.
`release.json` lists every file with its SHA-256 and says what a format had no
place for.

A draft that a person chose can be released by every Keeper, also by one that
may not read it. A draft that nobody chose can go out, too, by a Keeper that may
enter its design. The release says so, and still does when somebody chooses the
draft later. A draft that was drawn without one of its fonts does not go out.

A release never changes. The same draft stays the same release, however many
others went out since. Only when somebody chooses it later does it become another
one. The first number of a version goes up when a name or a part is gone, or when
the promises are not the same ones any more, the second when a name or a part is
new, and the third for everything else. A version whose release could not be
saved stays empty. The same call goes out under the next one.

The board gives the operator the same files of any draft, packed when it is asked
for them. No release is made of that and no cable carries it, so nobody wakes up
because somebody looked at some code. Their `release.json` has no `version`.

## Where it is kept

Everything lies in the state folder of the installation.

| Name | What it holds |
| --- | --- |
| `design-1.sqlite3` | Designs, the projects that they belong to, drafts and releases, what came of drawing them, what an import left out, and what people were asked and said. |
| `kept` | The texts, pictures and font files of the drafts, what was imported, the drawings that a person was shown, and the releases, each under its SHA-256. |
| `names` | The last number and the last version that were given out for each design. Keep it: with it neither ever means two things. |
| `drawn`, `fonts` | Pictures of the drafts, and fonts that were fetched. Both can be deleted while masc is stopped. They are made and fetched again. |

Four lanes have a row for each of the newest hundred of their kind, and an
output that rings once for each new one. A row says which one it is and whose,
that of a choice also why it was made and what the person said, and that of a
release whether its draft had been chosen. The bell lets nobody in:
`design_read` shows a draft to those who may read its design, and what a person
chose and what was released to every Keeper.

| Lane | Output | A row for |
| --- | --- | --- |
| `design/drafts` | `drafts` | each draft |
| `design/to-choose` | `to_choose` | each question that a person was asked |
| `design/picks` | `picks` | each draft that a person chose |
| `design/releases` | `releases` | each release |
