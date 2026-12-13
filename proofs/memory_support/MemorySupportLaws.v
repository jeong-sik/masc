(** Check the order in which the ordinary facts of an earlier
    inventory became derivable. In particular a set of claims which
    support each other cannot be used as the initial observations. *)
From Coq Require Import List Bool Arith.
Import ListNotations.

Section Grounding.
Context {K S : Type}.
Variable member : K -> S -> bool.
Variable insert : K -> S -> S.
Variable rules : K -> list (list K).

Definition enabled known key :=
  existsb (forallb (fun k => member k known)) (rules key).

(** The producer offers each key when some rule becomes ready.
    The checker reads the alternatives from the original facts.
    An untrusted order cannot introduce new rules or new roots. *)
Fixpoint replay known order :=
  match order with
  | [] => Some known
  | key :: rest =>
    if member key known then replay known rest
    else if enabled known key then replay (insert key known) rest
    else None
  end.

Definition certify seeds targets order :=
  match replay seeds order with
  | None => false
  | Some known => forallb (fun k => member k known) targets
  end.

Definition extends s t := forall k, member k s = true -> member k t = true.

Inductive grounded (seeds : S) : K -> Prop :=
| Root : forall k, member k seeds = true -> grounded seeds k
| Step : forall k ps, In ps (rules k) ->
    (forall p, In p ps -> grounded seeds p) -> grounded seeds k.

Theorem least seeds (P : K -> Prop) :
  (forall k, member k seeds = true -> P k) ->
  (forall k ps, In ps (rules k) -> (forall p, In p ps -> P p) -> P k) ->
  forall k, grounded seeds k -> P k.
Proof. intros roots derive k H. induction H; eauto. Qed.

Theorem enabled_iff known k :
  enabled known k = true <->
  exists ps, In ps (rules k) /\ forall p, In p ps -> member p known = true.
Proof. unfold enabled. rewrite existsb_exists. now setoid_rewrite forallb_forall. Qed.

Theorem accepts seeds targets order :
  certify seeds targets order = true <->
  exists final, replay seeds order = Some final /\
    (forall k, In k targets -> member k final = true).
Proof.
  unfold certify. destruct (replay seeds order) as [known|].
  - rewrite forallb_forall. split; [intro H; eauto|].
    intros [final [E H]]. inversion E; subst; auto.
  - split; [discriminate|intros [? [E _]]; discriminate].
Qed.

Theorem concatenate s left mid right final :
  replay s left = Some mid -> replay mid right = Some final ->
  replay s (left ++ right) = Some final.
Proof.
  revert s. induction left as [|k ks IH]; intros s L R; cbn in *.
  - now inversion L.
  - destruct (member k s); [eauto|].
    destruct (enabled s k); [eauto|discriminate].
Qed.

Hypothesis set_law : forall k x s,
  member k (insert x s) = true <-> k = x \/ member k s = true.

Theorem monotone s order final : replay s order = Some final -> extends s final.
Proof.
  revert s. induction order as [|x xs IH]; intros s run; cbn in run.
  - inversion run; subst. unfold extends. auto.
  - destruct (member x s); [auto|].
    destruct (enabled s x); [|discriminate].
    intros k K0. apply (IH _ run). apply set_law. auto.
Qed.

Theorem replay_sound seeds s order final :
  (forall k, member k s = true -> grounded seeds k) ->
  replay s order = Some final ->
  forall k, member k final = true -> grounded seeds k.
Proof.
  revert s. induction order as [|x xs IH]; intros s prior E; cbn in E.
  - now inversion E; subst.
  - destruct (member x s); [eauto|].
    destruct (enabled s x) eqn:X; [|discriminate].
    eapply IH; [|exact E]. intros k K0. apply set_law in K0 as [->|H]; [|auto].
    apply enabled_iff in X as [ps [R A]]. eapply Step; eauto.
Qed.

Theorem sound seeds targets order :
  certify seeds targets order = true -> forall k, In k targets -> grounded seeds k.
Proof.
  rewrite accepts. intros [final [E H]] k I.
  eapply replay_sound; [apply Root|exact E|auto].
Qed.

(** Reachability does not impose a particular queue order. *)
Definition attainable seeds k :=
  forall s, extends seeds s ->
    exists order final, replay s order = Some final /\ member k final = true.

Theorem realize seeds keys :
  (forall k, In k keys -> attainable seeds k) ->
  forall s, extends seeds s ->
  exists order final, replay s order = Some final /\
    (forall k, In k keys -> member k final = true).
Proof.
  induction keys as [|x xs IH]; intros A s E.
  - exists [],s. cbn. tauto.
  - destruct (A x (or_introl eq_refl) s E) as [first [mid [L K0]]].
    assert (U : extends seeds mid) by
      (intros k I; eapply monotone; [eassumption|apply E; exact I]).
    destruct (IH (fun k i => A k (or_intror i)) mid U) as [later [final [R H]]].
    exists (first ++ later), final. split; [eapply concatenate; eauto|].
    intros k [<-|I]; [eapply monotone; eauto|auto].
