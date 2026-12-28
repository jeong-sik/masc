(** The conversations of a radio station between a presenter and a guest.

    A presenter asks one guest on the air. The guest answers once or declines,
    or the time for it runs out. The question and the answer are pieces of the
    playout, which wait, play and are dropped on their own. This says which
    question can still be answered, which answer may go on the air, what was
    heard, and who has the floor. Instants, places in the playout and turns are
    numbers that are only compared with each other. *)

From Stdlib Require Import String List Bool Arith Lia.
Import ListNotations.

(** ---- Names that can be missing ---- *)

Definition named (known : option string) (name : string) : bool :=
  match known with
  | Some it => String.eqb it name
  | None => false
  end.

Definition both_named (a b : option string) : bool :=
  match b with
  | Some name => named a name
  | None => false
  end.

(** Also when both are missing. *)
Definition alike (a b : option string) : bool :=
  match a with
  | Some _ => both_named a b
  | None => negb (match b with Some _ => true | None => false end)
  end.

(** ---- Pieces ---- *)

Inductive sort :=
| Voice
| Track
| Spot.

Inductive status :=
| Queued
| Playing
| Finished
| Skipped
| Failed
| Cancelled.

Record piece := {
  pc_id : string;
  pc_channel : string;
  pc_sort : sort;
  pc_status : status;
  pc_panel : bool;            (* a guest says it *)
  pc_speaker : option string;
  pc_thread : option string;
  pc_programme : option string;
  pc_words : option string;
  pc_recorded : bool;         (* it has a sound file *)
  pc_song : bool;             (* it plays a song of the catalog *)
  pc_admitted : nat;          (* its place among all pieces ever queued *)
  pc_created : nat;
  pc_started : option nat;
  pc_ends : option nat;
  pc_order : nat              (* its place among all pieces ever started *)
}.

Definition queued (p : piece) : bool :=
  match pc_status p with
  | Queued => true
  | _ => false
  end.

Definition finished (p : piece) : bool :=
  match pc_status p with
  | Finished => true
  | _ => false
  end.

Definition cancelled (p : piece) : bool :=
  match pc_status p with
  | Cancelled => true
  | _ => false
  end.

Definition on_air (p : piece) : bool :=
  match pc_status p with
  | Playing | Finished => true
  | Queued | Skipped | Failed | Cancelled => false
  end.

Definition dropped (p : piece) : bool :=
  match pc_status p with
  | Skipped | Failed | Cancelled => true
  | Queued | Playing | Finished => false
  end.

Definition began (p : piece) : bool :=
  match pc_started p with
  | Some _ => true
  | None => false
  end.

Definition voice (p : piece) : bool :=
  match pc_sort p with
  | Voice => true
  | Track | Spot => false
  end.

Definition reached (now : nat) (instant : option nat) : bool :=
  match instant with
  | Some t => t <=? now
  | None => false
  end.

(** A piece that waited since before [oldest] is not played any more. *)
Definition too_old (oldest : nat) (p : piece) : bool :=
  queued p && (pc_created p <? oldest).

(** Look at both pieces before cancelling either. A song can be younger
    than the introduction that promises it. *)
Definition expires (oldest : nat) (p : piece) (intro : option piece) : bool :=
  too_old oldest p ||
  (queued p && match intro with
               | Some line => too_old oldest line
               | None => false
               end).

Theorem only_waiting_pieces_expire : forall oldest p intro,
  expires oldest p intro = true -> queued p = true.
Proof.
  intros oldest p intro. unfold expires, too_old.
  destruct (queued p); intro H; [reflexivity | discriminate H].
Qed.

Theorem a_song_expires_with_its_introduction : forall oldest p line,
  queued p = true -> queued line = true ->
  (expires oldest p (Some line) = true <->
   pc_created p < oldest \/ pc_created line < oldest).
Proof.
  intros oldest p line Hp Hl. unfold expires, too_old. rewrite Hp, Hl.
  cbn [andb]. rewrite orb_true_iff, !Nat.ltb_lt. reflexivity.
Qed.

(** It was dropped after it had waited too long. *)
Definition never_played (oldest : nat) (p : piece) : bool :=
  cancelled p && negb (began p) && (pc_created p <? oldest).

(** ---- Questions ---- *)

Inductive state :=
| Open
| Answered
| Declined
| Withdrawn
| Expired.

Record ask := {
  ak_id : string;
  ak_channel : string;
  ak_thread : string;
  ak_host : string;
  ak_guest : string;
  ak_prompt : string;
  ak_turn : nat;
  ak_question : option string;
  ak_reply : option string;
  ak_callout : option string;   (* another guest whom the answer names *)
  ak_state : state;
  ak_created : nat;
  ak_updated : nat
}.

(** A question with the pieces that it names, as far as they are there. *)
Record exchange := {
  ex_ask : ask;
  ex_question : option piece;
  ex_reply : option piece
}.

(** The words of a presenter that can invite a guest, with who and where. *)
Definition invites (p : piece) : option (string * string) :=
  match pc_speaker p with
  | Some host =>
      match pc_thread p with
      | Some thread =>
          if voice p && negb (pc_panel p) then Some (host, thread) else None
      | None => None
      end
  | None => None
  end.

Definition later (a b : nat) : nat := if a <=? b then b else a.

Fixpoint highest (turns : list nat) : nat :=
  match turns with
  | [] => 0
  | turn :: rest => later turn (highest rest)
  end.

Definition next_turn (turns : list nat) : nat := S (highest turns).

Definition undecided (s : state) : bool :=
  match s with
  | Open => true
  | Answered | Declined | Withdrawn | Expired => false
  end.

Definition decides (to from : state) : bool :=
  undecided from && negb (undecided to).

Definition answered (s : state) : bool :=
  match s with
  | Answered => true
  | Open | Declined | Withdrawn | Expired => false
  end.

Theorem a_lost_recording_cannot_undo_an_answer : forall s,
  answered s = true -> decides Withdrawn s = false.
Proof.
  intros s H. destruct s; [discriminate H | reflexivity | discriminate H | discriminate H | discriminate H].
Qed.

Definition said_by (a : ask) (who : string) (p : piece) : bool :=
  String.eqb (pc_channel p) (ak_channel a) && named (pc_thread p) (ak_thread a)
  && named (pc_speaker p) who && voice p.

Definition question (e : exchange) : option piece :=
  match ex_question e with
  | Some p =>
      if said_by (ex_ask e) (ak_host (ex_ask e)) p && negb (pc_panel p)
      then Some p
      else None
  | None => None
  end.

Definition reply (e : exchange) : option piece :=
  match ex_reply e with
  | Some p =>
      if said_by (ex_ask e) (ak_guest (ex_ask e)) p && pc_panel p
      then Some p
      else None
  | None => None
  end.

(** Whether a guest may still decide. A question that waits has no deadline.
    One that was asked at [cutoff] or before is too late. *)
Definition usable (cutoff : nat) (e : exchange) : bool :=
  undecided (ak_state (ex_ask e))
  && match question e with
     | Some q => queued q || (on_air q && began q
                              && negb (reached cutoff (pc_started q)))
     | None => false
     end.

