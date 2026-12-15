# Package recipe

Use the current MASC repository `addons/protocol.py` and a small existing package
as a transport reference; record the revision copied. The protocol is ordinary
MCP stdio, and [the wire contract](#wire-contract) below states it, with the
rules the host enforces, without Python. Do not add
host-side dispatch for your domain. The package owns its
`observe` implementation, declared output ports and optional action schema.

Package files normally include `lane.toml`, worker source, transport code,
`Dockerfile` and behavior tests. Keep any package Skills under the directory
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

`command` names any executable that follows the wire contract; `python3` is the
example's choice. `msx-machine` and `dos-machine` run OCaml binaries, and
`dos-world` runs Node and also declares `act`, which this recipe's wire contract
does not cover.

Resource values above are an example worker allocation, not task or Keeper
budgets. Choose them for the package workload. Prefer an immutable image identity
for deployment. Use Docker `CMD` when the host supplies the explicit command;
a duplicated `ENTRYPOINT` can cause a different program invocation.

An installation TOML contains exactly `id`, `run_id`, `manifest_path` and
`[binding]`. Its sources use typed `snapshot_file`, `browser_document`,
`msx_capture`, `dos_capture` or `lane_output` connections. Read current tool/schema documentation
for required fields; do not infer source kinds from filenames. Relative manifest
and snapshot paths resolve against the installation TOML directory.

## Input and presentation

Optional `[interface]` entries `binding_schema` and `presentation` are JSON text
inside TOML strings. Binding schemas describe an object using the host's supported
JSON Schema subset, including the package's `sources` array. Unsupported keywords
are rejected. The host validates before starting the worker, but the worker still
validates domain data received from sources.

Presentation contains `description` and `readings`. Each reading has package-local
`lane_id`, a nonempty exact field `path` array, `label`, optional `unit`, and
`format` (`text`, `number`, `boolean`, `json`). Labels do not grant authority.
Missing or wrongly typed values must remain unavailable, rather than zero.

## Wire contract

The host starts the worker as a child process. This section describes what
`addons/protocol.py` implements for observation and derivation workers, in terms
any language can follow. A worker that declares Exact outputs, host requests or
actions also uses the surfaces in
[TOML installation](../../../docs/guides/lane-addon-toml.md) (`world.exact_protocol`)
and [the action contract](../../../docs/guides/lane-world-actions.md); they are
not covered here.

**Framing.** stdin and stdout carry UTF-8 JSON-RPC 2.0, one message per line,
each ending in `\n` with no raw newline inside. stdout carries protocol messages
only; write logs to stderr. A message without `id` is a notification and gets
no reply. A message with `result` or `error` and no `method` is a response and
is ignored unless the worker is waiting for one (see sampling). JSON numbers
must be finite and strings valid UTF-8. Echo a request's `id` back unchanged,
with its JSON type: the host sends integers and matches a reply by an equal
`id`, so a worker that turns the `id` into a string is never answered. The
worker is long-lived: it serves one call after another until stdin closes.

**Methods.**

| Method | Reply |
|---|---|
| `initialize` | `protocolVersion` `"2025-06-18"`, `capabilities` `{"tools": {}}`, `serverInfo` `{name, version}` |
| `ping` | `{}` |
| `tools/list` | one tool, `lane_observe`, with `inputSchema` and `outputSchema` as below |
| `tools/call` | runs `lane_observe`; another tool name or non-object `arguments` gets error `-32602` |
| anything else | JSON-RPC error `-32601` |

Malformed JSON gets error `-32700` with `id` `null`. A request that is not valid
JSON-RPC 2.0 or has invalid params gets `-32602`.

**Input.** `arguments` holds `"binding"` (object) and `"sources"` (array of
sources). A package that declares an action tool also gets `"context"`. Ignore
keys you do not know, in `arguments` and in each source. Each source has
`source_id` and `incarnation` (non-empty strings), `cursor` (non-empty string or
null), `complete` (boolean), `detail` (non-empty string or null) and
`observations` (array of objects). The host may add `snapshot_evidence`. The
fields mean what the [source contract](#source-contract) says. The sources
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
- `structuredContent` is the only field the host reads on success. It may also
  carry `artifacts` (see the [add-on README](../../../addons/README.md)); no other key.
- Bad `binding` or `sources` content is a result with `"isError": true` and a
  text message, not a JSON-RPC error. The host treats `isError: true`, and a
  result without `structuredContent`, as a failed observation for every source,
  not only the bad one.

The host also rejects, as a failed observation:

- a row or coverage string that is empty or only whitespace, including `id`,
  `lane_id`, `title`, `subject_id`, `actor`, `related_ids` entries, evidence
  `uri` and `sha256`, `cursor` and `detail`;
- two rows with the same `id` in one result;
- a row whose `fields` object repeats a key.

A row whose `lane_id` is not in the `lanes` of a declared `[world.outputs.<name>]`
does not appear in that output.

**Reply size.** The manifest's `[resources].max_reply_bytes` bounds each reply
line, counting the `\n`. The check is mandatory: the host closes the connection
on a longer line, and the call fails. A manifest can pass the value to the worker
with the `{max_reply_bytes}` placeholder, which must be a whole argument after the
executable in `command`. `protocol.py` replaces an oversized `tools/call` reply
with an `isError` result, and any other oversized reply with error `-32603`.

**Sampling (optional).** The host offers `capabilities.sampling` in `initialize`
only when the manifest sets `[interface] model_access = "host_sampling"`. Then a
derivation worker may ask the host for a model completion while it handles a
`tools/call`. It writes one `sampling/createMessage` request with a unique
string `id`, then reads lines until the response with that `id`. `protocol.py`
treats a response with another `id` as an error. While it waits, a host
notification is skipped and a host request with a `method` gets a reply: `{}`
for `ping`, error `-32000` for anything else. The request and the response must
each fit the same byte bound; `protocol.py` uses `max_reply_bytes`.

The host refuses a sampling request made outside a `lane_observe` call, one whose
`includeContext` is anything but `none`, and one whose `maxTokens` is not
positive. A refusal or failure comes back as a JSON-RPC error whose message is
text; for a failure after the host started the model call it is JSON with
`status` and `evidence`. `addons/fusion-compute/server.py` is the working example.

When `addons/protocol.py` and this section disagree, the code is right; fix this
section.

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

Use the project's CI to run behavior tests and build/save the exact image. Record
source SHA, CI URL, image digest and test scope. If CI is blocked by billing or
infrastructure, retain that failure and keep image readiness unverified.

Use `masc_lane_declaration_read` and `masc_lane_declaration_save` for revision-aware
installation. Create must not replace an existing file; save requires the opaque
revision returned by read. Inspect applied revision and instance phase, then use
`masc_lane_slice` and `masc_lane_evidence` to inspect retained output and sources.
Do not compute an opaque revision from raw-file SHA unless that exact API contract
specifies it.

For subscription-capable hosts, discover `masc_lane_updates`; inspect/save the
workspace subscription configuration, then have the actual subscribed Keeper read
and acknowledge its receipt. Management identity must not impersonate that reader.
A new worker incarnation starts a distinct observation sequence.
