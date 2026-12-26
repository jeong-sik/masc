(** What the listeners of a radio station ask for.

    A listener leaves a request, for a song or in words only. A presenter queues
    a piece that answers it, or settles it without one. This says which requests
    still need somebody, which hold the airtime of a programme, which one is
    read first, and what may still be done to one. Instants and places are
    numbers that are only compared with each other. *)

From Stdlib Require Import String Bool Arith Lia.

Inductive state :=
| Pending
| Played
| Replied
| Dismissed.

Record request := {
  rq_channel : string;
  rq_song : option string;
  rq_state : state;
  rq_reply : option string;   (* the piece that answers it *)
  rq_coming : bool;           (* that piece waits in the queue *)
  rq_prepared : bool;         (* a script under review answers it *)
  rq_created : nat;
  rq_place : nat              (* its place among all requests ever made *)
}.

Definition undecided (s : state) : bool :=
  match s with
  | Pending => true
  | Played | Replied | Dismissed => false
  end.

Definition pending (r : request) : bool := undecided (rq_state r).

(** ---- What needs somebody ---- *)

(** Asked since the programme started, when it is given. *)
Definition recent (since : option nat) (r : request) : bool :=
  match since with
  | Some start => start <=? rq_created r
  | None => true
  end.

Definition unanswered (since : option nat) (r : request) : bool :=
  pending r && negb (rq_coming r) && recent since r.

(** An older request holds airtime only while its answer waits to be played. *)
Definition holds_airtime (since : option nat) (r : request) : bool :=
  pending r && (recent since r || rq_coming r).

Definition has_room (most waiting : nat) : bool := waiting <? most.

(** ---- What may be done to one ---- *)

Inductive refusal :=
| Elsewhere
| Another_song
| Taken.

Definition other_song (a b : option string) : bool :=
  match a with
  | Some one =>
      match b with
      | Some other => negb (String.eqb one other)
      | None => false
      end
  | None => false
  end.

Definition free (r : request) : bool := pending r && negb (rq_coming r).

(** Why a piece with this song, or without one, cannot answer the request. *)
Definition refuses (channel : string) (song : option string) (r : request)
  : option refusal :=
  if negb (String.eqb (rq_channel r) channel) then Some Elsewhere
  else if other_song song (rq_song r) then Some Another_song
  else if free r then None
  else Some Taken.

(** What a presenter says of a request that no piece answers. *)
Inductive settlement :=
| Answered_in_words
| Turned_down.

Definition outcome (how : settlement) : state :=
  match how with
  | Answered_in_words => Replied
  | Turned_down => Dismissed
  end.

Definition settles (how : settlement) (r : request) : option state :=
  if free r then Some (outcome how) else None.

Definition answered_by (piece : string) (r : request) : bool :=
  match rq_reply r with
  | Some reply => String.eqb reply piece
  | None => false
  end.

(** This piece starts to play. *)
Definition aired (song : bool) (piece : string) (r : request) : option state :=
  if pending r && answered_by piece r
  then Some (if song then Played else Replied)
  else None.

(** Whether this piece of a channel answers a listener who still waits. *)
Definition carries (channel piece : string) (songs_only : bool) (r : request)
  : bool :=
  pending r && String.eqb (rq_channel r) channel && answered_by piece r
  && match rq_song r with
     | Some _ => true
     | None => negb songs_only
     end.

(** ---- Which one is read first ---- *)

Definition on_its_way (r : request) : bool := rq_coming r || rq_prepared r.

Definition fresh (since : option nat) (r : request) : bool :=
  match since with
  | Some start => start <=? rq_created r
  | None => false
  end.

Definition older (a b : request) : bool :=
  if rq_created a =? rq_created b
  then rq_place a <=? rq_place b
  else rq_created a <? rq_created b.

(** Those of this programme, then the earlier ones, then what is on its way. *)
Definition before (since : option nat) (a b : request) : bool :=
  if on_its_way a
  then if on_its_way b then older a b else false
  else if on_its_way b
       then true
       else if fresh since a
            then if fresh since b then older a b else true
            else if fresh since b then false else older a b.

