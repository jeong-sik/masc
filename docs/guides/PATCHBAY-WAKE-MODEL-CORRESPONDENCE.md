# Patchbay wake decision model

`proofs/patchbay_wake/PatchbayWakeLaws.v` proves the Sample & Hold wake decision
of one patch cable in Rocq (Coq 8.20.1). The decision comes from
[RFC-a-patch-cable-connects-named-jacks-across-modules.md](../rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md)
§6.2; [RFC-patchbay-stages-first-class-modules-across-bays.md](../rfc/RFC-patchbay-stages-first-class-modules-across-bays.md)
§7.14 records the proof and the engine's duties. The decision table is extracted to
`lib/patchbay/patchbay_wake_laws.{ml,mli}`. The engine keeps no copy of the
table: `Patchbay_wake_guard.judge` calls `decide`, `settle_delivered` and
`settle_withheld` call `hold_update_of` and `pending_after`, and
`Patchbay_progress.record` calls `progress_of`.
[The rule before state v3](#the-rule-before-state-v3) describes the rule they
replaced.

## Extracted decision

| OCaml value | Meaning |
| --- | --- |
| `decide w t pending hold` | The decision for one envelope reaching one cable. `t` is `Turn_bearing` for `Mod_keeper`/`Mod_group` and `Turnless` for `Mod_addon`/`Mod_fusion`. |
| `Deliver` | Send the envelope and store its comparison value. |
| `Coalesce` | A wake delivered from this slot still waits: no woken Keeper's turn has taken it. Send no new wake, announce nothing, keep the stored value. |
| `Block_announce` | Blocked. Emit `Patch_stalled` once for this stored value. |
| `Block_quiet` | Blocked. Emit nothing. |
| `hold_update_of d` | `Store_new_value` (stored := this value, announced := false), `Mark_announced`, or `Keep_hold`. |
| `pending_after w t d pending` | The new pending flag. Only `Deliver` to a turn-bearing target with `Wake_now` or `Wake_at_tick` sets it; nothing in the table clears it. |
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

## State interpretation

| Model value | Engine meaning |
| --- | --- |
| `cable_state` | The Sample & Hold slot of one `(patch_id, cable_id, subject_key, actor)` in engine state v3 (stages RFC §7.8). `actor` is the envelope's sender, the Keeper whose act made it, or none. |
| `stored` | The stored comparison value; `None` before the first delivery. |
| `announced` | The v3 "stall already announced for this stored value" mark. |
| `pending` | Not stored. The v3 state keeps the wake each slot last sent (`sent_wakes`: each woken Keeper with its wake id, or the group inbox item the wake waits in), under the slot's `(patch_id, cable_id, subject_key, actor)` (stages RFC §7.8). A wake a cable sent has the envelope's event id; a wake handed from a group inbox has the item's id. `Patchbay_wake_guard.pending` reads it at each arrival: it holds while no woken Keeper's wake has been taken and at least one still waits, or while the inbox item is still queued. |
| `Arrive v` | An envelope whose comparison value is `v` reaches the cable: sha256 of the origin digest and the target progress digest for a turn-bearing target, `envelope_revision_digest` for a turnless one. |
| `Turn_started` | The sent wake stops waiting: a turn of a woken Keeper whose batch holds the wake's schedule takes it, the wake leaves the Keeper queue after its schedule succeeded, or it ends without a turn (its schedule failed, was cancelled or expired, or there is no schedule row and the runtime is not still sending it). A restart is not one. It may appear anywhere in a trace. |
| `hold_of` | The comparison the engine performs before calling `decide`. |
| `step` | One arrival or turn start. The slot and its sent wake change together, as one engine state write. |

Comparison values are natural numbers in the model. If the engine builds `hold`
by equality alone (the first duty below), the finitely many sha256 digests of a
trace can be numbered injectively and replayed in the model.
`decisions_depend_only_on_value_equality` shows that the numbering chosen does not
change a decision. The bridge from digests to numbers rests on that duty, not on a
theorem. Hash collisions are outside the model.

## Engine correspondence duties

These duties are not checked by the proof. A change to any of them needs a new
correspondence review, even when `bash proofs/verify.sh` still passes.

Which of them the engine keeps today: `check_sample_hold` builds `hold` exactly
as `hold_of` (duty 1) and passes the extracted `decide`. Duties 2, 3, 4 and 5
are **not** kept yet, because the engine still passes `announced=false` and
`pending=false` and writes no slot mark back; they arrive with the state v3
layer. So the decision table is the extraction's, while the state the table
reads and the marks it returns are not yet live.

| Duty | Why the proof needs it |
| --- | --- |
| Build `hold` exactly as `hold_of`: `No_hold` with no stored value, `Held_same announced` when equal, `Held_other` otherwise. | Every theorem reads the comparison through `hold_of`. |
| Apply `hold_update_of`, and keep or drop the slot's sent wake as `pending_after` says, in the same state write as the decision. | `step` changes the slot and `pending` together. A crash between two writes can repeat a wake or lose the wake a later arrival waits on. |
| Key the hold and `pending` by `(patch_id, cable_id, subject_key, actor)`: one model slot per cable, subject and sender (user decision 2026-12-09). | The model keeps `stored`, `announced` and `pending` in one slot, so the theorems transfer only under that key. The empty-loop theorem needs each slot to see the values of one sender: two Keepers that wake each other through one cable send two origins, and a slot shared by both sees a new value at every arrival and never blocks. A mark shared by the subjects or senders of a cable buries another arrival: `In_group_route_owner` wakes the owner of each task (that branch of `deliver_cable` in `lib/patchbay/patchbay_engine.ml`), and a task-2 arrival coalesced behind task-1's wake never wakes task-2's owner; with `exclude_actor`, b's call coalesced behind a's wake waits for a turn only b would run. The cost: without progress a cable delivers once per sender before it stops, and a fixed-target cable carrying several subjects can wake the same Keeper several times before its first turn. |
| Read `pending` from where the sent wake is: the schedule ledger row (`Scheduled`, `Due` or `Running` waits; `Succeeded` means the wake reached the Keeper queue; `Failed`, `Cancelled` or `Expired` is gone), the running turn's batch (holding the wake's schedule takes it), and the Keeper queue (a succeeded wake still in it waits, one no longer in it was taken). A wake with no ledger row is gone unless the runtime is still sending it. An unreadable ledger or queue reads as waiting, with a warning. Of several woken Keepers (`broadcast`, quorum), one taking the wake ends the wait. | The model reads each end of a wait as `Turn_started`, so every theorem still holds. A wake gone without a turn must read as gone: otherwise every later arrival coalesces, with no stall announcement. Reading a wake as taken early loses no wake, because the turn and the earlier wake both read the current state; each early end lets at most one extra wake out, because the next delivery sets `pending` again and arrivals never clear it (`step_state_laws`, `decide_coalesce_iff`). Reading it as taken late lets a Keeper that already started miss a coalesced arrival. A restart ends no wait: a wake that still waits keeps its cable coalescing. |
| Compare new progress content with the last content digest kept for `(Keeper, kind, ref id)` and count it with `progress_of`. The engine keeps that digest for a Task while it is open and drops it when the Task is done or cancelled. A Board post id is new every time, so a post is counted without a kept digest and must be reported once, when it is created. | Same content must not change the progress digest, or an empty loop gets a new comparison value. The cost of dropping an ended Task's digest: the same Task content reported again after that counts once more, and lets an empty loop run one more round. |

