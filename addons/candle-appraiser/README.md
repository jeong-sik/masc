# Candle appraisal worker

This package keeps the judgment requests that the server sends for a finished
goal: its grade, how much each task belongs to it, and the weights of the tasks.
It does not own the Candle ledger, the payout policy or the settlement, and it
never calls a model. The host reads the waiting requests, asks the model bound to
the installation, and brings the judgment back.

The worker is `masc-addon-worker candle-appraiser`, a host process. It writes only
in its own state folder and uses no network.

## What becomes of a request

One request has one judgment. `Kept_request_laws`, extracted from
[the proofs](../../proofs/kept_requests/KeptRequestLaws.v), decides every step:

- Only the server (`operator` in the caller envelope) submits. Others may read.
- A request is written to disk before it is listed to the host. A judgment is
  written before the worker says that it is kept.
- The same request asked again answers with what became of it. The same id with
  another input is refused, and so is a second judgment that differs.
- A request too large for a page of its own is not listed. It is judged at once as
  `{"status":"input_refused","kind":"request_body_refused"}`.
- When a write ends in doubt, or a record cannot be read, the worker answers no
  call about any request until it is started again. It never says that a request
  was not asked when it cannot know.

`outcome_unknown` from the host is a judgment like any other: the worker does not
list that request again. The server may ask the same question once more as a further
attempt. That is another request id here, and nothing else in the request differs.

## Records

`<state>/requests/<SHA-256 of the request id>.json` holds one request. A waiting
request is kept whole. A judged one keeps the id, the SHA-256 of what was sent and
the judgment, not the prompt.

## Tools

- `candle_appraise` is the one tool that others see. `submit` takes the identity
  of the payout, the stage (`grade`, `relation` or `weights`), the input, the
  schema of the answer and the prompt. Only a relation names a `task_id`. `read`
  answers `absent`, `pending` or `finished` with the judgment. Neither waits for a
  model.
- `lane_host_requests` lists the waiting requests in rising id order, as many as
  fit one reply. The host passes the last id back as `after`; an empty page ends
  the list. A request that would not fit even alone is not in it: it was judged
  `input_refused` when it was sent or when the worker started.
- `lane_host_result` brings a judgment.
- `lane_observe` shows how many requests wait and how many are kept. A kept
  judgment does not mean that a grade passed the server's own checks or that
  anything was paid.

The model sees the prompt and the schema. The identity, the task and the input
stay in the record.

## Installing

The masc server carries this package, and every install writes it. Declare it in
`<config-root>/lane-addons/`:

```toml
id = "candle-appraiser"
operator_authority = true
run_id = "candle"
package = "candle-appraiser"

[binding]
sources = []
```

Bind a model to each output in `runtime.toml`, under
`[runtime.addon_exact_lanes.<id>.grade]`, `.relation` and `.weights`, where `<id>`
is the `id` of the declaration.

The server binds a request to the installation that it was sent to. Another
installation id starts with an empty state folder and does not answer for the
first one ([installing with TOML](../../docs/guides/lane-addon-toml.md#서버가-가진-패키지)).

## Moving an installation from the container

Earlier servers ran this package in a container. The state of a container cannot
move to a host process, so the installation gets another id and starts empty. It
has to move together with the server: the server refuses a declaration whose
`manifest_path` leads to a copy of this package.

1. To pay for each judgment once, wait until no payout is open: in the Candle ledger,
   a `paid`, `unattributed` or `payout_failed` row follows the last `payout_owed` row
   of every goal. That the old installation has no waiting request is not enough.
   Until a payout is written, the server reads all its judgments again, also the ones
   it already has, and it takes them only from the installation that it asked.
2. Stop the server.
3. In the declaration, write a new `id`, `operator_authority = true` and
   `package = "candle-appraiser"` in place of `manifest_path`. In `runtime.toml`,
   rename the three tables `[runtime.addon_exact_lanes.<old id>.…]` to the new id.
4. Install the new masc and start it.

From masc 0.91.0 on, a payout that was open goes on under the new id. The new
installation is asked all its questions from the first one on, also those that the
old installation answered. When it answers each of them, that goes on by itself up
to the payout. 0.90.0 refuses such a payout until the earlier masc is back with the
old declaration and tables.

The old volume stays, and what was paid stays in the Candle ledger. To go back,
stop the server, restore the old declaration and tables, and install the earlier
masc before you start it. This version does not start the old declaration, whether
it names `package` or a copy with `manifest_path`.

The container had no network and a read-only root. A host process runs as the user
who runs masc. This worker opens no connection and writes only in its state folder,
but nothing outside the worker enforces that.
