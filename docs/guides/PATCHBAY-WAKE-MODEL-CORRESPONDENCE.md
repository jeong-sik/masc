# Patchbay wake decision model

`proofs/patchbay_wake/PatchbayWakeLaws.v` proves the Sample & Hold wake decision
of one patch cable in Rocq (Coq 8.20.1). The decision comes from
[RFC-a-patch-cable-connects-named-jacks-across-modules.md](../rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md)
§6.2; [RFC-patchbay-stages-first-class-modules-across-bays.md](../rfc/RFC-patchbay-stages-first-class-modules-across-bays.md)
§7.14 records the proof and the engine's duties. The decision table is extracted to
`lib/patchbay_stage/patchbay_wake_laws.{ml,mli}`. The engine calls the extracted
`decide` with the cable's wake mode, target kind, `pending=false` and a
`hold` derived from the actual input. For an active Keeper wake with causes,
`all_roots_returned` checks each original event and revision against visits
to this recipient through this cable. For a subject revision, the engine
consults the value retained for that subject or Goal phase. The announcement
flag comes from the persisted record of the last announced value.
[Engine decision](../../lib/patchbay/patchbay_engine.ml)

The trace model below describes one slot. The engine persists each selected
input and its delivery obligation. When multiple cables select the same
Keeper for one occurrence, its receipt retains every cable. Independent Task
occurrences remain independently readable. An unrelated turn cannot consume
these inputs. The correspondence for this handoff is exercised through
the real queue and scheduler.
[Scheduler and queue cases](../../test/test_schedule_consumer_dispatch.ml)

## Active-turn notification

A patch owner can set `wake = "steer"` on a named add-on output connected
directly to a Keeper inbox. Group fanout, wildcard outputs, action completions,
utilities and schedules cannot select this mode. Keep `now` for normal work.

```toml
[[cables]]
id = "return"
from = "addon:show/live.out.return"
to = "keeper:host.in.inbox"
wake = "steer"
```

The routing engine and the extracted table share the four-constructor
`Patchbay_wake_laws.wake_mode` type. Both `Wake_steer` and `Wake_now` go
through the table unchanged. For the same target, starting state and
sequence of arrivals and turn starts, they yield the same decisions and
final hold state. A steering cue remains available for delivery. When
multiple cables match one occurrence at one Keeper, the strongest mode wins
in the order `steer`, `now`, `at_tick`, `carry`. Within one group the extracted
`Selection.order` keeps the first maximum in the engine's effect order.
`Selection.combine` records all other cables and keeps the active ones
separately. A passive carry does not add a causal visit. The engine groups
effects by Keeper and event, merges payload references and causes, removes
the primary from the secondaries and sorts distinct cable references. Existing receipts omit the optional `steer` field.

`Delivery.plan` freezes the due time once. `Delivery.replay` checks the
outbox entry before saving it, when decoding it and again before the Keeper
handoff. The clock values must be finite. Each mode has its own contract.

| Mode | Stored deadline | Handoff |
|---|---|---|
| `steer` | Equal to the plan time | Schedule with a cue if the original direct output, committed event and Keeper match |
| `now` | Equal to the plan time | Schedule without a cue |
| `at_tick` | At or after the plan time | Schedule without a cue. A disabled tick yields the plan time |
| `carry` | Absent | Store a passive receipt. No active contributors are possible |

Existing non-steering rows without jacks remain readable. An inconsistent
pending delivery makes the state unreadable and the runtime leaves the file
in place. Restore the original checkpoint from a consistent copy before
retrying. Recomputing a deadline can change the schedule identity. Tick
settings at the time of selection are not persisted. The proof checks the
lower bound and never infers which historical tick setting produced a row.
The scheduler separately owns the occurrence of a schedule input and reuses
its frozen routing decision. The selected time must still be at or after
that occurrence's original deadline, even if intake ran late. When creating
a schedule, Patchbay checks both times against the scheduler's Unix seconds
range. Existing finite outbox rows remain decodable under the timing rules
above. The v3 checkpoint writer emits compact JSON and rejects non-finite
numbers before replacing the previous file, including for deferred inputs.
An older pending source can have a finite observation that cannot produce
a valid schedule. Even a valid observation at the scheduler's upper bound
can have an unrepresentable next tick. In either case the drainer keeps the
original source, reports the held routing input and continues with independent
work. Dependent Task and turn inputs retain their ordering constraints.

