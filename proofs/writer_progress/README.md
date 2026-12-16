# Keeper memory writer state machine and composition

This guide links writer decisions to their Rocq proofs and OCaml callers.
It separates the safety and progress properties from counterexamples and
reachable states. Each counterexample identifies the rule it would break.

## How to verify

Run `bash proofs/verify.sh` at the repository root. Each decision suite
is compiled, checked for zero forbidden tokens and closed assumptions,
extracted to zero-dependency OCaml, compiled under MASC's strict warning
flags, and compared byte for byte against the committed files under `lib/`.
[Composition.v](Composition.v) imports the eight checked Librarian suites
in registry order to prove cross-suite invariants, weak-fairness liveness,
operator-act ticket coupling, and the remaining negative/reachability
controls in the same assumptions pass. There is no runtime dependency on
Rocq.

| Decision area | Proof | Wired OCaml callers |
| --- | --- | --- |
| Registry table, `ensure`, mailbox retirement and queued writes | [WriterRegistryLaws](../writer_registry/WriterRegistryLaws.v) | [writers](../../lib/librarian/librarian_writers.ml), [writer](../../lib/librarian/librarian_writer.ml), [store](../../lib/librarian/librarian_store.ml), [machine](../../lib/librarian/librarian_machine.ml), [validation](../../lib/keeper/keeper_tool_memory_validation.ml) |
| Boot, snapshot adoption, journal chain and crash recovery | [WriterRecoveryLaws](../writer_recovery/WriterRecoveryLaws.v) + [Composition](../writer_recovery/Composition.v) | [store](../../lib/librarian/librarian_store.ml), [log store](../../lib/librarian/librarian_log_store.ml), [machine](../../lib/librarian/librarian_machine.ml) |
| Ask tickets, fiber ownership, withdrawals, room refusal and settlement | [WriterQuestionLaws](../writer_questions/WriterQuestionLaws.v) | [machine](../../lib/librarian/librarian_machine.ml), [plan](../../lib/librarian/librarian_plan.ml) |
| Width narrowing and refusal memory | [LibrarianWidthLaws](../librarian_width/LibrarianWidthLaws.v) | [width](../../lib/librarian/librarian_width.ml) |
| Head-item bottom judgment, size evidence and E4 rule | [LibrarianBottomLaws](../librarian_bottom/LibrarianBottomLaws.v) | [bottom](../../lib/librarian/librarian_bottom.ml), [ask](../../lib/librarian/librarian_ask.ml), [machine](../../lib/librarian/librarian_machine.ml), [level](../../lib/librarian/librarian_level.ml) |
| Turn delivery, coverage accounting, skip and restart | [TurnDeliveryLaws](../turn_delivery/TurnDeliveryLaws.v) + [Composition](../turn_delivery/Composition.v) | [question units](../../lib/librarian/librarian_question_units.ml), [unread](../../lib/librarian/librarian_unread.ml), [store](../../lib/librarian/librarian_store.ml) |
| Read-window marking, archive coverage and non-blocking turns | [WriterObservationLaws](../writer_observation/WriterObservationLaws.v) | [observation](../../lib/keeper/keeper_memory_observation.ml), [archive](../../lib/librarian/librarian_archive.ml), [inventory](../../lib/workspace_memory/workspace_memory_inventory.ml), [covered point](../../lib/keeper/keeper_covered_point.ml), [request start](../../lib/keeper/keeper_request_start.ml), [turn driver](../../lib/keeper/keeper_turn_driver_try_provider.ml) |
| Alarms (E1–E5, W1–W3), pulse, completion, lane redirects, head history and composition | [WriterProgressLaws](WriterProgressLaws.v) + [Composition](Composition.v) | [level](../../lib/librarian/librarian_level.ml), [machine](../../lib/librarian/librarian_machine.ml), [writer](../../lib/librarian/librarian_writer.ml), [pending molt lattice](../../lib/librarian/pending_molt_lattice.ml) |

## From adoption to the next read

`AdoptedRead.withheld_identity` follows a stopped writer through
[`Librarian_store.adopt`](../../lib/librarian/librarian_store.ml),
[`Librarian_machine.adopt`](../../lib/librarian/librarian_machine.ml)
and the read selected by `fiber_change`. The snapshot digest must match
the operator's observation and the post-sync sample. The journal tip
has a separate identity given by its end offset and last row digest.
A replacement of the same length can require a fresh read.

