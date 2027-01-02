#!/usr/bin/env bash
# Pin private/external opam dependencies that are not published on opam-repository.
#
# All first-party packages are pinned to specific commit SHAs so that the
# opam cache in CI stays stable across runs. When upstream changes are needed,
# update the readonly SHA below.
#
# To bump a pin:
#   git ls-remote https://github.com/jeong-sik/<repo>.git HEAD
#   # update the readonly SHA below, commit, push
#
# ──────────────────────────────────────────────────────────────────────────
# pin vs install trap (2026-04-11 post-mortem)
#
# Every `opam pin add` here uses `-n -y`: `-y` answers yes automatically,
# `-n` means "do NOT install/rebuild the pinned package". Those flags are
# correct for CI, which runs a clean `opam install` pass after pinning so
# the cache stays deterministic. But for LOCAL development they are a
# footgun: after bumping a SHA and re-running this script you will see
# "pinned successfully" and conclude the new code is live, when in fact
# the installed binary is still the OLD commit.
#
# Pass `--install` to run `opam install --yes <pinned packages>` at the
# tail of this script so the binary actually matches the pin. The full
# install takes several minutes, which is why it is opt-in.
# ──────────────────────────────────────────────────────────────────────────
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# --check reads the pin table and writes nothing, so it takes a read lease.
# A write lease waits behind every reader, which turned the check into a 5s
# refusal whenever anything else held the switch -- including the read lease
# dune-local.sh is already holding when it calls this.
lease_mode=write
lease_flag=MASC_OPAM_WRITE_LEASE_HELD
check_only=false
for arg in "$@"; do
  if [[ "${arg}" == "--check" ]]; then
    lease_mode=read
    lease_flag=MASC_OPAM_READ_LEASE_HELD
    check_only=true
  fi
done

lease_already_held() {
  [[ "${MASC_OPAM_WRITE_LEASE_HELD:-0}" == "1" ]] && return 0
  # A write lease covers a read; the reverse does not hold.
  [[ "${lease_mode}" == "read" && "${MASC_OPAM_READ_LEASE_HELD:-0}" == "1" ]]
}

if ! lease_already_held; then
  script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
  exec "${SCRIPT_DIR}/opam-switch-rw-lock.sh" \
    "${lease_mode}" -- "${ENV_CMD:-/usr/bin/env}" "${lease_flag}=1" \
    "${script_path}" "$@"
fi

# Refuse to mutate a different or unsupported switch.  This script is the
# documented repair path for external dependency pin drift, so it must not silently
# repair the switch named by opam while the caller's shell still executes
# tools from another prefix.
required_ocaml_version="$(sed -nE '/^[[:space:]]*\(ocaml[[:space:]]+\(=[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+)\)\).*$/ { s//\1/; p; q; }' \
  "${REPO_ROOT}/dune-project")"
if [[ -z "${required_ocaml_version}" ]]; then
  echo "[opam-pin] ERROR: unable to read exact OCaml version from ${REPO_ROOT}/dune-project" >&2
  exit 1
fi
if ! command -v opam >/dev/null 2>&1; then
  echo "[opam-pin] ERROR: opam is unavailable; MASC requires OCaml ${required_ocaml_version}" >&2
  exit 1
fi
active_opam_switch="$(opam switch show 2>/dev/null || true)"
active_opam_prefix="$(opam var prefix 2>/dev/null || true)"
active_ocaml_version="$(opam exec -- ocamlc -version 2>/dev/null || true)"
if [[ -z "${active_opam_switch}" || -z "${active_opam_prefix}" ]]; then
  echo "[opam-pin] ERROR: unable to resolve the active opam switch and prefix" >&2
  exit 1
fi
if [[ -n "${OPAM_SWITCH_PREFIX:-}" \
      && "${OPAM_SWITCH_PREFIX%/}" != "${active_opam_prefix%/}" ]]; then
  echo "[opam-pin] ERROR: split opam environment: switch ${active_opam_switch} uses ${active_opam_prefix} but OPAM_SWITCH_PREFIX=${OPAM_SWITCH_PREFIX}" >&2
  echo "[opam-pin] repair (local switch, as in README): eval \"\$(opam env --switch=${REPO_ROOT} --set-switch)\"" >&2
  echo "[opam-pin] repair (named switch): eval \"\$(opam env --switch=${required_ocaml_version} --set-switch)\"" >&2
  exit 1
fi
# A switch on the wrong compiler must not be pinned into, so pinning still
# stops here. Reading is different: a machine whose switch drifted off the
# required compiler is exactly where a dropped pin hides, and stopping at the
# version left the pin comparison unreached. Measured 2026-09-10 -- this
# machine sat on 5.5.0 with no 5.5.1 switch, so every --check since exited
# before reading a single pin while cohttp-eio was missing from the switch and
# corrupting provider SSE. --check now reports both and fails at the end.
ocaml_version_drift=false
if [[ "${active_ocaml_version}" != "${required_ocaml_version}" ]]; then
  echo "[opam-pin] ERROR: OCaml ${active_ocaml_version:-unknown} detected; MASC requires exactly ${required_ocaml_version}" >&2
  echo "[opam-pin] repair (local switch, as in README): eval \"\$(opam env --switch=${REPO_ROOT} --set-switch)\"" >&2
  echo "[opam-pin] repair (named switch): eval \"\$(opam env --switch=${required_ocaml_version} --set-switch)\"" >&2
  if ${check_only}; then
    ocaml_version_drift=true
    echo "[opam-pin] continuing to the pin comparison; the switch below is the drifted one" >&2
  else
    exit 1
  fi
