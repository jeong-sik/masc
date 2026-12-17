(** Durable owned-job decisions. Backend handles and exit codes remain
    polymorphic; the OCaml Store supplies String.equal and Int.equal. Result
    readiness means a result may be read, not that the job succeeded. *)

From Stdlib Require Import List Bool.
Import ListNotations.

Inductive phase (H E : Type) : Type :=
| Prepared
| Create_requested
| Created (handle : H)
| Start_requested (handle : H)
| Running (handle : H)
| Exited (handle : H) (exit_code : E)
| Cancelled_before_start (handle : option H)
| Cancelled_unconfirmed_launch.

Arguments Prepared {H E}.
Arguments Create_requested {H E}.
Arguments Created {H E} _.
Arguments Start_requested {H E} _.
Arguments Running {H E} _.
Arguments Exited {H E} _ _.
Arguments Cancelled_before_start {H E} _.
Arguments Cancelled_unconfirmed_launch {H E}.

Inductive outputs : Type :=
| No_outputs
| Complete_outputs
| Unavailable_outputs.

Inductive start_decision : Type :=
| Launch_prepared
| Reconcile_existing.

Definition phase_equal {H E : Type}
    (eq_handle : H -> H -> bool) (eq_exit : E -> E -> bool)
    (before after : phase H E) : bool :=
  match before, after with
  | Prepared, Prepared => true
  | Prepared, Create_requested | Prepared, Created _ | Prepared, Start_requested _
  | Prepared, Running _ | Prepared, Exited _ _ | Prepared, Cancelled_before_start _
  | Prepared, Cancelled_unconfirmed_launch => false
  | Create_requested, Prepared => false
  | Create_requested, Create_requested => true
  | Create_requested, Created _ | Create_requested, Start_requested _
  | Create_requested, Running _ | Create_requested, Exited _ _
  | Create_requested, Cancelled_before_start _ | Create_requested, Cancelled_unconfirmed_launch => false
  | Created _, Prepared | Created _, Create_requested => false
  | Created lhs, Created rhs => eq_handle lhs rhs
  | Created _, Start_requested _ | Created _, Running _ | Created _, Exited _ _
  | Created _, Cancelled_before_start _ | Created _, Cancelled_unconfirmed_launch => false
  | Start_requested _, Prepared | Start_requested _, Create_requested
  | Start_requested _, Created _ => false
  | Start_requested lhs, Start_requested rhs => eq_handle lhs rhs
  | Start_requested _, Running _ | Start_requested _, Exited _ _
  | Start_requested _, Cancelled_before_start _ | Start_requested _, Cancelled_unconfirmed_launch => false
  | Running _, Prepared | Running _, Create_requested | Running _, Created _
  | Running _, Start_requested _ => false
  | Running lhs, Running rhs => eq_handle lhs rhs
  | Running _, Exited _ _ | Running _, Cancelled_before_start _
  | Running _, Cancelled_unconfirmed_launch => false
  | Exited _ _, Prepared | Exited _ _, Create_requested | Exited _ _, Created _
  | Exited _ _, Start_requested _ | Exited _ _, Running _ => false
  | Exited lhs_handle lhs_exit, Exited rhs_handle rhs_exit =>
      eq_handle lhs_handle rhs_handle && eq_exit lhs_exit rhs_exit
  | Exited _ _, Cancelled_before_start _ | Exited _ _, Cancelled_unconfirmed_launch => false
  | Cancelled_before_start _, Prepared | Cancelled_before_start _, Create_requested
  | Cancelled_before_start _, Created _ | Cancelled_before_start _, Start_requested _
  | Cancelled_before_start _, Running _ | Cancelled_before_start _, Exited _ _ => false
  | Cancelled_before_start None, Cancelled_before_start None => true
  | Cancelled_before_start None, Cancelled_before_start (Some _) => false
  | Cancelled_before_start (Some _), Cancelled_before_start None => false
  | Cancelled_before_start (Some lhs), Cancelled_before_start (Some rhs) => eq_handle lhs rhs
  | Cancelled_before_start _, Cancelled_unconfirmed_launch => false
  | Cancelled_unconfirmed_launch, Prepared | Cancelled_unconfirmed_launch, Create_requested
  | Cancelled_unconfirmed_launch, Created _ | Cancelled_unconfirmed_launch, Start_requested _
  | Cancelled_unconfirmed_launch, Running _ | Cancelled_unconfirmed_launch, Exited _ _
  | Cancelled_unconfirmed_launch, Cancelled_before_start _ => false
  | Cancelled_unconfirmed_launch, Cancelled_unconfirmed_launch => true
  end.

