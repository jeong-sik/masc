# MASC Core Rocq Proofs

Pure domain state machines and invariants proved in Rocq (Coq) and extracted to
OCaml via `ExtrOcamlBasic`.

## Layout and Integration Model

- Proof sources live under `proofs/<suite>/` (`*.v`). Root `dune` excludes
  `proofs` from OCaml source discovery so ordinary `opam` / `dune` / release
  builds never require a Rocq toolchain.
- Extracted zero-dependency OCaml modules are committed under `lib/`, beside
  their callers or in a library of their own (for example
  `lib/goal_phase_laws/goal_phase_laws.{ml,mli}`).
- `bash proofs/verify.sh` performs five checks for each suite. The reference
  container is the official `rocq/rocq-prover` image pinned by digest:
  Rocq 9.3.1, rocq-stdlib 9.2.0 and OCaml 5.3.0. It is published for
  linux/amd64 only, so Apple silicon runs it under emulation. Direct mode uses
  the compilers on PATH. The JSON report records their actual versions.
  Every Rocq compile treats deprecation warnings as errors (`-w +deprecated`),
  so write `From Stdlib Require` and `Abbreviation`, not the Coq 8 forms.
  1. Check sources for unfinished proofs and declared assumptions, including
     `Admitted`, `admit`, `give_up`, axioms, parameters and conjectures.
  2. The compiler index identifies every named proof in the decision
     module and its optional `Composition.v`. The verifier checks the
     explicit `Assumptions.v` list, then generates a separate file of
     fully qualified queries for proofs, definitions (including examples),
     and instances in the compiler index. The generated file supplies the
     closure verdict. Its compiled names must equal the entire set and each
     declaration must report
     `Closed under the global context`. Missing
     suites, unregistered proof sources or extraction files, duplicate
     queries, and references outside the suite fail verification.
  3. Zero occurrences of `Obj.magic` in extracted `.ml` / `.mli`.
  4. Extracted `.mli` and `.ml` compile cleanly under MASC's root `dune`
     warning flags (`-w +4+32+69 -w +33+37 -warn-error +a`).
  5. The committed `lib/...` files are the freshly extracted code: both parse to
     the same syntax tree. Line breaks, spacing and comments may differ.

  Four suites are checked at a time. The decision modules come first: each
  reads only its own folder. The compositions follow one after another in
  registry order, because a composition may use the ones before it. The
  remaining checks run four at a time again. A run that fails names every
  suite that failed in that step. Each step writes a `begin` and an `end` line
  for a suite, so a run that was stopped was at the ones without an `end`.

  `bash proofs/verify.sh --since=COMMIT` leaves out the suites that a change
  since that commit cannot affect. It checks the suites whose files or
  registry row differ, committed or not, and the ones that load a changed
  module, directly or through other suites. `rocq dep` names the modules each
  file loads. A change of a script under `proofs/` checks every suite. On a
  branch, compare with the commit it started from:
  `--since="$(git merge-base origin/main HEAD)"`. Such a run says nothing
  about the suites it left out, so it writes no report.

## Suites

[The suite registry](suites.tsv) names each proof source, extraction target
and expected number of explicit checks in `Assumptions.v`. The table below
links to the suites and describes their consumers. For a particular
verification run, `jq -r '.suites[] | [.suite, .listed, .closed] | @tsv'`
reads the suite name, listed checks and total checked declarations from
the JSON report. The total includes helper lemmas and extracted functions.
A section parameter can be generalized by the compiler.
An axiom record in any compiled unit fails the run. OCaml callers and operating
system behavior require separate evidence.

Use `bash proofs/verify.sh --with-tests --json` for the same verification,
integration tests and [report](../docs/guides/ROCQ-VERIFICATION.md) as the
complete run on main. A pull request runs `--with-tests --since` against the
commit it merges into. The verifier uses regular
files and directories under `proofs/` and `lib/`. The extraction unit writes its
declared pair into the suite directory. Compiler startup files and ambient Python
module paths are excluded from the run.

[Follow a decision across suites](COMPOSITION.md) maps checked theorems
to product code and the assumptions at each handoff.

