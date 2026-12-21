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