Definition overdue (cutoff : nat) (e : exchange) : bool :=
  undecided (ak_state (ex_ask e))
  && match question e with
     | Some q => on_air q && reached cutoff (pc_started q)
     | None => false
     end.

(** Whether the channel is kept free for the answer. [introduces]: the question
    is said over a song, which was announced with it. [may_wait]: the caller
    still means to play it, if it waits. *)
Definition reserves (cutoff : nat) (programme : string)
  (introduces may_wait : bool) (e : exchange) : bool :=
  usable cutoff e && negb introduces
  && match question e with
     | Some q =>
         named (pc_programme q) programme && (negb (queued q) || may_wait)
     | None => false
     end.

(** ---- Answers ---- *)

(** An answer can wait behind its question and is never heard without it.
    [starting]: it would go on the air now. *)
Definition may_air (starting : bool) (oldest : nat) (e : exchange) : bool :=
  match ak_state (ex_ask e) with
  | Answered =>
      match reply e with
      | Some _ =>
          match question e with
          | Some q =>
              if queued q
              then negb starting && (oldest <=? pc_created q)
              else on_air q && began q
          | None => false
          end
      | None => false
      end
  | _ => false
  end.

(** An earlier exchange without which a later line makes no sense. *)
Definition breaks (oldest : nat) (line : piece) (e : exchange) : bool :=
  match ex_question e with
  | Some q =>
      String.eqb (ak_channel (ex_ask e)) (pc_channel line)
      && named (pc_thread line) (ak_thread (ex_ask e))
      && (pc_admitted q <? pc_admitted line)
      && alike (pc_programme q) (pc_programme line)
      && (dropped q
          || (negb (began q)
              && ((pc_created q <? oldest)
                  || negb (match ak_state (ex_ask e) with
                           | Open | Answered => true
                           | Declined | Withdrawn | Expired => false
                           end)))
          || match ex_reply e with
             | Some r => (pc_admitted r <? pc_admitted line)
                         && (dropped r || too_old oldest r)
             | None => false
             end)
  | None => false
  end.

Definition context_holds (oldest : nat) (line : piece)
  (earlier : list exchange) : bool :=
  negb (existsb (breaks oldest line) earlier).

(** Whether another prepared answer can still build on this piece. *)
Definition stands (oldest : nat) (p : piece) : bool :=
  negb (dropped p) && negb (too_old oldest p).

Definition belongs (channel : string) (programme : option string) (p : piece)
  : bool :=
  String.eqb (pc_channel p) channel && both_named (pc_programme p) programme.

(** The guest who speaks, or spoke last and hands back to the presenter. *)
Definition has_the_floor (channel programme : string) (e : exchange) : bool :=
  match ak_state (ex_ask e) with
  | Answered =>
      match reply e with
      | Some r => belongs channel (Some programme) r && on_air r
      | None => false
      end
  | _ => false
  end.

(** Whether the presenter may turn from this very answer to a song. [floor]
    names the answer that has the floor, [wanted] the one that the caller means,
    and [talked_later] that the clock was set back over later words. *)
Definition hands_back (now : nat) (channel thread : string)
  (floor wanted : option string) (talked_later : bool) (e : exchange) : bool :=
  String.eqb (ak_channel (ex_ask e)) channel
  && String.eqb (ak_thread (ex_ask e)) thread
  && both_named floor (ak_reply (ex_ask e))
  && match wanted with
     | Some id => named (ak_reply (ex_ask e)) id
     | None => true
     end
  && negb talked_later
  && match ex_question e with
     | Some q => reached now (pc_ends q)
     | None => false
     end
  && match ex_reply e with
     | Some r => finished r && reached now (pc_ends r)
     | None => false
     end.

(** ---- What was heard ---- *)

Definition follows (q r : piece) : bool :=
  match pc_started q with
  | Some asked =>
      match pc_started r with
      | Some told =>
          (pc_order q <? pc_order r)
          || ((pc_order q =? pc_order r) && (asked <=? told))
      | None => false
      end
  | None => false
  end.

(** The question and the answer, when both were heard to the end. *)
Definition heard (e : exchange) : option (piece * piece) :=
  match ak_state (ex_ask e) with
  | Answered =>
      match question e with
      | Some q =>
          match reply e with
          | Some r =>
              if finished q && finished r
                 && alike (pc_programme q) (pc_programme r) && follows q r
              then Some (q, r)
              else None
          | None => None
          end
      | None => None
      end
  | _ => None
  end.

Definition quotable (p : piece) : bool :=
  pc_recorded p && match pc_words p with Some _ => true | None => false end.

Definition listed (ids : list string) (p : piece) : bool :=
  existsb (String.eqb (pc_id p)) ids.

(** An exchange to quote, unless the reader has all of it already. *)
Definition quoted (told : list string) (e : exchange)
  : option (piece * piece) :=
  match heard e with
  | Some (q, r) =>
      if quotable q && quotable r && negb (listed told q && listed told r)
      then Some (q, r)
      else None
  | None => None
  end.

(** What a presenter is about to ask, or what a guest is about to say. *)
Record draft := {
  df_host : string;
  df_guest : string;
  df_prompt : option string;
  df_words : string;
  df_answer : option string;
  df_programme : option string;
  df_ask : option string;     (* the one question to look at *)
  df_before : option nat;     (* only the turns before this one *)
  df_told : list string
}.

Definition repeats (d : draft) (e : exchange) : bool :=
  String.eqb (ak_host (ex_ask e)) (df_host d)
  && String.eqb (ak_guest (ex_ask e)) (df_guest d)
  && match df_before d with
     | Some turn => ak_turn (ex_ask e) <? turn
     | None => true
     end
  && match quoted (df_told d) e with
     | Some (q, r) =>
         both_named (pc_programme r) (pc_programme q)
         && (named (df_prompt d) (ak_prompt (ex_ask e))
             || named (pc_words q) (df_words d)
             || both_named (pc_words r) (df_answer d))
         && match df_ask d with
            | Some id => String.eqb (ak_id (ex_ask e)) id
            | None => both_named (pc_programme q) (df_programme d)
            end
     | None => false
     end.

(** Of a conversation, its last turn first. *)
Definition said_before (d : draft) (conversation : list exchange)
  : option exchange :=
  find (repeats d) conversation.

(** The answer that a turn ended with, when the next question was made. *)
Definition ended_by (now turn : nat) (host programme : string) (e : exchange)
  : bool :=
  String.eqb (ak_host (ex_ask e)) host && (ak_turn (ex_ask e) =? turn)
  && match heard e with
     | Some (q, r) =>
         named (pc_programme q) programme && named (pc_programme r) programme
         && reached now (pc_ends r)
     | None => false
     end.

Definition took_part (invitation : string) (e : exchange) : bool :=
  String.eqb (ak_id (ex_ask e)) invitation
  || match ak_state (ex_ask e) with
     | Answered =>
         match ex_reply e with
         | Some r =>
             String.eqb (pc_channel r) (ak_channel (ex_ask e)) && began r
         | None => false
         end
     | _ => false
     end.

Definition within (from until : nat) (instant : option nat) : bool :=
  match instant with
  | Some t => (from <=? t) && (t <=? until)
  | None => false
  end.

(** Whether the question takes the conversation up again after a song, which
    began since the last answer. [thread]: what its introduction was about. *)
