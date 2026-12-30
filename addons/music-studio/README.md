# Music Studio

Music Studio is a native Lane Add-on for the workspace's music library. Its worker lists projects, reads track summaries, creates MIDI songs, and adds, changes and removes notes of an editable track. The terminal and Dashboard editors share those project IDs and save revisions. Audio output and local Cubase handoff run on the musician's device.

See [악보에서 연주하고 구간별로 작곡하기](../../docs/guides/MUSIC-STUDIO-SCORE.md) for the Dashboard score editor, TAB, bar and track changes, scales, the fretboard, comparison and questions for an invited Keeper.

See [GP 기보 편집, 악기 입력과 인쇄](../../docs/guides/MUSIC-STUDIO-GP.md) for written measures, passage editing, voices, techniques, MusicXML and ASCII TAB exchange, GP copies, practice with local backing, MIDI step input, the tuner and print settings. The Dashboard renders the current MIDI mix or one part to WAV. Install matching versions of the Dashboard and the Music add-on to use the GP editor.

## Edit a WAV in the Dashboard

Open a WAV file and drag across the waveform to select a range. Drag either edge to resize the range or Shift-drag to move it without changing its length. Escape cancels the drag. The frame numbers refer to the original recording and the end frame is excluded.

With the waveform focused, use the left and right arrows to move one frame at a time. Hold Shift to move only the end. Z zooms to the selection, then returns to the full waveform. Enter previews the part of the selection inside the current edit. Use **선택 구간으로 자르기** to trim the edit, then save or export. Selecting a range alone leaves the saved audio untouched.

## Install in a workspace

masc brings the worker (`masc-addon-worker music-studio`), the page of the Dashboard and the programs that read and write songs. The programs need Node.js 22 or newer on the MASC host's `PATH`. Declare the Lane in `.masc/config/lane-addons/music-studio.toml`, or paste the same text into **Lanes → Add-ons**. `--project-root` takes the whole path of the workspace's songs:

```toml
id = "music-studio"
run_id = "music-studio"
operator_authority = true
package = "music-studio"
arguments = ["--project-root", "/absolute/path/to/workspace/.masc/music/projects"]

[binding]
sources = []
```

The Dashboard opens Studio while this Lane runs with these songs. Page, programs and worker are of one masc build and change together when masc does. A masc that you build yourself has them when `scripts/build-music-studio.sh` ran before `dune build`; `scripts/install-local-build.sh` runs it, and goes on without Studio, with a warning, where Node.js or pnpm is missing.

The terminal's Studio, recording, and the WAV files that a Keeper makes use `masc-alphatex`, which is installed apart from masc with `scripts/install-alphatex.sh`. `scripts/install-local-build.sh` runs that script when its prefix already holds `masc-alphatex`. After a release install with `scripts/install.sh`, run it from a checkout of the same tag yourself. The workspace's Lane manager owns startup, shutdown and the applied revision.

## Use the Lane

Check the applied `music-studio` installation and choose **Check observation** to read the library's project count and recent editor diagnostics. Use **Open Music Studio** to work on a song in the Dashboard, or select the Lane in the TUI. The native companion also opens local Guitar Pro, MIDI, DAWproject and Cubase CPR files.

Operators administer the library and project access through the host's private operator port. An authenticated operator client sends a POST to `/api/v1/lane-addons/operator` with the exact active instance and incarnation from the installation. For example:

```json
{"mode":"invoke","instance_id":"<instance>","expected_incarnation":"<incarnation>","arguments":{"action":{"kind":"list"}}}
```

`list` returns a page of projects, `inspect` takes a `project_id` and returns track IDs and a save revision, and `create` takes a song title. `add_note` takes the project ID, that revision, a track ID (`part_id`), start and duration in project ticks, MIDI pitch (0–127) and velocity (1–127). The response reports whether the worker confirmed the operation. If another editor has saved since inspection, read the current revision before editing. If a write response is lost, inspect the library before repeating it.

For a WAV project, `inspect` returns its sample rate, channels, original frame count and current edit. Use private `edit_audio` with `project_id`, `revision`, `start_frame` (inclusive), `end_frame` (exclusive), `gain_db`, `fade_in_frames` and `fade_out_frames`. The TUI and Dashboard render these settings against the original audio.

For a saved passage, `music_read_notes` returns the musician's assigned
`section` in each timing row where the range includes section settings.
It becomes `null` between sections. Follow `timing.next_offset` with
`timing_offset` for changes to meter, tempo or section. A hand-picked
`fingering` on a note reports its string (1 is the top row of TAB), capo
and fret relative to the capo. Automatic choices stay in the editor.

## Arrange a song with a Keeper

Save the project in Studio. In a Dashboard with **Keeper와 작업**, open that menu, enter the Keeper name (for example `music-sensei`) and choose **권한 주기**. The grant covers that Keeper and that saved project across Studio and TUI sessions. The same menu lists collaborators and lets you revoke access.