Where the engine meets them:

- `Patchbay_wake_guard.key_of` builds every slot key, from the cable and the
  envelope's subject and actor.
- `Patchbay_wake_guard.judge` builds the hold from the stored value and its
  announced mark, by equality alone.
- `Patchbay_wake_guard.settle_delivered` and `settle_withheld` return the new
  slot and the slot's sent wake as one value, and
  `Patchbay_runtime.emit_trigger` writes the state file once per trigger.
- `Patchbay_wake_guard.pending` reads a slot's sent wake through the fates the
  caller passes (`wake_fates`). `Patchbay_engine.step_trigger` reads a wake it
  sent earlier in the same step as waiting.
- `Patchbay_wake_fate.fate` turns what the server reads into a fate, and
  `Patchbay_runtime.read_wake_fates` reads the schedule ledger once per pass,
  inside the state lock. A wake is marked as on its way from the state write
  that records it until its schedule call has run, so a pass in between never
  reads it as gone.
- `Patchbay_wake_fate.schedule_id` reads a wake's schedule id from the Keeper
  and the wake id, so the runtime finds the schedule of any wake it sent
  without keeping the id.
- A Keeper holds an envelope through at most one live wake (stages RFC §7.8).
  A cable or group inbox item that reaches a Keeper already holding the
  envelope sends no new wake: the slot's sent wake is the wake the Keeper
  holds it through. The decision is unchanged; `pending` reads that wake. If
  a turn already took it, the next arrival reads the wait as ended: in the
  model, a `Turn_started` right after the delivery.

No theorem assumes that a delivered wake starts a turn; the theorems count
decisions over finite traces.