Definition returns_after (since : nat) (programme : string) (song intro : piece)
  (thread : option string) (a : ask) : bool :=
  match pc_sort song with
  | Track => pc_song song
  | Voice | Spot => false
  end
  && String.eqb (pc_channel song) (ak_channel a) && on_air song
  && named (pc_programme song) programme && named (pc_speaker song) (ak_host a)
  && voice intro && negb (pc_panel intro) && finished intro
  && String.eqb (pc_channel intro) (pc_channel song)
  && named (pc_programme intro) programme
  && named (pc_speaker intro) (ak_host a)
  && alike (pc_thread intro) (pc_thread song) && named thread (ak_thread a)
  && match pc_started intro with
     | Some t => since <=? t
     | None => false
     end
  && match pc_started song with
     | Some t => reached t (pc_ends intro)
     | None => false
     end
  && within since (ak_created a) (pc_started song).

(** ---- What the presenter has to know ---- *)

Inductive decision :=
| Accepts
| Passes.

(** A question that is still to be heard. Its channel was last closed after the
    piece [closed], and its playout stopped at [stopped]. *)
Definition ahead (programme : string) (oldest closed : nat)
  (stopped : option nat) (q : piece) : bool :=
  named (pc_programme q) programme && (oldest <=? pc_created q)
  && match stopped with
     | Some t => t <? pc_created q
     | None => true
     end
  && negb (began q) && (closed <? pc_admitted q).

(** What a guest decided before the question was heard. *)
Definition decided_early (host programme : string) (oldest closed : nat)
  (stopped : option nat) (e : exchange) : option decision :=
  match question e with
  | Some q =>
      if String.eqb (ak_host (ex_ask e)) host
         && ahead programme oldest closed stopped q
      then
        match ak_state (ex_ask e) with
        | Answered =>
            match reply e with
            | Some r =>
                if queued q && queued r && named (pc_programme r) programme
                then Some Accepts
                else None
            | None => None
            end
        | Declined => if queued q || cancelled q then Some Passes else None
        | _ => None
        end
      else None
  | None => None
  end.

(** An answer that names another guest, and what came after it. *)
Record callout := {
  co_ask : ask;
  co_next_turn : bool;    (* its conversation went on *)
  co_asked_since : bool;  (* somebody was asked on its channel *)
  co_moved_on : bool      (* the presenter spoke, or a song came *)
}.

Definition calls (host : option string) (since : option nat) (c : callout)
  : bool :=
  negb (co_next_turn c)
  && match ak_state (co_ask c) with
     | Answered =>
         match ak_callout (co_ask c) with
         | Some _ => true
         | None => false
         end
     | _ => false
     end
  && match host with
     | Some name => String.eqb (ak_host (co_ask c)) name
     | None => true
     end
  && match since with
     | Some t => t <=? ak_updated (co_ask c)
     | None => true
     end.

(** Of the callouts of a channel, the last one first. *)
Definition called (host : option string) (since : option nat)
  (callouts : list callout) : option callout :=
  match find (calls host since) callouts with
  | Some c =>
      if co_asked_since c || co_moved_on c then None else Some c
  | None => None
  end.

(** What an invitation says of its question. *)
Record letter := {
  lt_channel : option string;
  lt_thread : option string;
  lt_guest : option string;
  lt_host : option string
}.

(** Whether the invitation is the one to this guest, for this question. *)
Definition addressed (guest : string) (l : letter) (a : ask) : bool :=
  String.eqb (ak_guest a) guest && named (lt_guest l) guest
  && named (lt_host l) (ak_host a) && named (lt_channel l) (ak_channel a)
  && named (lt_thread l) (ak_thread a).

(** ---- What this gives ---- *)

Theorem a_decision_is_final :
  forall to from, decides to from = true -> from = Open /\ to <> Open.
Proof.
  intros to from H.
  destruct from; try discriminate H.
  destruct to; try discriminate H; split; first [reflexivity | discriminate].
Qed.

Lemma highest_is_highest :
  forall turns turn, In turn turns -> turn <= highest turns.
Proof.
  intros turns turn. induction turns as [| head rest IH]; intros H;
    [destruct H |].
  cbn [highest]. unfold later.
  destruct (head <=? highest rest) eqn:E.
  - destruct H as [H | H]; [| exact (IH H)].
    subst turn. apply Nat.leb_le. exact E.
  - apply Nat.leb_gt in E.
    destruct H as [H | H]; [subst turn; apply le_n |].
    apply IH in H. lia.
Qed.

Theorem a_new_turn_comes_last :
  forall turns turn, In turn turns -> turn < next_turn turns.
Proof.
  intros turns turn H. apply highest_is_highest in H. unfold next_turn. lia.
Qed.

Theorem an_overdue_question_takes_no_answer :
  forall cutoff e, overdue cutoff e = true -> usable cutoff e = false.
Proof.
  intros cutoff e H. unfold overdue in H. unfold usable.
  apply andb_true_iff in H. destruct H as [_ H].
  destruct (question e) as [q |]; [| discriminate H].
  apply andb_true_iff in H. destruct H as [Ha Hr].
  assert (queued q = false) as Hq.
  { unfold on_air in Ha. unfold queued.
    destruct (pc_status q); first [reflexivity | discriminate Ha]. }
  rewrite Hq, Hr. cbn [negb orb]. rewrite !andb_false_r. reflexivity.
Qed.

Theorem an_answer_waits_for_its_question :
  forall oldest e,
    may_air true oldest e = true ->
    exists q, question e = Some q /\ on_air q = true /\ began q = true.
Proof.
  intros oldest e H. unfold may_air in H.
  destruct (ak_state (ex_ask e)); try discriminate H.
  destruct (reply e); [| discriminate H].
  destruct (question e) as [q |]; [| discriminate H].
  destruct (queued q); [discriminate H |].
  apply andb_true_iff in H. exists q. split; [reflexivity | exact H].
Qed.

Theorem only_an_answer_goes_on_the_air :
  forall starting oldest e,
    may_air starting oldest e = true -> ak_state (ex_ask e) = Answered.
Proof.
  intros starting oldest e H. unfold may_air in H.
  destruct (ak_state (ex_ask e)); try discriminate H. reflexivity.
Qed.

Theorem a_dropped_question_ends_its_conversation :
  forall oldest line earlier e q,
    In e earlier -> ex_question e = Some q -> dropped q = true ->
    ak_channel (ex_ask e) = pc_channel line ->
    named (pc_thread line) (ak_thread (ex_ask e)) = true ->
    pc_admitted q < pc_admitted line ->
    alike (pc_programme q) (pc_programme line) = true ->
    context_holds oldest line earlier = false.
Proof.
  intros oldest line earlier e q Hin Hq Hd Hc Ht Hl Hp.
  unfold context_holds. apply negb_false_iff. apply existsb_exists.
  exists e. split; [exact Hin |]. unfold breaks.
  apply Nat.ltb_lt in Hl.
  rewrite Hq. cbn beta iota.
  rewrite Hc, String.eqb_refl, Ht, Hl, Hp, Hd. reflexivity.
Qed.

Theorem what_came_later_breaks_nothing :
  forall oldest line earlier,
    (forall e q, In e earlier -> ex_question e = Some q ->
                 pc_admitted line <= pc_admitted q) ->
    context_holds oldest line earlier = true.