fi

# --- Pin SHAs (bump these when upstream changes are needed) ---
# A tag or a branch can be moved to other code, so every pin names a commit.
# 24ee1d3 = mcp-protocol-sdk v1.3.0.
readonly MCP_PROTOCOL_SHA="24ee1d334bbf1eb54d1ea09057013753307920fd"
# e8b3a77 = compact-protocol main on 2026-12-30.
readonly COMPACT_PROTOCOL_SHA="e8b3a77f59b39501da12bf93ccc0d8fafa6093e1"
# 7061d64 = the 5.2 branch of patricoferris/bisect_ppx on 2026-12-30.
readonly BISECT_PPX_SHA="7061d643ff492b0045796357ee6917ded21fb1f0"
# d812d6f = ws-direct v0.2.0 (Endpoint.Wsd.send_text_bigstring).
readonly WS_DIRECT_SHA="d812d6fec4153efc11235661e0d4b4d0d789c45b"
# MSX emulator core (Z80 + V9938 + MSX2 machine). Path-pinned locally for
# core development; SHA-pinned here for CI.
# 4e2799a = ocaml-msx #21: slot-aware disk BIOS dispatch and random reads;
# retains DOS save-file writes, disk swapping and machine snapshots.
# 27706b9 adds Backspace matrix input and replay support (ocaml-msx #25).
# a754105 adds joystick-1 directions, SHIFT/CTRL/GRAPH modifiers (ocaml-msx #22, #23).
# 3133d7c adds disk HLE boot for Rune Master II (NMS8250 slot layout, page-0
# vectors, BDOS _DIRIN), the VDP FH/IE1 gate and the Select key (ocaml-msx #26).
# 870e610 keeps the interface ROM unmounted during the warm-up replay: a
# C-BIOS boot that found it leaked game code into the 720-frame warm-up and
# the replay landed on that polluted state (Sangokushi II cold-boot stall
# pc=e1dc); boot_disk now mounts the ROM at replay time (ocaml-msx #37).
# 3143a55 moves the pin to ocaml-msx #43: ambiguous v1 checkpoint layouts
# are rejected instead of restoring state with a guessed field boundary.
# 052f50b reverts ocaml-msx #41 (#44): 0x0024 is BIOS ENASLT, not SNSMAT, and
# serving it as an implicit CALSLT restored ppi_a after every slot switch, so
# a Sangokushi II warm-boot drew only black from #41 through #43.
# ab17a2b is the squash merge of ocaml-msx #47. It persists the WD2793
# drive state in save-state format v3, including in-flight sector reads, so
# restoring a live disk campaign does not cold-reset the FDC. The core's
# top-level lib source digest at this pin is cc6489f2ddae4a48596b4879b3c0e368.
# 7cc5836 is ocaml-msx main with #48 and #50 (#49 relanded): refresh the
# build Git identity and publish a commit only for the core project's own
# clean checkout. The top-level lib source digest is unchanged.
# cec423387 = ocaml-msx #52: the plain-CALL trap serves SNSMAT 0x0141,
# GTSTCK 0x00D5 and GTTRIG 0x00D8, and the served-vector ledger records
# whether the caller returned into ROM or RAM. Before this pin the same trap
# admitted only CHSNS 0x009C, CHGET 0x009F, CHPUT 0x00A2 and 0x0156
# (ocaml-msx 7cc5836 lib/msx.ml:1444), so a plain CALL to any of the three
# newly served vectors, made while page 0 is RAM, got no served answer.
# Which game paths issue those calls is not verified here. The top-level lib
# source digest moves cc6489f2ddae4a48596b4879b3c0e368 -> 78f5ad93c70d726594517af5e0f4c57b.
# 581da90 = ocaml-msx main, 29 commits after cec4233 (git log cec423387..581da90).
# The Z80 gets an M1 wait state (Msx.create passes ~m1_wait:1), counts R and
# takes IRQs with their T-states; RAM powers on at 0xFF; the RTC, PPI, PSG and
# VDP ports read and write differently in several places; a plain ROM sits
# where its "AB" header points and a Konami cart mirrors into pages 0 and 3.
# Save-state format is v6 and the reader takes formats 1-6
# (lib/state_codec.ml), so a v3 checkpoint written on the previous pin
# restores. Msx.load_disk drops ?real_rom for ?disk_rom and Msx.cart_mapper
# gains Ram64; lib/msx_lane uses neither. The top-level lib source digest
# moves 78f5ad93c70d726594517af5e0f4c57b -> e01ef0dc768c1ff252b8c78d3ea57038.
# 2f79bf4 = ocaml-msx main, #172 squash-merged on 62dc984 (21 commits after
# 581da90). #172 synthesizes the PSG, puts MSX-MUSIC's YM2413 on ports
# 0x7C/0x7D and lets a caller take the mix as PCM (Msx.start_audio,
# take_audio, wav_header); sound never changes the machine's path or the bytes
# Msx.serialize returns, and a restored machine has sound off. Save-state
# format moves 6 -> 9 (v7 NEO8/16 banks, v8 VDP search state, v9 the YM2413
# registers) and the reader takes 1-9, so a checkpoint written on 581da90
# restores; one written on this pin is refused by a build on 581da90. Main
# also brings the VDP commands POINT, SRCH and LINE (#162), per-line registers
# (#165), 313-line PAL frames while R#9 bit 1 is set (#166), an 80-column
# TEXT2 drawn 512 wide (#154), NEO8/NEO16 mappers (Msx.cart_mapper gains Neo8
# and Neo16, which lib/msx_lane does not match on) and disk-loader fixes
# (#147-#152). The top-level lib source digest moves
# e01ef0dc768c1ff252b8c78d3ea57038 -> 12b57c3d8eb8dba33f64b936fa9ddf63.
# 024fa83 = ocaml-msx main, #175 squash-merged on 86f211c (#174) and 5091053
# (#173), three commits after 2f79bf4. #173 builds MSX-MUSIC in (Msx.create
# is create_with ~msx_music:true): a fourth ROM in machine.roms sits at slot
# 3-1 page 1, where openMSX's C-BIOS_MSX2+ machine puts it; without one, slot
# 3-1 reads 0xFF and ports 0x7C/0x7D still reach the YM2413, as on 2f79bf4.
# #173 also mixes the key click (PPI port C bit 7) into the sound. #174 adds
# the Konami SCC, the empty SCC cartridge and the SCC+ (Msx.cart_mapper gains
# Scc_cart and Scc_plus, which lib/msx_lane does not match on). #175 plugs a
# PAC or an FM-PAC into slot 1 (Msx.insert_pac, insert_fmpac), which
# lib/msx_lane does not call. Save-state format moves 9 -> 12 (v10 MSX-MUSIC
# and its ROM, v11 the SCC, v12 slot 1) and the reader takes 1-12, so a
# checkpoint written on 2f79bf4 restores as a machine with MSX-MUSIC and no
# ROM; one written on this pin is refused by a build on 2f79bf4. The
# top-level lib source digest moves
# 12b57c3d8eb8dba33f64b936fa9ddf63 -> 8e860f777bd8b574bda51610dd24f7b3.
# bde7743 = ocaml-msx main, #168 squash-merged on dd0fe04 (#167), thirteen
# commits after 024fa83. #176 moves the disk interface out of slot 2 into slot
# 3-3, as an NMS 8250 has it, so a disk leaves slot 2 to a cartridge.
# #177-#181 add an MSX-AUDIO and a Moonsound, which nothing plugs unless a
# caller asks; lib/msx_lane does not. Msx.slot1 gains Msx_audio_slot1, which
# lib/msx_lane matches on. The rest follow openMSX: R#8 VR wires the VRAM
# (#97), MegaROM banks reset and wrap as RomBlocks does (#90), VDP commands
# leave DY, NY and SY where they ended (#167), LMCM reads VRAM through S#7
# (#168), a real disk ROM's WRITE SECTOR reaches the image (#74), and sectors
# are placed by the image's own geometry (#75). #124 passes the bus cycle of
# each memory access inside the core. Save-state format moves 12 -> 18 and the
# reader takes 1-18, so a checkpoint written on 024fa83 restores, with its disk
# interface where it was; one written on this pin is refused by a build on
# 024fa83. The top-level lib source digest moves
# 8e860f777bd8b574bda51610dd24f7b3 -> 0337be9d57852123487d7f492eb68b00.
# 36f6857 = ocaml-msx main, #185 squash-merged on bde7743. SCREEN 7 and 8 pick
# their display page with R#2 bit 5 alone, so a program that writes 0x3F shows
# page 1; the core read bit 6 and kept showing page 0. The save-state format
# stays 18, and a checkpoint written on either pin restores on the other. The
# top-level lib source digest moves
# 0337be9d57852123487d7f492eb68b00 -> 368f1221c574412c41defee8ae8680ca.
# 0076e4e = ocaml-msx main, #120 squash-merged on b910e99 (#160), six commits
# after 36f6857. Save states move from format 18 to 19, which writes the machine
# as named sections (#182, #183): a later feature adds a section and leaves the
# number alone. The reader takes 1-19, so a checkpoint written on 36f6857
# restores; one written on this pin is refused by a build on 36f6857. #160
# serves the MSX-DOS 1 kernel, so a disk whose boot sector starts MSXDOS.SYS
# reaches COMMAND.COM through Msx.boot_disk, the path lib/msx_lane takes. #171
# keeps the VDP's CE flag up for as long as a block command takes, and #117
# clears P/V when an IRQ lands right after LD A,I or LD A,R. #120 gives the
# WD2793 behind 0x7FF8-0x7FFF openMSX's timing and drops the I/O ports
# 0xD0-0xD4. lib/msx_lane mounts no disk ROM and the core answers its disk calls
# without the controller, so only a program that drives the WD2793 itself sees
# that timing. The top-level lib source digest moves
# 368f1221c574412c41defee8ae8680ca -> 92ffd835e95593c20c25a94c770a91c3.
# ca178ea = ocaml-msx main, #77 squash-merged on cfd25be (#72), four commits
# after 0076e4e, all in the VDP. #186 runs block commands one VRAM access slot at
# a time, so the CPU and the screen see a command half done. #70 draws 212 lines
# in every mode, the TEXT2 blink and the R#13 page alternation; #72 moves the
# picture by R#18 and fills blanked lines with the border colour; #77 lets the
# mode, BL, SPD and the horizontal adjust count from the next line. The save-state
# format stays 19 and gains the sections vdp-engine, vdp-blink, vdp-adjust and
# vdp-waiting: a checkpoint written on 0076e4e restores, one written on this pin
# is refused by a build on 0076e4e. The top-level lib source digest moves
# 92ffd835e95593c20c25a94c770a91c3 -> 53788e26113068f4d75cbbfd872ca1e8.
# 388ff49 = ocaml-msx main, #123 squash-merged on c5e5608 (#119), five commits
# after ca178ea, all in the VDP. #187 ends a block command that is running when
# the mode changes. #82 raises S#0 F and S#2 VR in the left border, 34 cycles
# into the line; #80 starts the frame above the picture and lets R#9 and R#18
# place it, so VBlank moves with them, line interrupts also come in the border
# and Msx.step ends below the picture; #119 looks for sprite collisions line by
# line and fills S#3 to S#6; #123 reads S#1 FH from the beam while IE1 is off.
# The save-state format stays 19, vdp-frame takes the place of vdp-adjust and
# vdp-sprites is new: a checkpoint written on ca178ea restores, one written on
# this pin is refused by a build on ca178ea. The top-level lib source digest
# moves 53788e26113068f4d75cbbfd872ca1e8 -> 2df8d70a92fa10c79f1bb690d3f5f571.
# 043355c = ocaml-msx main, #112 squash-merged on c56648d (#110), seven commits
# after 388ff49, all in the cartridge slot. #92, #95, #96, #99 and #113 add
# openMSX's generic, battery RAM and one-game mappers; Msx.load_cartridge picks
# one of them only when it is named, and otherwise guesses among Konami, Konami
# SCC, ASCII8 and ASCII16.
# #110 puts a BASIC program of at most 16KB in page 2 alone, and #112 counts a
# plain ROM's last 8KB bank when the image is cut short. The save-state format
# stays 19, cartridge-by-name takes the place of cartridge and cartridge-dac is
# new: a checkpoint written on 388ff49 restores, one written on this pin is
# refused by a build on 388ff49. The top-level lib source digest moves
# 2df8d70a92fa10c79f1bb690d3f5f571 -> 07f37b0ab752b3d43a2a89322fe8d0a9.
# a486c9a = ocaml-msx main, #188 squash-merged on 043355c (#112). Rom_db reads
# the software database of openMSX 22, which names a ROM's hash and type as
# attributes, beside the older shape, and answers an error for a file that lists
# no ROM. lib/msx_lane picks a cartridge's mapper with it. Save states do not
# change. The top-level lib source digest moves
# 07f37b0ab752b3d43a2a89322fe8d0a9 -> abb8d006433cf8e2d558ce05cfe72e09.
# 63e9d79 = ocaml-msx main, #189 squash-merged on a486c9a (#188). Rom_db reads
# up to </softwaredb> and answers an error for a file that ends before it, so a
# copy cut short no longer passes the ROMs after the cut for unlisted ones. Save
# states do not change. The top-level lib source digest moves
# abb8d006433cf8e2d558ce05cfe72e09 -> 35eb1bcc52e440150690c4e4a7525181.
# c56c8bb = ocaml-msx main, #190-#193 squash-merged on 63e9d79 (#189). The sound
# goes through a low-pass filter instead of an average: take_audio ends half a
# millisecond before the machine, and a recording that starts late begins that
# much later. VDP ports 0x99, 0x9A and 0x9B share one latch, and Vdp.advance
# answers nothing (lib/msx_lane does not call it). BIT n,(HL) takes two flags
# from the Z80's MEMPTR, which a new save-state section holds: a checkpoint
# written on 63e9d79 restores, one written on this pin is refused by a build on
# 63e9d79. Msx.cart_sram and set_cart_sram are new; lib/msx_lane uses neither.
# The top-level lib source digest moves
# 35eb1bcc52e440150690c4e4a7525181 -> e18b8cd859430587707671170d1075cf.
# 6763b47 = ocaml-msx main, #195-#197 squash-merged on c56c8bb (#193). From each
# sound sample goes the mean of the last 23 ms, so the sound swings around 0
# and a level that holds comes out as 0; a recording that starts late begins
# some 24 ms later instead of half a millisecond. Msx.load_disk shows no
# interface ROM unless asked (lib/msx_lane already asks for none). Save states
# are as they were: a checkpoint goes both ways between the two pins.
# The top-level lib source digest moves
# e18b8cd859430587707671170d1075cf -> 7d84bcf10c6e9bff7f3f6a0e4c1d7ada.
# 878c671 = ocaml-msx main, #198-#199 squash-merged on 6763b47 (#197). Msx.frame_rgb
# draws each line from the VRAM it was shown with, so what a program writes below
# the picture for the next one is not in it. Save states are as they were: a
# checkpoint goes both ways between the two pins.
# The top-level lib source digest moves
# 7d84bcf10c6e9bff7f3f6a0e4c1d7ada -> 96f477a30055eaa323db6d555015b384.
# a5ea165 = ocaml-msx main, #200-#201 squash-merged on 878c671 (#199). A picture
# whose mode changes on the way down has each line in its own mode, and Msx.shown
# gives the names and the sprites of the picture Msx.frame_rgb draws. Save states
# are as they were: a checkpoint goes both ways between the two pins.
# The top-level lib source digest moves
# 96f477a30055eaa323db6d555015b384 -> 54bb0f76f4b9ff32c26c07d93c8788ba.
# 3b5fec8 = ocaml-msx main, #202 squash-merged on a5ea165 (#201). Msx.shown finds
# the names of each row with the registers of its own line, and the sprites with
# those of the first line that shows any. Save states are as they were: a
# checkpoint goes both ways between the two pins.
# The top-level lib source digest moves
# 54bb0f76f4b9ff32c26c07d93c8788ba -> 512017204f4c6ed4d0531abee16f2f29.
# db10afc = ocaml-msx main, #203 squash-merged on 3b5fec8 (#202). Msx.shown takes
# the sprites from the first line that is not blank. Save states are as they were:
# a checkpoint goes both ways between the two pins.
# The top-level lib source digest moves
# 512017204f4c6ed4d0531abee16f2f29 -> c91d74fd4f2c43b36effc5dedfa3d592.
readonly OCAML_MSX_SHA="db10afc4f79dfe876f6662a5602af5b53320d59a"
# DOS emulator core (8086 + BIOS/DOS interrupt surface + CGA/EGA/VGA video).
# Path-pinned locally for core development; SHA-pinned here for CI.
# d887e45 = ocaml-dos #11: keys have names, so lib/dos_lane can take "up" and
# "enter" from a keeper instead of BIOS words in hex. It sits on #9 (the
# real-chip CPU repair and the BIOS/DOS surface) and #10 (graphics modes).
# e1d7f45 keeps screen_digest and input_requests from ocaml-dos #12, and adds
# #26: INT 33h reaches the host mouse handler and the mouse is attached by
# default, so a guest can observe the state injected by Dos_machine.set_mouse.
# 1c75fbc = ocaml-dos #28: a guest reading the BIOS ring head itself counts as
# asking for a key, so a game that polls the ring (삼국지3's copy protection
# and name entry) settles instead of spending every step budget.
# 49bc232 = ocaml-dos #29: a mode set reloads the VGA DAC and the ROM font is
# served in IBM bit order, so 삼국지3's copy-protection prompt is visible and
# its letters are no longer mirrored.
# 909e143 = ocaml-dos #32: the core reports a build-time digest of its lib/
# sources (ocaml-dos.core-identity), which masc shows on DOS answers and /health.
# a4c8b5f = ocaml-dos #33: lib/dune is hashed with the sources, so a flag or
# module-list change moves the digest too.
# d9e2cba = ocaml-dos #34: Dos_snapshot saves and restores the whole machine
# (format 2), which masc_dos_save/masc_dos_restore write through.
# 1d51834 = ocaml-dos #36-#38: EXEC of a truncated MZ child fails instead of
# raising; an Unsupported instruction leaves IP on itself, so running again
# faults again instead of executing the next byte; and separate opens of one
# file share its bytes, so closing one handle no longer overwrites what another
# wrote. #38 moved Dos_snapshot to format 3, which refuses format 2: checkpoints
# written under d9e2cba are refused on restore, and a game starts fresh.
# e570d41 = ocaml-dos #40-#41: ENTER with a nesting level frames its locals
# below the display it pushed, and 186 shift counts use their low five bits
# (#40); re-mapping the EMS page a window already shows keeps the window instead
# of copying the never-saved page over it (#41). 삼국지3 re-maps its EMS page
# all the time, so the old core wiped that page and a carried-over war came
# back as one ruler against himself; the all-AI game then never asked for a key
# again. The snapshot format stays 3, so checkpoints from 1d51834 restore.
# a7b1ad6 = ocaml-dos #42: INT 33h AX=0x0C keeps the mask (CX) and address
# (ES:DX) the guest registered, and set_mouse far-calls the handler when an
# event lands in the mask (AX events, BX buttons, CX/DX position, SI/DI
# movement, consumed like AX=0x0B). Dos_snapshot moves to format 4 carrying
# the registration, which refuses format 3: checkpoints written under e570d41
# are refused on restore, and a game starts fresh (its own save files still
# load). AX=0x0C returns nothing on the chip, so AX is left alone.
# Bump Dos_lane.pinned_core_source_digest (lib/dos_lane/dos_lane.ml) with this
# SHA. test_dos_tools names this file, so the PR that moves the SHA runs it, and
# it fails with the new digest in its message until the two agree. A build that
# says "Library ocaml-dos.core-identity not found" is linking an ocaml-dos older
# than #32: re-run this script with --install, or vendor the pinned core.
# 238d2c9 = ocaml-dos main after #235. Since 323609dd (the commit #46 had
# before its squash) the default CPU is an 80286 (Dos_machine.create ?model;
# I80386 runs 32-bit registers and the 0F opcodes in real mode). Dos_snapshot
# moves from format 6 to 42, which refuses every earlier format: checkpoints
# written under 323609dd are refused on restore. Dos_machine.mount_file returns
# (unit, string) result, and a name DOS cannot hold or a directory's name is an
# Error; read_mounted and mounted_names use the name after DOS has read it
# (upper-cased, cut to 8.3, DATA\X.DAT for a subdirectory). The EXE loader
# counts a module's end from the header's page count and refuses a relocation
# offset past the file even with no entries. Dos_machine.exe_payload_bytes
# (#232) asks it before loading; a module longer than memory wraps onto
# address 0. COMMAND.COM /C runs a built-in COPY (#234), so a guest's SHELL
# "copy a b" writes new files into the mount table, and keep_writes saves them.
# 1b6391b = ocaml-dos main after #245: the OPL2 (388h/389h) synthesizes its
# voices and mixes them into take_audio's PCM beside the PC speaker and the SB
# DAC, so a game that plays FM music (samguk3's KOEI FMDRV) is no longer silent.
# Taking sound never writes machine state, and snapshot format stays 45; the
# synthesizer is not saved, so a restored machine's held notes are silent until
# keyed again. Also brings #236 (COMMAND.COM redirects stdout) and #244
# (protected-mode interrupts through the IDT).
# c4fde4d = ocaml-dos main after #279: Dos_machine.hold_keys keeps keys down until the
# host lets them go, shift, ctrl and alt alone included, and watches_keys says
# whether the program took the keyboard interrupt. Also brings the sound devices
# of #246-#274 (Sound Blaster Pro 2 and 16, OPL3, Tandy, the parallel-port DACs,
# GUS, MIDI), which a machine has only when it is created with them;
# Dos_audio.wav_header now takes ~channels. A newline named as one character is
# Enter (#276), and opening a name DOS cannot hold is error 2 (#277). Snapshot
# format stays 45.
# 9f230d7 = ocaml-dos main after #280: the sound code compares its integers with
# Int.min, not with the comparison that works on any value. The samples and
# snapshot format 45 are the same.
readonly OCAML_DOS_SHA="9f230d73f10bae88a5ba2721fb4eeff314318b08"
# cohttp-eio 6.2.1 carries the partial body read fix and typed response-head
# errors. The latter lets browser-host distinguish peer EOF (retryable) from
# malformed HTTP (answered, do not replay). Keep this pin until both changes
# are in a release or the upstream branch.
readonly COHTTP_EIO_SHA="9963da4c028b5681ff96eeeaa9b276d6be60c507"
# H2 0.13.0 with typed body completion, discarded DATA credit recovery, and
# balanced concurrent peer-stream accounting. Refused or server-pushed streams
# must not release another request's slot. Keep core and Eio on one source.
# https://github.com/jeong-sik/ocaml-h2/pull/2
readonly H2_SHA="d7601f201da809857f3878172eea513aaea498ac"
# eio 1.3 + three commits, for two scheduler faults around signals.
# 1. The scheduler retries its wake-up pipe on EINTR (ocaml-multicore/eio#957).
#    Eio 1.3 reads that pipe with a bare Unix.read, so a signal that lands on
#    the read raises Unix_error(EINTR) out of Eio_main.run and ends the process.
#    The masc server exited that way on 2026-10-13 and 2026-10-15 (#43225), and
#    the second time it stayed down for 18 hours.
# 2. A signal wakes a scheduler that is about to block (eio#956). In 1.3 such a
#    SIGCHLD is recorded but wakes nothing, so a child's exit goes unseen until
#    the next timer or I/O event.
# eio, eio_linux and eio_posix share the new Eio_unix.Private.Signal_fd, so they
# move together; eio_main has no change and stays the released one. Pinned as
# version 1.3 so the lock constraints still hold. Remove the pins when masc
# moves to an Eio release that carries both fixes.
# The fork's eio_linux.opam also keeps opam-repository's `uring < 2.14.0` cap:
# without it a fresh Linux switch takes uring 2.15.x and sched.ml in 1.3 does
# not compile (Uring.Res.t vs int; RC run 50107616029).
readonly EIO_SHA="aac006b27511da219861f62baf2b71a10e4aecbc"
# tls-eio 2.1.5 + one commit: a TLS session hands its ciphertext to the flow
# under it with a write. tls-eio 2.1.5 copies it from a string source, and a
# socket takes such a source through Eio.Flow.Pi.simple_copy, 4096 bytes a
# write: on the bench the server spent 32~53% less CPU per MB with the write
# (#51374, bench run4). Pinned as
# version 2.1.5 so the lock constraint and the tls package stay 2.1.5's.
# Remove the pin when a tls-eio release writes its ciphertext this way.
readonly TLS_EIO_SHA="2c0f8615865a8ae54188b706628d84474b26d8da"