Qed.

Theorem attainable_iff seeds k : attainable seeds k <-> grounded seeds k.
Proof.
  split.
  - intro A. destruct (A seeds (fun _ p => p)) as [order [final [E H]]].
    eapply replay_sound; [apply Root|eassumption|eassumption].
  - intro G. induction G as [x M|x ps R _ IH]; intros s E.
    + exists [],s. split; [reflexivity|auto].
    + destruct (realize seeds ps IH s E) as [order [mid [L H]]].
      destruct (member x mid) eqn:M.
      * exists order,mid. auto.
      * exists (order ++ [x]), (insert x mid). split; [|apply set_law; auto].
        eapply concatenate; [exact L|].
        assert (B : enabled mid x = true) by (apply enabled_iff; eauto).
        cbn. now rewrite M, B.
Qed.

Theorem certificate_iff seeds targets :
  (exists order, certify seeds targets order = true) <->
  forall k, In k targets -> grounded seeds k.
Proof.
  split; [intros [order E]; now apply (sound _ _ order)|].
  intro H. assert (A : forall k, In k targets -> attainable seeds k)
    by (intros k I; apply attainable_iff; auto).
  destruct (realize seeds targets A seeds (fun _ p => p)) as [order [final [E K0]]].
  exists order. apply accepts. eauto.
Qed.

Theorem unsupported_cycle seeds (blocked : K -> Prop) :
  (forall k, blocked k -> member k seeds = false) ->
  (forall k ps, blocked k -> In ps (rules k) -> exists x, In x ps /\ blocked x) ->
  forall targets order k, In k targets -> blocked k -> certify seeds targets order = false.
Proof.
  intros absent circular targets order k I B.
  assert (outside : forall x, grounded seeds x -> ~ blocked x).
  { apply least.
    - intros x R H. rewrite (absent _ H) in R. discriminate.
    - intros x ps R A H. destruct (circular x ps H R) as [p [P D]]. now apply (A p P). }
  destruct (certify _ _ _) eqn:C; [|reflexivity].
  exact (False_rect _ (outside k (sound _ _ _ C _ I) B)).
Qed.
End Grounding.

(** One external alternative suffices, while simply returning all
    nominal keys would also accept a mutually recursive pair. *)
Definition add_bool (x : bool) (s : bool -> bool) :=
  fun y => Bool.eqb y x || s y.
Definition mem_bool (x : bool) (s : bool -> bool) := s x.

Theorem self_support_mutant :
  certify mem_bool add_bool (fun k => [[k]]) (fun _ => false) [true] [true] = false /\
  certify mem_bool add_bool (fun k => [[negb k]]) (fun _ => false)
    [true;false] [true;false] = false.
Proof. split; reflexivity. Qed.

Theorem independent_alternative :
  certify mem_bool add_bool (fun k => [[k];[false]]) negb [true] [true] = true.
Proof. reflexivity. Qed.

Module Notification.
Inductive update := Spent | Wait (remaining : nat) | Fire.

(** One notification per newly activated premise of one rule.
    Reaching zero forwards the rule's conclusion exactly once. *)
Definition receive n :=
  match n with
  | 0 => Spent
  | 1 => Fire
  | S rest => Wait rest
  end.

Definition remaining u :=
  match u with Spent | Fire => 0 | Wait n => n end.

Definition fires u :=
  match u with Fire => 1 | Spent | Wait _ => 0 end.

Fixpoint tally n delivered :=
  match delivered with
  | 0 => 0
  | S k => fires (receive n) + tally (remaining (receive n)) k
  end.

Theorem fire_iff n : receive n = Fire <-> n = 1.
Proof. destruct n as [|[|n]]; cbn; intuition discriminate. Qed.

Theorem unspent n left : receive n = Wait left -> left <> 0 /\ n = S left.
Proof. destruct n as [|[|n]]; cbn; intuition congruence. Qed.

Theorem counts_down n : remaining (receive n) = Nat.pred n.
Proof. now destruct n as [|[|n]]. Qed.

Theorem no_repeat k : tally 0 k = 0.
Proof. induction k; cbn; auto. Qed.

Theorem delivered_once n k :
  tally (S n) k = if n <? k then 1 else 0.
Proof.
  revert n. induction k as [|k IH]; intros n; [reflexivity|].
  destruct n as [|n].
  - cbn. now rewrite no_repeat.
  - cbn [tally receive fires remaining Nat.add]. rewrite IH. reflexivity.
Qed.

Theorem at_most_once n k : tally n k <= 1.
Proof.
  destruct n; [rewrite no_repeat; auto|].
  rewrite delivered_once. destruct (n <? k); auto.
Qed.
End Notification.
