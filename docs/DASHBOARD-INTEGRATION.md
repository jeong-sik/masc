---
status: reference
---

# Dashboard Integration Spec

## Base
- Base URL: `http://127.0.0.1:8935`
- REST Base: `/api/v1`
- Dashboard Observer SSE uses `GET /api/v1/auth/events` with a same-origin session cookie
- MCP: `/mcp`

## Auth
- Browser
  - Session cookie `__Host-masc_session`, from `masc dashboard`, an invitation or the Local operator key field
  - Requests other than `GET` and `HEAD` come from the same origin and send `x-masc-csrf-token` with the `csrf_token` of `GET /auth/session`
- Scripts
  - `Authorization: Bearer <PAT>`; a PAT never reaches a `CanAdmin` route
- An old bearer gets `401`. `/mcp` and `/api/v1/auth/events` also refuse a credential in the URL (`?token=`) with `401`
- How each client gets its credential: [Signing in](guides/sign-in.md)

## Canonical Dashboard Read Models
- `GET /graphql?query=...` (`Query.dashboardShell`)
  - overview and runtime shell metadata
  - Each `groups` row includes `group`, `keeperCount`, and `keepers`. A null `group`
    means no group is configured. All group names, including `General` and
    `ungrouped`, are kept as strings.
- `GET /graphql?query=...` (`Query.keeperGroups`)
  - Returns `groups` (`name` nullable string, `keepers`) from the current Keeper
    declarations, sorted alphabetically with the null group last.
    `configuredKeeperNames` includes every discovered Keeper name, including
    declarations whose group could not be read. A parsed group is shown even
    when the declaration still needs instructions before execution.
- `GET /api/v1/gate/keepers`, `POST /api/v1/keepers/chat/stream`
  - Keeper fleet inventory and live chat stream
- `GET /graphql?query=...` (`Query.keeperAsks`)
  - Questions Keepers asked a person. An answered one also says how far the
    turn that took the answer has gone and what its tool calls returned.
- `GET /api/v1/keepers/<name>/prompt-captures`, `GET /api/v1/keepers/<name>/prompt-capture`, `GET /api/v1/keepers/<name>/prompt-diff`
  - Admin-protected (`CanAdmin`) multi-turn prompt capture index (`?limit=...`), hydrated turn capture (`?turn_ref=...`), and structural/line-level turn diff (`?from=...&to=...`); replaces the retired `/last-prompt` route
- `GET /graphql?query=...` (`Query.modelsMetrics`, `Query.keeperCosts`), `GET /api/v1/models/metrics/stream`
  - runtime cost/latency view
- `GET /graphql?query=...` (`Query.modelSettings`)
  - Admin-protected (`CanAdmin`) accounts, services, orders, jobs and Keepers of the
    Models screen ([Accounts, orders and models](guides/models.md))
- `GET /api/v1/providers`
  - The accounts and models the server loaded
- `GET /graphql?query=...` (`Query.runtimeResolved`)
  - What each Keeper calls, with the standing of each account and model
- `GET /graphql?query=...` (`Query.runtimeAccounts`, `Query.providerUsageHistory`)
  - Admin-protected (`CanAdmin`) operator account usage: current windows per account, with where its credential lives (`credentialSource`) and the runtimes that use it (`runtimeIds`), and the daily history
- `GET /api/v1/runtime/config/raw`
  - runtime config inspector read models
- `GET /graphql?query=...` (`Query.laneRunsPage`, `Query.laneRun`)
  - Admin-protected (`CanAdmin`) run history of MASC's own jobs. `laneRunsPage` lists the
    runs without their input and output: the job, its status and times, and
    `actor`: for a check of a Task or Goal who judged it, and for most other jobs the
    Keeper it ran for. `laneRun` returns the recorded input and output of one run as they
    were. A Librarian run's input can quote the Keeper's conversation,
    and every Admin reads it, for a person's own Keeper too
- [Patchbay](guides/patchbay-walkthrough.md) provides multi-model panel deliberation presets and cable wiring.
- `GET /api/v1/lane-addons`, `GET /api/v1/dashboard/browser-lane/clients`
  - lane add-on instances and connected browser-lane clients
  - A waiting `masc.lane.workshop.v1` row can include `host_request` with the exact `request_id` sent to the host and an optional `deadline` in Unix seconds. Use the current part and attempt, and drop the field when the request ends. The dashboard matches a single run and a single wait on the same live instance. A recording or delivery failure with a request ID excludes only that request. A failed listing suspends these matches. For `every_slot_held`, the host's `until` is the earliest permitted retry in Unix seconds. An absent wait says nothing about whether the model answered.
  - A workshop can advertise `written_reply: "save_and_pause"` on an operator decision. Text and skip must then close the current question without charging, submitting or opening a successor. The dashboard changes the confirmation text only for a matched single-choice decision. A visibility decision can include the explicit `compare` choice with `can_compare: true`. The worker owns the terms in the question, the planning cost and the separate choice to start production.
  - For an optional comparison, supply `plans.original_move` and both plans' `move` fields together. A new run's `original` contains the run ID, title and attempt. The original must identify that new run in `comparison_run` before the decision can offer its preview or feedback. Scope this reverse link to the original attempt. Remove it before the next attempt on the same run. A question naming another package or answering worker cannot use these observations. The preview still uses the original run and revision. Set `opinion_saved: true` on the original to offer feedback alongside the comparison. The text belongs only in the operator journal. The dashboard reads it on demand, checks the original run, sequence and latest attempt, and releases it on close.
