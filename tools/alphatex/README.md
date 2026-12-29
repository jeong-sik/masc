# alphaTex in the terminal

For a complete phrase, voicing and three-lane arrangement experiment, see the [eight-bar music laboratory](MUSICAL-LAB.md).


The full score view uses the pinned alphaTab 1.9.0 importer,
alphaSkia 3.5.147 engraver, MIDI generator and AlphaSynth synthesizer.
Both installations use [the same ESM patch](alphatab-studio.patch)
for written keys on B instruments, tied piano notes in GP files, fractional BPM,
MusicXML clef octave changes and da capo returns. With a pickup, da capo returns
to the second measure. An explicit segno or repeat keeps its own destination.
An explicit new clef starts at its own octave. A measure without a clef keeps
the preceding one.
The companion includes the patch in the library notice.
Bravura is loaded explicitly for music glyphs.
alphaTab's Skia backend draws the terminal's PNG. Only the
selected system is rasterized in the interactive view, preserving official
fragment positions without allocating a whole-song image.

Install Node.js 22+ and pnpm, then run `scripts/install-alphatex.sh` from the
repository. This installs `masc-alphatex` beside the MASC commands and its
runtime files under the adjacent `share/masc/alphatex/<source digest>` directory.
Installation validates the native backend before atomically replacing the
launcher; an existing score view retains its own immutable runtime. The helper
must be on the TUI's PATH. For development, run `pnpm install --frozen-lockfile`
here and put this directory on PATH; `masc-alphatex` is the launcher.

In Keeper chat, `/score` opens the latest closed `alphatex` or `atex` fence in
the loaded conversation. `/score 2` opens the preceding score. This freezes
the source before transferring terminal ownership and returns to the same
conversation on exit. No source is sent to a browser or external service.

The full view currently requires a terminal supporting Kitty graphics with
measured cell dimensions: Ghostty, Kitty or WezTerm. The chat's ASCII preview
remains available on other terminals. In the score view:

- Up/Down or j/k scroll; PageUp/PageDown move a viewport and continue across
  systems; `[`/`]` select a system; Home/End jump to the start/end of the score.
- +/- change notation size; `t` cycles all tracks and individual tracks.
- Left/Right select a frozen score from the current conversation snapshot.
- Space opens instrument selection before rendering the selected tracks, then
  pauses/resumes playback. `i` stops the current phrase and opens the picker.
- Select a VST3 candidate to verify it is an instrument, then choose its default
  sound or a saved `.vstpreset`. `/` searches, Enter selects, Escape cancels.
  The second line always names the live choice (`Retrologue · Warm Pad`, or
  `Retrologue · default state`); the picker marks that row with `●`, so the
  cursor (`›`) and the sounding instrument never read alike. The footer lists
  only the keys the open menu answers: `Enter:play` and `e`/`p` appear in the
  preset menu, `Enter:select` in the plug-in list.
  In the preset menu, `e` asks for a sound name, then opens the instrument's
  native editor and sound browser. Close that window to save the complete sound
  under that name. Existing sounds are never overwritten; choose another name
  to save a variation. Escape cancels before opening the editor. `p` accepts a
  preset file path.
- `l` toggles repeat, using the same rendered audio for each repetition.
- `r` opens audio/MIDI input selection and the recording timeline on macOS and Linux.
- `v` shows the source and complete official diagnostics; `s` stops playback;
  `q` or Escape returns to the conversation.

`scripts/install-alphatex.sh` also installs the VST host when Python 3.12+ is
available (`--python` selects the interpreter). The viewer starts the host from
its own runtime, so the two always come from the same revision. The host runs natively so vendor libraries and licensing stay on
the user's machine. The picker remembers the exact instrument and preset.

The continuous VST synthesis and [device-clocked PCM output](native/PCM-OUTPUT.md)
layers support live-audition integration. The PCM companion requires macOS15+
and Swift6. It uses the selected output's sample rate and hardware buffer size,
pins that device, and reports underrun rather than silently queuing late audio.
The piano-roll UI uses these layers for explicit monitored step input.
Loading, licensing, rendering and silent-output failures are reported without
substituting another instrument. Cubase-bundled instruments such as Retrologue
and HALion Sonic appear when installed; usable sounds still depend on the user's
installed content and license. Native factory sounds are selected in their own
editor, rather than inferred from plug-in parameters.

For VST playback, the official engine generates MIDI, including track selection,
repeat order, effects and tempo events. The native host retains note timing and
expression, excluding MIDI bank/program messages so the explicitly selected VST
sound remains authoritative. This does not synchronize a plug-in's internal
arpeggiator or effect transport. See `tools/vst/README.md` for the render contract.

The explicit SoundFont entry synthesizes a private temporary PCM WAV by the official engine,
including its repeat order, instrument changes and note effects. It uses
the SoundFont given as `--soundfont`, otherwise the alphaTab package's
Sonivox SoundFont. Playback uses afplay, ffplay, aplay or SoX play
from PATH, in that order. A player failure is reported in the view. Playback
stops when the view closes. VST renders and their exact MIDI inputs remain in
the native state directory with SHA-256 metadata for later comparison; temporary
playback files are removed. There is no synchronized playback cursor yet.
Track selection isolates sounding parts while preserving the full score's
pickup/grace timing, repeats and tempo. Parts explicitly sharing a MIDI channel
(such as percussion on channel 9) retain the official shared channel program,
volume and controller state; solo does not create independent MIDI channels.

Native preferences, presets, retained renders and `snapshot.json` default to
`~/Library/Application Support/masc/vst` on macOS, or
`${XDG_STATE_HOME:-~/.local/state}/masc/vst` elsewhere. `--state-dir` overrides this
host-local directory. The `vst-phrase` Lane observer can consume that exact snapshot
through a separately configured `snapshot_file` source. It retains local process
events and render evidence; it does not establish device audibility, a complete
playback history, or a Lane action receipt.

Malformed alphaTex remains malformed: diagnostics and the original source
are retained. In particular, `\staff {score tabs}` uses **tabs**, not `tab`.
Support is defined by this pinned engine version, including its own limits
and defects; a passing fixture set is not proof of every possible notation.

To validate or export a file without a terminal:

```sh
node viewer.mjs example.atex --check
node viewer.mjs example.atex --render score.png --audio score.wav
node viewer.mjs example.atex --export-midi score.mid
node viewer.mjs example.atex --audio score.wav --soundfont FluidR3_GM.sf2
pnpm test
```

`--render` draws the whole score as one PNG. `--export-midi` writes a
Standard MIDI File with a track for each part. A part has one channel for its
unbent notes and further ones for notes that bend, slide or shake apart from
the others. A score that needs more than fifteen beside the drums goes on to
the next MIDI port, and a player that passes over ports mixes those parts up.
`--audio` plays the same performance and writes 44.1 kHz stereo WAV, about
10 MB a minute.

With `--soundfont PATH` the host's `fluidsynth` plays `--audio` with that
SoundFont: the last note rings out past the last bar, and the loudest sample
sits at -1 dB. An instrument the SoundFont lacks is played by another one, as
`fluidsynth` chooses. A note its instrument has no sample for is silent, and
`unplayed` in the printed line names it, except for a MIDI file with SysEx, which
can change what its bank numbers mean. Without `--soundfont` alphaTab plays its
small Sonivox SoundFont and stops at the last bar. `--audio-max-bytes N` stops the WAV
before the files of the export pass N bytes together: a score that plays longer
leaves no WAV and exits 73, and a FluidSynth WAV keeps as much of the ring as
fits.

Each export prints one JSON line: engine, version, title, tracks and bars, and
after `--audio` what played it. Source that does not parse exits 65 with
alphaTab's diagnostics on stderr, a SoundFont this host cannot play exits 69,
and any other failure exits 1. MASC's `keeper_music_render` tool runs these
exports on the server host. It passes the largest WAV the attachment store
could keep as `--audio-max-bytes`, and runtime.toml's `[tui] midi_soundfont`
as `--soundfont`.

Exports refuse to overwrite an existing file. Rendering and synthesis in the
interactive view run on workers. Only the active generation may replace the
score or start audio, and workers stop before temporary files are removed.

## MIDI keyboard step entry

In the piano roll, `:step-input` opens a MIDI source picker. Choose with Up/Down
and Enter; `r` refreshes, Esc/q cancels. Refresh retains the selected UID; if it
disappears, choose again explicitly. Discovery opens no audio, capture or output
route. `:step-input SOURCE_UID` still arms a known UID directly. Set the cursor
and track before arming; source documents also need a selected pattern and an unambiguous
channel (`:channel 1–16`). Press keys together, then release all of them: the
chord is inserted in one undoable edit and the cursor advances by note length.
This works in phrase tracks and original-tick PPQ/SMPTE MIDI source tracks.

`:step-stop` drains admitted input; leaving the piano roll also joins input before
the final save. An incomplete held chord is discarded. Manual cursor/track/
channel/project edits stop input, so held notes cannot move into a new
context. Use `:step-input` again after changing context. Stop step entry before
playback, recording, instrument selection or opening the arrangement.

Input groups/channels distinguish held keys and are mapped to the chosen target
track/channel. MIDI2 velocity is explicitly reduced to seven bits; zero-velocity
MIDI2 attacks become the quietest supported note, while MIDI1 note-on-zero is a
release. Source notes retain projected release velocities. Sustain/controllers,
expression and SysEx do not alter step notes. MIDI2 note attributes and repeated
voices that would overlap the same target key fail explicitly. This mode has no
live audio/MIDI echo unless `--monitor` is requested. Use the recorder for timed
playing and raw MIDI2 capture.

Use `:step-input --monitor` (or `:step-input SOURCE_UID --monitor`) to hear
the keyboard through the selected project-bound VST or bound FluidSynth sound
and audio output. Use `:soundfont-fluid [SF2_PATH]` to select FluidSynth. Select the
instrument with `i` first; `:output DEVICE_UID` chooses audio hardware and
`:audio` returns from a MIDI destination to audio. The source picker opens the
same single MIDI input for note editing and listening. Input arms after the
selected output has started with the captured VST preset or frozen SF2. No fallback sound
or output is substituted on failure.

A dedicated worker owns the synth stream and device-clocked PCM requests, so
synchronous terminal editing or drawing does not have to answer each audio
block. The terminal sends one admitted MIDI packet at a time; device demands
continue independently while the terminal is busy. Stop and cancellation join
the synth, output and worker before the input owner finishes. This separation
does not guarantee that a plug-in or the operating system can always meet the
device deadline.

Monitoring maps supported MIDI1/MIDI2 channel notes, sustain/CC, pressure and
pitch bend to the selected track/channel. MIDI2 values are reduced to MIDI1
resolution for either synth; incoming bank/program changes are ignored. VST
presets remain authoritative. FluidSynth initializes authored phrase channels
with their program, level and pan; imported-source live input explicitly starts
with program0, volume100 and pan64 on the selected channel. It does not restore
arbitrary imported device state for the new live input. Unsupported SysEx/per-note data and colliding
target keys fail explicitly. Unrelated releases do not cut another source key.
Expression affects listening, not the inserted step notes. Events play in order
at the next available device block; this mode does not preserve live performance
timing. FluidSynth additionally applies messages at the next absolute engine
control boundary. Deferred events survive device-block cuts; distinct positive
note boundaries that collapse at one engine boundary fail explicitly. No
physical latency or sample-exact event application is promised. `:step-stop`, `:stop`, route changes and leaving the view retire audio;
admitted step edits still drain before saving. Device underruns are errors.

Use `:practice-record PATH [SOURCE_UID]` to record live MIDI over phrase backing.
The source picker retains the requested new take path. Choose a project-bound
VST or bound FluidSynth sound first; the output starts and supplies an actual source-render clock before
MIDI opens. Recording leaves phrase notes, cursor and undo history unchanged.
`:step-stop`, a route change or leaving the view drains admitted input, closes
the monitor and finalizes the take. The terminal reports the saved path; a
recording failure retains its path and error for recovery.

