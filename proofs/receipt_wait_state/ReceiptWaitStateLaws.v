(** Mechanized laws for MASC's Keeper chat-task receipt-wait state machine
    ([Keeper_receipt_wait_state]).

    The store uses this decision core for receipt admission, collision
    detection, wake eligibility and recovery of interrupted continuations.
    See [lib/keeper_chat_operations/keeper_receipt_wait_state.mli].

    Design principles:
    - All constructors and record fields are pairwise disjoint so OCaml
      extraction via [ExtrOcamlBasic] emits flat zero-dependency types with
      zero [Coq__1] wrapper modules and zero [Obj.magic].
    - All extracted functions avoid wildcards over multi-constructor inductives
      and avoid stdlib boolean/list wrappers so the extracted module compiles
      cleanly under MASC's [-w +4+32+69 -w +33+37 -warn-error +a] policy.
    - Every cell of [derive_awaiting] (arbitrary obligation lists),
      [derive_task] (15 cells), and [step] (56 cells), together with
      store-projection commutation, action-driven composite slot /
      ownership safety, composite reachability guards ([WaitThenSucceed],
      [WaitOnOrphan], [LateReceiptAfterCancel]), and 6 reachable relational
      bug-model refutations (B1, B3, B4, B5, B6, B7), is proved constructively
      with zero axioms.
    - [Owners] treats arbitrary batches and scopes. [Episode] proves
      conditional progress over unbounded traces of a fixed finite wait.
      [restart_projection] separates the checkpoint still held at claim
      from a checkpoint already consumed by resume.
    - The [Ev_restart] column of [step] is the restart that ends a request.
      [Restart.verdict_of] says which lost runs end their request, and which
      bring it back. *)

From Stdlib Require Import List Bool PeanoNat Lia.
Import ListNotations.

Inductive obligation_state : Type :=
| Obs_pending
| Obs_in_outbox
| Obs_source_lost.

Inductive awaiting : Type :=
| Aw_no_receipts
| Aw_receipt_pending
| Aw_receipts_arrived.

Inductive op_row_state : Type :=
| Op_queued
| Op_running
| Op_succeeded
| Op_failed
| Op_cancelled.

Inductive task_state : Type :=
| Tk_queued
| Tk_waiting
| Tk_ready
| Tk_running
| Tk_succeeded
| Tk_failed
| Tk_cancelled.

Inductive receipt_presence : Type :=
| Rp_written
| Rp_not_written.

Inductive wait_event : Type :=
| Ev_claim
| Ev_wait (rp : receipt_presence)
| Ev_resolve
| Ev_complete
| Ev_fail
| Ev_cancel
| Ev_restart.

Inductive step_outcome : Type :=
| Out_moves_to (next : task_state)
| Out_stays
| Out_rejected.

(* ── Complete finite enumerations ──────────────────────────────────── *)

Definition all_obligation_states : list obligation_state :=
  [ Obs_pending; Obs_in_outbox; Obs_source_lost ].

Definition all_awaitings : list awaiting :=
  [ Aw_no_receipts; Aw_receipt_pending; Aw_receipts_arrived ].

Definition all_op_row_states : list op_row_state :=
  [ Op_queued; Op_running; Op_succeeded; Op_failed; Op_cancelled ].

Definition all_tasks : list task_state :=
  [ Tk_queued
  ; Tk_waiting
  ; Tk_ready
  ; Tk_running
  ; Tk_succeeded
  ; Tk_failed
  ; Tk_cancelled
  ].

Definition all_receipt_presences : list receipt_presence :=
  [ Rp_written; Rp_not_written ].

Definition all_events : list wait_event :=
  [ Ev_claim
  ; Ev_wait Rp_written
  ; Ev_wait Rp_not_written
  ; Ev_resolve
  ; Ev_complete
  ; Ev_fail
  ; Ev_cancel
  ; Ev_restart
  ].

(* ── Core extracted pure state machine ─────────────────────────────── *)

Fixpoint has_pending_obligation (obs : list obligation_state) : bool :=
  match obs with
  | [] => false
  | ob :: rest =>
      match ob with
      | Obs_pending => true
      | Obs_in_outbox | Obs_source_lost => has_pending_obligation rest
      end
  end.

Definition derive_awaiting (obs : list obligation_state) : awaiting :=
  match obs with
  | [] => Aw_no_receipts
  | _ :: _ =>
      if has_pending_obligation obs
      then Aw_receipt_pending
      else Aw_receipts_arrived
  end.

Definition derive_task (op : op_row_state) (aw : awaiting) : task_state :=
  match op with
  | Op_queued =>
      match aw with
      | Aw_no_receipts => Tk_queued
      | Aw_receipt_pending => Tk_waiting
      | Aw_receipts_arrived => Tk_ready
      end
  | Op_running =>
      match aw with
      | Aw_no_receipts | Aw_receipt_pending | Aw_receipts_arrived => Tk_running
      end
  | Op_succeeded =>
      match aw with
      | Aw_no_receipts | Aw_receipt_pending | Aw_receipts_arrived => Tk_succeeded
      end
  | Op_failed =>
      match aw with
      | Aw_no_receipts | Aw_receipt_pending | Aw_receipts_arrived => Tk_failed
      end
  | Op_cancelled =>
      match aw with
      | Aw_no_receipts | Aw_receipt_pending | Aw_receipts_arrived => Tk_cancelled
      end
  end.

Definition step (t : task_state) (ev : wait_event) : step_outcome :=
  match t with
  | Tk_queued =>
      match ev with
      | Ev_claim => Out_moves_to Tk_running
      | Ev_wait rp =>
          match rp with
          | Rp_written | Rp_not_written => Out_rejected
          end
      | Ev_resolve => Out_stays
      | Ev_complete => Out_rejected
      | Ev_fail => Out_rejected
      | Ev_cancel => Out_moves_to Tk_cancelled
      | Ev_restart => Out_stays
      end
  | Tk_waiting =>
      match ev with
      | Ev_claim => Out_rejected
      | Ev_wait rp =>
          match rp with
          | Rp_written | Rp_not_written => Out_rejected
          end
      | Ev_resolve => Out_moves_to Tk_ready
      | Ev_complete => Out_rejected
      | Ev_fail => Out_rejected
      | Ev_cancel => Out_moves_to Tk_cancelled
      | Ev_restart => Out_stays
      end
  | Tk_ready =>
      match ev with
      | Ev_claim => Out_moves_to Tk_running
      | Ev_wait rp =>
          match rp with
          | Rp_written | Rp_not_written => Out_rejected
          end
      | Ev_resolve => Out_stays
      | Ev_complete => Out_rejected
      | Ev_fail => Out_rejected
      | Ev_cancel => Out_moves_to Tk_cancelled
      | Ev_restart => Out_stays
      end
  | Tk_running =>
      match ev with
      | Ev_claim => Out_rejected
      | Ev_wait rp =>
          match rp with
          | Rp_written => Out_moves_to Tk_ready
          | Rp_not_written => Out_moves_to Tk_waiting
          end
      | Ev_resolve => Out_stays
      | Ev_complete => Out_moves_to Tk_succeeded
      | Ev_fail => Out_moves_to Tk_failed
      | Ev_cancel => Out_rejected
      | Ev_restart => Out_moves_to Tk_failed
      end
  | Tk_succeeded =>
      match ev with
      | Ev_claim => Out_rejected
      | Ev_wait rp =>
          match rp with
          | Rp_written | Rp_not_written => Out_rejected
          end
      | Ev_resolve => Out_stays
      | Ev_complete => Out_rejected
      | Ev_fail => Out_rejected
      | Ev_cancel => Out_rejected
      | Ev_restart => Out_stays
      end
  | Tk_failed =>
      match ev with
      | Ev_claim => Out_rejected
      | Ev_wait rp =>
          match rp with
          | Rp_written | Rp_not_written => Out_rejected
          end
      | Ev_resolve => Out_stays
      | Ev_complete => Out_rejected
      | Ev_fail => Out_rejected
      | Ev_cancel => Out_rejected
      | Ev_restart => Out_stays
      end
  | Tk_cancelled =>
      match ev with
      | Ev_claim => Out_rejected
      | Ev_wait rp =>
          match rp with
          | Rp_written | Rp_not_written => Out_rejected
          end
      | Ev_resolve => Out_stays
      | Ev_complete => Out_rejected
      | Ev_fail => Out_rejected
      | Ev_cancel => Out_rejected
      | Ev_restart => Out_stays
      end
  end.

(* ── Proof-only helpers & composite model ─────────────────────── *)

Definition apply_step (t : task_state) (ev : wait_event) : task_state :=
  match step t ev with
  | Out_moves_to t' => t'
  | Out_stays => t
  | Out_rejected => t
  end.

Definition arrived_equiv (a b : obligation_state) : Prop :=
  (a = Obs_pending /\ b = Obs_pending) \/
  ((a = Obs_in_outbox \/ a = Obs_source_lost) /\
   (b = Obs_in_outbox \/ b = Obs_source_lost)).

Definition resolve_all_pending
    (resolution : obligation_state) (obs : list obligation_state)
    : list obligation_state :=
  map (fun ob => match ob with Obs_pending => resolution | _ => ob end) obs.

Fixpoint valid_moves_trace
    (curr : task_state) (evs : list wait_event) (target : task_state) : Prop :=
  match evs with
  | [] => curr = target
  | ev :: rest =>
      exists next,
        step curr ev = Out_moves_to next /\
        valid_moves_trace next rest target
  end.

Inductive slot_holder : Type :=
| Sl_free
| Sl_task
| Sl_patrol.

Inductive req_state : Type :=
| Rq_idle
| Rq_running
| Rq_orphaned
| Rq_written
| Rq_acked
| Rq_lost.

(* The one-request projection covers slot ownership, worker recovery,
   cancellation and patrol interference. Additional scope and request
   identities are handled by [Owners] and [Episode] below. *)
Record rw_composite : Type := mk_rw_composite {
  rw_task : task_state;
  rw_awaiting_any : bool;
  rw_owns_req : bool;
  rw_req : req_state;
  rw_slot : slot_holder;
  rw_loaded_req : bool;
  rw_finished : option task_state;
}.

Definition init_rw_composite : rw_composite :=
  mk_rw_composite Tk_queued false false Rq_idle Sl_free false None.

Definition ack_if_loaded (loaded : bool) (r : req_state) : req_state :=
  if loaded then
    match r with
    | Rq_written => Rq_acked
    | Rq_idle | Rq_running | Rq_orphaned | Rq_acked | Rq_lost => r
    end
  else r.

Definition req_after_restart (lost_state : req_state) (r : req_state) : req_state :=
  match r with
  | Rq_running => lost_state
  | Rq_idle | Rq_orphaned | Rq_written | Rq_acked | Rq_lost => r
  end.

Definition inv_slot_matches_task (s : rw_composite) : Prop :=
  rw_slot s = Sl_task <-> rw_task s = Tk_running.

Definition inv_owner_is_live (s : rw_composite) : Prop :=
  (rw_task s = Tk_succeeded \/ rw_task s = Tk_failed \/ rw_task s = Tk_cancelled) ->
  rw_owns_req s = false.

Definition inv_waiting_has_request (s : rw_composite) : Prop :=
  ((rw_task s = Tk_waiting \/ rw_task s = Tk_ready) <-> rw_awaiting_any s = true) /\
  (rw_awaiting_any s = true -> rw_owns_req s = true).

Definition inv_waiting_has_source (s : rw_composite) : Prop :=
  rw_task s = Tk_waiting ->
  rw_req s = Rq_running \/ rw_req s = Rq_orphaned \/ rw_req s = Rq_written.

Definition inv_ready_has_receipt (s : rw_composite) : Prop :=
  rw_task s = Tk_ready -> rw_req s = Rq_written.

Definition inv_claimed_has_receipt (s : rw_composite) : Prop :=
  (rw_task s = Tk_running /\ rw_owns_req s = true) -> rw_req s = Rq_written.

Definition inv_terminal_is_final (s : rw_composite) : Prop :=
  (forall ft,
     rw_finished s = Some ft ->
     rw_task s = ft /\
     (ft = Tk_succeeded \/ ft = Tk_failed \/ ft = Tk_cancelled)) /\
  ((rw_task s = Tk_succeeded \/ rw_task s = Tk_failed \/ rw_task s = Tk_cancelled) ->
   rw_finished s = Some (rw_task s)).

Definition inv_patrol_loaded_unowned (s : rw_composite) : Prop :=
  (rw_slot s = Sl_patrol /\ rw_loaded_req s = true) -> rw_owns_req s = false.

Definition inv_queued_owns_none (s : rw_composite) : Prop :=
  rw_task s = Tk_queued -> rw_owns_req s = false.

Definition rw_safety_inv (s : rw_composite) : Prop :=
  inv_slot_matches_task s /\
  inv_owner_is_live s /\
  inv_waiting_has_request s /\
  inv_waiting_has_source s /\
  inv_ready_has_receipt s /\
  inv_claimed_has_receipt s /\
  inv_terminal_is_final s /\
  inv_patrol_loaded_unowned s /\
  inv_queued_owns_none s.

(* Action-driven composite step relation driven by [step] for all task-level
   events and matching the base operation table (no-continuation
   restart row). *)
Inductive rw_step : rw_composite -> rw_composite -> Prop :=
| Rw_claim : forall s t',
    rw_slot s = Sl_free ->
    step (rw_task s) Ev_claim = Out_moves_to t' ->
    rw_step s
      (mk_rw_composite t' false (rw_owns_req s) (rw_req s) Sl_task
         (match rw_req s with Rq_written => true | _ => false end)
         (rw_finished s))
| Rw_start_run : forall s,
    rw_slot s <> Sl_free ->
    rw_req s = Rq_idle ->
    rw_step s
      (mk_rw_composite (rw_task s) (rw_awaiting_any s) (rw_owns_req s)
         Rq_running (rw_slot s) (rw_loaded_req s) (rw_finished s))
| Rw_retain : forall s,
    rw_req s = Rq_running ->
    rw_step s
      (mk_rw_composite (rw_task s) (rw_awaiting_any s) (rw_owns_req s)
         Rq_written (rw_slot s) (rw_loaded_req s) (rw_finished s))
