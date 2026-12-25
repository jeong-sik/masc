(** Programmes of others that a radio station listens to.

    The station fetches the first minutes of an episode, has them transcribed
    by a paid service, and lets its newsroom read the words for a while. This
    says when an episode may be fetched, what is known about it after the
    program stopped halfway, how long the words are kept, and what a presenter
    gets to see. Instants are numbers that are only compared with each other. *)

From Stdlib Require Import List Bool Arith Lia.
Import ListNotations.

(** ---- One episode ---- *)

Inductive source :=
| Podcast   (* the episode stays in the feed and can be fetched again *)
| Live.     (* a broadcast is gone once it was on the air *)

Inductive ending :=
| Heard
| No_transcript   (* the service was asked and gave none *)
| Unanswered      (* it was handed over, and nobody read the answer *)
| Missed.         (* a broadcast that nobody listened to *)

Inductive episode :=
| Fetching
| Nothing_sent    (* there is no recording, or it did not leave the station *)
| Handed_over     (* written before the recording is handed over *)
| Over (e : ending).

Definition may_start (s : source) (known : option episode) : bool :=
  match known with
  | None => true
  | Some e =>
      match e with
      | Nothing_sent =>
          match s with
          | Podcast => true
          | Live => false
          end
      | Fetching | Handed_over | Over _ => false
      end
  end.

(** What the command that hands a recording over says when it is done. *)
Inductive reply :=
| Transcript
| Refusal          (* the recording may have been sent *)
| Nothing_left.    (* the recording was certainly not sent *)

Definition answered (r : reply) : episode :=
  match r with
  | Transcript => Over Heard
  | Refusal => Over No_transcript
  | Nothing_left => Nothing_sent
  end.

(** What a program that starts makes of an episode that the one before it left
    behind. *)
Definition settled (e : episode) : episode :=
  match e with
  | Fetching => Nothing_sent
  | Nothing_sent => Nothing_sent
  | Handed_over => Over Unanswered
  | Over o => Over o
  end.

(** ---- A run with any number of restarts ---- *)

Inductive work :=
| Idle
| Getting
| Handing    (* the handover is written down, the command has not started *)
| Waiting.   (* the command has started *)

Record world := {
  w_known : option episode;   (* on disk *)
  w_work : work;              (* in memory *)
  w_running : nat;            (* commands that can still deliver *)
  w_delivered : nat
}.

Inductive event :=
| Starts
| Fetch_fails
| Fetched
| Launches
| Delivers
| Replies (r : reply)
| Restarts.

(** An event that cannot happen changes nothing. A command that was started may
    deliver even after the program that started it is gone. One that says that
    nothing left has not delivered and will not. *)
Definition step (s : source) (ev : event) (w : world) : world :=
  match ev with
  | Starts =>
      match w_work w with
      | Idle =>
          if may_start s (w_known w)
          then {| w_known := Some Fetching; w_work := Getting;
                  w_running := w_running w; w_delivered := w_delivered w |}
          else w
      | Getting | Handing | Waiting => w
      end
  | Fetch_fails =>
      match w_work w with
      | Getting =>
          {| w_known := Some Nothing_sent; w_work := Idle;
             w_running := w_running w; w_delivered := w_delivered w |}
      | Idle | Handing | Waiting => w
      end
  | Fetched =>
      match w_work w with
      | Getting =>
          {| w_known := Some Handed_over; w_work := Handing;
             w_running := w_running w; w_delivered := w_delivered w |}
      | Idle | Handing | Waiting => w
      end
  | Launches =>
      match w_work w with
      | Handing =>
          {| w_known := w_known w; w_work := Waiting;
             w_running := S (w_running w); w_delivered := w_delivered w |}
      | Idle | Getting | Waiting => w
      end
  | Delivers =>
      match w_running w with
      | S n =>
          {| w_known := w_known w; w_work := w_work w;
             w_running := n; w_delivered := S (w_delivered w) |}
      | O => w
      end
  | Replies r =>
      match w_work w with
      | Waiting =>
          match r with
          | Transcript | Refusal =>
              {| w_known := Some (answered r); w_work := Idle;
                 w_running := w_running w; w_delivered := w_delivered w |}
          | Nothing_left =>
              match w_running w with
              | S n =>
                  {| w_known := Some (answered r); w_work := Idle;
                     w_running := n; w_delivered := w_delivered w |}
              | O => w
              end
          end
      | Idle | Getting | Handing => w
      end
  | Restarts =>
      {| w_known := option_map settled (w_known w); w_work := Idle;
         w_running := w_running w; w_delivered := w_delivered w |}
  end.

