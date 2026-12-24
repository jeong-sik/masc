# Signal triggers

This package gives the Patchbay one jack for each kind of signal: a UDP packet, a MIDI note, a new
commit, a clap. A signal arrives as a signed webhook. The worker inside masc shows it, and masc
passes it on along the cables.

What listens to the source is a second program, the signal bridge. It runs outside masc, started by
the operator where the source is: `masc-addon-worker` stands beside `masc` after every install. The
dashboard writes the command for a jack in the Patchbay's trigger drawer.

## Start the bridge

```sh
MASC_WEBHOOK_SECRET='<the key of the webhook>' masc-addon-worker signal-hub \
  --routes '[{"id":"clock","kind":"cron_pulse","url":"http://127.0.0.1:8935/api/v1/lane-webhooks/signal-triggers/cron-pulse","secret_env":"MASC_WEBHOOK_SECRET","arg":"0 9 * * 1-5"}]'
```

`--routes` takes the routes themselves. `--config FILE` reads them from a file, and `--config -` from
the standard input. `--dry-run` checks them and starts nothing. A configuration is a list of 1 to 64
routes, or an object with that list as `"routes"`.

| Field | Meaning |
|---|---|
| `id` | A name for the route in the bridge's own lines: letters, digits, `.`, `_` and `-`. |
| `kind` | One of the signals below. |
| `url` | The address that masc shows for the webhook. |
| `protocol` | How the webhook is signed. `masc_v1` when absent. |
| `secret_env` | The environment variable that holds the key. The key itself is refused here. |
| `arg` | What to listen to. The default below when absent. |
| `inbound_token_env` | The variable with a token. `websocket` and `call_poke` ask their callers for it. `sse` and `http_poll` send it to their address, and to no other origin. |
| `interval_sec` | Seconds between two looks, for `git_watch`, `http_poll`, `process_watch` and `power_battery`. |
| `allow_remote_bind` | `true` lets other computers reach a listener. Without it only an address of this computer is accepted. |
| `allow_unauthenticated_local` | `true` lets any program on this computer ring `websocket` or `call_poke` without a token. |
| `user_env`, `password_env` | The variables with the name and the password that the broker of `mqtt` asks for. A password needs a name. |
| `tls` | `true` reaches the broker of `mqtt` over TLS. It has to show a certificate that this computer trusts. |

A setting that the kind does not use is refused.

## Signals

| Kind | `arg` | Default |
|---|---|---|
| `udp`, `osc`, `tcp`, `midi` | `HOST:PORT` to listen on | `127.0.0.1:` 9100, 9000, 9101, 5004 |
| `port_knock` | `HOST:PORT,PORT,…`, 1 to 16 ports in their order | `127.0.0.1:7001,7002,7003` |
| `unix` | The path of the socket, for its owner alone | `./.masc/signal-trigger.sock` |
| `websocket`, `call_poke` | `HOST:PORT` to listen on | `127.0.0.1:` 9103, 9102 |
| `mqtt` | `HOST:PORT` of the broker, then topic filters | `127.0.0.1:1883 home/#` |
| `sse` | The address of the event stream | `http://127.0.0.1:8080/events` |
| `audio_freq` | A frequency in Hz, `dtmf`, or a level such as `-20dB` | `1000` |
| `serial_uart` | `DEVICE@SPEED` | `/dev/cu.usbmodem1101@115200` |
| `stdin_pipe` | A pattern: each line that it matches rings. Every line that is not blank when absent | |
| `cron_pulse` | Five cron fields, or seconds from 1 | `300` |
| `bluetooth`, `thunderbolt_usb` | Part of a device's name or id | every device |
| `fs_watch` | A folder that exists | `./inbox` |
| `net_presence` | `wifi` for the name of the Wi-Fi, or `HOST:PORT` to hear also when it starts or stops answering | `wifi` |
| `git_watch` | A repository's folder | `.` |
| `http_poll` | An address whose status and body are compared | |
| `process_watch` | Part of a program's name | |
| `power_battery` | The charge, in percent, that counts as low | `20` |

Sound needs `rec` (sox), `arecord` or `ffmpeg`. Bluetooth needs `system_profiler` or `bluetoothctl`,
Thunderbolt and USB `system_profiler` or `lsusb`, and the name of the Wi-Fi on Linux `nmcli`.

A `stdin_pipe` pattern is a Perl one without groups with a name, flags such as `(?i)`, looking ahead and
referring back. It reads bytes: a letter other than ASCII stands for itself, but `.` and `[…]` take one
byte of it.

From `osc` only messages to an address below `/masc/` ring.

At most 40 signals of one route pass at once, then 20 a second. A route that looks at something
again and again (devices, files, the network, a repository, a page, programs, the battery) tells what
masc did not take after its next look, so masc catches up when it was away. A signal of one moment,
such as a packet or a sound, is not told again. The bridge remembers this while it runs, and starts
with a first look when it starts again.

When masc took a signal and its answer got lost, the bridge sends the signal once more, and masc knows
it by its delivery id. `slack_v1` and `stripe_v1` carry none, so there masc hears it twice.

Whoever calls the bridge hears when masc did not take the signal: `call_poke` answers 502, or 429
over the limit, and `websocket` closes with code 1013. When a source goes away, `mqtt` and `sse` connect
again. When a route cannot go on, the bridge ends with status 1 and says why. A wrong
configuration ends it with status 2 before anything starts.

## Send a test signal

```sh
masc-addon-worker signal-send udp 127.0.0.1:9100 '{"hello":"udp"}'
```

`tcp` and `unix` work the same way. `osc HOST:PORT ADDRESS VALUE…`, `midi HOST:PORT note_on 1 60 127`
and `mqtt HOST:PORT TOPIC TEXT` send one message of theirs, to a broker without a login or TLS. `websocket ws://HOST:PORT TEXT` takes the
token from `MASC_SIGNAL_HTTP_TOKEN`.