Proof.
  intros oldest line earlier H. unfold context_holds. apply negb_true_iff.
  destruct (existsb (breaks oldest line) earlier) eqn:E; [| reflexivity].
  apply existsb_exists in E. destruct E as [e [Hin Hb]]. unfold breaks in Hb.
  destruct (ex_question e) as [q |] eqn:Eq; [| discriminate Hb].
  specialize (H e q Hin Eq). apply Nat.ltb_ge in H.
  rewrite H, andb_false_r in Hb. discriminate Hb.
Qed.

Lemma heard_means :
  forall e q r,
    heard e = Some (q, r) ->
    ak_state (ex_ask e) = Answered
    /\ question e = Some q /\ reply e = Some r
    /\ finished q = true /\ finished r = true.
Proof.
  intros e q r. unfold heard.
  destruct (ak_state (ex_ask e)); try discriminate.
  destruct (question e) as [a |]; [| discriminate].
  destruct (reply e) as [b |]; [| discriminate].
  destruct (finished a) eqn:Ea; [| discriminate].
  destruct (finished b) eqn:Eb; [| discriminate].
  destruct (alike (pc_programme a) (pc_programme b)); [| discriminate].
  destruct (follows a b); [| discriminate].
  cbn [andb]. intros H. injection H as Ha Hb. subst a b.
  repeat split; assumption.
Qed.

Theorem only_what_was_heard_is_quoted :
  forall told e q r,
    quoted told e = Some (q, r) ->
    ak_state (ex_ask e) = Answered
    /\ question e = Some q /\ reply e = Some r
    /\ finished q = true /\ finished r = true.
Proof.
  intros told e q r. unfold quoted.
  destruct (heard e) as [[a b] |] eqn:Eh; [| discriminate].
  destruct (quotable a && quotable b && negb (listed told a && listed told b));
    [| discriminate].
  intros H. injection H as Ha Hb. subst a b. apply heard_means. exact Eh.
Qed.

Theorem a_repeat_was_heard_before :
  forall d conversation e,
    said_before d conversation = Some e ->
    In e conversation
    /\ (exists q r, quoted (df_told d) e = Some (q, r))
    /\ (forall turn, df_before d = Some turn -> ak_turn (ex_ask e) < turn).
Proof.
  intros d conversation e H. unfold said_before in H.
  apply find_some in H. destruct H as [Hin H]. split; [exact Hin |].
  unfold repeats in H. apply andb_true_iff in H. destruct H as [H Hq].
  apply andb_true_iff in H. destruct H as [_ Hb]. split.
  - destruct (quoted (df_told d) e) as [[q r] |]; [| discriminate Hq].
    exists q, r. reflexivity.
  - intros turn Ht. rewrite Ht in Hb. apply Nat.ltb_lt. exact Hb.
Qed.

Theorem only_an_answer_has_the_floor :
  forall channel programme e,
    has_the_floor channel programme e = true ->
    ak_state (ex_ask e) = Answered
    /\ exists r, reply e = Some r /\ on_air r = true.
Proof.
  intros channel programme e H. unfold has_the_floor in H.
  destruct (ak_state (ex_ask e)); try discriminate H.
  split; [reflexivity |].
  destruct (reply e) as [r |]; [| discriminate H].
  apply andb_true_iff in H. destruct H as [_ H].
  exists r. split; [reflexivity | exact H].
Qed.

Theorem an_early_decision_is_the_guests :
  forall host programme oldest closed stopped e d,
    decided_early host programme oldest closed stopped e = Some d ->
    ak_state (ex_ask e) = match d with
                          | Accepts => Answered
                          | Passes => Declined
                          end
    /\ exists q, question e = Some q /\ began q = false
                 /\ closed < pc_admitted q.
Proof.
  intros host programme oldest closed stopped e d. unfold decided_early.
  destruct (question e) as [q |]; [| discriminate].
  destruct (String.eqb (ak_host (ex_ask e)) host); [| discriminate].
  destruct (ahead programme oldest closed stopped q) eqn:Ea; [| discriminate].
  unfold ahead in Ea. apply andb_true_iff in Ea. destruct Ea as [Ea Hc].
  apply andb_true_iff in Ea. destruct Ea as [_ Hb].
  apply negb_true_iff in Hb. apply Nat.ltb_lt in Hc. cbn [andb].
  intros H. split.
  - destruct (ak_state (ex_ask e)); try discriminate H.
    + destruct (reply e) as [r |]; [| discriminate H].
      destruct (queued q && queued r && named (pc_programme r) programme);
        [| discriminate H].
      injection H as H. subst d. reflexivity.
    + destruct (queued q || cancelled q); [| discriminate H].
      injection H as H. subst d. reflexivity.
  - exists q. split; [reflexivity |]. split; assumption.
Qed.

Theorem a_callout_ends_when_the_talk_goes_on :
  forall host since callouts c,
    called host since callouts = Some c ->
    co_next_turn c = false /\ co_asked_since c = false
    /\ co_moved_on c = false.
Proof.
  intros host since callouts c. unfold called.
  destruct (find (calls host since) callouts) as [found |] eqn:Ef;
    [| discriminate].
  destruct (co_asked_since found) eqn:Ea; [discriminate |].
  destruct (co_moved_on found) eqn:Em; [discriminate |].
  intros H. injection H as H. subst found.
  apply find_some in Ef. destruct Ef as [_ Ef]. unfold calls in Ef.
  destruct (co_next_turn c); [discriminate Ef |].
  repeat split; assumption.
Qed.

Theorem a_song_comes_between_answer_and_question :
  forall since programme song intro thread a,
    returns_after since programme song intro thread a = true ->
    exists t, pc_started song = Some t /\ since <= t /\ t <= ak_created a.
Proof.
  intros since programme song intro thread a H. unfold returns_after in H.
  apply andb_true_iff in H. destruct H as [_ H]. unfold within in H.
  destruct (pc_started song) as [t |]; [| discriminate H].
  apply andb_true_iff in H. destruct H as [Hs Hc].
  apply Nat.leb_le in Hs. apply Nat.leb_le in Hc.
  exists t. split; [reflexivity |]. split; assumption.
Qed.

(** A saved booking takes precedence over a newsroom association. The
    introduction and its song belong to the same relief presenter. *)
Inductive duty := Regular | Newsroom | Relief.

Definition duty_of (news stood_in : bool) : duty :=
  if stood_in then Relief else if news then Newsroom else Regular.

Definition standalone (p : piece) (role : duty) (intro response invitation : bool) : bool :=
  match role with
  | Regular => voice p && negb (intro || response || invitation)
  | Newsroom | Relief => false
  end.

Theorem a_relief_presenter_keeps_the_credit :
  forall news, duty_of news true = Relief.
Proof. reflexivity. Qed.

Theorem only_unattached_words_stand_alone :
  forall p news relief intro response invitation,
    standalone p (duty_of news relief) intro response invitation = true <->
    voice p = true /\ news = false /\ relief = false /\ intro = false /\ response = false /\ invitation = false.