A chat turn does not end a wait: only a turn whose batch holds the wake takes
it. So `out.stalled` does not ring before an `at_tick` wake has run because some
other turn of the Keeper started first. A wake that leaves the Keeper queue
without a turn reading it, as when an operator cancels or moves it, still reads
as taken. That is an early end: `[Arrive 7; Turn_started; Arrive 8; Arrive 9]`
decides `Deliver`, `Deliver`, `Coalesce`, so at most one extra wake goes out.

`Coalesce` keeps the stored value (patch cable RFC §6.2-2), so a coalesced
value is never stored. If that value arrives again after a woken Keeper's turn
started, the cable delivers it once more; its next arrival after the following
turn start blocks.
For example, `Wake_now` on `[Arrive 1; Arrive 2; Turn_started; Arrive 2;
Turn_started; Arrive 2]` from an empty slot decides `Deliver`, `Coalesce`,
`Deliver`, `Block_announce`.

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
- Reading a wake's fate from the schedule ledger, the Keeper queue and the
  running turn's batch (`Patchbay_wake_fate`).
- Wake transport and turn execution, including `at_tick` scheduling and group
  inboxes.
- `Patch_stalled` routing (patch cable RFC §6.2-4), the module that announces a
  stall, Join, Gate and Switch utilities, and group member selection.
- Whether `Patch_stalled` envelopes pass through the decision. `deliver_guarded`
  in `lib/patchbay/patchbay_engine.ml` delivers them without it, as
  `check_sample_hold` did at `ce019b5dcdd`. A listener still hears one stall per
  stored value, because `empty_loop_announces_stall_at_most_once` bounds the
  stalls themselves.
- Liveness: the proofs count decisions over finite traces. They do not prove that
  a pending wake runs.

## Verification

[`proofs/verify.sh`](../../proofs/verify.sh) checks the `patchbay_wake` suite in
the pinned `Coq 8.20.1` + `OCaml 5.3.0` container: no `Admitted` or axioms, every
theorem `Closed under the global context`, no `Obj.magic`, a warning-free
extraction, and byte parity with the committed `lib/patchbay` files.

| Theorem | Proved property |
| --- | --- |
| `all_enumerations_complete_and_nodup` | The seven enumerations list every value once. |
| `decide_deliver_iff`, `decide_coalesce_iff`, `decide_block_announce_iff`, `decide_block_quiet_iff` | The exact input condition for each decision. |
| `turn_bearing_carry_never_coalesces_or_announces` | Turn-bearing carry never coalesces or announces and ignores `pending`. |
| `turnless_never_coalesces_and_reads_only_the_hold` | A turnless target never coalesces; `wake` and `pending` do not change its decision. |
| `hold_update_of_laws`, `pending_after_laws`, `progress_of_skips_only_same_content` | What the caller writes back after a decision, and that only content equal to the last digest is not progress. |
| `step_state_laws` | Delivery stores the value and clears the mark; only `Block_announce` sets the mark; only a turn-bearing `now`/`at_tick` delivery sets `pending`; a turn start clears only `pending`. |
| `empty_loop_delivers_at_most_once` | With one repeated comparison value, at most one delivery, and none when it is already stored. |
| `empty_loop_announces_stall_at_most_once` | With one repeated comparison value, at most one stall announcement. |
| `stall_announcement_is_not_missed` | After a delivery, unless the target is turn-bearing with `carry`, the first later arrival of the same value that is not coalesced announces. |
| `progress_reopens_the_cable` | A new comparison value is delivered unless a turn-bearing `now`/`at_tick` wake is pending. |
| `progress_rounds_deliver_every_round` | Starting with `pending` off, rounds of one arrival followed by its turn start all deliver when the value changes every round, for any number of rounds. |
| `pending_iff_unstarted_delivered_wake`, `coalesce_waits_on_an_unstarted_delivered_wake` | Starting with `pending` off, `pending` holds exactly when a turn-bearing `now`/`at_tick` delivery has no later turn start, and every coalesced arrival has such a delivery before it. |
| `decisions_depend_only_on_value_equality` | An injective renaming of comparison values changes no decision. |
| `bug_event_id_compare_delivers_every_empty_round` | The event-id rule delivers every round of an empty loop, more than any bound; v3 delivers the same envelopes at most once. |
| `bug_announce_every_block_repeats_stall` | Announcing on every block repeats `Patch_stalled` more than any bound; v3 announces the same trace at most once. |

This is mechanized verification of the decision table and an abstract one-cable
trace model, not an end-to-end proof of the engine, the state file or a live
patch.