The existing TUI operator command also works with the updated Add-on. Use the Music Lane's active instance ID and a project ID from the private `list` action:

```text
/addon operator <instance_id> {"action":{"kind":"set_keeper_access","project_id":"<project_id>","keeper":"music-sensei","enabled":true}}
```

Use `enabled:false` to revoke. The private action `project_keepers` takes a project ID and optional page offset. Existing projects start with an empty grant list. Project titles, track IDs and musical contents remain scoped to the operator and invited Keepers.

In the Dashboard, drag across bars on the guitar track in **Arrangement**. With the track timeline focused, the arrow keys move by a bar and Shift+Arrow extends the selection. Right-click the selection or press Enter to open **Keeper에게 구간 편곡 요청**. Enter the invited Keeper’s name and the musical direction. In the score, select bars and use **Keeper 변주** above the staff: it lists the Keepers invited to the song, saves your edits and sends the request in one step. The selected part, the exact tick range and the saved revision travel with the request. In a Cubase project, **원본** can name one of its audio tracks instead, such as a vocal take or a click, for the Keeper to play against; its bars are then entered by number, so a project with only audio tracks can be sent too. Studio auditions the proposal with the project's MIDI, as it cannot play the audio.

When the proposal arrives, **원곡 구간 듣기** loops the original selection and **제안 포함 듣기** loops it with the proposed part. **새 파트로 추가** saves a new part and refreshes the open editor. When the source is a MIDI track that Studio can edit, **바꿔서 듣기** plays the proposal in place of that track, in the track's own sound, and **이 마디에 바꿔 넣기** puts it over the selected bars as an edit that can be undone; the song changes when you save. A request from **Keeper 변주** carries `replace: true`: the proposal is checked in the place of the bars, so it also works for drums, which all share one channel. Drums from another request can only become a new part, and drums from **Keeper 변주** only take the place of their bars. **요청 버리기** discards the proposal. Reopening the panel restores the project’s requests. If delivery was interrupted, **Keeper에게 다시 전달** reuses the original chat operation. If the song has since been edited, select the range on its current revision and send a new request.

For example, ask the invited Keeper, “기타 트랙 첫 마디를 읽고 점8분음표를 써서 새 베이스 파트를 만들어줘.” It can use the following tools:

| Tool | Operation |
| --- | --- |
| `music_projects` | List the project IDs shared with this Keeper, paging with `next_offset`. |
| `music_inspect` | Find the current revision, each track's ID, instrument, level and pan, PPQ and initial tempo/meter, or WAV frame settings. |
| `music_read_events` | Read one Cubase track's events in project ticks: audio events with their clip, mute, volume in dB and fades in seconds, MIDI and audio parts, and the events inside an audio part. An event joined to an earlier one by a crossfade names it in `crossfade_from`: that event's `index` in the same list, the track's events or, for an event in a part, that part's events (the same `part_index`). Each event and part has its `layer`: of overlapping audio, the one on the highest layer sounds, or on equal layers the later one, and a muted part counts as absent; `null` where it could not be read. The events are read from the stored CPR on each call, so a project imported earlier reads as a new import does. `music_inspect` lists the Cubase tracks and their indexes under `cubase.tracks`. |
| `music_read_waveform` | Read what one Cubase audio track plays over a tick range as up to 256 columns, each with its peak and RMS level in dB, or null where nothing sounds. Only the top one of overlapping events sounds, at its volume and fades: the one on the higher layer, as Cubase's Move to Front and Move to Back set it, or else the later one. A muted event on top sounds nothing and silences what lies under it, as in a Cubase mixdown. An audio part on top covers its whole window, also where no event of it plays, and a muted part covers nothing. Two events joined by a crossfade both sound where they overlap: there a column adds their peaks and their RMS as if the two moved together, the most a mixdown gives, and says `crossfade`. A crossfade with a muted event in it, a third crossfaded event over the same stretch, or another event stacked between the two has not been measured in Cubase: its columns are unread with status `crossfade`. Where the layer of an event or a part could not be read, the columns it covers are unread with status `details`, and `unread` names the file or the part. An audio track that was not read in full, such as one holding an event of a kind the reader does not know or a crossfade it cannot place, gives no levels: what was missed may lie anywhere in the range, so the read is refused. The host reads the WAV and AIFF files that sound in the range when it has no summary of them yet, one file per read; the others answer `pending` until a later read. A column playing a file the host cannot read, such as one iCloud Drive has not downloaded, or an event whose volume could not be read, is marked `unread`. Levels come from blocks of 1024 frames: each block's peak is placed at its frame, and its RMS is spread evenly over it. |
| `music_read_notes` | Read up to 100 notes a page from one track at that revision, each with its bar and beat, tick, duration, pitch, velocity and channel. `start_tick` and `end_tick` choose the notes that sound in a range. `timing` gives the tempo and meter there and every change. |
| `music_add_phrase` | Save a batch of notes atomically in an editable part or a new part. Supply either `part_id` or `new_part` with a name and a zero-based General MIDI program. For a drum part, supply a name and `percussion: true`. |
| `music_edit_notes` | Make the notes that start in a tick range exactly the ones given: change, add or remove notes in one save. A note given back at its tick and pitch stays the same note. `remove_count` says how many notes this takes away; when it is another number nothing is saved, so notes that the Keeper did not read are not lost. A range edit that would make two notes of one key sound at once on a MIDI channel is refused whole. Tracks of a score, a Guitar Pro or a Cubase file cannot be edited. |
| `music_edit_track` | Set a track's instrument, level and pan, for tracks of the opened file as well as for added parts, or rename an added part. |
| `music_remove_part` | Remove an added part with its notes. |
| `music_get_arrangement` | Read the assigned request, source notes overlapping its range and timing at its start. With `replace: true` the phrase takes the place of the source's notes that start in the range. When the source is a Cubase audio track, `source.events` lists its events in the range instead, and `music_read_waveform` reads its sound. |
| `music_propose_arrangement` | Submit a named MIDI part and notes in the requested range for the musician to audition: a General MIDI program, or `percussion: true` for drums. For a request with `replace: true`, submit every note that the range should hold, including those that stay. |
| `music_edit_audio` | Save WAV clip range, gain and fades at the inspected revision. |

