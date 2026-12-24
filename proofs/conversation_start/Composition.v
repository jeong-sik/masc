(** What a clear, a stored row, a summary and a late result do to the question
    whether an act of the Keeper needs an answer first.

    [ConversationStartLaws] says who wrote what the model has in front of it.
    [OutsideTextLaws] asks about an act by the writers of the session record.
    The value they share is that record: the lines of
    [session-record.jsonl].

    [TurnDeliveryLaws] says what the Librarian's work in progress can be about.
    A request carries that text too, and its writers are on the same record. *)

From Stdlib Require Import List Arith Lia.
From MascTurnDelivery Require TurnDeliveryLaws.
From MascOutsideText Require OutsideTextLaws.
From MascConversationStart Require ConversationStartLaws.
Import ListNotations.
Module C := ConversationStartLaws.
Module D := TurnDeliveryLaws.
Module T := OutsideTextLaws.

Section Guard.
  Context {P S K : Type}.
  Variable p_eqb : P -> P -> bool.
  Variable k_eqb : K -> K -> bool.
  Hypothesis k_eqb_eq : forall a b, k_eqb a b = true <-> a = b.
  Variable mgr : T.managers P.
  Variable fact : S -> S -> T.account_fact P.

  Definition nobody_noted : T.identity P S := T.Unknown_writer.
  Definition live := C.live nobody_noted.

  (** One line of the file as events of [OutsideTextLaws]. A clear starts the
      session again, and the text it left in place enters the new one. A start
      line stands first in its file and brings nobody. *)
  Definition events (l : C.line nat nat (T.identity P S))
      : list (T.session_event P S) :=
    match l with
    | C.Started => []
    | C.Started_midway => [T.Entered (T.carried T.Unrecorded)]
    | C.Cleared _ kept => [T.New_session; T.Entered kept]
    | C.Entered ws => [T.Entered ws]
    end.

  Lemma run_from lines : forall k,
    T.session_run (C.here k) (flat_map events lines)
    = C.here (fold_left (C.know nobody_noted) lines k).
  Proof.
    induction lines as [|l rest IH]; intros k; [reflexivity |].
    cbn [flat_map fold_left]. rewrite <- IH.
    destruct l; cbn [events app T.session_run T.session_step C.know C.here];
      rewrite ?app_nil_r; reflexivity.
  Qed.

  (** Reading the file as events of a session, and as what is known of one
      conversation, names the same writers. *)
  Theorem both_readings_of_the_file_agree lines :
    T.session_run [] (flat_map events lines)
    = C.here (C.known_of nobody_noted lines).
  Proof. exact (run_from lines (C.Known [] [])). Qed.

  (** [Keeper_session_record.record]: the writers a rule judges by. *)
  Definition record (l : C.life (T.identity P S)) : T.record_state P S :=
    T.Recorded (C.here (C.known_of nobody_noted (C.file l))).

  (** A rule of the Keeper that names the standing of somebody whose text the
      model has in front of it asks before every act it names, an answer in
      this conversation too. No order of turns, stored rows, summaries, late
      results and clears gets around that. *)
  Theorem a_rule_asks_about_everybody_who_is_read
      moves writer standing k rules row principal e :
    In writer (C.read (live moves)) ->
    T.standing_of p_eqb mgr fact principal writer = Some standing ->
    In row rules -> T.rule_keeper row = k ->
    In standing (T.rule_writers row) ->
    In e (T.rule_ask row) -> T.askable e = true ->
    T.decide p_eqb k_eqb mgr k (T.Rules_read rules) (record (live moves)) fact
      principal e = T.Ask.
  Proof.
    intros read stands member owner named asked askable.
    apply (T.rule_is_enforced p_eqb k_eqb k_eqb_eq mgr k rules _ fact principal e
             row standing member owner named); [| exact asked | exact askable].
    apply T.standings_In. exists writer. split; [| exact stands].
    apply C.everybody_who_is_read_is_named. exact read.
  Qed.

  Lemma no_rule_matches_nobody e (rules : list (T.rule K)) :
    existsb (T.rule_matches [] e) rules = false.
  Proof.
    induction rules as [|r rest IH]; [reflexivity |].
    cbn [existsb]. rewrite IH. unfold T.rule_matches.
    assert (nobody : existsb (T.mem_standing []) (T.rule_writers r) = false).
    { induction (T.rule_writers r) as [|w ws IW]; [reflexivity | exact IW]. }
    rewrite nobody. reflexivity.
  Qed.

  (** After a clear of everything nothing is asked on account of the
      conversation that was cleared, whichever of its rows a turn looks at.
      That holds until text of it enters again with its writers, as a late
      result does. *)
  Theorem a_cleared_conversation_asks_nothing moves n k rules principal e :
    C.waiting (live moves) = [] ->
    T.decide p_eqb k_eqb mgr k (T.Rules_read rules)
      (record
         (C.step nobody_noted (live (moves ++ [C.History_cleared true true]))
            (C.Row_shown n)))
      fact principal e = T.Run.
  Proof.
    intros none. unfold live.
    rewrite (C.a_clear_hides_every_row nobody_noted moves true true n).
    unfold record.
    rewrite (proj1 (C.a_clear_of_everything_leaves_nobody nobody_noted moves none)).
    unfold T.decide. destruct (T.askable e); [| reflexivity].
    cbn [T.standings]. rewrite no_rule_matches_nobody. reflexivity.
  Qed.

  (** Without the start line. A guest wrote, the history was cleared, and a
      store was read by the Keeper's name: the model has the guest's text and
      a rule about guests lets the act run. *)
  Theorem a_store_read_by_name_gets_around_the_rule guest standing k principal e :
    let l :=
      C.shown_by_name
        (live (C.a_guest_wrote guest ++ [C.History_cleared true true])) 0 in
    let rule := T.mk_rule k [standing] [e] in
    In guest (C.read l) /\
    T.decide p_eqb k_eqb mgr k (T.Rules_read [rule]) (record l) fact principal e
      = T.Run.
  Proof.
    cbv zeta. split; [left; reflexivity |].
    unfold record, live.
    rewrite (proj2 (C.a_store_read_by_name_brings_back_a_nameless_guest
                      nobody_noted guest)).
    unfold T.decide. destruct (T.askable e); [| reflexivity].
    cbn [T.standings]. rewrite no_rule_matches_nobody. reflexivity.
  Qed.
