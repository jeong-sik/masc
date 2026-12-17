(** The append settles facts before calling the turn's publication hook.
    [link] projects the runtime and dated path of the actual appended row.
    It does not uniquely identify a row within that file. *)
From Stdlib Require Import List Bool PeanoNat.
From MascTurnFsm Require TurnFsmLaws.
From MascRowFacts Require RowFactsLaws.
Import ListNotations.
Module D := RowFactsLaws.
Module F := TurnFsmLaws.Finish.

Module Receipt.
Section OneStore.
Context {entry candidate reference : Type}.
Variable link : entry -> reference.
Definition line := option (option entry).
Definition parsed (x : entry) : line := Some (Some x).
Definition select (r : line) held := D.selected_step held r.
Definition store := @D.state line (option entry).

(** For an append to an earlier day, the guard compares against the
    file containing the newest selected JSON. If no later selected row
    exists, the physical suffix can still contain malformed lines. *)
Definition update older (seen : nat) (x : entry) : @D.update line :=
  if D.may_follow older false false then D.Append seen (parsed x) else D.Invalidate.
Definition cell_after (s : store) seen older x :=
  D.publish select (D.epoch s) (D.cell s) (update older seen x).
Definition read disk (held : D.slot (option entry)) :=
  match held with D.Filled v => v | D.Unfilled => D.latest disk end.

Theorem reader_agrees disk (s : store) :
  D.reached D.latest select disk s -> D.pending s = [] ->
  read (D.rows s) (D.cell s) = D.latest (D.rows s).
Proof.
  intros Trace Quiet. pose proof (@D.all_selected_reads entry disk s Trace Quiet) as Good.
  unfold read. destruct (D.cell s) eqn:E; [reflexivity|]. now apply Good.
Qed.

(** The value a successful read would get at callback entry is a
    ghost observation. The hook itself performs no file reads. *)
Definition callback (visible : store) x (active : option candidate)
    (tail : list (F.notice candidate reference)) :=
  (read (D.rows visible) (D.cell visible),
   F.follow (Some (F.Driver active)) (F.Publish (link x) :: tail)).

(** The serialized change has no other writers waiting for settlement.
    The day's position supplies [disk]. The callback can run once the
    settlement for this change is done. *)
Definition committed (s : store) disk seen older x active tail :=
  let landed := D.landed s disk (update older seen x) in
  let next := D.moved landed (cell_after s seen older x) [] (D.readers s) in
  (next, callback next x active tail).

Theorem settled_before_notification disk (s : store) seen x active tail :
  D.reached D.latest select disk s -> D.pending s = [] -> seen <= D.epoch s ->
  In F.Close tail ->
  let '(next, (at_entry, finish)) :=
    committed s (D.rows s ++ [parsed x]) seen false x active tail in
  D.reached D.latest select disk next /\
  at_entry = Some x /\
  finish = (None, [F.Recorded (link x)]) /\
  (forall ticket rest, fst ticket <= D.epoch s ->
     D.finish_read next ticket rest = D.with_reads next rest).
Proof.
  intros Trace Quiet Before Close. unfold committed, callback. cbv zeta.
  set (after := D.landed s (D.rows s ++ [parsed x]) _).
  assert (Landed : D.reached D.latest select disk after).
  { eapply D.Next; [exact Trace|]. apply D.Write. exact Before. }
  assert (Settled : D.reached D.latest select disk
    (D.moved after (cell_after s seen false x) [] (D.readers s))).
  { eapply D.Next; [exact Landed|].
    apply (@D.Settle line (option entry) D.latest select after (D.Append seen (parsed x)) []).
    unfold after. simpl. rewrite Quiet. constructor. }
  split; [exact Settled|]. split.
  - pose proof (reader_agrees disk _ Settled eq_refl) as Read.
    change (read (D.rows after) (cell_after s seen false x) = D.latest (D.rows after)) in Read.
    change (read (D.rows after) (cell_after s seen false x) = Some x).
    rewrite Read. apply D.selected_is_last with (tail := []); constructor.
  - split; [apply F.confirmed; assumption|].
    intros ticket rest Old. apply D.stale_fill_cannot_overwrite.
    simpl. now apply Nat.lt_succ_r.
