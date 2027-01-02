# MSX cartridges

The operator runbook for the game images the workspace MSX machine
can load.

## Where they live

The MSX Add-on worker owns the inventory. Every folder below sits in the
worker's own state directory, the one its `--base-path` names. That is `/state`
in the container, where the Add-on's named volume is mounted. A worker run as a
host process gets a private directory below the Lane store instead, as "Run a
machine as a host process" in
[MSX and DOS Add-on state](../guides/machine-addon-state.md) describes. It is
never the operator's workspace `.masc/`: a file put there is not seen. Below,
`/state` stands for that directory.

The images sit in `/state/.masc/msx/carts/`. `masc_machine_inventory`
with `"machine":"msx"` lists them as `inventory.carts`. A Keeper passes one
of those names (with or without `.rom`) as `program` to `masc_machine_load`; a path is
refused. Every `masc_machine_*` call below takes `"machine":"msx"` too.

The volume starts empty and nothing in the install or the server fills it. An
operator places the files in the Add-on's volume, following "Provision or
transfer state" in [MSX and DOS Add-on state](../guides/machine-addon-state.md).

The C-BIOS ROMs the machine boots from are separate. The worker takes them from
the `roms_dir` argument, else from `MSX_ROMS`, else from `/state/.masc/msx/bios/`
in its state directory when that holds `cbios_main_msx2.rom`. The directory must
hold all three (`cbios_main_msx2.rom`, `cbios_logo_msx2.rom`, `cbios_sub.rom`);
a load names the first one missing and refuses. With no source at all the load
is refused too, naming the three ROMs: a cartridge or disk never starts on a
machine that has no BIOS to run it.

The same directory may also hold `cbios_music.rom`, MSX-MUSIC's ROM from
C-BIOS 0.29a (`roms/cbios_music.rom`, BSD-licensed). A load puts it in slot
3-1, where games that look for MSX-MUSIC find its "APRLOPLL" signature. The ROM
has no FM-BIOS: a game that writes the YM2413 through ports 0x7C/0x7D sounds,
and one that calls the FM-BIOS does not. Without the file the machine boots as
it did before: the ports still reach the YM2413, but software that checks for
the signature finds no FM. A `cbios_music.rom` that is not a power of two up
to 16 KB is refused by name; the load never falls back to a machine without it.

## FM-PAC

`masc_machine_load` with `"sound_cartridge":"fmpac"` plugs an FM-PAC into slot 1
at power-on, beside the game in slot 2 or the disk in the drive. The FM-PAC
carries a YM2413, its FM-BIOS and 8 KB of SRAM. Software that looks for the
"PAC2OPLL" signature reads it from the image in slot 1, and the FM-BIOS it
calls is the one in that image.

The FM-BIOS is the FM-PAC's own ROM; C-BIOS has none. The operator puts that
image in the same directory as the C-BIOS ROMs, named `fmpac.rom`. It must be
16, 32 or 64 KB.

- A load that asks for the FM-PAC without `fmpac.rom` is refused, naming the
  file and the directory.
- An `fmpac.rom` of another size is refused by name on every load, whether the
  load asks for the FM-PAC or not. A load reads the whole BIOS folder, so a
  broken file shows on the next load, not on the first one that asks for the
  FM-PAC. Remove or replace the file.
- A symlinked `fmpac.rom` in the `roms_dir` folder or in `bios/` is refused on
  every load too, as any symlinked BIOS file there is. In the folder
  `MSX_ROMS` names, the link is followed; one that points nowhere is refused
  by name.
- A load that does not ask leaves slot 1 empty, even with `fmpac.rom` present.

The observation names it under `sound_cartridge` as `fmpac`, and is null
without a sound cartridge. A checkpoint keeps the FM-PAC with its SRAM, and a
restore brings them back. A new load starts the SRAM blank.

## SCC and SCC+

Konami's sound cartridges go in slot 2, where a game cartridge goes. A disk
leaves that slot empty, so a `.dsk` load can ask for one with
`sound_cartridge`. They need no file.

