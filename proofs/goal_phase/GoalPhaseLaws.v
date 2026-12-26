(** Goal_phase lifecycle laws, pure transition machine, and mechanized proofs.

    Rocq checks every definition and theorem in this file and extracts the
    executable decision core to [lib/goal_phase_laws/goal_phase_laws.{ml,mli}].

    Outside the Rocq proof boundary (in [lib/goal/goal_phase.ml]):
    - String / Yojson wire codecs ([to_string], [of_string], [to_yojson],
      [of_yojson], [of_fields], [action_to_string], [action_of_string]).
    - Error message formatting when [decide_transition] returns [None].
    - [ExtrOcamlBasic] mapping Rocq [bool], [list], and [option] to OCaml's
      built-in types. *)

From Stdlib Require Import List Bool.
Import ListNotations.

(** Only these live states can be suspended. *)
Inductive resumable :=
| Resume_executing
| Resume_verifying
| Resume_awaiting_confirmation.

(** Goal lifecycle phases. Suspensions always retain their restore target. *)
Inductive phase :=
| Executing
| Verifying
| Awaiting_confirmation
| Completed
| Dropped
| Paused (r : resumable)
| Blocked (r : resumable).

Module Kind.
  Inductive t :=
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused
  | Blocked.

  Definition all : list t :=
    [ Executing; Verifying; Awaiting_confirmation; Completed; Dropped
    ; Paused; Blocked ].
End Kind.

(** Operator / system actions that may drive a transition. *)
Inductive action :=
| Request_complete
| Drop
| Reopen
| Pause
| Resume
| Block
| Unblock
| Record_proof_proven
| Confirm_completion
| Record_proof_refuted.

Module Public_action.
  (** Lifecycle requests exposed by [masc_goal_transition]. Verifier verdicts
      and human completion confirmation are deliberately absent. *)
  Inductive t :=
  | Request_complete
  | Drop
  | Reopen
  | Pause
  | Resume
  | Block
  | Unblock.

  Definition to_action (a : t) : action :=
    match a with
    | Request_complete => GoalPhaseLaws.Request_complete
    | Drop => GoalPhaseLaws.Drop
    | Reopen => GoalPhaseLaws.Reopen
    | Pause => GoalPhaseLaws.Pause
    | Resume => GoalPhaseLaws.Resume
    | Block => GoalPhaseLaws.Block
    | Unblock => GoalPhaseLaws.Unblock
    end.

  Definition all : list t :=
    [ Request_complete; Drop; Reopen; Pause; Resume; Block; Unblock ].
End Public_action.

Inductive outcome :=
| Move_to (p : phase)
| Already (p : phase).

(** * Pure projections and enumerations *)

Definition kind_of_phase (p : phase) : Kind.t :=
  match p with
  | Executing => Kind.Executing
  | Verifying => Kind.Verifying
  | Awaiting_confirmation => Kind.Awaiting_confirmation
  | Completed => Kind.Completed
  | Dropped => Kind.Dropped
  | Paused _ => Kind.Paused
  | Blocked _ => Kind.Blocked
  end.

Definition restore (r : resumable) : phase :=
  match r with
  | Resume_executing => Executing
  | Resume_verifying => Verifying
  | Resume_awaiting_confirmation => Awaiting_confirmation
  end.

Definition resume_phase (p : phase) : option phase :=
  match p with
  | Executing => None
  | Verifying => None
  | Awaiting_confirmation => None
  | Completed => None
  | Dropped => None
  | Paused target => Some (restore target)
  | Blocked target => Some (restore target)
  end.

Definition all_phases : list phase :=
  [ Executing; Verifying; Awaiting_confirmation; Completed; Dropped
  ; Paused Resume_executing; Paused Resume_verifying; Paused Resume_awaiting_confirmation
  ; Blocked Resume_executing; Blocked Resume_verifying; Blocked Resume_awaiting_confirmation ].

Definition all_actions : list action :=
  [ Request_complete; Drop; Reopen; Pause; Resume; Block; Unblock
  ; Record_proof_proven; Confirm_completion; Record_proof_refuted ].

