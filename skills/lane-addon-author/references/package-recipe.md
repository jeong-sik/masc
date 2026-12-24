# Package recipe

Use the current MASC repository `addons/protocol.py` and a small existing package
as a transport reference; record the revision copied. The protocol is ordinary
MCP stdio. [The wire contract](#wire-contract) below states it without Python,
with the rules the host enforces. Do not add host-side dispatch for your domain.
The package owns its `observe` implementation, declared output ports and
optional action schema.

Package files normally include `lane.toml`, worker source, transport code and
behavior tests. A container package also has a `Dockerfile`. Keep any package Skills under the directory
explicitly named by `[world.skills].directory`; their resources must live under
the respective Skill directory.

## Manifest and installation are separate

`lane.toml` describes the package:

```toml
id = "document-changes"
revision = "0.1.0"
title = "Document changes"
contributions = ["observe", "derive"]
image = "document-changes:0.1.0"
command = ["python3", "server.py"]

[resources]
cpus = 0.5
memory_bytes = 134217728
pids = 16
max_reply_bytes = 4194304

[world.outputs.changes]
lanes = ["changes"]
```

This example is a container package. A package with `runtime = "host_process"` runs an
installed executable on the host: it omits `image`, and its `[resources]` holds only
`max_reply_bytes`.

`command` names any executable that follows the wire contract; `python3` is the
example's choice. `msx-machine` and `dos-machine` run OCaml binaries, and
`dos-world` runs Node and also declares `act`, which this recipe's wire contract
does not cover.

Resource values above are an example worker allocation, not task or Keeper
budgets. Choose them for the package workload. Prefer an immutable image identity
for deployment. Use Docker `CMD` when the host supplies the explicit command;
a duplicated `ENTRYPOINT` can cause a different program invocation.

An installation TOML requires `id`, `run_id`, `[binding]` and exactly one of
`manifest_path` or `package` (a package this server carries). It may also carry
`enabled`, `arguments`, `tool_hooks`, `exact_outputs`, `max_exact_in_flight`,
`operator_authority` (a `host_process` package needs it set to `true`) and `webhooks`.
Any other key is refused. Its sources use typed `snapshot_file`, `browser_document`,
`msx_capture`, `dos_capture` or `lane_output` connections. Read current tool/schema documentation
for required fields; do not infer source kinds from filenames. Relative manifest
and snapshot paths resolve against the installation TOML directory.

## Input and presentation

Optional `[interface]` entries `binding_schema` and `presentation` are JSON text
inside TOML strings. Binding schemas describe an object using the host's supported
JSON Schema subset, including the package's `sources` array. Unsupported keywords
are rejected. The host validates before starting the worker, but the worker still
validates domain data received from sources.

Presentation contains `description`, `readings` and optional `actions` (row actions;
they need `world.actions.tool`). Each reading has package-local
`lane_id`, a nonempty exact field `path` array, `label`, optional `unit`, and
`format` (`text`, `number`, `boolean`, `json`). Labels do not grant authority.
Missing or wrongly typed values must remain unavailable, rather than zero.

## Wire contract

The host starts the worker and talks to it over stdin and stdout. This section
states what `addons/protocol.py` implements for observation and derivation
workers, and the rules the host applies to the result, in terms any language can
follow. A worker that declares Exact outputs, host requests or
actions also uses the surfaces in
[TOML installation](../../../docs/guides/lane-addon-toml.md) (`world.exact_protocol`)
and [the action contract](../../../docs/guides/lane-world-actions.md); they are
not covered here.

**Framing.** stdin and stdout carry UTF-8 JSON-RPC 2.0, one message per line,
each ending in `\n` with no raw newline inside. stdout carries protocol messages
only; write logs to stderr. A message without `id` is a notification and gets
no reply. A message with `result` or `error` and no `method` is a response and
is ignored unless the worker is waiting for one (see sampling). JSON numbers
must be finite and strings valid UTF-8. Echo a request's `id` unchanged,
including its JSON type. The host ignores a reply with `"3"` for request `3`.
Keep serving calls until stdin closes.

**Methods.** The host sends `initialize`, the `notifications/initialized`
notification, then `tools/list`. Include `lane_observe` on the first page in
`result.tools`. The reference worker advertises a `name` and JSON Schemas for
the arguments (`inputSchema`) and structured result (`outputSchema`).

| Method | Reply |
|---|---|
| `initialize` | `protocolVersion` `"2025-06-18"`, `capabilities` `{"tools": {}}`, `serverInfo` `{name, version}` |
| `ping` | `{}` |
| `tools/list` | one tool, `lane_observe`, with `inputSchema` and `outputSchema` as below |
| `tools/call` | runs `lane_observe`; another tool name or non-object `arguments` gets error `-32602` |
| anything else | JSON-RPC error `-32601` |

Malformed JSON gets error `-32700` with `id` `null`. A request that is not valid
JSON-RPC 2.0 gets `-32600`; invalid params get `-32602`.

For a worker that accepts an empty source list, the host sends this line to
stdin and the worker writes the next line to stdout. Flush after each reply.

```jsonl
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"lane_observe","arguments":{"binding":{"sources":[]},"sources":[]}}}
{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"No sources"}],"structuredContent":{"rows":[],"coverage":[]},"isError":false}}
```

**Input.** `arguments` holds `"binding"` (object) and `"sources"` (array of
sources). A package that declares an action tool also gets `"context"`. Ignore
keys you do not know, in `arguments` and in each source. Each source has
`source_id` and `incarnation` (strings), `cursor` (string or null), `complete`
(boolean), `detail` (string or null) and `observations` (array of objects). The
host may add `snapshot_evidence`. `protocol.py` rejects an empty `source_id`,
`incarnation`, `cursor` or `detail`. The fields mean what the
[source contract](#source-contract) says. The sources
together can fill `max_reply_bytes`, and the binding and the JSON-RPC wrapper
come on top, so do not cap the stdin line at `max_reply_bytes`.

**Output.** A successful call returns
`{"content": [{"type": "text", "text": <text>}], "structuredContent": {"rows": [...], "coverage": [...]}, "isError": false}`.
`protocol.py` sends the JSON text of `structuredContent` as `<text>` unless the
package supplies its own summary.

- A row has exactly `id`, `lane_id`, `kind` (`event`, `value` or `relation`),
  `title`, `observed_at` (number), `subject_id`, `clock` (null, or
  `{domain, value}` strings), `actor` (string or null), `fields` (object),
  `evidence` (array of `{uri, sha256}` where `sha256` is a lowercase digest or
  null) and `related_ids` (array of strings).
- A coverage entry has exactly `source_id`, `incarnation`, `cursor`, `complete`
  and `detail`. The values come from the source it describes; `detail` may carry
  an added note, such as which observation kinds the package skipped.
- The host reads the observation from `structuredContent`. The default output
  schema in `protocol.py` allows only `rows` and `coverage`. A package that
  also sends [`artifacts`](../../../docs/guides/lane-world-actions.md#artifact-output)
  should include them in its output schema.
- Bad `binding` or `sources` content is a result with `"isError": true` and a
  text message. The host accepts an omitted `isError` but treats `isError: true`
  or missing `structuredContent` as a failed observation for every source.

Any of these conditions causes the entire observation to fail.

- A string in a row or coverage entry is empty or contains only whitespace.
  This check skips values inside `fields`.
- Two rows in the result share an `id`.
- A row repeats a key in `fields`.

**Machine input history.** A machine worker can transfer the inputs captured
with a frame when the host owns an artifact store. Set `fields.input_history`
to an object such as `{"incarnation":"boot-1","entry_count":12}`. Use exactly
these two keys, a nonempty incarnation string and a nonnegative integer count.
Keep the captured prefix available through
[`lane_machine_inputs`](../../../lib/machine_input_history/machine_input_history.ml).
The count cannot decrease within an incarnation.

The host fetches missing records in pages, stores them and replaces
`input_history` with `input_ledger`. It also appends the reference to the
row's `evidence`. The observation fails if the store is missing, the descriptor
is invalid, the row supplies both keys, or the transfer or write fails.
Use another key for ordinary data.

A row whose `lane_id` is not in the `lanes` of a declared `[world.outputs.<name>]`
does not appear in that output.

**Reply size.** The manifest's `[resources].max_reply_bytes` bounds each reply
line, counting the `\n`. The check is mandatory: the host closes the connection
on a longer line, and the call fails. The host also measures the output again
after it prefixes every `lane_id` with `<instance>/` and every row `id` and
`related_ids` entry with `<instance>/<seq>/`, and fails the observation if that
size is over `max_reply_bytes`. Leave headroom below the line bound.
`protocol.py` puts two copies of the output in its reply (`content` and
`structuredContent`); a worker with a short `content` text has more room.

A manifest can pass the value to the worker
with the `{max_reply_bytes}` placeholder, which must be a whole argument after the
executable in `command`. To check the size before writing to stdout, pass the
limit as `max_reply_bytes` to `protocol.py`’s `serve` function. Only then does it
replace an oversized `tools/call` reply with an `isError` result and other
oversized replies with error `-32603`. If the error cannot fit, the worker stops.

**Sampling (optional).** Sampling requires a container worker, a configured host
broker and `model_access = "host_sampling"` under `[interface]`, and the binding
must hold a non-blank `model_route`. Check for
`capabilities.sampling` in the host's `initialize` request. During a
`lane_observe` call the worker can send `sampling/createMessage` with a unique
string `id`, then reads lines until the response with that `id`. `protocol.py`
treats a response with another `id` as an error. While it waits, a host
notification is skipped and a host request with a `method` gets a reply: `{}`
for `ping`, error `-32000` for anything else. The request and the response must
each fit the same byte bound; `protocol.py` uses `max_reply_bytes`.

The host refuses sampling outside `lane_observe`. In `params`, send `messages`
and a positive integer `maxTokens`. Omit `includeContext` or set it to `"none"`.
Do not ask for stop sequences or tools; the host refuses them. A successful
result includes request and outcome references in `_meta["masc.lane_sampling"]`.
The host fails an observation whose row cites a model request recorded for
different inputs. A failure comes back as a JSON-RPC error with code `-32603`.
Its `error.message` may encode JSON with `status` (`host_error`,
`invalid_response` or `outcome_unknown`) and `evidence`. It can also be plain
text, even after a model call, if the host cannot retain the outcome or fit the
response. Treat missing evidence as unconfirmed.

For the host's rules, the code under `lib/lane_addon/` decides. For the Python
helper, `addons/protocol.py` does. Where this section disagrees with either,
fix this section.

## Source contract

A snapshot envelope contains `source_id`, `incarnation`, nullable `cursor`,
`complete`, nullable `detail` and `observations`. The envelope source ID must equal
the binding source ID. Preserve source revision separately from capture time.
Retain evidence hashes and resolve result references back to those bytes.

Collectors should atomically replace snapshots. Failed capture publishes explicit
incomplete coverage so an old success cannot masquerade as current evidence.
Reject nonfinite JSON numbers. A damaged previous snapshot must not prevent a
valid current capture from replacing it. Preserve the existing bytes for identical
source identity/cursor only when the capture contract says those identify the
same data.

Test the worker through MCP, not only its calculation functions: initialization,
tool discovery, observe input and output schema, missing source, incomplete source,
real representative input and a source change. Test action review and failure
receipts if actions exist. Evidence coverage and the claimed output scope must
agree.

## CI and operator handoff

Use the project's CI to run behavior tests and, for a container package, build/save
the exact image. Record source SHA, CI URL, image digest and test scope. If CI is blocked by billing or
infrastructure, retain that failure and keep image readiness unverified.

Use `masc_lane_declaration_read` and `masc_lane_declaration_save` for revision-aware
installation. Create must not replace an existing file; save requires
`expected_source_revision`, the `source_revision` that read returned. Inspect applied revision and instance phase, then use
`masc_lane_slice` and `masc_lane_evidence` to inspect retained output and sources.

For subscription-capable hosts, discover `masc_lane_updates`; inspect/save the
workspace subscription configuration, then have the actual subscribed Keeper read
and acknowledge its receipt. Management identity must not impersonate that reader.
A new worker incarnation starts a distinct observation sequence.