`bash proofs/verify.sh --composition` lists explicit extraction targets that
occur together in a checked composition theorem. The
[report guide](../docs/guides/ROCQ-VERIFICATION.md#check-which-suites-meet-in-one-theorem)
explains what counts, how to find a missing suite and what to check in
the product.

| Suite | Consumer or comparison |
| --- | --- |
| [`browser_input`](browser_input/) | Whether everything a browser command pressed was let go. "Settled" is said only when the last command that pressed something let all of it go. One step without a clean answer leaves the command in doubt, and no later answer undoes that. The script's own word is not enough, and an answer about another command settles nothing. A press is a click, a drag, a key or a touch: [`browser_native_input_contract.ml`](../lib/browser_lane/browser_native_input_contract.ml) is the one list of them, and [`browser_ego_peer.ml`](../lib/browser_ego_peer.ml) notes a command that has one before it is sent. Extracted to `lib/browser_input_laws/browser_input_laws.{ml,mli}`; [`browser_ego_release.ml`](../lib/browser_ego_release.ml) reads the SDK's JSON for it, and [`browser_ego_input.ml`](../lib/browser_ego_input.ml) keeps the state of one connection. |
| [`browser_opening`](browser_opening/) | What the host does when a caller asks for a Space of the ego browser by name. An installation that the operator started is never stopped for a caller. No name gets a second controller, also when the caller cannot see the first. A caller is given only what it may read, in the Profile it asked for, and no Profile is guessed. The connection of an installation that was found is given only after its worker was asked about the Space, and one call has at most one installation replaced. The rules bound how often a call asks and replaces, not how long that takes: the worker bounds one look at ego's list, and the host the whole call, with every reading that it repeats. They also choose the worker that is asked to take its Space back when the caller names no connection: the only one of the operator that reports, however many Spaces of callers have ended, and never the worker of a caller's Space. Extracted to `lib/browser_opening_laws/browser_opening_laws.{ml,mli}`; [`lane_addon_ego_space.ml`](../lib/lane_addon/lane_addon_ego_space.ml) says where each installation stands, and attaches, detaches and waits; [`browser_addon_host.ml`](../lib/browser_addon_host.ml) reads what a worker lists and asks it. |
| [`browser_outcome`](browser_outcome/) | What is said of a browser command that did not succeed. "Nothing was done" is said only when the page was not touched, also when the process ends or its answer is lost. A new tab that ego reported is never called nothing or unknown when its page does not load; the worker writes the number of the tab. When ego throws instead of giving the tab, "nothing was done" is said only if no tab is there that was not there before. A task is ended at most once, and no Page is reached after that. From the opening of a Space to its end, its connection is offered exactly as long as nothing ended the task, and it ends for the reason that is published. A step that meets a Space which the agent lost is the last one on its connection, when the Space did not open or the process left, and ego's list can be read then. A Space of the operator is said to be claimed back exactly when ego answered so. When the claim may have run without that answer, its end is said to be not known, and nobody can ask for a second claim before the worker has started again. [Composition.v](browser_outcome/Composition.v) holds what is said of a command against what the same answer says of its key, button or touch. Extracted to `lib/browser_outcome_laws/browser_outcome_laws.{ml,mli}`; [`browser_ego_peer.ml`](../lib/browser_ego_peer.ml) says how each run ended and what ego lists, and writes the texts; [`browser_addon_live_ego.ml`](../lib/browser_addon_live_ego.ml) ends the connection, publishes why, and withdraws that reason after a claim that may have made it wrong. |
| [`browser_space`](browser_space/) | Which Space of the ego browser a worker opens. A Space of the operator is claimed only when the installation named its number, and is never opened otherwise. A Space is made only when ego lists none of the declared name, in the declared Profile. A worker that asks these rules in their order serves the declared Space or none; that order is kept by hand in `open_space` and `serve_space`. When the Space of an ended connection is asked for again, the worker goes by what ego lists then: a declared name comes back as soon as the operator holds no Space under it. Extracted to `lib/browser_space_laws/browser_space_laws.{ml,mli}`; [`browser_ego_peer.ml`](../lib/browser_ego_peer.ml) reads what ego lists and answers, and [`browser_addon_live_ego.ml`](../lib/browser_addon_live_ego.ml) asks before it opens a Space, and before it takes one back. |
| [`login_sharing`](login_sharing/) | One login of a service that several Keepers use. Wherever a change of its files stops, a Keeper that was not chosen keeps what it had, a chosen one has its old login or the shared one, no account comes back after a Keeper was taken off, and no refresh token is read from two places. A login that is kept is one that the service still takes, whoever joined, left or logged in while its renewal was on the way; to drop the answer of a renewal ends the login for everybody. One renewal reaches every Keeper, and a new login is never taken for a renewal. The service is asked to revoke only when the operator asked, never for a login that others use. The proofs assume that the changes of one login run one after another, that the answer to a renewal arrives, and that one file is replaced whole or not at all. The mark on a copy that has not moved yet, and the write that takes it off again, are not in the proofs; code and tests keep them. Extracted to `lib/login_sharing_laws/login_sharing_laws.{ml,mli}`; [`keeper_oauth_pending.ml`](../lib/keeper_identity/keeper_oauth_pending.ml) asks how a call stands and whether a renewal is sent, kept or waited for, and [`keeper_identity_tools.ml`](../lib/keeper/keeper_identity_tools.ml) asks before it takes a Keeper off. [`keeper_login_sharing.ml`](../lib/keeper/keeper_login_sharing.ml) asks whether a login may be shared, joined or replaced, and in which order the files are written. |
| [`quiz_grades`](quiz_grades/) | The grade of one answer in the operator quiz. Every answer is graded, waits for its grade, or is asked about again at the next quiz, whatever the log holds. The last objection to an answer stays until a judgment answers it. The scores count every answer once, call something learned only when it was right on a later day, and name the topics missed most. A choice counts in any order, a written answer is never guessed, only a judgment changes a grade, and one request brings one result. [Composition](quiz_grades/Composition.v) joins the suite with `record_reading`, `quiz_questions` and `quiz_course` ([rows](COMPOSITION.md#the-operator-quiz)). Extracted to `lib/quiz_grade_laws/quiz_grade_laws.{ml,mli}`; [`lib/operator_quiz/`](../lib/operator_quiz/) keeps the log and writes the rows. |
| [`connector`](connector/) | Slack registration, invitation admission, message routing, grant rechecks, why a Slack read is refused, Slack stop and feedback authority, Slack/Discord question controls, Discord document layout, link placement and ordered upload groups, stream pacing, retirement and public effect notices at operation settlement and recovery in `lib/auth`, `lib/gate`, `lib/keeper` and `lib/server`. [Composition.v](connector/Composition.v) checks a stored invitation at turn opening, live and late Slack approvals across publication and which timed-out question can supply a retry. See [the host assumptions and the separate Gate path](COMPOSITION.md#a-keeper-turn). |
| [`goal_phase`](goal_phase/) | `lib/goal/goal_phase.ml` |
| [`sandbox_profile`](sandbox_profile/) | `lib/keeper_types_profile_sandbox/keeper_types_profile_sandbox.ml` |
| [`task_lifecycle`](task_lifecycle/) | `lib/workspace/workspace_task_lifecycle.ml`, `lib/workspace/workspace_task_approval_outbox.ml`, `lib/workspace/workspace_task_rejection_outbox.ml` |
| [`lease_line`](lease_line/) | Who writes a shared workspace file next, for any number of fibers: the Task list, the schedules, the Goals. A file goes to the fiber that has waited longest, and a newcomer passes nobody. A fiber that already has files may ask for another one; it is refused only when it has that file itself or when somebody it would wait for is waiting for it, because neither could go on before one of the leases runs out. So a wait needs no limit of its own: somebody ahead of every waiter is always at work, a waiter waits for the turn that has the file and at most for those that stood before it, and one more Keeper adds one turn behind the others. Extracted to `lib/workspace/workspace_lease_line_laws.{ml,mli}`; [`workspace_lease_line.ml`](../lib/workspace/workspace_lease_line.ml) keeps the mutex and the promises. Outside the proof are how long a turn lasts, a lease that another process has, a caller outside Eio or without a clock, which polls beside the line, a fiber that waits for something other than a file while it has one, and whether the files a caller names are the ones whose work waits for its answer. |
| [`turn_fsm`](turn_fsm/) | `lib/turn_fsm/turn_fsm.ml` |
| [`agent_lifecycle`](agent_lifecycle/) | [Agent Core lifecycle](#agent-core-lifecycle) through `Agent_lifecycle`, `Agent_invocation`, `Agent_input_checkpoint`, `Agent_checkpoint_sink` and the turn pipeline, durable replay in `Execution_prompt` |
| [`receipt_wait_state`](receipt_wait_state/) | `lib/keeper_chat_operations/keeper_receipt_wait_state.ml`, `lib/keeper/keeper_direct_gate_continuation.ml`, `keeper_official_client_session_store.ml` |
| [`background_run`](background_run/) | A command that goes on after its turn, and the one receipt it owes. The end of a run is saved, then its receipt is written, then its open record is removed. All receipts of a run say the same end, through failed writes, stops of the server and power losses, and one that says the command never started is true. A run whose worker is gone is told once one pass gets through. Extracted to `lib/keeper/background_run_laws.{ml,mli}`; [`keeper_msg_async_settlement.ml`](../lib/keeper/keeper_msg_async_settlement.ml) takes the end of every run from `end_to_settle`. |
| [`keeper_state_machine`](keeper_state_machine/) | `lib/keeper_registry/keeper_state_machine.ml`, `lib/keeper/keeper_unified_turn_phase_plan.ml`, `lib/server/server_dashboard_http_composite_claims.ml` |
| [`turn_log`](turn_log/) | `lib/keeper/keeper_turn_log_writer.ml` |
| [`turn_phase`](turn_phase/) | `lib/keeper_registry/keeper_registry_types_turn_phase.ml`, `keeper_registry_types_decision.ml` |
| [`chat_operation_reducer`](chat_operation_reducer/) | `lib/keeper_chat_operations/keeper_chat_operation_reducer.ml`, `keeper_chat_operation.ml` |
| [`keeper_heartbeat`](keeper_heartbeat/) | `lib/keeper/keeper_stimulus_wake_policy.ml`, `lib/keeper/keeper_keepalive_signal.ml`, `lib/keeper/keeper_task_cancellation_wake.ml` |
| [`keeper_cycle`](keeper_cycle/) | [`lib/keeper/keeper_world_observation.ml`](../docs/guides/KEEPER-CYCLE-MODEL-CORRESPONDENCE.md), `lib/keeper/keeper_heartbeat_loop.ml`, `lib/keeper/keeper_keepalive_signal.ml` |
| [`tool_dispatch`](tool_dispatch/) | `lib/tool/dispatch_outcome.ml`, `lib/tool/tool_dispatch.ml`, `packages/agent_core/lib/llm_provider/stop_reason_wire.ml`. The rows of tool calls: `lib/keeper/keeper_stream_tool_accum.ml` when a stream ends, `lib/keeper/keeper_chat_agent_core_stream_bridge.ml` for the live view of the same stream, `lib/keeper/keeper_chat_store_message_append.ml` when a failed request is settled from its journal |
| [`tool_batch`](tool_batch/) | `packages/agent_core/lib/agent/agent_tool_batch_plan.ml`, `packages/agent_core/lib/agent/agent_tools.ml` and `packages/agent_core/lib/pipeline/pipeline_execution_resume.ml` |
| [`tool_rank`](tool_rank/) | `lib/sample_rank/tool_rank_laws.ml` gives the rounded index, both inclusive and strict empirical coverage indices, and interpolation bracket of a measured population. It routes two or three ordered positions through a partition and decides nearest-even rounding from a remainder, discarded fraction and parity. It also decides whether a stream sample replaces a slot. Under uniform draws each old observation and the newcomer have equal inclusion probability. The random source and binary64 adapter stay in OCaml. `test/test_measured_samples.ml` compares it with exact rationals and `test/test_tool_metrics_series.ml` checks ranks and store projections. |
| [`runtime_concurrency`](runtime_concurrency/) | `lib/eio_context/eio_context.ml`, `lib/server/server_rocq_source_events.ml` |
| [`seat_order`](seat_order/) | Who gets the next free seat of one HTTP model account when any number of Keepers, judges and memory jobs share it. A class is served oldest first. No seat is lost, given twice or left empty beside a waiter, in whatever order requests, grants, departures and new numbers come. While the run limit stays the same, a waiting request sees a bounded number of seats go to others, and one more request in its class raises that number by a fixed amount. Without a limit a lower class has no such bound. Extracted to `lib/seat_order_laws/`; [`slot_scheduler.ml`](../packages/agent_core/lib/llm_provider/slot_scheduler.ml) keeps the mutex, the promises and the compare-and-set between a grant and a departure. The bounds count seats, not time. |
| [`keeper_scheduling`](keeper_scheduling/) | `lib/keeper/keeper_owner.ml`, `keeper_official_client_retained_results.ml`, `keeper_client_tool_outbox.ml`, `keeper_heartbeat_stimulus_intake.ml`, `keeper_unified_turn.ml` |
| [`keeper_fork`](keeper_fork/) | [Fork admission, effect and join](#keeper-fork) |
| [`approved_effect`](approved_effect/) | What the host does with a call that was approved, and what becomes of the approval when the turn that heard of it ends. However visits, failed writes and restarts follow one another, the call begins at most once, and a written result never says that it did not start when it did. A turn that ends its work is enough while the store answers and the process lives. The host writes the result of its own call and refuses a stored call that this build cannot read. A call that stopped before its approval was spent is written as not started, also when its producer could not say so. The approval of a call that the Keeper makes itself goes along while the work goes on. When the work ends, a turn that used one of several approvals leaves the others to a later turn, and a turn that used none closes only the first. The approval of a chat request that was called off is closed too, and its call never begins. Extracted to `lib/keeper/approved_effect_laws.{ml,mli}`. [`keeper_gate_replay.ml`](../lib/keeper/keeper_gate_replay.ml) asks `visit` and `known`, and [`keeper_approval_queue_delivery.ml`](../lib/keeper/keeper_approval_queue_delivery.ml) asks `after_the_turn`. [`keeper_heartbeat_loop.ml`](../lib/keeper/keeper_heartbeat_loop.ml) asks `keeps_unused`. That the approval is spent before the call goes is an assumption about [the Gate](../lib/keeper/keeper_gate_authorization.ml). It was checked against the code only by reading. [Composition.v](approved_effect/Composition.v) follows a turn's approvals to the queue rows that brought them, and the approval of a chat request to the end of its run. |
| [`writer_recovery`](writer_recovery/) | `librarian_store.ml`, `librarian_log_store.ml`, `librarian_machine.ml` and `keeper_memory_snapshot_file.ml` |
| [`writer_questions`](writer_questions/) | `lib/librarian/librarian_machine.ml`, `librarian_question.ml` and `librarian_plan.ml` |
| [`writer_registry`](writer_registry/) | `lib/librarian/librarian_writers.ml`, `librarian_writer.ml`, `librarian_store.ml`, `librarian_machine.ml`, `lib/keeper/keeper_tool_memory_validation.ml` |
| [`patchbay_heard_at`](patchbay_heard_at/) | `lib/patchbay/patchbay_signal.ml` and `lib/patchbay/patchbay_engine.ml` |
| [`turn_delivery`](turn_delivery/) | `lib/librarian/librarian_question_units.ml`, `librarian_unread.ml` and `librarian_store.ml` |
| [`librarian_bottom`](librarian_bottom/) | `lib/librarian/librarian_bottom.ml` and `librarian_machine.ml` |
| [`patchbay_loop`](patchbay_loop/) | `lib/patchbay/patchbay_loop.ml`; `lib/patchbay_runtime.ml` asks when a group's idle signal goes out, and `lib/patchbay_kept_sources.ml` who queues the row of a due schedule; `lib/keeper/keeper_person_wake.ml` asks which rows open a turn on a person's Runtime; `lib/keeper/keeper_schedule_row.ml` asks which rows a schedule left |
| [`board_attention`](board_attention/) | `lib/keeper/keeper_board_attention_candidate.ml`, `keeper_board_attention_partition.ml` |
| [`event_queue_transition`](event_queue_transition/) | `lib/keeper_runtime/keeper_event_queue_state_core.ml`, `lib/keeper_runtime/keeper_event_queue_state_wire.ml`, `lib/keeper_runtime/keeper_schedule_generation.ml`, `lib/keeper_runtime/keeper_verdict_receipt.ml`, `lib/keeper_runtime/keeper_event_queue_persistence.ml`, `lib/keeper/keeper_verdict_history.ml`, `lib/keeper/keeper_schedule_input.ml`, `lib/keeper/keeper_reaction_ledger.ml`, `lib/keeper/keeper_event_queue_recovery.ml`, `lib/keeper/keeper_paused_work_disposition_receipt.ml`, `lib/server/server_dashboard_http_keeper_event_queue_operator_execute.ml`, `lib/server/server_schedule_consumers.ml`, `lib/keeper/keeper_producer_route.ml` and `lib/keeper_runtime/keeper_verdict_input.ml` |
| [`writer_observation`](writer_observation/) | `keeper_memory_observation.ml`, `librarian_archive.ml`, `keeper_memory_id_history.ml`, `memory_id_clset.ml`, `server_dashboard_http_keeper_memory_reads.ml`, `workspace_memory_inventory.ml`, `keeper_covered_point.ml`, `keeper_request_start.ml`, `keeper_turn_driver_try_provider.ml` |
| [`row_facts`](row_facts/) | `lib/core/fact_cell.ml`, `lib/dated_jsonl/dated_jsonl.ml`, `lib/keeper/keeper_row_facts.ml` |
| [`curator_narrowing`](curator_narrowing/) | `lib/workspace_memory/workspace_memory_narrowing.ml` |
| [`turn_reader`](turn_reader/) | `lib/keeper/keeper_unread_turn_bundles.ml`, `lib/librarian/librarian_unread.ml` |
| [`librarian_width`](librarian_width/) | `lib/librarian/librarian_width.ml` and `librarian_unread.ml` |
| [`writer_progress`](writer_progress/) | `lib/librarian/librarian_level.ml`, `librarian_machine.ml`, `librarian_writer.ml`, `pending_molt_lattice.ml` |
| [`runtime_verification`](runtime_verification/) | The readiness challenge in [Runtime_verification](../lib/runtime/runtime_verification.ml) judges the response, observed identity, tool call and consumption. [Runtime_verification_contract](../lib/runtime_verification_contract/runtime_verification_contract.ml) checks the published evidence against the same decision. The transport supplies the model name and the comparison with the actual tool result. |
| [`tail_window`](tail_window/) | Which atoms a request leaves out when its provider holds only so many bytes, and how far back a history is read for it. When the end of a history is read back for the message that opens the earliest atom a request may start from, the later of such a place and the cut is the same atom it is on the whole history. Extracted to `lib/runtime/tail_window_laws.{ml,mli}`; [`runtime_model_input_tail_window.ml`](../lib/runtime/runtime_model_input_tail_window.ml) counts and weighs the atoms, and [`keeper_history_reach.ml`](../lib/keeper/keeper_history_reach.ml) names the places and the messages that open their atoms. |
| [`runtime_context`](runtime_context/) | Scoped windows in `lib/runtime/runtime_instance.ml`, `runtime_adapter.ml` and `lib/keeper/keeper_context_runtime.ml`. ACP combines window observations in `runtime_acp_client.ml` and decides when to resend in `keeper_acp_session.ml`. |
| [`runtime_standing`](runtime_standing/) | `lib/runtime/runtime_standing.ml`, `lib/runtime/runtime_candidate_backpressure_state.ml`, `lib/runtime/runtime_candidate_standing.ml`, `lib/graphql_api.ml`, `lib/exact_lane_walk.ml`, `lib/server/server_lane_addon_exact.ml`, `lib/keeper/keeper_turn_driver.ml` |
| [`runtime_walk`](runtime_walk/) | What one attempt at a turn did outside, whether the turn may go out again, and who gets the input after a runtime failed. A call that may have reached outside counts, whatever is reported after it. A call that the client spent on its own session counts as one that was never made. Text that a reader was shown forbids a second answer. When a runtime was at fault, the turn asks the next one that is not inside a time its provider stated. When the turn may not ask another one, a heartbeat turn that had asked an untried runtime hands on the ones that are still untried. After a possible effect that list opens no turn: it only says with whom the next turn starts, and the runtime that failed leads that turn only while the others rest or have just failed ([Composition.v](runtime_walk/Composition.v)). Extracted to `lib/runtime_walk_laws/runtime_walk_laws.{ml,mli}`; [`keeper_official_client_attempt.ml`](../lib/keeper/keeper_official_client_attempt.ml) folds the reports of an attempt, and asks for the ACP, Codex and Claude Code hosts before one of them starts over with less. [`keeper_turn_driver_try_provider.ml`](../lib/keeper/keeper_turn_driver_try_provider.ml) asks for a provider that MASC calls directly. [`keeper_lane_walk.ml`](../lib/keeper/keeper_lane_walk.ml) asks `next_step` after each failed attempt of a lane, and `nothing_to_repeat` whether the list it hands on opens the next turn. |
| [`writer_budget`](writer_budget/) | `lib/keeper/keeper_memory_os_render.ml`, `keeper_memory_source_current.ml`, `keeper_memory_commit_notifications.ml`, `keeper_compaction.ml`, `keeper_tool_memory_validation.ml`, `keeper_memory_writers.ml`, `lib/librarian/librarian_machine.ml` |
| [`memory_balance`](memory_balance/) | `lib/memory_diff_projection.ml`, `lib/masc_tui/ui/memory_flow.ml`, `lib/keeper/keeper_memory_journal_trend.ml`, `lib/keeper/keeper_memory_os_support_core.ml` and `lib/librarian/librarian_history_effects.ml`, `lib/librarian/librarian_history_inventory.ml`, `lib/librarian/librarian_snapshot_change.ml` |
| [`memory_support`](memory_support/) | `lib/librarian/librarian_history_inventory.ml`, `lib/keeper/keeper_memory_support_queue.ml`, `lib/keeper/keeper_memory_os_support_core.ml` |
| [`memory_replacement`](memory_replacement/) | [Keeper replacement history](../lib/keeper/keeper_memory_replacement.ml) folds verified journal rows with `advance`. A linked path has one origin and no repeated ID. Removal ends that path even if the ID returns. |
| [`verification_report`](verification_report/) | `lib/dashboard_rocq/dashboard_rocq.ml`, `lib/dashboard_rocq/rocq_registry.ml`, `lib/server/server_rocq_source_events.ml`, `lib/masc_tui/protocol/wire_rocq.ml` and `lib/masc_tui/store/update_http_work.ml` |
| [`keeper_working_context`](keeper_working_context/) | `lib/keeper/keeper_librarian_context_readership.ml` and `lib/keeper/keeper_working_context_pass.ml` |
| [`compact_cancellation`](compact_cancellation/) | `lib/keeper_runtime/keeper_event_queue_state_core.ml`, `lib/keeper_runtime/keeper_event_queue_cancellation_replay.ml` via `lib/server/server_dashboard_http_keeper_event_queue_operator_execute.ml` |
| [`queue_operation`](queue_operation/) | `lib/keeper_runtime/keeper_event_queue.ml`, `lib/keeper_runtime/keeper_event_queue_time.ml`, `lib/keeper_runtime/keeper_event_queue_operation_id.ml`, `lib/keeper_runtime/keeper_event_queue_operation_owner.ml`, `lib/keeper_runtime/keeper_queue_receipt_store.ml`, `lib/keeper_runtime/keeper_event_queue_persistence.ml`, `lib/keeper/keeper_paused_work_disposition_receipt.ml` and `lib/keeper/keeper_reaction_ledger.ml` |
| [`patch_walk`](patch_walk/) | `lib/patchbay/patchbay_walks.ml` checks the walks that a patch declares; `lib/patchbay/patchbay_loop.ml` and `lib/patchbay/patchbay_engine.ml` scope walk outputs by patch; `lib/keeper/keeper_patch_walk_run.ml` gives the outcome of a run; `lib/patch_walk_store/patch_walk_receipt_io.ml` and `lib/patch_walk_store/patch_walk_restart.ml` move a receipt; `lib/patch_walk_store/patch_walk_receipt.ml` decides which cables of a receipt get the result; `lib/patchbay_runtime.ml` asks `release` whether an answer that waited for its connector cable goes to the writer |
| [`failure_progress`](failure_progress/) | `lib/keeper/keeper_check_chain.ml` for a group check's failures, `lib/types/flaw_rejection_chain.ml` for a Task's flaw rejections ([Failure progress](#failure-progress)) |
| [`radio_clock`](radio_clock/) | [`Radio_store.Clock`](../lib/radio_store/radio_store_clock.ml) reads a channel in one transaction. The extracted `world_of` projects deadlines and fractional lengths, the queue, conversation, requests and programme into the input of `clock`. The `stage_audio` rule tells [`Radio_store.Stage`](../lib/radio_store/radio_store_stage.ml) whether the newest active cue occupies the microphone. The worker still uses the Python clock for audio. With a decider configured, `addons/radio/worker.py` installs `ClockShadow` to compare its choices with `masc-radio-decide` through `lib/radio_clock_wire/radio_clock_wire.ml`. |
| [`shadow_comparison`](shadow_comparison/) | `Radio_clock_wire.assess_with_material` replays a recorded candidate before considering the observed choice or its explanations. A timed match also needs the material due in that occurrence. `addons/radio/clock-material.toml` classifies starts for the worker and report. |
| [`radio_recording`](radio_recording/) | Pure radio recording decision laws (edition compatibility, pure-noise YouTube repair, cross-script channel alias capping, ISRC/preferred-ISRC promotion, the "Topic" channel and `has_isrc` tie-breaks, deterministic winner selection, and which recording stays when two services name different ISRCs) and the reading of titles and credits (labels, editions, names, the search plan, the artist and the song in an upload's title, a title without the tags of its upload, and the facts that the decisions take) extracted to `lib/radio_recording_laws/radio_recording_laws.{ml,mli}`. |
| [`radio_credits`](radio_credits/) | A release belongs to the artist and work on which the recording identifiers agree. Conflicting credits and incomplete lists of releases are withheld. Extracted to `lib/radio_credits_laws/radio_credits_laws.{ml,mli}`. |
| [`radio_catalog`](radio_catalog/) | What the radio's song catalog keeps of a song when new details come, which other recordings may be played for it, from which places a listener without any service can hear it, when other services are asked for it again, how well it answers a search, and in which order the songs that the services found are shown, extracted to `lib/radio_catalog_laws/radio_catalog_laws.{ml,mli}`. A song that is queued or playing keeps its details, and no detail is forgotten for lack of a new one. A recording that the station linked by itself never gives out one of its files. A song with more of the searched words is not listed after one with fewer. Of the found songs none is lost by the order, one that may not be played again yet comes after all others, and a page keeps every song that the search has just saved. The reserve can announce only a supported recording. It excludes unavailable videos and requires a playable video when the station requires automatic playback. |
| [`radio_asks`](radio_asks/) | What a radio station remembers between its questions to music services, extracted to `lib/radio_asks_laws/radio_asks_laws.{ml,mli}`. A kept answer is given only to the question it was for and before its end, and the last answer to a question is the one that is given. No more answers are kept than there is room for, and while there is room none goes before its end. A token is used only for the login it was given to and in its time, and not again once the service has refused it. A login that was turned away is not tried again until its wait is over, and another login is tried at once. |
| [`radio_articles`](radio_articles/) | Choose a sourced article and fit its sections within the station’s limits without marking a shortened passage as complete. A picture requires permission and attribution. Extracted to `lib/radio_articles_laws/radio_articles_laws.{ml,mli}`. |
| [`radio_briefs`](radio_briefs/) | What the team of a radio programme prepares for its presenter, extracted to `lib/radio_briefs_laws/radio_briefs_laws.{ml,mli}`. The notes for an hour are shown only to the programme, hours and presenter that they were written for, and only the newest of them. A programme that loses its hour and gets it back does not get its old notes back, and nobody is asked again to write notes that the team took back. A music editor who is still working keeps the same commission through every save, and work that was handed in or called off is not asked for again while the programme keeps its hour. Only the editor who was asked can keep the work open. Only the editor of the next programme is asked, and one who was asked before keeps the same request when another programme comes in between. A passage of a recording is never all of it, and a guest waits for no songs. An editor needs a private line for a commission. Only the programme team or operator can replace the song list, and every song has to be available. Planning never reopens a day the station has observed. Only real occurrences within the local broadcast day belong to its plan. Only the assigned editor and operator can read the next plan. An editor still sees missing work after a delivery. Music research leaves the desk when settled or recalled. An available guest can see the notes for the programme they are invited to. Presenter and newsroom access are independent of a guest seat. |
| [`radio_shifts`](radio_shifts/) | Who can present or cover a shift, which bookings and changes a station takes, who presents a channel, who can invite, accept, decline or release, who held a programme or let it go, and when nobody of the standby roster is left to ask, extracted to `lib/radio_shifts_laws/radio_shifts_laws.{ml,mli}`. No booking and no change gives a presenter two channels at once, and a refusal names the shift that is in the way. A confirmed shift keeps its id. An invitation holds nothing before its answer and undoes no release. Two channels never have the same presenter at the same instant, the timetable does not call back who let a programme go, and tidying one shift preserves the presenter while the bookings stay fixed. A standby offer takes one answer, and a presenter is told that no relief comes only after everybody on the roster passed. A relief item cannot displace a confirmed presenter. A named substitute needs an accepted shift to speak for a channel. The presenter taking the microphone gets the handover. Only the immediate successor can be asked privately to prepare, while both lines are connected and the timetable is current. A presenter free at any handover stays on the relief roster. A later timetable alone cannot establish a past commitment. |
| [`radio_aircheck`](radio_aircheck/) | The recorded start range of a shift and the completed turns that its presenter can review. A new private note needs a visible line and a matching revision. An identical retry keeps the old revision. Extracted to `lib/radio_aircheck_laws/radio_aircheck_laws.{ml,mli}`. The elapsed intervals of a shift determine its unlogged time. An overlap adds no gap and a replacement closes the preceding sound. A current relief offer gives the invited substitute the last completed lines. The actual start sequence shows whether the primary presenter spoke again. A reviewed song removed from a completed link can be recalled until a later song starts, including the first note after a spoken introduction. Replay only a complete recorded turn with retained sound and words. A song introduction comes from an earlier presenter turn of that channel and never from a news item. Keep programme order when there is a replayable voice. Recheck access, the take and its file before serving the sound. |
| [`radio_schedule`](radio_schedule/) | Which programme of a radio channel covers an hour, who presents it, who may join, and which schedules a station may load, extracted to `lib/radio_schedule_laws/radio_schedule_laws.{ml,mli}`. An hour belongs to one programme at most, in whatever order the settings list them. A schedule that loads gives nobody two channels in the same hour, and a schedule is refused only for two channels that share a presenter. A channel opened on the air has no presenter outside its programme, and a timetable set on the air alone decides who has each hour. Two timed minutes never have their windows open at once. Replacing or clearing the timetable of one channel leaves the rest intact. Only an existing channel can receive a new timetable. The settings file and the operator check the same newsroom for editors. |
| [`quiz_course`](quiz_course/) | How one quiz of the operator goes on. A question on the screen stays until it is answered, and while it waits its item is not asked again. A quiz ends without a question only with a reason. An author that refuses every request is not asked for ever, whatever is answered in between. Each question the author wrote is asked or refused for a true reason. Extracted to `lib/quiz_course_laws/quiz_course_laws.{ml,mli}`; [`lib/operator_quiz/`](../lib/operator_quiz/) reads the records, keeps the log and asks these rules in their order. |
| [`madeof_ideas`](madeof_ideas/) | How the madeof Add-on gathers ideas for a page and which it keeps. A call ends after ten answers at the latest. Until then it asks something or ends with the ideas that came, which may be none. A question is asked at most twice, the second time with the reason why the first answer was of no use, and nobody is asked again where nobody is connected. An idea that came stays, whatever is heard and however often the page is called again, and calling a page again that ended without a ranking asks for what is missing. Only ideas that came are kept: once all three came and were ranked, two different ones that the third does not stand above, and without a ranking all of them. That a ranking is asked for only when all three came is a rule; that only asked questions are answered is left to the worker. Each idea is to be drawn in another way, and the ways that suit the question go first. Extracted to `lib/madeof_ideas_laws/madeof_ideas_laws.{ml,mli}`; [`lib/madeof_worker/`](../lib/madeof_worker/) reads the answers, keeps them and rolls the lots. |
| [`radio_signals`](radio_signals/) | Which signal of a radio station goes to a presenter next, and what a failed attempt, a late receipt or a new request does to one, extracted to `lib/radio_signals_laws/radio_signals_laws.{ml,mli}`. A delivered signal never changes again. A signal is given up after twenty failures, counted anew when its question goes on the air, and waits at most 256 seconds for its next attempt. A station that is off the air sends no live call, and a private question that somebody may have received never moves to the shared cue. A restart can recover one call over several covering clips. Only the immediate start of a colleague's bulletin at the end of a skipped standby clip bridges that interruption. A receipt starts the reminder delay, and a later delivered song cue ends that absence. An advance cue leaves the first call after a song open. Only a superseded call can be replaced. The same attempt must still occupy the line to be interrupted. An interrupted preparation cannot go out again, but one that may have left the station can still take its receipt. A superseded calendar delivery keeps a definitive receipt, even while a later edition is pending. A host grant admits only the matching nonempty event. It cannot become a request for a collection. |
| [`radio_speech`](radio_speech/) | A presenter explicitly invites a guest or closes a thread. Only a versioned choice can refer to a suggestion, and only an adjacent track can be named as the previous song. Extracted to `lib/radio_speech_laws/radio_speech_laws.{ml,mli}`. |
| [`radio_panel`](radio_panel/) | Which question of a radio presenter a guest can still answer, which answer may go on the air, what of a conversation was heard, and who has the floor, extracted to `lib/radio_panel_laws/radio_panel_laws.{ml,mli}`. A question takes one decision. An answer goes on the air only after its question did, and a line is not played when the station dropped a question that it builds on. Only what was heard to the end is quoted to a presenter as said before. Relief credits follow the booked introduction and its song. Only an unattached voice can stand alone. An exchange can continue only if the opening question follows both channel closures and the latest question and any named reply remain valid. A shift report withholds withdrawn names and unfinished replies. A carried question needs a reply, a refusal or a presenter return in this shift. A presenter's recap counts both sides of an hour boundary. A withdrawn, interrupted or queued reply cannot supply the words of the next exchange. The latest aired question across the channel decides whether to show what followed a guest's answer. An unanswered new question blocks a return to an older answer. Only the invited guest can preview an earlier answer with the same speakers before the queued question. A missing question withholds the private exchange. A host can quote the latest completed exchange only if no newer question blocks it, with a first turn from the same thread. A presenter may close an open invitation. Only its guest or the operator can retract the answer. A playing answer is cut short and completed airtime is retained. Only the invited guest can share a prepared answer. A review-bound question cannot turn into a live recording when its preparation window closes. |
| [`radio_requests`](radio_requests/) | Which requests of a radio channel's listeners still need somebody, which hold its airtime, which one a presenter reads first, and what may still be done to one, extracted to `lib/radio_requests_laws/radio_requests_laws.{ml,mli}`. A request that was played, answered or turned down never changes again. One whose answer waits in the queue gets no second answer. Every other open one is counted as waiting, and takes any piece of its channel that plays no other song. The order of the inbox compares any two requests, has no circles, and puts what is on its way last. Only playout can record a play. Repeating a terminal answer preserves the original attribution. |
| [`radio_news`](radio_news/) | How long a radio newsroom's story is open, which feed it is credited to, which articles the desk is offered, and what a changed headline does to a story, extracted to `lib/radio_news_laws/radio_news_laws.{ml,mli}`. A story is credited to a feed that its channel takes, and of those to one with the most time. A story that was aired or closed never opens again. A new headline replaces the old one only when every feed that has the article now agrees on it, and a new edition gets no more time than the one before. [The station's reader](../lib/radio_bulletins/radio_bulletins_news.ml) takes only approved sentences of its own newsroom that no presenter has claimed. A recording must be current and fit before it can start. A listening note retains only a completed, current notice. A bulletin also requires its original feed, verification before broadcast and no correction. Approval uses the effective state and exact published edition. A retained credit cannot reopen a closed story. |
| [`radio_heard`](radio_heard/) | When a radio station may fetch an episode of somebody else's programme, how long it keeps the transcript, and what of it a presenter is offered, extracted to `lib/radio_heard_laws/radio_heard_laws.{ml,mli}`. In any order of restarts, failed downloads and late deliveries, a recording is handed over for transcription at most once, provided the command that hands it over says that nothing was sent only when nothing was. The server behind that command may still pass it on to a second service when the first one fails. A recording that did not leave the station can be tried again when it is a podcast. The same program that wrote the handover down only with the answer would hand it over twice. A live broadcast is heard from its start or answered as missed. After its time, or when its programme leaves the settings, no transcript is left, and what the newsroom decided stays. The newsroom decides once, on words that it can still read, and a presenter is offered only a piece that it wrote and whose passage is still there. A programme that left the settings and came back brings no old piece with it. |
| [`radio_reserve`](radio_reserve/) | When the station may bring back a reviewed song. Editorial choices are limited to available fresh songs. An early return must be the longest rested and cannot repeat the latest start. The stored deadline still applies after an introduction. [The plan](../lib/radio_store/radio_store_reserve_plan.ml) reads the operator’s settings and renders its approved wording. The [curator](../lib/radio_store/radio_store_curation.ml) may prepare an offer in private during a conversation. A recommendation follows an explicitly linked recording of the same length. Only the operator can see a retained receipt. |
| [`radio_breaks`](radio_breaks/) | After a playout decision, when to call the presenter, leave them in conversation or review, remind them as a song ends, and offer a single break to the standby roster. An undeliverable invitation cannot hold the microphone. A song with its next script ready needs no reminder. Extracted to `lib/radio_breaks_laws/radio_breaks_laws.{ml,mli}`. |
| [`radio_scripts`](radio_scripts/) | What may be done to a script for a radio station, who may accept it, whose turn it is at the editor, and what a script keeps for itself until it was played, extracted to `lib/radio_scripts_laws/radio_scripts_laws.{ml,mli}`. Only words that an editor has accepted are queued, and words that were written anew need a new decision. A patch may judge a presenter's script instead of an editor. Its approval counts only when it says why, the station sent the text of every source that the script cites, and the answer confirms each of them. The [store](../lib/radio_store/radio_store_script_verdict.ml) says which sources those are. A late answer decides nothing, and words that nobody could judge let the next script through. Nobody accepts their own words, nor a script about their own story. The editor reads one script of a programme at a time. A script that was given up stays so. A guest's answer is shown to the editor only when the guest agreed to it, and nothing but the accepted words counts as the answer. The [reserve](../lib/radio_store/radio_store_reserve.ml) needs an independent approval before the introduction, the complete song before the cutoff and the same credits and listening note. A participant can list their own scripts. A current invitation opens the first draft under review, and a result belongs to its author. A private reply draft matches the invited author and the precise question. Only answers still in review or returned for changes can be resumed. A prepared answer stays with its invited editor and the same currently shared turn. Only a verified receipt from a previous controller can trigger a single replacement of an unopened invitation. Reading requires an independent editor and a valid passage. Only the owner or operator can withdraw an open revision. Reissuing its review also requires a live, current and replaceable invitation. A panel decision keeps its explanation, a source check needs a fresh one, approval names the very excerpt and no curator judges that selection. Only the first question gets a fresh conversation. Recheck the decision, sources and curators before queuing the recording. Only a returned revision can change. Only reselection can replace the song. A listener keeps the promised recording, and a changed selection or invitation leaves the old observation behind. A presenter retry can return the original pending receipt. A song rewrite retains its place, a distinct answer keeps its identity, and an offered recording requires a script. |
| [`radio_reports`](radio_reports/) | How long a radio station may read out a public report of the weather or the traffic, and which places it names, extracted to `lib/radio_reports_laws/radio_reports_laws.{ml,mli}`. A report holds from its measurement for a fixed time, and an answer that is older than its limit, or that a cache kept longer, is refused. The national report names one place of every area of the country, the first that has a measurement, and there is no report while an area has none. The words for the local places name every measured place once and start with those of the national report. The coldest and the warmest place are two places, and none is colder or warmer. |
| [`radio_retakes`](radio_retakes/) | An accepted script has one recording in progress. A fresh decision retires the earlier attempt without inheriting its refusal or delay. Extracted to `lib/radio_retakes_laws/radio_retakes_laws.{ml,mli}`. Only a measured recording that cannot fit even now can lose its approval for length. A guest's answer cannot push a promised song past the handover. A guest answer must fit its place, respect any other booking and preserve requests. A busy queue cannot revoke approval. A linked recording stays only in its measured place. Postponement releases the provisional rows, and a private invitation needs its own line. Omitting irrelevant reads preserves placement. A song must start before handover. A listener's request must also finish by that boundary. An unscripted question retains its guest and prompt in the queue even when the invitation must wait for airtime. The introduced song must be reachable in the same order after any intervening pieces. A displaced song postpones the recording. |
| [`radio_notes`](radio_notes/) | When a song has a complete answer, when more material is on the way and which credits may accompany a recent play. Extracted to `lib/radio_notes_laws/radio_notes_laws.{ml,mli}`. Lookups resume at retry and expiry deadlines. An unlisted song cannot promise a lookup and an invalid answer cannot cause an immediate retry. Collect the cover and the song independently without losing a pending retry. |
| [`radio_recipients`](radio_recipients/) | Which presenter or guest still holds a call's original line, extracted to `lib/radio_recipients_laws/radio_recipients_laws.{ml,mli}`. A missing line can wait. A new recipient cannot inherit a call, and a question that has yet to air never goes to the shared cue. A booking must still be ahead, a substitute must be free and have time, and an unheard decline needs its recorded decision. A bulletin can defer the call over station audio, and silence only permits delivery after a committed observation. A direct submission reaches its presenter before the desks. The writer and a second role get no duplicate copy. A shared line alone cannot identify the reader of an old notice. The [calendar desk](../lib/radio_newsroom/radio_newsroom_calendar.ml) compares editions with actual receipts on the same private line. A pending alert waits for the current forecast after a restart. A guest can receive an unheard question only over the designated private line. A shared cue opens only after the question airs. |
| [`radio_audience`](radio_audience/) | How a radio station counts the receivers that play it, extracted to `lib/radio_audience_laws/radio_audience_laws.{ml,mli}`. A receiver is counted once and as it last said, and one that stopped or was silent for too long is not counted. The station never counts more receivers than its limit, and refuses only one that it does not count yet. The numbers of the channels add up to the number of the station. The time from one report to the next is divided between the hours: each gets the time that lies in it, and nothing is lost or added twice. The average of an hour is between its lowest and its highest number. A station that begins to count first waits until every receiver had time for a report, and no longer. Only a station that counts can be read. It checks field values before looking up a channel. A station that does not count skips both steps. The requested channel keeps its own hours. A bounded reply keeps the longest fitting suffix of whole hours. |
| [`radio_calls`](radio_calls/) | What a radio station says when it calls a presenter, and what it learns from the answer, extracted to `lib/radio_calls_laws/radio_calls_laws.{ml,mli}`. A call has only ids, numbers, a yes and one of the known reasons, whatever the station has. A guest hears only the channel, and news of a script only names it. A call has arrived only when MASC says that it keeps this very call. The station may ask somebody else instead only when not a byte of any attempt left it. A batch preserves priority and reserves each available line once. Only a story hint that never left the station can be removed before delivery. After a controller receives its tools, only a live return can bring failed calls forward. A failed commit leaves the return pending for the sender. |
| [`radio_voices`](radio_voices/) | Who reads a line aloud at a radio station, extracted to `lib/radio_voices_laws/radio_voices_laws.{ml,mli}`. Services are asked in the order of the station and only a resting one is passed. Nobody is asked for a line that was withdrawn, and a wanted line stays silent only when every service that is left rests. A line that a service refuses gives it no rest, and no service can ask for one that is longer than the station allows. The voice of the system is the last resort, and a station that chose a preset voice asks nobody else. A script keeps its selected language, profile and voice numbers and uses the measured recording only while that file is unchanged. Only an adjacent guest in the same conversation allows a pickup or closing. An opening question starts with its own timing. |
| [`radio_worker`](radio_worker/) | Which private calls reach the station, and which changes require the station to reload its settings. [`Radio_worker.call`](../lib/radio_worker/radio_worker.ml) applies the rules on the two host ports before invoking the desks. Only the operator can configure programmes or open the settings or voices page. The host observes configuration status and settlements. No desk here consumes a webhook delivery or accepts work while a preceding operation is unsettled. The newsroom headlines and deadline pages accept no webhook deliveries and make no changes. |
| [`radio_bulletins`](radio_bulletins/) | Which of its own reports, the weather and the traffic, a radio station may read out now, extracted to `lib/radio_bulletins_laws/radio_bulletins_laws.{ml,mli}`. A report starts only while it holds, and ends before it is out of date and before whatever comes next. The traffic is recorded only for a channel that asked and still has room. A recording never gives way to one of an earlier hour, and one that is refused had nothing new for a listener. What somebody may still be listening to can be fetched until it is out of date. The country does not wait for the endings of its cities. After failures in a row the next attempt comes later, but never later than a fixed time. |
| [`radio_themes`](radio_themes/) | How a radio station uses the recordings it made for itself, extracted to `lib/radio_themes_laws/radio_themes_laws.{ml,mli}`. A voice that is ready takes over an opening at the point where a voice fits, a signal at its next beat, and a background at once; it never waits for longer than the recording lasts. A programme gets no opening but its own, and the signal belongs to the time without one. Of several backgrounds the next one that is ready comes after the one that was heard last, so the same one is heard twice in a row only when no other is ready. |
| [`radio_reel`](radio_reel/) | Which of the station's own recordings can play, when a minute opens and when an ad has served it. [The library](../lib/radio_sounds/radio_sounds_reel.ml) checks the actual bytes and the published length. [The calendar](../lib/radio_sounds/radio_sounds_calendar.ml) supplies the local month and the real occurrences of each minute. Only an unrestricted notice may continue during a suspension. The [forecast](../lib/radio_sounds/radio_sounds_forecast.ml) counts complete plays and reports a shortage only when even the full set of eligible recordings cannot cover a run of bookings within the rest period. A later material page requires the same month edition. The channel needs both an untimed announcement and an introduced original to cover gaps. A booking cannot supply either. |
| [`radio_player`](radio_player/) | The local Spotify player in [Radio_outside.Player](../lib/radio_outside/radio_outside_player.ml) uses `lib/radio_player_laws` to admit a pairing folder, keep the same live attempt or replace its child, and identify an exit. The operating system supplies the metadata and confirms the process exit. |
| [`radio_searches`](radio_searches/) | What a radio station does with a search for songs, extracted to `lib/radio_searches_laws/radio_searches_laws.{ml,mli}`. A music service is asked for a mix when the catalog has no song of it that can be played, or that is the song that was named. What the other services have keeps nobody from being asked. Of songs that count as the same the first stays, in the order that they had, and what the catalog has comes before what else was found. A recording is one choice, which stands where its first song was found, and no song is lost. A chart needs a dated snapshot for this storefront. Ranks keep the provider's order without dropping entries. A queue revision binds a search to the advertised queue. Comparison checks the identities and credits again, limits service lookups and visits both lists of notes in order. |
| [`radio_newsroom`](radio_newsroom/) | When the news desk of a radio station asks the publishers and whom it tells, extracted to `lib/radio_newsroom_laws/radio_newsroom_laws.{ml,mli}`. The publishers have their rest unless something changed. Nobody is called without news, and an editor who takes over gets all that waits. An alert goes only to whoever has the channel now, and open news is not dropped. The page of an article is read once for everybody who asks. The authenticated operator and the current newsroom see the editorial line. The presenter can read leads. A recommendation ends at the earlier deadline and must still match an unreserved edition. |
| [`radio_web`](radio_web/) | What the door of a radio station's pages decides, extracted to `lib/radio_web_laws/radio_web_laws.{ml,mli}`. Only a request for one of our own names is answered, and only our own page changes something. Nobody asks more often than allowed in any window of time. The seats for live news never run over, and a listener who is slow takes bounded space and misses only the oldest. The part of a recording that was asked for lies in it, and every byte of it is sent once. A blank search asks for nothing and every search stays within its limits. A request for a song that was picked or linked is not read as words, and praise counts only for the programme that its page showed. The playlist of a closed channel remains available. Its scripts stay closed. The script cursor names the last item sent when another follows. A picture must remain current until the read completes and its cache lifetime cannot extend past either observation's remaining time. |
| [`group_membership`](group_membership/) | `lib/keeper/keeper_turn_up_config_persistence.ml` picks the group keeper_up and the Keeper declaration commit check under the group config lock |
| [`outside_text`](outside_text/) | `lib/outside_text_writer.ml` judges who wrote a Discord message and where a writer stands in relation to the turn's principal. Text an Add-on handed over names its installation beside an unknown writer. Another Keeper's reply brings the writers its session held, a person's Slack account as that person. `lib/keeper/keeper_turn_principal.ml` asks it who opened a turn and whom the turn acts for. `Keeper_tool_approval_registry` uses the same suite to decide whether to claim an answer, wait for verification or look for a timeout. `lib/keeper/keeper_tool_effect.ml` asks it where a post lands: in the conversation the turn answers, beside it in the same channel, or in another channel. `lib/patchbay/patchbay_connector_path.ml` asks it whether an answer to a channel goes at once or passes its cable. [Composition.v](outside_text/Composition.v) connects the admitted sandbox network and a call's stored input to Execute writers and their retention across compaction in the same session, and the route of an answer to its release in [`patch_walk`](patch_walk/). |
| [`quiz_questions`](quiz_questions/) | Which questions of the author the operator quiz asks. A question with choices can be answered right and can be answered wrong, a question in words says what its answer must state, nothing shown is blank, and every quote stands in a record that this session read, or was shown with the item that is asked again. Extracted to `lib/quiz_question_laws/quiz_question_laws.{ml,mli}`; [`lib/operator_quiz/operator_quiz_draft.ml`](../lib/operator_quiz/operator_quiz_draft.ml) reads the author's answer and looks for the quotes. |
| [`conversation_start`](conversation_start/) | Where a Keeper's conversation starts after a history clear, which stored rows may be shown, and who wrote the text it holds. One line of `session-record.jsonl` hides the rows from before and starts the list of writers again. Extracted to `lib/keeper/conversation_start_laws.{ml,mli}`; [`keeper_session_record.ml`](../lib/keeper/keeper_session_record.ml) reads and writes the lines. The readers of the saved messages, the chat and the call log ask it which rows to show. A late result, and a chat row that a tool reads back, ask it whose names go on the record. The header of [ConversationStartLaws.v](conversation_start/ConversationStartLaws.v) names those readers, the stores a clear cuts instead, and the text that enters with its writers. [Composition.v](conversation_start/Composition.v) joins it to the approval rule of `outside_text` and to the Librarian's work in progress |
| [`camera_preview`](camera_preview/) | Who opens this computer's camera, and what is said about it. A request from the rack only asks. A click on the page that showed the present state opens the camera once, and only that page is believed about it. A page that stops answering leaves the camera unconfirmed, never stopped. Extracted to `lib/camera_worker/camera_preview_laws.{ml,mli}`; [`camera_preview.ml`](../lib/camera_worker/camera_preview.ml) reads the clock and keeps the answer. [`camera_worker.ml`](../lib/camera_worker/camera_worker.ml) answers the Lane host from `taken`, and [Composition.v](camera_preview/Composition.v) follows that answer into the receipt. |
| [`page_access`](page_access/) | Whose requests a page that a worker serves on this computer answers. A name that leads here from outside gets no answer, only the page itself reports something, and another site can lead the operator to the page and nothing more. Extracted to `lib/page_access_laws/page_access_laws.{ml,mli}`; [`camera_controls.ml`](../lib/camera_worker/camera_controls.ml) reads the method and the headers, and [`trpg_table_worker_web.ml`](../lib/trpg_table_worker/trpg_table_worker_web.ml) reads the headers for a screen that reports nothing. [Composition.v](page_access/Composition.v) follows the answer to the camera and to the frames of the screen. |
| [`machine_pad`](machine_pad/) | Who may move the shared DOS machine, and what the caller of a call that failed is told. Whoever moves a machine that nobody holds takes the pad, and nobody else's call takes it from a player who can still play. A fact that the host cannot read never frees a pad. The lane and the worker say "nothing happened" only when the machine and its saves are as they were, and never put in doubt a call that only reads. A worker whose answer never arrives is told as a doubt, whatever the call was. Extracted to `lib/machine_pad_laws/machine_pad_laws.{ml,mli}`; [`machine_addon_host.ml`](../lib/machine_addon_host.ml) asks `check` with the facts that [`keeper_machine_controller_authority.ml`](../lib/keeper/keeper_machine_controller_authority.ml) reads, [`dos_addon_worker.ml`](../lib/dos_worker/dos_addon_worker.ml) asks `recheck` before the machine moves, [`dos_lane.ml`](../lib/dos_lane/dos_lane.ml) keeps the pad and says how far a call got. `ending_of` makes of that the word for a failed call in [`dos_machine_tools.ml`](../lib/dos_tools/dos_machine_tools.ml), the DOS worker and [`msx_addon_worker.ml`](../lib/msx_worker/msx_addon_worker.ml). The play page ([`server_routes_http_routes_play_page.ml`](../lib/server/server_routes_http_routes_play_page.ml)) offers a key when `screen_for` says that it would work. [Composition.v](machine_pad/Composition.v) relates a holder's phase to `keeper_state_machine`: a Keeper that can run a turn keeps the pad. |
| [`machine_saves`](machine_saves/) | The saves of the DOS and the MSX machine. Nothing is deleted or restored without its name, and a call with a word that nobody knows does nothing. A new save stays under the limit, and deleting as many as the refusal says makes room for one. The names that a machine writes itself are not for callers to save over or delete, and they do not count, so a caller can always make room. Reading the list to its last page shows every save once, when none is written in between. Extracted to `lib/machine_saves_laws/machine_saves_laws.{ml,mli}`; [`lib/machine_checkpoint/machine_checkpoint.ml`](../lib/machine_checkpoint/machine_checkpoint.ml) reads the call and the directory, and writes and removes the files. [`dos_lane.ml`](../lib/dos_lane/dos_lane.ml) and [`msx_lane.ml`](../lib/msx_lane/msx_lane.ml) say which names are the machine's own. |
| [`dos_saves`](dos_saves/) | What the shared DOS machine may write over, and what a restart brings back. A save leaves both autosave files only when the game that wrote it goes on, or when the caller who started another game agreed. This holds when any write fails and when the server goes down in the middle. A game that somebody ejected does not come back. Extracted to `lib/dos_save_laws/dos_save_laws.{ml,mli}`; [`dos_lane.ml`](../lib/dos_lane/dos_lane.ml) reads the files, carries out each plan and says how each deed went. [Composition.v](dos_saves/Composition.v) follows one call through the pad, the machine and its saves. |
| [`music_timeline`](music_timeline/) | Which events of a song sound in the next frames, and where the song is then. A pass through the song or through its repeated part sounds every event of it once, on its own frame, at any speed. Asking for the frames in parts gives the same as asking for all of them, and a change of speed loses nothing. Extracted to `lib/music_timeline_laws/music_timeline_laws.{ml,mli}`. [`tools/music-rules`](../tools/music-rules/) compiles it into a JavaScript module for the page's audio thread and compares the answers of the two. [`core.ts`](../dashboard/src/lib/music-player/core.ts) plays the songs of Music Studio by it: it is stage 0 of [the player of our own](../docs/rfc/RFC-music-plays-through-a-player-of-our-own.md). |
| [`music_notes`](music_notes/) | Which notes begin, are let go of and end when a MIDI message comes: keys, the pedal, a key struck again, notes of one class that cut each other, and a jump to another moment of the song. The arithmetic can follow every order it gets, for it is only told about notes that sound. Without a key or a pedal down every note is over after the longest fade of the font, and no message holds a fading note again. After a jump a note goes on only if its key or its pedal is down there. Extracted to `lib/music_notes_laws/music_notes_laws.{ml,mli}`. [`tools/music-rules/sounder.ml`](../tools/music-rules/sounder.ml) asks it, for stage 1 of [the player of our own](../docs/rfc/RFC-music-plays-through-a-player-of-our-own.md). |
| [`music_stages`](music_stages/) | How long the volume and the tone of a note take to wait, rise, hold, sink and fade, in blocks of 64 frames, from the times that a font gives as powers of two. The stages only go forward, a rise and a fade take a block at least, and a note whose key was let go of is over after its fade, from whichever stage. A longer time never takes fewer blocks. The powers are whole numbers from two tables, which are proved to hold roots of two, and every number fits into the 31 bits of a browser. Extracted to `lib/music_stages_laws/music_stages_laws.{ml,mli}`. [`tools/music-rules/sounder.ml`](../tools/music-rules/sounder.ml) asks it, for stage 1 of [the player of our own](../docs/rfc/RFC-music-plays-through-a-player-of-our-own.md). |
| [`soundfont_reading`](soundfont_reading/) | Whether a SoundFont file is taken, and which of its recordings a key plays, with which settings. A file that ends before the end it names, that names something it does not have or whose recordings are compressed is refused. Every recording that a key gets lies inside the file, and so does the part that goes round. A part that the font names wrongly is put right as FluidSynth does it, and one that is named rightly stays. Finding all recordings of a preset first and picking from them for each key gives what the format describes, zone by zone and in the same order. Settings keep to the limits of the format, and every number fits into the 31 bits of a browser. Extracted to `lib/soundfont_reading_laws/soundfont_reading_laws.{ml,mli}`. [`tools/music-rules/sounder.ml`](../tools/music-rules/sounder.ml) asks it, for stage 1 of [the player of our own](../docs/rfc/RFC-music-plays-through-a-player-of-our-own.md). |
| [`lane_action`](lane_action/) | `lib/lane_addon/lane_addon_action_dispatch.ml` asks `next` for the state of each change to an action receipt and `admission_of` for the answer to a request; `lib/lane_addon/lane_addon_action.ml` re-exports its `state` and `package_status` types, and `lib/lane_action_wire` uses `worker_status` to report transfers and their results. An act that a schedule owes can hold a receipt of each worker it was given to: the runtime asks `due_act_of` where it goes next, and [the schedule host](../lib/server/server_schedule_consumers.ml) closes the occurrence as done only when the answer is `Over`. Over all its workers such an act starts at most once, and one that did not start is not lost with its worker. An expiry and a change of the schedule close only an act that did not start, so one due time starts one act at most, however often its schedule was changed. [Composition.v](lane_action/Composition.v) joins it to [`outside_text`](outside_text/): an action that a Keeper asks for after it read a named writer's words runs only after its approval. |
| [`lane_host_progress`](lane_host_progress/) | [The installation loop](../lib/lane_addon/lane_addon_host_cycle.ml) uses `advance` for events, `take` for dispatch and `refresh_dependents` before reading. A streaming walk owes publication of accepted results until the owner takes them or retires. Only the last read triggers automatic downstream refresh. A worker that can sample batches reads. The [host cycle tests](../test/test_lane_addon_host_cycle.ml) check committed rows and the Patchbay callback with a blocked peer, including a sampling reader joining during a read. Worker acceptance, durable writes and fiber scheduling are outside the proof. |
| [`reference_sweep`](reference_sweep/) | Which stored evidence of the Lane Add-ons goes. What a stored record leads to stays, also when only another stored file names it. What only deleted records led to goes once it is old enough. In which folders the host looks for records is its own choice and is not proved: it searches all of `lane-addons/` except the evidence itself and `native-state/`, the workers' own files. Extracted to `lib/reference_sweep_laws/reference_sweep_laws.{ml,mli}`; [`lib/lane_addon/lane_addon_retained_gc.ml`](../lib/lane_addon/lane_addon_retained_gc.ml) reads the records and the files at a server start, and deletes what the rule says. |
| [`request_progress`](request_progress/) | The record of one request to a model: a review of a Task, a Goal's proof, the reading of an image. A request goes out again only after somebody declined to start it. A judgment and the change it asks for are never replaced, and an end is final. A change counts as made only when its Task or Goal shows it, and as overtaken only when that shows a third state. What the call itself answered decides neither. A pass that cannot look adds nothing to a record that already says that the change may have been made. Extracted to `lib/request_progress_laws/request_progress_laws.{ml,mli}`. [`lane_addon_request_progress.ml`](../lib/lane_addon/lane_addon_request_progress.ml) asks `add` for every fact, also when it reads a record back, and `owes` for what is still open. [`lane_addon_request_commit.ml`](../lib/lane_addon/lane_addon_request_commit.ml) carries a judgment out for [Tasks](../lib/completion_authority_agent.ml) and [Goals](../lib/keeper/goal_verifier_host.ml) with `shown` and `ended`. That the host writes the intent before it makes the change is checked only by reading and by the [Task](../test/test_verifier_review_worker.ml) and [Goal](../test/test_goal_verifier_worker.ml) tests. [Composition.v](request_progress/Composition.v) follows a judgment to its Task and to its Goal, with everybody else who changes them. One judgment changes either at most once. Neither waits again for a judgment that a look closed, so a look gives up none that is still awaited. A verdict that was taken is seen as made until somebody changes the Task or the Goal after it. |
| [`msx_play`](msx_play/) | What the shared MSX machine does with keys and with the disk in its drive. The keys of a call all go down or none does, and none stays down. What a game wrote on a disk is there when that disk comes back. The disk is changed only after the game from before the change was written to the backup. The board hears of a game only when it was not in the machine. Extracted to `lib/msx_play_laws/msx_play_laws.{ml,mli}`; [`lib/msx_lane/msx_lane.ml`](../lib/msx_lane/msx_lane.ml) moves the machine, writes the files, and lets the keys up when a write fails. [Composition.v](msx_play/Composition.v) follows the calls to a shared machine, DOS or MSX, one after the other: a save that a caller made changes only by a call that names it, a look at the list frees no pad, and the board's last word names the game on the screen, unless a disk was changed after it. |
| [`patchbay_addon_chain`](patchbay_addon_chain/) | `lib/patchbay_addon/patchbay_addon_chain.ml` asks whether a request opens its action ledger, moves the ledger, picks what an open one owes, and records what a reading of the Lane comes to |
| [`trpg_rules`](trpg_rules/) | The numbers of a TRPG ruleset, what a round of choices comes to, and which rulesets are taken: [TRPG rulesets](#trpg-rulesets). Extracted to `lib/trpg_rules_laws/trpg_rules_laws.{ml,mli}`; [`lib/trpg_table/`](../lib/trpg_table/) asks it. |
| [`trpg_scenes`](trpg_scenes/) | What a TRPG campaign opens with, what its scenes offer, and its pictures. Every choice of a scene can be rolled and no choice is there twice. A ruleset is taken only if a scene can be told in it. Somebody sits down, everybody who does can play, and no more than the host can be asked for. A scene is drawn once. Extracted to `lib/trpg_scene_laws/trpg_scene_laws.{ml,mli}`; [`lib/trpg_table/`](../lib/trpg_table/) keeps the log and folds it. |
| [`reasoning_replay`](reasoning_replay/) | [Reasoning replay](#reasoning-replay) through `packages/agent_core/lib/llm_provider/reasoning_replay_decision.ml`: `reasoning_dialect.ml` and `reasoning_history_projection.ml` |
| [`trpg_campaigns`](trpg_campaigns/) | The campaigns of a TRPG table, one after another, and their points: [TRPG campaigns](#trpg-campaigns). Extracted to `lib/trpg_campaigns_laws/trpg_campaigns_laws.{ml,mli}`; [`lib/trpg_table/`](../lib/trpg_table/) asks it. |
| [`trpg_turns`](trpg_turns/) | Whose turn it is at a TRPG table. Every seat that is waited for is asked, by a number that is its own and never changes, and whatever comes back is a declaration. Nobody waits for a character that is down, and a campaign that goes on always waits for somebody. What a call writes is read back, a round is counted once, and a campaign ends only as it was decided. Of what was asked last, the turns say what is open. Extracted to `lib/trpg_turn_laws/trpg_turn_laws.{ml,mli}`; [`lib/trpg_table/`](../lib/trpg_table/) folds each line of the log with it. |
| [`trpg_answers`](trpg_answers/) | What a TRPG table does with an answer of the host. An answer is always kept: as it came, or as what stands for it, or as the end of the campaign, because every write leaves room for the end. A picture that does not fit is refused and ends nothing, because every write leaves room for that too, and so it is with the story of the next campaign. Nothing that comes back by itself waits behind a question to the operator, and a request leaves out only the rounds that do not fit. [Together with the turns](trpg_answers/Composition.v), whatever a campaign waits for is on the list for the host, its answer is taken, and the end that stands for an answer is one that the log reads. Extracted to `lib/trpg_answer_laws/trpg_answer_laws.{ml,mli}`; [`lib/trpg_table/`](../lib/trpg_table/) measures the lines and writes them. |
| [`trpg_screen`](trpg_screen/) | What an open page of a TRPG table is told. A frame is of the log that the page heard the name of last, and the newest one always comes. A page that follows a log is sent every line of it in order; when more come at once than one read brings, or when it connects again, it is sent the newest and reads the rest by itself. A log that cannot be read is said once, and taken back when it can. Extracted to `lib/trpg_screen_laws/trpg_screen_laws.{ml,mli}`; [`lib/trpg_table_worker/`](../lib/trpg_table_worker/) sends what it answers. |
| [`signal_pulses`](signal_pulses/) | When the signal bridge rings for a schedule. Every minute that it saw and the cron expression names rings, no other does, and each rings once while the clock does not go back. An interval rings once at each of its places, never early, and after a slow delivery at the first place still ahead. Extracted to `lib/signal_pulse_laws/signal_pulse_laws.{ml,mli}`; [`lib/signal_triggers/signal_cron_pulse.ml`](../lib/signal_triggers/signal_cron_pulse.ml) reads the clocks and delivers. |
| [`signal_knocks`](signal_knocks/) | When knocking at ports in the right order rings. A ring means that one peer itself knocked the whole sequence in its order within the window, and it uses those knocks up. A peer that starts anew and knocks the sequence rings once, with its last knock. Extracted to `lib/signal_knock_laws/signal_knock_laws.{ml,mli}`; [`lib/signal_triggers/signal_knock.ml`](../lib/signal_triggers/signal_knock.ml) names the ports and the peers. |
| [`signal_tone`](signal_tone/) | Which tone a moment of sound holds, and which tones are told. A key is told exactly when one row tone and one column tone stand out from the others and make up enough of a sound that is not quiet. Two tones that are told are at least a rest apart, and a tone after a rest is told. Extracted to `lib/signal_tone_laws/signal_tone_laws.{ml,mli}`; [`lib/signal_triggers/signal_tone.ml`](../lib/signal_triggers/signal_tone.ml) measures the powers. |
| [`signal_topics`](signal_topics/) | Which MQTT messages ring: exactly those whose topic one of the operator's filters asks for. Level by level each word is the one asked for or any was, and only after `#` may the topic go on. A filter that starts with a wildcard never asks for the broker's own topics. Extracted to `lib/signal_topic_laws/signal_topic_laws.{ml,mli}`; [`lib/signal_triggers/signal_mqtt_topic.ml`](../lib/signal_triggers/signal_mqtt_topic.ml) splits the topics and filters. |
| [`signal_follow`](signal_follow/) | Where the signal bridge follows an answer that sends it to another address. The operator's token goes to the origin that the operator wrote and to no other. From https the bridge never goes on over http, a server on the internet cannot send it into the operator's network, no server elsewhere can send it to a program of this computer, and every chain ends. A server counts as being at the address that the bridge reached it at, whatever else its name stands for. A caller comes in at a door of the bridge exactly when it asks with the door's method, not for a web page, and says the door's token, if it has one, and nothing else in its place. Extracted to `lib/signal_follow_laws/signal_follow_laws.{ml,mli}`; [`lib/signal_bridge/signal_bridge_web.ml`](../lib/signal_bridge/signal_bridge_web.ml) looks the addresses up and sends the requests, and [`lib/signal_bridge/signal_bridge_doors.ml`](../lib/signal_bridge/signal_bridge_doors.ml) reads what a caller says. |
| [`signal_watch`](signal_watch/) | What the signal bridge tells of the files, programs, devices, commits and pages that it looks at again and again. Of each thing exactly the difference between what masc knows and what a good look saw is told. A look that failed counts as not made. What masc did not take is told again after the next look, so once masc takes all of that it knows what was seen, whatever it missed before. This counts from the first look, which is not told. A signal that masc did not answer is sent again before anything else is told, and it still says what there is to tell. A battery is low from the charge that the operator set on until it is well again, and it is told as any other thing. Extracted to `lib/signal_watch_laws/signal_watch_laws.{ml,mli}`; [`lib/signal_bridge/signal_bridge_watchers.ml`](../lib/signal_bridge/signal_bridge_watchers.ml) looks. |
| [`signal_flow`](signal_flow/) | How much the signal bridge lets through, and how long it waits before it connects again. Between two moments no more signals pass than one burst and what the time pays for, and a source that was quiet long enough is heard. The waits double up to the longest one and start over after a connection that worked. Extracted to `lib/signal_flow_laws/signal_flow_laws.{ml,mli}`; [`lib/signal_bridge/signal_bridge_delivery.ml`](../lib/signal_bridge/signal_bridge_delivery.ml) and [`lib/signal_bridge/signal_bridge_streams.ml`](../lib/signal_bridge/signal_bridge_streams.ml) read the clock and wait. |
| [`studio_arrangements`](studio_arrangements/) | What the Music Studio worker decides. Only a Keeper that a song is shared with opens it, and a list that cannot be read lets nobody in. A musician asks a Keeper for a phrase over some bars: only a phrase that lies in those bars and that the musician chose is sent to the song, and it is the phrase that was handed in. What may be in the song cannot be let go, also when the answer of a save was lost or two workers save at once, and asking again finds out. A call that may have changed something is never said to have changed nothing. A reply shows a row of every list that has one left, and a request is taken only when all of its source can be shown. Extracted to `lib/studio_arrangement_laws/studio_arrangement_laws.{ml,mli}` for the OCaml worker of [`addons/music-studio`](../addons/music-studio/README.md). |
| [`design_lines`](design_lines/) | What the design studio does with the lines of a foundation, one decision a line. An order of the names is given exactly when every line has one place after all that it needs; otherwise the answer names the line that stands twice, the name that is lacking, or the circle. A change touches only the line that it names, and a known name keeps its place. When one design takes some headings of another, every line under them comes. A line that they need comes along only when the taker has none with that name; otherwise the name means what it means to the taker. No name of the taker is lost, nothing else comes, and only a circle through both can be wrong afterwards. The answer also names what keeps its value: every name of the taker whose own line was not taken, nor any line that it is made of. When headings come from two designs, a name that both answers have keeps its value through both. What came out otherwise in a drawing is told once each: as edited, as hanging on what was edited, or as something that nobody asked for. A name whose value came out otherwise has to be among the changes too, since the chain back to the edit runs over them. Extracted to `lib/design_lines_laws/design_lines_laws.{ml,mli}` for the worker of the design studio. |
| [`object_fields`](object_fields/) | Which names a JSON object may carry. An object is accepted exactly when it carries every name the decoder requires, no name it did not state, and no name twice; then each required name has one value, in any order of members. A refusal lists every wrong name of all three kinds and is never empty. Extracted to `lib/json_field/object_fields_laws.{ml,mli}`; [`json_decode_fields.ml`](../lib/json_field/json_decode_fields.ml) asks it for the strict objects that the server, the Keepers and the terminal read. |
| [`record_reading`](record_reading/) | Which record an add-on reads next. Reading ends when every granted source was read to its end with every file its commits name. Each file is asked for once. A new session starts where the latest one that asked its questions stopped, unless the host refused that place. Extracted to `lib/record_reading_laws/record_reading_laws.{ml,mli}`; [`lib/addon_records/addon_records_read.ml`](../lib/addon_records/addon_records_read.ml) opens the earlier sessions one by one and writes the request. |
| [`kept_requests`](kept_requests/) | What an add-on worker does with a request that it keeps until a model judged it. One request id has one judgment, whatever stops in between. An answer is never taken back, and nothing is told that the operator did not ask or the host did not bring. After a write that ended in doubt the worker tells nothing until it is started again. Reading page after page shows once every waiting request that a page can carry. One that no page can carry any more is told so when the worker starts. Extracted to `lib/kept_request_laws/kept_request_laws.{ml,mli}`; [`lib/candle_appraiser_worker/candle_appraiser_worker_state.ml`](../lib/candle_appraiser_worker/candle_appraiser_worker_state.ml) keeps the records and answers the calls. |
| [`keeper_fork_effects`](keeper_fork_effects/) | The [branch tools proposal](../docs/rfc/RFC-a-keeper-branch-uses-tools-and-joins-back.md#27-층) describes future consumers. The [single-reply comparison](keeper_fork_effects/Composition.v) uses the existing send transition. The new journal has no OCaml caller yet. |
| [`scoped_review`](scoped_review/) | Who may answer the question that a Patchbay `[[outside_text]]` rule puts before a call. The Gate modes and the standing rules never do. The judge model may answer only a question that was put to it, and its answer stops counting when the question would go to a person by now. An approval is compared with the call, spent, and compared again; the call runs only when both looks were good and this attempt spent it, so one approval runs one call however the woken turns interleave. Approvals of reviewed calls can share a turn: each call finds its own among them, in any order, and no approval runs two. Extracted to `lib/keeper/scoped_review_laws.{ml,mli}`; `keeper_gate_types.ml`, `keeper_gate_mode.ml`, `keeper_gate.ml`, `keeper_gate_auto_judge_queue.ml`, `keeper_approval_queue_grant.ml`, `keeper_hitl_resolution_batch.ml` and `keeper_outside_text.ml` call it. The proofs assume that the store writes for one caller at a time and that a look reads the current facts. Whether the judge model answers well is not proved. [Composition.v](scoped_review/Composition.v) joins it to `outside_text`. |
| [`tool_cable`](tool_cable/) | What a cable between a Keeper's `out.tool_input` and `in.tool_run` jacks may join, and what becomes of a tool call that one takes. A save passes exactly the cables that carry a Keeper's calls to its own run, name a judge that an enabled patch declares, and are the only one of their Keeper. The Gate answers every call that no cable takes. A call that one takes runs on a permission of its own, or after the cable's judge said to run it, a second reading found the same open cable, and nobody was asked about the call meanwhile. A judge that gives no verdict stops the call. A person is asked when the judge leaves the call to one or when the patches cannot be read. While that question is open, the call runs once however often the same request makes it again, and only on the answer: a judgment of it that is still under way does not run it. Extracted to `lib/tool_cable_laws/tool_cable_laws.{ml,mli}`. `lib/patchbay/patchbay_tool_cables.ml` asks `check` about the cables of a save and of a reading, and `lib/keeper/keeper_gate_cable.ml` asks `decide` what becomes of a tool call that reached the Gate. Whether the judge judges well is not proved. [Composition.v](tool_cable/Composition.v) follows a matching `outside_text` rule through `scoped_review` to the cable. A permission at the cable leaves the rule’s demand for a person’s answer intact. |
| [`slack_audience`](slack_audience/) | What the host may tell a judge about who can read a Slack conversation, from the fields that Slack gives. Whatever Slack leaves out, nobody who reads the conversation is told as someone who does not. An answer that leaves nothing out is told as it is. "With the owner" is said only of the account that the Keeper's owner registered, and "not with the owner" only of another account. While the host knows no account of the owner, the judge is told neither. Extracted to `lib/slack_audience_laws/slack_audience_laws.{ml,mli}`; [`lib/keeper/keeper_call_destination.ml`](../lib/keeper/keeper_call_destination.ml) asks Slack and writes the answer into the judge's question. |
| [`judge_evidence`](judge_evidence/) | What a judge is shown of the calls that ended before the one it judges. The newest are shown for as long as there is room, never an older one in the place of a newer one, and what is left out is counted. The text of a call that has lost its room is dropped while the turn goes on, and every question still shows what it would show if all the texts had been kept. Extracted to `lib/judge_evidence_laws/judge_evidence_laws.{ml,mli}`; [`keeper_gate_causal_context.ml`](../lib/keeper/keeper_gate_causal_context.ml) chooses with `newest_that_fit` and drops with `held`. How well the judge reads what it is shown is not proved. |
| [`slack_turn_admission`](slack_turn_admission/) | [Keeper_chat_writer](../lib/keeper/keeper_chat_writer.mli) reads the writer when a chat turn opens. The laws determine whether the turn runs for that kind of Keeper, whom it acts for and who spoke. Only an allowed writer can speak as the owner's account. A bare account that opened a turn could not have been refused. Extracted to `lib/keeper/slack_turn_admission_laws.{ml,mli}`. [Composition.v](slack_turn_admission/Composition.v) follows a guest's message to the approval of a request and to an add-on action. |
| [`design_records`](design_records/) | What the design studio writes down. A call that already made a draft gets the number of that draft, whatever was drawn since, as long as that draft is in the list. Any other call gets the next number, and a number that was used once never belongs to a second draft, also when the studio stopped between the number and the draft or the design goes on in another file. A promise is kept exactly when every reading lies within its bounds, compared as fractions with nothing rounded. Otherwise every place outside is named. That nothing was measured is an answer of its own, and so is that the numbers cannot be compared: there is no bound, the whole of a share is 0, or a number is below 0 or not below 2^31. Whatever numbers come in, the caller has nothing to check first. A release goes up by the first number exactly when a name or a part is gone or a promise is different, so while that number stays every later release can take the place of an earlier one. No version is given twice. Both hold when the studio stopped between the version and the release, and when it goes on in another file, as long as the last version stays written down outside of that file. A draft that a person chose after it had gone out is a patch. Extracted to `lib/design_records_laws/design_records_laws.{ml,mli}` for the worker of the design studio. |
| [`candle_payout`](candle_payout/) | What becomes of a Candle payout, also when a model judgment was lost. The same question is asked again under another request id, once for each thing that happens, and never beside an attempt that may still answer. It is not asked again when every model slot refused the input itself. An attempt belongs to the appraiser that was asked, which is an installation and the package it runs. While the questions of a payout stay the same, one event and an answer for each of them end it, whatever happened before, so an appraiser that takes over needs no second event. A row that owes or ends a payout is written only when these rules admit it, so in the ledger of a Goal every payout that was ever owed is answered by one row that names it, or it is the one still open. What a payment credits, what a delay withholds and what nobody gets add up to its total, and the check of a receipt refuses no payment that these rules work out. Extracted to `lib/candle/candle_payout_laws.{ml,mli}`; [`candle_appraisal_intent.ml`](../lib/candle_runtime/candle_appraisal_intent.ml) names an attempt, [`server_candle_appraiser.ml`](../lib/server/server_candle_appraiser.ml) asks through `judge` and tells a refused question from a lost one with `without_an_answer`, [`candle_payout_worker.ml`](../lib/candle_runtime/candle_payout_worker.ml) keeps when the next call is made, [`candle_payout.ml`](../lib/candle/candle_payout.ml) reads how a payout stands and admits each new row, while a stored one is not asked again whether it could be owed, [`candle_math.ml`](../lib/candle/candle_math.ml) works a payment out, and [`candle_payment.ml`](../lib/candle/candle_payment.ml) checks its receipt. [Composition.v](candle_payout/Composition.v) follows a confirmed Goal to its payout, also when an earlier one of that Goal was given up, and a question through the lane that judges it. |

### Keeper fork

An authenticated radio delivery starts in `Awaiting_snapshot`. It can
obtain its question once. Until that succeeds it cannot start a model
request or issue a decision. `issue_allowed` requires fresh authorization
and the same dispatch reservation after waiting for the station writer.

`schedule` excludes keys held by unresolved remote writes, then `pick`
chooses the oldest waiting ticket whose key is free. Every free key can
start in one pass. A held key is not occupied. Even after join, its next
ticket needs evidence that the destination closed the prior action. A cancelling writer still holds its key. `transition`
checks the revision observed by the writer before applying `step`. Only a
scoped and currently authorized decision can enter dispatch. A lost
writer after dispatch yields an uncertain result. It cannot send again.
For any sequence of events, the machine emits at most one join and begins
at most one effect per occurrence. The result cannot change once ready.
Delivery can fail any number of times. A subsequent confirmed acceptance
or exact duplicate closes the join. This liveness statement assumes that
confirmation eventually arrives.

`held` keeps the hold after an unknown send for a radio invitation only
(`station_hold_unchanged`). A reply in a Slack thread or a Discord channel
cannot prove that its room closed. Once it joins, its room is free again
(`unknown_reply_frees_room`), so a late answer may arrive after the next one.

`native_route` starts a channel fork only for a new message that arrives
while the Keeper is busy and no earlier turn of the same room waits
(`native_start_iff`). An idle Keeper answers itself (`idle_keeper_answers`).
A fork that sent nothing is `handed_back`: its message goes to the Keeper's
own turn under the same operation, and a repeated hand-back or a redelivery
finds that turn (`returned_message_gets_one_turn`). A send that may have
reached the room never goes back (`possible_send_stays`), and a handed back
fork writes no transcript line (`handed_back_has_no_line`). Two rules keep a
room's answers in order and are written by hand in OCaml, not extracted: [the
fork store](../lib/keeper_fork/keeper_fork_store.ml) lets a settled channel
reply hold its room for the next fork until it joins, and [the fork
service](../lib/keeper/keeper_fork_service.ml) hands a message back when an
earlier fork of its room handed its message back and that message still waits
in the Keeper's queue. A later message that the idle Keeper took itself does
not send it back.

After an asynchronous reservation check, `model_admission` requires the
same active owner and station. A revoked reservation stays untouched.
A different owner or station requires fresh validation. The adapter must
compare lifecycle epochs as well as the current trace.

`before_request` retains the first refusal across the entire walk. After
waiting for a client or provider, a fresh observation must still allow the
request. `all_checks_required` and `request_after_wait` show that a later
candidate cannot clear an earlier refusal. The proofs assume the adapter
calls the check at the admission point with faithful observations. They
do not revoke bytes that have already been released.

`duty_first` brings a carry or schedule forward when a fork would take
the whole input without authority to start a turn. It retains the ready
inputs in their respective groups. Acknowledgement remains a separate
operation on the actual selection.

`question_release_iff` requires a fresh open invitation with the same
station, recipient, event, question and revision at the release check.
`withdrawal_blocks_retries` keeps a refusal for the rest of that walk.
The worker owns the revision comparison and the host reads it again after
waiting. A withdrawal after this last observation can still race the send.

If the reservation cannot be read before a model attempt, `lost_read`
blocks admission. A committed recovery from `Running` to `Waiting` can
reopen that ticket after a failed journal read once per maintenance
generation. This bounds reopenings due to journal failure alone.
A second failed read parks it until maintenance. A cancellation or an
unconfirmed effect cannot enter that recovery path. The adapter must
distinguish a committed recovery from a lost revision race and retain
the gate across ordinary wakes and station changes.

[Handoff](keeper_fork/Composition.v) connects the parent queue's strict
publication decision and retained receipt to the producer's revision check.
After the queue consumes the pocket, a delayed response can still carry
the original confirmation. If that response was lost, the producer needs
a new confirmation against retained evidence. The acknowledgement
transaction rechecks the ticket, input and receipt. It compares the
revision read inside that transaction, so a change after dispatch can
coexist with an unchanged result. Recognizing an existing join is a
read and makes no new transition.

The history follows one identity with a single outstanding delivery.
It assumes faithful comparisons and durable observations, including
preservation of a consumed identity. It bounds admissions and consumptions
to one each per modeled history. It does not prove eventual delivery,
execution of a parent turn or that a recording reached its audience.

[RoomTurn](keeper_fork/Composition.v) follows a waiting chat turn from its
room to the Owner's turn slot. A room is one Slack thread or one Discord
channel. A channel fork answers one message of a room beside the Keeper's own
turns. A fork of the Keeper's present lifetime holds its room until it joins.
A fork of an earlier lifetime holds it only while it runs or sends
([Keeper_fork_order](../lib/keeper/keeper_fork_order.ml)). A send whose end is
unknown holds the room until it joins, and no longer. The store passes over
the turns of a held room. Each reading of the queue takes one snapshot of the
fork journal.

- `starts_in_a_quiet_room`: a chat turn never starts in a room where an
  earlier fork can still write, nor before a fork of the present lifetime has
  joined.
- `skipped_observation`: when [the Owner](../lib/keeper/keeper_owner.ml) looks
  at its retry waits and does not read the queue again, the last reading has
  no chat turn that can start. Each turn that only its room holds back waits
  for a fork in that reading.
- `unreadable_journal`: while the fork journal does not read, only a turn
  without a room can start. If a turn waits only for its room, the Owner
  reads again.
- `next_takes_the_slot`: when no turn runs, the Owner is open for chat and a
  chat turn can start, a
  [chat child](#slot-selection-and-the-subsequent-claim) gets the slot now or
  after one autonomous turn. `claim_reads_again` shows that this child takes
  the first turn that can start in its own later reading.
- `lost_answer`: the Owner asked the store to replace a retry wait and lost
  the answer, so the store has the old wait or the new one. The Owner keeps
  the same wait as the store, or it reads the queue again, or the turn waits
  for a fork in the last reading.

`RoomTurn` calls the extracted decisions from definitions that are written by
hand: `free`, `scan`, `next`, `open` and `observes`. No check compares these
with the store and the Owner. Their match was checked only by reading the
code.

These theorems assume that a channel fork is admitted in the same mailbox as
a claim, and that [the fork runner](../lib/keeper_fork/keeper_fork_runner.ml)
wakes the Owner when a fork leaves its room. When the Keeper's lifetime
changes, the Owner reads the queue again without that wake. The theorems do
not show that a fork ends. While the Keeper's lifecycle is changing, a
waiting fork of the present lifetime does not start, and it keeps its room. [The channel
sender](../lib/server/server_keeper_fork_channel.ml) posts at most once. When
it cannot tell whether the post arrived, the fork ends uncertain and its room
goes on after the join (`unknown_send_wakes_room`).

[Grant](keeper_fork/Composition.v) follows a resolved approval that still
waits in the queue. A [heartbeat](../lib/keeper/keeper_heartbeat_loop.ml) turn
that took no approval's row looks only at the first ready one. It carries that
approval when the approval does not go to a turn of its own, and none of the
turn's rows came from a Slack or Discord conversation or reports a finished
fork. A Slack or Discord approval goes to a turn of its own,
and so does a reviewed call that was asked on another route than this turn's.
In a person's Keeper an approval's row opens no turn, so only the Slack and
Discord ones are held back there. An approval that a chat request stopped for
is [never ready for a turn](#the-line-a-decision-reaches). When the turn
completes, stops at a checkpoint or fails after the provider answered, it
records the approvals that it carried. It leaves out a call of the host whose
result is not written yet. The approval of a call that the Keeper makes itself
ends with the work of the turn: a turn that stopped at a checkpoint leaves an
unused one too ([`approved_effect`](approved_effect/)). Any other end
records none (`recorded_iff`).
`borrowed_iff` says exactly when such a turn records that first approval.
`conversation_approval_needs_its_row` shows that a heartbeat turn records an
approval that goes to a turn of its own only when it took that approval's own
row. `a_turn_can_use_what_it_carries` joins this with
[the rows that open a turn together](#which-rows-open-a-turn-together): the
Gate refuses no approved call that a turn carries for its route. The Gate
compares the Keeper too, which the theorem leaves out: an approval whose row an
operator moved to another Keeper lets nothing through there. `carried`,
`recorded` and `elsewhere` are written by hand too, and were checked against
the code only by reading.

The timeline proof models a growing history. A new pocket preserves the
existing prefix, carries the original context and can arrive ahead of a
slower independent sibling. An existing identity keeps the first pocket.
Only an unchanged basis projects as current. The adapter must establish
id equality, a complete ordered queue, atomic writes,
a fresh revision on each accepted transition, writer exit, authorization,
and the destination's actual acknowledgement. The laws cannot establish
the truth of a model response or that an external service ran.

### Keeper fork effects

`proofs/keeper_fork_effects` rests on facts the extracted functions cannot
check. The callers in layers L2 to L5 of the
[branch tools RFC](../docs/rfc/RFC-a-keeper-branch-uses-tools-and-joins-back.md#27-층)
keep them:

- Events reach the model one at a time, and each takes effect whole. A
  row's phase change and its arbiter step are one transaction (RFC §2.5,
  L3), and no two arbiter steps interleave. The theorems hold for the
  states this serial run reaches, not for half-written ones.
- `scope_conflicts` is symmetric, and a scope conflicts with itself. If a
  scope did not, two branches could hold it at once and `claims_compatible`
  would still hold.
- The equality deciders for row ids, lifetimes and turn ids decide real
  equality. Fork row ids, lifetimes and turn ids are not reused.
- A channel message forks at most one row. `message_settled_once` counts
  rows, so "once per message" rests on this.
- `claim_of` gives a reply post its conversation key as `Scoped`.
  `isolation_per_resource` says nothing about an `Ordered` effect, which
  conflicts with no claim.
- The room scheduler starts a turn only after the earlier messages of its
  room. `no_wait_cycle` covers room-order waits and claim waits only, so a
  branch's tool never waits for its own Keeper's main turn or branches,
  through a lock or a queue.
- The main turn asks one claim for each batch of tool calls: `Whole` if
  any call needs `Whole`, and never `Ordered` for a call that needs a
  `Scoped` key. It acts only after `Granted` or `Main_granted`, and sends
  `Main_done` at every turn end.
- `Recover` reaches a row only after the process that ran it is gone:
  the server sends it at start. `Recover` ends the row, which releases its
  claim, so sending it while a tool call still runs breaks isolation.

The suite proves safety, not progress. A claim of an old lifetime stays
until its branch is done, so a current main turn can wait for it. Taking
each row to `J` is the runner's job.

### Verification reports

The reader uses `Publication.prepare` and `Publication.finish` from
`verification_report`. It aligns the ordered registry and report
before hashing. `complete_iff` gives both directions of acceptance,
including exact count order, natural bounds and equality of the three
observations of the published bytes. If the intermediate read sees the
original bytes, `agrees_with_review` recovers the two-read specification.
The OCaml reader supplies string equality, a nonnegative count decoder,
JSON and clock checks, and the result of hashing and rechecking files.
The TUI also uses `valid` through the shared registry when checking each
returned pair of counts. A remote reader cannot compare local source bytes.
The proof describes those observations. Authenticity of an unsigned
report and atomic snapshots of multiple files remain outside its scope.
The server uses `Refresh.decide` to accept batches only from confirmed
native watches. `coverage_iff` characterizes the active generation over
an arbitrary trace. A check after registration must confirm the same
bindings, followed only by batches without drift. Loss, a failed read
or a changed binding requires new coverage. Recovery invalidates the Rocq
observation. `no_invalidation_iff` shows that only a batch without
content changes or binding drift can keep listening silently. The proof
assumes correct kernel hints and source scans. It does not establish delivery
by the kernel or a connected client.

`Reply.accepts` compares a returned ticket with the outstanding TUI
request. The ticket pairs the workspace epoch with the request generation.
`fresh_iff` characterizes the histories that can leave a fresh answer.
A matching successful response must follow a request without intervening
invalidation, replacement or settlement. Further replies alone cannot
renew an invalidated result. A fresh observation can report stale proof
inputs. The client supplies ticket equality and the pending read from
`Observed` and must avoid reusing tickets while a reply can still arrive.
Workspace changes are separate session incidents.
The server gives each source watcher an exclusive publication slot.
`Observation.live_iff` combines
`RuntimeConcurrencyLaws.publish_while_current` with `Refresh.decide`. An old watcher cannot publish coverage or stop its
replacement. `Observation.verified_iff` links the server's publication
check to a current, uninhibited reply in the TUI.
`Observation.rebound_rejects_old_answer` rules out a pending answer after
delivery of a recovery notice. This assumes the notification reaches
the client and the response represents the server's comparison.

See [the operator guide](../docs/guides/ROCQ-VERIFICATION.md).

### Slot selection and the subsequent claim

[Handoff](keeper_scheduling/Composition.v) checks two snapshots. The
published queue and an idle slot let the Owner select a chat child
or an autonomous turn. The selection gives a child permission to ask
for a row. The store chooses the current first eligible row in a later
transaction. `from_selection` connects the two decisions without assuming
the same queue head. `rechecked` includes a changed head, a paused
Owner and a running row. `answered_turn` gives the alternating case for
an original whose answer made it eligible behind waiting peers.
The store also passes over a row whose room a [channel fork](#keeper-fork)
holds. These theorems then speak of the rows that are left.

The mailbox checks the child's token with the extracted `Permit.access`.
It records the row before replying and holds the identity until settlement.
The permission ends on the first success, stop, interrupt or executor
return. A release hook still has a stop handle but cannot claim. A retired
callback cannot use a successor's slot. A manual claim requires an idle
Owner. These facts assume a fresh token, accurate inventory at observation
time, serialized mailbox updates, durable results and the existing batch
freeze contract. The scheduler cannot guarantee that a pending child will
run, return or recover from an ambiguous store failure.

### The line a decision reaches

The approval store keeps a person's decision and a queue row wakes the Keeper
for it. The same decision could then reach two lines: the chat request that
stopped for it reads the store, and an autonomous turn takes the row.
`Decision_line.whose` says who gets it. The intake of the turn reads the stored
run of the request that asked. The row waits while that request can still take
the decision. A request that is over before it received the decision leaves it
to the next turn. When a person called the request off, the row goes and nobody
takes the decision. A turn also takes what no request stopped for, such as the
approval of a question that was posted to a channel.

`a_decision_has_one_taker` allows rows sent again, reads at any time and every
end of the request. `no_decision_is_lost` says that a decision nobody received
reaches a turn, unless the request was called off. Three examples break the
rule. An intake that retires the row too early loses the decision of a request
that ends. An intake that takes every row gives one decision to both lines. So
does a request that stops naming the approval before it settles the
continuation slot. [Decision](keeper_scheduling/Composition.v) joins this with
`Approvals.answer`: the intake holds the decision that releases a waiting
request for that request, and gives it to a turn once the request is over.

The host reads both facts of the run in one transaction and the slot after
them. It settles the slot before the request stops naming the approval. The
proof assumes that these reads and writes succeed, and that a call which leaves
its approval open does so each time.

### Which rows open a turn together

The Gate lets a reviewed call through only on the route where it was asked. A
decision that shared a turn with other news was heard on another route: the
approved call was refused there, asked again, and the first approval closed
unused. `Turn_rows` says which rows of the queue open one autonomous turn and
where that turn runs. [The intake](../lib/keeper/keeper_heartbeat_stimulus_intake.ml)
asks `scope_of` and `merge`, and
[the turn](../lib/keeper/keeper_unified_turn.ml) asks `conversation`. News of a
Slack or Discord conversation gets a turn of that conversation. News of any
other kind of channel shares a turn with work that has none. The decision of an
approval gets a turn of the conversation where its call was asked, of any kind.
One that was asked in the lane of the Keeper itself joins other work, which
runs there too.

`a_decision_is_good_in_its_turn` takes any rows that `merge` lets together: the
turn runs on the route of every decision among them. It assumes that both
comparisons of [a channel](../lib/keeper_runtime/keeper_continuation_channel.ml)
are symmetric and transitive, that a channel has the same route as itself, that
one route is one conversation, and that the Keeper's lane has one route. These
were checked against the code only by reading. The rows of a turn are also
bounded in number and by kind, which takes rows away and adds none.

### Keeper turn admission

[Composite recommendations](keeper_state_machine/KeeperStateMachineLaws.v)
use `Advice.recommend`. A diagnosed effect takes priority over a restart.
Recovery requires a confirmed crash with no active turn, pause, stop request
or blocker. Only a running Keeper with overdue pending work gets the idle
probe. The observer checks the lifecycle, reads one pending queue and uses
the configured age threshold. These observations and the operator's final
authorization to act are outside the proof.

[The phase gate](keeper_state_machine/Composition.v) uses the stop cell
and phase of the same registry entry. `Keeper_unified_turn_phase_gate`
calls `Keeper_unified_turn_phase_plan.observe` with one lookup. The
extracted `plan_turn` chooses the manifest decision and the branch.
A missing entry fails, a stop cancels and a non-running phase skips.
The Turn FSM ends the skip in `Done`. The execution receipt records a
skip, with no claim of a provider reply.

`Gate.observed_route` checks each audit edge both without a stop context
and with one consistent stop history. Only a live Running observation
with no stop continues to routing. `Gate.same_fiber` and
`Gate.stopped_trace_cannot_route` connect that decision to lifecycle
events. Applying `Fiber_started` to the same entry preserves an operator pause.
A new registration can start with different conditions. Recovery or closure is a possible
path. It requires a scheduler and a supervisor to actually take it.

The proof is about the snapshot at the gate. It assumes faithful phase
conversion and recorded action results. A subsequent stop, registration
change or failed write needs its own handling. The manifest and audit
are separate writes.

### Provider rounds and terminal receipts

[Provider traces](turn_phase/Composition.v) continue from the admitted
branch of the Keeper turn gate. The proof checks both transition
classifiers for the audit and the phase resolver for the live registry.
It allows arbitrary sequences of completed tool waits and Agent Core
rounds. The observation projection includes routing and requires a
selected policy before routing, execution and finalization.

The two input paths finish differently. `Keeper_unified_turn_success`
can finish a successful runtime call with `InputRequired` as its stop
reason. Its Turn FSM reaches `Done`. A typed input error reaching
`Keeper_unified_turn_execution` instead ends in
`Cancelled_input_required`. Both are deferred in `Keeper_unified_turn`.
The FSM receipt records the call. Accepting a reply requires its own
checkpoint evidence.

[Pairing](turn_phase/Composition.v) first matches completions to
outstanding calls within the scoped bus. Journal events match on
the same tool, run and invocation node. Non-journal events match on
the same tool and the live invocation object shared by the producer.
An unrelated completion stays visible as an integrity error and cannot
release a wait. The final drain closes delivery under the publisher
lock. The proof assumes faithful keys and counts per invocation,
and relates their sum to the state used for the terminal audit.

[Drain](turn_phase/Composition.v) connects an arbitrary list of tool
events to the same admitted turn. A call crossing from zero and a
completion returning to zero generate the two audit edges. Splitting
the list at any poll preserves the count and the concatenated audit.
The last poll joins the background drain and consumes the tail before
emitting a stop. A pending call can be interrupted. The successful
audit suffix requires paired calls and returns. If the bus loses a
return and the counter stays positive, `Event_bus_correlated` records
an incomplete observation with a pending count and the FSM audit
retains its last observed prefix. The provider result and receipt
stand. If the subscription loses a whole pair, the queue reports a
gap even when the pending count is zero. Unmatched completions are
also marked incomplete. A gap alone does not establish a pending
tool, and it does not erase a confirmed provider completion.
The extracted counter assumes a nonnegative count that fits an OCaml integer for
the whole turn.

[TurnDrain](runtime_concurrency/Composition.v) relates
`Eio_context.get_fork_switch_opt` to `Keeper_unified_turn_event_bus`.
The extracted `fork_switch` sees only the current turn binding or an
atomic root and its owner. A finished turn masks the root. A foreign
root cannot host the reader. A skipped read leaves its retained items
for a foreground read or the closing drain. For the same retained
tool events, the partition preserves invocation counts, audit edges
and unmatched completions. Dropped events keep the manifest incomplete
even at zero pending calls. The model assumes local turn bindings,
serialized dequeues, a completed join and a final subscription close.
It does not bound scheduler delay or guarantee equal overflow across
different read schedules.

[Settlement](turn_phase/Composition.v) joins an interrupted audit to
a separate manifest history. `Keeper_turn_finish` uses the extracted
`Finish.advance` in the run's atomic state. Before the driver, during
an attempt, and after a confirmed receipt, the first close authorizes
one `Turn_finished` append. A later close gets no permission. The
receipt callback preserves the settled runtime and path. A candidate
alone is no evidence of an answer and an unobserved append is unknown.
The theorem assumes the close notice is delivered and applies per run.
A best-effort append, process death or a lost callback can still leave
durable evidence incomplete.

The gate and failed runtime construction emit their terminal audit
edges before receipt I/O. An interruption after a pre-dispatch write
can carry the file that was actually written. Both paths use the same
close permission. The callback under the writer lock records the UTC
partition chosen at write time. It does no I/O.

`Lane.observe` takes a zero-based index on a materialized or failed
candidate. The adapter assumes consecutive indices for a walk and
a representable successor. `Lane.facts` counts zero before the first
candidate. A terminal error by itself supplies no index. This count is
separate from provider attempts and from a successful fallback.

An operator interrupt, a request for input and a supervisor stop have
distinct actions during streaming and tool waits. The Keeper resolves
a typed operator interrupt before consulting a generic stop flag.
With an explicit prior stop in the FSM context, `HonorStopSignal`
still takes precedence. Old rows keep their recorded actions.
The proofs concern events actually consumed, with one current
observation token, successful cleanup and successful emissions.
They do not establish delivery of dropped messages or reconstruct a
missing tool event. The start of the observation trace maps to idle.

### Provider results and runtime standing

`runtime_standing/Composition.v` follows `turn_phase` through the
successful provider return, checkpoint, input stop and input error.
`Return.provider_result` distinguishes a completed call from evidence
that the provider answered. The latter comes from the typed stop reason.
Both input paths leave candidate evidence alone. The two other paths
carry the returned provider-turn witness. A checkpoint can therefore
refresh the candidate without ending the user's task.

`Runtime_candidate_backpressure` checks each publication against the
latest known finite start of an answering attempt inside its atomic
update. It preserves the original failure stamp through retries.
`Return.publication_order` proves both orders of the failure and
answer agree for a strictly older failure. `late_failure_preserves_views`
extends that result across arbitrary later observations to the next walk,
runtime view and account summary. A failure at the same timestamp stays.
The host clock must preserve the ordering used by the caller. Clock
rollback, scope changes and provider reporting accuracy are outside
these properties.

The Keeper records the selected attempt's return before request evidence
or manifest I/O. A winning stall carries its own time. A single path
without a deferred suffix forwards its absolute deadline through turn
finalization and the heartbeat. A 403 confirmed by a usage read takes
the reset from that same reading. `Publication.release` combines the
original end with any current path rest. `Finalize.release_inside_wait`
and `release_at_deadline` check the account display, candidate and
dispatch when the two ends agree. `between_deadlines` separates a
short provider hold from the Keeper's one-second minimum for a 429. A later path rest can still
extend a wait. A deferred suffix and a fresh multi-path walk continue
to decide from their own candidates.

For a shorter hint, `Finalize.retry_pending_iff` and
`answer_releases_floor` check the clearing boundary of the captured
candidate. A mere expiry cannot wake the heartbeat early. A successful
later start can, once the path is serving. The dispatch snapshot must
stay unchanged throughout.

Exact-output slots use `Exact.place` and `Exact.stated` on one scope
reading and one candidate reading per slot. A provider hold always wins
over a local rest. `Finalize.exact_after_advance` relates both the next
slot decision and the runtime view to a late 429 from a previous visit.
`Runtime_exact_lane_backpressure.execute_flow_once` publishes an answer
before validation and a refusal before the advance callback. This preserves
the first visit when the next dispatch is cancelled. A final failure uses
its own finished generation receipt on return. The official CLI owns
publication for its client. A finish time establishes neither admission
nor a successful semantic verdict.

The exact walk asks `Walk.offer` which slots a step may call and
`Walk.after_visit` what the visit leaves. A slot whose seats are all taken
was asked nothing, so the failure of another slot leaves it in the walk
(`busy_slot_stays_in_the_walk`). `exhausted_walk_left_no_slot_busy` counts
every slot of an exhausted walk once, as held by its provider or as failed.
`failure_leaves_fewer_slots` bounds the steps of a walk. It says nothing
about how long one step waits for a seat. The host supplies the rests it
read, the slot that gave a seat, the busy slots ahead of it and how the
visit ended. That list of busy slots is tested and not proved: a host that
always passed an empty one would satisfy the theorems. A lane may stop a walk
that waits for a seat, as the Auto Judge does once its approval was answered.
That walk stops at the first offered slot without calling it. That the lane
hears of the answer is tested and not proved.
`dropped_busy_slot_mutant` shows a request that ends with its busy slot
never asked. A request of an Add-on asks `Walk.stays_open` when no slot
answered it. `ended_request_leaves_no_slot_to_wait_for` shows that an
exhausted walk ends such a request only after it called every slot that it was
given, and none of them failed in a way that may pass. The host says which
failures may pass. It gives the walk no slot that cannot take the request, such
as a client that reads no pictures.

`Visit.projection` identifies the candidate observations in every prefix
of an interleaved walk, using the frozen identity of the cell as the key.
For an initially clear candidate, `Visit.refused_then_interrupted` retains
its live provider hold when a different visit is cancelled. The other
candidate keeps its previous facts. `Visit.answered_then_interrupted`
shows a later start and answer can clear the older refusal even when
the consumer stops. These claims concern candidate state. Separate
candidates can still share the same account.

A Codex or Claude protocol callback runs before the official client
closes the subprocess. `Protocol.cleanup_order` considers a throttle
without a provider deadline and another call started later on the same
candidate. Both publication orders leave the same state through an
arbitrary common suffix if the original observation time is preserved.
This requires the ordered wait frontier and nonnegative provider delays.
`post_cleanup_stamp` shows a cleared refusal returning when a late
publisher substitutes the cleanup time. A transport result does not
establish that the caller accepted the answer. A failure before the
protocol returns need not invoke the callback.

Keeper preserves the response time from the selected attempt. A capacity
retry clears both that timestamp and the optional Claude reset. A real
ACP initialization error is observed before reaping. Recovering with a
fresh session does not give the abandoned attempt control of the clock.
`Dated.same_deadline` connects the dated CLI refusal to the release of a
single candidate and to its account's next read. It assumes a newer reset
than the stored key and no intervening write. Another path can extend the
wait. `Dated.bounded_reset_mutant` shows why a one-day bound on relative
retry hints cannot be applied to a weekly absolute reset.

A credential refusal and an undated quota observation belong to the
live account scope. Each store retains its own latest answer under its
own lock. `Scope.answer_and_refusal` proves both orders of a comparable
refusal and an answer at or after the refusal agree. `Scope.two_stores`
allows different interleavings around the answer. It applies once each
store has heard it. Probe identity checks, usage-read priority and
provider-stated windows have separate contracts. Weak interning shares
the scope across active rows and in-flight attempts. Lifetime and clock
capture are tested at the OCaml boundary.

`QuotaRead.read` is what a reader of the quota table is shown at one time.
It is no event of a publication history: an expired window is no longer
shown, and stays in the table as the evidence that decides the next write.
`stored_read_mutant` shows why. If a read were kept, a question about a
later time would end a rest that still holds, and the same reset would not
bring it back. Weak keys keep the evidence of a settled payment available
to in-flight attempts on the same scope.
`declared_reset` and `measured_reset` admit a new refusal at the exact end
of the previous wait. `settled_probe` retires only the captured payment
or credential refusal. An independent refusal at its exact time survives.
`usage_after_observer` shows why both usage publishers retain the report
time through the history callback. The events assume identical supplied
answer times and the same identity comparison when a payment probe settles.

`Waits.add`, `active`, `clear` and `project` retain overlapping provider
waits. The latest refusal supplies a separate local floor if it has no
provider deadline. `Return.read_cannot_revive` separates the stamp used
to order future refusals from the waits that remain binding. Reading at
expiry cannot make an older undated throttle current.
`Waits.heard_after_clear` relates the compact list to
all binding waits. `Return.wait_projection` checks which deadline reaches
the dispatcher. `Waits.display` also considers the local floor for
the account and runtime views. `overlapping_deadlines` checks a long
wait followed by a shorter one. `mixed_deadlines` checks the later local
floor and both wake times. The proof assumes the same frozen candidate
binding and the same supplied clock, account facts, scope rest and
observation for the compared reads. It does not freeze a live dashboard
or prove that wall times and provider hints are accurate.

### Agent Core lifecycle

`decide` classifies the 25 status pairs. A refresh updates the snapshot
without moving to a new status. The advertised outgoing edges come from
the same decision. `terminal_absorbs` and `completed_iff` cover arbitrary
sequences of reports within a single invocation. A completion requires
an accepted transition out of `Running`. Reports after either terminal
status leave the state unchanged. The public entry point retires the old
snapshot before validation. Pending input is owned by the continuation.
It survives this reset.

`Recovery.route` enters the replay of an active or settled turn
after checking its ordinal. It emits only the missing steps to reach
`Running`. Neither step records provider progress. `replay_outcomes`
covers a subsequent completion, failure or yield.

`Invocation.settle` selects a lifecycle update and an optional callback.
A single turn records the same status as a full run without calling the
completion hook. A tool continuation is ready for another turn. A terminal
tool result completes the current one. Cancellation and timeout both end
the current snapshot in `Failed`. The event bus distinguishes cancellation
from failure. The caller propagates the original exception.

A traced invocation uses the worker ID from its own successful start.
An untraced invocation asks for a fresh event ID. Only a pipeline call
outside a scope for this agent can use its stored worker ID. The OCaml
adapter owns fiber scope restoration, freshness, event publication,
provider response classification and callback order.

`Slot.change` grants one active invocation per mutable agent. Each call
uses a freshly allocated token. Only its holder can release it. Nested
and competing calls receive a failure event with no worker ID and
preserve the active snapshot. `held_until_release` covers any sequence
without the owner's release. The adapter compares token identity,
retries a lost atomic update and uses `Fun.protect` to release on return
or exception. Clones start with their own empty slot and no trace.

`Fork.view` selects the frozen conversation during an input checkpoint.
This lets the sink copy the previous state without acquiring the lock
it already holds. The adapter clears this snapshot on every exit, including
exceptions. `Fork.evidence` accepts a completed trace only for the current
worker. Each agent retains its own reference returned by `finish_run`,
even when another agent uses the same sink. Availability of the trace
file after the write is an external condition.

`Snapshot.owner` gives priority to an explicit assignment, then the
existing one, then the agent name. `Snapshot.prefer` preserves the first
progress observation. The caller serializes updates, supplies the prior
snapshot for the same invocation and clears it on a fresh run. The
theorems do not establish lock discipline, clock order or eventual
completion.

`Input.settle` matches both the original invocation and request ID.
`Input.commit` builds the response from the owned question and returns
the candidate state only after the sink reports success. A stale reply
or a failed save leaves the owner in memory. `once_only` covers retries
until a new wait is installed. `first_saved_wins` permits different replies
and sink outcomes after any sequence of stale or failed attempts.

On a resumed turn, `Input.accept` pairs the previous wait's consumption
with the new callback answer or nudge. The callback receives the new
question. A successful save precedes installation and publication of
`ElicitationCompleted`. A fresh turn without an existing wait needs no
additional write. If a reply has already consumed the wait during a hook,
new hook output is saved after that reply. An actual replacement stops
the turn. A plain continuation adds no response. Delivery and
eventual success of the callback or storage remain external.

These laws apply to one serialized continuation. Reopening a stale
checkpoint in a second process or forking a continuation creates a
distinct owner in memory. The host serializes access to its durable
copy and reconciles an uncertain sink result before a retry. An absent
sink outside a journal provides only the in-memory transition.

`Authority.destination` selects an explicit checkpoint sink first. A
public reply can use an ambient journal only when both the agent's active
token and the fiber's token are present and identical. A direct internal
pipeline can use an explicitly bound execution scope without a public
invocation. A nested public call hides the parent's turn, provider attempt
and resume flag.
A tool's child factory links an actual delegated child to the same journal.
The adapter installs and restores these Eio bindings.

`Prompt.verify` checks the message at the position recorded when a caller
appended its input. `replay_at_append` covers any earlier conversation and
any later messages, including injected user context. A prompted replay
requires the saved binding, an exact fingerprint and the original sanitized
blocks. A promptless continuation checks any existing binding. The adapter
uses zero-based OCaml list indexing, compares block values and hashes the
run ID, position and full stored user message with SHA-256. The host keeps
the exact locator with its journal and supplies the corresponding checkpoint.
A digest does not authenticate an untrusted replacement of both records.
See [execution journals](../docs/guides/DURABLE-STORE-HARD-CUT.md#execution-journals).

### Turn log

The writer and purge share the extracted test for a replacement. The
last unit counts messages already named. An opening can witness a later
end without naming those messages. It remains evidence until a reset.
The split assigns each closed message below the new end and above or at
the previous boundary to exactly one slice. After a reset the open
turn owns none of that interval. An external edit that preserves the
trace and reaches both observed counts before the next read can escape
detection. A cut that retains the front can name that front again.

The extracted writer schedule and line validator agree with a relational
grammar on arbitrary histories. Even a write interrupted after any whole
line leaves a legal prefix. The tail projection must match those lines
before a retry. A store start leaves an open turn alone. Process recovery
closes it once. It seals the messages the turn left open only when the
turn's own end would have (`boot_closes_as_exit`): a chat operation goes
on from what its run had saved. A finish with a missing or superseded
receipt emits no lines. The file id, turn reference and byte offset
identify an opening together. The append
reader samples the first row in the same window that supplies the end
offset. External replacement between the separate locked reads and
append with an identical end offset is outside this result, as is reuse
of all three identifiers.

`Keeper_agent_run` wraps the turn log in the run manifest. Both
handlers use `Keeper_turn_fsm.interruption`. An owner stop, operator
interruption or top-level Eio cancellation takes precedence over a failed
closing save. Wrapped owner stops are recognized recursively. A finalizer
wrapping only a non-owner cancellation is an ordinary failure. A turn
switch can add a release failure after the log closed. A shutdown mixed
with an unrelated exception at the outer handler can then leave the
manifest without an interruption row. The extracted `Settlement.ending` also distinguishes
a rollover, a stale save and a failed save.

`Histories.first_interrupt` gives a pending run one finish permission
and a matching log opening one cancellation. Log identity includes the
file, trace, turn number and opening byte offset. Replacing the file
can prevent the log closure while the manifest can still finish.
Conversely a later interruption can close the log after a receipt was
already recorded and the manifest finished. It preserves the recorded
attempt and cannot issue a second finish. These are decisions on one
exception and the observed opening. They assume accurate decoding and
exception propagation. Each write can fail independently.

The extracted bundle slicer preserves the ordered messages of every
interval, including a split within one turn, under faithful decoding of
the named bundles. Loading a predecessor strictly decreases the first
covered index and preserves the end. Its counts must be positive and
their sum must fit an OCaml integer before the segment can be used.
The history header is checked by Agent Core's checkpoint decoder.
The adapter checks the session id, each loaded segment digest and the
terminal chain named by the head. Older segments carry digest links.

The reset interpreter suspends each append until any closing save has
completed. A successful save discards the original plan. Only a matching
append or the most recent no-line plan permits installation. An ordinary
purge rewrites at most the named prefix. An out-of-range mark authorizes
no rewrite. With a structural break the purge must instead announce a
recovery before installing the shortened history. This uses the caller's
existing exclusion of turns during a reset and the classification of the
plan by the maintenance path.

The ledger follows distinct message occurrences through saves, named
ranges, log starts, drops, detectable cuts and both outcomes of the
line-first reset protocol. A failed installation makes its suffix due
again. An interrupted drop keeps the existing open tail. Rollover can
close part of a previously saved tail. Clear filters System messages
from the selected source, including a newer retained checkpoint.
Matching bundles can stay closed while the remainder stays open. A
MaxTokens withdrawal is restricted to the last, still-open Assistant
message. It has its own accounting category, distinct from a logged gap.

Repeated names require a replay of that occurrence. A logged range decodes
to the exact debt in order. This projection assumes fresh occurrence
identities, stable roles and a distinct set of occurrences in any retained
input. It models a sealed reset and its installation together, with a
separate interrupted outcome. The effect protocol proves which operations
can reach installation.

### Original turn content

`Origin.first_named_as_written` groups message occurrences by the
line on which they were exposed. A rewrite changes a payload only
below the last published boundary. If a later announcement includes
modified bytes, a strictly earlier line includes that occurrence
before any rewrite. Replay can retain or reorder the earlier content.
A partial publication uses the actual prefix it named. Closing the
rest while compacting a bundle does not change which prefix is eligible.

This property starts at the first tracked occurrence. A log that
starts over an existing checkpoint has an external baseline. A reset
that records loss without readable content is a gap. The byte theorem
does not reconstruct those bytes or carry them across replacement
files. The separate occurrence ledger accounts for that boundary.

The `Cases` witnesses cover interrupted resets, admission with held
messages, process startup, replacement while a turn runs and retries
of a stop with the same after-mark. They also exhibit the missing
occurrence in each earlier rule that used the wrong count.

### Curator narrowing

The server also checks whether to stop preparing requests for the
whole lane. `runtime_standing/Composition.v` connects `Curator.before_prepare`
and `Curator.rest_exact` to the exact walk. The walk runs the extracted
`Exact.all_resting` on passes in reverse order. Only an exhausted walk
whose nonempty record consists of provider holds or failures classified
as resting can support a stop. Each position excluded from that request
by a fact's veto must independently have a stated hold.
`Curator.every_position` reads the record of the exact walk over the
eligible positions, repeated IDs included, and
`Walk.exhausted_walk_left_no_slot_busy` gives its coverage. Each
observation has its own clock and store read. `Curator.veto_local`
keeps a ready or softly resting sibling available for later work.

The decision functions in `curator_narrowing` run in the workspace memory
curator. Four projections of the same walk cover individual decisions
and progress across a sequence of calls.

- `generation_refusal_bound` counts distinct refused batches in one
  generation over N fact occurrences. Fresh quiet prefixes can rejoin
  later arrivals. Permanent cuts cannot be undone. The 2N−1 bound excludes
  HTTP attempts and separate slots refusing one singleton. A
  confirmed disappearance followed by reappearance starts a new occurrence.
- `every_next_call` tracks one live fact. Only committed single-fact
  refusals remove candidates. `learned_from_walk` and
  `memory_is_of_this_generation` track marks, reservations, retries and
  sizes. A timely answer can change the size only on a sized ancestry.
  A partial read keeps unavailable identities out of the current pool.
- `completed_destinations` and `parked_excluded` cover the ledger, quiet
  queue and isolated groups after prefix cuts. `interrupt_inventory`
  distinguishes an interrupted queue from a completed pass. A reset
  forgets all reservations while retaining committed answers.
- `fair_pass_ends` and `system_settles` use weak scheduling of the owner,
  finite arrivals, resets and interruptions, and finite silence by
  nonmute slots. An unresolved batch must have a nonmute candidate.
  The proof budgets are ghost quantities. No stored retry count is needed.
  A fact can settle alone without obtaining an answer. `always_silent`
  and `resend_loses_progress` expose two ways progress can fail.

`test_workspace_memory_narrowing` exercises prefix validation, the
all-refused tree, a poison fact, waiting and set-aside slots, retained
quiet halves, size provenance and stale replies.
`test_workspace_memory_curator_lane` drives the serialized server through
local HTTP. The linearization point for prompt and operator resets is the
publication guard. Registry snapshots last until the next pass. OCaml map
operations, provider behavior, physical identity, I/O and Eio
synchronization are outside the extracted kernel.

### Reviewing a submission without live files

A request can contain only notes and recorded collaboration references.
A name that cannot identify one producer tree must not give the reviewer
file access. It also need not prevent the reviewer from checking those
references. After the header check, `Verification_authority_tools`
uses `Evidence.choose_review`. A nonempty record of just these two kinds
can be reviewed with no live tree if producer resolution failed.
An invalid item, an artifact or an empty record prevents this fallback.
A failure after the tree has been selected stays an error.

[Review.limited_exact](task_lifecycle/Composition.v) binds this case
to the accepted producer, Task and ticket comparisons.
`Review.live_requires_current_route` requires a fresh route for live
reads. A later recovery changes the authority digest while retaining
the question. Previously captured attempts keep their original grant.
`Producer_evidence_only` has no root and no file or search descriptor.
The recorded JSON and the review prompt carry the same distinction.
This permits review. It grants no verdict and makes no claim about
the correctness of a submitted note.

### Selecting a producer's evidence tree

An artifact on a verification request belongs to the Task assignee.
[SubmittedArtifact.projection](tool_dispatch/Composition.v) takes the
admitted MCP request through the access judgment on prepared arguments
and the Task decision to [Capture](task_lifecycle/Composition.v).
`Task.Tool.handle_transition` calls the preparation callback installed
by `Workspace_metric_hooks`. `Verification_protocol.prepare_submit_request`
uses [Evidence.select](sandbox_profile/SandboxProfileLaws.v) before
capturing the current handoff.

`Verification_producer.resolve` supplies inputs for both submission
and the authority's live read. Each visit resolves the declaration index
again. The two visits can observe different files. Host routes require
an exact playground key. Names rewritten by the path sanitizer cannot
borrow the rewritten root, and an ordinary agent cannot name the
reserved Docker mount parent. A duplicate Keeper declaration blocks
both routes. The proof assumes the selected namespace belongs to the
producer. It does not attest the origin of pre-existing bytes or repair
files from an older aliased namespace.

The host cases are an undeclared agent's bundle and a Docker mount.
A microVM or SSH producer needs a matching snapshot and its endpoint
reader. A mismatched or undecodable snapshot never selects a host
copy. A missing snapshot still requires checking for a declaration.
Once selected, the host reader retains one root across references.
An individual failed read can still be recorded as unreadable. A
submission containing only notes needs no artifact location.

`Capture.prepared_iff` binds each accepted request to the owner,
start time and allocated ID. An unresolved route leaves the existing
Task unchanged. After a committed replacement an old, unequal
verification ID cannot approve it. Approval carries the same producer.
This assumes faithful actor, profile and version lookups, accurate
ID comparison, one snapshot for the selected reader, and the actual
commit result. The model does not prove filesystem atomicity across
the Task and verification stores, guest contents or a crash repair.
`test_verification_producer_route` covers the durable Task and request
records, changed declarations and cross-producer reads.

### Dispatch and task transitions

[Registered](tool_dispatch/Composition.v) covers two consumers of
`Tool_dispatch_laws.execute_selected`. The entry point supplies a surface.
`observer_for_surface` assigns one owner for completed outcomes, including
refusals and missing handlers. `test_tool_mcp_dispatch` replaces the hooks
during a call and checks which observers receive the result.

* The Keeper Wiki descriptor selects a direct implementation or a
  registered module tag. The token, tag, input schema and handler binding
  come from the same lookup.
  The selected function receives the prepared arguments on acceptance.
  The Agent Core bridge delivers the result to dispatch observers once,
  including on refusal. A missing span result cannot request a replay.
  This assumes the span wrapper itself calls the body once.
* The MCP executor routes `masc_transition` to `Mod_task`.
  `Tool_dispatch.guarded_mcp_dispatch` checks the selected endpoint
  before argument preparation. `Mcp_server_eio_execute.dispatch_by_tag`
  judges access on the prepared arguments and passes them to
  `Task.Tool.dispatch`. The actor comes from the authenticated context.
  `Registered.endpoint_task` characterizes arrival at a lifecycle
  decision for that Task. `mcp_authority` rules out taking over a held
  Task and marking unfinished work done by an agent action. The ordinary
  Keeper Task descriptor calls `dispatch_for_keeper` separately.

The proof assumes registration, identity conversion, request decoding
and row lookup reflect the inputs. It ends at the decision before the
durable write. `raw_fallthrough_control` shows how replaying the raw
payload would select a different Task. `test_mcp_server_eio_tool_dispatch`
checks the committed rows. `test_keeper_wiki_dispatch` exercises the
Wiki descriptor and outer observation. `test_keeper_registered_dispatch`
isolates the route, registry, hooks, span and tag callback.

### Which group can wake a Keeper

`Patchbay_engine` uses one membership rule for hearing, delivery and the
graph of possible follow-up work. The first row for a group supplies its
membership. `Roster.lookup` reads it and `Roster.groups` lists each group
that contains a Keeper once. `Routing.same_source` proves these views agree
on turn closure, including repeated and conflicting roster rows. Runtime
normally provides one effective membership list per group.

[Routing.withheld_iff](patchbay_loop/Composition.v) composes heard
addresses, potential edges and the cached traversal of a closed graph.
A matched cable that could return to the Keeper is withheld before
combining wakes. `self_wake` specializes this to a wake of the same Keeper.
A carry by itself starts no turn. `live_targets_iff` keeps a sender's
membership intact while filtering the receivers for each patch.
`Recipients.admission` filters them by the patch's authority (an
operator's, a person's own, or shared), the owner's standing and whose
Keeper each receiver is. `Recipients.vouched_by_owner` shows that a row
carrying the vouched flag, the only row a person's Keeper opens a turn
for, comes from an operator's patch or from the receiving Keeper's own
active owner. An
incomplete group quorum contributes no edge. Static inspection and saving
retain the conservative graph with every possible member.
`delivered_cannot_return` assumes that later edges belong to the same
graph. Changes in membership, authority or patches can change that graph.

`Tick.writer_of` decides who queues the row of a due schedule that a cable
joins to its Keeper. The scheduler's own row keeps where the result of the
schedule goes. A cable's row keeps the vouched flag.
`Tick.a_row_of_a_tick_is_taken` shows that every row of an admitted tick is
one its Keeper opens a turn for once a turn of it is admitted, also when the
pass could not read whose Keeper it is. While the owner is disabled no turn
is, and the row waits. `Tick.a_final_refusal_is_the_same_for_every_cable`
shows that an occurrence ends without a row only where no patch can help. The
turn's own admission asks the same `Tick.opens_on_a_persons_runtime`.

`Tick.of_schedule` tells which rows of a Keeper's queue a schedule left
there, whoever queued them. `Tick.fire` is what a due occurrence leaves. An
interval that names no place for its result holds the occurrence back while an
earlier row waits, and the row of any other schedule replaces it.
`Tick.one_row_of_a_schedule_waits` shows that no more than one row waits
however often the schedule fires while nobody reads.
`Tick.a_firing_leaves_a_row` shows that a row is there after each firing and
that no other row is touched. A cable's row names only the event it carried.
`Keeper_schedule_row` supplies the events of the schedule's occurrences from
its wake records, which name every attempt to hand one over. The store drops
old records and keeps the newest
(`Schedule_store.terminal_wakes_retained_per_schedule`). The row of an
occurrence whose record is gone is not known as the schedule's.

The adapter supplies faithful slug equality and membership, filters,
target and patch/cable identity, dense node indexing and the traversal
cache. The graph can include idle paths or group choices that the current
event does not take. The theorem concerns routes through a turn. It does
not establish delivery or eventual termination of externally generated
events. `test_patchbay_loop` exercises live routing on both sides of a
change of roster.

[Admission](event_queue_transition/EventQueueTransitionLaws.v) is used
by both `Keeper_registry_event_queue.prior_delivery_result` and
`enqueue_or_claim_once_durable_result`. A pending event or its
transition outbox entry has priority. Only an empty slot consults
panel and reaction receipts. The group probe gets a presence result
or an error. Only a fresh intake, under the owner lock, can offer a
claim or use the insertion closure. Neither probe nor closure spans
a group transaction.

[PatchDelivery](event_queue_transition/Composition.v) feeds these
observations to `Patchbay_loop_laws.Recipients.allocate` for
`dispatch_one`, the fallback of `route_owner` and `quorum`. The adapter
supplies a deduplicated eligible roster in name order and a permutation
ranked by standing and event id. For a readable group, the adapter also
supplies distinct identities that could be eligible after a new reading.
A Keeper name that disagrees with its file supplies two refused keys
for checking previous receipts. Only an identity with its own file can
supply a seat. A known restriction or an excluded actor contributes no capacity.
A missing group has no candidates. A failed group scan can leave
enough evidence to rule out the requested assignment. Without a Keeper
listing, the roster has no size bound. A known owner restriction on a
required sender still applies.

`Recipients.assign` considers only the visible members. Sufficient
known holders keep their seats. `PatchDelivery.allocated_iff` adds
the omitted candidates. Every new recipient requires a confirmed
absence for **each** of those candidates. A short quorum waits only if
the missing members could fill it. A named owner whose declaration did
not load blocks fallback even on the first attempt. Broadcast can reach
the visible members and still leave the event owing. The adapter handles
the owner, broadcast and scan failures directly.

The runtime reports either kind of wait as retryable. `Source.combine`
and `Source.after` decide whether the producer can advance. In
`omitted_holder` and `omitted_seats` no effects before or after that
report can clear it. This covers passes submitted to `after_pass`,
including the Task outbox. A fire-and-forget trigger has no retained
source. A schedule settled directly by its own Keeper runs its other
effects after settlement. The result assumes one reading per member in
one pass, accurate exclusions and faithful reporting of each effect.
Concurrent passes, a change of membership or a change of ownership can
see different inputs.

[Listening.task_or_verdict](patchbay_loop/Composition.v) follows a
matching group output through `Cable.hearing` and `Cable.route`.
The same `Patchbay_signal.heard_at` query determines which normalized
Keeper can be a source. A Task submission or creation names its actor,
a verdict names its producer. A second query can mark a missing
membership as possible. It cannot grant delivery. A declaration error
on another Keeper cannot make this sender a possible member.

An unread gate or a missing answer to a Goal filter also defers a kept
pass. A known filter rejection or shut gate requires no delivery.
One visible idle member suffices to establish a positive existence
test. No visible idle member with an incomplete list leaves the gate
undecided. `Cable.restrict` skips a pending check when the direct
recipient is known to be restricted or the group's capacity is too
small even after recovery. [Listening.double_count](patchbay_loop/Composition.v)
uses `Roles.capacity` to reserve a missing sender for the source group.
One declaration can name at most one group. The same sender may still
receive in that group unless excluded. `Roles.owner` gives precedence to
the designated member even when other members could receive. A restricted
owner with known access cannot be replaced to justify a retry.

The engine checks each possible utility output in the same patch, following
its own filter and gate and visiting each utility at most once per path.
It does not look up delivery receipts on this pass. A direct actor
exclusion stops at the filter, including a cable reached through a utility.
[Listening.idle_conflict](patchbay_loop/Composition.v) follows the reserved
sender into `group_has_idle`, including negation and conjunction.
A separate unread file can still supply an idle member. If the group
definition is unread, `Roles.hidden` admits only its own declarations
and unread files as possible members. A failed Keeper directory listing
leaves their number unknown.

The end of a turn asks `Roles.all_idle` whether the group's idle signal
goes out. A Keeper whose declaration was not read may be in any group.
`all_idle_is_said_only_when_true` shows that the signal goes out exactly
when it is true whichever of those Keepers are members. The host holds back a
signal that it asked for and did not send. `Roles.end_asks` asks for it again
at each end of a turn, whoever's it is. A cycle that opened no turn asks for
held signals too, since it can take the last row out of a member's queue. A
turn that the Owner stops asks nothing, and the next of these looks does.
`a_held_signal_goes_out_when_it_is_true` shows that the first look that finds
the signal true sends it, unless a look before it found the group removed: that
one drops it. For any other group the end asks only when its Keeper is a known
member. So a Keeper whose file broke in the last turn of its group brings no
signal if none was held: the next end of a known member's turn does. Held
signals live in memory, and a restart forgets them.

`work_on_the_signal_goes_to_a_free_member` follows the signal into
`Recipients.allocate`. A `dispatch_one` cable hands the work to an idle member
if its patch may wake one, and never to one that works. This holds for one
reading of what each member does. The host reads it once for the signal and
again for the choice. A member that starts a turn between the two can be
chosen when no other is idle, and the work then waits in its queue.

[Listening.lost_directory](patchbay_loop/Composition.v) distinguishes a
missing file from a missing directory. `Declaration.classify` checks the
parent's search access on a failed lookup. A missing file in a searchable directory
settles absence. A parent error preserves a kept source both while a
gate is undecided and at direct intake. An unreadable file in a known
directory can still have a durable queue. Approval events have no retained
source row and only log a failed source lookup.

[Listening.keep_assignment](patchbay_loop/Composition.v) checks the joint
budget on one path. `Patchbay_capacity` projects each gate to a
`Joint.test`. Known conditions keep their Boolean value. Unresolved idle
tests share a variable per group. Every unread approval test refers to
one observation. Each Goal and phase pair has one value throughout
the path. `Joint.coherent` rejects two positive assertions of different
phases for the same Goal. This assumes that repeated reads use the same
snapshot, as in the runtime gate reader. A possible assignment grants
no wake on its own.

A branch inherits only its prefix. `Joint.require` gathers mandatory
positive and negative conditions once per observation. `Joint.permits`
splits only on observations with no assigned value. It reads the left
operand once per assignment and needs the right operand only when the
left one is true. `Joint.disjoint_cases` distinguishes the ways the
conjunction can fail. `Joint.settled_once` verifies that when every
observation is known, the continuation receives just the ordinary
Boolean result and the same assignment. A failed capacity, phase or
owner check rules out that alternative. The search stops at the first viable alternative
without building a list of all assignments. Nested disjunctions over
distinct unresolved observations can still require exponential search.

For a listed directory, remove the possible sender from the pool of
unresolved declarations. Each required idle group with no independent
witness needs one remaining file. The target can use its own idle
member for a receiving seat. `Joint.deficit` subtracts confirmed seats
and candidates whose group is fixed. `Joint.assignment_fits` shows
that a concrete assignment of files meeting the idle requirements and
providing these missing seats cannot be lost to the size check. The
separate eligibility check still applies. `Joint.forced_member`
identifies the sole idle witness, when any, before the owner decision.
`test_joint_assignments` compares positive conjunctions with assignments
of three unresolved names to three groups, including sender and receiver
exclusions. `test_gate_alternatives` also varies busy and idle status,
negation and restricted owners against concrete memberships.
`test_gate_observations` varies approval state and two Goals, including
missing Goals, across repeated and negated conditions.

Task submissions awaiting their Goal links use the same authoritative
primary index as admission. The proof takes the cable,
port match, eligibility, effect reporting and read classifications
from the adapter. It assumes neither eventual repair nor concurrent
edits being observed together.

### Named walks in a delivery loop

The loop reader groups cables by module kind and slug. Its graph input
can name the same walk in two patches. The reader uses the extracted
`Patch_walk_laws.Fanout.on_patch` to keep only the owner's part of
that group. Add-ons and panels can still connect patches. The current
grammar requires a record reference to enter a walk. The actual
`Patchbay_producer.envelope` for `Keeper_turn_closed` carries no references.
A walk's answer carries one `walk_result` reference; its blocked and failed
ends carry none. The model gives the three ends one port, so it counts each
of them as carrying the reference. A cycle that only a blocked or failed end
would close is then also reported, and none through an answer is missed.

[ReturnPath.following_iff](patch_walk/Composition.v) connects that
selection to the first jack, filters through relays, wake mode, receiver
eligibility and quorum. `declared_source` links the first cable to its
declaration when the whole wiring has passed the walk checker.
`withheld_through_walk` follows a turn through an add-on and a walk back
to the Keeper. It assumes the graph contains the action-to-walk edge
and the selected return edges, and that the node set is closed.
The adapter matches the first edge by patch, cable and receiver. A
different first edge does not justify withholding this delivery.
`slug_only_mutant` shows how dropping the patch ID invents a return.

The graph tests supply parsed jacks to the reader directly. This
checks possible work. Execution admission, provider calls, persisting
a walk receipt and actual delivery are separate operations.

The end of a walk raises the same question for the router. Two patches can
declare a walk of one name, and the event's source is `walk:<id>` and names no
patch. [The walk's host](../lib/patchbay_walk_host.ml) takes the patch id from
the walk's receipt. The receipt settles when the walk ends, or later if the
patches did not read then or the server stopped first. A settled receipt also
keeps the ids of the cables that the result goes out on
(`Patchbay_engine.walk_end_cables`) and a hash of the patch, both from the
patch as it is when the receipt settles. If the patch is gone, disabled or
refused at that time, the receipt keeps no id and the result goes nowhere.
Each pass that sends the result reads the patches again and asks `decide_send`
about every kept id. An id is allowed only while the hash is the same. The ids
to send go to `Patchbay_engine.step_walk_end` with the patches of that same
reading. That step keeps the one patch with `Patch_walk_laws.Fanout.on_patch`,
and `Patchbay_heard_at_laws.heard_decide` says where the event is heard.

- [WalkEnd.started_iff](patch_walk/Composition.v) gives the cables that a
  step starts: the ones with the given ids that leave a walk of that name, by
  a port that takes the event, in the patch the step names. The ordinary step
  starts none. Filters, gates and the delivery come after the start.
- `WalkEnd.every_recorded_cable_starts` shows that no waiting cable is
  skipped. While the patch is as it was when the receipt settled and the
  router keeps it, each cable whose id is pending starts. The router leaves
  out patches that share an id and the patches of a turnless cycle. A waiting
  cable of such a patch becomes undeliverable.
- `WalkEnd.no_later_receiver` shows that nothing else starts when the router
  goes by the patch that the host compared. Each cable that the result starts
  then has a pending id and leads where it led when the receipt settled. The
  code meets this condition with one reading. `walk_exits` in
  [the routing pass](../lib/patchbay_routing.ml) reads the patches once and gives
  the host the patch and a `send` that routes by that reading.
  `publish_settled` in [the host](../lib/patchbay_walk_host.ml) compares the
  hash of that patch and calls that `send`.
- `WalkEnd.edited_patch_gets_nothing` is for a pass in which the host finds
  the patch edited, gone, disabled or refused. The host sends nothing, every
  pending id becomes undeliverable, and the receipt can emit.
- `WalkEnd.reader_follows` shows, given the same patches, that the loop reader
  steps from that walk to every receiver that its own rules accept for a
  started cable. A `carry` cable into a Keeper or a group gives no step,
  because its row opens no turn.
- `WalkEnd.neither_check_alone` shows two mistakes. Hearing and the ids alone
  start the other patch's cable of the same id. The patch and the ids alone
  start a cable that was rewired away from the walk after its id was recorded.
- `WalkEnd.a_save_between_the_readings` shows why the comparison and the route
  share one reading. If the router read the patches again after the
  comparison, a patch saved in between could lead a pending cable to another
  receiver, and the result would start that cable.

The model assumes that two different patches never have the same hash.
`test_a_walks_end_leaves_only_by_its_own_patch` runs the router on two patches
that declare a walk of one name. `test_only_waiting_cables_are_sent_again`
runs the host through a receipt that settles late and then through an edit.
`test_a_patch_saved_while_a_result_goes_out` runs the host with `walk_exits`
and saves the patch after the host has read it and before the result goes out.

### Failure progress

A group check fails with the steps that failed. A Task rejection can list
flaws. Both follow one rule in one chain (see [check-box](../docs/guides/check-box.md)).
The chain's baseline is its newest counted failure after the last pass. A
failure with no baseline is the first. A failure whose items are a proper
subset of the baseline's has shrunk. Any other failure has not shrunk, and
its progress names the baseline. The first and the shrunk failures count,
and each becomes the baseline. A failure that has not shrunk leaves it.

`progress_of` decides a failure's progress from the chain's record before
it. `entry_of` gives the entry that the failure's row is from then on.
When the record did not read, the progress is `Unread` and the row does
not count, because the missing row may be the baseline or a pass.

`counted_within_first_failure` bounds the counted failures before a pass
by the number of items that the first of them names. For a check,
`counted_within_definition_steps` bounds them by the steps of the
definition. `after_the_definitions_steps_none_has_shrunk` and
`after_the_first_failures_items_none_has_shrunk` show what comes after the
bound: until a pass, no failure written while the record reads has shrunk.
None of them limits `Unread` failures. A failure names at least one item by
its type. Order and repeats do not matter (`shrunk_respects_sets`), and the
last of these theorems counts the first failure's different items.

A Task's chain holds no pass. An approval makes the Task `Done`, and `Done`
takes no later verdict, so the chain loses nothing:
[`the_rows_need_no_pass`](failure_progress/Composition.v) shows that each
rejection gets the progress that a chain with the approval as its pass gives
it. [`counted_rejections_within_the_first`](failure_progress/Composition.v)
bounds the counted rejections over the Task's whole life by the flaws that the
first of them names. A release and a new claim keep the chain.

The end of a group check also rings a jack. A patch can wire `check_failed`
to a Keeper that mends the work, and the check then runs again. A check runs
because a Keeper asked for it, so the
[loop reader](#which-group-can-wake-a-keeper) follows no cable out of a check
jack. By design, such a round is no ground to refuse a save or to hold a
delivery back. That is the loop rule documented in
[check-box](../docs/guides/check-box.md),
and no theorem here covers it. The chain's rule bounds how often the cable
starts:

- [FixLoop.fix_loop_bound](failure_progress/Composition.v) joins
  `progress_of` with `heard_decide` and the loop reader. While the record
  reads, a cable at `check_failed` starts at most as many times as the
  definition has steps before the check passes. A pass starts the count over.
- `FixLoop.group_hears_each_failure` shows that the bound does not come from
  lost signals. When every run belongs to one group, a cable at that group's
  jack starts on every failure that counts and on every unread one.
- `FixLoop.then_stopped` shows what comes after the bound. Until a pass, a
  later failure whose record reads rings `check_stopped`, and the group and
  the Keeper that started the run hear it.
- `FixLoop.three_rounds` reaches the bound with three steps. The last failure
  then comes back four times and rings `check_stopped` each time, so the
  bound is not for that jack.
- `FixLoop.unread_never_stops` is outside the bound too. While the record
  does not read, a check with one step starts the cable every round.
- `FixLoop.walk_bound` is for a patch that wires `check_failed` to a walk,
  which calls models. [The walk's host](../lib/patchbay_walk_host.ml) keeps
  one receipt for each patch, walk and event. When the same event comes again,
  it does not start that walk again. When only `check_failed` cables lead to a
  walk, the host starts it at most as often as one cable may start, no matter
  how many such cables there are. A cable at `check_stopped` or `out.all` into
  the same walk also starts it on other ends. Each walk has its own count. The
  bound holds whatever receipts the store already has. A walk that a restart
  runs again is counted once.
- `FixLoop.repeated_send_takes_one_walk` shows that this bound comes from the
  receipt. An event that is sent many times asks for the walk each time and
  gets it once.

Each bound is for one chain. `fix_loop_bound` is for one cable at
`check_failed`, and `walk_bound` for one walk of one patch. Another Task,
definition or set of file paths is another chain. A cable at `out.all` starts
on every end that sends an event. In the same way, a Task's rejection rings
`verdict_rejected` whether or not its flaws have shrunk. No bound here is for
these two jacks. Only the starts of a cable and the walks that a receipt lets
start are counted. Filters, gates and the delivery come after a cable's start.
The count is of ends:
[the service](../lib/keeper/keeper_check_run_service.ml) repeats a failed send
under the same event id. masc also
[wakes the Keeper](../lib/keeper/keeper_check_run_wake.ml) that started a run
at every end, with or without a cable. Nothing here bounds that: after
`check_stopped` a Keeper can start the check again.

`progress_of` cannot see whether its caller does the following:

- The record already holds every earlier ending of the chain, and no other
  ending is written between reading it and writing this failure's row. Two
  failures decided from the same record both read as the first, and both
  count.
- The entries are oldest first. Read newest first, the baseline is the
  oldest counted failure. A repeat of a shrunk failure then reads as shrunk
  again. If the record holds a pass, there is no baseline and every failure
  reads as the first. Either way the chain never stops.
- A record with a row that did not read is `Record_unread`. Skipping that
  row gives another answer.
- `eqb` is equality of keys. Compare flaw ids with `key`, not whole flaws.
- A rejection without flaws is not a failure of the chain.

### Writer questions

A callback carries a freshly allocated ticket. The display counter
wraps at the machine limit. `Session` uses an unbounded ordinal for
allocation and proves at most one consumption per ticket over any
mailbox history. This uses identity on live allocations. The issuer
and consumer stay in the same process. The response gate checks the
question kind, identifiers and issued slots before applying its effects.
The worker remains responsible for the request contents, walk and reads.

`Withdrawal` records all removals between issue and handling the reply,
including support loss and repeated removal of the same id. The first
conflicting reference cites its latest withdrawal. A room or molt reply
requires an empty history. A read can keep independent operations.
`Personal` reserves authenticated offsets and the ordinary ids of both
forms of a scoped claim before charging names or promotion capacity.
Withdrawal of the scoped proposal keeps that reservation in force.
The adapter supplies validated attribution and redaction. The test
compares ids and citations and does not recognize arbitrary paraphrases.

`Settlement.written_ids_are_clear` covers the actual additions produced
by the extracted fold with an arbitrary materializer. Each retry removes
at least one live operation and rebuilds the plan from the original
facts. A direct re-add remains possible. The map and set operations must
satisfy the usual lookup laws. The journal encoder, provenance checks
and fact support calculation are separate obligations.

### Writer observations and requests

`WriterObservationLaws.Window` tracks one Keeper across two samples
of the writer's quiet interval. A completed event publishes a fresh
identity even if no snapshot changed. An unmarked result needs the
same interval, revision and byte digest. The adapter samples the
registry without requesting a writer. A stable standalone read is
marked and can still report a local result. With no live journal, a
negative historical search requires either no snapshot or a standalone
first revision with no retained or removed facts or invalidations.

[Served.unmarked_request_still_waits](writer_observation/Composition.v)
puts one request of [the writer](../lib/librarian/librarian_writer.ml)
on the same window. The request is queued while its writer is live.
The loop clears the published interval after it takes an event and
before it runs that event. A writer that ends stores its retirement
before it wakes the callers still queued. Under those two orderings a
request that is in the mailbox at or after the reader's first sample is
still waiting when the read ends unmarked. `Served.answer_is_marked`
and `Served.ended_is_marked` cover the two results of `first_answer`: a
read around an answer or around the writer's end is marked.
`Served.take_must_close` is the run that a loop which left the interval
published at the take would allow: a committed write ends inside a read
that nothing marks. `Lookup.unmarked_read_was_routed` reads the route
and the sample from one table entry: at each sample an unmarked read
saw a writer that a write would have used without asking the registry.
The product reads the table and the writer at separate times. The
`Lookup` theorems relate a route and a sample computed from one value
of the entry. The `Served` theorems give no bound on when a queued
request is served. A request added to a writer that had already ended
is outside the model. Its caller reads the end at once and asks the
next writer.

`whole_suffix` and `folding_cannot_hide_loss` give the sequence
obligation after deduplication. Recorded damage survives compaction.
`loss_iff` and `discard_old_exits` keep an unknown earlier history
from becoming evidence of withdrawal. A partial archive binds its
witnessed suffix to the final removals in the coverage footer. The
OCaml adapter computes their order, checks the digest and replays
the current journal separately if its sequence numbers overlap an
older incarnation. See [recovery](../docs/guides/KEEPER-MEMORY-RECOVERY.md).

`Front.complete_window` requires a real unit and rules out resets
between a request and its read end. A whole reset at the read end
counts as consumed only when the request follows it. `Front.joins`
checks the next offset and mark or asks the reader to verify a partial
partition. `Turn.send` selects a request start in the driver.
`Turn.all_requests_run` and `Turn.no_writer_event_required` count
every request even if a booting or stopped writer publishes nothing.
`Turn.working_state` requires a usable read end before reusing a
summary from the previous window. A fallback seed at the exact same
atom cannot reinstate a stopped writer's text.

[Withdrawn.retry_is_the_request](writer_observation/Composition.v)
follows a turn that takes a rejected reply back out of its history in
[the driver](../lib/keeper/keeper_turn_driver_try_provider.ml) and asks
again with thinking off. The turn keeps the read end it took when it
began. With nothing stored between the request's history and the
reply, taking the reply out returns the history the request was
composed from, and the held window returns the working state that
request carried. The check compares that working state and the messages
after the front. How a provider encodes them, and the parameters the
retry changes, are outside it. The window is held when
[the model input ledger](../lib/keeper/keeper_model_input_ledger.ml)
recorded the rejected request and the retry opens no turn. The agent
core runs the hook that records it for every reply it collects, the
rejected one included. A retry opens no turn under the turn boundary
the rejected request ran under. Where the dispatch names no boundary, a
retry that carries the turn context opens one, and the window then
stays only while the size signal watches it.
`Withdrawn.retry_keeps_stored_context` covers the rows
[the agent core](../packages/agent_core/lib/pipeline/pipeline.ml)
stores ahead of a reply: a signed Anthropic reply keeps the context
rows its request carried. The cut takes the reply alone, so the retry's
range ends with those rows while the front lies inside the request's
history.
`Withdrawn.lost_window_changes_retry` shows that a retry which lost the
window sends the read end's own state instead.
`Withdrawn.only_the_reply_leaves` requires the read end and the front
to lie inside the kept history. The range then loses that reply alone
and the working state stands in for the same messages. An assistant
reply opens an atom of its own, so the cut splits no atom.
`Withdrawn.open_reply_is_not_summarized` assumes the read end lies
within the turn log's closed messages.
[The covered point](../lib/keeper/keeper_covered_point.ml) derives the
read end from that count. The rejected reply was still open, so the
working state does not stand in for it.
`Withdrawn.summarized_reply_would_survive` is the case that assumption
excludes. The request model takes the front as given. The seed, the
turn boundary and the accepted start that choose it lie outside both
suites.

These laws assume a single writer, fresh log IDs and interval identities,
cooperative append and compaction, faithful decoding, hash equality and
contiguous locked scan windows. They do not prove filesystem operations,
hashes, the ranking algorithm, or scheduler behavior. A whole unit has no
stored row digest. A rewrite preserving its ID, offsets and complete mark
may go undetected. The turn result assumes registry lookup and finite
local reads return. It says nothing about provider availability or time
to finish the turn.

### A refusal at the last item

[BottomAlarm.stored](writer_progress/Composition.v) uses the issued slots
to filter the result of a one-item ask. `Librarian_machine.no_answer`
judges that result on the declaration at completion. At least one current
slot has to refuse without a size, each current key must have exactly one
non-silent vote and no slot can be awaiting admission. The question's
snapshot must still be current. With a declared lane, these conditions
characterize the `Rest_unsized` branch.

`BottomAlarm.visible_iff` follows that refusal while it is still the
last read. `Librarian_level` checks the snapshot and the judged lane
again. Both must be present and equal to the saved values, with unread
work. `visible_sources` proves the error level and recovers one non-silent
vote per judged key, each from the issued set. This assumes faithful
key, lane and digest equality and the same classification of slot
outcomes as `Librarian_bottom`. Changing the lane can hide a refusal
without deleting it. A later completion can replace it.

`Librarian_ask` can replay a size fact for the same question and slot.
`BottomAlarm.uncached_visit` assumes that `fill` constructs the slot
outcomes and the verdict is `Rest_unsized`. It proves that at least
one of the current keys must have an uncached visit
that refused without a size. Replays supply measured votes. Missing
visits supply silence. `replay_with_one_call` shows a two-slot refusal
with only one new visit. The proof assumes that the adapter passes
the matching question's facts and faithfully records each visit.

### Removing a delivered source notice

[CommittedNotices.fresh_iff](writer_budget/Composition.v) connects the
turn and receipt result to the source store's next revision. Demand
recall pins a directory before reading. Revalidation uses the directory
already resolved by the source lock. Both carry the store path, revision
and rendered notices through the turn's hooks. An unpinned read issues
no receipts. These receipts live only in memory.

`Keeper_agent_run_receipt` checks the original result and the result after
append. Under the source lock, `Retirement.edit` compares delivered rows
with the current path, revision, source name, reason and JSON timestamp.
`Revision.plan` either preserves the snapshot, proposes a save or reports
exhaustion. A proposed save can still fail. The proof assumes faithful
comparison, the same success bit before and after attaching metadata to
the answer, and one serialized revision history per canonical store path.
External deletion, rollback and replacement of the store are outside it.

[CommittedNotices.recorded_retirement_iff](writer_budget/Composition.v)
assumes a confirmed receipt, the matching recorded opening and either
an ordinary save or a failure before saving. For a nonempty delivery
with stable contents in the absence of writes, a proposal to clear
the notices corresponds to a completed close, no intervening source
save and room for the new revision.

The driver first settles the execution receipt. It attempts a separate
best-effort turn record, then tries retirement before returning to the
turn log wrapper. The wrapper only then decides how to close the log.
`CommittedNotices.proposal_without_log` shows why the close cannot be a
prerequisite. If the opening was never recorded, even a successful turn
can propose retirement without a named close. A later interruption can
also change the exit seen by the wrapper. These decisions establish
neither durable log writes nor delivery to a remote model.

`CommittedNotices.intervening_save` covers any number of successful edits
between delivery and retirement. One save suffices to invalidate the
receipt, even if the same source fails again at the same clock reading.
An edit to a different source can therefore cause another delivery. A
later successful turn can clear the notice once the revision stays
unchanged. Continuous writes need not allow a quiet interval.

### Memory growth through writer handover

[Growth.committed_source](writer_budget/Composition.v) connects a saved
source proposal to the existing writer mailbox and the successor's
scheduler. A growth still below the threshold before rename can trigger
a request on the second sample. A source proposal refused at the hard
limit has no receipt. An ordinary edit has already committed and can
request consolidation even at that size.

The mailbox coalesces measurements and compaction epochs. With a stable
threshold, sealing the still unconsumed mailbox after an accepted offer
leaves the next writer a wake. `saved_iff` requires a confirmed rename,
even if the caller later sees an error. The receipt is consumed before
the observer runs. After a successful boot, the undeclared writer takes
the wake into its pending batch. A later lane declaration can schedule
the batch. At this scheduling decision a failed measurement
keeps growth. A successful reading at or below the threshold can discharge
it if no compaction epoch is pending. `interrupted_ordinary` follows a
newly issued but undispatched batch through interruption after the
writer has published its state. A completed dispatch or a smaller
measurement can consume the request before sealing. `unstable_threshold` shows
why different thresholds weaken the guarantee.

[ReadCommit.launch_after_read](writer_budget/Composition.v) follows the
range-answer branch of [the writer](../lib/librarian/librarian_machine.ml)
through [the store](../lib/librarian/librarian_store.ml). It fixes a
snapshot-changing plan that passes the checks before append. The adapter
supplies the encoded row, physical write and sync results, the before and
after byte counts from a common source sample, and the independent
remeasurement. On the uncertain append path, confirmation must identify
the candidate for the admitted question and slot at the expected offset.

The scheduling result assumes a declared lane, no queued requests or
category chunks, and a successful publication. It describes the decision
before starting the provider. A stop leaves scheduling untouched in this
projection. `ReadCommit.may_adopt_after_read` covers the stop branch and
shows which causes allow an operator to **attempt** adoption. The adopted
position still requires fresh evidence. No delivery across a process crash
or wake on later replay of an unconfirmed edit is assumed.

This covers a workspace receiver that accepts the request and the
corresponding writer transitions. It assumes the same store and intact
mailbox and ticket identities. It gives no deadline for scheduling or
promise of how many bytes a consolidation saves.

### Memory writer recovery

[Writer recovery](writer_recovery/README.md) describes the boot and
adoption decisions, the checks performed inside file locks, and the
journal invariant across crashes and failed syncs.

### Turn log, reader and journal together

[Turn log and delivery](turn_delivery/README.md) connects four extracted
modules and their joint theorems to the writer, reader and store.
The verifier loads earlier checked modules in registry order for a
suite's optional `Composition.v`. This file has no separate extraction.

### Memory writer state machine and composition

[Writer progress and composition](writer_progress/README.md) connects safety,
counterexamples and reachability to the composed Rocq suites and
`proofs/writer_progress/Composition.v`, including the weak-fairness
`ReadsAllOnceRunning` liveness proof, operator-act ticket coupling,
combined immediate-ask bound, and an ask's result under the reader's
window.

### Turn reader

The object sweep can start at a saved offset only for the same turn
log. If it is no longer a line boundary, all rows count. The collector
also replays a partial unit before releasing earlier roots. A missing
unit or a changed partition can require a restart. Closed lines
name both slices in the ending session. Reset lines name slices in
the preceding session. The extracted collector stops on a bad row,
so the pass never treats unknown roots as empty. The preservation
proof is conditional on the object being present at the start of
the pass. It uses the byte scanner to check row alignment.

For a bundle published on a line before the old head is retired, the
sweep samples the head first and the lines second. This order covers
every handoff until a commit passes the line. A periodic sweep also
defers a session if the save, Gate or file checks fail. The proof assumes
the writer's publication order, a faithful root walk and the session
lock. It does not cover a separate stop that removes the entire session.

The reader, its opening replay and the collector bind each locked window
to the exact start row. A whole unit may end at EOF. A partial unit needs
a complete row there. A hole during replay keeps any known opening
metadata but erases the split. A reset also erases the split.
The extracted partition check rejects a changed ordering before seeking
past a committed item. It assumes collision-free digests of a stable
encoding and unchanged item order within each declared store range.
The digest covers the item, ranges, marks and slices. Available content
can still become missing. A legacy partial turn without a digest needs
a matching coordinate and either a witnessed reset or exactly one
declared store, including any history masked by the current split.
A partial reset needs a coordinate in its pre-change sources. Slice
bounds must fit the same counters used to read content. Arbitrary
edits preserving the first row and those
coordinates, including regrowth past an old whole-unit cursor, can
escape detection. The checks do not grant an atomic filesystem snapshot.

### Librarian width

`Librarian_width` uses the extracted two-level memory for refused units
and head items. `checked_end` validates message numbers, slice ends and
bundle bounds before the reader advances. The caller checks signed
coordinates before crossing into natural-number arithmetic. A zero or
negative movement preserves the previous memory.

`reference_trace` compares each step with independent push and subtraction
rules. `not_refused_before` covers arbitrary later arrivals between reads.
With at least one readable item per span, `pad = 0` measures the original
item positions. With missing content, `pad = 1` gives each physical span
one additional unit of weight. Only finishing that span consumes the
extra unit. A sparse head can have no readable items. Changed store
contents may move a file boundary even when the number of requested
items shrinks. The position theorem assumes stable readable prefixes.

`capacity_drains` covers the original fixed-capacity model for any finite
arrival schedule and any item weights bounded by the lane capacity.
Weak fairness applies separately to Answer and Refuse. A lane unable to
fit a single item is handled by the bottom decision. `remembered_tail`,
`wrong_push_never_drains` and `sparse_spans` exercise lost outer ranges,
incorrect duplicate detection, silent narrowing and missing rows.
The width, unit-content and writer-machine tests cover the OCaml boundary.

### Turn delivery

The first span with items is unique. Its prefix contains only empty
spans and the selected range concatenates to the original scan. The
pending test agrees with that selection and the reader's stop reason
for any number of windows. A structural stop leaves earlier work
visible. A failed content read after a successful head ends the range
before that unit. The prefix includes every successful intermediate
span, even a reset without items. No part of the failing unit advances
the cursor. A failure at the head itself stays an explicit error.

An unannounced reset with only empty spans before it produces a gap
record with both marks. A bad row in that position needs operator
action. Passing it takes the requested offset, a strictly later
boundary, a writer tail that can get past this row and a second check
of the file id, last complete row and row digest under one lock. A
trailing fragment cannot keep the old tail decision valid. A malformed
line and a valid line rejected by the grammar are both reader faults.
On writer-ordered histories only decoding can fail. The covered mark stays
at the end of the empty prefix. If the writer also stops at this row,
repair is required. This assumes an append-only log between checks and
publication. The memory and turn logs have separate locks.

The restart decision requires a matching operator target and a
different log or a lost position at the saved byte. For the latter it
checks the file length and repeats the position test, including the
partial-unit partition, then samples the first row and file length
again. Repairing the same file in place can change
that result without changing its size. A restart records the old loss
and starts the new read at the first row, so retained items can recur.

Journal preparation checks sequence capacity before writing a line,
compacting an archive or adopting a snapshot. Only a snapshot rewrite
requires room for another revision. An unchanged snapshot can still
accompany a new reading position at the maximum revision. A content commitment
cannot rewind. Whole rows end past the row, and partial commits stay on
it. For the same row and store the item coordinate must increase. The
content reader orders different stores. A room change may replace the
working text while keeping the cursor, and a skip keeps that text unless
it passes a history clear or a line that nobody can read.
A gap records its after-mark, a rejected row its byte offset, and a
restart records the former identity or position.

Recovery, uncertain appends and collection use a locked last-row
read. The file and its parent must both sync. Binding or sync failure
blocks publication and keeps the collector at the start. This assumes
the operating system honors successful fsyncs. A failed attempt can
leave visible bytes that a later successful recovery will confirm.

The working text is about one conversation, and a history clear ends it.
A question stops right after the clear (`a_question_stops_at_the_clear`),
so no question holds two conversations. Whatever answers, skips and
restarts come, the text on a line holds nothing of a conversation that
was cleared before the place reading reached (`no_cleared_work_is_handed_on`).
A restart begins another reading, of whatever log the file holds by then,
and takes no text over: the clear may have been lost with the old lines
(`work_kept_over_a_restart_is_of_the_last_reading`). Otherwise only
cleared text is dropped, and without a clear nothing changes. The
earlier rule kept the text across the clear and handed it to the next
request (`kept_work_outlives_its_clear`).

An ambiguous append succeeds only if its recovery read finds the
same decoded candidate at the prior end and a later complete boundary.
An unchanged prior tail is a failed write. Any other complete line
is divergence. The memory journal still assumes one owner with the
writer lock. The equality check does not defend against coordinated
replacement of the journal and its snapshots by another process.

### Librarian head item

`Librarian_bottom`, `Librarian_ask`, `Librarian_machine` and `Librarian_level`
use the extracted rules for retaining size facts, selecting a walk,
validating a returned range, deciding the next step and displaying E4.
The signed count check happens before `fits`. One unit with no visible
item cannot produce a refusal. A missing first unit is possible when
a later unit has content. `Nothing_readable` has its own skip rule.

`history_of_head` and `request_suppression_is_grounded` cover arbitrarily
many walks. Every reused fact traces to a typed observation for the
question kind, id and full slot key. A preflight input rejection counts
as an observation. A scheduled key might never be visited. With no
prior fact it stays unknown and prevents descent. `descends_only`,
`bottom_only_when_all_sized` and `fresh_and_capable` include writes and
declaration changes during an ask. `e4_exact` compares the recorded
decision with an independent fold over the declaration held now.
`Controls` exercises the two earlier workloads, the erroneous decisions
and the five reachability checks in the thirteen LibrarianBottom cases.

If the declaration changes from A to B and back to A during the next
request, E4 can return while the request is still running. A completed
request with no slots in common with A replaces that earlier refusal.
The writer reports silence and immediately retries on A.

The projection follows one unread item through successful commits. It
assumes equality on stable question ids, snapshot digests and resolved
keys, unique registry ids and faithful classification of slot visits.
The question id can stay the same across a write when the item is shown
alone. The basis check still applies. A CLI key depends on materialized
execution settings and the selected routing environment. A change to the
contents of a file behind an unchanged path can escape this comparison.
The proofs do not run clients, establish provider honesty or verify the
filesystem. The ask, memory-lane and account tests cover those adapters
with local fixtures and an injected CLI runner.

### Support loss in a reconstructed inventory

`Keeper_memory_os_support_core` uses the extracted `Support.available`
on the same alternatives that `Librarian_history_inventory.reports` checks.
`Missing.collect` gathers the absent premises from every alternative,
including premises that were already absent. StringSet supplies membership,
deduplication and the canonical order used by the snapshot and journal.

[Inventory.loss_witness](memory_support/Composition.v) relates a successful
forward or backward stock update to that exact report. At least one
reported premise and the conclusion itself were withdrawn in the edit.
`Inventory.restored_loss` requires a reverse replay certificate whose
initial set excludes every rechecked target. `Inventory.rooted_loss`
uses `Frontier.extend` to follow a withdrawn premise all the way to an
observation. This requires the dependent closure, retained rules outside
that region, nonempty premise lists and observation roots without rules.
In `Cycle.nominal_cycle` the counts, IDs and report agree but the circular
derivation fails certification. Seeding even the other target would
admit it. An independent observation in `Cycle.grounded_alternative`
permits restoration.

The proof assumes ordinary fact IDs, parsed derivations, matching original
rules, the finite-set laws and exact list equality. The product supplies
membership and canonical ordering through `StringSet`. The extraction
check covers the decision functions. Correct projection of stored facts
into those sets is a separate adapter obligation. The journal reader
checks the stored bytes, the snapshot boundary and the membership of
individual rows. A hypothetical opening can establish consistency only.

### Keeper working context

`WorkingContextLaws.visible` admits a complete pocket only while all its
source references remain readable. A model cannot safely recover part
of a mixed summary by deleting a reference. `needed` asks for a new pass
if a still-pending readable source from the snapshot has lost its only
visible pocket, including after restart. It also preserves existing
change and reconsideration signals. `mixed_needs_pass` uses the partition
checked at commit. `rebuilt_quiet` permits an unchanged capture to stop
once the readable partition covers those live sources again.

[Readership.receipt_move](keeper_working_context/Composition.v) follows
the queue receipt through the move from pending to delivered. The
outbox uses the extracted Task selector on their concatenation, and
`Rejection.recheck` reads what it finds, here as in the server.
`Projection.resubmission` feeds the new Task status into the owner
check. A retained rejection cannot keep a mixed pocket visible, even
if the verification identifier is reused. A live sibling in that
partition triggers a new pass with both change flags off.
`Replay.queued_to_repair` runs the queue decision through the new pass
and reconstruction. The comparison assumes an unchanged canonical
payload, a unique reference per source, a shared backlog read within
one capture and a committed partition.

The adapters build the sets from one capture. Tool previews, Librarian
capture and recall check verdict input and current rejection standing.
Both a failed authority read and a superseded rejection hide the text.
`Keeper_librarian_context_io.capture` records the failed read as an
unavailable store, so the missing evidence cannot authorize retirement.
A confirmed obsolete rejection is withheld without making that store
unavailable. A complete capture can then retire the old evidence.
The proofs assume truthful readership and set
membership. They neither inspect text produced by a model nor promise
that the next pass runs or that a stored summary is accurate.

### Queue operation ownership

[The persistent FIFO](queue_operation/QueueOperationLaws.v) supplies the
queue used by a Keeper. `Fifo.peek` returns the same first item as
`Fifo.dequeue` without removing or reversing any items. The proofs cover
construction from a list, FIFO order, size, rotation and preservation of
the first pending item across an append. `Fifo.find_first` agrees with
searching the full FIFO even if multiple arrivals match. The registry
uses this lookup when reconciling a retried post. OCaml keeps the representation
abstract and uses its standard list primitives. The size is the length
of a materializable list. The first pending item carries no claim about
readiness, admission, urgency or acknowledgement.

`QueueOperationLaws.accepts` checks the issuer, action and address at
the storage boundary. Turn completion needs the exact turn address.
Automatic withdrawal needs a scheduled wake and the address for that
Keeper, source digest and admission revision. Target projections use
the sender's operation namespace. `internal_never_external` excludes
automatic requests from external replay as well as initial admission.

[Queue operation composition](queue_operation/Composition.v) relates
`accepted_pending_replay`, `with_queue_operation` and the projected
history for one Keeper. A fresh claim needs both an available operator
ID and a successful lookup showing no paused-work owner. A matching
outbox entry rules out another claim, including before the first
projection. On success the newest receipt and later compaction leave
no gap in lookup, even for another transition kind. The model assumes
that the locked probes observe authoritative rows and that a failed
projection keeps the operation in the outbox.

`compact_without_full` also covers a decoded ledger with no full slot.
The stored ids remain reserved when a new receipt fills that slot.

The writer and HTTP retry use the same extracted `project` for
cancellations. `Keeper_event_queue_state_core.witness_of_receipt`
captures the source address once. The operation ID, address, admission
revision, reason commitment and transition commitment travel together.
The wire encoder separately includes audit fields such as the post ID.
An HTTP retry cannot reconstruct these fields from a digest alone.

For a cancellation retry whose source address names a finite event,
`projected_retry` relates the compact check to exact clock and field
comparison and the generation check on a singleton selection. The
comparison assumes the same operation ID, address equality faithful
for this pair and separation by the two commitments. The
`digest_collision_control` witness shows why the latter matters.
The HTTP compact path checks those commitments without reconstructing
the source from a digest.

[Cancellation.Retained.across_history](queue_operation/Composition.v)
follows an operator cancellation from the FIFO through any number of
later projections, including a first projection into an empty queue
history or a ledger with no full slot. The proof keeps the original
request as ghost data.
The compact lookup sees only the fields returned by `project`. Each
displacement follows the actual `keep` rule. When a later operator
cancellation leaves the full slot it adds a witness ahead of the old
one. Automatic turn completions and scheduled withdrawals leave that
slot without adding a witness.

The earlier and later lookups use the same operation ID. No unrelated
entry examined first can claim that ID. `Cancellation.Retained.shadowed`
shows the conflict if a different operation takes priority in the FIFO.
The model assumes the same Keeper, a validated finite source and
faithful wire decoding. Given the
two-commitment separation above, the request is already applied exactly
when all its fields agree. Any other request for that ID conflicts.
A matching full receipt can still require outbox publication. The proof
uses `replay_decide` to describe the classification. The HTTP compact
branch handles `Replay.compact` directly. A matching full cancellation
reenters the queue's replay decision before publication. Neither
publication nor a successful HTTP response follows from classification
alone.

The HTTP handler checks the issuer before replay. An external id can
replay the same committed operation. For a new claim, `available` and
`retired` also check the bounded retirement list across all action
prefixes. `retired_iff` relies on exact id equality. A surviving
retirement cannot by itself prove success. The paused-work lock
serializes first claims and the queue checks the source under its own.

`keep` decides what leaves the full receipt slot as a compact witness.
`new_claim_visible` and `transfer_visible` cover any subsequent sequence
of displacements. Automatic withdrawals and turn completions leave
separate ledger evidence. Only operator dispositions grow the compact
list. These proofs assume the adapter parses the address and extracts
the issuer correctly, and the stores retain the observations they return.
No decision can reconstruct a request after all evidence disappears.
The [deployment audit](../docs/guides/DURABLE-STORE-HARD-CUT.md#keeper-queue-operations)
checks the available paused and scheduled receipts against the current
file layout. Directory enumeration, path ownership, decoding and digest
calculation remain OCaml responsibilities.

0.92 and earlier also let an operator settle a terminal event for a
paused Keeper. Before `Handoff.deliver` can append such a row,
[automatic recovery](../lib/keeper/keeper_event_queue_recovery.ml) must
confirm the paused request, source, admission, terminal evidence and
application time. A busy writer keeps the pending entry for another pass.
A normal completed turn has its own address and needs no paused request.
Storage checks, clock equality and the publication result are supplied
by the OCaml callbacks. No progress claim assumes that a failing
filesystem will recover.

### From an attempted turn ACK to schedule service

[Terminal.serves_iff](queue_operation/Composition.v) connects the
actual turn classification, the receipt batch and the schedule wake to
the two routes through the queue. A fresh write needs one matching
identity, the exact pending entry with the same finite clock readings,
the same single source address and generation, and an operation that
has not retired. A replay needs a matching stored receipt. Either
route must complete ledger projection. A committed receipt with a
failed follow-up releases that selection without proving service.

`Terminal.gone_iff` distinguishes a withdrawn selection from a conflicting
one. `Terminal.siblings` models a stale selection after the priority
changes and returns to its original value. Only the generation has
changed. A successful sibling keeps
its receipt in either order, and the batch stays incomplete.
`Terminal.displaced` covers absence without an operation receipt.
The [schedule tests](../test/test_schedule_consumer_dispatch.ml)
exercise both orders, then complete another wake and read all three
receipts after displacement. `Terminal.committed_then_replayed`
reuses the original key and event. Given a retained disposition,
only an exact match followed by successful projection proves service.

`Terminal.served_stays_closed` follows each scheduled member of a
served batch across any number of displacement attempts. The old
receipt remains in the queue until its archive write succeeds. A
checkpoint failure can leave both copies. An unreadable archive cannot
prove absence. `Terminal.retirement_order_control` shows why removing
the queue copy first is unsafe. This assumes a stable owner and durable
copies, with no external deletion or rollback.

The observations are per owner-locked transaction. The proof assumes
canonical admitted selections, honest counts, accurate comparisons of
selection metadata, and faithful classification of prior operations,
writes and follow-ups. The two counts cover the identity and encoded
address separately. An absent continuation or an unreadable transaction
cannot supply evidence. The model takes storage results as inputs.
It makes no claim that several selections commit atomically.

`Terminal.fresh_service_iff` follows a single scheduled source from
its sorted local history through the ACK and the heartbeat. A fresh
commit needs an exact pending generation. `Terminal.no_reopening`
excludes a later pending entry after completion or cancellation. An
exact replay needs no new admission (`Terminal.replay_without_pending`).
An unavailable history withholds the scheduled source from a working
context pocket (`Terminal.pocket_iff` and `Terminal.held_member`). The
reader compares the full source and the reference encoding its generation.
This assumes that reference identifies the selected source and revision,
and the reader sees the same owner as the writer.

### Matching event snapshots

`Snapshot.retained` preserves a damaged queue entry during reconciliation.
`Snapshot.exact` additionally requires finite timestamps on both sides
before a claim or replay. The adapter compares typed fields and collects
arrival, schedule due, Board update and Board content update times in
payload order. A stamp is the IEEE 754 bit pattern with all NaNs treated
as a single stored value. The two zeroes have distinct representations.
The WAL check runs even when a receipt has already been projected.
`exact_address` assumes that the serializer and digest give the same
address exactly when these observations agree on the two finite events.
The proof does not establish that property of the codec or SHA-256.

### Cancellation after compaction

A full cancellation preserves the exact reason. A compact queue record
keeps its digest and the digest of the entire transition. Once an HTTP
retry supplies the reason again, `compact` checks both against the
request, including its original operation, source reference and
incarnation. `survives_compaction` preserves an exact replay.
`preserves_decision` states the additional condition needed for the
converse. Distinct reasons must not collide in both comparisons for
that request. The checks cannot authenticate storage or reconstruct
unrelated audit fields, such as a post id, from a source digest.

### Held Board receipts

`BoardAttentionLaws.Snapshot` runs in the owner walk. A conflict or an
unreadable private receipt holds that completed partition once the matching
judgment has recorded the refusal. An unavailable shared queue stops the
walk. Incomplete shared history also stops it when there is no matching
receipt and a new insertion would require a complete negative lookup. A concurrent consumption takes precedence
only for the same judgment. The extracted accumulator preserves the last
successful settlement through later holds. An outstanding completion asks
for a continuation only if its partition and generation were not held in
this walk. `event_queue_transition/Composition.v` connects conflicting queue
observations to this behavior. These results assume an accurate generation
comparison and a stable candidate identity. They do not guarantee that the
receipt will be repaired or that a wake will run.

### Board consumption after queue retirement

`event_queue_transition/Composition.v` connects `BoardAttentionLaws` to the
owner's queue. `Board.one_admission_one_consumption` bounds insertion and
consumption across finite histories of one immutable candidate. It covers
relevant judgments and forwarded failures of human-authored posts. ACK,
cancellation, transfer, projection and a lost producer response can
interleave. A visible but unconfirmed queue write supplies no permission
to consume. The consumer can still withdraw the row before a later retry.

`Keeper_registry_event_queue` runs `BoardDelivery.route` while holding the
resolved queue lock. `Keeper_board_attention_receipt` checks the opaque
candidate id, the normalized event and admission across the entire pending
queue, outbox, latest projection and a private SHA-256 receipt. A direct ACK
writes that receipt before forgetting its row and strictly confirms the
replacement snapshot. Projection preserves the previous full receipt before
eviction. A receipt may therefore coexist with a live selection after an
interruption. Replays keep that selection, including an operator's priority.
An already retired admission allows the producer to finish without waking
the Keeper. An earlier pending result can still race a withdrawal and send
a wake hint.

On a miss `Keeper_verdict_history` checks canonical, source-bearing
transitions in the retained reaction ledger. `BoardDelivery.recover` imports
an exact old receipt. Missing evidence authorizes insertion only after a
complete scan. Ordinary post ids and turn-start rows cannot attest to one
candidate. The first lookup reads retained days and subsequent reads reuse
validated append cursors. The owner directory retains one digest per
retired candidate. This assumes single-owner writes, intact receipts, stable
normalization and no hash collision. A legacy ACK or deleted history with
no surviving source cannot be reconstructed. Filtering, pruned candidates,
remote transfer execution, media durability and worker progress are outside
this safety theorem.

### Task verdict delivery

See the [recovery guide](../docs/guides/KEEPER-VERDICT-RECOVERY.md) for
legacy names, conflicting evidence, interrupted transfers and rollback.

[Approval handoff](event_queue_transition/Composition.v) connects the
Workspace reads in `Workspace_task_approval_outbox` with the decision
from `Keeper_verdict_receipt.classify` and the return to
`Completion_authority_wakeup.reconcile_approvals`. The first read and
the read under the acknowledgement lock can observe different backlogs.
Both must select the same obligation and a matching Done owner and time.
After consumption either the matching terminal row or its independently
synced digest permits a retry without reinsertion. Queue confirmation
alone cannot replace a missing digest sync. A rejection also checks the
InProgress owner and the absence of deletion and approval at both reads.
A committed handoff moves the exact source into the delivered list.
The two reads are serialized individually. If two publishers both pass
their first check, a subsequent acknowledgement that sees the first
removal cannot retire the row again. A proposal takes effect at primary
commit. An unknown write result requires a fresh authoritative read.

The proof takes queue success from the strict transaction, including
the retained-history lookup on insertion. It assumes observations for
the addressed producer and post, correct equality tests and truthful
storage results. Routing to no Keeper uses its own recheck. A successful
queue handoff does not imply a running recipient.

`VerdictProducer` separates a verified destination, confirmed absence
and an ambiguous legacy name. Only an exact, nonblank producer can use
a destination. A legacy name that would have matched after trimming
prevents both delivery and retirement. A failed lookup never counts as
absence. `approval_iff` admits only a finite arrival and an exact spelling.
The original producer need not be the recipient of an explicit transfer.
The adapter checks typed fields and post identity. Equality, normalization,
clock observations and the route lookup are OCaml inputs. Exact transfer
replay preserves a prior binding without attempting a new insertion.

`WakeBatch` in [EventQueueTransitionLaws](event_queue_transition/EventQueueTransitionLaws.v)
admits tool result hints in discovery order. Its extracted scan skips known
identities and stops at the first unseen item beyond capacity. The selected
identities are distinct, preserve order and fit the remaining room. A retry
can repair a missed signal even when nothing fits. `signal_iff` uses the
whole input and the original pending set for that decision. A result in
the transition outbox alone cannot signal.

The OCaml adapter indexes both pending and transitioning deliveries by
their admission identity and supplies available capacity. The proofs
assume faithful set membership and insertion. Persistence, owner locking,
memory publication and client acknowledgement remain separate operations.
The wake grants no authority to consume a receipt.

`Verdict` in `event_queue_transition` folds all observations for one Keeper
and one post. Only absence permits insertion. One exact pending source permits
an ordinary retry with the original ACK identity. A terminal disposition
settles delivery without a second wake, including a cancellation or a transfer
away from that Keeper. Multiple pending sources, mixed pending and terminal
evidence, and any payload mismatch withhold confirmation. `left_scan` relates
the production fold to the list theorems. `interrupted_publication` shows
how a first insertion changes the next attempt. `project_then_retire` covers
the overlap of equivalent terminal observations.

After checking finite arrivals, the adapter compares typed payloads without
arrival time or urgency. An invalid historical clock has a distinct digest.
Legacy snapshots and the WAL preserve damaged siblings. New transitions
must have a ledger-compatible receipt. A retained full receipt with no
representable compact witness blocks replacement before ledger append. Before
a later transition displaces the last full receipt, it synchronously saves a
digest of the verdict under the Keeper owner lock. Queue publication and
verdict projection require strict snapshot writes. Receipt checks depend on
the wire codec, SHA-256, the serialized owner and retained data. Restoring
or deleting files independently, or a verdict that disappeared from all
evidence before upgrade, can defeat replay detection. No turn success or
producer action is inferred from a disposition.

`TransferOwner.accepts` binds the source outbox, current or compact
transfer, and journal entries to the sender. The recipient's accepted
projection is checked against the destination instead. A receiving Keeper
may later forward the same post. A compact transfer carries the digest of
the original source reference, revision, operation and transfer fields.
The wire decoder reconstructs that digest before using the witness.

`Handoff.authorize` reuses a binding only if the exact transfer has
already reached the destination. An existing stimulus alone cannot
authorize a second operation. A refusal leaves both files and live
state untouched. `Handoff.deliver` has three outcomes. An unconfirmed
target keeps the source outbox pending. A completed target can still
need the source ledger repaired. `complete_iff` requires both callbacks
to have succeeded. The proofs concern the callback results. Persistence,
synchronization, fencing and crash recovery are adapter obligations.

`Restoration.decide` handles a retry after an older sender compacted the
source too early. It compares the reconstructed projected receipt to the
entire witness. Only a confirmed matching paused-work intent permits
installation. Without an intent, one exact destination binding permits
confirmation under the target lock. A missing payload, a failed read or
a mismatch leaves the HTTP operation at `committed_followup_failed`.
There is no automatic recovery of a lost payload from a digest.

`Claim.claim` binds the operator id to the first visible action at the
sender. The queue and paused-work receipt writers check the other store
and commit under the same cross-process lock. A busy writer, an unreadable
record or a prior action blocks a new claim. `interleavings` concerns serial
observations while the first record is retained. A write that returned an
error may already be visible. The next writer must re-read both stores.
Other senders may use the same id. This does not reserve retired ids forever
or prove the lock implementation.

A legacy general transfer may share an id with an independent resume or
source-terminal receipt. Only a complete committed transfer can authorize
the first delivery in that case. A damaged receipt, a conflicting transfer
intent or a changed request time still blocks installation. Typed terminal
ACKs are validated against the supplied stimulus even on replay. WAL
and turn retries check every reconstructed witness field.

`Destination.decide` checks the sender and operation together. A fresh
operation can attach to one identical **pending** post or insert a new
entry. An outstanding outgoing transfer cannot substitute for that
entry during a round trip. Replaying an accepted binding leaves a
consumed queue unchanged. State v24 and WAL v13 keep their wire fields.
The new reader accepts older queues. A queue receiving the same local
operation id from two senders needs the new reader. Older binaries
reject such a snapshot or WAL as a duplicate during rollback.

A return receives the revision of the new durable commit. Replaying a
WAL alone might still leave the outgoing generation equal to the snapshot
revision. `ReturnedVerdict.route` requires one pending verdict, an
incoming binding with the same post, payload and arrival, and matching
earlier local transfers. A stored digest must still synchronize before
the queue is confirmed. `VerdictArchive.store` keeps completion and
cancellation final even when an earlier transfer retires later. A digest
from before this distinction counts as final. An outgoing transfer uses
a separate SHA-256 input. A returning verdict also writes one
`task-verdict-return-<hash>.sha256` file before the snapshot. It binds
the receiving Keeper, transfer, original stimulus and local arrival. A
replay cannot renew it. A leftover file without the exact binding and
live arrival cannot authorize anything.

`Generation.address` checks the post and occurrence identifier before
insertion and on every live read. An unrouted schedule may omit the
inner identifier. A changed identifier fails `Terminal.post_and_revision`
even when both copies otherwise agree. `Generation.retained` requires an
ordinary queue update to keep every scheduled arrival. A bare ACK has no
terminal receipt, so a schedule must use its own transition.

`Generation.ordinary` runs under the destination queue lock for every
new scheduled occurrence in an ordinary insert or queue update. The
outer post ID must be absent from pending, outbox and projected rows,
other additions in the update and the per-occurrence receipt. An
unreadable archive fails the insert. Existing entries keep their local
arrival, so they can be retained without a new decision. The test for
[displaced schedules](../test/test_schedule_consumer_dispatch.ml)
rechecks completion and cancellation after two later writes. A real
[return](../test/test_keeper_verdict_history.ml) still uses a receiving
transfer binding. The theorem assumes the caller reports all local
rows and the receipt lookup is faithful.

`Generation.select` compares the queue and archived receipt at the same
Keeper, even if an old transfer is projected after a later completion.
The higher admission can replace an older transfer only when both
match a full incoming schedule stimulus and the receiver can place the
insertion between the two local revisions. Equal generations require an identical
projected witness. A retry with both copies retains the original queue
entry and its full cancellation reason. No wall clock orders the two.

`Generation.walk` is the extracted fold over these observations. On
an ordered list `selected_iff` requires a strictly later revision for
each step, a transfer out of the earlier revision and a receiving
binding matching both. The result is the newest observation.
`prior_terminal_blocks` rejects an old completion or cancellation even
if later entries would form a valid chain among themselves. The caller
sorts the rows and coalesces a verified duplicate from the archive.

`Generation.linked` checks a stamp on a committed receiving operation.
The initial local revision is strictly later than the outgoing generation
and at most the next observed generation. The pending row must keep its
arrival number across priority edits and deferrals. `Terminal.receiving_service_iff`
specializes the fresh ACK to this chain. `Terminal.distinct_receivers`
proves that consecutive intervals use distinct operations.
`Terminal.prior_service_blocks_reissue` also rules out reissuing a stamp
that predates a recorded departure, even after losing the projection.
`Generation.resume` preserves the distinction between an insertion and
an attachment to an existing entry. `Generation.attach_not_receiving`
rules out a return based only on attachment evidence.
`Terminal.return_control` exercises valid priority changes, a missing
receipt and a changed arrival. These proofs assume faithful matching,
monotone local revisions, unique arrival numbers and a stable read of
each immutable receipt. The adapter pairs the stamp with the operation
in the owner snapshot. A stray file does not establish that projection.
`Terminal.closed_copy` relates an exact copy of a recorded terminal to
the interval clock. The adapter must first establish that there is just
one pending copy and that the rest of the history resolves.

`TransferAdmission.plan` also checks a new binding to an already pending
entry. The marker must agree with the previously committed binding,
independently of the proposed binding. Only a complete transfer-only
history permits a legacy return. One exact positive with an unreadable
neighbor is sufficient to confirm delivery but cannot authorize a return.
Both preflight and installation use this decision under the target lock.

The dashboard and delivery reader use `Observation.reusable` to compare
the order of reads within a request. `Observation.resolve` rechecks a
path once on a cycle or contradictory observations from the two stores.
An I/O error or a repeated disagreement remains an error.

Before a new insertion the adapter checks the retained reaction ledger
for transitions displaced by an older version. Only the canonical single
source receipt for this Keeper, post and typed verdict establishes a match.
A turn start gives no terminal evidence. `Retained.import_iff` and
`missing_iff` distinguish a match from verified absence. `day_order`,
`day_grouping` and `repeated_receipt` justify merging the day indexes and
replaying identical rows. Two different fingerprints for the same post
block delivery even if one matches. An incomplete scan cannot prove
absence. An exact match is imported durably before acknowledging the
Workspace item. `Receipt.interrupted_import` rules out accepting a
renamed digest after its directory sync failed, even if the queue itself
already has a confirmed generation. A retry synchronizes the matching
file and parent independently. History reads run in a system thread outside the shared
executor because one of its workers may already be waiting on this
Keeper. Invalid day paths, a torn tail or a transfer from another owner
cannot prove absence. The cache keeps file cursors by Keeper and discards
days no longer in the inventory. These guarantees assume append-only day
files and repair by atomic replacement. The operator retention window can already have
expired for a transition that predates the per-post digests.

`Checkpoint.confirm` checks the new Keeper directory and the workspace
metadata directory after strict rename. Each check synchronizes the named
path and its parent. Before discarding a nonempty transition WAL it also
checks the snapshot itself, including on an unrelated write or a read
that finds every transition covered. `Checkpoint.retire_iff` requires all
three confirmations. `first_failure` covers interruption of the sequence.
`Coverage.retire_iff` also requires every log row to be present in the
original snapshot. A transition awaiting projection is covered if the
snapshot includes its exact outbox entry. Replay from the log alone gives
no coverage. The proof assumes correct synchronization results and queue
owner serialization. Tests inject failed syncs at each boundary and check the recovery log.
Physical media failure and cross-process writers are outside this contract.
A scheduled occurrence uses the same confirmations when its full receipt
leaves the queue. Its extra directory is synchronized with the receipt,
and the Keeper and workspace directory checks cover its ancestors.
Read-only observers do not confirm or retire entries.

A schedule retry carries the original pending source and its admission
revision to the resolved owner. `Occurrence.select` counts scheduled rows
with this post before comparing the full typed source and admission
revision. A missing, ambiguous or replaced selection blocks confirmation.
`Occurrence.restore` checks the original message, result destination and
routing receipt against either a full source or a compact witness. Both
dispatch and the dashboard preserve the stored priority and arrival. A
legacy row without the nested occurrence id is eligible only without a
result destination and with the rest of the evidence intact. `Publication.plan` chooses a write for
new state, a new checkpoint for an unconfirmed strict retry or a refresh
of the live queue for the already confirmed generation. `publish_iff`
combines the exact selection and the checkpoint result. A failed directory
sync with no WAL still requires confirmation before the schedule can
accept the firing. `test_schedule_consumer_dispatch` exercises this gap
with a registered Keeper. The proof assumes truthful file identity,
the callback ordering and the intake and owner locks.

### Goal and Task histories

[Paired histories](task_lifecycle/Composition.v) interleave the actions
of one Task and one Goal. `Task_goal_assignment.set_task_goal` acquires
the Goal membership lock before checking the backlog. The Goal check
uses the extracted `accepts_task` in `Goal_store.with_assignable_goals`.
A paused or blocked Goal can receive an unfinished Task. Suspending the
Goal keeps the Task's own actions available.

Projecting the history onto the Task preserves its entire trace,
including work done before attachment. A criterion edit resets the
Goal's proof requirement, even while paused. `both_complete` recovers
the claim, submission and approval order for the Task and a separate
proof and confirmation in the Goal's final criterion. The witness
`revision_and_completion` runs both protocols. `stale_proof_control`
excludes counting a prior proof and a later Task approval as a new proof.
The Goal trace records applied actions. The adapter in `workspace_goals.ml`
compares the criterion, request and verifier run, and handles results
recorded during suspension. These identity checks are outside the trace.

`Membership.serialized_attachment` accounts for three separate reads.
It assumes each owner excludes conflicting commits from its own read
until publication. `claim_between_reads` permits a Task claim before
the backlog read. `missing_goal_check_control` exhibits a drop that
passes both other checks but invalidates the Goal snapshot.

`Creation.published_member` relates each requested Goal in a mixed
batch to a fresh `Todo` row found by the Task lookup. It assumes the
committed primary, faithful identifier decoding and a complete read
of Task and link identities. `leftover_link_control` exhibits a stale
link inherited by a Task in the absence of a reservation. The allocator
folds Goal references into the high-water mark (`reserved_range`).
At commit the index passes the proposed ids to the extracted
`creation_available`. `late_link_refuses` covers a link added after
allocation, including for a Task requested without a Goal. In a batch,
`Workspace_goal_index.commit_creation` keeps the link replacement,
backlog primary and any compensation under the same owners. A failed
compensation is reported and requires repair. A process crash between
separate files is outside the settlement guarantee.

The model records successful link creations and state transitions
in commit order. It assumes a unique live pair, authoritative reads,
serialized membership writes and valid decoding by the adapters.
For Eio filesystem assignments, `Workspace_goal_membership.commit`
rechecks the held Goal, backlog and index leases in order around the
primary and recovery writes. `test_goal_task_assignment.ml` exercises
takeover of each lease.
Repeated writes of the same link have no new link event. Deletion
ends this history. It does not model all concurrent store operations.

### Task ownership

`TaskLifecycleLaws.execution` records decisions on the locked list of Task
rows. `commit_frame` preserves every other key, even when those rows have
duplicate identities. `done_requires_live_approval` requires an earlier claim
by the same producer and an approval for the current submission. Only failed
review attempts for that ID can intervene. Replacing a submission invalidates
the previous verdict. Recovery releases active work. Neither release nor a
failed review completes a Task. Terminal states are final for that identity.

The product permits several active Tasks per producer and one focus. A
rejection immediately restores the producer and original start time. Another
active, uniquely identified Task may keep focus. A worker can cancel an
unowned Todo, and needs standing on assigned or submitted work. An
authenticated operator can stop any open Task. `simultaneous_work_and_review`
constructs a run through a stalled review, rejection, revision and approval
while a second Task stays claimed.

One backlog lock covers every Task, and those that wait for it give up after
seconds. Reading a producer's files can take minutes, so a submission reads
them with no lock held. `perform_task_transition` looks at the Task under the
lock, writes nothing and asks for the evidence. The look after the reading
decides again, from the Task as it is by then. It writes the request and the
Task together, or refuses.

[Reading.next](task_lifecycle/TaskLifecycleLaws.v) is the rule of one look.
`a_request_holds_what_was_read_for_it` commits only evidence that was read for
the same obligation: the state of the Task, the assignee, the verification ID
and the references. `no_submission_commits_without_evidence` leaves no way
around it. By `only_the_first_look_reads` a submission reads once. A Task that
was cancelled, released or taken over meanwhile refuses in the decision
itself. Any other change of the obligation is `Overtaken`, and the submission
is refused. [a_newer_submission_stays](task_lifecycle/Composition.v) is the
case where the same producer submitted again and was faster. A rejection is
another one, because the producer has not heard it yet. The host compares the
note of the Task for it: a Task that was submitted and rejected meanwhile has
its earlier state again, and what must be fixed as its note.
`moves_of_other_tasks_do_not_matter` lets a move that was decided on one read
of the rows be written on a later one. For that reason
`Reading.version_stands` holds a caller to the backlog version it named at the
first look, and at the second one only to its own Task.

`test_verification_producer_route.ml` moves another Task while the evidence is
read, and starts, cancels, resubmits and rejects the submitted one. A
submission that is refused deletes its request and the files stored for it.
They stay once the write of the Task may have landed, and when the fiber that
submits is cancelled. A write that ends in an exception does not wake the
authority. It finds such a Task when it next reads the whole backlog, as it
does at boot.

`VerdictDelivery.current_iff` requires one pending obligation with the entire
expected payload for the current submission. `only_done` checks the completion
owner and commit time and excludes deletion and either rejection relation.
`approval_is_eligible` connects this evidence to the verdict decision. The
adapter looks up the unique live Task first and uses the archive only on
absence. The successful publication check holds through the queue write.
Before a source is acknowledged the adapter repeats the check. For a producer
without a route it also asks again under the backlog lock. `VerdictConfirmation`
proves that this removes just the authorized row. A replacement survives a
delayed confirmation. Failed queue writes, unreadable routes and newly
available routes do not authorize removal.

`Rejection.active` requires the exact producer of an in-progress Task
and excludes a deletion or competing approval. Both the pending relation
and its delivered receipt can authorize intake. Only a pending relation
permits issuing a rejection, confirming it or releasing the Task. The
adapter compares task, verification, judge, producer, reason and commit
time before each of these effects. A different judge on the same
submission is obsolete from the previous judge's perspective.

`Rejection.finish` moves one confirmed row to the delivered list, leaving
other tasks untouched. A duplicate acknowledgement finds no pending
source. A concurrent replacement survives a delayed confirmation.
An unroutable release retires the relation in the same Task write.
Only an unusable task id or missing judge identity can end separately
after another negative route check, without minting a delivered receipt.
A successful notification is neither required nor sufficient for a
delivery receipt. The proofs assume verified observation of both lists
and hold for a serialized decision. They do not guarantee that a worker
will wake or that expired evidence can be reconstructed.

`Rejection.recheck` decides what a rejection is worth when it is read again
from the producer's queue. `Rejection.related` writes both lists with each
step of a Task. A rejection replaces the relation. An approval, an
operator's stop, a recovery and the actions of `Rejection.retired_by` drop
it, and the commit of an action asks that same function.
`the_lists_hold_the_unanswered_rejection` shows that a relation exists
exactly while its rejection is unanswered. A queued row without one is
dropped in every state of the Task. `released_and_taken_again` is a producer
that gave the Task back and took it again before it read the row. The lists
must be complete for this, so `Masc_domain.backlog_of_yojson` refuses a
backlog that lacks one of them. A deletion, and an unusable row that no Task
can own, are outside this history.

Both claim paths use the extracted start decision. The observation pair for a
fresh auto-start represents one locked write. The proofs assume faithful
identity comparison, fresh verification IDs, authenticated callers and a
serialized primary snapshot. The proof history describes authorizations.
Durable event delivery, I/O, lock implementation and judge availability are
outside the proof. The identity and lifecycle tests cover the OCaml callers.

Before either verdict is staged, `can_stage_verdict` requires a producer,
a verification ID and no outstanding approval for the same Task. Allocation
uses `allocation_start` with a nonnegative observed maximum, a positive
batch size and OCaml's `max_int`. The natural-number extraction maps
comparisons and bounded arithmetic to machine integers. The maximum over
history, live and archived rows and receipts is computed by OCaml. The
bound covers every offset in a batch, including the last representable ID.

### Claiming a queued operation

[Claim](chat_operation_reducer/Composition.v) checks the operation
reducer against the receipt projection and the recovery phase. The SQL
query supplies a sequence-ordered snapshot with one writer. With a
running row there is no claim. Otherwise the first eligible row wins.
A member cannot start separately. The optional batch freeze must leave
the chosen head standalone or make it the leader. The proof assumes
a valid start timestamp, validated rows and a committed conditional
update. It does not verify SQLite or the batch picker.

The store uses the extracted `Admission` functions for eligibility and
the first move to the tail on release. The adapter checks the single stored
phase and projects deadlines using strict comparison with the current
time. A task can project to `Ready` with all receipts present and
still need a human reply. The negative example also excludes a resolved
approval with an outstanding receipt. A retained checkpoint can be
claimed and then requeued on a crash without losing receipt ownership.
Terminal effects scrub input and refuse future starts independently of
receipt delivery.

`Restart.verdict_of` says what a start does with a request whose run is
gone, and the store uses the extracted function. The end of the process
ends a run, not the request. The request comes back with its input unless
somebody stopped its provider call, nobody knows what one of its tools did,
or only the lost run had what a person answered (`Restart.fails_iff`).
While the journal of an open call is not read, the row stays as it is. When
the process lives on and only its store was lost, only a stored wait comes
back. `any_number_of_restarts` follows from the reducer: no number of
restarts ends a request whose lost runs each come back.

A request that comes back keeps its place. `a_lost_run_is_next` shows on the
basic owner that everything still waiting came after it. Its record also
holds the Keeper's one place for a running request, so until it started
again the queue looks at no other row
(`nobody_starts_before_the_lost_request`). `at_start` puts one question
before the verdict: whether the conversation already has the answer or a
failure line of the request. `at_start` and `candidate` are written by hand
and were checked against `Keeper_operation_runner.settle_concluded` and
`Keeper_chat_operation_queue` only by reading. The proof does not say that
the second run repeats no work. The results of the host's own tools that no
completed turn reported are told again, and a tool that an official client
ran by itself leaves no such record.

[Clock](chat_operation_reducer/Composition.v) projects a committed
clock scan of queued originals at one instant. At the retry deadline
or input restart time, a release is due if the queued revision
still predates the deadline. The first eligible write stamps that
revision and moves the row behind waiting work. It preserves the
entire continuation, including the deadline used to validate the
Owner's witness. The store commits the position and revision in the
same transaction. An Owner revalidation that releases a due retry and
an explicit priority change also settle due rows. The read-only probe
does neither. The Owner observes all applicable dependencies at one
cutoff and updates their exact records as a batch before placing any
released rows. Simultaneously due rows retain their prior queue order. The proof checks that the order is stable on a second scan at
the same instant and that no row is lost or duplicated. It assumes
successful transactions, a valid nonnegative clock and representable
revisions and sequence numbers. A new wait is a new scheduling event.

[Waits](chat_operation_reducer/Composition.v) follows the requests of one
Keeper that stopped for an approval or a receipt. A pass keeps for each
request the answer that `Approvals.answer` takes from its approvals. A free
slot takes the first released request, and `Place.resume` says whether it
goes on or ends. `every_wait_has_exactly_one_outcome` allows decisions,
receipts, other work and new stops in any order. After one pass, a request
whose receipts are all there and whose approval was decided or lost has one
outcome once the slot was free as often as there were requests in the queue.
`under_the_old_rule_it_waits_for_ever` shows a pass that asks about the
conversation before it keeps the decision. Then only a cancel ends the wait.
The proof assumes that each answer is committed and that the Owner claims the
first released row. `Place.resume` is the rule for a request on an official
client. An Agent Core request goes on or ends by a check of the Keeper's own
history, which the proof leaves out. A request that goes on can still fail in
its run.

The live Owner holds the observed retry together with its callback.
When a batch commit is uncertain, it also holds the proposed retry
and callback until the next exact read. `Admission.witness` selects
the callback from that read, including the deadline in equality.
A missing or unrelated record authorizes neither callback. If the
records coincide, the replacement wins once. A process restart
loses all live callbacks. The durable deadline remains in force.

### Answering a direct input request

[Answer](chat_operation_reducer/Composition.v) starts after confirmed
retirement and a committed input wait. `parked` ties the provider's stop
to a deferred outcome. Even a complete prior receipt ledger leaves that
original blocked. `Keeper_turn` refuses a new input wait and receipt wait
from the same stop.

`Keeper_input_wait_response` resumes a retained source and calls
`Agent.provide_input`. The Agent builds from the owned request. The Keeper
also checks the full pending value and operation scope, records the
answer and confirms installation of its exact candidate. Only the
installation receipt from the current maintenance child may reach the
Owner's commit call. The store now requires the complete installed intent
in the transaction. The extracted `InputRelease` checks its pinned value
and destination, the current wait, the native slot and the predecessor.
Promotion from canonical to operation storage invalidates a canonical
receipt even when both use identical candidate bytes. The public Owner
currently admits canonical installs only. The branch case covers the
journal and physical retention APIs. Waits and answers compare canonical
JSON, preserving signed zeros because the Agent renders different text
for the two values.

`release_and_queue` relates these checks to the first eligible placement.
`appends_once` preserves earlier eligible work and the receipt ledger.
The proof assumes faithful identity tests, a queued original with the
expected digest, correctly reported physical installation and the actual
durable SQLite result. Losing the acknowledgment does not identify that
result. Filesystem changes and SQL commits are separate operations.
`test_keeper_direct_input_wait` covers unprepared and promoted receipts,
competing answers and both outcomes after a commit fault.

### Keeper receipt waits

`ReceiptWaitStateLaws` combines the operation table with the checked owner
index from the journal. `first_conflict` rejects a whole batch if a different
scope owns any request. Repeating a wait retains the first entry and
resolution. `dispatch` applies the receipt and gate checks before retry and
input timing. Recovery reads the checkpoint, runtime retry, gate or pending
input restart still stored on the running row. Consuming a checkpoint ends
its protection against interruption.

`Episode.waiter_resolves` covers arbitrary finite sets of requests across
unbounded traces of one suspended execution. It assumes scheduled times
eventually arrive and weak fairness for retention by a worker or due wake,
recovery of an orphan and delivery of a notice to the Owner. A scheduled
wake survives a crash. A worker may need an unfinished receipt, and a
schedule that ends without a receipt enters the same recovery path.
The Owner may learn about recovery directly or from a later outbox scan.
Without notification fairness a durable receipt can remain
pending forever. The conclusion releases the receipt wait or observes
cancellation. It gives no time bound or guarantee about the next provider
call, other gates, successful I/O, queue order or execution on a remote host.

`Approvals.answer` reads all approvals of one request. The first decision
releases it. A lost approval releases it only when no other approval can be
decided any more. An approval that cannot be read now counts as undecided.
`Place.resume` says where a released request goes on in its client's
conversation. After an approval that is only the turn that asked, after a
receipt the latest settled turn. Otherwise the request ends, and
`an_ending_says_what_changed` ties the reason to what was seen. The session
store supplies the conversation. It closes a turn that a stopped process left
open on any client, reads the record of the request's own client and runtime,
and compares session and tools. An Agent Core request goes on in the Keeper's
own history instead. That history must begin with the messages the request
stopped at, and the check is outside the proof.

For loaded receipts, `ack_ownership_exact` checks the viewer against the
original and current owner. An inspection grants no delivery authority.
The process that owns the Keeper serializes wait admission and retirement
for the same journal path. Filesystem durability and that serialization
are assumptions of the pure decision. Host results confirmed directly by
a live producer follow the producer's existing delivery frontier.

### Row facts

`RowFactsLaws.quiescent_agreement` is a safety property of every finite
prefix. It permits an arbitrary number of readers, writers and removers.
An append can only advance an existing value and its incremental rule must
agree with a fresh read. A failed step, removal or a cell created during
the write requires invalidation. Readers that overlap a change may observe
arbitrary mixtures of files, even a value that never existed. A filled
cell must agree with the files once all changes have settled. Answers
already handed to a concurrent reader need not form an atomic snapshot.

[Receipt.settled_before_notification](row_facts/Composition.v) connects
the selected fact for execution receipts to `TurnFsmLaws.Finish`.
For a successful serialized append of a parsed receipt to the end,
a warm cell advances or a strict read is needed. A stale pending fill
cannot replace the publication. An interrupted driver that has received
the commit callback and later closes gets one permit to emit the link,
even in the presence of delayed attempts. Manifest persistence is best
effort. The link names a runtime and day file.
An insertion before a newer selected day invalidates the fact and
preserves that newer selection on a successful reread. The interrupted
turn still links its own day.

[Returns.committed_return](row_facts/Composition.v) follows a normal
return from `Keeper_agent_run_receipt.finalize`. `Finish.settle` preserves
the answer with its operator disposition after a confirmed append.
It preserves the original turn error even when the receipt fails.
A successful answer with an unconfirmed append becomes a typed receipt
error. `Finish.succeeded` supplies the manifest status and the turn
log predicate. `Finish.may_retire` also checks the original result
before `Keeper_agent_run` can retire delivered source invalidations.

A completed log end needs the turn’s own admission, a successful result
and a compatible closing save. The closing checkpoint is attempted
before the receipt. `Settlement.checkpoint` supplies the log label and
returns the same store result to the finalizer. `Returns.save_rejected`
shows how a failed closing write becomes the original error, rules out
retirement and yields `Save_failed`. With a successful receipt a stale
save can still return an answer without written history. A successful
write can leave the final round open. `Returns.stale_confirmation` and
`Returns.with_history` cover those two cases. An error before the
closing attempt has no such save result. Closing an earlier open
round on exit is a separate operation.

This assumes the same run, accurate classification, a normally
returning tail and a receipt encoder and link that describe this
turn. Actual retirement requires delivered evidence and a replacement
of the source snapshot. A failure reported after the rename can leave
the new revision installed. The memory write test observes the persisted
revision after failed and confirmed attempts.

The statements concern a nonrotating store at callback entry, before
pruning or another write. `premature_callback` shows the stale value
exposed by waking an observer before settling a warm cell. They assume the actual file order, a single live
driver and an honest projection of the path and runtime in the callback.
A failed read is outside `read`. The `missed_hook` example shows why
finding a row cannot stand in for delivery of its callback.

Each successful CAS allocates a fresh block. Its logical epoch in the proof
is unbounded. The integer shown by `Fact_cell.generation` saturates, and
plays no part in comparing states. The OCaml wrapper also invalidates the
cell if an incremental step raises after a row reaches disk.

The model assumes a single registry entry for the file, every change
accounted for by its writers, no late bytes after they settle and faithful
reads outside a change. `cache_allowed` checks the two declarations about
the lease and the store. It assumes that the server holds the lease for
one root throughout the life of its cells. External writers and file alias
resolution are outside the proof.

`all_window_reads` and `all_selected_reads` instantiate the trace theorem
with physical windows and the newest selected row. A malformed line takes
one place in the window. A failed decode during append invalidates a
selection. Sealing the last fragment and rotating preserve line order.
A writer that sees an earlier day than the stored newest row invalidates
the cell. `decision_visible_exact` characterizes the byte and line limits
for keeping a single-line decision object with any preceding file prefix.
The proof assumes the parser and strict reader agree on row boundaries.
`Jsonl_row.require_single` checks the serialized bytes before append.
Rotation uses a successful listing, a bounded successor and an exclusive
rename. A selection that examined a malformed row may depend on its path.
Rotation therefore invalidates that selection, including when it passed
over the malformed row.

The `Faults` module of [RowFactsLaws](row_facts/RowFactsLaws.v) supplies
one-step violations from reachable states for its fourteen faults, (a) to (n).
In particular, losing a writer CAS to a removal and losing it to a second
writer have different witnesses.
The byte-level tests exercise listing failure, rotation with a fragment,
and refusal of raw line breaks before the commit callback.

### TRPG rulesets

[TrpgRulesLaws](trpg_rules/TrpgRulesLaws.v) models the numbers of a ruleset
as `lib/trpg_table` plays them: modifiers, the most hit points, checks, the
dice a check rolls, the score a deal gives and what a change of hit points
does. Nine assumptions are what `lib/trpg_table/trpg_ruleset.ml` checks when
it reads a ruleset file. Under them a score in range has a modifier, a higher
roll or score never turns a success into a failure, a seat sits down with one
hit point at least, changes of hit points never heal and never raise a fallen
seat, a dealt score is a score, and a roll lies between its dice count and its
count times the sides. For each assumption a ruleset that breaks only it makes
a law that rests on it fail.

The file must name two abilities too, which `trpg_scenes` asks for.
[The scene composition](trpg_scenes/Composition.v) proves that those are
exactly the rulesets in which some scene has no flaw. [The turn
composition](trpg_turns/Composition.v) takes the hit points and the end of a
round from the ruleset and the first party and the scenes from `trpg_scenes`,
and proves that a campaign goes on until its end.

The model also holds a round of choices, as the RFC "a TRPG scene offers
choices and the Add-on keeps their stakes" specifies it. A declaration is a
roll on one choice that succeeded or failed, or holding back. `goal_rise` and
`danger_rise` are how far a round moves the two tracks, `wounds` the hit
point changes a seat takes, `finder` the seat that takes a choice's item and
`decided` the ending the tracks decide. The order of the declarations moves
neither track nor any seat's hit points, and picks only the seat that takes
an item (R1, which rests on changes never healing). Every round moves a track
(R2), so the tracks decide an ending by round `goal + danger - 1` at the
latest (R3). A success on a choice that already has one moves the goal track
no further (R4). The round that fills the goal track ends in `GoalMet`, never
in `PartyDown`, because the seat that succeeded takes no wound, and a campaign
without characters is never down (R5). A campaign opens with neither track
full (R6). A round's wounds keep a seat's hit points between 0 and where they
were (L4 for choices). R5 assumes each seat declares once in a round and a
seat that rolls stands when it rolls. The choices RFC has the package's log
reader refuse a round that breaks either.

`lib/trpg_table` asks the extraction for each of these numbers. The dice
themselves are read from a hash of the campaign, the round and the seat, and
are assumed to be fair.

### Reasoning replay

[ReasoningReplayLaws](reasoning_replay/ReasoningReplayLaws.v) decides what
a provider request does with the reasoning stored on earlier assistant
messages. `effective_policy` is the request-tools gate of a catalog row that
declares `reasoning_replay = "preserve_with_request_tools"`. `check_continuity` is
the continuity check at checkpoint restore and before dispatch, and
`project_reasoning` is what each message's reasoning becomes on the wire.

Without tools such a row sends no reasoning text. With tools it sends every
compatible message's reasoning, including turns without a tool call, as
DeepSeek's thinking-mode docs require. Unless the policy is opaque provider
state, which sends handles and no text, a request the check admits keeps the
reasoning of every message the target requires in the open exchange.
Reasoning goes out only from a compatible source. A closed prior turn may
lose reasoning from another source whatever the obligation, so
`Every_selected_message` binds the open exchange only. Under
`Exclude_unselected`, which Keeper turns use, a row that replays nothing
never refuses a source change; `Reject_incompatible` still refuses it.

`newest_caller` selects the first caller in the newest-first history.
`position_at` locates a message relative to that caller using its original
index. [Composition](reasoning_replay/Composition.v) connects a restored
`Prompt.verify` binding to this boundary when both see the same classified
occurrences and no later caller has superseded it. The proofs cover
filtering control messages, prepending a non-caller header and appending
another caller. They also relate this boundary to what the continuity check
allows the projection to send.

`Reasoning_replay_decision` maps Agent Core's types onto the extraction.
OCaml still chooses the policy from the catalog and dialect, compares a
stored source with the target, classifies callers, assigns indices and
supplies the exclusion and request tools to the check and projection.

### TRPG campaigns

[TrpgCampaignsLaws](trpg_campaigns/TrpgCampaignsLaws.v) models the campaigns
the TRPG Add-on plays one after another and the points of an ended campaign,
as the RFC "a TRPG table plays campaign after campaign and tallies each one"
specifies them. The Add-on is empty, playing campaign `n` or over with
campaign `n` ended. `step` writes out every pair of a state and a request.
While a campaign is played a new one is refused; an empty Add-on or one whose
campaign ended takes one, numbered one past the last. An ended campaign keeps
its ending and takes no write but a new campaign, a picture of its scenes or
what follows it, and an empty Add-on takes nothing but a new campaign. The
last two play nothing and leave the state as it was, so they may come after
the end. The number never falls, and a campaign opened
after any requests takes a number past every campaign before them, so no two
campaigns share one.

`asks_next` decides whether an ended campaign asks for the story of the next
one: exactly while one is to follow, it did not break, no picture is waited
for and no answer was refused.
Meeting the goal scores at least as much as any other ending, more successes
or survivors never score less, and a tally stays under the goal plus the
points of every check a success and every character standing.

The proofs leave four things as assumptions: one line of the log is written
whole, the worker takes one request at a time, the campaign folder number the
package reads is the model's number, and somebody answers what is asked.

[The round composition](trpg_campaigns/Composition.v) relates supplied
track totals and surviving seats to the campaign ending and its score.
A supplied all-down party takes precedence over both tracks. The ruleset
theorem R5 above explains why a valid round that fills the goal cannot
also leave everyone down.

`lib/trpg_table` asks the extraction which campaign a line may follow, what
an ending scores and whether the next campaign is asked for. The extraction uses
machine integers for natural numbers: the reader of the log refuses numbers
that a natural number cannot be.

## Recording a verification run

`proofs/suites.tsv` is the ordered registry shared by verification and its
readers. Each tab-separated line gives the proof directory, Rocq namespace,
decision file, extraction basename, destination directory and number of
curated checks. Composition units may use earlier entries.

A read-only run can emit `masc.rocq.verification.v2` JSON on stdout. Diagnostic
output goes to stderr. Publish only after the command succeeds. For example,
run these commands from the checkout root.

```sh
(
  set -e
  mkdir -p artifacts/rocq
  receipt=$(mktemp artifacts/rocq/run.XXXXXXXX)
  trap 'rm -f "$receipt"' EXIT
  bash proofs/verify.sh --json >"$receipt"
  mv "$receipt" artifacts/rocq/verified.json
)
```

The verifier runs the copied script against a private snapshot. It checks
the original digest before compilation and again before publishing, along
with proof declarations, closure counts, tool versions and extraction bytes.
A later change in the checkout leaves the historical result intact. A reader
must verify the current inventory in both directions before comparing hashes.
An extra proof or unregistered extraction invalidates the comparison. The report records the tool versions, UTC
completion time in Unix seconds, counts per suite and the SHA-256 of the input
manifest. Each line of the manifest consists of a repository-relative path,
a tab, the lowercase hex SHA-256 of that file and a newline. Paths are sorted
by byte order. They include the registry, verifier scripts, each suite's
decision, optional composition, assumptions and extraction directives, and
the two destination files. A change to any of them invalidates a match.

Keep the report in a trusted location. A matching digest detects different
inputs. It provides no signature, deployment identity, or evidence of service
behavior outside the extracted decisions. A concurrent checkout edit can
make the result historical immediately. Run `--bless` separately before
collecting evidence for changed extractions.

## Regenerating After a Proof Edit

Use a stable checkout during regeneration. The command checks every suite
and every destination before installing outputs. Each file is replaced
separately so a hard link cannot truncate another file. An interrupted
installation can leave a mixture of old and new files. Rerun regeneration
and verify the resulting checkout before using it.

```sh
bash proofs/verify.sh --bless
bash proofs/verify.sh
```