Definition admits_self_directed_progress (p : phase) : bool :=
  match p with
  | Executing => true
  | Verifying => true
  | Awaiting_confirmation => false
  | Completed => false
  | Dropped => false
  | Paused _ => false
  | Blocked _ => false
  end.

(** The Goal lock protects a distinct question from self-directed
    progress. Pausing a Goal does not close membership to a Task. *)
Definition accepts_task (p : phase) :=
  match p with
  | Completed | Dropped => false
  | Executing | Verifying | Awaiting_confirmation | Paused _ | Blocked _ => true
  end.

Theorem accepts_task_iff p :
  accepts_task p = true <-> p <> Completed /\ p <> Dropped.
Proof. destruct p; simpl; intuition discriminate. Qed.

Definition criterion_changed (p : phase) : phase :=
  match p with
  | Executing => Executing
  | Verifying => Executing
  | Awaiting_confirmation => Executing
  | Completed => Executing
  | Dropped => Dropped
  | Paused _ => Paused Resume_executing
  | Blocked _ => Blocked Resume_executing
  end.

(** * Pure transition decider *)

(** Every constructor pair is listed explicitly (no wildcard catch-alls) so the
    extracted OCaml code compiles cleanly under [-w +4 -warn-error +a]. *)
Definition decide_transition (p : phase) (a : action) : option outcome :=
  match p with
  | Executing =>
      match a with
      | Request_complete => Some (Move_to Verifying)
      | Drop => Some (Move_to Dropped)
      | Reopen => Some (Already Executing)
      | Pause => Some (Move_to (Paused Resume_executing))
      | Resume => Some (Already Executing)
      | Block => Some (Move_to (Blocked Resume_executing))
      | Unblock => Some (Already Executing)
      | Record_proof_proven => None
      | Confirm_completion => None
      | Record_proof_refuted => None
      end
  | Verifying =>
      match a with
      | Request_complete => Some (Already Verifying)
      | Drop => Some (Move_to Dropped)
      | Reopen => Some (Move_to Executing)
      | Pause => Some (Move_to (Paused Resume_verifying))
      | Resume => Some (Already Verifying)
      | Block => Some (Move_to (Blocked Resume_verifying))
      | Unblock => Some (Already Verifying)
      | Record_proof_proven => Some (Move_to Awaiting_confirmation)
      | Confirm_completion => None
      | Record_proof_refuted => Some (Move_to Executing)
      end
  | Awaiting_confirmation =>
      match a with
      | Request_complete => Some (Already Awaiting_confirmation)
      | Drop => Some (Move_to Dropped)
      | Reopen => Some (Move_to Executing)
      | Pause => Some (Move_to (Paused Resume_awaiting_confirmation))
      | Resume => Some (Already Awaiting_confirmation)
      | Block => Some (Move_to (Blocked Resume_awaiting_confirmation))
      | Unblock => Some (Already Awaiting_confirmation)
      | Record_proof_proven => None
      | Confirm_completion => Some (Move_to Completed)
      | Record_proof_refuted => None
      end
  | Completed =>
      match a with
      | Request_complete => Some (Already Completed)
      | Drop => Some (Move_to Dropped)
      | Reopen => Some (Move_to Executing)
      | Pause => None
      | Resume => None
      | Block => None
      | Unblock => None
      | Record_proof_proven => None
      | Confirm_completion => Some (Already Completed)
      | Record_proof_refuted => None
      end
  | Dropped =>
      match a with
      | Request_complete => None
      | Drop => Some (Already Dropped)
      | Reopen => Some (Move_to Executing)
      | Pause => None
      | Resume => None
      | Block => None
      | Unblock => None
      | Record_proof_proven => None
      | Confirm_completion => None
      | Record_proof_refuted => None
      end
  | Paused target =>
      match a with
      | Request_complete => None
      | Drop => Some (Move_to Dropped)
      | Reopen => Some (Move_to Executing)
      | Pause => Some (Already (Paused target))
      | Resume => Some (Move_to (restore target))
      | Block => Some (Move_to (Blocked target))
      | Unblock => None
      | Record_proof_proven => None
      | Confirm_completion => None
      | Record_proof_refuted => None
      end
  | Blocked target =>
      match a with
      | Request_complete => None
      | Drop => Some (Move_to Dropped)
      | Reopen => Some (Move_to Executing)
      | Pause => Some (Move_to (Paused target))
      | Resume => None
      | Block => Some (Already (Blocked target))
      | Unblock => Some (Move_to (restore target))
      | Record_proof_proven => None
      | Confirm_completion => None
      | Record_proof_refuted => None
      end
  end.

