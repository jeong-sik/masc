(** A background startup worker publishes either a success or an error.
    Event membership and batch identity are taken from one immutable
    observation. A failed CAS discards the computed product and retries
    from a fresh observation. [same] stands for token identity. *)
From Coq Require Import List Bool Arith.
From MascServerStateProduct Require ServerStateProductLaws.
From MascRuntimeConcurrency Require RuntimeConcurrencyLaws.
Import ListNotations.
Module S := ServerStateProductLaws.
Module I := S.Inventory.
Module R := RuntimeConcurrencyLaws.

Module Startup.
Section Tasks.
Context {A : Type}.
Variable eqb : A -> A -> bool.
Variable exact : forall x y, eqb x y = true <-> x = y.

Definition has (tasks : list A) := match tasks with [] => false | _ => true end.

(** The startup observer uses only Booting/NotReady and Serving/Ready.
    Serving with pending tasks or a recorded error is still state_ready.
    Error strings are projected to their presence. *)
Definition core (ready : bool) tasks failed :=
  S.mk_product_core (if ready then S.Lp_serving else S.Lp_booting) (has tasks)
    (if ready then S.Rp_ready else S.Rp_not_ready) failed.

Definition phase ready tasks failed :=
  S.derive_startup_phase (core ready tasks failed).

Definition active same name tasks := same && I.outstanding eqb name tasks.
Definition deliver (same ready : bool) name failed_now (tasks : list A) failed :=
  let observed := core ready tasks failed in
  match R.settle_slot (active same name tasks) (@R.Published bool unit failed_now) with
  | R.Preserve | R.Evict => (observed,tasks)
  | R.Install error =>
      let remaining := I.remove eqb name tasks in
      match S.step_lazy_core observed (has remaining) with
      | S.Csr_err _ => (observed,tasks)
      | S.Csr_ok next =>
         (S.mk_product_core (S.pc_lifecycle next) (S.pc_has_pending next)
             (S.pc_readiness next) (error || S.pc_has_error next), remaining)
      end
  end.

Theorem accepted_iff same name tasks :
  active same name tasks = true <-> same = true /\ In name tasks.
Proof. unfold active. rewrite andb_true_iff, I.outstanding_iff by exact exact. tauto. Qed.

Theorem delivered same ready name err tasks failed :
  deliver same ready name err tasks failed =
  if active same name tasks then
    (core ready (I.remove eqb name tasks) (err || failed), I.remove eqb name tasks)
  else (core ready tasks failed, tasks).
Proof.
  unfold deliver. destruct (active same name tasks); [|reflexivity].
  destruct ready, (I.remove eqb name tasks); reflexivity.
Qed.

Theorem no_stale_publication same ready name err tasks failed :
  same = false \/ ~ In name tasks ->
  deliver same ready name err tasks failed = (core ready tasks failed,tasks).
Proof.
  rewrite delivered. destruct (active same name tasks) eqn:Accept; [|auto].
  apply accepted_iff in Accept. intuition congruence.
Qed.

Theorem once ready name err tasks failed :
  let '(product, remaining) := deliver true ready name err tasks failed in
  forall again, deliver true ready name again remaining (S.pc_has_error product) =
                (product,remaining).
Proof.
  rewrite delivered. destruct (active true name tasks) eqn:Member; intro again.
  - rewrite delivered. unfold active. rewrite I.consume_once by exact exact. reflexivity.
  - rewrite delivered, Member. reflexivity.
Qed.

Theorem remaining_iff same ready name err tasks failed other :
  In other (snd (deliver same ready name err tasks failed)) <->
  In other tasks /\ (same = false \/ name <> other).
Proof.
  rewrite delivered. destruct (active same name tasks) eqn:Member.
  - apply accepted_iff in Member. destruct Member as [-> _]. simpl.
    rewrite I.remove_iff by exact exact. intuition discriminate.
  - simpl. destruct same; [|tauto].
    split; [|tauto]. intro Present. split; [assumption|right].
    intro Eq. subst. assert (active true other tasks = true) by (apply accepted_iff; auto).
    congruence.
Qed.

Theorem preserves_product same ready name err tasks failed :
  let '(p, remaining) := deliver same ready name err tasks failed in
    S.product_invariants_ok p = true /\
    S.pc_readiness p = S.pc_readiness (core ready tasks failed) /\
    S.pc_has_pending p = has remaining /\
    (failed = true -> S.pc_has_error p = true).
Proof.
  rewrite delivered. destruct (active same name tasks).
  - destruct (I.remove eqb name tasks), ready, err, failed; simpl; intuition discriminate.
  - destruct tasks, ready, failed; simpl; intuition discriminate.
Qed.

Theorem phase_after_last ready name err failed :
  S.derive_startup_phase (fst (deliver true ready name err [name] failed)) =
    if ready then if err || failed then S.Sp_degraded else S.Sp_ready
    else S.Sp_blocking.
Proof.
  rewrite delivered. assert (Equal : eqb name name = true) by (apply exact; auto).
  unfold active, I.outstanding, I.remove. simpl. rewrite Equal.
  destruct ready, err, failed; reflexivity.
Qed.

Theorem readiness_commutes same name err tasks failed :
  let '(boot, remaining) := deliver same false name err tasks failed in
  S.step_lifecycle_core boot S.Le_boot_complete =
    S.Csr_ok (S.mk_product_core S.Lp_serving (has remaining) S.Rp_not_ready
                 (S.pc_has_error boot)) /\
  S.step_readiness_core
    (S.mk_product_core S.Lp_serving (has remaining) S.Rp_not_ready (S.pc_has_error boot))
    S.Re_set_ready =
    S.Csr_ok (fst (deliver same true name err tasks failed)).
