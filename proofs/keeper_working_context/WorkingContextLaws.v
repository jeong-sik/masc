(** Read-only model projection from a committed working-context snapshot.
    The adapter rechecks each raw source against its current authority. The
    text of a pocket can depend on every source it ever summarized. A
    partial retraction therefore makes that text unusable until rewritten. *)
From Stdlib Require Import List Bool.
Import ListNotations.

Section Projection.
Context {key : Type}.

Definition visible (complete : bool) (readable : key -> bool) (members : list key) :=
  match members with
  | [] => false
  | _ :: _ => complete && forallb readable members
  end.

Theorem visible_iff complete readable members :
  visible complete readable members = true <->
  members <> [] /\ complete = true /\
  (forall k, In k members -> readable k = true).
Proof.
  destruct members as [|k ks].
  - simpl. intuition congruence.
  - unfold visible. rewrite andb_true_iff, forallb_forall.
    intuition congruence.
Qed.

Theorem no_partial_text readable members :
  visible false readable members = false.
Proof. destruct members; reflexivity. Qed.

Theorem denied_member complete readable members k :
  In k members -> readable k = false -> visible complete readable members = false.
Proof.
  intros Present Denied.
  destruct (visible complete readable members) eqn:V; [|reflexivity].
  apply visible_iff in V as (_ & _ & All). specialize (All k Present).
  congruence.
Qed.

Theorem narrowing complete (before after : key -> bool) members :
  (forall k, after k = true -> before k = true) ->
  visible complete after members = true ->
  visible complete before members = true.
Proof.
  rewrite !visible_iff. intros F (NE & C & All). repeat split; auto.
Qed.

(** A pass may have been shown more than it selected. Reconsider only
    references still live AND in the readable stored sources, but now
    missing from every readable pocket. This condition also applies to a
    previously observed version where authorization changed after commit. *)
Definition uncovered (known covered : key -> bool) (live : list key) :=
  existsb (fun k => known k && negb (covered k)) live.

Definition needed (changed reconsider : bool)
    (known covered : key -> bool) (live : list key) :=
  changed || reconsider || uncovered known covered live.

Theorem needed_iff changed reconsider known covered live :
  needed changed reconsider known covered live = true <->
    changed = true \/ reconsider = true \/
    exists k, In k live /\ known k = true /\ covered k = false.
Proof.
  unfold needed, uncovered. rewrite !orb_true_iff, existsb_exists.
  setoid_rewrite andb_true_iff. setoid_rewrite negb_true_iff. tauto.
Qed.

Theorem skip_preserves_coverage changed reconsider known covered live :
  needed changed reconsider known covered live = false ->
  forall k, In k live -> known k = true -> covered k = true.
Proof.
  intros Skip k Live Known.
  destruct (covered k) eqn:C; [reflexivity|].
  assert (N : needed changed reconsider known covered live = true).
  { apply needed_iff. right; right. exists k. auto. }
  congruence.
Qed.

Theorem no_repeat known covered live :
  (forall k, In k live -> known k = true -> covered k = true) ->
  needed false false known covered live = false.
Proof.
  intros Total. destruct (needed false false known covered live) eqn:N; [|reflexivity].
  apply needed_iff in N as [E|[E|(k & Live & Known & Gap)]]; try discriminate.
  specialize (Total k Live Known). congruence.
Qed.

Theorem no_retired_only_retry known covered live :
  (forall k, In k live -> known k = false) ->
  needed false false known covered live = false.
Proof.
  intros H. apply no_repeat. intros k L K. specialize (H k L). congruence.
Qed.

Section Snapshot.
Context {pocket : Type}.
Variable complete : pocket -> bool.
Variable members : pocket -> list key.
Variable readable : key -> bool.
Variable stored : list pocket.
Definition shown :=
  filter (fun p => visible (complete p) readable (members p)) stored.

Theorem shown_member_safe p k :
  In p shown -> In k (members p) -> readable k = true /\ complete p = true.
Proof.
  unfold shown. rewrite filter_In, visible_iff.
  intros (_ & _ & C & All) Member. auto.
Qed.

(** A stored partition gives each key a single pocket. No assumption is
    made about other sources or other pockets. *)
Theorem mixed_needs_pass (known covered : key -> bool) live p lost kept :
  In p stored -> In lost (members p) -> readable lost = false ->
  In kept (members p) -> known kept = true -> In kept live ->
  (forall q, In q stored -> In kept (members q) -> q = p) ->
  (covered kept = true -> exists q, In q shown /\ In kept (members q)) ->
  forall changed reconsider, needed changed reconsider known covered live = true.
Proof.
  intros _ Lost Denied _ Known Live Unique Index changed reconsider.
  apply needed_iff. right; right. exists kept. repeat split; auto.
  destruct (covered kept) eqn:Gap; [|reflexivity].
  destruct (Index eq_refl) as (q & Visible & Has).
  assert (Member : In q stored) by (apply filter_In in Visible; tauto).
  specialize (Unique q Member Has). subst q.
  pose proof (shown_member_safe p lost Visible Lost) as [Allowed _]. congruence.
Qed.

Theorem rebuilt_quiet (known covered : key -> bool) live :
  (forall k, In k live -> known k = true ->
   exists p, In p stored /\ In k (members p) /\ complete p = true /\
             forall m, In m (members p) -> readable m = true) ->
  (forall p k, In p shown -> In k (members p) -> covered k = true) ->
  needed false false known covered live = false.
Proof.
  intros Rebuilt Indexed. apply no_repeat. intros k Live Known.
  destruct (Rebuilt k Live Known) as (p & Stored & Member & Ready & Safe).
  apply (Indexed p k); [|exact Member].
  unfold shown. apply filter_In. split; [assumption|].
  apply visible_iff. repeat split; auto.
  intros Empty. rewrite Empty in Member. contradiction.
Qed.

End Snapshot.
End Projection.
