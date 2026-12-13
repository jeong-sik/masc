(** A source-bound proposal is checked before publication. The ordinary
    writer has installed the row already, so only asks for consolidation.
    Every number in the decision is a nonnegative byte count. *)
From Coq Require Import List Bool Arith Lia.
Import ListNotations.
Set Implicit Arguments.

Definition twice limit n :=
  if limit - n <? n then limit else n + n.

Definition hard_limit limit soft := twice limit (twice limit soft).

Theorem no_overflow limit n :
  (limit - n <? n) = false -> n + n <= limit.
Proof. rewrite Nat.ltb_ge. lia. Qed.

Theorem doubled limit n : twice limit n = Nat.min limit (n + n).
Proof.
  unfold twice. destruct (limit - n <? n) eqn:C.
  - apply Nat.ltb_lt in C. lia.
  - apply no_overflow in C. lia.
Qed.

Theorem quadrupled limit soft : hard_limit limit soft = Nat.min limit (4 * soft).
Proof. unfold hard_limit. rewrite !doubled. lia. Qed.

Theorem never_spurious limit soft total :
  total <= limit -> (hard_limit limit soft < total <-> 4 * soft < total).
Proof. rewrite quadrupled. lia. Qed.

Inductive verdict (Reason : Type) :=
  | Quiet
  | Wake
  | Refuse (bound : nat) (reason : Reason).
Arguments Quiet {Reason}.
Arguments Wake {Reason}.
Arguments Refuse {Reason} _ _.

Definition growing soft before total := (soft <? total) && (before <? total).

Section Decide.
Context {Reason : Type} (limit soft before total : nat)
  (unavailable : unit -> option Reason).

Definition classify :=
  if growing soft before total then
    match unavailable tt with
    | None => Wake
    | Some reason =>
      let bound := hard_limit limit soft in
      if bound <? total then Refuse bound reason else Wake
    end
  else Quiet.

Theorem quiet_exactly :
  classify = Quiet <-> total <= soft \/ total <= before.
Proof.
  unfold classify, growing.
  destruct (soft <? total) eqn:S, (before <? total) eqn:B;
    try apply Nat.ltb_ge in S; try apply Nat.ltb_lt in S;
    try apply Nat.ltb_ge in B; try apply Nat.ltb_lt in B; cbn [andb];
    try (split; [lia|reflexivity]).
  destruct (unavailable tt); [destruct (hard_limit limit soft <? total)|];
    (split; [discriminate|lia]).
Qed.

Theorem refuse_exactly bound reason :
  total <= limit ->
  (classify = Refuse bound reason <->
   before < total /\ 4 * soft < total /\ unavailable tt = Some reason /\
   bound = hard_limit limit soft).
Proof.
  intro R. pose proof (never_spurious soft R) as N.
  unfold classify, growing.
  destruct (soft <? total) eqn:S, (before <? total) eqn:B;
    try apply Nat.ltb_ge in S; try apply Nat.ltb_lt in S;
    try apply Nat.ltb_ge in B; try apply Nat.ltb_lt in B; cbn [andb];
    try (split; [discriminate|intuition lia]).
  destruct (unavailable tt) eqn:U; [|intuition discriminate].
  destruct (hard_limit limit soft <? total) eqn:C.
  - apply Nat.ltb_lt in C. split.
    + intro H. inversion H; subst. intuition lia.
    + intros [_ [_ [E F]]]. congruence.
  - apply Nat.ltb_ge in C. split; [discriminate|intuition lia].
Qed.

Theorem active :
  unavailable tt = None -> soft < total -> before < total -> classify = Wake.
Proof.
  intros U S B. unfold classify, growing.
  apply Nat.ltb_lt in S, B. now rewrite U, S, B.
Qed.

Theorem within_cushion :
  total <= limit -> soft < total -> before < total -> total <= 4 * soft ->
  classify = Wake.
Proof.
  intros R S B H. unfold classify, growing.
  apply Nat.ltb_lt in S, B. rewrite S, B. cbn [andb].
  destruct (unavailable tt); [|reflexivity]. rewrite quadrupled.
  destruct (Nat.min limit (4 * soft) <? total) eqn:E; [apply Nat.ltb_lt in E; lia|reflexivity].
Qed.

Theorem no_wake_on_shrink : total <= before -> classify = Quiet.
Proof. intro H. apply quiet_exactly. now right. Qed.
End Decide.

Theorem end_of_counter n : hard_limit n n = n.
Proof. rewrite quadrupled. lia. Qed.

(** A workspace may have no table despite another workspace serving the
    same name. Publication re-reads the table at the original key. *)
Module Routing.
Section Targets.
Context {Workspace Dir Keeper Table : Type}.
Variable same : Dir -> Dir -> bool.
Hypothesis equivalent : forall x y, same x y = true <-> x = y.

Definition registry := Workspace -> option (Dir * Table).
Definition select (lookup : registry) (member : Table -> Keeper -> bool)
    workspace directory name :=
  match lookup workspace with
  | Some (found, t) =>
    if same found directory then
      if member t name then Some t else None
    else None
  | None => None
  end.

Theorem exact_target lookup member workspace directory name t :
  select lookup member workspace directory name = Some t <->
  lookup workspace = Some (directory, t) /\ member t name = true.
Proof.
  unfold select. destruct (lookup workspace) as [[found entry]|]; [|intuition discriminate].
  destruct (same found directory) eqn:E.
  - apply equivalent in E. subst found. destruct (member entry name) eqn:M;
      split; (intros [A B] || intro A); try discriminate; inversion A; subst; auto; congruence.
  - split; [discriminate|]. intros [A _]. inversion A; subst.
    now rewrite (proj2 (equivalent directory directory) eq_refl) in E.
Qed.

Theorem isolated lookup other member workspace directory name :
  lookup workspace = other workspace ->
  select lookup member workspace directory name = select other member workspace directory name.
Proof. unfold select. intros H. now rewrite H. Qed.

Theorem no_table lookup member workspace directory name :
  lookup workspace = None -> select lookup member workspace directory name = None.
Proof. unfold select. intros H. now rewrite H. Qed.

Theorem moved_store lookup member workspace directory name old t :
  lookup workspace = Some (old, t) -> old <> directory ->
  select lookup member workspace directory name = None.
Proof.
  intros L N. unfold select. rewrite L.
  destruct (same old directory) eqn:E; [apply equivalent in E; contradiction|reflexivity].
Qed.

Theorem unavailable lookup member workspace directory name t :
  lookup workspace = Some (directory, t) -> member t name = false ->
  select lookup member workspace directory name = None.
Proof.
  intros L N. unfold select. rewrite L, (proj2 (equivalent _ _) eq_refl). now rewrite N.
Qed.

Theorem replacement before after member workspace directory name old current :
  select before member workspace directory name = Some old ->
  after workspace = Some (directory, current) -> member current name = true ->
  select after member workspace directory name = Some current.
Proof. intros. apply exact_target. auto. Qed.

End Targets.

Theorem two_roots :
  let entries := fun w => if w : bool then Some (3, 1) else Some (4, 2) in
  let has := fun (_ : nat) (name : nat) => Nat.eqb name 5 in
  select Nat.eqb entries has true 3 5 = Some 1 /\
  select Nat.eqb entries has false 4 5 = Some 2 /\
  select Nat.eqb entries has false 3 5 = None /\
  select Nat.eqb entries has true 3 4 = None.
Proof. repeat split. Qed.
End Routing.
