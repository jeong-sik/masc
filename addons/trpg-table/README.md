# TRPG table

To set the table up and play, read the Korean guide: [TRPG Add-on 사용법](../../docs/guides/trpg-table.md).

A tabletop role-playing table as one Lane Add-on. The table holds the state,
rolls the dice and asks: for each scene, for what each character does and for
the story of the next campaign. It offers no tool. Whoever a Patchbay cable
leads a question to answers it, and so does a model that `runtime.toml` names
for it. The table knows the shape of each answer and never who gives it.

## The questions

Each question is an exact output of the package. A request carries everything
that its answer needs, and the JSON Schema that the answer is checked against.

| Output | Asked | The answer |
|---|---|---|
| `narrate` | when a campaign opens, and after each round | The scene and its choices, or the epilogue once the end is decided |
| `seat_1` to `seat_4` | once a scene is told, all at the same time | The number of the choice the character takes, and how it goes about it |
| `next` | once a campaign ended whose `then` is `next` | The premise, the goal, the ruleset and the difficulty of the campaign that follows |
| `draw` | with each scene, in a campaign opened with `pictures` | The scene as shapes (see Pictures) |

A seat's number is its place among the characters that are not the operator's,
so a cable leads each seat to whoever plays it. A campaign opens with four
such seats at most. The operator's own seat is asked by a question on the
Add-ons screen.

A walk keeps no memory from one request to the next. So a seat is told the
story so far: its character, the others, the tracks, the scene, and each
earlier round with what every seat did and what it came to. The next campaign
is asked for with the tallies of the last ones, the epilogue and the rulesets
with their widest numbers. What does not fit the frame leaves out its oldest
rounds or campaigns first.

The host keeps the text of a request under its id, so a request does not
change while it is open: another seat that declares, or an operator who sits
down, leaves it as it was.

## The rack

The Dashboard ships a preset, `preset-trpg-table`: three walks and the cables
that lead the questions to them.

| Cable | From | To |
|---|---|---|
| `scene-asked` | `addon:trpg-table/trpg-table.out.exact:narrate` | `walk:storyteller.in.run` |
| `seat-1-asked` | `addon:trpg-table/trpg-table.out.exact:seat_1` | `walk:player-1.in.run` |
| `seat-2-asked` | `addon:trpg-table/trpg-table.out.exact:seat_2` | `walk:player-2.in.run` |
| `next-story-asked` | `addon:trpg-table/trpg-table.out.exact:next` | `walk:storyteller.in.run` |

A table is played like this:

1. Apply the preset, name an operator Keeper in each walk and turn the patch
   on. One Keeper can host several.
2. Open a campaign with the `open` action: its premise, its goal, its language
   and its party. With `then` set to `next`, campaign follows campaign until
   the operator says `stop`.
3. To play a character, the operator is in the party with `operator` true, or
   sits down later with `sit`. The table then asks that character what it does
   each round.

A third and a fourth seat each take one more walk and one more cable. A
`runtime.toml` table for an output answers in place of its cable.

## A round

1. The table asks for the scene (`narrate`). In a campaign opened with
   `pictures`, the write that keeps the scene also asks for its picture.
2. Once the scene is told, every seat that stands is asked at once, and the
   answers come in any order. The table rolls the dice of each as it comes.
3. The last answer closes the round. Its result is counted, and the next
   scene is asked for.

An answer that cannot be used ends the turn of its seat all the same: a choice
that the scene does not offer, another shape, or none at all. The seat holds
back that round, and the declaration says why. So a round never waits for a
seat that has been answered for.

A model that answers out of shape is asked once more, with the reason, when that
is the first thing to go wrong with a scene, the epilogue or a next story. The
operator is asked about every later answer that cannot be used, also when what
went wrong before was something else. They are asked at once when no model
answered, when the model did not take the request (`input_refused`), when its
answer was cut at the output limit (`output_limit_reached`) and when a narration
is too long to keep. They have the scene asked for again or end the campaign. A
next story waits for them in the same cases: `next_last_refused` on the table's
row says why, and the `then` action asks again. The log holds the
table's own second request for a next story as a `then_set` on the line of the
`next_refused`.

