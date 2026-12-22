# Sharing provider capacity between Keeper calls and memory work

In Dashboard, open **Runtime → Lanes → Routing and lane settings** and select
an API runtime under **API runtime concurrency**. This control edits an
existing cap and updates the enabled, capped API bindings that share the same
named admission account, or their endpoint and credential when an account is omitted. In the TUI, open
**Runtime → Models** (`Ctrl+L`), press `Enter` on the account and choose **Calls
at once**. It sets the cap of that account. The server checks the configuration
revision before saving and republishes the allowance to the running admission
scheduler.

Disabled bindings and bindings of disabled providers keep their configured
values. Before enabling one on a shared account, use the raw `runtime.toml`
editor to align its `max-concurrent` with the account's current cap. MASC
rejects conflicting caps when both bindings are enabled.

Set `admission-account` on HTTP providers whose keys or endpoints consume the
same upstream concurrency allowance. Use a public configuration name, for
example `studio-plan`. Both aliases in this example have bindings capped at
one request.

```toml
[providers.primary]
admission-account = "studio-plan"
# The primary provider's protocol, endpoint and credentials are configured here.

[providers.rotated]
admission-account = "studio-plan"
# This provider uses the replacement credential.

[primary.chat]
max-concurrent = 1

[rotated.chat]
max-concurrent = 1
```

A Keeper or Exact call holding the permit makes the other alias wait. The
account also shares the configured queue policy. Each endpoint keeps its own
physical ceiling for callers built with an older binding. All capped
declarations for the same endpoint and credential must agree on their account.
When introducing or renaming an account across previously independent pools,
drain outstanding work on those pools before switching. Future rotations can
keep the same account name while old requests finish.

The schedule belongs to one MASC process. Separate server processes have
separate counters. An omitted account uses provider kind, endpoint, and
credential. A binding without `max-concurrent` runs directly. A permit covers
one provider request and returns before tool execution.

An account whose bindings declare `max-concurrent` queues waiting requests in
three request classes (`Slot_scheduler`):

