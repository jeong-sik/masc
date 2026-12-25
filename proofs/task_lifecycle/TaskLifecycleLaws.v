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

From Stdlib Require Import List Bool PeanoNat Lia.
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
| Worker_claim (claimed final : status actor timestamp vrf_id text)
| Start_owned (st : status actor timestamp vrf_id text)
| Self_owned
| Held_by_other (holder : actor)
| Held_terminal (st : status actor timestamp vrf_id text)
| Held_pending_verdict (verification_id : vrf_id).

Arguments Worker_claim {actor timestamp vrf_id text} _ _.
Arguments Start_owned {actor timestamp vrf_id text} _.
Arguments Self_owned {actor timestamp vrf_id text}.
Arguments Held_by_other {actor timestamp vrf_id text} _.
Arguments Held_terminal {actor timestamp vrf_id text} _.
Arguments Held_pending_verdict {actor timestamp vrf_id text} _.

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

  (** The approval outbox admits at most one row per Task, and both
      delivery codecs require nonblank producer and verification names. *)
  Definition can_stage_verdict producer_present verification_present approvals :=
    producer_present && verification_present && negb (existsb target approvals).

  Theorem verdict_outbox_safe producer_present verification_present approvals :
    can_stage_verdict producer_present verification_present approvals = true <->
      producer_present = true /\ verification_present = true /\ filter target approvals = [].
  Proof.
    unfold can_stage_verdict. rewrite !andb_true_iff, negb_true_iff, has_target.
    destruct (filter target approvals); intuition congruence.
  Qed.
End Backlog.

(** Reserve a consecutive range in a nonnegative machine integer. Check
    the remaining capacity by subtraction before computing a successor.
    [highest] is a maximum observed by the workspace, initially zero. *)
Definition allocation_start (ceiling highest count : nat) : option nat :=
  if (0 <? count) && (count <=? ceiling) && (highest <=? ceiling - count)
  then Some (S highest)
  else None.

Theorem allocation_exact ceiling highest count first :
  allocation_start ceiling highest count = Some first <->
  0 < count /\ first = S highest /\ highest + count <= ceiling.
Proof.
  unfold allocation_start.
  destruct ((0 <? count) && (count <=? ceiling) && (highest <=? ceiling - count)) eqn:B.
  - rewrite !andb_true_iff, Nat.ltb_lt, !Nat.leb_le in B.
    split; [intro H; inversion H; lia|intros [_ [-> _]]; reflexivity].
  - rewrite !andb_false_iff, Nat.ltb_ge, !Nat.leb_gt in B.
    split; [discriminate|lia].
Qed.

Theorem allocation_fresh_and_bounded ceiling highest count first index :
  allocation_start ceiling highest count = Some first -> index < count ->
  highest < first + index /\ first + index <= ceiling.
Proof. rewrite allocation_exact. lia. Qed.

Theorem distinct_offsets first i j : i <> j -> first + i <> first + j.
Proof. lia. Qed.

(** At publication even a Task created without a Goal must not
    inherit a reference from the existing Goal index. *)
Definition creation_available {row : Type} (reserved : row -> bool) proposed :=
  negb (existsb reserved proposed).

Theorem creation_available_iff {row : Type} (reserved : row -> bool) proposed :
  creation_available reserved proposed = true <->
  forall r, In r proposed -> reserved r = false.
Proof.
  unfold creation_available. rewrite negb_true_iff.
  split.
  - intros No r Member. destruct (reserved r) eqn:E; [|reflexivity].
    assert (existsb reserved proposed = true) by (apply existsb_exists; eauto).
    congruence.
  - intros Clear. destruct (existsb reserved proposed) eqn:E; [|reflexivity].
    apply existsb_exists in E as (r & Member & Hit).
    specialize (Clear _ Member). congruence.
Qed.

(** * Executable decision core (zero wildcard catch-alls) *)

Section Core.

Variables actor task_id timestamp vrf_id text : Type.

Local Abbreviation st_t := (status actor timestamp vrf_id text).
Local Abbreviation dec_t := (decision actor task_id timestamp vrf_id text).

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
    (auto_start : bool)
    (agent_name : actor)
    (now : timestamp)
    (st : st_t)
    : claim_resolution actor timestamp vrf_id text :=
  match claim_decision_for_status st with
  | Claim_available =>
      let claimed := Claimed agent_name now in
      Worker_claim claimed (if auto_start then InProgress agent_name now else claimed)
  | Claim_unavailable (Claim_block_pending_verdict vid) =>
      Held_pending_verdict vid
  | Claim_unavailable (Claim_block_not_todo inner) =>
      match inner with
      | Claimed assignee _ =>
          if same_actor assignee then
            if auto_start then Start_owned (InProgress assignee now) else Self_owned
          else Held_by_other assignee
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

Definition holds_active
    (actor_eqb : actor -> actor -> bool)
    (task_eqb : task_id -> task_id -> bool)
    (key : task_id -> task_id)
    (producer : actor)
    (tasks : list (task_id * st_t))
    (target_id : task_id)
    : bool :=
  match locate _ (fun row => task_eqb (key (fst row)) target_id) tasks with
  | Unique (id, st) =>
      task_eqb id target_id && is_active_for actor_eqb producer st
  | Missing | Ambiguous => false
  end.

Definition focus_after_rejection
    (actor_eqb : actor -> actor -> bool)
    (task_eqb : task_id -> task_id -> bool)
    (key : task_id -> task_id)
    (producer : actor)
    (rejected_task : task_id)
    (current_task : option task_id)
    (tasks : list (task_id * st_t))
    : task_id :=
  match current_task with
  | None => rejected_task
  | Some other =>
      if task_eqb other rejected_task then rejected_task
      else if holds_active actor_eqb task_eqb key producer tasks other then other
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
    same_actor auto_start new_vid same_agent agent_name tid a s sub vid now reason :
  resolve_claim same_actor auto_start agent_name now (AwaitingVerification a s sub vid) =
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
        [current_task] names one distinct canonical task in [tasks] that [producer]
        actively holds ([Claimed] or [InProgress]); otherwise it returns
        [rejected_task]. *)

Definition actively_held_by
    (actor_eqb : actor -> actor -> bool)
    (task_eqb : task_id -> task_id -> bool)
    (key : task_id -> task_id)
    (producer : actor)
    (tasks : list (task_id * st_t))
    (target_id : task_id) : Prop :=
  exists tid st,
    filter (fun row => task_eqb (key (fst row)) target_id) tasks = [(tid, st)] /\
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

Lemma holds_active_iff actor_eqb task_eqb key producer tasks target_id :
  holds_active actor_eqb task_eqb key producer tasks target_id = true <->
  actively_held_by actor_eqb task_eqb key producer tasks target_id.
Proof.
  unfold actively_held_by, holds_active. rewrite locate_exact.
  destruct (filter _ tasks) as [|[id st] [|row rows]];
    simpl; split; try discriminate;
    try (intros (? & ? & H & _); discriminate H).
  - rewrite andb_true_iff, is_active_for_iff. intros [E H]. exists id, st; auto.
  - intros (id' & st' & H & E & A). inversion H; subst.
    rewrite andb_true_iff, is_active_for_iff. auto.
Qed.

