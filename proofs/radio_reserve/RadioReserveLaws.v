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

(** The curator can work while the presenter is in conversation.
    An assignment never takes a listener's turn, a promised song or
    a recording the station can already use. *)
Definition consult (live fresh enabled staffed wired separate : bool) : bool :=
  live && fresh && enabled && staffed && wired && separate.

Definition opening (playing stage listener promised_song space : bool) : bool :=
  playing && negb stage && negb listener && negb promised_song && space.

Theorem the_curator_is_not_the_presenter :
  forall live fresh enabled staffed wired separate,
    consult live fresh enabled staffed wired separate = true ->
    live = true /\ fresh = true /\ enabled = true /\ staffed = true /\
    wired = true /\ separate = true.
Proof. intros. unfold consult in H. rewrite !andb_true_iff in H. tauto. Qed.

Theorem the_desk_cannot_displace_a_listener :
  forall playing stage promised_song space, opening playing stage true promised_song space = false.
Proof. intros. unfold opening. destruct playing, stage; reflexivity. Qed.

Theorem the_desk_cannot_displace_a_promise :
  forall playing stage listener space, opening playing stage listener true space = false.
Proof. intros. unfold opening. destruct playing, stage, listener; reflexivity. Qed.

Inductive page := No_page | Ask_curator | Tell_presenter.

Definition page_for (stocked offered valid busy pickup : bool) : page :=
  if stocked then No_page
  else if negb offered then Ask_curator
  else if valid && negb busy && negb pickup then Tell_presenter else No_page.

Theorem a_ready_reserve_needs_no_page :
  forall offered valid busy pickup, page_for true offered valid busy pickup = No_page.
Proof. intros. reflexivity. Qed.

Theorem an_empty_reserve_can_be_researched_in_private :
  forall valid busy pickup, page_for false false valid busy pickup = Ask_curator.
Proof. intros. reflexivity. Qed.

Theorem only_an_open_microphone_hears_a_proposal :
  forall stocked offered valid busy pickup,
    page_for stocked offered valid busy pickup = Tell_presenter <->
    stocked = false /\ offered = true /\ valid = true /\ busy = false /\ pickup = false.
Proof. destruct stocked, offered, valid, busy, pickup; cbn; intuition discriminate. Qed.

(** A repeated hand-in can acknowledge the exact same offer, but must
    not change the credited recording or its listening note. *)
Inductive hand_in := Save_offer | Already_saved | Conflicting_offer.

Definition submit (known same : bool) : hand_in :=
  if known then if same then Already_saved else Conflicting_offer else Save_offer.

Theorem an_offer_cannot_be_overwritten :
  forall same, submit true same <> Save_offer.
Proof. destruct same; discriminate. Qed.

(** Explicit recording links are taken both when the curator offers
    the recording and when the presenter picks it. Matching words
    are never proof of identity. *)
Inductive link := Unrelated | Recording_changed | Credit_curator.

Definition attribute (was_linked is_linked same_id same_length unchanged : bool) : link :=
  if was_linked || is_linked then
    if same_length && (negb same_id || unchanged) then Credit_curator else Recording_changed
  else Unrelated.

Theorem credit_needs_a_link_and_the_full_length :
  forall was_linked is_linked same_id same_length unchanged,
    attribute was_linked is_linked same_id same_length unchanged = Credit_curator ->
    (was_linked = true \/ is_linked = true) /\ same_length = true /\
    (same_id = true -> unchanged = true).
Proof.
  intros a b c d e H. unfold attribute in H.
  destruct (a || b) eqn:A; [| discriminate].
  destruct (d && (negb c || e)) eqn:B; [| discriminate].
  apply orb_true_iff in A. apply andb_true_iff in B as [D B].
  rewrite orb_true_iff, negb_true_iff in B. destruct c; intuition discriminate.
Qed.

Theorem a_saved_link_still_credits_another_upload :
  forall now unchanged, attribute true now false true unchanged = Credit_curator.
Proof. intros. reflexivity. Qed.

Theorem a_changed_upload_cannot_inherit_the_credit :
  forall was_linked is_linked, attribute was_linked is_linked true true false <> Credit_curator.
Proof. destruct was_linked, is_linked; discriminate. Qed.

(** The delivery id can appear only in the operator's view. The
    presenter can consult an existing suggestion on returning to the
    microphone, but this exception never reopens a call. *)
Inductive reader := Director | Curator | Presenter | Other.
Inductive access := Hidden | Assignment | With_receipt.

Definition visibility (who : reader) (busy pickup returning saved : bool) : access :=
  match who with
  | Director => if saved then Assignment else With_receipt
  | Curator => Assignment
  | Presenter =>
      if busy || (pickup && negb (returning && saved)) then Hidden else Assignment
  | Other => Hidden
  end.

Theorem a_receipt_is_only_for_the_director :
  forall who busy pickup returning saved,
    visibility who busy pickup returning saved = With_receipt ->
    who = Director /\ saved = false.
Proof.
  intros who busy pickup returning saved.
  destruct who, saved; cbn; try discriminate; try tauto;
    destruct busy, pickup, returning; discriminate.
Qed.

Theorem a_return_cannot_reopen_the_microphone :
  forall busy returning stocked,
    visibility Presenter busy true returning true = Assignment ->
    page_for stocked true true busy true = No_page.
Proof. intros busy returning stocked _. destruct busy, stocked; reflexivity. Qed.

Theorem a_return_can_show_the_saved_offer :
  visibility Presenter false true true true = Assignment /\
  visibility Presenter false true true false = Hidden /\
  visibility Presenter false true false true = Hidden.
Proof. repeat split. Qed.

Theorem another_desk_cannot_read_the_offer :
  forall busy pickup returning saved, visibility Other busy pickup returning saved = Hidden.
Proof. reflexivity. Qed.