The theorem concerns the keys passed to [`Librarian_ask.to_call`](../../lib/librarian/librarian_ask.ml)
on each side of the lane, before filtering resolved targets by id.
It assumes faithful equality checks and the supplied storage outcomes.
The read must be selected immediately on adoption and reach a `Made`
question with Memory. The generated question id is an input. Earlier
failures, `Nothing_readable`, solo reads and reads following a higher-priority
room request are outside this claim. The call list does not guarantee
a provider call or a successful answer.
`AdoptedRead.previous_answer_late` assumes the new ticket differs from
a previous ticket, independently of the displayed number.

## An ask's result and the reader's window

`AskReturn.unmarked_read_holds_no_result` joins one ask of
[the writer](../../lib/librarian/librarian_writer.ml) to the window a
reader samples around its read. The worker fiber passes its outcome to
`Completion.resolve` inside a race with the ask's cancel. A sent result
that wins the race goes into the mailbox, and the loop clears the
published interval before it runs the event it took. The
theorems cover an ask whose worker is out, or whose result waits in the
mailbox, at or after the reader's first sample. An unmarked read then
holds no take: the loop has not taken this ask's result inside it.

`AskReturn.taken_result_is_resolved_and_marked` adds that a taken
result is the one that `resolve` sent for the outcome this worker
handed it, and that the read around the take is marked.
`AskReturn.interrupt_is_never_taken` covers `Interrupt`: it puts
nothing in the mailbox, so the loop takes no result of that ask.
`AskReturn.interrupt_alone_marks_nothing` is a run in which a reserved
exception ends the ask and the read around it carries no mark. The
writer cancels an ask alone or to start another. When the cancel wins
the race in `start`, the ticket leaves through `Detach`, the worker
raises the cancellation it was sent, `resolve` answers `Interrupt`, and
the race absorbs the exception while the writer goes on. Any other
reserved exception fails the writer's switch. The writer then ends and
stores its retirement, which is the mark a reader sees.

`AskReturn.consume_must_close` is the run that a loop which left the
interval published at the take would allow: a posted result runs inside
a read that nothing marks. `AskReturn.returned_behind_an_event` is a
reachable run with one earlier event in the mailbox, and
`AskReturn.taken_from_an_earlier_post` starts from a result that
already waited at the reader's first sample.

That the take closes the window is an assumption about the loop. The
theorems give no bound on when the loop takes a result. An ask whose
cancel won the race, or whose writer shuts down, leaves through
`Detach` with nothing taken, so these theorems claim no mark for it.
The race drops a result that `resolve` sent after the cancel won.

## Safety and progress