| Class | MASC callers | Service without `admission-priority-run-limit` (default) | Service with `admission-priority-run-limit = N` |
| --- | --- | --- | --- |
| Priority | Reserved for interactive Keeper chat turns (`Interactive_chat` in `Standalone_lane.admission_class_of_caller`; not yet wired by live Keeper HTTP bindings, and never used by standalone judgment lanes) | First, in arrival-order FIFO | Before Standard, up to `N` consecutive grants while Standard waits |
| Standard | Standalone judgment lanes (`Verifier`, `Hitl_auto_judge`, `Board_attention`, `Candle_appraiser`), other non-Librarian lane addons, and ordinary provider requests (including current Keeper HTTP bindings via `Provider_config.make`'s default) | After Priority is empty, in arrival-order FIFO | After Priority yields or empties, while foreground grants remain within `N` |
| Background | `Librarian`, `Librarian_memory`, `Workspace_memory_curator`, and Librarian-authorized lane addons | Only when both Priority and Standard queues are empty (may use up to all `max-concurrent` slots when foreground queues are empty) | Receives the next available permit once `N` consecutive Priority/Standard grants have passed it |

Strict **`Priority` → `Standard` → `Background`** ordering therefore holds by
default even when `admission-priority-run-limit` is omitted. In
`lib/runtime/standalone_lane.ml`, `Standalone_lane.admission_class` assigns
`Verifier`, `Hitl_auto_judge`, `Board_attention`, and `Candle_appraiser` to
`Standard` so judgment loops never contend at `Priority`, and assigns
`Librarian`, `Librarian_memory`, and `Workspace_memory_curator` to
`Background`. `Priority` is reserved by
`Standalone_lane.admission_class_of_caller` for `Interactive_chat` only (live
Keeper HTTP bindings currently inherit `Provider_config.make`'s `Standard`
default until call sites pass `Interactive_chat`, and still drain strictly
ahead of `Background`). FIFO arrival order is preserved within each class, and
no class is ever inferred from a model name, prompt, or request duration.
Requests that cancel or exhaust their declared wait leave their queue without
consuming another request's permit.

A permit covers execution cleanly without preemption: admission neither
increases provider concurrency nor interrupts an active request. If all permits
are already held by running `Background` (or other long-running) calls, an
arriving Keeper or judgment call still waits until one active request finishes
and returns its permit.

`admission-priority-run-limit` is an opt-in starvation-prevention bound for
`Background` (and `Standard`) on an intentionally shared account — **not** a
setting to protect Keepers. When an operator removes a live run limit, waiters
already in the `Priority`, `Standard`, and `Background` queues stay in the
class queues they joined, the consecutive-grant counters reset to `0`, and strict
`Priority` → `Standard` → `Background` ordering takes effect immediately for
both existing waiters and subsequent arrivals.

## Prefer dedicated accounts for Librarian lanes

Separate the accounts or endpoints backing Keepers from those backing Librarian
background synthesis whenever possible (see
[RFC-librarian-seat-separation-and-keeper-first-admission](../rfc/RFC-librarian-seat-separation-and-keeper-first-admission.md)):

- Because running `Background` calls are non-preemptive and Librarian
  consolidations hold permits much longer than interactive Keeper turns (around
  14×–57× occupancy asymmetry in live fleet measurements), sharing a single
  account still blocks arriving Keepers whenever active `Background` calls fill
  the pool.
- Allocate a dedicated HTTP account or local runtime (see
  [Several accounts of one catalog provider](#several-accounts-of-one-catalog-provider)
  below) to `[runtime.exact_output_lanes.librarian_exact]` and
  `[runtime.exact_output_lanes.librarian_memory]`, removing shared Keeper seats
  from their `slots`. With dedicated seats and
  `admission-priority-run-limit` unset, Librarian uses the full slot capacity
  when idle and never delays Keepers.
- On single-key or single-subscription hosts without a separate runtime, set
  `enabled = false` on optional `[runtime.exact_output_lanes.librarian_memory]`.
- At config load, MASC checks enabled `librarian_exact` and `librarian_memory`
  `slots`, HTTP and CLI alike, against Keeper-reachable runtimes and logs
  overlap warnings if both share the same account or credential identity.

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
occasional turn. Use the existing provider table and its actual account
capacity. For example, an operator sharing a concurrency pool of four who
intentionally permits one waiting `Background` request only after every `16`
foreground grants (rather than every `1` or `4`) can configure:

```toml
[providers.ollama_cloud]
# Keep the endpoint and credentials already configured here.
# Omit this key on dedicated accounts or when Keepers should always drain ahead of Background.
admission-priority-run-limit = 16

[ollama_cloud.chat_model]
max-concurrent = 4

[ollama_cloud.memory_model]
max-concurrent = 4
```

The binding names are examples. Leave `admission-priority-run-limit` unset when
strict Keeper-first ordering is desired. Every admitted binding sharing that
endpoint and credential must agree on the account allowance. A run limit on an
account without any `max-concurrent` binding is rejected. A binding with no
permit declaration bypasses admission and cannot benefit from queue ordering.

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
was granted or the wait expired. Immediately admitted calls do not emit a wait
record. Background grants and completed Librarian runs must continue alongside
foreground Keeper responses, tool continuations, and Standard judgment lanes.

Use `Streaming_first_chunk.requested_at` and `Streaming_summary.total_ms` to
separate queue delay from the upstream request. A lower queue count can include
expired requests; it does not establish successful throughput. One successful
stream is also distinct from a complete final answer or sustained fleet health.

## Recover a hosted token sample

`masc runtime-token-sample` prints a status command to stderr before it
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
for the account's dialect, capabilities and request policy, and the account can
be an Exact-output lane slot. Permits, quota windows and slot rests stay per
account, because they are keyed by credential and runtime id, not by the
catalog row.

```toml
[providers.claude_a]
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
catalog-provider = "claude"
exact-body-timeout-s = 1200.0
[providers.claude_a.credentials]
type = "env"
key = "ANTHROPIC_API_KEY_A"

[models.haiku]
api-name = "claude-haiku-5-5"

[claude_a.haiku]
max-concurrent = 4
```

- Remove `kind` when you add `catalog-provider`: the catalog owns it, and a
  file that states both is refused with the key to remove. `endpoint` and
  `request-path` still override the catalog's values when written.
- Write the row id exactly as the catalog spells it (`claude`, not `Claude`
  or an alias). The exact-output resolver matches the id as written, so
  another spelling is refused with the id to write.
- A `catalog-provider` that names no catalog row refuses the whole file, as a
  binding that names a missing `[providers.<id>]` row does. So does a provider
  whose own id is already a catalog row. These checks run for a provider an
  enabled binding names.
- The setup wizard and model discovery still look the account up by its own
  id, so their model list and context window for it come from runtime.toml,
  not from the catalog row.
- An official client (`claude-code`, `codex-app-server`, …) may not declare it.
- A lane slot the catalog cannot admit is left out at boot, and the lane runs
  with the slots that remain. The deployment preflight refuses the same
  runtime.toml and names the lane, the slot's position and id, and what to
  write, so an install does not quietly shorten a lane. That covers an
  account without `catalog-provider` and a binding that resolves to no
  catalog row. With the default catalog, an id that names no runtime is
  refused earlier, at load. A slot whose binding or provider is switched off
  with `enabled = false` is left out on purpose: boot logs it as turned off
  and the preflight passes it. A lane switched off with `enabled = false` is
  not checked.
- The admission wait record carries the catalog row in its provider field, so
  `masc:provider_admission:waited` no longer separates these accounts by
  provider.

## Coordinating sends from separate hosts

Cooperating workers can use one workspace server as their dispatch authority for
a named host account. Its SQLite ledger lives on the authority's local disk.
Built-in native Ollama and OpenAI Responses HTTP bindings can use this authority for each Keeper,
Exact and standalone sample generation. Each host retains its process scheduler.
Every sender sharing the upstream plan needs the same authority and account name.

The workspace's local operator provisions the ledger with
`POST /api/v1/provider-dispatch/authority` and body `{}`. The returned
`authority_id` identifies this particular ledger. Pin that ID and the server's
authenticated HTTPS origin in each participating worker. Provisioning a healthy
authority returns its original ID.

Declare the worker settings below on each participating provider.
Use the authority ID returned by provisioning and the credential file for a
service delegated to this account. Create the worker directory with mode 0700
on durable local storage. The credential file must be owner-private. The
control timeout bounds each HTTPS exchange with the authority.

```toml
[providers.ollama-team]
# Alongside this provider's existing native protocol and endpoint settings.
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
The local operator may also act as a sender. Only capped host bindings in the
published runtime catalogue supply capacity for this API.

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