Qed.

(** A cached selection from a newer day makes an older insertion an
    opaque disk change. The callback still has evidence for this turn.
    A successful reread must consult the files in day order. *)
Theorem earlier_day disk (s : store) seen x active tail prefix between newer later :
  D.reached D.latest select disk s -> D.pending s = [] ->
  D.rows s = (prefix ++ between) ++ parsed newer :: later ->
  Forall (fun r => forall y, r <> parsed y) later ->
  In F.Close tail ->
  let reordered := (prefix ++ parsed x :: between) ++ parsed newer :: later in
  let '(next, (at_entry, finish)) := committed s reordered seen true x active tail in
  D.reached D.latest select disk next /\
  D.cell next = D.Unfilled /\ at_entry = read (D.rows s) (D.cell s) /\
  at_entry = Some newer /\ finish = (None, [F.Recorded (link x)]) /\
  (forall ticket rest, fst ticket <= D.epoch s ->
     D.finish_read next ticket rest = D.with_reads next rest).
Proof.
  intros Trace Quiet Order Last Close. unfold committed, callback. cbv zeta.
  set (reordered := (prefix ++ parsed x :: between) ++ parsed newer :: later).
  set (changed := D.landed s reordered _).
  assert (Changed : D.reached D.latest select disk changed).
  { eapply D.Next; [exact Trace|]. apply D.Change. }
  split.
  - eapply D.Next; [exact Changed|].
    apply (@D.Settle line (option entry) D.latest select changed D.Invalidate []).
    unfold changed. simpl. rewrite Quiet. constructor.
  - assert (Newest : D.latest reordered = Some newer).
    { apply D.selected_is_last, Last. }
    split; [reflexivity|]. split.
    + rewrite (reader_agrees _ _ Trace Quiet), Order.
      change (D.latest reordered = D.latest ((prefix ++ between) ++ parsed newer :: later)). rewrite Newest. symmetry.
      apply D.selected_is_last, Last.
    + split; [exact Newest|]. split; [apply F.confirmed; assumption|].
      intros ticket rest Old. apply D.stale_fill_cannot_overwrite.
      simpl. now apply Nat.lt_succ_r.
Qed.

Theorem warmed seen older x (s : store) v :
  D.cell s = D.Filled v ->
  (cell_after s seen older x = D.Filled (Some x) <->
   seen = D.epoch s /\ older = false).
Proof.
  intro Warm. unfold cell_after, update, D.publish, D.may_follow. rewrite Warm.
  destruct older; simpl; [intuition discriminate|].
  destruct (Nat.eqb_spec seen (D.epoch s)); simpl; intuition congruence.
Qed.
End OneStore.

Section TwoDays.
Definition first_day : line := @parsed bool false.
Definition second_day : line := @parsed bool true.
Definition store_today : @store bool :=
  D.State [second_day] 1 (D.Filled (Some true)) [] [].

(** Same timestamp order as two day files. The delayed attempt cannot
    rename the run that committed the older file. If the guard were
    removed, a warm read would incorrectly follow this insertion. *)
Theorem crossover :
  let tail := [F.Attempt true; F.Close; F.Close] in
  let written := [first_day;second_day] in
  let '(_, (at_entry, finish)) := committed (fun x => x) store_today written 1 true false None tail in
  finish = (None, [F.Recorded false]) /\
  at_entry = Some true /\
  read written (cell_after store_today 1 false false) = Some false.
Proof. repeat split; reflexivity. Qed.

(** Reversing the settle and callback keeps the same link but exposes a
    stale selection to someone woken by the callback. *)
Theorem premature_callback :
  let rows := [second_day;first_day] in
  let landed := D.landed store_today rows (D.Append 1 first_day) in
  let tail := [@F.Close bool bool] in
  let '(old, early) := callback (fun x => x) landed false None tail in
  let '(_, (current, ordered)) :=
    committed (fun x => x) store_today rows 1 false false None tail in
  early = ordered /\ old <> current.
