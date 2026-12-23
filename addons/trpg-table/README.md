# TRPG table

To set the table up and play, read the Korean guide: [TRPG Add-on 사용법](../../docs/guides/trpg-table.md).

A tabletop role-playing table as one Lane Add-on. The table holds the state
and rolls the dice, a model narrates each scene, and the players and the game
master are Keepers on the Patchbay rack. Nobody names a seat and nobody reads
a lane: the host tells the table which Keeper is calling, and that name is
the seat.

## The rack

The Dashboard ships a preset, `preset-trpg-table`. Applying it creates two
groups and a patch of two cables:

| Cable | From | To | What it does |
|---|---|---|---|
| `scene-to-party` | `addon:trpg-table/trpg-table.out.scene` | `group:trpg-party.in.broadcast` | A new scene wakes every player |
| `party-idle-to-gm` | `group:trpg-party.out.all_idle` | `group:trpg-gm.in.dispatch_one` | Once every player is idle, the game master is woken |

Each group carries the instructions its Keeper needs, so a player is any
Keeper whose group is `trpg-party`, and the game master is the one Keeper in
`trpg-gm`. Neither needs a Skill or instructions of its own.

A table is played like this:

1. Apply the preset and set each player Keeper's group to `trpg-party`.
2. Put one Keeper in `trpg-gm`. Without one, a table opened with its party
   closes a round once every seat has declared, and a table opened with no
   party closes one when the operator sends `resolve`.
3. Tell the game master the premise and the goal. It calls `trpg_open`. The
   operator can open the campaign from the Add-ons screen instead. One
   campaign is played at a time; once it ends, the next open starts the next
   one.
4. To play a character, the operator takes a seat: `sit` on the Add-ons
   screen. The table then asks that character what it does each round.

## A round

1. The worker asks the host for a scene. `narrate` is an exact output whose
   model the operator binds in `runtime.toml`. In a campaign opened with
   `pictures`, the write that keeps the scene also asks for its picture
   (see Pictures).
2. The scene is published on `trpg/scene` and rings the `scene` output once.
   Every player wakes, calls `trpg_table`, and calls `trpg_turn` when
   `your_turn` is true.
3. When the last player ends its turn the party is idle, and the game master
   wakes, reads the table, and calls `trpg_resolve`.
4. If the operator's seat has not declared, the table asks it now, or waits
   for the answer it already asked for. The round's result is counted when
   it closes, and the next scene is asked for after it.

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
campaign: it offers the choices, and the dice and the tracks decide. A refused answer is never repaired: the operator chooses
between asking again, with the reason told to the model, and ending. Words
the operator writes in place of a choice ask again too. The model reads them
with the reason until the scene is narrated. The `end` action is refused
while the Add-on asks the operator a question: a campaign that ends empties
the host's requests and would leave the question open there.

Every reply that shows the table fits `max_reply_bytes`: the rows, an
action's reply, `trpg_table` and the host's requests. Each write is measured
before it is written: the action's reply with the rows and the screen's row
at its widest, `trpg_table` for every seat and for a Keeper not seated, and
each request the host then lists. While the campaign is played, the write is
also measured with each end that may follow it on its own: the operator's,
and each broken one. The worker measures the serialized end time and elapsed
seconds at their widest independently. Neither reserved value is recorded.
A write that does not fit is refused and nothing is
written. An answer the host delivers that does not fit is kept as the lines
that stand for it (a refused narration, or a seat that holds back), and
else the campaign ends on that line alone, which the write before made sure
fits. An export carries the whole log and is not measured: past the frame it
is an error reply, and nothing is written.

The worker measures the current UTF-8 reply with its actual JSON-RPC ID and
trailing newline before appending a Keeper action, a proposal, a note or a
host answer. Future host requests use the widest integer ID the host can
issue. An ID that leaves no room for even a minimal error closes the stream
without dispatch. On a tight frame a Keeper failure retains its effect
metadata whenever it fits. A protocol error keeps its code and can drop
its message. A tool list that cannot fit returns a protocol error.

### Two kinds of table

- **Opened with nobody.** Seats are taken by declaring: the first `trpg_turn`
  a Keeper calls seats it with the scores the table deals it. No round closes
  on its own, because the table cannot know who is still on the way.
- **Opened with its party.** The operator names the characters. Every seat
  declared, the round closes by itself, as before `0.4.0`.

## The tools