Each take uses a fresh directory with owner-only permissions. `context.json`
freezes the project, target track and repeating backing plan, including private
captured preset or SF2 bytes. `armed.json` records the selected MIDI input header and
source-render clock. Each `events.jsonl` row contains the original `packet`
(UMP words, source, ordinal, hostTime and timestampOrigin) plus a signed exact
`nominalFrame` fraction. Packets are written and synced before audition
projection and native ACK; unsupported audition data is retained before the
route fails. Original timestamps remain authoritative. Nominal placement does
not measure physical latency or compensate hardware drift.

`take.json` is the final receipt, with packet count, input/audio retirement,
content hashes and `complete`, `cancelled` or `failed` status. Missing/invalid
final metadata is an incomplete take, never success. Stop before arming leaves
a cancelled empty take; input/audio/storage failures retain recoverable files.
Cancellation remains owned while files close and hashes are computed. The final
decision is then sealed before receipt publication; later cancellation cannot
rewrite that decision, while publication errors still reject completion.
Existing directories/files are never reused. Import the completed MIDI take in
the arrangement editor with `:import-practice PATH`; simultaneous WAV input uses
the separate audio/MIDI recorder.
Diagnostics include the take path/status/count without exposing preset bytes.

After stopping or a monitoring error, `:step-diagnostics PATH` exports the last
owned monitor's JSON report without overwriting a file. During monitoring it
exports a current snapshot. Reports retain the selected source, sound identity
and preset hash (not preset bytes), output UID/format, first failure and validated
native final receipt. `fault` distinguishes `none`, `underrun` and `render-format`;
frame counters show rendered, discarded and missing audio. Device-side demand
timing separates completed playing blocks from initial prefill, and reports the
age of an outstanding request at teardown. These observations include IPC and
scheduling delay; they do not by themselves prove which component caused a stall.
If the native process dies without a valid final receipt, `final` stays null.
Diagnostics never turn missing audio into successful playback.
The report retains a source-render host/frame anchor when the output callback
provided a valid timestamp. It is separate from the engine-start acknowledgement
and does not imply physical latency calibration. Active export requests a fresh worker observation; its `observedAt` identifies
the sampling instant. Internal synchronous diagnostics retain the last worker
message. `worker.closed` and `terminalReceived` distinguish actual worker exit
from an acknowledged cleanup. An unexpected exit without that receipt remains
a failure and does not invent native closure or a successful final report.

`:practice-input [SOURCE_UID]` opens free-play practice on the selected phrase
track. The other audible tracks repeat through the chosen VST preset, honoring
their mute/solo, level and pan. With loop enabled the selected loop range repeats;
otherwise the whole phrase repeats. The selected track is replaced by live input.
Playing does not insert notes, advance the cursor or create undo entries.
`:step-stop` ends the session; route, instrument, loop or editor context changes
retire it before another session. Input opens after audio starts, so an early
backing note can sound before the MIDI ready acknowledgement.

One worker and one PCM output clock every participating track. Live and backing
tracks use separate persistent VST instances, retaining independent same-pitch
voices and expression even with omni synths. All instances use the captured
project preset; GM program changes do not select different sounds. Blocks are
summed without automatic normalization or clipping. Diagnostics include the
participating channels, instance count, produced frames, peak and count of
samples above full scale; lower track levels if the mix is too loud. Synth or
output failure stops the entire session. Absolute cycle ticks are rounded once
at the output rate, preventing cumulative loop rounding drift. Notes or cycles
shorter than one output frame are refused.

This command currently uses editable phrase tracks. Original MIDI sources keep
their existing arrangement transport and raw recorder; practice input does not
record timestamps or replace an arrangement recording take.

`:step-length VALUE` changes only the next input length, without editing an
existing note or adding undo history. `:step-rest [VALUE]` advances the cursor
without making notes; its default is the current input length (the grid step for
source point notes). Both controls work between chords while input is armed;
release all keys first. A manual `:step-stop` begins draining and refuses further
step controls until it completes. Already queued controls remain owned at view
close, before the final save.

Values are exact nonnegative decimals or integer fractions in quarter-note beats,
or frames for SMPTE sources: `:step-length 1/3` is a triplet at phrase PPQ960;
`:step-length 1.5` is a dotted quarter. Values must resolve to whole original
ticks; a PPQ1001 source accepts `1/7` (143 ticks) and refuses `1/2`. Phrase lengths
and rests must be positive; source length `0` creates a point note. `[`/`]` still
edit an existing note at the cursor and stop step input. At a phrase endpoint,
extend the document or move the cursor before starting another chord.

The installed source-only MIDI reader accepts one explicit CoreMIDI source
without an audio input or output route. It retains complete delivered UMP words
and integer host timestamps, acknowledges each asynchronous consumer decision,
and drains admitted input on normal stop.
See [source-only MIDI input](MIDI-INPUT.md) for the protocol, ownership and checks.

## Recording audio and MIDI

On macOS, the installer compiles a CoreAudio/CoreMIDI companion using the Xcode
command-line tools. On Linux it takes the ALSA edition from the MASC release of
the checkout, for x86-64 and ARM64; it needs glibc 2.35 and the ALSA library
(`libasound2`). A checkout that differs from its release is compiled when Swift
and `libasound2-dev` are installed. In a score view press `r`, or run `masc-alphatex --record`.
Device discovery does not capture audio. Choose the audio input with `i` and
the MIDI sources with `m`, then press `r` to begin a new take. `s` stops and saves;
leaving the view also waits for file finalization. Recording never starts merely
because the score view opens. The input may be a connected audio interface,
built-in microphone, aggregate device or loopback device exposed by CoreAudio, or
an ALSA device: `default`, or an ID from `--devices`. A USB device has an ID of
its own there, because its ALSA name can move to another device.

The take folder is displayed before recording. Its default is `music-sessions`
under the process's working directory; `--session-root /path/to/folder` chooses
another location. Every take has its own directory and no saved take is replaced.
`--input DEVICE_UID` and `--midi=all|none|SOURCE_ID` preselect inputs from
`--devices`; the recording still requires pressing `r`. Use the equals form for
MIDI IDs: CoreMIDI may assign a negative ID, which a separate CLI argument would
parse as an option. For example, `--midi=-123` selects that exact source ID.
WAV channel waveforms and MIDI source/group/channel tracks share the native host
clock. Waveforms show captured block extrema, not an editable sample waveform.
Use arrows to scroll tracks or time, +/- to zoom, and `f` to follow incoming data.
Space starts/stops playback of the saved take. With no MIDI output selected it
plays the WAV; the native audio output is used when it is installed, with the system default
as the initial route. Press `a` to cycle audio outputs or use `:output AUDIO_UID`.
Press `o` to cycle MIDI destinations or use `:midi-output MIDI_UID` to play the
original UMP alongside the WAV. `:source SOURCE_ID MIDI_UID` binds one recorded
input source to a destination; each source containing packets needs an explicit
binding or the default MIDI destination. Choosing a new default MIDI destination
clears the individual source bindings. The source ID is the recorded input's ID,
which may differ from currently connected devices.

During native playback, `p` pauses/resumes and `:seek SECONDS` moves audio and MIDI
together; `:pause`, `:resume` and `:stop` are also available. Pausing, resuming
and seeking may be refused when the captured MIDI state cannot be reconstructed
safely. These controls do not change the saved take. The
playhead's running position is an estimate between native acknowledgements.
Open an existing take with:

```sh
masc-alphatex --devices
masc-alphatex --session /path/to/take-directory
```

Press `e` after saving to export one MIDI 2.0 Clip per input source. UMP group and
channel data, 16-bit velocity and 32-bit controllers remain intact. Clip times
are quantized to 1000 ticks per quarter note; original timestamps and every UMP
word remain in `midi.ump.jsonl`. Clip-owned timing/start/end utility messages are
not duplicated in the export. Capture failures remain visible and retain their
files. See the [native protocol](native/README.md) for clock and failure semantics.