Proof. split; [reflexivity|discriminate]. Qed.

(** A row landing on disk does not supply a publication hook. The
    previous cached value can remain observable until settlement. *)
Theorem missed_hook :
  let landed := D.landed store_today [second_day;first_day] (D.Append 1 first_day) in
  read (D.rows landed) (D.cell landed) = Some true /\
  D.latest (D.rows landed) = Some false /\
  F.follow (Some (@F.Driver bool bool (Some true))) [F.Close;F.Publish false] =
    (None, [F.Driver (Some true)]).
Proof. repeat split; reflexivity. Qed.
End TwoDays.
End Receipt.

(** Normal return from [Keeper_agent_run_receipt.finalize]. The
    operator disposition enriches only the answer. The same settled
    result supplies manifest status, retirement and the log predicate.
    A save reporting a fault is a separate observation. *)
From MascTurnLog Require TurnLogLaws Composition.
Module Returns.
Module H := MascTurnLog.Composition.Histories.
Module L := TurnLogLaws.
Module S := L.Settlement.

Section Body.
Context {Answer Failure Detail : Type}.
Variable decorate : Answer -> Answer.
Variable failed : Detail -> Failure.

Definition enrich (body : Answer + Failure) :=
  match body with inl a => inl (decorate a) | inr e => inr e end.
Definition result body append := F.settle failed (enrich body) append.
Definition exit body append :=
  if F.succeeded (result body append) then S.Returned_ok else S.Returned_error.

Theorem preserved body : F.succeeded (enrich body) = F.succeeded body.
Proof. destruct body; reflexivity. Qed.

Theorem may_retire_iff body append :
  F.may_retire body (result body append) = true <->
  F.succeeded body = true /\ append = inl tt.
Proof. unfold result. apply F.retirement_iff. symmetry. apply preserved. Qed.

Theorem agrees body append :
  F.succeeded (result body append) = true <->
  F.may_retire body (result body append) = true.
Proof. rewrite may_retire_iff. unfold result. rewrite F.success_iff, preserved. reflexivity. Qed.

Theorem succeeded_iff body append :
  exit body append = S.Returned_ok <-> F.succeeded body = true /\ append = inl tt.
Proof.
  unfold exit. rewrite <- may_retire_iff, <- agrees.
  destruct (F.succeeded _); intuition discriminate.
Qed.

Section Log.
Context {Id : Type} (same : Id -> Id -> bool).
Hypothesis exactly : forall a b, same a b = true <-> a = b.

Definition finish body append admission file gap saves resume seal :=
  H.rows same admission file gap
    (S.ending (exit body append) (H.closing saves resume seal)).

Theorem completed_iff body append admission file gap saves resume seal x :
  In (L.Close x (Some S.Label.Completed))
     (finish body append admission file gap saves resume seal) <->
  admission = Some x /\ file = L.Written (Some x) /\
  (F.succeeded body = true /\ append = inl tt) /\
  (H.closing saves resume seal = None \/ H.closing saves resume seal = Some S.Saved).
Proof.
  unfold finish. rewrite (H.names_own_turn same exactly), S.completed_iff, succeeded_iff.
  reflexivity.
Qed.

Theorem unconfirmed answer detail x gap saves resume seal :
  result (inl answer) (inr detail) = inr (failed detail) /\
  F.may_retire (inl answer) (result (inl answer) (inr detail)) = false /\
  ~ In (L.Close x (Some S.Label.Completed))
    (finish (inl answer) (inr detail) (Some x) (L.Written (Some x)) gap saves resume seal).
Proof. rewrite completed_iff. simpl. intuition discriminate. Qed.


(** An explicit closing attempt records the projection of exactly the
    result returned to the finalizer. The remaining response assembly
    is assumed to return normally on [Stored]. *)
Section Checkpoint.
Context {History : Type}.
Variable reply : option History -> Answer.

