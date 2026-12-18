(** Which group a Keeper write stores, and why the group lock keeps it real.

    A Keeper file names its group in [keeper.group]. A group exists while its
    file [<config_root>/groups/<id>.toml] does. [edit] is what one write does
    to the field. [keeper_up_edit] and [declaration_edit] pick it, and
    [group_to_check] names the group file the write must find first.

    The protocol part follows writes, group deletes, Keeper removals, group
    saves and startup recovery through any interleaving. A keeper_up whose
    publication and rollback both fail leaves a journal, and startup recovery
    later writes the journal's before-image back without the group lock.
    When every write and every delete holds the one group config lock from
    its check through its own write, and a delete also refuses while a
    journal is pending, no Keeper is left naming a group with no file. A
    write or a delete that checks outside the lock can leave one, and so can
    a delete that does not look at a pending journal.

    Each write here reads and writes its Keeper's field in one step. In the
    server, every writer of a Keeper file's contents holds that file's
    manifest lock from its read through its write, so no other such writer
    lands in between (L9).

    The lock part shows that the order in which these writers take the four
    ranked locks admits no wait cycle among those locks. It also shows that
    the writers of a Keeper file's contents take the manifest lock, which
    the dashboard config patch did not before (B5). *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** * The decision *)

Inductive edit (G : Type) := Keep | Store (g : G) | Clear.
Arguments Keep {G}.
Arguments Store {G} g.
Arguments Clear {G}.

