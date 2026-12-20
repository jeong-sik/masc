(** Project the group scan onto a single admitted, readable Keeper.
    [loaded] names the readable groups in this snapshot. Membership of
    all other Keepers drops out of this Keeper's heard-at addresses. *)
From Stdlib Require Import List Bool.
From MascPatchbayHeardAt Require PatchbayHeardAtLaws.
From MascGroupMembership Require GroupMembershipLaws.
Import ListNotations.
Module H := PatchbayHeardAtLaws.
Module G := GroupMembershipLaws.

Section Snapshot.
Context {Group : Type}.
Variable same : Group -> Group -> bool.
Hypothesis exact : forall a b, same a b = true <-> a = b.

Definition member (stored : option Group) (id : Group) : bool :=
  match stored with
  | None => false
  | Some declared => same declared id
  end.

Definition heard_groups fact loaded stored :=
  match H.heard_decide H.SK_Keeper fact false with
  | H.HS_Source_and_groups =>
      H.Roster.groups (fun id => id) same (member stored) loaded
  | _ => []
  end.

Lemma matching_rows loaded stored wanted :
    In wanted (H.Roster.groups (fun id => id) same (member stored) loaded) <->
    In wanted loaded /\ stored = Some wanted.
Proof.
  induction loaded as [|id rest IH]; [simpl; tauto|].
  cbn [H.Roster.groups].
  destruct (member stored id) eqn:Hmember; cbn [In]; rewrite filter_In, IH.
  - destruct stored as [declared|]; [|discriminate].
    apply (proj1 (exact declared id)) in Hmember. subst declared.
    destruct (same wanted id) eqn:Heq; simpl; intuition congruence.
  - destruct (same wanted id) eqn:Heq; simpl.
    + apply exact in Heq. subst wanted.
      assert (stored <> Some id).
      { intros ->. unfold member in Hmember. rewrite (proj2 (exact id id) eq_refl) in Hmember.
        discriminate. }
      tauto.
    + assert (wanted <> id) by (intro H; apply exact in H; congruence).
      intuition congruence.
Qed.

Theorem group_hears_checked_or_unchanged fact loaded (edit : G.edit Group) old wanted :
    In wanted (heard_groups fact loaded (G.result edit old)) <->
    (fact = H.FK_Turn_closed \/ fact = H.FK_Approval) /\
    In wanted loaded /\
    (G.group_to_check edit = Some wanted \/ (edit = G.Keep /\ old = Some wanted)).
Proof.
  assert (Heq : G.result edit old = Some wanted <->
     G.group_to_check edit = Some wanted \/ (edit = G.Keep /\ old = Some wanted)).
  { split; [apply G.stored_group_was_checked_or_kept |].
    destruct edit; cbn; intuition congruence. }
  unfold heard_groups. destruct fact; cbn [H.heard_decide];
    try rewrite matching_rows, Heq; simpl; intuition congruence.
Qed.

(** Clearing the field cannot inherit the former group or a profile
    default. A Keeper update that omits it preserves precisely the
    previously loaded membership. *)
Theorem clear_never_hears fact loaded created profile old wanted :
    ~ In wanted (heard_groups fact loaded
        (G.result (G.keeper_up_edit true created None profile) old)).
Proof.
  rewrite group_hears_checked_or_unchanged. simpl. intuition congruence.
Qed.

Theorem omitted_update_hears_old fact loaded requested profile old wanted :
    In wanted (heard_groups fact loaded
        (G.result (G.keeper_up_edit false false requested profile) old)) <->
    (fact = H.FK_Turn_closed \/ fact = H.FK_Approval) /\
      In wanted loaded /\ old = Some wanted.
Proof.
  rewrite group_hears_checked_or_unchanged. simpl. intuition congruence.
Qed.

End Snapshot.