Proof.
  rewrite !delivered. destruct (active same name tasks).
  - destruct (I.remove eqb name tasks); split; reflexivity.
  - destruct tasks; split; reflexivity.
Qed.

(** Any finite prefix of concurrent deliveries, ordered by successful
    CAS or by the read that rejected the delivery. Re-registering work
    or resetting startup begins a new batch. Entries from older batches
    are still allowed to appear in this prefix with [same = false]. *)
Definition report := (bool * A * bool)%type.
Fixpoint play (log : list report) ready tasks failed :=
  match log with
  | [] => (core ready tasks failed, tasks)
  | (same, name, err) :: tail =>
    let '(p, remaining) := deliver same ready name err tasks failed in
    play tail ready remaining (S.pc_has_error p)
  end.

Definition observed name (log : list report) :=
  exists err, In (true,name,err) log.

Theorem accounting log ready tasks failed x :
  In x (snd (play log ready tasks failed)) <->
  In x tasks /\ ~ observed x log.
Proof.
  revert tasks failed. induction log as [|[[same name] err] tail IH]; intros tasks failed.
  - unfold observed. simpl. firstorder.
  - cbn [play].
    pose proof (remaining_iff same ready name err tasks failed x) as Left.
    destruct (deliver same ready name err tasks failed) as [p remaining].
    cbn [snd] in Left. rewrite IH, Left.
    assert (Seen : observed x ((same,name,err)::tail) <->
       (same = true /\ name = x) \/ observed x tail).
    { unfold observed. simpl. split.
      - intros [e [H | H]]; [inversion H; auto |right; exists e; auto].
      - intros [[-> ->] | [e H]]; [exists err|exists e]; auto. }
    rewrite Seen. destruct same; intuition congruence.
Qed.

Theorem canonical log ready tasks failed :
  let '(p, remaining) := play log ready tasks failed in
  p = core ready remaining (S.pc_has_error p) /\
  (failed = true -> S.pc_has_error p = true).
Proof.
  revert tasks failed. induction log as [|[[same name] err] tail IH]; intros tasks failed.
  - simpl. auto.
  - cbn [play]. pose proof (preserves_product same ready name err tasks failed) as Step.
    destruct (deliver same ready name err tasks failed) as [p remaining].
    specialize (IH remaining (S.pc_has_error p)).
    destruct (play tail ready remaining (S.pc_has_error p)). tauto.
Qed.

Theorem barrier_exact log ready tasks failed :
  S.pc_has_pending (fst (play log ready tasks failed)) = false <->
  forall name, In name tasks -> observed name log.
Proof.
  assert (dec : forall x, observed x log \/ ~ observed x log).
  { intro x. induction log as [|[[same name] err] tail IH].
    - right. intros [e H]. inversion H.
    - destruct IH as [[e H] | No].
      + left. exists e. right. assumption.
      + destruct same, (eqb name x) eqn:Equal.
        * apply exact in Equal. subst. left. exists err. left. reflexivity.
        * right. intros [e [H|H]].
          -- inversion H; subst. rewrite (proj2 (exact x x) eq_refl) in Equal. discriminate.
          -- apply No. exists e. auto.
        * right. intros [e [H|H]]; [discriminate|apply No; exists e; auto].
        * right. intros [e [H|H]]; [discriminate|apply No; exists e; auto]. }
  pose proof (canonical log ready tasks failed) as Form.
  pose proof (accounting log ready tasks failed) as Count.
  destruct (play log ready tasks failed) as [p remaining].
  cbn [fst]. destruct Form as [Form _]. rewrite Form. cbn [S.pc_has_pending].
  split.
  - intros Empty x Member. destruct (dec x) as [Yes|No]; [assumption|].
    specialize (Count x). cbn [snd] in Count.
    destruct remaining; [simpl in Count; tauto | discriminate].
  - intro Complete. destruct remaining as [|x xs]; [reflexivity|].
    specialize (Count x). cbn [snd] in Count.
    destruct (proj1 Count (or_introl eq_refl)) as [Member Missing].
    contradiction (Missing (Complete x Member)).
Qed.

Theorem readiness_barrier log tasks failed :
  let result := fst (play log true tasks failed) in
  S.derive_startup_phase result = S.Sp_ready <->
  (forall name, In name tasks -> observed name log) /\ S.pc_has_error result = false.
Proof.
  cbn zeta. rewrite <- barrier_exact with (ready:=true) (failed:=failed).
  pose proof (canonical log true tasks failed) as Form.
  destruct (play log true tasks failed) as [p remaining].
  destruct Form as [Form _]. cbn [fst]. rewrite Form.
  destruct (S.pc_has_error p), remaining; simpl; intuition discriminate.
Qed.
End Tasks.

(** A release selected only by name would declare a new boot ready.
    A stale failure could also mark that same boot degraded. *)
Theorem reused_name_control :
  let complete same err :=
    S.derive_startup_phase (fst (deliver Nat.eqb same true 1 err [1] false)) in
  complete false false = S.Sp_lazy /\ complete false true = S.Sp_lazy /\
  complete true false = S.Sp_ready /\ complete true true = S.Sp_degraded.
Proof. repeat split; reflexivity. Qed.
End Startup.
