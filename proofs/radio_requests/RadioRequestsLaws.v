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

Theorem a_piece_fits_its_request :
  forall channel song r,
    refuses channel song r = None ->
    rq_channel r = channel /\ pending r = true /\ rq_coming r = false
    /\ (forall one other,
          song = Some one -> rq_song r = Some other -> one = other).
Proof.
  intros channel song r H. unfold refuses in H.
  destruct (String.eqb (rq_channel r) channel) eqn:Hc; [| discriminate H].
  destruct (other_song song (rq_song r)) eqn:Hs; [discriminate H |].
  destruct (free r) eqn:Hf; [| discriminate H].
  apply String.eqb_eq in Hc. apply free_is_pending in Hf.
  destruct Hf as [Hp Hq].
  split; [exact Hc |]. split; [exact Hp |]. split; [exact Hq |].
  intros one other H1 H2. rewrite H1, H2 in Hs. unfold other_song in Hs.
  apply negb_false_iff in Hs. apply String.eqb_eq in Hs. exact Hs.
Qed.

(** Every open request has an answer in the queue or is counted as waiting. *)
Theorem nobody_is_forgotten :
  forall r, pending r = true -> rq_coming r = true \/ unanswered None r = true.
Proof.
  intros r H. unfold unanswered, recent. rewrite H.
  destruct (rq_coming r); [left | right]; reflexivity.
Qed.

Theorem who_waits_holds_airtime :
  forall since r, unanswered since r = true -> holds_airtime since r = true.
Proof.
  intros since r H. unfold unanswered in H.
  apply andb_true_iff in H. destruct H as [H Hr].
  apply andb_true_iff in H. destruct H as [Hp _].
  unfold holds_airtime. rewrite Hp, Hr. reflexivity.
Qed.

Theorem a_request_ends_when_its_answer_starts :
  forall plays piece r to,
    aired plays piece r = Some to ->
    rq_reply r = Some piece /\ undecided to = false
    /\ (to = Played <-> plays = true).
Proof.
  intros plays piece r to H. unfold aired in H.
  destruct (pending r && answered_by piece r) eqn:Ha; [| discriminate H].
  apply andb_true_iff in Ha. destruct Ha as [_ Ha].
  unfold answered_by in Ha.
  destruct (rq_reply r) as [reply |]; [| discriminate Ha].
  apply String.eqb_eq in Ha. subst reply.
  injection H as H. subst to.
  split; [reflexivity |].
  destruct plays; split; try reflexivity; split; intros H; try reflexivity;
    discriminate H.
Qed.

(** One more fits when there is room, so the open ones never pass the limit. *)
Theorem the_inbox_has_a_limit :
  forall most waiting, has_room most waiting = true -> S waiting <= most.
Proof.
  intros most waiting H. unfold has_room in H. apply Nat.ltb_lt in H. lia.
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