### Choices and tracks

A scene offers two to four choices. Each names what it is, the ability it is
rolled with, its difficulty class, how far a success moves the goal track,
how many hit points a failure costs the seat that failed and how far it
moves the danger track, and at most one item a success finds. A seat takes
one choice by its number and says how; the table rolls that choice's
ability against its difficulty.

A closed round comes to one result, read from the scene and the rolls:

- Each choice some seat succeeded on raises the goal track by its gain, once.
  Its item goes to the first seat that succeeded on it.
- Each choice some seat failed on raises the danger track by its danger,
  once, and costs every seat that failed on it its hit points.
- A round nobody rolled in raises the danger track by the ruleset's idle step.

The ruleset sets each track's length. After a result, the party down decides
the end first, then a full goal track, then a full danger track. Once an end
is decided no round is played: the next narration tells the epilogue of
that end, and the epilogue ends the campaign as decided.

A campaign ends once, as one ending: the goal met or missed and the party
down, each only as the tracks or the party decided it; stopped by the
operator when the operator sends `end` or ends a table where the model's
answer could not be used; or broken when the Add-on cannot go on (a decision
the host brought no answer to, an operator's answer or a narration the
replies cannot hold, a narration request that does not fit the frame). A
broken end names only its cause; the host's words stay on the line of the
answer they came with, when that line fits. The operator's `end` after an
end is decided ends the campaign as decided. The model never ends a
campaign: it offers the choices, and the dice and the tracks decide. A refused
answer is never repaired. Once it is the operator's, they choose between
asking again, with the reason told to the model, and ending. Words
the operator writes in place of a choice ask again too. The model reads them
with the reason until the scene is narrated. The `end` action is refused
while the Add-on asks the operator a question: a campaign that ends empties
the host's requests and would leave the question open there.

Every reply that shows the table fits `max_reply_bytes`: the rows, an
action's reply and the host's requests. Each write is measured before it is
written: the action's reply with the rows and the screen's row at its widest,
and each request the host then lists. While the campaign is played, the write
is also measured with each end that may follow it on its own: the operator's,
and each broken one. The worker measures the serialized end time and elapsed
seconds at their widest independently. Neither reserved value is recorded.
While a picture or the next story is waited for, the write is measured with
that answer refused too. A write that does not fit is refused and nothing is
written.

An answer the host delivers that does not fit is kept as the lines that stand
for it: a refused narration, a seat that holds back, a refused picture or a
refused next story. When those do not fit either, the campaign ends on that
line alone, which the write before made sure fits. It made sure of the refused
picture and the refused story too, so neither ends a campaign, and what comes
after the end is kept as well (`proofs/trpg_answers`). An
export carries the whole log and is not measured: past the frame it is an
error reply, and nothing is written.

The worker measures the current UTF-8 reply with its actual JSON-RPC ID and
trailing newline before appending an action or a host answer. Future host
requests use the widest integer ID the host can issue. An ID that leaves no
room for even a minimal error closes the stream without dispatch. A protocol
error keeps its code and can drop its message. A tool list that cannot fit
returns a protocol error.

## The operator's actions

The operator acts through `masc_lane_act` or the form on the Add-ons screen.

| Action | What it does |
|---|---|
| `open` | Opens a campaign when none is played: a premise, a goal, a language and a party, and if named what follows it (`then`), a theme, a ruleset and `pictures`. A character without `abilities` is dealt its scores |
| `sit` | Seats the operator at a table that has no operator |
| `resolve` | Closes the round with the declarations that came, without waiting for the rest |
| `then` | Sets what follows the campaign, `next` or `stop`, while it is played or after its end. After a next story that opened nothing, it asks for another |
| `end` | Ends the campaign |
| `export` | Returns the log of the campaign opened last, or of the one its `campaign` names |

