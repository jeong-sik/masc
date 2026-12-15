---
status: reference
---

# Dashboard

> Part of: [SPEC-INDEX](./SPEC-INDEX.md)

## 1. Purpose and authority

The dashboard is an observable projection and interaction surface for MASC. It
does not own Keeper lifecycle, Tool authorization, Task/Goal transitions, or
runtime selection. Writes call the same typed domain APIs used by other clients;
the dashboard never edits persistence directly.

## 2. Source projections

The UI projects source facts from:

- Keeper lanes, turns, transcripts (including offline or archived Keepers read
  directly from durable transcript stores), multi-turn prompt captures and turn
  diffs (`CanAdmin` `/prompt-captures`, `/prompt-capture`, `/prompt-diff`), Jobs,
  and lifecycle events;
- Task and Goal versions, judgments, and evidence references;
- Board posts, comments, reactions, mentions, and LLM curation snapshots;
- Channel/Connector scope and message correlations;
- Gate pending/resolved records, persisted `auto`/`yolo` mode state, rule
  renewal expiry (`expires_at`), and LLM/operator provenance;
- Fusion presets, panel and Judge connections, and delivery evidence in Patchbay,
- World and Keeper Memory events, typed edges, consolidation `merged_from`
  provenance, interactive `MemoryGraphView` layouts, and bucket-aligned
  `UPlotChart` timeline brushing over observed revisions;
- Typed workspace attachments and isolated 9-format document renditions
  (`pdf`, `hwp`, `hwpx`, `doc`, `docx`, `xls`, `xlsx`, `ppt`, `pptx`) backed by
  immutable originals and cached page PNGs, normalized PDF, and extracted text;
- agent core runtime/provider/model call telemetry, canonical IDE execution
  identities, and Skill catalog/editor and tool execution telemetry.

Every projection retains the source id, version, timestamp, and correlation
needed to trace it back. Missing source data renders as an explicit unavailable
or error state, never as a fabricated empty success. Each dashboard HTTP/SSE
response domain is owned by a single state reducer so concurrent views do not
fork mutable client state.

## 3. Keeper chat

Keeper chat preserves the provider stream order and renders interleaved:

- user/assistant/system text (including rich Markdown callouts, inline/block
  math, syntax-highlighted code blocks with copy/wrap, rich diffs, YouTube and
  typed media embeds);
- reasoning or thinking parts exposed by the provider contract;
- tool calls and tool results joined by typed call id (rendered with searchable,
  copyable `StructuredPayloadView` JSON trees whose secret redaction matches
  server `Secret_patterns`);
- images, audio, voice, MIDI, video, 9-format documents (`DocumentPreviewCard`
  + app-level lazy `DocumentPageViewerModal`), unified `MediaLightbox`, and
  other multimodal parts;
- Job, Fusion, and Gate references;
- errors and cancellation.

The UI does not reconstruct this order from timestamps or string prefixes. It
uses the durable sequence emitted by the turn boundary and reads historical
windows through a deterministic transcript pagination cursor. Transcript reads
remain available when a Keeper is offline or archived so operators can inspect
prior history without starting the lane. Sending a message appends a typed
stimulus to that Keeper's lane; it does not demand an immediate turn when the
Keeper is busy.

## 4. Gate UI

The Gate view exposes the configured mode (`.masc/gate/`, including persisted
`Auto` and `Yolo` modes) and durable request state:

- `Always_allow` and `Yolo` dispatch evidence;
- `Auto_judge` verdict, rationale, runtime/model, and evidence;
- `Manual` pending request, rule expiry (`expires_at`), and explicit operator
  resolution.

The dashboard does not calculate risk tiers, recognize product/tool names, or
invent local vetoes. Resolving one request wakes only its originating Keeper
lane. Pending HITL does not render the Keeper or Workspace as paused.

## 5. Task, Goal, Board, and Fusion

Task and Goal controls send expected versions and display conflicts. Goal
completion shows configured LLM judgment provenance; the UI does not aggregate
votes or assign verifier authority.

Board views render exact source ordering such as recent, updated, discussed,
or voted. Delete receipts distinguish full durable persistence from in-memory
mutation with a pending snapshot rewrite (`persisted` vs pending snapshot error
receipts). Karma, flair, reputation, hot/trending formulas, and author-status
inference are not dashboard contracts.