Steering adds immediate queue priority and a cue on the system-issued receipt.
[Schedule intake](../../lib/keeper/keeper_schedule_input.ml) and
[cable history](../../lib/graphql_patchbay_cable_wakes.ml) use the same
receipt check. A system request by a system actor must name the primary
cable. A cue must belong to the one-shot schedule for that Keeper, cable,
event and due second. The exact request and due times must also match.
A conflicting system receipt is rejected. External requests receive no cable
attribution. A legacy system request without a receipt can still be found
by its requester ID if it has no edit timestamp or prior instance. A
replacement definition can retain the old requester without retaining
any cable evidence.

[Pending wakes](../../lib/graphql_patchbay_queued_wakes.ml) are filtered to
the Keeper and current schedule instance for a system wake. A legacy entry
can match only a queue row without a receipt. An issued entry needs the same
receipt, due time and payload digest. Both IDs must also match the occurrence
computed from the schedule. A row with an internally consistent but
different deadline or payload cannot move the displayed arrival earlier.
An existing recurring schedule routed through Patchbay uses its per-occurrence
dispatch history, including outstanding rows from earlier instances.

[Queue selection](../../lib/keeper/keeper_arrived_stimuli.ml) verifies both
the post ID and the occurrence ID against the runner's computation over the
schedule instance, schedule ID, deadline and payload digest. A missing ID,
a stale digest, a missing cue marker or a lower priority leaves the scheduled
work as a follow-up. The running turn uses one decision for priority, the
preview text and whether it can use the observed admission time. This does
not change the queue row or its acknowledgement. The identity comparison
assumes that the queue preserved the admitted receipt and payload digest.
It cannot authenticate a rewritten queue or reconstruct the original payload.
[Queue cases](../../test/test_keeper_arrived_stimuli.ml) and
[runtime cases](../../test/test_patchbay_runtime.ml) exercise those adapters.

An active Keeper sees which add-on and output need attention at the next tool
boundary that can carry a result. For official clients this requires a
MASC dynamic tool with room to append the cue. Native client tools and
terminal responses have no such attachment point. On a direct webhook the
cue includes its event ID for `masc_lane_evidence`. Evidence access remains
grant-checked. The cue carries no webhook body. Read the current state before
acting, since the caller may already have returned or the item may have
expired. The cue does not cancel inference, take the floor, acknowledge work,
or guarantee execution by a deadline. A pending row still needs the normal
queue acknowledgement. An operator-created schedule cannot confer steering
by copying the priority or receipt. To turn this off on future events, restore
`wake = "now"`. Upgrade all readers before enabling it, as older readers
reject the new mode and receipt field. Keep a compatible reader even after
the queue drains. Retained acknowledgements and schedule history may still
contain the new field. Returning to an older reader requires a verified state
migration or restoring a matching backup.

## Extracted decision

| OCaml value | Meaning |
| --- | --- |
| `decide w t pending hold` | The decision for one envelope reaching one cable. `t` is `Turn_bearing` for `Mod_keeper`/`Mod_group` and `Turnless` for `Mod_addon`/`Mod_fusion`. |
| `Deliver` | Send the envelope and store its comparison value. |
| `Coalesce` | A wake was delivered from this slot and no turn of a woken Keeper has started since. Send no new wake, announce nothing, keep the stored value. |
| `Block_announce` | Blocked. Emit `Patch_stalled` once for this stored value. |
| `Block_quiet` | Blocked. Emit nothing. |
| `hold_update_of d` | `Store_new_value` (stored := this value, announced := false), `Mark_announced`, or `Keep_hold`. |
| `pending_after w t d pending` | The new pending flag. Only `Deliver` to a turn-bearing target with `Wake_steer`, `Wake_now` or `Wake_at_tick` sets it; nothing in the table clears it. |
| `progress_of c` | `Skip_progress` for `Content_same`, `Count_progress` otherwise (stages RFC §7.5). |