Proof.
  intros. unfold standalone. destruct news, relief; cbn [duty_of]; try solve [intuition discriminate].
  rewrite andb_true_iff, negb_true_iff, !orb_false_iff. intuition.
Qed.

(** A script that continues the conversation needs its latest exchange.
    The first question, even if it has yet to air, dates the thread.
    A later answer cannot move that opening past either kind of closure. *)
Definition survives (same : bool) (line : option piece) : bool :=
  match line with Some p => same && negb (dropped p) | None => false end.

Definition latest_intact (e : exchange) (asked answered_here : bool) : bool :=
  let live := match ak_state (ex_ask e) with Withdrawn => false | _ => true end in
  let response :=
    match ak_reply (ex_ask e) with
    | None => true
    | Some _ => survives answered_here (reply e)
    end in
  live && survives asked (question e) && response.

Definition since_close (first stopped closed : nat) :=
  (stopped <? first) && (closed <? first).

Definition continues (first stopped closed : nat) (e : exchange)
    (asked answered_here : bool) : bool :=
  since_close first stopped closed && latest_intact e asked answered_here.

Theorem a_later_answer_cannot_reopen_a_conversation :
  forall first stopped closed e asked answered_here,
    continues first stopped closed e asked answered_here = true ->
    stopped < first /\ closed < first.
Proof.
  intros first stopped closed e asked answered_here H.
  unfold continues, since_close in H. rewrite !andb_true_iff, !Nat.ltb_lt in H. tauto.
Qed.

Theorem no_withdrawn_question_can_continue :
  forall e asked answered_here,
    ak_state (ex_ask e) = Withdrawn -> latest_intact e asked answered_here = false.
Proof. intros e asked answered_here H. unfold latest_intact. rewrite H. reflexivity. Qed.

Theorem the_last_question_is_required :
  forall e asked answered_here,
    latest_intact e asked answered_here = true -> survives asked (question e) = true.
Proof.
  intros e asked answered_here H. unfold latest_intact in H. cbv zeta in H.
  rewrite !andb_true_iff in H. tauto.
Qed.

Theorem a_named_reply_is_required :
  forall e id asked answered_here,
    ak_reply (ex_ask e) = Some id ->
    latest_intact e asked answered_here = true -> survives answered_here (reply e) = true.
Proof.
  intros e id asked answered_here R H. unfold latest_intact in H. cbv zeta in H.
  rewrite R, andb_true_iff in H. exact (proj2 H).
Qed.

Theorem no_dropped_piece_survives : forall same p,
  dropped p = true -> survives same (Some p) = false.
Proof. intros same p H. unfold survives. rewrite H. destruct same; reflexivity. Qed.

Theorem an_open_question_can_continue :
  forall first stopped closed e q,
    stopped < first -> closed < first ->
    ak_state (ex_ask e) = Open -> question e = Some q ->
    dropped q = false -> ak_reply (ex_ask e) = None ->
    continues first stopped closed e true false = true.
Proof.
  intros first stopped closed e q A B S Q D R.
  apply Nat.ltb_lt in A. apply Nat.ltb_lt in B.
  unfold continues, since_close, latest_intact. cbv zeta.
  rewrite A, B, S, Q, R. unfold survives. rewrite D. reflexivity.
Qed.

Theorem an_answered_question_can_continue :
  forall first stopped closed e q r id,
    stopped < first -> closed < first ->
    ak_state (ex_ask e) = Answered -> question e = Some q ->
    ak_reply (ex_ask e) = Some id -> reply e = Some r ->
    dropped q = false -> dropped r = false ->
    continues first stopped closed e true true = true.
Proof.
  intros first stopped closed e q r id A B S Q N R D E.
  apply Nat.ltb_lt in A. apply Nat.ltb_lt in B.
  unfold continues, since_close, latest_intact. cbv zeta.
  rewrite A, B, S, Q, N, R. unfold survives. rewrite D, E. reflexivity.
Qed.

