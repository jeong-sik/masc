(** The signals that a radio station sends to its presenters.

    Each has one record from the moment that the station wants it sent. This
    says which one goes next, what a failed attempt or a late receipt changes,
    which record can wait again after it was stopped, and when a private line
    may be left for the cue that everybody hears. *)

From Stdlib Require Import Bool Arith Lia.

Inductive kind :=
| Script_review
| Script_changes
| Script_queued
| Break_due
| Break_reminder
| Shift_prepare
| Shift_start
| Shift_closing
| Shift_invite
| Standby_offer
| Panel_ask
| Panel_reply
| Newsroom_brief
| Listener_request.

(** Why a presenter is called. *)
Inductive reason :=
| Idle
| Station_fill
| Prepare_script
| Pre_break
| Pre_break_reminder
| Panel_timeout
| Panel_unavailable
| Music_research
| Day_plan
| Reserve_needed
| Calendar_review
| Another_reason.

Record call := {
  cl_kind : kind;
  cl_reason : reason;
  cl_in_voice : bool;   (* made while somebody speaks on the air *)
  cl_story : bool;      (* tells of a story that may go before it is sent *)
  cl_early : bool;      (* about a question that is not on the air yet *)
  cl_shared : bool      (* on the cue that every presenter hears *)
}.

Inductive stop :=
| Superseded
| Primary_returned
| Out_of_attempts
| Closed
| In_flight.  (* interrupted preparation, receipt unknown, no retry *)

Inductive state :=
| Waiting
| Stopped (why : stop)
| Delivered.

Record signal := {
  sg_call : call;
  sg_state : state;
  sg_attempts : nat;
  sg_live_from : option nat;  (* its attempts when the question went on air *)
  sg_unsent : bool            (* nobody can have received it *)
}.

Definition waits (s : signal) : bool :=
  match sg_state s with
  | Waiting => true
  | Stopped _ | Delivered => false
  end.

(** ---- Kinds ---- *)

Definition highest : nat := 10.
Definition timely : nat := 9.

Definition priority (k : kind) : nat :=
  match k with
  | Script_review | Script_changes | Script_queued | Panel_ask | Panel_reply
  | Standby_offer => highest
  | Shift_start | Shift_closing | Break_reminder => timely
  | Shift_prepare => 8
  | Newsroom_brief => 7
  | Shift_invite => 6
  | Listener_request => 5
  | Break_due => 1
  end.

(** A call that means something only at its time. *)
Definition live_call (k : kind) : bool :=
  match k with
  | Break_due | Break_reminder | Standby_offer | Shift_prepare | Shift_start
  | Shift_closing | Panel_ask | Panel_reply => true
  | Script_review | Script_changes | Script_queued | Shift_invite
  | Newsroom_brief | Listener_request => false
  end.

(** What waits while the station does not play. *)
Definition live_only (k : kind) : bool :=
  match k with
  | Script_review | Listener_request | Newsroom_brief => true
  | Script_changes | Script_queued | Break_due | Break_reminder
  | Shift_prepare | Shift_start | Shift_closing | Shift_invite | Standby_offer
  | Panel_ask | Panel_reply => live_call k
  end.

(** A preparation that is on its way yields the line to such a call. *)
Definition urgent (k : kind) : bool := priority Shift_prepare <? priority k.

Theorem a_live_call_waits_with_the_station :
  forall k, live_call k = true -> live_only k = true.
Proof. intros k H. destruct k; cbn in *; congruence. Qed.

Theorem a_live_call_goes_before_a_preparation :
  forall k,
    live_call k = true -> k <> Break_due -> k <> Shift_prepare ->
    urgent k = true.
Proof.
  intros k H Hb Hp. destruct k; cbn in H; try discriminate H;
    first [reflexivity | exfalso; apply Hb; reflexivity
          | exfalso; apply Hp; reflexivity].
Qed.

(** ---- A request for a signal ---- *)

(** These calls go on after a script review, on the record they had. *)
Definition resumable (c : call) : bool :=
  match cl_reason c with
  | Station_fill => true
  | Prepare_script =>
      match cl_kind c with
      | Break_due => cl_in_voice c
      | _ => false
      end
  | _ => false
  end.