A turnless target does not read `wake` or `pending`. At `ce019b5dcdd` the Add-on
and Fusion branches of `deliver_cable` (`lib/patchbay/patchbay_engine.ml:963-1074`)
never read `cable.wake`, so the patch cable RFC §6.2-2 rule that carry never
announces a stall applies to turn-bearing targets only.

`Wake_carry` on a turn-bearing target never coalesces or announces and sets no
`pending`. Carry opens no turn. Today the runtime writes the envelope to the
Keeper's carry receipt file, and the next turn's first request carries it
(stages RFC §7.7.1). The planned path puts it in the Keeper's event queue
without a wake instead, for the next turn that reads the queue (stages RFC
§7.7.2).

## Abstract single-slot traces

`cable_state` contains one stored value, its announcement flag and a pending
flag. `Arrive v` compares a value with the stored value and applies the
decision. `Turn_started` clears the abstract pending flag. The resulting
theorems cover the transfer function, including `Coalesce` when that flag
is set. The trace model numbers distinct values with natural numbers.
Renaming them injectively leaves the same decisions.

In the running engine, pending inputs live in group, Keeper and receiver
queues. A group can retain a busy member's input while another member has
already received it. For an active wake the engine calls the table after
selecting the recipient. For carry the selected Keeper reads the item on its
next turn. A failed turn keeps the unacknowledged input. These transitions
are exercised against concrete receipts and recovered state.
[Cable scenarios, §6.2](../rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md)

## The rule before state v3

At `ce019b5dcdd`, `check_sample_hold` (`lib/patchbay/patchbay_engine.ml:397`)
compares `envelope_revision_digest` alone. For an envelope without refs
(`turn_closed`, tool events) that digest is `event:<len>:<event_id>`
(`lib/patchbay/patchbay_signal.ml:371`), and the event id is new for every event.
The rule has no pending mark, and `emit_stalled_for_cable` (`:549`) emits
`Patch_stalled` on every block. `legacy_decide` and `legacy_run` model that rule.
The two refutations feed it different inputs. Ref-less envelopes with fresh event
ids never block, so every round delivers. A repeated key blocks every time after
the first, so every block announces.

## Not proved

- Comparison value computation: progress digests, `envelope_revision_digest`,
  sha256.
- Goal ledger and `patchbay-state.json` I/O, restart, locking and crash
  durability.
- Clock readings, floating-point arithmetic, the actual next tick calculation,
  jack decoding, equality adapters, scheduler and queue I/O, group inboxes and
  turn execution.
- `Patch_stalled` routing (patch cable RFC §6.2-4), the module that announces a
  stall, Join, Gate and Switch utilities, and group member selection.
- Whether `Patch_stalled` envelopes pass through the decision. At `ce019b5dcdd`
  `check_sample_hold` delivers them without a Sample & Hold check.
- Liveness: the proofs count decisions over finite traces. They do not prove that
  a pending wake runs.

## Verification

[`proofs/verify.sh`](../../proofs/verify.sh) checks the `patchbay_wake` suite in
the pinned `Coq 8.20.1` + `OCaml 5.3.0` container: no `Admitted` or axioms, every
theorem `Closed under the global context`, no `Obj.magic`, a warning-free
extraction, and byte parity with the committed `lib/patchbay_stage` files.