The Turn Inspector links producer-recorded Board comment and reaction facts
through the selected Keeper, trace, turn and unique execution identity. It
uses the existing Admin-protected tool-call index, including an exact batch
read beyond the recent-row window. Stored duplicates, missing identities,
malformed facts and read failures remain explicit. A committed write may
coexist with a failed tool response. Same-turn actions do not establish a
single stimulus's causality or a deliberate no-action decision; no new
settlement authority is introduced. Board navigation retains its own reader
permissions. The TurnRecord producer adds inline composition child IDs only
after their canonical rows commit, using the run's exact Keeper, trace and
absolute turn. It seals that collector when the turn takes the stable union
with its direct trajectory IDs. Async completions after settlement do not
amend an already finished TurnRecord.

Operators configure Fusion through [Patchbay](../guides/patchbay-walkthrough.md).
The command palette and saved links to the former Fusion mode open the patch rack.
A configured preset creates a disabled draft. Check its panel, Judge and output
connections before saving and enabling it. A Judge determines the outcome of the
asynchronous run. Answer count, cost and timing do not determine that outcome.

The Fusion run registry owns lifecycle observation. Exact detail is a read-only
join between one retained registry run and the Board typed-origin index. A Board
post is evidence only when `origin.source` is exactly `fusion` and
`origin.fusion_run_id` exactly matches the run. The projection reports Board
evidence as `recorded`, `pending`, or `absent`; only a running registry row may
be `pending`. Clients must not recover this join by searching post titles,
bodies, or `meta_json`. `absent` means no current Board projection; it does not
claim whether a post never existed or expired after its retention window.

Running registry rows also expose a typed process-local stage (`accepted`,
`panel`, `judge`, `computed`, or `recording_evidence`) and producer-observed
panel counts. Stage observation is not resumable: replay drops stale running
workers. Current successful completions may add a bounded decision and resolved
answer summary; earlier success records without those additive fields remain
valid. These previews improve scanning but do not replace the exact Board
evidence join.

Current Fusion Board evidence may also carry an actual Tool event ledger.
Availability (`web_tools`) is never accepted as execution evidence. Each row is
derived from AGENT_CORE `ToolCalled` or `ToolCompleted` and includes exact
occurrence identity plus bounded input/output previews with source byte counts
and truncation bits. The durable run ledger retains at most 256 events and
reports every overflow in its drop count. A complete empty ledger proves no observed calls for the
instrumented actors. EventBus overflow or a non-instrumented execution substrate
makes the ledger partial and must expose its drop count or actor gap. Missing
historical ledger data remains unavailable; clients must not normalize it to an
empty complete ledger.

## 6. Transport isolation

HTTP snapshots use cursor-based reads. SSE events carry typed event
names and payload codecs shared with the backend. A slow or disconnected client
affects only that connection; it cannot block publishers, Keeper lanes, or other
clients.

Request timeouts and cache eviction are transport-local failures. They are
observed and retried by the client as appropriate, but never change Keeper
lifecycle or product state. The dashboard may cache immutable/versioned
snapshots; it must not create a second mutable SSOT.

## 7. Observability

The dashboard exposes turn duration, time-to-first-token, token throughput,
provider/model, canonical IDE execution identities, Skill catalog and tool
execution telemetry, `/health` process identity (`pid`, RSS memory, build
identity), tool latency, Job/Fusion/Gate latency, queue position, failures, and
correlation ids. Metrics explain behavior; they do not authorize it.

All error surfaces include a typed code and trace/correlation where available.
Filtering and text search are presentation functions only and do not reclassify
source state.

Visual presentation uses generated OKLCH design tokens
(`dashboard/src/styles/tokens.generated.css` from
`dashboard/design-system/tokens/source.ts`), shared accessible Pattern Atlas
primitives (`dashboard/src/components/primitives/`), six theme presets
(`system`, `dark`, `midnight`, `ash`, `light`, `paper-sepia`), five accents,
contrast and reduced-motion preferences, and a runtime UI language toggle
(`ko` / `en`, persisted in client `userPrefs` and `?lang=`). These settings
affect presentation only and never alter server state.

## 8. Required invariants

- `INV-DASH-001`: every rendered state is traceable to a typed source fact.
- `INV-DASH-002`: every mutation uses the owning domain API and expected version.
- `INV-DASH-003`: stream order preserves thinking/tool/multimodal interleaving.
- `INV-DASH-004`: connection failure is client-local.
- `INV-DASH-005`: no presentation classifier acquires runtime authority.
- `INV-DASH-006`: Gate decisions and Goal judgments display provenance.
- `INV-DASH-007`: pending HITL never becomes a Keeper/Workspace pause.
