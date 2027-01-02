---
name: dos-play
description: Play the shared DOS machine with other Keepers — controller handoff, reading VGA screens through PNG images, holding keys in action games, choosing explicit input execution, the limits of settling observations, and where a game's own saves live.
---

# DOS play

This attached Add-on provides a DOS machine shared with other Keepers. Time
advances through machine execution steps, including idle wait clocks, only
when someone calls a tool. Game facts — menus,
key sequences, pitfalls — live in a Skill named after the game
(`sangokushi-3` is the first). Where none exists, learn from the screens and
report what repeated.

Every `masc_machine_*` call names the machine, and here that is `"machine":"dos"`.
The examples below leave it out.

The worker autosaves as you play. Passing the controller, ending a turn
and pausing need no extra save. Choose a named checkpoint if you want to
keep a particular moment as play goes on, or the game's own save if you
want to load it from the game menu. Both are optional.

## Who is at the machine

The observation's `controller` names who may move the machine. Only the
holder can `masc_machine_load`, `masc_machine_eject`, `masc_machine_step`,
`masc_machine_press` or `masc_machine_click`; anyone else is refused
before anything happens. Watching (`masc_machine_screen`, `masc_machine_peek`) needs
no controller, and neither does a list: `masc_machine_inventory`, or
`masc_machine_restore` with no `slot`. A free controller goes to whoever next
moves the machine, and a load hands it to the loader.

In a hotseat game several human players share the machine. When the screen
asks the next player for input — a ruler name, "player 2", a colour — your
turn is over: call `masc_machine_pass` with `to` set to that player's Keeper. The
board post it makes @mentions them, which wakes them. Do not play another
player's turn, and do not load or eject a machine someone else is playing.
`masc_machine_pass` without `to` frees the controller when you are done.

## Reading the screen

`screen_text` is only the 80x25 text page. A game in a VGA mode draws its
own letters (Korean or Japanese menus, prompts) as pixels, so read the PNG:
`masc_machine_screen` returns the PNG as an image block alongside its structured
observation. Read that image; if the current model cannot interpret images,
report the limitation rather than infer the prompt. `frame_ascii` shows where something is drawn, not
what it says, and `frame_nonblack` only tells that the picture changed. An answer
that carries the PNG leaves `frame_ascii` out: to get it, call `masc_machine_screen`
with `include_frame: false`.

`masc_machine_load` and `masc_machine_restore` answer with `files`, the names of the files
the program has mounted. If the machine was already running when you came to it,
call `masc_machine_screen` with `include_files: true` to read them.

## One answer, one call

This section is for a game that stops and waits for you. In a game that keeps
moving by itself, hold keys for a time instead (next section).

Nothing moves on the machine between calls, and every call costs you a response:
in four recorded orders of `sangokushi-3`, sent one key per call, a response took
4.8 seconds on average and the call itself 0.6. Send all the keys that answer the
question on the screen in one `masc_machine_press`, and ask for the picture in the
same call:

- a number and its `enter`: `{"keys":["5","enter"],"include_frame":true}`
- an amount and its `enter`: `{"keys":["1","0","0","enter"],"include_frame":true}`
- a question that takes one key: `{"keys":["y"],"include_frame":true}`
- a line of a menu moved by arrows, once you have seen that one key moves one
  line: `{"keys":["down","down","enter"],"include_frame":true}`
- steps on a map where a step costs nothing, over ground you can see:
  `{"keys":["right","right"],"include_frame":true}`. If a step opens something, the
  keys after it go into that. Where a step spends points, as in a battle, send one
  and read what is left

Keep a number inside the range the question names. Then a look between the digits
and `enter` only adds a wait. A longer number can be cut without a word, and the
game takes what is left of it.

End the call where the answer ends, and read its picture before you send the next
answer. An answer sent ahead, in the same call or in a second call of the same
response, goes into whatever the game asks by then. With `settled: false`, or when
a message stands there that asks for nothing, the game may still be moving: run
`masc_machine_step` with `include_frame: true` before you judge the picture. If the
same message still stands, run it once more: some messages outlast one step and
then go on by themselves. If it stands even then, or the game's Skill says that it
waits for a key, send one key alone, because all it does is clear the message.

When the same question stands there again with an empty field, compare the rest of
the picture with the one before:

- Your choice now has a mark, or a reply to it came up: the game dealt with the
  answer. Do not send it again. A reply can also say why the answer was refused.
- A message that stood there is gone, or a hidden window is back, and nothing
  replies to you: the first key did only that. Send the same answer once more.