| `sound_cartridge` | What it is |
|---|---|
| `scc-cart` | an SCC alone |
| `scc+snatcher` | Snatcher's: an SCC-I and 64 KB of RAM |
| `scc+sd-snatcher` | SD Snatcher's: the same, with its RAM at other block numbers |
| `scc+expanded` | both halves, 128 KB |

- A cartridge load that asks for one is refused, and the running machine stays.
- A load takes one sound cartridge, so a disk gets one of these or the FM-PAC.
- A checkpoint and a disk swap keep the cartridge with its RAM. A new load
  starts the RAM at 0xFF.

## Which mapper a cartridge gets

A cartridge larger than its slot switches banks through a mapper, and the image
does not say which one. The machine can look it up by the image's SHA-1 in
openMSX's software database. Copy `softwaredb.xml` from an openMSX install
(`share/softwaredb.xml`, on macOS inside `openMSX.app/Contents/Resources/`) to
`/state/.masc/msx/softwaredb.xml`. openMSX 22 and older versions write it in
two shapes, and both are read. The file belongs to the openMSX and blueMSX
teams; nothing in the install ships or fetches it.

`masc_machine_load` returns `cartridge_mapper` with the mapper's `name` and its
`source`:

- `database`: the database names it.
- `guess`: the core guessed it from the code. A guess is only ever a plain
  layout, Konami, Konami SCC, ASCII8 with Koei's battery RAM or ASCII16, so it
  is wrong for a game with any other mapper. `reason` says why there was a
  guess: `no_database`, `not_listed`, `listed_without_type`, or `not_emulated`
  with the database's name for the mapper in `database_type`.

The file is read on every cartridge load, so a new one counts from the next
load. One that is there and is no software database, or ends before
`</softwaredb>` because a copy stopped halfway, refuses the load by name; the
load never falls back to a guess for it. Remove or replace the file. A disk has
no mapper and loads either way. A checkpoint keeps the mapper its cartridge had.

## What the machine accepts

The core has the plain layouts, Konami, Konami SCC, ASCII8 and ASCII16 with and
without battery RAM, the generic 8 KB and 16 KB mappers, NEO-8 and NEO-16, and
the mappers of R-Type, Harry Fox, Cross Blaim, Wonder Kid, Super Lode Runner and
Hai no Majutsushi. The right mapper is not a compatibility guarantee: loading an
image and seeing a title do not prove that menus, gameplay, sound or persistent
saves work.

## Disk images (.dsk)

`program` also takes a raw `.dsk` floppy image: a name ending in `.dsk` (the
extension can be left off) loads into the drive instead of the slot, from
the same `carts/` inventory. The load itself runs the C-BIOS warm-up and
replays the Disk ROM's second-stage call, so the first observation is
the result of the boot-sector handoff. A Keeper can step `masc_machine_step`
from there; a successful load does not establish game compatibility.
The observation names the image under `disk`;
`cartridge` reads null while a disk runs.

There is no fetch script for disks: a commercial `.dsk` is the operator's
own image, the same responsibility line as any file placed in the inventory
beyond the pinned table below.

## Open-source cartridges

`scripts/msx-fetch-homebrew-carts.sh` downloads games whose authors publish
them under a licence that permits redistribution. Each entry is pinned to one
release and one SHA-256; the script downloads from the author's release page,
verifies the digest, and refuses a file that differs.