| Tool | Who calls | What it does |
|---|---|---|
| `trpg_table` | anyone at the table | The scene and its choices, the tracks, the last round's result, the caller's character, the party and this round's declarations. `your_turn` says whether the table waits for the caller, and `decided` names the end the tracks or the party decided |
| `trpg_turn` | a player | Takes one of the scene's choices by its number and says how. The reply carries the check: each die, the modifier, the total and `success` |
| `trpg_resolve` | the game master | Closes the round |
| `trpg_open` | the game master | Opens the next campaign with a premise, a goal, what follows it, a language, a theme and a ruleset, or from a scenario designer's proposal by its id (`design`), which brings the premise, the goal and the ruleset it narrowed |
| `trpg_design` | a scenario designer | Proposes the premise, goal and difficulty of the campaign that opens next, and why. The difficulty narrows the ruleset the proposal names, the ended campaign's unless it changes the rules: each track no longer and each range no wider. The reply is the proposal's id, such as `2-1` |
| `trpg_design_note` | the game master | Notes what the latest proposal for the campaign that opens next is at odds with |

Both `trpg_turn` and `trpg_resolve` require the `round` returned by `trpg_table`.
If the scene changed, read the new scene before deciding what to do.

The operator acts through `masc_lane_act`: `open`, `sit`, `resolve`, `then`,
`end`, `export`. `export` returns the log of the campaign opened last, or of
the campaign its `campaign` names.

A refused action that never reached a write returns `failed_before_effect`.
If an append or sync failed, `outcome_unknown` means that the log may already
contain the turn. Read the table and its exported log before deciding whether
to act again. The worker loads `act-receipts.json`, generated from the same
extracted decision as native workers by `test/emit_trpg_act_receipts.ml`.
The host already retains the action ID. When space is tight, the worker may
omit its copy of that ID and the detailed error to keep the observation.
If reading the table again fails or the new view cannot fit, the receipt
carries `"output": null`. The host keeps its last observation at the same
sequence. A later successful observation shows the table as recovered.

A row action, **Next scene**, on the table's row sends `resolve` for the round
the row shows, on a screen that draws row actions. The Dashboard draws no
row actions; its Add-ons action form sends `resolve`.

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
package lays out every line (`screen.py`), and the worker tells the page how:
how many columns a line has, which letters take two of them, and which
letters are a rule or a bar of hit points, which the page draws its own way.
The page puts each letter on the column the package counted for it, so a line
keeps its shape whatever the font. It draws nothing until it has read the
layout and the themes, and a read that fails is made again when the page next
shows a frame.

Under the deck the page says the proposal the campaign shown opened from and
why, and on the live page the campaign that opens next from a design: whether
the table waits for one, then its proposals and notes, the last first. The
package words these lines in the last campaign's language, as it words each
campaign's label, and the page reads them with the campaign list
(`/api/campaigns`). The stream counts how many times the list changed: a
campaign's label (one that opens or ends), a proposal, a note, or whether the
next campaign waits for a design. It sends the count in a `list` event, and in
`table` when it starts again, so a page that was away reads the list again when
the count is not the one it read. A list the page could not read is said under
the deck until a read of it works.

A campaign is opened under a theme, and its first line keeps the theme.
The `theme` input of `trpg_open` lists the themes there are.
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
read the log the same way (`records.py`). The stream names the edition when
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
| `/api/campaigns?[before=<n>&]limit=<count>` | The campaigns numbered below `n`, or all, the last first: each one's `number`, its label in its language and the line on the proposal it opened from (`opened`); how many there are, the number of the campaign opened last (`current`), the lines on the campaign that opens next (`designs`), and the count of list changes it is of (`listed`). A page names where the next one starts by a number, so a campaign that opens between two pages moves none. The tallies themselves are `trpg_table`'s |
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
  wakes the party when a scene is narrated and not each time a seat declares.
- `table` selects the status row, the characters and the declarations. It
  rings when any of them changes: whose turn it is, whether the campaign
  ended, whether the round is closed. A chronicler or an illustrator is woken
  from here.
- `campaigns` selects `trpg/campaigns`, one row for each of the last five
  campaigns. A campaign being played holds what it opened with and its
  `then`, so the row changes when a campaign opens or ends or its `then`
  changes, not each round. An ended campaign's row holds its tally.
- `design` selects `trpg/design`, the latest proposal for the campaign that
  opens next. It changes when a designer proposes, not when a note is made,
  so a cable from it wakes the game master and the game master's note does
  not wake the game master.
- `design_notes` selects `trpg/design-notes`, the latest note on a proposal
  for that campaign and how many there are. It changes when a note is made,
  so a cable from it wakes the designer.
- Both rows are of the number the next campaign opens with: an open moves the
  number on and they go.
- `in.act:resolve` closes the round from a cable. A patch with this cable
  declares `operator_authority = true`. A schedule into it paces a table by
  the clock.