Definition moves_goal (p : phase) (a : action) : bool :=
  match decide_transition p a with
  | Some (Move_to _) => true
  | Some (Already _) => false
  | None => false
  end.

Definition is_verifying (p : phase) : bool :=
  match p with
  | Verifying => true
  | Executing => false
  | Awaiting_confirmation => false
  | Completed => false
  | Dropped => false
  | Paused _ => false
  | Blocked _ => false
  end.

Definition is_public_request_complete (pa : Public_action.t) : bool :=
  match pa with
  | Public_action.Request_complete => true
  | Public_action.Drop => false
  | Public_action.Reopen => false
  | Public_action.Pause => false
  | Public_action.Resume => false
  | Public_action.Block => false
  | Public_action.Unblock => false
  end.

Definition offers_public_action (p : phase) (pa : Public_action.t) : bool :=
  if is_verifying p then
    if is_public_request_complete pa then true
    else moves_goal p (Public_action.to_action pa)
  else
    moves_goal p (Public_action.to_action pa).

(** * Mechanized invariants *)

(** 1. Every [Already] outcome names the exact current phase, so callers can
       elide redundant history writes without dropping a state change. *)
Theorem already_is_current_phase p a p' :
  decide_transition p a = Some (Already p') -> p' = p.
Proof.
  destruct p as [| | | | | [] | []], a; simpl; intro H;
    try discriminate; inversion H; reflexivity.
Qed.

(** 2. Every [Move_to] outcome strictly changes the phase (irreflexivity). *)
Theorem move_to_changes_phase p a p' :
  decide_transition p a = Some (Move_to p') -> p' <> p.
Proof.
  destruct p as [| | | | | [] | []], a; simpl; intro H;
    try discriminate; inversion H; discriminate.
Qed.

(** 3. [moves_goal] is exact with respect to [Move_to]. *)
Theorem moves_goal_iff_move_to p a :
  moves_goal p a = true <-> exists p', decide_transition p a = Some (Move_to p').
Proof.
  unfold moves_goal.
  destruct (decide_transition p a) as [[p'|p']|].
  - split; [intros _; exists p'; reflexivity | intros _; reflexivity].
  - split; [discriminate | intros [p'' H]; discriminate].
  - split; [discriminate | intros [p'' H]; discriminate].
Qed.

(** 4. Constitution parity B3: [Completed] is entered ONLY from
       [Awaiting_confirmation] via [Confirm_completion]. *)
Theorem completed_entry_unique p a :
  decide_transition p a = Some (Move_to Completed) <->
  (p = Awaiting_confirmation /\ a = Confirm_completion).
Proof.
  split.
  - destruct p as [| | | | | [] | []], a; simpl; intros H;
      try discriminate; split; reflexivity.
  - intros [-> ->]. reflexivity.
Qed.

(** 5. From any unsuspended phase, [Awaiting_confirmation] is entered ONLY from
       [Verifying] via [Record_proof_proven]. *)
Theorem awaiting_entry_from_unsuspended p a :
  resume_phase p = None ->
  (decide_transition p a = Some (Move_to Awaiting_confirmation) <->
   (p = Verifying /\ a = Record_proof_proven)).
Proof.
  intros Hres. split.
  - destruct p as [| | | | | [] | []], a; simpl in *; intros H;
      try discriminate; split; reflexivity.
  - intros [-> ->]. reflexivity.
Qed.

(** 6. No public MCP action can ever move a goal into [Completed]. *)
Theorem no_public_action_enters_completed p pa :
  decide_transition p (Public_action.to_action pa) <> Some (Move_to Completed).
Proof.
  destruct p as [| | | | | [] | []], pa; simpl; discriminate.
Qed.

(** 7. No public MCP action can forge proof by moving an unproven phase into
       [Awaiting_confirmation]; only resuming an already-proven suspension
       restores [Awaiting_confirmation]. *)
Theorem no_public_action_forges_proof p pa :
  p <> Paused Resume_awaiting_confirmation ->
  p <> Blocked Resume_awaiting_confirmation ->
  decide_transition p (Public_action.to_action pa) <> Some (Move_to Awaiting_confirmation).
Proof.
  destruct p as [| | | | | [] | []], pa; simpl; intros Hp1 Hp2;
    try discriminate; contradiction.
Qed.

(** 8. Multi-step temporal safety: starting from [Executing], ANY finite
       action sequence reaching [Completed] must contain [Record_proof_proven]
       strictly before [Confirm_completion]. *)

Inductive step : phase -> action -> phase -> Prop :=
| Step_move p a p' : decide_transition p a = Some (Move_to p') -> step p a p'
| Step_already p a p' : decide_transition p a = Some (Already p') -> step p a p'.