- `GET /api/v1/operator/digest`
  - operations read model
- GraphQL `gateConnectors`, `GET /api/v1/gate/connector/status?name=<connector>`
  - connector list, and one connector's live state
- `GET /graphql?query=...` (`Query.boardPosts`, `Query.boardPost`, `Query.boardHearths`, `Query.boardSubBoards`)
  - workspace board, its filters and named board spaces
- `POST /graphql` (`Mutation.createBoardPost`, `addBoardComment`, `castBoardVote`, `toggleBoardReaction`, `setBoardPostPinned`, `deleteBoardPost`)
  - what a signed-in person writes on the Board; each answers with the post or comment it changed
- `POST /api/v1/tools/masc_board_post`, `masc_board_comment`, `masc_board_vote`, `masc_board_comment_vote`
  - Each Board write accepts optional `"expected_workspace": {"base_path": "...", "masc_root": "..."}` using the canonical paths observed in `/health`. Invalid or mismatched identities return 400 before a write, including comment votes. The route consumes this precondition before dispatching the Board tool; omitting it preserves the authenticated write behavior.
- `GET /graphql?query=...` (`Query.wikiIndex`, `Query.wikiPage`, `Query.publishedArtifacts`), `POST /api/v1/attachments`, `GET /api/v1/attachments/<id>` (plus `/meta`, `/rendition`, `/pages/<page>`, `/rendition.pdf`, `/text`)
  - workspace wiki pages, published artifacts, and typed workspace attachments; 9-format documents (`pdf`, `hwp`, `hwpx`, `doc`, `docx`, `xls`, `xlsx`, `ppt`, `pptx`) render through the isolated `masc-document-renderer:latest` container (`masc document-renderer-setup`) with cached page PNGs, normalized PDF, and extracted Markdown text (`builtin.document_text` Keeper reader; PDF text uses the builtin PDF reader)
- `GET /graphql?query=...` (`Query.worldMemory`, `Query.worldMemoryDiff`, `Query.keeperMemoryHealthFleet`, `Query.keeperMemoryHealth`)
  - world memory graph/claims (with typed `edges` and Pele compound clusters), what changed in it over a period or in one numbered change, and the memory health of the Keepers the caller may read
  - the [shared memory reader](design/world-memory-reader.md) requests `myReviews` only for the records the session can read. A missing list means the personal state is unknown.
- `POST /graphql` (`Mutation.saveWorldMemoryReview`)
  - a signed-in human member marks or clears one visible version with its previous change ID. A personal decision does not change the shared ledger. Reconcile an uncertain outcome by reading the record again.
- `GET /graphql?query=...` (`Query.keeperMemoryFacts`, `Query.keeperMemoryJournal`, `Query.keeperMemoryOsInternals`, `Query.keeperPersonalMemory`)
  - per-Keeper facts (`merged_from` provenance), journal, OS internals, and personal Memory, each a private read of that Keeper (personal Memory is also never kept in the browser cache)
- `GET /graphql?query=...` (`Query.keeperToolApprovals`)
  - held tool approvals in Shell, Pulse and Inbox, and the TUI approvals screen
- `GET /graphql?query=...` (`Query.dashboardGate`)
  - the Gate queue, its standing rules and recent decisions
- `GET /graphql?query=...` (`Query.planning`, `Query.goals`, `Query.candleLedger`)
  - planning + goals GraphQL reads and fleet Candle ledger
- `POST /graphql` (`Mutation.confirmGoal`)
  - the operator's last word on a proven Goal; the input names the proof that was read, and the answer is the Goal
- `GET /graphql?query=...` (`Query.repositories`, `Query.repositoryPulls`), `GET /api/v1/ide/repository-activity`
  - workspace repository registry with the open pull requests of each repository, how the server reads them from GitHub, and repository write activity
- `GET /graphql?query=...` (`Query.sandboxes`, `Query.keeperSandbox`)
  - microVM, SSH pool, and Docker sandbox fleet inventory
- `GET /graphql?query=...` (`Query.verificationRequests`)
  - workspace verification table
- `GET /graphql?query=...` (`Query.verificationEvidence`), `GET /api/v1/verification/evidence`
  - Admin-protected (`CanAdmin`) evidence of one submission, and the original bytes of one submitted file (`?item_index=...`)
- `GET /graphql?query=...` (`Query.dashboardTools`, `Query.skills`)
  - tools inventory and skills catalog/editor