- A cable from `group:trpg-party.out.all_idle` into `in.act:resolve` is not
  saved. It closes a loop with nobody choosing a step, which the Patchbay
  refuses. The game master's call is that step.

## State

Each campaign has one strict log at `<state>/trpg-table/campaigns/<n>/log.jsonl`,
numbered from 1. It records the party, each scene, each declaration with its
roll, each question and answer, and the ending. Only answers to outstanding
picture requests may follow an ending, even after the next campaign opens.

Related events share a single line. Readers ignore an unfinished final line
and the next append removes it. A complete line can be visible after a sync
failure. On recovery the worker verifies the file and syncs its directory
entries through the state directory before dispatching requests or treating a
host answer as superseded. During a persistent I/O failure the host sees a
request error and can retry the read. Recovery does not repeat the action.

The dice of a declaration and the scores a seat
is dealt are decided by the campaign, the round and the seat, so a restarted
worker rolls nothing again.

A campaign's tally is read from the table its log folds to and never stored:
each seat's declarations, checks rolled and succeeded, the rounds closed, the
narrations refused, and once it ended, the ending, its score and whether the
next campaign opens. The score is the ruleset's `points`: `goal` when the goal
was met, `success` for each successful check and `survivor` for each
character still standing. The next campaign opens only when the campaign
ended, its `then` is `next` or `design` and it did not break; with `design`
it opens from a scenario designer's proposal. `trpg_table` answers the
last five tallies, the last first, and `opens_next`. While a campaign is
played the operator changes its `then` with the `then` action; an ended
campaign keeps the `then` it ended with.

Proposals and notes are kept apart from the campaigns, in one strict log at
`<state>/trpg-table/designs/log.jsonl`: `design_proposed` (the campaign it is
for and its place among the proposals for it, who, when, the premise, the
goal, the ruleset, the difficulty and the reason) and `design_noted` (the
proposal, who, when and the note). A note names the latest proposal for its
campaign, so a last note on the last proposal was written after it. A
design log that cannot be read stops the design tools and an open from a
design, and says why in `trpg_table`'s `design`; the campaigns go on. A
campaign opened from a proposal holds `design_applied` with its id as the
event right after `campaign_opened`, and `campaign_opened` holds the ruleset
as the proposal narrowed it. The table refuses the event anywhere else.

The rules are data. Each file under `rulesets/` is one ruleset, named by its
file, and `rulesets/index.json` names the one a campaign that names none is
played by. A ruleset names its abilities and how each reads in Korean and
English, the range of a score, the modifier of each score, the dice a seat
that joins by declaring is dealt, the dice a check rolls, a character's hit
points, how hard a check may be, how many hit points a failed choice may
cost, how far a choice may move each track, each track's length and the
idle step, and the rules the game master is told. `rulesets/basic.json`
holds the rules the table started with. A check is the sum of its dice plus
the modifier against the chosen choice's difficulty class.

A campaign is opened by one ruleset, and its first line, `campaign_opened`,
holds that ruleset whole. The campaign is played by what the log holds: a
ruleset file changed or removed later does not change a campaign opened
before. The log keeps each die of a check, the modifier and the difficulty
class; the total and the outcome are read from them. The table is not read
past a line that does not have this shape, or a ruleset the package would
refuse: the worker keeps running, and every call answers with an error that
names the line and what is wrong with it. A log written before this shape
stops at its first line.

The worker reads every ruleset as it starts and does not start when one is
not a ruleset: a field is missing or unknown, an ability is named twice, the
modifiers leave a score out or fall as the score rises, the deal reaches
past the scores, a range is upside down, a check rolls no die or a die of
fewer than two sides, a failed choice could heal, or a track or the idle
step is shorter than one. The host checks the model's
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

No tool or action schema names an ability or a score's range: the host keeps
those schemas from the worker's start. An ability is a non-blank id, scores
are a list of `{ability, score}`, and the table checks both by the ruleset.
`trpg_table` tells a Keeper the ruleset: its abilities by id and name, and
the dice of a check.

## Install and wiring

`scripts/install-trpg-table.py` publishes the package into a workspace and
writes its declaration. It prints the plan and writes nothing until
`--write`:

```sh
python3 scripts/install-trpg-table.py --base-path <workspace> --write
```

- The package is published as it is in the repository, under
  `<workspace>/.masc/packages/trpg-table/<digest>/`, with the shared modules
  its worker imports beside it.
- The worker runs as a host process. The package directory is the worker and
  its log is a plain file in the state directory the host names. The
  declaration carries `operator_authority = true`, which a host process needs.
