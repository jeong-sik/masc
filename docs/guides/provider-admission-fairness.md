# Sharing provider capacity between Keeper calls and memory work

`max-concurrent` of an account says how many calls of it run at once
([runtime.toml reference](../RUNTIME-TOML-REFERENCE.md#2-providersaccount--an-account)).
Set it on the **Models** screen: choose **Calls at once** in the menu of the account.
In the terminal UI, open **Runtime → Models** (`Ctrl+L`) and press `Enter` on the
account. The server checks the configuration revision before saving and republishes the
allowance to the running admission scheduler.

The class order and background rotation apply to both HTTP and official client
queues. Only HTTP accounts support the optional run limit.
At an official client (Claude Code, Codex
or an ACP client) `max-concurrent` counts the calls of internal jobs and the forks of a
Keeper, and a Keeper's own turn does not count. Without it no internal job calls that
account.

An account that is off keeps its value. Before turning one on that shares its capacity
with another, give both the same `max-concurrent`: MASC refuses accounts that are on
and disagree.

Set `admission-account` on HTTP accounts whose keys or endpoints consume the
same upstream concurrency allowance. Use a public configuration name, for
example `studio-plan`. Both accounts in this example take one request at a time.

```toml
[providers.primary]
admission-account = "studio-plan"
max-concurrent = 1
# The protocol, endpoint and credentials of the account are configured here.

[providers.rotated]
admission-account = "studio-plan"
max-concurrent = 1
# This account uses the replacement key.
```

A call of a Keeper or of an internal job that holds the permit occupies the slot
for both accounts. Accounts of one name also share the queue policy. Each endpoint keeps its own
physical ceiling for callers built under an older setting. Accounts with the same
endpoint and credential must name the same `admission-account`.
When introducing or renaming one across previously independent pools,
drain outstanding work on those pools before switching. Future rotations can
keep the same name while old requests finish.

The schedule belongs to one MASC process. Separate server processes have
separate counters. Without `admission-account` the queue goes by the kind, endpoint and
credential of the account. An HTTP account without `max-concurrent` runs its calls
directly.
A permit covers one provider request and returns before tool execution.

## When a Keeper can use another account

For the first HTTP request on a candidate, a Keeper with another
callable, untried candidate asks for a free permit before counting input
tokens and again before generation. If the account or its
physical endpoint is full, the Keeper records a local `account_busy` refusal
and continues through its allowed order. The full endpoint receives no
generation request. A candidate within a provider's stated wait cannot serve
as the alternative. The usual authorization and tool effect checks still
apply.

The last callable candidate queues for a permit. If an alternative cannot
serve the request, the Keeper can return to an account it passed and wait
there. It checks eligibility again and never sends a turn across an effect
boundary. Follow-up calls, including
the call after a tool result, use the normal queue on their current attempt.
An input token count and generation each take their own permit. No setting
change is required.

## How a queue is served

An HTTP account that declares `max-concurrent` queues waiting requests in
three request classes (`Slot_scheduler`):

| Class | MASC callers | Without `admission-priority-run-limit` (default) | With `admission-priority-run-limit = L` |
| --- | --- | --- | --- |
| Priority | A Keeper turn that a person's message opened | First | Before Standard, up to `L` consecutive grants while Standard waits |
| Standard | Every other call: the other Keeper turns, forks, panel, image calls, the judgment lanes (`Verifier`, `Hitl_auto_judge`, `Board_attention`, `Candle_appraiser`), the shared memory questions of Keepers (`Workspace_memory_reader`) and Lane Add-ons | When no Priority request waits | After `L` Priority grants, or when no Priority request waits |
| Background | `Librarian`, `Librarian_memory` and `Workspace_memory_curator` | When neither of the others waits. It may then use every permit | After `L` consecutive grants of the others, or when neither of them waits |

Keeper turns, lanes and Add-on jobs take their class from `Standalone_lane`, and any call
that asks for none is Standard. Priority and Standard each keep arrival order.
A grant to Background goes to the oldest request of the next active lane.
The lane moves to the back if more of its requests are waiting. A newly waiting
lane joins at the back. All Keepers in a lane share its turn. A caller without
an explicit background flow shares one default FIFO with other such callers.

For example, when a Curator request joins a queue of Librarian memory requests,
the next two Background grants go to Librarian memory and then Curator.
Foreground calls can still go first. If only one lane is waiting it can use
all available grants. Cancelling a queued request leaves its lane in place
unless the lane is now empty. A grant later returned by a losing account
in a race still counts as a grant on that account.

The table bounds grants before the `n`th turn of a continuously waiting class.
For Background, each turn goes to one lane. At a lane's first request, `k`
other active lanes ahead of it can take at most `k` Background grants before it.
The number of queued requests shown in the dashboard includes each waiter.

| Class | Without a limit | With the limit `L` |
| --- | --- | --- |
| Priority | fewer than `n` | fewer than `4n` |
| Standard | fewer than `n` while no Priority request waits or comes, otherwise no bound | fewer than `2n(L + 1)` |
| Background | no bound | fewer than `n(L + 1)` |

With a limit, the bound holds however many requests of the other classes
arrive, and while `max-concurrent` changes, as long as the limit stays `L`. A Keeper has
one request in the queue for its turn and one for each fork and each panel seat
that calls the account. The numbers count permits, not time.

[`proofs/seat_order`](../../proofs/seat_order/SeatOrderLaws.v) proves the
class bounds and permit accounting. The scheduler runs its extracted decision
with one ticket per request. The OCaml scheduler assigns each Background ticket
to a lane under the same lock. Tests cover this second step separately.

An active request keeps its permit until it finishes. If all permits are
held by running `Background` calls, a caller that stays on that account
waits until a permit comes back.

`admission-priority-run-limit` is an opt-in starvation-prevention bound for
`Background` (and `Standard`) on an intentionally shared account — **not** a
setting to protect Keepers. When an operator removes a live run limit, waiters
already in the `Priority`, `Standard`, and `Background` queues stay in the
class queues they joined, the consecutive-grant counters reset to `0`, and strict
`Priority` → `Standard` → `Background` ordering takes effect immediately for
both existing waiters and subsequent arrivals.

## Prefer dedicated accounts for Librarian lanes

Separate the accounts or endpoints backing Keepers from those backing Librarian
background synthesis whenever possible:

- Because running `Background` calls are non-preemptive and Librarian
  consolidations hold permits much longer than interactive Keeper turns (around
  14×–57× occupancy asymmetry in live fleet measurements), sharing a single
  account can still block a Keeper without an available alternative.
- Give `[runtime.exact_output_lanes.librarian_exact]` and
  `[runtime.exact_output_lanes.librarian_memory]` `steps` on an account or a model
  server that no Keeper calls. A step can name its accounts, for example
  `{ service = "claude", model = "claude-haiku-5-5", accounts = ["claude_b"] }`, and
  leave that one out of the `accounts` of the service (see
  [Several accounts of one catalog provider](#several-accounts-of-one-catalog-provider)
  below). Without `steps` both follow the default order, on the accounts Keepers call.
  With an account of its own and `admission-priority-run-limit` unset, the Librarian
  uses the full capacity when idle and never delays Keepers.
- With a single key or subscription, set
  `enabled = false` on optional `[runtime.exact_output_lanes.librarian_memory]`.
- MASC does not check whether Keepers and the Librarian share an account.

## Bound Background starvation on an intentionally shared account

Only set `admission-priority-run-limit` when you intentionally share an account
between Keepers and `Background` work AND want `Background` (or `Standard`) to
receive a bounded turn under continuous foreground traffic. Because granting a
slot to a long-running `Background` call prevents Keepers from reusing that
permit until completion, setting a tight limit such as `1` or `4` yields slots
to `Background` frequently and increases long Keeper wait times compared to
leaving `admission-priority-run-limit` unset (strict `Priority` → `Standard` →
`Background`) or separating seats.

When you still want an explicit starvation backstop on a shared pool rather
than frequent yields, pick a much larger bound so `Background` only takes an
occasional turn. Use the table of the account and its actual
capacity. For example, an operator sharing a concurrency pool of four who
intentionally permits one waiting `Background` request only after every `16`
foreground grants (rather than every `1` or `4`) can configure:

```toml
[providers.ollama_cloud]
# Keep the endpoint and credentials already configured here.
max-concurrent = 4
# Omit this key on dedicated accounts or when Keepers should always drain ahead of Background.
admission-priority-run-limit = 16
```

Leave `admission-priority-run-limit` unset when
strict Keeper-first ordering is desired. Accounts that share the capacity must agree on
both numbers. A run limit on an account without `max-concurrent` is refused, because
nothing waits there.

Read the current source with the authenticated
`GET /api/v1/runtime/config/raw`, preview the edited source with
`POST /api/v1/runtime/config/raw/preview`, then save it to
`POST /api/v1/runtime/config/raw` with the observed `expected_source_revision`
and `expected_source_path`. Reread after a revision conflict rather than
overwriting another edit. Publishing reconfigures admission without a restart;
the three-class code must already be present in the running binary. Editing
the repository seed alone does not change a deployment.

## Verify the effect

Read `/api/v1/providers` to verify the enforced slot count. Inspect
`masc:provider_admission:waited` records in
`<base-path>/.masc/agent-core-events/YYYY-MM/DD.jsonl` by provider and
`admission_class`; the payload states the wait duration and whether a permit
was granted or the wait expired. The event covers a completed provider
wait. It omits immediate grants, candidates passed over while busy, cancellations, unfinished waits and seats
owned by a local client scheduler. When multiple seats compete, only a
winning provider endpoint reports a grant. A grant can still be unused.

For [memory work](../spec/12-memory-systems.md#background-model-usage),
the wait payload adds `lane` and `operation` from the calling producer.
Keep unlabelled events separate, including events from older builds. A
provider and class can serve several jobs. Use `waited_ms` only when
measured. Check background grants and completed Librarian runs alongside
foreground Keeper responses, tool continuations, and Standard judgment lanes.

Use `Streaming_first_chunk.requested_at` and `Streaming_summary.total_ms` to
separate queue delay from the upstream request. A lower queue count can include
expired requests; it does not establish successful throughput. One successful
stream is also distinct from a complete final answer or sustained fleet health.

## Recover a hosted token sample

`masc runtime-token-sample` runs in a workspace you select with `--base-path` or
recorded as the default. It prints a status command to stderr before it
submits to the workspace server. If the final stream event is lost, the CLI
reads that request's receipt once from the same workspace. A receipt matching
the request ID and input appears after any output already printed, and the
command exits 3. The receipt can show a final verdict even when some model
output or usage never reached the client. If the lookup fails, the command
exits 1. The printed status command can read the receipt after reconnection.
For automation,
generate a UUIDv7 before submission and pass it with `--request-id`.

The receipt identifies the input by its SHA-256 digest. `unsettled` means
the workspace recorded admission and has no final verdict. This can persist
after a disconnect or server crash. `succeeded` and `failed` are the
sampler's final verdict for the requested runtimes. The original stream
carries the model output and usage.

Resubmitting the same input and ID to the same workspace prints its receipt
and exits 3. Changing the scenario bytes, ordered runtime IDs, or runtime
configuration path or revision under that ID returns a conflict. A submission
with `--request-id` requires the workspace server. A fresh ID starts a new
sample and can incur another provider charge.

## Trace one token sample to its transport attempts

Each `started` sample row identifies the turn by `run_id`, `sample_index`, and
`turn`, and includes its `observation_id`. The corresponding `response` or
Agent Core `failed` row reports how many times that turn entered the provider
transport in `transport_attempt_count`. A run that fails inside Agent Core
before reaching the transport reports zero. Errors before the sampler starts a
turn have no capture.

Captured sample results also include `native_http.dispatched` and
`native_http.response_headers_received`. The first counts entries into the native
HTTP POST dispatch. The second counts status/headers actually returned to the
client. A credential refresh or provider cache setup can issue several POSTs in
one transport attempt. A call that fails before POST can report zero. The
sample result totals the turn, and each sampled `runtime_execution_terminal`
row carries its own attempt's two counts. An older row without these fields has
unknown counts. Upstream completion and billing
require separate evidence.

When Telemetry info logging is enabled, `runtime_sample_transport_started` and
`runtime_execution_terminal` entries carry `sample_run_id`, `sample_index`,
`sample_turn`, `observation_id`, and `attempt_index`. The indexes start at
zero for each observation. A terminal carries the transport outcome and its
observed elapsed time. Provider acceptance and billing require evidence from
the provider. The response's `usage` still belongs to the reported response.

## Several accounts of one catalog provider

Give each account its own `[providers.<id>]` table and credential, and name
the catalog row it speaks as with `catalog-provider`. The catalog then answers
for the account's dialect, models and request policy, and the account answers for the
service of that name: a step on `claude` is answered by each of its accounts, and MASC's
own jobs can call it. Permits, quota windows and rests stay per
account, because they are keyed by its credential, not by the catalog row.

```toml
[providers.claude_a]
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
catalog-provider = "claude"
exact-body-timeout-s = 1200.0
max-concurrent = 4
[providers.claude_a.credentials]
type = "env"
key = "ANTHROPIC_API_KEY_A"

[providers.claude_b]
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
catalog-provider = "claude"
exact-body-timeout-s = 1200.0
max-concurrent = 4
[providers.claude_b.credentials]
type = "env"
key = "ANTHROPIC_API_KEY_B"

[runtime.services.claude]
accounts = ["claude_a", "claude_b"]
```

With more than one account of a service on, `accounts` says which answers first.

- Remove `kind` when you add `catalog-provider`: the catalog owns it, and a
  file that states both is refused with the key to remove. `endpoint` and
  `request-path` still override the catalog's values when written.
- Write the row id exactly as the catalog spells it (`claude`, not `Claude`
  or an alias). The exact-output resolver matches the id as written, so
  another spelling is refused with the id to write.
- A `catalog-provider` that names no catalog row refuses the whole file. So does one on
  an account whose own id is already a catalog row. These checks run for an account
  that is on and that a step calls.
- An official client (`claude-code`, `codex-app-server`, …) may not declare it.
- A step the server cannot call is passed over at boot, and the order or the job goes
  on with the steps that remain. The deployment preflight refuses the same
  runtime.toml and names the step and what is wrong with it, so an install does not
  quietly shorten an order. A step whose accounts are all off is passed over on
  purpose: boot logs it and the preflight passes it. A job switched off with
  `enabled = false` is not checked.
- The admission wait record carries the catalog row in its provider field, so
  `masc:provider_admission:waited` no longer separates these accounts by
  provider.

## Coordinating sends from separate hosts

Cooperating workers can use one workspace server as their dispatch authority for
a named host account. Its SQLite ledger lives on the authority's local disk.
An HTTP account that speaks native Ollama or OpenAI Responses can use this authority for each
Keeper, internal job and standalone sample generation. Each host retains its process scheduler.
Every sender sharing the upstream plan needs the same authority and account name.

The workspace's local operator provisions the ledger with
`POST /api/v1/provider-dispatch/authority` and body `{}`. The returned
`authority_id` identifies this particular ledger. Pin that ID and the server's
authenticated HTTPS origin in each participating worker. Provisioning a healthy
authority returns its original ID.

Declare the worker settings below on each participating account.
Use the authority ID returned by provisioning and the credential file for a
service delegated to this account. Create the worker directory with mode 0700
on durable local storage. The credential file must be owner-private. The
control timeout bounds each HTTPS exchange with the authority.

```toml
[providers.ollama-team]
# Alongside this account's existing protocol, endpoint and max-concurrent.
admission-account = "team-plan"

[providers.ollama-team.shared-dispatch]
origin = "https://coordinator.example"
authority-id = "019b0000-0000-7000-8000-000000000001"
service-token-file = "~/.masc-secrets/dispatch-service"
state-dir = "~/.masc-state/dispatch-worker"
timeout-s = 3.0
```

For OpenAI Responses, use `protocol = "openai-compatible-http"` and a
Responses request path such as `/v1/responses` or the catalog's Responses
path. A complete HTTP 200 response object with a unique ID can settle a
generation, including one that failed, was cancelled or exhausted its output
budget. A streaming settlement requires a named completed, incomplete or
failed event that agrees with its nested response and the ID first observed
on this stream. Queued and in-progress output, an item completion, EOF and
`[DONE]` leave the shared slot occupied.

The worker journals the call and key before claiming a grant. A decoded
terminal response or final NDJSON frame lets it retain the terminal evidence
and submit its digest for settlement. On a subsequent call the worker retries
settlements with retained evidence, including after restarting. A disconnect
before the terminal leaves the grant outstanding. An acknowledged settlement
removes the worker's journal entry. The authority retains its receipt.

A worker that receives a denial or loses the claim acknowledgement discards
its unused local intent. A grant already recorded by the authority continues
to count against the account limit. Workers check the entire acknowledgement
shape, so deploy compatible workers before changing the authority's response
fields. Recovery retries each retained settlement before a new claim. Each
exchange has its own control timeout.

The authority keeps its call ledger in `provider-dispatch.sqlite3` and a
separate commit witness in `provider-dispatch-witness.sqlite3`. Every changed
grant, settlement or delegation advances a unique revision in both files in
one SQLite rollback-journal transaction. A missing or mismatched revision
disables dispatch, including when an older copy of either file has the same
authority ID. Repair or preserve the pair while the authority is stopped.
[SQLite multi-file transactions](https://www.sqlite.org/lang_attach.html)

Resume with the same ID only when the recovered state includes **every
committed grant, settlement and delegation change**. An intact current witness
can verify a restored ledger. A full-volume rollback can rewind both files to
the same old revision. When the last committed state of both is uncertain,
keep all senders suspended. Use independent sender journals and upstream
records to account for every prior grant, including grants missing from the
backup. Keep dispatch suspended for any outstanding or unknown outcome. After
all old sends have ended, archive the old pair, explicitly provision a new
authority, reapply current delegations and update worker pins before resuming.

Give a service access to one account using a local operator session and the
normal CSRF and origin checks. The service must already have a MASC service
credential. Only its public service ID is recorded in the delegation. Send this
body to `POST /api/v1/provider-dispatch/delegations`.

```json
{"authority_id":"<authority UUIDv7>","account":"studio-plan","service_id":"render-worker","permitted":true}
```

A service authenticates its own calls with its existing MASC service credential.
Setting `permitted` to `false` blocks fresh claims for that service and account.
The sender can still inspect and settle its own earlier calls while authenticated.
The local operator may also act as a sender. Capacity for this API comes from the
accounts that are on, that a step calls, and that declare both `admission-account` and
`max-concurrent`.

1. Before one physical upstream POST, persist a new UUIDv7 `call_id`, the named
   account, and a random 32-byte settlement key encoded as 64 lowercase hex
   characters. Compute `key_sha256` over those 64 ASCII characters.
   `request_sha256` binds the intended upstream operation and input. Use a
   consistent encoding of the target, protocol and request content across reconnects.
2. Submit the body below to `POST /api/v1/provider-dispatch/claims`. Only a
   **201** with `disposition: "send_once"` and the matching authority, call ID,
   account and request digest authorizes this sender to send once. A repeated
   matching claim returns **200** with `disposition: "existing"` and the stored
   receipt. A **429** with `error: "at_capacity"` leaves no intent or queued work.
   A caller may retry that ID while the request is still wanted. The limit
   comes from the server's published runtime configuration.
3. Keep the receipt outstanding if the grant acknowledgement or upstream result
   is lost. Query `GET /api/v1/provider-dispatch/receipt?authority_id=…&call_id=…`
   to read the recorded state. Reconnects never replay a send. Lowering a cap
   keeps existing intents occupied until they settle.
4. When the upstream protocol confirms the end of this specific call, keep
   its evidence and send the second body below to
   `POST /api/v1/provider-dispatch/settlements`. The authority verifies the
   authenticated sender and settlement key, and records the sender's attestation.
   The sender is responsible for authenticating the upstream result and binding
   it to the call. A header, local timeout, socket close, or absence of a result
   leaves the outcome unknown. Repeating the same settlement returns the
   confirmed receipt. Conflicting terminal evidence is refused.

```json
{"authority_id":"<authority UUIDv7>","call_id":"<call UUIDv7>","account":"studio-plan","request_sha256":"<SHA-256>","key_sha256":"<SHA-256>"}
```

```json
{"authority_id":"<authority UUIDv7>","call_id":"<call UUIDv7>","settlement_key":"<sender's private 64 hex characters>","terminal_sha256":"<SHA-256 of retained upstream terminal evidence>"}
```

A sender that loses its settlement key or cannot establish a terminal outcome
can leave a slot occupied indefinitely. Restore the sender's durable state and
reconcile against upstream evidence. The local operator can list held call IDs,
senders and request digests with
`GET /api/v1/provider-dispatch/outstanding?authority_id=…&account=…`.
The inventory also covers an account removed from runtime configuration. There
is no time-based slot release.