A refused action that never reached a write returns `failed_before_effect`.
If an append or sync failed, `outcome_unknown` means that the log may already
contain the turn. Read the table and its exported log before deciding whether
to act again.
The host already retains the action ID. When space is tight, the worker may
omit its copy of that ID and the detailed error to keep the observation.
If reading the table again fails or the new view cannot fit, the receipt
carries `"output": null`. The host keeps its last observation at the same
sequence. A later successful observation shows the table as recovered.

A row action, **라운드 마감**, on the table's row sends `resolve` for the round
the row shows. The Dashboard draws it on the Add-on's page, above the action
form.

## The screen

The worker serves the table's screen itself, on a loopback port of the machine
it runs on. `--screen-port` in `lane.toml` names the port. The `trpg/screen`
reading in the Add-ons tab shows the address to open in a browser there, or
why the worker could not take the port. The table plays on without its
screen, and the worker tries the port again until it gets it.

The screen is the table as text, drawn on a canvas: the goal and danger
tracks, the party with its hit points and what it carries, the scene being
played with each choice and what it rolls, gains and costs, the choice each
seat took and its dice, the round before, the epilogue, and what the table
waits for. The
package lays out every line (`lib/trpg_table/trpg_screen.ml`), and the worker
tells the page how:
how many columns a line has, which letters take two of them, and which
letters are a rule or a bar of hit points, which the page draws its own way.
The page puts each letter on the column the package counted for it, so a line
keeps its shape whatever the font. It draws nothing until it has read the
layout and the themes, and a read that fails is made again when the page next
shows a frame.

The page lists the campaigns, each with a label that the package words in that
campaign's language (`/api/campaigns`). The stream counts how many times the
list changed, which is when a campaign opens or ends. It sends the count in a
`list` event, and in `table` when it starts again, so a page that was away
reads the list again when the count is not the one it read. A list the page
could not read is said under the deck until a read of it works.

A campaign is opened under a theme, and its first line keeps the theme.
The `theme` input of `open` lists the themes there are.
`screen/themes.json` holds them once: what each one looks like (paper, inks,
the cells of a bar, the mark of a rule and the dice), and which one a
campaign that names none is played under. The worker offers the names it
reads there, and the page draws by the same file.

### Frames and replay

A frame is the screen after one line of the log. The log is the only record:
a frame is the fold of the lines up to it, and each die shows the value its
declaration logged. A replay rolls nothing.

- Live: the page follows the newest frame through an event stream. The worker
  refreshes its frames after it answers each request, and the stream sends
  what is new. Each die the newest line rolled tumbles for about a second and
  lands on the value the table rolled. A die is labelled with its seat and its
  sides, and the last die of a check tells the check.
- Replay: the deck plays the campaign from its first line, one frame at a
  time, at the speed chosen on it. It steps back and forth and scrubs, and
  past the newest frame it is live again. A jump shows the dice landed. The
  page reads the frames it does not hold in pages as long as the worker
  allows, one request for each page, and keeps them.

Keys: space plays and pauses, ← and → step, Home goes to the first frame and
End goes live.

The last frame of an ended campaign tallies it under its ending: its score,
the rounds it closed, its checks, the characters still standing, and whether
the next campaign opens. A replay shows the tally as the table did.

A picker lists every campaign, the last first, each named in its own
language with its ending and score. Picking an ended campaign opens
`/?campaign=<n>`: the same page, reading that campaign's frames. An ended
campaign gains no line but the answers to its last pictures, so its page
follows no stream; going live goes to the page of the campaign opened last.
The worker reads an ended campaign's log with a reader of its own, on the
screen's thread, and keeps only the campaign read last, reading again only
the lines its log gained.

The frames the worker serves are one edition of the log. Every start of the
worker begins another, and so does each campaign opened, the first too, and
a log replaced under it: deleted, cut short or written anew. A new edition
is when the page lists the campaigns again. The worker is the log's only writer, so its reader
checks two things only: the file is shorter than it was, or the last line it
read is no longer where it was. A rewrite that keeps the length and that
line in place goes unnoticed by the screen and by the table alike, which
read the log the same way (`lib/addon_records`). The stream names the edition when
it connects and whenever it changes, and the page drops the frames it holds
of another one. A page that was showing a replay keeps its place if the new
edition reaches it; otherwise it goes live.

