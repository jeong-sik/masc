(** One Task rejection as it travels from the queue through working
    context. [payload] checks the exact Task spelling, producer and reason.
    [submission] compares verification and authority. A missing relation
    and an unreadable one both withhold text. They need not permit the
    same writes. A projection does not acknowledge anything. *)
From Stdlib Require Import List Bool.
From MascTaskLifecycle Require TaskLifecycleLaws.
From MascEventQueueTransition Require EventQueueTransitionLaws Composition.
From MascKeeperWorkingContext Require WorkingContextLaws.
Import ListNotations.

Module T := TaskLifecycleLaws.
Module R := T.Rejection.
Module Q := EventQueueTransitionLaws.VerdictProducer.
Module A := MascEventQueueTransition.Composition.Approval.
Module W := WorkingContextLaws.

Module Readership.
Section Backlog.
Context {row actor : Type}.
Variables target submission payload : row -> bool.
Variable same : actor -> actor -> bool.
Variable producer : actor.

Definition readable valid finite deleted approved owner pending delivered :=
  valid && Q.admissible finite None &&
  match R.recheck (fun _ => true) submission payload
          (T.locate row target (pending ++ delivered))
          (T.Ok_out (E := unit) (R.active same producer deleted approved owner)) with
  | R.Current => true
  | R.Obsolete | R.Undecided _ => false
  end.

Hypothesis actors : forall a b, same a b = true <-> a = b.
Theorem readable_iff valid finite deleted approved owner pending delivered :
  readable valid finite deleted approved owner pending delivered = true <->
  valid = true /\ finite = true /\
  (exists r, filter target (pending ++ delivered) = [r] /\
             submission r = true /\ payload r = true) /\
  owner = Some producer /\ deleted = false /\ approved = false.
Proof.
  unfold readable. rewrite !andb_true_iff, Q.rejection_needs_time.
  destruct (T.locate row target (pending ++ delivered)) as [|r|] eqn:Found.
  - split; [intuition discriminate|].
    intros (_ & _ & [r [Only _]] & _). apply T.unique_iff in Only. congruence.
  - assert (Kept : match R.recheck (fun _ => true) submission payload (T.Unique r)
        (T.Ok_out (E := unit) (R.active same producer deleted approved owner)) with
      | R.Current => true
      | R.Obsolete | R.Undecided _ => false
      end = true <-> (submission r = true /\ payload r = true) /\
        R.active same producer deleted approved owner = true).
    { simpl. destruct (submission r), (payload r), (R.active _ _ _ _ _); simpl; intuition congruence. }
    rewrite Kept, (R.active_iff actor same actors).
    split.
    + intros ([V F] & [S P] & Active). repeat split; try tauto.
      exists r. rewrite <- T.unique_iff. auto.
    + intros (V & F & [s [Only [S P]]] & Active).
      apply T.unique_iff in Only. rewrite Found in Only. inversion Only; subst. tauto.
  - split; [intuition discriminate|].
    intros (_ & _ & [r [Only _]] & _). apply T.unique_iff in Only. congruence.
Qed.

(** The same typed item is the queue source and the entry being
    acknowledged. A change of owner is checked on each new capture. *)
Theorem receipt_move equal
    (identity : forall x y, equal x y = true <-> x = y)
    item eligible rows delivered rest receipts prior returned pending history
    sync_ok queue_ok valid finite deleted approved owner :
  R.finish row target submission equal item eligible
    (A.evidence prior returned pending history sync_ok queue_ok) rows delivered =
      Some (rest, receipts) ->
  let check := readable valid finite deleted approved owner in
  A.evidence prior returned pending history sync_ok queue_ok =
    T.VerdictConfirmation.Queue_committed /\
  check rows delivered = check rest receipts /\
  (check rest receipts = true <->
    valid = true /\ finite = true /\ payload item = true /\
    owner = Some producer /\ deleted = false /\ approved = false).
Proof.
  intros Success check.
  apply (A.rejection_retained target submission equal identity) in Success.
  destruct Success as (Committed & Empty & [Only Match] & _ & Rest & Received).
  assert (NoneLeft : filter target rest = []).
  { rewrite Rest. clear -target rows.
    induction rows as [|x xs IH]; simpl; [reflexivity|].
    destruct (target x) eqn:E; simpl; rewrite ?E; assumption. }
  assert (Fresh : filter target delivered = []).
  { clear -target Empty. induction delivered as [|x xs IH]; [reflexivity|].
    simpl in *. rewrite orb_false_iff in Empty. destruct Empty as [-> Tail]. auto. }
  assert (Hit : target item = true).
  { assert (In item (filter target rows)) by (rewrite Only; simpl; auto).
    now apply filter_In in H as [_ Hit]. }
  assert (After : filter target (rest ++ receipts) = [item]).
  { rewrite filter_app, NoneLeft, Received. simpl. now rewrite Hit, Fresh. }
  split; [assumption|]. split.
  - unfold check, readable. rewrite !T.locate_exact, After, filter_app, Only, Fresh.
    reflexivity.
  - unfold check. rewrite readable_iff. split.
    + intros (V & F & [x [E [_ P]]] & Active). rewrite After in E.
      inversion E; subst. tauto.
    + intros (V & F & P & Active). repeat split; try tauto.
      exists item. auto.
Qed.
End Backlog.
End Readership.

Module Projection.
Section Pass.
Context {row actor key pocket stamp task verification text : Type}.
Variables (target submission payload : row -> bool)
          (same : actor -> actor -> bool) (producer : actor)
          (complete : pocket -> bool) (members : pocket -> list key)
          (stored : list pocket) (equal : key -> key -> bool)
          (other : key -> bool) (lost : key).