(** [again] is for a call that may be made anew after another took its place. *)
Definition restorable (again : bool) (c : call) (why : stop) : bool :=
  match cl_kind c with
  | Break_due | Break_reminder =>
      match why with
      | Primary_returned => true
      | Superseded | Out_of_attempts | Closed | In_flight => false
      end
  | _ =>
      match why with
      | Superseded => again
      | Primary_returned | Out_of_attempts | Closed | In_flight => false
      end
  end.

Inductive request :=
| Leaves
| Adds
| Restores (later : bool).  (* not before the time that it had *)

Definition requested (again : bool) (known : option signal) : request :=
  match known with
  | None => Adds
  | Some s =>
      match sg_state s with
      | Stopped why =>
          if restorable again (sg_call s) why
          then Restores (resumable (sg_call s))
          else Leaves
      | Waiting | Delivered => Leaves
      end
  end.

Definition private_ask (c : call) : bool :=
  match cl_kind c with
  | Panel_ask => negb (cl_shared c)
  | _ => false
  end.

Definition story_cue (c : call) : bool :=
  match cl_kind c with
  | Break_due => cl_story c
  | _ => false
  end.

Definition preparation (c : call) : bool :=
  match cl_kind c with Shift_prepare => true | _ => false end.

(** Only a sender which can interrupt preparations reserves them.
    Older callers and persisted rows make no promise about past sends. *)
Definition added (interruptible : bool) (c : call) : signal :=
  {| sg_call := c; sg_state := Waiting; sg_attempts := 0;
     sg_live_from :=
       if private_ask c && negb (cl_early c) then Some 0 else None;
     sg_unsent := private_ask c || story_cue c || (interruptible && preparation c) |}.