A tab can stay open while the worker is replaced by one of another package.
The worker writes the page's name into the page it serves, and the stream
names the page its worker serves now: a tab that shows another page loads
itself again. The worker reads the page's files once, before it takes the
port. A worker that cannot read them serves no screen and says why in the
`trpg/screen` row.

### Who can read it

The screen answers GET only, and only to this machine. A request whose Host
is not `127.0.0.1:<port>` or `localhost:<port>` is refused, and so is one
from another site's page (`Origin`, `Sec-Fetch-Site`). Another site can only
link to `/` for a person to open. The page runs only the package's
own scripts and styles (`Content-Security-Policy`). To watch from another
machine, the port needs a tunnel of its own; this package opens none.

| Path | Answers |
|---|---|
| `/` | The page: `screen/index.html` and its modules |
| `/?campaign=<n>` | The same page, for campaign `n` |
| `/api/campaigns?[before=<n>&]limit=<count>` | The campaigns numbered below `n`, or all, the last first: each one's `number` and its label in its language; how many there are, the number of the campaign opened last (`current`), and the count of list changes it is of (`listed`). A page names where the next one starts by a number, so a campaign that opens between two pages moves none. The tallies themselves are in the rows of `trpg/campaigns` |
| `/api/layout` | How the lines are laid out: their columns, the runs of code points that take two, the letters of a rule and of a bar, the grid a picture is drawn on (`picture`), and `limit`, the most frames one request gives |
| `/api/frames?after=<n>&limit=<count>[&campaign=<n>]` | The frames after line `n`, their edition, and how many lines the log holds: of the campaign opened last, or of an ended campaign `campaign` names; a campaign that did not end before the last opened is 404 |
| `/api/pictures?edition=<e>&round=<n>` | What the picture of round `n` came to in edition `e`, by the lines read by then: `drawing`, `drawn` with its `shapes`, or `refused` with its `reason`. A round asked no picture is 404; an edition the worker no longer serves is 409, and an ended campaign's page loads anew on it |
| `/api/live?after=<n>` | An event stream: `table` names the edition, how many lines it holds, the page served and how many times the list changed, then `frame` sends each frame, `list` the count when the list changes, and `problem` says why the log cannot be read; `Last-Event-ID` resumes it |
| `/themes.json` | What each theme looks like, and the default one: `screen/themes.json` |

Every number in a query and in `Last-Event-ID` is ASCII digits with no
leading zero: one count has one text, so `01` is refused as `1` is not.
A campaign the worker has seen end is read from its own log, so its frames
are served while the last campaign's log cannot be read. A worker that starts
while that log cannot be read has seen none end: it answers each campaign
with why the log cannot be read.

The page is plain JavaScript modules with no build step, and it draws in 2D
without WebAssembly.

## Outputs and effects for more cables

- `scene` selects `trpg/scene`. It changes once a round, so a cable from it
  carries each scene once and not each time a seat declares.
- `table` selects the status row, the characters and the declarations. It
  rings when any of them changes: who has declared, whether the campaign
  ended, whether the next one is asked for. A chronicler is woken from here.
- `campaigns` selects `trpg/campaigns`, one row for each of the last five
  campaigns. A campaign being played holds what it opened with and its
  `then`, so the row changes when a campaign opens or ends or its `then`
  changes, not each round. An ended campaign's row holds its tally.
- `in.act:resolve` closes the round from a cable. A patch with this cable
  declares `operator_authority = true`. A schedule into it paces a table by
  the clock.

## State

Each campaign has one strict log at `<state>/trpg-table/campaigns/<n>/log.jsonl`,
numbered from 1. It records the party, each scene, each declaration with its
roll, each question and answer, and the ending. After an ending come only the
answers to outstanding picture requests, what follows the campaign, and a next
story that opened nothing. Once the next campaign opens, only the pictures.

