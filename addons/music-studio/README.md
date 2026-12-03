# Music Studio

Music Studio is a native Lane Add-on for the workspace's music library. Its worker lists projects, reads track summaries, creates MIDI songs and adds notes to an editable track. The terminal and Dashboard editors share those project IDs and save revisions. Audio output and local Cubase handoff run on the musician's device.

## Install in a workspace

Install the companion on the MASC host. Music Studio requires Node.js 22 or newer, pnpm and Python 3.11 or newer for the Lane worker.

```sh
scripts/install-alphatex.sh
scripts/install-music-studio-lane.py --base-path ~/me
```

The second command installs a revisioned worker package under the selected workspace's `.masc/packages/music-studio` and prints its installation TOML. In **Runtime → Add-ons**, create a declaration named `music-studio.toml`, paste the output and save as the operator. The manifest pins the companion and the workspace's `.masc/music/projects` directory. After a companion update, run the second command again and use **Edit TOML** to update the manifest path. Keep any activity setting you selected. The workspace's Lane manager owns startup, shutdown and the applied revision.

## Use the Lane

Check the applied `music-studio` installation and choose **Check observation** to read the library's project count. Use **Open Music Studio** to work on a song in the Dashboard, or select the Lane in the TUI. The native companion also opens local Guitar Pro, MIDI, DAWproject and Cubase CPR files.

Project titles, track details and edits use the host's private operator port. An authenticated operator client sends a POST to `/api/v1/lane-addons/operator` with the exact active instance and incarnation from the installation. For example:

```json
{"mode":"invoke","instance_id":"<instance>","expected_incarnation":"<incarnation>","arguments":{"action":{"kind":"list"}}}
```

`list` returns a page of projects, `inspect` takes a `project_id` and returns track IDs and a save revision, and `create` takes a song title. `add_note` takes the project ID, that revision, a track ID (`part_id`), start and duration in project ticks, MIDI pitch (0–127) and velocity (1–127). The response reports whether the worker confirmed the operation. If another editor has saved since inspection, read the current revision before editing. If a write response is lost, inspect the library before repeating it.

For a WAV project, `inspect` returns its sample rate, channels, original frame count and current edit. Use private `edit_audio` with `project_id`, `revision`, `start_frame` (inclusive), `end_frame` (exclusive), `gain_db`, `fade_in_frames` and `fade_out_frames`. The TUI and Dashboard render these settings against the original audio.

Disabling the Lane stops its worker. Songs stay in the workspace music library.
