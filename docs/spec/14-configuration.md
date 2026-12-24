---
status: reference
---

# Configuration

> Part of: [SPEC-INDEX](./SPEC-INDEX.md)

For Dashboard editing, draft retention, revision conflicts and workspace changes,
see [runtime.toml drafts](../guides/runtime-toml-drafts.md).
For every key of the tables that say which model answers (accounts, services, orders
and MASC's own jobs), see
[Runtime TOML reference](../RUNTIME-TOML-REFERENCE.md).
For configuration-preserving Exact Lane activity and its Required/Optional
boundary, see [Exact Lane activity](../guides/exact-lane-activity.md).

## 1. SSOT and path boundary

Configuration is loaded from the selected `BasePath` and decoded into a typed,
immutable snapshot. There is one canonical key for each setting. Environment
variables do not duplicate ordinary product settings; they are reserved for
process-launch concerns that cannot live in the checked configuration and must
be documented at that boundary.

Unknown keys, invalid variants, unresolved references, and decode errors fail
explicitly. Reload builds and validates a complete new snapshot before an
atomic swap. On failure, the prior snapshot remains active and the error is
observable.

## 2. Boundary ownership

| Configuration | Owner | Rule |
|---|---|---|
| provider/model catalog and call features | agent core | generic; imports no MASC concept |
| accounts, services and orders | MASC runtime config | a Keeper names an order; no vendor branches |
| Keeper instructions/world/runtime | MASC Keeper config | one immutable snapshot per Keeper cycle |
| Tool descriptors and schemas | registered tool modules | no parallel policy table |
| Gate mode and judge runtime | MASC Gate config | generic, no product/tool cases |
| Scheduler conditions | MASC Scheduler | explicit time/event expressions |
| Connector bindings | Connector config | typed external space identity |
| Fusion panel/Judge | Fusion config | explicit members, each the name of an order |

Checked-in constants are preferred when a value is an invariant rather than an
operator choice. Configurability is not added speculatively.

## 3. Which model answers a Keeper

`.masc/config/runtime.toml` says it in four kinds of table:

1. `[providers.<account>]` — one login, one key or one server: the protocol, the endpoint or command, and the account home or credentials;
2. `[runtime.services.<service>]` — which accounts answer for a service, in which order, and under `models` what a model is when the catalog does not say;
3. `[runtime.orders.<order>]` — the steps of an order, each a service and a model with its effort;
4. the places that name an order or a step — `default`, `spare` and `max-context` of `[runtime]`, `[runtime.assignments]`, `[runtime.exact_output_lanes.<job>]`, `[runtime.addon_exact_lanes.<declaration>.<output>]` and `[runtime.media]`.

[Accounts, orders and models](../guides/models.md) explains them with
examples and says how to change them on a screen.

MASC's own jobs, the internal jobs of the [glossary](00-glossary.md), are `librarian_exact`,
`hitl_auto_judge`, `board_attention_exact`, `verifier_exact`,
`candle_appraiser`, `librarian_memory` and `workspace_memory_curator`. Board Attention and HITL are
Required; the other jobs are Optional according to `Standalone_lane.obligation`.

`librarian_memory` is the lane the Librarian asks through for one Keeper's
Memory changes. It is a separate table from `librarian_exact`: the two ask
different questions with different output sizes. A new workspace states its
`max_output_tokens` alone, so it asks the models of the default order. An enabled
table must declare `max_output_tokens`, or runtime.toml refuses to load. Its asks keep
no per-ask run record.

`workspace_memory_curator` is the lane the in-process World Memory curator
asks through, for classification and for the briefing. A new workspace has it
off. Without this table the curator asks the models of the default order; declaring
`librarian_memory` does not start it. Its asks
keep no run record: what the curator committed is in the World Memory log and
ledger. The curator does not read the Addon tables.

A Keeper names an order in `[runtime.assignments]`, and uses `[runtime].default`
without a line there. A turn calls the accounts of the first step one after another,
then those of the next step — an explicit ordered membership, not a health tier,
score, or vendor-specific branch. An account that failed on timeout, 5xx or
network is deprioritized behind the remaining healthy ones until it answers
(`#36935`, `#43375`). One refused for a rate limit or quota stays behind them
until the time the provider stated, or the fallback floor (429) or cap (quota)
when it stated none (RFC-provider-path-rest §3.3); an answer ends a rate limit
or an unstated quota sooner. An account of a service that takes a key names it in
`[providers.<account>.credentials]`; a turn goes past an account without that table
(`#42927`, `#42933`). Provider outcomes are recorded and returned to the
Keeper/LLM; MASC does not turn them into cooldown or admission policy.

Per-Keeper deployment files live at `<base-path>/.masc/config/keepers/<name>.toml`
and declare `[keeper]` (`instructions`, `mention_targets`, `board_interests`,
`activation_mode`, `sandbox_profile`, `sandbox_image`, `microvm_backend`,
`remote_endpoint`), and `[keeper.tools]` (such as official-client
`native = "read" | "full"` posture). Workspace settings such as
`[sandbox].microvm_dns` and `[exec.ssh.endpoints.<name>]` live in
`runtime.toml`. See [Choose a Keeper sandbox](../KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox)
for profile-specific fields and setup.

Additional workspace capability setup is provided by `masc web-search-setup`
and `masc browser-lane-setup`.

Runtime declarations describe capabilities reported by agent core, including text,
tool use, reasoning/thinking, multi-turn, image/audio/voice, streaming, and
structured output. MASC must not guess these features from model-name strings.

### Request path

An HTTP account may declare `request-path` as an endpoint-relative absolute
path, for example `/responses` or `/v1/responses`. It cannot contain an origin,
query, fragment or whitespace. Without it the provider catalog or the protocol
decides. An OpenAI-compatible Responses path selects the Responses
request and response codec. The path is part of connection identity, so chat and
Responses endpoints cannot accidentally reuse each other's connection.

### Context window

The window of a call is the one of its model: `max-context` of the model's table
under `[runtime.services.<service>.models]`, never more than the catalog says, or else
the catalog's. `max-context` of the account narrows it, and so does the one of the
order, or of `[runtime]` when the order states none. Nothing makes a window wider.
[How wide a turn is](../RUNTIME-TOML-REFERENCE.md#7-how-wide-a-turn-is) has the rules.

The same model can therefore serve different windows without being described twice:

```toml
[runtime]
default = "main"
max-context = 200000

[runtime.orders.main]
steps = [{ service = "codex", model = "gpt-6.2-sol", effort = "medium" }]

[runtime.orders.long]
steps = [{ service = "codex", model = "gpt-6.2-sol", effort = "medium" }]
max-context = 400000
```

These values declare deployment intent; they do not prove an account supports
that window. The resolved MASC window is passed to Codex on start and resume,
independently of the selected account home's config. `/api/v1/runtime/resolved`
reports the window of each call and whether the settings or the catalog decided it.
Signing in to an account does not change it.

### Official-client accounts

Claude Code, Codex, Antigravity and ACP official clients own their model/tool
loops. MASC owns which order a Keeper uses, durable session bindings, attached MASC
tools and process lifetime. Select the account used by the server process; a browser
login on a separate machine does not select that account.

| Client | Provider protocol | Account selection |
|---|---|---|
| Claude Code | `claude-code` | `account-home` selects `CLAUDE_CONFIG_DIR` |
| Codex | `codex-app-server` | `account-home` selects `CODEX_HOME` |
| ACP (`agy`, `kimi`, `vibe-acp`, `muse acp`, `grok agent stdio`) | `acp` | Driver-native login (e.g. host keyring / CLI config) or optional file credential (`oauth_source` for Antigravity) |

`masc setup` and the **Models** screen connect the official clients. An
`account-home` that the file declares stays as it is. For Claude Code and Codex, a
login that a person made on the server's computer is one account, and each login made
through MASC is another one, in a folder of its own under `.masc/official-clients/`.
The other clients keep one login on a computer. No request sends a folder, a
credential path or a command: a new account names a login that is there, or one that
has just finished.

## 4. Gate modes

Gate configuration (`.masc/gate/`) is deliberately small:

```text
mode = Always_allow | Auto_judge | Manual
```

- `Always_allow` dispatches after the owning domain's objective invariants.
- `Auto_judge` calls the configured LLM and persists verdict, rationale,
  provenance, and correlation.
- `Manual` persists nonblocking HITL and returns `Deferred`.

Configuration contains no risk hierarchy, risk score, privileged actor,
product-specific credential/repository case, tool-name allowlist, or automatic
Keeper pause/stop. Gate mode is not a second tool catalog.

## 5. Scheduler and Connector

Scheduler entries contain an explicit typed time/event condition, target
Keeper, and stimulus payload. Triggering appends to that Keeper's durable lane.
A busy Keeper keeps the item queued; Scheduler does not skip or pause it based
on an idle score, cooldown, fleet pressure, or recent activity.

Connector entries bind a connector implementation to an explicit external
space and channel identity. Secrets/credentials remain at the connector's
credential boundary. Core MASC configuration does not recognize Discord,
GitHub, or another product in authorization logic.

## 6. Fusion

Fusion configuration declares panel members and a Judge runtime explicitly.
Each member result or failure is durable; the Judge receives the complete
available evidence asynchronously. There is no minimum response quorum,
majority authority, fixed concurrency budget, token budget, or semantic timeout
formula. The conclusion leaves through the `out.settled` or `out.degraded` jack
of the preset's Patchbay module, and the cables there decide who receives it.

Judge-of-Judges is a wiring of the same Fusion seats in Patchbay, not a new
hierarchy.

## 7. Observability

Every loaded snapshot has a stable revision and source path. Reload success and
failure, runtime resolution, Gate mode, Scheduler trigger, Connector binding,
and Fusion member/Judge selection are recorded with correlation and provenance.
Secrets are redacted at the typed secret boundary, not by substring matching.

## 8. Required invariants

- `INV-CONFIG-001`: one canonical key and one typed owner per setting.
- `INV-CONFIG-002`: all paths derive from `BasePath`.
- `INV-CONFIG-003`: reload is validate-then-atomic-swap.
- `INV-CONFIG-004`: agent core remains free of MASC concepts.
- `INV-CONFIG-005`: Tool descriptors are the tool-surface SSOT.
- `INV-CONFIG-006`: semantic Gate decisions use the configured LLM.
- `INV-CONFIG-007`: no config value automatically pauses/stops a Keeper.
- `INV-CONFIG-008`: Scheduler, Connector, Fusion, and Gate failures are local
  and observable.

### Interactive official-client account login

A TUI or a browser connected to the server can sign in to Codex, Claude Code,
Antigravity, Kimi Code and Mistral Vibe. Login runs in the
selected account's environment. It never changes the server environment or sends
operator input to a Keeper.

`POST /api/v1/setup/host-accounts/login` (the operator) and
`POST /api/v1/setup/accounts/login` (a person) accept `integration_id`, the name of
an account of runtime.toml, and an optional `terminal_size`. For a new account the
operator sends `service` in place of `integration_id`, such as `codex` or
`claude-code`:

- An operator's login through a Codex or Claude Code account signs in again to the
  `account-home` that account declares. An account that declares none runs on the
  sign-in of the user who runs the server, and its login is refused.
- An operator's login through an account of the file also needs `expected_scope_id`, the
  `scopeId` that `Query.modelSettings` gives of the account. When the file has another
  login there by now, or the request says none, nothing starts and the answer is 409
  `runtime_account_changed`.
- An operator's login for a service makes a new account home.
- A login of an ACP client signs in to the one account its host store keeps.
- A person's login always makes a new account.

The server catalog chooses the executable. Browser paths and shell commands are
not accepted.

The response is SSE: `started` identifies the login and its recovery receipt;
`output` carries what a CLI writes to its pipes, chunk by chunk; `screen`
carries the 80 x 24 screen of a CLI that runs in a terminal, its rows down to
the last that shows text with SGR styles and OSC 8 hyperlinks, and replaces
the screen before it; `input_ready` acknowledges delivered
input; `complete` returns an account reference and an authentication observation;
`error` reports an incomplete operation. These instructions and inputs are
transient and are not copied into logs or transcripts.

- `POST /api/v1/setup/accounts/login/<id>/input` accepts `{kind:"text",text:...}`
  or `{kind:"key",key:"enter"|"up"|"down"|"tab"|"eof"}`. One input is pending
  until acknowledged. A text frame is limited to 64 KiB as a transport resource
  boundary, independently of how long the login takes.
- `POST /api/v1/setup/accounts/login/<id>/cancel` cancels that login.
- `GET /api/v1/setup/accounts/login/<id>` reads the private recovery receipt.
  Controls and receipts require the same authenticated actor and workspace.

The operator's accounts are connected, asked and disconnected through the model
settings. Each of these takes the Admin permission:

- GraphQL `Query.modelConnections` lists what this computer already has (`found`): the
  login of the user who runs the server, logins made through MASC that no account
  uses, keys in the server's environment, and model servers that answer. It also
  lists the services an account can be connected to.
- `POST /api/v1/runtime/models/accounts` connects accounts in one save. `with` says how
  to get in: `own_login`, `kept_login`, `login` (the `login_id` of a login that has
  just finished, of the same caller), `variable`, `key`, or `address`. The new account
  goes to the end of the accounts of its service, and `call` puts a step for it at the
  end of an order. A login, key or address that an account already uses is refused
  (`already_connected`), and so is a login that has not signed anybody in
  (`login_not_finished`).
- `POST /api/v1/runtime/models/check` asks accounts one short question and streams an
  answer for each. A save calls no model.
- `POST /api/v1/runtime/models` takes the change `disconnect_account`. The account
  leaves the file, and a login made through MASC stays on disk, where `found` lists it.
- `POST /api/v1/runtime/models/logins/remove` takes `service` and `kept_login`, and
  removes a login that no account uses. It answers 409 when an account uses it or a
  login or a check runs on it, and 404 when it is not there. runtime.toml is not
  written. A keychain entry Claude Code made for the login stays. The removal is
  audited as `account_home_removed`.
- `GET /api/v1/setup/host-accounts/unused` lists the login folders under
  `<.masc>/official-clients/<client>/<account id>` that no account uses, newest first.
  Each has `client` (`codex` or `claude`), `account_id`, `modified_at` and `account`:
  who is signed in there, read from the login file without starting the client, as
  `{"state": "read", "email"}` or `{"state": "not_read"}`. An account uses its
  `account-home`, or without one the folder its client takes from `CODEX_HOME` or
  `CLAUDE_CONFIG_DIR`. A link, a folder that other users can reach and a person's login
  are not listed.
  The answer also has the `plan` beside the email, the `cause` of a login that was not
  read (`source_unavailable`, `source_unrecognized`, `not_reported`, `invalid_email` or
  `environment_credential`), and `integration_id`, the row of the setup inventory that
  the requests below take, or null.

Five more requests list models for such a login, add it and remove it. No screen calls
them. The two that add write `[models.<id>]` and `[<account>.<model>]` tables, which no
order reads:

- `GET /api/v1/setup/host-accounts/models/<integration_id>` lists the catalog models of
  the client of that row, each with `id`, `api_name`, `reasoning_effort`, `max_context`
  and `supports_image_input`. No account was asked, so
  `account_availability_verified` is `false`.
- `POST /api/v1/setup/host-accounts/add` takes exactly `login_id` and `models`. The
  login must be the caller's and have ended as `authenticated`. The server appends one
  account with the `account-home` of the login, and the tables of each model. The first
  model is the account's `wizard-default`. No order, default or assignment changes. It
  answers 409 when an account declares the folder already, when a model table of that
  name says something else, and when the folder is gone. The answer names `provider_id`
  and the added `runtime_ids`. A refusal with the code `runtime_config_not_written`
  left runtime.toml as it was; a failure without it does not tell.
- `POST /api/v1/setup/host-accounts/unused/check` takes exactly `client` and
  `account_id`, asks the official client, and answers `authenticated`: whether an account
  is signed in there. It answers 409 while a login, a check or a removal runs on the
  folder, and 503 when the client gives no answer; the reason is in the server log.
- `POST /api/v1/setup/host-accounts/unused/add` takes exactly `client`, `account_id` and
  `models`. It asks the client as `check` does, answers 409 unless an account is signed
  in there, and then writes what `host-accounts/add` writes.
- `POST /api/v1/setup/host-accounts/unused/remove` takes exactly `client` and
  `account_id`, and removes the login as `models/logins/remove` does.

A save sends the revision the settings were read at, and is refused with 409 when
runtime.toml changed since.

A login of Codex or Claude Code ends as `authenticated`, which the client itself
observed. A login of an ACP client ends as `login_completed`: its command ended well,
and the login is where that client keeps it. All login receipts retain
`invocation_verified:false`: a login says that somebody signed in, and only an answer
to a question says that the account works. `masc setup` asks the accounts of the
default order in turn before it goes on, and one that answers, or has only used up its
limit for now, is enough.

Cancellation and connection loss preserve already-written credentials and the
non-secret recovery receipt. The reference of a Codex or Claude Code account exists
before the CLI starts, so an interrupted receipt can have one. Such a receipt must not
be presented as successful.
