# signal_triggers golden vectors

`test/test_signal_triggers_wire.ml` checks `lib/signal_triggers` against
these files. Python wrote them from the signal-triggers bridge at masc
commit `19b2885f399` (`origin/main` on 2026-12-19). `bridge.py`,
`detectors.py` and `hub.py` last changed in `37eae8724d6`.

- `build_request.json`: `MascWebhookSender.build_request` for all 11
  protocols and five payloads, with the delivery id
  `sig-0123456789abcdef` and `time.time` fixed at `1765432110.987654`.
- `strict_json.json`: `strict_json_loads` inputs it accepts (with what
  `json.dumps(..., separators=(",", ":"), allow_nan=False)` writes back),
  inputs it refuses, and inputs Python accepted that OCaml refuses on
  purpose (`differ`, with the reason).
- `isoformat.json`: `datetime.fromtimestamp(t, timezone.utc).isoformat()`,
  `null` where Python raises.
- `names.json`: `ALL_SIGNAL_KINDS`, `INBOUND_BRIDGE_PROTOCOLS` and
  `GITHUB_EVENT`.

The generator is not kept in the repository; its source is in the body of
PR #60817. It imported the three files from a folder holding them as they
were at that commit:

```sh
git show 19b2885f399:addons/signal-triggers/bridge.py > SRC/bridge.py   # also detectors.py, hub.py
python3 -I gen_signal_goldens.py SRC test/fixtures/signal_triggers
```

Python 3.14.4 wrote them. The Python bridge is deleted in layer 6l; the
files stay as the record of what it sent.

## Codecs

`test/test_signal_triggers_codecs.ml` checks the codecs of
`lib/signal_triggers` against these files, written from `detectors.py` and
`bridge.py` at the same commit, `19b2885f399`, by Python 3.14.4.