Definition phase_transition {H E : Type}
    (eq_handle : H -> H -> bool) (eq_exit : E -> E -> bool)
    (before after : phase H E) : bool :=
  if phase_equal eq_handle eq_exit before after
  then true
  else
    match before, after with
    | Prepared, Create_requested => true
    | Prepared, Cancelled_before_start None => true
    | Prepared, Prepared | Prepared, Created _ | Prepared, Start_requested _
    | Prepared, Running _ | Prepared, Exited _ _ | Prepared, Cancelled_before_start (Some _)
    | Prepared, Cancelled_unconfirmed_launch => false
    | Create_requested, Created _ => true
    | Create_requested, Prepared | Create_requested, Create_requested
    | Create_requested, Start_requested _ | Create_requested, Running _
    | Create_requested, Exited _ _ | Create_requested, Cancelled_before_start _ => false
    | Create_requested, Cancelled_unconfirmed_launch => true
    | Created handle, Start_requested next => eq_handle handle next
    | Created handle, Cancelled_before_start (Some next) => eq_handle handle next
    | Created _, Prepared | Created _, Create_requested | Created _, Created _
    | Created _, Running _ | Created _, Exited _ _ | Created _, Cancelled_before_start None => false
    | Created _, Cancelled_unconfirmed_launch => true
    | Start_requested handle, Running next => eq_handle handle next
    | Start_requested handle, Exited next _ => eq_handle handle next
    | Start_requested _, Prepared | Start_requested _, Create_requested
    | Start_requested _, Created _ | Start_requested _, Start_requested _
    | Start_requested _, Cancelled_before_start _ => false
    | Start_requested _, Cancelled_unconfirmed_launch => true
    | Running handle, Exited next _ => eq_handle handle next
    | Running _, Prepared | Running _, Create_requested | Running _, Created _
    | Running _, Start_requested _ | Running _, Running _ | Running _, Cancelled_before_start _ => false
    | Running _, Cancelled_unconfirmed_launch => true
    | Exited _ _, _ => false
    | Cancelled_before_start _, _ => false
    | Cancelled_unconfirmed_launch, _ => false
    end.

Definition result_ready {H E : Type} (current : phase H E) (result : outputs) : bool :=
  match current, result with
  | Exited _ _, Complete_outputs | Exited _ _, Unavailable_outputs => true
  | Exited _ _, No_outputs => false
  | Running _, Unavailable_outputs => true
  | Running _, No_outputs | Running _, Complete_outputs => false
  | Cancelled_before_start _, No_outputs | Cancelled_unconfirmed_launch, No_outputs => true
  | Cancelled_before_start _, Complete_outputs | Cancelled_before_start _, Unavailable_outputs
  | Cancelled_unconfirmed_launch, Complete_outputs | Cancelled_unconfirmed_launch, Unavailable_outputs => false
  | Prepared, No_outputs | Prepared, Complete_outputs | Prepared, Unavailable_outputs
  | Create_requested, No_outputs | Create_requested, Complete_outputs | Create_requested, Unavailable_outputs
  | Created _, No_outputs | Created _, Complete_outputs | Created _, Unavailable_outputs
  | Start_requested _, No_outputs | Start_requested _, Complete_outputs | Start_requested _, Unavailable_outputs => false
  end.

