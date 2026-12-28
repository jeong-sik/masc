# Prompt Presets

A saved preset groups prompt overrides, Keeper instructions, Runtime assignments
and the settings of the internal jobs. It does not replace the managed default
prompt files. Presets live under `<base-path>/.masc/presets/<name>/`.

The Keeper instructions are those of the operator's registered Keepers. The
instructions of a Keeper a person made are that person's, so a preset does not
hold them: a save leaves them out, and a restore skips a saved entry that names
one. A definition that is not registered yet is treated the same way.

Everyone who can read the workspace state can open a preset. The instructions of
a Keeper are shown only to those who may read that Keeper. The others see its
name and the size of the text. Nobody sees the instructions of a Keeper that is
not registered here, which a preset from another server may name.

## Dashboard

Open **Settings → Saved models & instructions (presets)**, at `#/settings/presets`.
The Models screen and the shared prompts link to it. Choose a preset to see which
models, internal jobs, instructions and shared prompts it holds, and how its
prompts differ from the ones in force. The page also says which of them a restore
takes away.

To save, enter a new name and an optional description. An existing name is
rejected atomically, including when another client creates it after your list
was loaded. The web save does not replace an existing snapshot.

To restore, choose the snapshot, open its restore confirmation, review its scope
and confirm. The server keeps the configuration from before the restore as
`_autosave` and saves `runtime.toml`. When the file does not take the settings of
the preset, nothing is changed: `_autosave` is again the one it was, and the
answer gives the reason. Otherwise the server applies the prompts and the Keeper
instructions. Every later restore replaces that one backup. Inspect the result
for each surface: a restore can still skip a Keeper or a prompt.

A pending or uncertain write remains attached to its original workspace session
when you navigate away. If the result is uncertain, reread the current state
before considering a new operation; the client does not automatically replay it.
A workspace or credential change invalidates the old selection and confirmation.

## TUI

`/preset` opens the presets section of the Runtime tools. `Enter` shows what the
selected preset holds, `n` saves the current settings, and `r` rereads. `a` opens
the detail of the preset, and a second `a` there restores it. `Esc` cancels. The
detail then says what was applied, each prompt or Keeper that was skipped and
why, or why the restore failed. No other restore goes out while one waits for its
answer.

When no answer came, the detail says that the outcome is not known: the server may
have restored the preset, or be at it still. `r` rereads the detail. The preset is
restored when `saved_settings` says `matches`. It may be when it says `differs`: a
Keeper given instructions after the preset was saved keeps them. When `_autosave`
was made just now and is the state before restoring this preset, the restore has
begun. Do not restore again then: the next restore replaces `_autosave`, and
nothing is left of the state from before.

The chat commands also support `/preset`, `/preset show <name>`,
`/preset save <name> [description]` and `/preset restore <name>`, which restores
without asking.
Press `?` in the TUI for the keys that navigate and delete presets.

The existing TUI/API save can replace a preset of the same name. Use a new name
when retaining an earlier snapshot. The web create-only save has different
replacement semantics.

## What a restore writes to runtime.toml

A preset holds the assignments of `runtime.toml` and what the file says of each
internal job: the steps the job lists, that it is off, and its output limit. A
job without steps follows the default order, and the preset says so.

All of it is one save of the model settings, judged as a save from the models
screen is. When one part is refused, the whole restore is. An assignment to an
order the file no longer has is refused, and so is a job when no account answers
one of the steps the restore would write for it. No other model is put in its
place.

Comments inside the part of the file that a restore rewrites are gone from it.
The result says so. `_autosave` holds settings and no comments, so restoring it
does not bring them back.

A Keeper the preset does not assign loses its assignment. A job of MASC the
preset does not hold loses its table and is as MASC has it by default: on, and
following the default order, so a job that is off now runs again. It does not
run when there is no default order, when no account of that order can do the job,
or, for `librarian_memory`, without an output limit of its own. The dashboard's
confirmation and the TUI's view of the preset name each of these jobs and say
which it is. A job of an add-on that the preset does not hold stays as it is.

Prompt overrides and Keeper instructions have their own application results;
inspect all of them. Overrides apply immediately, Keeper instructions take
effect at the next up/turn, and the Runtime commit receipt separately describes
file durability and running lane publication. Restoring `_autosave` applies the
settings it captured, subject to the same per-surface report. What the latest
restore said of a job of MASC goes with it. Instructions that restore gave a
Keeper without any stay.

## Presets of an earlier version

A preset saved before jobs listed steps is not read. It is listed as unreadable
with the version it has, and can still be deleted. Make its settings again and
save them under a new name.