Definition written rollover save :=
  @S.checkpoint History Failure rollover save.
Definition returned rollover save : Answer + Failure :=
  match snd (written rollover save) with
  | S.Stored history => inl (reply history)
  | S.Refused failure => inr failure
  end.
Definition mark rollover save := L.Closing_save (fst (written rollover save)).

Theorem save_rejected rollover save x gap seal resume append :
  fst (written rollover save) = S.Failed ->
  exists e,
    save = S.Refused e /\
    result (returned rollover save) append = inr e /\
    F.may_retire (returned rollover save) (result (returned rollover save) append) = false /\
    In (L.Close x (Some S.Label.Save_failed))
      (finish (returned rollover save) append (Some x) (L.Written (Some x)) gap
        (mark rollover save) resume seal).
Proof.
  unfold written. rewrite S.checkpoint_failed. intros [e ->]. exists e.
  unfold finish. rewrite (H.names_own_turn same exactly). repeat split.
Qed.

Theorem stale_confirmation rollover x gap resume seal :
  let body := returned rollover (S.Stored None) in
  result body (inl tt) = inl (decorate (reply None)) /\
  F.may_retire body (result body (inl tt)) = true /\
  In (L.Close x (Some S.Label.Stale_save))
    (finish body (inl tt) (Some x) (L.Written (Some x)) gap
      (mark rollover (S.Stored None)) resume seal).
Proof. unfold finish. cbv zeta. rewrite (H.names_own_turn same exactly). repeat split. Qed.

Theorem with_history rollover h x gap resume seal :
  let save := S.Stored (Some h) in
  let body := returned rollover save in
  let label := if rollover then S.Label.Rolled_over else S.Label.Completed in
  result body (inl tt) = inl (decorate (reply (Some h))) /\
  In (L.Close x (Some label))
    (finish body (inl tt) (Some x) (L.Written (Some x)) gap
      (mark rollover save) resume seal).
Proof.
  unfold finish. cbv zeta. rewrite (H.names_own_turn same exactly).
  destruct rollover; repeat split.
Qed.
End Checkpoint.

(** This combines a committed, newest row with its publication, one
    finish, and the log writer. [encode] and [link] refer to this turn.
    The callback observation is at entry. Other writes may follow it.
    This case compares an ordinary saved answer and an error before
    any save. The explicit save faults are covered above. *)
Theorem committed_return {entry candidate reference : Type}
    (link : entry -> reference) (encode : Answer + Failure -> entry)
    disk (s : @Receipt.store entry) seen body
    (active : option candidate) (tail : list (F.notice candidate reference))
    (x : @H.stamp Id) gap :
  D.reached D.latest Receipt.select disk s -> D.pending s = [] -> seen <= D.epoch s ->
  In F.Close tail ->
  let e := encode body in
  let '(_, (observed, recorded)) :=
    Receipt.committed link s (D.rows s ++ [Receipt.parsed e]) seen false e active tail in
  observed = Some e /\ recorded = (None, [F.Recorded (link e)]) /\
  result body (inl tt) = enrich body /\
  (F.may_retire body (result body (inl tt)) = true <-> F.succeeded body = true) /\
  In (L.Close x (Some (if F.succeeded body then S.Label.Completed else S.Label.Errored)))
     (finish body (inl tt) (Some x) (L.Written (Some x)) gap
        (if F.succeeded body then L.Closing_save S.Saved else L.Nothing_saved)
        false (fun _ => None)).
Proof.
  intros Trace Quiet Before Close.
  pose proof (Receipt.settled_before_notification link disk s seen (encode body)
                active tail Trace Quiet Before Close) as Published.
  cbv zeta.
  destruct (Receipt.committed link s _ seen false (encode body) active tail)
    as [next [at_entry finish_row]].
  destruct Published as [_ [Visible [Recorded _]]].
  split; [assumption|]. split; [assumption|].
  unfold finish. rewrite (H.names_own_turn same exactly).
  destruct body; simpl; intuition congruence.
Qed.
End Log.
End Body.
End Returns.