End Guard.

(** * The work in progress

    The Librarian keeps one text about what the Keeper is in the middle of, and
    a request carries it once reading has passed every clear of the turn log
    ([Keeper_covered_point.place_of]). One clear writes two files. Its line in
    the turn log ends that text, and the line of the session record ends the
    list of writers. The turn log goes first and the record last.

    What the Librarian takes from Memory is not text of a conversation, and
    nothing here says who wrote it. The log is one file here: when an operator
    has it read again from the start, the work is dropped ([D.Reads_again]). *)
Section Work.
  Context {W : Type}.
  Variable unknown : W.

  (** The two files, and who wrote the text of each conversation. A unit of
      the log says whether it holds something to read and whether a clear
      closed it. Conversations are numbered by the clears before them. *)
  Record files := Files
    { record_lines : list (C.line nat nat W)
    ; log : list (bool * bool)
    ; wrote_in : list (nat * W)
    }.

  Definition conversations (f : files) : nat := D.after_rows snd 0 (log f).

  (** [something]: the unit of the log that the event leaves holds text to
      read. The unit of a clear holds what was still open, and that is the end
      of the conversation it closes.

      - [Text_enters ws something]: a turn takes text of [ws].
      - [Cleared m something]: a clear that left nothing in place.
      - [Cut_short something]: one that stopped before the record's line.
      - [Left_some m something]: one that left something. *)
  Inductive event :=
    | Text_enters (ws : list W) (something : bool)
    | Cleared (m : C.mark nat nat) (something : bool)
    | Cut_short (something : bool)
    | Left_some (m : C.mark nat nat) (something : bool).

  (** Who wrote the conversation that runs. *)
  Definition wrote_here (f : files) : list W :=
    map snd (filter (fun t => Nat.eqb (fst t) (conversations f)) (wrote_in f)).

  (** What a clear leaves in place is read again from the start, as text of the
      conversation that follows: a System message it kept, or any message when
      it stopped too early. Everybody of the ended one may have written it. *)
  Definition left_in_place (f : files) : list (nat * W) :=
    map (pair (S (conversations f))) (wrote_here f).

  Definition record_line (everything_went : bool) (m : C.mark nat nat) (f : files) :=
    C.Cleared m (C.kept_by_a_clear unknown everything_went (record_lines f)).

  Definition happens (f : files) (e : event) : files :=
    match e with
    | Text_enters ws something =>
      Files (record_lines f ++ [C.Entered ws]) (log f ++ [(something, false)])
        (wrote_in f ++ map (pair (conversations f)) ws)
    | Cleared m something =>
      Files (record_lines f ++ [record_line true m f]) (log f ++ [(something, true)])
        (wrote_in f)
    | Cut_short something =>
      Files (record_lines f) (log f ++ [(something, true)])
        (wrote_in f ++ left_in_place f)
    | Left_some m something =>
      Files (record_lines f ++ [record_line false m f]) (log f ++ [(something, true)])
        (wrote_in f ++ left_in_place f)
    end.

  Definition fresh : files := Files [C.Started] [] [].

  Definition on_record (f : files) : list W :=
    C.here (C.known_of unknown (record_lines f)).

  Lemma after_app rows more : forall n,
    D.after_rows (@snd bool bool) n (rows ++ more)
    = D.after_rows snd (D.after_rows snd n rows) more.
  Proof.
    induction rows as [|x rest IH]; intros n; [reflexivity |].
    cbn [app D.after_rows]. apply IH.
  Qed.

  Definition joined (f : files) : Prop :=
    forall t w, In (t, w) (wrote_in f) ->
      t <= conversations f /\ (t = conversations f -> In w (on_record f)).

  Lemma left_in_place_is_named f t w :
    joined f -> In (t, w) (left_in_place f) ->
    t = S (conversations f) /\ In w (on_record f).
  Proof.
    intros J. unfold left_in_place, wrote_here. rewrite in_map_iff.
    intros [v [E I]]. inversion E; subst. split; [reflexivity |].
    apply in_map_iff in I. destruct I as [[u x] [X I]]. cbn [snd] in X. subst x.
    apply filter_In in I. destruct I as [I Q]. apply Nat.eqb_eq in Q.
    exact (proj2 (J u w I) Q).
  Qed.

  Lemma happens_joined f e : joined f -> joined (happens f e).
  Proof.
    intros J t w. pose proof (left_in_place_is_named f) as Left.
    unfold on_record, conversations in *.
    destruct e as [ws something|m something|something|m something];
      cbn [happens record_lines log wrote_in]; rewrite after_app;
      cbn [D.after_rows snd]; rewrite ?C.known_of_snoc;
      unfold record_line, C.kept_by_a_clear; cbn [C.know C.here].
    - rewrite in_app_iff, in_map_iff. intros [I | [x [E I]]].
      + destruct (J t w I) as [L S]. split; [exact L |].
        intros Q. apply in_app_iff. right. exact (S Q).
      + inversion E. subst. split; [apply le_n |].
        intros _. apply in_app_iff. left. exact I.
    - intros I. destruct (J t w I) as [L _]. unfold conversations in L. split; lia.
    - rewrite in_app_iff. intros [I | I].
      + destruct (J t w I) as [L _]. unfold conversations in L. split; lia.
      + destruct (Left t w J I) as [E N]. split; [lia | intros _; exact N].
    - rewrite in_app_iff. intros [I | I].
      + destruct (J t w I) as [L _]. unfold conversations in L. split; lia.
      + destruct (Left t w J I) as [E N]. split; [lia | intros _; exact N].
  Qed.

  Lemma files_are_joined events : joined (fold_left happens events fresh).
  Proof.
    assert (K : forall f, joined f -> joined (fold_left happens events f)).
    { induction events as [|e rest IH]; intros f J; [exact J |].
      cbn [fold_left]. apply IH, happens_joined, J. }
    apply K. intros t w I. destruct I.
  Qed.

  (** Everybody whose text the work can hold is on the record when a request
      carries it, also who wrote what a clear left in place. Turns and clears
      come in any order, and a clear may stop between its two lines. *)
  Theorem the_work_shown_has_only_writers_on_record events readings n t w :
    let f := fold_left happens events fresh in
    let read := fold_left (D.wrote fst snd) readings D.at_first in
    D.all_from_their_questions fst snd D.at_first readings ->
    D.clears_passed read = conversations f ->
    In (n, t) (D.held (D.work_left read)) -> In (t, w) (wrote_in f) ->
    In w (on_record f).
  Proof.
    cbv zeta. intros Q Past Held Wrote.
    assert (Start : D.holds_what_goes_on D.at_first) by constructor.
    pose proof (D.no_cleared_work_is_handed_on fst snd readings Start Q) as Later.
    unfold D.holds_what_goes_on in Later. rewrite Forall_forall in Later.
    destruct (Later _ Held) as [_ Late]. cbn [snd] in Late.
    destruct (files_are_joined events t w Wrote) as [Earlier Named].
    apply Named. lia.
  Qed.

  (** With the record's line first, a stop between the two leaves a guest's
      text in the work that the next request carries, and nobody on record. *)
  Theorem the_other_order_loses_a_writer guest m :
    let f := happens fresh (Text_enters [guest] true) in
    let stopped := Files (record_lines f ++ [record_line true m f]) (log f) (wrote_in f) in
    let reading := D.Reads (log f) (Some [(0, 0)]) in
    let read := D.wrote fst snd D.at_first reading in
    D.all_from_their_questions fst snd D.at_first [reading] /\
    D.clears_passed read = conversations stopped /\
    In (0, 0) (D.held (D.work_left read)) /\ In (0, guest) (wrote_in stopped) /\
    on_record stopped = [].
  Proof.
    cbv. repeat split; try (left; reflexivity). intros t I. exact I.
  Qed.
End Work.
