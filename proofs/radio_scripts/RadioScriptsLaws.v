(** Who reads the words of a radio station before they go on the air.

    A presenter, a newsreader or a guest writes a script. An editor who did not
    write it accepts it or sends it back, and then its author writes it anew.
    The station records an accepted one and queues it. This says what may be
    done to a script, whose turn it is at the editor, and what a script keeps
    for itself until it was played. *)

From Stdlib Require Import String Bool List Arith Lia.
Import ListNotations.

Inductive state :=
| In_review
| Sent_back
| Queued
| Cancelled.

Inductive decision :=
| Approve
| Revise
| Reselect.

Record script := {
  sc_id : string;
  sc_author : string;
  sc_programme : string;
  sc_state : state;
  sc_revision : nat;
  sc_decision : option decision   (* on this revision *)
}.

Definition outstanding (s : script) : bool :=
  match sc_state s with
  | In_review | Sent_back => true
  | Queued | Cancelled => false
  end.

(** No patch could judge these words. They are back with their author without
    a decision. The author may still change them, but nothing waits for them. *)
Definition unjudged (s : script) : bool :=
  match sc_state s, sc_decision s with
  | Sent_back, None => true
  | Sent_back, Some _ | In_review, _ | Queued, _ | Cancelled, _ => false
  end.

(** It keeps its place among the scripts of its programme. *)
Definition keeps_place (s : script) : bool := outstanding s && negb (unjudged s).

Definition accepts (d : decision) : bool :=
  match d with
  | Approve => true
  | Revise | Reselect => false
  end.

Definition accepted (s : script) : bool :=
  match sc_decision s with
  | Some d => accepts d
  | None => false
  end.

(** The editor has decided. Only the sound is missing. *)
Definition to_record (s : script) : bool :=
  match sc_state s with
  | In_review => accepted s
  | Sent_back | Queued | Cancelled => false
  end.

(** ---- What may be done to one ---- *)

Definition moved (to : state) (s : script) : script :=
  {| sc_id := sc_id s; sc_author := sc_author s;
     sc_programme := sc_programme s; sc_state := to;
     sc_revision := sc_revision s; sc_decision := sc_decision s |}.

Definition after (d : decision) : state :=
  match d with
  | Approve => In_review
  | Revise | Reselect => Sent_back
  end.

(** An accepted script can still be sent back while it has no sound. *)
Definition decided (d : decision) (s : script) : option script :=
  match sc_state s with
  | In_review =>
      Some {| sc_id := sc_id s; sc_author := sc_author s;
              sc_programme := sc_programme s;
              sc_state := after d; sc_revision := sc_revision s;
              sc_decision := Some d |}
  | Sent_back | Queued | Cancelled => None
  end.

(** Only a song that the presenter picked can be changed for another. *)
Definition other_song_possible (song request : bool) : bool :=
  song && negb request.

Definition revised (s : script) : option script :=
  match sc_state s with
  | Sent_back =>
      Some {| sc_id := sc_id s; sc_author := sc_author s;
              sc_programme := sc_programme s; sc_state := In_review;
              sc_revision := S (sc_revision s); sc_decision := None |}
  | In_review | Queued | Cancelled => None
  end.

(** Accepted again without a word, the first decision stays as it was. *)
Definition decides_anew (said : bool) (s : script) : bool :=
  said || negb (to_record s).

Definition queued (s : script) : option script :=
  if to_record s then Some (moved Queued s) else None.

(** [heard]: its words have started on the air. *)
Definition withdrawn (heard : bool) (s : script) : option script :=
  match sc_state s with
  | In_review | Sent_back => Some (moved Cancelled s)
  | Queued => if heard then None else Some (moved Cancelled s)
  | Cancelled => None
  end.

Theorem what_is_over_stays_over : forall s,
  sc_state s = Cancelled ->
  (forall d, decided d s = None) /\ revised s = None /\ queued s = None
  /\ (forall heard, withdrawn heard s = None).
Proof.
  intros s H. unfold decided, revised, queued, to_record, withdrawn.
  rewrite H. split; [intros d; reflexivity |]. split; [reflexivity |].
  split; [reflexivity |]. intros heard. reflexivity.
Qed.

Theorem heard_words_stay : forall s,
  sc_state s = Queued ->
  (forall d, decided d s = None) /\ revised s = None
  /\ withdrawn true s = None.
Proof.
  intros s H. unfold decided, revised, withdrawn.
  rewrite H. split; [intros d; reflexivity |]. split; reflexivity.
Qed.

Theorem only_accepted_words_are_queued : forall s q,
  queued s = Some q ->
  sc_state s = In_review /\ sc_decision s = Some Approve
  /\ sc_revision q = sc_revision s.
Proof.
  intros s q H. unfold queued in H.
  destruct (to_record s) eqn:E; [| discriminate H].
  injection H as H. subst q. unfold to_record in E.
  destruct (sc_state s) eqn:Es; try discriminate E.
  unfold accepted in E.
  destruct (sc_decision s) as [d |] eqn:Ed; [| discriminate E].
  destruct d; try discriminate E.
  split; [reflexivity |]. split; [reflexivity |].
  unfold moved. reflexivity.
Qed.

Theorem new_words_need_a_new_decision : forall s r,
  revised s = Some r ->
  sc_revision r = S (sc_revision s) /\ sc_decision r = None
  /\ queued r = None.
Proof.
  intros s r H. unfold revised in H.
  destruct (sc_state s); try discriminate H.
  injection H as H. subst r. split; [reflexivity |]. split; reflexivity.
Qed.

Theorem words_sent_back_are_not_queued : forall d s r,
  decided d s = Some r -> accepts d = false -> queued r = None.
Proof.
  intros d s r H Hd. unfold decided in H.
  destruct (sc_state s); try discriminate H.
  injection H as H. subst r.
  destruct d; [discriminate Hd | reflexivity | reflexivity].
Qed.

(** ---- The editor ---- *)

(** [writer] wrote the story that the words are about. *)
Definition independent (author : string) (writer : option string)
  (actor : string) : bool :=
  negb (String.eqb actor author)
  && match writer with
     | Some w => negb (String.eqb actor w)
     | None => true
     end.

(** [invited] is the event that brought this revision to its editor. *)
Definition may_decide (author : string) (writer invited : option string)
  (actor event : string) : bool :=
  independent author writer actor
  && match invited with
     | Some e => String.eqb e event
     | None => false
     end.