A Cubase project put in the library from Studio is shared the same way. Its MIDI tracks read as notes; its CPR stays unchanged, and parts a Keeper adds are kept with the project.

A Keeper can also correct a song that is already there. Ask, “베이스 5마디 셋째 박을 A로 바꾸고 조금 세게 쳐줘,” and it reads that bar, gives it back with the one note changed, and saves. Every save keeps the one before it in the project folder.

Use a new part to arrange over a Guitar Pro score. At 480 PPQ a dotted eighth lasts 360 ticks and an eighth-note triplet lasts 160 ticks. When a Keeper saves the song that is open in Studio, the editor shows and plays the change at once and names the tracks that changed. Edits you have not saved stay on top of it. Undo takes back what the Keeper did and then your own edits; the saved song changes only when you save. If you undo a line and ask for another, the new one takes its place. If the two do not go together, for example when both put a note on the same key at the same time, the editor keeps your version and says so. Undo your edit to get the Keeper's version, and redo it to have yours back. If a musician saved another change first, the Keeper receives a conflict and can reread the current version. After a lost write receipt, inspect the project before sending the phrase again.

Disabling the Lane stops its worker. Songs stay in the workspace music library.

## Read editor diagnostics

In **Lanes → Add-ons → Music Studio**, choose **관측** (Check observation) and look for the `music/diagnostics` readings. In the TUI, run `/addon observe <instance_id>` followed by `/addon slice <instance_id>/music/diagnostics music-studio` for the default installation. Use the same active instance ID in both commands.

The worker assigns each editor event a stable ID and timestamp. A retained slice contains snapshots. The host prefixes the row ID in each snapshot with the instance ID and observation sequence, so the same editor event can occur in several snapshots. The private `list_diagnostics` action returns one row per recorded event. The shared output carries the categorical fields `surface`, `event`, `outcome` and `reason`. Project names, file paths, note data and chat text stay out of this output.

For example, `dashboard / cpr_open / error / invalid_container` means the CPR reader rejected the file signature. A successful inspection reports `ok / inspected`. A partially recognized track inventory reports `partial / partial_tracks`, and a complete inventory with events the reader could not read, such as chords, reports `partial / partial_timeline`. Dashboard note drags distinguish a draft change from a read-only track or rejected edit. Opening an arrangement request for the selected bars, from the right-click menu or with Enter on a track, reports `ok / arrangement_selection` as `context_menu`. Unsupported gestures elsewhere report `unsupported / not_implemented`. Private request, proposal, apply and discard calls record their outcomes with a `lane` or `keeper` surface. A retried call can produce another receipt. Dashboard and TUI saves report a confirmed save, a revision conflict, or an explicit refusal before publication (`error / save_rejected`). A lost reply or an uncertain result after publication produces `outcome_unknown / receipt_unconfirmed`. Older Dashboard bridges that omit the writer’s disposition also report an unconfirmed receipt. Keeper tool calls continue to appear in that Keeper’s tool history.

The Add-on retains the latest 256 events for each Studio library across worker restarts. An operator can also read this window directly with `/addon operator <instance_id> {"action":{"kind":"list_diagnostics"}}`. The observation reflects events retained at the time it was taken. Editors run diagnostics independently of the musical operation.
