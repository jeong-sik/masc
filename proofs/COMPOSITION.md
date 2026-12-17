# Following a decision across suites

Pick a row below, open its theorem and check the hypotheses against the
OCaml code in the last column. The [suite registry](README.md#suites)
links each decision module to the generated OCaml pair and its callers.
The adapter supplies identities, snapshots and effect results. Extraction
produces the local decisions. The composition theorems are checked at
build time and produce no runtime module.

Run [the composition check](../docs/guides/ROCQ-VERIFICATION.md#check-which-suites-meet-in-one-theorem)
to reproduce the index. For example, to inspect every listed theorem
using both the Task lifecycle and queue transitions, run

```sh
jq -r '.cross_suite_proofs[] |
  select(.suites | contains(["task_lifecycle", "event_queue_transition"])) |
  .proof' artifacts/rocq/composition.json
```

Each row names one representative theorem. The report also includes
negative examples and indirect dependencies of the requested extraction targets. Check
`components` before inferring how far a chain goes. Two suites in the
same component can still have different identifiers, clocks and storage
transactions. An end-to-end property needs a theorem relating those values.

## Work, dispatch and delivery

| Decision suites | Witness | Product boundary |
| --- | --- | --- |
| `goal_phase`, `task_lifecycle` | [Membership.serialized_attachment](task_lifecycle/Composition.v) | Read the Goal, then the Task, then the index. Each lease must remain valid from its own read until publication. |
| `sandbox_profile`, `task_lifecycle` | [Capture.approved_producer](task_lifecycle/Composition.v) | Approval of the matching submission retains the producer and verification ID. The evidence tree is resolved again for review. |
| `tool_dispatch`, `task_lifecycle`, `sandbox_profile` | [SubmittedArtifact.projection](tool_dispatch/Composition.v) | Registered MCP dispatch passes the selected Task and the producer of its submission to review. A note cannot supply that producer. |
| `task_lifecycle`, `event_queue_transition` | [Approval.after_consumption](event_queue_transition/Composition.v) | The approval outbox rechecks the Task and the retained receipt after queue consumption. The storage operations can fail separately. |
| `keeper_fork`, `event_queue_transition` | [Handoff.after_consumption](keeper_fork/Composition.v) | [A lost response](keeper_fork/Composition.v) needs new confirmation. A delayed reply retains the original evidence through queue retirement. The producer checks the current revision inside the acknowledgement transaction. |
| `keeper_fork`, `event_queue_transition` | [Handoff.replacement_preserves_answer](keeper_fork/Composition.v) | A queue callback keeps every pending schedule arrival. It may consume an existing fork after recording its removal. It cannot restore a consumed result or change the answer. |
| `board_attention`, `event_queue_transition` | [Board.producer_retry_after_ack](event_queue_transition/Composition.v) | A trace reaches settlement through a retry after acknowledgement. [Board.one_admission_one_consumption](event_queue_transition/Composition.v) bounds admissions and consumption across the modeled histories. |
| `queue_operation`, `compact_cancellation`, `event_queue_transition` | [Cancellation.Retained.across_history](queue_operation/Composition.v) | An operator cancellation stays a replay or conflict from staging through later projections. The same Keeper and operation ID, no shadowing entries and separation of the supplied reasons are required. |
| `queue_operation`, `compact_cancellation`, `event_queue_transition` | [Cancellation.projected_retry](queue_operation/Composition.v) | For the same operation and finite snapshots, replay needs the exact snapshot, revision and reason. The address must characterize the fields and timestamps. The reason code and digest must distinguish reasons. |
| `keeper_working_context`, `event_queue_transition`, `queue_operation` | [Terminal.pocket_iff](queue_operation/Composition.v) | A retained schedule reference needs the same current generation and every member of its pocket must still be readable. |
| `keeper_working_context`, `event_queue_transition`, `task_lifecycle` | [Replay.queued_to_repair](keeper_working_context/Composition.v) | A captured rejection can become obsolete after resubmission. The working context pass checks the surviving sources of a mixed pocket. |
| `task_lifecycle`, `failure_progress` | [counted_rejections_within_the_first](failure_progress/Composition.v) | The verdict's backlog write reads the Task's rows and appends the new row under one lock. An approval writes no row. [the_rows_need_no_pass](failure_progress/Composition.v) shows that the rows give every rejection the same progress. |

## A Keeper turn

| Decision suites | Witness | Product boundary |
| --- | --- | --- |
| `keeper_cycle`, `keeper_state_machine`, `turn_fsm`, `turn_phase` | [Service.balanced_provider_service](keeper_cycle/Composition.v) | A served provider turn with a balanced tool trace has an owner and an answer. [Service.provider_service](keeper_cycle/Composition.v) also covers a prefix with open calls. |
| `event_queue_transition`, `keeper_cycle`, `queue_operation` | [Terminal.served_stays_closed](queue_operation/Composition.v) | Each scheduled member of a served batch has a receipt that blocks an ordinary repeat, across any number of archive and checkpoint attempts. An exact operation replay uses its receipt. |
| `event_queue_transition`, `keeper_cycle`, `queue_operation` | [Terminal.receiving_service_iff](queue_operation/Composition.v) | A fresh schedule ACK needs a chain of local receiving operations. [Terminal.distinct_receivers](queue_operation/Composition.v) rules out reusing one receipt across consecutive returns. A priority change can advance the revision while keeping the admission’s arrival. |
| `keeper_cycle`, `keeper_heartbeat` | [mixed_turn_uses_admitted_duty](keeper_cycle/Composition.v) | A reaction can carry a scheduled duty. The heartbeat uses the admitted channel and the observed service result when advancing the idle clock. |
| `keeper_scheduling`, `chat_operation_reducer`, `receipt_wait_state` | [Handoff.from_selection](keeper_scheduling/Composition.v) | The Owner permits a child to ask for work. The store checks the current queue again when claiming a row. |
| `agent_lifecycle`, `chat_operation_reducer`, `receipt_wait_state` | [Answer.release_and_queue](chat_operation_reducer/Composition.v) | The input response must belong to the pending Agent request. The installed response and the original operation determine which row can resume. |
| `receipt_wait_state`, `turn_fsm`, `turn_phase` | [Answer.parked](chat_operation_reducer/Composition.v) | Once the input wait commits, completing earlier receipts alone cannot resume the deferred turn. |
| `keeper_state_machine`, `turn_fsm`, `turn_phase` | [Provider.dispatch_iff](turn_phase/Composition.v) | The phase plan checks admission and the current turn route before provider dispatch. |
| `turn_fsm`, `turn_phase`, `runtime_standing` | [Return.provider_result](runtime_standing/Composition.v) | The selected candidate keeps its standing on a request for input. Otherwise the result updates the time boundary and latest success. The adapter supplies the outcome and observation time. |
| `curator_narrowing`, `runtime_standing` | [Curator.rest_exact](runtime_standing/Composition.v) | `rest_exact` checks the visited positions and vetoed candidates. [Curator.every_position](runtime_standing/Composition.v) extends this to the lane if the visits are a permutation of the eligible positions. |
| `row_facts`, `turn_fsm`, `turn_log` | [Returns.committed_return](row_facts/Composition.v) | A serialized successful append can record a failed attempt. The case contrasts a saved answer with an error before any save. An explicit checkpoint failure also rules out retirement in [Returns.save_rejected](row_facts/Composition.v). |
| `row_facts`, `turn_fsm` | [Receipt.settled_before_notification](row_facts/Composition.v) | With no pending writes, a current append at the end selects the new receipt at callback entry. An earlier-day receipt can publish its own link while a newer row stays selected. |
| `turn_log`, `writer_observation` | [Withdrawn.retry_is_the_request](writer_observation/Composition.v) | When a turn takes a rejected reply out of its history and asks again, and nothing was stored between the rejected request's history and that reply, the retry is composed from the history the rejected request was composed from, and the held window gives it the working state that request carried. The check compares the history and the working state only. The driver sends the retry with thinking off. [Withdrawn.retry_keeps_stored_context](writer_observation/Composition.v) covers the context rows a signed Anthropic reply keeps ahead of it: the retry's range ends with them. [Withdrawn.open_reply_is_not_summarized](writer_observation/Composition.v) shows the working state does not stand in for that reply while the read end lies within the closed messages. The front of the range is an input to this check. |

## Reading and writing memory

| Decision suites | Witness | Product boundary |
| --- | --- | --- |
| `turn_fsm`, `turn_log` | [Histories.paired_iff](turn_log/Composition.v) | The same interruption can cancel a pending run and close its own recorded opening. A replacement or a previous finish keeps the two permissions distinct. |
| `turn_log`, `turn_delivery`, `turn_reader` | [Example.second_reading](turn_delivery/Composition.v) | A worked history follows log entries through a reader cursor and a second collection. The surrounding lemmas describe the invariant over histories. |
| `turn_reader`, `librarian_width`, `turn_delivery` | [Legacy.records_iff](turn_delivery/Composition.v) | A lost legacy position must fail again before restart. Rechecking the declared bundle and cumulative bounds can withdraw the fault even at unchanged file length. |
| `turn_delivery`, `writer_recovery`, `writer_registry` | [Call.journaled_exactly_after_settle](writer_recovery/Composition.v) | For a joint collected result and completed call, with publication outside `Installed`, early collection gives `Unknown` and later collection gives `Journaled`. |
| `writer_progress`, `writer_questions`, `writer_registry` | [Confirmed.receipt_before_follow](writer_progress/Composition.v) | On the writer’s `settle` path a visible reply and a compatible earlier result preserve the answer. Before dispatch, recovery includes the pending follow-up. |
| `librarian_bottom`, `writer_questions` | [Callback.produced_iff](librarian_bottom/Composition.v) | A missing-content callback needs the live ticket, the original request and a complete, in-bounds offer with no head item. A solo read and a one-item range have different identities. `Librarian_question.make` inspects all units to distinguish an empty read from one with a readable later unit. `Callback.missing_head_is_not_empty` shows why counts alone cannot distinguish them. |
| `librarian_bottom`, `writer_progress` | [BottomAlarm.visible_sources](writer_progress/Composition.v) | When a stored refusal raises E4, each key in the judged declaration was issued and has one non-silent vote, possibly a replayed size. The reported level is an error. |
| `writer_recovery`, `writer_progress`, `writer_questions`, `librarian_bottom` | [AdoptedRead.withheld_identity](writer_progress/Composition.v) | For a range question made immediately on adoption, a declared key is omitted from the call list only for a matching snapshot confirmation, readable predecessor, question and cached size fact for that key. |
| `writer_questions`, `librarian_bottom`, `turn_delivery`, `writer_registry`, `writer_progress`, `writer_budget` | [ReadCommit.launch_after_read](writer_budget/Composition.v) | With a lane and no competing work, an admitted range reply can schedule consolidation only after the matching append and snapshot publication. The second measurement can discharge this request. |
| `writer_questions`, `librarian_bottom`, `turn_delivery`, `writer_registry`, `writer_progress`, `writer_budget`, `writer_recovery` | [ReadCommit.may_adopt_after_read](writer_budget/Composition.v) | In the same decision, once the store has accepted the plan for append, only a broken or conflicting journal after an admitted reply opens the adoption gate. The budget is relevant to the successful branch and cannot change this gate. |
| `librarian_width`, `writer_progress`, `writer_questions` | [JointInvariants.ImmediateChain.no_ask_loop_combined](writer_progress/Composition.v) | A valid immediate chain bounds the number of asks by its initial potential. Fresh external requests can start another chain. |
| `writer_observation`, `writer_recovery` | [JointInvariants.unmarked_read_is_checked_joint](writer_progress/Composition.v) | If the observations around the read follow legal paths and the middle state matches a trusted reachable ledger, the absence of a warning identifies the settled head and its bytes. |
| `writer_observation`, `writer_registry` | [Served.unmarked_request_still_waits](writer_observation/Composition.v) | A request that is in a live writer's mailbox at or after a reader's first sample is still waiting when that read ends unmarked. The loop clears the published interval before it runs an event it took, and a writer that ends stores its retirement before it wakes queued callers. [Served.answer_is_marked](writer_observation/Composition.v) states it on `first_answer`. [Lookup.unmarked_read_was_routed](writer_observation/Composition.v) relates the route and the sample of one table entry. |
| `writer_observation`, `writer_progress` | [AskReturn.taken_result_is_resolved_and_marked](writer_progress/Composition.v) | The result the loop takes for an ask is the one `Completion.resolve` sent for the outcome its worker handed over, and a read around that take is marked: the loop clears the published interval before it runs the event it took. The ask's worker is out, or its result waits in the mailbox, at or after the reader's first sample. [AskReturn.unmarked_read_holds_no_result](writer_progress/Composition.v) is the reader's side: an unmarked read holds no take. An `Interrupt` posts nothing, and [AskReturn.interrupt_alone_marks_nothing](writer_progress/Composition.v) is a run that ends on a reserved exception inside an unmarked read. [AskReturn.consume_must_close](writer_progress/Composition.v) is the unmarked read that a take which left the interval published would allow. |
| `row_facts`, `turn_fsm`, `turn_log`, `writer_budget` | [CommittedNotices.recorded_retirement_iff](writer_budget/Composition.v) | With a matching opening, ordinary save or failure before saving, the proof relates the completed close to a proposal at the same revision with room to advance. The driver attempts retirement before closing the log. [CommittedNotices.proposal_without_log](writer_budget/Composition.v) covers missing admission. |
| `turn_fsm`, `writer_budget` | [CommittedNotices.fresh_iff](writer_budget/Composition.v) | A current nonempty delivery permits a save exactly when the original turn and its receipt succeed and the next revision fits. [CommittedNotices.intervening_save](writer_budget/Composition.v) covers identical notices after a later write. |
| `writer_budget`, `writer_progress` | [Growth.committed_source](writer_budget/Composition.v) | A committed source can trigger a mailbox wake across handover. The store, threshold and ticket assumptions matter. |
| `memory_balance`, `writer_recovery` | [append_iff](memory_balance/Composition.v) | Applying the journal tail requires the next revision, a changed snapshot digest and the matching prior basis. |
| `memory_balance`, `memory_support` | [Inventory.rooted_loss](memory_support/Composition.v) | The inventory can trace a withdrawn premise to an observation under the closure and root assumptions. A matching count alone cannot certify that lineage. |

## Routing and observation

| Decision suites | Witness | Product boundary |
| --- | --- | --- |
| `event_queue_transition`, `patchbay_loop` | [PatchDelivery.allocated_iff](event_queue_transition/Composition.v) | For `dispatch_one`, `quorum` and the `route_owner` fallback, every new assignment requires evidence that omitted candidates have no prior delivery. [PatchDelivery.omitted_holder](event_queue_transition/Composition.v) follows a withheld delivery through a retained pass. |
| `patchbay_heard_at`, `patchbay_loop` | [Listening.task_or_verdict](patchbay_loop/Composition.v) | If the source group of this Task actor or verdict producer is uncertain, a matching cable with a possible recipient holds the submission until the source is known. A rejection by the filter or gate is final. |
| `patchbay_heard_at`, `patchbay_loop` | [Listening.double_count](patchbay_loop/Composition.v) | In a verdict's possible sending group, its producer cannot fill another group's last missing seat. [Listening.owner_wait](patchbay_loop/Composition.v) checks why one other member cannot replace a restricted owner. |
| `patchbay_heard_at`, `patchbay_loop` | [Listening.idle_conflict](patchbay_loop/Composition.v) | With only one unread declaration, the Task actor cannot be the sender and supply an idle Keeper of another group. [Listening.idle_repair](patchbay_loop/Composition.v) covers a second unread name. |
| `patchbay_heard_at`, `patchbay_loop` | [Listening.lost_directory](patchbay_loop/Composition.v) | A missing receiver directory preserves a matched Task through an uncertain source, an unread gate or a ready intake. [Listening.known_absence](patchbay_loop/Composition.v) checks a missing file inside a known directory. |
| `patchbay_heard_at`, `patchbay_loop` | [Listening.keep_assignment](patchbay_loop/Composition.v) | A feasible assignment of unread files to the idle groups and remaining seats survives the joint check. [Listening.idle_seat](patchbay_loop/Composition.v) contrasts one group and two. |
| `patchbay_heard_at`, `patchbay_loop` | [Routing.group_authority](patchbay_loop/Composition.v) | Given the same roster, a live group target without wake authority must be unrestricted and its group must be heard. |
| `patch_walk`, `patchbay_loop` | [ReturnPath.withheld_through_walk](patch_walk/Composition.v) | The loop reader follows a possible return through an action and a named Walk in its owning patch. The graph is an input to this check. |
| `runtime_concurrency`, `turn_fsm` | [TurnDrain.coverage_iff](runtime_concurrency/Composition.v) | A skipped poll leaves the retained tail for the last read. The final count is the sum of per-invocation waits. A complete manifest also requires zero lost events and unmatched returns. |
| `runtime_concurrency`, `server_state_product` | [Startup.readiness_barrier](runtime_concurrency/Composition.v) | Bootstrap consumes results for the current batch. Serving and completion of every required task have separate state. |
| `runtime_concurrency`, `verification_report` | [Observation.rebound_rejects_old_answer](verification_report/Composition.v) | When a recovery notice reaches the client, a response for the old ticket cannot restore freshness. Notification delivery is an assumption. |