| Decision area | Checked claims |
| --- | --- |
| Lifecycle | Registry and retirement (`WriterRegistryLaws.Table.one_live_writer`, `Table.release_safe`, `Table.no_reopening_after_release`, `Mailbox.registered_rejects_retire`, `Mailbox.refused_retired_only_after_unregister`, `Mailbox.stable_member`), read-window and non-blocking turns (`WriterObservationLaws.Window.unmarked_read_is_checked`, `Window.booting_read_flagged`, `Window.missing_writer_marked`, `Window.same_bytes_new_writer`, `Turn.keeper_never_waits`, `Turn.all_requests_run`, `Turn.no_writer_event_required`), journal chain and snapshot lag (`WriterRecoveryLaws.Ledger.chain_all`, `Ledger.snapshot_lag`, `Ledger.running_has_line`), alarms (`WriterProgressLaws.no_silent_park`, `parked_level`, `stop_and_bottom`, `fault_visible`, `e4_only_on_current`, `e5_only_on_current`, `Head.e3_on_head_line`, `Head.e4_on_head_line`), and joint invariants (`Composition.JointInvariants.booting_read_flagged_joint`, `unmarked_read_is_checked_joint`, `table_new_writer_commits`) |
| `asks` | Single-active ticket and fiber coupling (`WriterQuestionLaws.Session.answer_at_most_once`, `Session.answer_only_when_current`, `Session.late_dropped`, `follows_owner`, `unchanged_fiber`, `Withdrawal.no_undo_retract`, `Settlement.written_ids_are_clear`, `Refusal.chunks_now`, `Refusal.no_second_split`), width/bottom narrowing (`LibrarianWidthLaws.strictly_shorter`, `reference_trace`, `LibrarianBottomLaws.descends_only`, `bottom_only_when_all_sized`, `fresh_and_capable`, `e4_exact`), completion and head history (`WriterProgressLaws.Completion.every_ask_ends`, `Advance.no_empty_loop`, `Advance.strictly_fewer`, `LaneChange.foreign_lane_once_per_change`, `Head.no_stale_head`, `Head.explicit_reset`, `alone_after_input`, `pulse_keeps_e4`), operator acts (`Composition.OperatorAct.refused_act_keeps_ticket`, `accepted_act_rotates_and_advances`), and combined `NoAskLoop` bound (`Composition.JointInvariants.ImmediateChain.no_ask_loop_combined`, `no_ask_loop_initial_bound`) |
| `declaration` | Declaration changes across verdicts, round-trips and foreign-lane redirects (`LibrarianBottomLaws.e4_exact`, `e4_ends_on_change`, `descends_only`, `history_of_head`, `request_suppression_is_grounded`, `WriterProgressLaws.LaneChange.no_rest_on_foreign`, `LaneChange.preserved`, `LaneChange.foreign_lane_once_per_change`, `LaneChange.repeat_declaration`, `e4_only_on_current`, `pulse_keeps_e4`, `Schedule.issued_on_current`, `Schedule.no_lapsed_growth`, `Composition.JointInvariants.ImmediateChain.no_ask_loop_combined`) |
| `boot` | Boot, unreadable tails, crash recovery and adoption (`WriterRecoveryLaws.Opening.first_boot`, `Opening.restore_tail`, `Opening.lost_tail`, `Opening.adopt_only_in_two_stops`, `Ledger.only_started_while_booting`, `Ledger.only_adopt_while_stopped`, `Ledger.adopt_after_loss`, `Ledger.chain_all`, `Ledger.snapshot_lag`, `Ledger.running_has_line`, `WriterProgressLaws.before_start`, `Head.adoption_head`, `Head.discarded_no_adoption`, `Composition.JointInvariants.booting_read_flagged_joint`, `passed_accounted_joint`) |
| `turnlog` | Turn-log defects, unknown gaps, rejected rows and skips (`TurnDeliveryLaws.Coverage.passed_accounted`, `Coverage.items_recorded`, `Coverage.unknown_recorded`, `Coverage.damage_recorded`, `Coverage.confirmed_skip`, `Coverage.no_bad_skip`, `Coverage.no_truncated_skip`, `no_backwards`, `whole_progress`, `disjoint_skips`, `Composition.OperatorAct.accepted_act_rotates_and_advances`, `Composition.JointInvariants.passed_accounted_joint`) |
| `live` | All four liveness properties: `RegisteredHasWriter` (`WriterRegistryLaws.Pulse.registered_has_writer`), `QueuedWriteEnds` (`WriterRegistryLaws.Mailbox.queued_write_ends`), `EveryAskEnds` (`WriterProgressLaws.Completion.every_ask_ends`), and `ReadsAllOnceRunning` (`Composition.Drain.reads_all_once_running` over the Running cycle with weak fairness on `Unhold`, `Pulse_resting`, `Pulse_idle`, `Worker_complete` and `Service`, paired with non-vacuity witness `Drain.drain_trace_nonvacuous`, lost-hint starvation control `Drain.lost_hint_without_pulse_starves`, and `WriterProgressLaws.Pulse.idle_observed`) |
| `restart` | Turn-log replacement, cut positions and `Restart_reading` (`TurnDeliveryLaws.distinct_files`, `lost_at_cursor`, `restored_before_restart`, `on_restart`, `Coverage.cut_or_replaced_found`, `Coverage.skip_recorded`, `Coverage.no_stale_restart`, `Coverage.passed_accounted`, `Composition.OperatorAct.accepted_act_rotates_and_advances`) |

## Negative controls (18)