include_bisect=false
include_compact_protocol=false
do_install=false
do_check=false
for arg in "$@"; do
  case "$arg" in
    --with-bisect)
      include_bisect=true
      ;;
    --with-compact-protocol)
      include_compact_protocol=true
      ;;
    --install)
      do_install=true
      ;;
    --check)
      do_check=true
      ;;
    *)
      echo "unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done


# Accumulate the package names we pin so a follow-up `opam install` in
# --install mode can rebuild exactly the set that changed, nothing more.
pinned_pkgs=()

# --check reports which of the pins below the active switch is missing or
# holding at a different target, and pins nothing. It exists because a pin
# added here reaches a developer's switch only when they re-run this script,
# and nothing told them to: cohttp-eio was pinned on 2026-09-05 (#33206) to
# stop a body-flow bug that silently corrupts SSE payloads, and two days
# later the switch this was written on still had the stock build. The check
# reads one `opam pin list`, so adding a pin above is enough to cover it.
pin_drift=()
# A pin the developer aimed at a checkout on this machine. Kept apart from
# drift because it is the opposite situation: drift means the switch quietly
# holds a build nobody chose, while a path pin is a deliberate act -- someone
# is editing that dependency. Failing on it was worse than useless, because
# the only repair this script offers (--install) replaces the path pin with
# the git one and throws the working copy out of the build.
pin_local=()
# One "name<TAB>target" line per live pin. A table rather than an associative
# array: macOS ships bash 3.2, where `declare -A` does not exist.
live_pin_table=""