Definition fresh : world :=
  {| w_known := None; w_work := Idle; w_running := 0; w_delivered := 0 |}.

Definition run (s : source) (events : list event) (w : world) : world :=
  fold_left (fun w ev => step s ev w) events w.

(** Deliveries that were made or can still be made without another start. *)
Definition at_stake (w : world) : nat :=
  w_delivered w + w_running w
  + match w_work w with
    | Handing => 1
    | Idle | Getting | Waiting => 0
    end.

Definition sound (w : world) : Prop :=
  match w_known w with
  | None => w_work w = Idle /\ at_stake w = 0
  | Some e =>
      match e with
      | Nothing_sent => w_work w = Idle /\ at_stake w = 0
      | Fetching => w_work w = Getting /\ at_stake w = 0
      | Handed_over =>
          (w_work w = Handing \/ w_work w = Waiting) /\ at_stake w <= 1
      | Over _ => w_work w = Idle /\ at_stake w <= 1
      end
  end.

Lemma a_step_keeps_it_sound : forall s ev w, sound w -> sound (step s ev w).
Proof.
  intros s ev [known doing running delivered] H.
  unfold sound, step, at_stake in *.
  destruct known as [e | ]; [destruct e as [ | | | over] | ];
    simpl in H; destruct H as [Hwork Hstake];
    [ subst doing | subst doing | destruct Hwork; subst doing
    | subst doing | subst doing ];
    destruct ev as [ | | | | | r | ]; try destruct r; destruct s;
    destruct running as [ | n]; simpl in *;
    repeat split; try reflexivity; try lia; auto.
Qed.

Lemma a_run_keeps_it_sound : forall s events w,
  sound w -> sound (run s events w).
Proof.
  intros s events. unfold run.
  induction events as [ | ev events IH]; intros w H; simpl.
  - exact H.
  - apply IH. apply a_step_keeps_it_sound. exact H.
Qed.

(** In whatever order things happen, and however often the program is started
    again, an episode is delivered at most once. This counts what the command
    delivers. The server behind it may pass a recording on to a second paid
    service when the first one fails. *)
Theorem an_episode_is_delivered_at_most_once : forall s events,
  w_delivered (run s events fresh) <= 1.
Proof.
  intros s events.
  assert (H : sound (run s events fresh)).
  { apply a_run_keeps_it_sound.
    unfold sound, at_stake, fresh. simpl. split; reflexivity. }
  revert H. destruct (run s events fresh) as [known doing running delivered].
  unfold sound, at_stake. simpl.
  destruct known as [e | ]; [destruct e as [ | | | over] | ]; simpl;
    intros [_ H]; destruct doing; simpl in H; lia.
Qed.

(** A podcast that did not leave the station is heard on the next try. *)
Theorem a_podcast_is_heard_on_a_second_try :
  run Podcast
    [Starts; Fetched; Launches; Replies Nothing_left;
     Starts; Fetched; Launches; Delivers; Replies Transcript] fresh
  = {| w_known := Some (Over Heard); w_work := Idle;
       w_running := 0; w_delivered := 1 |}.
Proof. reflexivity. Qed.

(** The same program, if it wrote the handover down only with the answer. *)
Definition late_step (s : source) (ev : event) (w : world) : world :=
  match ev with
  | Fetched =>
      match w_work w with
      | Getting =>
          {| w_known := w_known w; w_work := Handing;
             w_running := w_running w; w_delivered := w_delivered w |}
      | Idle | Handing | Waiting => w
      end
  | Starts | Fetch_fails | Launches | Delivers | Replies _ | Restarts =>
      step s ev w
  end.

Theorem written_down_with_the_answer_it_is_paid_for_twice :
  w_delivered
    (fold_left (fun w ev => late_step Podcast ev w)
       [Starts; Fetched; Launches; Delivers; Restarts;
        Starts; Fetched; Launches; Delivers] fresh) = 2.
Proof. reflexivity. Qed.

(** ---- A broadcast at its time ---- *)

Inductive call :=
| Wait
| Listen
| Miss
| Past.

(** [slack] is how late the station may be and still hear the beginning. *)
Definition live_call (slack now starts : nat) (known : option episode) : call :=
  match known with
  | Some _ => Past
  | None =>
      if now <? starts then Wait
      else if now <? starts + slack then Listen
      else Miss
  end.

Theorem a_broadcast_is_heard_from_its_start : forall slack now starts known,
  live_call slack now starts known = Listen ->
  starts <= now /\ now < starts + slack /\ may_start Live known = true.