| Faulty rule | Counterexample with the buggy rule |
| --- | --- |
| `adopt-at-end` | `Composition.Controls.adopt_at_end_control` (with `WriterRecoveryLaws.Opening.lost_tail`, `Ledger.adopt_after_loss`) violates `Coverage.accounted` when adoption starts at the end of the turn log |
| `apply-stale-answer` | `Composition.Controls.apply_stale_answer_control` (with `WriterQuestionLaws.Session.answer_only_when_current`, `Session.late_dropped`) commits ticket 1 while ticket 2 is active |
| `e4-reads-any-one-item-end` | `Composition.Controls.e4_reads_any_one_item_end_control` (with `WriterProgressLaws.alone_after_input`, `LibrarianBottomLaws.Controls.reaches_alone`) wrongly lights E4 while asking alone |
| `e4-reads-no-lane` | `Composition.Controls.e4_reads_no_lane_control` (with `WriterProgressLaws.e4_only_on_current`, `LibrarianBottomLaws.e4_exact`) lights E4 after the declared lane moved |
| `e4-reads-the-end-of-a-skipped-item` | `Composition.Controls.e4_reads_end_of_skipped_item_control` (with `WriterProgressLaws.Head.e4_on_head_line`, `LibrarianBottomLaws.Controls.reaches_size_skip`) lights E4 after a size skip moved the head |
| `e4-reads-the-state` | `Composition.Controls.e4_reads_the_state_control` (with `WriterProgressLaws.pulse_keeps_e4`) drops E4 when a pulse transitions `Resting -> Asking` |
| `ensure-ignores-registry` | `WriterRegistryLaws.Table.ensure_any`, `Table.stale_reservation` and `registered_before_start` show reserving without checking membership violates unregistered exclusion |
| `ensure-in-two-steps` | `WriterRegistryLaws.Table.ensure_two_steps` and `Table.one_live_writer` show split lookup/insert overwrites a live writer |
| `launcher-makes-writer` | `Composition.Controls.launcher_makes_writer_control` (with `WriterRegistryLaws.registered_write_has_route`) returns `Unavailable` for a registered Keeper when no live writer exists |
| `launcher-makes-writer-live` | `Composition.Controls.launcher_makes_writer_live_control` exhibits an infinite trace that is weakly fair under the buggy `launcher_step` relation yet never satisfies `WriterRegistryLaws.Pulse.served` |
| `position-first` | `Composition.Controls.position_first_control` (with `pos_first_step` over `Init -> Store -> LostWrite -> Crash -> Restart -> Reuse_tip`, `WriterRecoveryLaws.Ledger.running_has_line`, `Ledger.stable_cursor`) persists `pf_dpos = 1` before `LostWrite` and wakes past the recovered `Started` tip (`cursor = 0`) |
| `read-unmarked-without-writer` | `Composition.Controls.read_unmarked_without_writer_control` (with `WriterObservationLaws.Window.missing_writer_marked`, `Composition.JointInvariants.unmarked_read_is_checked_joint`, `WriterRecoveryLaws.Ledger.snapshot_lag`) omits the read mark when a writer is `Gone` with a lagging snapshot |
| `refused-act-cancels` | `Composition.OperatorAct.refused_act_cancels_mutant` (with `refused_act_keeps_ticket`) cancels an active ask on a refused operator act, breaking `asking_has_an_ask` |
| `retire-ignores-registry` | `Composition.Controls.retire_ignores_registry_control` (with `buggy_retire_step` vs `WriterRegistryLaws.Mailbox.registered_rejects_retire`, `Mailbox.refused_retired_only_after_unregister`, `Mailbox.stable_member`) retires a still-registered Keeper (`Waiting Running [Retire] -> Looking -> Done Refused` under `registered = true`) |
| `skip-keeps-ask` | `Composition.OperatorAct.skip_keeps_ask_mutant` (with `accepted_act_rotates_and_advances`) keeps the pre-skip ticket active after `Skip_item`, leaving its stale answer incompatible with `TurnDeliveryLaws.progression` |
| `skip-keeps-last` | `WriterProgressLaws.Head.skip_must_clear`, `Head.no_stale_head` and `Head.explicit_reset` show carrying a prior read fault across `Skip_line` leaves stale E3 on the next head |
| `split-by-turn-lines` | `Composition.Controls.split_by_turn_lines_control` (with `WriterRecoveryLaws.Opening.first_boot`, `TurnDeliveryLaws.Coverage.passed_accounted`) treats existing turn lines without a journal as a lost journal and leaves unread items unaccounted |
| `undo-a-retract` | `WriterQuestionLaws.Withdrawal.forgotten_retraction` and `Withdrawal.no_undo_retract` show ignoring intervening retractions restores a retracted fact |

## Reachable executions (6)

