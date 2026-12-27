(** What a presenter's desk may ask for AFTER a clock cut.
    The clock has already settled the queue and begun the chosen sound.
    Nothing here can hold it, replace it or extend a programme. *)

From Stdlib Require Import Bool Arith Lia.

(** A show is not signed off just because somebody submitted copy.
    [spoken] means this assignment's last check-in was a complete line
    reaching into the closing window. A listener can still need a reply. *)
Definition signed_off (closing covering spoken listener question : bool) : bool :=
  closing && covering && spoken && negb listener && negb question.

Theorem a_listener_or_question_keeps_the_presenter :
  forall closing covering spoken listener question,
    signed_off closing covering spoken listener question = true <->
    closing = true /\ covering = true /\ spoken = true /\
    listener = false /\ question = false.
Proof.
  intros. unfold signed_off.
  rewrite !andb_true_iff, !negb_true_iff. tauto.
Qed.

(** The head of the programme's script queue owns the review or
    rewrite invitation. A failed attempt cannot indefinitely silence
    a presenter. A receipt alone does not answer a later call. *)
Inductive progress := Lost | Unsent | Received.

Definition sending (attempts : nat) : progress :=
  if attempts <=? 0 then Unsent else Lost.

Theorem an_unsuccessful_attempt_releases_the_desk :
  forall attempts, sending attempts = Lost <-> 0 < attempts.
Proof.
  intro attempts. unfold sending.
  destruct (attempts <=? 0) eqn:E.
  - apply Nat.leb_le in E. split; [discriminate|lia].
  - apply Nat.leb_gt in E. split; [intro; exact E|reflexivity].
Qed.

Definition holds_turn (review rewriting own : bool) (delivery : progress)
  (already_playing substantial : bool) : bool :=
  if review || (rewriting && own)
  then match delivery with
       | Lost => false
       | Unsent => negb rewriting || already_playing
       | Received => already_playing || (negb rewriting && substantial)
       end
  else false.

Theorem a_lost_invitation_does_not_silence_the_desk :
  forall review rewriting own playing substantial,
    holds_turn review rewriting own Lost playing substantial = false.
Proof.
  intros. unfold holds_turn. destruct (review || (rewriting && own)); reflexivity.
Qed.

Theorem a_rewrite_only_covers_what_was_already_playing :
  forall review own delivery playing substantial,
    holds_turn review true own delivery playing substantial = true ->
    playing = true.
Proof.
  intros review own delivery playing substantial.
  unfold holds_turn. destruct (review || (true && own)); [|discriminate].
  destruct delivery, playing; cbn; intuition discriminate.
Qed.

Inductive decision :=
| No_presenter
| Stage_in_use
| In_conversation
| With_editor
| After_stop
| Signed_off
| Guest_missed
| Call_presenter.

Definition decide (active stage question reviewing stopped covered missed : bool)
  : decision :=
  if negb active then No_presenter
  else if stage then Stage_in_use
  else if question then In_conversation
  else if reviewing then With_editor
  else if stopped then After_stop
  else if covered then Signed_off
  else if missed then Guest_missed
  else Call_presenter.

Theorem a_call_needs_the_floor :
  forall active stage question reviewing stopped covered missed,
    decide active stage question reviewing stopped covered missed = Call_presenter <->
    active = true /\ stage = false /\ question = false /\ reviewing = false /\
    stopped = false /\ covered = false /\ missed = false.
Proof.
  intros active stage question reviewing stopped covered missed.
  unfold decide.
  destruct active; cbn [negb]; [|intuition discriminate].
  destruct stage; [intuition discriminate|].
  destruct question; [intuition discriminate|].
  destruct reviewing; [intuition discriminate|].
  destruct stopped; [intuition discriminate|].
  destruct covered; [intuition discriminate|].
  destruct missed; intuition discriminate.
Qed.

(** A voice on its own may prompt the presenter to write another line
    without starting a timer or summoning a substitute. *)
Definition solo (own standalone audible queued pending listener : bool) : bool :=
  own && standalone && audible && negb queued && negb pending && negb listener.

