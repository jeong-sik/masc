(** [Keeper_agent_run] wraps a single turn-log admission in a run
    manifest. Pairing assumes that the exception remains classified
    the same way across the intervening switch releases. The two writes
    are best effort. We prove instructions and permissions, conditional
    on faithful reads and exception decoding. *)
From Stdlib Require Import List Bool PeanoNat.
From MascTurnFsm Require TurnFsmLaws.
From MascTurnLog Require TurnLogLaws.
Import ListNotations.
Module L := TurnLogLaws.
Module S := L.Settlement.
Module F := TurnFsmLaws.Finish.

Module Histories.
(** [seal] reports the last attempt to close messages still open. The
    adapter runs it only on [Seal_exit], even for an unrecorded turn. *)
Definition closing saves resume (seal : unit -> option S.closing_save) :=
  match L.close_at_exit saves resume with
  | L.Seal_exit => seal tt
  | L.Finish_with result => result
  end.

Theorem resumable_open seal :
  closing L.Left_open true seal = None /\
  closing L.Left_open false seal = seal tt.
Proof. split; reflexivity. Qed.

Section Record.
Context {Id : Type}.
(** Id includes the log file id and the turn reference (trace, turn
    number). The offset is the byte position of that opening in the file. *)
Variable same : Id -> Id -> bool.
Hypothesis exact_id : forall a b, same a b = true <-> a = b.
Definition stamp := (Id * nat)%type.
Definition rows (admission : option stamp) (file : L.file stamp) gap label :=
  let offset :=
    match admission, file with
    | Some (original, pos), L.Written (Some (current,_)) =>
        L.admitted_offset same current original pos
    | _, _ => None
    end in
  (** The recovery labels are irrelevant to the Finish instruction. *)
  @L.schedule stamp unit unit (option S.Label.outcome) snd None None file gap
    (L.Finish offset (Some label)).

Theorem names_own_turn admission file gap label x why :
  In (L.Close x (Some why)) (rows admission file gap label) <->
  admission = Some x /\ file = L.Written (Some x) /\ label = why.
Proof.
  destruct admission as [[id pos]|], file as [|[[live k]|]];
    simpl; try (intuition congruence).
  unfold L.admitted_offset. destruct (same live id) eqn:E.
  - apply exact_id in E. subst live. destruct (Nat.eqb_spec k pos).
    + subst. destruct gap; simpl; intuition congruence.
    + simpl. intuition congruence.
  - assert (live <> id) by (intro Eq; apply exact_id in Eq; congruence).
    simpl; intuition congruence.
Qed.

Section Run.
Context {Cause Candidate Receipt : Type}.
Definition interrupted (cause : option Cause) (state : @F.state Candidate Receipt) :=
  match cause with
  | Some _ => F.advance state F.Close
  | None => (state,None)
  end.

Definition cut (cause : option Cause) admission file gap saves resume seal :=
  rows admission file gap (S.ending (S.of_exception cause) (closing saves resume seal)).

(** An open manifest grants the interrupt handler permission exactly
    when the same classification would close the right log as cancelled.
    Missing or replaced admissions cannot name a different turn. *)
Theorem paired_iff cause admission file gap saves resume seal x evidence :
  In (L.Close x (Some S.Label.Cancelled))
     (cut cause admission file gap saves resume seal) <->
  admission = Some x /\ file = L.Written (Some x) /\
  snd (interrupted cause (Some evidence)) = Some evidence.
Proof.
  unfold cut. rewrite names_own_turn, S.interrupted_iff.
  destruct cause as [c|].
  - assert (exists x, Some c = Some x) by (exists c; reflexivity).
    destruct evidence; simpl; tauto.
  - split; [intros [_ [_ [c H]]]; discriminate|intros [_ [_ H]]; discriminate].
Qed.

(** The switch can report a new failure after the log is already
    closed. Only the outer classification controls the manifest. *)
Theorem release_changed (cause : Cause) x gap saves resume seal evidence :
  In (L.Close x (Some S.Label.Cancelled))
    (cut (Some cause) (Some x) (L.Written (Some x)) gap saves resume seal) /\
  interrupted None (Some evidence) = (Some evidence,None).
Proof.
  split; [|reflexivity]. rewrite (paired_iff _ _ _ _ _ _ _ _ evidence).
  destruct evidence; simpl; auto.
Qed.

Theorem first_interrupt (cause : Cause) x gap saves resume seal
    (prior : list (F.notice Candidate Receipt)) :
  ~ In F.Close prior ->
  exists e,
    F.follow (Some F.Preparing) prior = (Some e, []) /\
    interrupted (Some cause) (Some e) = (None,Some e) /\
    In (L.Close x (Some S.Label.Cancelled))
      (cut (Some cause) (Some x) (L.Written (Some x)) gap saves resume seal).
Proof.
  intro Open. destruct (F.no_close prior F.Preparing Open) as [e State].
  exists e. split; [assumption|]. split; [destruct e; reflexivity|].
  rewrite (paired_iff _ _ _ _ _ _ _ _ e). destruct e; simpl; auto.
Qed.

(** The log can close after the run has already emitted its one finish.
    A late exception neither issues another permission nor erases the
    recorded runtime and receipt. *)
Theorem receipt_before_cut (cause : Cause) x gap saves resume seal
    (receipt : Receipt) (history : list (F.notice Candidate Receipt)) :
  In F.Close history ->
  let '(final, recorded) := F.follow (Some (F.Recorded receipt)) history in
  recorded = [F.Recorded receipt] /\
  interrupted (Some cause) final = (None,None) /\
  In (L.Close x (Some S.Label.Cancelled))
    (cut (Some cause) (Some x) (L.Written (Some x)) gap saves resume seal).
Proof.
  intro Closed. rewrite F.confirmed by assumption.
  rewrite (paired_iff _ _ _ _ _ _ _ _ (F.Recorded receipt)). simpl; auto.
Qed.

Theorem replaced_file (cause : Cause) old fresh offset gap saves resume seal evidence :
  old <> fresh ->
  interrupted (Some cause) (Some evidence) = (None,Some evidence) /\
  cut (Some cause) (Some (old,offset)) (L.Written (Some (fresh,offset)))
      gap saves resume seal = [].
Proof.
  intro Different. split; [destruct evidence; reflexivity|].
  assert (NotSame : same fresh old = false).
  { destruct (same fresh old) eqn:E; [apply exact_id in E; congruence|auto]. }
  unfold cut, rows, L.admitted_offset. rewrite NotSame. reflexivity.
Qed.
End Run.
End Record.
End Histories.
