---
status: runbook
---

# Voice Runbook

Speech into and out of MASC: which endpoints carry it, what an operator has to
run locally, and the two calls an external device makes. Numbers were measured
on one workstation (M3 Max, macOS 26), and each section says when.

## Starting from nothing on a new mac

A mac that has just been unboxed can speak without installing anything, and
needs three installs to hear. Measured on macOS 26 / M3 Max, 2026-09-12 and
2026-09-13. The fresh-machine steps below were run with only `HOME` and `PATH`
set (`env -i`), so nothing a workstation already exports — a Homebrew prefix,
a model cache — stood in for the new machine.

### What is already there

`/usr/bin/say` is in the base system and carries **nine Korean voices** among
184. Nothing in the base system transcribes or records to a file masc can
read: macOS dictation is not scriptable.

### What speaks where there is no say

Off a mac, speech out is espeak-ng, configured as an `espeak_ng` endpoint
(kind `espeak_ng`, second in the wizard's speech-out list after `macos_say`).
Measured 2026-10-07 with espeak-ng 1.52.0 (`brew install espeak-ng`):

```
espeak-ng --voices | wc -l          # 142 rows: header + 141 voices
espeak-ng -v en -w out.wav "hello"  # 16-bit mono 22050 Hz WAVE
```

`-v` answers to the voice name, the Language column, and the
parenthesised aliases (`en` through `(en 2)`, `zh` through `(zh 5)`), in any
ASCII case, and masc's catalogue check matches all three. One trap: the
VoiceName column shows spaces as underscores, but `-v` wants them back --
`-v English_(America)` fails while `-v "English (America)"` speaks. Swept the
same day across all 141 voices: every space-restored name spoke, 46
underscore forms failed, and none spoke only with underscores. So the
catalogue stores the restored name; stored verbatim, the wizard would offer
rows that fail when chosen.

Unlike say, espeak-ng refuses an unknown voice itself -- `-v NoSuchVoiceXYZ`
exits 1 with `Error: The specified espeak-ng voice does not exist.` and
writes no file -- so the check fails fast with the name before the clip does.

### What hearing needs

```
masc prerequisite-actions whisper
```

names every step and runs none until one is chosen:

| Step | What it installs |
|---|---|
| `brew install whisper-cpp` | 8.9MB bottle; its `whisper-cli` transcribes a file |
| the model | `voice_bridge.whisper_model_url` in `runtime.toml`; as shipped `ggml-large-v3-turbo.bin`, 1,624,555,275 bytes. Fetched to a `.part` and moved into place once complete |
| `brew install sox` | 2.4MB installed, 14.4.2; its `rec` records the file, its `play` sounds the start and end tones |

None of them starts a server. `say`, `rec` and `whisper-cli` each run once and
exit, so there is no port to pick and nothing left running.

Transcribing and recording are separate halves. A device that posts audio to
`POST /api/v1/voice/transcribe` needs only the first two; a person speaking
into the TUI needs `sox` as well. A capture with no `rec` on `PATH` answers

```
rec is not installed; it comes with sox. `masc prerequisite-actions whisper` names the install.
```

A new mac has no Homebrew, and two of the steps are Homebrew steps. Choosing
one answers

```
Homebrew is not installed (brew is not on PATH), so nothing ran. Install it from https://brew.sh, then retry.
```

and any other program that is not there is named the same way — `curl is not
on PATH, so nothing ran.` for the model download.

Without a `HOME` to build a cache path from, the model step opens the model
downloads page instead of offering a command with nowhere to write. On Linux
whisper.cpp is built rather than packaged, so its steps are links; `sox` is an
`apt-get` command on Debian and Ubuntu and a link elsewhere.

### Setting it up

```
masc init --base-path ~/work
masc voice-local-setup --base-path ~/work --list-voices
masc voice-local-setup --base-path ~/work --voice "Yuna" --model ~/.cache/whisper/ggml-large-v3-turbo.bin
masc voice-verify --base-path ~/work --audio utterance.wav
```

Every command names the workspace. The voice loader finds `runtime.toml`
through the workspace the command adopted. With no `--base-path`, no recorded
default and no `.masc/config` in the current directory, `voice-verify` answers

```
voice config missing: no workspace is resolved (no --base-path, no recorded default), and no <cwd>/.masc/voice_config.json
```

and names the lookup it did make in the other cases — `no masc configuration
at <base>/.masc/config` for a directory never initialized, `no [voice] section
in <base>/.masc/config/runtime.toml` for a workspace without one.

Voice is a section of the configuration `masc init` writes. On a directory
that was never initialized, `voice-local-setup --voice` answers, exit 1 and
nothing created:

```
No masc workspace at <base>: <base>/.masc/config/runtime.toml does not exist. Run masc init --base-path '<base>' first, then this again.
```

`--list-voices` reads `say` and nothing under the workspace, so an
uninitialized directory is enough — but, like every masc command, it needs a
base path:

| `voice-local-setup --list-voices` | exit | stdout |
|---|---|---|
| no `--base-path`, no recorded default | 1 | 0 bytes |
| `--base-path` at a directory never initialized | 0 | 14,420 bytes |
| `--base-path` at an initialized workspace | 0 | 14,420 bytes |

The writer is the one the HTTP setup route uses: the same revision guard, and
the same refusal to publish a section the loader would reject.

`--voice` goes to the endpoint `macos-say` and `--model` to `whisper-local`.
When an endpoint of another kind has that id, as the one in
[Local STT](#local-stt) does, the command answers that the id already names
another provider, exits 1 and writes nothing.

`--voice` is looked up in the list `--list-voices` prints before anything is
written, ignoring ASCII case as `say` does. `say` would speak a name it does not
print in another voice and exit 0, so a name that is not in the list is
refused, exit 1, with `runtime.toml` left as it was. Measured 2026-09-13 on an initialized workspace:

| `--voice` | exit | `runtime.toml` | stderr |
|---|---|---|---|
| `NoSuchVoice` | 1 | unchanged | `say has no voice named "NoSuchVoice", and would speak in another one without failing; masc voice-local-setup --list-voices prints the 184 it has. Nothing was written.` |
| `Eddy` | 1 | unchanged | `say has no voice named "Eddy", …` |
| `eddy (한국어(한국))` | 0 | written | |
| `Yuna` | 0 | written | |
| `Yuna`, with no `say` on `PATH` | 1 | unchanged | `the voices say has could not be listed to check "Yuna": say is not installed. Nothing was written.` |

Before the lookup, `--voice NoSuchVoice` exited 0 and wrote
`default_voice = "NoSuchVoice"`.

### What the configuration says

After a voice, a model, and one keeper mapped by hand:

```toml
[[voice.tts.endpoints]]
id = "macos-say"
kind = "macos_say"
enabled = true

[voice.tts]
default_voice = "Yuna"

[voice.tts.agent_voices]
alpha = "Eddy (한국어(한국))"

[[voice.stt.endpoints]]
id = "whisper-local"
kind = "whisper_cli"
enabled = true

[voice.stt]
default_model = "/Users/you/.cache/whisper/ggml-large-v3-turbo.bin"
```

The speaking section names no `default_model`: `say` takes none. The listening
section names the model its whisper endpoint loads, and for `whisper_cli` that
is a **file path** — what `-m` loads. A model can also sit on the endpoint
itself as `model = "..."`, which is what an endpoint is asked for when it has
one; the section's `default_model` answers for the endpoints that do not. A `base_url` on either command endpoint fails
the load, naming the endpoint and its kind:

```
runtime.toml [voice]: stt.endpoints[0].base_url means nothing for whisper_cli, which runs a command
```

The voice name is the **whole label** `say` prints, parentheses included.

### Which voice a keeper speaks in

A keeper listed under `[voice.tts.agent_voices]` speaks in that voice; every
other keeper speaks in `[voice.tts] default_voice`. Measured on the
configuration above:

```
masc voice-verify --base-path ~/work --agent alpha  →  119044 bytes of audio in "Eddy (한국어(한국))"
masc voice-verify --base-path ~/work --agent beta   →   85908 bytes of audio in "Yuna"
```

A `default_voice` on the **endpoint** outranks both unless that endpoint has
an `agent_voices` entry for the keeper. With `default_voice = "Yuna"` added under `[[voice.tts.endpoints]]`,
`--agent alpha` answers `85908 bytes of audio in "Yuna"`, and nothing is
logged.

That field is for a section shared by providers whose voice names differ in
shape — `say` takes a label, ElevenLabs a 20-character `voice_id`. When another
provider shares the section, its default belongs to that provider, and
`voice-local-setup --voice` writes the `say` voice onto the `say` endpoint.
When every endpoint in the section is `say`, the command writes the section
default and leaves the endpoint without a voice — on every run, removing one
an endpoint already carries.

On a section shared by two providers, give each endpoint its own keeper mapping:

```toml
[[voice.tts.endpoints]]
id = "say"
kind = "macos_say"
default_voice = "Yuna"

[voice.tts.endpoints.agent_voices]
alpha = "Eddy (한국어(한국))"
```

Selection uses the endpoint's keeper mapping, then its default, then the
section's keeper mapping and default. The fallback endpoint resolves the same
keeper against its own mapping, so an ElevenLabs id is not reused for an OpenAI
voice when both endpoints declare their voice vocabulary.

Endpoint keeper mappings are edited in the file. A setup save preserves
them when updating an endpoint.

`--agent` is the check for a mapping. `say` answers a name it does not have by
speaking in another voice and exiting 0, so the audio cannot show that a
mapping never took. The probe looks the name up in `say -v '?'` first, ignoring
ASCII case as `say` does, and refuses a name that is not there without asking
`say` to speak. Measured 2026-09-13 on a workspace set up with
`voice-local-setup --voice Yuna` and these mappings:

```toml
[voice.tts.agent_voices]
sangsu = "Flo (한국어(한국))"
nowhere = "NoSuchVoice"
lower = "yuna"
bare = "Eddy"
```

| Probe | Answer | Exit |
|---|---|---|
| (no `--agent`) | `answered: 79758 bytes of audio in "Yuna"` | 0 |
| `--agent sangsu` | `answered: 124690 bytes of audio in "Flo (한국어(한국))"` | 0 |
| `--agent lower` | `answered: 79758 bytes of audio in "yuna"` | 0 |
| `--agent nowhere` | `refused: say has no voice named "NoSuchVoice", and would speak in another one without failing; masc voice-local-setup --list-voices prints the 184 it has` | 1 |
| `--agent bare` | `refused: say has no voice named "Eddy", …` | 1 |

Before the lookup, the same binary without it answered `nowhere` with
`79758 bytes of audio in "NoSuchVoice"` — Yuna's size — and `bare` with
`4800 bytes of audio in "Eddy"`, an English voice reading the Korean sentence.
Both exited 0.

`say -v Eddy` picks one of the fourteen `Eddy (…)` voices. Only the whole label
is in the list, so only the whole label passes.

The lookup runs in this probe and in `voice-local-setup --voice`, not when a
keeper speaks. Listing took 0.56–0.59 s per call, and a keeper would wait that
long before every sentence. A keeper mapped
to a missing voice still speaks, in another voice, with nothing logged, until
`voice-verify --agent` is run for it.

### Speaking here or sending a clip

A Keeper has two ways to use its voice, and they differ in where the sound
goes.

| Tool | What happens | Use it for |
|---|---|---|
| `keeper_voice_speak` | The clip plays on this host when `[voice.local_playback]` allows the Keeper, and is also attached to the chat | a wake-up call, a spoken reply to the operator at the desk |
| `keeper_voice_clip` | The clip is made and kept as the Keeper's attachment; nothing plays on this host | a voice message for Discord or Slack |

`keeper_voice_clip` renders through the HTTP speech endpoints in order, the
same chain as the dashboard's render route. It returns `attachment_id`;
`keeper_surface_post` with `attachment_ids=[that id]` and
`as_voice_message=true` sends it to Discord as a voice message. A clip the
attachment store could not keep is an error, because the attachment is the
whole result.

### The whole loop, measured

A fresh workspace, run from another directory with only `HOME` and `PATH` set,
no server started, nothing listening on a port:

```
masc init --base-path /tmp/fresh                                    1,504 lines written
masc voice-local-setup --base-path /tmp/fresh --list-voices         184 voices, 9 Korean
masc voice-local-setup --base-path /tmp/fresh --voice Yuna
masc voice-local-setup --base-path /tmp/fresh --model <ggml-large-v3-turbo.bin>
                                                                    16 lines added in all
```

`voice-local-setup` changed none of the 1,504 lines `init` wrote. With `alpha`
mapped to a Korean voice:

```
masc voice-verify --base-path /tmp/fresh --agent alpha --audio utterance.wav --message "안녕하세요 키퍼입니다"

tts
  macos-say       macos_say     answered: 119044 bytes of audio in "Eddy (한국어(한국))"

stt  (utterance.wav, 144,276 bytes)
  whisper-local   whisper_cli   answered: heard 안녕하세요. 오늘 음성 설정을 마쳤습니다.
```

| Leg | Wall, three runs |
|---|---|
| speak only | 0.72s, 0.57s, 0.58s |
| speak and hear | 3.42s, 1.99s, 1.89s |

Single runs of the setup commands varied 2–4x between walks — `init` took
0.79s on one and 1.89s on another — so no figure is given for them.

The sentence came back as spoken, full stop included; masc passed `-l auto`
and named no language.

This is the two halves a voice turn needs — a keeper's words become audio in
that keeper's voice, and a recording becomes text a keeper can be sent. It is
not a keeper turn: no model was called and nothing was appended to a chat. The
turn follows.

### Talking to a Keeper, measured

The same kind of workspace, with a model connection added, a Keeper named
`imp` declared and the server started. The model was `Qwen3.8-27B` (Q4,
35.5GB) on local Ollama, already in
memory, on an M3 Max whose load average was 25.8 from other work. The wall
times below are that machine under that load; they say nothing about an M1
with a cloud model.

**A Keeper does not answer until its sandbox is reachable.** Before a sandbox
was prepared, a message to `imp` answered `Keeper owner not found: imp`, and
booting `imp` with no `docker` on `PATH` answered `400`:

```
docker_preflight_failed: docker info failed while validating sandbox runtime: process_eio_error: Eio.Io Process Executable "docker" not found; keeper sandbox image masc-sandbox:general is not available locally: …
```

With Docker reachable and the image present, `POST /api/v1/keepers/imp/boot`
answered `200` in 0.12s.

**HTTP requests send the local operator's session.** The voice routes below
are Admin-only, and a PAT never holds Admin. `admin_curl` in
[Signing in](guides/sign-in.md#scripts-and-curl) sends the session.

**A spoken question gets a written answer.** `question.wav` is `say -v Yuna`
reading `안녕하세요. 한 문장으로 자기소개를 해 주세요.` (4.8s):

| Step | Wall | What came back |
|---|---|---|
| `POST /api/v1/voice/transcribe` | 2.5s | `안녕하세요. 한 문장으로 자기소개를 해주세요.` |
| `POST /api/v1/keepers/chat/stream`, the transcript | 188s | one sentence of text, no audio |

Of the 188s, 167 went before the first event from the model. masc recorded
16,863 prompt tokens, none read from a cache, and 4.5 tokens a second decoded.

**A Keeper speaks only when it calls `keeper_voice_speak`.** Nothing turns a reply
into speech on its own. Asked `방금 한 자기소개를 소리 내어 말해 주세요.`, it
made three calls:

| At | Call | Result |
|---|---|---|
| 45.7s | `keeper_tool_search` for `keeper_voice_speak` | `now callable: keeper_voice_speak` |
| 259.6s | `keeper_skill` for a `voice-speak` skill | error — no such skill; the model guessed the name |
| 290.1s | `keeper_voice_speak` with the sentence | a 14.2s clip in 3.2s |
| 308.0s | reply | text |

No approval was asked for; the log line is
`external effect authorized operation=keeper_voice_speak source=local_output`.
The model's first event came 29s after the question, 200s after the tool
search, 13s after the skill call and 4.5s after the speak call.

**The clip is made and nobody hears it.** The call wrote a 14.2s WAV and put it
on the chat line:

```json
"audio":{"token":"124eb1c9…","mime":"audio/wav","audio_url":"/api/v1/voice/audio/124eb1c9…","duration_sec":14.242993}
```

`GET` on that URL with no token answered `200 audio/wav`, 632,212 bytes. The
call's result says

```
"status":"synthesized","local_playback_status":"skipped","local_playback_reason":"local playback disabled for agent"
```

because `[voice.local_playback]` is absent and absent means off. `spoken` is
the status only when this host played the clip. The TUI does not play clips at
all. The dashboard's chat line for the Keeper showed the clip as a card — a waveform,
`0:14`, and the sentence — over an `<audio>` element with controls, no
autoplay, and `paused` still true after the page had loaded. Until someone
presses play there, the reply is silent.

The Keeper relays that. Asked to say `오늘 음성 설정을 마쳤습니다` aloud, it called
`keeper_voice_speak` at 168.9s and replied at 203.6s:

```
"오늘 음성 설정을 마쳤습니다"라는 음성을 합성해 채팅에 첨부했습니다. 다만 이 호스트에서는 에이전트의 로컬 재생이 꺼져 있어 실제로 소리 내어 재생되지는 않았으니, 첨부된 오디오 파일을 확인해 주세요.
```

### What the commands cost

The two commands masc runs, verbatim:

```
say -v Yuna --file-format=WAVE --data-format=LEI16@22050 -o clip.wav --
  "안녕하세요 키퍼입니다"                               →  111KB, immediate
whisper-cli -m ggml-large-v3-turbo -l auto -nt -f clip.wav
  → auto-detected language: ko (p = 0.998641)
  → " 안녕하세요. 키퍼입니다."                          →  5.1s wall
```

The recording masc makes is 16 kHz mono 16-bit WAV, which is what whisper.cpp
reads, so nothing is converted between the microphone and the transcript.
Each `whisper-cli` run loads the model file itself; nothing stays resident
between transcripts.

### The traps

**A wrong voice name is silent.** `say` exits 0 on a voice it does not have
and speaks in another voice. A name that exists in several languages picks one
of them without saying which. Measured 2026-09-13 on macOS 26 whose first
language is Korean, each written to a WAVE file:

| Command | `안녕하세요, 목소리 확인입니다.` | `Hello, this is a voice check.` |
|---|---|---|
| `say -v NoSuchVoice` | exit 0, 108,948 bytes, the same bytes as `-v Yuna` | exit 0, 112,404 bytes, the same bytes as `-v Yuna` |
| `say` with no `-v` | 109,522 bytes, not Yuna | 120,560 bytes, not Yuna |
| `say -v yuna` | the same bytes as `-v Yuna` | |
| `say -v Eddy` | 4,800 bytes — an English voice reading Korean | |
| `say -v "Eddy (한국어(한국))"` | 147,268 bytes — the Korean voice | |

So the voice a missing name falls back to is not the one `say` uses when given
no name. `masc voice-verify --agent` refuses a mapped name that is not in
`say -v '?'` — see [Which voice a keeper speaks in](#which-voice-a-keeper-speaks-in).

Take the name from `say -v '?'`. Its columns are space-padded, and the locale
is not always two letters and two letters — `ar_001` is in the list.

**A wrong container is silent too.** `say` picks its encoder from the output
file name and has no MP3 encoder:

| Command | Result |
|---|---|
| `say -o clip.mp3 "..."` | **exits 0**, 16 bytes — an empty MP3 tag frame |
| `say -o clip.wav "..."` | exits 1, `Opening output file failed: fmt?` |
| `say --file-format=WAVE --data-format=LEI16@22050 -o clip.wav "..."` | 111KB of 16-bit mono WAVE |

masc names the container in the argv and writes `say` clips as `.wav`.
`masc voice-verify` refuses any clip below a believable size rather than
counting a 0 exit as success.

**A command that did not run says why.** For the two command kinds a
`refused` line names the reason:

| `command` points at | `voice-verify` reports |
|---|---|
| a name nothing installs | `… is not installed` |
| a file with no execute bit | `… could not start: spawn of "…" failed: Permission denied` |
| a program that ran and failed (`whisper_cli`) | `… exit <code>: <the end of its output>` |

A failure reports the **end** of the command's output: `whisper-cli` prints
nine lines about which Metal library it loaded before it names the model file
it could not open.

**whisper-cli does not refuse audio it cannot read.** For a container it does
not decode it prints `error: failed to read audio file` to stderr and exits 0
with nothing on stdout — the same answer as a recording of silence. The same
sentence, encoded eight ways, through whisper-cpp 1.9.2:

| Container | First bytes | whisper-cli |
|---|---|---|
| WAV | `RIFF…WAVE` | transcribes |
| FLAC | `fLaC` | transcribes |
| MP3, ID3-tagged | `ID3` | transcribes |
| MP3, from the first frame | `FF F3` | transcribes |
| WebM | `1A 45 DF A3` | exit 0, empty |
| Ogg Opus | `OggS` … `OpusHead` | exit 0, empty |
| AIFF-C | `FORM…AIFC` | exit 0, empty |
| M4A | `…ftyp` | exit 0, empty |

masc reads the first 36 bytes before running whisper-cli and refuses the four
it does not read, naming the container:

```
masc voice-verify --base-path ~/work --audio probe.webm
  whisper-local   whisper_cli   refused: whisper-cli reads WAV, FLAC or MP3, and this audio is WebM
```

A container whose first bytes are none of the eight — Ogg Vorbis, AAC — is
handed to whisper-cli, since none of those was measured.

## Configuration

One section in `runtime.toml`, read by `Voice_config`:

```toml
[voice.tts]             default_model, default_voice, agent_voices, endpoints
[voice.stt]             default_model, endpoints, send_on_stop
#   an endpoint may carry model = "..."; default_model answers for the rest
[voice.session]         endpoints          # realtime; empty unless configured
[voice.local_playback]  enabled, agents
[voice.capture]         calibration_seconds, trigger_margin_db, trailing_silence_seconds, speech_margin_db, noise_reduction
[voice.gate]            always_allow
```

### `[voice.stt] send_on_stop`

Whether ending a capture also sends what was heard, instead of leaving it in
the draft for the operator to press Enter on. It goes to the Keeper whose chat
was open when the recording started, together with what was typed in that
draft, as Enter does. Off by default: the draft is also where a spoken
half-sentence waits for typing, so sending without a confirmation step is
something to ask for.

A configuring surface can set it, which is the point of it living here:

```json
{"changes":[{"change":"set_send_on_stop","send":true}]}
```

through `POST /api/v1/voice/setup` — the same revision-guarded writer every
other voice change goes through. The TUI reads it when it starts.

`[voice.tts]` and `[voice.stt]` are optional. Absent, the speak and transcribe
paths refuse by name before any endpoint is asked. Every endpoint that is asked
for a model — every kind except `macos_say` — must have one: its own `model`, or
the section's `default_model` for the endpoints that name none. A section whose
endpoints without a model include both an address kind and `whisper_cli` has no
fallback that serves both, since one string cannot be a provider's model name
and a file path at once; each of those endpoints then names its own, and the
load fails as `stt.endpoints[<id>].model is required` until it does. An endpoint
left with no model at all fails the load naming the endpoint and the section.
`[voice.capture]` and `[voice.gate]` are read as strictly as an endpoint is: a
key the section does not know, or a value of the wrong type, fails the load
naming `capture.<key>` or `gate.<key>`, and an absent key takes the default.
For capture that is the measured value; for gate it is `always_allow = false`,
so every speak goes to the Gate: `auto_judge` allows it as a local output
without a judge turn, `manual` parks it for the operator. `[voice.gate]` names
no agent. One Keeper skips the Gate through its own `voice_always_allow`
(or `always_allow`) in its Keeper settings. Field errors name
`<section>.<key>`; a section that is not a table is named
`root.<section>`.

### A load failure is reported per call, not at boot

Nothing reads `[voice]` when the server starts. The first speak, transcribe or
capture after a change is what refuses, and each says so in its own words:

| Path | Refusal |
|---|---|
| speak, transcribe | `voice config load failed: <reason>` |
| capture (TUI Push-to-Talk, `keeper_voice_listen`) | `voice config is invalid, so no capture was started: <reason>` |
| `keeper_voice_speak` | `<reason>` itself, as the tool's error `message`, from the one read that decided the Gate route. The Gate is not asked to review a speak that cannot reach a provider |
| `GET /api/v1/voice/config` | 500 carrying the reason, at any time |

`<reason>` is the loader's sentence: the key, the type it wanted, and what it
got, as `capture.trigger_margin_db must be a number, got string: "6"`.

A reader that has a default to fall back on — the voice for a keeper, the
tuning, whether to play locally — falls back and logs
`<what> falling back: voice config is present but unusable: <reason>` on every
read. A workspace with no voice configuration at all logs nothing: that is not
a fault.

An endpoint declares a `kind`, and the kind decides the request that gets
built — not a string match on the URL:

| `kind` | TTS | STT | Auth |
|---|---|---|---|
| `elevenlabs_direct` | `POST <base>/text-to-speech/<voice_id>` | `POST <base>/speech-to-text` | `xi-api-key` |
| `openai_compat` | `POST <base>/audio/speech` | `POST <base>/audio/transcriptions` | `Authorization: Bearer`, omitted entirely when no `api_key_env` |
| `google_tts` | `POST https://texttospeech.googleapis.com/v1/text:synthesize` | — | Google login of this computer (`gcloud`) |
| `voice_mcp` | MCP tool call | — | — |
| `macos_say` | `say -v <voice> --file-format=WAVE --data-format=LEI16@22050 -o <clip>.wav -- <text>` | — | — |
| `whisper_cli` | — | `whisper-cli -m <model> -l auto -nt -f <audio>` | — |

The two command kinds take an optional `command` naming the executable and
refuse a `base_url`. `google_tts` refuses one too: it sends a Google login, and
that goes to Google's address only.

An address (`base_url`, `mcp_url`) starts with `http://` or `https://` and names
a host, without a user name. Any other text fails the load with the name of the
field. Plain `http://` is for a server on this computer or network: it sends the
key and the audio unencrypted.

`voice_tuning` (stability / similarity_boost / style) is ElevenLabs vocabulary
and is not sent to an `openai_compat` endpoint, which never asked for it.
A voice id is provider-specific in the same way, so the fallback chain resolves
the voice per endpoint rather than carrying the first endpoint's id onward.

### Google voices

A `google_tts` endpoint speaks through
[Google Cloud Text-to-Speech](https://docs.cloud.google.com/text-to-speech/docs).
It needs no address, key or model in the file:

```toml
[[voice.tts.endpoints]]
id = "google-chirp"
kind = "google_tts"
quota_project = "<google-cloud-project-id>"
default_voice = "ko-KR-Chirp3-HD-Charon"
timeout_seconds = 20.0

[voice.tts.endpoints.agent_voices]
"<keeper-name>" = "ko-KR-Chirp3-HD-Leda"
```

- The voice is Google's full name. Its first two parts are the language the
  request asks for, and the rest says which model speaks. A name without them,
  such as `Charon`, is refused before anything is sent.
- The request carries the Application Default Credentials of the computer the
  server runs on. Sign in once with `gcloud auth application-default login`, and
  enable the Text-to-Speech API in the project. The server keeps the token for
  up to 45 minutes and drops it when Google answers 401. After signing in as
  another account, restart the server or wait that long for the new one to be
  used.
- `quota_project` is the project the characters are billed to. Google asks for
  it when a person is signed in; a service account brings its own project, so it
  can be left out there. The signed-in account needs permission to use that
  project. Without the project or the permission, every clip fails with HTTP 403.
- Google's MP3 is
  [32 kbps](https://docs.cloud.google.com/text-to-speech/docs/reference/rest/v1/AudioEncoding).

`masc voice-verify` asks the endpoint for one short clip and prints what came
back. The radio reaches it through the `runtime` entry of a speaker's models.

### The endpoint list is a real fallback chain

The [speech pipeline](../lib/voice/voice_speak.ml) can try the next configured
endpoint after a provider error, including an invalid HTTP audio response.
If the server cannot write the request file before sending anything, it
can also try the next endpoint. A configured local command can still speak
in this case. `masc voice-render` uses only HTTP endpoints.
It stops on `clip_unavailable` when the server cannot store or read the
clip. Check free space and permissions before trying again. It also stops on
`Outcome_unknown` because a remote player may already have spoken the message.
The orders of models do not choose a voice: they say which model answers a
Keeper or one of MASC's own jobs ([Accounts, orders and models](guides/models.md)).

After a clip is synthesized, a disabled or failed local player ends that
attempt without contacting another TTS endpoint. Keeper speech reports
`synthesized` with `local_playback_status` set to `skipped` or `failed`.

Each transcription captures the enabled STT endpoint order and resolved models
once, then executes that snapshot. Keeper's attachment reader captures it before
checking its reading cache: a changed endpoint/model declaration gets a different
reader revision, and missing STT configuration cannot reuse an earlier reading.
HTTP requests still check account access and resolve credentials when sent.
Cached media readings match on attachment digest and reader declaration identity.

### HTTP speech responses

For the dashboard and `masc voice-render`, configure your HTTP TTS provider to
return **MP3**. The [bridge](../lib/voice_bridge_core/voice_bridge_transport.ml)
requires all three conditions for a successful download. Google sends its clip
inside JSON: the bridge takes the clip out first, and the size and the first
bytes are then checked the same way.

- The response has a 2xx status and a body larger than 100 bytes.
- `Content-Type` is an audio media type such as `audio/mpeg`, or
  `application/octet-stream`. Parameters are ignored. A missing header,
  `binary/octet-stream` and `application/json` all fail this check.
- The body starts with an `ID3` tag or an MPEG Layer III frame signature.
  The bridge checks the leading bytes. A truncated clip can still fail at playback.

If an OpenAI-compatible server returns WAV or Opus despite the requested
`response_format` of `mp3`, configure its encoder to produce MP3. Changing
only the response header leaves the recording in the wrong format. Local
speech commands such as `say` can still produce WAV.

The bridge can try another endpoint after rejecting a clip. If an invalid
response is the final failure, `masc voice-render` writes `invalid_audio`
to the requested status descriptor. The dashboard speech path tracks a
diagnostic for each failed attempt.

Check the provider's logs for its explanation of an HTTP rejection. The bridge
reports the status code and keeps the provider response body out of diagnostics.
For multi-channel radio broadcast voice synthesis, see the
[Radio Lane Add-on](../addons/radio/README.md).

### Transcribing a recording from a shell

```sh
masc voice-transcribe clip.mp3 --language ko --name '홍길동' --name '방송 이름'
# {"status":"transcribed","text":"...","language_code":"unknown",
#  "endpoint_id":"openai-transcribe","hints":"sent"}
```

The running server sends the file to the `[voice.stt]` endpoints in order, so
this needs a server and the local operator's session, and takes the same
containers the route does: WAV, FLAC, MP3, WebM, Ogg Opus and MP4.

`--language` and `--name` are hints for the transcriber, and each can be
repeated. An `openai_compat` endpoint whose model is `gpt-transcribe` is sent
them as `languages[]` and `keywords[]`. Any other model or kind is asked
without them, and the answer says `"hints":"not_taken"`. Without either option
the answer has no `hints`.

The server takes a request of up to `transport.max_body_bytes`, 20 MiB unless
it is changed: about 11 minutes of 16 kHz mono WAV. Send a longer recording as
MP3, or in parts. [How long one request may take](#how-long-one-request-may-take)
says when an endpoint that is still working on it is given up.

Measured 2026-12-25 by uploading to OpenAI directly, not with this command:
`gpt-transcribe` on the first ten minutes of one
podcast episode in each language (8.4 minutes for the Japanese one), once
without hints and once with the language and the names in the programme's own
description. An upload took 9 to 16 seconds.

| Recording | Names written right without hints | With hints |
|---|---|---|
| Korean, five speakers | 2 of 5 | 5 of 5 |
| French, the guest and the programme's title | 1 of 2 | 2 of 2 |
| English, one presenter named | 1 of 1 | 1 of 1 |
| Japanese, one speaker | 0 of 1 | 0 of 1: the sound was right and the characters were not |

A name in a transcript is not evidence of how the name is written.

When the transcription fails the exit status is 3 if the recording was not sent
to a transcription service, and 1 if it may have been: running the command again
can send it twice, and stderr says so. `--status-fd` gets a code for the reason;
`masc voice-transcribe --help` lists them. Interrupting the command does not
call back a recording the server has received. A mistake in the arguments ends
with 124, or 2 for an unusable `--status-fd`, and writes no code.

### How long one request may take

An endpoint's `timeout_seconds` ends one clip or one transcription there,
whether the endpoint answers over HTTP or by a command. An endpoint that names
none takes `[voice_bridge] http_request_timeout_sec`. A `voice_mcp` call that
names none waits five seconds.

### There is no retry count

No reader consumes one. `call_voice_mcp_endpoint` runs a single attempt, and
recovery is the endpoint chain. `max_retries` in an endpoint table is rejected
by the endpoint field whitelist: a key an endpoint does not know fails the
load, naming it.

## Local STT

Run `whisper-server` (from `whisper.cpp`) with `--inference-path /v1/audio/transcriptions` so `<base_url>/audio/transcriptions` matches the path `openai_compat` builds:

```sh
whisper-server --port 2022 --inference-path /v1/audio/transcriptions -l ko -m /path/to/ggml-model.bin
```

```toml
[[voice.stt.endpoints]]
id = "whisper-local"
kind = "openai_compat"
base_url = "http://127.0.0.1:2022/v1"
enabled = true
timeout_seconds = 60.0

[[voice.stt.endpoints]]
id = "elevenlabs-stt"     # fallback
```

Measured with `ggml-large-v3-turbo` on a real Korean utterance: **0.85 s**,
transcript correct. Give the whisper endpoint its own `model` — the path above
— and the hosted endpoint beside it keeps the model name it is asked for; the
section's `default_model` only answers for endpoints that name none.

The server holds its model resident for as long as it runs — **1.8 GB** for
large-v3-turbo — with no idle unload of the kind ollama does. Stop it when
speech is infrequent.

## Capture thresholds

`record_and_transcribe` decides where a recording starts and ends. sox only
records: it writes continuously, the level is read straight from the growing
file ten times a second, and one number drives the trigger, the end, and the
bar the operator watches.

Three measurements on one workstation (2026-09-03/04) fix the design:

| | |
|---|---|
| Noise floor, pass one | −37.2 dB |
| Noise floor, pass two, minutes later, same room | −26.3 dB |
| Peak across five probes of one idle room | moved 1.9x |
| RMS across the same probes | moved 1.2x |

The room moves by more than 10 dB, so the threshold follows the room rather
than a constant. Peak wanders on a room that has not changed, so the level is
RMS. And sox's own `silence` filter is not used: it writes nothing — not even a
WAV header — until its trigger fires, so there would be no level to show while
the operator waits.

| | |
|---|---|
| Level basis | RMS, over the newest 0.3 s |
| Poll interval | 0.1 s |
| Recorded format | 16 kHz, mono, **16-bit signed** — pinned, because sox picks 32-bit when it is not told |
| Room | the quietest reading during `calibration_seconds`, taken from the capture's own opening |

- **Trigger**: room + `trigger_margin_db`. Speech read 20 dB above the room on
  the same microphone, so this only has to clear the room.
- **End**: the level falls back under room + `speech_margin_db` and stays
  there for `trailing_silence_seconds`. A shorter pause is inside a sentence.
- **Gate**: a capture in which no reading ever cleared the trigger is not sent.
  It says so in the transcript, with the room it measured and the level speech
  had to clear -- an empty draft looks the same whether the microphone heard
  nothing, the room sat above the threshold, or the transcriber failed, and
  those two numbers are what separates them.
- All four are `[voice.capture]` keys in `runtime.toml`.

Stopping the recording is a cancel. The cancelled spawn sends sox `SIGTERM`,
then waits for sox to close its pipes — up to
`Process_eio.child_exit_grace_seconds` (2 s) — and only then lets `SIGKILL`
follow. sox flushes and closes the WAV on `SIGTERM`, writing the length into
the header. The wait is what keeps the tail: a `SIGKILL` in the same instant
as the `SIGTERM` loses about one stdio buffer, a quarter second of a
two-second recording (measured 2026-09-04). That the recording read back is
the whole capture with the wait in place has not been measured on a live
microphone.

`Esc` pays the same wait although the recording is deleted right after:
`Process_eio` stops a cancelled spawn one way, and a kill that skips the grace
is not a path it offers.

### Why the gate exists

Whisper answers silence with a sentence. Three captures of an empty room, sent
to the local endpoint, returned `"감사합니다."`, `"감사합니다."` and `"네"` —
fluent Korean for an operator who said nothing. The only previous guard was
`st_size > 100`, and a capture that ran to its timeout on room tone is large,
so size cannot tell the two apart.

The refusal has to happen before the endpoint chain: once audio reaches an STT
endpoint, a hallucinated transcript is indistinguishable from a real one.

### Device timings

| | |
|---|---|
| `rec` open overhead, warm | 0.5–0.8 s |
| `rec` open overhead, first call after idle | ~2.5 s |
| Trailing-silence wait | 2.0 s |
| Local transcription | 0.85 s |

A level meter therefore reads the recording as it grows rather than opening a
second capture device. `Voice_pcm.tail_rms` reads the samples directly — sox
cannot answer this, because `stat` on a file whose header carries no length
fails and `trim -0.4` needs a length that header does not yet have. Reading
the bytes also keeps a subprocess out of a loop that runs ten times a second;
it agrees with sox to six decimal places on a finished file.

### What a capture answers

Every capture — Push-to-Talk in the TUI and `keeper_voice_listen` — returns one
JSON object whose `status` is one of three words, spelled in
`Voice_bridge.capture_status` and read back by `capture_outcome_of_json`:

| `status` | `text` | `message` |
|---|---|---|
| `transcribed` | the transcript, with `endpoint_id` naming the endpoint that answered; empty when it answered with nothing | — |
| `no_audio` | `""` | why nothing was sent: the room level and the level speech had to clear, when they were measured, or that the recorder produced no audio |
| `discarded` | `""` | the operator discarded a recording that had speech in it |

`/api/v1/voice/transcribe` takes audio it did not record and answers only
`transcribed`. A reader that meets any other word, or no `status` at all, has
a result the bridge did not write, and says so rather than reading it as a
silence.

## TUI

Push-to-Talk keys and playback are in
[TUI-GUIDE.md](TUI-GUIDE.md#themes-language-and-voice).

## External devices

Any device that can make two HTTP calls can send speech to a keeper and read
its answer. Hearing the answer is a third call, and only when the keeper spoke
— see [Talking to a Keeper, measured](#talking-to-a-keeper-measured).

```sh
# MASC, BASE and admin_curl as in docs/guides/sign-in.md (Scripts and curl)

# 1. audio in, text out
admin_curl -X POST "$MASC/api/v1/voice/transcribe" \
  -H 'Content-Type: audio/wav' \
  --data-binary @utterance.wav
# {"status":"transcribed","text":"...","endpoint_id":"whisper-local"}

# 2. text to a keeper
admin_curl -X POST "$MASC/api/v1/keepers/chat/stream" \
  -H 'Content-Type: application/json' \
  -d '{"request_id":"<uuid>","name":"sangsu","message":"<the text>"}'
# 200, then an SSE stream: RUN_STARTED (the acceptance in metadata.masc),
# masc.KEEPER_TURN_STARTED, ..., RUN_FINISHED or RUN_ERROR
```

Notes that cost time to rediscover:

- The audio goes in the **raw body**, not as multipart. `Content-Type` names
  the format.
- The keeper field is `name`, not `keeper_name`.
- `request_id` is **required**; omitting it returns 400.
- `/transcribe` is admin-gated. `/api/v1/voice/audio/<token>` is not — that
  token is a capability, which is why TTS clips can be fetched by a browser.
- The transcribe response names `endpoint_id`, so it is visible whether a call
  was served locally or fell back.

## Checking that voice actually answers

If voice behaves oddly, read `GET /api/v1/voice/config` first: it is the one
surface that tells "not configured" from "configured and broken", and it
answers 500 with the loader's reason at any time.

`GET /api/v1/voice/config` says whether the configuration loads. It does not say
whether any endpoint responds, and the fallback chain hides the difference: it
stops at the first endpoint that answers, so a chain that works says nothing
about the endpoints behind it. A dead fallback looks exactly like a healthy one
until the endpoint in front of it goes away.

`masc voice-verify` asks every endpoint separately and reports each.

```sh
masc voice-verify                          # TTS only
masc voice-verify --audio utterance.wav    # TTS and STT
masc voice-verify --json                   # one JSON object instead of the report
masc voice-verify --message "확인합니다"     # say it in the language you actually use
masc voice-verify --base-path ~/work       # a workspace other than the recorded default
```

Exit status is 0 when at least one endpoint answered, 1 when none did. A
configuration that does not load is reported as the loader's own sentence, the
same one the speak and transcribe paths would have refused with.

`command` and `api_key_env` are accepted only from a workspace you named, with
`--base-path` or as the recorded default. When the settings come from the
current directory alone, an endpoint that sets either one is refused before the
probe. So is an `elevenlabs_direct` endpoint, which uses `ELEVENLABS_API_KEY`
without naming it, and a `google_tts` one, which sends the Google login. Select the workspace with `--base-path` or
record it as the default. If the settings are outside that workspace, put them
in its `runtime.toml` under `[voice]`.

Each TTS probe is a real synthesis request. On a metered provider that costs
what one short sentence costs; the audio is discarded once its size is counted.

A `voice_mcp` endpoint is asked through its `agent_speak` tool, the call a
keeper turn makes, so the sentence is played wherever that MCP server plays
audio. The tool hands back no file, and its answer reads
`agent_speak answered in "<voice>"` without a byte count.

### Making an utterance to probe STT with

macOS ships a Korean voice, so no recording is needed:

```sh
say -v Yuna "음성 연결을 확인합니다" -o probe.aiff
afconvert -f WAVE -d LEI16@16000 -c 1 probe.aiff probe.wav
masc voice-verify --audio probe.wav
```

16 kHz mono 16-bit is what the capture path records and what whisper.cpp wants.

### What a working workstation answered

Measured 2026-09-12 on one workstation (M3 Max, macOS) with a local whisper
server running:

```
tts
  elevenlabs-direct      elevenlabs_direct  answered: 24285 bytes of audio

stt  (probe.wav)
  whisper-local          openai_compat      answered: heard 음성 연결을 확인합니다.
  elevenlabs-stt         elevenlabs_direct  answered: heard 음성 연결을 확인합니다.
```

Both STT endpoints transcribed the Korean correctly. That agreement is the thing
worth having before trusting a chain — the local endpoint and the hosted one
heard the same sentence, so a failover between them does not change what a
keeper receives.

### Reading the report

| Word | Means |
|---|---|
| `answered` | the endpoint was reached and did the work |
| `refused` | the endpoint said no, in its own words rather than a summary |
| `not asked` | disabled in the configuration, or a kind that does not do this |

An empty transcript reads as `answered: reached, and heard nothing in the audio`
rather than as a refusal. The endpoint was there and the audio had nothing in
it, and those two are exactly what an empty composer draft cannot tell apart on
its own.

`voice_mcp` endpoints are `not asked` for transcription: that kind synthesizes
through an MCP tool call and has no transcribe path, as the kind table above
says.

### Setting voice up over HTTP, measured end to end

Run on this machine 2026-09-13 (macOS 26, M3 Max) against a scratch workspace,
every line below copied from the terminal. That run sent a bearer token,
which the server refuses now; send the same requests with `admin_curl` from
[Signing in](guides/sign-in.md#scripts-and-curl):

```sh
MASC=http://127.0.0.1:8971
```

**1 — what is configured now.** A fresh workspace has nothing:

```
GET /api/v1/voice/setup
{"revision":"623b8dbc…","tts":null,"stt":null,"session":null,
 "capture":null,"local_playback":null,"gate":null}
```

**2 — which voices this machine has**, asked before anything is written:

```
POST /api/v1/voice/voices   {"kind":"macos_say"}
→ 184 rows, 9 of them ko_KR
  {"id":"Eddy (한국어(한국))","name":"Eddy (한국어(한국))","language":"ko_KR"}
```

**3 — turn speaking on.** The revision from step 1 goes back as
`expected_revision`, so a second writer cannot be overwritten:

```json
{"expected_revision":"623b8dbc…",
 "changes":[{"change":"put_endpoint","section":"tts",
             "endpoint":{"id":"macos-say","kind":"macos_say"}},
            {"change":"set_tts_default_voice","voice":"Yuna"}]}
```
```
POST /api/v1/voice/setup
→ {"applied":true,"revision":"436a6857…"}
```

No `default_model` anywhere, and the section loads.

**4 — make it speak, for real:**

```
POST /api/v1/voice/probe/tts   {"message":"음성 연결을 확인합니다"}
→ {"endpoints":[{"endpoint_id":"macos-say","kind":"macos_say",
                 "state":"answered","detail":"79758 bytes of audio"}]}
   2.4s wall
```

**5 — turn listening on and make it hear:**

```json
{"changes":[{"change":"put_endpoint","section":"stt",
             "endpoint":{"id":"whisper-local","kind":"whisper_cli"}},
            {"change":"set_default_model","section":"stt",
             "model":"~/models/whisper/ggml-large-v3-turbo.bin"}]}
```
```
POST /api/v1/voice/probe/stt   (raw wav body)
→ {"endpoints":[{"endpoint_id":"whisper-local","kind":"whisper_cli",
                 "state":"answered","detail":"heard 오늘 음성 설정을 마쳤습니다."}]}
   3.1s wall
```

The transcript is the sentence that was spoken, word for word.

Both probe routes answer over HTTP/1.1 and over h2c, because the HTTP/2
gateway carries them too. `curl` speaks HTTP/1.1 unless told otherwise, so the
commands above reach the HTTP/1.1 router. The rest of `/api/v1/voice` is
HTTP/1.1 only — `/voice/transcribe` and `/voice/audio/<token>` return 404 to an
h2c client, which #35592 tracks.

**What the public config then says.** `GET /api/v1/voice/config` needs no
token and carries no model where none was named:

```json
{"status":"ok",
 "tts":{"default_model":null,"default_voice":"Yuna",
        "available_voices":["Yuna"],"available_models":[], …},
 "stt":{"default_model":"…/ggml-large-v3-turbo.bin", …}}
```

`null` and `[]`, not `""` and `[""]` — a model named `""` would read as a
model that exists.

### The clip is served as whatever it is

`GET /api/v1/voice/audio/<token>` needs no bearer token — the 128-bit
filename is the capability, because a browser's `<audio>` element cannot put
a header on its request. What it answers is the format that is on disk, not a
fixed one. Both clips planted by hand and fetched, 2026-09-13:

| On disk | Answer |
|---|---|
| `<token>.wav` (a real `say` clip) | `200`, `content-type: audio/wav`, `content-length: 77580` |
| `<token>.mp3` | `200`, `content-type: audio/mpeg` |
| a token nobody wrote | `404` |
| `not-a-token` | `400` |

### The chat line names the same type

A keeper's spoken reply is appended to its chat with an `audio` record, and
that record's `mime` is the type the clip route serves for the same file —
`audio/wav` for a `say` clip, `audio/mpeg` for an HTTP provider's:

```json
{ "audio": { "token": "9f3c…", "audio_url": "/api/v1/voice/audio/9f3c…",
             "mime": "audio/wav" } }
```

The dashboard's `<audio>` element plays from the route and does not read the
field; the field is what the chat history and the SSE payload carry to
anything that reads them instead of fetching. A synthesized file under a
container masc does not write is announced as no clip, with a line in the log,
and the reply is kept as text.

### Speaking to a keeper, not just probing it

`POST /api/v1/voice/transcribe` — the route a browser capture goes through —
transcribes with the same endpoint kinds `voice-verify` probes, the command
kinds included. On a workspace whose only STT endpoint is `whisper_cli`, with
the same `probe.wav`:

```
POST /api/v1/voice/transcribe   (raw wav body)
→ {"status":"transcribed","text":"오늘 음성 설정을 마쳤습니다.",
   "language_code":"unknown","endpoint_id":"whisper-local"}
   6.9s wall
```

`language_code` is `unknown` because the command answers with its transcript
and no such field. whisper-cli detects the language (`-l auto`) but reports it
on its own stderr, not on the wire. A caller that names a language is answered
with that name.

In Keeper Chat, select `마이크` and grant microphone access if prompted.
Select `녹음 완료` to put the transcript in the editable draft, then send
the message when ready. `취소` discards the operation. Select `음성 파일 전사`
to transcribe a saved recording. Mic recording stops at the duration that
fits within the default HTTP request size (20 MiB).

The dashboard microphone uploads WAV. `MediaRecorder` records WebM in
Chromium, which whisper-cli does not read, so `voice-wav.ts` decodes the
recording with the browser's own decoder at 16 kHz, mixes it to mono and
uploads 16-bit PCM — the format the TUI records. Measured in headless
Chromium 149, with a synthesized sentence as the fake microphone and a
`whisper_cli`-only workspace:

| What was posted | Size | Answer |
|---|---|---|
| the recording as `MediaRecorder` made it (`audio/webm;codecs=opus`, 2.5s) | 39,902 bytes | `400 … whisper-cli reads WAV, FLAC or MP3, and this audio is WebM` |
| the same recording after `recordingToWav`, 22ms in the page | 78,764 bytes | `200 {"status":"transcribed","text":"오늘 음성 설정을 마쳤습니다.", …}` in 2.0s |
| the source file the fake microphone played | — | the same text |

A recording the browser cannot decode produces an error beside the microphone
control without an upload. The upload is 32KB per second whatever is said,
twice the WebM in the measurement above.

An earlier dashboard used different controls for the same audio path. Headless Chromium 149 opened
`/dashboard?agent=admin&token=…#keepers?keeper=imp` on that workspace, with
`question.wav` (4.8s) as the fake microphone.

| Step | What the page did |
|---|---|
| the composer's `음성으로 입력` button, 0.6s after load | showed a recording bar with a `완료` button |
| `완료` after 5.5s | `POST /api/v1/voice/transcribe` with `content-type: audio/wav` → `200 transcribed` |
| 2.8s after `완료` | a `받아쓰기` card above the composer holding the transcript |

The transcript was `안녕하세요 한 문장으로 자기소개 를 해주세요 안녕하세요 한 문장으로 자기`:
Chromium loops a fake microphone file, so 5.5s of recording held the 4.8s
sentence and the start of it again. The card is a draft. Nothing is sent to
the keeper until `전송`.

### What each route refuses, measured

| Request | Answer |
|---|---|
| `voices` with no bearer token | `401` |
| `voices` with `{"kind":"kokoro"}` | `400` — the kind is quoted back with the five that exist |
| `probe/tts` with `{}` | `400 a probe needs a non-empty "message" …` |
| `probe/stt` with an empty body | `400` |

Every one of them is a sentence rather than a shape, and none of them is an
empty success: a probe of the empty sentence and a transcript of silence are
both answers a reader would believe.

The audio goes in the **raw body**, not as multipart — the same as
`/voice/transcribe`, and the same trap that costs time to rediscover.

`state` is one of `answered`, `refused`, `skipped`. A reader that meets a
fourth has a result this path did not write, and should say so rather than
treating it as a success.

Both probe routes and the catalogue are `CanAdmin`, for the reason
`/voice/transcribe` is: a TTS probe synthesizes for real, and on a metered
provider that spends a credit. The catalogue reaches a provider with the
operator's credential. Only `GET /api/v1/voice/config` and the clip URL are
open, and the clip URL is a 128-bit unguessable token.

A catalogue request carries the kind and, at most, the **name** of the
variable holding the provider's key — never a value, because `runtime.toml`
is committed. It carries no address and no command path: a route cannot check
where one points, so the read uses the kind's own destination.

### What a setup save does

The save carries the revision that was read. A save decided on a revision the
file has since left is refused (409) rather than overwriting that writer.

Where the voice lands depends on what the section already holds. A voice name is
provider vocabulary -- `say` takes `Yuna`, ElevenLabs a 20-character id -- so it
becomes `[voice.tts] default_voice` only when every endpoint already there
shares this one's kind. Beside another kind it goes on the endpoint instead,
which leaves the existing default readable by the endpoints that fall back to
it. An endpoint keeper mapping under `voice.tts.endpoints.agent_voices`
overrides that endpoint default (see "Which voice a keeper speaks in" above).

### What it will not do

A setup save does not install or start anything. It registers an address; for
a command kind it registers the name. Starting a
local STT/TTS server remains an external step using that server's own command.

### Verification and voice bridge checks

- Wizard question order and `[voice]` TOML save/load round-trips are covered by `test/voice_wizard/test_voice_wizard.ml`, `test/voice_setup/test_voice_setup.ml`, and `test/voice_setup_routes/test_voice_setup_routes.ml`.
- `test/test_voice_bridge_watched_work.ml` distinguishes an answer received at the deadline from a timeout with no answer.
- `test/test_runtime_setting_set.ml` saves and reads separate timeouts for the HTTP request and the local test tone.