Definition decide_start {H E : Type} (current : phase H E) (cancel_requested : bool) : start_decision :=
  match current with
  | Prepared =>
      match cancel_requested with
      | true => Reconcile_existing
      | false => Launch_prepared
      end
  | Create_requested | Created _ | Start_requested _ | Running _ | Exited _ _
  | Cancelled_before_start _ | Cancelled_unconfirmed_launch => Reconcile_existing
  end.

Definition ready_evidence {H E : Type} (current : phase H E) (result : outputs) : Prop :=
  match current, result with
  | Exited _ _, Complete_outputs | Exited _ _, Unavailable_outputs => True
  | Running _, Unavailable_outputs => True
  | Cancelled_before_start _, No_outputs | Cancelled_unconfirmed_launch, No_outputs => True
  | Prepared, No_outputs | Prepared, Complete_outputs | Prepared, Unavailable_outputs
  | Create_requested, No_outputs | Create_requested, Complete_outputs | Create_requested, Unavailable_outputs
  | Created _, No_outputs | Created _, Complete_outputs | Created _, Unavailable_outputs
  | Start_requested _, No_outputs | Start_requested _, Complete_outputs | Start_requested _, Unavailable_outputs
  | Running _, No_outputs | Running _, Complete_outputs
  | Exited _ _, No_outputs
  | Cancelled_before_start _, Complete_outputs | Cancelled_before_start _, Unavailable_outputs
  | Cancelled_unconfirmed_launch, Complete_outputs | Cancelled_unconfirmed_launch, Unavailable_outputs => False
  end.

Definition allowed_edge {H E : Type} (before after : phase H E) : Prop :=
  match before, after with
  | Prepared, Create_requested => True
  | Prepared, Cancelled_before_start None => True
  | Create_requested, Created _ => True
  | Created handle, Start_requested next => handle = next
  | Created handle, Cancelled_before_start (Some next) => handle = next
  | Start_requested handle, Running next => handle = next
  | Start_requested handle, Exited next _ => handle = next
  | Running handle, Exited next _ => handle = next
  | Create_requested, Cancelled_unconfirmed_launch => True
  | Created _, Cancelled_unconfirmed_launch => True
  | Start_requested _, Cancelled_unconfirmed_launch => True
  | Running _, Cancelled_unconfirmed_launch => True
  | Prepared, Prepared | Prepared, Created _ | Prepared, Start_requested _
  | Prepared, Running _ | Prepared, Exited _ _ | Prepared, Cancelled_before_start (Some _)
  | Prepared, Cancelled_unconfirmed_launch => False
  | Create_requested, Prepared | Create_requested, Create_requested
  | Create_requested, Start_requested _ | Create_requested, Running _
  | Create_requested, Exited _ _ | Create_requested, Cancelled_before_start _ => False
  | Created _, Prepared | Created _, Create_requested | Created _, Created _
  | Created _, Running _ | Created _, Exited _ _ | Created _, Cancelled_before_start None => False
  | Start_requested _, Prepared | Start_requested _, Create_requested
  | Start_requested _, Created _ | Start_requested _, Start_requested _
  | Start_requested _, Cancelled_before_start _ => False
  | Running _, Prepared | Running _, Create_requested | Running _, Created _
  | Running _, Start_requested _ | Running _, Running _ | Running _, Cancelled_before_start _ => False
  | Exited _ _, _ => False
  | Cancelled_before_start _, _ => False
  | Cancelled_unconfirmed_launch, _ => False
  end.

Theorem decide_start_exact_iff :
  forall H E current cancel_requested,
    @decide_start H E current cancel_requested = Launch_prepared <->
    current = Prepared /\ cancel_requested = false.
Proof.
  intros H E [] []; simpl; split; intro Hdecision; try discriminate;
    try (split; reflexivity);
    try (destruct Hdecision as [Hphase Hcancel]; inversion Hphase; inversion Hcancel; reflexivity).
Qed.

Theorem terminal_start_reconciles :
  forall H E handle exit_code cancelled cancel_requested,
    @decide_start H E (Exited handle exit_code) cancel_requested = Reconcile_existing /\
    @decide_start H E (Cancelled_before_start cancelled) cancel_requested = Reconcile_existing /\
    @decide_start H E Cancelled_unconfirmed_launch cancel_requested = Reconcile_existing.