- Without `--player` no patch is written: the preset's cables are the wiring.
  A player on the rack needs neither the Skill nor instructions of its own,
  because its group carries them. With `--player <keeper>` the installer
  writes a cable from `scene` to that Keeper's inbox instead, for a workspace
  that wires nothing on the rack. Such a player has no group to learn from.
  Each `--player` is a Keeper with a declaration under `config/keepers/`. A
  player has no schedule of its own: a cable wakes it when a scene is
  narrated. So it is created on demand and selects this package's Skill:

  ```sh
  masc keeper-create --base-path <workspace> --name <keeper> --activation-mode on_demand \
    --sandbox-profile <profile> --sandbox-image <image> --network-mode <mode> \
    --skill trpg-table --instructions "<what this character is and does>"
  ```

  The command goes through the running server. `--sandbox-profile` is `docker`,
  `microvm` or `remote_ssh`: the first two need `--sandbox-image`, `remote_ssh`
  needs `--remote-endpoint`, and `microvm` on Linux needs `--microvm-backend`.
  `--network-mode` is `none`, `inherit` or `policy`. When a player has no
  declaration, the plan names the same command with the workspace filled in.
- The plan lists what `--write` would refuse. `--write` writes nothing when
  anything is refused.
- `--update-existing` moves a declaration this installer wrote to the current
  package revision. A declaration someone edited by hand is refused, and so
  is `--run-id` when the declaration already names another.
- `config/keepers`, `config/patches` and `config/lane-addons` are read under
  one config root: `<workspace>/.masc/config`, or what `--config-dir` names.
- The worker needs Python 3.11 or later, from the `python3` on the server's
  `PATH`.
- The manifest is refused unless it runs as a host process that keeps state:
  no `image`, one `{state_dir}` argument, and only `max_reply_bytes` under
  `[resources]`.

Bind the models of the narration and of the pictures next to the
installation's declaration. The plan ends with these tables; the installer
does not edit `runtime.toml`. The same model may do both:

```toml
[runtime.addon_exact_lanes.trpg-table.narrate]
steps = [{ service = "<service>", model = "<model>" }]
max_output_tokens = 8192

[runtime.addon_exact_lanes.trpg-table.draw]
steps = [{ service = "<service>", model = "<model>" }]
max_output_tokens = 32768
```

A picture's answer is a few thousand letters, but a model that thinks before
it answers spends most of the share on thinking: measured, each picture it
answered took 8,570 to 13,964 tokens, and one in ten ran out at 16384 before
answering.

The declaration the installer writes runs two model outputs at once
(`max_exact_in_flight = 2`), so a picture never holds the next narration
back. `--update-existing` adds that line to a declaration written before it.

## Pictures

A campaign opened with `pictures` true (`trpg_open`, or the operator's `open`)
writes `pictures_chosen` on its first line. Each scene, and the epilogue, is
then written with a `picture_requested`, and the worker lists the oldest open
picture beside the narration as the `draw` exact output.

- The model reads the premise, the theme and that scene's text, and answers
  with shapes on a grid 160 wide and 90 high (`pictures.py`, `prompts/draw.md`).
  `schemas/draw.json` is `pictures.SCHEMA` written out; the worker refuses to
  start when they differ.
- The host checks the shapes, kinds, counts and ranges. The worker checks the
  rest: a colour written `#rrggbb`, a point's y inside the grid, a rectangle
  that ends inside the grid. A picture request sets `"unconfigured": "refuse"`,
  so when the `draw` job is unconfigured, turned off, or has no model it can
  call in `runtime.toml`, the host immediately refuses it as `not_allowed`
  with the configuration reason instead of stalling behind it; temporary slot
  holds and lane registry transitions still wait. A picture it cannot keep, or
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

## What a restart costs

After a server restart the installation is attached again, and its first
observation rings each output that has rows once. A cable from `scene` then
wakes the party when no scene is new. `your_turn` is false for every player
that already declared, so each ends its turn without a call, and the party is
idle again: one restart is one turn for each Keeper at the table. The table
itself is not disturbed: the open question, the log and every roll are where
they were.

When the model of the narration is rate-limited, the host keeps the request
open and calls again when the lane's publication changes. Until then the
table shows `narration_pending` and nobody is asked.

## What this package does not do

- It makes no sound. The screen is lines of text and dice; a picture of a
  scene needs a Keeper woken by a cable from the `table` output.
- The screen is not in the Dashboard. It opens in a tab of its own, on the
  machine the worker runs on.
- Two tables on one machine name the same port. The second screen waits until
  the first lets the port go; its table plays on.
- The operator's seat is one. Only an operator token answers its question.