Theorem the_next_line_must_be_free :
  forall own standalone audible queued pending listener,
    solo own standalone audible queued pending listener = true <->
    own = true /\ standalone = true /\ audible = true /\
    queued = false /\ pending = false /\ listener = false.
Proof.
  intros. unfold solo. rewrite !andb_true_iff, !negb_true_iff. tauto.
Qed.

(** The caller supplies one unit for all these times, including the
    minimum remaining interval for a useful reminder. The lead belongs
    to the station. Only a missing script can prompt another call. *)
Inductive song_cue := Quiet | Write_next | Before_end | Remind.

Definition while_playing (eligible ready : bool)
  (left lead delay minimum : nat) (elapsed : option nat) : song_cue :=
  if eligible && negb ready && (0 <? left)
  then if lead <? left then Write_next
       else match elapsed with
            | None => Before_end
            | Some age =>
                if (0 <? delay) && (minimum <? left) && (delay <=? age)
                then Remind else Quiet
            end
  else Quiet.

Theorem no_song_cue_for_a_ready_script :
  forall eligible left lead delay minimum elapsed,
    while_playing eligible true left lead delay minimum elapsed = Quiet.
Proof. intros. destruct eligible; reflexivity. Qed.

Theorem a_reminder_follows_a_real_call :
  forall eligible ready left lead delay minimum elapsed,
    while_playing eligible ready left lead delay minimum elapsed = Remind <->
    eligible = true /\ ready = false /\ minimum < left /\ left <= lead /\
    0 < delay /\ exists age, elapsed = Some age /\ delay <= age.
Proof.
  intros eligible ready left lead delay minimum elapsed.
  unfold while_playing.
  destruct (eligible && negb ready && (0 <? left)) eqn:A.
  - rewrite !andb_true_iff, negb_true_iff, Nat.ltb_lt in A.
    destruct (lead <? left) eqn:L.
    + apply Nat.ltb_lt in L. split; [discriminate|]. intros [_ [_ [_ [B _]]]]. lia.
    + apply Nat.ltb_ge in L. destruct elapsed as [age|].
      * destruct ((0 <? delay) && (minimum <? left) && (delay <=? age)) eqn:D.
        -- rewrite !andb_true_iff, !Nat.ltb_lt, Nat.leb_le in D.
           split; [|reflexivity]. intro. destruct A as [[A B] _]. destruct D as [[C E] F].
           repeat split; try assumption. exists age. auto.
        -- split; [discriminate|]. intros [_ [_ [M [_ [P [n [N G]]]]]]].
           inversion N; subst. rewrite !andb_false_iff, !Nat.ltb_ge, Nat.leb_gt in D. lia.
      * split; [discriminate|]. intros [_ [_ [_ [_ [_ [n [N _]]]]]]]. discriminate N.
  - split; [discriminate|]. intros [E [R [M _]]].
    rewrite E, R in A. cbn [negb andb] in A. apply Nat.ltb_ge in A. lia.
Qed.

(** A substitute gets one opening. A live contribution, another offer
    or insufficient room stops the invitation. *)
Definition offer_relief (away queued can_fit outstanding : bool)
  (delay now : nat) (since : option nat) : bool :=
  match since with
  | None => false
  | Some start =>
      away && negb queued && can_fit && negb outstanding &&
      (0 <? delay) && (delay <=? now - start)
  end.

Theorem relief_respects_the_queue_and_wait :
  forall away queued fits outstanding delay now since,
    offer_relief away queued fits outstanding delay now since = true ->
    away = true /\ queued = false /\ fits = true /\ outstanding = false /\
    0 < delay /\ exists start, since = Some start /\ start + delay <= now.
Proof.
  intros away queued fits outstanding delay now [start|] H; [|discriminate H].
  unfold offer_relief in H.
  rewrite !andb_true_iff, !negb_true_iff, Nat.ltb_lt, Nat.leb_le in H.
  destruct H as [[[[[A Q] F] O] D] W].
  repeat split; try assumption. exists start. split; [reflexivity|lia].
Qed.