Hypothesis keys : forall a b, equal a b = true <-> a = b.
Definition running (status : T.status actor stamp verification text) :=
  match status with T.InProgress a _ => Some a | _ => None end.

(** A single reader supplies the backlog for pending and stored events.
    [other] accounts for the other independently checked references. *)
Definition allowed status valid finite deleted approved rows delivered k :=
  if equal k lost then
    Readership.readable target submission payload same producer valid finite
      deleted approved (running status) rows delivered
  else other k.
Definition indexed (view : list pocket) (k : key) :=
  existsb (fun p => existsb (equal k) (members p)) view.

Theorem indexed_iff view k :
  indexed view k = true <-> exists p, In p view /\ In k (members p).
Proof.
  unfold indexed. rewrite existsb_exists. split.
  - intros [p [H F]]. rewrite existsb_exists in F. destruct F as [x [X E]].
    apply keys in E. subst. eauto.
  - intros [p [H F]]. exists p. split; [assumption|].
    apply existsb_exists. exists k. rewrite keys. auto.
Qed.

(** Even a retained receipt cannot steer after resubmission. This also
    covers a reused verification id. [kept] is a pending, authorized
    source in the same stored partition. Neither diff flag has to fire. *)
Theorem resubmission
    (tid : task) started (new_id : unit -> verification) now notes decision
    valid finite deleted approved rows delivered p kept live changed reconsider :
  T.decide actor task stamp verification text new_id (same producer) producer tid
    (T.InProgress producer started) T.Submit_for_verification now notes = T.Ok_out decision ->
  In p stored -> In lost (members p) -> In kept (members p) ->
  (forall q, In q stored -> In kept (members q) -> q = p) ->
  kept <> lost -> other kept = true -> In kept live ->
  let check := allowed (T.new_status decision) valid finite deleted approved rows delivered in
  let shown := W.shown complete members check stored in
  check lost = false /\ check kept = true /\ ~ In p shown /\
  W.needed changed reconsider check (indexed shown) live = true.
Proof.
  intros Submit Stored Lost Kept Unique Distinct Readable Live check shown.
  assert (Gone : check lost = false).
  { unfold check, allowed. rewrite (proj2 (keys lost lost) eq_refl).
    simpl in Submit. destruct (same producer producer); inversion Submit; subst.
    unfold Readership.readable. simpl.
    destruct (T.locate _ _ _) as [|r|]; simpl; [|destruct (submission r), (payload r)|];
      now rewrite ?andb_false_r. }
  assert (Present : check kept = true).
  { unfold check, allowed. destruct (equal kept lost) eqn:E; [apply keys in E; contradiction|].
    assumption. }
  split; [assumption|]. split; [assumption|]. split.
  - intro Shown. apply filter_In in Shown as [_ Visible].
    rewrite (W.denied_member _ _ _ _ Lost Gone) in Visible. discriminate.
  - eapply (W.mixed_needs_pass complete members check stored check (indexed shown)
              live p lost kept); try assumption.
    apply indexed_iff.
Qed.

Theorem repair complete_now visible live :
  (forall k, In k live -> visible k = true ->
    exists p, In p complete_now /\ In k (members p) /\ complete p = true /\
              forall m, In m (members p) -> visible m = true) ->
  let shown := W.shown complete members visible complete_now in
  W.needed false false visible (indexed shown) live = false.
Proof.
  intros Covered shown.
  eapply (W.rebuilt_quiet complete members visible complete_now); [exact Covered|].
  intros p k P K. apply indexed_iff. eauto.
Qed.
End Pass.
End Projection.

Module Replay.
Module V := EventQueueTransitionLaws.Verdict.
Module History := EventQueueTransitionLaws.VerdictArchive.
Module P := Projection.

(** [true] names the rejection. The other key is unrelated. *)
Definition moved :=
  R.finish bool (fun _ => true) (fun b => b) Bool.eqb true true
    (A.evidence History.Missing false V.Pending V.Absent true true) [true] [].
Definition current owner pending delivered :=
  Readership.readable (fun _ => true) (fun b => b) (fun _ => true)
    Bool.eqb true true true false false owner pending delivered.
Definition from_receipt (state : T.status bool unit bool unit) :=
  match moved with
  | Some (rows, receipts) =>
    P.allowed (fun _ => true) (fun b => b) (fun _ => true)
      Bool.eqb true Bool.eqb (fun _ => true) true state true true false false rows receipts
  | None => fun _ => false
  end.
Definition replaced :=
  match T.decide bool unit unit bool unit (fun _ => false) (Bool.eqb true)
          true tt (T.InProgress true tt) T.Submit_for_verification tt None with
  | T.Ok_out next => T.new_status next
  | T.Err_out _ => T.Todo
  end.
Definition need check (groups : list (list bool)) :=
  W.needed false false check
    (P.indexed (fun p => p) Bool.eqb
      (W.shown (fun _ => true) (fun p => p) check groups)) [false].

Theorem queued_to_repair :
  replaced = T.AwaitingVerification true tt tt false /\
  moved = Some ([], [true]) /\
  W.visible true (from_receipt (T.InProgress true tt)) [true;false] = true /\
  W.visible true (from_receipt replaced) [true;false] = false /\
  need (from_receipt replaced) [[true;false]] = true /\
  need (from_receipt replaced) [[false]] = false.
Proof. repeat split; reflexivity. Qed.

(** Checking only the pending queue loses a real rejection. Taking
    either copy when two relations compete can invent authority.
    Trusting a receipt forever would suppress repair after a revision. *)
Theorem controls :
  current (Some true) [] [] = false /\
  current (Some true) [] [true] = true /\
  current (Some true) [true] [true] = false /\
  current (Some true) [] [false] = false /\
  need (fun _ => true) [[true;false]] = false.
Proof. repeat split; reflexivity. Qed.
End Replay.