(** A completed programme is read at its closing time. The later answer
    can have been withdrawn. Its text and the guest's name go together. *)
Inductive outcome :=
| Closed_turn (how : state)
| At_cut
| Unlinked
| Playing_answer
| Interrupted_answer
| Not_aired.

Definition shows_name (s : state) : bool :=
  match s with Withdrawn => false | _ => true end.

Definition spoken_reply (spoken : option status) :=
  match spoken with
  | Some Finished => Closed_turn Answered
  | Some Playing => Playing_answer
  | Some Skipped => Interrupted_answer
  | _ => Not_aired
  end.

Definition reported (s : state) (by_cut related : bool)
    (spoken : option status) : outcome :=
  if shows_name s then
    if negb by_cut && match spoken with Some _ => false | None => true end
    then At_cut
    else if related then
      if answered s then spoken_reply spoken else Closed_turn s
    else Unlinked
  else Closed_turn Withdrawn.

Definition missed_turn (result : outcome) : bool :=
  match result with Closed_turn Declined | Closed_turn Expired => true | _ => false end.

Definition shows_answer (result : outcome) : bool :=
  match result with Closed_turn Answered => true | _ => false end.

Theorem a_withdrawal_conceals_the_speaker_and_answer :
  forall by_cut related spoken,
    let result := reported Withdrawn by_cut related spoken in
    shows_name Withdrawn = false /\ shows_answer result = false.
Proof. intros. split; reflexivity. Qed.

Theorem a_reported_answer_finished_in_the_same_show :
  forall s by_cut related spoken,
    shows_answer (reported s by_cut related spoken) = true <->
    s = Answered /\ related = true /\ spoken = Some Finished.
Proof.
  intros s by_cut related [how|].
  - destruct s, related, how, by_cut; cbn; intuition discriminate.
  - destruct s, related, by_cut; cbn; intuition discriminate.
Qed.

Theorem the_cut_precedes_a_late_decision :
  forall s related, s <> Withdrawn -> reported s false related None = At_cut.
Proof. destruct s; intros; try reflexivity; contradiction. Qed.

Theorem only_a_refusal_or_expiry_is_a_miss :
  forall s by_cut related spoken, missed_turn (reported s by_cut related spoken) = true ->
    related = true /\ (s = Declined \/ s = Expired).
Proof.
  intros s by_cut related [how|].
  - destruct s, related, by_cut, how; cbn; intuition discriminate.
  - destruct s, related, by_cut; cbn; intuition discriminate.
Qed.

Definition recorded_words (p : piece) :=
  pc_recorded p && match pc_words p with Some _ => true | None => false end.

Definition on_record (p : piece) :=
  recorded_words p &&
  match pc_status p with
  | Playing | Finished | Skipped => began p
  | Queued | Failed | Cancelled => false
  end.

Theorem a_question_needs_its_recording :
  forall p, on_record p = true -> pc_recorded p = true /\ began p = true.
Proof.
  intros p H. unfold on_record, recorded_words in H.
  apply andb_true_iff in H as [R S]. apply andb_true_iff in R as [R _].
  split; [exact R|]. destruct (pc_status p); try discriminate; exact S.
Qed.

Definition mention (asked replied returned decision : bool) : bool :=
  asked || replied || returned || decision.

Theorem a_carried_turn_needs_a_new_event :
  forall replied returned decision, mention false replied returned decision = true <->
    replied = true \/ returned = true \/ decision = true.
Proof. intros. unfold mention. cbn. rewrite !orb_true_iff. tauto. Qed.

(** A reply whose clock was put back is still later if its playout
    number follows the question. Equal numbers require the timestamps. *)
Definition follows_question (q r : piece) (asked heard_at : nat) :=
  (pc_order q <? pc_order r) ||
  ((pc_order q =? pc_order r) && (asked <=? heard_at)).

Theorem no_earlier_start_is_a_reply :
  forall q r asked heard_at, pc_order r < pc_order q ->
    follows_question q r asked heard_at = false.
Proof.
  intros. unfold follows_question.
  rewrite orb_false_iff, andb_false_iff, Nat.ltb_ge, Nat.eqb_neq. lia.
Qed.

Definition in_assignment (range : option (nat * nat))
    (first at_time seq : nat) :=
  match range with
  | Some (lower, upper) => (seq <=? upper) && ((at_time <? first) || (lower <? seq))
  | None => true
  end.

Theorem in_slot_replies_have_the_recorded_start_number :
  forall lower upper first at_time seq,
    first <= at_time ->
    (in_assignment (Some (lower, upper)) first at_time seq = true <->
     lower < seq /\ seq <= upper).
Proof.
  intros. unfold in_assignment. rewrite andb_true_iff, orb_true_iff.
  rewrite Nat.leb_le, !Nat.ltb_lt. lia.
Qed.

Definition response_within (key : string) (first past : nat)
    (range : option (nat * nat)) (q r : piece) (asked at_time : nat) :=
  on_record r && named (pc_programme r) key &&
  (at_time <? past) && follows_question q r asked at_time &&
  in_assignment range first at_time (pc_order r).

Theorem no_reply_at_or_after_the_cut :
  forall key first past range q r asked at_time, past <= at_time ->
    response_within key first past range q r asked at_time = false.
Proof.
  intros. unfold response_within.
  assert (Hcut : (at_time <? past) = false) by (apply Nat.ltb_ge; assumption).
  rewrite Hcut, andb_false_r. reflexivity.
Qed.

(** The bulletin given to a presenter counts interruptions, but only a
    heard, uninterrupted conversation can be offered for continuation.
    An answer may belong to a question in the preceding clock hour. *)

Inductive playback := No_recording | Queued_answer | Started_answer (p : piece).

Definition on_programme (key : option string) (p : piece) : bool :=
  match key with Some id => named (pc_programme p) id | None => true end.

Definition during (first past at_time : nat) : bool :=
  (first <=? at_time) && (at_time <? past).

Definition playback_of (key : option string) (first past : nat)
    (q : piece) (asked : nat) (e : exchange) : playback :=
  if answered (ak_state (ex_ask e)) then
    match reply e with
    | None => No_recording
    | Some r =>
        if on_programme key r then
          match pc_started r with
          | Some at_time =>
              if on_record r && (at_time <? past) && follows_question q r asked at_time
              then Started_answer r else No_recording
          | None =>
              if queued r && recorded_words r && during first past (pc_created r)
              then Queued_answer else No_recording
          end
        else No_recording
    end
  else No_recording.

Definition arrives_here (first : nat) (a : playback) : bool :=
  match a with
  | Started_answer r =>
      match pc_started r with Some stamp => first <=? stamp | None => false end
  | No_recording | Queued_answer => false
  end.

Definition declined_here (first past : nat) (a : ask) : bool :=
  match ak_state a with
  | Declined | Expired => during first past (ak_updated a)
  | _ => false
  end.

Definition recap_turn (key : option string) (first past : nat)
    (e : exchange) : option (piece * playback) :=
  match question e with
  | None => None
  | Some q =>
      match pc_started q with
      | None => None
      | Some asked =>
          let a := playback_of key first past q asked e in
          let carried :=
            match key with
            | None => false
            | Some _ => arrives_here first a || declined_here first past (ex_ask e)
            end in
          if on_programme key q && on_record q && (asked <? past)
            && ((first <=? asked) || carried)
          then Some (q, a) else None
      end
  end.

Definition resume_from (stopped : nat) (q r : piece) : bool :=
  (stopped <? pc_admitted q) && on_air q && on_air r.

Theorem reopening_starts_with_a_new_invitation :
  forall first stopped closed, since_close first stopped closed = true <->
    stopped < first /\ closed < first.
Proof. intros. unfold since_close. rewrite andb_true_iff, !Nat.ltb_lt. tauto. Qed.

Theorem a_withdrawn_guest_has_no_recording_in_the_recap :
  forall key first past q at_time e,
    ak_state (ex_ask e) = Withdrawn ->
    playback_of key first past q at_time e = No_recording.
Proof. intros. unfold playback_of. rewrite H. reflexivity. Qed.

Theorem a_recalled_reply_started_before_the_cut :
  forall key first past q at_time e r,
    playback_of key first past q at_time e = Started_answer r ->
    reply e = Some r /\ on_record r = true /\
    exists stamp, pc_started r = Some stamp /\ stamp < past /\
                  follows_question q r at_time stamp = true.
Proof.
  intros key first past q at_time e r H. unfold playback_of in H.
  destruct (answered (ak_state (ex_ask e))); [| discriminate].
  destruct (reply e) as [p |]; [| discriminate].
  destruct (on_programme key p); [| discriminate].
  destruct (pc_started p) as [stamp |] eqn:T.
  - destruct (on_record p && (stamp <? past) && follows_question q p at_time stamp)
      eqn:P; [| discriminate].
    injection H as H. subst r. rewrite !andb_true_iff, Nat.ltb_lt in P.
    split; [reflexivity|]. split; [tauto|]. exists stamp.
    split; [first [reflexivity | exact T] | tauto].
  - destruct (queued p && recorded_words p && during first past (pc_created p)); discriminate.
Qed.

Theorem no_unsounded_question_in_the_recap :
  forall key first past e q a,
    recap_turn key first past e = Some (q, a) ->
    question e = Some q /\ on_record q = true.
Proof.
  intros key first past e q a H. unfold recap_turn in H.
  destruct (question e) as [asked |]; [| discriminate].
  destruct (pc_started asked); [| discriminate]. cbv zeta in H.
  match type of H with
  | (if ?b then _ else _) = _ => destruct b eqn:B
  end; [| discriminate].
  inversion H. subst. split; [reflexivity |].
  rewrite !andb_true_iff in B. tauto.
Qed.

Theorem no_interrupted_piece_can_prompt_a_return :
  forall stopped q r, resume_from stopped q r = true ->
    stopped < pc_admitted q /\ on_air q = true /\ on_air r = true.
Proof.
  intros stopped q r H. unfold resume_from in H.
  rewrite !andb_true_iff, Nat.ltb_lt in H. tauto.
Qed.

(** An answer can remain the latest answer after a new question has
    started. Pick the last actual question across threads first, then
    check its answer. A pending or declined turn blocks an older one. *)
Definition asked_here (programme : string) (first past closed : nat)
    (e : exchange) :=
  match recap_turn (Some programme) first past e with
  | Some (q, _) =>
      (closed <? pc_admitted q) &&
      match pc_started q with
      | Some at_time => first <=? at_time
      | None => false
      end
  | None => false
  end.

Definition heard_now (programme : string) (now : nat) (wanted : ask)
    (e : exchange) :=
  String.eqb (ak_id (ex_ask e)) (ak_id wanted) &&
  both_named (ak_reply (ex_ask e)) (ak_reply wanted) &&
  ended_by now (ak_turn wanted) (ak_host wanted) programme e &&
  match question e with
  | Some q => reached now (pc_started q) && reached now (pc_ends q)
  | None => false
  end.

(** Newest first by question start, before consulting the guest's
    reply or the identity of the host asking to read it. *)
Definition last_question (programme : string) (first past closed : nat)
    (topic : option string) (newest : list exchange) : option exchange :=
  match topic with
  | None => find (asked_here programme first past closed) newest
  | Some thread =>
      find (fun e => String.eqb (ak_thread (ex_ask e)) thread &&
                     asked_here programme first past closed e) newest
  end.

Theorem asking_about_one_thread_cannot_reveal_another :
  forall p first past closed thread turns e,
    last_question p first past closed (Some thread) turns = Some e ->
    ak_thread (ex_ask e) = thread /\ asked_here p first past closed e = true.
Proof.
  intros p first past closed thread turns e H.
  unfold last_question in H. apply find_some in H as [_ H].
  rewrite andb_true_iff, String.eqb_eq in H. exact H.
Qed.

Definition latest_answer (programme : string) (first past closed now : nat)
    (wanted : ask) (newest : list exchange) :=
  match last_question programme first past closed None newest with
  | Some e => heard_now programme now wanted e
  | None => false
  end.

Theorem a_newer_question_blocks_a_previous_answer :
  forall p first past closed now wanted e rest,
    asked_here p first past closed e = true ->
    ak_id (ex_ask e) <> ak_id wanted ->
    latest_answer p first past closed now wanted (e :: rest) = false.
Proof.
  intros p first past closed now wanted e rest Q Other.
  unfold latest_answer. cbn [last_question find]. rewrite Q. unfold heard_now.
  apply String.eqb_neq in Other. rewrite Other. reflexivity.
Qed.

Theorem an_answer_must_be_the_one_the_presenter_heard :
  forall p first past closed now wanted newest,
    latest_answer p first past closed now wanted newest = true ->
    exists e, find (asked_here p first past closed) newest = Some e /\
      ak_id (ex_ask e) = ak_id wanted /\
      both_named (ak_reply (ex_ask e)) (ak_reply wanted) = true /\
      ended_by now (ak_turn wanted) (ak_host wanted) p e = true.
Proof.
  intros p first past closed now wanted newest H. unfold latest_answer in H. cbn [last_question] in H.
  destruct (find (asked_here p first past closed) newest) as [e |] eqn:E; [| discriminate].
  exists e. split; [first [reflexivity | exact E]|]. unfold heard_now in H.
  rewrite !andb_true_iff, String.eqb_eq in H. tauto.
Qed.

Theorem a_closed_turn_cannot_be_the_latest_question :
  forall p first past closed e q a,
    recap_turn (Some p) first past e = Some (q, a) ->
    pc_admitted q <= closed -> asked_here p first past closed e = false.
Proof.
  intros p first past closed e q a H Old. unfold asked_here. rewrite H.
  apply Nat.ltb_ge in Old. rewrite Old. reflexivity.
Qed.

Definition reads_return (current own available : bool) :=
  current && own && available.

Theorem no_other_participant_reads_the_presenters_return :
  forall current own available,
    reads_return current own available = true <->
    current = true /\ own = true /\ available = true.
Proof. intros. unfold reads_return. rewrite !andb_true_iff. tauto. Qed.

(** The addressed guest can prepare a reply before the presenter is heard.
    A turn number orders invitations. It cannot tell whether an answer
    caught up with its question in the playout.
    Walk the queue once. Collect the candidates nearest the target first
    so that the reader can stop as soon as its window of lines is full. *)
Fixpoint before_question (target : string) (seen waiting : list string)
    : option (list string) :=
  match waiting with
  | [] => None
  | id :: rest =>
      if String.eqb id target then Some seen
      else before_question target (id :: seen) rest
  end.

Theorem the_prefix_ends_at_the_question : forall target waiting seen prior,
  before_question target seen waiting = Some prior ->
  exists earlier later, waiting = List.app earlier (target :: later) /\
    prior = List.app (List.rev earlier) seen.
Proof.
  intros target waiting. induction waiting as [| id rest IH]; intros seen prior H.
  - discriminate.
  - cbn [before_question] in H. destruct (String.eqb id target) eqn:E.
    + apply String.eqb_eq in E. subst id. injection H as H. subst prior.
      exists [], rest. split; reflexivity.
    + destruct (IH (id :: seen) prior H) as [earlier [later [L R]]].
      exists (id :: earlier), later. split.
      * simpl. now rewrite L.
      * simpl. rewrite <- List.app_assoc. exact R.
Qed.

Definition preview_for (guest : option string) (e : exchange) :=
  named guest (ak_guest (ex_ask e)) && undecided (ak_state (ex_ask e)) &&
  match question e with
  | Some q => named (ak_question (ex_ask e)) (pc_id q) &&
              queued q && negb (began q)
  | None => false
  end.

Theorem only_the_invited_guest_previews : forall guest e,
  preview_for guest e = true -> guest = Some (ak_guest (ex_ask e)).
Proof.
  intros [who |] e H; [| discriminate].
  unfold preview_for in H. rewrite !andb_true_iff in H.
  destruct H as [[N _] _]. unfold named in N.
  apply String.eqb_eq in N. now rewrite N.
Qed.

Definition own_turn (current earlier : ask) :=
  String.eqb (ak_channel earlier) (ak_channel current) &&
  String.eqb (ak_thread earlier) (ak_thread current) &&
  String.eqb (ak_host earlier) (ak_host current) &&
  String.eqb (ak_guest earlier) (ak_guest current) &&
  (ak_turn earlier <? ak_turn current) && answered (ak_state earlier).

Theorem a_private_answer_is_earlier_and_has_the_same_speakers :
  forall current earlier, own_turn current earlier = true ->
    ak_host earlier = ak_host current /\ ak_guest earlier = ak_guest current /\
    ak_turn earlier < ak_turn current.
Proof.
  intros current earlier H. unfold own_turn in H.
  rewrite !andb_true_iff, !String.eqb_eq, Nat.ltb_lt in H. tauto.
Qed.

Inductive preview := Omit | Only_answer | Both_lines.

Definition prepared_lines (current : ask) (programme : option string)
    (e : exchange) (question_ready answer_ready : bool) :=
  if own_turn current (ex_ask e) && answer_ready then
    match question e, reply e with
    | Some q, Some r =>
        if named (ak_question (ex_ask e)) (pc_id q) &&
           named (ak_reply (ex_ask e)) (pc_id r) &&
           both_named (pc_programme q) programme &&
           both_named (pc_programme r) programme && queued r && negb (began r)
        then if began q then if on_air q then Only_answer else Omit
             else if queued q && question_ready then Both_lines else Omit
        else Omit
    | _, _ => Omit
    end
  else Omit.

Theorem an_unavailable_answer_hides_its_question : forall a key e ready,
  prepared_lines a key e ready false = Omit.
Proof.
  intros. unfold prepared_lines. rewrite andb_false_r. reflexivity.
Qed.

Theorem a_different_guests_answer_stays_private : forall a key e q r,
  ak_guest (ex_ask e) <> ak_guest a -> prepared_lines a key e q r = Omit.
Proof.
  intros a key e q r H. apply String.eqb_neq in H.
  unfold prepared_lines, own_turn. rewrite H, andb_false_r. reflexivity.
Qed.

(** A presenter may quote a completed exchange and, on a later turn,
    the opening of the same discussion. *)
Definition heard_by (programme host : string) (now : nat) (e : exchange) :=
  if String.eqb (ak_host (ex_ask e)) host &&
     heard_now programme now (ex_ask e) e
  then quoted [] e else None.

Definition opens_for (latest : ask) (e : exchange) :=
  (1 <? ak_turn latest) && (ak_turn (ex_ask e) =? 1) &&
  String.eqb (ak_thread (ex_ask e)) (ak_thread latest).

Theorem a_presenter_quotes_only_their_own_completed_exchange :
  forall p host now e pair,
    heard_by p host now e = Some pair ->
    ak_host (ex_ask e) = host /\ heard_now p now (ex_ask e) e = true /\
    quoted [] e = Some pair.
Proof.
  intros p host now e pair H. unfold heard_by in H.
  destruct (String.eqb (ak_host (ex_ask e)) host &&
            heard_now p now (ex_ask e) e) eqn:E; [| discriminate].
  rewrite andb_true_iff, String.eqb_eq in E. tauto.
Qed.

Theorem an_opening_belongs_to_the_same_discussion :
  forall latest e, opens_for latest e = true ->
    1 < ak_turn latest /\ ak_turn (ex_ask e) = 1 /\
    ak_thread (ex_ask e) = ak_thread latest.
Proof.
  intros latest e H. unfold opens_for in H.
  rewrite !andb_true_iff, Nat.ltb_lt, Nat.eqb_eq, String.eqb_eq in H. tauto.
Qed.

(** Withdrawing one's own answer is distinct from closing the still
    open invitation. Expiry alone never gives this power to a host. *)
Inductive retraction := Keep_turn | End_question | Erase_answer.

Definition retract (operator host guest : bool) (s : state) : retraction :=
  match s with
  | Open => if operator || host || guest then End_question else Keep_turn
  | Answered => if operator || guest then Erase_answer else Keep_turn
  | Declined | Withdrawn | Expired => Keep_turn
  end.

Definition cancel_question (p : piece) := queued p && negb (began p).

Definition retire_answer (s : status) : option status :=
  match s with
  | Queued => Some Cancelled
  | Playing => Some Skipped
  | Finished | Skipped | Failed | Cancelled => None
  end.

Theorem a_host_can_close_an_open_question :
    retract false true false Open = End_question.
Proof. reflexivity. Qed.

Theorem inviting_a_guest_does_not_confer_their_right_of_retraction :
    retract false true false Answered = Keep_turn.
Proof. reflexivity. Qed.

Theorem strangers_never_close_an_exchange : forall s,
    retract false false false s = Keep_turn.
Proof. intros []; reflexivity. Qed.

Theorem only_the_guest_or_operator_can_erase_an_answer : forall operator host guest s,
    retract operator host guest s = Erase_answer ->
    s = Answered /\ (operator = true \/ guest = true).
Proof. intros [] [] [] []; simpl; intro H; try discriminate H; auto. Qed.

Theorem no_closed_question_reopens : forall operator host guest s,
    undecided s = false -> answered s = false ->
    retract operator host guest s = Keep_turn.
Proof. intros operator host guest []; simpl; intros; try discriminate; reflexivity. Qed.

Theorem the_guest_can_take_back_their_answer : forall host,
    retract false host true Answered = Erase_answer.
Proof. intros []; reflexivity. Qed.

Theorem an_audible_question_is_not_cancelled : forall p,
    began p = true -> cancel_question p = false.
Proof. intros p H. unfold cancel_question. rewrite H. destruct (queued p); reflexivity. Qed.

Theorem only_a_live_answer_can_be_cut_short : forall s,
    retire_answer s = Some Skipped <-> s = Playing.
Proof. intros []; split; intro H; try discriminate H; reflexivity. Qed.

Theorem a_cancelled_answer_cannot_have_been_playing : forall s,
    retire_answer s = Some Cancelled <-> s = Queued.
Proof. intros []; split; intro H; try discriminate H; reflexivity. Qed.

(** An invitation fixes its own review requirement. A change of
    programme or the start of playback cannot bypass it. *)
Definition consent_for (accept consent words extras : bool) :=
  if accept then consent && words else negb (consent || words || extras).

Inductive guest_path := Reject_reply | File_reply | Record_reply.

Definition guest_route (review preparing submit : bool) :=
  if review then if preparing && submit then File_reply else Reject_reply
  else if submit then Reject_reply else Record_reply.

Definition guest_options (invited aside mixer share note submit : bool) :=
  (invited || negb (aside || share || note)) &&
  (negb aside || mixer) && (negb note || submit).

Definition shared_reply (preparing share : bool) := preparing && share.

Theorem a_spoken_reply_requires_words_and_consent : forall consent words extras,
    consent_for true consent words extras = true <-> consent = true /\ words = true.
Proof. intros. unfold consent_for. apply andb_true_iff. Qed.

Theorem declining_carries_no_spoken_material : forall consent words extras,
    consent_for false consent words extras = true <->
    consent = false /\ words = false /\ extras = false.
Proof.
  intros. unfold consent_for. rewrite negb_true_iff, !orb_false_iff. tauto.
Qed.

Theorem a_private_invitation_cannot_skip_review : forall preparing submit,
    guest_route true preparing submit <> Record_reply.
Proof. intros [] []; discriminate. Qed.

Theorem answering_late_cannot_reopen_review : forall submit,
    guest_route true false submit = Reject_reply.
Proof. intros []; reflexivity. Qed.

Theorem only_a_prepared_answer_can_reach_the_editor : forall review preparing submit,
    guest_route review preparing submit = File_reply <->
    review = true /\ preparing = true /\ submit = true.
Proof.
  intros review preparing submit. split.
  - destruct review, preparing, submit; simpl; intro H; try discriminate H.
    split; [reflexivity | split; reflexivity].
  - intros [-> [-> ->]]. reflexivity.
Qed.

Theorem an_operator_cannot_share_a_guests_words : forall aside mixer note submit,
    guest_options false aside mixer true note submit = false.
Proof. intros [] [] [] []; reflexivity. Qed.

Theorem an_aside_needs_the_guest_and_a_mixer : forall invited mixer share note submit,
    guest_options invited true mixer share note submit = true ->
    invited = true /\ mixer = true.
Proof. intros [] [] [] [] []; simpl; intro H; try discriminate H; auto. Qed.

Theorem personal_observations_stay_with_a_draft : forall invited aside mixer share,
    guest_options invited aside mixer share true false = false.
Proof. intros [] [] [] []; reflexivity. Qed.

Theorem sharing_requires_a_prepared_answer : forall preparing share,
    shared_reply preparing share = true <-> preparing = true /\ share = true.
Proof. intros. unfold shared_reply. apply andb_true_iff. Qed.