- `GET /graphql?query=...` (`Query.toolQuality`, `Query.prompts`)
  - tool quality aggregates, unified usage metrics, and prompt registry read model
- `Query.harnessHealth` reports review activity and calibration statistics to workspace readers. In the selected date range, calibration uses up to 5,000 rows. The recent verdict list and its unreadable count use the latest 500 of those rows.
- `Query.harnessCorrections` and `POST /api/v1/dashboard/harness-label` require `CanAdmin`.
  - In **Work → Tasks → 모델 판정 바로잡기**, an administrator with write access can select a submission, choose the correct decision and enter a reason. The dialog reads on open and after a successful write. It keeps the response out of shared caches.
  - **제출문 확인** requests the selected excerpt. Read it before checking **이 글을 다음 심사 예시에 함께 보내기**. The box starts unchecked even if a previous correction shared a note. Switching submissions, closing the preview or rereading clears that choice. Only judgments that disagree with the model can become examples. The human reason stays separate.
  - A `harness_verdicts` notice lets the operator reread the list without losing a draft for the same submission. Choose the decision again after a reread. A session change closes the dialog and discards the draft.
  - If a save is acknowledged but the next read fails, the dialog reports the acknowledgment separately. If the save result is uncertain, reread before deciding whether to submit again. The client never automatically resends a correction.
  - The read pairs the latest machine verdict with the latest readable human decision for each title and submission. It lists up to eight distinct submissions from the evaluator's latest 1,000 records. An unreadable record in that window keeps examples out of the next evaluation.
  - The list orders submissions by their latest machine verdict. The evaluator selects up to three disagreements across the entire 1,000-row window, starting with approvals a human rejected. An example can therefore fall outside the list. A directory read failure returns a query error. A missing directory represents an empty history.
  - To preview one submission, request `harnessCorrections { submittedNote(notesHash: $key) }` with the selected row's `notesHash`. The list alone reads no original review. The preview reads only the submitted notes from that verification attempt. A submission with no note or no retained review reference returns `null`. A broken reference or a row outside the recent list returns an error.
  - The list masks known secret patterns and named values in titles and model explanations. The preview applies the same rule before taking the first 200 characters. Review examples mask their titles and any selected quotation. Free text can still contain personal information or unrecognized secrets.
  - Submit the selected verdict's `notesHash` as `notes_hash`, a `verdict` of `approve` or `reject`, and a string `reason`. Each submission appends a label. The identifier covers the review input, including the verification request. Identical titles and notes can belong to different submissions. The read omits human names and reasons. Task status stays unchanged.
  - To share a quotation, include `shared_note` with the exact text returned by `submittedNote`. Review the text before sharing. A changed or missing quotation returns HTTP 409. A failed source read returns HTTP 503. Both leave the label history unchanged. Omitting `shared_note` records the decision without a quotation.
  - Only the latest human decision for the same submission determines `latestReadableLabel.sharesSubmittedNote`. A correction without a quotation withdraws any earlier quotation from future review examples. It leaves earlier records and already prepared review requests intact. The private `reason` never supplies the example.
- `GET /api/v1/attachments/limits`
  - the largest file and the largest video `POST /api/v1/attachments` takes now
- `GET /graphql?query=...` (`Query.dashboardLogs`), `GET /api/v1/dashboard/logs/stream`
  - log viewer snapshot and live stream

## Additional Server Read Models (not queried by current dashboard screens)
- `GET /api/v1/board/karma/ledger` — server karma ledger (not a dashboard contract; see [10-dashboard.md](spec/10-dashboard.md#5-task-goal-board-and-patchbay-panel-deliberation))
- `GET /api/v1/dashboard/transport-health` — runtime transport health + connection freshness
- `GET /api/v1/diagnostics/heap-roots` — admin-only reachable size of each registered heap root; stalls the process for the walk
- `GET /api/v1/ide/file-activity` — durable Keeper writes by repository file

## SSE Expectations
- SSE is the freshness transport; canonical hydration comes from GraphQL and REST read models.
- The dashboard observer session receives live `agent_core:*` events. When it reconnects, it gets the events it missed from a buffer in the server's memory (`lib/sse.ml`), which keeps the newest 1000 events, Agent Core and others together, for about five minutes. Past either limit, or after a server restart, it reads the snapshot again ([Resumability](spec/09-server-transport.md#54-resumability)).
- Minimum event classes handled directly by the dashboard:
  - `broadcast`
  - `task_*`
  - `board_post`
  - `board_comment`
  - `decision_*`
  - `operator_*`

## Error Contract
- JSON responses only
- Auth failure
  - `401 Unauthorized`
  - `{"error":"<why>"}`, for example `{"error":"multi-account mode refuses a legacy bearer"}`
- Permission failure
  - `403 Forbidden`
  - `{"error":"<why>"}`

The Models screen changes accounts and orders. Settings edits the whole `runtime.toml`:
[drafts of the file](guides/runtime-toml-drafts.md).
