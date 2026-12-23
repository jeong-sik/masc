# Keeper turn log and Memory delivery

[RFC §21.4](../../docs/rfc/RFC-librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line.md#214-librarianturnlog)
defines the turn log contract. The tables below connect its safety properties,
counterexamples and reachable states to Rocq theorems and product code.

## How to verify

Run `bash proofs/verify.sh` at the repository root. The four decision
modules are extracted and compared byte for byte. [Composition.v](Composition.v)
imports their checked definitions to prove facts across the modules.
The integration theorems are checked in the same assumptions pass.
There is no runtime dependency on Rocq.

| Decision | Proof | Calls |
| --- | --- | --- |
| Name a range, close an opening, prepare a shrink, protect the unpublished suffix | [TurnLogLaws](../turn_log/TurnLogLaws.v) | [line writer](../../lib/keeper/keeper_turn_log_writer.ml), [reset](../../lib/keeper/keeper_turn_log_reset.ml), [purge](../../lib/keeper/keeper_checkpoint_purge.ml) |
| Bound the combined message count and each bundle interval | [LibrarianWidthLaws](../librarian_width/LibrarianWidthLaws.v) | [unread ranges](../../lib/librarian/librarian_unread.ml), [content](../../lib/librarian/librarian_unit_content.ml) |
| Resume a partial unit, check its partition, find the first root | [TurnReaderLaws](../turn_reader/TurnReaderLaws.v) | [reader](../../lib/librarian/librarian_unread.ml), [object roots](../../lib/keeper/keeper_unread_turn_bundles.ml) |
| Select the next input, pass a hole, restart, commit or reconcile | [TurnDeliveryLaws](TurnDeliveryLaws.v) | [question units](../../lib/librarian/librarian_question_units.ml), [restart](../../lib/librarian/librarian_unread.ml), [store](../../lib/librarian/librarian_store.ml) |

## Legacy partial positions

`Librarian_unread.checked_past` rejects negative inputs and calls the
extracted traversal. `checked_past_exact` bounds both the cumulative end
and every skip plus take, including slices after the cursor.
`checked_past_split` justifies checking unattributed slices and then
owned slices without joining the lists.

`Legacy.resumes_iff` covers a decoded line at a legacy cursor. It assumes
accurate file flags from the ranges before history suppression. Without a reset,
exactly one store may be nonempty and it must contain the saved coordinate.
After a reset the matching store may be one of several. For a checkpoint item, `Legacy.checkpoint_pending`
shows that either attribution keeps the declared unit pending. Failure
to resume keeps all roots (`Legacy.keep_roots`).

`Legacy.records_iff` follows the position fault through recovery, a new
scan and the final prefix and extent check. Both scans reach the same
legacy item. Their slices and file flags may differ. `Legacy.same_length_repair`
shows why reusing the first diagnosis would wrongly allow a restart.
`test_librarian_unit_content` rewrites a later slice without changing
file size and retries the original evidence. This checks declarations.
It does not require a bundle of that size to exist.

## Safety properties

| Operation | Checked claims |
| --- | --- |
| Append and close | Typed phases, `order_exact`, `only_written_order`, `own_exact`, `monotone_no_reset`, `Ledger.no_silent_skip`, `no_skip_of_head_message`, `every_closed_in_one_unit`, `Ledger.no_open_lost`, `head_holds_each_once` and the transition property `shrink_only_named_paths` |
| `purge` | `Ledger.purge_only_rewrites_named`, `Origin.purge_split`, `published_slices`, `first_named_as_written`, `unread_readable` and `handoff_preserved` |
| `stop-removes-session` | `stop_must_report`, `stop_accounted`, `Example.repeated_stops`, `Coverage.unknown_recorded` |
| `file-replaced` | `undelivered_readable`, `Collector.positive_start`, `cut_or_replaced_found`, `replacement_accounts_for_debt` |
| `named-once` | `Ledger.no_double_name`, `Coverage.no_double_read`, `deliveries_bounded` and `no_unexplained_repetition` |
| `store-start` | `store_start_safe`, `finish_same_file`, `Example.rolling_files`, `joint_invariant` and `quiet_covers_closed` |
| `history-clear` | `a_question_stops_at_the_clear`, `the_work_is_of_what_follows_the_clear`, `no_cleared_work_is_handed_on`, `only_cleared_text_is_dropped`, `skip_past_a_clear_drops_the_work` |

For all read paths, `Coverage.passed_accounted` partitions the ordered
input into recorded occurrences and outstanding duties. `items_recorded`,
`unknown_recorded`, `skip_recorded`, `damage_recorded` and
`quiet_means_read` distinguish missing content, an unknown span, an
operator action and loss at restart. `confirmed_skip` and
`skip_only_rejected_line` bind the requested row to its digest and the
writer's tail. `can_go_on` classifies the next action on a nonempty
window or a lost position. `finite_suffix` shows how a finite suffix can
drain given feasible offers and enough journal numbers. The host must
supply an admissible batch, including all its missing parts, valid effects
and cursor, and successful storage. A writer blocked at the same damaged
line needs repair. Exhaustion of the sequence counter also prevents progress.

## Negative controls

| Fault | Counterexample with the previous rule |
| --- | --- |
| `no-close-before-reset` | `Cases.no_close_before_reset` loses an open occurrence |
| `own-after-reset` | `Cases.own_after_reset` admits a previously closed occurrence |
| `purge-above-mark` | `Origin.purge_above_mark` mutates an unpublished closed occurrence |
| `purge-open` | `Origin.purge_open` mutates an open occurrence |
| `remove-session-no-line` | `Cases.remove_session_no_line` and `Example.no_unreported_stop` leave no record |
| `stop-line-deduped` | `Cases.stop_line_deduped` and `Example.repeated_stops` show the new loss hidden by identical marks |
| `sweep-head-only` | `Collector.head_only_loses_unread` loses the retired head's bundle |
| `sweep-offset-unchecked` | `Collector.unchecked_offset_loses_unread` applies another file's cursor |
| `withdrawn-by-count` | `Cases.withdrawn_by_count` confuses regrowth with failed replacement |
| `work-outlives-clear` | `kept_work_outlives_its_clear` hands the next request text of the conversation the operator cleared |
| `work-outlives-restart` | `work_kept_over_a_restart_is_of_the_last_reading` keeps what an earlier reading made, though the log may have lost the clear that ended it |

## Reachable executions

| Witness | Constructive example |
| --- | --- |
| `covered-rests` | `Example.covered_rests_at_after` keeps the reset's after-mark while the next turn has saved |
| `held-owned` | `Cases.held_owned` closes an occurrence held at admission |
| `reset-closed-open` | `Cases.reset_closes_open` closes before the reset line |
| `second-reading` | `Example.second_reading` delivers the replay after a failed clear, followed by the new message |
| `start-step-closed-open` | `Cases.process_start_closed_open` closes a dead turn |
| `stop-line-skip` | `Example.stop_line_skip` records the gap left by removal |
| `store-start-in-turn` | `Cases.store_start_during_turn` keeps the ticket but rejects its close in the new log |
| `sweep-every-line` | `Collector.all_after_damage` keeps the earlier rows on a lost partial position |
| `sweep-stopped` | `Collector.stopped_on_bad_line` leaves even unrelated objects in place |

## Boundaries

The proofs use projections. An occurrence is a distinct input, even when
its bytes equal those of another. The producer and delivery ledgers share
the order of decoded checkpoint occurrences. Gaps and resets carry the
closed-message component of a mark. File replacement begins with an empty
log after its start row. The loss of previously closed, unpublished content
is tied to that baseline and the replacement receipt. A replay in the same
file is handled by `replay_needs_earlier_delivery`. Unread objects must
exist when the sweep starts. Removing a session can instead make them
missing. The object store, lock and filesystem are assumptions of the
proofs. See [the recovery guide](../../docs/guides/KEEPER-MEMORY-RECOVERY.md)
for partial positions and restart behavior.

An operator can replace bytes without changing any recorded identity,
length or coordinates. A digest binds a partial unit to its declared
partition, subject to collision resistance. Neither a whole position nor
a legacy position detects every manual edit. Power loss, arbitrary system
call interleavings and physical corruption are outside the pure state
machines. The OCaml tests exercise the adapters and selected failures.
