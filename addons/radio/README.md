# Radio Lane Add-on

A single, station-agnostic, multi-channel live broadcast engine for MASC.

MASC ships the transmission engine—never a specific station. Station identity,
multi-channel schedules, hosts, panelists, voice IDs, station spots, and seed
libraries live in an external operator data directory (`--data-dir`) and connect
to participating Keepers through Patchbay cables.

## Key Capabilities

- **Multi-channel concurrent broadcasting**: Define one or many `[[channels]]`
  in external `station.toml`, or open/close pop-up channels at runtime via
  `scripts/radio-ctl.py open-channel` / `close-channel`.
- **Cross-channel conflict guards**: Configuration validation rejects scheduling
  the same Keeper as simultaneous main host on two channels at the same hour,
  and automatically excludes a Keeper actively hosting another channel from
  being invited as a panelist elsewhere during that hour.
- **Dynamic live track search (`radio_search`)**: Hosts discover and verify
  tracks in real time (YouTube official channels, local audio directory, or
  Spotify URIs) into a shared station catalog while keeping playout queues,
  listener requests, reactions, and `recently_played` deduplication per-channel.
- **Multi-turn host ↔ panelist conversations**: Hosts can invite available
  panel Keepers (`ask_guest`, `question`, `thread_id`) for multi-turn banter
  before deciding when to play music.
- **Voice synthesis fallback chain**: ElevenLabs API → local Supertonic ONNX
  (`say_live.py`) → macOS `say` (via stdin) + `ffmpeg`.
- **Embedded multi-channel web receiver**: Optional HTTP listener serving a
  station-agnostic web player with a top FM frequency channel bar (`?ch=<id>`),
  Web Audio `AnalyserNode` live VU volume meter & gain control, synchronized
  YouTube playback, live song discovery, requests, and reactions.

## External Data Directory Layout

Create an owner-only directory (`chmod 700 /path/to/radio-data`) containing:

- `station.toml` (`chmod 600`): Station metadata, participant roster, and
  `[[channels]]` schedules (hot-reloaded fail-closed on edit).
- `voices.json` (`chmod 600`, optional): Mapping of Keeper handles / `"station"`
  to ElevenLabs voice IDs.
- `spots.json` (`chmod 600`, optional): Short station bumpers / fictional spots
  for idle-air fallback.
- `library.json` (`chmod 600`, optional): Initial seed YouTube tracks imported
  into the shared catalog.

### Example `station.toml`

```toml
[station]
name = "Example FM"
motto = "Two signals, one engine"
timezone = "UTC"
language = "en"
country = "US"
pre_break_seconds = 180
idle_spot_delay_seconds = 12
max_consecutive_spots = 3

[participants]
hosts = ["host-a", "host-b"]
panelists = ["host-b", "guest-c"]

[participants.credits]
host-a = "DJ Alpha"
host-b = "DJ Beta"
guest-c = "Guest Charlie"

[[channels]]
id = "main"
name = "Main Channel"
frequency = "FM 91.9"
default_host = "host-a"

  [[channels.shows]]
  start_hour = 0
  end_hour = 24
  title = "All-Day Stream"
  host = "host-a"
  concept = "Continuous curated music and conversation"
  panelists = ["host-b", "guest-c"]

[[channels]]
id = "cinema"
name = "Cinema Wave"
frequency = "FM 98.5"

  [[channels.shows]]
  start_hour = 16
  end_hour = 18
  title = "Afternoon Film Scores"
  host = "host-b"
  concept = "Soundtracks and cinema stories"
  panelists = ["guest-c"]
```

## Installation & Patchbay Wiring

Provision the Lane Add-on package, webhook signing keys, declaration, and
Patchbay cables from your external data directory:

```bash
python3 scripts/install-radio.py \
  --base-path /path/to/masc-workspace \
  --masc-port 8935 \
  --data-dir /path/to/radio-data \
  --web-port 19424 \
  --local-port 19425 \
  --origin https://radio.example.org \
  --python /path/to/web-venv/bin/python \
  --ffmpeg /opt/homebrew/bin/ffmpeg \
  --elevenlabs-key-file /path/to/radio-data/elevenlabs.key
```

Every host receives a `mic-<handle>` wake cable (`wake = "now"`), every
panelist receives a `panel-<handle>` wake cable (`wake = "now"`), and listener
requests arrive via `requests` (`wake = "carry"`). Adding shows or rotating
channels among already-wired Keepers requires no reinstall—just edit
`station.toml` or run `scripts/radio-ctl.py reload`.

## Operator CLI (`scripts/radio-ctl.py`)

```bash
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 status
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 reload
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 open-channel \
  --channel-id jazz-night --name "Jazz Night" --frequency "FM 104.3" \
  --host guest-c --title "Late Jazz" --start-hour 21 --end-hour 24
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 close-channel --channel-id jazz-night
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 skip --channel main
```
