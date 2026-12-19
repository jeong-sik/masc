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

- `websocket.json`: `ws_accept_key`, `ws_encode_frame` with a fixed mask,
  `ws_decode_frame` on whole and cut frames (the bytes it used, or how
  many it asked for before the input ran out), and runs of the real
  `WebSocketTriggerListener._handle_client` over a fake socket: the replies
  it sent, the signals it emitted and how often it asked the rate limiter.
- `mqtt.json`: the remaining length both ways, the subscriber's read of a
  packet (every prefix of a few packets included),
  `validate_mqtt_topic_filter`, `mqtt_topic_matches`, the CONNECT,
  SUBSCRIBE, PUBLISH, PUBACK, PINGREQ and DISCONNECT encoders,
  `mqtt_decode_publish`, and runs of the real
  `run_mqtt_subscriber` over one fake connection: the packets it sent,
  the signals it emitted and the error it reconnected on. `uuid4` was
  fixed, so the client id is `masc-sig-0123456789`.
- `sse.json`: `SseEventParser.feed_line` over lines, `_SseLineDecoder.feed`
  over chunks (the events, the last event id and the retry delay after
  each), and `run_sse_subscriber` against a loopback server with four
  event filters. The port in the URL is written `PORT`.
- `tone.json`: the DTMF keys, `synthesize_dtmf_pcm16`, `pcm16_to_floats`,
  the mean square, `rms_dbfs` and `goertzel_power` as hex floats,
  `GoertzelFrequencyDetector.analyze_pcm16` for 15 detectors over 55
  frames and for peaks set on a frame's exact level and the floats beside
  it, CPython's `sum` of squares over floats no frame holds, the
  detectors OCaml refuses (with what Python did with them),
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

Python read JSON that it could not write back: `1e400` became `inf`, and a
`\u` escape could leave a surrogate unpaired. OCaml reads such text as
text. The files hold OCaml's result: the generator ran the bridge with
`strict_json_loads` refusing those values, and kept Python's own result
next to it as `python` where the two differ. `line_differ` and
`chunk_differ` hold a `retry` of more than 4,300 digits, where Python's
`int()` raised and OCaml takes the number.

`cos`, `sin` and `log10` come from the C library. Each `analyze` row says
whether its hit stays the same with `cos` and `log10` up to four ulps off
(`stable`). The test compares the raw floats bit for bit, and every hit,
when this machine's `cos` and `log10` give the recorded values on the
recorded inputs (the `dsp` rows, and in `coefficients` every Goertzel
coefficient a detector computes); otherwise the floats within 1e-9 and
only the stable hits.

The generator is not kept in the repository. It is too long for a PR
body, so its source is in two comments on the PR that added these
files. It ran as the ones above did:

```sh
python3 -I gen_stream_goldens.py SRC test/fixtures/signal_triggers
```
