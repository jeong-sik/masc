# Lane Add-on packages

A Lane Add-on is an installable MASC plugin. Its package can add tools, Skills,
observations, relationships, metrics or actions to an existing run.
The package defines what the worker does. The host manages installation, input
connections, worker lifecycle and retained evidence. The Dashboard has a shared
Lane Add-ons view. A package can use an existing resource or run its own environment.

| Package | Contribution | Resource and state ownership |
| --- | --- | --- |
| [browser](browser/README.md) | Observes connections and routes browser actions through a native `browser-ego` worker, including public browser aliases and per-installation Space bindings. | Host process worker with Space-scoped browser session binding (`binding.space`) and retained observations. |
| [compute](compute/README.md) | Submits, checks and cancels jobs on a Linux Firecracker worker and returns job receipts and files. | A separate `manifest_path` installation uses a configured Linux endpoint and worker ID. The Linux worker owns the VMs and job records. |
| [design-studio](design-studio/README.md) | Draws web pages for Keepers, measures what came out and tells what an edit did to the rest of the page. | A host process with the drafts in its state folder. It draws in a Chromium of the machine. |
| [music-studio](music-studio/README.md) | Lists and inspects Studio projects, creates songs and adds MIDI notes at a save revision. | A host process and the editors share the selected workspace music library. |
| [theme-studio](theme-studio/lane.toml) | Generates a palette through an operator-only model request. | The carried worker keeps its own state. Its [declaration](../docs/examples/lane-addons/theme-studio.toml) requires empty `sources` and `records` arrays. |
| [radio](radio/README.md) | Runs a station-agnostic, multi-channel live broadcast engine with dynamic track search, multi-turn Keeper panel conversations, voice synthesis, and an optional embedded web receiver. | Persistent SQLite broadcast clock, shared verified track catalog, Patchbay wake outputs, and external station configuration. |
| [review-join](review-join/README.md) | Compares distinct role reviews for one request revision and emits changes in review state. | Read-only Python worker over a complete register. The source owns identities, approvals and execution. |
| [source-lineage](source-lineage/README.md) | Traces changed or missing citations through documents, summaries and decisions for Patchbay course 83. | Read-only Python worker over one scoped export. The producer owns current revisions and corrections. |
| [signal-triggers](signal-triggers/README.md) | Turns host signals (such as hardware or local events) into signed inbound triggers for Patchbay cables. | Host process worker (`masc-addon-worker signal-triggers`) bridging configured signal sources into Patchbay. |
| [trpg-table](trpg-table/README.md) | Runs a tabletop role-playing table: holds the state, rolls the dice, and asks for each scene, for what each seat does and for the next story. Patchbay cables choose who answers. | One strict log for each campaign in its persistent state directory as a host process. It offers no tool. |
| [vst-phrase](vst-phrase/README.md) | Retains the native score companion's latest instrument, render and player state. | Shows an explicit local snapshot that the host reads; native VSTs, licenses and audio playback stay with the companion. |
| [msx-machine](msx-machine/README.md) | Owns MSX tools, screen context and play instructions. | Worker-owned emulator and persistent state volume. |
| [dos-machine](dos-machine/README.md) | Owns DOS tools, screen context and play instructions. | Worker-owned emulator and persistent state volume. |
| [candle-appraiser](candle-appraiser/README.md) | Produces Grade, Relation and Weights judgments through the host's Exact runner. | Keeps judgment requests and results in its state folder as a host process. The host validates them and settles the Candle ledger. |
| [dos-world](dos-world/README.md) | Runs a homebrew DOS counter, accepts an optional action and emits guest-state and screen artifacts. | Owns its DOS/WASM machine inside its worker; replacement starts a new machine. |
| [operator-quiz](operator-quiz/README.md) | Asks the operator multiple-choice and written questions from granted Board and repository records. A chosen answer is graded by its key, a written one by the `grade` output. | Keeps sessions, keys and attempts in a log in its state folder; the host retains the read pages, exact outputs, questions and answers. |
| [mac-apps](mac-apps/README.md) | Lets the Keepers that are chosen for it see and use the apps of the Mac that masc runs on, several steps in one call. | A host process that asks macOS. The app that masc was started in needs two permissions. |
| [madeof](madeof/README.md) | Gathers three ideas for a page that explains something with pictures, has them ranked twice and keeps the best two. Keepers ask for them and read them. | A host process with the questions and answers in its state folder. Patchbay cables or model settings choose who answers. |
| [camera](camera/README.md) | Offers a local preview for built-in and external cameras. | The browser owns the video. Patchbay carries preview requests and connection state. |
| [webhook](webhook/README.md) | Exposes signed incoming events and a bound outbound HTTP action to Patchbay. | The host manages keys, signed receipts and HTTP delivery. Direct worker sends fail before effect. |