Theorem nobody_accepts_their_own_words :
  forall author writer invited actor event,
    may_decide author writer invited actor event = true ->
    actor <> author /\ writer <> Some actor /\ invited = Some event.
Proof.
  intros author writer invited actor event H. unfold may_decide in H.
  apply andb_true_iff in H. destruct H as [H Hi]. unfold independent in H.
  apply andb_true_iff in H. destruct H as [Ha Hw].
  apply negb_true_iff in Ha. apply String.eqb_neq in Ha.
  split; [exact Ha |]. split.
  - destruct writer as [w |]; [| discriminate].
    apply negb_true_iff in Hw. apply String.eqb_neq in Hw.
    intros E. injection E as E. apply Hw. symmetry. exact E.
  - destruct invited as [e |]; [| discriminate Hi].
    apply String.eqb_eq in Hi. rewrite Hi. reflexivity.
Qed.

Definition waits_in (programme : string) (s : script) : bool :=
  keeps_place s && String.eqb (sc_programme s) programme.

(** [scripts] are in the order in which they were written. *)
Definition head (programme : string) (scripts : list script) : option script :=
  find (waits_in programme) scripts.

Definition at_the_head (scripts : list script) (s : script) : bool :=
  match head (sc_programme s) scripts with
  | Some first => String.eqb (sc_id first) (sc_id s)
  | None => false
  end.

Definition for_the_editor (scripts : list script) (s : script) : bool :=
  match sc_state s with
  | In_review => negb (accepted s) && at_the_head scripts s
  | Sent_back | Queued | Cancelled => false
  end.

Theorem one_script_of_a_programme_is_read : forall scripts a b,
  sc_programme a = sc_programme b ->
  for_the_editor scripts a = true -> for_the_editor scripts b = true ->
  sc_id a = sc_id b.
Proof.
  assert (forall scripts s,
            for_the_editor scripts s = true -> at_the_head scripts s = true)
    as Hh.
  { intros scripts s H. unfold for_the_editor in H.
    destruct (sc_state s); try discriminate H.
    apply andb_true_iff in H. destruct H as [_ H]. exact H. }
  intros scripts a b Hp Ha Hb. apply Hh in Ha. apply Hh in Hb.
  unfold at_the_head in Ha, Hb. rewrite Hp in Ha.
  destruct (head (sc_programme b) scripts) as [first |];
    [| discriminate Ha].
  apply String.eqb_eq in Ha. apply String.eqb_eq in Hb.
  rewrite <- Ha. exact Hb.
Qed.

(** What the editor made of a script goes to its author. [back]: it says that
    the words are to be written anew, not that they were queued. *)
Definition brings (back : bool) (actor : string) (revision : nat)
  (s : script) : bool :=
  String.eqb (sc_author s) actor && (sc_revision s =? revision)
  && match sc_state s with
     | Sent_back => back
     | Queued => negb back
     | In_review | Cancelled => false
     end.

Theorem only_the_author_hears_what_became_of_it :
  forall back actor revision s,
    brings back actor revision s = true ->
    sc_author s = actor /\ sc_revision s = revision
    /\ sc_state s = if back then Sent_back else Queued.
Proof.
  intros back actor revision s H. unfold brings in H.
  apply andb_true_iff in H. destruct H as [H Hs].
  apply andb_true_iff in H. destruct H as [Ha Hr].
  apply String.eqb_eq in Ha. apply Nat.eqb_eq in Hr.
  split; [exact Ha |]. split; [exact Hr |].
  destruct (sc_state s); try discriminate Hs.
  - rewrite Hs. reflexivity.
  - apply negb_true_iff in Hs. rewrite Hs. reflexivity.
Qed.

(** ---- The message that brings one to its reader ---- *)

Inductive delivery :=
| Sending
| Arrived
| Undeliverable
| Called_back.

(** The last message about a script. *)
Record posted := {
  po_called_back : bool;
  po_stopped : bool;
  po_arrived : bool;
  po_next : nat   (* when it is sent again *)
}.

Definition delivery_of (p : posted) : delivery :=
  if po_called_back p then Called_back
  else if po_stopped p then Undeliverable
  else if po_arrived p then Arrived
  else Sending.

(** Whether an answer can still come of it before [until]. *)
Definition can_help (until : nat) (p : posted) : bool :=
  match delivery_of p with
  | Arrived => true
  | Sending => po_next p <? until
  | Undeliverable | Called_back => false
  end.

Theorem nobody_waits_for_a_lost_message : forall limit p,
  can_help limit p = true ->
  po_called_back p = false /\ po_stopped p = false
  /\ (po_arrived p = true \/ po_next p < limit).
Proof.
  intros limit p H. unfold can_help, delivery_of in H.
  destruct (po_called_back p); [discriminate H |].
  destruct (po_stopped p); [discriminate H |].
  split; [reflexivity |]. split; [reflexivity |].
  destruct (po_arrived p); [left; reflexivity | right].
  apply Nat.ltb_lt. exact H.
Qed.

(** The editor may be sent another message about the same revision. *)
Definition may_be_replaced (d : delivery) : bool :=
  match d with
  | Arrived | Undeliverable => true
  | Sending | Called_back => false
  end.

Theorem a_message_on_its_way_is_not_doubled : forall p,
  may_be_replaced (delivery_of p) = true ->
  po_called_back p = false /\ (po_stopped p = true \/ po_arrived p = true).
Proof.
  intros p H. unfold delivery_of in H.
  destruct (po_called_back p); [discriminate H |].
  split; [reflexivity |].
  destruct (po_stopped p); [left; reflexivity | right].
  destruct (po_arrived p); [reflexivity | discriminate H].
Qed.

(** ---- What a script keeps for itself ---- *)

(** Whether its words, and its song when it has one, still wait in the queue. *)
Record place := {
  pl_words : bool;
  pl_song : option bool
}.

Definition song_waits (p : place) : bool :=
  match pl_song p with
  | Some waits => waits
  | None => false
  end.

(** Nobody else may choose its song. *)
Definition keeps_song (s : script) (p : place) : bool :=
  outstanding s || song_waits p.