Proof. intros. repeat split; reflexivity. Qed.

Theorem result_ready_truth_table :
  forall H E current result,
    @result_ready H E current result = true <-> ready_evidence current result.
Proof.
  intros H E [] []; simpl; split; intro Hdecision; try discriminate;
    try reflexivity; try exact I; contradiction.
Qed.

Theorem phase_equal_sound :
  forall H E eq_handle eq_exit before after,
    (forall lhs rhs, eq_handle lhs rhs = true <-> lhs = rhs) ->
    (forall lhs rhs, eq_exit lhs rhs = true <-> lhs = rhs) ->
    @phase_equal H E eq_handle eq_exit before after = true -> before = after.
Proof.
  intros H E eq_handle eq_exit before after Hhandle Hexit.
  destruct before; destruct after; simpl; intro Hdecision;
    repeat match goal with
    | x : option H |- _ => destruct x
    end;
    simpl in Hdecision |- *; try discriminate;
    repeat match goal with
    | H : (_ && _) = true |- _ => apply andb_true_iff in H as [Hleft Hright]
    | H : eq_handle ?x ?y = true |- _ => apply (Hhandle x y) in H; subst y
    | H : eq_exit ?x ?y = true |- _ => apply (Hexit x y) in H; subst y
    end;
    try discriminate; try reflexivity;
    try (inversion Hdecision; reflexivity);
    try (inversion Hdecision; split; reflexivity);
    try (inversion Hdecision as [H1 H2]; split; assumption).
Qed.

Theorem phase_equal_complete :
  forall H E eq_handle eq_exit before after,
    (forall lhs rhs, eq_handle lhs rhs = true <-> lhs = rhs) ->
    (forall lhs rhs, eq_exit lhs rhs = true <-> lhs = rhs) ->
    before = after -> @phase_equal H E eq_handle eq_exit before after = true.
Proof.
  intros H E eq_handle eq_exit before after Hhandle Hexit Hsame. subst before.
  destruct after; simpl;
    repeat match goal with
    | x : option H |- _ => destruct x
    end;
    simpl;
    repeat match goal with
    | |- (_ && _) = true => apply andb_true_iff; split
    | |- eq_handle ?x ?y = true => apply (Hhandle x y); reflexivity
    | |- eq_exit ?x ?y = true => apply (Hexit x y); reflexivity
    | |- true = true => reflexivity
    end;
    try (apply andb_true_iff; split; try apply Hhandle; try apply Hexit; reflexivity).
Qed.

Theorem phase_equal_exact :
  forall H E eq_handle eq_exit before after,
    (forall lhs rhs, eq_handle lhs rhs = true <-> lhs = rhs) ->
    (forall lhs rhs, eq_exit lhs rhs = true <-> lhs = rhs) ->
    @phase_equal H E eq_handle eq_exit before after = true <-> before = after.
Proof.
  intros H E eq_handle eq_exit before after Hhandle Hexit. split.
  - apply phase_equal_sound; assumption.
  - apply phase_equal_complete; assumption.
Qed.

Theorem phase_transition_correct :
  forall H E eq_handle eq_exit before after,
    (forall lhs rhs, eq_handle lhs rhs = true <-> lhs = rhs) ->
    (forall lhs rhs, eq_exit lhs rhs = true <-> lhs = rhs) ->
    @phase_transition H E eq_handle eq_exit before after = true <->
    before = after \/ allowed_edge before after.
