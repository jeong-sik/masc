(** Workspace_task_lifecycle laws, pure transition/verdict/claim/focus core,
    and mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to [lib/workspace/workspace_task_lifecycle_laws.{ml,mli}].

    Data payloads ([actor], [task_id], [timestamp], [vrf_id], [text]) are kept
    polymorphic so the extracted OCaml module runs directly on native OCaml
    [string] values without string-list conversion overhead.

    Outside the Rocq proof boundary (in [lib/workspace/workspace_task_lifecycle.ml]):
    - String trimming and empty-string normalization for [notes], [reason],
      and [completion_authority] identity checks.
    - Total constructor bijections between [Masc_domain] inline-record types
      and the extracted types here.
    - [ExtrOcamlBasic] mapping Rocq [bool], [list], [option], [prod], and
      [unit] to OCaml's built-in types. *)

From Coq Require Import List Bool.
Import ListNotations.

(** * Core parametric data types *)

Inductive status (actor timestamp vrf_id text : Type) :=
| Todo
| Claimed (assignee : actor) (claimed_at : timestamp)
| InProgress (assignee : actor) (started_at : timestamp)
| AwaitingVerification
    (assignee : actor)
    (started_at : timestamp)
    (submitted_at : timestamp)
    (verification_id : vrf_id)
| Done (assignee : actor) (completed_at : timestamp) (notes : option text)
| Cancelled (cancelled_by : actor) (cancelled_at : timestamp) (reason : option text).

Arguments Todo {actor timestamp vrf_id text}.
Arguments Claimed {actor timestamp vrf_id text} _ _.
Arguments InProgress {actor timestamp vrf_id text} _ _.
Arguments AwaitingVerification {actor timestamp vrf_id text} _ _ _ _.
Arguments Done {actor timestamp vrf_id text} _ _ _.
Arguments Cancelled {actor timestamp vrf_id text} _ _ _.

Inductive action :=
| Claim
| Start
| Done_action
| Cancel
| Release
| Submit_for_verification.

Inductive invalid (actor : Type) :=
| Verification_submission_required
| Verification_pending_verdict
| Current_owner_required (current_assignee : actor)
| Claim_required
| Invalid_transition.

Arguments Verification_submission_required {actor}.
Arguments Verification_pending_verdict {actor}.
Arguments Current_owner_required {actor} _.
Arguments Claim_required {actor}.
Arguments Invalid_transition {actor}.

Inductive verdict_invalid (vrf_id : Type) :=
| Verdict_authority_identity_required
| Verdict_rejection_reason_required
| Verification_id_mismatch (expected actual : vrf_id)
| Not_awaiting_verdict.

Arguments Verdict_authority_identity_required {vrf_id}.
Arguments Verdict_rejection_reason_required {vrf_id}.
Arguments Verification_id_mismatch {vrf_id} _ _.
Arguments Not_awaiting_verdict {vrf_id}.

Inductive verdict_input :=
| Verdict_approved
| Verdict_rejected (reason_non_blank : bool).

Record decision (actor task_id timestamp vrf_id text : Type) := {
  new_status : status actor timestamp vrf_id text;
  set_current : option task_id;
}.

Arguments Build_decision {actor task_id timestamp vrf_id text} _ _.
Arguments new_status {actor task_id timestamp vrf_id text} _.
Arguments set_current {actor task_id timestamp vrf_id text} _.

Record verdict_outcome (actor task_id timestamp vrf_id text : Type) := {
  vd_decision : decision actor task_id timestamp vrf_id text;
  vd_producer : actor;
  vd_verification_id : vrf_id;
}.

Arguments Build_verdict_outcome {actor task_id timestamp vrf_id text} _ _ _.
Arguments vd_decision {actor task_id timestamp vrf_id text} _.
Arguments vd_producer {actor task_id timestamp vrf_id text} _.
Arguments vd_verification_id {actor task_id timestamp vrf_id text} _.

Inductive outcome (A E : Type) :=
| Ok_out (v : A)
| Err_out (e : E).

Arguments Ok_out {A E} _.
Arguments Err_out {A E} _.

Inductive claim_block (actor timestamp vrf_id text : Type) :=
| Claim_block_pending_verdict (verification_id : vrf_id)
| Claim_block_not_todo (st : status actor timestamp vrf_id text).

Arguments Claim_block_pending_verdict {actor timestamp vrf_id text} _.
Arguments Claim_block_not_todo {actor timestamp vrf_id text} _.

Inductive claim_decision (actor timestamp vrf_id text : Type) :=
| Claim_available
| Claim_unavailable (blk : claim_block actor timestamp vrf_id text).

Arguments Claim_available {actor timestamp vrf_id text}.
Arguments Claim_unavailable {actor timestamp vrf_id text} _.

Inductive claim_resolution (actor timestamp vrf_id text : Type) :=
| Worker_claim (st : status actor timestamp vrf_id text)
| Self_owned
| Held_by_other (holder : actor)
| Held_terminal (st : status actor timestamp vrf_id text)
| Held_pending_verdict (verification_id : vrf_id).

Arguments Worker_claim {actor timestamp vrf_id text} _.
Arguments Self_owned {actor timestamp vrf_id text}.
Arguments Held_by_other {actor timestamp vrf_id text} _.
Arguments Held_terminal {actor timestamp vrf_id text} _.
Arguments Held_pending_verdict {actor timestamp vrf_id text} _.

(** * Executable decision core (zero wildcard catch-alls) *)

Section Core.

Variables actor task_id timestamp vrf_id text : Type.

Local Notation st_t := (status actor timestamp vrf_id text).
Local Notation dec_t := (decision actor task_id timestamp vrf_id text).

Definition claim_decision_for_status (st : st_t) :
  claim_decision actor timestamp vrf_id text :=
  match st with
  | Todo => Claim_available
  | AwaitingVerification _ _ _ vid =>
      Claim_unavailable (Claim_block_pending_verdict vid)
  | Claimed a t => Claim_unavailable (Claim_block_not_todo (Claimed a t))
  | InProgress a t => Claim_unavailable (Claim_block_not_todo (InProgress a t))
  | Done a c n => Claim_unavailable (Claim_block_not_todo (Done a c n))
  | Cancelled b c r => Claim_unavailable (Claim_block_not_todo (Cancelled b c r))
  end.

Definition resolve_claim
    (same_actor : actor -> bool)
    (agent_name : actor)
    (now : timestamp)
    (st : st_t)
    : claim_resolution actor timestamp vrf_id text :=
  match claim_decision_for_status st with
  | Claim_available => Worker_claim (Claimed agent_name now)
  | Claim_unavailable (Claim_block_pending_verdict vid) =>
      Held_pending_verdict vid
  | Claim_unavailable (Claim_block_not_todo inner) =>
      match inner with
      | Claimed assignee _ =>
          if same_actor assignee then Self_owned else Held_by_other assignee
      | InProgress assignee _ =>
          if same_actor assignee then Self_owned else Held_by_other assignee
      | Done a c n => Held_terminal (Done a c n)
      | Cancelled b c r => Held_terminal (Cancelled b c r)
      | Todo => Held_terminal Todo
      | AwaitingVerification a s sub vid =>
          Held_terminal (AwaitingVerification a s sub vid)
      end
  end.

Definition decide_operator_cancel
    (operator_id : actor)
    (st : st_t)
    (now : timestamp)
    (trimmed_reason : option text)
    : outcome dec_t (invalid actor) :=
  match st with
  | Cancelled b c r => Ok_out {| new_status := Cancelled b c r; set_current := None |}
  | Done _ _ _ => Err_out Invalid_transition
  | Todo =>
      Ok_out {| new_status := Cancelled operator_id now trimmed_reason; set_current := None |}
  | Claimed _ _ =>
      Ok_out {| new_status := Cancelled operator_id now trimmed_reason; set_current := None |}
  | InProgress _ _ =>
      Ok_out {| new_status := Cancelled operator_id now trimmed_reason; set_current := None |}
  | AwaitingVerification _ _ _ _ =>
      Ok_out {| new_status := Cancelled operator_id now trimmed_reason; set_current := None |}
  end.

(** Note on laziness: [new_verification_id] is a thunk [unit -> vrf_id] called
    only inside the accepted [Submit_for_verification] branches so a refusal
    never allocates a fresh verification id. *)
Definition decide
    (new_verification_id : unit -> vrf_id)
    (same_agent : actor -> bool)
    (agent_name : actor)
    (tid : task_id)
    (st : st_t)
    (act : action)
    (now : timestamp)
    (reason : option text)
    : outcome dec_t (invalid actor) :=
  match act with
  | Claim =>
      match claim_decision_for_status st with
      | Claim_available =>
          Ok_out {| new_status := Claimed agent_name now; set_current := Some tid |}
      | Claim_unavailable (Claim_block_pending_verdict _) =>
          Err_out Verification_pending_verdict
      | Claim_unavailable (Claim_block_not_todo inner) =>
          match inner with
          | Claimed assignee t =>
              if same_agent assignee
              then Ok_out {| new_status := Claimed assignee t; set_current := None |}
              else Err_out (Current_owner_required assignee)
          | InProgress assignee t =>
              if same_agent assignee
              then Ok_out {| new_status := InProgress assignee t; set_current := None |}
              else Err_out (Current_owner_required assignee)
          | Done a c n =>
              Ok_out {| new_status := Done a c n; set_current := None |}
          | Cancelled _ _ _ => Err_out Invalid_transition
          | Todo => Err_out Invalid_transition
          | AwaitingVerification _ _ _ _ => Err_out Invalid_transition
          end
      end
  | Start =>
      match st with
      | Claimed assignee _ =>
          if same_agent assignee
          then Ok_out {| new_status := InProgress assignee now; set_current := Some tid |}
          else Err_out (Current_owner_required assignee)
      | InProgress assignee t =>
          if same_agent assignee
          then Ok_out {| new_status := InProgress assignee t; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | Done a c n =>
          Ok_out {| new_status := Done a c n; set_current := None |}
      | Todo => Err_out Invalid_transition
      | AwaitingVerification _ _ _ _ => Err_out Invalid_transition
      | Cancelled _ _ _ => Err_out Invalid_transition
      end
  | Done_action =>
      match st with
      | Claimed assignee _ =>
          if same_agent assignee
          then Err_out Verification_submission_required
          else Err_out (Current_owner_required assignee)
      | InProgress assignee _ =>
          if same_agent assignee
          then Err_out Verification_submission_required
          else Err_out (Current_owner_required assignee)
      | Done a c n =>
          Ok_out {| new_status := Done a c n; set_current := None |}
      | Todo => Err_out Invalid_transition
      | AwaitingVerification _ _ _ _ => Err_out Invalid_transition
      | Cancelled _ _ _ => Err_out Invalid_transition
      end
  | Cancel =>
      match st with
      | Cancelled b c r =>
          Ok_out {| new_status := Cancelled b c r; set_current := None |}
      | Todo =>
          Ok_out {| new_status := Cancelled agent_name now reason; set_current := None |}
      | Claimed assignee _ =>
          if same_agent assignee
          then Ok_out {| new_status := Cancelled agent_name now reason; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | InProgress assignee _ =>
          if same_agent assignee
          then Ok_out {| new_status := Cancelled agent_name now reason; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | AwaitingVerification assignee _ _ _ =>
          if same_agent assignee
          then Ok_out {| new_status := Cancelled agent_name now reason; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | Done _ _ _ => Err_out Invalid_transition
      end
  | Release =>
      match st with
      | Claimed assignee _ =>
          if same_agent assignee
          then Ok_out {| new_status := Todo; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | InProgress assignee _ =>
          if same_agent assignee
          then Ok_out {| new_status := Todo; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | AwaitingVerification assignee _ _ _ =>
          if same_agent assignee
          then Err_out Invalid_transition
          else Err_out (Current_owner_required assignee)
      | Todo =>
          Ok_out {| new_status := Todo; set_current := None |}
      | Done _ _ _ => Err_out Invalid_transition
      | Cancelled _ _ _ => Err_out Invalid_transition
      end
  | Submit_for_verification =>
      match st with
      | Claimed assignee claimed_at =>
          if same_agent assignee
          then
            Ok_out
              {| new_status :=
                   AwaitingVerification assignee claimed_at now (new_verification_id tt)
               ; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | InProgress assignee started_at =>
          if same_agent assignee
          then
            Ok_out
              {| new_status :=
                   AwaitingVerification assignee started_at now (new_verification_id tt)
               ; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | AwaitingVerification assignee started_at _ _ =>
          if same_agent assignee
          then
            Ok_out
              {| new_status :=
                   AwaitingVerification assignee started_at now (new_verification_id tt)
               ; set_current := None |}
          else Err_out (Current_owner_required assignee)
      | Todo => Err_out Claim_required
      | Done _ _ _ => Err_out Invalid_transition
      | Cancelled _ _ _ => Err_out Invalid_transition
      end
  end.

Definition decide_verdict
    (authority_has_identity : bool)
    (vrf_eqb : vrf_id -> vrf_id -> bool)
    (verdict : verdict_input)
    (tid : task_id)
    (expected_vrf_id : vrf_id)
    (st : st_t)
    (now : timestamp)
    (notes : option text)
    : outcome (verdict_outcome actor task_id timestamp vrf_id text) (verdict_invalid vrf_id) :=
  match st with
  | AwaitingVerification assignee started_at _ actual_vrf_id =>
      if vrf_eqb expected_vrf_id actual_vrf_id then
        match verdict with
        | Verdict_approved =>
            if authority_has_identity then
              Ok_out
                {| vd_decision := {| new_status := Done assignee now notes; set_current := None |}
                 ; vd_producer := assignee
                 ; vd_verification_id := actual_vrf_id |}
            else Err_out Verdict_authority_identity_required
        | Verdict_rejected reason_non_blank =>
            if reason_non_blank then
              if authority_has_identity then
                Ok_out
                  {| vd_decision :=
                       {| new_status := InProgress assignee started_at; set_current := Some tid |}
                   ; vd_producer := assignee
                   ; vd_verification_id := actual_vrf_id |}
              else Err_out Verdict_authority_identity_required
            else Err_out Verdict_rejection_reason_required
        end
      else Err_out (Verification_id_mismatch expected_vrf_id actual_vrf_id)
  | Todo => Err_out Not_awaiting_verdict
  | Claimed _ _ => Err_out Not_awaiting_verdict
  | InProgress _ _ => Err_out Not_awaiting_verdict
  | Done _ _ _ => Err_out Not_awaiting_verdict
  | Cancelled _ _ _ => Err_out Not_awaiting_verdict
  end.

Definition is_active_for
    (actor_eqb : actor -> actor -> bool)
    (producer : actor)
    (st : st_t)
    : bool :=
  match st with
  | Claimed assignee _ => actor_eqb assignee producer
  | InProgress assignee _ => actor_eqb assignee producer
  | Todo => false
  | AwaitingVerification _ _ _ _ => false
  | Done _ _ _ => false
  | Cancelled _ _ _ => false
  end.

Fixpoint holds_active
    (actor_eqb : actor -> actor -> bool)
    (task_eqb : task_id -> task_id -> bool)
    (producer : actor)
    (tasks : list (task_id * st_t))
    (target_id : task_id)
    : bool :=
  match tasks with
  | [] => false
  | (tid, st) :: rest =>
      if task_eqb tid target_id then
        if is_active_for actor_eqb producer st then true
        else holds_active actor_eqb task_eqb producer rest target_id
      else holds_active actor_eqb task_eqb producer rest target_id
  end.

Definition focus_after_rejection
    (actor_eqb : actor -> actor -> bool)
    (task_eqb : task_id -> task_id -> bool)
    (producer : actor)
    (rejected_task : task_id)
    (current_task : option task_id)
    (tasks : list (task_id * st_t))
    : task_id :=
  match current_task with
  | None => rejected_task
  | Some other =>
      if task_eqb other rejected_task then rejected_task
      else if holds_active actor_eqb task_eqb producer tasks other then other
      else rejected_task
  end.

(** * Mechanized invariants *)

Definition is_done (st : st_t) : bool :=
  match st with
  | Done _ _ _ => true
  | Todo | Claimed _ _ | InProgress _ _ | AwaitingVerification _ _ _ _ | Cancelled _ _ _ => false
  end.

Definition holder_of (st : st_t) : option actor :=
  match st with
  | Claimed a _ | InProgress a _ | AwaitingVerification a _ _ _ => Some a
  | Todo | Done _ _ _ | Cancelled _ _ _ => None
  end.

(** 1. No Keeper agent action can transition a non-Done task into Done; on Done,
       accepted agent actions are strictly idempotent. *)
Theorem no_agent_action_enters_done
    new_vid same_agent agent_name tid st act now reason d :
  decide new_vid same_agent agent_name tid st act now reason = Ok_out d ->
  (is_done st = false -> is_done d.(new_status) = false) /\
  (forall a c n, st = Done a c n -> d.(new_status) = Done a c n /\ d.(set_current) = None).
Proof.
  intros H. split.
  - destruct act, st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try destruct (same_agent a);
      try discriminate;
      inversion H; subst; intros _; reflexivity.
  - intros a c n ->.
    destruct act; simpl in H; try discriminate;
      inversion H; subst; split; reflexivity.
Qed.

(** 2. [Done] is produced by [decide_verdict] if and only if the task is
       [AwaitingVerification], the verification id matches, the verdict is
       [Verdict_approved], and the authority carries an identity. *)
Theorem done_only_via_approved_verdict
    auth_ok vrf_eqb v tid exp_vid st now notes vd :
  (decide_verdict auth_ok vrf_eqb v tid exp_vid st now notes = Ok_out vd /\
   is_done vd.(vd_decision).(new_status) = true) <->
  (exists a start sub act_vid,
     st = AwaitingVerification a start sub act_vid /\
     vrf_eqb exp_vid act_vid = true /\
     v = Verdict_approved /\
     auth_ok = true /\
     vd = {| vd_decision := {| new_status := Done a now notes; set_current := None |}
           ; vd_producer := a
           ; vd_verification_id := act_vid |}).
Proof.
  split.
  - intros [Hdec Hdone].
    destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in Hdec; try discriminate.
    destruct (vrf_eqb exp_vid vid) eqn:Heq; [|discriminate].
    destruct v as [|rb].
    + destruct auth_ok eqn:Hauth; [|discriminate].
      inversion Hdec; subst.
      exists a, s, sub, vid. repeat split; try assumption; reflexivity.
    + destruct rb; [|discriminate].
      destruct auth_ok; [|discriminate].
      inversion Hdec; subst; simpl in Hdone; discriminate.
  - intros (a & start & sub & act_vid & -> & Heq & -> & -> & ->).
    simpl. rewrite Heq. split; reflexivity.
Qed.

(** 3. Constitution ownership rule: another actor cannot mutate a held task
       under any agent action — every action returns [Err_out], with
       [Current_owner_required owner] on all [Claimed]/[InProgress] actions
       and on [AwaitingVerification] [Cancel]/[Release]/[Submit_for_verification],
       [Verification_pending_verdict] on [AwaitingVerification] [Claim], and
       [Invalid_transition] on [AwaitingVerification] [Start]/[Done_action]. *)
Theorem held_by_other_refused_across_all_actions
    new_vid same_agent agent_name tid st act now reason owner :
  holder_of st = Some owner ->
  same_agent owner = false ->
  (forall d, decide new_vid same_agent agent_name tid st act now reason <> Ok_out d) /\
  match st, act with
  | AwaitingVerification _ _ _ _, Claim =>
      decide new_vid same_agent agent_name tid st act now reason =
        Err_out Verification_pending_verdict
  | AwaitingVerification _ _ _ _, Start =>
      decide new_vid same_agent agent_name tid st act now reason =
        Err_out Invalid_transition
  | AwaitingVerification _ _ _ _, Done_action =>
      decide new_vid same_agent agent_name tid st act now reason =
        Err_out Invalid_transition
  | _, _ =>
      decide new_vid same_agent agent_name tid st act now reason =
        Err_out (Current_owner_required owner)
  end.
Proof.
  intros Hhold Hneq. split.
  - intros d.
    destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try discriminate;
      inversion Hhold; subst a;
      destruct act; simpl; try rewrite Hneq; discriminate.
  - destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try discriminate;
      inversion Hhold; subst a;
      destruct act; simpl; try rewrite Hneq; reflexivity.
Qed.

(** 4. An [AwaitingVerification] obligation cannot be claimed by anyone,
       regardless of [same_actor] / [same_agent]. *)
Theorem awaiting_unclaimable_by_anyone
    same_actor new_vid same_agent agent_name tid a s sub vid now reason :
  resolve_claim same_actor agent_name now (AwaitingVerification a s sub vid) =
    Held_pending_verdict vid /\
  decide new_vid same_agent agent_name tid (AwaitingVerification a s sub vid) Claim now reason =
    Err_out Verification_pending_verdict.
Proof.
  split; reflexivity.
Qed.

(** 5. RFC-0417 §4.1: the current holder can always cancel immediately,
       including while [AwaitingVerification]. *)
Theorem holder_cancel_always_succeeds
    new_vid same_agent agent_name tid st now reason owner :
  holder_of st = Some owner ->
  same_agent owner = true ->
  decide new_vid same_agent agent_name tid st Cancel now reason =
    Ok_out {| new_status := Cancelled agent_name now reason; set_current := None |}.
Proof.
  destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl; intros Hhold Heq;
    try discriminate;
    inversion Hhold; subst a;
    rewrite Heq; reflexivity.
Qed.

(** 6. [Done] cannot be cancelled by either an agent or an operator, while
       [Cancelled] is idempotent under both. *)
Theorem done_cannot_be_cancelled
    new_vid same_agent agent_name op tid a c n b c0 r0 now r1 r2 :
  decide new_vid same_agent agent_name tid (Done a c n) Cancel now r1 =
    Err_out Invalid_transition /\
  decide_operator_cancel op (Done a c n) now r2 =
    Err_out Invalid_transition /\
  decide new_vid same_agent agent_name tid (Cancelled b c0 r0) Cancel now r1 =
    Ok_out {| new_status := Cancelled b c0 r0; set_current := None |} /\
  decide_operator_cancel op (Cancelled b c0 r0) now r2 =
    Ok_out {| new_status := Cancelled b c0 r0; set_current := None |}.
Proof.
  repeat split; reflexivity.
Qed.

(** 7. Constitution timestamp invariant: [started_at] is preserved across
       submission, resubmission, and rejection. *)
Theorem started_at_preserved_across_submit_resubmit_and_reject
    new_vid same_agent agent_name tid a t0 sub1 vid1 now1 now2 now3 reason
    vrf_eqb exp_vid notes :
  same_agent a = true ->
  vrf_eqb exp_vid vid1 = true ->
  decide new_vid same_agent agent_name tid (InProgress a t0) Submit_for_verification now1 reason =
    Ok_out
      {| new_status := AwaitingVerification a t0 now1 (new_vid tt)
       ; set_current := None |} /\
  decide new_vid same_agent agent_name tid (AwaitingVerification a t0 sub1 vid1)
    Submit_for_verification now2 reason =
    Ok_out
      {| new_status := AwaitingVerification a t0 now2 (new_vid tt)
       ; set_current := None |} /\
  decide_verdict true vrf_eqb (Verdict_rejected true) tid exp_vid
    (AwaitingVerification a t0 sub1 vid1) now3 notes =
    Ok_out
      {| vd_decision := {| new_status := InProgress a t0; set_current := Some tid |}
       ; vd_producer := a
       ; vd_verification_id := vid1 |}.
Proof.
  intros Hsame Hvrf. simpl. rewrite Hsame, Hvrf.
  repeat split; reflexivity.
Qed.

(** 8. A stale verdict whose verification id does not match the current
       submission is always refused with [Verification_id_mismatch]. *)
Theorem stale_verdict_refused
    auth_ok vrf_eqb v tid exp_vid a t0 sub actual_vid now notes :
  vrf_eqb exp_vid actual_vid = false ->
  decide_verdict auth_ok vrf_eqb v tid exp_vid (AwaitingVerification a t0 sub actual_vid) now notes =
    Err_out (Verification_id_mismatch exp_vid actual_vid).
Proof.
  intros Hne. simpl. rewrite Hne. reflexivity.
Qed.

(** 9. On matching [AwaitingVerification], blank rejection reasons and blank
       authority identities are always refused in the exact boundary order. *)
Theorem verdict_requires_identity_and_nonblank_rejection_reason
    auth_ok vrf_eqb tid exp_vid a t0 sub actual_vid now notes :
  vrf_eqb exp_vid actual_vid = true ->
  decide_verdict auth_ok vrf_eqb (Verdict_rejected false) tid exp_vid
    (AwaitingVerification a t0 sub actual_vid) now notes =
    Err_out Verdict_rejection_reason_required /\
  decide_verdict false vrf_eqb Verdict_approved tid exp_vid
    (AwaitingVerification a t0 sub actual_vid) now notes =
    Err_out Verdict_authority_identity_required /\
  decide_verdict false vrf_eqb (Verdict_rejected true) tid exp_vid
    (AwaitingVerification a t0 sub actual_vid) now notes =
    Err_out Verdict_authority_identity_required.
Proof.
  intros Hvrf. simpl. rewrite Hvrf. repeat split; reflexivity.
Qed.

(** 10. Multi-step inductive trace safety across both agent-action and
        completion-authority boundaries: starting from [Todo], ANY finite
        trace ending in [Done] must execute [Claim], then
        [Submit_for_verification], then [Verdict_approved] in strict causal
        order. *)

Inductive lifecycle_event :=
| Ev_agent (act : action)
| Ev_operator_cancel
| Ev_verdict (v : verdict_input).

Inductive step : st_t -> lifecycle_event -> st_t -> Prop :=
| Step_agent new_vid same_agent agent_name tid now reason act st d :
    decide new_vid same_agent agent_name tid st act now reason = Ok_out d ->
    step st (Ev_agent act) d.(new_status)
| Step_operator_cancel op now reason st d :
    decide_operator_cancel op st now reason = Ok_out d ->
    step st Ev_operator_cancel d.(new_status)
| Step_verdict auth_ok vrf_eqb v tid exp_vid now notes st vd :
    decide_verdict auth_ok vrf_eqb v tid exp_vid st now notes = Ok_out vd ->
    step st (Ev_verdict v) vd.(vd_decision).(new_status).

Inductive trace : st_t -> list lifecycle_event -> st_t -> Prop :=
| Trace_nil st : trace st [] st
| Trace_cons st ev st' evs q :
    step st ev st' -> trace st' evs q -> trace st (ev :: evs) q.

Definition unclaimed (st : st_t) : Prop :=
  match st with
  | Todo | Cancelled _ _ _ => True
  | Claimed _ _ | InProgress _ _ | AwaitingVerification _ _ _ _ | Done _ _ _ => False
  end.

Definition unsubmitted (st : st_t) : Prop :=
  match st with
  | Todo | Claimed _ _ | InProgress _ _ | Cancelled _ _ _ => True
  | AwaitingVerification _ _ _ _ | Done _ _ _ => False
  end.

Lemma step_leaves_unclaimed_only_via_claim st ev st' :
  unclaimed st -> step st ev st' ->
  unclaimed st' \/ (ev = Ev_agent Claim /\ unsubmitted st').
Proof.
  intros Hu Hs.
  inversion Hs; subst.
  - destruct act, st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try contradiction; try discriminate;
      inversion H; subst; simpl; auto.
  - destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try contradiction; try discriminate;
      inversion H; subst; simpl; auto.
  - destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try contradiction; discriminate.
Qed.

Lemma step_leaves_unsubmitted_only_via_submit st ev st' :
  unsubmitted st -> step st ev st' ->
  unsubmitted st' \/ (ev = Ev_agent Submit_for_verification /\ is_done st' = false).
Proof.
  intros Hu Hs.
  inversion Hs; subst.
  - destruct act, st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try contradiction;
      try destruct (same_agent a);
      try discriminate;
      inversion H; subst; simpl; auto.
  - destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try contradiction; try discriminate;
      inversion H; subst; simpl; auto.
  - destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try contradiction; discriminate.
Qed.

Lemma step_enters_done_only_via_approved st ev st' :
  is_done st = false -> step st ev st' ->
  is_done st' = false \/ ev = Ev_verdict Verdict_approved.
Proof.
  intros Hnd Hs.
  inversion Hs; subst.
  - left. exact (proj1 (no_agent_action_enters_done _ _ _ _ _ _ _ _ _ H) Hnd).
  - destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try discriminate; inversion H; subst; left; reflexivity.
  - destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl in *;
      try discriminate.
    destruct (vrf_eqb exp_vid vid); [|discriminate].
    destruct v as [|rb].
    + destruct auth_ok; [|discriminate]. right. reflexivity.
    + destruct rb; [|discriminate].
      destruct auth_ok; [|discriminate].
      inversion H; subst; left; reflexivity.
Qed.

Lemma trace_needs_approved st evs q :
  is_done st = false -> is_done q = true -> trace st evs q ->
  exists mid post, evs = mid ++ Ev_verdict Verdict_approved :: post.
Proof.
  intros Hnd Hdq Ht.
  induction Ht as [st | st ev st' evs q Hs Ht IH].
  - congruence.
  - destruct (step_enters_done_only_via_approved st ev st' Hnd Hs) as [Hnd' | ->].
    + destruct (IH Hnd' Hdq) as (mid & post & ->).
      exists (ev :: mid), post. reflexivity.
    + exists [], evs. reflexivity.
Qed.

Lemma trace_from_unsubmitted_to_done st evs q :
  unsubmitted st -> is_done q = true -> trace st evs q ->
  exists pre mid post,
    evs = pre ++ Ev_agent Submit_for_verification :: mid ++ Ev_verdict Verdict_approved :: post.
Proof.
  intros Hu Hdq Ht.
  induction Ht as [st | st ev st' evs q Hs Ht IH].
  - destruct st; simpl in *; [discriminate | discriminate | discriminate | contradiction | contradiction | discriminate].
  - destruct (step_leaves_unsubmitted_only_via_submit st ev st' Hu Hs) as [Hu' | [-> Hnd']].
    + destruct (IH Hu' Hdq) as (pre & mid & post & ->).
      exists (ev :: pre), mid, post. reflexivity.
    + destruct (trace_needs_approved st' evs q Hnd' Hdq Ht) as (mid & post & ->).
      exists [], mid, post. reflexivity.
Qed.

Lemma trace_from_unclaimed_to_done st evs q :
  unclaimed st -> is_done q = true -> trace st evs q ->
  exists pre mid1 mid2 post,
    evs = pre ++ Ev_agent Claim :: mid1 ++ Ev_agent Submit_for_verification :: mid2 ++ Ev_verdict Verdict_approved :: post.
Proof.
  intros Hu Hdq Ht.
  induction Ht as [st | st ev st' evs q Hs Ht IH].
  - destruct st; simpl in *; [discriminate | contradiction | contradiction | contradiction | contradiction | discriminate].
  - destruct (step_leaves_unclaimed_only_via_claim st ev st' Hu Hs) as [Hu' | [-> Hus']].
    + destruct (IH Hu' Hdq) as (pre & mid1 & mid2 & post & ->).
      exists (ev :: pre), mid1, mid2, post. reflexivity.
    + destruct (trace_from_unsubmitted_to_done st' evs q Hus' Hdq Ht) as (mid1 & mid2 & post & ->).
      exists [], mid1, mid2, post. reflexivity.
Qed.

Theorem two_boundary_completion_trace evs a c n :
  trace Todo evs (Done a c n) ->
  exists pre mid1 mid2 post,
    evs = pre ++ Ev_agent Claim :: mid1 ++ Ev_agent Submit_for_verification :: mid2 ++ Ev_verdict Verdict_approved :: post.
Proof.
  intros Ht.
  apply trace_from_unclaimed_to_done with (st := Todo) (q := Done a c n);
    [exact I | reflexivity | exact Ht].
Qed.

(** 11. Submitting completion evidence from [Todo] always requires claiming first. *)
Theorem submit_from_todo_requires_claim
    new_vid same_agent agent_name tid now reason :
  decide new_vid same_agent agent_name tid Todo Submit_for_verification now reason =
    Err_out Claim_required.
Proof.
  reflexivity.
Qed.

(** 12. [focus_after_rejection] keeps another task's focus if and only if
        [current_task] names a distinct task in [tasks] that [producer]
        actively holds ([Claimed] or [InProgress]); otherwise it returns
        [rejected_task]. *)

Definition actively_held_by
    (actor_eqb : actor -> actor -> bool)
    (task_eqb : task_id -> task_id -> bool)
    (producer : actor)
    (tasks : list (task_id * st_t))
    (target_id : task_id) : Prop :=
  exists tid st,
    In (tid, st) tasks /\
    task_eqb tid target_id = true /\
    exists assignee ts,
      (st = Claimed assignee ts \/ st = InProgress assignee ts) /\
      actor_eqb assignee producer = true.

Lemma is_active_for_iff actor_eqb producer st :
  is_active_for actor_eqb producer st = true <->
  exists assignee ts,
    (st = Claimed assignee ts \/ st = InProgress assignee ts) /\
    actor_eqb assignee producer = true.
Proof.
  destruct st as [|a t|a t|a s sub vid|a c n|b c r]; simpl; split;
    try discriminate;
    try (intros (a' & ts & [H1 | H2] & _); discriminate).
  - intros Ha. exists a, t. split; [left; reflexivity | exact Ha].
  - intros (a' & ts & [H1 | H2] & Ha); [inversion H1; subst; exact Ha | discriminate].
  - intros Ha. exists a, t. split; [right; reflexivity | exact Ha].
  - intros (a' & ts & [H1 | H2] & Ha); [discriminate | inversion H2; subst; exact Ha].
Qed.

Lemma holds_active_iff actor_eqb task_eqb producer tasks target_id :
  holds_active actor_eqb task_eqb producer tasks target_id = true <->
  actively_held_by actor_eqb task_eqb producer tasks target_id.
Proof.
  unfold actively_held_by.
  induction tasks as [|[tid st] rest IH]; simpl.
  - split; [discriminate | intros (? & ? & [] & _)].
  - destruct (task_eqb tid target_id) eqn:Htid.
    + destruct (is_active_for actor_eqb producer st) eqn:Hact.
      * split; [intros _| intros _; reflexivity].
        exists tid, st. split; [left; reflexivity|]. split; [exact Htid|].
        apply is_active_for_iff. exact Hact.
      * rewrite IH. split.
        -- intros (tid' & st' & Hin & Ht' & Hheld).
           exists tid', st'. split; [right; exact Hin | split; assumption].
        -- intros (tid' & st' & [Heq | Hin] & Ht' & Hheld).
           ++ inversion Heq; subst tid' st'.
              apply is_active_for_iff in Hheld. congruence.
           ++ exists tid', st'. split; [exact Hin | split; assumption].
    + rewrite IH. split.
      * intros (tid' & st' & Hin & Ht' & Hheld).
        exists tid', st'. split; [right; exact Hin | split; assumption].
      * intros (tid' & st' & [Heq | Hin] & Ht' & Hheld).
        -- inversion Heq; subst tid' st'. congruence.
        -- exists tid', st'. split; [exact Hin | split; assumption].
Qed.

Theorem focus_after_rejection_exact
    actor_eqb task_eqb producer rejected_task current_task tasks :
  (forall other,
     current_task = Some other ->
     task_eqb other rejected_task = false ->
     actively_held_by actor_eqb task_eqb producer tasks other ->
     focus_after_rejection actor_eqb task_eqb producer rejected_task current_task tasks = other) /\
  ((forall other,
      current_task = Some other ->
      task_eqb other rejected_task = true \/
      ~ actively_held_by actor_eqb task_eqb producer tasks other) ->
   focus_after_rejection actor_eqb task_eqb producer rejected_task current_task tasks =
     rejected_task).
Proof.
  split.
  - intros other -> Hne Hheld.
    apply holds_active_iff in Hheld.
    simpl. rewrite Hne, Hheld. reflexivity.
  - intros Hnone. destruct current_task as [other|]; simpl; [|reflexivity].
    destruct (Hnone other eq_refl) as [Heq | Hnheld].
    + rewrite Heq. reflexivity.
    + destruct (task_eqb other rejected_task); [reflexivity|].
      destruct (holds_active actor_eqb task_eqb producer tasks other) eqn:Hact; [|reflexivity].
      exfalso. apply Hnheld. apply holds_active_iff. exact Hact.
Qed.

End Core.

(** * Authoritative target of a multi-task transition.

    The store is a list, not a total function from id to status. An id
    projected by a first-row index must not authorize replacing every row
    with that id. [locate] checks the whole identity, including identical
    duplicates. It stops at the second match and allocates no filtered list. *)
Inductive selection (A : Type) :=
| Missing
| Unique (row : A)
| Ambiguous.
Arguments Missing {A}.
Arguments Unique {A} row.
Arguments Ambiguous {A}.

Section Backlog.
  Variable A : Type.
  Variable target : A -> bool.

  Fixpoint locate (rows : list A) : selection A :=
    match rows with
    | [] => Missing
    | row :: rest =>
        if target row then
          if existsb target rest then Ambiguous else Unique row
        else locate rest
    end.

  Definition replace_if_selected (updated row : A) : A :=
    if target row then updated else row.

  Lemma has_target rows :
    existsb target rows = match filter target rows with [] => false | _ :: _ => true end.
  Proof.
    induction rows as [|row rows IH]; simpl; [reflexivity|].
    destruct (target row); simpl; auto.
  Qed.

  Theorem locate_exact rows :
    locate rows =
    match filter target rows with
    | [] => Missing
    | [row] => Unique row
    | _ :: _ :: _ => Ambiguous
    end.
  Proof.
    induction rows as [|row rows IH]; simpl; [reflexivity|].
    destruct (target row); [rewrite has_target; destruct (filter target rows)|]; auto.
  Qed.

  Theorem unique_iff rows row :
    locate rows = Unique row <-> filter target rows = [row].
  Proof.
    rewrite locate_exact. destruct (filter target rows) as [|r [|r' rs]];
      simpl; split; intros; congruence.
  Qed.

  Theorem unrelated_rows_unchanged updated rows :
    target updated = true ->
    filter (fun r => negb (target r)) (map (replace_if_selected updated) rows) =
    filter (fun r => negb (target r)) rows.
  Proof.
    intro U. induction rows as [|r rows IH]; simpl; [reflexivity|].
    unfold replace_if_selected in *. destruct (target r) eqn:R;
      simpl; rewrite ?U, ?R, IH; reflexivity.
  Qed.

  Theorem commit_exactly_once old updated rows :
    locate rows = Unique old -> target updated = true ->
    locate (map (replace_if_selected updated) rows) = Unique updated.
  Proof.
    rewrite !unique_iff. intros H U.
    assert (M : forall rs,
      filter target (map (replace_if_selected updated) rs) =
      map (fun _ => updated) (filter target rs)).
    { induction rs as [|r rs IH]; simpl; [reflexivity|].
      unfold replace_if_selected in *. destruct (target r) eqn:R;
        simpl; rewrite ?U, ?R, IH; reflexivity. }
    rewrite M, H; reflexivity.
  Qed.

  Theorem duplicate_rows_have_no_winner first second rows :
    target first = true -> target second = true ->
    locate (first :: second :: rows) = Ambiguous.
  Proof. intros H K; simpl; rewrite H, K; reflexivity. Qed.
End Backlog.