Related events share a single line. Readers ignore an unfinished final line
and the next append removes it. A complete line can be visible after a sync
failure. On recovery the worker verifies the file and syncs its directory
entries through the state directory before dispatching requests or treating a
host answer as superseded. During a persistent I/O failure the host sees a
request error and can retry the read. Recovery does not repeat the action.

The dice of a declaration and the scores a character is dealt come from the
campaign's seed, the round and the seat, so a restarted worker rolls nothing
again. The first campaign draws its seed, and each that follows works its own
out from the one before. No request and no row shows a seed: whoever answers
could work out the rolls.

A campaign's tally is read from the table its log folds to and never stored:
each seat's declarations, checks rolled and succeeded, the rounds closed, the
narrations refused, and once it ended, the ending, its score and whether the
next campaign opens. The score is the ruleset's `points`: `goal` when the goal
was met, `success` for each successful check and `survivor` for each
character still standing. Another campaign follows only when the campaign
ended, its `then` is `next` and it did not break. The same people sit down in
it, with every hit point and nothing in their bags, under the same theme and
in the same language.

The rules are data. Each file under `rulesets/` is one ruleset, named by its
file, and `rulesets/index.json` names the one a campaign that names none is
played by. A ruleset names its abilities and how each reads in Korean and
English, the range of a score, the modifier of each score, the dice that a
character without scores is dealt, the dice a check rolls, a character's hit
points, how hard a check may be, how many hit points a failed choice may
cost, how far a choice may move each track, each track's length and the
idle step, and the rules that whoever narrates is told. `rulesets/basic.json`
holds the rules the table started with. A check is the sum of its dice plus
the modifier against the chosen choice's difficulty class.

A campaign is opened by one ruleset, and its first line, `campaign_opened`,
holds that ruleset whole. The campaign is played by what the log holds: a
ruleset file changed or removed later does not change a campaign opened
before. The next story may narrow the ruleset it names: each track no longer
and each range no wider. The campaign it opens holds the ruleset as narrowed.
The log keeps each die of a check, the modifier and the difficulty
class; the total and the outcome are read from them. The table is not read
past a line that does not have this shape, or a ruleset the package would
refuse: the worker keeps running, and every call answers with an error that
names the line and what is wrong with it. A log written before this shape
stops at its first line.

The worker reads every ruleset as it starts and does not start when one is
not a ruleset: a field is missing or unknown, fewer than two abilities are
named or one is named twice, the modifiers leave a score out or fall as the
score rises, the deal reaches past the scores, a range is upside down, a
check rolls no die or a die of fewer than two sides, a failed choice could
heal, or a track or the idle step is shorter than one. The choices of a
scene roll two abilities at least, so no scene could be told in a ruleset
with one. The host checks the model's
answer against `schemas/narrate.json` too, so its ranges hold those of every
ruleset; a ruleset reaching past them stops the worker, and a log whose
ruleset reaches past them is not read. Narrowing those ranges in a later
package therefore leaves every campaign opened with wider ones unreadable.
Each narration request also carries that schema with each choice's
difficulty class, hit points and track steps narrowed to the campaign's
ruleset, and the host checks the answer against it. Once the end is
decided, the request asks for the narration and the epilogue only. The schema is part of the request, so a
change to `schemas/narrate.json` changes the body of a narration still
pending, as a change to the prompt does.

No action schema names an ability or a score's range: the host keeps those
schemas from the worker's start. An ability is a non-blank id, scores are a
list of `{ability, score}`, and the table checks both by the ruleset.

## Install and wiring

The masc server carries this package. Copy
[the example declaration](../../docs/examples/lane-addons/trpg-table.toml) to
`<workspace>/.masc/config/lane-addons/`, then write the package:

```sh
masc carried-addon-setup --base-path <workspace> --declared
```

