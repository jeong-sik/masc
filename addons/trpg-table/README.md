# TRPG table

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
2. Put one Keeper in `trpg-gm`. A table without one closes a round only when
   the operator presses **Next scene** on the table's row.
3. Tell the game master the premise. It calls `trpg_open`. The operator can
   open the table from the Add-ons screen instead.
4. To play a character, the operator takes a seat: `sit` on the Add-ons
   screen. The table then asks that character what it does each round.

## A round

1. The worker asks the host for a scene. `narrate` is an exact output whose
   model the operator binds in `runtime.toml`.
2. The scene is published on `trpg/scene` and rings the `scene` output once.
   Every player wakes, calls `trpg_table`, and calls `trpg_turn` when
   `your_turn` is true.
3. When the last player ends its turn the party is idle, and the game master
   wakes, reads the table, and calls `trpg_resolve`.
4. If the operator's seat has not declared, the table asks it now, or waits
   for the answer it already asked for. The next scene is asked for after it.
   That scene resolves the round, costs or gives what it names, and opens the
   next one.

A round ends the campaign when the model sets `ended`, when the party is at
zero hit points, or when the operator ends a table where the model's answer
could not be used. A refused answer is never repaired: the operator chooses
between asking again, with the reason told to the model, and ending.

### Two kinds of table

- **Opened with nobody.** Seats are taken by declaring: the first `trpg_turn`
  a Keeper calls seats it with the scores the table deals it. No round closes
  on its own, because the table cannot know who is still on the way.
- **Opened with its party.** The operator names the characters. Every seat
  declared, the round closes by itself, as before `0.4.0`.

## The tools

| Tool | Who calls | What it does |
|---|---|---|
| `trpg_table` | anyone at the table | The scene, the caller's character, the party and this round's declarations. `your_turn` says whether the table waits for the caller |
| `trpg_turn` | a player | Declares what the character sets out to do and with which ability. The reply carries the roll |
| `trpg_resolve` | the game master | Closes the round |
| `trpg_open` | the game master | Opens a campaign with a premise and a language |

Both `trpg_turn` and `trpg_resolve` require the `round` returned by `trpg_table`.
If the scene changed, read the new scene before deciding what to do.

The operator acts through `masc_lane_act`: `open`, `sit`, `resolve`, `export`.
A row action, **Next scene**, on the table's row sends `resolve` for the round
the row shows.

## The screen

The table draws itself. Every observation publishes the lane `trpg/screen`,
one row to a line: the party with its hit points and what it carries, the
scene being played, the dice of the round before and of the round being
played, and what the table waits for. The manifest names that lane as the
package's screen (`interface.presentation.screen`), so the Dashboard shows it
under the worker's controls, the way it shows a machine's screen. The lines
are the package's own, and the screen is text: it has no pictures.

## Outputs and effects for more cables

- `scene` selects `trpg/scene`. It changes once a round, so a cable from it
  wakes the party when a scene is narrated and not each time a seat declares.
- `table` selects the status row, the characters and the declarations. It
  rings when any of them changes: whose turn it is, whether the campaign
  ended, whether the round is closed. A chronicler or an illustrator is woken
  from here.
- `in.act:resolve` closes the round from a cable. A patch with this cable
  declares `operator_authority = true`. A schedule into it paces a table by
  the clock.
- A cable from `group:trpg-party.out.all_idle` into `in.act:resolve` is not
  saved. It closes a loop with nobody choosing a step, which the Patchbay
  refuses. The game master's call is that step.

## State

One strict log at `<state>/trpg-table/log.jsonl` holds every fact: the party,
each scene, each declaration with its roll, each question and answer. The
events that belong together are one line, so a write a crash cuts short
leaves nothing of itself behind. The worker lists the same request with the
same body after a restart. The die of a declaration and the scores a seat is
dealt are decided by the campaign, the round and the seat, so a restarted
worker rolls nothing again.

An ability score is 3 to 18 and its modifier is half of what exceeds ten,
rounded down. A seat that joins by declaring is dealt four dice for each
ability with the lowest left out. A check is a twenty-sided die plus the
modifier against the scene's difficulty class. A scene costs a seat at most
ten hit points and gives it at most one item.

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

Bind the model of the narration next to the installation's declaration. The
plan ends with this table; the installer does not edit `runtime.toml`:

```toml
[runtime.addon_exact_lanes.trpg-table.narrate]
slots = ["<runtime id>.<model id>"]
max_output_tokens = 8192
```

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

- It makes no sound and no pictures. The screen is lines of text. A picture
  needs a Keeper woken by a cable from the `table` output.
- It has no screen of its own. The table is read in Lanes, in Approvals and
  through the tools.
- The operator's seat is one. Only an operator token answers its question.