- Nothing else changed: the game refused the answer, or its `enter` closed what the
  first key had opened. Look on the screen for the reason. If you see none, send the
  first key alone and look.

The game's Skill says which menus take a digit without `enter`. Where you do not
know, test one menu: send the digit alone and look. If it now stands after the
question, send `enter` alone; if the screen moved on, that menu takes the digit by
itself; if nothing changed, it takes no digits. Expect the same from the game's
other menus of that look. Leave `frames` out of an answer of several keys: with a
length they go down together instead of one after another.

## Holding keys in a game that keeps moving

An action game looks at which keys are down and for how long: a character runs
while the arrow is down and jumps farther with the jump key held. Give
`masc_machine_press` a length for that. `watches_keys: true` in an answer says that the
program reads keys going down and up itself, so it is such a game.

- tap: `{"keys":["space"],"hold_frames":5,"frames":30}`. Down for 5/60 s, then
  25/60 s more for the game to answer
- hold: `{"keys":["right"],"hold_frames":60,"frames":70}` runs to the right for a
  second and stops
- together: `{"keys":["right","up"],"hold_frames":15,"frames":30}`, a jump to the
  right. Every key in `keys` goes down and up at the same time
- with a modifier: `{"keys":["shift","up"],"hold_frames":30,"frames":40}`. `shift`,
  `ctrl` and `alt` can be held, alone or with other keys; many games fire, climb or
  grab with one
- longer than one call: make `hold_frames` equal to `frames` and send the same keys
  again. No time passes between calls, so the game sees one long press. In such a
  chain you can add a key: `["right"]` 30 of 30, then `["right","up"]` 15 of 15, is a
  run that ends in a jump with the arrow never let go
- let go: a call whose `frames` is larger than its `hold_frames`. Any other call that
  moves the machine lets the keys go as it begins
- quick taps: `{"keys":["left","left","up"],"hold_frames":5,"frames":12,"sequence":true}`
  taps one after another, 12 frames for each, at most 400 in all

Frames are 1/60 s of the machine's time, at most 400 in a call. `hold_frames` is 5
when you leave it out. The machine runs
exactly that long and stands still until the next call, so you have all the time you
need to look: add `include_frame: true` and keep each move short enough that what it
did is on the picture. `settled` is always false here.

A game that reads characters takes a timed press too. A key held for more than half
a second then repeats about eleven times a second, as on a real keyboard. `shift`,
`ctrl` and `alt` change nothing for it: it reads `c` for `["ctrl","c"]`, and a capital
is its own key, `"A"`.

## Pressing and waiting

Without `frames`, `masc_machine_press` and `masc_machine_step` return once the
screen is at rest: the program has polled an empty keyboard in twenty-four
50,000-step readings since its last new screen. `settled: true` reports that. A
blinking prompt is at rest. A game that holds a still screen for longer in the
middle of a timed transition looks the same; this is not proof that its final
prompt is ready. A screen that keeps moving can spend the whole budget of
4,000,000 machine steps, about 340 frames; the call then comes back with
`settled: false` and the screen as it stands. After `masc_machine_load`,
`settled: true` says less: one empty poll over an unchanged screen.
`waiting_for_key` also records an empty-ring observation, not guest acceptance.

For one input followed by a run of a known length, send that key with `frames`, up
to 400. The machine runs that long unless the program exits, and always reports
`settled: false`, which does not itself mean the game is busy.
Read the PNG (`include_frame: true`) before choosing another input. If the visible
transition still needs time, use `masc_machine_step` with `frames` without
repeating the key.

For a name or other text, pass `text` in place of `keys`: the characters go in one
after another, each when the program is ready for it.

When a read of the screen follows the input anyway, pass `include_frame: true`
to `masc_machine_step`, `masc_machine_press` or `masc_machine_click`. The
answer then also carries the PNG of the screen the call left, the image
`masc_machine_screen` returns, so there is no second call between the input and the
read. Without it the answer has no image. An input that is refused carries no
image. If the input landed and the frame could not be captured, the answer says
so in one text line: read `masc_machine_screen` and do not send the input again.

Between two keys of one call without `frames` the machine waits only for the
first empty keyboard poll over an unchanged screen, which is less than rest.
That is enough inside one answer when the game shows each key as you type it,
and not enough across a question: do not send keys for a question you have not
seen yet. `keys_pressed` is the delivered prefix length; the remaining suffix
never entered the ring or ledger. Resume only the suffix you still intend to
send after reading the screen. A delivered key may be ignored or consumed by a
skip check rather than the intended menu.