load_live_pins() {
  # `opam pin list` prints `name.version  kind  target  (at sha)`, and writes
  # the target with a `git+` prefix that `opam pin add` does not take.
  live_pin_table="$(opam pin list 2>/dev/null | awk '
    { name = $1; sub(/\..*/, "", name)
      target = $3; sub(/^git\+/, "", target)
      print name "\t" target }')"
}

# awk reads the whole table: an awk that exits at the match can close the pipe
# while printf is still writing, and under pipefail that SIGPIPE (exit 141)
# ended the --check dune-local.sh runs before every build.
live_pin_target() {
  printf '%s\n' "${live_pin_table}" \
    | awk -F'\t' -v want="$1" '$1 == want && !found { print $2; found = 1 }'
}

# A target naming a place on this machine rather than a repository to fetch.
# `opam pin list` writes these as `file:///path` for a path or rsync pin.
is_local_pin_target() {
  case "$1" in
    file://* | /*) return 0 ;;
    *) return 1 ;;
  esac
}

check_pin() {
  local package="${1%%.*}"
  local want="$2"
  local have
  have="$(live_pin_target "${package}")"

  if [[ -z "${have}" ]]; then
    pin_drift+=("${package}: not pinned; expected ${want}")
  elif [[ "${have}" == "${want}" ]]; then
    :
  elif is_local_pin_target "${have}"; then
    pin_local+=("${package}: your checkout at ${have}; this repo names ${want}")
  else
    pin_drift+=("${package}: pinned to ${have}; expected ${want}")
  fi
}