(** ---- Theorems ---- *)

Lemma free_is_pending : forall r,
  free r = true -> pending r = true /\ rq_coming r = false.
Proof.
  intros r H. unfold free in H. apply andb_true_iff in H.
  destruct H as [Hp Hc]. apply negb_true_iff in Hc. split; assumption.
Qed.

Lemma free_when : forall r,
  pending r = true -> rq_coming r = false -> free r = true.
Proof. intros r Hp Hc. unfold free. rewrite Hp, Hc. reflexivity. Qed.

Lemma answers : forall piece r,
  answered_by piece r = true <-> rq_reply r = Some piece.
Proof.
  intros piece r. unfold answered_by.
  destruct (rq_reply r) as [reply |]; split; intros H.
  - apply String.eqb_eq in H. subst reply. reflexivity.
  - injection H as H. subst reply. apply String.eqb_refl.
  - discriminate H.
  - discriminate H.
Qed.

Lemma no_other_song : forall a b,
  (forall one other, a = Some one -> b = Some other -> one = other) ->
  other_song a b = false.
Proof.
  intros a b H. unfold other_song.
  destruct a as [one |]; [| reflexivity].
  destruct b as [other |]; [| reflexivity].
  rewrite (H one other eq_refl eq_refl). rewrite String.eqb_refl. reflexivity.
Qed.

(** Nothing changes a request that was played, answered or turned down. *)
Theorem a_settled_request_stays :
  forall channel song how plays piece r,
    pending r = false ->
    refuses channel song r <> None /\ settles how r = None
    /\ aired plays piece r = None.
Proof.
  intros channel song how plays piece r H.
  unfold refuses, settles, aired, free. rewrite H.
  destruct (negb (String.eqb (rq_channel r) channel)),
    (other_song song (rq_song r));
    repeat split; discriminate.
Qed.

(** A request whose answer waits in the queue gets no second one. *)
Theorem what_is_on_its_way_is_left_alone :
  forall channel song how r,
    rq_coming r = true ->
    refuses channel song r <> None /\ settles how r = None.
Proof.
  intros channel song how r H.
  unfold refuses, settles, free. rewrite H.
  destruct (negb (String.eqb (rq_channel r) channel)),
    (other_song song (rq_song r)), (pending r);
    split; discriminate || reflexivity.
Qed.

(** A piece is refused only for one of these reasons. *)
Theorem a_piece_fits_its_request :
  forall channel song r,
    refuses channel song r = None <->
    rq_channel r = channel /\ pending r = true /\ rq_coming r = false
    /\ (forall one other,
          song = Some one -> rq_song r = Some other -> one = other).
Proof.
  intros channel song r. unfold refuses. split.
  - intros H.
    destruct (String.eqb (rq_channel r) channel) eqn:Hc; [| discriminate H].
    destruct (other_song song (rq_song r)) eqn:Hs; [discriminate H |].
    destruct (free r) eqn:Hf; [| discriminate H].
    apply String.eqb_eq in Hc. apply free_is_pending in Hf.
    destruct Hf as [Hp Hq].
    split; [exact Hc |]. split; [exact Hp |]. split; [exact Hq |].
    intros one other H1 H2. rewrite H1, H2 in Hs. unfold other_song in Hs.
    apply negb_false_iff in Hs. apply String.eqb_eq in Hs. exact Hs.
  - intros [Hc [Hp [Hq Hs]]].
    rewrite (free_when r Hp Hq), (no_other_song song (rq_song r) Hs).
    rewrite Hc, String.eqb_refl. reflexivity.
Qed.

(** One that no piece answers yet ends as the presenter says. *)
Theorem a_request_ends_as_the_presenter_says :
  forall r,
    pending r = true -> rq_coming r = false ->
    settles Answered_in_words r = Some Replied
    /\ settles Turned_down r = Some Dismissed.
Proof.
  intros r Hp Hc. unfold settles. rewrite (free_when r Hp Hc).
  split; reflexivity.
Qed.

(** Every open request has an answer in the queue or is counted as waiting. *)
Theorem nobody_is_forgotten :
  forall r, pending r = true -> rq_coming r = true \/ unanswered None r = true.
