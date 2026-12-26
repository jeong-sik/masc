(** Which reviewed recording may fill an opening (radio RFC #60381).
    The reader supplies the current catalogue, all the reservations and
    the latest start of each song across its equivalent uploads. *)

From Stdlib Require Import Bool List String PeanoNat.
Open Scope nat_scope.
Import ListNotations.

Inductive supply := Blocked | Fresh | Resting.

(** A station recording or an upload promised to a listener or presenter
    is reserved. No shortage can make a reserved song available. *)
Definition supply_of (minimum seconds : nat) (reserved playable recent : bool) : supply :=
  if (minimum <=? seconds) && negb reserved && playable
  then if recent then Resting else Fresh
  else Blocked.

Theorem only_an_available_recording_can_return :
  forall minimum seconds reserved playable recent,
    supply_of minimum seconds reserved playable recent <> Blocked <->
    minimum <= seconds /\ reserved = false /\ playable = true.
Proof.
  intros. unfold supply_of.
  destruct ((minimum <=? seconds) && negb reserved && playable) eqn:H.
  - rewrite !andb_true_iff, negb_true_iff, Nat.leb_le in H.
    destruct recent; intuition discriminate.
  - split; [tauto|]. intros [S [R P]]. subst.
    apply Nat.leb_le in S. rewrite S in H. discriminate.
Qed.

(** The introduction is still unrecorded. A positive amount of airtime
    must remain after the music and the tick between the two pieces. *)
Definition room_for_words (room song step : nat) : bool :=
  song + step <? room.

Theorem the_intro_has_time_of_its_own :
  forall room song step,
    room_for_words room song step = true <-> song + step < room.
Proof. intros. apply Nat.ltb_lt. Qed.

(** Only an already eligible fresh recording may take editorial priority.
    A draw is from the same set. Only an empty set opens the rest list. *)
Inductive source := Listed (id : string) | Draw | Revisit.

Definition choose (wanted : list string) (fresh : string -> bool) (any : bool) : source :=
  match find fresh wanted with
  | Some id => Listed id
  | None => if any then Draw else Revisit
  end.

Theorem the_list_does_not_override_availability :
  forall wanted fresh any id,
    choose wanted fresh any = Listed id -> In id wanted /\ fresh id = true.
Proof.
  intros wanted fresh any id H. unfold choose in H.
  destruct (find fresh wanted) as [picked|] eqn:E.
  - inversion H; subst. now apply find_some in E.
  - destruct any; discriminate.
Qed.

Theorem a_fresh_choice_prevents_an_early_return :
  forall wanted fresh, choose wanted fresh true <> Revisit.
Proof. intros. unfold choose. destruct (find fresh wanted); discriminate. Qed.

Record hearing := { upload : string; heard : nat }.

Definition since (latest : nat) (chosen : option hearing) : nat :=
  match chosen with Some song => heard song | None => latest end.

(** [latest] is over the whole channel. Every candidate's [heard] is
    over all its uploads. A tie with the channel's latest is excluded. *)
Fixpoint oldest (latest : nat) (songs : list hearing) : option hearing :=
  match songs with
  | [] => None
  | song :: rest =>
      let best := oldest latest rest in
      if heard song <? since latest best then Some song else best
  end.

Theorem no_immediate_repeat :
  forall latest songs song,
    oldest latest songs = Some song -> In song songs /\ heard song < latest.
Proof.
  intros latest songs. induction songs as [|head rest IH]; intros song H.
  - discriminate.
  - cbn [oldest] in H.
    remember (oldest latest rest) as best eqn:B in *.
    assert (bound : since latest best <= latest).
    { destruct best as [chosen|].
      - exact (Nat.lt_le_incl _ _ (proj2 (IH chosen eq_refl))).
      - apply Nat.le_refl. }
    destruct (heard head <? since latest best) eqn:E; rewrite ?E in H.
    + replace song with head by (inversion H; reflexivity).
      apply Nat.ltb_lt in E. split; [left; reflexivity|].
      exact (Nat.lt_le_trans _ _ _ E bound).
    + destruct (IH song H) as [member earlier].
      split; [now right|exact earlier].
Qed.

Theorem longest_rest :
  forall latest songs other, In other songs ->
    since latest (oldest latest songs) <= heard other.
Proof.
  intros latest songs. induction songs as [|head rest IH]; intros other H.
  - inversion H.
  - cbn [oldest]. destruct (heard head <? since latest (oldest latest rest)) eqn:E.
    + apply Nat.ltb_lt in E. cbn [since]. destruct H as [<-|H].
      * apply Nat.le_refl.
      * exact (Nat.le_trans _ _ _ (Nat.lt_le_incl _ _ E) (IH other H)).
    + apply Nat.ltb_ge in E. destruct H as [<-|H].
      * exact E.
      * now apply IH.
Qed.

Theorem an_older_recording_is_not_lost :
  forall latest songs song, In song songs -> heard song < latest ->
    oldest latest songs <> None.
Proof.
  intros latest songs song H E absent.
  pose proof (longest_rest latest songs song H) as bound.
  rewrite absent in bound. cbn in bound. exact (Nat.lt_irrefl _ (Nat.lt_le_trans _ _ _ E bound)).
Qed.

(** A prepared early return must still have the same most recent start.
    A fresh pick does not turn into an early return while its voice is
    being recorded. *)
Definition still_free (now : supply) (previous current : option nat) : bool :=
  let unchanged :=
    match previous with
    | None => match now with Fresh => true | _ => false end
    | Some a => match current with Some b => a =? b | None => false end
    end in
  match now with
  | Blocked => false
  | Fresh | Resting => unchanged
  end.

Theorem a_new_reservation_cancels_both_kinds :
  forall previous current, still_free Blocked previous current = false.
Proof. reflexivity. Qed.

Theorem changed_history_cancels_an_early_return :
  forall now before after,
    still_free now (Some before) (Some after) = true -> before = after.
Proof.
  intros now before after H. destruct now; cbn in H; try discriminate;
    now apply Nat.eqb_eq in H.
Qed.

(** The deadline saved at the first word survives a restart. A delayed
    tick at the last note is allowed, a partial song is not. *)
Definition promised (owned playable : bool) (stop : nat) (deadline : option nat) : bool :=
  match deadline with
  | Some limit => negb owned && playable && (stop <=? limit)
  | None => false
  end.

Theorem only_a_whole_promised_song_starts :
  forall owned playable stop deadline, promised owned playable stop deadline = true <->
    owned = false /\ playable = true /\ exists limit, deadline = Some limit /\ stop <= limit.
Proof.
  intros owned playable stop [limit|]; cbn.
  - rewrite !andb_true_iff, negb_true_iff, Nat.leb_le. split.
    + intros [[O P] S]. split; [exact O|]. split; [exact P|]. now exists limit.
    + intros [O [P [d [E S]]]]. inversion E; subst. auto.
  - split; [discriminate|]. intros [_ [_ [d [E _]]]]. discriminate.
Qed.
