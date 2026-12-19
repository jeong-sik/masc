(** The join's turn-log write is the fork suite's timeline append. A
    branch adds to the turn log only through the join, each row at most
    once, and only at the end. *)
From Stdlib Require Import List.
From MascKeeperFork Require KeeperForkLaws.
From MascKeeperForkEffects Require KeeperForkEffectsLaws.
Import ListNotations.
Module H := KeeperForkLaws.
Module J := KeeperForkEffectsLaws.

Section Log.
Context {D P E B : Type}.
Context (B_eq_dec : forall x y : B, {x = y} + {x <> y}).
Context (is_reply : E -> bool).

(** A turn-log entry is named by its row and its target; the row's
    settlement receipt is the key the destination deduplicates on. *)
Definition same (x y : B * J.target) : bool :=
  if B_eq_dec (fst x) (fst y) then if J.target_eq_dec (snd x) (snd y) then true else false else false.

Definition in_log (t : J.target) : bool :=
  match t with
  | J.Answer_confirmed | J.Answer_unknown => true
  | J.Hand_to_turn | J.Parent_queue => false
  end.

Definition pocket_of (x : B * J.target) : (B * J.target) * unit * unit := (x, tt, tt).

Definition log_of (ds : list (B * J.target)) := map pocket_of (filter (fun x => in_log (snd x)) ds).

Definition turn_log (w : @J.join_world D P E B) := log_of (J.dest w).

Lemma known_written : forall ds b t, in_log t = true ->
  H.known same (b, t) (log_of ds) = J.written B_eq_dec b t ds.
Proof.
  intros ds b t Ht. unfold log_of, H.known, J.written.
  induction ds as [| [b' t'] ds IH]; [reflexivity |]. cbn.
  destruct (in_log t') eqn:Ht'; cbn; rewrite IH; unfold same; cbn; [reflexivity |].
  destruct (B_eq_dec b b'); [| reflexivity]. destruct (J.target_eq_dec t t'); [congruence | reflexivity].
Qed.

Lemma log_write_in : forall ds b t, in_log t = true ->
  log_of (J.write_once B_eq_dec ds b t) = H.append_once same (log_of ds) (pocket_of (b, t)).
Proof.
  intros ds b t Ht. unfold J.write_once, H.append_once. cbn [pocket_of fst].
  rewrite known_written by exact Ht.
  destruct (J.written B_eq_dec b t ds); [reflexivity |].
  unfold log_of. rewrite filter_app, map_app. cbn. rewrite Ht. reflexivity.
Qed.

Lemma log_write_out : forall ds b t, in_log t = false ->
  log_of (J.write_once B_eq_dec ds b t) = log_of ds.
Proof.
  intros ds b t Ht. unfold J.write_once. destruct (J.written B_eq_dec b t ds); [reflexivity |].
  unfold log_of. rewrite filter_app, map_app. cbn. rewrite Ht. apply app_nil_r.
Qed.

Lemma nodup_fst : forall (l : list (B * J.target)),
  NoDup l -> (forall x y, In x l -> In y l -> fst x = fst y -> x = y) -> NoDup (map fst l).
Proof.
  induction l as [| x l IH]; intros Hnd Hu; [constructor |]. inversion Hnd; subst. cbn. constructor.
  - intros Hin. apply in_map_iff in Hin. destruct Hin as (y & Hy & Hyl).
    assert (y = x) as -> by (apply Hu; [right | left |]; auto). contradiction.
  - apply IH; [assumption |]. intros. apply Hu; [right | right |]; auto.
Qed.

Lemma nodup_map_filter : forall (A C : Type) (f : A -> C) g l,
  NoDup (map f l) -> NoDup (map f (filter g l)).
Proof.
  intros A C f g. induction l as [| x l IH]; intros Hnd; [constructor |]. cbn in *. inversion Hnd; subst.
  destruct (g x); cbn; [constructor |]; auto.
  intros Hin. apply in_map_iff in Hin. destruct Hin as (y & Hy & Hyl). apply filter_In in Hyl.
  match goal with Hx : ~ In _ _ |- _ => apply Hx end. rewrite <- Hy. apply in_map. tauto.
Qed.

(** Two entries of one row name the same target: the row's outcome is
    fixed once it is [Ready]. *)
Lemma keys_unique : forall w : @J.join_world D P E B,
  J.join_sound is_reply w -> NoDup (map fst (J.dest w)).
Proof.
  intros w [Hd _ Hn]. apply nodup_fst; [exact Hn |].
  intros [b t] [b' t'] Hx Hy Heq. cbn in Heq. subst b'.
  destruct (Hd b t Hx) as (g & o & Hr & ->). destruct (Hd b t' Hy) as (g' & o' & Hr' & ->).
  destruct Hr as [Hr | Hr]; destruct Hr' as [Hr' | Hr']; rewrite Hr in Hr'; inversion Hr'; reflexivity.
Qed.

(** Every step either leaves the turn log alone or is the join's outside
    write of a [Ready] row, which is the fork suite's [append_once]. So
    the log only grows at its end ([preserves_prefix]), and holds each
    row at most once. The turn log is read from the join's destinations,
    so "only through the join" holds by construction; the content is the
    append at the end and the one entry per row. *)
Theorem log_only_by_join : forall (evs : list (@J.join_event D P E B)) ev,
  let w := J.run_join (J.join_step B_eq_dec is_reply) evs in
  let w' := J.join_step B_eq_dec is_reply w ev in
  (turn_log w' = turn_log w \/
   exists b g o, ev = J.J_write b /\ J.jrows w b = Some (g, J.Ready o) /\
     in_log (J.after_join is_reply g o) = true /\
     turn_log w' = H.append_once same (turn_log w) (pocket_of (b, J.after_join is_reply g o))) /\
  (exists tail, turn_log w' = turn_log w ++ tail) /\
  NoDup (map (fun x => fst (fst (fst x))) (turn_log w')).
Proof.
  intros evs ev w w'.
  assert (Hstep : turn_log w' = turn_log w \/
    exists b g o, ev = J.J_write b /\ J.jrows w b = Some (g, J.Ready o) /\
      in_log (J.after_join is_reply g o) = true /\
      turn_log w' = H.append_once same (turn_log w) (pocket_of (b, J.after_join is_reply g o))).
  { subst w'. destruct ev as [b g | b a | b | b]; cbn [J.join_step].
    - destruct (J.jrows w b); left; reflexivity.
    - destruct a; try (left; reflexivity); destruct (J.jrows w b) as [[g s] |]; left; reflexivity.
    - destruct (J.jrows w b) as [[g s] |] eqn:Hb; [destruct s |]; try (left; reflexivity).
      destruct (in_log (J.after_join is_reply g o)) eqn:Hl.
      + right. exists b, g, o. split; [reflexivity |]. split; [exact Hb |]. split; [exact Hl |].
        apply log_write_in. exact Hl.
      + left. apply log_write_out. exact Hl.
    - destruct (J.jrows w b) as [[g s] |]; [destruct s |]; try (left; reflexivity).
      destruct (J.written _ _ _ _); left; reflexivity. }
  split; [exact Hstep |]. split.
  - destruct Hstep as [-> | (b & g & o & _ & _ & _ & ->)].
    + exists []. symmetry. apply app_nil_r.
    + apply H.preserves_prefix.
  - assert (Hs : J.join_sound is_reply w').
    { subst w' w. apply J.join_sound_step, J.join_sound_reached. }
    unfold turn_log, log_of. rewrite map_map. cbn.
    apply nodup_map_filter, keys_unique, Hs.
Qed.

End Log.