Proof.
  intros slack now starts [e | ]; unfold live_call; [discriminate | ].
  destruct (Nat.ltb_spec now starts) as [Early | Begun]; [discriminate | ].
  destruct (Nat.ltb_spec now (starts + slack)) as [In_time | Late];
    [ | discriminate].
  intros _. split; [exact Begun | split; [exact In_time | reflexivity]].
Qed.

Theorem a_broadcast_that_began_too_long_ago_is_missed :
  forall slack now starts,
  starts + slack <= now -> live_call slack now starts None = Miss.
Proof.
  intros slack now starts H. unfold live_call.
  destruct (Nat.ltb_spec now starts) as [Early | Begun]; [lia | ].
  destruct (Nat.ltb_spec now (starts + slack)) as [In_time | Late];
    [lia | reflexivity].
Qed.

Theorem a_broadcast_is_called_once : forall slack now starts e,
  live_call slack now starts (Some e) = Past.
Proof. intros slack now starts e. reflexivity. Qed.

(** ---- The words ---- *)

Inductive decision (piece : Type) :=
| Wrote (p : piece)
| Passed_over.
Arguments Wrote {piece} _.
Arguments Passed_over {piece}.

(** What the station has of an episode that it heard. The passage is what the
    piece of the newsroom rests on. *)
Record kept (text piece : Type) := {
  k_until : nat;
  k_text : option text;
  k_passage : option text;
  k_decision : option (decision piece)
}.
Arguments k_until {text piece} _.
Arguments k_text {text piece} _.
Arguments k_passage {text piece} _.
Arguments k_decision {text piece} _.
Arguments Build_kept {text piece} _ _ _ _.

(** [chosen] says that the programme is still in the settings. *)
Definition in_use (now : nat) (chosen : bool) (ends : nat) : bool :=
  chosen && (now <? ends).

Lemma in_use_iff : forall now chosen ends,
  in_use now chosen ends = true <-> chosen = true /\ now < ends.
Proof.
  intros now chosen ends. unfold in_use.
  rewrite andb_true_iff, Nat.ltb_lt. split; intros H; exact H.
Qed.

(** The words go. What the newsroom made of them stays. *)
Definition tidied {text piece : Type} (now : nat) (chosen : bool)
    (k : kept text piece) : kept text piece :=
  if in_use now chosen (k_until k)
  then k
  else {| k_until := k_until k; k_text := None; k_passage := None;
          k_decision := k_decision k |}.

Theorem no_words_are_left_after_their_time :
  forall (text piece : Type) now chosen (k : kept text piece),
  chosen = false \/ k_until k <= now ->
  k_text (tidied now chosen k) = None /\ k_passage (tidied now chosen k) = None.
Proof.
  intros text piece now chosen k H. unfold tidied.
  destruct (in_use now chosen (k_until k)) eqn:Use.
  - apply in_use_iff in Use. destruct Use as [Chosen Early].
    destruct H as [H | H]; [congruence | lia].
  - split; reflexivity.
Qed.

Theorem what_the_newsroom_decided_stays :
  forall (text piece : Type) now chosen (k : kept text piece),
  k_decision (tidied now chosen k) = k_decision k.
Proof.
  intros text piece now chosen k. unfold tidied.
  destruct (in_use now chosen (k_until k)); reflexivity.
Qed.

(** ---- What the newsroom makes of them ---- *)

Inductive verdict (text piece : Type) :=
| Writes (p : piece) (passage : text)
| Passes.
Arguments Writes {text piece} _ _.
Arguments Passes {text piece}.

(** The newsroom decides once, and on words that it can read. *)
Definition decided {text piece : Type} (now : nat) (chosen : bool)
    (v : verdict text piece) (k : kept text piece)
  : option (kept text piece) :=
  if in_use now chosen (k_until k)
  then match k_decision k with
       | Some _ => None
       | None =>
           match k_text k with
           | Some words =>
               match v with
               | Writes p passage =>
                   Some {| k_until := k_until k; k_text := Some words;
                           k_passage := Some passage;
                           k_decision := Some (Wrote p) |}
               | Passes =>
                   Some {| k_until := k_until k; k_text := Some words;
                           k_passage := None;
                           k_decision := Some Passed_over |}
               end
           | None => None
           end
       end
  else None.

Theorem nobody_decides_on_words_that_are_gone :
  forall (text piece : Type) now chosen v (k made : kept text piece),
  decided now chosen v k = Some made ->
  chosen = true /\ now < k_until k /\ k_text k <> None.