| State | Constructive witness |
| --- | --- |
| `restart` | `TurnDeliveryLaws.Coverage.replaced_file`, `Coverage.recovered_file` and `Composition.OperatorAct.accepted_act_rotates_and_advances` witness a `Restart_reading` commit |
| `retire-waits-for-boot` | `WriterRegistryLaws.Mailbox.boot_witnesses` (with `Mailbox.retire_waits`, `Mailbox.boot_blocks_service`) witnesses a `Retire` queued in the mailbox during boot |
| `second-reading-after-adopt` | `Composition.Controls.second_reading_after_adopt_witness` constructs a joined `Ledger` + `Coverage` trace `Started -> Read -> Corrupt -> Lost -> AdoptStart(0) -> Read` |
| `turn-while-booting` | `WriterObservationLaws.Turn.boot_and_stop` and `Turn.all_requests_run` witness turns closing and running without waiting while a writer is booting or stopped |
| `write-by-a-new-writer` | `Composition.Controls.write_by_a_new_writer_witness` (via `Composition.JointInvariants.table_new_writer_commits`) constructs a joined `Table` + `Mailbox` trace where writer 1 retires, the Keeper re-registers, and writer 2 boots and commits |
| `write-waited-for-boot` | `WriterRegistryLaws.Mailbox.boot_witnesses` (with `Mailbox.queued_write_ends`) witnesses a write queued during boot and committed after boot settles |

## Trust boundaries and unmodeled scope

The proofs compose pure state-machine projections over unbounded natural
numbers, arbitrary finite schedules, and abstract identities. The following
boundaries lie outside the Rocq kernel and remain the responsibility of the
OCaml adapters and runtime test suites:

- **Turn-log line-writer stop (`Turn_log_stopped_on_line`)**. When the
  turn-log writer blocks on an unreadable row, the OCaml machine and
  turn-delivery tests check that `Skip_line` is refused. The writer trace
  assumes the line writer can proceed.
- **Unextracted guard lines and adapter wiring**: one-line guards around
  extracted functions (such as `Librarian_machine.ml` calling
  `Librarian_question_laws`, `Librarian_progress_laws`, `Librarian_bottom_laws`,
  and `Librarian_delivery_laws`, or `Keeper_memory_writers` binding a writer
  incarnation before secondary reads) rely on OCaml type checking and the
  librarian/writer test suites.
- **Retirement and handoff**. [Handoff](WriterProgressLaws.v) models
  atomic offer, take, seal and seed. [Takeover](Composition.v) composes
  those decisions with the table releasing its file lock and reserving a
  successor. The linearization point for concurrent senders is a successful
  compare-and-set. The exclusive consumer seals after draining its last
  event and releasing its lock. Failed startup seals without ever draining.
  Unissued work includes pending reasons and the coalesced mailbox. A
  launched question and its category cursor belong to the old owner.
  Before the fiber change completes, `Dispatch.pending` recovers the
  previous, taken and newly published reasons. After the change it keeps
  the published reasons alone, including on observer interruption.
  `Confirmed` combines this rule with ticket identity and first-answer
  priority. A full molt ticket retains the batch that produced it. Only a
  new attempt can contribute its batch to recovery before dispatch. The
  published write or operator answer is settled before starting any new
  fiber. Dispatch records a fiber start and makes no claim about a remote
  provider receiving or finishing a question.
  A sealed mailbox rejects late sends, which the table retries. When a
  registration check raises, delivery requires another successful lookup.
  Completed removal, table shutdown and process exit end this in-memory
  obligation. The real owner/rejoin and failed-reservation schedules run in
  [writer asks](../../test/test_librarian_writer_asks.ml) and
  [the registry](../../test/test_librarian_writers.ml).
- **Liveness assumptions**: `Composition.Drain.reads_all_once_running`
  assumes the writer stays `Running` from some time onward with a declared
  lane and no permanent
  `Refused_at_bottom` or unrecoverable turn-log fault, finite turn arrivals,
  finite `Hold` events, finite width refusals and transient rests, and weak
  fairness of `Unhold`, `Pulse_resting`, `Pulse_idle`, `Worker_complete`, and
  mailbox `Service`. It proves eventual arrival and stability in
  `Idle /\ unread = 0`, not a wall-clock bound or termination of an
  unresponsive remote LLM provider.
- **System and I/O assumptions**: POSIX file locking, `fsync` durability,
  collision-free SHA-256 digests, Eio fiber scheduling, and single-host
  process isolation are assumptions of the pure models.
