# TRPG table

A tabletop role-playing table as one Lane Add-on. The table holds the state
and rolls the dice, a model narrates each scene, and Keeper seats and the
operator declare what their characters do. Patchbay carries the wakes.

## A round

1. The worker asks the host for a scene. `narrate` is an exact output whose
   model the operator binds in `runtime.toml`.
2. The scene is published on `trpg/scene`. The `scene` output rings once a
   round, so a cable from it wakes the party's Keepers when a scene is
   narrated. Each declares through `lane_act` (`declare`), and the receipt
   carries the roll.
3. The operator's seat is asked in Approvals: what the character sets out to
   do, in words, and the ability it does it with. It may hold back.
4. Once every seat that can act has declared, the worker asks for the next
   scene. That scene resolves the round, costs or gives what it names, and
   opens the next round.

A round ends the campaign when the model sets `ended`, when the party is at
zero hit points, or when the operator ends a table where the model's answer
could not be used. A refused answer is never repaired: the operator chooses
between asking again, with the reason told to the model, and ending.

## State

One strict log at `<state>/trpg-table/log.jsonl` holds every fact: the party,
each scene, each declaration with its roll, each question and answer. The
events that belong together are one line, so a write a crash cuts short
leaves nothing of itself behind. The worker lists the same request with the
same body after a restart. The die of
a declaration is decided by the campaign, the round and the seat, so a
restarted worker does not roll again.

An ability score is 3 to 18 and its modifier is half of what exceeds ten,
rounded down. A check is a twenty-sided die plus the modifier against the
scene's difficulty class. A scene costs a seat at most ten hit points and
gives it at most one item.

## Install and wiring

`scripts/install-trpg-table.py` publishes the package into a workspace and
writes its declaration and its Patchbay patch. It prints the plan and writes
nothing until `--write`:

```sh
python3 scripts/install-trpg-table.py --base-path <workspace> --player <keeper> --player <keeper>
python3 scripts/install-trpg-table.py --base-path <workspace> --player <keeper> --player <keeper> --write
```

- The package is published as it is in the repository, under
  `<workspace>/.masc/packages/trpg-table/<digest>/`, with the shared modules
  its worker imports beside it.
- The worker runs as a host process. The package directory is the worker and
  its log is a plain file in the state directory the host names. The
  declaration carries `operator_authority = true`, which a host process needs.
- Without `--player` no patch is written. Each `--player` is a Keeper with a
  declaration under `config/keepers/`, made before the installer runs. A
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
  declaration, the plan says the same.

  The patch holds one cable per player, from `scene` to that Keeper's inbox.
  To change the players, run the same command with the new list: the installer
  replaces the patch it wrote, and leaves a patch on or off as the operator
  left it.
- The plan lists what `--write` would refuse. `--write` writes nothing when
  anything is refused.
- The plan ends with the `runtime.toml` table to bind. The installer does not
  edit `runtime.toml`.
- `--update-existing` moves a declaration this installer wrote to the current
  package revision, and refreshes the patch when `--player` is given. A
  declaration someone edited by hand is refused, and so is `--run-id` when the
  declaration already names another.
- `config/keepers`, `config/patches` and `config/lane-addons` are read under
  one config root: `<workspace>/.masc/config`, or what `MASC_CONFIG_DIR` or
  `--config-dir` names.
- The worker needs Python 3.11 or later, from the `python3` on the server's
  `PATH`.
- The manifest is refused unless it runs as a host process that keeps state:
  no `image`, one `{state_dir}` argument, and only `max_reply_bytes` under
  `[resources]`. A workspace that installed the 0.2.0 image form holds state
  under the same installation id, and the host refuses a change of executor
  under one id: remove that declaration and its state first.

Bind the model of the narration next to the installation's declaration:

```toml
[runtime.addon_exact_lanes.trpg-table.narrate]
slots = ["<runtime id>.<model id>"]
max_output_tokens = 8192
```

Open the campaign from the Dashboard's Add-ons screen or `masc_lane_act`:

```json
{"kind": "open", "premise": "Two thieves wake in a cell", "language": "ko",
 "party": [{"seat": "brin", "name": "브린", "operator": false,
            "abilities": {"str": 15, "dex": 12, "con": 14, "int": 10, "wis": 8, "cha": 13}}]}
```

One installation holds one campaign. At most one seat is the operator's.

The patch the installer writes wakes every player when a scene is narrated:

```toml
[patch]
name = "TRPG table"
enabled = true

[[cables]]
id = "scene-to-brin"
from = "addon:trpg-table/trpg-table.out.scene"
to = "keeper:brin.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
```

`addon:<run_id>/<installation id>` names the installation, and both are
`trpg-table` unless the declaration says otherwise. `table` is the other
output: it selects the table's status row, the characters and the
declarations, and rings when any of them changes. The status row says whose
turn it is and whether the campaign ended, so it is not the output to wake
the party with.

## What a restart costs

After a server restart the installation is attached again, and its first
observation rings each output that has rows once. A cable from `scene` then
wakes the party when no scene is new. A Keeper whose seat already declared
this round reads the table and ends its turn, so one restart is one turn for
each Keeper at the table. The table itself is not disturbed: the open
question, the log and every roll are where they were.

## What this package does not do

- It draws nothing and makes no sound. `keeper_generate_image` is a Keeper
  tool, so a picture needs a Keeper woken by a cable.
- It has no screen of its own. The table is read in Lanes, in Approvals and
  through `masc_lane_slice`.
- The operator's seat is one. Only an operator token answers its question.
