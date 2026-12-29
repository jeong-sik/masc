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
  diffs (`/prompt-captures`, `/prompt-capture`, `/prompt-diff`), Jobs,
  and lifecycle events;
- Task and Goal versions, judgments, and evidence references;
- Board posts, comments, reactions, and mentions;
- Channel/Connector scope and message correlations;
- Gate pending/resolved records, persisted `auto`/`yolo` mode state, rule
  renewal expiry (`expires_at`), and LLM/operator provenance;
- Patchbay panel presets, model orders, instructions, judge connections,
  and delivery evidence;
- World and Keeper Memory events, typed edges, consolidation `merged_from`
  provenance, interactive `MemoryGraphView` layouts, and bucket-aligned
  `UPlotChart` timeline brushing over observed revisions;
- Typed workspace attachments and isolated 9-format document renditions
  (`pdf`, `hwp`, `hwpx`, `doc`, `docx`, `xls`, `xlsx`, `ppt`, `pptx`) backed by
  immutable originals and cached page PNGs, normalized PDF, and extracted text;
- [Draft exports to HWPX](../guides/draft-hwpx-export.ko.md) with inline emphasis,
  web links, tables and pictures placed with their captions;
- [Published artifact exports](../guides/artifact-export.ko.md) to PDF, HWPX, HWP,
  DOCX, PPTX, XLSX, Markdown and HTML;
- agent core runtime/provider/model call telemetry, canonical execution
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
- Job and Gate references;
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

## 5. Task, Goal, Board, and Patchbay Panel Deliberation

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
permissions. A TurnRecord names the calls of its own turn in the order they were
made, from the turn's trajectory.

Operators open a panel preset in [Patchbay](../guides/patchbay-walkthrough.md)
as a disabled draft. Each panelist and judge has its own instructions and
optional model order. The patch stores the seats and their cables together.
The final judge sets how many answers are needed. Only connected seats run.
The originating patch routes the result, including any failure.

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
provider/model, canonical execution identities, Skill catalog and tool
execution telemetry, `/health` process identity (`pid`, RSS memory, build
identity), tool latency, Job/Gate latency, queue position, failures, and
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
