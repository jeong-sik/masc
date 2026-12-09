# Patchbay wake decision model

`proofs/patchbay_wake/PatchbayWakeLaws.v` proves the Sample & Hold wake decision
of one patch cable in Rocq (Coq 8.20.1). The decision comes from
[RFC-a-patch-cable-connects-named-jacks-across-modules.md](../rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md)
§6.2; [RFC-patchbay-stages-first-class-modules-across-bays.md](../rfc/RFC-patchbay-stages-first-class-modules-across-bays.md)
§7.14 records the proof and the engine's duties. The decision table is extracted to
`lib/patchbay/patchbay_wake_laws.{ml,mli}`. The engine layer of stage P will call
it from `lib/patchbay/patchbay_engine.ml` instead of keeping its own copy of the
table. Until that layer lands, the engine runs the rule described in
[The rule before state v3](#the-rule-before-state-v3).

## Extracted decision

| OCaml value | Meaning |
| --- | --- |
| `decide w t pending hold` | The decision for one envelope reaching one cable. `t` is `Turn_bearing` for `Mod_keeper`/`Mod_group` and `Turnless` for `Mod_addon`/`Mod_fusion`. |
| `Deliver` | Send the envelope and store its comparison value. |
| `Coalesce` | An earlier delivered wake has not started its turn. Send no new wake, announce nothing, keep the stored value. |
| `Block_announce` | Blocked. Emit `Patch_stalled` once for this stored value. |
| `Block_quiet` | Blocked. Emit nothing. |
| `hold_update_of d` | `Store_new_value` (stored := this value, announced := false), `Mark_announced`, or `Keep_hold`. |
| `pending_after w t d pending` | The new pending flag. Only `Deliver` to a turn-bearing target with `Wake_now` or `Wake_at_tick` sets it; nothing in the table clears it. |
| `progress_of c` | `Skip_progress` for `Content_same`, `Count_progress` otherwise (stages RFC §7.5). |

A turnless target does not read `wake` or `pending`. At `ce019b5dcdd` the Add-on
and Fusion branches of `deliver_cable` (`lib/patchbay/patchbay_engine.ml:963-1074`)
never read `cable.wake`, so the patch cable RFC §6.2-2 rule that carry never
announces a stall applies to turn-bearing targets only.

## State interpretation

| Model value | Engine meaning |
| --- | --- |
| `cable_state` | The Sample & Hold slot of one `(patch_id, cable_id, subject_key)` in engine state v3 (stages RFC §7.8). |
| `stored` | The stored comparison value; `None` before the first delivery. |
| `announced` | The v3 "stall already announced for this stored value" mark. |
| `pending` | The v3 per-cable mark for a delivered wake that has not started its turn. |
| `Arrive v` | An envelope whose comparison value is `v` reaches the cable: sha256 of the origin digest and the target progress digest for a turn-bearing target, `envelope_revision_digest` for a turnless one. |
| `Turn_started` | The turn that takes the delivered wake starts, or scheduling that wake fails or is cancelled. It may appear anywhere in a trace. |
| `hold_of` | The comparison the engine performs before calling `decide`. |
| `step` | One arrival or turn start. The slot and `pending` change together, as one engine state write. |

Comparison values are natural numbers in the model. If the engine builds `hold`
by equality alone (the first duty below), the finitely many sha256 digests of a
trace can be numbered injectively and replayed in the model.
`decisions_depend_only_on_value_equality` shows that the numbering chosen does not
change a decision. The bridge from digests to numbers rests on that duty, not on a
theorem. Hash collisions are outside the model.

## Engine correspondence duties

These duties are not checked by the proof. A change to any of them needs a new
correspondence review, even when `bash proofs/verify.sh` still passes.

| Duty | Why the proof needs it |
| --- | --- |
| Build `hold` exactly as `hold_of`: `No_hold` with no stored value, `Held_same announced` when equal, `Held_other` otherwise. | Every theorem reads the comparison through `hold_of`. |
| Apply `hold_update_of` and store `pending_after` in the same state write as the decision. | `step` changes the slot and `pending` together. A crash between two writes can repeat a wake or lose the pending mark. |
| Clear `pending` when the first turn that takes the wake starts, also for cables that wake several Keepers (`broadcast`, quorum). | `coalesce_waits_on_an_unstarted_delivered_wake` says a coalesced arrival waits on a turn that has not begun. Clearing later lets a Keeper that already started miss it. The cost: once the first member starts, a repeat of the same value blocks and announces even if other members have not started. |
| Clear `pending` in the same write that records a failed or cancelled wake schedule. | The model reads that write as `Turn_started`, so every theorem still holds. Without it, every later arrival that reads the mark coalesces and no stall is announced. |
| Compare new progress content with the last content digest kept for `(Keeper, kind, ref id)` and count it with `progress_of`. | Same content must not change the progress digest, or an empty loop gets a new comparison value. |

No theorem assumes that a delivered wake starts a turn; the theorems count
decisions over finite traces. A wake that disappears without a turn and without
clearing `pending` leaves every later arrival that reads the mark coalesced, with
no stall announcement.

`Coalesce` keeps the stored value (patch cable RFC §6.2-2), so a coalesced
value is never stored. If that value arrives again after the woken turn started,
the cable delivers it once more; the next arrival of it after that turn blocks.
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
- Wake transport and turn execution, including `at_tick` scheduling and group
  inboxes.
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