Inductive trace : phase -> list action -> phase -> Prop :=
| Trace_nil p : trace p [] p
| Trace_cons p a p' acts q :
    step p a p' -> trace p' acts q -> trace p (a :: acts) q.

Definition unproven (p : phase) : Prop :=
  match p with
  | Executing | Verifying | Dropped
  | Paused Resume_executing | Paused Resume_verifying
  | Blocked Resume_executing | Blocked Resume_verifying => True
  | Awaiting_confirmation | Completed
  | Paused Resume_awaiting_confirmation
  | Blocked Resume_awaiting_confirmation => False
  end.

Lemma step_leaves_unproven_only_via_proven p a p' :
  unproven p -> step p a p' -> unproven p' \/ a = Record_proof_proven.
Proof.
  intros Hu Hs.
  inversion Hs as [? ? ? Hd | ? ? ? Hd]; subst;
    destruct p as [| | | | | [] | []], a; simpl in *;
    try contradiction; try discriminate;
    inversion Hd; subst; simpl; auto.
Qed.

Lemma step_enters_completed_only_via_confirm p a p' :
  p <> Completed -> step p a p' -> p' <> Completed \/ a = Confirm_completion.
Proof.
  intros Hnc Hs.
  inversion Hs as [? ? ? Hd | ? ? ? Hd]; subst;
    destruct p as [| | | | | [] | []], a; simpl in *;
    try contradiction; try discriminate;
    inversion Hd; subst;
    try (left; discriminate);
    right; reflexivity.
Qed.

Lemma trace_needs_confirm p acts :
  p <> Completed -> trace p acts Completed ->
  exists mid post, acts = mid ++ Confirm_completion :: post.
