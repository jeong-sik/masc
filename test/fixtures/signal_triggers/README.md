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
