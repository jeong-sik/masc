# Native MIDI phrase observation

The native score companion selects and loads the user's VST3 instruments,
renders the selected score tracks to MIDI and WAV, and starts the local audio
player. This worker reads its latest `snapshot.json` through the generic
`snapshot_file` input. VST binaries, licenses and editors stay with the companion.
The worker is `masc-addon-worker vst-phrase`, a host process. The host reads the
file and hands it over; the worker opens no file and uses no network.

Install the viewer and its VST host with `scripts/install-alphatex.sh`
(Python 3.12+). In the TUI, open `/score`, press Space or `i`,
select a VST, then select its default state or a saved `.vstpreset`. Press `e`
in the preset menu to open the instrument's own factory browser and close its
window to save that complete sound. `l` repeats, Space pauses/resumes, `s` stops.

The masc server carries this package. Use the installation declaration in
`docs/examples/lane-addons/vst-phrase.toml` after replacing its snapshot path.
An installation that ran the container keeps its `id`: replace its
`manifest_path` line with `package = "vst-phrase"` and keep
`operator_authority = true`.
On macOS the default is `~/Library/Application Support/masc/vst/snapshot.json`;
elsewhere it is `$XDG_STATE_HOME/masc/vst/snapshot.json` (default
`~/.local/state/masc/vst/snapshot.json`). `--state-dir` overrides the companion's
directory. Point the installation at the same path explicitly.

The worker projects only the supplied snapshot. On automatic refresh the host
reads the file and skips the worker when the captured input matches the last
committed observation. This keeps unrelated Keeper activity from publishing
the same playback state repeatedly. A changed snapshot or an explicit
**관측** request still runs the worker. See [source refresh](../../docs/guides/lane-addon-refresh.md).

The output preserves instrument/preset selection, exact MIDI/WAV hashes, retained
file references, failure detail and source coordinates. Coverage describes the
supplied latest state, not a complete history. Playback events identify the
local player process; they do not measure device audibility. A render failure is
a known state, not a successful silent render. This observer has no action tool:
local playback does not create a `masc_lane_act` receipt.

In the phrase editor, `:wave PATH` also updates this snapshot for a selected VST.
`exported` means the WAV was copied to the requested destination; its evidence
references that file and the retained MIDI with their render hashes.
`export_failed` retains the requested destination and error without claiming a
published WAV. An export does not start or acknowledge an audio player.

No Steinberg or other vendor binary, factory preset, license or sample library is
redistributed.