(** A listener's request is answered by the song, or by words alone. *)
Definition keeps_request (s : script) (p : place) : bool :=
  outstanding s
  || match pl_song p with
     | Some waits => waits
     | None => pl_words p
     end.

(** Whether no other song may be chosen to come next. [stand_in]: for one that
    only fills the time until an accepted introduction has its sound. *)
Definition keeps_the_turn (stand_in song : bool) (s : script) : bool :=
  keeps_place s && song && negb (stand_in && to_record s).

(** Nobody else may read the story that it is about. *)
Definition keeps_story (s : script) (p : place) : bool :=
  outstanding s || pl_words p.

Theorem what_is_done_keeps_nothing : forall s p,
  outstanding s = false -> pl_words p = false -> song_waits p = false ->
  keeps_song s p = false /\ keeps_request s p = false
  /\ keeps_story s p = false.
Proof.
  intros s p Ho Hw Hs. unfold keeps_song, keeps_request, keeps_story.
  rewrite Ho, Hw, Hs. cbn [orb]. split; [reflexivity |].
  split; [| reflexivity]. unfold song_waits in Hs.
  destruct (pl_song p) as [waits |]; [exact Hs | reflexivity].
Qed.

(** ---- The question that a patch answers ---- *)

(** A patch is asked about one revision, in rounds. The rounds of a revision
    count from 1. *)
Definition awaits_ruling (s : script) : bool :=
  match sc_state s, sc_decision s with
  | In_review, None => true
  | In_review, Some _ | Sent_back, _ | Queued, _ | Cancelled, _ => false
  end.

(** Whether an answer about [revision] in [round] still decides something.
    [latest] is the last round in which this revision was asked about. *)
Definition still_asked (latest revision round : nat) (s : script) : bool :=
  awaits_ruling s && (sc_revision s =? revision) && (round =? latest).

(** The question ended and gave no answer that the station can use. *)
Definition unanswered (s : script) : option script :=
  if awaits_ruling s then Some (moved Sent_back s) else None.

(** The same words may be asked about again only when nobody judged them. *)
Definition asked_again (s : script) : option script :=
  if unjudged s then Some (moved In_review s) else None.

(** What the question held. [ev_held] are the sources whose own text went with
    it. The author's account of a source is not its text. *)
Record evidence := {
  ev_cited : list string;
  ev_held : list string;
  ev_excerpt : option string;
  ev_song : bool;
  ev_request : bool
}.

(** [ru_note]: it says why. *)
Record ruling := {
  ru_decision : decision;
  ru_note : bool;
  ru_sources : list string;
  ru_excerpt : option string
}.

Inductive fault :=
| No_note
| Source_not_held
| Source_not_confirmed
| Excerpt_not_confirmed
| No_song_to_change.

Definition among (all : list string) (one : string) : bool :=
  existsb (String.eqb one) all.

Definition same_passage (cited confirmed : option string) : bool :=
  match cited, confirmed with
  | Some c, Some v => String.eqb c v
  | None, None => true
  | Some _, None | None, Some _ => false
  end.

(** Who answered is not asked. The operator chooses that by the cable. *)
Definition fault_of (ev : evidence) (ru : ruling) : option fault :=
  if negb (ru_note ru) then Some No_note
  else match ru_decision ru with
  | Approve =>
      if negb (forallb (among (ev_held ev)) (ev_cited ev))
      then Some Source_not_held
      else if negb (forallb (among (ru_sources ru)) (ev_cited ev))
      then Some Source_not_confirmed
      else if same_passage (ev_excerpt ev) (ru_excerpt ru) then None
      else Some Excerpt_not_confirmed
  | Revise => None
  | Reselect =>
      if other_song_possible (ev_song ev) (ev_request ev) then None
      else Some No_song_to_change
  end.

Theorem nothing_waits_for_words_nobody_judged : forall s u,
  unanswered s = Some u ->
  unjudged u = true /\ sc_revision u = sc_revision s /\ queued u = None
  /\ (forall programme, waits_in programme u = false)
  /\ (forall stand_in song, keeps_the_turn stand_in song u = false).
Proof.
  intros s u H. unfold unanswered, awaits_ruling in H.
  destruct (sc_state s) eqn:Es; try discriminate H.
  destruct (sc_decision s) eqn:Ed; [discriminate H |].
  injection H as H. subst u.
  assert (unjudged (moved Sent_back s) = true) as U.
  { unfold unjudged, moved. cbn. rewrite Ed. reflexivity. }
  split; [exact U |]. split; [reflexivity |]. split; [reflexivity |].
  unfold waits_in, keeps_the_turn, keeps_place. rewrite U.
  split; intros; rewrite andb_false_r; reflexivity.
Qed.

Theorem only_words_nobody_judged_are_asked_about_again : forall s a,
  asked_again s = Some a ->
  sc_decision s = None /\ awaits_ruling a = true
  /\ sc_revision a = sc_revision s /\ queued a = None.
Proof.
  intros s a H. unfold asked_again, unjudged in H.
  destruct (sc_state s) eqn:Es; try discriminate H.
  destruct (sc_decision s) eqn:Ed; [discriminate H |].
  injection H as H. subst a. split; [reflexivity |].
  unfold awaits_ruling, queued, to_record, accepted, moved. cbn. rewrite Ed.
  split; [reflexivity |]. split; reflexivity.
Qed.

Theorem a_late_answer_decides_nothing : forall latest revision round s,
  still_asked latest revision round s = true ->
  sc_state s = In_review /\ sc_decision s = None
  /\ sc_revision s = revision /\ round = latest.
Proof.
  intros latest revision round s H. unfold still_asked in H.
  rewrite !andb_true_iff, !Nat.eqb_eq in H. destruct H as [[A R] L].
  unfold awaits_ruling in A.
  destruct (sc_state s); try discriminate A.
  destruct (sc_decision s); [discriminate A |]. auto.
Qed.

Lemma among_in : forall all one, among all one = true -> In one all.
Proof.
  intros all one H. unfold among in H. apply existsb_exists in H.
  destruct H as [x [I E]]. apply String.eqb_eq in E. subst x. exact I.
Qed.

Theorem every_ruling_says_why : forall ev ru,
  fault_of ev ru = None -> ru_note ru = true.
Proof.
  intros ev ru H. unfold fault_of in H.
  destruct (ru_note ru); [reflexivity | discriminate H].
Qed.

Theorem an_approval_rests_on_what_was_sent : forall ev ru,
  fault_of ev ru = None -> ru_decision ru = Approve ->
  (forall source, In source (ev_cited ev) ->
     In source (ev_held ev) /\ In source (ru_sources ru))
  /\ ru_excerpt ru = ev_excerpt ev.
Proof.
  intros ev ru H D. unfold fault_of in H. rewrite D in H.
  destruct (negb (ru_note ru)); [discriminate H |].
  destruct (forallb (among (ev_held ev)) (ev_cited ev)) eqn:Held;
    [| discriminate H].
  destruct (forallb (among (ru_sources ru)) (ev_cited ev)) eqn:Said;
    [| discriminate H].
  cbn [negb] in H. rewrite forallb_forall in Held, Said. split.
  - intros source I. split; apply among_in; auto.
  - unfold same_passage in H.
    destruct (ev_excerpt ev) as [c |], (ru_excerpt ru) as [v |];
      try discriminate H; [| reflexivity].
    destruct (String.eqb c v) eqn:E; [| discriminate H].
    apply String.eqb_eq in E. subst c. reflexivity.
Qed.

Theorem only_a_presenters_own_song_is_reselected : forall ev ru,
  fault_of ev ru = None -> ru_decision ru = Reselect ->
  ev_song ev = true /\ ev_request ev = false.
Proof.
  intros ev ru H D. unfold fault_of in H. rewrite D in H.
  destruct (negb (ru_note ru)); [discriminate H |].
  destruct (other_song_possible (ev_song ev) (ev_request ev)) eqn:E;
    [| discriminate H].
  unfold other_song_possible in E. rewrite andb_true_iff, negb_true_iff in E.
  exact E.
Qed.

(** ---- What a guest lets the editor see ---- *)

(** The last question of a conversation. *)
Record turn := {
  tu_ask : string;
  tu_host : string;
  tu_guest : string;
  tu_answered : bool;
  tu_shared : bool
}.

(** The answer beside which the editor reads a presenter's next question to the
    same guest. *)
Definition shown_answer (author guest : string) (latest : option turn)
  : option string :=
  match latest with
  | Some t =>
      if String.eqb (tu_host t) author && String.eqb (tu_guest t) guest
         && tu_answered t && tu_shared t
      then Some (tu_ask t) else None
  | None => None
  end.

Theorem an_answer_is_shown_with_consent : forall author guest latest ask,
  shown_answer author guest latest = Some ask ->
  exists t, latest = Some t /\ tu_ask t = ask /\ tu_guest t = guest
            /\ tu_answered t = true /\ tu_shared t = true.
Proof.
  intros author guest latest ask H. unfold shown_answer in H.
  destruct latest as [t |]; [| discriminate H].
  destruct (String.eqb (tu_host t) author && String.eqb (tu_guest t) guest
            && tu_answered t && tu_shared t) eqn:E; [| discriminate H].
  injection H as H. apply andb_true_iff in E. destruct E as [E Es].
  apply andb_true_iff in E. destruct E as [E Ea].
  apply andb_true_iff in E. destruct E as [_ Eg].
  apply String.eqb_eq in Eg. exists t. split; [reflexivity |].
  split; [exact H |]. split; [exact Eg |]. split; [exact Ea | exact Es].
Qed.

(** ---- An answer that an editor read ---- *)

Definition equals (value : string) (kept : option string) : bool :=
  match kept with
  | Some v => String.eqb v value
  | None => false
  end.

(** What the editor accepted of a guest's answer to one question. *)
Record answer := {
  an_script : script;
  an_editor : option string;
  an_ask : string;
  an_words : option string;
  an_piece : option string   (* the recording that was queued for it *)
}.

(** Whether this piece says the words that somebody else accepted. *)
Definition says_what_was_accepted (ask guest piece words : string)
  (a : answer) : bool :=
  match sc_state (an_script a) with
  | Queued =>
      accepted (an_script a) && String.eqb (sc_author (an_script a)) guest
      && match an_editor a with
         | Some e => negb (String.eqb e guest)
         | None => false
         end
      && String.eqb (an_ask a) ask && equals piece (an_piece a)
      && equals words (an_words a)
  | In_review | Sent_back | Cancelled => false
  end.

Theorem an_answer_is_heard_as_accepted : forall ask guest piece words a,
  says_what_was_accepted ask guest piece words a = true ->
  sc_decision (an_script a) = Some Approve /\ an_editor a <> Some guest
  /\ an_ask a = ask /\ an_words a = Some words.
Proof.
  intros ask guest piece words a H. unfold says_what_was_accepted in H.
  destruct (sc_state (an_script a)); try discriminate H.
  apply andb_true_iff in H. destruct H as [H Hw].
  apply andb_true_iff in H. destruct H as [H _].
  apply andb_true_iff in H. destruct H as [H Hk].
  apply andb_true_iff in H. destruct H as [H He].
  apply andb_true_iff in H. destruct H as [H _].
  split.
  { unfold accepted in H.
    destruct (sc_decision (an_script a)) as [d |]; [| discriminate H].
    destruct d; [reflexivity | discriminate H | discriminate H]. }
  split.
  { destruct (an_editor a) as [e |]; [| discriminate He].
    apply negb_true_iff in He. apply String.eqb_neq in He.
    intros E. injection E as E. exact (He E). }
  split; [apply String.eqb_eq; exact Hk |].
  unfold equals in Hw. destruct (an_words a) as [v |]; [| discriminate Hw].
  apply String.eqb_eq in Hw. rewrite Hw. reflexivity.
Qed.

(** The author and the editor of an answer may be reminded of it. *)
Definition may_recall (reader guest : string) (a : answer) : bool :=
  String.eqb reader guest || equals reader (an_editor a).

(** ---- News in the queue ---- *)

(** One piece that waits, and whether it reads a story of the newsroom. *)
Record waiting := {
  wt_speaker : option string;
  wt_news : bool
}.

(** Whether nothing waits but news. With [host], news that they read count as
    their own words. *)
Definition only_news (host : option string) (queue : list waiting) : bool :=
  forallb (fun w =>
    wt_news w
    && match host with
       | Some h => negb (equals h (wt_speaker w))
       | None => true
       end) queue.

Theorem no_words_of_the_presenter_wait : forall h queue w,
  only_news (Some h) queue = true -> In w queue ->
  wt_news w = true /\ wt_speaker w <> Some h.
Proof.
  intros h queue w H Hin. unfold only_news in H.
  rewrite forallb_forall in H. specialize (H w Hin). cbn beta iota in H.
  apply andb_true_iff in H. destruct H as [Hn Hs]. split; [exact Hn |].
  intros E. rewrite E in Hs. unfold equals in Hs. cbn beta iota in Hs.
  rewrite String.eqb_refl in Hs. discriminate Hs.
Qed.

(** ---- A song the station may introduce itself another day ---- *)

(** Only an independent approval on this version, before its own
    introduction started, can clear this recording. *)
Definition reviewed_intro (s : script) (editor : string)
    (reviewed introduced : nat) : bool :=
  match sc_state s with
  | Queued => accepted s && negb (String.eqb editor (sc_author s)) && (reviewed <=? introduced)
  | In_review | Sent_back | Cancelled => false
  end.

Theorem an_author_cannot_clear_their_own_reserve :
  forall s reviewed introduced,
    reviewed_intro s (sc_author s) reviewed introduced = false.
Proof.
  intros. unfold reviewed_intro. destruct (sc_state s); try reflexivity.
  rewrite String.eqb_refl. destruct (accepted s); reflexivity.
Qed.

Theorem clearance_precedes_the_introduction :
  forall s editor reviewed introduced,
    reviewed_intro s editor reviewed introduced = true <->
    sc_state s = Queued /\ accepted s = true /\
    editor <> sc_author s /\ reviewed <= introduced.
Proof.
  intros s editor reviewed introduced. unfold reviewed_intro.
  destruct (sc_state s); try solve [split; intros; intuition discriminate].
  rewrite !andb_true_iff, negb_true_iff, String.eqb_neq, Nat.leb_le.
  intuition.
Qed.

(** The store links the two finished pieces of one author on the
    channel. A full hearing includes every second of the approved song.
    [before] is the start of the broadcast day, not the time of the
    query. The equality at both handovers is intentional. *)
Definition full_hearing (introduced spoken played ended length before : nat) : bool :=
  (introduced <? spoken) && (spoken <=? played) &&
  (0 <? length) && (played + length <=? ended) && (ended <=? before).

Theorem the_recording_finished_before_the_cut :
  forall introduced spoken played ended length before,
    full_hearing introduced spoken played ended length before = true <->
    introduced < spoken /\ spoken <= played /\ 0 < length /\
    played + length <= ended /\ ended <= before.
Proof.
  intros. unfold full_hearing. rewrite !andb_true_iff, !Nat.ltb_lt, !Nat.leb_le.
  tauto.
Qed.

(** Compare the current catalog and the public listening note of the
    actual play with the reviewed revision. *)
Definition reusable (approved complete same_recording same_note : bool) : bool :=
  approved && complete && same_recording && same_note.

Theorem no_substitute_inherits_approval :
  forall approved complete same_recording same_note,
    reusable approved complete same_recording same_note = true <->
    approved = true /\ complete = true /\ same_recording = true /\ same_note = true.
Proof. intros. unfold reusable. rewrite !andb_true_iff. tauto. Qed.

(** The ordinary shelf belongs to the author. Only the operator has no
    author restriction. An editor follows one verified revision notice,
    never a list of other people's drafts. *)
Definition on_shelf (reader : option string) (s : script) : bool :=
  match reader with
  | None => true
  | Some actor => String.eqb actor (sc_author s)
  end.

Definition listed (reader : option string) (archive current : bool)
    (s : script) : bool :=
  on_shelf reader s && (archive || (outstanding s && current)).

Inductive notice := Invitation | Returned.

(** A notice already identifies this exact revision. For a queued result
    [current] includes the check that the reserved sound can still air. *)
Definition open_notice (kind : notice) (actor : string)
    (current first : bool) (s : script) : bool :=
  current &&
  match kind, sc_state s with
  | Invitation, In_review => first
  | Returned, Sent_back => first && on_shelf (Some actor) s
  | Returned, Queued => on_shelf (Some actor) s
  | _, _ => false
  end.

Theorem the_shelf_of_a_participant_is_private :
  forall who archive current s,
    listed (Some who) archive current s = true -> sc_author s = who.
Proof.
  intros who archive current s H. unfold listed in H. apply andb_true_iff in H.
  destruct H as [H _]. unfold on_shelf in H.
  symmetry. apply String.eqb_eq. exact H.
Qed.

Theorem the_live_shelf_contains_only_current_drafts :
  forall who current s, listed who false current s = true ->
    outstanding s = true /\ current = true.
Proof.
  intros who current s H. unfold listed in H.
  rewrite orb_false_l, !andb_true_iff in H. exact (proj2 H).
Qed.

Theorem a_stale_notice_does_not_open_a_copy :
  forall kind actor first s, open_notice kind actor false first s = false.
Proof. reflexivity. Qed.

Theorem only_the_first_review_can_be_opened :
  forall actor current first s,
    open_notice Invitation actor current first s = true ->
    sc_state s = In_review /\ first = true.
Proof.
  intros actor current first s H. unfold open_notice in H.
  apply andb_true_iff in H. destruct H as [_ H].
  destruct (sc_state s); try discriminate. split; [reflexivity | exact H].
Qed.

Theorem results_return_to_the_writer :
  forall actor current first s,
    open_notice Returned actor current first s = true ->
    sc_author s = actor /\ (sc_state s = Sent_back \/ sc_state s = Queued).
Proof.
  intros actor current first s H. unfold open_notice in H.
  apply andb_true_iff in H. destruct H as [_ H].
  destruct (sc_state s); try discriminate.
  - apply andb_true_iff in H. split; [| now left].
    symmetry. apply String.eqb_eq. exact (proj2 H).
  - split; [| now right]. symmetry. apply String.eqb_eq. exact H.
Qed.

(** A review event confers no authority over an author's earlier work.
    An answer sent back to its own author can use the author's history. *)
Definition history_for {A : Type} (invitation older : bool)
    (offered : A) (versions : list A) (oldest : option nat)
    : option (list A * option nat) :=
  if invitation then
    if older then None else Some ([offered], None)
  else
    let cursor := match oldest with
      | Some n => if 1 <? n then Some n else None
      | None => None
      end in
    Some (versions, cursor).

Theorem an_invitation_shows_one_revision :
  forall (A : Type) (offered : A) versions oldest,
    history_for true false offered versions oldest = Some ([offered], None).
Proof. reflexivity. Qed.

Theorem an_invitation_cannot_page_back :
  forall (A : Type) (offered : A) versions oldest,
    history_for true true offered versions oldest = None.
Proof. reflexivity. Qed.

Theorem a_history_cursor_requires_an_earlier_version :
  forall (A : Type) invitation older (offered : A) versions oldest page n,
    history_for invitation older offered versions oldest = Some (page, Some n) ->
    invitation = false /\ oldest = Some n /\ 1 < n /\ page = versions.
Proof.
  intros A invitation older offered versions oldest page n H.
  unfold history_for in H. destruct invitation; [destruct older; discriminate|].
  destruct oldest as [last|]; [| discriminate].
  destruct (1 <? last) eqn:E; [| discriminate].
  apply Nat.ltb_lt in E. inversion H. subst. auto.
Qed.

(** A guest may resume their own answer. A related conversation
    or a second invitation addressed to them cannot identify it. *)
Definition pending_answer (reader : option string) (guest ask : string)
    (a : answer) :=
  equals guest reader && on_shelf (Some guest) (an_script a) &&
  outstanding (an_script a) && String.eqb (an_ask a) ask.

Theorem a_draft_belongs_to_the_reader_and_the_question :
  forall reader guest ask a, pending_answer reader guest ask a = true ->
    reader = Some guest /\ sc_author (an_script a) = guest /\
    outstanding (an_script a) = true /\ an_ask a = ask.
Proof.
  intros [who |] guest ask a H; [| discriminate].
  unfold pending_answer, equals, on_shelf in H.
  rewrite !andb_true_iff, !String.eqb_eq in H.
  destruct H as [[[R A] S] Q]. subst who.
  split; [reflexivity |]. split; [symmetry; exact A |]. now split.
Qed.

Theorem only_a_pending_review_has_a_draft :
  forall reader guest ask a, pending_answer reader guest ask a = true ->
    sc_state (an_script a) = In_review \/ sc_state (an_script a) = Sent_back.
Proof.
  intros reader guest ask a H.
  apply a_draft_belongs_to_the_reader_and_the_question in H.
  destruct H as [_ [_ [O _]]]. unfold outstanding in O.
  destruct (sc_state (an_script a)); try discriminate; auto.
Qed.

(** A prepared answer has not aired. The stored revision points to
    one invitation. Recheck the guest's current consent on the last
    turn before giving the answer to this editor. *)
Definition editing (invited latest : bool) (s : script) : bool :=
  match sc_state s with
  | In_review => invited && latest
  | _ => false
  end.

Definition review_turn (invited latest live : bool) (s : script)
    (stored shared : option string) : option string :=
  match stored with
  | None => None
  | Some id =>
      if editing invited latest s && live && equals id shared
      then Some id else None
  end.

Theorem only_the_invited_editor_sees_the_current_notes :
  forall invited latest s,
    editing invited latest s = true ->
    invited = true /\ latest = true /\ sc_state s = In_review.
Proof.
  intros invited latest s H. unfold editing in H.
  destruct (sc_state s); try discriminate.
  apply andb_true_iff in H. destruct H as [I L]. now repeat split.
Qed.

Theorem only_the_same_shared_turn_is_opened :
  forall invited latest live s stored shared id,
    review_turn invited latest live s stored shared = Some id ->
    editing invited latest s = true /\ live = true /\
    stored = Some id /\ shared = Some id.
Proof.
  intros invited latest live s [saved|] shared id H;
    unfold review_turn in H; try discriminate.
  destruct (editing invited latest s && live && equals saved shared)
    eqn:E; try discriminate.
  injection H as same. subst id.
  rewrite !andb_true_iff in E. destruct E as [[A B] C].
  unfold equals in C. destruct shared as [last|]; try discriminate.
  apply String.eqb_eq in C. subst last. now repeat split.
Qed.

Theorem a_withdrawn_share_cannot_be_reopened :
  forall invited latest live s stored,
    review_turn invited latest live s stored None = None.
Proof.
  intros invited latest live s [saved|]; cbn [review_turn equals].
  - now rewrite andb_false_r.
  - reflexivity.
Qed.

(** Keep the first invitation in memory only while it may need
    another controller. A replacement is never enrolled again. *)
Definition watch_review (enabled live original : bool) (controller : nat) :=
  enabled && live && original && (0 <? controller).

Inductive review_action := Forget_review | Await_reader | Recheck_delivery.

Definition unread (eligible : bool) (retained : option nat) (controller : nat) :=
  if eligible then
    match retained with
    | None => Await_reader
    | Some previous =>
      if previous <? controller then Recheck_delivery else Await_reader
    end
  else Forget_review.

Definition reissue (routed current first same : bool) (status : delivery) :=
  routed && current && first && same &&
  match status with
  | Arrived => true
  | Sending | Undeliverable | Called_back => false
  end.

Definition read_copy (invited latest : bool) (s : script) (editor : string)
    (writer : option string) (passage : bool) :=
  editing invited latest s && independent (sc_author s) writer editor && passage.

Theorem a_replacement_cannot_repeat_itself :
  forall enabled live controller,
    watch_review enabled live false controller = false.
Proof. destruct enabled, live; reflexivity. Qed.

Theorem a_recheck_requires_an_earlier_controller :
  forall eligible retained controller,
    unread eligible retained controller = Recheck_delivery ->
    eligible = true /\ exists previous,
      retained = Some previous /\ previous < controller.
Proof.
  intros eligible [previous|] controller H; destruct eligible; try discriminate.
  cbn [unread] in H. destruct (previous <? controller) eqn:E; try discriminate.
  apply Nat.ltb_lt in E. split; [reflexivity |]. exists previous. auto.
Qed.

Theorem an_unconfirmed_delivery_waits_for_its_receipt :
  forall controller, unread true None controller = Await_reader.
Proof. reflexivity. Qed.

Theorem reissue_only_the_confirmed_first_invitation :
  forall routed current first same status,
    reissue routed current first same status = true ->
    routed = true /\ current = true /\ first = true /\ same = true /\
    status = Arrived.
Proof.
  intros routed current first same status H. unfold reissue in H.
  rewrite !andb_true_iff in H. destruct H as [[[[R C] F] S] A].
  destruct status; try discriminate; auto 6.
Qed.

Theorem an_opened_review_needs_an_independent_editor :
  forall invited latest s editor writer passage,
    read_copy invited latest s editor writer passage = true ->
    editing invited latest s = true /\
    independent (sc_author s) writer editor = true /\ passage = true.
Proof.
  intros. unfold read_copy in H. rewrite !andb_true_iff in H. tauto.
Qed.

(** An author or the operator can act only on the open revision they
    read. Withdrawing a stale draft does not require a live programme. *)
Definition may_change (actor : option string) (revision : nat) (s : script) :=
  on_shelf actor s && Nat.eqb revision (sc_revision s) && outstanding s.

Definition may_redispatch (live current replaceable : bool) :=
  live && current && replaceable.

Theorem another_author_cannot_change_a_script :
  forall actor revision s,
    may_change (Some actor) revision s = true -> actor = sc_author s.
Proof.
  intros actor revision s H. unfold may_change, on_shelf in H.
  rewrite !andb_true_iff, String.eqb_eq in H. tauto.
Qed.

Theorem an_author_action_needs_the_open_revision :
  forall actor revision s,
    may_change actor revision s = true ->
    revision = sc_revision s /\ (sc_state s = In_review \/ sc_state s = Sent_back).
Proof.
  intros actor revision s H. unfold may_change in H.
  rewrite !andb_true_iff, Nat.eqb_eq in H. destruct H as [[_ R] O].
  split; [exact R |]. unfold outstanding in O.
  destruct (sc_state s); try discriminate; auto.
Qed.

Theorem redispatch_cannot_revive_a_stale_invitation :
  forall live current replaceable, may_redispatch live current replaceable = true ->
    live = true /\ current = true /\ replaceable = true.
Proof. intros. unfold may_redispatch in H. rewrite !andb_true_iff in H. tauto. Qed.

(** What an editor has to confirm on the very copy named by the
    invitation. An earlier explanation may still accompany a retry.
    Checking a cited report, however, needs a fresh explanation. *)
Definition needs_note (reply asks prepared : bool) : bool :=
  reply || (asks && prepared).

Definition explained (required fresh saved : bool) : bool :=
  negb required || fresh || saved.

Definition source_checked (d : decision) (report checked fresh : bool) : bool :=
  if accepts d && report then checked && fresh else negb checked.

Definition confirms (d : decision) (cited shown : option string) : bool :=
  match shown with
  | Some id => accepts d && equals id cited
  | None => match cited with Some _ => negb (accepts d) | None => true end
  end.

Definition other_picker (editor : string) (curators : list string) : bool :=
  forallb (fun who => negb (String.eqb editor who)) curators.

Theorem a_panel_review_keeps_an_explanation : forall reply asks prepared fresh saved,
    (reply = true \/ (asks = true /\ prepared = true)) ->
    explained (needs_note reply asks prepared) fresh saved = true ->
    fresh = true \/ saved = true.
Proof.
  intros reply asks prepared fresh saved panel.
  unfold explained, needs_note.
  assert (reply || (asks && prepared) = true) as needed.
  { rewrite orb_true_iff, andb_true_iff. exact panel. }
  rewrite needed. simpl. apply orb_true_iff.
Qed.

Theorem approving_a_report_checks_it_again : forall checked fresh,
    source_checked Approve true checked fresh = true <->
    checked = true /\ fresh = true.
Proof. intros. apply andb_true_iff. Qed.

Theorem a_source_check_only_goes_with_a_report : forall d report fresh,
    source_checked d report true fresh = true ->
    d = Approve /\ report = true /\ fresh = true.
Proof. intros d report fresh. destruct d, report, fresh; simpl; intros; try discriminate; auto. Qed.

Theorem approval_confirms_the_exact_passage : forall cited shown,
    confirms Approve cited shown = true <-> cited = shown.
Proof.
  intros [id |] [seen |]; simpl; try (split; congruence).
  rewrite String.eqb_eq. split; congruence.
Qed.

Theorem a_return_cannot_confirm_a_passage : forall d cited id,
    confirms d cited (Some id) = true -> d = Approve.
Proof. intros d cited id. destruct d; simpl; intros; congruence. Qed.

Theorem no_picker_judges_the_song : forall editor curators,
    other_picker editor curators = true -> ~ In editor curators.
Proof.
  intros editor curators H here. unfold other_picker in H.
  rewrite forallb_forall in H. specialize (H editor here). cbn beta iota in H.
  rewrite String.eqb_refl in H. discriminate.
Qed.

(** The first question has no thread yet. At admission alone the
    station allocates one, shared by the voice and its optional song.
    An answer or a return always carries the existing thread. *)
Inductive conversation :=
| No_thread
| Start_thread
| Stay_in (id : string).

Definition conversation_for (asks : bool) (thread : option string) :=
  match thread with
  | Some id => Stay_in id
  | None => if asks then Start_thread else No_thread
  end.

Theorem only_an_opening_question_starts_a_thread : forall asks thread,
    conversation_for asks thread = Start_thread <-> asks = true /\ thread = None.
Proof. intros [] [id |]; simpl; intuition congruence. Qed.

Theorem a_conversation_keeps_its_id : forall asks thread id,
    conversation_for asks thread = Stay_in id <-> thread = Some id.
Proof. intros [] [prior |] id; simpl; split; congruence. Qed.

(** Recording may take long enough for new curators to join or for the
    programme or its material to change. Apply the editorial conditions
    again on the same decision before admitting the voice. *)
Definition release (s : script) (verdict : decision)
    (readable explained_now independent_song : bool) : bool :=
  to_record s && accepts verdict && readable && explained_now && independent_song.

Theorem release_keeps_the_approval : forall s d readable note song,
    release s d readable note song = true ->
    to_record s = true /\ d = Approve.
Proof.
  intros s d readable note song H. unfold release in H.
  repeat rewrite andb_true_iff in H. destruct d; simpl in H; intuition congruence.
Qed.

Theorem release_rechecks_the_material : forall s d readable note song,
    release s d readable note song = true ->
    readable = true /\ note = true /\ song = true.
Proof.
  intros s d readable note song H. unfold release in H.
  repeat rewrite andb_true_iff in H. tauto.
Qed.

(** Presenters can change their own pick on any version that came back to
    them, and the next version is judged again. A reselection asks for it.
    Listener requests retain the song they reserved. *)
Inductive adjustment := Keep_music | Drop_music | New_music | Refuse_music.

Definition adjust (song requested drop replacement : bool) (d : decision) :=
  match d with
  | Approve => Refuse_music
  | Revise =>
    if replacement then
      if other_song_possible song requested && negb drop
      then New_music else Refuse_music
    else if drop then
      if other_song_possible song requested then Drop_music else Refuse_music
    else Keep_music
  | Reselect =>
    if other_song_possible song requested && replacement && negb drop
    then New_music else Refuse_music
  end.

Definition may_rewrite (actor : option string) (revision : nat) (s : script) :=
  equals (sc_author s) actor && Nat.eqb revision (sc_revision s) &&
  match sc_state s with Sent_back => true | _ => false end.

Definition keep_observation (drops_guest : bool) (change : adjustment) :=
  match change with Keep_music => negb drops_guest | _ => false end.

Theorem a_listener_keeps_the_promised_song : forall song drop replacement d,
    adjust song true drop replacement d = Keep_music \/
    adjust song true drop replacement d = Refuse_music.
Proof. intros [] [] [] []; simpl; auto. Qed.

Theorem presenters_can_replace_their_own_pick : forall song requested drop replacement d,
    adjust song requested drop replacement d = New_music <->
    d <> Approve /\ song = true /\ requested = false /\ drop = false /\ replacement = true.
Proof. intros [] [] [] [] []; simpl; intuition congruence. Qed.

Theorem only_an_ordinary_rewrite_can_drop_the_song : forall song requested drop replacement d,
    adjust song requested drop replacement d = Drop_music ->
    d = Revise /\ song = true /\ requested = false /\ drop = true /\ replacement = false.
Proof. intros [] [] [] [] []; simpl; intuition congruence. Qed.

Theorem a_rewrite_needs_its_returned_version : forall actor revision s,
    may_rewrite actor revision s = true ->
    sc_state s = Sent_back /\ sc_revision s = revision.
Proof.
  intros actor revision s H. unfold may_rewrite in H.
  rewrite !andb_true_iff, Nat.eqb_eq in H.
  destruct (sc_state s); intuition congruence.
Qed.

Theorem a_rewrite_needs_its_author : forall actor revision s,
    may_rewrite actor revision s = true -> actor = Some (sc_author s).
Proof.
  intros actor revision s H. unfold may_rewrite in H.
  rewrite !andb_true_iff in H. destruct H as [[H _] _].
  destruct actor as [name|]; simpl in H; try discriminate.
  apply String.eqb_eq in H. now subst.
Qed.

Theorem a_note_stays_with_the_selection_and_guest : forall drop change,
    keep_observation drop change = true -> drop = false /\ change = Keep_music.
Proof. intros [] []; simpl; intuition congruence. Qed.
(** Retrying never attaches a new answer to a pending question. A
    revision can notice a story already on the desk without rebinding
    that story to the reply on the revised copy. *)
Definition answer_matches (revising : bool) (wanted prior : option string) :=
  match wanted, prior with
  | None, _ => true
  | Some _, None => revising
  | Some a, Some b => String.eqb a b
  end.

Inductive receipt :=
| Separate
| Existing_copy
| Revise_introduction.

Definition earlier_submission (revising story marked same plain pick : bool)
                             (s : script) : receipt :=
  if outstanding s && (story || ((marked || unjudged s) && negb revising)) then
    if same then Existing_copy
    else if story && negb revising && plain && pick then
      match sc_state s, sc_decision s with
      | Sent_back, Some Revise => Revise_introduction
      | _, _ => Separate
      end
    else Separate
  else Separate.

Inductive destination :=
| Microphone
| Editor
| Needs_script.

Definition destination_for (scripted offered sourced repeated : bool) : destination :=
  if scripted then Editor
  else if offered then Needs_script
  else if sourced || repeated then Editor else Microphone.

Definition asks_permission (scripted required requested : bool) :=
  scripted && required && negb requested.

Definition check_reservation (limits one live : bool) :=
  limits || (one && live).

Theorem explicit_answers_agree : forall revising a b,
    answer_matches revising (Some a) (Some b) = true -> a = b.
Proof. intros r a b H. apply String.eqb_eq. exact H. Qed.

Theorem retry_does_not_bind_an_unbound_draft : forall a,
    answer_matches false (Some a) None = false.
Proof. intros. reflexivity. Qed.

Theorem only_outstanding_copy_has_a_receipt : forall r t m s p k d,
    outstanding d = false -> earlier_submission r t m s p k d = Separate.
Proof. intros. unfold earlier_submission. now rewrite H. Qed.

Theorem ordinary_song_keeps_its_reservation_check : forall same plain pick d,
    unjudged d = false ->
    earlier_submission false false false same plain pick d = Separate.
Proof.
  intros same plain pick d H. unfold earlier_submission. rewrite H.
  destruct (outstanding d); reflexivity.
Qed.

(** Also with a song or for a listener: the draft holds on to both, so a second
    one would find them taken. *)
Theorem words_nobody_judged_are_the_same_draft : forall story marked plain pick d,
    unjudged d = true ->
    earlier_submission false story marked true plain pick d = Existing_copy.
Proof.
  intros story marked plain pick d H. unfold earlier_submission.
  assert (outstanding d = true) as O.
  { unfold unjudged in H. unfold outstanding.
    destruct (sc_state d); try discriminate H; reflexivity. }
  rewrite O, H. destruct story, marked; reflexivity.
Qed.

Theorem a_story_retry_keeps_the_original : forall r m p k d,
    outstanding d = true -> earlier_submission r true m true p k d = Existing_copy.
Proof. intros. unfold earlier_submission. now rewrite H. Qed.

Theorem an_introduction_needs_its_own_revision : forall marked d,
    sc_state d = Sent_back -> sc_decision d = Some Revise ->
    earlier_submission false true marked false true true d = Revise_introduction.
Proof. intros. unfold earlier_submission, outstanding. now rewrite H, H0. Qed.

Theorem offers_need_independent_review : forall scripted sourced repeated,
    destination_for scripted true sourced repeated <> Microphone.
Proof. intros [] [] []; discriminate. Qed.

Theorem a_sourced_or_repeated_question_goes_to_the_editor : forall scripted sourced repeated,
    sourced || repeated = true -> destination_for scripted false sourced repeated = Editor.
Proof. intros [] [] []; simpl; congruence. Qed.

Theorem listener_music_needs_no_substitution_permission : forall scripted required,
    asks_permission scripted required true = false.
Proof. intros [] []; reflexivity. Qed.

Theorem rotation_limits_always_apply : forall one live,
    check_reservation true one live = true.
Proof. intros. reflexivity. Qed.
(** Authority follows the current programme, including a substitute. *)
Definition can_submit (wired desk authority owner : bool) : bool :=
  wired && (desk || (authority && owner)).

Definition planned_break (scripted note question : bool) :=
  scripted && note && negb question.

Definition needs_report (review question continuing : bool) :=
  review && question && negb continuing.

Theorem submission_needs_both_editor_and_return : forall desk authority owner,
    can_submit false desk authority owner = false.
Proof. intros. reflexivity. Qed.

Theorem a_presenter_has_the_current_microphone : forall wired authority owner,
    can_submit wired false authority owner = true ->
    authority = true /\ owner = true.
Proof. intros [] [] []; simpl; intuition congruence. Qed.

Theorem a_planned_break_waits_for_the_guest : forall scripted note,
    planned_break scripted note true = false.
Proof. intros [] []; reflexivity. Qed.

Theorem a_followup_keeps_its_existing_report : forall review question,
    needs_report review question true = false.
Proof. intros [] []; reflexivity. Qed.