Proof.
  intros r H. unfold unanswered, recent. rewrite H.
  destruct (rq_coming r); [left | right]; reflexivity.
Qed.

(** Those of this programme, and an older one while its answer waits. *)
Theorem who_waits_holds_airtime :
  forall since r,
    holds_airtime since r = true <->
    unanswered since r = true \/ (pending r = true /\ rq_coming r = true).
Proof.
  intros since r. unfold holds_airtime, unanswered.
  destruct (pending r), (rq_coming r), (recent since r); simpl;
    split; intros H;
    first [ discriminate H | reflexivity | left; reflexivity
          | right; split; reflexivity
          | destruct H as [H | [H1 H2]]; discriminate ].
Qed.

Theorem a_request_ends_when_its_answer_starts :
  forall plays piece r to,
    aired plays piece r = Some to <->
    pending r = true /\ rq_reply r = Some piece
    /\ to = (if plays then Played else Replied).
Proof.
  intros plays piece r to. unfold aired. split.
  - intros H.
    destruct (pending r && answered_by piece r) eqn:Ha; [| discriminate H].
    apply andb_true_iff in Ha. destruct Ha as [Hp Ha]. apply answers in Ha.
    injection H as H.
    split; [exact Hp |]. split; [exact Ha |]. symmetry. exact H.
  - intros [Hp [Ha Ht]].
    rewrite Hp, (proj2 (answers piece r) Ha), Ht. reflexivity.
Qed.

Theorem a_piece_carries_the_request_that_it_answers :
  forall channel piece songs_only r,
    carries channel piece songs_only r = true <->
    pending r = true /\ rq_channel r = channel /\ rq_reply r = Some piece
    /\ (songs_only = true -> rq_song r <> None).
Proof.
  intros channel piece songs_only r. unfold carries. split.
  - intros H. apply andb_true_iff in H. destruct H as [H Hs].
    apply andb_true_iff in H. destruct H as [H Ha].
    apply andb_true_iff in H. destruct H as [Hp Hc].
    apply String.eqb_eq in Hc. apply answers in Ha.
    split; [exact Hp |]. split; [exact Hc |]. split; [exact Ha |].
    intros Ho Hn. rewrite Ho, Hn in Hs. discriminate Hs.
  - intros [Hp [Hc [Ha Hs]]].
    rewrite Hp, Hc, String.eqb_refl, (proj2 (answers piece r) Ha). simpl.
    destruct (rq_song r) as [song |] eqn:Er; [reflexivity |].
    destruct songs_only; [| reflexivity].
    exfalso. first [exact (Hs eq_refl eq_refl) | exact (Hs eq_refl Er)].
Qed.

(** One more fits exactly while the open ones stay within the limit. *)
Theorem the_inbox_has_a_limit :
  forall most waiting, has_room most waiting = true <-> S waiting <= most.
Proof.
  intros most waiting. unfold has_room. split; intros H.
  - apply Nat.ltb_lt in H. lia.
  - apply Nat.ltb_lt. lia.
Qed.

Lemma older_means : forall a b,
  older a b = true <->
  rq_created a < rq_created b
  \/ (rq_created a = rq_created b /\ rq_place a <= rq_place b).
Proof.
  intros a b. unfold older.
  destruct (rq_created a =? rq_created b) eqn:E.
  - apply Nat.eqb_eq in E. split; intros H.
    + apply Nat.leb_le in H. lia.
    + apply Nat.leb_le. lia.
  - apply Nat.eqb_neq in E. split; intros H.
    + apply Nat.ltb_lt in H. lia.
    + apply Nat.ltb_lt. lia.
Qed.

Lemma older_total : forall a b, older a b = true \/ older b a = true.
Proof.
  intros a b.
  assert (C : (rq_created a < rq_created b
               \/ (rq_created a = rq_created b /\ rq_place a <= rq_place b))
              \/ (rq_created b < rq_created a
                  \/ (rq_created b = rq_created a
                      /\ rq_place b <= rq_place a))) by lia.
  destruct C as [C | C]; [left | right]; apply older_means; exact C.
Qed.