Removing an observer or metric package leaves the source owner intact. Removing
the DOS package ends its own environment through its worker lifecycle. The host
retains committed output and host-owned evidence after either kind of removal.

## Install and connect

The package's `lane.toml` declares its image, command, contributions, resource
envelope and optional `world` connections. A separate workspace declaration
selects the package with `id`, `run_id`, `manifest_path` and `[binding]`.
The masc server carries the host variants of the DOS and MSX machines
(`dos-machine-host`, `msx-machine-host`), `candle-appraiser`, `webhook`,
`camera`, `operator-quiz`, `signal-triggers`, `trpg-table`, `vst-phrase`, `music-studio`, `design-studio`, `theme-studio`, `mac-apps` and `madeof`. A declaration
selects one of them with `package = "<name>"` instead of `manifest_path`,
and `masc carried-addon-setup` writes its folder. It writes the DOS and MSX
packages only with `--host-packages`, which an install passes when it put
their workers beside masc. The others run on `masc-addon-worker`, which every
install puts beside masc, so they are written without the flag
([TOML installation](../docs/guides/lane-addon-toml.md)). On a Mac it also declares
`mac-apps`, when no declaration names that package.

For a container package, load the image into the runtime selected by its
manifest. `runtime` defaults to `docker` and can select `apple_container`.
A compatible `host_process` manifest instead uses a local MCP stdio executable.
Place the package where MASC can read its manifest and bundled Skills, then save the
workspace declaration under `<resolved-config-root>/lane-addons/`. Resolve
`manifest_path` relative to that declaration's location. Existing reconciliation
installs, updates and removes its worker; a separate manual Attach request is not
required. Saving TOML does not build or download the environment, and desired
configuration is distinct from applied revision and successful observation.
See [TOML installation](../docs/guides/lane-addon-toml.md), the
[MSX declaration](../docs/examples/lane-addons/msx-machine.toml) and
[DOS declaration](dos-world/install.toml).