| Theorem | Proved property |
| --- | --- |
| `all_enumerations_complete_and_nodup` | The seven enumerations list every value once. |
| `decide_deliver_iff`, `decide_coalesce_iff`, `decide_block_announce_iff`, `decide_block_quiet_iff` | The exact input condition for each decision. |
| `turn_bearing_carry_never_coalesces_or_announces` | Turn-bearing carry never coalesces or announces and ignores `pending`. |
| `turnless_never_coalesces_and_reads_only_the_hold` | A turnless target never coalesces; `wake` and `pending` do not change its decision. |
| `hold_update_of_laws`, `pending_after_laws`, `progress_of_skips_only_same_content` | What the caller writes back after a decision, and that only content equal to the last digest is not progress. |
| `History.legacy_iff`, `History.issued_iff` | Only a request without receipt or edit evidence can fall back to the legacy requester. |
| `History.queued_iff`, `History.observed_receipt` | The queue must preserve receipt presence and identity. Issued wakes must match the scheduled occurrence. |
| `Cue.visible_origin` | Given the same receipt and marker across handoff and intake, a visible cue requires an immediate direct steering offer, attributed system request and current occurrence. |
| `Cue.attached_iff`, `Cue.foreign_detached`, `Cue.system_conflict` | Receipt attachment, external copies and conflicting system requests are distinguished. |
| `Cue.current_iff`, `Cue.notice_iff`, `Cue.arrival_changed` | A cue needs both IDs, priority, a marker and a committed output. Only a cue with a recorded observation can change the preview time. |
| `Issuance.original_iff`, `Issuance.steering_handoff` | The one-shot request preserves the exact immediate deadline even inside a single due second. |
| `Occurrence.window_iff`, `Occurrence.selected_in_window` | A scheduled offer cannot precede its plan when the clock's equality implies ordering. |
| `Delivery.plan_replays`, `Delivery.stable_tick` | Valid plans replay to the planned offer. Tick changes cannot affect other modes. |
| `Delivery.bound_iff`, `Delivery.steer_bound` | A cue needs a matching named output and direct recipient under exact endpoint comparisons. |
| `Delivery.carried_iff`, `Delivery.scheduled_iff`, `Delivery.accepted_active` | Accepted offers partition the four modes by deadline, activity and cue. |
| `Selection.first_maximum` | For any nonempty sequence, the selected value has no equally strong predecessor and no stronger successor. |
| `Selection.contributions`, `Selection.visits`, `Selection.visits_subset` | A merge preserves secondary membership. Active contributions are a subset if the inputs have that property. |
| `steer_step`, `steer_trace` | Replacing `now` by `steer` on a cable preserves every hold decision and the final single-slot state. |
| `step_state_laws` | Delivery stores the value and clears the mark; only `Block_announce` sets the mark; only a turn-bearing `steer`/`now`/`at_tick` delivery sets `pending`; a turn start clears only `pending`. |
| `empty_loop_delivers_at_most_once` | With one repeated comparison value, at most one delivery, and none when it is already stored. |
| `empty_loop_announces_stall_at_most_once` | With one repeated comparison value, at most one stall announcement. |
| `stall_announcement_is_not_missed` | After a delivery, unless the target is turn-bearing with `carry`, the first later arrival of the same value that is not coalesced announces. |
| `progress_reopens_the_cable` | A new comparison value is delivered unless a turn-bearing `steer`/`now`/`at_tick` wake is pending. |
| `progress_rounds_deliver_every_round` | Starting with `pending` off, rounds of one arrival followed by its turn start all deliver when the value changes every round, for any number of rounds. |
| `pending_iff_unstarted_delivered_wake`, `coalesce_waits_on_an_unstarted_delivered_wake` | Starting with `pending` off, `pending` holds exactly when a turn-bearing `steer`/`now`/`at_tick` delivery has no later turn start, and every coalesced arrival has such a delivery before it. |
| `decisions_depend_only_on_value_equality` | An injective renaming of comparison values changes no decision. |
| `bug_event_id_compare_delivers_every_empty_round` | The event-id rule delivers every round of an empty loop, more than any bound; v3 delivers the same envelopes at most once. |
| `bug_announce_every_block_repeats_stall` | Announcing on every block repeats `Patch_stalled` more than any bound; v3 announces the same trace at most once. |

This is mechanized verification of the decision table and an abstract one-cable
trace model, not an end-to-end proof of the engine, the state file or a live
patch.