This view records and auditions a simultaneous take. Use the
[arrangement editor](ARRANGEMENT.md) for multi-take placement and mixing,
[record into an arrangement](#choose-correction-for-new-arrangement-recordings),
or [practice an arrangement range](#continuous-arrangement-range-practice). Live input monitoring
is a [separate workflow](INPUT-MONITORING.md); the take view does not enable it.
The existing score playback remains available when returning to the score view.

alphaTab is MPL-2.0, Bravura is OFL-1.1, alphaSkia is BSD-3-Clause. Their notices ship
with the locked dependencies. The Sonivox license is in alphaTab's
`dist/soundfont/LICENSE` and must remain with a redistributed installation.
JZZ and JZZ MIDI SMF are MIT-licensed; their notices ship with the pinned packages.
## Music Studio

masc carries the Studio of the Dashboard. It needs Node.js 22 or newer on the
server's PATH. The TUI runs `masc-alphatex`, which it finds on its own PATH, and
opens a song only when both are of one revision: run `scripts/install-alphatex.sh`
from the source of the masc you installed.
To attach the Music Studio Lane, save the operator declaration as described in the [Music Studio Lane installation guide](../../addons/music-studio/README.md).

The music workspace is `<base-path>/.masc/music/projects`.

`scripts/build-music-studio.sh` makes the Studio that masc carries from the
modules here. Run it before `dune build`; a masc built without it says that it
has no Studio.

In the TUI, enter `/music open /path/to/song.gp5` or choose a project with
`/music`. In an operator Dashboard, select the Music Studio Add-on under
**Lanes → Add-ons**, choose **Music Studio 열기** and import the file.
Studio reads GP3–GP8 scores, including GPX, and single-performance PPQ MIDI. The TUI's `/music midi PATH` opens the native MIDI editor, including
its SMPTE and independent-pattern workflows.

Music Studio uses the current Dashboard theme for its controls, tracks, waveform
and piano roll. Changing the Dashboard appearance updates the open editor.
When opened from the MASC TUI, Studio inherits the active TUI palette, including
custom theme colors. A standalone terminal launch uses the terminal palette.

Select a guitar track to see the score or tablature. Set a loop over the bars
you want to arrange. In the terminal, `{` and `}` set the bounds, `l`
enables looping and Space starts playback. Add a bass or drum part, select a
beat and enter notes in the piano roll. `:bass Bass` and `:drums Drums` create
those parts in the TUI. The Dashboard supports pointer and keyboard entry,
and sounds through the browser's SoundFont output.

To practise in the Dashboard, **빠르기** plays the song at 50 to 100 percent of
its tempo and at its written pitch, **메트로놈** adds a click on every beat, and
**한 마디 세기** counts one bar before the song starts, at the tempo and meter of
the place it starts from and in time with its beats. The three can be changed
while it plays, which is heard about half a second later, and are not saved
with the project.

In the Dashboard, the bar above the piano roll sets the selected track's
instrument, volume and pan, for the tracks of an opened file as well as for
added parts. **원본** keeps the instrument the file names. Volume 100 and pan
**가운데** keep the levels it sets; other values raise, lower or shift them over
the whole song. The settings are saved with the project, play on both surfaces
and are written into the exported MIDI. Tracks that share a MIDI channel would
change together, so one with a setting of its own moves to a free channel.
Putting a Cubase project in again keeps the settings of each track whose name
is still there.

In the Key Editor, drag over an empty place to pick every note inside the frame,
Shift+click to add or drop one, or press ⌘A (Ctrl+A) for the whole track. Picked
notes change together, as one edit: drag one of them or use the arrows to move
them, drag the end of one to change their lengths, drag a velocity handle to
change them all by as much, or type a length or velocity for all. Its field is
empty while they differ. A click on a velocity handle sets that note alone. **Q**
(격자 맞춤) moves their starts to the grid. A note that would run into the next
one of its key ends there, and one whose place is taken by its key stays and is
counted.
⌘C, ⌘X and ⌘V copy, cut and paste, also out of a score that cannot be edited and
into another song. ⌘D (반복) puts the notes once more right after themselves. A
copy keeps its place in the beat: it is pasted at the entry cursor, or else at
the beat nearest the playhead. A click beside several picked notes lets go of
them. An edit that would make two notes of one key sound at once is refused
whole.

For step entry in the Dashboard Key Editor, choose a note value and **리듬**.
Focus the piano roll and press **Enter** to write a note and advance. **R**
rests for one step in an empty position. With a note selected, it silences
that note and continues at its end. To tie two touching notes of the same
pitch, select the first and press **T**. The inspector also has buttons for
these actions.

In the Studio TUI, **1** through **7** select whole through sixty-fourth
notes (**4** for eighths, **5** for sixteenths). **d** selects dotted,
**D** double-dotted and **j** triplet. Press the active modifier again for
a straight note. **i** writes a step and advances, **r** enters a rest and
**=** ties the note under the cursor to the next one. **a** applies the
chosen duration to an existing note. For example, press **4**, **j**, then
**i r i** to play the first and third notes of an eighth-note triplet.

A dotted eighth followed by a sixteenth fills one quarter-note beat, as
do three triplet eighths. Both editors use exact ticks at the project's MIDI
resolution. A rest leaves a gap in the MIDI notes. A tie keeps the first attack
and the last release, including across a bar line. Notes from a Guitar Pro
score remain available as backing while you enter the MIDI part.

Save the project to reopen the same edits on either surface. In the browser a
save keeps the undo history, and an open song follows the saves of other
editors, such as a Keeper or a second window: the page shows and plays them at
once, with your unsaved edits on top. A save that came just before yours is put
under your edits too; save once more to keep both.

Undo takes back what came in, and then your edits from before it. What you undid
stays undone when the next save comes in, unless that one changes the same notes
again: when you ask a Keeper for another line, it takes the place of the one that
you undid. Where an edit of yours does not go together with a save, the page
keeps your version and says so. Undo that edit to take the save in, and redo it
to have your version back. A new source file that was put in elsewhere waits
until you undo your edits, and clears the history.

In the terminal a stale save reports a conflict. On either surface you can save a
separate copy to keep your version. Studio keeps the original score bytes. MIDI
export contains the performed repeat order, tempo and time-signature events and
the added MIDI tracks. Use **MIDI** in the browser or `:midi PATH` in the terminal
to take the arrangement to a DAW.

### Edit a WAV recording

Open a WAV with `/music open PATH` or **파일 열기** in the Dashboard Music Studio. The waveform shows the full recording. Select the region to keep, adjust gain in dB and set its fade-in and fade-out lengths. The start frame is included and the end frame is excluded. **Play** auditions the current edit, including unsaved changes. Save to continue on the other surface, or export an edited WAV. The original recording stays available separately.

In the terminal, use `r` for the range, `g` for gain, `f` for fades, Space to audition and `w` to export. Studio supports uncompressed RIFF/WAVE with 8-, 16-, 24- or 32-bit integer PCM and 32- or 64-bit IEEE float. Edited files retain the sample rate and channels. A browser upload must fit the server's JSON request limit, including base64 overhead. For longer takes, open the file in the workspace TUI, then select the saved project in the Dashboard.

### Cubase files

Open a local `.cpr` to inspect its application version, project sections and
tracks. Tracks inside a folder appear under that folder. The browser reads the
selected file on the device. In the macOS TUI,
press **o** in the inspector to open that same file in the registered Cubase
application. CPR inspection is read-only. An unfamiliar arrangement layout
can produce a partial track list.

In the browser the project opens as an arrangement: a ruler in bars under the
project's time signatures, the tempo curve, markers, and every audio event,
audio part and MIDI part at its place. A MIDI part shows its notes over the
part's pitch range. An audio event is labelled as Cubase labels it: by its
clip's name, or by its own name with the clip's in brackets once the two
differ. Tracks and events take their colors from the project's event colors,
and a track without a color of its own is drawn grey, as Cubase draws it. Its fades are drawn as lines, and
its wave is drawn at the volume its event volume and fades give it. A muted
event is drawn grey. Overlapping events are drawn as Cubase stacks them, the
one that plays on top; a muted audio part is drawn under the events it
overlaps, as it covers none of them. Pointing at an event shows its bar position, clock time
and, for audio, its file, length, volume and fade lengths, or for a MIDI part
its note count and lowest and highest note, named as Cubase names them (middle
C is C3). Chord
events are not read yet; a project whose chord track holds chords says so under
the arrangement.
Choose **프로젝트 폴더에서 파형 읽기** and pick the project folder to draw the
waveforms. Each clip's file is found by name, preferring the folder Cubase
stored; the files are read in the browser and are not uploaded. Uncompressed
WAV, RF64/BW64 and AIFF/AIFC files are read. A file at another sample rate
than its clip is reported and not drawn.

Choose **라이브러리에 넣기** to keep the project in the workspace music library
as a Cubase project. Studio stores the CPR unchanged with MIDI of the notes its
MIDI parts play, which Studio plays and Keepers read as read-only tracks. Notes
of one pitch that overlap on a track go to a further layer of that track, and a
tempo ramp plays as a step every sixteenth note. Parts added in Studio or by a
Keeper are kept with the project. Putting the same CPR in again, after editing
it in Cubase, makes a new revision of the Cubase project of the same title and
keeps the added parts; **새 프로젝트로 넣기** starts another project instead.
**Cubase 편곡 보기** shows a library Cubase project as an arrangement. In the
TUI, `:import FILE.cpr` puts a project in the library and `:open FILE.cpr`
only shows it.

A library Cubase project draws its waveforms without a folder pick. The host
reads the audio files the project's clips name, one after another, and keeps
a summary of each: the lowest and highest sample and the RMS level of every
1024 frames. It looks in the folder Cubase stored and, for a project put in
from the TUI, in the `Audio` folder beside the CPR. It reads only regular WAV
and AIFF files there that are not themselves links, and does not copy the
audio. A file that iCloud Drive or another file provider has not downloaded
is shown as not downloaded and is not read, since reading it would download
it. A kept summary is used again until the file's size or modification time
changes, and stays when the file is gone. A folder picked in the arrangement
adds the summaries of the files it holds to the library, when each file has
the size the host knows for it. The kept summaries are coarser than a picked
folder's when zoomed in far.

To edit the notes from a Cubase project, use **File → Export → DAWproject**
in Cubase editions with that export, or export a Standard MIDI File. Open the
result in Studio. Supported MIDI clips open in the piano roll with their
track names, note timing and velocities. A timeline in seconds, as Cubase
writes it, is placed in beats by the project's tempo steps; a tempo ramp, a
clip whose notes use another time unit than its timeline, and tempo or meter
automation inside the lanes are refused. Overlapping notes of one pitch on a
track go to a further layer of it on a free channel, up to the fifteen
channels besides drums of one MIDI port. On General MIDI channel 10 a drum
note ends where the next one of its pitch starts, and two hits of one pitch
at one moment play once, as long as the longer and as loud as the louder.
The original DAWproject archive remains available for download.
Audio recordings and plug-ins remain in the original project. For a new song
choose **새 MIDI 곡** in the browser or enter `:new TITLE` in the terminal. A Guitar
Pro file is optional.

## Music library

`Ctrl-L` opens the full current status and source paths in the library, phrase
editor, arrangement editor and recording/take screen. Long errors and recovery
paths wrap to the terminal width and can be scrolled with arrows, Page Up/Down
and Home/End. Esc, q, Enter or Ctrl-L closes only the reading. `!` is the normal
browsing shortcut and `:status` is an argument-free alias. Command drafts and
instrument selection survive Ctrl-L; ordinary save/edit/play/record keys are
consumed while reading. Existing work continues without pause or finalization.
The body is fixed at open; reopen to observe a later status. This is not a
history of overwritten statuses or recovery output printed only after exit.
In an arrangement, the reading also captures the actual transport state,
position and output device, plus the recording phase and selected inputs.
Phrase and arrangement views identify the saved local sound: the VST name,
preset and captured version; the frozen SoundFont name, FluidSynth version,
bank style and control interval; or the built-in AlphaSynth choice. The full
status reader keeps these names readable when the normal line is clipped.
Arrangement sound information follows the selected MIDI region, or the library
asset when no region is selected; an open instrument picker describes its own
target asset. This describes the saved source sound. An explicitly selected
external MIDI route still determines the playback destination.
The preparing notice ends when the native player acknowledges playback;
stopping explicitly reports the stopped state.

`masc-alphatex --music` opens a plain terminal library for new phrases,
arrangements and audio/MIDI recordings. It also lists JSON projects under
`--project-root` and take directories under `--session-root`. Choose with arrows
and Enter; `q` returns from an editor to the library, then back to its caller.
Returning refreshes the library so a newly saved phrase can be continued.
Press `/` to search entry names and paths without changing their stored identity.
Search matches Unicode-normalized names without case sensitivity. Arrows select;
Enter opens the selected result, Esc restores the previous query and selection,
and Ctrl-U clears the query. A query stays in place when returning from an editor
or refreshing. In normal browsing, Esc clears an active query before leaving the
library. An empty result never opens a different project or creates a phrase.
Use `r` to refresh, `:open PATH` for a saved project, `:midi PATH` to import MIDI,
or `:session PATH` for an existing recorded take. Paths may contain spaces.
Missing library directories are empty; other source failures stay visible
alongside available entries. Closing waits for the active editor's cleanup.

Selecting a saved item reads its details in a separate worker. Phrase details
show the saved title, tempo, meter, duration and tracks; imported MIDI retains
independent pattern durations. Arrangement details describe the document and
its sources, without asserting that external assets can play. Take details
validate the capture files and retain a failed recording's reason. A damaged
item stays selectable with its read failure visible. Moving away cancels the
old inspection and waits for its worker to exit before reading the new item;
opening an editor and closing the library also join that cleanup.

The MASC entry is Dashboard **s** or chat `/music`. It supplies
`<base-path>/.masc/music/projects` and `<base-path>/.masc/music/sessions` as the
workspace library roots. The companion must be updated together with that entry.
This library and its editors do not need Kitty graphics or a score block.
Graphical notation still uses `/score` or the ordinary score-viewer entry.

# Phrase sequencer

After `:select-notes START END [LOW HIGH]` or `:select-all`, use
`:quantize-notes 0.25` to snap only the selected attacks to the nearest grid
(halfway points round forward). Lengths and dynamics stay unchanged. The grid
uses quarter-note beats for phrases/PPQ MIDI or frames for SMPTE MIDI and must
resolve to whole source ticks. The edit is one undoable transaction; invalid
new same-key overlaps and source routing changes refuse the entire edit.
Phrase notes must remain inside the phrase length. Imported MIDI may extend its
edited performance to retain a moved note's end, as with other source note edits.
An original MIDI overlap may remain; quantization cannot introduce a new one.
The selection anchor follows the grid so later copy/paste retains its timing.
The existing `:quantize` command still addresses the selected track/channel.
Use `:velocity-notes 80` to give the selected attacks one velocity, or
`:velocity-add-notes -10` to soften them while retaining their relative dynamics.
Each command is one undoable edit. Every resulting attack must remain in
MIDI1 range 1–127; an invalid value refuses the entire selection without clipping.
Note lengths, release velocities/forms, routing and unselected events stay intact.

Use `:duration-notes 1/3` to give selected notes one exact length, or
`:duration-add-notes -1/4` to shorten each by the same amount while preserving
their length differences. Units are quarter-note beats for phrases/PPQ MIDI and
frames for SMPTE MIDI. Onsets, attack dynamics, selection anchor, clipboard and
unselected notes remain unchanged. Each command is one undoable edit, retained
by save/reopen, MIDI export and arrangement handoff.

Use `:stretch-notes 2` to make a selected passage twice as long, including
the distances between its attacks. `:stretch-notes 1/2` compresses it.
The default fixed position is the selection origin: the range start for
`:select-notes`, or the earliest selected attack for `:select-all`.
An explicit position changes that fixed point, for example
`:stretch-notes 3/2 0` expands the selected passage about the document start.
The ratio is dimensionless; the optional position uses beats in phrase/PPQ
documents and frames in SMPTE sources. Ratios accept exact decimals or integer
fractions and must be positive. Every resulting distance and length must fit
whole native ticks. The selection origin follows the same transformation and
must stay at or after zero. Unselected notes, pitch, dynamics, source release
form and routing stay unchanged. The clipboard keeps its original content.
The entire edit is one undo step; range, routing and new overlap errors reject
it without rounding or partly changing the selection. Source point notes stay
points. Save/reopen, MIDI export, harmony analysis and arrangement handoff use
the edited attacks and releases.

Phrase lengths must stay positive and within the phrase. Imported MIDI permits
zero-length point notes and can extend its performance to keep edited releases.
Native release velocity/form and on/off IDs stay intact. Negative or fractional
ticks, unsafe end positions, source-port changes and newly overlapping keys
refuse the entire edit. Original overlaps remain supported. Unclosed raw attacks
also participate in conflict checks without an inferred end; at a shared tick,
actual source event order compares every attack against moved releases, including
paired attacks whose existing diagnostics mask a new collision.
Both source quantizers use these actual event-order checks, preserving existing
endpoint overlaps. Sequential on/off point notes may share a tick without
overlapping. Phrase documents keep their interval-based overlap policy. Pedal-derived sounding
durations are not inferred by these key-length commands.

From `/score`, press **p** to open the piano-roll editor. It also opens directly
with `masc-alphatex --sequence`; reopen a saved document with `--project song.json`.
The score's **p** and **a** keys carry the current score and selected track (or
all tracks) into MIDI editing and an arrangement respectively. The conversion
is the one `--export-midi` writes, with its tempo map, channels and bends,
alongside the original alphaTex and track selection. These are editable MIDI
experiments: edits do not rewrite the original notation. Conversion errors
remain errors instead of opening an empty project. MIDI source audition needs an
explicit MIDI output or a verified VST instrument.
Projects save under `./music-projects` by default (`--project-root` changes this).
An existing recording remains a separate take; the editor's **r** opens the capture
screen and returns to the same phrase. It does not yet overdub into the project.
For simultaneous takes recorded/imported in an arrangement, `:capture-midi`
derives an editable MIDI1 variant without replacing the WAV or raw UMP. Use
`:edit-midi` for note, chord and voicing experiments, then place the returned
variant independently. Inputs/groups retain separate MIDI ports. See the
[capture conversion workflow and expression boundaries](ARRANGEMENT.md#terminal-workflow).
Use `:capture-midi-region` on a captured MIDI region to derive only that source
span, restoring supported entry notes/pedals and clipping its ending explicitly.
For native MIDI2 experiments, `:edit-ump [ASSET]` keeps original packets and
integer clocks while editing absolute Pitch7.9, full attack velocity, recorded
32-bit per-note expression and exact-onset voicings. It also edits exact host-tick
event times and explicit attack/release lengths without inferring repeated-note
pairing. Decimal source seconds and fractional quarter-note beats at the opening
arrangement tempo are accepted alongside exact host ticks; the source zero stays
fixed across edits. The original recording stays intact; the returned overlay
variant supports native audition, portable save/reopen and raw export. See
[native UMP editing](UMP-SOURCE.md) for commands and remaining expression limits.

Move the cursor with arrows; Enter inserts or removes a note. Shift+arrows moves
the selected note. `[`/`]` changes its length, `+`/`-` changes velocity, and `g`
cycles the musical grid. Tab changes track, `n` adds one, `m` mutes it and `o`
solos it. `u`/`y` undo/redo. On macOS, the first audio Space opens the existing
instrument/preset picker. Choose a verified VST instrument or the explicit
SoundFont entry; **i** stops playback and reopens the picker. In the preset view,
**e** names a new sound before opening the native editor, and **p** selects a preset file. The selected VST
preset owns the sound; MIDI program/bank messages do not replace it. Instrument,
sample-library or license failures remain visible without a SoundFont fallback.
Phrase and original MIDI documents save their selected sound. Choosing a VST
captures its actual default or loaded preset bytes and instrument identifier/version
without opening its editor. Save/reopen, undo/redo, Save As and phrase-to-backing
snapshots retain that state. Playback loads a private copy of those bytes; changing
or moving the original preset file does not change the saved sound. A different
installed instrument/version is refused. Plug-in binaries, sample libraries and
licenses still need to be installed separately. Project files containing user
presets are local musical documents; consider the preset license before sharing.
Backing MIDI assets retain this sound for reopening in the phrase editor. In an
arrangement, select `:output AUDIO_UID` to play stored VST sounds alongside WAV
backing, or `:mixed-output AUDIO_UID` when other sources use external MIDI.
Explicit `:midi-port ASSET PORT MIDI_UID` bindings override the stored sound for
that asset; `:midi-output MIDI_UID` sends all MIDI assets externally. Each source
and selected SMF2 pattern renders separately with its frozen preset. Original
tempo/SMPTE timing, source trims and repeat periods remain authoritative, including
loop practice and count-in. Stop or exit cancels rendering and waits for the
native process before removing its private files. With an audio route, independent
ports in a MIDI source render through separate instances of its captured VST sound.

Backing MIDI assets retain this sound. In the arrangement editor, **i** chooses
the selected MIDI region/asset's VST instrument and preset. **Space** renders
audible MIDI regions through those captured sounds and plays them alongside WAV
backing through the selected audio output. Selection is undoable and persists
with the project; original MIDI bytes and source clocks remain unchanged.
While preparing arrangement VST playback, the status distinguishes MIDI
projection, completed instance renders out of the verified region/port total,
and mixing. Stopping playback or editing the project retires that preparation's
progress; a late worker message cannot replace the current project's status.
Subsequent Space starts, pauses or resumes the preview; `:stop` ends playback. `l` toggles
repetition of the loop region inside one native AVAudioEngine/PlayerNode. `:seek 4` moves to
quarter-note beat 4. Select an audio output with `--output UID` or `:output UID`;
`--devices` lists CoreAudio device identities. An explicit output is pinned and
read back, and unavailable outputs fail without substituting another device.
The decoded WAV must fit the native PCM buffer resources. See the
[transport protocol](native/TRANSPORT.md) for lifecycle and resource limits.
VST playback retains its performed MIDI, WAV and render hashes under `--state-dir`
(the same default as the score picker), and publishes the latest local state for
the Lane observer. Player acknowledgement is not proof of audible output or a
Lane action receipt. Loop rendering omits the release tail so repetition does
not insert an extra tail interval. Nonloop playback includes the instrument tail;
the musical playhead stays at the phrase end during that tail. `:wave PATH`
exports the currently selected audio instrument.
For VST phrase/source exports, the Lane snapshot records `exported` after the
destination copy succeeds, with the exported WAV and retained MIDI hashes.
Rendering or destination-copy failure records `export_failed` and the requested
path, clearing earlier render evidence. These are file export observations, not
player or device acknowledgements.

Imported single-port MIDI can use the same VST route, including the chosen SMF2
pattern and SMPTE timing. The original source document is retained; a synchronous
PPQ performance copy is rendered. In arrangements, independent region/port
instances preserve separate expression and pedal state. The phrase/source
audition still requires a single port; multi-port sources can use the arrangement
VST route or their explicit MIDI output bindings.
Phrase/source audition clip looping still requires expression-state reconstruction. These
remaining routes are part of the broader music/TUI work.
For external MIDI, use `--midi-output=ID` or `:midi-output ID`; `--devices` lists
CoreMIDI destinations separately from recording sources. Use the equals form
for signed IDs, for example `--midi-output=-1234`. Space, pause/resume,
seek and looping then send the project's notes, programs, level and pan directly
to that pinned destination without synthesizing a WAV. Missing or removed ports
fail without switching devices. Pausing and closing release this transport's
held keys; resuming recreates notes still sounding at the target position.
Resumed envelopes retrigger. `:audio` returns to the previous audio output,
and `:output UID` selects an audio route. Changing routes waits for the previous
player to release its keys. See the [MIDI protocol](native/MIDI-TRANSPORT.md).
This is MIDI 1.0 project playback; MIDI import, arbitrary expression and external
clock synchronization remain separate work. `s` saves,
and q/Esc saves edits before returning. If the original file
changed externally, closing retains edits in a private recovery document and prints
its path rather than replacing the changed file.

Press `:` for commands and `?` for help. Beat numbers start at zero and use quarter
notes. For example:

```
progression 0 4 rootless Dm7 G7 Cmaj7
track-add Electric bass
program 33
level 80
note D2 0 4 110
note G2 4 4 105
note C2 8 4 100
loop 0 12
export /path/phrase.mid
save-as /path/experiment.json
```

`chord Cmaj7 0 4 drop2 4 0` inserts a four-beat voicing; modes are close, drop2
and rootless, followed by octave and inversion. Tonal supplies chord candidates,
intervals and the rootless dictionary. Candidates at the cursor include bass and
inversions but do not assert a unique harmonic interpretation. `transpose -12`,
`quantize 0.25` and `duplicate 8` operate on the selected track transactionally.

`:quantize GRID` changes the complete current track, including all its imported
MIDI channels. `:quantize-notes GRID` changes only the selected note IDs. Both
use exact half-up snapping and refuse newly overlapping keys across source
tracks sharing the same port/channel/pitch. Original source overlaps remain
supported; different ports/channels and independent SMF2 patterns stay separate.
Lengths, attack/release dynamics, other tracks and expression events are retained.

For a whole-progression voice-leading comparison, use
`:progression-led 0 4 drop2 C3 C5 Dm7 G7 Cmaj7` on a melodic phrase or imported MIDI track.
After start, duration and mode, give the inclusive lowest/highest MIDI keys
(note names or numbers), then the chord symbols. Close candidates contain one
instance of each chord pitch class within an octave; drop2 lowers the
second-highest voice of each close inversion by an octave. Compound extensions
are pitch classes here. Rootless candidates come from Tonal's left-hand
dictionary. Explicit slash basses remain the lowest pitch class; rootless slash
chords are refused. These candidate rules do not change `:chord`, `:revoice`
or the existing `:progression` command.

The complete path minimizes the sum of absolute semitone moves between sorted
low-to-high voices at adjacent chords, with a constant voice count. This is a
declared movement metric, not a stylistic or harmonic verdict. Ties follow
stable candidate order. A register that cannot fit a chord, incompatible voice
counts, drum tracks and overlapping same-key notes fail without editing the
draft. The generated notes retain the requested timing and current velocity;
one undo removes the progression, and redo restores it. Save, MIDI/WAV export,
the harmony timeline and editable arrangement handoff use those ordinary notes.
For imported MIDI, choose a pattern when needed and `:channel N` if the current
track contains multiple channels. The start and duration use native quarter-note
beats (PPQ) or frames (SMPTE), including exact fractions such as `1/7` in PPQ1001.
Each generated note uses the source track's existing port at its own onset;
an insertion crossing a port change or changing note-off pairing is refused.
New notes cannot overlap an existing same-port/channel/key in any source track,
including original point notes. Original event order remains authoritative, so
a same-tick release/point ordering that changes pairing is also refused.
Drum channels, zero durations and unrepresentable timing fail transactionally.
One undo removes the entire inserted progression, retaining the existing source
notes, expression, tempo map, SysEx, opaque chunks and immutable original bytes.
Save/reopen, MIDI export, harmony analysis and arrangement handoff consume the
same edited source; the command does not replace or revoice existing notes.

Musical command positions and lengths accept decimals or integer fractions:
`:note C4 8.3 1/3 91` starts at tick 7968 and lasts 320 ticks in a phrase.
`:select-notes 8.3 9` and `:move-notes -1/3 0` use the same exact units.
Arrangement beat positions and grids, imported-source positions, and MIDI step
lengths/rests share this parser. Source PPQ uses its own ticks per quarter;
SMPTE uses its own ticks per frame. For example, `1/7` fits PPQ1001 exactly,
while `1/3` does not. Values that need fractional ticks, exceed safe integer
ticks, or contain hexadecimal/exponent notation are refused rather than rounded.
Negative values are accepted only by signed operations such as `:move-notes`.

Add a rhythm part with `:drum-track Drums`. It creates and selects the single
General MIDI percussion track on channel 10; ordinary `:track-add` continues to
allocate the other 15 melodic channels. Drum rows show MIDI key numbers. For
example, `:note 36 0 0.25 110`, `:note 38 1 0.25 100` and
`:note 42 0.5 0.25 70` place kick, snare and closed hi-hat hits using the
[GM percussion map](https://midi.org/general-midi). Numeric MIDI keys and note
names work in `:note` and `:cursor`; GM drum sounds depend on the selected synth
and kit. The built-in SoundFont and a GM-capable bound FluidSynth font use this
channel; a selected VST must provide its own compatible drum mapping.

Timing, velocity, level/pan, mute/solo, selection, undo/redo, save/reopen, MIDI/WAV
export and arrangement handoff retain the drum track. Pitched harmony of an
authored phrase excludes its drum hits; selected-track harmony and
chord/progression/revoice commands require a melodic track. Imported original
MIDI keeps its explicit channel interpretation, including when analyzing channel
10. This does not infer GM mode from arbitrary MIDI bytes.

For part of a phrase, `:select-notes START END [LOW HIGH]` selects complete notes
whose onsets lie in `[START, END)` and whose keys lie in the inclusive pitch range
(for example, `:select-notes 0 4 C3 B4`). It keeps their full lengths, including
tails beyond END. `:select-all` selects the current track/channel, including
zero-duration source notes. The piano roll marks selected notes and reports their
count. Cursor movement retains the selection; changing track, source channel,
pattern, entering an event view, or undo/redo clears it. Esc or `:clear-selection`
clears it before further single-note insertion.

`:copy-notes` snapshots the selection into this editor session's note clipboard.
`:cut-notes` copies and removes it in one document revision; `:delete-notes`
removes it. `:paste-notes [AT [SEMITONES]]` pastes at the cursor or explicit
position, optionally transposed, and selects the new notes. A range selection's
START anchors the copy, retaining leading silence; select-all anchors its first
onset. Pasting across tracks uses the target phrase track's instrument/channel.
`:move-notes OFFSET SEMITONES` moves all selected notes together. Every document
operation is one undo step; overlap, register, timing or route errors leave the
document and clipboard unchanged. The clipboard survives track/pattern changes
and undo/redo but is not saved in the musical document or shared with other editor
sessions or the operating system.

Ctrl+A selects all; Alt+C/X/V copies/cuts/pastes when the terminal forwards Alt as
Meta (the commands always work). Ctrl+C retains its exit action. Shift+arrows
move the selected group using original integer ticks; x/Delete removes the group.
Enter requires clearing a selection before toggling one cursor note. Length and
velocity keys still edit the single cursor note; `:transpose`, `:quantize` and
`:duplicate` still apply to the complete track.

Imported MIDI uses its original PPQ/SMPTE units for selection and paste positions.
Copies retain onset offsets, durations (including points), attack/release dynamics
and NoteOff versus zero-velocity NoteOn release form. Without an explicit target
`:channel`, source copies keep their channels; a selected channel remaps the
copied notes together. Source-port changes at either pasted endpoint are refused.
These commands select and copy **notes**: controller, pressure, program, tempo,
SysEx and other original events remain in place, including keyed poly-pressure.
Use the expression/tempo editor for those events. Copying notes does not claim to
reproduce pedal-extended sound or an instrument's state at a new position.

The note-versus-region distinction also appears in the
[Ardour note selection manual](https://manual.ardour.org/editing-and-arranging/edit-midi/note-selection/).
`tempo 120`, `length 32` and `meter 3 4` set project timing. MIDI/WAV export refuses
existing files. `level 100` and `pan 64` set the selected track's MIDI volume and
pan (0–127; pan 64 is center). Dense mixes can clip; lower track levels when the
preview/export reports clipped samples.

To compare voicings of existing notes, put the cursor inside the chord and use
`:revoice Cmaj7 drop2 4 0`: symbol, close/drop2/rootless, optional octave and
inversion. It changes the selected track's sounding voices from low to high,
retaining each note's identity, onset, duration and velocity. `u`/`y` compares
the before/after versions. Other tracks and notes outside the cursor stay intact.
The target must have the same number of voices; use `:chord` to compose a
different voice count. Overlaps and unsupported voicings leave the draft intact.

For an existing rhythmic progression, use
`:revoice-led 0 10 rootless C3 C5 G7 Em7 Cmaj7 G7#11`.
Arguments are start, end, close/drop2/rootless, inclusive lowest/highest keys,
and one explicit chord symbol per exact note-onset group in that half-open range.
The current track is changed in one undo revision: each group's low-to-high
note identities retain their original onset, individual length and velocity.
Gaps and the final group's releases are preserved, including releases after
the range end. Notes starting before the range or at its end stay unchanged.
The complete path uses the same candidate rules and global adjacent-voice
semitone movement metric as `:progression-led`, constrained to the existing
constant voice count. `u`/`y` compares the original and changed performance.

Attacks must share an exact tick to form a group; arpeggiated attacks are
separate groups. Selected groups whose held keys cross the next selected onset
are refused for an explicit per-cursor decision. Missing/extra symbols,
incompatible voice counts or an unsafe resulting note overlap leave the whole
draft and history unchanged. This is explicit revoicing, without automatic
chord recognition or pedal-duration inference.

The command also edits imported MIDI using its native beats (PPQ) or frames
(SMPTE), chosen pattern and current track. Use `:channel N` or a selected source
note to resolve channels; a source-note selection also anchors its port. A stale
anchor, ambiguous ports, drum channel, unclosed notes or unmatched/overlapping
keys in that scope are refused. Paired releases on another source track are
refused to keep other tracks unchanged. Original data, non-note expression bytes, note-off
forms and release velocities remain retained. Keyed poly-pressure keeps its
original key, as with the single-cursor command.

The single-cursor `:revoice` command also edits imported MIDI in its source clock. Choose `:channel N`
when several channels sound, or `:select event-ID` to anchor a source port and
channel. Note-on/off pairs and release velocities survive export; tempo,
controllers and other expression messages retain their original bytes. In
particular, polyphonic pressure keeps its original key rather than being
reassigned to the new pitches. Chord candidates remain analysis of sounding
keys, not sustain-pedal voice durations or a unique harmonic interpretation.

`:harmony` or `:harmony mix` opens a worker-produced timeline of key-set changes,
including rests. Phrase mix analysis follows mute/solo; imported MIDI uses the
chosen pattern's tracks. `:harmony track` inspects the current track, including
a muted phrase track, and honors an imported MIDI channel selection. Different
source ports in that scope contribute their keys together. Positions retain
phrase beats or the original MIDI PPQ/SMPTE axis. Zero-duration source notes
appear as point events rather than being stretched into sounding intervals.

Up/Down selects an interval. Enter returns to the piano roll at its original
tick and lowest key, keeping the current track so `:revoice` can compare a
voicing there. Esc/q closes the analysis. Ordinary note-editing keys are owned
by this read-only list; commands remain available. Document, pattern, track or
channel changes cancel its result, and a late worker cannot reopen it. The
analysis uses exact key durations and Tonal candidates; it does not infer pedal
extension or resolve an ambiguous chord to one answer. No attack-window
threshold is used to group nearby notes. `:harmony-export PATH` writes all rows,
notes, candidates, scope and clock units as JSON, refusing an existing file.


## MIDI source experiments

Native `.midi2` Clip files use a separate original-clock UMP editor through the
same `--midi-file` entrypoint. See [MIDI2 Clip experiments](MIDI-CLIP.md) for
editing, grouped timing, save/reopen, export and native MIDI2 output audition.
Clip playback requires a native MIDI2 receiver; the SMF audition below applies
to SMF sources.

Open an existing SMF or RIFF RMID without changing it:

```sh
masc-alphatex --midi-file performance.mid
masc-alphatex --midi-file patterns.mid --midi-pattern 2
```

The source editor retains original file bytes and source-event edits. Note pitch,
velocity, timing, transpose/quantize/duplicate, chords/progressions and undo/redo
operate on original-resolution ticks. `s` and closing save a new JSON document;
`--project experiment.json` reopens it. `:export edited.mid` writes a MIDI file
retaining expression, program/tempo maps, metadata, SysEx and opaque chunks. An
unedited export is byte-for-byte original. A moved note keeps its source port and
note-off identity; edits that would change them are refused.

PPQ files use quarter-note beats; SMPTE files use frames. The grid uses whole source
ticks, and a requested position that cannot resolve to those ticks is rejected.
Format-2 files with several independent patterns require `:pattern N` or an explicit
`--midi-pattern N`. `:channel 1–16` chooses an insertion/selection channel in a
multi-channel track; `:select event-ID` chooses a specific paired note. Chord labels
use note-key intervals and do not infer sustain-pedal voice durations. Shared-key
ambiguity and unmatched input events remain in the original source.

Source audition can render a selected single-port performance through a VST or
send the complete ordered MIDI wire stream to explicit outputs as described below.
Choose a VST with `i`; `:wave PATH` exports its rendered performance. Source
SoundFont synthesis is available through the explicitly bound FluidSynth route below; the built-in AlphaSynth selection is unchanged.
See [MIDI source semantics](MIDI-SOURCE.md) for retained data,
source-event identities and timing behavior.

### Imported performance audition

Use `--midi-file song.mid --midi-output=ID` (or `:midi-output ID` in the
source editor), then Space to play the selected pattern from its beginning.
Space pauses/resumes; `:stop` releases its held keys and enabled hold pedals.
`--devices` lists exact MIDI output IDs. An imported source with several
MIDI ports requires `:midi-port PORT ID` for each used port; distinct source ports
must bind distinct destinations. Bindings are session selections, not musical
edits saved into the original performance.

Source audition sends ordered MIDI 1.0 channel expression and F0/F7 wire data
using the source tempo map or SMPTE clock. Playback starts at the beginning;
`:loop START END` narrows it to a session-local source range that repeats and `l`
toggles that repetition. The selection never changes the source document or its
MIDI/WAV export. Pause/resume and seek restore supported channel state; unknown
initial values and opaque device effects report errors as described in
[Source state](SOURCE-STATE.md). The VST route pauses and seeks within its
rendered audio and loops the same window; its `:wave` export uses the selected
source pattern.
Editable phrase projects retain their loop and SoundFont routes. Stop
closes an in-flight SysEx stream, releases each owned held key and disables hold
controllers 64/66/69 that this source enabled. It never broadcasts all-notes-off.
Use destinations/channels owned for this audition: pedal state is shared by a
MIDI channel, and opaque vendor SysEx can have device-specific side effects that
cannot be reversed generically. Playback does not synthesize MIDI clock.

Open the [arrangement editor](ARRANGEMENT.md) with the score view's `a` key or
`masc-alphatex --arrange`. Import WAV/MIDI sources, then place, trim, repeat,
duplicate and remove regions without changing originals. `--project song.json`
reopens an arrangement; save-as carries its WAV files, including sources retained
by undo/redo. WAV lanes stream overlapping regions; MIDI lanes retain expressive
source playback with trims, finite repeats, pause/resume, beat seek and explicit
asset/port outputs. Mixed WAV/MIDI regions use the [shared native clock](ARRANGEMENT-CLOCK.md).
[Captured takes](CAPTURED-SOURCES.md) attach their original WAV, raw UMP and clock
files with `:import-take DIRECTORY`; Enter opens their waveform/MIDI viewer.
Captured takes can be placed, trimmed in seconds, repeated and saved as paired
regions. `:play-audio` explicitly auditions the WAV portions on the captured
clock, including delayed starts, silent tails and compressed repeats; it sends
no MIDI. Ordinary Space playback uses [paired MIDI2/WAV regions](CAPTURE-UMP-REGIONS.md)
with selected audio/MIDI outputs and per-input `:midi-source` overrides.
Completed phrase practice takes use `:import-practice DIRECTORY`. Enter places
their original MIDI-only source; `:trim OFFSET EXTENT` uses decimal host-tick
strings, and move/repeat/undo/redo work as for other regions.
For a boundary between host ticks, `:trim-fraction OFFSET EXTENT DIVISOR`
retains its rational cut for both raw external MIDI and VST playback.
`:practice-region ASSET BEAT OFFSET EXTENT DIVISOR [REPEAT]` places one directly;
normal `:trim` restores whole-tick units.
`:practice-passes [ASSET]` reports original recorded passes from the retained
output clock. `:practice-pass NUMBER [ASSET]` places one at the cursor or replaces
the selected region of that source, retaining its position/repeats and undo.
Partial first/final passes are identified; absolute sample boundaries prevent
rounded cycle lengths from accumulating. This is nominal alignment, without
physical latency/drift compensation or a change to original MIDI timestamps.
`:practice-midi [ASSET]` derives the whole recorded performance as a new expressive
MIDI1 / 960 PPQ variant for `:edit-midi`, chord analysis and revoicing. It retains
the captured VST sound, uses nearest source ticks at the captured SMF tempo,
and leaves original UMP takes/pass cuts untouched. This explicitly uses the
monitor's channel/value projection rather than lossless MIDI2 editing.
`:practice-midi-region` derives just the selected original practice region as a
separate editable asset starting at zero. Exact fractional host cuts are applied
before PPQ rounding. The native `music-arrangement` companion restores notes and
sustain/sostenuto state at entry using the same reconstruction as raw playback;
unsupported reconstruction or MIDI1 projection fails without changing the project.
Key durations remain key durations: a pedal-held released note can appear as a
zero-length key with its pedal events, rather than an extended acoustic duration.
Repeats are not expanded. Original clips, cuts, repeats and source files remain
intact. `:edit-midi` opens the selected derived asset; Enter places it separately
at the admitted cursor. Reinstall the AlphaTex companion when updating this command.
`:practice-backing [ASSET]` recovers their frozen phrase as a new editable MIDI
asset with the originally played track muted. Enter places the full phrase and
`:edit-midi` opens it for chord/voicing experiments. Its original loop stays in
the phrase; automatic pass alignment and recorded monitor PCM are separate.
Select
`:output AUDIO_UID` for playback through the captured VST identity/version and
frozen preset; `scripts/install-alphatex.sh` installs the VST host with the viewer. To send the original raw MIDI externally,
select `:mixed-output AUDIO_UID` and
`:midi-source ASSET ORIGINAL_SOURCE_UID MIDI_UID`. Private receipt/context/arm/events files travel with
save-as, including undo/redo-retained sources. Packet words, receive order,
UInt64 timestamps and exact signed nominal frames remain unchanged. Playback
uses an origin that includes pre-anchor packets. Failed, incomplete, corrupt or
empty takes are rejected. VST playback derives a private PCM realization using
the same MIDI1 note/expression projection as practice monitoring, at exact
ceiling sample positions on the source's retained rate. Original UMP and clocks
remain unchanged. Unsupported or ambiguous messages fail explicitly; they are
never silently replaced by SMF or another sound. Automatic phrase backing/pass
alignment remains subsequent work.
[Hybrid arrangements](HYBRID-ARRANGEMENT.md) combine SMF, captured MIDI2 and WAV
under one clock. [Record audio and MIDI against backing](ARRANGEMENT-RECORDING.md)
with `:input UID`, `:record`, and `:record-stop`. Use `:monitor AUDIO_OUTPUT_UID`
for selected audio input monitoring, including monitored recording.
See [captured audio timing](CAPTURE-AUDIO-CLOCK.md).

Saved captures also have [paired original WAV/UMP playback](CAPTURE-PLAYBACK.md).
Select MIDI and audio outputs in the take viewer; original MIDI 2.0 words and
capture timing survive full-source audition. Native playback also pauses/resumes
with `p` and seeks audio and supported UMP state together with `:seek SECONDS`.
Captured regions also use the ordinary arrangement transport and recorded takes
can be attached while the backing epoch remains continuous.


In the arrangement editor, `:inputs` lists MIDI inputs and outputs as well as
audio interfaces. `:midi-monitor SOURCE_UID DEST_UID [GROUP CHANNEL ...]` enables
live MIDI input to the selected native MIDI 2.0 instrument. Groups and channels
in this command run from **1 to 16**; `:midi-monitor 1234 5678 1 2` forwards
channel voice messages in group 1/channel 2. Omit pairs to forward all complete
delivered messages. Channel scopes filter system/SysEx; recording independently
retains the whole original delivered UMP source. Input delivery requests protocol
2 and CoreMIDI may convert a source; no MIDI1 destination conversion is selected.

Repeat the command for additional source/destination routes. Repeating one pair
replaces its scope. `:midi-monitor remove SOURCE_UID DEST_UID` removes a pair;
`:midi-monitor off` closes every live route. Monitoring can run with stopped or
playing backing and simultaneous WAV/MIDI recording. Changing a live route does
not finalize the recorder. Backing and live routes must own disjoint physical
destination/group/channel state, including replayed source prefixes. Native
preflight uses the actual playback parsers, not track names; conflicting routes
fail before a new backing/live combination is admitted. Backing restart,
source-view suspension and exit wait for owned live process closure and scoped
cleanup. Adding, changing or removing a route keeps the other live routes
connected. An added or changed route that shares channels with the backing or
another live route, or that fails to open, is refused by itself and the status
line says why; a pair whose new scope is refused keeps the scope it had.
See [native MIDI transport](native/MIDI-TRANSPORT.md) for protocol details.

### Audio loopback calibration candidates

In the arrangement view, stop playback and select an input with `:input AUDIO_UID`.
Connect the chosen output channel back to the chosen input channel, then run
`:calibrate OUTPUT_UID INPUT_CHANNEL OUTPUT_CHANNEL MAX_LAG_MS`, for example
`:calibrate BlackHole2ch_UID 1 1 250`. Channels start at 1; the positive final value
is the symmetric search span in milliseconds. The experiment sends two quiet
windowed chirps on that output channel, records the selected audio input without
software input monitoring or MIDI subscription, then compares the recorded
samples with the actual native playback host-clock anchor. Existing live routes
and input monitoring drain before measurement and resume afterward. Esc/q cancels
and returns after child/file cleanup. Other queued edits wait for measurement.

The unique `calibrations/` directory beside the arrangement contains the exact
reference WAV/plan, capture WAV/block timestamps, playback epoch and
`measurement.json`. It reports each pulse's signed residual, correlation/polarity,
input/output UIDs/sample rates, sample resolution and pulse disagreement. These
are **unapplied candidates**: unrelated input/noise may yield a weak or ambiguous
correlation. Inspect both matches and the saved audio; no threshold silently
accepts a candidate or changes recording placement. Silence, changed identities,
invalid clocks or cancellation cannot publish a successful result. Original audio
and host clocks are preserved; `:import-take .../calibrations/ID/capture` can open
the captured waveform through the existing take flow.

Residual means captured sample time minus scheduled playback sample time, so it
can be negative after the system's own presentation compensation. Device-reported
latency remains separate from this measurement. Virtual loopback validates the
measurement path; it does not prove physical/acoustic roundtrip, sub-sample
accuracy, MIDI latency or calibrated compensation. Explicit compensation and
clock-based practice/count-in remain subsequent work.

### Separate captured audio and MIDI placement

Select a paired captured region and run `:split-take`. One undoable edit keeps the
audio in its lane and adds a MIDI lane/region using the same original immutable
WAV, manifest and UMP source. Select either separated region and run
`:capture-offset SIGNED_MS`: positive values advance that component; negative
values delay it. For example `:capture-offset 15.25` advances only the selected
component by 15.25 ms. This is an explicit **manual** correction, not an adopted
calibration result. Repeat the command to replace the offset, or use `0` to clear
its timing effect. Undo/redo, duplicate, trim and portable save/load retain it.

The other component and original raw source remain unchanged. Playback clips at
project zero: complete negative copies are skipped arithmetically, the first
partial copy is cut inward on original host ticks, and remaining repetitions stay
compressed. Source material is retained in the asset. A delay can extend the
arrangement end; moving an entire component before zero can leave nothing to
play. Separated audio needs no MIDI route; separated MIDI opens no WAV voice.
The native plan explicitly marks separated components while original paired
clock/source checks remain strict. Source viewing still shows the original take.

Measured candidate adoption with compatible device/channel/sample-rate evidence,
recording-wide correction settings and native-clock practice/count-in remain
subsequent work. An audio loopback measurement must not silently shift paired
MIDI or be reused across unmeasured channels/devices.

### Captured input and output channels

For a separated audio component, `:capture-channel INPUT OUTPUT` sends just that
1-based original WAV input channel to the selected output channel. For example,
`:capture-channel 2 1` sends input 2 to output 1 and silences every other output
channel for that region. `:capture-channel all` restores original multi-channel
playback. The chosen physical output must have the requested channel; an invalid
route is refused before playback. MIDI remains a separate original component.

Duplicate an audio region to route additional source channels, then give each
region its own position/manual offset, lane, mute or solo setting. Routes survive
save/load and undo/redo without changing WAV samples, raw UMP or original clocks.
The complete source remains available when opening the take. Source and output
buffers retain their own channel counts, so mono input can target a stereo
output without duplicating the signal onto the other channel. This routing is
the per-channel prerequisite for measured calibration adoption; measurement
inspection/adoption and recording-wide calibration policy remain subsequent work.

### Inspect and adopt an audio calibration

Select a separated audio component, choose its `:capture-channel INPUT OUTPUT`
route, and select the measured playback output with `:mixed-output OUTPUT_UID`.
Use `:calibration-open /path/to/calibrations/EXPERIMENT` to inspect a saved
`:calibrate` experiment. The IO worker snapshots its seven evidence files,
regenerates the known reference and recomputes both matches from recorded PCM
and host clocks. Changed candidate numbers, reference data or captured bytes
are errors. Both signed residuals, correlations, spread and sample resolution
are shown before adoption; no confidence threshold or average is applied.

`:calibration-apply 1` or `:calibration-apply 2` explicitly replaces that audio
component's placement with the chosen pulse's exact signed residual. Positive
values advance audio; negative values delay it. This is one undoable edit and
never moves MIDI. The source input UID/rate, unmonitored capture and selected
input/output channels must match. Playback also requires the measured output
UID, sample rate and CoreAudio hardware buffer size. To choose different channels or a
manual value, use `:capture-offset 0` (or another manual offset) first.

The portable document embeds the original measurement record, inspected
clock/pulse summary and all evidence content hashes. Its hash and device/pulse
fields must still agree on reopen, with no external pathname dependency. SaveAs/reopen therefore
retain the adoption decision even if the original experiment is moved. Keep the
original experiment for full PCM reanalysis. A saved decision is historical
measurement evidence, not a promise that cable paths, input hardware settings or
monitoring configuration remain unchanged: remeasure after changing that setup.
This is explicit captured-component playback placement; recording correction
policy and count-in remain separate work. No audio measurement is reused as a
MIDI or acoustic latency guarantee.

### Choose correction for new arrangement recordings

Select `:input AUDIO_UID` and `:mixed-output OUTPUT_UID`, then choose a next-take
policy before starting playback and `:record`:

- `:record-correction none` retains paired audio/MIDI placement with no correction.
- `:record-correction manual MS IN_CH OUT_CH` selects an exact signed audio
  advance and one input/output channel route. Positive values advance audio.
- `:record-calibration DIRECTORY` verifies a retained experiment and displays
  both pulses. `:record-correction pulse 1` or `2` explicitly selects one measured
  residual and its channel route. This requires matching input/output devices
  and monitoring off. The actual backing output rate/buffer and opened capture
  input/channel/rate are checked again when recording starts.

The selection is an undoable project setting, saved with the arrangement. Input
or output changes require a matching selection or `none`; existing regions keep
their placements. Each recording freezes its own policy and fresh native playback
epoch. A request record beside the take directory preserves that choice before
inputs open; finalized take/alignment records retain it for recovery. Changing a
policy finalizes the current recording before adopting the next choice.

On successful attachment, a corrected take creates separate audio and MIDI
regions in one undoable transaction. Its existing inward-aligned recorded
interval receives the audio placement once; raw WAV, UMP, manifests and clocks
remain unchanged, and MIDI keeps its original alignment. The complete take stays
available for later trimming. Undo/redo and SaveAs/reopen preserve both the chosen
next-take setting and each take's historical decision. Reattaching an already
attached recorded asset is refused. This changes recorded-region placement;
monitoring latency, physical interface timing and MIDI input timing still require
separate measurement. Native-clock count-in and metronome are available as described below.


### Count-in and metronome

In the arrangement editor, `:practice 1 on` selects one count-in bar and a
metronome during backing playback. `:practice 2 off` counts two bars, then stops
the click while backing continues. `:practice 0 off` disables both. The setting
is undoable and survives saving/reopening. Each meter denominator is one click;
the first beat of every bar is accented. Tempo changes affect the next start.
Physical MIDI backing also requires `:mixed-output AUDIO_UID` for the click.
VST backing and the click use the arrangement's selected audio output.

With practice enabled, `:record` from stopped starts backing and admits recording
after its native playing acknowledgement. Count-in audio and backing share the
native render clock. Musical position remains at zero during count-in; the
recording's acknowledged future downbeat trims only the placed region's pre-roll.
The complete recorded WAV/MIDI remains available. Pause/resume retains the
remaining count-in; `:seek BEAT` goes directly to that musical position. Stop and
a fresh play restart the count-in. Source notes, capture timestamps, offsets and
calibration settings remain unchanged. The shared playback horizon rounds outward
to contain exact MIDI ends; its final representable tail is silence. Physical input readiness still depends on
the selected device; a short count-in cannot guarantee a slow interface opens
before the downbeat.

### Move phrase experiments into backing

In the phrase editor, `:arrange` opens a backing arrangement with the current
phrase placed at beat zero. Its tempo, meter, audible MIDI and editable draft
travel together. `q` saves that arrangement and returns to the same phrase draft,
including its cursor and undo history. Later phrase edits create a new snapshot;
existing backing does not change silently.

The original MIDI editor also supports `:arrange`: its complete edited source,
tempo map, expression and MIDI port bindings travel with the region. Independent
SMF2 performances require an explicit `:pattern N`; only that performance is
placed, while the asset retains the whole original file. Score-derived sources
retain the original alphaTex and selected tracks through save and reopen.

In an arrangement, `:phrase` opens a new phrase laboratory. `:edit-midi ASSET`
opens a generated asset's editable phrase or an imported asset's original MIDI
editor. For an independent SMF2 pattern, use `:edit-midi ASSET PATTERN` (starting
at 1), or select a region that already names the pattern. On return after edits,
the arrangement receives a new MIDI asset in one undoable transaction. Existing
assets and regions keep their original data. Enter places the new asset and its
edited pattern at the cursor; choose another position or output when comparing variants that share
MIDI channels. No edits means no extra asset.

Generated assets store the complete editable phrase beside the existing MIDI
export. Save, reopen, editing and playback preparation verify that both agree.
Their child draft is also saved in `phrases/` beside the arrangement, and the
portable arrangement remains editable if that separate file is later moved.
Original MIDI variants preserve the full source document and expression events;
they are not reduced to generated phrase notes. Input monitoring and backing
owners close before another editor takes the keyboard; close/cancel cannot open
a late child or import a stale variant.

### Edit original MIDI expression

Open imported MIDI or use `:edit-midi` in an arrangement. `:events` switches
between notes and the expression list for the current track/channel. Up/Down
selects an event; Enter opens its value for editing; `+`/`-` changes that value;
Shift+Left/Right moves it by the current grid; `x`/Delete removes it. `u`/`y`
undoes/redoes document changes. The list includes event IDs, source positions,
ports and channels. `:event ID` selects an event directly.

```
channel 1
cc 74 99 0.25
bend 12345 0.5
program 33 0.5
pressure 64 0.5
poly-pressure C4 63 0.5
event-value 80
event-move 1
event-set cc 11 90
event-channel 2
event-remove
```

Insert commands accept an optional source position (the cursor when omitted).
Positions use beats for PPQ sources and frames for SMPTE sources, resolving to
whole source ticks. Select a channel before inserting into an ambiguous track.
Program, controller and pressure values use MIDI's 0–127 wire numbers; pitch bend
uses 0–16383 with center 8192, following the
[MIDI Association's channel message table](https://midi.org/expanded-midi-1-0-messages-list).

Each command edits one explicit event. Existing same-tick event order is retained;
new events follow existing events at the same tick. Bank selection, RPN/NRPN and
other controller sequences are not automatically combined or rewritten. Moving
an existing event across a source port change is refused. Notes, unrelated
patterns, SysEx and metadata remain in the original performance; export and
arrangement variants carry the selected edits alongside the original bytes.

When consecutive clips share an output/channel, the existing transport requires
explicit source-start values for channel fields changed by the preceding clip.
If an experiment moves or replaces its only initial controller/bend event, insert
the intended initial value at zero (for example, `:cc 1 0 0` or `:bend 8192 0`),
before its first note, or choose an independent output. Insertions follow existing
events at the same tick: when the first note is already at zero, edit an existing
initial event or explicitly order the inserted event before that note. An
unspecified initial state is refused rather than replaced with an assumed
instrument setting.

Use `:event-before first-note` to put the selected expression before the first
NoteOn at its exact source tick, track and channel. `:event-before EVENT_ID`
instead places it before a specific same-tick event, including another controller
or program message. This changes wire order without shifting source ticks, notes
or tempo. For example:

```
cc 1 0 0
event-before first-note
bend 8192 0
event-before first-note
```

Only expression events move. Notes, metadata and SysEx keep their mutual order;
an order that changes a source port is refused. `:event-order-reset` restores
natural order for the selected event's entire track/tick group. The stored group
is reconciled when events are inserted, retimed or removed, so there are no
dangling event anchors. Save/reopen, source export and arrangement variants retain
the explicit order; undo/redo restores the complete document revision.


### Imported MIDI tempo experiments

`:tempos` opens the selected performance's tempo map. Up/Down selects an event,
Enter edits its BPM, `+`/`-` changes it, Shift+Left/Right moves it by the current
grid, and `x` removes it. `:tempos` returns to the piano roll. Each row reports
its source ID, track, tick position, effective BPM and encoded microseconds per
quarter note. On SMPTE sources these events are metadata; frame timing stays fixed.

Use `:tempo BPM [AT]` to change the unique existing tempo event at that exact
position, or insert one if none exists. AT uses source beats (PPQ) or frames
(SMPTE), and defaults to the cursor. New tempo events go into the first track
for SMF0/1, or the explicitly selected SMF2 pattern. The map includes existing
tempo events on all tracks of the selected performance; original events keep
their source track. If several events share the tick, select an exact ID with
`:tempo-event ID` and use `:tempo-value BPM`, `:tempo-move AT` or `:tempo-remove`.
The last tempo event in source playback order at a tick governs the next span;
editing does not silently collapse simultaneous events.

```
tempos
tempo 90 0
tempo 120 4
tempo-event new:1
tempo-move 3
undo
```

BPM is rounded to the nearest positive 24-bit microsecond value; the map shows
the resulting effective BPM. Values outside that encoded range are refused.
Removing every tempo event restores SMF's implicit 120 BPM. Edits preserve note
ticks, release messages, expression order, MIDI ports, non-tempo metadata, SysEx,
opaque chunks and the immutable original bytes. PPQ playback seconds and backing
region duration follow the edited map. Undo/redo, source save/reopen, MIDI export
and portable immutable arrangement variants retain the map. General metadata
and external MIDI clock editing are separate features.

### Continuous arrangement range practice

`:loop START END` stores an enabled loop range in arrangement beats; `:loop off`
restores one-shot playback. These are immutable document edits with undo/redo and
portable save/reopen. Original WAV, SMF and mixed WAV/SMF arrangements can loop.
Captured audio loops through `:play-audio`, or normal
playback when only audio components are audible. Original host-clock gaps,
source trims, channel routing and fractional placement corrections remain intact.
Normal paired captured MIDI/WAV and hybrid SMF/captured arrangements also loop
on that same authored clock. Raw MIDI 1.0/2.0 UMP words, source host ticks,
finite source copies and exact placement remain intact. Only reached MIDI
channel state is reserved against live inputs; silent destinations are omitted.
Pause, seek, resume and stop retain the audio/MIDI owner and private source files
until its child closes. MIDI destinations must support native MIDI 2.0 for
captured UMP; reachable unsupported reconstruction state is refused explicitly.
`:practice BARS on|off` adds a one-shot count-in before the repeating backing and
optionally a metronome during it. WAV, SMF and captured sources keep their original
placements; the backing shares one future audio/MIDI start after the intro.
The click follows the original meter denominator and bar accents inside the
chosen range, including a partial bar. Pause/resume retains the remaining intro;
seeking goes directly to the backing, and seeking the range end wraps to its
start without another count-in. Stop/new play starts a fresh intro.
`:record` also works while looping. `:record-stop` retains every pass on a
separate take lane at its original loop position; only the last pass is selected.
The complete captured WAV/UMP is retained once. `:takes` lists the available passes;
`:take N|next|previous` switches their audio and MIDI together. Lane mute/solo
remain independent. Count-in material is excluded from the placed
passes, and audio correction is applied before determining their cycle cuts.

For example, `:loop 4 12` repeats that passage continuously on the selected audio
or MIDI output until stopped. It starts at beat 4. Pause/resume and `:seek BEAT` retain
one native owner; seek positions use original arrangement beats and must lie
inside the range, with its end wrapping to its start. Editing the range stops
the admitted playback before adopting the new document.

WAV playback retains original integer frame trims and finite clip repeats.
Each source-rate stream samples the authored loop phase on one rational beat
clock, including silence before/after its clip. The selected source frame is
the frame containing that phase (rounded down); half-open source ends remain
excluded. Cycle boundaries derive from absolute sample positions, so a
nonintegral period alternates its frame boundaries instead of accumulating a
rounded period. The same engine and two reusable buffers per voice continue
through every wrap. Storage is independent of session length and clip repeat
count, with an optional bounded cache for a short source period.

Without practice clicks, SMF-only preparation clips regions to one cycle without rewriting source files or
expanding repeated copies. A leading/trailing partial repeat and the compressed
whole copies keep original source seconds, release messages and port bindings.
Pieces are cut on the exact region grid, so adjacent pieces share one exact edge;
the native cycle may include a silent tail under one nanosecond from rounding
the last edge up, without widening source trims. A late callback skips unacquired attacks from an expired loop copy,
preserves owned key releases and expression history, and resumes at the current
cycle phase. Exactly due endpoint events retain their original order.
Native admission checks controller/bend/program/pressure baselines across the
last-to-first transition as well as between regions. An unspecified value is
refused instead of leaking the previous cycle's state or guessing a device
reset. Muted/solo lanes and assets outside the chosen range retain their source
data.

Mixed WAV/SMF playback retains the original absolute MIDI regions rather than
repeating the SMF-only projected trim envelope. Both engines use the WAV owner's
same authored rational cycle and common start epoch. MIDI host deadlines derive
from that epoch for every cycle, including after missed callbacks; neither owner
cold-restarts at wraps. Partial source cuts remain half-open, original source-end
messages survive, expired attacks are skipped and acquired releases stay owned.
Cross-cycle baseline admission uses only source state reachable within the
selected window, including prefixes needed to restore held notes. Pausing and
seeking stage both owners; either source/output failure stops the joint owner.
Captured sources, clicks, cycle-aware recording and physical timing evidence
remain separate work.

### Bound FluidSynth SoundFont audition

In a phrase or imported MIDI editor, `:soundfont-fluid [SF2_PATH]` selects the
installed FluidSynth library through Python 3. Omit the path to snapshot the
configured SoundFont or bundled Sonivox SF2. Selection saves the actual SF2 bytes,
SHA256, engine version, bank interpretation (MMA), and engine control quantum in
the musical document. It selects without starting playback. Space auditions;
`:wave PATH` exports float32 stereo at 44100 Hz; `:save` retains the sound for
reopen. The existing built-in SoundFont picker continues to use AlphaSynth.

This route requires Python 3 and the FluidSynth shared library. On macOS,
install it with `brew install fluid-synth` (the
[Homebrew formula](https://formulae.brew.sh/formula/fluid-synth)). If the library
cannot be loaded, selection reports `FluidSynth library unavailable` and the
current sound remains selected. Choose another instrument to leave this route.

Original SMF/RMID bytes, source edits, tempo maps, SMPTE/drop-frame clocks and
explicit format-2 pattern choice remain the source authority. Independent MIDI
ports own independent synth instances. Notes, CC, program/bank, pitch bend,
channel/poly pressure and engine-supported complete SysEx are passed to the
actual synth; fragmented/system wire and unhandled SysEx are refused. Bank
numbers on channel 10 are left out, since they take it off the drum kit. MIDI2
UMP synthesis is not added here. Engine support does not imply every SF2
modulator or vendor protocol has an audible implementation.

FluidSynth uses a reported internal control quantum (64 samples in the tested
2.6.0 library). Rendering places each nonterminal source event at the next
quantum boundary from a common source origin. It may sound up to 63 samples
later at that quantum. The render receipt retains `[port, sourceFrame,
renderFrame]` for each event and maximum delay; the original rational source
clock is never rounded to this quantum. Distinct note boundaries that collapse
together, or events moved past the finite document horizon, are refused. Events
at the exclusive document end have `renderFrame: null`: they are cleanup, not
an audible tail. The WAV ends at the authored source horizon; extend the phrase
length to include a longer release. This is not sample-exact MIDI sound
application or an automatic tail detector.

A native render reads a private frozen SF2 and writes private audio. After
receipt/hash checks, exclusive file publication is sealed. Cancellation before
that seal joins the child and cleans the private root; cancellation after the
seal is ignored by that completed publication. Stop/close still fence playback.
An existing output is preserved. No audio or MIDI device is opened for rendering.
A changed/unavailable engine version or control quantum requires an explicit new
selection; the saved font is not replaced with a mutable external file.

This engine also realizes stored MIDI assets for arrangement playback. Choose
`:output AUDIO_UID` or `:mixed-output AUDIO_UID` in the arrangement editor. Each
audible asset and selected format-2 pattern is synthesized once from its complete
source history, including independent source ports. Its original rational trim,
project placement and compressed repeat count then drive the common audio master
alongside WAVs, stored VST sounds and explicitly routed MIDI/UMP backing. An
explicit external MIDI route takes precedence over a saved local instrument.
The built-in AlphaSynth selection is not changed into FluidSynth automatically.

The source plan's actual bytes are SHA-bound before native admission and checked
again when assembling playback. Derived assets retain the font/engine identity
and original/derived event-frame receipt. A positive source-clock region with no
PCM sample remains silence with its original period; no sample or duration is
invented. Stop/close joins the current child before disposing any earlier sealed
render or private font, and late completion cannot start playback.

For a previously imported raw practice take, choose
`:practice-soundfont asset-1 [SF2_PATH]` in the arrangement. Omit the path to
capture the bundled SF2. This stores a separate bound audition choice on that
asset; `:practice-sound-original asset-1` removes it and restores the originally
captured VST or SoundFont. Both decisions support undo/redo and portable save/reopen. The raw
take's original context, receipt, packets, source hashes and clocks are unchanged.
Restoring the take's phrase backing still uses its original captured context.

Practice SoundFont playback uses the same declared MIDI1 projection as VST
practice audition: supported notes/controllers/bend/pressure map to the captured
track channel. The captured track's program precedes its initial volume/pan and
then the projected raw events. Original raw bank/program messages remain stored
but are ignored by that projection; it is not full MIDI2 or bank/program replay.
Unsupported attributes and colliding voices are still refused. Explicit external
raw routes take precedence over the local audition choice.

The renderer keeps the practice take's original sample rate and full source
history. A private end guard may extend through the last engine control block;
the saved source clock, rational trims and repeat periods do not grow. Original
event frames and quantized render frames remain distinct in the receipt. New
selection failure leaves the previous choice intact; stop/edit/close cancels
selection and rendering, joins native children and releases private fonts.

Bound FluidSynth also supports live `:step-input --monitor` and
`:practice-input` with the existing phrase backing. One output demand clocks
separate live/backing synth instances; each receives its phrase program before
initial volume/pan. The font/engine identity and control timing appear in
`:step-diagnostics PATH`. The Python synth opens no audio/MIDI driver; the
existing output owner supplies PCM demands and the source owner supplies packets.
Stop/cancel joins children before private font deletion, including preparation.

Use `:practice-record PATH [SOURCE_UID]` with a bound FluidSynth selection to
record original UMP, timestamps and signed nominal frame fractions into a private
new take. The context freezes the actual SF2 and phrase/backing project. A
complete receipt requires input/audio/worker retirement and the captured font,
engine/version/control quantum and bank interpretation. A mismatching sound
receipt fails both completion and later import. Failed projection retains its
original raw packets in a recoverable failed take.

After `:import-practice PATH`, that take defaults to its captured SoundFont;
no new selection is needed. Override/reset/undo leaves the original files and
clock unchanged. The MIDI1 editable variant also initializes the captured track
program before volume/pan, and restoring backing retains its captured font.
This stores raw MIDI and synthesis context rather than monitor PCM. Complete
recording retirement does not guarantee every original packet can be synthesized
later: unsupported MIDI2 data or positive host-clock intervals that collapse at
one engine control boundary are still refused during replay.

In the arrangement, `:wave PATH` also exports MIDI regions through their saved
FluidSynth sound. It renders the complete source once per asset/pattern and
keeps the original rational trim, placement and repeat clock when mixing with
WAVs and saved VST sounds. Live MIDI routing, playback loops and practice clicks
do not change this document export. Stop cancels the current render and waits
for its child before releasing private fonts and audio; existing output files
are preserved. The same engine identity and control-quantum limits apply.

Paired-capture SoundFont realization remains integration work. Click/count-in
and existing VST practice backing retain their owners.

## Saved VST effect chains

In the phrase or imported MIDI editor, choose a bound VST instrument first.
`:fx-add /Library/Audio/Plug-Ins/VST3/Soundtoys/Decapitator.vst3` captures an
audio effect's current default preset. Paths containing spaces are accepted
without quotes. `:fx` lists the chain in processing order, after the instrument.
Use `:fx-edit 1` to open that effect's native editor; close its window to capture
the edited preset. `:fx-move 2 1`, `:fx-remove 1` and `:fx-clear` reorder or remove
effects. Effect numbers start at 1. These decisions support undo/redo and the
ordinary project save/reopen flow. Stop or view close cancels a pending native
capture; a late reply cannot replace the selected sound.

Each effect stores its own preset bytes and SHA-256, installed identifier and
version, plus its local plugin selection. Playback loads the owned bytes, even
if the original preset file changed or disappeared. Plugin binaries and licenses
remain machine-local. Missing plugins, changed identities/versions and malformed
presets fail explicitly. Neither instrument selection nor effect failure falls
back to another sound. Choosing a different instrument replaces the whole bound
sound, including its effects; undo restores it.

Phrase playback, `:wave`, saved phrase/MIDI backing in arrangements, and monitored
MIDI input use the same ordered chain and verify its returned identities. The
chain is part of recorded-practice sound identity, so removing the last effect
cannot reuse an earlier wet realization. This is an insert chain on the bound
VST instrument; SoundFont, ordinary audio tracks and the score-only viewer do not
have effect inserts. Arrangement regions render independent instances, rather
than sharing one continuous global effect bus. Effect tails use the existing
render horizon; this change does not extend a region or synchronize a plugin's
transport/tempo to the project.

This first version supports stereo effects that return the complete PCM block
after Pedalboard's automatic plugin-latency compensation. Before offline
publication or live stream readiness, the native host probes the chain at the
selected sample rate and refuses remaining buffered output, changed channel/frame
counts or nonfinite audio. Runtime blocks are checked again. Additional buffering
compensation and sidechain inputs are not implemented. Live hardware underrun remains a failure;
a successful native render does not establish that a device played it.


### Phrase playback shortcuts and SoundFont engines

In the phrase piano roll, `Space` plays or pauses, `0` restarts the active
playback range and `.` stops. These controls also work while viewing harmony.
`p` or `:play-cursor` starts a fresh audition at the edit cursor, through the
end of the document (or the enabled loop range). If repetition is enabled,
that temporary cursor-to-end window repeats; saved loop locators stay intact.
The cursor must be inside the active range. Space pauses/resumes the current
audition; `0` restarts its actual start, and `:seek` accepts positions inside
that audition window. `0` retains that start while preparing or opening the
player too; stop cancels an unfinished restart. Imported MIDI keeps its selected pattern and native
PPQ/SMPTE timing. MIDI output reconstructs the entry state through the existing
region player; FluidSynth and VST retain the complete source render and play
its PCM window, including pre-cut pedal and instrument history.
`i` lists instruments with separate **SoundFont · FluidSynth** and **SoundFont ·
AlphaSynth** entries. `f` explicitly selects the configured SF2 with FluidSynth
and previews it; the selected engine and frozen SF2 remain part of the saved
project. Selecting an engine may take a moment; `.` cancels its pending preview.
A failed selection retains the existing sound. Rendering errors do not silently
substitute an engine or a different SoundFont.

If AlphaSynth reports non-finite samples for a particular SF2, choose FluidSynth
with `f` or select it in `i`. An SF2 compatible with one engine is not a guarantee
of matching support in the other. Original MIDI notes and audio data are retained.
Pitch colors distinguish note names. Selected notes, the playhead and the edit
cursor use their respective theme colors.