| Rw_end_without_receipt : forall s,
    rw_req s = Rq_running ->
    rw_step s
      (mk_rw_composite (rw_task s) (rw_awaiting_any s) (rw_owns_req s)
         Rq_orphaned (rw_slot s) (rw_loaded_req s) (rw_finished s))
| Rw_recover_unfinished : forall s,
    rw_req s = Rq_orphaned ->
    rw_step s
      (mk_rw_composite (rw_task s) (rw_awaiting_any s) (rw_owns_req s)
         Rq_written (rw_slot s) (rw_loaded_req s) (rw_finished s))
| Rw_wait_written : forall s t',
    rw_slot s = Sl_task ->
    rw_req s = Rq_written ->
    rw_owns_req s = false ->
    step (rw_task s) (Ev_wait Rp_written) = Out_moves_to t' ->
    rw_step s
      (mk_rw_composite t' true true (rw_req s) Sl_free false (rw_finished s))
| Rw_wait_not_written : forall s t',
    rw_slot s = Sl_task ->
    rw_req s = Rq_running ->
    rw_owns_req s = false ->
    step (rw_task s) (Ev_wait Rp_not_written) = Out_moves_to t' ->
    rw_step s
      (mk_rw_composite t' true true (rw_req s) Sl_free false (rw_finished s))
| Rw_resolve : forall s t',
    rw_req s = Rq_written ->
    step (rw_task s) Ev_resolve = Out_moves_to t' ->
    rw_step s
      (mk_rw_composite t' (rw_awaiting_any s) (rw_owns_req s) (rw_req s)
         (rw_slot s) (rw_loaded_req s) (rw_finished s))
| Rw_complete : forall s t',
    rw_slot s = Sl_task ->
    step (rw_task s) Ev_complete = Out_moves_to t' ->
    rw_step s
      (mk_rw_composite t' (rw_awaiting_any s) false
         (ack_if_loaded (rw_loaded_req s) (rw_req s))
         Sl_free false (Some t'))
| Rw_fail : forall s t',
    rw_slot s = Sl_task ->
    step (rw_task s) Ev_fail = Out_moves_to t' ->
    rw_step s
      (mk_rw_composite t' (rw_awaiting_any s) false (rw_req s)
         Sl_free false (Some t'))
| Rw_cancel : forall s t',
    step (rw_task s) Ev_cancel = Out_moves_to t' ->
    rw_step s
      (mk_rw_composite t' false false (rw_req s)
         (rw_slot s) (rw_loaded_req s) (Some t'))
| Rw_patrol_start : forall s,
    rw_slot s = Sl_free ->
    rw_step s
      (mk_rw_composite (rw_task s) (rw_awaiting_any s) (rw_owns_req s) (rw_req s)
         Sl_patrol
         (if rw_owns_req s then false
          else match rw_req s with Rq_written => true | _ => false end)
         (rw_finished s))
| Rw_patrol_end : forall s,
    rw_slot s = Sl_patrol ->
    rw_step s
      (mk_rw_composite (rw_task s) (rw_awaiting_any s) (rw_owns_req s)
         (ack_if_loaded (rw_loaded_req s) (rw_req s))
         Sl_free false (rw_finished s))
| Rw_restart_running : forall s t',
    step (rw_task s) Ev_restart = Out_moves_to t' ->
    rw_step s
      (mk_rw_composite t' (rw_awaiting_any s) false
         (req_after_restart Rq_orphaned (rw_req s))
         Sl_free false (Some t'))
| Rw_restart_nonrunning : forall s,
    step (rw_task s) Ev_restart = Out_stays ->
    rw_step s
      (mk_rw_composite (rw_task s) (rw_awaiting_any s) (rw_owns_req s)
         (req_after_restart Rq_orphaned (rw_req s))
         Sl_free false (rw_finished s)).

Inductive rw_reachable : rw_composite -> rw_composite -> Prop :=
| Rw_reach_refl : forall s, rw_reachable s s
| Rw_reach_step : forall s1 s2 s3,
    rw_step s1 s2 ->
    rw_reachable s2 s3 ->
    rw_reachable s1 s3.

(* Fault injections for the one-request projection. *)
Definition bug_b1_claim_while_waiting (s s' : rw_composite) : Prop :=
  rw_slot s = Sl_free /\
  rw_task s = Tk_waiting /\
  s' = mk_rw_composite Tk_running false (rw_owns_req s) (rw_req s) Sl_task
         (match rw_req s with Rq_written => true | _ => false end)
         (rw_finished s).

Definition bug_b3_patrol_unfiltered_load (s s' : rw_composite) : Prop :=
  rw_slot s = Sl_free /\
  rw_req s = Rq_written /\
  s' = mk_rw_composite (rw_task s) (rw_awaiting_any s) (rw_owns_req s) (rw_req s)
         Sl_patrol true (rw_finished s).

Definition bug_b4_revive_cancelled (s s' : rw_composite) : Prop :=
  rw_task s = Tk_cancelled /\
  rw_req s = Rq_written /\
  s' = mk_rw_composite Tk_ready true true (rw_req s) (rw_slot s) (rw_loaded_req s) (rw_finished s).

Definition bug_b5_cancel_keeps_owner (s s' : rw_composite) : Prop :=
  (rw_task s = Tk_waiting \/ rw_task s = Tk_ready) /\
  s' = mk_rw_composite Tk_cancelled false (rw_owns_req s) (rw_req s)
         (rw_slot s) (rw_loaded_req s) (Some Tk_cancelled).

Definition bug_b6_restart_loses_request (s s' : rw_composite) : Prop :=
  rw_task s = Tk_waiting /\
  rw_req s = Rq_running /\
  s' = mk_rw_composite Tk_waiting true (rw_owns_req s) Rq_lost Sl_free false (rw_finished s).

Definition bug_b7_duplicate_resolve_requeues (s s' : rw_composite) : Prop :=
  rw_task s = Tk_running /\
  rw_owns_req s = true /\
  rw_req s = Rq_written /\
  s' = mk_rw_composite Tk_ready true true (rw_req s) (rw_slot s) (rw_loaded_req s) (rw_finished s).

(* ── Reusable finite-domain tactics ────────────────────────────────── *)

Ltac destruct_ev ev :=
  destruct ev as [ | [] | | | | | ].

Ltac solve_nodup :=
  repeat (apply NoDup_cons;
          [ let H := fresh "Hin" in intro H; simpl in H; intuition discriminate | ]);
  apply NoDup_nil.

(* ── Theorem 1: All finite enumerations complete, NoDup, exact size ── *)

Theorem all_enumerations_complete_and_nodup :
  (forall ob, In ob all_obligation_states) /\
  NoDup all_obligation_states /\
  length all_obligation_states = 3 /\
  (forall aw, In aw all_awaitings) /\
  NoDup all_awaitings /\
  length all_awaitings = 3 /\
  (forall op, In op all_op_row_states) /\
  NoDup all_op_row_states /\
  length all_op_row_states = 5 /\
  (forall t, In t all_tasks) /\
  NoDup all_tasks /\
  length all_tasks = 7 /\
  (forall rp, In rp all_receipt_presences) /\
  NoDup all_receipt_presences /\
  length all_receipt_presences = 2 /\
  (forall ev, In ev all_events) /\
  NoDup all_events /\
  length all_events = 8.
Proof.
  repeat split.
  - intro ob; destruct ob; simpl; tauto.
  - solve_nodup.
  - intro aw; destruct aw; simpl; tauto.
  - solve_nodup.
  - intro op; destruct op; simpl; tauto.
  - solve_nodup.
  - intro t; destruct t; simpl; tauto.
  - solve_nodup.
  - intro rp; destruct rp; simpl; tauto.
  - solve_nodup.
  - intro ev; destruct_ev ev; simpl; tauto.
  - solve_nodup.
Qed.

(* ── Theorem 2: Exact inductive characterization of derive_awaiting ── *)

Lemma has_pending_iff_in :
  forall obs : list obligation_state,
    has_pending_obligation obs = true <-> In Obs_pending obs.
Proof.
  induction obs as [ | ob rest IH ]; simpl.
  - split; intro H; [ discriminate | contradiction ].
  - destruct ob; simpl.
    + split; intro H; [ left; reflexivity | reflexivity ].
    + rewrite IH; split; intro H; [ right; exact H | destruct H; [ discriminate | exact H ] ].
    + rewrite IH; split; intro H; [ right; exact H | destruct H; [ discriminate | exact H ] ].
Qed.

Lemma has_pending_false_iff_not_in :
  forall obs : list obligation_state,
    has_pending_obligation obs = false <-> ~ In Obs_pending obs.
Proof.
  intro obs.
  split; intro H.
  - intro Hin. apply has_pending_iff_in in Hin. rewrite H in Hin. discriminate.
  - destruct (has_pending_obligation obs) eqn:E; [ | reflexivity ].
    exfalso. apply H. apply has_pending_iff_in. exact E.
Qed.

Lemma has_pending_arrived_equiv :
  forall obs1 obs2,
    Forall2 arrived_equiv obs1 obs2 ->
    has_pending_obligation obs1 = has_pending_obligation obs2.
Proof.
  intros obs1 obs2 H.
  induction H as [ | a b l1 l2 Hab Hrest IH ]; simpl.
  - reflexivity.
  - destruct Hab as [[Ha Hb] | [[Ha | Ha] [Hb | Hb]]]; subst; simpl;
      try reflexivity; exact IH.
Qed.

Theorem derive_awaiting_characterization_iff :
  (forall obs, derive_awaiting obs = Aw_no_receipts <-> obs = []) /\
  (forall obs, derive_awaiting obs = Aw_receipt_pending <-> In Obs_pending obs) /\
  (forall obs, derive_awaiting obs = Aw_receipts_arrived <-> obs <> [] /\ ~ In Obs_pending obs) /\
  (forall obs1 obs2,
     Forall2 arrived_equiv obs1 obs2 ->
     derive_awaiting obs1 = derive_awaiting obs2).
Proof.
  split; [| split; [| split]].
  - intro obs; destruct obs as [ | ob rest ]; unfold derive_awaiting.
    + split; intro; reflexivity.
    + destruct (has_pending_obligation (ob :: rest)); split; intro H; discriminate.
  - intro obs; destruct obs as [ | ob rest ]; unfold derive_awaiting.
    + split; intro H; [ discriminate | contradiction ].
    + destruct (has_pending_obligation (ob :: rest)) eqn:E.
      * split; intro H; [ apply has_pending_iff_in; exact E | reflexivity ].
      * split; intro H; [ discriminate | ].
        apply has_pending_iff_in in H. rewrite E in H. discriminate.
  - intro obs; destruct obs as [ | ob rest ]; unfold derive_awaiting.
    + split; intro H; [ discriminate | destruct H as [H _]; contradiction ].
    + destruct (has_pending_obligation (ob :: rest)) eqn:E.
      * split; intro H; [ discriminate | ].
        destruct H as [_ Hnot]. exfalso. apply Hnot.
        apply has_pending_iff_in. exact E.
      * split; intro H; [ | reflexivity ].
        split; [ discriminate | apply has_pending_false_iff_not_in; exact E ].
  - intros obs1 obs2 H.
    pose proof (has_pending_arrived_equiv obs1 obs2 H) as Hp.
    destruct H as [ | a b l1 l2 Hab Hrest ]; unfold derive_awaiting.
    + reflexivity.
    + rewrite Hp. reflexivity.
Qed.

(* ── Theorem 3: Exact 15-cell characterization of derive_task ──────── *)

Theorem derive_task_characterization_iff :
  (forall op aw, derive_task op aw = Tk_queued <-> op = Op_queued /\ aw = Aw_no_receipts) /\
  (forall op aw, derive_task op aw = Tk_waiting <-> op = Op_queued /\ aw = Aw_receipt_pending) /\
  (forall op aw, derive_task op aw = Tk_ready <-> op = Op_queued /\ aw = Aw_receipts_arrived) /\
  (forall op aw, derive_task op aw = Tk_running <-> op = Op_running) /\
  (forall op aw, derive_task op aw = Tk_succeeded <-> op = Op_succeeded) /\
  (forall op aw, derive_task op aw = Tk_failed <-> op = Op_failed) /\
  (forall op aw, derive_task op aw = Tk_cancelled <-> op = Op_cancelled).
Proof.
  split; [| split; [| split; [| split; [| split; [| split]]]]].
  - intros op aw; destruct op, aw; simpl;
      (split; [ intro H; try discriminate; split; reflexivity
              | intros [H1 H2]; try discriminate; reflexivity ]).
  - intros op aw; destruct op, aw; simpl;
      (split; [ intro H; try discriminate; split; reflexivity
              | intros [H1 H2]; try discriminate; reflexivity ]).
  - intros op aw; destruct op, aw; simpl;
      (split; [ intro H; try discriminate; split; reflexivity
              | intros [H1 H2]; try discriminate; reflexivity ]).
  - intros op aw; destruct op, aw; simpl;
      (split; intro H; try discriminate; reflexivity).
  - intros op aw; destruct op, aw; simpl;
      (split; intro H; try discriminate; reflexivity).
  - intros op aw; destruct op, aw; simpl;
      (split; intro H; try discriminate; reflexivity).
  - intros op aw; destruct op, aw; simpl;
      (split; intro H; try discriminate; reflexivity).
Qed.

(* ── Theorem 4: Moves_to is strictly irreflexive & apply_step sound ── *)

Theorem moves_to_irreflexive_and_apply_step_sound :
  (forall t ev t', step t ev = Out_moves_to t' -> t' <> t) /\
  (forall t ev,
     apply_step t ev <> t <->
     exists t', step t ev = Out_moves_to t' /\ apply_step t ev = t').
Proof.
  split.
  - intros t ev t' H.
    destruct t; destruct_ev ev; simpl in H; try discriminate;
      inversion H; discriminate.
  - intros t ev; unfold apply_step.
    destruct (step t ev) as [ next_t | | ] eqn:E.
    + split.
      * intros _. exists next_t; split; reflexivity.
      * intros [t' [Ht Heq]]. inversion Ht; subst.
        destruct t; destruct_ev ev; simpl in E; try discriminate;
          inversion E; discriminate.
    + split; [ intro H; contradiction | intros [t' [Ht _]]; discriminate ].
    + split; [ intro H; contradiction | intros [t' [Ht _]]; discriminate ].
Qed.

(* ── Theorem 5: Tk_queued is strictly initial (no re-entry) ────────── *)

Theorem queued_strictly_initial_no_reentry :
  forall t ev, step t ev <> Out_moves_to Tk_queued.
Proof.
  intros t ev.
  destruct t; destruct_ev ev; simpl; discriminate.
Qed.

(* ── Theorem 6: Claim iff Queued or Ready (refutes B1 at table level) *)

Theorem claim_iff_claimable_queued_or_ready :
  (forall t out,
     step t Ev_claim = out <->
     ((t = Tk_queued \/ t = Tk_ready) /\ out = Out_moves_to Tk_running) \/
     ((t = Tk_waiting \/ t = Tk_running \/ t = Tk_succeeded \/
       t = Tk_failed \/ t = Tk_cancelled) /\ out = Out_rejected)) /\
  (forall t ev,
     step t ev = Out_moves_to Tk_running <->
     (t = Tk_queued \/ t = Tk_ready) /\ ev = Ev_claim).
Proof.
  split.
  - intros t out; destruct t; simpl;
      (split;
       [ intro H; subst;
         first
           [ left; split; [ first [ left; reflexivity | right; reflexivity ] | reflexivity ]
           | right; split;
             [ first
                 [ left; reflexivity
                 | right; left; reflexivity
                 | right; right; left; reflexivity
                 | right; right; right; left; reflexivity
                 | right; right; right; right; reflexivity ]
             | reflexivity ] ]
       | intros [[[H | H] Ho] | [[H | [H | [H | [H | H]]]] Ho]];
         try discriminate; subst; reflexivity ]).
  - intros t ev; destruct t; destruct_ev ev; simpl;
      (split;
       [ intro H; (discriminate || (split; [ first [ left; reflexivity | right; reflexivity ] | reflexivity ]))
       | intros [[Ht | Ht] Hev]; try discriminate; reflexivity ]).
Qed.

(* ── Theorem 7: Wait iff Running + receipt presence dispatch ───────── *)

Theorem wait_iff_running_and_presence_dispatch :
  (forall t rp,
     step t (Ev_wait rp) = Out_moves_to Tk_ready <->
     t = Tk_running /\ rp = Rp_written) /\
  (forall t rp,
     step t (Ev_wait rp) = Out_moves_to Tk_waiting <->
     t = Tk_running /\ rp = Rp_not_written) /\
  (forall t rp,
     step t (Ev_wait rp) = Out_rejected <->
     t <> Tk_running) /\
  (forall t ev,
     step t ev = Out_moves_to Tk_waiting <->
     t = Tk_running /\ ev = Ev_wait Rp_not_written).
Proof.
  split; [| split; [| split]].
  - intros t rp; destruct t, rp; simpl;
      (split; [ intro H; try discriminate; split; reflexivity
              | intros [Ht Hrp]; try discriminate; reflexivity ]).
  - intros t rp; destruct t, rp; simpl;
      (split; [ intro H; try discriminate; split; reflexivity
              | intros [Ht Hrp]; try discriminate; reflexivity ]).
  - intros t rp; destruct t, rp; simpl;
      (split; intro H; try discriminate; try contradiction; reflexivity).
  - intros t ev; destruct t; destruct_ev ev; simpl;
      (split; [ intro H; try discriminate; split; reflexivity
              | intros [Ht Hev]; try discriminate; reflexivity ]).
Qed.

(* ── Theorem 8: Resolve iff Waiting -> Ready else Stays ────────────── *)

Theorem resolve_iff_waiting_to_ready_else_stays :
  (forall t,
     (t = Tk_waiting -> step t Ev_resolve = Out_moves_to Tk_ready) /\
     (t <> Tk_waiting -> step t Ev_resolve = Out_stays) /\
     step t Ev_resolve <> Out_rejected) /\
  (forall t ev,
     step t ev = Out_moves_to Tk_ready <->
     (t = Tk_waiting /\ ev = Ev_resolve) \/
     (t = Tk_running /\ ev = Ev_wait Rp_written)).
Proof.
  split.
  - intro t; destruct t; simpl;
      repeat split; try discriminate; intro H; try discriminate; try contradiction; reflexivity.
  - intros t ev; destruct t; destruct_ev ev; simpl;
      (split;
       [ intro H; try discriminate;
         first [ left; split; reflexivity | right; split; reflexivity ]
       | intros [[Ht Hev] | [Ht Hev]]; try discriminate; reflexivity ]).
Qed.

(* ── Theorem 9: Complete, Fail, and Restart iff Running ────────────── *)

Theorem complete_fail_and_restart_iff_running :
  (forall t,
     (step t Ev_complete = Out_moves_to Tk_succeeded <-> t = Tk_running) /\
     (step t Ev_complete = Out_rejected <-> t <> Tk_running)) /\
  (forall t,
     (step t Ev_fail = Out_moves_to Tk_failed <-> t = Tk_running) /\
     (step t Ev_fail = Out_rejected <-> t <> Tk_running)) /\
  (forall t,
     (step t Ev_restart = Out_moves_to Tk_failed <-> t = Tk_running) /\
     (step t Ev_restart = Out_stays <-> t <> Tk_running)) /\
  (forall t ev,
     step t ev = Out_moves_to Tk_succeeded <->
     t = Tk_running /\ ev = Ev_complete) /\
  (forall t ev,
     step t ev = Out_moves_to Tk_failed <->
     t = Tk_running /\ (ev = Ev_fail \/ ev = Ev_restart)).
Proof.
  split; [| split; [| split; [| split]]].
  - intro t; destruct t; simpl;
      split; (split; intro H; try discriminate; try contradiction; reflexivity).
  - intro t; destruct t; simpl;
      split; (split; intro H; try discriminate; try contradiction; reflexivity).
  - intro t; destruct t; simpl;
      split; (split; intro H; try discriminate; try contradiction; reflexivity).
  - intros t ev; destruct t; destruct_ev ev; simpl;
      (split; [ intro H; try discriminate; split; reflexivity
              | intros [Ht Hev]; try discriminate; reflexivity ]).
  - intros t ev; destruct t; destruct_ev ev; simpl;
      (split;
       [ intro H; (discriminate || (split; [ reflexivity | first [ left; reflexivity | right; reflexivity ] ]))
       | intros [Ht [Hev | Hev]]; try discriminate; reflexivity ]).
Qed.

(* ── Theorem 10: Cancel iff queued-row state (Queued/Waiting/Ready) ── *)

Theorem cancel_iff_queued_row_not_running_or_terminal :
  (forall t,
     step t Ev_cancel = Out_moves_to Tk_cancelled <->
     t = Tk_queued \/ t = Tk_waiting \/ t = Tk_ready) /\
  (forall t,
     step t Ev_cancel = Out_rejected <->
     t = Tk_running \/ t = Tk_succeeded \/ t = Tk_failed \/ t = Tk_cancelled) /\
  (forall t ev,
     step t ev = Out_moves_to Tk_cancelled <->
     (t = Tk_queued \/ t = Tk_waiting \/ t = Tk_ready) /\ ev = Ev_cancel).
Proof.
  split; [| split].
  - intro t; destruct t; simpl;
      (split;
       [ intro H; try discriminate;
         first [ left; reflexivity | right; left; reflexivity | right; right; reflexivity ]
       | intros [H | [H | H]]; try discriminate; reflexivity ]).
  - intro t; destruct t; simpl;
      (split;
       [ intro H; try discriminate;
         first
           [ left; reflexivity
           | right; left; reflexivity
           | right; right; left; reflexivity
           | right; right; right; reflexivity ]
       | intros [H | [H | [H | H]]]; try discriminate; reflexivity ]).
  - intros t ev; destruct t; destruct_ev ev; simpl;
      (split;
       [ intro H; (discriminate || (split; [ first [ left; reflexivity | right; left; reflexivity | right; right; reflexivity ] | reflexivity ]))
       | intros [[Ht | [Ht | Ht]] Hev]; try discriminate; reflexivity ]).
Qed.

(* ── Theorem 11: Terminal states are absorbing with exact row shape ── *)

Theorem terminal_states_absorbing_and_exact_row :
  forall t ev,
    (t = Tk_succeeded \/ t = Tk_failed \/ t = Tk_cancelled) ->
    (~ exists t', step t ev = Out_moves_to t') /\
    apply_step t ev = t /\
    (step t ev = Out_stays <-> ev = Ev_resolve \/ ev = Ev_restart) /\
    (step t ev = Out_rejected <->
       ev = Ev_claim \/
       ev = Ev_wait Rp_written \/
       ev = Ev_wait Rp_not_written \/
       ev = Ev_complete \/
       ev = Ev_fail \/
       ev = Ev_cancel).
Proof.
  intros t ev Hterm.
  destruct Hterm as [Ht | [Ht | Ht]]; subst t; destruct_ev ev; simpl;
    unfold apply_step; simpl.
  all: repeat split;
    try reflexivity;
    try discriminate;
    try (intros [? H]; discriminate);
    try (intro H; try discriminate;
         first
           [ left; reflexivity
           | right; reflexivity
           | right; left; reflexivity
           | right; right; left; reflexivity
           | right; right; right; left; reflexivity
           | right; right; right; right; left; reflexivity
           | right; right; right; right; right; reflexivity ]);
    try (intros [H | H]; discriminate);
    try (intros [H | [H | [H | [H | [H | H]]]]]; discriminate).
Qed.

(* ── Theorem 12: Exact iff for Stays and Rejected across all 56 cells *)

Theorem stays_and_rejected_complete_characterization_iff :
  (forall t ev,
     step t ev = Out_stays <->
     (ev = Ev_resolve /\ t <> Tk_waiting) \/
     (ev = Ev_restart /\ t <> Tk_running)) /\
  (forall t ev,
     step t ev = Out_rejected <->
     (ev = Ev_claim /\ t <> Tk_queued /\ t <> Tk_ready) \/
     ((ev = Ev_wait Rp_written \/ ev = Ev_wait Rp_not_written) /\ t <> Tk_running) \/
     ((ev = Ev_complete \/ ev = Ev_fail) /\ t <> Tk_running) \/
     (ev = Ev_cancel /\
      (t = Tk_running \/ t = Tk_succeeded \/ t = Tk_failed \/ t = Tk_cancelled))).
Proof.
  split.
  - intros t ev; destruct t; destruct_ev ev; simpl;
      (split;
       [ intro H; try discriminate;
         first [ left; split; [ reflexivity | discriminate ]
               | right; split; [ reflexivity | discriminate ] ]
       | intros [[Hev Hnt] | [Hev Hnt]];
         try discriminate; try contradiction; reflexivity ]).
  - intros t ev; destruct t; destruct_ev ev; simpl;
      (split;
       [ intro H; try discriminate;
         first
           [ left; repeat split; discriminate
           | right; left; split; [ first [ left; reflexivity | right; reflexivity ] | discriminate ]
           | right; right; left; split; [ first [ left; reflexivity | right; reflexivity ] | discriminate ]
           | right; right; right; split;
             [ reflexivity
             | first
                 [ left; reflexivity
                 | right; left; reflexivity
                 | right; right; left; reflexivity
                 | right; right; right; reflexivity ] ] ]
       | intros [[Hev [H1 H2]]
                | [[[Hev | Hev] Hnt]
                  | [[[Hev | Hev] Hnt]
                    | [Hev [Ht | [Ht | [Ht | Ht]]]]]]];
         try discriminate; try contradiction; reflexivity ]).
Qed.

(* ── Theorem 13: Store row + obligations projection commutes w/ step ─ *)

Theorem store_projection_commutes_with_step :
  (* Submit: fresh queued row with no obligations -> Tk_queued *)
  derive_task Op_queued (derive_awaiting []) = Tk_queued /\
  (* Claim from Queued or Ready (any non-pending obligation list) -> Tk_running *)
  (forall obs,
     ~ In Obs_pending obs ->
     step (derive_task Op_queued (derive_awaiting obs)) Ev_claim =
       Out_moves_to (derive_task Op_running (derive_awaiting obs))) /\
  (* Claim blocked whenever any obligation is pending *)
  (forall obs,
     In Obs_pending obs ->
     step (derive_task Op_queued (derive_awaiting obs)) Ev_claim = Out_rejected) /\
  (* Defer Running with pending obligation -> Tk_waiting *)
  (forall obs_before obs_after,
     In Obs_pending obs_after ->
     step (derive_task Op_running (derive_awaiting obs_before)) (Ev_wait Rp_not_written) =
       Out_moves_to (derive_task Op_queued (derive_awaiting obs_after))) /\
  (* Defer Running with non-empty all-arrived obligations -> Tk_ready *)
  (forall obs_before obs_after,
     obs_after <> [] ->
     ~ In Obs_pending obs_after ->
     step (derive_task Op_running (derive_awaiting obs_before)) (Ev_wait Rp_written) =
       Out_moves_to (derive_task Op_queued (derive_awaiting obs_after))) /\
  (* Resolve all pending obligations with either Receipt_in_outbox or Source_lost -> Tk_ready *)
  (forall obs res,
     In Obs_pending obs ->
     (res = Obs_in_outbox \/ res = Obs_source_lost) ->
     step (derive_task Op_queued (derive_awaiting obs)) Ev_resolve =
       Out_moves_to (derive_task Op_queued (derive_awaiting (resolve_all_pending res obs)))) /\
  (* Cancel any queued row clears obligations and projects to Tk_cancelled *)
  (forall obs,
     step (derive_task Op_queued (derive_awaiting obs)) Ev_cancel =
       Out_moves_to (derive_task Op_cancelled (derive_awaiting []))).
Proof.
  destruct derive_awaiting_characterization_iff as [Haw_nil [Haw_pend [Haw_arr _]]].
  split; [| split; [| split; [| split; [| split; [| split]]]]].
  - reflexivity.
  - intros obs Hnp.
    destruct obs as [ | ob rest ].
    + reflexivity.
    + assert (Ha : derive_awaiting (ob :: rest) = Aw_receipts_arrived).
      { apply Haw_arr; split; [ discriminate | exact Hnp ]. }
      rewrite Ha; reflexivity.
  - intros obs Hp.
    assert (Ha : derive_awaiting obs = Aw_receipt_pending) by (apply Haw_pend; exact Hp).
    rewrite Ha; reflexivity.
  - intros obs_before obs_after Hp.
    assert (Ha : derive_awaiting obs_after = Aw_receipt_pending) by (apply Haw_pend; exact Hp).
    rewrite Ha.
    destruct (derive_awaiting obs_before); reflexivity.
  - intros obs_before obs_after Hne Hnp.
    assert (Ha : derive_awaiting obs_after = Aw_receipts_arrived)
      by (apply Haw_arr; split; assumption).
    rewrite Ha.
    destruct (derive_awaiting obs_before); reflexivity.
  - intros obs res Hp Hres.
    assert (Ha1 : derive_awaiting obs = Aw_receipt_pending) by (apply Haw_pend; exact Hp).
    rewrite Ha1.
    assert (Hne : resolve_all_pending res obs <> []).
    { destruct obs; [ contradiction | discriminate ]. }
    assert (Hnp : ~ In Obs_pending (resolve_all_pending res obs)).
    { unfold resolve_all_pending. rewrite in_map_iff.
      intros [x [Hx _]].
      destruct x; [ destruct Hres; subst; discriminate | discriminate | discriminate ]. }
    assert (Ha2 : derive_awaiting (resolve_all_pending res obs) = Aw_receipts_arrived)
      by (apply Haw_arr; split; assumption).
    rewrite Ha2; reflexivity.
  - intro obs.
    destruct (derive_awaiting obs); reflexivity.
Qed.

(* ── Theorem 14: Action-driven composite safety + 6 bug models ── *)

Ltac split9 :=
  split; [| split; [| split; [| split; [| split; [| split; [| split; [| split]]]]]]].

Ltac rw_step_tac ctor :=
  eapply Rw_reach_step;
  [ eapply ctor; (reflexivity || (let H := fresh in intro H; discriminate))
  | simpl ].

Ltac close_rw_inv :=
  repeat split; try reflexivity; try discriminate;
  try (intros _; reflexivity);
  try (let Hx := fresh in intro Hx; discriminate);
  try (let Hx := fresh in intros [Hx | Hx]; discriminate);
  try (let Hx := fresh in intros [Hx | [Hx | Hx]]; discriminate);
  try (let Hx := fresh in let Hy := fresh in intros [Hx Hy]; discriminate);
  try (match goal with
       | Hfin : Some _ = Some ?ft |- _ =>
           inversion Hfin; subst ft;
           first [ reflexivity
                 | left; reflexivity
                 | right; left; reflexivity
                 | right; right; reflexivity ]
       end).

Theorem composite_slot_ownership_safety_and_bug_models :
  rw_safety_inv init_rw_composite /\
  (forall s s',
     rw_safety_inv s ->
     rw_step s s' ->
     rw_safety_inv s') /\
  (* Bug B1: ClaimWhileWaiting from a reachable pre-state violates ClaimedHasReceipt and is rejected by rw_step *)
  (let s := mk_rw_composite Tk_waiting true true Rq_running Sl_free false None in
   let s' := mk_rw_composite Tk_running false true Rq_running Sl_task false None in
   rw_reachable init_rw_composite s /\
   rw_safety_inv s /\
   bug_b1_claim_while_waiting s s' /\
   ~ rw_step s s' /\
   ~ inv_claimed_has_receipt s') /\
  (* Bug B3: PatrolStartLoadsAll from a reachable pre-state breaks patrol unowned-load
     invariant (rejected by rw_step) and subsequent PatrolEnd violates ReadyHasReceipt *)
  (let s0 := mk_rw_composite Tk_ready true true Rq_written Sl_free false None in
   let s1 := mk_rw_composite Tk_ready true true Rq_written Sl_patrol true None in
   let s2 := mk_rw_composite Tk_ready true true Rq_acked Sl_free false None in
   rw_reachable init_rw_composite s0 /\
   rw_safety_inv s0 /\
   bug_b3_patrol_unfiltered_load s0 s1 /\
   ~ rw_step s0 s1 /\
   ~ inv_patrol_loaded_unowned s1 /\
   rw_step s1 s2 /\
   ~ inv_ready_has_receipt s2) /\
  (* Bug B4: ReviveFromStaleIndex from a reachable pre-state violates TerminalIsFinal and is rejected *)
  (let s := mk_rw_composite Tk_cancelled false false Rq_written Sl_free false (Some Tk_cancelled) in
   let s' := mk_rw_composite Tk_ready true true Rq_written Sl_free false (Some Tk_cancelled) in
   rw_reachable init_rw_composite s /\
   rw_safety_inv s /\
   bug_b4_revive_cancelled s s' /\
   ~ rw_step s s' /\
   ~ inv_terminal_is_final s') /\
  (* Bug B5: CancelKeepsOwner from a reachable pre-state violates OwnerIsLive and is rejected *)
  (let s := mk_rw_composite Tk_waiting true true Rq_running Sl_free false None in
   let s' := mk_rw_composite Tk_cancelled false true Rq_running Sl_free false (Some Tk_cancelled) in
   rw_reachable init_rw_composite s /\
   rw_safety_inv s /\
   bug_b5_cancel_keeps_owner s s' /\
   ~ rw_step s s' /\
   ~ inv_owner_is_live s') /\
  (* Bug B6: RestartLosesRequest from a reachable pre-state violates WaitingHasSource and is rejected *)
  (let s := mk_rw_composite Tk_waiting true true Rq_running Sl_free false None in
   let s' := mk_rw_composite Tk_waiting true true Rq_lost Sl_free false None in
   rw_reachable init_rw_composite s /\
   rw_safety_inv s /\
   bug_b6_restart_loses_request s s' /\
   ~ rw_step s s' /\
   ~ inv_waiting_has_source s') /\
  (* Bug B7: DuplicateResolveRequeues from a reachable pre-state violates SlotMatchesTask and is rejected *)
  (let s := mk_rw_composite Tk_running false true Rq_written Sl_task true None in
   let s' := mk_rw_composite Tk_ready true true Rq_written Sl_task true None in
   rw_reachable init_rw_composite s /\
   rw_safety_inv s /\
   bug_b7_duplicate_resolve_requeues s s' /\
   ~ rw_step s s' /\
   ~ inv_slot_matches_task s').
Proof.
  split; [| split; [| split; [| split; [| split; [| split; [| split]]]]]].
  - (* init_rw_composite satisfies rw_safety_inv *)
    unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
      inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
      inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
      inv_queued_owns_none, init_rw_composite; simpl.
    close_rw_inv; try (intros ft Hfin; discriminate).
  - (* Inductive step over all 15 action rules of rw_step *)
    intros s s' Hinv Hstep.
    destruct Hinv as [Hslot [Hown [Hwait_req [Hwait_src [Hready [Hclaim [Hterm [Hpat Hqown]]]]]]]].
    inversion Hstep; subst;
      destruct s as [tk aw ow rq sl ld fin];
      unfold inv_slot_matches_task, inv_owner_is_live, inv_waiting_has_request,
        inv_waiting_has_source, inv_ready_has_receipt, inv_claimed_has_receipt,
        inv_terminal_is_final, inv_patrol_loaded_unowned, inv_queued_owns_none in *;
      simpl in *.
    + (* Rw_claim *)
      destruct Hterm as [Hterm_fin _].
      destruct tk; simpl in H0; try discriminate; inversion H0; subst t';
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl.
      * (* Tk_queued -> Tk_running *)
        close_rw_inv;
          try (match goal with Hfin : fin = Some ?ft |- _ => destruct (Hterm_fin ft Hfin) as [Htk [Hft | [Hft | Hft]]]; subst ft; discriminate end).
        intros [_ How].
        specialize (Hqown eq_refl). rewrite Hqown in How. discriminate.
      * (* Tk_ready -> Tk_running *)
        close_rw_inv;
          try (match goal with Hfin : fin = Some ?ft |- _ => destruct (Hterm_fin ft Hfin) as [Htk [Hft | [Hft | Hft]]]; subst ft; discriminate end).
        intros [_ _]. apply Hready. reflexivity.
    + (* Rw_start_run *)
      subst rq;
      unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      split9; try assumption.
      * intro Htk; left; reflexivity.
      * intro Htk; specialize (Hready Htk); discriminate.
      * intros [Htk How]; specialize (Hclaim (conj Htk How)); discriminate.
    + (* Rw_retain *)
      unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      split9; try assumption.
      * intro Htk; right; right; reflexivity.
      * intros _; reflexivity.
      * intros _; reflexivity.
    + (* Rw_end_without_receipt *)
      subst rq;
      unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      split9; try assumption.
      * intro Htk; right; left; reflexivity.
      * intro Htk; specialize (Hready Htk); discriminate.
      * intros [Htk How]; specialize (Hclaim (conj Htk How)); discriminate.
    + (* Rw_recover_unfinished *)
      unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      split9; try assumption.
      * intro Htk; right; right; reflexivity.
      * intros _; reflexivity.
      * intros _; reflexivity.
    + (* Rw_wait_written *)
      destruct Hterm as [Hterm_fin _].
      destruct tk; simpl in H2; try discriminate; inversion H2; subst t';
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intros _; right; reflexivity);
        try (intros _; exact H0);
        try (match goal with Hfin : fin = Some ?ft |- _ => destruct (Hterm_fin ft Hfin) as [Htk [Hft | [Hft | Hft]]]; subst ft; discriminate end).
    + (* Rw_wait_not_written *)
      destruct Hterm as [Hterm_fin _].
      destruct tk; simpl in H2; try discriminate; inversion H2; subst t';
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intros _; left; reflexivity);
        try (intros _; left; exact H0);
        try (match goal with Hfin : fin = Some ?ft |- _ => destruct (Hterm_fin ft Hfin) as [Htk [Hft | [Hft | Hft]]]; subst ft; discriminate end).
    + (* Rw_resolve *)
      subst rq;
      destruct Hslot as [Hslot_lr _].
      destruct Hwait_req as [[Hwr_lr _] Hwr_own].
      destruct Hterm as [Hterm_fin _].
      destruct tk; simpl in H0; try discriminate; inversion H0; subst t';
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl.
      close_rw_inv; try assumption;
        try (intro Hsl; apply Hslot_lr in Hsl; discriminate);
        try (intros _; apply Hwr_lr; left; reflexivity);
        try (intros _; right; reflexivity);
        try (match goal with Hfin : fin = Some ?ft |- _ => destruct (Hterm_fin ft Hfin) as [Htk [Hft | [Hft | Hft]]]; subst ft; discriminate end).
    + (* Rw_complete *)
      destruct Hwait_req as [[_ Hwr_rl] _].
      destruct tk; simpl in H0; try discriminate; inversion H0; subst t';
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intro Haw; destruct (Hwr_rl Haw) as [Htk | Htk]; discriminate).
    + (* Rw_fail *)
      destruct Hwait_req as [[_ Hwr_rl] _].
      destruct tk; simpl in H0; try discriminate; inversion H0; subst t';
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intro Haw; destruct (Hwr_rl Haw) as [Htk | Htk]; discriminate).
    + (* Rw_cancel *)
      destruct Hslot as [Hslot_lr _].
      destruct tk; simpl in H; try discriminate; inversion H; subst t';
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl;
        close_rw_inv;
        try (intro Hsl; apply Hslot_lr in Hsl; discriminate).
    + (* Rw_patrol_start *)
      unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      split9; try assumption.
      * split; [ intro Hsl; discriminate | intro Htk; destruct Hslot as [_ Hslot_rl]; apply Hslot_rl in Htk; rewrite H in Htk; discriminate ].
      * intros [_ Hld]. destruct ow; [ discriminate | reflexivity ].
    + (* Rw_patrol_end *)
      destruct Hslot as [_ Hslot_rl].
      assert (Hnot_run : tk <> Tk_running).
      { intro Htk. apply Hslot_rl in Htk. rewrite H in Htk. discriminate. }
      unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      split9; try assumption.
      * split; [ intro Hsl; discriminate | intro Htk; exfalso; apply Hnot_run; exact Htk ].
      * intro Htk.
        destruct ld.
        -- destruct Hwait_req as [[Hwr_lr _] Hwr_own].
           assert (How : ow = false) by (apply Hpat; split; [ exact H | reflexivity ]).
           assert (Haw : aw = true) by (apply Hwr_lr; left; exact Htk).
           specialize (Hwr_own Haw). rewrite How in Hwr_own. discriminate.
        -- simpl. apply Hwait_src; exact Htk.
      * intro Htk.
        destruct ld.
        -- destruct Hwait_req as [[Hwr_lr _] Hwr_own].
           assert (How : ow = false) by (apply Hpat; split; [ exact H | reflexivity ]).
           assert (Haw : aw = true) by (apply Hwr_lr; right; exact Htk).
           specialize (Hwr_own Haw). rewrite How in Hwr_own. discriminate.
        -- simpl. apply Hready; exact Htk.
      * intros [Htk _]. exfalso. apply Hnot_run; exact Htk.
      * intros [Hsl _]; discriminate.
    + (* Rw_restart_running *)
      destruct Hwait_req as [[_ Hwr_rl] _].
      destruct tk; simpl in H; try discriminate; inversion H; subst t';
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intro Haw; destruct (Hwr_rl Haw) as [Htk | Htk]; discriminate).
    + (* Rw_restart_nonrunning *)
      destruct tk; simpl in H; try discriminate;
        unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
          inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
          inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
          inv_queued_owns_none; simpl;
        split9; try assumption;
        try (split; intro Hx; discriminate);
        try (intro Hx; discriminate);
        try (intros [Hx _]; discriminate).
      * (* Tk_waiting *)
        intros _. destruct (Hwait_src eq_refl) as [Hr | [Hr | Hr]]; subst rq; simpl;
          first [ right; left; reflexivity | right; right; reflexivity ].
      * (* Tk_ready *)
        intros _. rewrite (Hready eq_refl). reflexivity.
  - (* Bug B1 *)
    split; [| split; [| split; [| split]]].
    + rw_step_tac Rw_claim.
      rw_step_tac Rw_start_run.
      rw_step_tac Rw_wait_not_written.
      apply Rw_reach_refl.
    + unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intros _; left; reflexivity);
        try (intros ft Hfin; discriminate).
    + unfold bug_b1_claim_while_waiting; repeat split; reflexivity.
    + intro Hstep; inversion Hstep; simpl in *; try discriminate.
    + intro Hcl. specialize (Hcl (conj eq_refl eq_refl)). simpl in Hcl. discriminate.
  - (* Bug B3 *)
    split; [| split; [| split; [| split; [| split; [| split]]]]].
    + rw_step_tac Rw_claim.
      rw_step_tac Rw_start_run.
      rw_step_tac Rw_retain.
      rw_step_tac Rw_wait_written.
      apply Rw_reach_refl.
    + unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intros _; right; reflexivity);
        try (intros ft Hfin; discriminate).
    + unfold bug_b3_patrol_unfiltered_load; repeat split; reflexivity.
    + intro Hstep; inversion Hstep; simpl in *; try discriminate.
    + intro Hpat. specialize (Hpat (conj eq_refl eq_refl)). simpl in Hpat. discriminate.
    + apply (Rw_patrol_end (mk_rw_composite Tk_ready true true Rq_written Sl_patrol true None) eq_refl).
    + intro Hr. specialize (Hr eq_refl). simpl in Hr. discriminate.
  - (* Bug B4 *)
    split; [| split; [| split; [| split]]].
    + rw_step_tac Rw_claim.
      rw_step_tac Rw_start_run.
      rw_step_tac Rw_wait_not_written.
      rw_step_tac Rw_cancel.
      rw_step_tac Rw_retain.
      apply Rw_reach_refl.
    + unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intros ft Hfin; inversion Hfin; subst; split; [ reflexivity | right; right; reflexivity ]).
    + unfold bug_b4_revive_cancelled; repeat split; reflexivity.
    + intro Hstep; inversion Hstep; simpl in *; try discriminate.
    + intros [Hfin _].
      destruct (Hfin Tk_cancelled eq_refl) as [Htk _].
      simpl in Htk. discriminate.
  - (* Bug B5 *)
    split; [| split; [| split; [| split]]].
    + rw_step_tac Rw_claim.
      rw_step_tac Rw_start_run.
      rw_step_tac Rw_wait_not_written.
      apply Rw_reach_refl.
    + unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intros _; left; reflexivity);
        try (intros ft Hfin; discriminate).
    + unfold bug_b5_cancel_keeps_owner; split; [ left; reflexivity | reflexivity ].
    + intro Hstep; inversion Hstep; simpl in *; try discriminate.
    + intro Hown.
      assert (Hdisj : Tk_cancelled = Tk_succeeded \/ Tk_cancelled = Tk_failed \/ Tk_cancelled = Tk_cancelled)
        by (right; right; reflexivity).
      specialize (Hown Hdisj). simpl in Hown. discriminate.
  - (* Bug B6 *)
    split; [| split; [| split; [| split]]].
    + rw_step_tac Rw_claim.
      rw_step_tac Rw_start_run.
      rw_step_tac Rw_wait_not_written.
      apply Rw_reach_refl.
    + unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intros _; left; reflexivity);
        try (intros ft Hfin; discriminate).
    + unfold bug_b6_restart_loses_request; repeat split; reflexivity.
    + intro Hstep; inversion Hstep; simpl in *; try discriminate.
    + intro Hsrc.
      destruct (Hsrc eq_refl) as [H | [H | H]]; simpl in H; discriminate.
  - (* Bug B7 *)
    split; [| split; [| split; [| split]]].
    + rw_step_tac Rw_claim.
      rw_step_tac Rw_start_run.
      rw_step_tac Rw_retain.
      rw_step_tac Rw_wait_written.
      rw_step_tac Rw_claim.
      apply Rw_reach_refl.
    + unfold rw_safety_inv, inv_slot_matches_task, inv_owner_is_live,
        inv_waiting_has_request, inv_waiting_has_source, inv_ready_has_receipt,
        inv_claimed_has_receipt, inv_terminal_is_final, inv_patrol_loaded_unowned,
        inv_queued_owns_none; simpl.
      close_rw_inv;
        try (intros ft Hfin; discriminate).
    + unfold bug_b7_duplicate_resolve_requeues; repeat split; reflexivity.
    + intro Hstep; inversion Hstep; simpl in *; try discriminate.
    + intros [Hsl _]. specialize (Hsl eq_refl). simpl in Hsl. discriminate.
Qed.

(* ── Theorem 15: Composite reachability guards & bounded completion ─ *)

Theorem universal_bounded_completion_and_wait_resume_reachability :
  (* Explicit 5-step task-level WaitThenSucceed trace *)
  valid_moves_trace Tk_queued
    [ Ev_claim; Ev_wait Rp_not_written; Ev_resolve; Ev_claim; Ev_complete ]
    Tk_succeeded /\
  (* Composite reachability guard WaitThenSucceed *)
  rw_reachable init_rw_composite
    (mk_rw_composite Tk_succeeded false false Rq_acked Sl_free false (Some Tk_succeeded)) /\
  (* Composite reachability guard WaitOnOrphan *)
  rw_reachable init_rw_composite
    (mk_rw_composite Tk_waiting true true Rq_orphaned Sl_free false None) /\
  (* Composite reachability guard LateReceiptAfterCancel *)
  rw_reachable init_rw_composite
    (mk_rw_composite Tk_cancelled false false Rq_written Sl_free false (Some Tk_cancelled)) /\
  (* Universal <= 3-step reachability to Tk_succeeded from every non-terminal state *)
  (forall t,
     (t = Tk_queued \/ t = Tk_waiting \/ t = Tk_ready \/ t = Tk_running) ->
     exists evs,
       length evs <= 3 /\
       valid_moves_trace t evs Tk_succeeded) /\
  (* Universal 1-step cancellation from every queued-row state *)
  (forall t,
     (t = Tk_queued \/ t = Tk_waiting \/ t = Tk_ready) ->
     valid_moves_trace t [ Ev_cancel ] Tk_cancelled).
Proof.
  split; [| split; [| split; [| split; [| split]]]].
  - simpl.
    exists Tk_running; split; [ reflexivity | ].
    exists Tk_waiting; split; [ reflexivity | ].
    exists Tk_ready; split; [ reflexivity | ].
    exists Tk_running; split; [ reflexivity | ].
    exists Tk_succeeded; split; [ reflexivity | reflexivity ].
  - (* Composite WaitThenSucceed *)
    rw_step_tac Rw_claim.
    rw_step_tac Rw_start_run.
    rw_step_tac Rw_wait_not_written.
    rw_step_tac Rw_retain.
    rw_step_tac Rw_resolve.
    rw_step_tac Rw_claim.
    rw_step_tac Rw_complete.
    apply Rw_reach_refl.
  - (* Composite WaitOnOrphan *)
    rw_step_tac Rw_claim.
    rw_step_tac Rw_start_run.
    rw_step_tac Rw_wait_not_written.
    rw_step_tac Rw_end_without_receipt.
    apply Rw_reach_refl.
  - (* Composite LateReceiptAfterCancel *)
    rw_step_tac Rw_claim.
    rw_step_tac Rw_start_run.
    rw_step_tac Rw_wait_not_written.
    rw_step_tac Rw_cancel.
    rw_step_tac Rw_retain.
    apply Rw_reach_refl.
  - intros t [Ht | [Ht | [Ht | Ht]]]; subst t.
    + exists [ Ev_claim; Ev_complete ].
      split; [ repeat constructor | ].
      simpl; exists Tk_running; split; [ reflexivity | exists Tk_succeeded; split; reflexivity ].
    + exists [ Ev_resolve; Ev_claim; Ev_complete ].
      split; [ repeat constructor | ].
      simpl; exists Tk_ready; split; [ reflexivity | exists Tk_running; split; [ reflexivity | exists Tk_succeeded; split; reflexivity ] ].
    + exists [ Ev_claim; Ev_complete ].
      split; [ repeat constructor | ].
      simpl; exists Tk_running; split; [ reflexivity | exists Tk_succeeded; split; reflexivity ].
    + exists [ Ev_complete ].
      split; [ repeat constructor | ].
      simpl; exists Tk_succeeded; split; reflexivity.
  - intros t [Ht | [Ht | Ht]]; subst t;
      simpl; exists Tk_cancelled; split; reflexivity.
Qed.

(** * Execution-scoped receipt ownership

    The journal builds a checked partial map from active obligations.
    It refuses duplicate owner rows before using this decision. A repeated
    request by the same execution keeps its first entry and arrival state.
    A different execution must not read that receipt or acquire it by
    listing other free requests first. Inspection of all receipts is a
    separate read-only path, never a turn's delivery policy. *)
Section Owners.
Variables scope request : Type.
Variable same_scope : scope -> scope -> bool.
Variable same_request : request -> request -> bool.

Definition visible_to (viewer owner : option scope) : bool :=
  match owner with
  | None => true
  | Some holder =>
    match viewer with
    | None => false
    | Some reader => same_scope reader holder
    end
  end.

(** Inspectors have no delivery grant. A turn rechecks the current
    owner under the same per-journal lock that admits waits. If a free
    receipt became owned after load, leave it for the new wait, even
    when the newly waiting execution is the viewer itself. *)
Inductive access := Inspect | Carry (viewer : option scope).

Definition may_retire grant before current :=
  match grant with
  | Inspect => false
  | Carry viewer =>
    visible_to viewer before &&
    match current with
    | None => true
    | Some _ =>
      match before with
      | None => false
      | Some _ => visible_to viewer current
      end
    end
  end.

Definition owner_index := request -> option scope.

Fixpoint first_conflict (owners : owner_index) (who : scope) (batch : list request)
    : option request :=
  match batch with
  | [] => None
  | r :: rest =>
    if visible_to (Some who) (owners r)
    then first_conflict owners who rest
    else Some r
  end.

Definition reserve (owners : owner_index) who batch : owner_index :=
  match first_conflict owners who batch with
  | Some _ => owners
  | None => fun r =>
    if existsb (same_request r) batch then Some who else owners r
  end.

Definition release (owners : owner_index) who : owner_index :=
  fun r =>
    if visible_to (Some who) (owners r) then None else owners r.

Hypothesis scopes : forall x y, same_scope x y = true <-> x = y.
Hypothesis requests : forall x y, same_request x y = true <-> x = y.

Theorem delivery_scope viewer owner :
  visible_to viewer owner = true <-> owner = None \/ viewer = owner.
Proof.
  destruct viewer, owner; simpl; try (intuition congruence).
  rewrite scopes. intuition congruence.
Qed.

Theorem patrol_cannot_see_owned holder :
  visible_to None (Some holder) = false.
Proof. reflexivity. Qed.

Theorem ack_ownership_exact grant before current :
  may_retire grant before current = true <->
  exists viewer,
    grant = Carry viewer /\ (before = None \/ before = viewer) /\
    (current = None \/ (current = before /\ current = viewer)).
Proof.
  destruct grant as [|viewer].
  - simpl. split; [discriminate|intros (? & H & _); discriminate].
  - cbn [may_retire]. rewrite Bool.andb_true_iff, delivery_scope.
    destruct current as [a|], before as [b|];
      try rewrite delivery_scope; split.
    all: try (intros (v & E & H & K); inversion E; subst v; intuition congruence).
    all: intro H; exists viewer; intuition congruence.
Qed.

Theorem no_stale_retirement grant owner :
  may_retire grant None (Some owner) = false /\
  may_retire (Carry None) (Some owner) (Some owner) = false /\
  may_retire Inspect (Some owner) None = false.
Proof. destruct grant; repeat split; reflexivity. Qed.

Theorem accepted_batch_exact owners who batch :
  first_conflict owners who batch = None <->
  forall r, In r batch -> owners r = None \/ owners r = Some who.
Proof.
  induction batch as [|r rest IH].
  - simpl. split; [intros _ x H; contradiction|reflexivity].
  - simpl. destruct (visible_to (Some who) (owners r)) eqn:V.
    + apply delivery_scope in V. rewrite IH. split.
      * intros H x [<-|I]; [intuition congruence|apply H; exact I].
      * intros H x I. apply H. right; exact I.
    + split; [discriminate|intro H].
      specialize (H r (or_introl eq_refl)).
      assert (visible_to (Some who) (owners r) = true) by
        (apply delivery_scope; intuition congruence).
      congruence.
Qed.

Theorem conflicting_wait_is_atomic owners who batch holder r :
  In r batch -> owners r = Some holder -> who <> holder ->
  forall q, reserve owners who batch q = owners q.
Proof.
  intros I H Diff q. unfold reserve.
  destruct (first_conflict owners who batch) eqn:C; [reflexivity|].
  apply (proj1 (accepted_batch_exact _ _ _) C r) in I. intuition congruence.
Qed.

Lemma member_exact r batch :
  existsb (same_request r) batch = true <-> In r batch.
Proof.
  rewrite existsb_exists. split.
  - intros (x & I & E). apply requests in E. subst; exact I.
  - intro I. exists r. split; [exact I|apply requests; reflexivity].
Qed.

Theorem reserved_all_and_only owners who batch :
  first_conflict owners who batch = None ->
  (forall r, In r batch -> reserve owners who batch r = Some who) /\
  (forall r, ~ In r batch -> reserve owners who batch r = owners r).
Proof.
  intro H. unfold reserve. rewrite H. split.
  - intros r I. apply member_exact in I. rewrite I. reflexivity.
  - intros r N. destruct (existsb (same_request r) batch) eqn:B; [|reflexivity].
    apply member_exact in B. contradiction.
Qed.

Theorem every_grant_preserves_owners owners who batch holder r :
  owners r = Some holder -> reserve owners who batch r = Some holder.
Proof.
  intro H. unfold reserve. destruct (first_conflict owners who batch) eqn:C;
    [exact H|]. destruct (existsb (same_request r) batch) eqn:B; [|exact H].
  apply member_exact in B. apply (proj1 (accepted_batch_exact _ _ _) C r) in B.
  intuition congruence.
Qed.

Theorem owner_release_exact owners who r :
  (owners r = Some who -> release owners who r = None) /\
  (owners r <> Some who -> release owners who r = owners r).
Proof.
  unfold release. destruct (visible_to (Some who) (owners r)) eqn:V.
  - apply delivery_scope in V. intuition congruence.
  - split; [|reflexivity]. intro H. rewrite H in V.
    simpl in V. rewrite (proj2 (scopes who who) eq_refl) in V. discriminate.
Qed.

(** Former duplicate-wait mutation, from a reachable first grant. *)
Theorem two_executions_cannot_share first second r q :
  first <> second ->
  let empty := fun _ : request => @None scope in
  let assigned := reserve empty first [r] in
  assigned r = Some first /\
  first_conflict assigned second [q; r] <> None /\
  reserve assigned second [q; r] q = assigned q /\
  visible_to (Some second) (assigned r) = false /\
  visible_to None (release assigned first r) = true.
Proof.
  intros D empty assigned.
  assert (A : assigned r = Some first).
  { apply (proj1 (reserved_all_and_only empty first [r] eq_refl)); left; reflexivity. }
  split; [exact A|]. split.
  - intro N. pose proof (proj1 (accepted_batch_exact _ _ _) N r
        (or_intror (or_introl eq_refl))). intuition congruence.
  - split.
    + eapply conflicting_wait_is_atomic; [right; left; reflexivity|exact A|congruence].
    + split.
      * rewrite A. simpl. destruct (same_scope second first) eqn:E;
          [apply scopes in E; congruence|reflexivity].
      * rewrite (proj1 (owner_release_exact _ _ _) A). reflexivity.
Qed.
End Owners.

(** Stable row order and first-arrival wins. The store calls these
    operations on its native semantic rows with equality on request IDs. *)
Section Obligations.
Variable row : Type.
Variable matches : row -> bool.

Definition register_once (entry : row) (entries : list row) :=
  if existsb matches entries then entries else entries ++ [entry].

Definition resolve_matching (pending : row -> bool) (arrive : row -> row) (entry : row) :=
  if matches entry then
    if pending entry then arrive entry else entry
  else entry.

Theorem repeated_wait_keeps_receipt e rows :
  matches e = true ->
  register_once e (register_once e rows) = register_once e rows.
Proof.
  intros M. unfold register_once. destruct (existsb matches rows) eqn:B.
  - rewrite B. reflexivity.
  - rewrite existsb_app, B. simpl. rewrite M. reflexivity.
Qed.

Theorem register_once_unique e rows :
  matches e = true -> filter matches rows = [] ->
  filter matches (register_once e rows) = [e].
Proof.
  intros E N. unfold register_once.
  destruct (existsb matches rows) eqn:B.
  - apply existsb_exists in B. destruct B as (x & I & M).
    assert (In x (filter matches rows)) by (apply filter_In; auto).
    rewrite N in H. contradiction.
  - rewrite filter_app, N. simpl. rewrite E. reflexivity.
Qed.

Theorem first_arrival_wins pending arrive later e :
  (forall x, pending (arrive x) = false) ->
  resolve_matching pending later (resolve_matching pending arrive e) =
  resolve_matching pending arrive e.
Proof.
  intro H. unfold resolve_matching.
  destruct (matches e) eqn:M; [destruct (pending e) eqn:P|];
    rewrite ?M, ?P, ?H; try reflexivity.
  destruct (matches (arrive e)); reflexivity.
Qed.

Theorem resolve_preserves_other_requests pending arrive rows :
  (forall x, matches (arrive x) = matches x) ->
  filter (fun e => negb (matches e)) (map (resolve_matching pending arrive) rows) =
  filter (fun e => negb (matches e)) rows.
Proof.
  intros H. induction rows as [|e rows IH]; simpl; [reflexivity|].
  unfold resolve_matching in *. destruct (matches e) eqn:E.
  - destruct (pending e); rewrite ?H, E, IH; reflexivity.
  - rewrite E, IH. reflexivity.
Qed.
End Obligations.

(** * Queue admission and recovery at the continuation boundary *)
Inductive dispatch_decision := Dispatch_block | Dispatch_admit | Dispatch_phase.

Definition dispatch (aw : awaiting) (gate_resolved : option bool) :=
  match aw with
  | Aw_receipt_pending => Dispatch_block
  | Aw_receipts_arrived | Aw_no_receipts =>
    match gate_resolved with
    | Some false => Dispatch_block
    | Some true => Dispatch_admit
    | None => Dispatch_phase
    end
  end.

Definition requeue_on_restart (checkpoint retry gate input_restart : bool) :=
  checkpoint || retry || gate || input_restart.

Definition restart_projection checkpoint retry gate input_restart obligations :=
  if requeue_on_restart checkpoint retry gate input_restart
  then (derive_task Op_queued (derive_awaiting obligations), obligations)
  else (Tk_failed, []).

Theorem dispatch_blocked_exact obs gate :
  dispatch (derive_awaiting obs) gate = Dispatch_block <->
  In Obs_pending obs \/ gate = Some false.
Proof.
  destruct derive_awaiting_characterization_iff as [_ [P _]].
  rewrite <- P. destruct (derive_awaiting obs), gate as [[]|]; simpl; intuition congruence.
Qed.

Theorem receipt_is_only_one_gate obs :
  ~ In Obs_pending obs ->
  dispatch (derive_awaiting obs) None = Dispatch_phase /\
  dispatch (derive_awaiting obs) (Some true) = Dispatch_admit.
Proof.
  destruct derive_awaiting_characterization_iff as [_ [P _]].
  rewrite <- P. destruct (derive_awaiting obs); intuition congruence.
Qed.

Theorem requeue_exact checkpoint retry gate input_restart :
  requeue_on_restart checkpoint retry gate input_restart = true <->
  checkpoint = true \/ retry = true \/ gate = true \/ input_restart = true.
Proof.
  destruct checkpoint, retry, gate, input_restart; simpl; intuition congruence.
Qed.

Theorem restart_preserves_owned_set checkpoint retry gate input_restart obs :
  requeue_on_restart checkpoint retry gate input_restart = true ->
  restart_projection checkpoint retry gate input_restart obs =
    (derive_task Op_queued (derive_awaiting obs), obs).
Proof. unfold restart_projection. intro R; rewrite R. reflexivity. Qed.

Theorem reclaim_and_finish_after_restart obs :
  obs <> [] -> ~ In Obs_pending obs ->
  step (derive_task Op_queued (derive_awaiting obs)) Ev_claim = Out_moves_to Tk_running /\
  restart_projection true false false false obs = (Tk_ready, obs) /\
  valid_moves_trace (fst (restart_projection true false false false obs))
    [Ev_claim; Ev_complete] Tk_succeeded /\
  restart_projection false false false false obs = (Tk_failed, []).
Proof.
  intros N P. destruct derive_awaiting_characterization_iff as [_ [_ [A _]]].
  unfold restart_projection. rewrite (proj2 (A obs) (conj N P)).
  simpl. repeat split. exists Tk_running. split; [reflexivity|].
  exists Tk_succeeded. split; reflexivity.
Qed.

(** A path through the claimed-but-not-resumed checkpoint. The base table
    [Ev_restart] covers a running operation that does not come back. This
    projection retains the actual ledger through the other branch. A crash
    after the resume fails here because the path has only the saved
    checkpoint to go on from: [Restart] adds the input of the request. *)
Module Continuation.
Record row := make {
  op : op_row_state;
  saved : bool;
  ledger : list obligation_state
}.
Inductive command := Claim | Suspend | Arrival | Crash | Resume | Complete.

Definition advance s cmd :=
  let aw := derive_awaiting (ledger s) in
  match cmd, op s with
  | Claim, Op_queued =>
    match dispatch aw None, step (derive_task Op_queued aw) Ev_claim with
    | Dispatch_phase, Out_moves_to Tk_running =>
      Some (make Op_running (saved s) (ledger s))
    | _, _ => None
    end
  | Suspend, Op_running =>
    if saved s then None
    else Some (make Op_queued true (ledger s ++ [Obs_pending]))
  | Arrival, Op_queued =>
    Some (make Op_queued (saved s) (resolve_all_pending Obs_in_outbox (ledger s)))
  | Crash, Op_running =>
    if requeue_on_restart (saved s) false false false
    then Some (make Op_queued true (ledger s))
    else Some (make Op_failed false [])
  | Resume, Op_running =>
    if saved s then Some (make Op_running false (ledger s)) else None
  | Complete, Op_running =>
    if saved s then None else Some (make Op_succeeded false [])
  | _, _ => None
  end.

Fixpoint follow s commands :=
  match commands with
  | [] => Some s
  | c :: rest =>
    match advance s c with
    | None => None
    | Some next => follow next rest
    end
  end.

Definition initial := make Op_queued false [].
Definition prefix := [Claim; Suspend; Arrival; Claim].

Theorem restart_requeue_witness :
  follow initial (prefix ++ [Crash]) = Some (make Op_queued true [Obs_in_outbox]) /\
  follow initial (prefix ++ [Crash; Claim; Resume; Complete]) =
    Some (make Op_succeeded false []) /\
  follow initial (prefix ++ [Resume; Crash]) = Some (make Op_failed false []) /\
  follow initial (prefix ++ [Complete]) = None /\
  follow initial [Claim; Suspend; Claim] = None.
Proof. repeat split; reflexivity. Qed.

Theorem every_reclaim_keeps_receipts entries next :
  advance (make Op_queued true entries) Claim = Some next ->
  ledger next = entries /\ saved next = true /\
  advance next Crash = Some (make Op_queued true entries) /\ ~ In Obs_pending entries.
Proof.
  destruct derive_awaiting_characterization_iff as [_ [P _]].
  rewrite <- P. unfold advance at 1. cbn [ledger saved op].
  destruct (derive_awaiting entries); intro H; try discriminate;
    inversion H; subst; repeat split; try discriminate.
Qed.
End Continuation.

(** * A wait episode at a fixed execution scope

    [batch] contains all obligations carried by the suspended execution,
    including earlier arrivals. Each entry has a running source, an
    unfinished source which recovery can settle, or a durable result.
    A written receipt and the Owner's acceptance of its notification are
    two distinct steps. A source lost by the worker or the scheduler is
    reported only after the unfinished receipt is retained. Cancellation
    ends the episode. The next wait after a new claim is a new episode.

    Actions of other scopes stutter at this projection: a different turn
    cannot consume an owned receipt. Store admission and viewer decisions
    are proved separately above. Fairness below is conditional on readable
    durable records, passage of time for a scheduled wake, eventual
    worker or scheduler completion, receiver service and persistence.
    It does not assume that a failed sweep succeeds on its first attempt. *)
Module Episode.
(** A future wake survives reboot. A due or running schedule remains
    dispatchable on restart, whereas an Execute worker is gone. Delivery
    records how the Owner heard of the result, independently of its payload.
    A boot-written unfinished receipt comes through the ordinary outbox.
    A recovery command can lose its direct notification after publication. *)
Inductive source := Execute_worker | Due_schedule.
Inductive delivery := Via_outbox | Via_owner.
Inductive stage :=
| Waiting_for_time
| Working (origin : source)
| Needs_recovery
| Buffered (how : delivery)
| Notified (how : delivery).

Definition stage_obligation s :=
  match s with
  | Waiting_for_time | Working _ | Needs_recovery | Buffered _ => Obs_pending
  | Notified Via_outbox => Obs_in_outbox
  | Notified Via_owner => Obs_source_lost
  end.

Definition order s :=
  match s with
  | Waiting_for_time => 0
  | Working _ => 1
  | Needs_recovery => 2
  | Buffered _ => 3
  | Notified _ => 4
  end.

Definition after_crash s :=
  match s with
  | Working Execute_worker => Needs_recovery
  | Buffered Via_owner => Buffered Via_outbox
  | Waiting_for_time | Working Due_schedule | Needs_recovery
  | Buffered Via_outbox | Notified _ => s
  end.

Section Many.
Variable request : Type.
Variable eqb : request -> request -> bool.
Hypothesis equal : forall x y, eqb x y = true <-> x = y.

Definition snapshot := option (request -> stage).
Definition replace (current : request -> stage) (r : request) v q :=
  if eqb q r then v else current q.
Definition position (x : snapshot) r :=
  match x with Some f => order (f r) | None => 4 end.
Definition state (batch : list request) (x : snapshot) :=
  match x with
  | Some f => derive_task Op_queued (derive_awaiting (map (fun r => stage_obligation (f r)) batch))
  | None => Tk_cancelled
  end.

Inductive action :=
| Due (r : request)
| Retain (r : request)
| End_without_receipt (r : request)
| Recover (r : request)
| Notify (r : request)
| Retry_notice (r : request)
| Restart | Cancel | Other.

Inductive tick : snapshot -> action -> snapshot -> Prop :=
| Became_due f r :
    f r = Waiting_for_time ->
    tick (Some f) (Due r) (Some (replace f r (Working Due_schedule)))
| Retained f r origin :
    f r = Working origin ->
    tick (Some f) (Retain r) (Some (replace f r (Buffered Via_outbox)))
| Cancelled_schedule f r :
    f r = Waiting_for_time ->
    tick (Some f) (End_without_receipt r) (Some (replace f r Needs_recovery))
| Ended f r origin :
    f r = Working origin ->
    tick (Some f) (End_without_receipt r) (Some (replace f r Needs_recovery))
| Recovered f r how :
    f r = Needs_recovery ->
    tick (Some f) (Recover r) (Some (replace f r (Buffered how)))
| Lost_direct_notice f r :
    f r = Buffered Via_owner ->
    tick (Some f) (Retry_notice r) (Some (replace f r (Buffered Via_outbox)))
| Delivered f r how :
    f r = Buffered how ->
    tick (Some f) (Notify r) (Some (replace f r (Notified how)))
| Restarted f :
    tick (Some f) Restart (Some (fun r => after_crash (f r)))
| Cancelled f : tick (Some f) Cancel None
| Stutter s : tick s Other s.

Theorem progress_monotone s a t :
  tick s a t -> forall q, position s q <= position t q.
Proof.
  intros T q. destruct T; cbn [position]; unfold replace;
    try (destruct (eqb q r) eqn:E;
         [apply equal in E; subst q; rewrite H; simpl; lia|lia]);
    try (destruct (f q) as [|[]| |[]|[]]; simpl; lia); lia.
Qed.

Definition enabled s a := exists t, tick s a t.

(** Weak fairness in action form: beyond each index an action must be
    disabled at some index or taken. Other tasks and failed attempts can
    interleave without a bound. *)
Definition fair (series : nat -> snapshot) (events : nat -> action) a :=
  forall i, exists k, i <= k /\ (~ enabled (series k) a \/ events k = a).

Section Eventually.
Variable x : nat -> snapshot.
Variable event : nat -> action.
Hypothesis valid : forall k, tick (x k) (event k) (x (S k)).
Variable tracked : list request.
Hypothesis clock : forall r, In r tracked -> fair x event (Due r).
Hypothesis worker : forall r, In r tracked -> fair x event (Retain r).
Hypothesis recovery : forall r, In r tracked -> fair x event (Recover r).
Hypothesis notices : forall r, In r tracked -> fair x event (Notify r).

Lemma later r i k : i <= k -> position (x i) r <= position (x k) r.
Proof.
  intro L. induction L; [lia|].
  eapply Nat.le_trans; [eassumption|apply (progress_monotone _ _ _ (valid m) r)].
Qed.

Lemma leave_level r n a i :
  fair x event a ->
  (forall s, position s r = n -> enabled s a) ->
  (forall s t, tick s a t -> n < position t r) ->
  n <= position (x i) r -> exists k, i <= k /\ n < position (x k) r.
Proof.
  intros F A D N. destruct (F i) as (k & L & [Off | Do]).
  - exists k. split; [exact L|].
    pose proof (later r i k L).
    assert (position (x k) r <> n) by (intro B; apply Off, A, B). lia.
  - exists (S k). split; [lia|]. eapply D. rewrite <- Do. apply valid.
Qed.

Theorem each_request_resolves_or_is_cancelled r i (tracked_request : In r tracked) :
  exists k, i <= k /\ position (x k) r = 4.
Proof.
  assert (R : eqb r r = true) by (apply equal; reflexivity).
  assert (Time : exists j, i <= j /\ 0 < position (x j) r).
  { apply (leave_level r 0 (Due r) i (clock r tracked_request)).
    - intros [f|] H; [|discriminate]. simpl in H.
      destruct (f r) eqn:E; try discriminate. eexists; apply Became_due; exact E.
    - intros s t T. inversion T; subst; simpl; unfold replace; rewrite R; simpl; lia.
    - lia. }
  destruct Time as (d & D & Clock).
  assert (P : exists j, d <= j /\ 1 < position (x j) r).
  { apply (leave_level r 1 (Retain r) d (worker r tracked_request)).
    - intros [f|] H; [|discriminate]. simpl in H.
      destruct (f r) eqn:E; try discriminate. eexists; eapply Retained; exact E.
    - intros s t T. inversion T; subst; simpl; unfold replace; rewrite R; simpl; lia.
    - lia. }
  destruct P as (j & J & A).
  assert (Q : exists k, j <= k /\ 2 < position (x k) r).
  { apply (leave_level r 2 (Recover r) j (recovery r tracked_request)).
    - intros [f|] H; [|discriminate]. simpl in H.
      destruct (f r) eqn:E; try discriminate. eexists; apply (Recovered _ _ Via_outbox); exact E.
    - intros s t T. inversion T; subst; simpl; unfold replace; rewrite R; simpl; lia.
    - lia. }
  destruct Q as (k & K & B).
  assert (S : exists l, k <= l /\ 3 < position (x l) r).
  { apply (leave_level r 3 (Notify r) k (notices r tracked_request)).
    - intros [f|] H; [|discriminate]. simpl in H.
      destruct (f r) eqn:E; try discriminate. eexists; eapply Delivered; exact E.
    - intros s t T. inversion T; subst; simpl; unfold replace; rewrite R; simpl; lia.
    - lia. }
  destruct S as (l & L & C). exists l. split; [lia|].
  destruct (x l) as [f|]; simpl in *; [destruct (f r); simpl in *|]; lia.
Qed.

Lemma common_arrival batch i :
  incl batch tracked ->
  exists k, i <= k /\ forall r, In r batch -> 4 <= position (x k) r.
Proof.
  revert i. induction batch as [|r rest IH]; intros i Sub.
  - exists i. split; [lia|intros q H; contradiction].
  - destruct (each_request_resolves_or_is_cancelled r i (Sub r (or_introl eq_refl))) as (j & J & R).
    destruct (IH j (fun v I => Sub v (or_intror I))) as (k & K & Q).
    exists k. split; [lia|]. intros q [<- | I].
    + pose proof (later r j k K). lia.
    + apply Q; exact I.
Qed.

Theorem waiter_resolves i :
  state tracked (x i) = Tk_waiting ->
  exists k, i <= k /\ (state tracked (x k) = Tk_ready \/ state tracked (x k) = Tk_cancelled).
Proof.
  intro H. assert (N : tracked <> []) by
    (intro B; subst tracked; destruct (x i); discriminate).
  destruct (common_arrival tracked i (incl_refl tracked)) as (k & K & A). exists k. split; [exact K|].
  destruct (x k) as [f|]; [left|right; reflexivity].
  cbn [state]. destruct derive_awaiting_characterization_iff as [_ [_ [Arrived _]]].
  assert (All : derive_awaiting (map (fun r => stage_obligation (f r)) tracked) =
                Aw_receipts_arrived).
  { apply Arrived. split.
    - destruct tracked; [contradiction|discriminate].
    - intro I. apply in_map_iff in I. destruct I as (r & P & I).
      specialize (A r I). simpl in A. destruct (f r) as [|origin| |how|[]]; simpl in *; try lia; discriminate. }
  rewrite All. reflexivity.
Qed.
End Eventually.

(** Dropping just notification fairness allows the same safe, durable
    receipt to remain pending forever. *)
Theorem undelivered_notice_counterexample r :
  let x := fun _ : nat => Some (fun _ : request => Buffered Via_outbox) in
  let event := fun _ : nat => Other in
  (forall k, tick (x k) (event k) (x (S k))) /\
  (forall q, fair x event (Due q)) /\
  (forall q, fair x event (Retain q)) /\
  (forall q, fair x event (Recover q)) /\
  ~ fair x event (Notify r) /\
  (forall k, state [r] (x k) = Tk_waiting).
Proof.
  intros x event. repeat split.
  - intro k. constructor.
  - intros q i. exists i. split; [lia|]. left. intros [t T]. inversion T; subst; discriminate.
  - intros q i. exists i. split; [lia|]. left. intros [t T]. inversion T; subst; discriminate.
  - intros q i. exists i. split; [lia|]. left. intros [t T]. inversion T; subst; discriminate.
  - intro F. destruct (F 0) as (k & _ & [Off | Do]); [|discriminate].
    apply Off. eexists. eapply Delivered. reflexivity.
Qed.
End Many.
End Episode.

(** A worker and a future wake owned by the same execution take different
    restart paths. The ordinary outbox notification can report an
    unfinished worker. The schedule retains its normal delivery. *)
Module MixedWait.
Import Episode.
Definition running (r : bool) := if r then Working Execute_worker else Waiting_for_time.
Definition restarted r := after_crash (running r).
Definition boot := replace bool Bool.eqb restarted true (Buffered Via_outbox).
Definition reported := replace bool Bool.eqb boot true (Notified Via_outbox).
Definition due := replace bool Bool.eqb reported false (Working Due_schedule).
Definition delivered := replace bool Bool.eqb due false (Buffered Via_outbox).
Definition ready := replace bool Bool.eqb delivered false (Notified Via_outbox).

Theorem mixed_restart :
  tick bool Bool.eqb (Some running) (Restart bool) (Some restarted) /\
  tick bool Bool.eqb (Some restarted) (Recover bool true) (Some boot) /\
  tick bool Bool.eqb (Some boot) (Notify bool true) (Some reported) /\
  state bool [true; false] (Some reported) = Tk_waiting /\
  tick bool Bool.eqb (Some reported) (Due bool false) (Some due) /\
  tick bool Bool.eqb (Some due) (Retain bool false) (Some delivered) /\
  tick bool Bool.eqb (Some delivered) (Notify bool false) (Some ready) /\
  state bool [true; false] (Some ready) = Tk_ready.
Proof.
  split; [apply Restarted|]. split; [apply Recovered; reflexivity|].
  split; [apply Delivered; reflexivity|]. split; [reflexivity|].
  split; [apply Became_due; reflexivity|].
  split; [apply (Retained _ _ _ _ Due_schedule); reflexivity|].
  split; [apply Delivered; reflexivity|reflexivity].
Qed.

Theorem direct_notice_may_be_recovered_from_disk :
  after_crash (Buffered Via_owner) = Buffered Via_outbox /\
  stage_obligation (Notified Via_owner) = Obs_source_lost /\
  stage_obligation (Notified Via_outbox) = Obs_in_outbox /\
  after_crash (Notified Via_owner) = Notified Via_owner.
Proof. repeat split; reflexivity. Qed.
End MixedWait.

(** The operation store has one tagged recovery origin. A gate with a
    verdict cannot make a separate input wait or a cooling retry runnable.
    The adapter projects absolute times to "strictly in the future". *)
Module Admission.
Inductive phase :=
| Plain | Saved | Preparing | Binding | Await_input
| Gate (resolved : bool)
| Retry (early : bool)
| Restart_input (early : bool).

Definition verdict p :=
  match p with
  | Gate resolved => Some resolved
  | Plain | Saved | Preparing | Binding | Await_input | Retry _ | Restart_input _ => None
  end.

Definition open_phase p :=
  match p with
  | Plain | Saved => true
  | Preparing | Binding | Await_input => false
  | Gate resolved => resolved
  | Retry early | Restart_input early => negb early
  end.

Definition claimable aw p :=
  match dispatch aw (verdict p) with
  | Dispatch_block => false
  | Dispatch_admit => true
  | Dispatch_phase => open_phase p
  end.

Definition release_at_tail (before after : bool) := negb before && after.

(** Whether the record keeps a wait that a later claim can go on from. What
    becomes of a lost run without one, [Restart.verdict_of] says. *)
Definition retain p :=
  match p with
  | Preparing | Saved => requeue_on_restart true false false false
  | Retry _ => requeue_on_restart false true false false
  | Gate _ => requeue_on_restart false false true false
  | Restart_input _ => requeue_on_restart false false false true
  | Plain | Binding | Await_input => requeue_on_restart false false false false
  end.

Theorem claimable_iff obs p :
  claimable (derive_awaiting obs) p = true <->
  ~ In Obs_pending obs /\ open_phase p = true.
Proof.
  destruct derive_awaiting_characterization_iff as [_ [P _]]. rewrite <- P.
  destruct (derive_awaiting obs); destruct p as [ | | | | |[]|[]|[]]; cbv; intuition congruence.
Qed.

Theorem retain_iff p :
  retain p = true <->
    p = Saved \/ p = Preparing \/
    (exists b, p = Retry b) \/ (exists b, p = Gate b) \/ (exists b, p = Restart_input b).
Proof.
  destruct p; cbv; split; try discriminate;
    try solve [intro; repeat first [left; reflexivity | left; eexists; reflexivity | right | eexists; reflexivity]].
  all: intros [H|[H|[[? H]|[[? H]|[? H]]]]]; discriminate.
Qed.

Theorem release_once was now :
  (release_at_tail was now = true <-> was = false /\ now = true) /\
  release_at_tail now now = false.
Proof. destruct was, now; cbv; intuition congruence. Qed.
(** One cutoff for the stored deadline and the last committed revision.
    Moving a released row records the observation without altering the
    deadline that the Owner's exact witness compares. *)
Definition observe {T : Type} (lt : T -> T -> bool) (phase_of : bool -> phase)
    (placed_at now deadline : T) :=
  (phase_of (lt now deadline), lt placed_at deadline).

(** A persisted timer distinguishes a newly eligible row from one
    already assigned its final place. *)
Inductive placement := Blocked | In_place | Join_tail.

Definition place aw p (scheduled : bool) :=
  if claimable aw p then
    if scheduled then Join_tail else In_place
  else Blocked.

Definition move before after :=
  release_at_tail
    (match before with In_place => true | Blocked | Join_tail => false end)
    (match after with Blocked => false | In_place | Join_tail => true end).

Theorem tail_iff obs p scheduled :
  place (derive_awaiting obs) p scheduled = Join_tail <->
  ~ In Obs_pending obs /\ open_phase p = true /\ scheduled = true.
Proof.
  rewrite <- and_assoc, <- claimable_iff.
  unfold place. destruct (claimable (derive_awaiting obs) p), scheduled;
    intuition congruence.
Qed.

Theorem durable_release aw p :
  claimable aw p = true ->
  place aw p true = Join_tail /\
  place aw p false = In_place /\
  move (place aw p true) (place aw p false) = true /\
  move (place aw p false) (place aw p false) = false.
Proof. intro H. unfold place. rewrite H. repeat split. Qed.

Theorem revalidated_control :
  release_at_tail (claimable Aw_no_receipts (Retry false))
                  (claimable Aw_no_receipts Plain) = false /\
  move (place Aw_no_receipts (Retry false) true)
       (place Aw_no_receipts Plain false) = true /\
  move (place Aw_receipt_pending (Retry false) true)
       (place Aw_receipt_pending Plain false) = false.
Proof. repeat split. Qed.
Theorem timed_iff {T : Type} (lt : T -> T -> bool) placed_at now deadline mk obs :
  (mk = Retry \/ mk = Restart_input) ->
  let '(p, scheduled) := observe lt mk placed_at now deadline in
  place (derive_awaiting obs) p scheduled = Join_tail <->
    ~ In Obs_pending obs /\ lt placed_at deadline = true /\ lt now deadline = false.
Proof.
  intros [-> | ->]; unfold observe; rewrite tail_iff; cbn [open_phase];
    rewrite negb_true_iff; tauto.
Qed.

Theorem observed_once {T : Type} (lt : T -> T -> bool) now deadline mk obs :
  (mk = Retry \/ mk = Restart_input) ->
  let '(p, scheduled) := observe lt mk now now deadline in
  place (derive_awaiting obs) p scheduled <> Join_tail.
Proof.
  intro Shape. pose proof (timed_iff lt now now deadline mk obs Shape) as H.
  unfold observe in *. intro E. apply H in E. intuition congruence.
Qed.
(** After an uncertain commit the durable retry, including its deadline,
    selects the callback. An unchanged replacement has the same durable
    authority as success. Prefer the new callback and invoke only one. *)
Inductive choice := Discard | Prior | Replacement.
Definition witness {T : Type} (eqb : T -> T -> bool)
    (old : T) (proposed current : option T) :=
  match current with
  | None => Discard
  | Some x =>
    let prior := if eqb x old then Prior else Discard in
    match proposed with
    | None => prior
    | Some y => if eqb x y then Replacement else prior
    end
  end.

Theorem witness_iff {T : Type} (eqb : T -> T -> bool)
    (exact : forall x y, eqb x y = true <-> x = y) old proposed current :
  (witness eqb old proposed current = Replacement <->
     current = proposed /\ current <> None) /\
  (witness eqb old proposed current = Prior <->
     current = Some old /\ proposed <> Some old) /\
  (witness eqb old proposed current = Discard <->
     current = None \/ (current <> Some old /\ current <> proposed)).
Proof.
  assert (diff : forall x y, eqb x y = false -> x <> y)
      by (intros x y H E; apply (proj2 (exact _ _)) in E; congruence).
  unfold witness. destruct current as [c|]; [|intuition congruence].
  destruct (eqb c old) eqn:Old;
    [apply (proj1 (exact _ _)) in Old|apply diff in Old];
    destruct proposed as [p|]; try solve [intuition congruence].
  all: destruct (eqb c p) eqn:New;
    [apply (proj1 (exact _ _)) in New|apply diff in New]; intuition congruence.
Qed.
End Admission.

(** What becomes of a request whose run is gone. The run is over, and the
    request is not: nobody answered it, nobody called it off, and its own
    work did not fail. *)
Module Restart.
(** What took the run away. The whole process ended, or it lives on and only
    the store of its requests was lost. *)
Inductive cause := Process_ended | Store_lost.

(** The provider call of the lost run, as its durable record has it. *)
Inductive call :=
| Unread          (* open in the store, and its journal is not read yet *)
| Still_open      (* open in the store and in its journal *)
| Settled         (* there is none, or it ended and every effect is known *)
| Called_off      (* it ended because somebody stopped it *)
| Effect_unknown. (* nobody knows what one of its tools did *)

(** Where the next run of the request would start. *)
Inductive start :=
| Input                         (* the input that it was admitted with *)
| Stored (p : Admission.phase)  (* a continuation that its record keeps *)
| Nowhere.                      (* only the lost run had a person's answer *)

Inductive verdict := Left_running | Comes_back | Fails.

Definition verdict_of (why : cause) (its_call : call) (from : start) :=
  match its_call with
  | Unread => match why with Process_ended => Left_running | Store_lost => Fails end
  | Still_open => match why with Process_ended => Comes_back | Store_lost => Fails end
  | Settled =>
    match from with
    | Input => match why with Process_ended => Comes_back | Store_lost => Fails end
    | Stored p => if Admission.retain p then Comes_back else Fails
    | Nowhere => Fails
    end
  | Called_off | Effect_unknown => Fails
  end.

(** Whether the record of the request keeps a wait to go on from. *)
Definition kept (from : start) : Prop :=
  match from with
  | Stored p => Admission.retain p = true
  | Input | Nowhere => False
  end.

Theorem comes_back_iff why its_call from :
  verdict_of why its_call from = Comes_back <->
    (why = Process_ended /\
       (its_call = Still_open \/ (its_call = Settled /\ from = Input))) \/
    (its_call = Settled /\ kept from).
Proof.
  destruct why, its_call; destruct from as [|[ | | | | |[]|[]|[]]|];
    cbv; intuition congruence.
Qed.

(** The one run that the first look leaves alone: only its journal says
    whether its call is still open. *)
Theorem left_running_iff why its_call from :
  verdict_of why its_call from = Left_running <->
    why = Process_ended /\ its_call = Unread.
Proof.
  destruct why, its_call; destruct from as [|[ | | | | |[]|[]|[]]|];
    cbv; intuition congruence.
Qed.

(** Every way in which the end of the process ends a request. *)
Theorem fails_iff its_call from :
  verdict_of Process_ended its_call from = Fails <->
    its_call = Called_off \/ its_call = Effect_unknown \/
    (its_call = Settled /\ from <> Input /\ ~ kept from).
Proof.
  destruct its_call; destruct from as [|[ | | | | |[]|[]|[]]|];
    cbv; intuition congruence.
Qed.

(** Once the journal is read, no request stays without a run. *)
Theorem every_request_is_judged why its_call from :
  its_call <> Unread ->
  verdict_of why its_call from = Comes_back \/
  verdict_of why its_call from = Fails.
Proof.
  destruct why, its_call; destruct from as [|[ | | | | |[]|[]|[]]|];
    cbv; intuition congruence.
Qed.

(** A stored wait survives whatever took the run away. *)
Theorem a_stored_wait_comes_back why from :
  kept from -> verdict_of why Settled from = Comes_back.
Proof.
  destruct why; destruct from as [|[ | | | | |[]|[]|[]]|];
    cbv; intuition congruence.
Qed.
End Restart.

(** A request can wait for the decision of a person, and for more than one at a
    time. Every pass over the waits reads each approval from the store that
    keeps it. *)
Module Approvals.
(** [Undecided]: nobody decided yet, or the store cannot be read now. [Lost]:
    no stored approval answers this request any more, so nobody can decide it.
    [its] is what the request keeps as its answer. *)
Inductive reading (kept : Type) :=
| Undecided
| Decided (its : kept)
| Lost (its : kept).
Arguments Undecided {kept}. Arguments Decided {kept}. Arguments Lost {kept}.

Section Wait.
Context {kept : Type}.

Fixpoint first_decided (readings : list (reading kept)) : option kept :=
  match readings with
  | [] => None
  | Decided its :: _ => Some its
  | Undecided :: rest | Lost _ :: rest => first_decided rest
  end.

Fixpoint first_lost (readings : list (reading kept)) : option kept :=
  match readings with
  | [] => None
  | Lost its :: _ => Some its
  | Undecided :: rest | Decided _ :: rest => first_lost rest
  end.

Fixpoint still_undecided (readings : list (reading kept)) : bool :=
  match readings with
  | [] => false
  | Undecided :: _ => true
  | Decided _ :: rest | Lost _ :: rest => still_undecided rest
  end.

(** The first decision releases the request. It goes on with that answer and
    waits again for the approvals that are still open. A lost approval releases
    it only when no other approval can be decided any more. *)
Definition answer (readings : list (reading kept)) : option kept :=
  match first_decided readings with
  | Some its => Some its
  | None => if still_undecided readings then None else first_lost readings
  end.

Lemma no_decision readings :
  first_decided readings = None <-> forall its, ~ In (Decided its) readings.
Proof.
  induction readings as [|one rest IH]; simpl.
  - split; [intros _ its H; exact H | reflexivity].
  - destruct one as [|its|its]; simpl; rewrite ?IH; split; intro H.
    + intros its [E|I]; [discriminate E | exact (H its I)].
    + intros its I. exact (H its (or_intror I)).
    + discriminate H.
    + destruct (H its (or_introl eq_refl)).
    + intros other [E|I]; [discriminate E | exact (H other I)].
    + intros other I. exact (H other (or_intror I)).
Qed.

Lemma the_decision_was_read readings its :
  first_decided readings = Some its -> In (Decided its) readings.
Proof.
  induction readings as [|one rest IH]; simpl; [discriminate|].
  destruct one as [|first|first]; intro H; [right; exact (IH H)| |right; exact (IH H)].
  injection H as ->. left. reflexivity.
Qed.

Lemma the_loss_was_read readings its :
  first_lost readings = Some its -> In (Lost its) readings.
Proof.
  induction readings as [|one rest IH]; simpl; [discriminate|].
  destruct one as [|first|first]; intro H; [right; exact (IH H)|right; exact (IH H)|].
  injection H as ->. left. reflexivity.
Qed.

Lemma undecided_iff readings : still_undecided readings = true <-> In Undecided readings.
Proof.
  induction readings as [|one rest IH]; simpl; [split; [discriminate|contradiction]|].
  destruct one; rewrite ?IH; intuition discriminate.
Qed.

(** A wait stays exactly as long as a person can still decide it. *)
Theorem a_wait_stays_while_someone_can_decide readings :
  readings <> [] ->
  (answer readings = None <->
   In Undecided readings /\ forall its, ~ In (Decided its) readings).
Proof.
  intro Some_approval. unfold answer. rewrite <- undecided_iff, <- no_decision.
  destruct (first_decided readings) as [its|] eqn:D; [intuition discriminate|].
  destruct (still_undecided readings) eqn:U; [intuition discriminate|].
  split; [|intuition discriminate]. intro Nothing. exfalso.
  destruct readings as [|[|its|its] rest]; cbn in *; try discriminate; now apply Some_approval.
Qed.

(** A decision is never passed over for an approval that is lost or open. *)
Theorem a_decision_releases_the_request readings its :
  In (Decided its) readings ->
  exists first, answer readings = Some first /\ In (Decided first) readings.
Proof.
  intro I. unfold answer. destruct (first_decided readings) as [first|] eqn:D.
  - exists first. split; [reflexivity | exact (the_decision_was_read _ _ D)].
  - destruct (proj1 (no_decision readings) D its I).
Qed.

Theorem a_lost_approval_answers_last readings its :
  answer readings = Some its ->
  In (Decided its) readings \/
  (In (Lost its) readings /\ ~ In Undecided readings /\
   forall other, ~ In (Decided other) readings).
Proof.
  unfold answer. destruct (first_decided readings) as [first|] eqn:D; intro H.
  - injection H as ->. left. exact (the_decision_was_read _ _ D).
  - destruct (still_undecided readings) eqn:U; [discriminate H|]. right.
    split; [exact (the_loss_was_read _ _ H)|]. split.
    + rewrite <- undecided_iff, U. discriminate.
    + exact (proj1 (no_decision _) D).
Qed.
End Wait.
End Approvals.

(** Where a request goes on after it waited.

    A receipt and an approval both release a request that stopped in the middle
    of its work. The Keeper did other work meanwhile, so the client's
    conversation can have moved on, or a new one can have taken its place. *)
Module Place.
(** The conversation as it stands when the request is about to go on.
    [Not_settled]: its last turn did not end cleanly, so nothing shows where it
    stands. [Its_conversation]: the one the request stopped in. *)
Inductive conversation (turn : Type) :=
| No_conversation
| Not_settled
| Another_conversation
| Its_conversation (same_tools : bool) (latest : turn).
Arguments No_conversation {turn}. Arguments Not_settled {turn}.
Arguments Another_conversation {turn}. Arguments Its_conversation {turn}.

(** An approval answers a call that one turn made, so the request goes on at
    that turn. A receipt can be read by any later turn of the conversation. *)
Inductive rule :=
| At_its_own_turn
| At_the_latest_turn.

Inductive ending :=
| Conversation_gone
| Conversation_not_settled
| Conversation_replaced
| Conversation_moved_on
| Tools_changed.

Inductive verdict (turn : Type) :=
| Goes_on (here : turn)
| Ends (why : ending).
Arguments Goes_on {turn}. Arguments Ends {turn}.

Section Turn.
Context {turn : Type}.
Variable same : turn -> turn -> bool.

Definition still_there (where_to : rule) (own latest : turn) : bool :=
  match where_to with
  | At_its_own_turn => same latest own
  | At_the_latest_turn => true
  end.

Definition resume (where_to : rule) (own : turn) (now : conversation turn) : verdict turn :=
  match now with
  | No_conversation => Ends Conversation_gone
  | Not_settled => Ends Conversation_not_settled
  | Another_conversation => Ends Conversation_replaced
  | Its_conversation same_tools latest =>
    if still_there where_to own latest then
      if same_tools then Goes_on latest else Ends Tools_changed
    else Ends Conversation_moved_on
  end.

Hypothesis exact : forall a b, same a b = true <-> a = b.

(** A request goes on in its own conversation, with its own tools, and after an
    approval nowhere but at the turn it stopped at. *)
Theorem a_request_goes_on_only_where_it_may where_to own now here :
  resume where_to own now = Goes_on here <->
  now = Its_conversation true here /\ (where_to = At_its_own_turn -> here = own).
Proof.
  split.
  - destruct now as [| | |tools latest]; cbn; try discriminate.
    destruct (still_there where_to own latest) eqn:T; [|discriminate].
    destruct tools; [|discriminate]. intro H. injection H as ->.
    split; [reflexivity|]. intros ->. exact (proj1 (exact _ _) T).
  - intros [-> Own]. cbn.
    assert (still_there where_to own here = true) as ->; [|reflexivity].
    destruct where_to; [|reflexivity]. apply exact. exact (Own eq_refl).
Qed.

(** Where an approval lets a request go on, a receipt would too, and at the
    same turn. The two waits differ only for a conversation that moved on. *)
Theorem the_two_waits_differ_only_after_other_turns own now :
  resume At_its_own_turn own now = resume At_the_latest_turn own now \/
  (resume At_its_own_turn own now = Ends Conversation_moved_on /\
   exists tools latest, now = Its_conversation tools latest /\ latest <> own).
Proof.
  destruct now as [| | |tools latest]; cbn; try (left; reflexivity).
  destruct (same latest own) eqn:T; [left; reflexivity|]. right. split; [reflexivity|].
  exists tools, latest. split; [reflexivity|]. intro E.
  apply (proj2 (exact _ _)) in E. congruence.
Qed.

(** The reason names what happened to the conversation. *)
Theorem an_ending_says_what_changed where_to own now why :
  resume where_to own now = Ends why ->
  match why with
  | Conversation_gone => now = No_conversation
  | Conversation_not_settled => now = Not_settled
  | Conversation_replaced => now = Another_conversation
  | Conversation_moved_on =>
      where_to = At_its_own_turn /\
      exists tools latest, now = Its_conversation tools latest /\ latest <> own
  | Tools_changed => exists latest, now = Its_conversation false latest
  end.
Proof.
  destruct now as [| | |tools latest]; cbn; try (intro H; injection H as <-; reflexivity).
  destruct (still_there where_to own latest) eqn:T.
  - destruct tools; [discriminate|]. intro H. injection H as <-. exists latest. reflexivity.
  - intro H. injection H as <-. destruct where_to; [|discriminate T].
    split; [reflexivity|]. exists tools, latest. split; [reflexivity|]. intro E.
    apply (proj2 (exact _ _)) in E. cbn in T. congruence.
Qed.
End Turn.
End Place.
