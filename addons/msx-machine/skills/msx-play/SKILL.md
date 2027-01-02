---
name: msx-play
description: Play the shared MSX machine through image observation, sequential key input, disk changes and persistent checkpoints; learn game menus from their visible results.
---

# MSX play

This attached Add-on provides the machine shared with the TUI and other Keepers. Agree on a handoff with the current driver before changing it. Calls are serialized, but no enforced driver lease protects a sequence across calls. If another caller intervenes, discard the remaining planned inputs, capture the current screen and coordinate who continues. Watching is not exclusive ownership. Preserve an existing campaign before taking it over; do not restart at each wake.

## Primitive tools

Every `masc_machine_*` call names the machine, and here that is `"machine":"msx"`.

- `masc_machine_screen` observes without advancing time. Calls return a PNG image block, dimensions and frame number together. Read that returned image; if the current model cannot interpret it, report the limitation. `screen_text` is empty in bitmap modes, and in text and tile modes it is name-table data, not OCR; `halted` or a constant PC alone does not identify an input prompt. The sprite attribute table rides only with `sprites=true` — pass it when you really need sprite positions, not by habit.
- `masc_machine_press` holds all `keys` together for `hold_frames` — a chord, like a direction plus fire — then releases them for the rest of `frames`. Set `sequence=true` to instead tap the keys one after another, each in its own frame window, so a menu path or a multi-digit command is one call; end a command entry with Return. Use short holds for a single press and observe at decision boundaries. To keep a key down longer than one call, set `hold_frames` equal to `frames` and send the same keys again: no frame runs between your calls, so the game sees one long hold unless another caller moves the machine in between. End it with a call whose `frames` is larger, which lets the key go. For a name a game asks for, pass `text` in place of `keys`: each character is one tap, and a capital is `["shift", "a"]` pressed together.
- `masc_machine_step` advances time without held keys. Use it for an observed transition or animation. Respect the current schema's per-call frame limit; do not repeatedly step an unchanged menu.
- `masc_machine_step_until_change` samples a transition until the coarse view settles or the budget runs out. `changed` compares the first and last RGB frames. `saw_change` also counts a sampled change that reverted. `stable` reports the configured tolerance over full sampling intervals. A cursor can change while the screen is stable. Movement between samples can be missed. Read the actual prompt before pressing a key. A short budget can expire even on a static screen.
- `masc_machine_save` and `masc_machine_restore` use named slots containing machine state and the input ledger. Saving replaces that slot; check that the save receipt names the requested slot and intended state. The worker keeps a fixed number of slots and refuses a save under a new name past it, so keep a few names of your own and save over them in turn, keeping the last good checkpoint; remove a slot you no longer need with `masc_machine_delete`. The slot `before-disk-change` belongs to `masc_machine_change_disk`: a restore of it goes back to the moment before the last disk change, and a save or delete to it is refused. `masc_machine_restore` with no slot lists the saved slots, newest first, a page at a time; pass `next_cursor` back as `cursor` for the next page. A restore rewinds the shared machine, not just your view; confirm the driving handoff still holds before restoring.
- `masc_machine_export_disk` writes the currently mounted floppy, including completed in-game saves, to a new `.dsk` catalog filename. Export the data disk before swapping away from it; the receipt reports filename, byte length, SHA-256, source disk and frame. Existing names are refused. This changes no machine state or original image and advances no frames. To load that save after a fresh boot, follow the game's data-disk prompt and insert the exported image using `masc_machine_change_disk`; a data disk is not necessarily bootable. This export is distinct from the complete emulator checkpoint.
- `masc_machine_change_disk` changes the floppy without rebooting and preserves modified media in checkpoints. Follow the game's disk prompt and confirm it with the key the game requests. Read the requested disk letter from the current image before choosing a catalog entry. An unchanged screen, missing prompt, or guessed transition is not a disk-change request. Preserve a fresh checkpoint before changing media; replacing it can invalidate open game files even though the CPU keeps running. If the requested letter is unreadable, retain that uncertainty and obtain a clearer observation instead of trying disks.
- `masc_machine_load` boots a new cartridge or disk named by `program` and replaces the current machine/ledger; it refuses a call with no `program`, and a path is not a name. Read the names with `masc_machine_inventory`, which changes nothing, or use already supplied media names. Do not load just to discover what is running.

- `masc_machine_peek` reads bytes at a logical address (`address` as hex like "e000" or "0xE000"; digits alone are hex too, so "4096" is 0x4096; `length` up to 256) and returns the address as four hex digits with the bytes as hex pairs; it also takes the 64K snapshot that the diff below compares against. Read-only by design: there is no write tool, and writing memory is the cheat the lane refuses.
- `masc_machine_ram_diff` reports what changed since the last peek: consecutive differing bytes as runs with address (four hex digits, the same spelling `masc_machine_peek` takes), length in bytes and before/after hex, capped at 64 runs (`truncated` says more existed). The snapshot survives a machine swap, so a reload after a peek reads as wholesale change — which it is.

Use the `observe-act-verify` Skill for unfamiliar screens: capture, identify the prompt, choose an action, then verify the resulting screen and values. A successful key call proves delivery, not that the requested action succeeded. All key edges are retained in the machine ledger with their frame and caller. After a transport timeout, observe before retrying; a changed screen alone cannot identify whose input caused it when another driver may be active. Consult the caller-tagged ledger when accessible, or retain that uncertainty and coordinate before further input.

## Finding state in memory

The screen is the expensive way to ask what changed; memory answers in bytes. To locate where a game keeps a value:

1. `masc_machine_peek` any address to take the snapshot.
2. Make exactly one meaningful input — one menu choice, one command — with `sequence=true` where a path is involved.
3. `masc_machine_ram_diff`: the changed runs are candidates for that action's state.
4. Compare the changed bytes with the returned PNG. A value matching a visible menu, cursor or resource is a candidate address. Repeat under controlled conditions before treating it as that state's location; an unrelated timer or rendering buffer can change in the same interval.
5. Record verified addresses with the game/media identity, interpretation and observations that support them. A few peeked bytes can then answer routine questions; image reads stay for evidence, unfamiliar screens and periodic confirmation.

Re-verify a saved address after a reload or restore before trusting the table. A large diff does not identify who acted or why memory changed: machine replacement, guest execution and another caller can all affect it. Check available machine identity and caller-tagged input evidence, preserve uncertainty, and take a fresh baseline when continuity cannot be established.

## Per-game Skills

Game facts — menu tables, in-game save flows, media-change pitfalls, verified key sequences — live in a Skill named after the game, not here. Before playing a loaded game, open its row in the Skill list; `sangokushi-2` is the first. Where no row exists, learn from the actual screens and report what repeated, so the knowledge can be distilled into one. Keep local media filenames and the current campaign slot in session memory rather than treating one operator's inventory as universal.

## Recover from a suspected bad transition

Save the abnormal state to a fresh slot before stepping again or restoring. Retain the last good slot, media identity, exact accepted inputs, frame numbers and images. Treat values displayed after corruption as untrusted; a later year or a BIOS logo does not prove a completed turn or a deliberate reboot.
