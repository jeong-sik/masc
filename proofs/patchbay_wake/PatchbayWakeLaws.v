(** Formally verified wake decision for one patch cable's Sample & Hold check
    ([docs/rfc/RFC-a-patch-cable-connects-named-jacks-across-modules.md] §6.2,
    [docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.14).

    Scope of extracted OCaml code ([lib/patchbay/patchbay_wake_laws.{ml,mli}]):
    - [wake_mode] (3), [target_kind] (2), [hold] (4 values), [decision] (4),
      [hold_update] (3), [content_seen] (3), [progress_step] (2), and their
      canonical finite enumerations.
    - [decide]: the total wildcard-free 3 x 2 x 2 x 4 = 48-cell decision table.
    - [hold_update_of] and [pending_after]: what the caller writes back after
      a decision.
    - [progress_of]: whether newly committed content counts as progress
      (stages RFC §7.5).

    Proof-only mechanization (not extracted):
    - One cable's Sample & Hold slot ([cable_state]) driven by an arbitrary
      trace of arrivals and turn starts ([event], [step], [run_decisions],
      [final_state]).
    - The empty-loop brake, one stall announcement per stored value, no missed
      announcement, progress reopening the cable, unbounded rounds while there
      is progress, and coalesced arrivals waiting on a delivered wake whose
      turn has not started.
    - Refutation of the rule the engine used before state v3: comparing a
      ref-less envelope by its fresh event id, with no pending wake and a stall
      announcement on every block.

    Outside the proof boundary (the engine's correspondence duties):
    - Computing the comparison value (sha256 of the origin digest and the
      target progress digest for turn-bearing targets,
      [envelope_revision_digest] for turnless targets) and comparing it with
      the stored value to build [hold]. The model treats comparison values as
      [nat] because the decision reads them only through equality with the
      stored value (see [hold_of]).
    - Progress digests, sha256 collisions, the Goal ledger, and state-file I/O.
    - Clearing [pending] when the delivered wake starts a turn
      ([Turn_started] in the trace model). *)

From Coq Require Import Bool List Arith Lia.
Import ListNotations.

(** * 1. Decision domain *)

(** The cable's [wake] attribute. Only turn-bearing targets read it. *)
Inductive wake_mode : Set :=
| Wake_now
| Wake_at_tick
| Wake_carry.

Definition all_wake_modes : list wake_mode :=
  [ Wake_now; Wake_at_tick; Wake_carry ].

(** [Turn_bearing]: [Mod_keeper] and [Mod_group]. [Turnless]: [Mod_addon] and
    [Mod_fusion]. *)
Inductive target_kind : Set :=
| Turn_bearing
| Turnless.

Definition all_target_kinds : list target_kind :=
  [ Turn_bearing; Turnless ].

(** The value stored for [(patch_id, cable_id, subject_key)] compared with this
    envelope's comparison value. The caller compares the two values; the
    decision only sees the result. [announced] says whether a stall was
    already announced for the stored value. *)
Inductive hold : Set :=
| No_hold
| Held_same (announced : bool)
| Held_other.

Definition all_holds : list hold :=
  [ No_hold; Held_same false; Held_same true; Held_other ].

(** [Deliver]: send the envelope and store its comparison value.
    [Coalesce]: an earlier wake on this cable has not started its turn yet;
    send nothing, announce nothing, keep the stored value.
    [Block_announce]: blocked; emit [Patch_stalled] once for this stored value.
    [Block_quiet]: blocked; emit nothing. *)
Inductive decision : Set :=
| Deliver
| Coalesce
| Block_announce
| Block_quiet.

Definition all_decisions : list decision :=
  [ Deliver; Coalesce; Block_announce; Block_quiet ].

(** [Store_new_value]: stored value := this comparison value, announced := false.
    [Keep_hold]: leave the stored value and its mark alone.
    [Mark_announced]: keep the stored value and set announced := true. *)
Inductive hold_update : Set :=
| Store_new_value
| Keep_hold
| Mark_announced.

Definition all_hold_updates : list hold_update :=
  [ Store_new_value; Keep_hold; Mark_announced ].

(** Newly committed content compared with the last content digest kept for
    [(Keeper, kind, ref id)] (stages RFC §7.5). *)
Inductive content_seen : Set :=
| Content_unseen
| Content_same
| Content_changed.

Definition all_content_seen : list content_seen :=
  [ Content_unseen; Content_same; Content_changed ].

Inductive progress_step : Set :=
| Count_progress
| Skip_progress.

Definition all_progress_steps : list progress_step :=
  [ Count_progress; Skip_progress ].

(** * 2. Decision table *)

(** Every constructor is listed explicitly (no wildcard catch-all over a
    decision input) so the extracted OCaml compiles cleanly under MASC's
    [-w +4+32+69 -w +33+37 -warn-error +a] policy, and a new constructor makes
    the table incomplete instead of silently joining an existing row.

    - Turn-bearing target, [Wake_now] or [Wake_at_tick]: [pending] is read
      first. A wake that has not started its turn will read the current state
      when it runs, so another arrival is not a stall.
    - Turn-bearing target, [Wake_carry]: carry does not wake, so it never
      coalesces and never announces a stall.
    - Turnless target: [wake] and [pending] are not read. *)
Definition decide (w : wake_mode) (t : target_kind) (pending : bool) (h : hold)
    : decision :=
  match t with
  | Turn_bearing =>
    match w with
    | Wake_now =>
      if pending then Coalesce
      else
        match h with
        | No_hold => Deliver
        | Held_same announced => if announced then Block_quiet else Block_announce
        | Held_other => Deliver
        end
    | Wake_at_tick =>
      if pending then Coalesce
      else
        match h with
        | No_hold => Deliver
        | Held_same announced => if announced then Block_quiet else Block_announce
        | Held_other => Deliver
        end
    | Wake_carry =>
      match h with
      | No_hold => Deliver
      | Held_same _ => Block_quiet
      | Held_other => Deliver
      end
    end
  | Turnless =>
    match h with
    | No_hold => Deliver
    | Held_same announced => if announced then Block_quiet else Block_announce
    | Held_other => Deliver
    end
  end.

Definition hold_update_of (d : decision) : hold_update :=
  match d with
  | Deliver => Store_new_value
  | Coalesce => Keep_hold
  | Block_announce => Mark_announced
  | Block_quiet => Keep_hold
  end.

(** [pending] after the decision. Only a delivered wake of a turn-bearing
    target with [Wake_now] or [Wake_at_tick] sets it. Nothing here clears it:
    the caller clears it when that wake starts a turn. *)
Definition pending_after (w : wake_mode) (t : target_kind) (d : decision)
    (pending : bool) : bool :=
  match d with
  | Deliver =>
    match t with
    | Turn_bearing =>
      match w with
      | Wake_now => true
      | Wake_at_tick => true
      | Wake_carry => pending
      end
    | Turnless => pending
    end
  | Coalesce => pending
  | Block_announce => pending
  | Block_quiet => pending
  end.

(** The same content is not counted twice (stages RFC §7.5). *)
Definition progress_of (c : content_seen) : progress_step :=
  match c with
  | Content_unseen => Count_progress
  | Content_same => Skip_progress
  | Content_changed => Count_progress
  end.