- `wol.json`: `detect_wol_magic_packet` and `build_wol_magic_packet`.
- `osc.json`: `decode_osc_packet` (messages, or the refusal's reason) and
  `encode_osc_packet`.
- `udp.json`: `decode_udp_payload`, and the signal `UdpTriggerListener.serve`
  emitted for one datagram, plain and with `--osc-only` and a prefix.
- `call.json`: `parse_call_webhook_payload`, and the `call_poke` signal a
  real `HttpCallPokeListener` on loopback emitted for raw requests.
- `knock.json`: the knock protocol name, `PortKnockTracker` (refusals, and
  `record_knock` over runs of knocks), `_looks_like_browser_probe`, and the
  `port_knock` signal `_record_and_emit` emitted.
- `midi.json`: `decode_midi_bytes`, `encode_midi_message`, the filter
  refusals of `MidiUdpTriggerListener`, and the `midi` signal its `serve`
  emitted.
- `cron.json`: `parse_cron_expression` (the sets, the wildcards, and
  `matches` at each of the fixed local times), its refusals, and which
  local times a `datetime` holds.
- `cron_pulse.json`: the emits and waits of `run_cron_pulse_watcher` with a
  fake clock that moves only when it waits or emits. Equal waits in a row
  are one `["wait", step, count]`.

A refusal names its reason by the fixed text of Python's `ValueError`;
a refused OSC type tag also names the tag. A cron refusal without a
reason came from `int()` where OCaml names the cron check.
`differ` lists what OCaml does on purpose unlike Python, with the reason.
The listeners ran with a rate limiter that always allows, the peer
`127.0.0.1:50000`, and `trigger_kind` and `observed_at` taken out.

The generator is not kept in the repository; its source is in the body of
the PR that added these files. It ran as the one above did:

```sh
python3 -I gen_codec_goldens.py SRC test/fixtures/signal_triggers
```

## Streams and tone

`test/test_signal_triggers_streams.ml` and
`test/test_signal_triggers_tone.ml` check the stream codecs and the tone
detector of `lib/signal_triggers` against these files, written from
`detectors.py` and `bridge.py` at the same commit, `19b2885f399`, by
Python 3.14.4.

- `websocket.json`: `ws_accept_key`, `ws_encode_frame` with a fixed mask
  (on the row's `payload` when it has one), `ws_decode_frame` on whole
  and cut frames (the bytes it used, or how many it asked for before the
  input ran out), and runs of the real
  `WebSocketTriggerListener._handle_client` over a fake socket: the replies
  it sent, the signals it emitted, how often it asked the rate limiter,
  and the `violation` or `refused` frame OCaml ends the connection on
  where Python broke out of its loop. Such a run's replies end with
  OCaml's close frame; `python_replies` holds Python's.
- `mqtt.json`: the remaining length both ways, the subscriber's read of a
  packet (every prefix of a few packets included),
  `validate_mqtt_topic_filter` and `mqtt_topic_matches` (`filters` and
  `matches`, which `Signal_mqtt_topic` answers), the CONNECT,
  SUBSCRIBE, PUBLISH at QoS 0, PINGREQ and DISCONNECT encoders,
  `mqtt_decode_publish` (`publish_decode`, read by OCaml's `receive`),
  and runs of the real
  `run_mqtt_subscriber` over one fake connection: the packets it sent,
  the signals it emitted and the error it reconnected on. `uuid4` was
  fixed, so the client id is `masc-sig-0123456789`.
- `sse.json`: `SseEventParser.feed_line` over lines, `_SseLineDecoder.feed`
  over chunks (the events, the last event id and the retry delay after
  each), and `run_sse_subscriber` against a loopback server with four
  event filters. The port in the URL is written `PORT`.
- `tone.json`: the DTMF keys, `synthesize_dtmf_pcm16` (the test keeps a
  copy: no bridge path called it), `pcm16_to_floats`,
  the mean square, `rms_dbfs` and `goertzel_power` as hex floats,
  `GoertzelFrequencyDetector.analyze_pcm16` for 16 detectors over 55
  frames and for peaks set on a frame's exact level and the floats beside
  it, CPython's `sum` of squares over floats no frame holds, the
  detectors OCaml refuses (the reason, and what Python did with them),
  the frame size per sample rate, and runs of `run_audio_frequency_watcher`
  over a byte stream with a fixed clock.

Long bytes are kept short: a frame or packet past 300 bytes as its first
14 bytes, its length and its SHA-256; a repeated byte as `[byte, count]`;
a frame of the listener runs past 300 bytes as `[opcode, fin, size]` of
the generator's payload; JSON past 2,000 bytes as its SHA-256 and length.
Equal items in a row are one `[item, count]`. Audio frames are recipes
(`dtmf`, `sine`, `noise`, `silence`, `fill`, `mix`, `cut`, `hex`) that the
test rebuilds; each recipe gives the same samples with `sin` one ulp off.
Four `synth` rows at 2^40 Hz put a sample exactly half-way between two
integers; their angles are below 2^-26, where a correctly rounded `sin`
returns its argument, as glibc's and macOS's do.

The files hold OCaml's result. Where OCaml differs from Python on
purpose, Python's own result is next to it as `python`:

- Python read JSON that it could not write back: `1e400` became `inf`,
  and a `\u` escape could leave a surrogate unpaired. OCaml reads such
  text as text; the generator ran the bridge with `strict_json_loads`
  refusing those values.
- An SSE `id` line becomes the last event id when its event is
  dispatched (WHATWG). Python set it on the line. The generator gives
  OCaml's value as Python's as of the last blank line. `chunk_differ`
  holds streams that end inside an event.
- An empty SSE `id` is no id: OCaml's last event id is then null and so
  is the event's `id`, where Python kept `""`. Python and WHATWG sent no
  `Last-Event-ID` for it either.
- `line_differ` and `chunk_differ` hold a `retry` of more than 4,300
  digits, where Python's `int()` raised and OCaml takes the number.
- OCaml's WebSocket encoder refuses the frames a peer must fail on
  (`refused` in `encode`): a continuation with FIN set, a control frame
  past 125 bytes, text that is not UTF-8, and a close body of one byte,
  with a code a peer may not send, or with a reason that is not UTF-8.
- OCaml ends a WebSocket connection on a text message that is not UTF-8
  and on a close frame with a one-byte body, a code a peer may not send
  or a reason that is not UTF-8 (`run_differ`). Before it ends a
  connection on a violation or on a frame its decoder refused, it sends
  a close frame (RFC 6455 7.1.7): status 1007 for text or a close reason
  that is not UTF-8, 1009 for a frame or message past the limit, 1002
  otherwise. Python answered a bad close frame with an empty close
  (`8800`) and sent nothing for the others.
- MQTT: OCaml refuses U+0000 in a client id or user name, a
  filter that is not UTF-8 or past 65,535 bytes where Python's encoder
  failed later, DUP on a QoS 0 publish, flags in CONNACK's reserved bits,
  Session Present after a clean-session CONNECT, a grant above the QoS 0
  the subscriber asked for, any publish above QoS 0 before its packet id
  is read, packet types a broker never sends, and a fixed header other
  than the type's: flags 0010 for PUBREL and 0000 for the rest, a body
  of 2 bytes for CONNACK, PUBACK, PUBREC, PUBREL, PUBCOMP and UNSUBACK
  and of none for PINGRESP (`run_differ`, reasons `<type>_flags` and
  `<type>_length`). OCaml writes PUBLISH at QoS 0 only, the QoS
  `send_mqtt` used.
- Tone: OCaml refuses a detector with nothing to detect, a target or
  peak that can never make a hit, and DTMF at 3,266 Hz or less, where
  the samples cannot hold 1633 Hz: keys A to D are lost or read as
  another key of their row (`refused`, with what Python did).

A `run_differ` row's run is Python's on the frames or packets before the
one OCaml refuses, with OCaml's reason; a WebSocket run then ends with
OCaml's close frame. For MQTT the refused packet and
the rest were swapped for one Python refuses at the same point without a
reply; `python` holds what Python did with the whole script.

`cos`, `sin` and `log10` come from the C library. Each `analyze` row says
whether its hit stays the same with `cos` and `log10` up to four ulps off
(`stable`). The test compares the raw floats bit for bit, and every hit,
when this machine's `cos` and `log10` give the recorded values on the
recorded inputs (the `dsp` rows, and in `coefficients` every Goertzel
coefficient a detector computes); otherwise the floats within 1e-9 and
only the stable hits.

`product` in `signal_tone.ml` rounds each product on its own, as Python
did. ocamlopt on arm64 would otherwise fuse `a +. b *. c` into one
multiply-add. Only the bit-for-bit comparison sees the difference, and
it runs only where the libm matches. CI runs on x86_64 Linux, where
OCaml never fuses: CI passes with `product` removed. A run on arm64
macOS, whose libm matched when the files were written, fails without
it.

The generator is not kept in the repository. It is too long for a PR
body, so its source is in two comments on the PR that added these
files. It ran as the ones above did:

```sh
python3 -I gen_stream_goldens.py SRC test/fixtures/signal_triggers
```

## OS readers

`test/test_signal_triggers_os.ml` and `test/test_signal_triggers_fs.ml`
check the readers and diffs of `lib/signal_triggers` that take a
command's output, a directory listing or a poll. Python 3.14.4 wrote
these files from `detectors.py`, `bridge.py` and `watchers.py` at the
same commit, `19b2885f399`; `watchers.py` last changed in `c4e91c6c36b`.

- `wifi.json`: `parse_macos_wifi_ssid` (`macos`),
  `parse_linux_wifi_ssid(..., nmcli=True)` (`nmcli`), and
  `_probe_wifi_ssid` itself with its commands answered by a mock: on
  macOS from `networksetup` and `ipconfig getsummary` output, with
  whether it ran the second (`airport`), and on Linux from
  `iwgetid -r` output (`iwgetid`).
- `device.json`: `parse_macos_bluetooth_json`,
  `parse_macos_thunderbolt_usb_json`, `parse_linux_bluetoothctl` and
  `parse_linux_lsusb`, each as the signals `diff_device_sets` gives
  against no devices; and `diffs`, runs of `run_device_watcher` between
  two of those rows (`previous` and `current` are row numbers) with a
  name filter.
- `git.json`: `probe_git_repo` over the outputs and exit codes of its
  four git commands (`probe`), and `run_git_watcher` between two states
  (`diffs`).
- `process.json`: `parse_ps_output` with a filter and pids to leave out
  (`parse`), and `run_process_watcher` between two outputs (`diffs`).
- `power.json`: `parse_macos_pmset_batt` (`pmset`),
  `parse_linux_power_supply` over a stand-in for
  `/sys/class/power_supply` (`supplies`, each file as its bytes or
  absent), `run_power_battery_watcher` over a run of `pmset` texts with a
  threshold (`watch`), and the thresholds it refuses.
- `http_poll.json`: `run_http_poll_watcher` over runs of
  `HttpPollState`s (`diffs`; a body is a list of numbers into
  `chunks`), and SHA-256 over bodies cut into chunks (`bodies`). A
  refused response's row holds its status only: Python's state also
  kept its headers, which no signal names.
- `fs.json`: `validate_fs_glob_pattern` (`globs`),
  `scan_directory_snapshot` over real directories (`trees` holds each
  tree once; a `scans` row names one by number), one name alone in a
  directory against one pattern part (`matches`), and runs of
  `run_fs_watcher` that change a tree once (`diffs`).

Command output is `raw` when it is UTF-8, else `raw_hex`. The
generator ran each command reader on the bytes as the bridge decoded
them: `text=True` for git, ps and pmset (bytes that are not UTF-8
replaced, CR LF and CR turned into LF), `.decode("utf-8", "replace")`
for the rest. Rows pin the cases one random row seldom draws: a final
sigma in the middle of a command, `int()`'s underscores and 4,300-digit
limit, `AC Power` outside the quotes, a body that changes without
changing length, a file that changes size and keeps its time, and
thirty `**` in a row.

The volume the generator ran on ignores case (`case_insensitive`): a
pattern part without `*`, `?` or `[` finds an entry whatever its case.
The test's tree folds ASCII case when the flag is set. The generator
leaves out scans where such a part finds an entry only by folding
case outside ASCII or Unicode form; it left out none.

The files hold OCaml's result. Where OCaml differs from Python on
purpose, Python's own result is next to it as `python`:

- `nmcli -t` writes `\` in an SSID as `\\` and `:` as `\:`. OCaml
  reads both; Python read only `\:` and kept `\\` (`nmcli_differ`).
- system_profiler JSON is read as `Signal_json` reads JSON: OCaml
  refuses `NaN`, `Infinity`, `1e400`, an unpaired surrogate and nesting
  past 64, which Python's `json.loads` read. A non-empty list or object
  in a name, vendor, product, serial or address is missing to OCaml;
  Python wrote its `str()`.
- A pid an OCaml `int` cannot hold is not a process (`parse_differ`).
- A pattern with no part left (`.`, `./`) is refused, where Python
  raised only at the first scan; one that ends in `/` is refused, where
  Python found no files; so is one with a part without `*`, `?` or `[`
  of more than 255 characters, which no file system holds, where
  Python found no files (`glob_differ`). Linux allows 255 bytes in a
  name and macOS 255 UTF-16 units, so the bound counts characters.
- The changes of a scan come created and modified first, then deleted,
  each in path order; Python sent them in the order `scandir` listed
  the files (`diff_differ`).

Three more differences have no rows. A name that is not UTF-8 is never
matched, nor a directory so named entered: the signal could not carry
it, and macOS refuses such names (`EILSEQ`). Modification times are compared as
float seconds, which tell apart times about 240 ns apart today; Python
compared integer nanoseconds. A directory below the watched one that
the scan cannot open or list, or a name it cannot look up, is passed
over: the files under it keep their last state, and the rest of the
tree still signals. Python read such a place as empty and reported
every file under it deleted, then created again once it could be read.
Only an unlisted watched directory fails the whole scan. The tests
check that last one on trees in memory (`unreadable`, `unread names`).

Lowercase and decimal digits come from uucp's Unicode data, the
version `Uucp.unicode_version` names: 17.0.0 in `masc.opam.locked`,
18.0.0 where the files were also checked. Python 3.14.4 used Unicode
16.0.0, so a character added or changed after 16.0.0 may read
differently. Whitespace does not come from uucp: it is a fixed table of
what `str.isspace()` accepted in Python 3.14.4.

The generator is not kept in the repository; its source is in a comment
on the PR that added these files. It ran as the ones above did, with
`watchers.py` in the same folder:

```sh
python3 -I gen_os_goldens.py SRC test/fixtures/signal_triggers
```
