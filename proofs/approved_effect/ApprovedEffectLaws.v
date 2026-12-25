(** What the host does with a call that was approved.

    An approval is good for one call. The store writes that it is spent before
    the call starts, and writes the result after the call ended. The process
    can end between the two, and a write can fail. [visit] says what the host
    does when a turn takes the approval, [known] what it says of a call whose
    end nobody could name, and [after_the_turn] what becomes of the approval
    when that turn ends.

    [lib/keeper/keeper_gate_replay.ml] asks [visit] and [known], and
    [lib/keeper/keeper_approval_queue_delivery.ml] asks [after_the_turn]. The
    store is [lib/keeper/keeper_approval_queue_grant.ml]. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** What the store holds about one approval. There is no word for a result
    without a spend: the load of the two files refuses that pair. *)
Inductive progress (result : Type) :=
  | Unspent
  | Spent (recorded : option result).
Arguments Unspent {result}. Arguments Spent {result}.

(** Who makes the approved call.

    - [Host_makes]: the host, from the input that the store holds.
    - [Keeper_makes]: the Keeper's own turn, once more. A call that was held
      for a review and a keeper-management tool are made so. *)
Inductive maker (call : Type) :=
  | Host_makes (its : call)
  | Keeper_makes.
Arguments Host_makes {call}. Arguments Keeper_makes {call}.

(** The stored input as this build reads it. Reading it again gives the same
    answer. *)
Inductive stored (call reason : Type) :=
  | Readable (its : call)
  | Unreadable (why : reason).
Arguments Readable {call reason}. Arguments Unreadable {call reason}.

(** What one visit does.

    - [Tell]: the turn hears the result that the store holds.
    - [Write]: an earlier visit of this process ended the call and could not
      write its result. It is written now, and nothing runs.
    - [Start]: the call is handed to its producer, which spends the approval
      just before the call starts.
    - [Refuse]: the approval is spent, and its result says that nothing
      started.
    - [Look_back]: the call may have run. Its own record is read, and without
      one the result is unknown. Nothing runs.
    - [Leave]: the turn itself may make the call. *)
Inductive step (result held call reason : Type) :=
  | Tell (recorded : result)
  | Write (ended : held)
  | Start (its : call)
  | Refuse (why : reason)
  | Look_back (its : stored call reason)
  | Leave.
Arguments Tell {result held call reason}. Arguments Write {result held call reason}.
Arguments Start {result held call reason}. Arguments Refuse {result held call reason}.
Arguments Look_back {result held call reason}. Arguments Leave {result held call reason}.

Definition visit {result held call reason : Type}
    (saved : progress result) (unwritten : option held) (who : maker (stored call reason))
  : step result held call reason :=
  match saved with
  | Spent (Some recorded) => Tell recorded
  | Unspent =>
    match unwritten with
    | Some ended => Write ended
    | None =>
      match who with
      | Host_makes (Readable its) => Start its
      | Host_makes (Unreadable why) => Refuse why
      | Keeper_makes => Leave
      end
    end
  | Spent None =>
    match unwritten with
    | Some ended => Write ended
    | None =>
      match who with
      | Host_makes its => Look_back its
      | Keeper_makes => Leave
      end
    end
  end.

(** What is known of a call that came back or stopped.

    - [Not_started]: it did not begin.
    - [Ended]: what was approved is done. The call did it, or found it done: a
      file that has the approved text already is not written again.
    - [Unknown]: it may have begun. *)
Inductive outcome (ending reason : Type) :=
  | Not_started (why : reason)
  | Ended (how : ending)
  | Unknown (why : reason).
Arguments Not_started {ending reason}. Arguments Ended {ending reason}.
Arguments Unknown {ending reason}.