Proof.
  intros H E eq_handle eq_exit before after Hhandle Hexit.
  unfold phase_transition. destruct (phase_equal eq_handle eq_exit before after) eqn:Hsame; simpl.
  - split; intro Hdecision;
      [left; exact (phase_equal_sound H E eq_handle eq_exit before after Hhandle Hexit Hsame) | reflexivity].
  - destruct before; destruct after; simpl in Hsame |- *;
      repeat match goal with
      | x : option H |- _ => destruct x
      end;
      simpl in Hsame |- *; try discriminate;
      repeat match goal with
      | |- context [eq_handle ?x ?y] => rewrite (Hhandle x y)
      | |- context [eq_exit ?x ?y] => rewrite (Hexit x y)
      end;
      try rewrite andb_true_iff;
      repeat match goal with
      | H : eq_handle ?x ?y = false |- _ => rewrite (Hhandle x y) in H
      | H : eq_exit ?x ?y = false |- _ => rewrite (Hexit x y) in H
      end;
      try (exfalso; apply Hsame; apply phase_equal_complete; reflexivity);
      split; intro Hdecision; try discriminate;
      try (left; assumption); try (right; assumption); try (right; exact I);
      try (inversion Hdecision; reflexivity);
      try (inversion Hdecision; split; reflexivity);
      try (destruct Hdecision as [Hbad|Hbad]; [inversion Hbad|contradiction]; discriminate);
      try (destruct Hdecision as [Hbad|Hbad]; [discriminate|reflexivity]);
      try (destruct Hdecision as [Hbad|Hbad]; [discriminate|subst; apply Hhandle; reflexivity]);
      try (destruct Hdecision as [Hbad|Hbad]; [discriminate|subst; apply Hexit; reflexivity]).
      all: destruct Hdecision as [Hbad|Hbad];
        [ try discriminate; try (inversion Hbad; discriminate);
          try (subst; apply Hhandle; reflexivity); try (subst; apply Hexit; reflexivity)
        | try contradiction; try reflexivity;
          try (subst; apply Hhandle; reflexivity); try (subst; apply Hexit; reflexivity) ].
      all: try discriminate; try (inversion Hbad; discriminate); try contradiction;
        try reflexivity; try (subst; apply Hhandle; reflexivity); try (subst; apply Hexit; reflexivity);
        try (intuition discriminate).
      all: injection Hbad as Hbad. all: rewrite Hbad in Hsame.
      all: try rewrite andb_false_iff in Hsame. all: try rewrite H0 in Hsame.
      all: try (rewrite (proj2 (Hhandle _ _) eq_refl) in Hsame; discriminate).
      all: try discriminate.
      all: destruct Hsame as [Hsame|Hsame];
        [ rewrite (proj2 (Hhandle _ _) eq_refl) in Hsame; discriminate
        | rewrite (proj2 (Hexit _ _) eq_refl) in Hsame; discriminate ].
Qed.

Theorem terminal_transition_absorbs :
  forall H E eq_handle eq_exit handle exit_code after,
    (forall lhs rhs, eq_handle lhs rhs = true <-> lhs = rhs) ->
    (forall lhs rhs, eq_exit lhs rhs = true <-> lhs = rhs) ->
    @phase_transition H E eq_handle eq_exit (Exited handle exit_code) after = true ->
    after = Exited handle exit_code.
Proof.
  intros H E eq_handle eq_exit handle exit_code after Hhandle Hexit Htransition.
  apply (proj1 (phase_transition_correct H E eq_handle eq_exit (Exited handle exit_code) after Hhandle Hexit)) in Htransition.
  destruct Htransition as [Hsame|Hedge]; [symmetry; exact Hsame|contradiction].
Qed.

Theorem exited_exit_code_change_rejected :
  forall H E eq_handle eq_exit handle lhs rhs,
    (forall lhs rhs, eq_handle lhs rhs = true <-> lhs = rhs) ->
    (forall lhs rhs, eq_exit lhs rhs = true <-> lhs = rhs) ->
    lhs <> rhs ->
    @phase_transition H E eq_handle eq_exit (Exited handle lhs) (Exited handle rhs) = false.
Proof.
  intros H E eq_handle eq_exit handle lhs rhs Hhandle Hexit Hdifferent.
  destruct (phase_transition eq_handle eq_exit (Exited handle lhs) (Exited handle rhs)) eqn:Htransition; [|reflexivity].
  apply terminal_transition_absorbs in Htransition; [|exact Hhandle|exact Hexit].
  inversion Htransition. subst. contradiction.
Qed.