opam_pin_add() {
  local package="$1"
  local source="$2"
  shift 2

  if $do_check; then
    check_pin "${package}" "${source}"
    return 0
  fi

  # A path pin is somebody's working copy, and re-pinning it to the named
  # commit throws that out of the build -- which is what the check used to
  # send people here to do, to fix an unrelated package. Left alone and said
  # out loud; OPAM_PIN_REPLACE_LOCAL=1 asks for the named commit back.
  local live
  live="$(live_pin_target "${package%%.*}")"
  if [[ -n "${live}" ]] \
     && [[ "${live}" != "${source#git+}" ]] \
     && is_local_pin_target "${live}" \
     && [[ "${OPAM_PIN_REPLACE_LOCAL:-0}" != "1" ]]; then
    echo "[opam-pin] keeping your checkout for ${package}: ${live}" >&2
    echo "[opam-pin]   this repo names ${source#git+}; OPAM_PIN_REPLACE_LOCAL=1 to switch back" >&2
    return 0
  fi

  local max_attempts="${OPAM_PIN_RETRIES:-4}"
  local retry_delay_sec="${OPAM_PIN_RETRY_DELAY_SEC:-5}"
  local attempt=1
  local status=0

  while true; do
    # Printed before the network call so a run that stalls here names the
    # dependency and source it is waiting on (#26179): GitHub shows a running
    # job's log only once the job ends, and the line is the last one written.
    echo "[opam-pin] pinning ${package} from ${source} (attempt ${attempt}/${max_attempts})" >&2
    if opam pin add "${package}" "${source}" "$@"; then
      return 0
    else
      status=$?
    fi

    if [[ "${attempt}" -ge "${max_attempts}" ]]; then
      echo "[opam-pin] ERROR: opam pin add failed after ${attempt} attempts: ${package} ${source}" >&2
      return "${status}"
    fi

    echo "[opam-pin] WARN: opam pin add failed for ${package} (attempt ${attempt}/${max_attempts}, exit=${status}); retrying in ${retry_delay_sec}s" >&2
    sleep "${retry_delay_sec}"
    attempt=$((attempt + 1))
  done
}