(** The store's answer to the write that spends an approval. *)
Inductive spend :=
  | Spent_by_this_write
  | Spent_before.

(** The host spends the approval once more after the call and before it writes
    the result. A call begins only after its approval is spent. So when this
    write is the one that spends it, no call began, and what nobody could name
    is known. *)
Definition known {ending reason : Type} (answer : spend) (o : outcome ending reason)
  : outcome ending reason :=
  match o with
  | Unknown why =>
    match answer with
    | Spent_by_this_write => Not_started why
    | Spent_before => Unknown why
    end
  | Not_started why => Not_started why
  | Ended how => Ended how
  end.

(** What becomes of the approval when the turn that took it ends.
    [keep_unused]: a later turn can still make the Keeper's call with it
    ([keeps_unused]).

    - [Done]: no later turn has anything to do with it.
    - [Close]: the Keeper did not make its call. The approval is spent, so
      that it ends with the work, and the same call asks again.
    - [Wait]: a later turn takes the approval again. The result of the host's
      call is not written, or an unused approval is kept. *)
Inductive fate :=
  | Done
  | Close
  | Wait.

(** Whether a later turn can still make the Keeper's call with an unused
    approval. [goes_on]: the work of this turn goes on from a checkpoint, or no
    model read the approval. [used_one]: the turn used one of the approvals that
    it was told of. [first]: it was told of this one before the others.

    A turn can end after its first call: an answer that it posts ends it, and so
    does a call that nobody can account for. The calls behind that one still
    have to be made. A turn that used none lets only the first go. So the
    approvals become fewer with every turn that ends, and no turn lets more than
    one go unused. *)
Definition keeps_unused (goes_on used_one first : bool) : bool :=
  goes_on || used_one || negb first.

Definition after_the_turn {result call : Type}
    (saved : progress result) (who : maker call) (keep_unused : bool) : fate :=
  match who with
  | Keeper_makes =>
    match saved with
    | Unspent => if keep_unused then Wait else Close
    | Spent _ => Done
    end
  | Host_makes _ =>
    match saved with
    | Spent (Some _) => Done
    | Spent None => Wait
    | Unspent => Wait
    end
  end.

(** * One approval over time *)

Section History.
Context {ending call reason : Type}.
Variable who : maker (stored call reason).

(** What is said of a call that left no result. *)
Variable no_result : reason.
(** Where this process is with the call. *)
Inductive stage :=
  | At_rest
  | Handed_over
  | Cleared
  | Running.

(** [starts] counts how often the call began. The host does not see it. *)
Record state := {
  saved : progress (outcome ending reason);
  unwritten : option (outcome ending reason);
  now_at : stage;
  starts : nat
}.

(** What can happen.

    - [Visited]: a turn takes the approval. [found] is what the call's own
      record says when the visit looks back.
    - [Spend_written]: the store wrote that the approval is spent.
    - [Began]: the call starts.
    - [Returned]: the call came back, or raised.
    - [Result_written]: the store wrote the result.
    - [Closed]: the work that asked for the call ended without it, and the
      store wrote that the approval is spent. The turn that heard of the
      approval ended, or the request that asked was called off.
    - [Died]: the process ended, or the turn was cancelled in the call. What
      it held in memory is gone.

    A write that the store did not answer is a history without that event. *)
Inductive event :=
  | Visited (found : option ending)
  | Spend_written
  | Began
  | Returned (o : outcome ending reason)
  | Result_written
  | Closed
  | Died.

(** A call that never began has no record of its own. *)
Definition looked_back (found : option ending) (began : nat) : outcome ending reason :=
  match found, began with
  | Some how, S _ => Ended how
  | Some _, O => Unknown no_result
  | None, _ => Unknown no_result
  end.

(** The host writes the result of its own call. The Keeper saw the result of
    the call that it made. *)
Definition for_the_host_to_write (o : outcome ending reason) : option (outcome ending reason) :=
  match who with
  | Host_makes _ => Some o
  | Keeper_makes => None
  end.

(** [None]: this cannot happen in this state.

    The producer is trusted in two places. It says [Not_started] only of a
    call that did not begin. It begins the call only after the store wrote the
    spend. The Gate sees to the second: it writes the spend before it lets the
    call go. It does so for an input that changed since the approval too, and
    for a call that needs no decision here
    ([lib/keeper/keeper_gate_authorization.ml]). *)
Definition after (s : state) (e : event) : option state :=
  match e with
  | Visited found =>
    match now_at s with
    | At_rest =>
      match visit (saved s) (unwritten s) who with
      | Tell _ | Write _ | Leave => Some s
      | Start _ =>
        Some {| saved := saved s; unwritten := None; now_at := Handed_over; starts := starts s |}
      | Refuse why =>
        Some {| saved := saved s; unwritten := Some (Not_started why);
                now_at := At_rest; starts := starts s |}
      | Look_back _ =>
        Some {| saved := saved s; unwritten := Some (looked_back found (starts s));
                now_at := At_rest; starts := starts s |}
      end
    | Handed_over | Cleared | Running => None
    end
  | Spend_written =>
    let cleared := Some {| saved := Spent None; unwritten := None; now_at := Cleared; starts := starts s |} in
    match saved s, now_at s, unwritten s, who with
    | Unspent, Handed_over, _, _ => cleared
    | Unspent, At_rest, Some o, _ =>
      Some {| saved := Spent None; unwritten := Some (known Spent_by_this_write o);
              now_at := At_rest; starts := starts s |}
    | Unspent, At_rest, None, Keeper_makes => cleared
    | _, _, _, _ => None
    end
  | Began =>
    match now_at s with
    | Cleared =>
      Some {| saved := saved s; unwritten := None; now_at := Running; starts := S (starts s) |}
    | At_rest | Handed_over | Running => None
    end
  | Returned o =>
    let back :=
      Some {| saved := saved s; unwritten := for_the_host_to_write o; now_at := At_rest; starts := starts s |} in
    match now_at s, o with
    | At_rest, _ | Running, Not_started _ => None
    | Handed_over, _ | Cleared, _ | Running, (Ended _ | Unknown _) => back
    end
  | Result_written =>
    match saved s, now_at s, unwritten s with
    | Spent None, At_rest, Some o =>
      Some {| saved := Spent (Some o); unwritten := None; now_at := At_rest; starts := starts s |}
    | _, _, _ => None
    end
  | Closed =>
    match saved s, now_at s with
    | Unspent, At_rest =>
      Some {| saved := Spent None; unwritten := None; now_at := At_rest; starts := starts s |}
    | _, _ => None
    end
  | Died =>
    Some {| saved := saved s; unwritten := None; now_at := At_rest; starts := starts s |}
  end.

Definition next (s : state) (e : event) : state :=
  match after s e with
  | Some changed => changed
  | None => s
  end.

Fixpoint run (s : state) (es : list event) : state :=
  match es with
  | [] => s
  | e :: rest => run (next s e) rest
  end.

Definition approved : state :=
  {| saved := Unspent; unwritten := None; now_at := At_rest; starts := 0 |}.

Lemma run_app es fs : forall s, run s (es ++ fs) = run (run s es) fs.
Proof. induction es as [| e rest IH]; intros s; simpl; [reflexivity | apply IH]. Qed.

(** What a result may say after the call began [began] times. *)
Definition true_of (began : nat) (o : outcome ending reason) : Prop :=
  match o with
  | Not_started _ => began = 0
  | Ended _ | Unknown _ => True
  end.

Definition sound (s : state) : Prop :=
  match now_at s with
  | At_rest => starts s <= 1
  | Handed_over => starts s = 0 /\ saved s = Unspent
  | Cleared => starts s = 0 /\ saved s = Spent None
  | Running => starts s = 1 /\ saved s = Spent None
  end /\
  (saved s = Unspent -> starts s = 0) /\
  (forall o, unwritten s = Some o -> true_of (starts s) o) /\
  (forall o, saved s = Spent (Some o) -> true_of (starts s) o).

Lemma approved_is_sound : sound approved.
Proof. repeat split; simpl; intros; try lia; discriminate. Qed.

Lemma looked_back_is_true found began : true_of began (looked_back found began).
Proof. destruct found, began; exact I. Qed.

Lemma known_is_true answer o : true_of 0 o -> true_of 0 (known answer o).
Proof. destruct answer, o; simpl; auto. Qed.

Lemma each_event_stays_sound s e changed : sound s -> after s e = Some changed -> sound changed.
Proof.
  destruct s as [kept held at_ n]. unfold sound. simpl. intros (Stage & Fresh & Held & Kept).
  destruct e as [found | | | o | | |]; simpl; intros H.
  - destruct at_; try discriminate. unfold visit in H.
    destruct kept as [| [r |]], held as [h |], who as [[c | w] |]; inversion H; subst; simpl;
      repeat split; auto; intros o E; try discriminate; inversion E; subst; simpl;
      auto using looked_back_is_true.
  - destruct kept as [| k], at_, held as [h |], who as [c |]; try discriminate;
      inversion H; subst; simpl; repeat split; auto; try (intros; discriminate);
      try (destruct Stage; assumption);
      try (intros o E; inversion E; subst; rewrite (Fresh eq_refl) in *;
           apply known_is_true, Held; reflexivity).
  - destruct at_; try discriminate. inversion H; subst; simpl. destruct Stage as [Zero Out].
    subst n. repeat split; auto; try (intros; discriminate).
    + rewrite Out. discriminate.
    + rewrite Out. intros; discriminate.
  - unfold for_the_host_to_write in H.
    destruct at_, o as [why | how | why]; try discriminate; destruct who; inversion H; subst; simpl;
      destruct Stage as [Count Out]; subst n;
      repeat split; auto; try lia;
      try (rewrite Out; discriminate);
      try (intros p E; inversion E; subst; simpl; try exact I; lia);
      try (rewrite Out; intros; discriminate);
      try (intros; discriminate).
  - destruct kept as [| [r |]], at_, held as [h |]; try discriminate; inversion H; subst; simpl;
      repeat split; auto; try (intros; discriminate).
    intros o E. inversion E; subst. apply Held. reflexivity.
  - destruct who, kept as [| k], at_; try discriminate; inversion H; subst; simpl;
      repeat split; auto; intros; discriminate.
  - inversion H; subst; simpl. repeat split; auto; try (intros; discriminate).
    destruct at_; [exact Stage | | |]; destruct Stage; lia.
Qed.

Lemma run_stays_sound es : forall s, sound s -> sound (run s es).
Proof.
  induction es as [| e rest IH]; intros s S; simpl; [exact S |]. apply IH. unfold next.
  destruct (after s e) as [changed |] eqn:E; [exact (each_event_stays_sound s e changed S E) | exact S].
Qed.

(** * What holds in every history *)

(** However visits, failed writes and restarts follow one another. *)
Theorem a_call_begins_at_most_once es : starts (run approved es) <= 1.
Proof.
  destruct (run_stays_sound es approved approved_is_sound) as (Stage & _).
  destruct (now_at (run approved es)); [exact Stage | | |]; destruct Stage; lia.
Qed.

Theorem an_unspent_approval_began_nothing es :
  saved (run approved es) = Unspent -> starts (run approved es) = 0.
Proof. destruct (run_stays_sound es approved approved_is_sound) as (_ & Fresh & _). exact Fresh. Qed.

(** A result never says that a call did not start when it did. *)
Theorem a_written_result_is_true es o :
  saved (run approved es) = Spent (Some o) -> true_of (starts (run approved es)) o.
Proof. destruct (run_stays_sound es approved approved_is_sound) as (_ & _ & _ & Kept). apply Kept. Qed.

Lemma a_written_result_stays_at_each_event s e o :
  saved s = Spent (Some o) -> saved (next s e) = Spent (Some o).
Proof.
  destruct s as [kept held at_ n]. simpl. intros ->. unfold next.
  destruct e as [found | | | r | | |]; simpl; try reflexivity; destruct at_, who; try reflexivity;
    destruct r; reflexivity.
Qed.

Theorem a_written_result_stays es o : forall s,
  saved s = Spent (Some o) -> saved (run s es) = Spent (Some o).
Proof.
  induction es as [| e rest IH]; intros s S; simpl; [exact S |].
  apply IH, a_written_result_stays_at_each_event, S.
Qed.

(** What the turn was told stays so. A call with a result does not begin
    afterwards, and neither does one whose approval ended with its turn. For
    [Not_started] this is what lets the Keeper ask again. *)
Theorem nothing_begins_from_a_spent_approval_at_rest es : forall s,
  saved s <> Unspent -> now_at s = At_rest -> starts (run s es) = starts s.
Proof.
  induction es as [| e rest IH]; intros s Gone Rest; simpl; [reflexivity |].
  assert (Same : saved (next s e) <> Unspent /\ now_at (next s e) = At_rest /\ starts (next s e) = starts s).
  { destruct s as [kept held at_ n]. simpl in *. subst at_. unfold next.
    destruct kept as [| k]; [contradiction Gone; reflexivity |].
    destruct e as [found | | | r | | |]; simpl.
    - destruct k as [r |], held as [h |], who as [c |]; simpl; repeat split; discriminate.
    - repeat split; discriminate.
    - repeat split; discriminate.
    - repeat split; discriminate.
    - destruct k as [r |], held as [h |]; simpl; repeat split; discriminate.
    - destruct who; simpl; repeat split; discriminate.
    - repeat split; discriminate. }
  destruct Same as (Gone' & Rest' & Count). rewrite (IH _ Gone' Rest'). exact Count.
Qed.

(** A request that was called off before its call began takes its approval
    along: nothing starts the call later. *)
Theorem a_closed_approval_begins_nothing es later :
  let before := run approved es in
  saved before = Unspent -> now_at before = At_rest ->
  let closed := next before Closed in
  saved closed <> Unspent /\ starts (run closed later) = 0.
Proof.
  intros before Fresh Rest closed.
  pose proof (an_unspent_approval_began_nothing es Fresh) as Zero. fold before in Zero.
  assert (closed = {| saved := Spent None; unwritten := None; now_at := At_rest; starts := 0 |}) as ->.
  { unfold closed, next. simpl. rewrite Fresh, Rest, Zero. reflexivity. }
  split; [discriminate|]. rewrite nothing_begins_from_a_spent_approval_at_rest;
    [reflexivity | discriminate | reflexivity].
Qed.

(** The host writes no result for a call that the Keeper made. A rule that
    waits for one waits for ever. *)
Theorem the_keepers_own_call_gets_no_written_result es o :
  who = Keeper_makes -> saved (run approved es) <> Spent (Some o).
Proof.
  intros W.
  assert (All : forall fs s,
    unwritten s = None -> (forall r, saved s <> Spent (Some r)) ->
    unwritten (run s fs) = None /\ forall r, saved (run s fs) <> Spent (Some r)).
  { induction fs as [| e rest IH]; intros s Empty None_; simpl; [split; assumption |].
    apply IH; destruct s as [kept held at_ n]; simpl in *; subst held; unfold next, after;
      simpl; rewrite W; unfold for_the_host_to_write; rewrite W;
      destruct e as [found | | | r | | |]; simpl; try assumption;
      destruct kept as [| [k |]], at_; simpl; try reflexivity; try assumption;
      try (destruct r; simpl; try reflexivity; assumption);
      try (intros; discriminate). }
  apply (All es approved); [reflexivity | intros r; discriminate].
Qed.

(** * One turn is enough *)

(** How the call goes, when the process lives and the store answers. It can
    stop before the spend, stop between the spend and the start, or run;
    [Went None] is a call that raised. What stops can end with any word: it
    was refused, it found nothing to do, or its producer could not name its
    end. A Keeper that does not make its own call stops before the spend. *)
Inductive way :=
  | Stopped_before_the_spend (o : outcome ending reason)
  | Stopped_before_the_start (o : outcome ending reason)
  | Went (how : option ending).

Definition call_events (w : way) : list event :=
  match w with
  | Stopped_before_the_spend o =>
    match who with
    | Host_makes _ => [Returned o; Spend_written]
    | Keeper_makes => []
    end
  | Stopped_before_the_start o => [Spend_written; Returned o]
  | Went how =>
    [Spend_written; Began;
     Returned (match how with Some h => Ended h | None => Unknown no_result end)]
  end.

Definition retire (s : state) : list event :=
  match saved s with
  | Unspent => [Spend_written]
  | Spent _ => []
  end.

(** All that one visit leads to while the process lives and the store
    answers. *)
Definition whole_visit (s : state) (found : option ending) (w : way) : list event :=
  Visited found ::
  match visit (saved s) (unwritten s) who with
  | Tell _ => []
  | Write _ | Refuse _ => retire s ++ [Result_written]
  | Start _ => call_events w ++ [Result_written]
  | Look_back _ => [Result_written]
  | Leave =>
    match saved s with
    | Unspent => call_events w
    | Spent _ => []
    end
  end.

Definition end_of_turn (s : state) (keep_unused : bool) : list event :=
  match after_the_turn (saved s) who keep_unused with
  | Close => [Closed]
  | Done | Wait => []
  end.

(** One visit and the end of its turn. *)
Definition after_a_turn (s : state) (found : option ending) (w : way) (keep_unused : bool) : state :=
  let heard := run s (whole_visit s found w) in
  run heard (end_of_turn heard keep_unused).

Lemma the_keepers_own_call_leaves_nothing_to_write es :
  who = Keeper_makes ->
  unwritten (run approved es) = None /\ forall r, saved (run approved es) <> Spent (Some r).
Proof.
  intros W. split; [| intros r; exact (the_keepers_own_call_gets_no_written_result es r W)].
  assert (All : forall fs s, unwritten s = None -> unwritten (run s fs) = None).
  { induction fs as [| e rest IH]; intros s Empty; simpl; [exact Empty |].
    apply IH. destruct s as [kept held at_ n]; simpl in *; subst held. unfold next, after.
    simpl. rewrite W. unfold for_the_host_to_write. rewrite W.
    destruct e as [found | | | r | | |]; simpl; try reflexivity;
      destruct kept as [| [k |]], at_; simpl; try reflexivity; destruct r; reflexivity. }
  exact (All es approved eq_refl).
Qed.
End History.

Section Turns.
Context {ending call reason : Type}.
Variable no_result : reason.
Implicit Types (who : maker (stored call reason)) (found : option ending) (w : way (ending := ending) (reason := reason)).

(** When the work of the turn ends with it and the approval is not kept
    ([keeps_unused]), nothing of it is left for a later turn.
    Only a store that did not answer, a process that ended or a model that did
    not answer can make an approval wait then. *)
Theorem one_turn_is_enough who es found w :
  let before := run who no_result approved es in
  now_at before = At_rest ->
  after_the_turn (saved (after_a_turn who no_result before found w false)) who false = Done.
Proof.
  intros before Rest.
  pose proof (the_keepers_own_call_leaves_nothing_to_write who no_result es) as Own.
  change (run who no_result approved es) with before in Own. clearbody before.
  destruct before as [kept held at_ n]. simpl in Rest, Own. subst at_.
  destruct who as [[c | why] |].
  - destruct kept as [| [r |]], held as [h |], w as [o | o | [how |]]; reflexivity.
  - destruct kept as [| [r |]], held as [h |]; reflexivity.
  - destruct (Own eq_refl) as [-> None_].
    destruct kept as [| [r |]]; [| exfalso; exact (None_ r eq_refl) |];
      destruct w as [o | o | [how |]]; reflexivity.
Qed.

(** The one approval that a turn keeps is that of a call that the Keeper has
    not made yet. A later turn makes the call with it, once, and nobody is
    asked again. Every other approval is spent. *)
Theorem only_an_unused_approval_is_kept who es found w :
  let before := run who no_result approved es in
  now_at before = At_rest ->
  let left := after_a_turn who no_result before found w true in
  match after_the_turn (saved left) who true with
  | Done => saved left <> Unspent
  | Close => False
  | Wait => who = Keeper_makes /\
      forall later how,
        starts (run who no_result left (whole_visit who no_result left later (Went how))) = 1
  end.
Proof.
  intros before Rest.
  pose proof (the_keepers_own_call_leaves_nothing_to_write who no_result es) as Own.
  pose proof (an_unspent_approval_began_nothing who no_result es) as Zero.
  change (run who no_result approved es) with before in Own, Zero. clearbody before.
  destruct before as [kept held at_ n]. simpl in Rest, Own, Zero. subst at_.
  destruct who as [[c | why] |].
  - destruct kept as [| [r |]], held as [h |], w as [o | o | [how |]]; discriminate.
  - destruct kept as [| [r |]], held as [h |]; discriminate.
  - destruct (Own eq_refl) as [-> None_].
    destruct kept as [| [r |]]; [| exfalso; exact (None_ r eq_refl) |].
    + rewrite (Zero eq_refl). destruct w as [o | o | [how |]]; try discriminate.
      split; [reflexivity |]. intros later [how |]; reflexivity.
    + destruct w as [o | o | [how |]]; discriminate.
Qed.

(** A repeated request folds onto an approval that is not spent. None is left
    behind for it: the same call asks again. *)
Theorem an_approval_that_is_done_is_spent {result} (saved : progress result) who keep_unused :
  after_the_turn saved who keep_unused = Done -> saved <> Unspent.
Proof. destruct saved, who, keep_unused; simpl; intros E F; discriminate. Qed.

(** An unused approval ends with a turn only when the work is over, the turn
    used none, and this was the first. *)
Theorem only_the_first_of_none_used_is_let_go goes_on used_one first :
  keeps_unused goes_on used_one first = false <->
  goes_on = false /\ used_one = false /\ first = true.
Proof. destruct goes_on, used_one, first; simpl; intuition discriminate. Qed.

(** The rule before looked only at whether the work goes on. A turn that was
    told of several approvals and ended after its first call closed the
    approvals of all the others. *)
Definition kept_before (goes_on used_one first : bool) : bool := goes_on.

Theorem bug_a_turn_that_made_one_call_let_the_others_go {result : Type} :
  after_the_turn (@Unspent result) (@Keeper_makes call) (kept_before false true false) = Close /\
  after_the_turn (@Unspent result) (@Keeper_makes call) (keeps_unused false true false) = Wait.
Proof. split; reflexivity. Qed.

(** * What the turn is told *)

(** A call that stopped before its approval was spent is never told as
    unknown, whatever its producer said: a store that did not answer, a
    refusal without a word on the effect, or an exception. *)
Theorem a_call_that_stopped_before_its_spend_is_known es found o its keep_unused why :
  let who := Host_makes (Readable its) : maker (stored call reason) in
  let before := run who no_result approved es in
  now_at before = At_rest -> saved before = Unspent ->
  saved (after_a_turn who no_result before found (Stopped_before_the_spend o) keep_unused)
    <> Spent (Some (Unknown why)).
Proof.
  intros who before Rest Fresh. clearbody before.
  destruct before as [kept held at_ n]. simpl in Rest, Fresh. subst.
  destruct held as [[no | ok | lost] |], o as [no' | ok' | lost'], keep_unused; discriminate.
Qed.

(** A call that this build cannot read is refused in the first turn that takes
    it. *)
Theorem an_unread_call_is_refused es found w keep_unused why :
  let who := Host_makes (Unreadable why) : maker (stored call reason) in
  let before := run who no_result approved es in
  now_at before = At_rest -> saved before = Unspent -> unwritten before = None ->
  let left := after_a_turn who no_result before found w keep_unused in
  saved left = Spent (Some (Not_started why)) /\ starts left = 0.
Proof.
  intros who before Rest Fresh Empty.
  pose proof (an_unspent_approval_began_nothing who no_result es Fresh) as Zero.
  change (run who no_result approved es) with before in Zero. clearbody before.
  destruct before as [kept held at_ n]. simpl in Rest, Fresh, Empty, Zero. subst.
  split; reflexivity.
Qed.
End Turns.

(** * Why a refusal is written *)

(** The rule before this one ended the turn when the stored input could not be
    read, and left the approval for the next turn. Reading it again gives the
    same answer, so no turn of the Keeper got past it. *)
Section Before.
Context {result reason : Type}.

(** What one turn left behind: whether it went on, and the store. *)
Definition kept_for_the_next_turn (saved : progress result) (why : reason) : bool * progress result :=
  match saved with
  | Unspent => (false, Unspent)
  | Spent recorded => (true, Spent recorded)
  end.

Fixpoint turns (n : nat) (saved : progress result) (why : reason) : list bool * progress result :=
  match n with
  | O => ([], saved)
  | S m =>
    let (went_on, left_) := kept_for_the_next_turn saved why in
    let (rest, last) := turns m left_ why in
    (went_on :: rest, last)
  end.

Theorem the_rule_before_never_got_past_it n why :
  turns n Unspent why = (repeat false n, Unspent).
Proof. induction n as [| m IH]; simpl; [reflexivity |]. rewrite IH. reflexivity. Qed.
End Before.
