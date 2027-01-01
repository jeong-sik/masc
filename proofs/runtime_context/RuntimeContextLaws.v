(** A provider can serve several context windows for the same model.
    Selection uses the declaration nearest the binding. An independently
    observed capability can lower that choice. The adapter supplies token
    counts, never bytes, and the catalog entry for this binding. *)
From Stdlib Require Import Arith Lia.

Inductive scope := Binding | Provider | Model.

Inductive source :=
| Override
| Capability
| Override_clamped_by_capability
| Provider_override
| Binding_override
| Provider_override_clamped_by_capability
| Binding_override_clamped_by_capability.

Definition declared (binding provider model : option nat) :=
  match binding with
  | Some n => Some (Binding, n)
  | None =>
    match provider with
    | Some n => Some (Provider, n)
    | None => option_map (fun n => (Model, n)) model
    end
  end.

Definition origin where_from clamped :=
  match where_from, clamped with
  | Binding, true => Binding_override_clamped_by_capability
  | Binding, false => Binding_override
  | Provider, true => Provider_override_clamped_by_capability
  | Provider, false => Provider_override
  | Model, true => Override_clamped_by_capability
  | Model, false => Override
  end.

Definition positive (candidate : option nat) :=
  match candidate with
  | Some n => if 0 <? n then Some n else None
  | None => None
  end.

Definition effective (selected : option (scope * nat)) (capability : option nat) :=
  match selected with
  | None => option_map (fun n => (n, Capability)) (positive capability)
  | Some (s, n) =>
    if 0 <? n then
      match positive capability with
      | Some cap => Some (Nat.min n cap, origin s (cap <? n))
      | None => Some (n, origin s false)
      end
    else None
  end.

(** Both inputs here have passed validation. A Keeper can narrow the
    selected window. The requested size remains available for reporting. *)
Definition requested (runtime : nat) (override : option nat) :=
  match override with
  | Some n => (n, Nat.min n runtime)
  | None => (runtime, runtime)
  end.

Theorem binding_wins n p m :
  declared (Some n) p m = Some (Binding, n).
Proof. reflexivity. Qed.

Theorem provider_default n m :
  declared None (Some n) m = Some (Provider, n).
Proof. reflexivity. Qed.

Theorem model_default n :
  declared None None (Some n) = Some (Model, n).
Proof. reflexivity. Qed.

Theorem absent_iff b p m :
  declared b p m = None <-> b = None /\ p = None /\ m = None.
Proof. destruct b, p, m; cbn; intuition congruence. Qed.

Theorem invalid_declaration s cap :
  effective (Some (s, 0)) cap = None.
Proof. reflexivity. Qed.

Theorem no_invented_window cap :
  effective (declared None None None) cap = None <-> positive cap = None.
Proof. cbn [declared effective option_map]. destruct (positive cap); cbn; intuition congruence. Qed.

Theorem respects_declaration s n cap size why :
  effective (Some (s, n)) cap = Some (size, why) ->
  0 < size <= n /\ why = origin s (size <? n).
Proof.
  unfold effective, positive.
  destruct (0 <? n) eqn:N; [apply Nat.ltb_lt in N|discriminate].
  destruct cap as [c|].
  - destruct (0 <? c) eqn:C.
    + apply Nat.ltb_lt in C. intros H. injection H as H1 H2. subst.
      split; [lia|]. destruct (c <? n) eqn:Less.
      * apply Nat.ltb_lt in Less. now rewrite Nat.min_r by lia; rewrite (proj2 (Nat.ltb_lt _ _) Less).
      * apply Nat.ltb_ge in Less. now rewrite Nat.min_l by lia; rewrite Nat.ltb_irrefl.
    + intros H. injection H as H1 H2. subst. rewrite Nat.ltb_irrefl. auto.
  - intros H. injection H as H1 H2. subst. rewrite Nat.ltb_irrefl. auto.
Qed.

Theorem capability_ceiling d c size why :
  0 < c -> effective d (Some c) = Some (size, why) -> 0 < size <= c.
Proof.
  intros C. unfold effective, positive. rewrite (proj2 (Nat.ltb_lt _ _) C).
  destruct d as [[s n]|].
  - destruct (0 <? n) eqn:N; [apply Nat.ltb_lt in N|discriminate].
    intros H. injection H as H1 H2. lia.
  - cbn. intros H. injection H as H1 H2. lia.
Qed.

Theorem equal_cap_preserves_origin s n :
  0 < n -> effective (Some (s,n)) (Some n) = Some (n, origin s false).
Proof.
  intros N. unfold effective, positive.
  now rewrite (proj2 (Nat.ltb_lt _ _) N), Nat.min_id, Nat.ltb_irrefl.
Qed.

Theorem request_cannot_expand n limit :
  snd (requested n limit) <= n.
Proof. destruct limit; cbn; lia. Qed.

Theorem request_ceiling n limit :
  snd (requested n (Some limit)) <= limit.
Proof. cbn. lia. Qed.

Theorem declared_ceiling s n c v why limit :
  effective (Some (s,n)) c = Some (v, why) -> snd (requested v limit) <= n.