Theorem focus_after_rejection_exact
    actor_eqb task_eqb key producer rejected_task current_task tasks :
  (forall other,
     current_task = Some other ->
     task_eqb other rejected_task = false ->
     actively_held_by actor_eqb task_eqb key producer tasks other ->
     focus_after_rejection actor_eqb task_eqb key producer rejected_task current_task tasks = other) /\
  ((forall other,
      current_task = Some other ->
      task_eqb other rejected_task = true \/
      ~ actively_held_by actor_eqb task_eqb key producer tasks other) ->
   focus_after_rejection actor_eqb task_eqb key producer rejected_task current_task tasks =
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
      destruct (holds_active actor_eqb task_eqb key producer tasks other) eqn:Hact; [|reflexivity].
      exfalso. apply Hnheld. apply holds_active_iff. exact Hact.
Qed.


(** * Authorization history

    [audit] is ghost state, newest decision first. It describes which
    decisions authorized the commits, independently of event delivery.
    Authentication and request storage are external. Both human operators
    and system judges use [decide_verdict]. *)
Section Ownership.
Variable actor_eqb : actor -> actor -> bool.
Variable id_eqb : task_id -> task_id -> bool.
Variable vrf_eqb : vrf_id -> vrf_id -> bool.
Variable key : task_id -> task_id.
Hypothesis actors : forall x y, actor_eqb x y = true <-> x = y.
Hypothesis ids : forall x y, id_eqb x y = true <-> x = y.
Hypothesis vrfs : forall x y, vrf_eqb x y = true <-> x = y.

Inductive audit :=
| By_worker (who : actor) (act : action)
| Submitted (who : actor) (id : vrf_id)
| Answered (id : vrf_id) (v : verdict_input)
| Interrupted (id : vrf_id)
| Stopped (op : actor)
| Recovered (previous : actor).

Definition record_action who act (allocate : unit -> vrf_id) :=
  match act with
  | Submit_for_verification => Submitted who (allocate tt)
  | Claim | Start | Done_action | Cancel | Release => By_worker who act
  end.

Inductive accepted (tid : task_id) : st_t -> audit -> st_t -> Prop :=
| Worker allocate who act now reason s d :
    decide allocate (actor_eqb who) who tid s act now reason = Ok_out d ->
    accepted tid s (record_action who act allocate) d.(new_status)
| Operator op now reason s d :
    decide_operator_cancel op s now reason = Ok_out d ->
    accepted tid s (Stopped op) d.(new_status)
| Authority auth v id now notes s vd :
    decide_verdict auth vrf_eqb v tid id s now notes = Ok_out vd ->
    accepted tid s (Answered id v) vd.(vd_decision).(new_status)
| No_answer a t sub id :
    accepted tid (AwaitingVerification a t sub id) (Interrupted id)
                 (AwaitingVerification a t sub id)
| Recover_claim a t : accepted tid (Claimed a t) (Recovered a) Todo
| Recover_progress a t : accepted tid (InProgress a t) (Recovered a) Todo.

Definition had_claim a log := In (By_worker a Claim) log.

Definition had_submission a id (log : list audit) :=
  exists later earlier,
    log = later ++ Submitted a id :: earlier /\
    Forall (fun e => e = Interrupted id) later /\ had_claim a earlier.

Definition had_approval a (log : list audit) :=
  exists later id earlier,
    log = later ++ Answered id Verdict_approved :: earlier /\
    had_submission a id earlier.

Definition accounted (s : st_t) (log : list audit) : Prop :=
  match s with
  | Todo | Cancelled _ _ _ => True
  | Claimed a _ | InProgress a _ => had_claim a log
  | AwaitingVerification a _ _ id => had_submission a id log
  | Done a _ _ => had_approval a log
  end.

Lemma earlier_claim a id log :
  had_submission a id log -> had_claim a log.
Proof.
  intros (later & earlier & -> & _ & H). unfold had_claim.
  apply in_or_app. right. right. exact H.
Qed.

Lemma keep_approval a log e :
  had_approval a log -> had_approval a (e :: log).
Proof. intros (l & id & r & -> & H). exists (e :: l), id, r. auto. Qed.

Lemma worker_accounts allocate who tid s act now reason d log :
  decide allocate (actor_eqb who) who tid s act now reason = Ok_out d ->
  accounted s log ->
  accounted d.(new_status) (record_action who act allocate :: log).
Proof.
  intros D H.
  destruct s as [|a c|a t|a t sub id|a c n|b c r], act;
    simpl in D; try discriminate;
    try (destruct (actor_eqb who a) eqn:E; [apply actors in E; subst a|discriminate]);
    inversion D; subst; simpl; auto;
    try (right; exact H);
    try (left; reflexivity);
    try (exists [], log; split; [reflexivity|split; [constructor|eauto using earlier_claim]]).
  all: apply keep_approval; exact H.
Qed.


Theorem accepted_accounted tid s e next log :
  accepted tid s e next -> accounted s log -> accounted next (e :: log).
Proof.
  intros E H. destruct E.
  - eapply worker_accounts; eassumption.
  - destruct s; simpl in H0; try discriminate; inversion H0; simpl; auto.
  - destruct s as [|a c|a t|a t sub actual|a c n|b c r];
      simpl in H0; try discriminate.
    destruct (vrf_eqb id actual) eqn:V; [apply vrfs in V; subst actual|discriminate].
    destruct v as [|[]], auth; try discriminate; inversion H0; subst; simpl.
    + exists [], id, log. auto.
    + right. eapply earlier_claim. exact H.
  - destruct H as (l & r & -> & Wait & Held).
    exists (Interrupted id :: l), r. split; [reflexivity|].
    split; [constructor; auto|exact Held].
  - exact I.
  - exact I.
Qed.

Definition terminal (s : st_t) :=
  match s with
  | Done _ _ _ | Cancelled _ _ _ => True
  | Todo | Claimed _ _ | InProgress _ _ | AwaitingVerification _ _ _ _ => False
  end.

Theorem terminal_is_final tid s e next :
  accepted tid s e next -> terminal s -> next = s.
Proof.
  intros E T. destruct E; simpl in T; try contradiction.
  - destruct s, act; try contradiction; simpl in H; try discriminate;
      inversion H; reflexivity.
  - destruct s; try contradiction; simpl in H; try discriminate;
      inversion H; reflexivity.
  - destruct s; try contradiction; discriminate.
Qed.

Theorem cancellation_standing tid s e who now why :
  accepted tid s e (Cancelled who now why) -> ~ terminal s ->
  e = Stopped who \/
  (e = By_worker who Cancel /\ (s = Todo \/ holder_of s = Some who)).
Proof.
  intros E T. remember (Cancelled who now why) as next eqn:C.
  destruct E; try discriminate C.
  - destruct s as [|a c|a t|a t sub id|a c n|b c r], act;
      try (exfalso; apply T; exact I); simpl in H; try discriminate;
      try (destruct (actor_eqb who0 a) eqn:A; [apply actors in A; subst a|discriminate]);
      inversion H; subst; simpl in C; try discriminate C;
      inversion C; subst; right; split; simpl; auto.
  - destruct s; try (exfalso; apply T; exact I);
      inversion H; subst; simpl in C; inversion C; subst; auto.
  - destruct s; simpl in H; try discriminate.
    destruct (vrf_eqb id verification_id); destruct v as [|[]]; destruct auth; try discriminate;
      inversion H; subst; discriminate.
Qed.


(** The exact list operations used by the locked store. Rows unrelated
    to the selected key need not themselves be unique. [key] is trim. *)
Definition hit (tid : task_id) (row : task_id * st_t) :=
  id_eqb (key (fst row)) (key tid).
Definition lookup tid := locate _ (hit tid).
Definition install tid next := map (replace_if_selected _ (hit tid) (tid, next)).
Definition note (tid : task_id) (e : audit) (logs : task_id -> list audit) other :=
  if id_eqb (key tid) (key other) then e :: logs other else logs other.

Lemma same_key row tid :
  hit tid row = true <-> key (fst row) = key tid.
Proof. apply ids. Qed.

Theorem commit_one tid rows before next :
  lookup tid rows = Unique (tid, before) ->
  lookup tid (install tid next rows) = Unique (tid, next).
Proof.
  intro H. apply (commit_exactly_once _ _ (tid, before)); [exact H|].
  apply same_key. reflexivity.
Qed.

Theorem commit_frame tid other rows next :
  key tid <> key other ->
  lookup other (install tid next rows) = lookup other rows.
Proof.
  intro Diff. unfold lookup, install. rewrite !locate_exact.
  assert (F : filter (hit other) (map (replace_if_selected _ (hit tid) (tid, next)) rows) =
              filter (hit other) rows).
  { induction rows as [|r rs IH]; simpl; [reflexivity|].
    unfold replace_if_selected in *. destruct (hit tid r) eqn:R.
    - apply same_key in R.
      assert (X : hit other r = false).
      { destruct (hit other r) eqn:H; [apply same_key in H; congruence|reflexivity]. }
      assert (Y : hit other (tid, next) = false).
      { destruct (hit other (tid, next)) eqn:H; [apply same_key in H; contradiction|reflexivity]. }
      rewrite X, Y, IH. reflexivity.
    - rewrite IH. reflexivity. }
  rewrite F. reflexivity.
Qed.

Lemma installs_apart tid other next moved rows :
  key tid <> key other ->
  install tid next (install other moved rows) = install other moved (install tid next rows).
Proof.
  intro Diff. unfold install. rewrite !map_map. apply map_ext. intro r.
  assert (Mine : hit other (tid, next) = false).
  { destruct (hit other (tid, next)) eqn:H; [apply same_key in H; contradiction|reflexivity]. }
  assert (Theirs : hit tid (other, moved) = false).
  { destruct (hit tid (other, moved)) eqn:H; [apply same_key in H; simpl in H; congruence|reflexivity]. }
  unfold replace_if_selected.
  destruct (hit other r) eqn:O; destruct (hit tid r) eqn:T;
    rewrite ?Mine, ?Theirs, ?O, ?T; try reflexivity.
  apply same_key in O. apply same_key in T. congruence.
Qed.

Definition moved (rows : list (task_id * st_t)) (moves : list (task_id * st_t)) :=
  fold_left (fun rows move => install (fst move) (snd move) rows) moves rows.

(** A move can be decided on one read of the rows and written on a later one.
    When only other Tasks moved in between, this Task reads the same, and the
    rows end as if the others had moved after it. *)
Theorem moves_of_other_tasks_do_not_matter tid next moves : forall rows,
  Forall (fun move => key tid <> key (fst move)) moves ->
  lookup tid (moved rows moves) = lookup tid rows /\
  install tid next (moved rows moves) = moved (install tid next rows) moves.
Proof.
  induction moves as [|[other st] moves IH]; intros rows Apart; [split; reflexivity|].
  inversion Apart as [|? ? Diff Rest]; subst. simpl in Diff.
  destruct (IH (install other st rows) Rest) as [Read Write].
  unfold moved in *. simpl. rewrite Read, Write. split.
  - apply commit_frame. congruence.
  - now rewrite installs_apart by exact Diff.
Qed.

(** One [Commit] is a decision on the locked primary snapshot. A fresh
    auto-start has two consecutive decisions at the same key. Absence,
    ambiguity and refused decisions cannot add an authorization. *)
Inductive execution : list (task_id * st_t) -> (task_id -> list audit) -> Prop :=
| Begin rows :
    (forall tid s, In (tid, s) rows -> s = Todo) ->
    execution rows (fun _ => [])
| Commit rows logs tid before e next :
    execution rows logs ->
    lookup tid rows = Unique (tid, before) ->
    accepted tid before e next ->
    execution (install tid next rows) (note tid e logs).

Theorem every_task_accounted rows logs :
  execution rows logs ->
  forall tid s, lookup tid rows = Unique (tid, s) -> accounted s (logs tid).
Proof.
  intro Run. induction Run as [rows Init|rows logs t b e n Prior IH Target Accepted];
    intros tid s Read.
  - unfold lookup in Read. apply unique_iff in Read.
    assert (Inside : In (tid, s) (filter (hit tid) rows)) by (rewrite Read; left; reflexivity).
    apply filter_In in Inside. rewrite (Init tid s (proj1 Inside)). exact I.
  - unfold note. destruct (id_eqb (key t) (key tid)) eqn:Same.
    + apply ids in Same.
      assert (H : hit tid = hit t).
      { unfold hit. rewrite Same. reflexivity. }
      unfold lookup in Read. rewrite H in Read.
      pose proof (commit_one t rows b n Target) as C. unfold lookup in C.
      rewrite C in Read. inversion Read; subst.
      eapply accepted_accounted; [eassumption|]. apply IH. exact Target.
    + assert (Diff : key t <> key tid).
      { intro Eq. apply ids in Eq. congruence. }
      rewrite commit_frame in Read by exact Diff. apply IH. exact Read.
Qed.

Theorem pending_requires_prior_hold rows logs tid a t sub id :
  execution rows logs ->
  lookup tid rows = Unique (tid, AwaitingVerification a t sub id) ->
  exists later earlier,
    logs tid = later ++ Submitted a id :: earlier /\
    Forall (fun e => e = Interrupted id) later /\ In (By_worker a Claim) earlier.
Proof. intros E L. exact (every_task_accounted _ _ E _ _ L). Qed.

Theorem done_requires_live_approval rows logs tid producer now notes :
  execution rows logs ->
  lookup tid rows = Unique (tid, Done producer now notes) ->
  exists id post middle earlier,
    logs tid = post ++ Answered id Verdict_approved ::
              (middle ++ Submitted producer id :: earlier) /\
    Forall (fun e => e = Interrupted id) middle /\ In (By_worker producer Claim) earlier.
Proof.
  intros E L.
  destruct (every_task_accounted _ _ E _ _ L) as (post & id & pre & H & mid & old & R & C).
  exists id, post, mid, old. rewrite H, R. auto.
Qed.


(** Refinement of the actual claim APIs. The two observations of an
    auto-start describe one locked write with no intervening reader. *)
Theorem fresh_claim_steps tid who now auto s claimed final allocate :
  resolve_claim (actor_eqb who) auto who now s = Worker_claim claimed final ->
  s = Todo /\ claimed = Claimed who now /\
  accepted tid s (By_worker who Claim) claimed /\
  (if auto then accepted tid claimed (By_worker who Start) final
   else final = claimed) /\
  decide allocate (actor_eqb who) who tid Todo Claim now None =
    Ok_out (Build_decision claimed (Some tid)).
Proof.
  destruct s; cbn [resolve_claim claim_decision_for_status]; try discriminate;
    try (destruct (actor_eqb who assignee), auto; discriminate).
  intro H. inversion H; subst. repeat split.
  - exact (Worker tid allocate who Claim now None Todo
                   (Build_decision (Claimed who now) (Some tid)) eq_refl).
  - destruct auto; [|reflexivity].
    apply (Worker tid allocate who Start now None (Claimed who now)
                  (Build_decision (InProgress who now) (Some tid))).
    simpl. rewrite (proj2 (actors who who) eq_refl). reflexivity.
Qed.

Theorem start_owned_exact tid who now auto s final (allocate : unit -> vrf_id) :
  resolve_claim (actor_eqb who) auto who now s = Start_owned final ->
  auto = true /\ (exists t, s = Claimed who t) /\ final = InProgress who now /\
  accepted tid s (record_action who Start allocate) final.
Proof.
  destruct s; cbn [resolve_claim claim_decision_for_status]; try discriminate;
    destruct (actor_eqb who assignee) eqn:A; try discriminate.
  destruct auto; try discriminate. intro H.
  apply actors in A. subst assignee. inversion H; subst.
  repeat split; [eauto|].
  apply (Worker tid allocate who Start now None (Claimed who claimed_at)
                (Build_decision (InProgress who now) (Some tid))).
  simpl. rewrite (proj2 (actors who who) eq_refl). reflexivity.
Qed.

Theorem self_claim_idempotent who now auto s :
  resolve_claim (actor_eqb who) auto who now s = Self_owned <->
  (exists t, s = InProgress who t) \/ (auto = false /\ exists t, s = Claimed who t).
Proof.
  destruct s; cbn [resolve_claim claim_decision_for_status]; try (split; [discriminate|intros [(? & H)|(_ & ? & H)]; discriminate]).
  - destruct (actor_eqb who assignee) eqn:E, auto;
      try (apply actors in E; subst assignee); split; try discriminate; eauto;
      intros [(? & H)|(B & ? & H)]; try discriminate;
      inversion H; subst; rewrite (proj2 (actors who who) eq_refl) in E; discriminate.
  - destruct (actor_eqb who assignee) eqn:E;
      try (apply actors in E; subst assignee); split; try discriminate; eauto;
      intros [(? & H)|(B & ? & H)]; try discriminate;
      inversion H; subst; rewrite (proj2 (actors who who) eq_refl) in E; discriminate.
Qed.

Theorem pending_has_answer_and_retry tid a t sub id now :
  let p := AwaitingVerification a t sub id in
  accepted tid p (Interrupted id) p /\
  accepted tid p (Answered id Verdict_approved) (Done a now None) /\
  accepted tid p (Answered id (Verdict_rejected true)) (InProgress a t).
Proof.
  simpl. repeat split.
  - constructor.
  - apply (Authority tid true Verdict_approved id now None _
       (Build_verdict_outcome (Build_decision (Done a now None) None) a id)).
    simpl. rewrite (proj2 (vrfs id id) eq_refl). reflexivity.
  - apply (Authority tid true (Verdict_rejected true) id now None _
       (Build_verdict_outcome (Build_decision (InProgress a t) (Some tid)) a id)).
    simpl. rewrite (proj2 (vrfs id id) eq_refl). reflexivity.
Qed.

Theorem rejected_can_resubmit tid a t sub id now replacement :
  accepted tid (AwaitingVerification a t sub id)
    (Answered id (Verdict_rejected true)) (InProgress a t) /\
  accepted tid (InProgress a t) (Submitted a replacement)
    (AwaitingVerification a t now replacement).
Proof.
  split.
  - exact (proj2 (proj2 (pending_has_answer_and_retry tid a t sub id now))).
  - apply (Worker tid (fun _ => replacement) a Submit_for_verification now None _
       (Build_decision (AwaitingVerification a t now replacement) None)).
    simpl. rewrite (proj2 (actors a a) eq_refl). reflexivity.
Qed.

Theorem pending_and_closed_exclude_active tid a t sub id b c notes :
  is_active_for actor_eqb b (AwaitingVerification a t sub id) = false /\
  holder_of (Done a c notes) = None /\ holder_of (Cancelled b t notes) = None /\
  decide_verdict true vrf_eqb Verdict_approved tid id (Done a c notes) t None =
    Err_out Not_awaiting_verdict /\
  decide_verdict true vrf_eqb Verdict_approved tid id (Cancelled b t notes) t None =
    Err_out Not_awaiting_verdict.
Proof. repeat split; reflexivity. Qed.


(** Reachability, including the intentional product differences from the
    former bounded model. A producer can start a second Task. Rejection
    restores its producer immediately, preserving the original start time. *)
Lemma two_rows_step_left t u s r e next history :
  key t <> key u ->
  (exists logs, execution [(t,s); (u,r)] logs /\ logs t = history) ->
  accepted t s e next ->
  exists logs, execution [(t,next); (u,r)] logs /\ logs t = e :: history.
Proof.
  intros Diff (logs & Run & <-) E.
  assert (T : hit t (t,s) = true) by (apply same_key; reflexivity).
  assert (U : hit t (u,r) = false).
  { destruct (hit t (u,r)) eqn:K; [apply same_key in K; simpl in K; congruence|reflexivity]. }
  assert (L : lookup t [(t,s); (u,r)] = Unique (t,s)) by (simpl; rewrite T,U; reflexivity).
  pose proof (Commit _ _ _ _ _ _ Run L E) as C.
  unfold install in C. simpl in C. unfold replace_if_selected in C.
  rewrite T, U in C. eexists. split; [exact C|].
  unfold note. rewrite (proj2 (ids (key t) (key t)) eq_refl). reflexivity.
Qed.

Theorem simultaneous_work_and_review t u a start (submit revision approved : timestamp) (v w : vrf_id) :
  key t <> key u ->
  (exists logs, execution [(t,InProgress a start); (u,Claimed a start)] logs) /\
  (exists logs, execution [(t,Done a approved None); (u,Claimed a start)] logs /\
     logs t = [Answered w Verdict_approved; Submitted a w;
               Answered v (Verdict_rejected true); Interrupted v;
               Submitted a v; By_worker a Start; By_worker a Claim]) /\
  (forall allocate, decide allocate (actor_eqb a) a t Todo Cancel start None =
      Ok_out (Build_decision (Cancelled a start None) None)).
Proof.
  intro Diff.
  assert (Same : actor_eqb a a = true) by (apply actors; reflexivity).
  assert (T : hit u (t,Todo) = false).
  { destruct (hit u (t,Todo)) eqn:K; [apply same_key in K; contradiction|reflexivity]. }
  assert (U : hit u (u,Todo) = true) by (apply same_key; reflexivity).
  assert (B : execution [(t,Todo); (u,Todo)] (fun _ => [])).
  { constructor. intros i s [H|[H|[]]]; inversion H; reflexivity. }
  assert (L : lookup u [(t,Todo); (u,Todo)] = Unique (u,Todo)) by (simpl; rewrite T,U; reflexivity).
  assert (Take : forall k, accepted k Todo (By_worker a Claim) (Claimed a start)).
  { intro k. apply (Worker k (fun _ => v) a Claim start None Todo
                           (Build_decision (Claimed a start) (Some k))). reflexivity. }
  pose proof (Commit _ _ _ _ _ _ B L (Take u)) as C.
  unfold install in C. simpl in C. unfold replace_if_selected in C. rewrite T,U in C.
  assert (Initial : exists logs,
            execution [(t,Todo); (u,Claimed a start)] logs /\ logs t = []).
  { eexists. split; [exact C|]. unfold note.
    destruct (id_eqb (key u) (key t)) eqn:K; [apply ids in K; congruence|reflexivity]. }
  pose proof (two_rows_step_left _ _ _ _ _ _ _ Diff Initial (Take t)) as D.
  assert (StartA : accepted t (Claimed a start) (By_worker a Start) (InProgress a start)).
  { apply (Worker t (fun _ => v) a Start start None _
                  (Build_decision (InProgress a start) (Some t))).
    simpl. rewrite Same. reflexivity. }
  pose proof (two_rows_step_left _ _ _ _ _ _ _ Diff D StartA) as Both.
  split; [destruct Both as (logs & H & _); eauto|]. split; [|reflexivity].
  assert (Send : accepted t (InProgress a start) (Submitted a v)
                            (AwaitingVerification a start submit v)).
  { apply (Worker t (fun _ => v) a Submit_for_verification submit None _
                  (Build_decision (AwaitingVerification a start submit v) None)).
    simpl. rewrite Same. reflexivity. }
  destruct (pending_has_answer_and_retry t a start submit v approved) as [Wait _].
  destruct (rejected_can_resubmit t a start submit v revision w) as [Reject Again].
  destruct (pending_has_answer_and_retry t a start revision w approved) as [_ [Approve _]].
  pose proof (two_rows_step_left _ _ _ _ _ _ _ Diff Both Send) as Pending.
  pose proof (two_rows_step_left _ _ _ _ _ _ _ Diff Pending Wait) as Stalled.
  pose proof (two_rows_step_left _ _ _ _ _ _ _ Diff Stalled Reject) as Resumed.
  pose proof (two_rows_step_left _ _ _ _ _ _ _ Diff Resumed Again) as Revised.
  exact (two_rows_step_left _ _ _ _ _ _ _ Diff Revised Approve).
Qed.

End Ownership.
End Core.

(** ** Reading what a submission names

    Reading a producer's files can take minutes, and one lock covers every
    Task. So no lock is held for it. The first look at the Task, under the
    lock, says what has to be read and gives the lock back with nothing
    written. The look after the reading decides again, from the Task as it is
    by then. It writes what was read, or nothing. *)
Module Reading.

Inductive step (obligation evidence : Type) :=
| Commit (request : option (obligation * evidence))
| Read (needed : obligation)
| Overtaken.
Arguments Commit {obligation evidence} _.
Arguments Read {obligation evidence} _.
Arguments Overtaken {obligation evidence}.

Section Look.
Context {obligation evidence : Type}.
Variable same : obligation -> obligation -> bool.

(** [read] is the evidence read before this look and the obligation it was
    read for. [needed] is the obligation that this look decided, for a move
    that needs evidence. *)
Definition next (read : option (obligation * evidence)) (needed : option obligation)
    : step obligation evidence :=
  match read, needed with
  | None, None => Commit None
  | None, Some o => Read o
  | Some (read_for, found), Some o =>
      if same read_for o then Commit (Some (o, found)) else Overtaken
  | Some _, None => Overtaken
  end.

Theorem a_request_holds_what_was_read_for_it read needed o found :
  next read needed = Commit (Some (o, found)) <->
  needed = Some o /\ exists read_for, read = Some (read_for, found) /\ same read_for o = true.
Proof.
  unfold next. destruct read as [[r f]|], needed as [n|].
  - destruct (same r n) eqn:S; split.
    + intro H. inversion H; subst. eauto.
    + intros [N (r' & R & _)]. inversion N; inversion R; subst. reflexivity.
    + discriminate.
    + intros [N (r' & R & S')]. inversion N; inversion R; subst. congruence.
  - split; [discriminate|intros [F _]; discriminate].
  - split; [discriminate|intros [_ (r' & R & _)]; discriminate].
  - split; [discriminate|intros [F _]; discriminate].
Qed.

Theorem no_submission_commits_without_evidence read needed :
  next read needed = Commit None <-> read = None /\ needed = None.
Proof.
  unfold next. destruct read as [[r f]|], needed as [n|];
    [destruct (same r n)| | |]; intuition discriminate.
Qed.

(** One reading is enough: a look that has something read never asks for more. *)
Theorem only_the_first_look_reads read needed o :
  next read needed = Read o <-> read = None /\ needed = Some o.
Proof.
  unfold next. destruct read as [[r f]|], needed as [n|];
    [destruct (same r n)| | |]; intuition congruence.
Qed.

Theorem overtaken_iff read needed :
  next read needed = Overtaken <->
  exists read_for found, read = Some (read_for, found) /\
    forall o, needed = Some o -> same read_for o = false.
Proof.
  unfold next. destruct read as [[r f]|], needed as [n|].
  - destruct (same r n) eqn:S; split; try discriminate.
    + intros (r' & f' & R & Moved). inversion R; subst.
      specialize (Moved _ eq_refl). congruence.
    + intros _. exists r, f. split; [reflexivity|]. intros o E. inversion E; subst. exact S.
    + reflexivity.
  - split; [|reflexivity]. intros _. exists r, f. split; [reflexivity|discriminate].
  - split; [discriminate|intros (r' & f' & R & _); discriminate].
  - split; [discriminate|intros (r' & f' & R & _); discriminate].
Qed.
End Look.

(** A caller may name the backlog version that it decided on. The first look
    holds it to that. Other Tasks move while the evidence is read, and the
    version moves with them. What the caller decided still stands when its own
    Task did not change ([moves_of_other_tasks_do_not_matter]). [unchanged]
    is that comparison, and there is none at the first look. *)
Definition version_stands (at_version : bool) (unchanged : option bool) : bool :=
  at_version || match unchanged with Some same => same | None => false end.

Theorem version_stands_iff at_version unchanged :
  version_stands at_version unchanged = true <-> at_version = true \/ unchanged = Some true.
Proof. destruct at_version, unchanged as [[]|]; simpl; intuition discriminate. Qed.
End Reading.

(** Authority of a verdict read by a previous recovery pass. The locked
    pending relation is the source for a new publication. A queue dedup key,
    a terminal Task or an earlier receipt alone cannot issue one. *)
Module VerdictDelivery.

Inductive standing := Retired | Conflict | Current.

Section Source.
Variable row : Type.
Variable target same_submission : row -> bool.
Variable equal : row -> row -> bool.
Variable expected : row.
Hypothesis equality : forall x y, equal x y = true <-> x = y.

Definition inspect (pending : list row) :=
  match locate row target pending with
  | Missing => Retired
  | Ambiguous => Conflict
  | Unique found =>
      if same_submission found
      then if equal expected found then Current else Conflict
      else Retired
  end.

Theorem current_iff pending :
  inspect pending = Current <->
  filter target pending = [expected] /\ same_submission expected = true.
Proof.
  unfold inspect. rewrite <- unique_iff.
  destruct (locate row target pending) as [|found|]; try (split; intuition congruence).
  split.
  - destruct (same_submission found) eqn:S; [|discriminate].
    destruct (equal expected found) eqn:E; [|discriminate].
    apply equality in E. subst. auto.
  - intros [H S]. inversion H; subst.
    rewrite S, (proj2 (equality _ _) eq_refl). reflexivity.
Qed.

Theorem inconsistent_source pending first second rest :
  filter target pending = first :: second :: rest ->
  inspect pending = Conflict.
Proof. unfold inspect. rewrite locate_exact. intros H. rewrite H. reflexivity. Qed.

Theorem replaced_submission pending newer :
  filter target pending = [newer] -> same_submission newer = false ->
  inspect pending = Retired.
Proof.
  unfold inspect. rewrite locate_exact. intros H N. rewrite H, N. reflexivity.
Qed.

Theorem payload_conflict pending other :
  filter target pending = [other] -> same_submission other = true ->
  expected <> other -> inspect pending = Conflict.
Proof.
  unfold inspect. rewrite locate_exact. intros H S D. rewrite H, S.
  destruct (equal expected other) eqn:E; [apply equality in E; contradiction|reflexivity].
Qed.
End Source.

Section Completion.
Variables actor stamp : Type.
Variable actor_eq : actor -> actor -> bool.
Variable time_eq : stamp -> stamp -> bool.
Hypothesis actors : forall a b, actor_eq a b = true <-> a = b.
Hypothesis times : forall a b, time_eq a b = true <-> a = b.

Definition matches_done producer committed deleted rejected
    (finished : option (actor * stamp)) :=
  match finished with
  | None => false
  | Some (owner, at_time) =>
      negb deleted && negb rejected &&
      actor_eq producer owner && time_eq committed at_time
  end.

Theorem matches_done_iff producer committed deleted rejected finished :
  matches_done producer committed deleted rejected finished = true <->
  deleted = false /\ rejected = false /\ finished = Some (producer, committed).
Proof.
  destruct finished as [[owner at_time]|]; simpl; [|intuition congruence].
  rewrite !andb_true_iff, !negb_true_iff, actors, times.
  intuition congruence.
Qed.

Variables task_id verification text : Type.
Definition completion (s : status actor stamp verification text) :=
  match s with Done owner t _ => Some (owner,t) | _ => None end.

Theorem only_done producer committed deleted rejected s :
  matches_done producer committed deleted rejected (completion s) = true <->
  deleted = false /\ rejected = false /\ exists notes, s = Done producer committed notes.
Proof.
  rewrite matches_done_iff. split.
  - intros (D & R & H). destruct s; simpl in H; try discriminate.
    inversion H; subst. eauto.
  - intros (D & R & n & ->). auto.
Qed.

Theorem approval_is_eligible identity test tid v st now notes decision :
  decide_verdict actor task_id stamp verification text identity test Verdict_approved
    tid v st now notes = Ok_out decision ->
  matches_done (vd_producer decision) now false false
    (completion (new_status (vd_decision decision))) = true.
Proof.
  destruct st as [| | |a start submitted actual| |]; simpl; try discriminate.
  destruct (test v actual); [|discriminate].
  destruct identity; [|discriminate].
  intro H. inversion H; subst. apply matches_done_iff. auto.
Qed.
End Completion.
End VerdictDelivery.

(** Recheck the source after returning from the queue. An earlier observation
    of missing routing is insufficient if a route is now present or unreadable. *)
Module VerdictConfirmation.
Import VerdictDelivery.

Inductive evidence := Queue_committed | No_keeper | Retry.

Section Confirm.
Variable row : Type.
Variable target same_submission : row -> bool.
Variable equal : row -> row -> bool.
Variable expected : row.
Hypothesis equality : forall x y, equal x y = true <-> x = y.

Definition settle receipt (pending : list row) :=
  match receipt with
  | Queue_committed | No_keeper => Some (filter (fun r => negb (target r)) pending)
  | Retry => None
  end.

Definition confirm (eligible : bool) receipt pending :=
  match inspect row target same_submission equal expected pending with
  | Current => if eligible then settle receipt pending else None
  | Retired | Conflict => None
  end.

Theorem confirmed_iff eligible receipt pending remaining :
  confirm eligible receipt pending = Some remaining <->
  filter target pending = [expected] /\ same_submission expected = true /\
  eligible = true /\ (receipt = Queue_committed \/ receipt = No_keeper) /\
  remaining = filter (fun r => negb (target r)) pending.
Proof.
  rewrite <- and_assoc, <- (current_iff _ _ _ _ _ equality).
  unfold confirm. destruct (inspect row target same_submission equal expected pending);
    destruct eligible, receipt; simpl; intuition congruence.
Qed.

Theorem cannot_reissue eligible receipt pending remaining :
  confirm eligible receipt pending = Some remaining ->
  forall submission item, inspect row target submission equal item remaining = Retired.
Proof.
  rewrite confirmed_iff. intros (_ & _ & _ & _ & ->) submission item.
  unfold inspect. rewrite locate_exact.
  assert (H : filter target (filter (fun r => negb (target r)) pending) = []).
  { induction pending as [|r rest IH]; simpl; [reflexivity|].
    destruct (target r) eqn:E; simpl; rewrite ?E; auto. }
  rewrite H. reflexivity.
Qed.

Theorem preserves_other_tasks eligible receipt pending remaining :
  confirm eligible receipt pending = Some remaining ->
  forall other, (forall r, other r = true -> target r = false) ->
  filter other remaining = filter other pending.
Proof.
  rewrite confirmed_iff. intros (_ & _ & _ & _ & ->) other D.
  induction pending as [|r rest IH]; simpl; [reflexivity|].
  destruct (other r) eqn:E.
  - rewrite (D _ E); simpl. rewrite E, IH. reflexivity.
  - destruct (target r); simpl; rewrite ?E, IH; reflexivity.
Qed.

Theorem retry_preserves_source eligible pending :
  confirm eligible Retry pending = None.
Proof.
  unfold confirm. destruct (inspect row target same_submission equal expected pending);
    destruct eligible; reflexivity.
Qed.

Theorem delayed_confirmation_cannot_retire_replacement eligible receipt pending newer :
  filter target pending = [newer] -> expected <> newer ->
  confirm eligible receipt pending = None.
Proof.
  intros H D. destruct (confirm eligible receipt pending) eqn:C; [|reflexivity].
  apply confirmed_iff in C. destruct C as [E _]. congruence.
Qed.
End Confirm.
End VerdictConfirmation.

(** A rejection returns the task to its producer. While the relation
    is current, a worker can consume either the pending or delivered form.
    Only the pending form can authorize publication. A permanent refusal
    can retire an unusable source, but cannot create a delivered receipt. *)
Module Rejection.
Import VerdictConfirmation.

Definition active {Actor : Type} (equal : Actor -> Actor -> bool)
    (producer : Actor) (deleted approved : bool) (running : option Actor) :=
  match running with
  | Some owner => equal producer owner && negb deleted && negb approved
  | None => false
  end.

Theorem active_iff Actor (equal : Actor -> Actor -> bool)
    (eq_ok : forall a b, equal a b = true <-> a = b)
    producer deleted approved running :
  active equal producer deleted approved running = true <->
  running = Some producer /\ deleted = false /\ approved = false.
Proof.
  destruct running as [owner|]; simpl.
  - rewrite !andb_true_iff, !negb_true_iff, eq_ok. intuition congruence.
  - intuition congruence.
Qed.

Section Settlement.
Variable row : Type.
Variable target same_submission : row -> bool.
Variable equal : row -> row -> bool.
Variable expected : row.
Hypothesis equality : forall x y, equal x y = true <-> x = y.

Definition finish (eligible : bool) (proof : evidence) (pending delivered : list row)
    : option (list row * list row) :=
  if existsb target delivered then None else
    match confirm row target same_submission equal expected eligible proof pending with
    | Some rest =>
      match proof with
      | Queue_committed => Some (rest, expected :: delivered)
      | No_keeper => Some (rest, delivered)
      | Retry => None
      end
    | None => None
    end.

Theorem delivered_iff eligible pending delivered rest receipts :
  finish eligible Queue_committed pending delivered = Some (rest, receipts) <->
  existsb target delivered = false /\
  filter target pending = [expected] /\ same_submission expected = true /\
  eligible = true /\ rest = filter (fun r => negb (target r)) pending /\
  receipts = expected :: delivered.
Proof.
  unfold finish. destruct (existsb target delivered) eqn:D; [intuition discriminate|].
  split.
  - destruct (confirm _ _ _ _ _ _ _ _) eqn:H; [|discriminate].
    intro E. inversion E; subst.
    apply (confirmed_iff _ _ _ _ _ equality) in H. intuition congruence.
  - intros (_ & Only & Id & Eligible & -> & ->).
    rewrite (proj2 (confirmed_iff _ _ _ _ _ equality eligible Queue_committed pending
      (filter (fun r => negb (target r)) pending)) (conj Only (conj Id (conj Eligible (conj (or_introl eq_refl) eq_refl))))). reflexivity.
Qed.

Theorem refused_no_receipt eligible pending delivered rest receipts :
  finish eligible No_keeper pending delivered = Some (rest, receipts) ->
  receipts = delivered /\ filter target pending = [expected] /\
  eligible = true /\ rest = filter (fun r => negb (target r)) pending.
Proof.
  unfold finish. destruct (existsb target delivered); [discriminate|].
  destruct (confirm _ _ _ _ _ _ _ _) eqn:H; [|discriminate].
  intro E. inversion E; subst.
  apply (confirmed_iff _ _ _ _ _ equality) in H. intuition congruence.
Qed.

Theorem replacement_survives eligible proof pending delivered newer :
  filter target pending = [newer] -> expected <> newer ->
  finish eligible proof pending delivered = None.
Proof.
  intros Only Ne. unfold finish. destruct (existsb target delivered); [reflexivity|].
  now rewrite (delayed_confirmation_cannot_retire_replacement
    _ _ _ _ _ equality eligible proof pending newer Only Ne).
Qed.

Theorem unconfirmed eligible pending delivered :
  finish eligible Retry pending delivered = None.
Proof.
  unfold finish. destruct (existsb target delivered); [reflexivity|].
  now rewrite retry_preserves_source.
Qed.

Theorem no_overwrite eligible proof pending delivered :
  existsb target delivered = true -> finish eligible proof pending delivered = None.
Proof. unfold finish. intros ->. reflexivity. Qed.

Theorem single_receipt eligible pending delivered rest receipts :
  finish eligible Queue_committed pending delivered = Some (rest, receipts) ->
  filter target receipts = [expected] /\
  forall check, finish check Queue_committed rest receipts = None.
Proof.
  rewrite delivered_iff. intros (Empty & Only & Id & E & -> & ->).
  assert (Hit : target expected = true).
  { assert (In expected (filter target pending)) by (rewrite Only; simpl; auto).
    now apply filter_In in H as [_ Hit]. }
  split.
  - simpl. rewrite Hit. induction delivered as [|x xs IH]; simpl; auto.
    simpl in Empty. apply orb_false_iff in Empty as [F R]. rewrite F. auto.
  - intro. apply no_overwrite. simpl. now rewrite Hit.
Qed.

End Settlement.

(** The producer's queue keeps a rejection until the producer takes it. The
    queued row is then checked against the relations of its Task. [relation]
    is what both lists together hold for the Task. [owned] is [active] over
    the Task row, or why that row could not be read. *)
Inductive conflict (detail : Type) :=
| Several_relations
| Relation_of_an_alias
| Payload_differs
| Not_its_owner
| Task_unread (why : detail).
Arguments Several_relations {detail}.
Arguments Relation_of_an_alias {detail}.
Arguments Payload_differs {detail}.
Arguments Not_its_owner {detail}.
Arguments Task_unread {detail} _.

Inductive standing (detail : Type) :=
| Current
| Obsolete
| Undecided (why : conflict detail).
Arguments Current {detail}.
Arguments Obsolete {detail}.
Arguments Undecided {detail} _.

Definition recheck {row detail : Type} (exact same_submission same_payload : row -> bool)
    (relation : selection row) (owned : outcome bool detail) : standing detail :=
  match relation with
  | Missing => Obsolete
  | Ambiguous => Undecided Several_relations
  | Unique found =>
      if negb (exact found) then Undecided Relation_of_an_alias
      else if negb (same_submission found) then Obsolete
      else if negb (same_payload found) then Undecided Payload_differs
      else match owned with
           | Ok_out true => Current
           | Ok_out false => Undecided Not_its_owner
           | Err_out why => Undecided (Task_unread why)
           end
  end.

(** The steps that end what the producer has to answer. The write of such a
    step drops the relation of the Task from both lists. *)
Definition retired_by (act : action) : bool :=
  match act with
  | Claim | Start => false
  | Done_action | Cancel | Release | Submit_for_verification => true
  end.

Section Relations.
Variables actor task_id timestamp vrf_id text : Type.
Variable actor_eqb : actor -> actor -> bool.
Variable id_eqb : task_id -> task_id -> bool.
Variable vrf_eqb : vrf_id -> vrf_id -> bool.
Variable key : task_id -> task_id.
Hypothesis ids : forall x y, id_eqb x y = true <-> x = y.

Local Abbreviation state := (status actor timestamp vrf_id text).
Local Abbreviation entry := (audit actor vrf_id).
Local Abbreviation find := (lookup actor task_id timestamp vrf_id text id_eqb key).

(** The Task and the submission that was rejected. *)
Definition relation := (task_id * vrf_id)%type.
Definition names (tid : task_id) (r : relation) := id_eqb (key (fst r)) (key tid).

Definition retires (e : entry) : bool :=
  match e with
  | By_worker _ _ _ act => retired_by act
  | Submitted _ _ _ _ => retired_by Submit_for_verification
  | Stopped _ _ _ => retired_by Cancel
  | Answered _ _ _ _ | Recovered _ _ _ => true
  | Interrupted _ _ _ => false
  end.

Definition rejects (e : entry) : option vrf_id :=
  match e with
  | Answered _ _ id (Verdict_rejected _) => Some id
  | Answered _ _ _ Verdict_approved
  | By_worker _ _ _ _ | Submitted _ _ _ _ | Interrupted _ _ _
  | Stopped _ _ _ | Recovered _ _ _ => None
  end.

Definition drop tid e (rows : list relation) :=
  if retires e then filter (fun r => negb (id_eqb (fst r) tid)) rows else rows.
Definition add tid e (rows : list relation) :=
  match rejects e with Some id => (tid, id) :: rows | None => rows end.

(** The two lists beside the Task rows and the log of [execution]. One write
    commits the step and the lists. The confirmed delivery of a rejection
    moves its relation from the first list to the second. *)
Inductive related :
  list (task_id * state) -> (task_id -> list entry) ->
  list relation -> list relation -> Prop :=
| Unasked rows :
    (forall tid s, In (tid, s) rows -> s = Todo) ->
    related rows (fun _ => []) [] []
| Written rows logs pending delivered tid before e next :
    related rows logs pending delivered ->
    find tid rows = Unique (tid, before) ->
    accepted actor task_id timestamp vrf_id text actor_eqb vrf_eqb tid before e next ->
    related (install actor task_id timestamp vrf_id text id_eqb key tid next rows)
            (note actor task_id vrf_id id_eqb key tid e logs)
            (add tid e (drop tid e pending)) (drop tid e delivered)
| Delivered rows logs pending delivered item same_submission equal eligible rest receipts :
    related rows logs pending delivered ->
    (forall x y, equal x y = true <-> x = y) ->
    finish relation (names (fst item)) same_submission equal item eligible
      Queue_committed pending delivered = Some (rest, receipts) ->
    related rows logs rest receipts.

(** The rejection that no later step ended, newest entry first. *)
Fixpoint unanswered (log : list entry) : option vrf_id :=
  match log with
  | [] => None
  | e :: older =>
      match rejects e with
      | Some id => Some id
      | None => if retires e then None else unanswered older
      end
  end.

Lemma same_task tid r : names tid r = true <-> key (fst r) = key tid.
Proof. apply ids. Qed.

Lemma same_rows tid other rows :
  key tid = key other -> find tid rows = find other rows.
Proof. intro Same. unfold lookup, hit. rewrite Same. reflexivity. Qed.

Lemma relation_names_its_row rows logs pending delivered :
  related rows logs pending delivered ->
  forall r, In r (pending ++ delivered) -> exists s, find (fst r) rows = Unique (fst r, s).
Proof.
  induction 1 as [rows Init|rows logs pending delivered tid before e next Prior IH Target Step
                 |rows logs pending delivered item same equal eligible rest receipts Prior IH Eq Moved];
    intros r Member.
  - contradiction.
  - assert (Old : In r (pending ++ delivered) \/ fst r = tid).
    { unfold add, drop in Member. apply in_app_or in Member.
      destruct (rejects e) as [id|], (retires e);
        repeat match goal with
        | H : _ \/ _ |- _ => destruct H as [H|H]
        | H : In _ (_ :: _) |- _ => destruct H as [H|H]
        | H : In _ (filter _ _) |- _ => apply filter_In in H as [H _]
        end; subst; auto using in_or_app. }
    destruct (id_eqb (key tid) (key (fst r))) eqn:Same.
    + apply ids in Same.
      assert (fst r = tid) as ->.
      { destruct Old as [Old|]; [|assumption]. destruct (IH _ Old) as [s Found].
        rewrite <- (same_rows _ _ rows Same), Target in Found. congruence. }
      exists next. now apply (commit_one _ _ _ _ _ _ _ ids _ _ before).
    + assert (Diff : key tid <> key (fst r)).
      { intro E. apply ids in E. congruence. }
      destruct Old as [Old|<-]; [|contradiction]. destruct (IH _ Old) as [s Found].
      exists s. rewrite (commit_frame _ _ _ _ _ _ _ ids) by exact Diff. exact Found.
  - apply (delivered_iff _ _ _ _ _ Eq) in Moved as (_ & Only & _ & _ & -> & ->).
    apply IH. apply in_app_or in Member as [Member|[<-|Member]].
    + apply filter_In in Member as [Member _]. auto using in_or_app.
    + assert (In item (filter (names (fst item)) pending)) as Found by (rewrite Only; now left).
      apply filter_In in Found as [Found _]. auto using in_or_app.
    + auto using in_or_app.
Qed.

Lemma kept_for_others tid other e rows :
  key tid <> key other -> filter (names other) (drop tid e rows) = filter (names other) rows.
Proof.
  intro Diff. unfold drop. destruct (retires e); [|reflexivity].
  induction rows as [|r rows IH]; simpl; [reflexivity|].
  destruct (id_eqb (fst r) tid) eqn:Own; simpl; [|now rewrite IH].
  apply ids in Own. rewrite IH. destruct (names other r) eqn:Hit; [|reflexivity].
  apply same_task in Hit. congruence.
Qed.

Lemma none_left tid rows :
  (forall r, In r rows -> names tid r = true -> fst r = tid) ->
  filter (names tid) (filter (fun r => negb (id_eqb (fst r) tid)) rows) = [].
Proof.
  intro Own. induction rows as [|r rows IH]; simpl; [reflexivity|].
  assert (Rest := IH (fun r' Member => Own r' (or_intror Member))).
  destruct (id_eqb (fst r) tid) eqn:Same; simpl; [exact Rest|].
  destruct (names tid r) eqn:Hit; [|exact Rest].
  rewrite (Own r (or_introl eq_refl) Hit), (proj2 (ids _ _) eq_refl) in Same. discriminate.
Qed.

Lemma lists_follow_the_log rows logs pending delivered :
  related rows logs pending delivered ->
  forall tid s, find tid rows = Unique (tid, s) ->
  filter (names tid) (pending ++ delivered) =
    match unanswered (logs tid) with Some id => [(tid, id)] | None => [] end.
Proof.
  intro Run.
  induction Run as [rows Init|rows logs pending delivered t before e next Prior IH Target Step
                   |rows logs pending delivered item same equal eligible rest receipts Prior IH Eq Moved];
    intros tid s Read; [reflexivity| |].
  - unfold note. destruct (id_eqb (key t) (key tid)) eqn:Same.
    + apply ids in Same. rewrite <- (same_rows _ _ _ Same) in Read.
      rewrite (commit_one _ _ _ _ _ _ _ ids _ _ before next Target) in Read.
      inversion Read; subst tid s; clear Read Same.
      assert (Own : forall r, In r (pending ++ delivered) -> names t r = true -> fst r = t).
      { intros r Member Hit. apply same_task in Hit.
        destruct (relation_names_its_row _ _ _ _ Prior _ Member) as [s Found].
        rewrite (same_rows _ _ rows Hit), Target in Found. congruence. }
      simpl unanswered. unfold add, drop.
      destruct (retires e) eqn:Ends.
      * assert (Before := none_left t pending (fun r M => Own r (in_or_app _ _ _ (or_introl M)))).
        assert (After := none_left t delivered (fun r M => Own r (in_or_app _ _ _ (or_intror M)))).
        destruct (rejects e) as [id|]; rewrite filter_app; simpl;
          [unfold names at 1; simpl; rewrite (proj2 (ids _ _) eq_refl)|];
          rewrite ?Before, ?After; simpl; rewrite ?Before; reflexivity.
      * assert (rejects e = None) as -> by (destruct e as [| |? []| | |]; simpl in Ends |- *; congruence).
        exact (IH _ _ Target).
    + assert (Diff : key t <> key tid) by (intro E; apply ids in E; congruence).
      rewrite (commit_frame _ _ _ _ _ _ _ ids) in Read by exact Diff.
      rewrite <- (IH _ _ Read), !filter_app, (kept_for_others _ _ _ _ Diff). f_equal.
      unfold add. destruct (rejects e); simpl; [|apply kept_for_others, Diff].
      destruct (names tid (t, v)) eqn:Hit; [apply same_task in Hit; contradiction|].
      apply kept_for_others, Diff.
  - rewrite <- (IH _ _ Read).
    apply (delivered_iff _ _ _ _ _ Eq) in Moved as (Fresh & Only & _ & _ & -> & ->).
    rewrite !filter_app. cbn [filter].
    destruct (names tid item) eqn:Hit.
    + apply same_task in Hit.
      assert (Same : names tid = names (fst item)) by (unfold names; now rewrite Hit).
      rewrite has_target in Fresh.
      rewrite Same, Only. destruct (filter (names (fst item)) delivered); [|discriminate].
      replace (filter _ (filter _ pending)) with (@nil relation); [reflexivity|].
      symmetry. clear. induction pending as [|r rows IH]; simpl; [reflexivity|].
      destruct (names (fst item) r) eqn:Own; simpl; rewrite ?Own; exact IH.
    + f_equal. clear - ids Hit. induction pending as [|r rows IH]; simpl; [reflexivity|].
      destruct (names (fst item) r) eqn:Own; simpl; rewrite IH; [|reflexivity].
      assert (names tid r = false) as ->; [|reflexivity].
      apply same_task in Own. unfold names in Hit |- *. now rewrite Own.
Qed.

(** The lists hold a relation for a Task exactly while its rejection is
    unanswered, and never two. *)
Theorem the_lists_hold_the_unanswered_rejection rows logs pending delivered tid s :
  related rows logs pending delivered -> find tid rows = Unique (tid, s) ->
  locate relation (names tid) (pending ++ delivered) =
    match unanswered (logs tid) with Some id => Unique (tid, id) | None => Missing end.
Proof.
  intros Run Read. rewrite locate_exact, (lists_follow_the_log _ _ _ _ Run _ _ Read).
  destruct (unanswered (logs tid)); reflexivity.
Qed.

(** So an absent relation is no lost rejection. Each rejection in the log is
    followed by a step that ended it. *)
Theorem a_missing_relation_was_answered rows logs pending delivered tid s later id reason earlier :
  related rows logs pending delivered -> find tid rows = Unique (tid, s) ->
  locate relation (names tid) (pending ++ delivered) = Missing ->
  logs tid = later ++ Answered _ _ id (Verdict_rejected reason) :: earlier ->
  exists e, In e later /\ retires e = true.
Proof.
  intros Run Read Absent Log.
  rewrite (the_lists_hold_the_unanswered_rejection _ _ _ _ _ _ Run Read), Log in Absent. clear - Absent.
  induction later as [|e later IH]; simpl in Absent; [discriminate|].
  destruct (rejects e); [discriminate|]. destruct (retires e) eqn:Ends; [exists e; simpl; auto|].
  destruct (IH Absent) as (e' & Member & Ends'). exists e'. simpl. auto.
Qed.

Hypothesis vrfs : forall x y, vrf_eqb x y = true <-> x = y.

(** The queued row for submission [id] is dropped exactly when that rejection
    is no longer the one to answer. Otherwise it reaches the producer who
    holds the Task. The state of the Task alone never keeps the row waiting. *)
Theorem a_queued_rejection_is_dropped_iff_it_was_answered {detail}
    rows logs pending delivered tid s id payload (owned : outcome bool detail) :
  related rows logs pending delivered -> find tid rows = Unique (tid, s) ->
  let answer := recheck (fun r => id_eqb (fst r) tid) (fun r => vrf_eqb (snd r) id) payload
    (locate relation (names tid) (pending ++ delivered)) owned in
  (answer = Obsolete <-> unanswered (logs tid) <> Some id) /\
  (answer = Current <->
    unanswered (logs tid) = Some id /\ payload (tid, id) = true /\ owned = Ok_out true).
Proof.
  intros Run Read answer. unfold answer, recheck.
  rewrite (the_lists_hold_the_unanswered_rejection _ _ _ _ _ _ Run Read).
  destruct (unanswered (logs tid)) as [open|]; [|split; split; intuition congruence].
  simpl. rewrite (proj2 (ids tid tid) eq_refl). simpl.
  destruct (vrf_eqb open id) eqn:Same; simpl.
  - apply vrfs in Same. subst open.
    destruct (payload (tid, id)), owned as [[]|]; simpl; split; split; intuition congruence.
  - assert (open <> id) by (intro E; apply vrfs in E; congruence).
    split; split; intuition congruence.
Qed.

(** Until the producer answers, the Task stays in progress under it. So
    [active] fails for the row of a Task only by a deletion, an approval or
    another producer, never by the steps of the Task. *)
Theorem an_unanswered_rejection_keeps_its_task_in_progress rows logs pending delivered :
  related rows logs pending delivered ->
  forall tid s id, find tid rows = Unique (tid, s) -> unanswered (logs tid) = Some id ->
  exists producer start, s = InProgress producer start.
Proof.
  intro Run.
  induction Run as [rows Init|rows logs pending delivered t before e next Prior IH Target Step
                   |rows logs pending delivered item same equal eligible rest receipts Prior IH Eq Moved];
    intros tid s id Read Open; [discriminate| |exact (IH _ _ _ Read Open)].
  unfold note in Open. destruct (id_eqb (key t) (key tid)) eqn:Same.
  - apply ids in Same. rewrite <- (same_rows _ _ _ Same) in Read.
    rewrite (commit_one _ _ _ _ _ _ _ ids _ _ before next Target) in Read.
    inversion Read; subst tid s; clear Read Same. simpl in Open.
    destruct Step as [allocate who act now reason s d D|op now reason s d D
                     |auth v vid now notes s vd D|a at_time sub vid|a at_time|a at_time];
      simpl in Open; try discriminate.
    + destruct act; simpl in Open; try discriminate;
        destruct (IH _ _ _ Target Open) as (producer & start & ->); simpl in D;
        destruct (actor_eqb who producer); inversion D; simpl; eauto.
    + destruct v as [|valid]; [discriminate|].
      destruct s; simpl in D; try discriminate.
      destruct (vrf_eqb _ _), valid, auth; try discriminate. inversion D; simpl; eauto.
    + destruct (IH _ _ _ Target Open) as (producer & start & Bad). discriminate.
  - assert (Diff : key t <> key tid) by (intro E; apply ids in E; congruence).
    rewrite (commit_frame _ _ _ _ _ _ _ ids) in Read by exact Diff. exact (IH _ _ _ Read Open).
Qed.
End Relations.

(** A producer gives a rejected Task back and takes it again before it reads
    the rejection. The Task is in progress under it once more, no relation is
    left, and the queued row is dropped. *)
Example released_and_taken_again :
  let find tid := lookup nat nat nat nat nat Nat.eqb (fun t => t) tid in
  let steps := By_worker nat nat 1 Start :: By_worker nat nat 1 Claim :: By_worker nat nat 1 Release
    :: Answered nat nat 5 (Verdict_rejected true) :: Submitted nat nat 1 5
    :: By_worker nat nat 1 Start :: By_worker nat nat 1 Claim :: [] in
  exists rows logs,
    related nat nat nat nat nat Nat.eqb Nat.eqb Nat.eqb (fun t => t) rows logs [] [] /\
    find 7 rows = Unique (7, InProgress 1 2) /\ logs 7 = steps /\
    recheck (fun r => fst r =? 7) (fun r => snd r =? 5) (fun _ => true)
      (locate (nat * nat) (names nat nat Nat.eqb (fun t => t) 7) ([] ++ []))
      (Ok_out (E := nat) (active Nat.eqb 1 false false (Some 1))) = Obsolete.
Proof.
  pose (Holds := related nat nat nat nat nat Nat.eqb Nat.eqb Nat.eqb (fun t => t)).
  pose (Accepts := accepted nat nat nat nat nat Nat.eqb Nat.eqb 7).
  assert (Go : forall s logs pending delivered e next,
    Holds [(7, s)] logs pending delivered -> Accepts s e next ->
    Holds [(7, next)] (note nat nat nat Nat.eqb (fun t => t) 7 e logs)
      (add nat nat nat 7 e (drop nat nat nat Nat.eqb 7 e pending))
      (drop nat nat nat Nat.eqb 7 e delivered)).
  { intros s logs pending delivered e next Run Ok.
    exact (Written _ _ _ _ _ _ _ _ _ [(7, s)] logs pending delivered 7 s e next Run eq_refl Ok). }
  assert (Work : forall s act next focus,
    decide nat nat nat nat nat (fun _ => 5) (Nat.eqb 1) 1 7 s act 2 None =
      Ok_out (Build_decision next focus) ->
    Accepts s (record_action nat nat 1 act (fun _ => 5)) next).
  { intros s act next focus D. exact (Worker _ _ _ _ _ _ _ 7 (fun _ => 5) 1 act 2 None s _ D). }
  assert (Reject : Accepts (AwaitingVerification 1 2 2 5)
    (Answered nat nat 5 (Verdict_rejected true)) (InProgress 1 2)).
  { exact (Authority nat nat nat nat nat Nat.eqb Nat.eqb 7 true (Verdict_rejected true) 5 2 None
      (AwaitingVerification 1 2 2 5) _ eq_refl). }
  assert (Begin : Holds [(7, Todo)] (fun _ => []) [] []).
  { apply Unasked. intros tid s [E|[]]. now inversion E. }
  pose proof (Go _ _ _ _ _ _ Begin (Work Todo Claim _ _ eq_refl)) as S1.
  pose proof (Go _ _ _ _ _ _ S1 (Work (Claimed 1 2) Start _ _ eq_refl)) as S2.
  pose proof (Go _ _ _ _ _ _ S2 (Work (InProgress 1 2) Submit_for_verification _ _ eq_refl)) as S3.
  pose proof (Go _ _ _ _ _ _ S3 Reject) as S4.
  pose proof (Go _ _ _ _ _ _ S4 (Work (InProgress 1 2) Release _ _ eq_refl)) as S5.
  pose proof (Go _ _ _ _ _ _ S5 (Work Todo Claim _ _ eq_refl)) as S6.
  pose proof (Go _ _ _ _ _ _ S6 (Work (Claimed 1 2) Start _ _ eq_refl)) as S7.
  eexists _, _. split; [exact S7|]. repeat split.
Qed.
End Rejection.