The [operator guide](../docs/guides/web-lane-addons.md) covers attachment,
[changes to a Keeper turn](../docs/guides/web-lane-addons.md#keeper-컨텍스트는-어떻게-달라지나),
installation and upgrades. Dashboard inventory and observations use a common
surface for all packages.

[Output composition](../docs/guides/lane-output-composition.md) connects a
consumer's `binding.sources` to another installation in the same run using
`kind = "lane_output"` and `selection = "latest_completed"`.
[Named outputs](../docs/guides/lane-output-ports.md) let that source select an
`output_id` declared by the producer: MSX publishes `screen`, DOS publishes
`guest` and vst-phrase publishes `phrase`. Unknown names are unavailable;
a known port with no matching rows is an empty supplied output. Original row
identities and whole-producer coverage remain attached to the selected evidence.

The [package image workflow](../.github/workflows/lane-addon-images.yml) discovers
package Dockerfiles and builds each with `addons` as its build context.

`max_reply_bytes` is declared once and several host limits read it today:
the size of a message the host accepts from the worker, the combined input the
host acquires for the package, the namespaced observation the host retains,
the model request and result it stores for host sampling, the aggregate of
retained evidence it re-reads, and the record it reads back. Packages must
leave room for the host's instance/sequence identity prefixes. A reply that
fits the worker wire limit can therefore be explicitly refused before storage
if namespacing exceeds that observation envelope; relation counts do not
grant extra host storage capacity. Raising it raises every one of those
limits together.

Each container manifest specifies its worker's resource envelope. DOS uses one
CPU, 512 MiB, 64 processes and a 4 MiB maximum reply. A host process has the
reply bound alone. These apply to package environments, not Keeper activity. Qualification
records the applied envelope and measured impact; declarations alone do not
constitute performance acceptance.

The worker publishes its exact container ID before inspection and MCP
initialization, so those operations can be interrupted by explicit detach.
Cleanup is verified only after a successful Docker query confirms that the exact
container is absent. After a host restart, recovery verifies the retained
container ID and ownership label before removal. If the create receipt has no
container ID, recovery finds this instance's deterministic container name,
verifies the exact name and ownership label, and removes the resolved ID.
An unavailable Docker daemon or mismatched ownership leaves cleanup incomplete.
Package lifecycle tests cover blocked inspection, initialization, observation,
and lost-receipt recovery; CI and live qualification establish the actual result.

## Skills and optional actions

MSX and DOS declare `[world.skills] directory = "skills"`.
Their bundled instructions and script/reference resources join the existing
workspace Skill catalog as read-only sources. `keeper_skill` reads selected
bytes and reports their identity; resource reads report a separate SHA-256.
Reading a helper does not execute it, add controls or force instructions into a
Keeper turn. Sources use the existing configured Skill resource-read bound and
selection rules. The installation guide describes this read path.

Installing a package does execute its declared `command` in its worker. A
package can additionally declare `act` and `[world.actions] tool = "lane_act"`
to accept explicit requests through the common action surface. Request receipts
distinguish durable acceptance, dispatch and the package's reported outcome;
confirmation still needs its stated evidence. The
[world connection and action contract](../docs/guides/lane-world-actions.md)
describes incarnation checks, request identity and retained artifacts.
Observation and derivation packages need no action port.

## Worker protocol and package tests

Every worker advertises `lane_observe` through MCP `tools/list`. The host checks
`world.exact_protocol` when loading a manifest with Exact outputs.
Ordinary observation requests contain `{binding, sources}`; acting workers also receive
the host's instance/incarnation `context`. Observations return `rows` and
`coverage` in `structuredContent`. Any package may include the optional
`artifacts` bytes envelope; it does not require an action contribution. The host
computes and retains artifact hashes without fetching arbitrary artifact URIs.

The Python observation/derivation packages use `protocol.py` for MCP stdio
framing and common row helpers. They advertise input and output schemas and
also return a JSON text projection. DOS uses the MCP SDK and returns structured
content without duplicating its artifact bytes in text. The host negotiates
protocol revision 2025-06-18. Package-specific processing remains in each worker.

`world.tools.hooks` selects validation when the host publishes the exports.
For `validate_input` provide an input schema. For `validate_output` provide
an output schema and return `structuredContent` on success. The host checks
the selected declarations before publication and validates each value
against those same declarations. Use strings for property descriptions.
The host treats a null description as omitted. A malformed declaration can
block publication even when its offending field is optional.

A granted Exact request schema supplements the package baseline.
The host checks primitive constraints, object and array shape, bounds and
`allOf`, `anyOf` and `oneOf`. Exact integer comparisons preserve wide JSON
limits. Declare `$schema` for older tuple and exclusive-bound conventions.
Without it the host uses 2020-12 conventions. The host does not resolve
external references. The consuming SDK still owns full dialect validation.
The [store audit](../docs/guides/DURABLE-STORE-HARD-CUT.md#lane-add-on-exact-requests)
also applies these checks to retained answers.

Run the Python package feature tests without building OCaml or an image.

```sh
scripts/ci/addon-tests-each-file.sh -v
```

Each test file runs in its own Python process, because every worker is a
top-level `server.py` and one interpreter would hand a later file the first
add-on's `server` module.

These tests execute the Python stdio workers of the packages that still have
one. Actual DOS execution has its separate package workflow. Package tests
alone do not establish browser/Keeper action, Docker isolation, live MSX
behavior or performance acceptance. The linked guides distinguish
qualified host/package revisions from production deployment.

## Sources

The host supplies immutable source snapshots, including coverage:

```json
{
  "source_id": "browser-events",
  "incarnation": "session-1",
  "cursor": "offset:42",
  "complete": true,
  "detail": null,
  "observations": []
}
```

An observation carries `id`, epoch `observed_at`, `actor` (actual observer or
executor, otherwise null), and `evidence: [{uri, sha256}]`. Digests are lowercase
SHA-256 or null. A deployment's assigned runtime never substitutes for actor.
Event IDs are namespaced by source and incarnation when projected into rows.
Rows reference source evidence. The host retains acquired source/output blobs
and supplied artifact bytes. An external URI reference alone does not establish
that its destination bytes were copied into host storage.

For the Web and MSX projectors, unrecognized observation kinds, including raw
Keeper records, produce no domain claims. Coverage identifies the ignored kinds
and preserves the source's own completeness, cursor, and missing-range detail. Known kinds with malformed
required fields return a tool error, without invented default observations.

## Web binding and observations

```json
{
  "target": {"id": "store", "environment": "production", "url": "https://store.example/app"},
  "request_id": "verify-build-A",
  "expected": {
    "namespace": "store-build",
    "revision": "A",
    "observed_at": 1789034400.0,
    "manifest": {"uri": "artifact://build/A/manifest.json", "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
  }
}
```

The expectation is a distinct row with the timestamp of the recorded build
expectation, not the browser timestamp. `manifest.sha256` is required to identify
its immutable evidence. The example digest is illustrative, not measured proof.

Each Web observation additionally carries `target` with the *actual* target ID,
environment, and URL, and `request_id`. Match uses all these coordinates exactly.
Keep query strings, ports, and paths. Do not relabel observed coordinates with
the requested coordinates. Kind-specific fields are:

| Kind | Required additional fields |
| --- | --- |
| `deployment` | `revision` recorded in the deployment receipt |
| `browser` | `client_id`, `tab_id`, `document_id`, `html` (same-document HTML, or null) |
| `probe` | `client_id`, `tab_id`, `document_id`, `passed` (boolean) |

The browser producer must capture actual URL, document identity, and HTML from
the same existing document. An independent HTTP request, source checkout hash,
or `/version` endpoint is not a substitute. The package does not navigate the
browser to obtain missing data. The document head has explicit markers:

```html
<head>
<meta name="masc-revision" content="B">
<meta name="masc-revision-namespace" content="store-build">
</head>
```

HTMLParser extracts active document-head markers; body content, templates,
noscript and title content cannot declare the build. Missing, duplicate,
ambiguous, or noncomparable namespace markers yield unknown.
A relation claims only what that browser document showed
at its observation time. Probes join only with matching target, request, client,
tab, and document. A failing probe with matching revision remains a feature
failure. Matching deployment receipts join as reported claims, without replacing
the actual document observation. Unrelated observations remain raw rows and
yield no relation.

## MSX binding and observations

Binding is `{ "machine_id": "workspace-msx" }` to follow the existing machine
across explicitly recorded histories. Optional `incarnation: "load-2"` pins one
history; absent or null means any observed incarnation, not an invented ID.
Each `capture`
observation adds `machine_id`, `incarnation`, nonnegative integer `frame`,
`screen: {uri, sha256}`, nullable `input_cursor`, and `input_ledger`. The ledger
is either explicit null (input history was not observed) or
`{format: "msx-input-jsonl", entry_count, evidence: {uri, sha256}}`. Its count
matches the input cursor. The native source captures the same frame, incarnation
and immutable input records atomically, then stores oldest-first snapshot JSONL
outside the machine lock. Each record preserves native `frame`, `who`, `key`
and `edge`; the observer retains that evidence with the frame. A zero count and
an empty ledger blob mean an observed empty history. Null does not mean zero.
Incarnation must change when
loading/restoring a machine history so a reset frame is not mistaken for an
earlier point in the same clock. The package preserves every supplied capture
and indicates whether it matches the binding. It never derives game-state facts
from screen filenames or silently turns a Keeper turn into an MSX frame.