Proof.
  intros Hnc Ht.
  remember Completed as q eqn:Hq.
  induction Ht as [p | p a p' acts q Hs Ht IH]; subst.
  - contradiction.
  - destruct (step_enters_completed_only_via_confirm p a p' Hnc Hs) as [Hp' | Ha].
    + destruct (IH eq_refl Hp') as (mid & post & Hacts).
      exists (a :: mid), post. rewrite Hacts. reflexivity.
    + subst a. exists [], acts. reflexivity.
Qed.

Lemma trace_from_unproven_to_completed p acts :
  unproven p -> trace p acts Completed ->
  exists pre mid post,
    acts = pre ++ Record_proof_proven :: mid ++ Confirm_completion :: post.
Proof.
  intros Hu Ht.
  remember Completed as q eqn:Hq.
  induction Ht as [p | p a p' acts q Hs Ht IH]; subst.
  - simpl in Hu. contradiction.
  - destruct (step_leaves_unproven_only_via_proven p a p' Hu Hs) as [Hu' | Ha].
    + destruct (IH Hu' eq_refl) as (pre & mid & post & Hacts).
      exists (a :: pre), mid, post. rewrite Hacts. reflexivity.
    + subst a.
      assert (Hp' : p' <> Completed).
      { inversion Hs as [? ? ? Hd | ? ? ? Hd]; subst;
          destruct p as [| | | | | [] | []]; simpl in *;
          try contradiction; try discriminate;
          inversion Hd; discriminate. }
      destruct (trace_needs_confirm p' acts Hp' Ht) as (mid & post & Hacts).
      exists [], mid, post. rewrite Hacts. reflexivity.
Qed.

Theorem two_step_completion_gate_trace acts :
  trace Executing acts Completed ->
  exists pre mid post,
    acts = pre ++ Record_proof_proven :: mid ++ Confirm_completion :: post.
Proof.
  intros Ht.
  apply trace_from_unproven_to_completed with (p := Executing);
    [exact I | exact Ht].
Qed.

(** 9. Constitution parity B8: suspension preserves live restore targets across
       pause/resume, block/unblock, and pause<->block switches; mismatched
       unblocks/resumes and terminal suspensions are refused. *)
Theorem suspend_resume_roundtrip :
  (forall r,
     decide_transition (restore r) Pause = Some (Move_to (Paused r)) /\
     decide_transition (Paused r) Resume = Some (Move_to (restore r)) /\
     decide_transition (restore r) Block = Some (Move_to (Blocked r)) /\
     decide_transition (Blocked r) Unblock = Some (Move_to (restore r)) /\
     decide_transition (Paused r) Block = Some (Move_to (Blocked r)) /\
     decide_transition (Blocked r) Pause = Some (Move_to (Paused r)) /\
     decide_transition (Paused r) Unblock = None /\
     decide_transition (Blocked r) Resume = None) /\
  (forall a,
     In a [Pause; Resume; Block; Unblock] ->
     decide_transition Completed a = None /\
     decide_transition Dropped a = None).
Proof.
  split.
  - intros []; repeat split; reflexivity.
  - intros a Ha.
    destruct Ha as [<- | [<- | [<- | [<- | []]]]]; split; reflexivity.
Qed.

(** 10. Terminal diagonal asymmetry: [Dropped] refuses [Request_complete] while
        [Completed] accepts it as [Already Completed] and [Dropped] accepts
        [Drop] as [Already Dropped]. *)
Theorem dropped_refuses_request_complete :
  decide_transition Dropped Request_complete = None /\
  decide_transition Completed Request_complete = Some (Already Completed) /\
  decide_transition Dropped Drop = Some (Already Dropped).
Proof.
  repeat split; reflexivity.
Qed.

(** 11. [criterion_changed] resets every proof/completion state (including
        suspended [Resume_verifying] / [Resume_awaiting_confirmation] targets)
        back into an [unproven] phase while preserving suspension status and
        terminal abandonment. *)
Theorem criterion_changed_invariants p :
  unproven (criterion_changed p) /\
  criterion_changed p <> Verifying /\
  criterion_changed p <> Awaiting_confirmation /\
  criterion_changed p <> Completed /\
  (criterion_changed p = Dropped <-> p = Dropped) /\
  (criterion_changed p = Paused Resume_executing <-> (exists r, p = Paused r)) /\
  (criterion_changed p = Blocked Resume_executing <-> (exists r, p = Blocked r)).
Proof.
  destruct p as [| | | | | [] | []]; simpl;
    repeat split;
    try exact I;
    try discriminate;
    try (intros [r Hr]; discriminate);
    try (intros _; exists Resume_executing; reflexivity);
    try (intros _; exists Resume_verifying; reflexivity);
    try (intros _; exists Resume_awaiting_confirmation; reflexivity);
    reflexivity.
Qed.

(** 12. All SSOT enumerations are exhaustive and duplicate-free. *)
Theorem all_enumerations_complete_and_nodup :
  ((forall p : phase, In p all_phases) /\ NoDup all_phases) /\
  ((forall k : Kind.t, In k Kind.all) /\ NoDup Kind.all) /\
  ((forall a : action, In a all_actions) /\ NoDup all_actions) /\
  ((forall pa : Public_action.t, In pa Public_action.all) /\ NoDup Public_action.all).
Proof.
  repeat split.
  - intros [| | | | | [] | []]; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
  - intros []; simpl; tauto.
  - repeat (constructor; [simpl; intuition discriminate |]); constructor.
Qed.