(** keeper_up. [named] says the call sets the group field. [created] says
    the Keeper file was missing under the Keeper manifest lock, so the call
    writes the whole file, with the profile's group when it names none. *)
Definition keeper_up_edit {G : Type} (named created : bool)
    (requested profile : option G) : edit G :=
  if named
  then match requested with Some g => Store g | None => Clear end
  else if created
  then match profile with Some g => Store g | None => Clear end
  else Keep.

(** A declaration commit writes the whole file. *)
Definition declaration_edit {G : Type} (declared : option G) : edit G :=
  match declared with Some g => Store g | None => Clear end.

(** The group file the write must find under the lock. *)
Definition group_to_check {G : Type} (e : edit G) : option G :=
  match e with Keep => None | Store g => Some g | Clear => None end.

(** The field after the write. *)
Definition result {G : Type} (e : edit G) (old : option G) : option G :=
  match e with Keep => old | Store g => Some g | Clear => None end.

(** L1. A write leaves no group in the field that it did not check, except
    the one that was already there. *)
Theorem stored_group_was_checked_or_kept {G : Type} (e : edit G) old g :
  result e old = Some g ->
  group_to_check e = Some g \/ (e = Keep /\ old = Some g).
Proof.
  destruct e as [| g' |]; simpl; intros H.
  - right; split; [reflexivity | exact H].
  - left; exact H.
  - discriminate H.
Qed.

(** L2. keeper_up checks the group it names. A create that names none checks
    the profile's group, because that is the group it writes. *)
Theorem keeper_up_checks_what_it_stores {G : Type} named created
    (requested profile : option G) :
  group_to_check (keeper_up_edit named created requested profile)
  = (if named then requested else if created then profile else None).
Proof. destruct named, created, requested, profile; reflexivity. Qed.

(** L3. An update that does not name the group keeps the field as it is. *)
Theorem keeper_up_update_keeps_the_group {G : Type}
    (requested profile old : option G) :
  result (keeper_up_edit false false requested profile) old = old.
Proof. reflexivity. Qed.

(** L4. A declaration checks the group it declares and stores exactly it. *)
Theorem declaration_checks_what_it_stores {G : Type} (declared old : option G) :
  group_to_check (declaration_edit declared) = declared /\
  result (declaration_edit declared) old = declared.
Proof. destruct declared; split; reflexivity. Qed.

(** * The protocol *)

(** Keepers and groups are numbered. Process [i] runs [fst (prog i)] once,
    under the group lock when [snd (prog i)] is [true]. A delete's flag says
    whether it refuses while a journal is pending. *)
Inductive op := Write (k : nat) (e : edit nat) | Delete (g : nat) (sees_journal : bool).

Inductive stage := Start | Holding | Passed | Finished.

(** [journal] is the pending journal, if any: the Keeper it covers and the
    group its before-image names. *)
Record world := mk {
  files : nat -> bool;
  member : nat -> option nat;
  owner : option nat;
  stage_of : nat -> stage;
  journal : option (nat * option nat)
}.

(** Every Keeper names a group that has a file, or no group. *)
Definition safe (w : world) : Prop :=
  forall k g, member w k = Some g -> files w g = true.

(** The group a pending journal would write back has a file. *)
Definition backed (w : world) : Prop :=
  forall k g, journal w = Some (k, Some g) -> files w g = true.

Definition holds (w : world) (o : op) : Prop :=
  match o with
  | Write _ e =>
      match group_to_check e with Some g => files w g = true | None => True end
  | Delete g sees =>
      (forall k, member w k <> Some g) /\ (if sees then journal w = None else True)
  end.

Definition set_stage (s : nat -> stage) (i : nat) (x : stage) : nat -> stage :=
  fun j => if Nat.eqb j i then x else s j.
Definition set_member (m : nat -> option nat) (k : nat) (x : option nat)
    : nat -> option nat :=
  fun j => if Nat.eqb j k then x else m j.
Definition set_file (f : nat -> bool) (g : nat) (x : bool) : nat -> bool :=
  fun j => if Nat.eqb j g then x else f j.

Definition act_files (w : world) (o : op) : nat -> bool :=
  match o with Write _ _ => files w | Delete g _ => set_file (files w) g false end.
Definition act_member (w : world) (o : op) : nat -> option nat :=
  match o with
  | Write k e => set_member (member w) k (result e (member w k))
  | Delete _ _ => member w
  end.

(** A Keeper removal clears a field and a group save adds a file. The model
    runs both without the group lock. A save holds it in the server, but
    adding a file never breaks [safe], so leaving the lock out here only
    admits more interleavings. [Act_stuck] is a locked write whose
    publication and rollback both fail: the write stands, and a journal
    keeps the field's old value. [Recover] is startup recovery. It writes
    that value back and clears the journal, without the group lock. *)
Inductive step (prog : nat -> op * bool) : world -> world -> Prop :=
| Acquire w i :
    snd (prog i) = true -> stage_of w i = Start -> owner w = None ->
    step prog w (mk (files w) (member w) (Some i) (set_stage (stage_of w) i Holding)
                    (journal w))
| Check_locked w i :
    stage_of w i = Holding -> holds w (fst (prog i)) ->
    step prog w (mk (files w) (member w) (owner w) (set_stage (stage_of w) i Passed)
                    (journal w))
| Refuse_locked w i :
    stage_of w i = Holding -> ~ holds w (fst (prog i)) ->
    step prog w (mk (files w) (member w) None (set_stage (stage_of w) i Finished)
                    (journal w))
| Act_locked w i :
    snd (prog i) = true -> stage_of w i = Passed ->
    step prog w (mk (act_files w (fst (prog i))) (act_member w (fst (prog i)))
                    None (set_stage (stage_of w) i Finished) (journal w))
| Act_stuck w i k e :
    snd (prog i) = true -> stage_of w i = Passed -> fst (prog i) = Write k e ->
    step prog w (mk (files w) (set_member (member w) k (result e (member w k)))
                    None (set_stage (stage_of w) i Finished) (Some (k, member w k)))
| Check_free w i :
    snd (prog i) = false -> stage_of w i = Start -> holds w (fst (prog i)) ->
    step prog w (mk (files w) (member w) (owner w) (set_stage (stage_of w) i Passed)
                    (journal w))
| Act_free w i :
    snd (prog i) = false -> stage_of w i = Passed ->
    step prog w (mk (act_files w (fst (prog i))) (act_member w (fst (prog i)))
                    (owner w) (set_stage (stage_of w) i Finished) (journal w))
| Remove_keeper w k :
    step prog w (mk (files w) (set_member (member w) k None) (owner w) (stage_of w)
                    (journal w))
| Save_group w g :
    step prog w (mk (set_file (files w) g true) (member w) (owner w) (stage_of w)
                    (journal w))
| Recover w k before :
    journal w = Some (k, before) ->
    step prog w (mk (files w) (set_member (member w) k before) (owner w) (stage_of w)
                    None).

Inductive reach (prog : nat -> op * bool) (w0 : world) : world -> Prop :=
| Here : reach prog w0 w0
| Next w w' : reach prog w0 w -> step prog w w' -> reach prog w0 w'.

Lemma set_stage_at s i x : set_stage s i x i = x.
Proof. unfold set_stage; rewrite Nat.eqb_refl; reflexivity. Qed.

Lemma set_stage_away s i j x : j <> i -> set_stage s i x j = s j.
Proof. intros H; unfold set_stage; destruct (Nat.eqb_spec j i); congruence. Qed.

(** While a process holds the lock or has passed its check, it owns the lock,
    and a passed check still holds. *)
Definition good (prog : nat -> op * bool) (w : world) : Prop :=
  safe w /\ backed w /\
  (forall i, stage_of w i = Holding -> owner w = Some i) /\
  (forall i, stage_of w i = Passed -> owner w = Some i /\ holds w (fst (prog i))).

Lemma holding_or_passed_owns prog w i j :
  good prog w -> owner w = Some i ->
  (stage_of w j = Holding \/ stage_of w j = Passed) -> j = i.
Proof.
  intros [_ [_ [Hh Hp]]] Ho [Hj | Hj].
  - rewrite (Hh j Hj) in Ho; congruence.
  - destruct (Hp j Hj) as [Hj' _]; rewrite Hj' in Ho; congruence.
Qed.

(** A write to Keeper [k]'s field leaves every Keeper on a group with a
    file, when the group it checked has one. *)
Lemma written_field_is_safe w k e :
  safe w ->
  match group_to_check e with Some g => files w g = true | None => True end ->
  forall k' g', set_member (member w) k (result e (member w k)) k' = Some g' ->
  files w g' = true.
Proof.
  intros Hsafe Hholds k' g' Hm. unfold set_member in Hm. revert Hm.
  destruct (Nat.eqb_spec k' k) as [-> | Hne]; intros Hm.
  - destruct (stored_group_was_checked_or_kept e (member w k) g' Hm) as [Hc | [_ Hold]].
    + rewrite Hc in Hholds; exact Hholds.
    + exact (Hsafe k g' Hold).
  - exact (Hsafe k' g' Hm).
Qed.

Lemma stays_good prog w w' :
  (forall i, snd (prog i) = true) ->
  (forall i g b, fst (prog i) = Delete g b -> b = true) ->
  good prog w -> step prog w w' -> good prog w'.
Proof.
  intros Hlocked Hsees Hg Hs.
  pose proof Hg as [Hsafe [Hbacked [Hh Hp]]].
  destruct Hs as [w i Hl Hst Ho | w i Hst Hok | w i Hst Hno | w i Hl Hst
                 | w i k e Hl Hst Eop | w i Hl | w i Hl | w k | w g | w k before Hj];
    unfold good; simpl.
  - (* Acquire *)
    split; [exact Hsafe |]. split; [exact Hbacked |]. split.
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne]; [reflexivity |].
      rewrite (set_stage_away _ _ _ _ Hne) in Hj. rewrite (Hh j Hj) in Ho; discriminate.
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * rewrite set_stage_at in Hj; discriminate.
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj.
        destruct (Hp j Hj) as [Hj' _]; rewrite Hj' in Ho; discriminate.
  - (* Check_locked *)
    split; [exact Hsafe |]. split; [exact Hbacked |]. split.
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * rewrite set_stage_at in Hj; discriminate.
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj; exact (Hh j Hj).
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * split; [exact (Hh i Hst) | exact Hok].
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj; exact (Hp j Hj).
  - (* Refuse_locked *)
    split; [exact Hsafe |]. split; [exact Hbacked |]. split.
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * rewrite set_stage_at in Hj; discriminate.
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj.
        exfalso; apply Hne; exact (holding_or_passed_owns _ _ _ _ Hg (Hh i Hst) (or_introl Hj)).
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * rewrite set_stage_at in Hj; discriminate.
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj.
        exfalso; apply Hne; exact (holding_or_passed_owns _ _ _ _ Hg (Hh i Hst) (or_intror Hj)).
  - (* Act_locked *)
    destruct (Hp i Hst) as [Hown Hholds]. split; [| split; [| split]].
    + destruct (fst (prog i)) as [k e | g b] eqn:Eop; simpl in *.
      * exact (written_field_is_safe w k e Hsafe Hholds).
      * intros k' g' Hm. simpl in Hm |- *. unfold set_file.
        destruct (Nat.eqb_spec g' g) as [-> | Hne].
        -- exfalso; destruct Hholds as [Hnomember _]; exact (Hnomember k' Hm).
        -- exact (Hsafe k' g' Hm).
    + destruct (fst (prog i)) as [k e | g b] eqn:Eop; simpl in *; [exact Hbacked |].
      intros k' g' Hj. simpl in Hj |- *. unfold set_file.
      destruct (Nat.eqb_spec g' g) as [-> | Hne].
      * rewrite (Hsees i g b Eop) in Hholds. simpl in Hholds.
        destruct Hholds as [_ Hnone]. rewrite Hnone in Hj; discriminate Hj.
      * exact (Hbacked k' g' Hj).
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * rewrite set_stage_at in Hj; discriminate.
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj.
        exfalso; apply Hne; exact (holding_or_passed_owns _ _ _ _ Hg Hown (or_introl Hj)).
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * rewrite set_stage_at in Hj; discriminate.
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj.
        exfalso; apply Hne; exact (holding_or_passed_owns _ _ _ _ Hg Hown (or_intror Hj)).
  - (* Act_stuck *)
    destruct (Hp i Hst) as [Hown Hholds]. rewrite Eop in Hholds. simpl in Hholds.
    split; [| split; [| split]].
    + exact (written_field_is_safe w k e Hsafe Hholds).
    + intros k' g' Hj. injection Hj as Hk Hb. exact (Hsafe k g' Hb).
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * rewrite set_stage_at in Hj; discriminate.
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj.
        exfalso; apply Hne; exact (holding_or_passed_owns _ _ _ _ Hg Hown (or_introl Hj)).
    + intros j Hj. destruct (Nat.eq_dec j i) as [-> | Hne].
      * rewrite set_stage_at in Hj; discriminate.
      * rewrite (set_stage_away _ _ _ _ Hne) in Hj.
        exfalso; apply Hne; exact (holding_or_passed_owns _ _ _ _ Hg Hown (or_intror Hj)).
  - (* Check_free *) rewrite Hlocked in Hl; discriminate.
  - (* Act_free *) rewrite Hlocked in Hl; discriminate.
  - (* Remove_keeper *)
    split; [| split; [exact Hbacked | split; [exact Hh |]]].
    + intros k' g' Hm. simpl in Hm. unfold set_member in Hm. revert Hm.
      destruct (Nat.eqb_spec k' k); intros Hm; [discriminate | exact (Hsafe k' g' Hm)].
    + intros j Hj. destruct (Hp j Hj) as [Hown Hholds]. split; [exact Hown |].
      destruct (fst (prog j)) as [k' e | g b]; simpl in *; [exact Hholds |].
      destruct Hholds as [Hnomember Hjournal]. split; [| exact Hjournal].
      intros k' Hm. unfold set_member in Hm. revert Hm.
      destruct (Nat.eqb_spec k' k); intros Hm; [discriminate | exact (Hnomember k' Hm)].
  - (* Save_group *)
    split; [| split; [| split; [exact Hh |]]].
    + intros k' g' Hm. simpl. unfold set_file.
      destruct (Nat.eqb_spec g' g); [reflexivity | exact (Hsafe k' g' Hm)].
    + intros k' g' Hj. simpl. unfold set_file.
      destruct (Nat.eqb_spec g' g); [reflexivity | exact (Hbacked k' g' Hj)].
    + intros j Hj. destruct (Hp j Hj) as [Hown Hholds]. split; [exact Hown |].
      destruct (fst (prog j)) as [k' e | g' b]; simpl in *; [| exact Hholds].
      destruct (group_to_check e) as [g' |]; [| exact I].
      simpl. unfold set_file. destruct (Nat.eqb_spec g' g); [reflexivity | exact Hholds].
  - (* Recover *)
    split; [| split; [| split; [exact Hh |]]].
    + intros k' g' Hm. simpl in Hm. unfold set_member in Hm. revert Hm.
      destruct (Nat.eqb_spec k' k) as [-> | Hne]; intros Hm; simpl in Hm.
      * subst before. exact (Hbacked k g' Hj).
      * exact (Hsafe k' g' Hm).
    + intros k' g' Hn. discriminate Hn.
    + intros j Hj'. destruct (Hp j Hj') as [Hown Hholds]. split; [exact Hown |].
      destruct (fst (prog j)) as [k' e | g b] eqn:Eop; simpl in *; [exact Hholds |].
      rewrite (Hsees j g b Eop) in Hholds. simpl in Hholds.
      destruct Hholds as [_ Hnone]. rewrite Hnone in Hj; discriminate Hj.
Qed.

(** L5. When every write and every delete holds the group lock from its check
    through its write, and every delete refuses while a journal is pending,
    every Keeper keeps naming a group that has a file. *)
Theorem locked_checks_keep_every_group_on_a_file prog w0 w :
  (forall i, snd (prog i) = true) ->
  (forall i g b, fst (prog i) = Delete g b -> b = true) ->
  (forall i, stage_of w0 i = Start) -> safe w0 -> backed w0 ->
  reach prog w0 w -> safe w.
Proof.
  intros Hlocked Hsees Hstart Hsafe Hbacked Hr.
  assert (Hg : good prog w).
  { induction Hr as [| w1 w2 _ IH Hs].
    - split; [exact Hsafe |]. split; [exact Hbacked |]. split.
      + intros i Hi; rewrite Hstart in Hi; discriminate.
      + intros i Hi; rewrite Hstart in Hi; discriminate.
    - exact (stays_good _ _ _ Hlocked Hsees IH Hs). }
  destruct Hg as [Hs _]; exact Hs.
Qed.

Definition one_group : world :=
  mk (fun g => Nat.eqb g 7) (fun _ => None) None (fun _ => Start) None.

(** B1. keeper_up as before this change: it checks the group outside the
    lock, and a delete runs between its check and its write. Breaks L5. *)
Definition keeper_up_outside (i : nat) : op * bool :=
  if Nat.eqb i 0 then (Write 1 (Store 7), false) else (Delete 7 true, true).

Theorem bug_keeper_up_checks_outside_the_lock :
  exists w, reach keeper_up_outside one_group w /\ ~ safe w.
Proof.
  eexists; split.
  - eapply Next. eapply Next. eapply Next. eapply Next. eapply Next.
    apply Here.
    + apply (Check_free _ _ 0); exact eq_refl.
    + apply (Acquire _ _ 1); exact eq_refl.
    + apply (Check_locked _ _ 1); [exact eq_refl |].
      split; [intros k H; simpl in H; discriminate H | exact eq_refl].
    + apply (Act_locked _ _ 1); exact eq_refl.
    + apply (Act_free _ _ 0); exact eq_refl.
  - intros H. specialize (H 1 7 eq_refl). simpl in H. discriminate H.
Qed.

(** B2. A delete as before #60407: it checks for members outside the lock,
    and an assignment runs between its check and its unlink. Breaks L5. *)
Definition delete_outside (i : nat) : op * bool :=
  if Nat.eqb i 0 then (Delete 7 true, false) else (Write 1 (Store 7), true).

Theorem bug_delete_checks_outside_the_lock :
  exists w, reach delete_outside one_group w /\ ~ safe w.
Proof.
  eexists; split.
  - eapply Next. eapply Next. eapply Next. eapply Next. eapply Next.
    apply Here.
    + apply (Check_free _ _ 0); [exact eq_refl | exact eq_refl |].
      split; [intros k H; simpl in H; discriminate H | exact eq_refl].
    + apply (Acquire _ _ 1); exact eq_refl.
    + apply (Check_locked _ _ 1); exact eq_refl.
    + apply (Act_locked _ _ 1); exact eq_refl.
    + apply (Act_free _ _ 0); exact eq_refl.
  - intros H. specialize (H 1 7 eq_refl). simpl in H. discriminate H.
Qed.

(** Keeper 1 in group 7, and a file for group 8 too. *)
Definition two_groups : world :=
  mk (fun g => orb (Nat.eqb g 7) (Nat.eqb g 8))
     (fun k => if Nat.eqb k 1 then Some 7 else None) None (fun _ => Start) None.

(** B4. A delete that holds the lock but does not look at a pending journal.
    A keeper_up moves Keeper 1 from group 7 to group 8, and its publication
    and rollback fail, which leaves a journal naming group 7. The delete
    finds group 7 empty and removes its file. Startup recovery then writes
    group 7 back. Breaks L5. *)
Definition delete_ignoring_the_journal (i : nat) : op * bool :=
  if Nat.eqb i 0 then (Write 1 (Store 8), true) else (Delete 7 false, true).

Theorem bug_delete_ignores_a_pending_journal :
  exists w, reach delete_ignoring_the_journal two_groups w /\ ~ safe w.
Proof.
  eexists; split.
  - eapply Next. eapply Next. eapply Next. eapply Next. eapply Next. eapply Next.
    eapply Next. apply Here.
    + apply (Acquire _ _ 0); exact eq_refl.
    + apply (Check_locked _ _ 0); exact eq_refl.
    + apply (Act_stuck _ _ 0 1 (Store 8)); exact eq_refl.
    + apply (Acquire _ _ 1); exact eq_refl.
    + apply (Check_locked _ _ 1); [exact eq_refl |].
      split; [| exact I].
      intros k H. simpl in H. unfold set_member in H. simpl in H.
      destruct (Nat.eqb k 1); discriminate H.
    + apply (Act_locked _ _ 1); exact eq_refl.
    + apply (Recover _ _ 1 (Some 7)); exact eq_refl.
  - intros H. specialize (H 1 7 eq_refl). simpl in H. discriminate H.
Qed.

(** * The lock order *)

Inductive lock := Intake_fence | Group_config | Keeper_manifest | Runtime_config.

Definition rank (l : lock) : nat :=
  match l with
  | Intake_fence => 0
  | Group_config => 1
  | Keeper_manifest => 2
  | Runtime_config => 3
  end.

(** The writers of Keeper files, group files and [runtime.toml], and the
    ranked locks each takes, in order. Some take other locks as well, outside
    this ranking. Preset restore takes its own lock before these. keeper_up
    publication runs inside the group config, Keeper manifest and runtime
    config locks and takes the Keeper's lifecycle key lock and paused work
    receipt lock there.
    [Declaration_commit] has no server caller yet. [Keeper_patch] is the
    dashboard config patch of a Keeper file, [Keeper_patch_runtime] one that
    also changes the Keeper's runtime assignment, and [Group_patch] one of a
    group file. A patch of [runtime.toml] is a [Runtime_config_write]. *)
Inductive writer :=
| Keeper_create | Keeper_update | Declaration_commit | Group_assignment
| Group_delete | Group_save | Keeper_patch | Keeper_patch_runtime | Group_patch
| Instructions_restore | Keeper_removal | Keeper_purge | Sandbox_setup
| Runtime_config_write | Journal_recovery.

Definition plan (w : writer) : list lock :=
  match w with
  | Keeper_create => [Intake_fence; Group_config; Keeper_manifest; Runtime_config]
  | Keeper_update => [Group_config; Keeper_manifest; Runtime_config]
  | Declaration_commit => [Group_config; Keeper_manifest; Runtime_config]
  | Group_assignment => [Group_config; Keeper_manifest; Runtime_config]
  | Group_delete => [Group_config]
  | Group_save => [Group_config]
  | Keeper_patch => [Group_config; Keeper_manifest]
  | Keeper_patch_runtime => [Group_config; Keeper_manifest; Runtime_config]
  | Group_patch => [Group_config]
  | Instructions_restore => [Keeper_manifest; Runtime_config]
  | Keeper_removal => [Intake_fence; Keeper_manifest; Runtime_config]
  | Keeper_purge => [Keeper_manifest; Runtime_config]
  | Sandbox_setup => [Keeper_manifest]
  | Runtime_config_write => [Runtime_config]
  | Journal_recovery => [Runtime_config]
  end.

Fixpoint ascending (l : list lock) : bool :=
  match l with
  | [] => true
  | x :: t =>
      match t with
      | [] => true
      | y :: _ => Nat.ltb (rank x) (rank y) && ascending t
      end
  end.

(** L6. Every writer takes its locks in rank order. *)
Theorem every_plan_ascends w : ascending (plan w) = true.
Proof. destruct w; reflexivity. Qed.

(** The writers that check a group before they store it, or remove a group
    file. Startup recovery stores a group without a check: it writes a
    before-image back, and L5 keeps that group on a file because a delete
    refuses while the journal is pending. *)
Definition checks_or_deletes_groups (w : writer) : bool :=
  match w with
  | Keeper_create | Keeper_update | Declaration_commit | Group_assignment
  | Group_delete | Keeper_patch | Keeper_patch_runtime => true
  | Group_save | Group_patch | Instructions_restore | Keeper_removal
  | Keeper_purge | Sandbox_setup | Runtime_config_write | Journal_recovery => false
  end.

(** L7. Those writers take the group lock, as L5 needs. *)
Theorem group_writers_take_the_group_lock w :
  checks_or_deletes_groups w = true -> In Group_config (plan w).
Proof. destruct w; simpl; intros H; try discriminate H; auto. Qed.

(** The writers of a Keeper file's contents. Each reads the file, or finds
    it missing, and writes it back with the fields it does not set as it
    read them. Removal and purge delete the file whatever it holds. Startup
    recovery writes recorded bytes back; L5 keeps their group on a file
    through [backed]. *)
Definition rewrites_keeper_files (w : writer) : bool :=
  match w with
  | Keeper_create | Keeper_update | Declaration_commit | Group_assignment
  | Keeper_patch | Keeper_patch_runtime | Instructions_restore
  | Sandbox_setup => true
  | Group_delete | Group_save | Group_patch | Keeper_removal | Keeper_purge
  | Runtime_config_write | Journal_recovery => false
  end.

(** L9. Those writers take the Keeper manifest lock, so none of them lands
    between another one's read and write of the same Keeper file. That is
    why a write in the protocol part reads and writes its field in one
    step. *)
Theorem keeper_rewriters_take_the_manifest_lock w :
  rewrites_keeper_files w = true -> In Keeper_manifest (plan w).
Proof. destruct w; simpl; intros H; try discriminate H; auto 6. Qed.

(** B5. The dashboard config patch of a Keeper file before this change: the
    group lock alone. Preset restore holds only the manifest lock, so such a
    patch could change a Keeper's group between the restore's read and its
    write, and the restore then wrote back the old group after a delete had
    removed that group's file. Breaks L9. *)
Definition keeper_patch_group_lock_only : list lock := [Group_config].

Theorem bug_keeper_patch_without_the_manifest_lock :
  rewrites_keeper_files Keeper_patch = true /\
  ~ In Keeper_manifest keeper_patch_group_lock_only /\
  In Keeper_manifest (plan Instructions_restore) /\
  ~ In Group_config (plan Instructions_restore).
Proof.
  split; [reflexivity |].
  split; [simpl; intros [H | H]; [discriminate H | exact H] |].
  split; [simpl; auto |].
  simpl; intros [H | [H | H]]; [discriminate H | discriminate H | exact H].
Qed.

Lemma ascending_head_below x t m :
  ascending (x :: t) = true -> In m t -> rank x < rank m.
Proof.
  revert x. induction t as [| y t IH]; intros x Ha Hin; [destruct Hin |].
  simpl in Ha. apply andb_prop in Ha as [Hxy Ha]. apply Nat.ltb_lt in Hxy.
  destruct Hin as [-> | Hin]; [exact Hxy |].
  pose proof (IH y Ha Hin). lia.
Qed.

Lemma ascending_tail x t : ascending (x :: t) = true -> ascending t = true.
Proof.
  destruct t as [| y t]; [reflexivity |].
  simpl; intros Ha; apply andb_prop in Ha as [_ Ha]; exact Ha.
Qed.

(** A writer holding the first [n] locks of [p] holds only locks ranked below
    the one it waits for. *)
Lemma held_below_next p n l m :
  ascending p = true -> In l (firstn n p) -> nth_error p n = Some m ->
  rank l < rank m.
Proof.
  revert n. induction p as [| x t IH]; intros n Ha Hin Hn.
  - destruct n; destruct Hin.
  - destruct n as [| n]; [destruct Hin |].
    simpl in Hin, Hn. destruct Hin as [-> | Hin].
    + exact (ascending_head_below _ _ _ Ha (nth_error_In _ _ Hn)).
    + exact (IH n (ascending_tail _ _ Ha) Hin Hn).
Qed.

(** L8. Writer [i] holds the first [n i] locks of [p i] and waits for the
    next one. No loop of writers, each waiting for one of the four ranked
    locks that the next one holds, can close. *)
Theorem no_wait_cycle (p : nat -> list lock) (n : nat -> nat) (k : nat) :
  (forall i, ascending (p i) = true) ->
  p (S k) = p 0 -> n (S k) = n 0 ->
  (forall i, i <= k -> exists l,
      nth_error (p i) (n i) = Some l /\ In l (firstn (n (S i)) (p (S i)))) ->
  False.
Proof.
  intros Hasc Hp Hn Hwait.
  destruct (Hwait 0 (Nat.le_0_l k)) as [l0 [Hl0 _]].
  assert (Hchain : forall j, j <= k -> exists l,
             nth_error (p j) (n j) = Some l /\ rank l0 + j <= rank l).
  { induction j as [| j IH]; intros Hj.
    - exists l0; split; [exact Hl0 | lia].
    - destruct (IH ltac:(lia)) as [lj [Hlj Hr]].
      destruct (Hwait j ltac:(lia)) as [lj' [Hlj' Hheld]].
      rewrite Hlj in Hlj'; injection Hlj' as <-.
      destruct (Hwait (S j) Hj) as [ls [Hls _]].
      exists ls; split; [exact Hls |].
      pose proof (held_below_next _ _ _ _ (Hasc (S j)) Hheld Hls). lia. }
  destruct (Hchain k (le_n k)) as [lk [Hlk Hr]].
  destruct (Hwait k (le_n k)) as [lk' [Hlk' Hheld]].
  rewrite Hlk in Hlk'; injection Hlk' as <-.
  rewrite Hp, Hn in Hheld.
  pose proof (held_below_next _ _ _ _ (Hasc 0) Hheld Hl0). lia.
Qed.

(** B3. An update that took the Keeper manifest lock before the group lock.
    Its lock list is out of rank order, and it and an assignment could each
    wait for a lock the other holds. [plan] has no such list (L6). *)
Definition update_manifest_first : list lock :=
  [Keeper_manifest; Group_config; Runtime_config].

Theorem bug_group_lock_after_the_manifest_lock :
  ascending update_manifest_first = false /\
  nth_error update_manifest_first 1 = Some Group_config /\
  In Group_config (firstn 1 (plan Group_assignment)) /\
  nth_error (plan Group_assignment) 1 = Some Keeper_manifest /\
  In Keeper_manifest (firstn 1 update_manifest_first).
Proof. simpl; repeat split; auto. Qed.