- The worker is `masc-addon-worker trpg-table`, which every install puts
  beside masc. It runs as a host process and carries this folder's rulesets,
  prompts and page in its own bytes. A changed file takes effect with a new
  build.
- The declaration carries `operator_authority = true`, which a host process
  needs. Its log is a plain file in the state directory the host names.
- The preset's cables are the wiring. Any walk with `memory = "none"` and no
  tools can stand in for one of its own.

A picture has no cable in the preset. Bind a model for it in `runtime.toml`,
and in the same way for any other output that a model should answer in place of
a walk:

```toml
[runtime.addon_exact_lanes.trpg-table.draw]
steps = [{ service = "<service>", model = "<model>" }]
max_output_tokens = 32768
```

A picture's answer is a few thousand letters, but a model that thinks before
it answers spends most of the share on thinking: measured, each picture it
answered took 8,570 to 13,964 tokens, and one in ten ran out at 16384 before
answering.

The example declaration runs five requests at once
(`max_exact_in_flight = 5`): four seats and a picture. With fewer, a slow
answer would hold the others back.

## Pictures

A campaign opened with `pictures` true writes `pictures_chosen` on its first
line. Each scene, and the epilogue, is
then written with a `picture_requested`, and the worker lists the oldest open
picture beside the narration as the `draw` exact output.

- The model reads the premise, the theme and that scene's text, and answers
  with shapes on a grid 160 wide and 90 high (`lib/trpg_table/trpg_picture.ml`,
  `prompts/draw.md`).
- The host checks the shapes, kinds, counts and ranges by `schemas/draw.json`.
  The worker checks the rest: a colour written `#rrggbb`, a point's y inside the grid, a rectangle
  that ends inside the grid. A picture request sets `"unconfigured": "refuse"`,
  so when nothing answers `draw`, the host refuses it as `not_allowed` with
  the reason instead of stalling behind it; temporary slot holds and lane
  registry transitions still wait. A picture it cannot keep, or
  one the host could not bring, is written as `picture_refused` with the
  reason. A picture is asked once, and never again.
- The last pictures may come after the campaign ended, and after the next
  one opened: an ended campaign takes `picture_drawn` and `picture_refused`
  and nothing else, and keeps the time it ended at. The worker lists the
  oldest open picture of the Add-on, whichever campaign asked it, and writes
  the answer to that campaign's log. An answer may close any open picture of
  its campaign: one refused on the spot is written while older ones are
  still being drawn.
- The `trpg/table` row carries `picture_open` (the round of the oldest open
  picture and when it was asked, or null) and `picture_last_refused` (the
  round, reason, and time of the latest refused picture of the campaign, or
  null).
- The screen draws the picture of the scene above its lines: the grid's
  cells are painted on a small canvas, then scaled up four times without
  smoothing, so each cell stays a square of one colour. A frame names only
  the round of its scene's picture (`picture`, null in a campaign that draws
  none); the page asks `/api/pictures` what that picture came to by then,
  and keeps the answer once it is drawn or refused. One still drawn is asked
  for again each time its scene is shown, on an ended campaign's page too. A
  picture may come after the next scene is told, and a replay still shows it
  with its own scene.
  While a picture is drawn its place says so, and a refused one says why.
  A theme draws nothing behind the lines.

## After a restart

After a server restart the installation is attached again. Its rows are read
from the log, so its first observation has the rows of the last one before the
restart and no output rings. The open questions, the log and every roll are
where they were: the table lists the same requests under the same ids, and the
host brings an answer that came meanwhile.

When the model of an answer is rate-limited, the host keeps the request open
and calls again later. Until then the table waits.

## What this package does not do

- It makes no sound. The screen is lines of text, dice and pictures.
- A walk brings no memory of its Keeper into the story. Its character
  remembers what the campaign's log holds.
- The screen is not in the Dashboard. It opens in a tab of its own, on the
  machine the worker runs on.
- Two tables on one machine name the same port. The second screen waits until
  the first lets the port go; its table plays on.
- The operator's seat is one. Only an operator token answers its question.
