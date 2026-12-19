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