Proof.
  intros E. pose proof (respects_declaration s n c v why E) as [[_ L] _].
  exact (Nat.le_trans _ _ _ (request_cannot_expand v limit) L).
Qed.

(** Size the shared prompt once. Keep the first witness on a tie, so a
    repeated equal bound does not attribute the decision to a later row. *)
From Stdlib Require Import List.
Import ListNotations.

Section Walk.
Context {A : Type}.
Variable size : A -> nat.

Definition tighter (current next : A) :=
  if size next <? size current then next else current.

Definition lowest first rest := fold_left tighter rest first.

Theorem tied_keeps_first a b :
  size b = size a -> tighter a b = a.
Proof. intros E. unfold tighter. now rewrite E, Nat.ltb_irrefl. Qed.

Theorem lowest_is_present rest first :
  In (lowest first rest) (first :: rest).
Proof.
  unfold lowest. revert first. induction rest as [|x xs IH]; intros first.
  - now left.
  - cbn [fold_left]. specialize (IH (tighter first x)).
    destruct IH as [E|InTail].
    + assert (C : tighter first x = first \/ tighter first x = x).
      { unfold tighter. destruct (size x <? size first); auto. }
      destruct C; [left|right;left]; congruence.
    + right. now right.
Qed.

Theorem lowest_is_bound rest first x :
  In x (first :: rest) -> size (lowest first rest) <= size x.
Proof.
  unfold lowest. revert first x.
  induction rest as [|b rest IH]; intros a x H.
  - destruct H as [<-|H]; [apply Nat.le_refl|contradiction].
  - cbn [fold_left].
    assert (B : size (tighter a b) <= size a /\ size (tighter a b) <= size b).
    { unfold tighter. destruct (size b <? size a) eqn:E.
      - apply Nat.ltb_lt in E. lia.
      - apply Nat.ltb_ge in E. lia. }
    pose proof (IH (tighter a b) (tighter a b) (or_introl eq_refl)) as M.
    destruct H as [<-|[<-|InTail]]; [lia|lia|].
    apply IH. now right.
Qed.

End Walk.

(** Spill checks the runtime window before a Keeper's own narrowing. *)
Definition admits_spare (floor : nat) (capacity : option nat) :=
  match capacity with Some n => floor <=? n | None => false end.

Theorem spare_exactly floor capacity :
  admits_spare floor capacity = true <->
  exists n, capacity = Some n /\ floor <= n.
Proof.
  destruct capacity as [n|]; cbn [admits_spare].
  - rewrite Nat.leb_le. split; [intros; now exists n|].
    intros [m [H L]]. now injection H as <-.
  - split; [discriminate|intros [m [H _]]; discriminate].
Qed.

Theorem request_monotone n m limit :
  n <= m -> snd (requested n limit) <= snd (requested m limit).
Proof. destruct limit; cbn; lia. Qed.

(** Window continuity is independent of its size. A completion wins over
    every other observation. Otherwise retain the first unresolved cause.
    Absence of a signal does not itself attest any resident row. *)
Inductive compaction (A : Type) :=
| No_compaction_observed
| Compacted
| Compaction_unknown (reason : A).

Arguments No_compaction_observed {A}.
Arguments Compacted {A}.
Arguments Compaction_unknown {A} _.

Definition combine_compaction {A} (first second : compaction A) :=
  match first with
  | No_compaction_observed => second
  | Compacted => first
  | Compaction_unknown _ =>
      match second with
      | No_compaction_observed => first
      | Compacted => second
      | Compaction_unknown _ => first
      end
  end.

Definition refresh_required {A} (reading : compaction A) :=
  match reading with
  | No_compaction_observed => false
  | Compacted => true
  | Compaction_unknown _ => true
  end.

Section Compaction.
Context {A : Type}.

Theorem grouping_preserves_evidence (x y z : compaction A) :
  combine_compaction x (combine_compaction y z) =
  combine_compaction (combine_compaction x y) z.
Proof. destruct x, y, z; reflexivity. Qed.

Definition observations (xs : list (compaction A)) :=
  fold_right combine_compaction No_compaction_observed xs.

Theorem completion_exactly xs :
  observations xs = Compacted <-> In Compacted xs.
Proof.
  induction xs as [|x xs IH].
  - cbn [observations fold_right In]. split; [discriminate|contradiction].
  - change (combine_compaction x (observations xs) = Compacted <->
            x = Compacted \/ In Compacted xs).
    rewrite <- IH. destruct x, (observations xs); cbn [combine_compaction]; intuition congruence.
Qed.

Theorem refresh_exactly xs :
  refresh_required (observations xs) = false <->
  Forall (fun x => x = No_compaction_observed) xs.
Proof.
  induction xs as [|x xs IH].
  - split; [intros; constructor|intros; reflexivity].
  - change (refresh_required (combine_compaction x (observations xs)) = false <->
            Forall (fun x => x = No_compaction_observed) (x :: xs)).
    rewrite Forall_cons_iff, <- IH.
    destruct x, (observations xs); cbn [combine_compaction refresh_required]; intuition congruence.
Qed.

End Compaction.