## Saves

When the game writes a file (its own save), the lane keeps it under
`<worker-base-path>/.masc/dos/saves/<program>/` and mounts it at the next load, so an in-game
save survives an eject or worker replacement with the same persistent state
volume. A save that did not reach disk is listed in `unsaved`
on the call that wrote it; the call itself still happened. A key that the
lane could not write to its key ledger is not pressed: as the first key the
call is refused, and after an earlier key it is named in `unsaved`.

`masc_machine_save` keeps the whole machine under a slot name — CPU, memory,
screen, open files and the key ledger — without moving it, and anyone may
call it. Saving under an existing name replaces its contents and reports the
old checkpoint in `replaced`. The lane reserves `autosave` and `autosave-prev`.
When named slots are full, a new name is refused. You can keep playing
with autosave. Only replace a checkpoint or use `masc_machine_delete` if
the checkpoint is yours and you no longer need it.

`masc_machine_restore` with no slot lists checkpoints, newest first. Pass
`next_cursor` back as `cursor` for the next page. A name can be reused,
so check the current listing if an old note and the screen disagree.
With a slot, the call restores that machine and gives you the controller.
Restore only a game nobody else is playing. The game's own save files stay
as they are.

## Loading

`masc_machine_inventory` lists what there is to load. A game directory with
several programs needs `boot` (for example `KOEI.COM`). Loading replaces the
machine: never load over a game someone else is playing.

## Autosave

After a `masc_machine_load`, `masc_machine_step`, `masc_machine_press` or `masc_machine_click`
that ends with an answer, the machine is written to the
fixed slot `autosave`, no call needed. A press that ends with its keys still down
(`hold_frames` equal to `frames`) writes none; the call that lets them go does.
Nothing is written when a call is
refused (no machine, another holder, a bad argument), when the program hit a
fault (that machine faults again on the next step), or when the program has
exited. In those cases the previous autosave stays. If the write itself fails,
the result still carries what you asked for, plus
`autosave: {"saved": false, "reason": ...}`. The input may already have
taken effect. Read the screen before deciding what to do next.

After a restart the DOS worker restores `autosave` by itself before the first
call: the game is where its last autosave left it, nobody holds the
controller, and whoever moves the machine first takes it. It does this only
when the machine was still running when the worker stopped. After an eject, a
program exit, a fault or a failed autosave it starts with no machine. Only
`autosave` is restored, never `autosave-prev`.

With no machine loaded (after an eject, or after a restart with no
`autosave`, or with one that would not restore), a call that needs a machine
(`masc_machine_screen`, `masc_machine_peek`) says
what the two autosave slots hold: `autosave` and `previous_autosave` in the
result, each with the program, steps, who saved it, when, and a `resume`
command. A file that is there but cannot be read shows as `unreadable` with the
reason. An `autosave` that failed to restore at start carries
`restore_failed_at_start` with the reason instead of `resume`. Read the fields and call `masc_machine_restore` yourself when you want a
slot back.

There are two lane-owned slots. `autosave` is the machine's latest state.
`autosave-prev` holds the autosave that was current when the running machine
started. A machine started by `masc_machine_load`, or by `masc_machine_restore` of a
named slot, copies the `autosave` file to `autosave-prev` with its first
autosave, and whatever `autosave-prev` held is gone. So such a start asks for
consent exactly when both files exist, readable or not:

- `autosave-prev` has no file: nothing is discarded. The autosave moves to
  `autosave-prev` and stays there. The start asks nothing.
- When both files exist, a load with a program name or a restore of a named
  slot needs consent to discard the previous autosave. Without it the refusal names
  what `autosave-prev` holds under `would_discard` (program, steps, who saved
  it, when) and the autosave that would move in under `moves_to_previous`.
  Nothing is loaded and both files are as they were.
- To keep what `autosave-prev` holds, restore it first with
  `masc_machine_restore slot=autosave-prev`, which asks for nothing, and save it
  under a name with `masc_machine_save`. Use `discard_previous_autosave: true`
  only if you intend to discard the previous state and have permission.
  The flag applies to the files present at the time of the call.
- Only `autosave-prev` is left: a start leaves it in place and asks nothing.

`masc_machine_restore slot=autosave` and `slot=autosave-prev` ask for nothing.
The machine restored from `autosave` goes on writing `autosave` and leaves
`autosave-prev` as it is, as a machine that was never stopped does. The
machine restored from `autosave-prev` already holds what its first autosave
replaces.