Lemma older_trans : forall a b c,
  older a b = true -> older b c = true -> older a c = true.
Proof.
  intros a b c H1 H2. apply older_means in H1. apply older_means in H2.
  apply older_means. lia.
Qed.

Theorem any_two_requests_have_an_order :
  forall since a b, before since a b = true \/ before since b a = true.
Proof.
  intros since a b. unfold before.
  destruct (on_its_way a), (on_its_way b), (fresh since a), (fresh since b);
    cbv iota; auto using older_total.
Qed.

Theorem the_order_has_no_circles :
  forall since a b c,
    before since a b = true -> before since b c = true ->
    before since a c = true.
Proof.
  intros since a b c. unfold before.
  destruct (on_its_way a), (on_its_way b), (on_its_way c),
    (fresh since a), (fresh since b), (fresh since c);
    cbv iota; intros H1 H2;
    solve [reflexivity | discriminate H1 | discriminate H2
          | exact (older_trans a b c H1 H2)].
Qed.

Theorem what_is_on_its_way_is_read_last :
  forall since a b,
    on_its_way a = false -> on_its_way b = true ->
    before since a b = true /\ before since b a = false.
Proof.
  intros since a b Ha Hb. unfold before. rewrite Ha, Hb.
  split; reflexivity.
Qed.

Theorem this_programme_is_read_first :
  forall start a b,
    on_its_way a = false -> start <= rq_created a ->
    on_its_way b = true \/ rq_created b < start ->
    before (Some start) a b = true /\ before (Some start) b a = false.
Proof.
  intros start a b Ha Hs Hb. unfold before. rewrite Ha.
  destruct (on_its_way b) eqn:Hw; [split; reflexivity |].
  destruct Hb as [Hb | Hb]; [congruence |].
  unfold fresh. apply Nat.leb_le in Hs. rewrite Hs.
  assert (E : (start <=? rq_created b) = false) by (apply Nat.leb_gt; exact Hb).
  rewrite E. split; reflexivity.
Qed.

(** A presenter can acknowledge a play, but cannot make one. An identical
    acknowledgement of any completed request leaves its attribution intact. *)
Inductive claim :=
| Check_play
| Say (how : settlement).

Inductive resolution :=
| Unchanged
| Not_played
| Already_handled
| Save (how : settlement).

Definition claimed (c : claim) : state :=
  match c with Check_play => Played | Say how => outcome how end.

Definition same_state (s other : state) : bool :=
  match s, other with
  | Pending, Pending | Played, Played | Replied, Replied | Dismissed, Dismissed => true
  | _, _ => false
  end.

Definition respond (c : claim) (r : request) : resolution :=
  if same_state (rq_state r) (claimed c) then Unchanged
  else match c with
       | Check_play => Not_played
       | Say how =>
           match settles how r with
           | Some _ => Save how
           | None => Already_handled
           end
       end.

Theorem a_presenter_cannot_record_a_play :
  forall r, respond Check_play r = Unchanged <-> rq_state r = Played.
Proof.
  intro r. unfold respond, claimed. destruct (rq_state r); cbn;
    split; intro E; first [reflexivity | discriminate E].
Qed.

Theorem a_second_reply_changes_nothing :
  forall c r, rq_state r = claimed c -> respond c r = Unchanged.
Proof.
  intros c r E. unfold respond. rewrite E. destruct (claimed c); reflexivity.
Qed.

Theorem only_a_free_request_can_be_settled :
  forall c r how,
    respond c r = Save how ->
    c = Say how /\ pending r = true /\ rq_coming r = false /\
    settles how r = Some (outcome how).
Proof.
  intros c r how E. unfold respond in E.
  destruct (same_state (rq_state r) (claimed c)); [discriminate E|].
  destruct c as [|asked]; [discriminate E|].
  unfold settles in E. destruct (free r) eqn:Hfree; [|discriminate E].
  injection E as E. subst asked.
  unfold settles. rewrite Hfree. unfold free in Hfree.
  apply andb_true_iff in Hfree as [Hpending Hcoming].
  apply negb_true_iff in Hcoming. repeat split; assumption.
Qed.