| Cartridge | Version | Licence | Author |
|---|---|---|---|
| `xspelunker.rom` | 1.4.3 | GPL-3.0 | Santiago Ontañón, [santiontanon/xspelunker](https://github.com/santiontanon/xspelunker) |
| `tales-of-popolon.rom` | 1.3.1 | GPL-3.0 | Santiago Ontañón, [santiontanon/talesofpopolon](https://github.com/santiontanon/talesofpopolon) |
| `transball.rom` | 1.3.2 | GPL-3.0 | Santiago Ontañón, [santiontanon/transballmsx](https://github.com/santiontanon/transballmsx) |
| `noborunoca.rom` | 1.0.2 | MIT | h1romas4, [h1romas4/noborunoca](https://github.com/h1romas4/noborunoca) |

The script writes into a staging directory laid out the way the volume is, so
`--base-path` names a scratch directory and the images land in
`<scratch>/.masc/msx/carts/`. Copy that `carts/` directory into the Add-on's
volume as the state guide describes.

```bash
scripts/msx-fetch-homebrew-carts.sh --base-path /path/to/scratch
scripts/msx-fetch-homebrew-carts.sh --list      # the pinned table
scripts/msx-fetch-homebrew-carts.sh --base-path /path/to/scratch --dry-run   # what would be fetched
```

A file already present with the pinned digest is left alone, so the script
is safe to rerun. It never fetches a commercial ROM image. Anything else an
operator places in the inventory is the operator's own responsibility.

XRacing (GPL-3.0) and Westen House (Apache-2.0) by the same author are
not in the pinned, verified inventory. Their compatibility is unverified.

## Checked

On 2026-09-08 each of the four images was booted for 400 frames on the
`ocaml-msx` boot harness (`boot.exe --roms roms/cbios --cart <image>
--frames 400`) with C-BIOS 0.29a. NOBORUNOCA reached its title screen;
the three Brain Games titles were still on the publisher's splash at frame
400, which is where they are at that point on real hardware too.

## Sangokushi II compatibility boundary

The 2026-09-08 investigation reproduced an opening sequence followed by a
failed file open and a terminal `PC=01a7` loop on the existing core. The disk
contained `MUSIC.CIM`, which the same run had already opened earlier. At the
later failure, the filename began with the preceding `RET` instruction byte.
A CPU write trace then showed the original file loaded correctly, followed
by the game restoring its code from VRAM. The VDP read buffer returned the
first byte twice, shifting the restored RAM contents. The filename pointer
and disk file were correct; replacing the image or normalizing the malformed
filename would conceal the actual VRAM read defect. [ocaml-msx PR #15](https://github.com/jeong-sik/ocaml-msx/pull/15) corrects the
prefetch sequence; gameplay recovery still needs a replay on that binary.

The mapper pin from MASC PR #34167 was already included in server source
`5ebfc257c55a6a771ace0ab412051a3d5e5cce44`; the older “redeploy pending”
report must not be used as current deployment status.

On 2026-10-08 the merged `ocaml-msx` core at
`eb0410eab4abe81c1300e0f7debd20fc298d2055` built successfully and was exercised
with the real C-BIOS ROM set. Sangokushi II reached a rendered GRAPHIC6 opening
after 3,000 frames (`pc=0b2e`, 28,258 non-black pixels, 99 disk calls). The
same 1,200-frame probe produced rendered output for L'Empereur, Europa Sensen,
Genghis Khan, Rune Master and Super Daisenryaku. These are media-load and
rendering checks; they do not promote those games to campaign-complete.

The same day, the MASC tool path was exercised from a copied operator
checkpoint at the Sangokushi II player-count prompt. `masc_machine_restore` restored
frame 3,925, `masc_machine_press` selected zero human players, and 3,000 subsequent
space presses (300 frames per call) reached frame 904,045 and a rendered
`204年 4月` AI-turn/event screen. This proves a long-running observer session
through the Lane and Tool boundary, including input-ledger growth and bitmap
screen publication. It is still not an observed termination screen or a human
unification victory; the copied checkpoint and temporary base path were kept
outside the operator's live `.masc` tree.

The merged core was also checked to termination without the per-call Tool
cadence: a replay restored the same post-setup checkpoint, sent the same
space-edge input through the MSX keyboard matrix at a ten-frame probe cadence,
and reached frame 3,000,000, PC `0x49a6`, with the rendered `301年 1月` KOEI
copyright termination screen. This is a current-core all-AI observer ending,
not a human unification victory. The accelerated replay is kept separate from
the MASC Tool-path evidence above because its cadence is a diagnostic probe,
not the production `masc_machine_press` frame budget.

Campaign acceptance still requires readable interactive menus, starting a
scenario, taking turns, completing a battle, saving progress, restarting and
restoring that progress, and an observed ending. Record source/binary identity,
image and BIOS hashes, frame-numbered inputs and screenshots at these stages.
Use named checkpoints for persistence; the input ledger alone is not a save.

## Checkpoints

Keepers use
`masc_machine_save {"machine":"msx","slot":"campaign"}` and
`masc_machine_restore {"machine":"msx","slot":"campaign"}` for named checkpoints. Names contain
1–64 letters, digits, underscores or hyphens. `masc_machine_save` without a slot
writes `quick`; `masc_machine_restore` without a slot lists the saved checkpoints
and restores nothing.

Checkpoints live in `/state/.masc/msx/saves/` in the Add-on volume. They
include CPU, RAM, VRAM, mounted media, cartridge SRAM, open disk-file positions
and input history. Saving does not advance the game. Restore resumes the saved
frame without rebooting, including after the worker restarts (a restarted
worker holds no machine until a restore or a load). Invalid checkpoints leave
the current machine intact. Saving again replaces that named checkpoint.

The worker keeps 100 slots (`--max-saved-slots` in the manifest command). A
save under a new name past that is refused, says how many slots must go, and
writes nothing; nothing is removed to make room. Save over a kept name, or
remove a slot with `masc_machine_delete {"machine":"msx","slot":"<name>"}`. The
`before-disk-change` backup that `masc_machine_change_disk` writes is the machine's
own: it is not counted, and a save or a delete to that name is refused.

These are emulator checkpoints, separate from a game's own disk-save menu.
The presence of a checkpoint does not establish that every game command or
ending is supported. Keep a checkpoint before experimenting with later stages.

## Multi-disk games

When the game requests another disk, Keepers use
`masc_machine_change_disk {"machine":"msx","disk":"game-b.dsk"}`. This preserves CPU, RAM and
frame count; it does not reload or reboot the game.

The outgoing machine is checkpointed as `before-disk-change` before replacement.
It is listed and restored like any slot until the next disk change replaces it.
To keep it longer, restore it and save under another name.
Modified media remain in the session, indexed by the original image content:
A → B → A reinserts the modified A, rather than rereading its original bytes.
Named checkpoints retain all those disk versions, so restoring the campaign
restores its off-drive media too. Original files in the inventory are unchanged.

The operator-provided Sangokushi II A and B images were verified through
scenario and ruler selection into the first game turn (January 220). The B
image was present in an operator-owned download archive and was inserted
without rebooting. Full campaign/ending verification remains separate; a
successful disk prompt or first turn is not a completed playthrough.

## Game-created data disks

The core supports MSX-DOS FCB file creation (16h) and random block writes
(26h) on valid formatted FAT12 media. The Sangokushi II D-disk creation menu
was verified with the core CI runner: it created `SANGOKU2.SAV` (257,040 bytes)
through 91 block writes and then requested A media, instead of entering its
`DISK I/O ERROR` loop. This proves data-disk creation, not a campaign save or
load later in the game.

A zero-filled unformatted image is not a formatted DOS disk. Supply formatted
blank media when the game requests a new data disk. Guest file writes remain
in the emulated disk; save a named checkpoint or switch disks (which saves
`before-disk-change`) to persist them. Inventory source images stay unchanged.

## Disk BIOS versus game RAM

Disk calls at addresses such as `0x4016` apply only when the disk interface
slot is selected. A game's code in RAM at the same address must execute
normally. Sangokushi II uses that address while converting HEXDATA; an
unconditional disk trap returned early, skipped its file close and eventually
exhausted the game's file handles. The slot-aware core retains ordinary RAM
execution and direct/inter-slot disk calls.