# Read for every mode. A pinning run needs it too, so it can tell a package
# nobody has touched from one already aimed at a checkout on this machine.
load_live_pins

if $include_compact_protocol; then
  opam_pin_add compact-protocol "https://github.com/jeong-sik/compact-protocol.git#${COMPACT_PROTOCOL_SHA}" -n -y
  pinned_pkgs+=("compact-protocol")
fi

# mcp_protocol_eio and mcp_protocol_http merged into mcp_protocol
# as sub-libraries (mcp-protocol-sdk#60). Pin the released single-package line.
opam_pin_add mcp_protocol "https://github.com/jeong-sik/mcp-protocol-sdk.git#${MCP_PROTOCOL_SHA}" -n -y
pinned_pkgs+=("mcp_protocol")
opam_pin_add ws-direct-core "https://github.com/jeong-sik/ws-direct.git#${WS_DIRECT_SHA}" -n -y
pinned_pkgs+=("ws-direct-core")
opam_pin_add ws-direct-gluten "https://github.com/jeong-sik/ws-direct.git#${WS_DIRECT_SHA}" -n -y
pinned_pkgs+=("ws-direct-gluten")
opam_pin_add ws-direct-eio "https://github.com/jeong-sik/ws-direct.git#${WS_DIRECT_SHA}" -n -y
pinned_pkgs+=("ws-direct-eio")
opam_pin_add ocaml-msx "https://github.com/jeong-sik/ocaml-msx.git#${OCAML_MSX_SHA}" -n -y
pinned_pkgs+=("ocaml-msx")
opam_pin_add ocaml-dos "https://github.com/jeong-sik/ocaml-dos.git#${OCAML_DOS_SHA}" -n -y
pinned_pkgs+=("ocaml-dos")
opam_pin_add cohttp-eio.6.2.1 "https://github.com/anyang-keepers/ocaml-cohttp.git#${COHTTP_EIO_SHA}" -n -y
pinned_pkgs+=("cohttp-eio")
opam_pin_add h2.0.13.0 "https://github.com/jeong-sik/ocaml-h2.git#${H2_SHA}" -n -y
pinned_pkgs+=("h2")
opam_pin_add h2-eio.0.13.0 "https://github.com/jeong-sik/ocaml-h2.git#${H2_SHA}" -n -y
pinned_pkgs+=("h2-eio")
opam_pin_add eio.1.3 "https://github.com/jeong-sik/eio.git#${EIO_SHA}" -n -y
pinned_pkgs+=("eio")
# eio_linux is available on Linux only; `opam install` refuses it elsewhere.
if [[ "$(uname -s)" == "Linux" ]]; then
  opam_pin_add eio_linux.1.3 "https://github.com/jeong-sik/eio.git#${EIO_SHA}" -n -y
  pinned_pkgs+=("eio_linux")