Proof.
  intros text piece now chosen v k made. unfold decided.
  destruct (in_use now chosen (k_until k)) eqn:Use; [ | discriminate].
  destruct (k_decision k) as [d | ]; [discriminate | ].
  destruct (k_text k) as [words | ]; [ | discriminate].
  intros _. apply in_use_iff in Use. destruct Use as [Chosen Early].
  split; [exact Chosen | split; [exact Early | discriminate]].
Qed.

Theorem the_newsroom_decides_once :
  forall (text piece : Type) now chosen v (k made : kept text piece)
         later still other,
  decided now chosen v k = Some made ->
  decided later still other made = None.
Proof.
  intros text piece now chosen v k made later still other.
  assert (Decided : decided now chosen v k = Some made ->
                    exists d, k_decision made = Some d).
  { unfold decided.
    destruct (in_use now chosen (k_until k)); [ | discriminate].
    destruct (k_decision k) as [d | ]; [discriminate | ].
    destruct (k_text k) as [words | ]; [ | discriminate].
    destruct v as [p passage | ]; intros H; injection H as H; subst made;
      eexists; reflexivity. }
  intros H. destruct (Decided H) as [d Hd]. unfold decided. rewrite Hd.
  destruct (in_use later still (k_until made)); reflexivity.
Qed.

(** ---- What a presenter gets ---- *)

(** A piece without its passage cannot be compared with anything, so nobody
    could accept a script about it. *)
Definition offered {text piece : Type} (now : nat) (chosen : bool)
    (k : kept text piece) : option piece :=
  if in_use now chosen (k_until k)
  then match k_passage k with
       | Some _ =>
           match k_decision k with
           | Some made =>
               match made with
               | Wrote p => Some p
               | Passed_over => None
               end
           | None => None
           end
       | None => None
       end
  else None.

Theorem only_what_the_newsroom_wrote_is_offered :
  forall (text piece : Type) now chosen (k : kept text piece) p,
  offered now chosen k = Some p ->
  k_decision k = Some (Wrote p) /\ k_passage k <> None /\
  chosen = true /\ now < k_until k.
Proof.
  intros text piece now chosen k p. unfold offered.
  destruct (in_use now chosen (k_until k)) eqn:Use; [ | discriminate].
  destruct (k_passage k) as [passage | ]; [ | discriminate].
  destruct (k_decision k) as [d | ]; [ | discriminate].
  destruct d as [q | ]; [ | discriminate].
  intros H. injection H as H. subst q.
  split; [reflexivity | split; [discriminate | ]].
  apply in_use_iff. exact Use.
Qed.

(** A programme that left the settings and came back brings no old piece with
    it: the passage is gone. *)
Theorem what_was_tidied_away_is_not_offered_again :
  forall (text piece : Type) now chosen (k : kept text piece) later still,
  chosen = false \/ k_until k <= now ->
  offered later still (tidied now chosen k) = None.
Proof.
  intros text piece now chosen k later still H.
  destruct (no_words_are_left_after_their_time text piece now chosen k H)
    as [_ Gone].
  unfold offered. rewrite Gone.
  destruct (in_use later still (k_until (tidied now chosen k))); reflexivity.
Qed.

(** Whatever was said in the programme, a presenter is offered the same. Only
    whether there still is a passage counts. *)
Theorem the_transcript_does_not_reach_a_presenter :
  forall (text other piece : Type) now chosen
         (a : kept text piece) (b : kept other piece),
  k_until a = k_until b -> k_decision a = k_decision b ->
  (k_passage a = None <-> k_passage b = None) ->
  offered now chosen a = offered now chosen b.
Proof.
  intros text other piece now chosen a b Until Decision. unfold offered.
  rewrite Until, Decision.
  destruct (k_passage a) as [s | ]; destruct (k_passage b) as [t | ];
    intros [There Back].
  - reflexivity.
  - discriminate (Back eq_refl).
  - discriminate (There eq_refl).
  - reflexivity.
Qed.

(** A station that hands on the words while there is no piece. *)
Definition hands_the_words_on {text : Type} (now : nat) (chosen : bool)
    (k : kept text text) : option text :=
  match k_decision k with
  | Some _ => offered now chosen k
  | None => k_text k
  end.

Theorem handed_on_the_transcript_would_reach_a_presenter :
  exists a b : kept nat nat,
  k_until a = k_until b /\ k_decision a = k_decision b /\
  (k_passage a = None <-> k_passage b = None) /\
  hands_the_words_on 0 true a <> hands_the_words_on 0 true b.
Proof.
  exists (Build_kept 1 (Some 1) None None), (Build_kept 1 (Some 2) None None).
  split; [reflexivity | split; [reflexivity | ]].
  split; [split; intros _; reflexivity | ].
  intros H. vm_compute in H. discriminate H.
Qed.