(** Whether it goes over a presenter's return line, if there is one. *)
Definition on_the_return (c : call) : bool :=
  match cl_kind c with
  | Shift_prepare | Shift_start | Shift_closing | Panel_ask | Panel_reply
  | Break_reminder => true
  | Break_due =>
      match cl_reason c with
      | Prepare_script | Pre_break | Panel_timeout | Panel_unavailable => true
      | _ => false
      end
  | _ => false
  end.

(** Whether the station has to ask for it, because it never came to it or lost
    its place. *)
Definition needed (known : option signal) : bool :=
  match known with
  | None => true
  | Some s =>
      match sg_state s with
      | Stopped Superseded => true
      | Stopped _ | Waiting | Delivered => false
      end
  end.

(** A presenter who speaks has answered these. *)
Definition answered_by_speaking (c : call) : bool :=
  match cl_kind c with
  | Standby_offer => true
  | Break_due | Break_reminder =>
      match cl_reason c with
      | Idle | Station_fill | Prepare_script | Pre_break | Pre_break_reminder =>
          true
      | _ => false
      end
  | _ => false
  end.

(** ---- What goes next ---- *)

(** [on_air]: the station plays. [early]: questions may be sent before they are
    on the air. [queued]: the one that this asks is not on the air yet. *)
Definition due (on_air early queued : bool) (s : signal) : bool :=
  waits s
  && (on_air || negb (live_only (cl_kind (sg_call s))))
  && match cl_kind (sg_call s) with
     | Panel_ask => (early && cl_early (sg_call s)) || negb queued
     | _ => true
     end.

(** [seen] is what the sender read before; another may have sent it since. *)
Definition may_send (seen s : signal) : bool :=
  waits s
  && (negb (sg_unsent seen)
      || (sg_unsent s && (sg_attempts s =? sg_attempts seen))).

Theorem a_silent_station_sends_no_live_call :
  forall early queued s,
    due false early queued s = true -> live_call (cl_kind (sg_call s)) = false.
Proof.
  intros early queued s H. unfold due in H.
  apply andb_true_iff in H. destruct H as [H _].
  apply andb_true_iff in H. destruct H as [_ H]. cbn [orb] in H.
  apply negb_true_iff in H.
  destruct (live_call (cl_kind (sg_call s))) eqn:E; [| reflexivity].
  rewrite (a_live_call_waits_with_the_station _ E) in H. discriminate H.
Qed.

Theorem a_question_is_not_sent_before_its_time :
  forall on_air s,
    cl_kind (sg_call s) = Panel_ask -> due on_air false true s = false.
Proof.
  intros on_air s H. unfold due. rewrite H. cbn [andb orb negb].
  apply andb_false_r.
Qed.

(** ---- What came of an attempt ---- *)

(** Whether the outcome of an attempt still counts. A stopped call can have been
    on its way. [definitive]: it was delivered or refused, not only lost. *)
Definition settles (definitive : bool) (s : signal) : bool :=
  match sg_state s with
  | Waiting => true
  | Delivered => false
  | Stopped Primary_returned =>
      match cl_kind (sg_call s) with
      | Break_due | Break_reminder => resumable (sg_call s)
      | _ => false
      end
  | Stopped Superseded =>
      definitive
      && match cl_kind (sg_call s) with
         | Shift_prepare => true
         | Newsroom_brief =>
             match cl_reason (sg_call s) with
             | Music_research | Day_plan | Reserve_needed | Calendar_review => true
             | _ => false
             end
         | _ => false
         end
  | Stopped In_flight => definitive && preparation (sg_call s)
  | Stopped Out_of_attempts | Stopped Closed => false
  end.

Definition most_failures : nat := 20.

(** The failures with this one, without those before the question was on air. *)
Definition failures (s : signal) : nat :=
  S (sg_attempts s)
  - match sg_live_from s with
    | Some before => before
    | None => 0
    end.

Fixpoint doubled (times : nat) : nat :=
  match times with
  | 0 => 1
  | S less => 2 * doubled less
  end.

Definition longest_doubling : nat := 8.

Inductive after_failure :=
| Gives_up
| Again (seconds : nat).

(** [reconnected]: MASC came back while the attempt was on its way. *)
Definition failed (reconnected : bool) (s : signal) : after_failure :=
  if most_failures <=? failures s then Gives_up
  else if reconnected && live_call (cl_kind (sg_call s)) then Again 0
  else if failures s <=? longest_doubling then Again (doubled (failures s))
  else Again (doubled longest_doubling).

(** [before]: the attempts before one that did not reach MASC. Only then can
    the signal still be changed, and an earlier attempt can have arrived. *)
Definition still_unsent (before : option nat) (s : signal) : bool :=
  sg_unsent s
  || match before with
     | Some attempts => attempts =? sg_attempts s
     | None => false
     end.

(** Whether a call that failed before is made at once when MASC is back. *)
Definition retries_now (s : signal) : bool :=
  waits s && (0 <? sg_attempts s) && live_call (cl_kind (sg_call s)).

Theorem a_receipt_settles_what_a_loss_settles :
  forall s, settles false s = true -> settles true s = true.
Proof.
  intros s H. unfold settles in *.
  destruct (sg_state s) as [| why |]; [reflexivity | | discriminate H].
  destruct why; try discriminate H; exact H.
Qed.

Lemma doubling_grows :
  forall less more, less <= more -> doubled less <= doubled more.
Proof.
  intros less more H. induction H as [| bigger _ IH]; [apply le_n |].
  cbn [doubled]. lia.
Qed.

Theorem a_signal_is_not_tried_for_ever :
  forall reconnected s seconds,
    failed reconnected s = Again seconds ->
    failures s < 20 /\ seconds <= 256.
Proof.
  intros reconnected s seconds H. unfold failed in H.
  destruct (most_failures <=? failures s) eqn:Em; [discriminate H |].
  apply Nat.leb_gt in Em. unfold most_failures in Em.
  split; [exact Em |].
  destruct (reconnected && live_call (cl_kind (sg_call s)));
    [injection H as H; subst seconds; apply Nat.le_0_l |].
  destruct (failures s <=? longest_doubling) eqn:El.
  - injection H as H. subst seconds. apply Nat.leb_le in El.
    change 256 with (doubled longest_doubling).
    apply doubling_grows. exact El.
  - injection H as H. subst seconds.
    change 256 with (doubled longest_doubling). apply le_n.
Qed.

(** ---- An invitation to a panel ---- *)

Inductive opening :=
| Not_early       (* it was not made before its question went on the air *)
| Stays
| Goes_live.

(** Its question goes on the air. *)
Definition opened (s : signal) : opening :=
  if cl_early (sg_call s)
  then
    match sg_live_from s with
    | Some _ => Stays
    | None =>
        match sg_state s with
        | Waiting | Stopped Superseded | Stopped Out_of_attempts => Goes_live
        | Stopped _ | Delivered => Stays
        end
    end
  else Not_early.

Definition live (s : signal) : signal :=
  {| sg_call := sg_call s; sg_state := Waiting; sg_attempts := sg_attempts s;
     sg_live_from := Some (sg_attempts s); sg_unsent := sg_unsent s |}.

(** A private question that is on the air and that nobody can have. *)
Definition never_left (s : signal) : bool :=
  waits s && sg_unsent s
  && match cl_kind (sg_call s) with
     | Panel_ask => true
     | _ => false
     end
  && match sg_live_from s with
     | Some _ => true
     | None => false
     end.

(** [cue], [own] and [back]: that the station has the shared cue, the guest's
    own line and the return line that this was given, if any. *)
Definition moves_to_the_cue (cue own : bool) (back : option bool) (s : signal)
  : bool :=
  never_left s && cue && negb own
  && match back with
     | Some there => negb there
     | None => true
     end.

(** Whether it is worth another look before its time. *)
Definition wakes (cue own : bool) (back : option bool) (s : signal) : bool :=
  (never_left s && (sg_attempts s =? 0)
   && match back with
      | Some there => there
      | None => own
      end)
  || moves_to_the_cue cue own back s.

(** Whether a cue for a prepared answer came or can still come in time. *)
Definition cued (in_time : bool) (s : signal) : bool :=
  cl_early (sg_call s)
  && match sg_state s with
     | Delivered => true
     | Waiting => in_time
     | Stopped _ => false
     end.

Theorem a_question_on_the_air_has_all_its_attempts :
  forall s, failures (live s) = 1.
Proof.
  intros s. unfold failures, live. cbn [sg_attempts sg_live_from]. lia.
Qed.

Theorem a_sent_question_keeps_its_line :
  forall cue own back s,
    sg_unsent s = false ->
    moves_to_the_cue cue own back s = false /\ wakes cue own back s = false.
Proof.
  intros cue own back s H.
  assert (never_left s = false) as Hn.
  { unfold never_left. rewrite H, andb_false_r. reflexivity. }
  unfold wakes, moves_to_the_cue. rewrite Hn. split; reflexivity.
Qed.

(** ---- A receipt for another event ---- *)

Inductive watch :=
| Unconfirmed   (* the right receipt is still wanted *)
| Paused        (* the call may wait again *)
| Forgotten.

(** [holds]: the question still wants an answer, or the answer still stands. *)
Definition stands (holds : bool) (k : kind) : bool :=
  match k with
  | Panel_ask | Panel_reply => holds
  | _ => true
  end.

Definition paused (s : signal) (why : stop) : bool :=
  match cl_kind (sg_call s) with
  | Break_due | Break_reminder =>
      match why with
      | Primary_returned => true
      | _ => false
      end
  | Shift_prepare | Newsroom_brief =>
      match why with
      | Superseded => true
      | _ => false
      end
  | Panel_ask =>
      match opened s with
      | Goes_live => true
      | Not_early | Stays => false
      end
  | _ => false
  end.

Definition watched (holds : bool) (s : signal) : watch :=
  if stands holds (cl_kind (sg_call s))
  then
    match sg_state s with
    | Waiting => Unconfirmed
    | Stopped why => if paused s why then Paused
                     else if settles true s then Unconfirmed else Forgotten
    | Delivered => Forgotten
    end
  else Forgotten.

Theorem an_unconfirmed_signal_takes_its_receipt :
  forall holds s, watched holds s = Unconfirmed -> settles true s = true.
Proof.
  intros holds s H. unfold watched in H.
  destruct (stands holds (cl_kind (sg_call s))); [| discriminate H].
  destruct (sg_state s) as [| why |] eqn:S;
    [unfold settles; rewrite S; reflexivity | | discriminate H].
  destruct (paused s why); [discriminate H|].
  destruct (settles true s); [reflexivity|discriminate H].
Qed.

(** The sender may be cancelled while a live request needs its
    return line. The durable flag is cleared before the network call.
    A previous attempt may also have reached the recipient. Never
    classify either case from the absence of an answer. *)
Inductive interruption_of_preparation := No_interruption | Never_sent | Await_receipt.

Definition interrupt (attempt : nat) (s : signal) : interruption_of_preparation :=
  if waits s && preparation (sg_call s) && (sg_attempts s =? attempt)
  then if sg_unsent s then Never_sent else Await_receipt
  else No_interruption.

Theorem an_unclaimed_preparation_can_be_cancelled :
  forall c, preparation c = true -> interrupt 0 (added true c) = Never_sent.
Proof.
  intros c P. unfold interrupt, waits, added. cbn [sg_call sg_attempts sg_unsent sg_state].
  rewrite P. destruct (private_ask c), (story_cue c); reflexivity.
Qed.

Theorem only_the_same_preparation_can_be_interrupted :
  forall attempt s,
    interrupt attempt s <> No_interruption ->
    waits s = true /\ preparation (sg_call s) = true /\ sg_attempts s = attempt.
Proof.
  intros attempt s. unfold interrupt.
  destruct (waits s && preparation (sg_call s) && (sg_attempts s =? attempt)) eqn:E.
  - apply andb_true_iff in E as [E A]. apply Nat.eqb_eq in A.
    apply andb_true_iff in E. intuition.
  - intros H. contradiction.
Qed.

Theorem cancellation_cannot_prove_non_delivery :
  forall attempt s, interrupt attempt s = Never_sent -> sg_unsent s = true.
Proof.
  intros attempt s. unfold interrupt.
  destruct (waits s && preparation (sg_call s) && (sg_attempts s =? attempt));
    [destruct (sg_unsent s)|]; intros H; try discriminate; reflexivity.
Qed.

Theorem a_reserved_preparation_waits_for_its_receipt :
  forall s, waits s = true -> preparation (sg_call s) = true ->
    sg_unsent s = false -> interrupt (sg_attempts s) s = Await_receipt.
Proof.
  intros s W K U. unfold interrupt. rewrite W, K, U, Nat.eqb_refl. reflexivity.
Qed.

Theorem an_interrupted_preparation_can_only_settle :
  forall again s, sg_state s = Stopped In_flight -> preparation (sg_call s) = true ->
    requested again (Some s) = Leaves /\ needed (Some s) = false /\
    settles false s = false /\ settles true s = true /\
    watched true s = Unconfirmed.
Proof.
  intros again s S K. unfold preparation in K.
  assert (P : cl_kind (sg_call s) = Shift_prepare).
  { destruct (cl_kind (sg_call s)); try discriminate K. reflexivity. }
  unfold requested, needed, restorable, watched, paused, settles, preparation.
  rewrite S, P. repeat split.
Qed.

(** ---- For good ---- *)

Theorem a_delivered_signal_is_final :
  forall s,
    sg_state s = Delivered ->
    (forall again, requested again (Some s) = Leaves)
    /\ (forall definitive, settles definitive s = false)
    /\ (forall on_air early queued, due on_air early queued s = false)
    /\ (forall seen, may_send seen s = false)
    /\ opened s <> Goes_live
    /\ needed (Some s) = false.
Proof.
  intros s H.
  assert (waits s = false) as Hw by (unfold waits; rewrite H; reflexivity).
  split; [intros again; unfold requested; rewrite H; reflexivity |].
  split; [intros definitive; unfold settles; rewrite H; reflexivity |].
  split; [intros on_air early queued; unfold due; rewrite Hw; reflexivity |].
  split; [intros seen; unfold may_send; rewrite Hw; reflexivity |].
  split; [| unfold needed; rewrite H; reflexivity].
  unfold opened. rewrite H.
  destruct (cl_early (sg_call s)); [destruct (sg_live_from s) |];
    discriminate.
Qed.

Theorem a_signal_has_one_record :
  forall again s, requested again (Some s) <> Adds.
Proof.
  intros again s. unfold requested. destruct (sg_state s) as [| why |];
    [discriminate | | discriminate].
  destruct (restorable again (sg_call s) why); discriminate.
Qed.

Theorem what_gave_up_is_not_asked_again :
  forall again s,
    sg_state s = Stopped Out_of_attempts \/ sg_state s = Stopped Closed ->
    requested again (Some s) = Leaves.
Proof.
  intros again s H. unfold requested, restorable.
  destruct H as [H | H]; rewrite H; destruct (cl_kind (sg_call s));
    reflexivity.
Qed.

(** New leads and listener requests both go to the presenter's own line
    first. Only requests may use the requests line before the shared cue. *)
Inductive notice := From_wire | From_listener.

Definition using_line {line : Type} (there : line -> bool) (candidate : line)
  (other : line) : line :=
  if there candidate then candidate else other.

Definition presenter_line {line : Type} (there : line -> bool) (what : notice)
  (mic : option line) (requests cue : line) : line :=
  let shared :=
    match what with
    | From_wire => cue
    | From_listener => using_line there requests cue
    end in
  match mic with
  | Some own => using_line there own shared
  | None => shared
  end.

Theorem the_microphone_comes_first :
  forall (line : Type) (there : line -> bool) what own requests cue,
  there own = true ->
  presenter_line there what (Some own) requests cue = own.
Proof.
  intros line there what own requests cue H.
  unfold presenter_line, using_line. rewrite H. reflexivity.
Qed.

Theorem news_never_uses_the_requests_fallback :
  forall (line : Type) (there : line -> bool) (mic : option line) requests cue,
  presenter_line there From_wire mic requests cue =
  match mic with Some own => if there own then own else cue | None => cue end.
Proof. intros line there [own |] requests cue; reflexivity. Qed.

Theorem a_request_without_a_microphone :
  forall (line : Type) (there : line -> bool) requests cue,
  presenter_line there From_listener None requests cue =
  if there requests then requests else cue.
Proof. reflexivity. Qed.

(** ---- One absence over several station recordings ---- *)

(** Walk backwards from the last actual start. Only the immediately
    following bulletin can account for a reclaimed standby recording. *)
Record interruption := {
  was_standby : bool;
  was_skipped : bool;
  bulletin_at_cut : bool
}.

Definition reclaimed (edge : interruption) : bool :=
  was_standby edge && was_skipped edge && bulletin_at_cut edge.

Inductive history_step := Stop_here | Look_earlier | Before_bulletin | Find_call.

Definition trace (same aired fill automatic colleague : bool)
  (edge : interruption) : history_step :=
  if same && (aired || (fill && reclaimed edge)) then
    if fill then Find_call
    else if automatic then Look_earlier
    else if colleague then Before_bulletin else Stop_here
  else Stop_here.

Theorem an_interrupted_wait_only_crosses_a_bulletin_cut :
  forall same fill automatic colleague edge,
    trace same false fill automatic colleague edge <> Stop_here ->
    same = true /\ fill = true /\ was_standby edge = true /\ was_skipped edge = true /\
    bulletin_at_cut edge = true.
Proof.
  intros same fill automatic colleague edge. unfold trace.
  destruct (same && (false || (fill && reclaimed edge))) eqn:E.
  - unfold reclaimed in E. cbn [orb] in E. rewrite !andb_true_iff in E. tauto.
  - intro H. exfalso. apply H. reflexivity.
Qed.

Theorem only_a_covering_clip_can_have_the_call :
  forall same aired fill automatic colleague edge,
    trace same aired fill automatic colleague edge = Find_call <->
    same = true /\ (aired = true \/ reclaimed edge = true) /\ fill = true.
Proof.
  intros. unfold trace.
  destruct (same && (aired || (fill && reclaimed edge))) eqn:E.
  - rewrite andb_true_iff, orb_true_iff, andb_true_iff in E.
    destruct fill, automatic, colleague; intuition discriminate.
  - split; [discriminate|]. intros [S [A F]].
    assert (T : aired || reclaimed edge = true) by (apply orb_true_iff; exact A).
    rewrite S, F in E. cbn [andb] in E. rewrite T in E. discriminate E.
Qed.

Theorem only_a_colleagues_bulletin_carries_its_start :
  forall same aired fill automatic colleague edge,
    trace same aired fill automatic colleague edge = Before_bulletin ->
    same = true /\ aired = true /\ fill = false /\ automatic = false /\ colleague = true.
Proof.
  intros same aired fill automatic colleague edge H. unfold trace in H.
  destruct (same && (aired || (fill && reclaimed edge))) eqn:E; [|discriminate H].
  destruct fill, automatic, colleague; try discriminate H.
  apply andb_true_iff in E as [S A].
  cbn [andb] in A. rewrite orb_false_r in A.
  repeat split; assumption.
Qed.

(** A payload cannot move the start of the wait outside its own show
    or into the future. All three times have the same unit. *)
Definition waiting_since (first sent claimed : nat) : nat :=
  if (first <=? claimed) && (claimed <=? sent) then claimed else sent.

Theorem the_wait_cannot_start_after_the_call :
  forall first sent claimed, waiting_since first sent claimed <= sent.
Proof.
  intros. unfold waiting_since.
  destruct ((first <=? claimed) && (claimed <=? sent)) eqn:E; [|lia].
  apply andb_true_iff in E as [_ E]. apply Nat.leb_le. exact E.
Qed.

(** Keep the newest delivery id. Only a superseded predecessor can
    extend that same absence further into the past. *)
Definition earlier_wait (newest older : nat) (previous : state) : option nat :=
  match previous with
  | Stopped Superseded => Some (if older <=? newest then older else newest)
  | _ => None
  end.

Theorem only_a_superseded_call_extends_the_same_wait :
  forall newest older previous since,
    earlier_wait newest older previous = Some since ->
    previous = Stopped Superseded /\ since = Nat.min newest older.
Proof.
  intros newest older [|why|] since H; try discriminate H.
  destruct why; try discriminate H. split; [reflexivity|].
  unfold earlier_wait in H. destruct (older <=? newest) eqn:E; inversion H; subst.
  - apply Nat.leb_le in E. symmetry. apply Nat.min_r. exact E.
  - apply Nat.leb_gt in E. symmetry. apply Nat.min_l. lia.
Qed.

Definition absence (c : call) : bool :=
  match cl_kind c, cl_reason c with
  | Break_due, Idle | Break_due, Station_fill => true
  | _, _ => false
  end.

Inductive follow_up := Ignore_call | Keep_call | Resume_call.

Definition reconcile (covered : bool) (s : signal) : follow_up :=
  if absence (sg_call s) && negb covered
  then match requested false (Some s) with
       | Restores _ => Resume_call
       | Adds | Leaves => Keep_call
       end
  else Ignore_call.

Theorem a_later_song_cue_settles_the_absence :
  forall s, reconcile true s = Ignore_call.
Proof.
  intro s. unfold reconcile. cbn [negb]. rewrite andb_false_r. reflexivity.
Qed.

Theorem only_a_suspended_absence_is_resumed :
  forall covered s,
    reconcile covered s = Resume_call <->
    absence (sg_call s) = true /\ covered = false /\
    sg_state s = Stopped Primary_returned.
Proof.
  intros covered s. unfold reconcile.
  destruct (absence (sg_call s) && negb covered) eqn:E.
  - apply andb_true_iff in E as [A C]. apply negb_true_iff in C.
    assert (K : cl_kind (sg_call s) = Break_due).
    { unfold absence in A. destruct (cl_kind (sg_call s)); try discriminate A. reflexivity. }
    unfold requested. destruct (sg_state s) as [|why|].
    + intuition discriminate.
    + unfold restorable. rewrite K. destruct why; intuition discriminate.
    + intuition discriminate.
  - split; [discriminate|]. intros [A [C _]]. rewrite A, C in E. discriminate E.
Qed.

Definition reminder (delay now : nat) (received : option nat) : bool :=
  match received with
  | None => false
  | Some sent => (0 <? delay) && (delay <=? now - sent)
  end.

Theorem a_reminder_waits_for_the_receipt :
  forall delay now received, reminder delay now received = true <->
    exists sent, received = Some sent /\ 0 < delay /\ sent + delay <= now.
Proof.
  intros delay now [sent|].
  - unfold reminder. rewrite andb_true_iff, Nat.ltb_lt, Nat.leb_le.
    split.
    + intros [D E]. exists sent. split; [reflexivity|]. lia.
    + intros [other [Same [D E]]]. inversion Same; subst. lia.
  - split; [discriminate|intros [sent [H _]]; discriminate H].
Qed.

(** Once the call has its own delivery record, only a superseded call
    may be replaced. A reminder always names the actual receipt. A
    pre-break wait still needs its first post-song call. *)
Inductive pursuit := Call_once | Leave_alone | Check_receipt.

Definition pursue (waiting after_song same : bool) (known : option state) : pursuit :=
  match known with
  | None => if waiting && negb after_song then Leave_alone else Call_once
  | Some Delivered => Check_receipt
  | Some (Stopped Superseded) => if same then Leave_alone else Call_once
  | Some _ => Leave_alone
  end.

Theorem only_a_superseded_call_can_be_replaced :
  forall waiting after_song same known,
    pursue waiting after_song same (Some known) = Call_once ->
    known = Stopped Superseded /\ same = false.
Proof.
  intros waiting after_song same [|why|] H; try discriminate H.
  destruct why; try discriminate H.
  destruct same; [discriminate H|]. split; reflexivity.
Qed.

Theorem checking_a_receipt_requires_delivery :
  forall waiting after_song same known,
    pursue waiting after_song same known = Check_receipt ->
    known = Some Delivered.
Proof.
  intros waiting after_song same [[|why|]|] H.
  - discriminate H.
  - destruct why; try discriminate H. destruct same; discriminate H.
  - reflexivity.
  - unfold pursue in H. destruct (waiting && negb after_song); discriminate H.
Qed.

Theorem the_first_gap_after_a_song_needs_a_call :
  forall waiting same, pursue waiting true same None = Call_once.
Proof. intros [] same; reflexivity. Qed.

(** An intervening delivered song cue has settled an earlier absence.
    A new break needs its own call, never another request for the
    already settled anchor. *)
Definition fresh_break (after_song same_anchor : bool) : bool :=
  after_song && negb same_anchor.

Theorem a_song_reopens_only_a_new_break :
  forall after_song same_anchor,
    fresh_break after_song same_anchor = true <->
    after_song = true /\ same_anchor = false.
Proof.
  intros. unfold fresh_break. rewrite andb_true_iff, negb_true_iff. reflexivity.
Qed.

(** A later edition may have replaced the calendar while the earlier
    delivery was returning. Only its definitive outcome is known. *)
Theorem a_calendar_receipt_survives_replacement :
  forall s definitive, sg_state s = Stopped Superseded ->
    cl_kind (sg_call s) = Newsroom_brief ->
    cl_reason (sg_call s) = Calendar_review ->
    settles definitive s = definitive.
Proof.
  intros s definitive H K R. unfold settles.
  rewrite H, K, R. apply andb_true_r.
Qed.

Theorem a_calendar_receipt_does_not_change_an_earlier_receipt :
  forall s, sg_state s = Delivered -> settles true s = false.
Proof. intros s H. unfold settles. rewrite H. reflexivity. Qed.

Theorem a_newsroom_retry_requires_a_missing_notice :
  forall s, cl_kind (sg_call s) = Newsroom_brief ->
    (needed (Some s) = true <-> requested true (Some s) <> Leaves).
Proof.
  intros s H. unfold needed, requested.
  destruct (sg_state s) as [|why|].
  - intuition discriminate.
  - unfold restorable. rewrite H. destruct why; intuition discriminate.
  - intuition discriminate.
Qed.

(** The host attests one delivery to a Keeper. A tool argument cannot
    supply that authority, or omit it to open an entire collection. *)
From Stdlib Require Import String.

Inductive admission :=
| Ordinary
| Attested (event : string)
| Unverified
| Unasked.

Definition verify (requested grant : option string) :=
  match requested, grant with
  | None, None => Ordinary
  | None, Some _ => Unasked
  | Some _, None => Unverified
  | Some id, Some given =>
      if negb (String.eqb id EmptyString) && String.eqb id given
      then Attested given else Unverified
  end.

Theorem an_attested_delivery_is_the_exact_nonempty_request :
  forall requested grant id, verify requested grant = Attested id <->
    requested = Some id /\ grant = Some id /\ id <> EmptyString.
Proof.
  intros [request |] [given |] id; unfold verify.
  - split.
    + destruct (negb (String.eqb request EmptyString) && String.eqb request given) eqn:E;
        [| discriminate].
      intros H. injection H as H. subst id.
      rewrite andb_true_iff, negb_true_iff, String.eqb_neq, String.eqb_eq in E.
      destruct E as [N Same]. subst request. auto.
    + intros [R [G N]]. injection R as R. injection G as G.
      subst request given. apply String.eqb_neq in N.
      now rewrite N, String.eqb_refl.
  - split; [discriminate |]. intros [_ [G _]]. discriminate.
  - split; [discriminate |]. intros [R _]. discriminate.
  - split; [discriminate |]. intros [R _]. discriminate.
Qed.

Theorem a_delivery_cannot_turn_into_an_ordinary_request :
  forall requested id, verify requested (Some id) <> Ordinary.
Proof.
  intros [request |] id; unfold verify.
  - destruct (negb (String.eqb request EmptyString) && String.eqb request id);
      discriminate.
  - discriminate.
Qed.