fi
opam_pin_add eio_posix.1.3 "https://github.com/jeong-sik/eio.git#${EIO_SHA}" -n -y
pinned_pkgs+=("eio_posix")
opam_pin_add tls-eio.2.1.5 "https://github.com/jeong-sik/ocaml-tls.git#${TLS_EIO_SHA}" -n -y
pinned_pkgs+=("tls-eio")

if $include_bisect; then
  # bisect_ppx opam constraints lag newer compilers; keep CI solvable under OCaml 5.5 by pinning.
  opam_pin_add bisect_ppx "git+https://github.com/patricoferris/bisect_ppx.git#${BISECT_PPX_SHA}" -n -y
  pinned_pkgs+=("bisect_ppx")
fi

if $do_check; then
  # Said whether or not anything failed, so a build off a working copy says so
  # once per run instead of looking like a build of the named commit.
  if [[ ${#pin_local[@]} -gt 0 ]]; then
    echo "[opam-pin] built from a checkout on this machine, not the named commit:" >&2
    printf '[opam-pin]   %s\n' "${pin_local[@]}" >&2
    echo "[opam-pin] whatever is in that directory right now is what links." >&2
    echo "[opam-pin] to go back to the named commit: OPAM_PIN_REPLACE_LOCAL=1 bash scripts/opam-pin-external-deps.sh --install" >&2
  fi
  if [[ ${#pin_drift[@]} -eq 0 ]]; then
    if ${ocaml_version_drift}; then
      echo "[opam-pin] all ${#pinned_pkgs[@]} pins are in place, on the wrong compiler" >&2
      exit 1
    fi
    echo "[opam-pin] all ${#pinned_pkgs[@]} pins are in place"
    exit 0
  fi
  echo "[opam-pin] the active switch does not carry these pins:" >&2
  printf '[opam-pin]   %s\n' "${pin_drift[@]}" >&2
  echo "[opam-pin] the installed build is not the one this repo expects" >&2
  echo "[opam-pin] repair: bash scripts/opam-pin-external-deps.sh --install" >&2
  exit 1
fi

if $do_install; then
  echo ""
  echo "[opam-pin] --install set; rebuilding ${#pinned_pkgs[@]} pinned packages..."
  # opam's depext (e.g. conf-gmp -> libgmp-dev) runs
  # apt-get from this script too, and #45174 refreshed the index only in
  # install-ocaml-deps/install.sh. A stale runner index then 404s every deb
  # this install asks for (run 40038962695, step exit 10), so refresh here as
  # well before the first apt-get can run. Same shape as #45174: a warning, not
  # a hard failure, so an air-gapped mirror still gets its chance. A machine
  # without apt, such as a Mac, has no index to refresh, and asking sudo for
  # one only stops the install at a password prompt.
  refresh_apt_index() {
    command -v apt-get >/dev/null 2>&1 || return 0
    local started_at
    started_at="$(date +%s)"
    echo "Refreshing apt package index..."
    if sudo apt-get update -qq; then
      echo "Refreshed apt package index in $(( $(date +%s) - started_at ))s"
    else
      echo "::warning::apt package index refresh failed; attempting install with existing package index" >&2
    fi
  }
  # shellcheck source=scripts/ci/opam-system-packages.sh
  source "${SCRIPT_DIR}/ci/opam-system-packages.sh"
  if opam_may_skip_system_packages \
     && opam install --yes --no-depexts "${pinned_pkgs[@]}"; then
    echo "[opam-pin] the restored switch was asked for no system packages."
  else
    refresh_apt_index
    opam install --yes "${pinned_pkgs[@]}"
  fi
  echo "[opam-pin] install complete. Installed binaries now match the pins above."
else
  echo ""
  echo "[opam-pin] Pins updated. NOTE: installed binaries are still the previous versions."
  echo "[opam-pin] Run the same command with --install to rebuild, or run manually:"
  printf '[opam-pin]   opam install --yes'
  printf ' %s' "${pinned_pkgs[@]}"
  printf '\n'
fi
